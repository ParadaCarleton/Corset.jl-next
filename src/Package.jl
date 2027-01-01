"""
`package` stage: load target package into this process; collect package modules, public values, method sites and struct sites.

Environment must load package from its root (`Base.locate_package`); other environment is config error.
Load that throws becomes `load-error` finding, as `parse-error`.
Each extension whose triggers environment can load gets them loaded; extension that throws gets `load-error` finding.
Package that session loaded before run, then edited (or changed at REPL), loads as copy of its current text.
"""
module Package

using ConcreteStructs: @concrete
using ..Facts:
    Facts,
    JS,
    tuple_parameters,
    tie_order,
    signature_text,
    lowered_value,
    ArgumentUse,
    FieldName,
    field_issues,
    struct_growth,
    written_fields,
    PackageFacts,
    ProjectFacts,
    MethodSite,
    StructSite,
    SyntaxFile,
    SyntaxNode,
    Finding,
    PlainFinding,
    Label,
    Span,
    Precision,
    Confidence,
    BlindSpot
using ..Config: ConfigError, parse_toml
using ..Discovery: Discovery, Sources

"""Rule name load failures report under."""
const LOAD_ERROR = Symbol("load-error")

"""Level source load errors name; they always have level `deny`."""
const LOAD_SOURCE = "load check, always on"

"""Package identity of `project`; project without valid uuid is config error, since Julia loads package by uuid."""
function package_id(project::ProjectFacts)::Base.PkgId
    isnothing(project.uuid) &&
        throw(ConfigError("package $(project.name) needs valid uuid in Project.toml"))
    return Base.PkgId(project.uuid, project.name)
end

"""Package `id` loaded from `entry`; environment that loads package from other file is config error."""
function load_module(id::Base.PkgId, entry::AbstractString)::Module
    located = Base.locate_package(id)
    if isnothing(located) || realpath(located) != realpath(entry)
        where =
            isnothing(located) ? "cannot load $(id.name)" : "loads $(id.name) from $located"
        throw(
            ConfigError("environment $where; run Corset in environment that loads $entry")
        )
    end
    return Base.require(id)
end

"""`module` and its submodules defined inside it, depth first; root first."""
function module_tree(mod::Module)::Vector{Module}
    found = [mod]
    for name in names(mod; all=true)
        isdefined(mod, name) || continue
        inner = getglobal(mod, name)
        inner isa Module &&
            inner !== mod &&
            parentmodule(inner) === mod &&
            append!(found, module_tree(inner))
    end
    return found
end

"""Package modules of loaded `root` module: its module tree, then trees of loaded extensions of `project`."""
function package_modules(root::Module, project::ProjectFacts)::Vector{Module}
    loaded = filter(
        !isnothing,
        [
            Base.get_extension(root, Symbol(extension.name)) for
            extension in project.extensions
        ],
    )
    return reduce(vcat, map(module_tree, loaded); init=module_tree(root))
end

"""
Loaded root modules whose file is in `entries`: package `root` for its module file, extensions for theirs. Run of
other file checks its include closure only.
"""
function entry_modules(
    root::Module, project::ProjectFacts, entries::AbstractVector{<:AbstractString}
)::Vector{Module}
    loaded = (
        Base.get_extension(root, Symbol(extension.name)) for
        extension in project.extensions if extension.file in entries
    )
    extensions = Module[mod for mod in loaded if mod isa Module]
    return project.entry in entries ? Module[root; extensions] : extensions
end

"""
Source files Julia included to load package `roots`, read from header of each precompile cache, as Revise reads them.
Root loaded without cache adds none.
"""
function included_files(roots::AbstractVector{Module})::Vector{String}
    caches = [
        get(Base.PkgOrigin, Base.pkgorigins, Base.PkgId(root)).cachepath for root in roots
    ]
    return reduce(
        vcat, [cache_sources(cache) for cache in caches if cache isa String]; init=String[]
    )
end

"""Files whose text precompile cache at `path` holds: files Julia included, without `include_dependency` files."""
function cache_sources(path::String)::Vector{String}
    _, (_, sources, _) = Base.parse_cache_header(path)
    return [include.filename for include in sources]
end

"""
Values public names reach: names root module, first of package `modules`, exports or declares `public`, then public
names of package submodules those names reach.
"""
function public_values(modules::AbstractVector{Module})::Base.IdSet{Any}
    package, queue = Set(modules), [first(modules)]
    reached, found = Set(queue), Base.IdSet{Any}()
    while !isempty(queue)
        mod = pop!(queue)
        for name in names(mod)
            isdefined(mod, name) || continue
            binding = getglobal(mod, name)
            push!(found, binding)
            if binding isa Module && binding in package && !(binding in reached)
                push!(reached, binding)
                push!(queue, binding)
            end
        end
    end
    return found
end

"""Whether Julia generated `method`: closure, keyword body or keyword sorter. Signatures there repeat user methods."""
function generated(method::Method)::Bool
    # Keyword body alone has keyword slots; inner constructor body has name `_`.
    (startswith(string(method.name), '#') || method.nkw > 0) && return true
    signature = Base.unwrap_unionall(method.sig)
    return !isempty(signature.parameters) && signature.parameters[1] === typeof(Core.kwcall)
end

"""Name `text` spells, without module qualifier, quote or parentheses: `==` for `Base.:(==)`."""
unqualified(text::AbstractString)::String =
    strip(lstrip(last(split(text, '.')), ':'), ['(', ')'])

"""Function name definition `node` writes, without module qualifier, quote or parentheses: `==` for `Base.:(==)(a, b) = …`."""
defined_name(file::SyntaxFile, node::SyntaxNode)::String =
    unqualified(Facts.source(file, Facts.definition_name(node)))

"""Line index of one file: function definition nodes by line where they start. File holds line starts."""
@concrete struct Lines
    definitions <:
    AbstractDict{<:Integer,<:AbstractVector{<:JS.TreeNode{<:JS.AbstractSyntaxData}}}
end

function Lines(file::SyntaxFile)::Lines
    starts = file.starts
    definitions = Dict{Int,Vector{SyntaxNode}}()
    for node in Facts.forms(file, "function")
        push!(
            get!(
                definitions,
                searchsortedlast(starts, first(Facts.trimmed_bytes(file.text, node))),
                SyntaxNode[],
            ),
            node,
        )
    end
    return Lines(definitions)
end

"""Name `method` has in source: `f` for keyword body `#f#3` Julia makes from `f`; Julia name otherwise."""
function source_name(method::Method)::String
    name = string(method.name)
    body = match(r"^#([^#]+)#\d+$", name)
    return isnothing(body) ? name : body[1]
end

"""
Whether definition `node` declares at least as many arguments as `method` takes. Macro can add arguments at definition
line: DynamicPPL `@model f(x)` also defines `f(__model__, __varinfo__, x)`.
"""
function fits(node::SyntaxNode, method::Method)::Bool
    parts = Facts.signature(node)
    isnothing(parts) && return true
    declared = 0
    for part in parts.arguments
        # Keyword body `#f#3` takes keywords and function itself before positional arguments.
        keywords = Facts.kind_name(part) == "parameters"
        declared +=
            keywords ?
            (
                source_name(method) == string(method.name) ? 0 :
                length(Facts.children_of(part)) + 1
            ) : 1
    end
    return declared >= Facts.source_arguments(method)
end

"""
Type of every site in files of type `F`, with and without definition node. Lists name it: inference gives `Any` for
empty list when file type is abstract.
"""
function site_type(::Type{F})::Type{<:MethodSite} where {F<:SyntaxFile}
    return MethodSite{F,Union{Nothing,SyntaxNode}}
end

"""
Site of type `S` (`site_type`) for `method` in `file`: exact when one definition of its source name and fitting arity
(`fits`) starts on method line, line precision otherwise.
"""
function method_site(
    ::Type{S}, method::Method, file::SyntaxFile, lines::Lines
)::S where {S<:MethodSite}
    candidates = filter(
        node -> defined_name(file, node) == source_name(method) && fits(node, method),
        get(lines.definitions, method.line, SyntaxNode[]),
    )
    length(candidates) == 1 &&
        return S(method, file, only(candidates), Facts.span(file, only(candidates)))
    start = file.starts[method.line]
    return S(method, file, nothing, Span(file.path, start, start, Precision.line))
end

"""
Keyword body that wrapper `method` calls, or `nothing` for method without keywords. Lowering ends wrapper with call
`body(keywords..., function, arguments...)`; wrapper for omitted positional default (`f(a) = f(a, 1)`) calls its own
function instead. Body method alone has keyword slots (`nkw`).

Plain method that overwrites wrapper (`f(x; k) = …; f(x) = …`) keeps keyword names of old sorter (`Base.kwarg_decl`),
but calls no body: `nothing`. `method-overwrite` reports that definition. Tests in `keyword bodies` pin lowering shapes.
"""
function keyword_body(method::Method)::Union{Nothing,Method}
    keywords = Base.kwarg_decl(method)
    isempty(keywords) && return nothing
    code = Base.uncompressed_ast(method).code
    call = length(code) >= 2 ? code[end - 1] : nothing
    Meta.isexpr(call, :call) || return nothing
    # Slurped positional arguments forward through `Core._apply_iterate(iterate, body, …)`.
    operand =
        lowered_value(code, call.args[1]) === Core._apply_iterate ? call.args[3] :
        call.args[1]
    # Wrapper for omitted positional default calls own function through first slot: `(_1)(_2, 1)`.
    operand == Core.SlotNumber(1) && return nothing
    # Inner constructor body is closure instance in quote.
    statement = operand isa Core.SSAValue ? code[operand.id] : operand
    callee = statement isa QuoteNode ? statement.value : lowered_value(code, operand)
    callee isa Base.rewrap_unionall(Facts.tuple_parameters(method.sig)[1], method.sig) &&
        return nothing
    count = length(keywords) + length(Facts.tuple_parameters(method.sig)) + 1
    bodies =
        isnothing(callee) ? Method[] :
        [
            body for body in methods(callee) if
            body.nkw > 0 && length(Facts.tuple_parameters(body.sig)) == count
        ]
    length(bodies) <= 1 || error(
        "keyword method $method calls $(length(bodies)) keyword bodies of $count arguments",
    )
    return isempty(bodies) ? nothing : only(bodies)
end

"""Sites of keyword bodies of method `sites`: each body at site of its wrapper, since both come from one definition."""
keyword_body_sites(sites::AbstractVector{<:MethodSite})::Vector{<:MethodSite} = unique!(
    site -> site.method,
    eltype(sites)[
        eltype(sites)(body, site.file, site.node, site.span) for site in sites for
        body in (keyword_body(site.method),) if !isnothing(body)
    ],
)

"""Methods of package `modules`, generated methods (closures, keyword bodies) included."""
function module_methods(modules::AbstractVector{Module})::Vector{Method}
    package = Set(modules)
    methods = Method[]
    Base.visit(Core.methodtable) do method
        method.module in package && push!(methods, method)
    end
    return methods
end

"""Sites of `methods` (`module_methods`) in `files`, sorted by file and position; generated methods left out."""
function method_sites(
    methods::AbstractVector{Method}, files::AbstractVector{<:SyntaxFile}
)::Vector{<:MethodSite}
    by_path = Dict(file.path => file for file in files)
    lines = Dict(file.path => Lines(file) for file in files)
    written = filter(methods) do method
        file = get(by_path, string(method.file), nothing)
        return !generated(method) && !isnothing(file) && method.line <= length(file.starts)
    end
    Site = site_type(eltype(files))
    sites = Site[
        method_site(Site, method, by_path[string(method.file)], lines[string(method.file)])
        for method in written
    ]
    # Printed signature orders methods of one definition.
    return tie_order(
        sites,
        site -> (site.span.file, site.span.first_byte),
        site -> signature_text(site.method),
    )
end

"""Type name of struct that constructor `method` builds; `nothing` for other method."""
function constructed(method::Method)::Union{Nothing,Core.TypeName}
    callee = Base.unwrap_unionall(Facts.tuple_parameters(method.sig)[1])
    Base.isType(callee) || return nothing
    target = Base.unwrap_unionall(callee.parameters[1])
    return target isa DataType ? target.name : nothing
end

"""Struct types named `name` that package `modules` define."""
function named_structs(modules::AbstractVector{Module}, name::Symbol)::Vector{Type}
    found = Type[]
    for mod in modules
        isdefined(mod, name) || continue
        body = Base.unwrap_unionall(getglobal(mod, name))
        body isa DataType &&
            isstructtype(body) &&
            parentmodule(body) === mod &&
            body.name.name === name &&
            push!(found, body.name.wrapper)
    end
    return found
end

"""
Sites of structs that constructor method `sites` tie to `struct` forms in `files`.
Default constructors start on first field line, or on struct line for struct without fields; inner constructors start
in body. So constructor of same name that starts between line start of form and its end builds its type.
Macro that builds struct (`@concrete struct`) gives constructors its own file; then sole struct of that name in
package `modules` ties.
"""
function struct_sites(
    sites::AbstractVector{<:MethodSite},
    files::AbstractVector{<:SyntaxFile},
    modules::AbstractVector{Module},
)::Vector{<:StructSite}
    built = Dict{String,Vector{Tuple{Int,Core.TypeName}}}()
    for site in sites
        name = constructed(site.method)
        isnothing(name) || push!(
            get!(built, site.span.file, Tuple{Int,Core.TypeName}[]),
            (site.span.first_byte, name),
        )
    end
    # Untied form keeps its slot, so sites stay in file order: stand-in order decides which signatures fit `LIMIT`.
    found, untied = Union{Nothing,Facts.PlainStructSite}[],
    @NamedTuple{slot::Int, file::SyntaxFile, node::SyntaxNode, name::Symbol}[]
    for file in files
        starts, constructors = file.starts,
        get(built, file.path, Tuple{Int,Core.TypeName}[])
        for node in Facts.forms(file, "struct")
            bytes = Facts.trimmed_bytes(file.text, node)
            lines, name = starts[searchsortedlast(starts, first(bytes))]:last(bytes),
            Symbol(Facts.source(file, Facts.definition_name(node)))
            index = findfirst(
                ((byte, type),) -> byte in lines && type.name === name, constructors
            )
            push!(
                found,
                isnothing(index) ? nothing :
                StructSite(last(constructors[index]).wrapper, file, node),
            )
            isnothing(index) && push!(untied, (; slot=length(found), file, node, name))
        end
    end
    # Identity set: hash `Set` compiles `hash` and `setindex!` once per struct type.
    tied = Base.IdSet{Any}(site.type for site in found if !isnothing(site))
    for form in untied
        named = filter(type -> !(type in tied), named_structs(modules, form.name))
        length(named) == 1 &&
            (found[form.slot] = StructSite(only(named), form.file, form.node))
    end
    return Facts.PlainStructSite[site for site in found if !isnothing(site)]
end

"""
Pairs (earlier, later) of `sites` where later definition replaced earlier one with same signature.
Julia keeps replaced method in method table with `dispatch_status` 0 and numbers definitions by `primary_world`.
"""
function overwrites(
    sites::AbstractVector{<:MethodSite}
)::Vector{<:Tuple{MethodSite,MethodSite}}
    ordered = sort(sites; by=site -> site.method.primary_world)
    found = NTuple{2,eltype(sites)}[]
    for (index, earlier) in enumerate(ordered)
        earlier.method.dispatch_status == 0 || continue
        later = findnext(site -> site.method.sig == earlier.method.sig, ordered, index + 1)
        isnothing(later) || push!(found, (earlier, ordered[later]))
    end
    return sort!(found; by=pair -> (last(pair).span.file, last(pair).span.first_byte))
end

"""Exception `error` holds after load wrappers (`LoadError`, `InitError`) are removed."""
function unwrapped(error::Any)::Any
    while error isa LoadError || error isa InitError
        error = error.error
    end
    return error
end

"""
Exception and backtrace from including `entry` again, into fresh anonymous module that carries uuid of package `id`.
Precompilation runs in subprocess, so its error carries no frame inside package; this load shows them.
With uuid, `using` inside resolves dependencies of `id`. `nothing` for extension: Base matches extension by
root module name, which anonymous module lacks, so `using` resolves from environment top level.
Result is `nothing` when load succeeds here.
"""
function reproduce(
    entry::AbstractString, id::Union{Nothing,Base.PkgId}
)::Union{Nothing,Tuple{Any,Vector{Base.StackTraces.StackFrame}}}
    container = Module()
    # Module form inherits container uuid, as package module inherits uuid Base sets on `__toplevel__`.
    isnothing(id) || ccall(
        :jl_set_module_uuid,
        Cvoid,
        (Any, NTuple{2,UInt64}),
        container,
        convert(NTuple{2,UInt64}, id.uuid),
    )
    return failure(() -> Base.include(container, entry))
end

"""Whether `error` is interrupt: `include` wraps it in `LoadError` once per file level."""
interrupt(error::Any)::Bool =
    error isa InterruptException || (error isa LoadError && interrupt(error.error))

"""Exception and backtrace that `work()` throws; `nothing` when it returns. Interrupt passes through."""
function failure(
    work::Function
)::Union{Nothing,Tuple{Any,Vector{Base.StackTraces.StackFrame}}}
    try
        work()
        return nothing
    catch error
        interrupt(error) && rethrow()
        return error, stacktrace(catch_backtrace())
    end
end

"""
`load-error` finding for `error` with `frames`, saying `subject` does not load and `missed` what rules missed.
Primary span: line of innermost frame in analyzed file; first line of `entry` when none, or when entry is not analyzed.
"""
function load_error(
    error::Any,
    frames::AbstractVector{Base.StackTraces.StackFrame},
    entry::AbstractString,
    files::AbstractVector{<:SyntaxFile},
    subject::AbstractString,
    missed::AbstractString,
)::Finding
    by_path = Dict(file.path => file for file in files)
    index = findfirst(frame -> haskey(by_path, string(frame.file)), frames)
    file, line =
        isnothing(index) ? (get(by_path, entry, nothing), 1) :
        (by_path[string(frames[index].file)], frames[index].line)
    starts = isnothing(file) ? [1] : file.starts
    path, start =
        isnothing(file) ? (entry, 1) : (file.path, starts[clamp(line, 1, length(starts))])
    message = String(first(split(sprint(showerror, unwrapped(error)), '\n')))
    return Finding(
        LOAD_ERROR,
        :load_error,
        Confidence.definite,
        "$subject does not load",
        Label(Span(path, start, start, Precision.line), message),
        Label{String}[],
        "Julia cannot load $subject; $missed",
        Facts.manual_fix("fix error at marked line"),
    )
end

# Copies of edited package: `Copy`, `copy_load!`, `retire!`.
include("Package/copies.jl")

"""
Outcome of package load: sources with files load included (`Discovery.resolve`), facts when root module loads,
`load-error` findings, parts rules could not see, and package copies (`copy_load!`) that `retire!` takes after run.
"""
struct Loaded{
    S<:Sources,
    F<:Union{Nothing,PackageFacts},
    E<:AbstractVector{<:Finding},
    B<:AbstractVector{<:BlindSpot},
    C<:AbstractVector{<:Copy},
}
    sources::S
    facts::F
    errors::E
    blind_spots::B
    copies::C
    function Loaded(
        sources::S, facts::F, errors::E, blind_spots::B, copies::C
    )::Loaded where {
        S<:Sources,
        F<:Union{Nothing,PackageFacts},
        E<:AbstractVector{<:Finding},
        B<:AbstractVector{<:BlindSpot},
        C<:AbstractVector{<:Copy},
    }
        # `external` stage reads entry of project; script run has neither project nor package facts.
        isnothing(facts) ||
            !isnothing(sources.project) ||
            throw(ArgumentError("package facts need project of sources"))
        return new{S,F,E,B,C}(sources, facts, errors, blind_spots, copies)
    end
end

"""Copies whose modules `loaded` took facts from: root, and extensions that loaded. Failed extension copy stays out."""
facts_copies(loaded::Loaded)::Vector{PlainCopy} =
    isnothing(loaded.facts) ? PlainCopy[] :
    filter(copied -> copied.root in loaded.facts.modules, loaded.copies)

"""
Whether every package of `triggers` loads. Julia logs error of extension they activate; failure here is trigger's own.
"""
function loads_triggers(triggers::AbstractVector{Base.PkgId})::Bool
    try
        foreach(Base.require, triggers)
        return true
    catch error
        error isa InterruptException && rethrow()
        return false
    end
end

"""
Load triggers of `extension`; extension activates once all its triggers load. Blind spot when environment cannot find or
load trigger; `nothing` once triggers load.
"""
function trigger_spot(extension::Facts.Extension)::Union{Nothing,BlindSpot}
    span = Span(extension.file, 1, 1, Precision.line)
    any(trigger -> isnothing(Base.locate_package(trigger)), extension.triggers) &&
        return BlindSpot("extension trigger not installed", span)
    return loads_triggers(extension.triggers) ? nothing :
           BlindSpot("extension trigger did not load", span)
end

"""
Findings and blind spots of extensions of `mod` in `project`, whose triggers loaded where `spots` holds `nothing`
(`trigger_spot`). Extension whose triggers did not load gives its spot; extension that throws, `load-error` finding.
"""
function load_extensions(
    mod::Module,
    project::ProjectFacts,
    files::AbstractVector{<:SyntaxFile},
    spots::AbstractVector{<:Union{Nothing,BlindSpot}},
)::Tuple{Vector{PlainFinding},Vector{BlindSpot{String}}}
    errors, blind_spots = PlainFinding[], BlindSpot{String}[]
    for (extension, spot) in zip(project.extensions, spots)
        (; name, file) = extension
        isnothing(spot) || (push!(blind_spots, something(spot)); continue)
        isnothing(Base.get_extension(mod, Symbol(name))) || continue
        # Precompile-only failure: Julia logged error, and load in anonymous module succeeds.
        error, frames = something(
            reproduce(file, nothing),
            (
                ErrorException(
                    "extension `$name` failed to precompile; Julia logged error"
                ),
                Base.StackTraces.StackFrame[],
            ),
        )
        finding = load_error(
            error, frames, file, files, "extension `$name`", "rules did not see extension"
        )
        push!(errors, finding)
        push!(blind_spots, BlindSpot("extension did not load", finding.primary.span))
    end
    return errors, blind_spots
end

"""
Blind spots for packages this process loaded at other version than target Manifest of `project` pins; each at its entry.
Relaunch moves version only when Corset needs other one; rules then read code target does not run.
"""
function moved_versions(project::ProjectFacts)::Vector{BlindSpot{String}}
    manifest = Base.project_file_manifest_path(joinpath(project.root, "Project.toml"))
    isnothing(manifest) && return BlindSpot{String}[]
    text, spots = read(manifest, String), BlindSpot{String}[]
    for (name, entries) in get(parse_toml(manifest), "deps", Dict{String,Any}())
        headers = findall("[[deps.$name]]", text)
        for (index, entry) in enumerate(entries)
            haskey(entry, "version") || continue
            loaded = get(
                Base.loaded_modules, Base.PkgId(Base.UUID(entry["uuid"]), name), nothing
            )
            (isnothing(loaded) || pkgversion(loaded) == VersionNumber(entry["version"])) &&
                continue
            # Hand-written header Pkg would not write (`[[deps."Name"]]`): point at line 1.
            header = get(headers, index, 1:1)
            push!(
                spots,
                BlindSpot(
                    "loaded version differs from Manifest",
                    Span(manifest, first(header), last(header), Precision.line),
                ),
            )
        end
    end
    return sort!(spots; by=spot -> spot.span.first_byte)
end

"""
Facts of package of `sources`, loaded in this process with extension triggers, with method sites in files of `sources`
and files load included. Precompile failure carries no frame inside package, so error comes from second load in
anonymous module (`reproduce`). Package that session loaded before this call and that can differ from its files
(`stale`) gives facts of copy of its current text (`copy_load!`); caller passes copies to `retire!` after run.
"""
function load(sources::Sources)::Loaded
    project, files = sources.project::ProjectFacts, sources.files
    entry, id = project.entry, package_id(project)
    # Copy methods of earlier run would mix with this run.
    copies_gone()
    before = haskey(Base.loaded_modules, id)
    mod = try
        load_module(id, entry)
    catch error
        error isa ConfigError && rethrow()
        frames = stacktrace(catch_backtrace())
        if error isa Base.Precompilation.PkgPrecompileError
            again = reproduce(entry, id)
            isnothing(again) || ((error, frames) = again)
        end
        finding = load_error(
            error,
            frames,
            entry,
            files,
            "package",
            "rules after `syntax` stage did not run",
        )
        return Loaded(
            sources,
            nothing,
            [finding],
            [
                BlindSpot("package did not load", finding.primary.span);
                moved_versions(project)
            ],
            PlainCopy[],
        )
    end
    spots = Union{Nothing,BlindSpot{String}}[
        trigger_spot(extension) for extension in project.extensions
    ]
    before &&
        Base.invokelatest(stale, project, mod, spots) &&
        return copy_load!(sources, spots)
    errors, blind_spots = load_extensions(mod, project, files, spots)
    # Load binds package names after this call began: `names` lists them in latest world only.
    return Base.invokelatest(
        module_loaded, mod, sources, errors, [blind_spots; moved_versions(project)]
    )::Loaded
end

"""`Loaded` of package module `mod` of `sources`: facts of its modules, with method sites in files load included."""
function module_loaded(
    mod::Module,
    sources::Sources,
    errors::AbstractVector{<:Finding},
    blind_spots::AbstractVector{<:BlindSpot},
)::Loaded
    project = sources.project::ProjectFacts
    return loaded(
        sources,
        package_modules(mod, project),
        included_files(entry_modules(mod, project, sources.entries)),
        errors,
        blind_spots,
        PlainCopy[],
    )
end

"""`Loaded` of package `modules` of `sources`: their facts, with method sites in files of `sources` and `included` files."""
function loaded(
    sources::Sources,
    modules::Vector{Module},
    included::AbstractVector{<:AbstractString},
    errors::AbstractVector{<:Finding},
    blind_spots::AbstractVector{<:BlindSpot},
    copies::AbstractVector{<:Copy},
)::Loaded
    resolved = Discovery.resolve(sources, included)
    return Loaded(
        resolved, package_facts(modules, resolved.files), errors, blind_spots, copies
    )
end

"""Functions that answer whether function takes arguments."""
const REFLECTION = Union{typeof(applicable),typeof(hasmethod),typeof(which),typeof(methods)}

"""Leading operands of splat parts `parts` of `Core._apply_iterate` call: elements of each `tuple(...)` part until other part."""
function splatted(code::AbstractVector{Any}, parts::AbstractVector{Any})::Vector{Any}
    operands = Any[]
    for part in parts
        part isa Core.SSAValue || break
        tuple = code[part.id]
        tuple isa Expr || break
        (tuple.head === :call && lowered_value(code, tuple.args[1]) === Core.tuple) || break
        append!(operands, tuple.args[2:end])
    end
    return operands
end

"""
Calls of lowered `code`: statement index, callee value, callee operand and positional operands.
Splat call `f(a, xs...)` keeps `a`.
"""
function lowered_calls(code::AbstractVector{Any})::Vector{Tuple{Int,Any,Any,Vector{Any}}}
    found = Tuple{Int,Any,Any,Vector{Any}}[]
    for (index, statement) in pairs(code)
        call = statement isa Expr && statement.head === :(=) ? statement.args[2] : statement
        call isa Expr || continue
        call.head === :call || continue
        head, operands = call.args[1], call.args[2:end]
        if lowered_value(code, head) === Core._apply_iterate && length(operands) >= 2
            head, operands = operands[2], splatted(code, operands[3:end])
        end
        push!(found, (index, lowered_value(code, head), head, operands))
    end
    return found
end

"""Type of function, type or callable object `method` belongs to: `Core.Typeof` of callee value that can run it."""
callee_type(method::Method)::Type =
    Base.rewrap_unionall(Facts.tuple_parameters(method.sig)[1], method.sig)

"""
Branch `MethodError` takes at condition `condition` of lowered `code` when it tests caught exception in slot `caught`:
`true` when condition holds, `false` when it fails, `nothing` for other condition.
"""
function method_error_branch(
    code::AbstractVector{Any}, condition::Any, caught::Any
)::Union{Nothing,Bool}
    condition isa Core.SSAValue || return nothing
    test = code[condition.id]
    test isa Expr || return nothing
    (test.head === :call && length(test.args) == 3) || return nothing
    subject = test.args[2]
    subject isa Core.SSAValue && (subject = code[subject.id])
    (subject == caught && lowered_value(code, test.args[1]) === isa) || return nothing
    type = lowered_value(code, test.args[3])
    type isa Type || return nothing
    MethodError <: type && return true
    return typeintersect(MethodError, type) === Union{} ? false : nothing
end

"""Whether lowered `statement` of `code` calls `rethrow` or `throw`."""
function throws(code::AbstractVector{Any}, statement::Any)::Bool
    call = statement isa Expr && statement.head === :(=) ? statement.args[2] : statement
    call isa Expr || return false
    return call.head === :call &&
           lowered_value(code, call.args[1]) isa Union{typeof(rethrow),typeof(throw)}
end

"""
Whether handler at `catch_dest` of `try` that statement `enter` of lowered `code` opens can finish on `MethodError`:
some path reaches its `pop_exception` or return without `rethrow`. `try`/`finally` handler always rethrows.
"""
function swallows(code::AbstractVector{Any}, enter::Integer, catch_dest::Integer)::Bool
    head = code[catch_dest]
    caught =
        head isa Expr && head.head === :(=) && head.args[2] == Expr(:the_exception) ?
        head.args[1] : nothing
    pending, seen = [catch_dest], Set{Int}()
    while !isempty(pending)
        index = pop!(pending)
        (index in seen || index > lastindex(code)) && continue
        push!(seen, index)
        statement = code[index]
        statement isa Expr &&
            statement.head === :pop_exception &&
            statement.args[1] == Core.SSAValue(enter) &&
            return true
        if statement isa Core.ReturnNode
            # Return node without value marks unreachable code.
            isdefined(statement, :val) && return true
        elseif statement isa Core.GotoNode
            push!(pending, statement.label)
        elseif statement isa Core.GotoIfNot
            # Type test of caught exception sends `MethodError` one way; other condition, both ways.
            branch = method_error_branch(code, statement.cond, caught)
            branch === false || push!(pending, index + 1)
            branch === true || push!(pending, statement.dest)
        elseif !throws(code, statement)
            push!(pending, index + 1)
        end
    end
    return false
end

"""Statements of lowered `code` inside `try` whose handler swallows `MethodError`."""
function guarded_statements(code::AbstractVector{Any})::Set{Int}
    guarded = Set{Int}()
    for (enter, statement) in pairs(code)
        statement isa Core.EnterNode || continue
        # IR marks scope without handler as `EnterNode(0)`.
        statement.catch_dest > 0 || continue
        swallows(code, enter, statement.catch_dest) &&
            union!(guarded, (enter + 1):(statement.catch_dest - 1))
    end
    return guarded
end

"""
Record that lowered `code` of `method` tests `operand` for methods: argument adds its position under callee type
`key` to `exact` (concrete `key`) or `inexact`, other operand adds its value to `found`. Return whether positions grew.
"""
function tested!(
    found::AbstractSet{Any},
    exact::AbstractDict{<:Type,<:AbstractSet{<:Integer}},
    inexact::AbstractDict{<:Type,<:AbstractSet{<:Integer}},
    key::Type,
    method::Method,
    code::AbstractVector{Any},
    operand::Any,
)::Bool
    operand isa Core.SSAValue && (operand = code[operand.id])
    # Local `target = f` stands for argument `f`.
    operand isa Core.SlotNumber &&
        operand.id > method.nargs &&
        (operand = Facts.assigned_once(code, operand))
    operand isa Core.SSAValue && (operand = code[operand.id])
    if operand isa Core.SlotNumber && 2 <= operand.id <= method.nargs
        tested = get!(Set{Int}, isconcretetype(key) ? exact : inexact, key)
        (operand.id - 1) in tested && return false
        push!(tested, operand.id - 1)
        return true
    end
    push!(found, lowered_value(code, operand))
    return false
end

"""
Argument positions call of `callee` tests for methods: reflection tests first; package methods their positions in
`exact` under `Core.Typeof(callee)`, or in `inexact` under supertype of it. Position can repeat.
"""
function tested_positions(
    callee::Any,
    exact::AbstractDict{<:Type,<:AbstractSet{<:Integer}},
    inexact::AbstractDict{<:Type,<:AbstractSet{<:Integer}},
)::Vector{Int}
    callee isa REFLECTION && return [1]
    positions = Int[]
    isnothing(callee) && return positions
    type = Core.Typeof(callee)
    haskey(exact, type) && append!(positions, exact[type])
    # Parametric callable types and constructors (`Type{T}`) match by subtype; package has few of them.
    for (key, tested) in inexact
        type <: key && append!(positions, tested)
    end
    return positions
end

"""Lowered code of each of `methods` with type of its callee (`callee_type`); generated methods pass, since they keep generator only."""
function lowered_bodies(
    methods::AbstractVector{Method}
)::Vector{Tuple{Method,Vector{Any},Type}}
    # Typed: element with `Type` field infers abstract, and `Any` callers below would invalidate.
    return Tuple{Method,Vector{Any},Type}[
        (method, Base.uncompressed_ast(method).code, callee_type(method)) for
        method in methods if isdefined(method, :source)
    ]
end

"""Body that `probed` reads: method, lowered `code`, callee type, its calls (`lowered_calls`) and `guarded` statements."""
const ProbedBody = @NamedTuple{
    method::Method,
    code::AbstractVector{Any},
    callee_type::Type,
    lowered::Vector{Tuple{Int,Any,Any,Vector{Any}}},
    guarded::Set{Int},
}

"""
Find method tests of functions, types and callable objects in lowered `bodies` (`Facts.Probes`).
Tests include reflection (`REFLECTION`) and calls inside `try` blocks with handlers for `MethodError`.
Follow tests through package method arguments. Store guarded calls to known callees in `calls`.
"""
function probed(
    bodies::AbstractVector{<:Tuple{Method,AbstractVector{Any},Type}}
)::Facts.Probes
    # Declared element type keeps `tested!` on one specialization: element type of values would follow each package.
    calls = ProbedBody[
        (
            method=method,
            code=code,
            callee_type=key,
            lowered=lowered_calls(code),
            guarded=guarded_statements(code),
        ) for (method, code, key) in bodies
    ]
    guarded_calls = Facts.GuardedCall[
        (caller=body.method, statement=index, callee=callee) for body in calls for
        (index, callee, _, _) in body.lowered if index in body.guarded && !isnothing(callee)
    ]
    found = Base.IdSet{Any}()
    # Tested argument positions by callee type; each pass costs one lookup per call, and passes end when none grows.
    exact, inexact, grown = IdDict{Type,Set{Int}}(), IdDict{Type,Set{Int}}(), true
    while grown
        grown = false
        for body in calls, (index, callee, head, operands) in body.lowered
            # Callee that names no value is argument: its callers test what they pass.
            index in body.guarded &&
                isnothing(callee) &&
                (
                    grown |= tested!(
                        found,
                        exact,
                        inexact,
                        body.callee_type,
                        body.method,
                        body.code,
                        head,
                    )
                )
            for position in tested_positions(callee, exact, inexact)
                position <= length(operands) || continue
                grown |= tested!(
                    found,
                    exact,
                    inexact,
                    body.callee_type,
                    body.method,
                    body.code,
                    operands[position],
                )
            end
        end
    end
    delete!(found, nothing)
    return (values=found, calls=guarded_calls)
end

# Argument use analysis: `argument_uses` and its lowered-code helpers.
include("Package/uses.jl")

"""Facts of loaded package `modules`, root module first, with method and struct sites in `files`."""
function package_facts(
    modules::AbstractVector{Module}, files::AbstractVector{<:SyntaxFile}
)::PackageFacts
    methods = module_methods(modules)
    sites = method_sites(methods, files)
    # Argument uses follow closures and keyword bodies, which have no site; `probed` reads site methods only.
    bodies = lowered_bodies(methods)
    sited = Base.IdSet{Method}(site.method for site in sites)
    keyword_bodies = keyword_body_sites(sites)
    # Method with two sites gives two store regions.
    for site in keyword_bodies
        site.method in sited && error("keyword body $(site.method) has site of its own")
    end
    structs = struct_sites(sites, files, modules)
    return PackageFacts(
        Base.get_world_counter(),
        modules,
        public_values(modules),
        sites,
        keyword_bodies,
        overwrites(sites),
        structs,
        field_issues(structs, Base.IdSet{Core.TypeName}()),
        struct_growth(structs, written_fields(files), modules),
        probed(filter(body -> first(body) in sited, bodies)),
        argument_uses(bodies, Set(modules)),
    )
end

end
