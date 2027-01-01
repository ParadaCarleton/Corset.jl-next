"""
Disk cache of analyses: one entry per analysis key, which hashes every analysis input, so changed input misses and run
analyzes again. Key names files relative to project root and environments (`anchors`), and entry stores paths below
root relative to it (`CacheSerializer`): copy of project in other directory hits. Method store keeps one entry per checked
path. Library summaries of `effects` stage share one library file per partition (`partition_key`), whose entries every
checked path and environment shares.
"""
module Cache

using ConcreteStructs: @concrete
using Moshi.Data: @data
using Moshi.Match: @match
using Pkg.Artifacts: artifact_exists, artifact_hash, artifact_path
using Serialization: Serialization, AbstractSerializer, serialize, deserialize
using SHA: SHA, sha256
using Scratch: get_scratch!
using TOML: TOML
using ..Facts: Span
"""Root directory of Corset package this process runs."""
corset_root()::String = pkgdir(Base.moduleroot(@__MODULE__))

"""UUID of Corset package this process runs, as Manifest entry writes it."""
corset_uuid()::String = string(Base.PkgId(Base.moduleroot(@__MODULE__)).uuid)

"""
Entry files below `src` of Corset modules that make method store entries and library summaries: `Inference`, `Effects`,
each module they import, transitively, and `Cache`. Store and library keys hash these and files they include.
"""
const PRODUCERS = (
    "Cache.jl",
    "Config.jl",
    "Discovery.jl",
    "Effects/Effects.jl",
    "Elements.jl",
    "Facts.jl",
    "Guesses.jl",
    "HardArrays.jl",
    "Inference.jl",
    "Interpreters.jl",
    "Narrowing.jl",
    "Package.jl",
    "Signatures.jl",
    "StandIns.jl",
    "Syntax.jl",
    "Timings.jl",
    "Widening.jl",
)

"""Cache directory of command line: scratch space of Corset in Julia depot. CI that saves depot keeps it."""
directory()::String = get_scratch!(Base.moduleroot(@__MODULE__), "analyses")

"""
Name of coverage or allocation output Julia writes beside source file (`a.jl.4242.cov`, `a.jl.4242.mem`), with source
file name: process writes it at exit, so it can change key between store write and read of other process.
"""
const TOOL_OUTPUT = r"\A(.+\.jl)\.[0-9]+\.(?:cov|mem)\z"s

"""Whether `name` matches `TOOL_OUTPUT` and has a source file beside it in `directory`."""
function tool_output(directory::AbstractString, name::AbstractString)::Bool
    found = match(TOOL_OUTPUT, name)
    return !isnothing(found) && isfile(joinpath(directory, something(found.captures[1])))
end

"""
Files under `root`, sorted. Names that start with dot stay out, with everything below them; so do directory `cache`,
whose entries would change key they are stored under, and `tool_output` files.
"""
function tree_files(root::AbstractString, cache::AbstractString)::Vector{String}
    files = String[]
    # Link can name cache (macOS `/var` is `/private/var`), so directory matches it by file identity, never by path.
    # Each match stats cache again: other check can create it during walk. Empty `cache` names none.
    for (directory, directories, names) in walkdir(root)
        filter!(
            name ->
                !startswith(name, '.') &&
                !(!isempty(cache) && samefile(joinpath(directory, name), cache)),
            directories,
        )
        # Symbolic link to directory arrives in `names`; `isfile` drops it.
        kept = [
            joinpath(directory, name) for
            name in names if !startswith(name, '.') && !tool_output(directory, name)
        ]
        append!(files, filter(isfile, kept))
    end
    return sort!(files)
end

"""
Computed `include` calls that producers may make, by file below `src`: each loads checked package file, never Corset
code. Every other computed include in producer throws, as key could not follow it.
"""
const CHECKED_LOADS = ("Package.jl" => :(Base.include(container, entry)),)

"""Literal paths of `include` calls in parsed `expression` of `name` (path below `src`), outside quoted code."""
function included_paths(expression::Any, name::AbstractString)::Vector{String}
    expression isa Expr || return String[]
    expression.head in (:quote, :inert) && return String[]
    expression.head === :call && expression.args[1] in (:include, :(Base.include)) ||
        return mapreduce(
            argument -> included_paths(argument, name), vcat, expression.args; init=String[]
        )
    expression.args[end] isa String && return [expression.args[end]]
    (name => expression) in CHECKED_LOADS || throw(
        ArgumentError(
            "$name: include of computed path, which producer key cannot follow; list checked package load in `CHECKED_LOADS`",
        ),
    )
    return String[]
end

"""
`included_paths` of producer file by path below `src` and digest of its text: parse dominates `producer_digest`, and
each check calls it several times.
"""
const INCLUDES = Base.Lockable(Dict{Tuple{String,String},Vector{String}}())

"""Files of `source` that `entries` load: each entry and every file it includes, transitively, sorted. Missing file throws."""
function producer_files(source::String, entries::Tuple{Vararg{String}})::Vector{String}
    pending, found = normpath.(joinpath.(source, collect(entries))), Set{String}()
    while !isempty(pending)
        file = pop!(pending)
        file in found && continue
        push!(found, file)
        text, name = read(file, String), relpath(file, source)
        parsed() = included_paths(Meta.parseall(text; filename=file), name)
        # Lock body returns new paths: vector inside memo never leaves it.
        append!(
            pending,
            lock(
                memo -> normpath.(
                    joinpath.(
                        dirname(file),
                        get!(parsed, memo, (name, bytes2hex(sha256(text)))),
                    ),
                ),
                INCLUDES,
            ),
        )
    end
    return sort!(collect(found))
end

"""Digest of each `producer_files` file of `source` and `entries` by path below `source` and content."""
function producer_digest(source::String, entries::Tuple{Vararg{String}})::String
    context = SHA.SHA256_CTX()
    for file in producer_files(source, entries)
        update_part!(context, relpath(file, source))
        update_part!(context, read(file, String))
    end
    return bytes2hex(SHA.digest!(context))
end

"""Digest of Corset producer source (`PRODUCERS`); location of Corset stays out."""
producer_digest()::String = producer_digest(joinpath(corset_root(), "src"), PRODUCERS)

"""
Directories of `path` entries in Manifest of project file `environment`, made absolute. Reads Manifest format 1 too:
any environment can sit on load path, and old format must not break run.
"""
function path_entries(environment::String)::Vector{String}
    manifest = Base.project_file_manifest_path(environment)
    isnothing(manifest) && return String[]
    deps = Base.get_deps(TOML.parsefile(manifest))
    return [
        abspath(dirname(manifest), entry["path"]::String) for entries in values(deps) for
        entry in entries if haskey(entry, "path")
    ]
end

"""`path` by real path when it exists."""
real_path(path::String)::String = ispath(path) ? realpath(path) : path

"""
How key names files: `anchors` map real directory to label (`anchored`). Each of `manifests`, Manifest of load path
environment, counts by entries with `path` entries anchored; other files count by bytes.
"""
@concrete struct Naming
    anchors <: AbstractVector{<:Pair{<:AbstractString,<:AbstractString}}
    manifests <: AbstractSet{<:AbstractString}
end

"""Label of project root in key and in method store paths (`anchored`)."""
const ROOT_LABEL = "@root"

"""Whether `file` holds text `path`."""
names_path(file::AbstractString, path::String)::Bool =
    isfile(file) && !isnothing(findfirst(codeunits(path), read(file)))

"""
`Naming` of key: real project `root` as `@root`, then each file of each project environment of `load_path`
(`environment_files`) as `@environment`, its position and file name. Root anchors only when no file of `files` but
Manifest names it: code that names own root can act on it, so its copy needs own key; root then labels itself. Entry
relocates root alone, so other files near environment keep real path.
"""
function naming(
    root::Union{Nothing,AbstractString},
    load_path::AbstractVector{<:AbstractString},
    files::AbstractVector{<:AbstractString},
)::Naming
    environments = filter(isfile, load_path)
    manifests = Set{String}(
        real_path(manifest) for
        manifest in Base.project_file_manifest_path.(environments) if !isnothing(manifest)
    )
    real = isnothing(root) ? nothing : realpath(root)
    named =
        !isnothing(real) &&
        any(file -> !(file in manifests) && names_path(file, real), files)
    anchors =
        isnothing(real) ? Pair{String,String}[] : [real => (named ? real : ROOT_LABEL)]
    for (position, environment) in enumerate(load_path),
        file in (environment in environments ? environment_files(environment) : String[])

        push!(anchors, real_path(file) => "@environment$position/" * basename(file))
    end
    return Naming(anchors, manifests)
end

"""Real project root whose copy shares key of `naming`; `nothing` when root does not anchor."""
function relocated_root(naming::Naming)::Union{Nothing,String}
    position = findfirst(anchor -> last(anchor) == ROOT_LABEL, naming.anchors)
    return isnothing(position) ? nothing : first(naming.anchors[position])
end

"""Name of real `path` in key: relative to first of `anchors` that holds it, else `path` itself (`unanchored` inverts)."""
function anchored(
    path::String, anchors::AbstractVector{<:Pair{<:AbstractString,<:AbstractString}}
)::String
    for (directory, label) in anchors
        path == directory && return label
        prefix = joinpath(directory, "")
        startswith(path, prefix) && return label * "/" * chopprefix(path, prefix)
    end
    return path
end

"""Real path of `name` that `anchored` gave with `anchors`: label and rest become directory and rest."""
function unanchored(
    name::String, anchors::AbstractVector{<:Pair{<:AbstractString,<:AbstractString}}
)::String
    for (directory, label) in anchors
        name == label && return directory
        prefix = label * "/"
        startswith(name, prefix) && return joinpath(directory, chopprefix(name, prefix))
    end
    return name
end

"""
Content digest of `file` for key; `"absent"` when missing. Manifest of `naming` counts by its entries, each `path` entry
real and `anchored`: environment that develops copy of project then hashes as one that develops original. Corset entry
stays out: Corset source and producer digest cover its code, and its tree hash or depot path changes on each upgrade.
"""
function content_digest(file::AbstractString, naming::Naming)::String
    isfile(file) || return "absent"
    file in naming.manifests || return bytes2hex(sha256(read(file)))
    manifest = TOML.parsefile(file)
    deps = Base.get_deps(manifest)
    foreach(
        entries -> filter!(entry -> get(entry, "uuid", nothing) != corset_uuid(), entries),
        values(deps),
    )
    filter!(pair -> !isempty(last(pair)), deps)
    for entries in values(deps), entry in entries
        haskey(entry, "path") && (
            entry["path"] = anchored(
                real_path(abspath(dirname(file), entry["path"]::String)), naming.anchors
            )
        )
    end
    return bytes2hex(sha256(sprint(io -> TOML.print(io, manifest; sorted=true))))
end

"""Add `text` to `context` with its length first, so neighboring parts cannot run together."""
function update_part!(context::SHA.SHA_CTX, text::String)::Nothing
    SHA.update!(context, codeunits(string(sizeof(text), ':')))
    SHA.update!(context, codeunits(text))
    return nothing
end

"""
Text parts, files and `Naming` that key of analysis of real checked `path` with `flags` text hashes. Parts: Julia
version, cache flags, `path`, `flags` and each environment of `load_path`, paths `anchored`. Files: analyzed `files`,
`corset_sources`, each project environment with its Manifest and preferences, and every file of project root `root` and of
Manifest `path` entries, `cache` directory left out.
"""
function inputs(
    path::String,
    flags::AbstractString,
    root::Union{Nothing,String},
    files::AbstractVector{String},
    load_path::AbstractVector{<:AbstractString},
    cache::AbstractString,
)::Tuple{Vector{String},Vector{String},Naming}
    parts, listed, trees = environment_inputs(load_path)
    found = found_files(
        [files; listed; corset_sources(cache)], [trees; something(root, String[])], cache
    )
    named = naming(root, load_path, found)
    labeled = [anchored(real_path(part), named.anchors) for part in parts]
    return [
        string(VERSION),
        repr(Base.CacheFlags()),
        anchored(path, named.anchors),
        flags,
        labeled...,
    ],
    found,
    named
end

"""
Julia files of Corset `src`, which hold all code Corset loads. Coverage file that test process writes beside them as it
exits (`Cache.jl.4242.cov`) stays out, so it changes no key.
"""
corset_sources(cache::AbstractString)::Vector{String} =
    filter(endswith(".jl"), tree_files(joinpath(corset_root(), "src"), cache))

"""Project file `environment`, its Manifest and its preference files."""
function environment_files(environment::String)::Vector{String}
    preferences = joinpath.(
        dirname(environment), ["LocalPreferences.toml", "JuliaLocalPreferences.toml"]
    )
    return [
        environment;
        something(Base.project_file_manifest_path(environment), String[]);
        preferences
    ]
end

"""
Environment parts of key: each environment of `load_path`. Files: Corset project file, and each project environment
with its Manifest and preferences. Trees: Manifest `path` entries but Corset root, which can hold depot and outputs beside
code that Corset loads.
"""
function environment_inputs(
    load_path::AbstractVector{<:AbstractString}
)::Tuple{Vector{String},Vector{String},Vector{String}}
    corset = corset_root()
    parts, listed, trees = String[], [joinpath(corset, "Project.toml")], String[]
    for environment in load_path
        push!(parts, environment)
        # Directory environment, such as standard library, counts by path.
        isfile(environment) || continue
        append!(listed, environment_files(environment))
        # Relaunch develops Corset by path; its project file and source cover its code.
        append!(
            trees,
            filter(
                entry -> !(ispath(entry) && realpath(entry) == realpath(corset)),
                path_entries(environment),
            ),
        )
    end
    return parts, listed, trees
end

"""`listed` files and every file of `trees`, `cache` directory left out, by real path and sorted."""
function found_files(
    listed::AbstractVector{<:AbstractString},
    trees::AbstractVector{<:AbstractString},
    cache::AbstractString,
)::Vector{String}
    # Stale `path` entry names directory that is gone; it adds no file.
    found = [listed; (tree_files(tree, cache) for tree in unique(trees) if isdir(tree))...]
    # Processes that reach file through other links must agree, so files count by real path.
    return sort!(unique!(real_path.(found)))
end

"""
Key line of method store of checked `path`: Julia version, cache flags, `path`, Corset code that makes entries
(`producer_digest`), environment (`environment_inputs`), analyzed `files` by path, package `shape`, and files of project `root` that package code loads from (`src`, `ext`,
`deps`) but `files` leave out. Store entries count analyzed files by content, so Manifest `path` entry of `root` stays out.
Environments count by load path position (`naming`): relaunch copies environment to new temporary directory each run.
Paths below `root` count relative to it (`ROOT_LABEL`), so copy of project shares key; store entries check code of each method.
"""
function method_key(
    path::String,
    root::AbstractString,
    files::AbstractVector{<:AbstractString},
    shape::AbstractVector{<:AbstractString},
    load_path::AbstractVector{<:AbstractString},
    cache::AbstractString,
)::String
    parts, listed, trees = environment_inputs(load_path)
    root = realpath(root)
    kept = [
        filter(tree -> !(ispath(tree) && realpath(tree) == root), trees);
        joinpath.(root, ["src", "ext", "deps"])
    ]
    analyzed = Set(real_path(file) for file in files)
    outside = filter(file -> !(file in analyzed), found_files(listed, kept, cache))
    environment = naming(nothing, load_path, String[])
    named = Naming([root => ROOT_LABEL; environment.anchors], environment.manifests)
    labeled = [anchored(real_path(part), named.anchors) for part in parts]
    relative = [anchored(real_path(file), named.anchors) for file in files]
    # Digest counts producer files even when checked package is Corset: `outside` drops analyzed files.
    return digest(
        [
            string(VERSION),
            repr(Base.CacheFlags()),
            anchored(path, named.anchors),
            producer_digest(),
            labeled...,
            relative...,
            shape...,
        ],
        outside,
        named,
    )
end

"""
SHA-256 of `parts`, then of name and content of each of `files` in order of name: name `anchored` to anchors of
`naming`, content `content_digest`. Missing file counts too: file that appears changes digest.
"""
function digest(
    parts::AbstractVector{<:AbstractString},
    files::AbstractVector{<:AbstractString},
    naming::Naming,
)::String
    context = SHA.SHA256_CTX()
    foreach(part -> update_part!(context, part), parts)
    # Order by name: copies at other paths sort their files apart from files that keep real path.
    for (name, file) in sort!([(anchored(file, naming.anchors), file) for file in files])
        update_part!(context, name)
        update_part!(context, content_digest(file, naming))
    end
    return bytes2hex(SHA.digest!(context))
end

"""`digest` of `parts`, and of `files` by real path and bytes."""
digest(
    parts::AbstractVector{<:AbstractString}, files::AbstractVector{<:AbstractString}
)::String = digest(parts, files, Naming(Pair{String,String}[], Set{String}()))

"""
Key of analysis, digest of `inputs`, and real project root that entry stores as `ROOT_MARK` (`relocated_root`;
`nothing`: entry keeps paths, key names root).
"""
function key(
    path::String,
    flags::AbstractString,
    root::Union{Nothing,String},
    files::AbstractVector{String},
    load_path::AbstractVector{<:AbstractString},
    cache::AbstractString,
)::Tuple{String,Union{Nothing,String}}
    parts, found, named = inputs(path, flags, root, files, load_path, cache)
    return digest(parts, found, named), relocated_root(named)
end

"""
Content text of package `id` at `root` for library entry key: name, UUID and preferences. Package in standard library
or depot gives its relative path (`stdlib/Dates`, `packages/Dates/slug`): Pkg derives slug from Manifest tree hash, so
path matches on any machine. Path or developed package gives digest of its project files, `src`, `ext` and `deps`.
"""
function package_content(
    id::Base.PkgId, root::AbstractString, depots::AbstractVector{<:AbstractString}
)::String
    stores = [
        "stdlib" => Sys.STDLIB;
        ["packages" => joinpath(depot, "packages") for depot in depots]
    ]
    store = findfirst(store -> startswith(root, joinpath(last(store), "")), stores)
    # Library entry names files of path package by real path, so its key must too: copy elsewhere would read old files.
    content = if isnothing(store)
        projects = String[joinpath(root, name) for name in Base.project_names]
        digest(String[], found_files(projects, joinpath.(root, ["src", "ext", "deps"]), ""))
    else
        first(stores[store]) * "/" * portable_path(relpath(root, last(stores[store])))
    end
    preferences = Base.get_preferences(id.uuid)
    return "$(id.name) $(id.uuid) $content" * (
        isempty(preferences) ? "" :
        "\n" * sprint(io -> TOML.print(io, preferences; sorted=true))
    )
end

"""Relative `path` with `/` between parts on every platform."""
portable_path(path::AbstractString)::String = join(splitpath(path), '/')

"""
Text that library entry holds in place of depot that holds package file (`portable_file`). File name is `Symbol`, which
rejects NUL: mark starts with `<`, which starts no absolute path.
"""
const DEPOT_MARK = "<corset depot>"

"""
`file` for library entry: file below `packages` directory of one of `depots` becomes `DEPOT_MARK/packages/` and its
path there (`portable_path`), so summary built on other machine names file of local depot. Other file stays.
"""
function portable_file(file::String, depots::AbstractVector{<:AbstractString})::String
    for depot in depots
        packages = joinpath(depot, "packages")
        startswith(file, joinpath(packages, "")) &&
            return "$DEPOT_MARK/packages/" * portable_path(relpath(file, packages))
    end
    return file
end

"""
File that library entry holds as `file` (`portable_file`): marked file in first of `depots` that holds it. Entry key
names package by depot path (`package_content`), so hit has its files; marked file no depot holds throws.
"""
function local_file(file::String, depots::AbstractVector{String})::String
    startswith(file, DEPOT_MARK) || return file
    relative = split(chopprefix(file, "$DEPOT_MARK/"), '/')
    found = findfirst(depot -> isfile(joinpath(depot, relative...)), depots)
    isnothing(found) && throw(
        ArgumentError(
            "library entry names $(join(relative, '/')), which no depot of $depots holds",
        ),
    )
    return joinpath(depots[found], relative...)
end

"""
Content texts that inference of module code depends on: `Known` texts (none for Base), or `Untracked`. Untracked
module: no package root or project file on disk (`Main`), no precompile cache, or dependency on untracked module.
"""
@data OwnerTexts begin
    struct Known
        texts::Vector{String}
    end
    Untracked()
end

"""
Content texts of package of `mod` and of its loaded dependencies (`engine.md`, Solve and cache). Julia version covers
Base, Core and compiler of system image. Partition key holds Corset source, so Corset gives texts of its dependencies
only. Extension gives texts of its parent and triggers. `texts` caches answers by root module.
"""
function owner_texts!(
    texts::AbstractDict{Module,OwnerTexts.Type},
    mod::Module,
    depots::AbstractVector{<:AbstractString},
)::OwnerTexts.Type
    root = Base.moduleroot(mod)
    (root === Base || root === Core || root === Base.Compiler) &&
        return OwnerTexts.Known(String[])
    haskey(texts, root) && return texts[root]
    # Placeholder answers cycle, which package loading forbids.
    texts[root] = OwnerTexts.Untracked()
    try
        return texts[root] = collect_owner_texts!(texts, root, depots)
    catch
        delete!(texts, root)
        rethrow()
    end
end

"""Owner texts of root module `root` (`owner_texts!`); `texts` keeps answers of its dependencies."""
function collect_owner_texts!(
    texts::AbstractDict{Module,OwnerTexts.Type},
    root::Module,
    depots::AbstractVector{<:AbstractString},
)::OwnerTexts.Type
    id = Base.PkgId(root)
    extension = haskey(Base.EXT_PRIMED, id)
    directory = pkgdir(root)
    isnothing(id.uuid) && return OwnerTexts.Untracked()
    extension ||
        (!isnothing(directory) && isdir(directory)) ||
        return OwnerTexts.Untracked()
    dependencies = if extension
        Base.EXT_PRIMED[id]
    else
        project = Base.locate_project_file(something(directory))
        project isa AbstractString || return OwnerTexts.Untracked()
        dependency_ids(project)
    end
    own = root === Base.moduleroot(@__MODULE__)
    # Package without precompile cache runs its top level at each load, so its constants can take host values.
    own || precompiled(id) || return OwnerTexts.Untracked()
    found =
        extension || own ? String[] : [package_content(id, something(directory), depots)]
    for dependency in dependencies
        # Dependency that is not loaded cannot change loaded code.
        Base.root_module_exists(dependency) || continue
        @match owner_texts!(texts, Base.root_module(dependency), depots) begin
            OwnerTexts.Known(; texts=inherited) => append!(found, inherited)
            OwnerTexts.Untracked() => return OwnerTexts.Untracked()
        end
    end
    return OwnerTexts.Known(sort!(unique!(found)))
end

"""
Whether package `id` loaded from precompile cache or system image: constant it computes from host (F100) then holds
value of build, as content key assumes (`package_content`).
"""
function precompiled(id::Base.PkgId)::Bool
    origin = get(Base.pkgorigins, id, nothing)
    return Base.in_sysimage(id) || (!isnothing(origin) && !isnothing(origin.cachepath))
end

"""Packages in `deps` of `project` file."""
function dependency_ids(project::AbstractString)::Vector{Base.PkgId}
    deps = get(TOML.parsefile(project), "deps", Dict{String,Any}())::Dict{String,Any}
    return Base.PkgId[Base.PkgId(Base.UUID(uuid::String), name) for (name, uuid) in deps]
end

"""Library directory of cache `directory`: one library file per partition (`partition_key`)."""
library_directory(directory::AbstractString)::String = joinpath(directory, "library")

"""
Partition key of library file: Julia version `julia`, platform `machine` (`Sys.MACHINE`: inference folds `Sys.iswindows`
and word size), cache flags and Corset code that makes summaries (`producer_digest`). Entry keys hold all else. Corset
preferences stay out: they hold checked project's config.
"""
partition_key(julia::String, machine::String)::String =
    digest([julia, machine, repr(Base.CacheFlags()), producer_digest()], String[])

"""Partition key of library file of this process (`partition_key`)."""
library_partition()::String = partition_key(string(VERSION), Sys.MACHINE)

"""
Library cache entry: instance key of instance it describes (`Effects.Summaries.instance_key!`), serialized value, and time of
last write or hit, which prune order reads.
"""
@concrete struct Stamped
    instance <: AbstractString
    bytes <: AbstractVector{<:Integer}
    used <: Real
end

"""Library files that library directory keeps, newest first: files of other Julia or Corset versions drop out."""
const LIBRARY_FILES = 4

"""Entry bytes that library file keeps at most (`keep_library!`)."""
const LIBRARY_BYTES = 128 * 2^20

"""Entries of library file of `partition` in library `directory`; none when file is missing or has other key."""
read_library(directory::AbstractString, partition::AbstractString)::Dict{String,Stamped} =
    something(
        lookup(Dict{String,Stamped}, directory, partition, partition; root=nothing),
        Dict{String,Stamped}(),
    )

"""Artifact of shipped library summaries: library directory with one library file, which `Artifacts.toml` of Corset binds."""
const SHIPPED = "library_summaries"

"""
Entries of library file of `partition` in `SHIPPED` artifact that `artifacts` file binds for this platform. Without
binding or file of `partition`, none: Corset code changed since build. Bound artifact that is not installed throws.
"""
function shipped_library(
    artifacts::AbstractString, partition::AbstractString
)::Dict{String,Stamped}
    hash = isfile(artifacts) ? artifact_hash(SHIPPED, artifacts) : nothing
    isnothing(hash) && return Dict{String,Stamped}()
    artifact_exists(hash) || error(
        "library summaries $(bytes2hex(hash.bytes)) that $artifacts binds are not installed; run `Pkg.instantiate()`",
    )
    file = entry(artifact_path(hash), partition)
    # Read skips `lookup`: hit would touch artifact file, which other users of depot can share.
    return isfile(file) ?
           something(
        entry_value(Dict{String,Stamped}, read(file), partition, nothing),
        Dict{String,Stamped}(),
    ) : Dict{String,Stamped}()
end

"""Entries of shipped library file of this process: `shipped_library` of `Artifacts.toml` of Corset."""
shipped_library()::Dict{String,Stamped} =
    shipped_library(joinpath(corset_root(), "Artifacts.toml"), library_partition())

"""
Merge `found` entries into library file of `partition` in library `directory`, read again just before write. Found
entries and `hits` take time now. Then entries go newest first while their bytes stay within `limit`. Run without found
entries writes no entries: it marks file as used. Directory keeps newest `LIBRARY_FILES` files; staging files of other
processes stay. Concurrent writer can lose entries of other, but file changes in one step.
"""
function keep_library!(
    directory::AbstractString,
    partition::AbstractString,
    found::AbstractDict{<:AbstractString,<:Stamped},
    hits::AbstractSet{<:AbstractString},
    limit::Integer,
)::Nothing
    file = entry(directory, partition)
    if isempty(found)
        isfile(file) || return nothing
        touch(file)
    else
        entries, now = read_library(directory, partition), time()
        restamp(stamped::Stamped)::Stamped = Stamped(stamped.instance, stamped.bytes, now)
        foreach(key -> haskey(entries, key) && (entries[key] = restamp(entries[key])), hits)
        foreach(((key, stamped),) -> entries[key] = restamp(stamped), found)
        kept, total = Dict{String,Stamped}(), 0
        # Key breaks ties of time, so processes agree on kept entries.
        for (key, stamped) in
            sort!(collect(entries); by=((key, stamped),) -> (-stamped.used, key))
            total += length(stamped.bytes)
            total > limit && break
            kept[key] = stamped
        end
        store!(directory, partition, partition, kept; root=nothing)
    end
    files = filter(
        path -> length(basename(path)) == 32 && all(isxdigit, basename(path)),
        readdir(directory; join=true),
    )
    foreach(
        path -> rm(path; force=true),
        sort!(files; by=mtime, rev=true)[(LIBRARY_FILES + 1):end],
    )
    return nothing
end

"""Entry file of `name` in cache `directory`: checked path or analysis key."""
entry(directory::AbstractString, name::AbstractString)::String =
    joinpath(directory, bytes2hex(sha256(name))[1:32])

"""Whether cache `directory` holds no entry of `name`."""
cold(directory::AbstractString, name::AbstractString)::Bool =
    !isfile(entry(directory, name))

"""Text that entry holds in place of project root."""
const ROOT_MARK = "\0corset root\0"

"""
Byte range `bytes` of file `path` that spans count from (`framed`): write gives span inside range offset from range
start, read gives offset span back at new range start. Edit elsewhere in file then keeps entry bytes valid. Span in
file that run does not analyze (dependency line) keeps its bytes: store key counts that file by content. Its depot
file names depot of read (`portable_file`, `local_file`): key names package by tree, not by depot.
"""
@concrete struct Frame
    path <: AbstractString
    bytes <: AbstractVector{<:Integer}
end

"""`Frame` with concrete type parameters, for container elements."""
const PlainFrame = Frame{String,UnitRange{Int}}

"""
Files whose spans store entry keeps only inside its frame: analyzed `files` and every file below project `root`. Store
names them relative to root, so span outside frame there would name file of original in copy of project (`owns`).
"""
@concrete struct Owned{S<:AbstractSet{String}}
    files::S
    root <: AbstractString
end

"""Whether `owned` holds `file`: analyzed file, or file below project root."""
owns(owned::Owned, file::AbstractString)::Bool =
    file in owned.files || startswith(file, joinpath(owned.root, ""))

"""
Serializer of cache bytes: Serialization with intrinsic functions (`IntrinsicName`). Pattern `from` makes it replace
matches of `from` with `to` in each string it writes or reads (`Relocating`): entry stores project root as `ROOT_MARK`,
and read in copy of project gives paths below copy. `SubString` then fails: its offsets would go stale. `frame` makes
it write spans from frame start and read them back at it. Write of span outside frame in `owned` file (`Owned`) throws
`OutsideFrame`; span in other file keeps its bytes. Read needs no `owned` files (`nothing`). Write gives global and type
names ranks for lowering counters (`stable_name`); read maps rank to name of this load (`loaded_name`), as digests that
keep entries assume. `stable` also drops counter of anonymous type variable names: digest bytes only. Read resolves
module of package id in `roots` first (`Roots`).
"""
mutable struct CacheSerializer{
    I<:IO,
    P<:Union{Nothing,Regex,String},
    C<:Integer,
    T<:AbstractDict{Any,Any},
    R<:AbstractVector{<:Integer},
    K<:AbstractDict{<:Integer,Any},
    V<:Integer,
    S<:AbstractString,
    F<:Union{Nothing,Frame},
    O<:Union{Nothing,Owned},
    M<:AbstractDict{Base.PkgId,Module},
} <: AbstractSerializer
    io::I
    counter::C
    table::T
    pending_refs::R
    known_object_data::K
    version::V
    from::P
    to::S
    frame::F
    owned::O
    stable::Bool
    roots::M
end

"""
Root module per package id that cache read takes in place of loaded one: copy of edited package (`Package.copy_load!`)
shares its id, and `Base.root_module` gives original.
"""
const Roots = Dict{Base.PkgId,Module}

"""Wide form of `Roots` for argument annotations."""
const AbstractRoots = AbstractDict{Base.PkgId,Module}

"""Roots of package `modules` (`Roots`): each top module by its package id."""
package_roots(modules::AbstractVector{Module})::Roots =
    Roots(Base.PkgId(mod) => mod for mod in modules if Base.moduleroot(mod) === mod)

"""Span that framed write meets outside its frame in owned file (`Owned`): bytes would not survive edit or copy."""
struct OutsideFrame <: Exception end

"""`CacheSerializer` that replaces project root in strings."""
const Relocating = CacheSerializer{<:IO,<:Union{Regex,String}}

"""`CacheSerializer` of `io` that replaces `from` with `to` in strings."""
CacheSerializer(io::IO, from::Union{Regex,String}, to::AbstractString)::Relocating =
    CacheSerializer(
        io,
        0,
        IdDict{Any,Any}(),
        Int[],
        Dict{UInt64,Any}(),
        Serialization.ser_version,
        from,
        to,
        nothing,
        nothing,
        false,
        Roots(),
    )

"""
`CacheSerializer` of `io` that keeps strings; spans count from `frame` unless `nothing`. Framed write needs `owned`
files; read and write without frame take `nothing`. Read takes package modules from `roots`; write takes none.
"""
function CacheSerializer(
    io::IO, frame::Union{Nothing,Frame}, owned::Union{Nothing,Owned}, roots::AbstractRoots
)::CacheSerializer{<:IO,Nothing}
    return CacheSerializer(
        io,
        0,
        IdDict{Any,Any}(),
        Int[],
        Dict{UInt64,Any}(),
        Serialization.ser_version,
        nothing,
        "",
        frame,
        owned,
        false,
        roots,
    )
end

"""
Module that `serialize_module` wrote, its package root from `roots` of `serializer` when there (`Roots`). Stdlib read
takes `Base.root_module`, which gives original package in place of copy.
"""
function Serialization.deserialize_module(serializer::CacheSerializer)::Module
    key = deserialize(serializer)
    name = String(deserialize(serializer)::Symbol)
    id = isnothing(key) ? Base.PkgId(name) : Base.PkgId(Base.UUID(key), name)
    mod = get(() -> Base.root_module(id), serializer.roots, id)
    while (next = deserialize(serializer)) !== ()
        mod = getglobal(mod, next::Symbol)::Module
    end
    return mod
end

"""
Counter that lowering puts in names: gensym `#12`, macro hygiene `#12#x`, keyword body `#f#12`. Lowering counts per
module, so edit that adds one renumbers later ones. Closure name `#f##0#f##1` counts per function: `##` keeps it.
ASCII digits only: `\\d` matches Unicode digits too (`var"#١"`), which no counter holds.
"""
const LOWERING_COUNTER = r"(?<!#)#[0-9]+(?=#|$)"

"""Text of `name` without lowering counter (`LOWERING_COUNTER`)."""
stable_text(name::Symbol)::String = replace(String(name), LOWERING_COUNTER => "#")

"""
Slot `name` without lowering counter (`LOWERING_COUNTER`). Code reads slots by number, so two slots that this maps to
one name stay distinct.
"""
slot_name(name::Symbol)::Symbol = Symbol(stable_text(name))

"""Lowering counters in `name` (`LOWERING_COUNTER`), in order; `BigInt`, since `var"#99…9"` can pass `Int`."""
counters(name::Symbol)::Vector{BigInt} = [
    parse(BigInt, SubString(found.match, 2)) for
    found in eachmatch(LOWERING_COUNTER, String(name))
]

"""
Ranks that `stable_name` gave in one module: stable name of each name, name of each stable name (`loaded`), count of
ranks per `stable_text`, and `world`.
"""
@concrete struct NameRanks
    world <: Integer
    names <: AbstractDict{Symbol,Symbol}
    loaded <: AbstractDict{Symbol,Symbol}
    counts <: AbstractDict{<:AbstractString,<:Integer}
end

"""`NameRanks` with no names."""
NameRanks()::NameRanks =
    NameRanks(0, Dict{Symbol,Symbol}(), Dict{Symbol,Symbol}(), Dict{String,Int}())

"""
`ranks` with each name of `mod` at `world` that has lowering counter and no rank yet: `#R`, next rank among names of
its `stable_text`, `#`, and that text; new names take ranks in counter order. Given rank never changes, so memoized keys
stay valid.
"""
function ranked_names(mod::Module, ranks::NameRanks, world::Integer)::NameRanks
    found, loaded, counts = copy(ranks.names), copy(ranks.loaded), copy(ranks.counts)
    fresh = [
        name for name in names(mod; all=true, imported=true) if
        !haskey(found, name) && stable_text(name) != String(name)
    ]
    for name in sort!(fresh; by=counters)
        text = stable_text(name)
        rank = counts[text] = get(counts, text, 0) + 1
        ranked = found[name] = Symbol("#R$rank#$text")
        loaded[ranked] = name
    end
    return NameRanks(world, found, loaded, counts)
end

"""Ranks of `mod` in `table`, ranked again (`ranked_names`) when world moved since: new binding moves it."""
function reranked!(table::IdDict{Module,<:NameRanks}, mod::Module)::NameRanks
    ranks, world = get(NameRanks, table, mod), Base.get_world_counter()
    return ranks.world < world ? (table[mod] = ranked_names(mod, ranks, world)) : ranks
end

"""`NameRanks` of each module that `stable_name` met; threads digest at once."""
const NAME_RANKS = Base.Lockable(IdDict{Module,NameRanks}())

"""
Stable name of global `name` of `mod`: edit that renumbers lowering names keeps it, and distinct names stay distinct.
Prefix code: name without `#` stays; ranked name (`ranked_names`) starts `#R`; other name with `#`, such as one that `mod`
lacks, is `#S` and name. New binding moves world, so miss at old world ranks new names.
"""
function stable_name(mod::Module, name::Symbol)::Symbol
    contains(String(name), '#') || return name
    stable_text(name) == String(name) && return Symbol("#S$name")
    return lock(NAME_RANKS) do table
        ranks = get(NameRanks, table, mod)
        haskey(ranks.names, name) || (ranks = reranked!(table, mod))
        get(() -> Symbol("#S$name"), ranks.names, name)
    end
end

"""Name of `mod` in this load that stable `name` (`stable_name`) stands for; ranked name `mod` lacks throws."""
function loaded_name(mod::Module, name::Symbol)::Symbol
    text = String(name)
    startswith(text, "#S") && return Symbol(chopprefix(text, "#S"))
    startswith(text, "#R") || return name
    return lock(NAME_RANKS) do table
        ranks = get(NameRanks, table, mod)
        haskey(ranks.loaded, name) || (ranks = reranked!(table, mod))
        # Kept entry names only bindings that digests of its key read, so missing rank is digest bug.
        get(
            () -> error("cache entry names `$text` in `$mod`, which this load lacks"),
            ranks.loaded,
            name,
        )
    end
end

"""Global reference in cache bytes: module and stable name (`stable_name`)."""
struct RankedRef
    mod::Module
    name::Symbol
end

"""
Write `global_ref` with stable name (`stable_name`); read gives name of this load (`loaded_name`). Symbol literals and
type parameters keep their counter: `:var"#1"` and `:var"#2"` are other values.
"""
function Serialization.serialize(
    serializer::CacheSerializer, global_ref::GlobalRef
)::Nothing
    serialize(
        serializer, RankedRef(global_ref.mod, stable_name(global_ref.mod, global_ref.name))
    )
    return nothing
end

function Serialization.deserialize(
    serializer::CacheSerializer, ::Type{RankedRef}
)::GlobalRef
    mod = deserialize(serializer)::Module
    return GlobalRef(mod, loaded_name(mod, deserialize(serializer)::Symbol))
end

"""
Read type as `Serialization` does, but with name of this load (`loaded_name`): type that `serialize_type_data` wrote
with stable name. Whole type (`should_send_whole_type`) carries its `TypeName`.
"""
function Serialization.deserialize_datatype(serializer::CacheSerializer, full::Bool)::Type
    full && return invoke(
        Serialization.deserialize_datatype,
        Tuple{AbstractSerializer,Bool},
        serializer,
        full,
    )
    slot = serializer.counter
    serializer.counter += 1
    name = deserialize(serializer)::Symbol
    mod = deserialize(serializer)::Module
    type = getglobal(mod, loaded_name(mod, name))
    if !(type isa DataType && isempty(type.parameters))
        count = Int(read(serializer.io, Int32))
        parameters = Any[deserialize(serializer) for _ in 1:count]
        type = if count == 0
            Base.unwrap_unionall(type)
        elseif type === Tuple
            Tuple{parameters...}
        else
            type{parameters...}
        end
    end
    return serializer.table[slot] = type
end

function Serialization.serialize_type_data(
    serializer::CacheSerializer, @nospecialize(type::DataType)
)::Nothing
    whole = Serialization.should_send_whole_type(serializer, type)
    whole && return invoke(
        Serialization.serialize_type_data, Tuple{Any,DataType}, serializer, type
    )
    Serialization.serialize_cycle(serializer, type) && return nothing
    Serialization.writetag(serializer.io, Serialization.DATATYPE_TAG)
    serialize(serializer, stable_name(parentmodule(type), nameof(type)))
    serialize(serializer, parentmodule(type))
    wrapper = type === Base.unwrap_unionall(type.name.wrapper)
    # Typed field and loop: call that inference cannot see dispatches at run time, and package `iterate` invalidates it.
    parameters::Core.SimpleVector = type.parameters
    isempty(parameters) && return nothing
    write(serializer.io, Int32(wrapper ? 0 : length(parameters)))
    wrapper && return nothing
    for parameter in parameters
        serialize(serializer, parameter)
    end
    return nothing
end

"""
Name that lowering gives anonymous type variable (`Vector{<:Real}`): `#s` and counter, which code lowered earlier in
same file or module moves.
"""
const TYPEVAR_COUNTER = r"^#s[0-9]+$"

"""
Stable name of type variable `name`: anonymous name (`TYPEVAR_COUNTER`) is `#s`; other name with `#` takes `#S` prefix;
name without `#` stays. Prefix code: distinct names other than anonymous ones stay distinct. Code that reads anonymous
name (`C.var.name`) can see counter change that digest skips: printing hides it, and keeping it misses store on edit.
"""
typevar_name(name::Symbol)::Symbol =
    if occursin(TYPEVAR_COUNTER, String(name))
        Symbol("#s")
    elseif contains(String(name), '#')
        Symbol("#S$name")
    else
        name
    end

"""
Write `typevar` as Serialization does, with stable name (`typevar_name`) when `serializer` is stable. `TypeVar` is
mutable, so second use writes back reference: two anonymous variables stay distinct.
"""
function Serialization.serialize(serializer::CacheSerializer, typevar::TypeVar)::Nothing
    serializer.stable ||
        return invoke(serialize, Tuple{AbstractSerializer,Any}, serializer, typevar)
    Serialization.serialize_cycle(serializer, typevar) && return nothing
    Serialization.serialize_type(serializer, TypeVar, true)
    serialize(serializer, typevar_name(typevar.name))
    serialize(serializer, typevar.lb)
    serialize(serializer, typevar.ub)
    return nothing
end

"""
Name of intrinsic function in cache bytes. Serialization writes no `IntrinsicFunction` value, and Mooncake signatures
hold them (`Val{Core.Intrinsics.add_int}`); `CacheSerializer` writes name, then reads intrinsic of that name back.
"""
struct IntrinsicName
    name::Symbol
end

function Serialization.serialize(
    serializer::CacheSerializer, intrinsic::Core.IntrinsicFunction
)::Nothing
    serialize(serializer, IntrinsicName(nameof(intrinsic)))
    return nothing
end

Serialization.deserialize(
    serializer::CacheSerializer, ::Type{IntrinsicName}
)::Core.IntrinsicFunction =
    getglobal(Core.Intrinsics, deserialize(serializer)::Symbol)::Core.IntrinsicFunction

"""Write `data` to `io` through `CacheSerializer`, header first."""
function write_serialized(io::IO, @nospecialize(data::Any))::Nothing
    serializer = CacheSerializer(io, nothing, nothing, Roots())
    Serialization.writeheader(serializer)
    serialize(serializer, data)
    return nothing
end

"""Bytes that `write_serialized` writes for `data`: store entries and library entries."""
serialized(@nospecialize(data::Any))::Vector{UInt8} =
    (buffer=IOBuffer(); write_serialized(buffer, data); take!(buffer))

"""Bytes of `data` that digests hash: `serialized` with global and type names ranked (`stable_name`)."""
function digest_bytes(@nospecialize(data::Any))::Vector{UInt8}
    buffer = IOBuffer()
    serializer = CacheSerializer(buffer, nothing, nothing, Roots())
    serializer.stable = true
    Serialization.writeheader(serializer)
    serialize(serializer, data)
    return take!(buffer)
end

"""
Bytes of data with spans counted from frame (`framed`): `Kept` bytes, or `Outside` when span of data lies outside frame
in owned file. Such bytes would not survive edit or copy.
"""
@data Framed begin
    struct Kept
        bytes::Vector{UInt8}
    end
    Outside()
end

"""
Bytes of `data` with spans counted from `frame` (`Frame`); `Outside` when span of data lies outside frame in one of
`owned` files (`Owned`). Span in other file keeps its bytes.
"""
function framed(@nospecialize(data::Any), frame::Frame, owned::Owned)::Framed.Type
    buffer = IOBuffer()
    serializer = CacheSerializer(buffer, frame, owned, Roots())
    Serialization.writeheader(serializer)
    try
        serialize(serializer, data)
    catch error
        error isa OutsideFrame || rethrow()
        return Framed.Outside()
    end
    return Framed.Kept(take!(buffer))
end

"""
Value of type `T` that `CacheSerializer` wrote to `io` (`serialized`); spans come back at `frame` unless `nothing`.
Package modules come from `roots` (`Roots`).
"""
function deserialized(
    ::Type{T}, io::IO, frame::Union{Nothing,Frame}, roots::AbstractDict{Base.PkgId,Module}
)::T where {T}
    return deserialize(CacheSerializer(io, frame, nothing, roots))::T
end

function Serialization.serialize(serializer::CacheSerializer, span::Span)::Nothing
    frame = serializer.frame
    isnothing(frame) &&
        return invoke(serialize, Tuple{AbstractSerializer,Any}, serializer, span)
    inside =
        span.file == frame.path &&
        first(frame.bytes) <= span.first_byte &&
        span.last_byte <= last(frame.bytes)
    if !inside
        (span.file == frame.path || owns(something(serializer.owned), span.file)) &&
            throw(OutsideFrame())
        kept = Span(
            portable_file(span.file, DEPOT_PATH),
            span.first_byte,
            span.last_byte,
            span.precision,
        )
        return invoke(serialize, Tuple{AbstractSerializer,Any}, serializer, kept)
    end
    shift = first(frame.bytes) - 1
    # Offset span names no file: frame holds path, so read in moved or copied project names file there.
    return invoke(
        serialize,
        Tuple{AbstractSerializer,Any},
        serializer,
        Span("", span.first_byte - shift, span.last_byte - shift, span.precision),
    )
end

function Serialization.deserialize(serializer::CacheSerializer, type::Type{Span})::Span
    span = invoke(deserialize, Tuple{AbstractSerializer,DataType}, serializer, type)::Span
    frame = serializer.frame
    isnothing(frame) && return span
    # Framed write leaves file empty; span in file outside run keeps its bytes, in depot of this run.
    isempty(span.file) || return Span(
        local_file(span.file, DEPOT_PATH),
        span.first_byte,
        span.last_byte,
        span.precision,
    )
    shift = first(frame.bytes) - 1
    return Span(frame.path, span.first_byte + shift, span.last_byte + shift, span.precision)
end

Serialization.serialize(serializer::Relocating, text::String)::Nothing = invoke(
    serialize,
    Tuple{AbstractSerializer,String},
    serializer,
    replace(text, serializer.from => serializer.to),
)

Serialization.serialize(::Relocating, text::SubString{String})::Union{} =
    error("cache entry holds substring `$text`, whose offsets relocation would break")

Serialization.deserialize_string(serializer::Relocating, length::Int)::String = replace(
    invoke(
        Serialization.deserialize_string,
        Tuple{AbstractSerializer,Int},
        serializer,
        length,
    ),
    serializer.from => serializer.to,
)

"""
Project `root` as whole path in text: at start or after space, quote or bracket, and before separator, space, quote,
bracket, colon or end. Sibling `root2` and path `/x/root` stay.
"""
function root_pattern(root::String)::Regex
    # Backslash before character other than ASCII letter or digit makes it literal in PCRE.
    literal = replace(root, r"[^A-Za-z0-9]" => s"\\\0")
    return Regex("(?<![^\\s\"'`(\\[{<])" * literal * "(?=\$|[/\\s\"'`)\\]}>:,;])")
end

"""
Value of type `T` stored as entry of `name` under `key` in cache `directory`, paths below project `root` restored from
`ROOT_MARK` (`nothing`: none). `nothing` when entry is missing or has other key; hit makes entry new (`prune!`).
"""
function lookup(
    ::Type{T},
    directory::AbstractString,
    name::AbstractString,
    key::AbstractString;
    root::Union{Nothing,AbstractString},
)::Union{Nothing,T} where {T}
    # Other process can prune entry at any time: missing file is miss, and hit touches open file, never path.
    handle = try
        Base.Filesystem.open(entry(directory, name), Base.Filesystem.JL_O_RDONLY)
    catch failure
        failure isa Base.IOError && failure.code == Base.UV_ENOENT && return nothing
        rethrow()
    end
    try
        found = entry_value(T, read(handle), key, root)
        isnothing(found) || touch(handle)
        return found
    finally
        close(handle)
    end
end

"""Value in entry `bytes` when their key line is `key`, paths below `root` relocated as `lookup` does; else `nothing`."""
function entry_value(
    ::Type{T},
    bytes::AbstractVector{UInt8},
    key::AbstractString,
    root::Union{Nothing,AbstractString},
)::Union{Nothing,T} where {T}
    io = IOBuffer(bytes)
    # Key line comes first, so entry from other Julia or Corset version is never deserialized.
    readline(io) == key || return nothing
    return deserialize(
        isnothing(root) ? CacheSerializer(io, nothing, nothing, Roots()) :
        CacheSerializer(io, ROOT_MARK, something(root)),
    )::T
end

"""
Store `value` under `key` as entry of `name` in cache `directory`, paths below project `root` as `ROOT_MARK` (`nothing`:
none). Fails when root stays in bytes outside strings, such as in `Symbol`. Entry file changes in one step.
"""
function store!(
    directory::AbstractString,
    name::AbstractString,
    key::AbstractString,
    value::T;
    root::Union{Nothing,String},
)::Nothing where {T}
    buffer = IOBuffer()
    serializer =
        isnothing(root) ? CacheSerializer(buffer, nothing, nothing, Roots()) :
        CacheSerializer(buffer, root_pattern(something(root)), ROOT_MARK)
    Serialization.writeheader(serializer)
    serialize(serializer, value)
    bytes = take!(buffer)
    isnothing(root) ||
        isnothing(findfirst(codeunits(joinpath(root, "")), bytes)) ||
        error("cache entry of `$name` holds project root `$root` outside strings")
    mkpath(directory)
    staging, io = mktemp(directory)
    println(io, key)
    write(io, bytes)
    close(io)
    mv(staging, entry(directory, name); force=true)
    return nothing
end

"""Entry bytes that cache directory keeps at most (`prune!`): analyses and method stores."""
const ENTRY_BYTES = 512 * 2^20

"""
Delete oldest entry files of cache `directory` past `limit` bytes; newest entry always stays. Staging files and library
directory stay. Lookup hit makes entry new, so entries in use stay.
"""
function prune!(directory::AbstractString, limit::Integer)::Nothing
    # One `stat` per entry; entry that other process prunes meanwhile stats as no file (zeros) and drops out.
    found = [
        (path, stat(path)) for path in readdir(directory; join=true) if
        length(basename(path)) == 32 && all(isxdigit, basename(path))
    ]
    total = 0
    for (position, (file, status)) in enumerate(
        sort!(filter!(isfile ∘ last, found); by=pair -> last(pair).mtime, rev=true)
    )
        total += status.size
        position > 1 && total > limit && rm(file; force=true)
    end
    return nothing
end

end
