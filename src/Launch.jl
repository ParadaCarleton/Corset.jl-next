"""
Command-line relaunch: build temporary environment for target package, then run command line again inside it.

Environment is nameless project that starts from target Manifest, develops target and Corset by path, and adds test dependencies.
Every target Manifest version stays when Corset accepts it. Otherwise packages Corset shares with target move, fewest first;
build prints each move, and relaunched process counts it as blind spot. Resolution that still fails is config error.
Relaunched process loads only from that environment and `@stdlib`, so default environment adds no package, trigger or method.
"""
module Launch

using FileWatching.Pidfile: PidlockedError, mkpidlock
using Base.ScopedValues: @with
using Pkg: Pkg
using Scratch: get_scratch!
using SHA: sha256
using TOML: TOML
using ..Config: ConfigError, parse_toml
using ..Facts: ProjectFacts, TestDeps
using ..Package: package_id
using ..Inference: PlainRecord, records, unfinished, log_file
using ..Cache: corset_root

"""Load path of relaunched process: active project, then standard library."""
const LOAD_PATH = "@:@stdlib"

"""
Code relaunched process runs: same command line, without relaunch, with cache directory `cache` of relaunching process
and crash `journal` directory. Process times own load of Corset, which slow cold start can hide in; its task
seconds (running time of root task) count Julia start too.
"""
child(cache::Union{Nothing,AbstractString}, journal::AbstractString)::String = "loading = @timed @eval(using Corset: Corset); exit(Corset.CLI.execute(ARGS, stdout, stderr; launch = false, cache = $(repr(cache)), journal = $(repr(journal)), loading = Corset.Timings.timing(\"load Corset\", loading, something(Corset.Timings.running_seconds(current_task())))))"

"""`Base.load_path()` of process that `relaunch` starts in `env`: `LOAD_PATH` expanded."""
load_path(env::AbstractString)::Vector{String} = [joinpath(env, "Project.toml"), Sys.STDLIB]

"""Package specs of Manifest entries of project file `project`, with relative paths made absolute; empty without Manifest."""
function manifest_deps(project::String)::Dict{String,Any}
    manifest = Base.project_file_manifest_path(project)
    isnothing(manifest) && return Dict{String,Any}()
    data = parse_toml(manifest)
    haskey(data, "manifest_format") || throw(
        ConfigError(
            "$manifest has format 1; run `Pkg.upgrade_manifest()` in its environment"
        ),
    )
    deps = get(data, "deps", Dict{String,Any}())::Dict{String,Any}
    for entries in values(deps), entry in entries
        haskey(entry, "path") &&
            (entry["path"] = abspath(dirname(manifest), entry["path"]::String))
    end
    return deps
end

"""
Spec of test dependency `id`; `source` is its `[sources]` entry in test/Project.toml, read relative to `directory`. Empty
entry gives registry spec.
"""
function source_spec(
    id::Base.PkgId, source::AbstractDict{<:AbstractString,Any}, directory::AbstractString
)::Pkg.PackageSpec
    name, uuid = id.name, id.uuid
    haskey(source, "path") && return Pkg.PackageSpec(;
        name, uuid, path=abspath(directory, source["path"]::String)
    )
    return Pkg.PackageSpec(;
        name,
        uuid,
        url=get(source, "url", nothing),
        rev=get(source, "rev", nothing),
        subdir=get(source, "subdir", nothing),
    )
end

"""
Specs of test dependencies of `project`, at path or repository `[sources]` gives: test/Project.toml for its own list,
else Project.toml. Corset is left out: environment develops running Corset instead.
"""
function test_specs(project::ProjectFacts)::Vector{Pkg.PackageSpec}
    directory =
        project.test_deps == TestDeps.project ? joinpath(project.root, "test") :
        project.root
    sources = get(
        parse_toml(joinpath(directory, "Project.toml")), "sources", Dict{String,Any}()
    )
    corset = Base.PkgId(Base.moduleroot(@__MODULE__))
    return [
        source_spec(id, get(sources, id.name, Dict{String,Any}()), directory) for
        id in project.tests if id != corset
    ]
end

"""
Cache key of environment for package of `project`: hash of Julia version and files that shape environment. Those
include Project.toml of each package `developed` names. Key names no directory: copy of project elsewhere shares
environment, and `relocated` points it at copy.
"""
function cache_key(project::ProjectFacts)::String
    root, paths = project.root, developed(project)
    dependencies = [
        joinpath(paths[uuid], "Project.toml") for uuid in sort!(collect(keys(paths)))
    ]
    files = [
        something(Base.project_file_manifest_path(joinpath(root, "Project.toml")), "");
        joinpath(root, "LocalPreferences.toml");
        joinpath(root, "test", "Project.toml");
        dependencies
    ]
    parts = [string(VERSION); [isfile(file) ? read(file, String) : "" for file in files]]
    return bytes2hex(sha256(join(parts, '\0')))[1:16]
end

"""
Add to `paths` each `[sources]` path package of project at `directory`, then theirs in turn: `Pkg.develop` of project
puts each one in environment Manifest. Package without Project.toml adds no more.
"""
function sources!(paths::AbstractDict{Base.UUID,String}, directory::AbstractString)::Nothing
    file = joinpath(directory, "Project.toml")
    isfile(file) || return nothing
    project = parse_toml(file)
    names = merge(
        (
            get(project, key, Dict{String,Any}())::Dict{String,Any} for
            key in ("deps", "weakdeps", "extras")
        )...,
    )
    for (name, source) in get(project, "sources", Dict{String,Any}())::Dict{String,Any}
        haskey(source, "path") || continue
        haskey(names, name) || throw(
            ConfigError(
                "$file: `[sources]` names $name, which `[deps]`, `[weakdeps]` and `[extras]` lack",
            ),
        )
        uuid, path = Base.UUID(names[name]), abspath(directory, source["path"]::String)
        get(paths, uuid, nothing) == path && continue
        paths[uuid] = path
        sources!(paths, path)
    end
    return nothing
end

"""
Directory of each package that environment of `project` develops, by uuid: Manifest `path` entries, then target,
running Corset and test `[sources]` paths, each with `[sources]` path packages it brings (`sources!`). Later entry wins,
as later `Pkg.develop` does in `build!`.
"""
function developed(project::ProjectFacts)::Dict{Base.UUID,String}
    paths = Dict{Base.UUID,String}()
    for entries in values(manifest_deps(joinpath(project.root, "Project.toml"))),
        entry in entries

        haskey(entry, "path") &&
            (paths[Base.UUID(entry["uuid"]::String)] = entry["path"]::String)
    end
    roots = [
        something(package_id(project).uuid) => realpath(project.root);
        something(Base.PkgId(Base.moduleroot(@__MODULE__)).uuid) => realpath(corset_root())
    ]
    append!(
        roots,
        Pair{Base.UUID,String}[
            something(spec.uuid) => something(spec.path) for
            spec in test_specs(project) if !isnothing(spec.path)
        ],
    )
    for (uuid, path) in roots
        paths[uuid] = path
        sources!(paths, path)
    end
    return paths
end

"""
Write into `env` copy of built environment `built`, each Manifest `path` set to entry of `paths` for its uuid. Copy
drops `[sources]` of Project.toml: Base loading reads Manifest paths only, and `[sources]` would name directory of
project, which keys analysis cache apart. Path entry of package `paths` lacks is error: cache key covers each one.
"""
function relocate!(
    env::AbstractString,
    built::AbstractString,
    paths::AbstractDict{Base.UUID,<:AbstractString},
)::Nothing
    foreach(name -> cp(joinpath(built, name), joinpath(env, name)), readdir(built))
    project, manifest = parse_toml(joinpath(env, "Project.toml")),
    parse_toml(joinpath(env, "Manifest.toml"))
    delete!(project, "sources")
    for (name, entries) in manifest["deps"], entry in entries
        haskey(entry, "path") || continue
        uuid = Base.UUID(entry["uuid"])
        haskey(paths, uuid) || error(
            "environment $built develops $name, which project no longer develops by path",
        )
        entry["path"] = paths[uuid]
    end
    open(io -> TOML.print(io, project), joinpath(env, "Project.toml"), "w")
    open(io -> TOML.print(io, manifest), joinpath(env, "Manifest.toml"), "w")
    return nothing
end

"""
Package sets relaunch may move off target Manifest version, in order tried: none, then Corset direct dependencies,
then every package this process loaded. Corset loads its dependencies at start, so last set holds its dependency closure.
"""
function unpin_tiers()::Vector{Set{Base.UUID}}
    direct = Set{Base.UUID}(
        Base.UUID(uuid) for
        uuid in values(parse_toml(joinpath(corset_root(), "Project.toml"))["deps"])
    )
    loaded = Set{Base.UUID}(
        id.uuid for id in keys(Base.loaded_modules) if !isnothing(id.uuid)
    )
    return [Set{Base.UUID}(), direct, union(direct, loaded)]
end

"""Uuids of Manifest entries `deps` that `free` holds."""
freed(
    deps::AbstractDict{<:AbstractString,Any}, free::AbstractSet{Base.UUID}
)::Set{Base.UUID} = Set{Base.UUID}(
    uuid for entries in values(deps) for entry in entries for
    uuid in (Base.UUID(entry["uuid"]),) if uuid in free
)

"""
Write Project.toml and Manifest.toml of `env` from target Manifest entries `deps`. Project.toml lists each versioned entry
outside `free` as direct dependency, so `PRESERVE_DIRECT` keeps its version. Name with two entries stays unlisted.
"""
function write_env!(
    env::AbstractString,
    preferences::AbstractDict{<:AbstractString,Any},
    deps::AbstractDict{<:AbstractString,Any},
    free::AbstractSet{Base.UUID},
)::Nothing
    kept = Dict{String,Any}(
        name => only(entries)["uuid"] for (name, entries) in deps if length(entries) == 1 &&
            haskey(only(entries), "version") &&
            Base.UUID(only(entries)["uuid"]) ∉ free
    )
    open(
        io -> TOML.print(io, Dict("preferences" => preferences, "deps" => kept)),
        joinpath(env, "Project.toml"),
        "w",
    )
    open(
        io -> TOML.print(io, Dict("manifest_format" => "2.0", "deps" => deps)),
        joinpath(env, "Manifest.toml"),
        "w",
    )
    return nothing
end

"""Versions that Manifest entries `used` give packages of `pinned` in place of pinned version: name, pinned, used; sorted."""
function moves(
    pinned::AbstractDict{<:AbstractString,Any}, used::AbstractDict{<:AbstractString,Any}
)::Vector{Tuple{String,String,String}}
    versions = Dict(
        entry["uuid"] => entry["version"] for entries in values(used) for
        entry in entries if haskey(entry, "version")
    )
    moved = [
        (name, entry["version"], get(versions, entry["uuid"], entry["version"])) for
        (name, entries) in pinned for entry in entries if haskey(entry, "version")
    ]
    return sort!(filter(((_, from, to),) -> from != to, moved))
end

"""
Pkg preserve level of build attempt that frees `uuids` of target Manifest entries `deps`. Without Manifest nothing is
pinned: resolver may move version that `develop` picked before test dependencies joined.
"""
preserve_level(
    deps::AbstractDict{<:AbstractString,Any}, uuids::AbstractSet{Base.UUID}
)::Pkg.PreserveLevel =
    if isempty(deps)
        Pkg.PRESERVE_TIERED
    elseif isempty(uuids)
        Pkg.PRESERVE_ALL
    else
        Pkg.PRESERVE_DIRECT
    end

"""
Build temporary environment for package of `project` in empty directory `env`; return Manifest versions it moved.
Each set of `tiers` frees its packages; first set that resolves wins. Set that frees no new Manifest entry is skipped.
"""
function build!(
    env::AbstractString,
    project::ProjectFacts,
    tiers::AbstractVector{<:AbstractSet{Base.UUID}},
)::Vector{Tuple{String,String,String}}
    root = project.root
    preferences = get(
        parse_toml(joinpath(root, "Project.toml")), "preferences", Dict{String,Any}()
    )::Dict{String,Any}
    deps = manifest_deps(joinpath(root, "Project.toml"))
    local_preferences = joinpath(root, "LocalPreferences.toml")
    isfile(local_preferences) &&
        cp(local_preferences, joinpath(env, "LocalPreferences.toml"))
    develop = [
        Pkg.PackageSpec(; path) for
        path in unique!([realpath(root), realpath(corset_root())])
    ]
    tests = test_specs(project)
    local_tests, registered = filter(spec -> !isnothing(spec.path), tests),
    filter(spec -> isnothing(spec.path), tests)
    failures, tried = Exception[], Set{Set{Base.UUID}}()
    for free in tiers
        uuids = freed(deps, free)
        uuids in tried && continue
        push!(tried, uuids)
        write_env!(env, preferences, deps, uuids)
        preserve = preserve_level(deps, uuids)
        try
            # Each run builds package images before relaunch (`build_images`). Pkg's task-local switch leaves process environment alone.
            # Barriers: method that target adds (`promote_rule`) invalidates Pkg internals, and would take caller too.
            @with Pkg._autoprecompilation_enabled_scoped => false Pkg.activate(env) do
                Base.inferencebarrier(Pkg.develop)(develop; preserve, io=devnull)
                isempty(local_tests) ||
                    Base.inferencebarrier(Pkg.develop)(local_tests; preserve, io=devnull)
                isempty(registered) ||
                    Base.inferencebarrier(Pkg.add)(registered; preserve, io=devnull)
            end
            return moves(deps, manifest_deps(joinpath(env, "Project.toml")))
        catch error
            error isa Pkg.Types.PkgError || error isa Pkg.Resolve.ResolverError || rethrow()
            push!(failures, error)
        end
    end
    throw(
        ConfigError(
            "cannot build environment for $(project.name) from its Manifest, even with Corset dependencies moved: $(sprint(showerror, last(failures)))",
        ),
    )
end

"""
Seconds after which lock of dead process on this host counts as stale. Live holder refreshes lock every half of this;
lock of live or other-host process goes stale only after 5 times this.
"""
const LOCK_STALE_SECONDS = 30

"""Run `body` under pidfile lock at `path`. Stale lock clears at once; lock of live run is waited for."""
function locked(body::Function, path::String)::Nothing
    pidlock = try
        mkpidlock(path; stale_age=LOCK_STALE_SECONDS, wait=false)
    catch error
        error isa PidlockedError || rethrow()
        # Waiting attempt checks staleness only after it waits `stale_age` seconds.
        mkpidlock(path; stale_age=LOCK_STALE_SECONDS)
    end
    try
        body()
    finally
        close(pidlock)
    end
    return nothing
end

"""Name of first Manifest entry of environment `env` whose source no depot holds, or `nothing`."""
function missing_package(env::AbstractString)::Union{Nothing,String}
    for (name, entries) in manifest_deps(joinpath(env, "Project.toml")), entry in entries
        haskey(entry, "git-tree-sha1") || continue
        ispath(
            Pkg.Operations.find_installed(
                name, Base.UUID(entry["uuid"]), Base.SHA1(entry["git-tree-sha1"])
            ),
        ) || return name
    end
    return nothing
end

"""Days without use after which cached environment goes. Its logged Manifest keeps its packages from `Pkg.gc` until then."""
const ENVIRONMENT_DAYS = 30

"""Stamp file in cached environment; each use touches it."""
const USED = "used"

"""Remove each entry of environment cache `cache` unused for `ENVIRONMENT_DAYS`, except environment other run holds."""
function evict_environments!(cache::AbstractString)::Nothing
    cutoff = time() - ENVIRONMENT_DAYS * 24 * 60 * 60
    # Environment without stamp counts from build, when directory got its files.
    unused(env::AbstractString)::Bool =
        isdir(env) && max(mtime(env), mtime(joinpath(env, USED))) < cutoff
    for env in filter(unused, readdir(cache; join=true))
        pidlock = try
            mkpidlock("$env.pid"; stale_age=LOCK_STALE_SECONDS, wait=false)
        catch error
            error isa PidlockedError || rethrow()
            continue
        end
        # Other run may have used `env` before lock.
        try
            unused(env) && rm(env; recursive=true)
        finally
            close(pidlock)
        end
    end
    return nothing
end

"""Build environment for package of `project` in staging directory, then move it to `env`, with notes to `err`."""
function build_cached!(env::AbstractString, project::ProjectFacts, err::IO)::Nothing
    println(err, "corset: building environment for $(project.name); later runs reuse it")
    # Relaunched process writes to same stream; note must come first.
    flush(err)
    mktempdir(dirname(env)) do staging
        for (name, from, to) in build!(staging, project, unpin_tiers())
            println(
                err,
                "corset: Manifest pins $name $from; environment uses $to, which Corset needs",
            )
        end
        flush(err)
        mv(staging, env)
    end
    return nothing
end

"""
Cached temporary environment for package of `project`; build it first when missing, with note to `err`. `use` reads it
under lock: rebuild of other run cannot remove it meanwhile. `Pkg.gc` deletes each package that no logged Manifest
names, so each use logs Manifest of `env`, and lost package rebuilds `env`. Each use marks `env` used; each build
evicts unused environments (`evict_environments!`).
"""
function environment(use::Function, project::ProjectFacts, err::IO)::String
    # Pkg cannot develop package without uuid: fail before build with clear error.
    id = package_id(project)
    cache = get_scratch!(Base.moduleroot(@__MODULE__), "environments")
    env = joinpath(cache, cache_key(project))
    locked("$env.pid") do
        lost = isdir(env) ? missing_package(env) : nothing
        isnothing(lost) || (
            println(
                err, "corset: environment for $(id.name) lost package $lost to `Pkg.gc`"
            );
            rm(env; recursive=true)
        )
        isdir(env) || (build_cached!(env, project, err); evict_environments!(cache))
        # Build logged Manifest under staging path only.
        Pkg.Types.write_env_usage(joinpath(env, "Manifest.toml"), "manifest_usage.toml")
        touch(joinpath(env, USED))
        use(env)
    end
    return env
end

"""
Environment relaunched process runs in: new temporary copy of cached environment of `project` (`environment`), its paths
pointing at directories of this run (`relocate!`). Copy goes when process exits.
"""
function relocated(project::ProjectFacts, err::IO)::String
    env = mktempdir()
    environment(cached -> relocate!(env, cached, developed(project)), project, err)
    return env
end

"""
Command `julia` with coverage and allocation tracking off. `Base.julia_cmd()` copies both flags from running process;
later flag wins, so relaunched process writes no `.cov` or `.mem` files into trees that cache key hashes.
"""
untracked(julia::Base.AbstractCmd)::Cmd = `$julia --code-coverage=none --track-allocation=none`

"""
Command `julia` with heap size hint `hint` in bytes; zero adds none. `Base.julia_cmd()` copies no hint from running
process, so relaunched process would grow heap past size its user asked for.
"""
hinted(julia::Cmd, hint::Integer)::Cmd =
    iszero(hint) ? julia : `$julia --heap-size-hint=$hint`

"""Most glibc malloc arenas of relaunched process: default gives each thread own arena, which keeps memory it frees."""
const ARENAS = 2

"""Command with glibc malloc arenas capped at `ARENAS`, unless `environment` sets cap (`MALLOC_ARENA_MAX`)."""
capped(command::Cmd, environment::AbstractDict{<:AbstractString,<:AbstractString})::Cmd =
    haskey(environment, "MALLOC_ARENA_MAX") ? command :
    addenv(command, "MALLOC_ARENA_MAX" => string(ARENAS))

"""
Thread counts (default, interactive) of running process when its user set them with `-t` or `JULIA_NUM_THREADS`;
`nothing` when process took Julia's default of one thread.
"""
requested_threads()::Union{Nothing,Tuple{Int,Int}} =
    Base.JLOptions().nthreads == 0 && !haskey(ENV, "JULIA_NUM_THREADS") ? nothing :
    (Threads.nthreads(:default), Threads.nthreads(:interactive))

"""
Command `julia` on thread `counts`, or on all cores for `nothing`, as Cargo does. `Base.julia_cmd()` copies no thread
count, so child would run one thread.
"""
threaded(julia::Base.AbstractCmd, counts::Union{Nothing,Tuple{Integer,Integer}})::Cmd =
    isnothing(counts) ? `$julia --threads=auto` :
    `$julia --threads=$(counts[1]),$(counts[2])`

"""
Finished Julia process that ran command line `args` again with cache directory `cache` and crash `journal` directory,
loading only from `env` and `@stdlib`, under heap size hint of running process, with malloc arenas `capped`. Task metrics are on
from start, so root task has running time (`Timings.timed`).
"""
function relaunch(
    env::AbstractString,
    args::AbstractVector{<:AbstractString},
    cache::Union{Nothing,AbstractString},
    journal::AbstractString,
    out::IO,
    err::IO,
)::Base.Process
    julia = hinted(untracked(Base.julia_cmd()), Base.JLOptions().heap_size_hint)
    command = `$(threaded(julia, requested_threads())) --startup-file=no --task-metrics=yes --project=$env -e $(child(cache, journal)) -- $args`
    return run(
        pipeline(
            ignorestatus(addenv(capped(command, ENV), "JULIA_LOAD_PATH" => LOAD_PATH));
            stdout=out,
            stderr=err,
        ),
    )
end

"""
Julia code that precompiles packages `ids`, workers under heap size hint `hint` in bytes (zero: none); precompile
error stays for later load to report.
"""
function precompile_script(ids::AbstractVector{Base.PkgId}, hint::Integer)::String
    # `show` of `PkgId` does not parse, so spell constructor.
    requested = join(
        ("Base.PkgId(Base.UUID(\"$(id.uuid)\"), $(repr(id.name)))" for id in ids), ", "
    )
    flags = iszero(hint) ? "``" : "`--heap-size-hint=$hint`"
    return "try Base.Precompilation.precompilepkgs(Base.PkgId[$requested]; configs = $flags => Base.CacheFlags()) catch error; error isa Base.Precompilation.PkgPrecompileError || rethrow() end"
end

"""
Build stale package images of what relaunched process in `env` loads for `project`: package, Corset and extension
triggers. Relaunched process would build them itself, but there Corset dependencies invalidate Julia's precompile
driver, which compiles again for seconds. Package precompile error stays for relaunched process to report; other
failure throws with exit code and signal. Build process and its precompile workers keep heap size hint of running process.
"""
function build_images(env::AbstractString, project::ProjectFacts, err::IO)::Nothing
    ids = unique!(
        [
            package_id(project);
            Base.PkgId(Base.moduleroot(@__MODULE__));
            [trigger for extension in project.extensions for trigger in extension.triggers]
        ],
    )
    hint = Base.JLOptions().heap_size_hint
    command = `$(hinted(untracked(Base.julia_cmd()), hint)) --startup-file=no --project=$env -e $(precompile_script(ids, hint))`
    # `ProcessFailedException` text holds whole child environment, secrets too: check status here.
    process = run(
        pipeline(
            ignorestatus(addenv(command, "JULIA_LOAD_PATH" => LOAD_PATH));
            stdout=err,
            stderr=err,
        ),
    )
    success(process) || error(
        "package image build failed: exit code $(process.exitcode), signal $(process.termsignal)",
    )
    return nothing
end

"""Most crashes one run survives; each costs one more package load."""
const CRASHES = 32

"""
Last relaunched process of run `relaunch` starts: process that native abort kills during inference runs again, and
journal makes that run skip crashed inference. Crash beside other inferences makes next run infer each of them alone.
Prints note per crash to `err`; throws after `limit` crashes. Journal directory stays when note names its crash log.
Julia exception never reruns.
"""
function supervise(
    env::AbstractString,
    args::AbstractVector{<:AbstractString},
    cache::Union{Nothing,AbstractString},
    out::IO,
    err::IO,
    limit::Integer,
)::Base.Process
    journal = mktempdir(
        get_scratch!(Base.moduleroot(@__MODULE__), "crashes"); cleanup=false
    )
    for crashes in 0:limit
        before = length(records(journal))
        process = relaunch(env, args, cache, journal, out, err)
        crash =
            process.termsignal == 0 ? PlainRecord[] :
            unfinished(records(journal)[(before + 1):end])
        if isempty(crash)
            crashes == 0 && rm(journal; recursive=true)
            return process
        end
        if last(crash).alone
            println(
                err,
                "corset: Julia crashed inferring ",
                last(crash).label,
                "; running again without it (blind spot). Report: ",
                log_file(journal),
            )
        else
            println(
                err,
                "corset: Julia crashed during ",
                length(crash),
                " inferences at once; running each alone. Report: ",
                log_file(journal),
            )
        end
        # Relaunched process writes to same stream; note must come first. File stderr buffers until flush.
        flush(err)
    end
    error(
        "relaunched process crashed $(limit + 1) times, over limit $limit; reports in $(log_file(journal))",
    )
end

end
