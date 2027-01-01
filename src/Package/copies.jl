# Package copies: current text of package that session loaded earlier, evaluated into fresh stand-in root modules, as
# Pluto evaluates notebook into fresh workspace module. Loaded package keeps running; copy methods go after check.

using ConcreteStructs: @concrete
using ..Timings: Timings

"""
Copy of package root or extension: stand-in root module `root`, files its load included (entry first), world before
its load began, and world after it `ended` (`typemax` while it runs).
"""
@concrete struct Copy
    root::Module
    files <: AbstractVector{<:AbstractString}
    world <: Integer
    ended <: Ref{<:Integer}
end

"""`Copy` with concrete type parameters, for container elements."""
const PlainCopy = Copy{Vector{String},UInt64,Base.RefValue{UInt64}}

"""
Whether loaded package or extension `id` needs copy. Missing image prevents check. Missing source, changed size or
changed CRC-32c makes image stale.
"""
function edited_since_image(id::Base.PkgId)::Bool
    origin = get(Base.pkgorigins, id, nothing)
    (isnothing(origin) || isnothing(origin.cachepath)) && return true
    header = try
        Base.parse_cache_header(origin.cachepath)
    catch failure
        (failure isa SystemError && failure.errnum == Base.Libc.ENOENT) || rethrow()
        return true
    end
    _, (_, sources, _) = header
    edited(file::AbstractString, size::Integer, hash::Integer)::Bool =
        !isfile(file) || filesize(file) != size || open(Base._crc32c, file) != hash
    return any(source -> edited(source.filename, source.fsize, source.hash), sources)
end

"""
Whether `type` names type or function of `roots` anywhere: parameter, bound where `UnionAll` declares variable,
`Vararg` element, or value parameter (`Val{Package.Fast}`) by its type.
"""
function mentions(@nospecialize(type::Any), roots::AbstractSet{Module})::Bool
    type isa UnionAll && return mentions(type.var.lb, roots) ||
           mentions(type.var.ub, roots) ||
           mentions(type.body, roots)
    type isa Union && return mentions(type.a, roots) || mentions(type.b, roots)
    type isa Core.TypeofVararg && return isdefined(type, :T) && mentions(type.T, roots)
    type isa TypeVar && return false
    type isa Module && return Base.moduleroot(type) in roots
    type isa DataType || return mentions(typeof(type), roots)
    return Base.moduleroot(type.name.module) in roots ||
           any(parameter -> mentions(parameter, roots), type.parameters)
end

"""
Whether every value of `type` names type or function of `roots`: union needs it on both sides; type variable and
`Vararg` give none. Signature keeps unbounded `Vararg` only, which matches zero arguments: Julia expands fixed one.
Copy method whose signature fails this can catch call from outside copy.
"""
function requires(@nospecialize(type::Any), roots::AbstractSet{Module})::Bool
    type isa UnionAll && return requires(type.body, roots)
    type isa Union && return requires(type.a, roots) && requires(type.b, roots)
    (type isa Core.TypeofVararg || type isa TypeVar) && return false
    type isa DataType || return requires(typeof(type), roots)
    return Base.moduleroot(type.name.module) in roots ||
           any(parameter -> requires(parameter, roots), type.parameters)
end

"""Methods that session defined at REPL in modules of `roots`, or with signature that names their types or functions."""
function repl_methods(roots::AbstractSet{Module})::Vector{Method}
    found = Method[]
    Base.visit(Core.methodtable) do method
        # Module test first: file name string allocates, and table holds every method of session.
        (Base.moduleroot(method.module) in roots || mentions(method.sig, roots)) &&
            startswith(string(method.file), "REPL[") &&
            push!(found, method)
    end
    return found
end

"""
Whether package `root` of `project`, loaded before this run, can differ from its files: edit to root or loaded extension
since load, load without image (edits cannot show), method defined at REPL, or extension whose triggers loaded
(`spots` holds `nothing`) that Julia did not activate: it threw, or it is new since load.
"""
function stale(
    project::ProjectFacts, root::Module, spots::AbstractVector{<:Union{Nothing,BlindSpot}}
)::Bool
    extensions = [
        Base.get_extension(root, Symbol(extension.name)) for
        (extension, spot) in zip(project.extensions, spots) if isnothing(spot)
    ]
    any(isnothing, extensions) && return true
    modules = Module[root; extensions]
    return any(mod -> edited_since_image(Base.PkgId(mod)), modules) ||
           !isempty(repl_methods(Base.IdSet{Module}(modules)))
end

"""Fresh root module for copy of package `id`: own parent, package UUID, absent from table of loaded packages."""
function stand_in(id::Base.PkgId)::Module
    root = ccall(:jl_new_module, Ref{Module}, (Any, Ptr{Cvoid}), Symbol(id.name), C_NULL)
    ccall(
        :jl_set_module_uuid,
        Cvoid,
        (Any, NTuple{2,UInt64}),
        root,
        convert(NTuple{2,UInt64}, id.uuid),
    )
    return root
end

"""Error Julia throws when package entry defines no module of package `name`."""
missing_module(name::Symbol)::ErrorException = ErrorException(
    "package `$name` did not define the expected module `$name`, check for typos in package module name",
)

"""
Evaluate `module` expression `form` into stand-in `root`: name must match, as Julia requires of package module.
`module` (first argument true) imports Base and defines `eval` and `include`; `baremodule` does neither.
"""
function evaluate_module!(root::Module, form::Expr)::Nothing
    standard, name, body = form.args
    name === nameof(root) || throw(missing_module(nameof(root)))
    if standard::Bool
        Core.eval(root, Expr(:using, Expr(:., :Base)))
        # Julia binds these, as `module` does: callable objects, no methods.
        Core.eval(root, Expr(:const, Expr(:(=), :eval, Core.EvalInto(root))))
        Core.eval(root, Expr(:const, Expr(:(=), :include, Base.IncludeInto(root))))
    end
    Core.eval(root, Expr(:toplevel, body.args...))
    return nothing
end

"""Spellings of `@doc` that docstring and macro call before `module` parse to."""
const DOC_MACROS = (
    GlobalRef(Core, Symbol("@doc")),
    Symbol("@doc"),
    Expr(:., :Core, QuoteNode(Symbol("@doc"))),
    Expr(:., :Base, QuoteNode(Symbol("@doc"))),
)

"""
`module` expression of documented module `form`, as `@doc` expands it in `toplevel`: docstring call ends module body, so
docstring expression runs inside module after its code.
"""
function documented_module(form::Expr, toplevel::Module)::Expr
    expanded = macroexpand(toplevel, form; recursive=false)
    (
        Meta.isexpr(expanded, :toplevel) &&
        length(expanded.args) == 1 &&
        Meta.isexpr(only(expanded.args), :module)
    ) || throw(
        ArgumentError(
            "`@doc` before module expands to other code than module; copy load cannot run it",
        ),
    )
    return only(expanded.args)
end

"""
Form that copy load evaluates for top-level `form` of package entry, in `toplevel` module that stands for
`__toplevel__`: `module`, documented or not, goes into `root` once (`defined`), and its name binds `root` there, as Julia
binds it. Other forms (`__precompile__()`) run as Julia runs them.
"""
function entry_form!(
    form::Any, root::Module, defined::Base.RefValue{Bool}, toplevel::Module
)::Any
    documented =
        Meta.isexpr(form, :macrocall) &&
        length(form.args) == 4 &&
        form.args[1] in DOC_MACROS &&
        Meta.isexpr(form.args[4], :module)
    inner = documented ? documented_module(form, toplevel) : form
    Meta.isexpr(inner, :module) || return form
    defined[] && throw(
        ArgumentError("package entry defines more than one module; copy load takes one")
    )
    defined[] = true
    return Expr(
        :toplevel,
        Expr(:call, evaluate_module!, root, QuoteNode(inner)),
        Expr(:const, Expr(:(=), nameof(root), root)),
    )
end

"""
Evaluate package `entry` file into stand-in root of `copied`, then run its `__init__` in latest world. Inner modules
run own `__init__` as they close. Include callbacks see files of other modules only; copy files go to `copied`, since
Revise would track them as package files. Load end world goes to `copied.ended`, even when load throws.
"""
function evaluate!(copied::Copy, entry::AbstractString)::Nothing
    root, defined, saved = copied.root, Ref(false), copy(Base.include_callbacks)
    function dispatch(mod::Module, path::AbstractString)::Nothing
        if Base.moduleroot(mod) === root
            push!(copied.files, path)
        else
            foreach(callback -> Base.invokelatest(callback, mod, path), saved)
        end
        return nothing
    end
    empty!(Base.include_callbacks)
    push!(Base.include_callbacks, dispatch)
    push!(copied.files, entry)
    try
        Base.ScopedValues.@with COPY_CODE => true begin
            task_local_storage(:SOURCE_PATH, entry) do
                toplevel = Module()
                Base.include_string(
                    form -> entry_form!(form, root, defined, toplevel),
                    toplevel,
                    read(entry, String),
                    entry,
                )
            end
            defined[] || throw(missing_module(nameof(root)))
            # `__init__` that includes file adds copy file too.
            Base.invokelatest(initialize, root)
        end
    finally
        # Callback that load of new dependency registered stays.
        added = filter(callback -> callback !== dispatch, Base.include_callbacks)
        empty!(Base.include_callbacks)
        append!(Base.include_callbacks, saved, added)
        copied.ended[] = Base.get_world_counter()
    end
    return nothing
end

"""Run `__init__` of stand-in `root` when it defines one, as Julia runs it after package module closes."""
function initialize(root::Module)::Nothing
    isdefined(root, :__init__) && getglobal(root, :__init__)()
    return nothing
end

"""Copy of package `id`: fresh stand-in root, no files yet, current world."""
fresh_copy(id::Base.PkgId)::Copy =
    Copy(stand_in(id), String[], Base.get_world_counter(), Ref(typemax(UInt)))

"""
Value of `work()` while table of loaded packages maps id of each copy in `copies` to that copy, as fresh process maps
package: `using` of parent binds copy, and `Base.get_extension` of copy root finds extension copy. `hold` keeps
`Base.require_lock` during `work`, so load in other task waits and never binds copy: only for `work` that runs no package
code, since Julia runs package code without that lock and package code may wait on load in other task.
"""
function with_copies(work::Function, copies::AbstractVector{<:Copy}; hold::Bool)::Any
    isempty(copies) && return work()
    # Lock is reentrant: swap and restore take it again inside.
    hold && return @lock Base.require_lock with_copies(work, copies; hold=false)
    ids = [Base.PkgId(copied.root) for copied in copies]
    replaced = @lock Base.require_lock [
        (
            previous=get(Base.loaded_modules, id, nothing);
            Base.loaded_modules[id]=copied.root;
            previous
        ) for (id, copied) in zip(ids, copies)
    ]
    try
        return work()
    finally
        @lock Base.require_lock for (id, previous) in zip(ids, replaced)
            if isnothing(previous)
                delete!(Base.loaded_modules, id)
            else
                Base.loaded_modules[id] = previous
            end
        end
    end
end

"""
Held from copy load until `retire!` of its copies. One set at a time: copy load swaps state of session (table of loaded
packages, include callbacks), and copy methods change method table that other loads read. Semaphore has no owner task,
so `retire!` can run in other task. Next holder waits for background deletion of `retire!` (`retired`).
"""
const COPIES = Base.Semaphore(1)

"""Guards `RETIRING`."""
const COPYING = ReentrantLock()

"""Task that deletes methods of copies `retire!` got last; `nothing` once `retired` waited for it."""
const RETIRING = Ref{Union{Nothing,Task}}(nothing)

"""
Whether copy code runs in this task or task it started (`evaluate!`): check it starts would wait for own copies. Task
that copy code starts keeps mark after retire.
"""
const COPY_CODE = Base.ScopedValues.ScopedValue(false)

"""Wait until no copy of other check is live: its methods are in method table this load would read."""
function copies_gone()::Nothing
    COPY_CODE[] && error(
        "check started from package copy code or task it started; check would wait for own copies, so start it from other task",
    )
    Base.acquire(COPIES)
    Base.release(COPIES)
    retired()
    return nothing
end

"""
`Loaded` of package of `sources` from copies of its current text: root, then each extension whose triggers loaded
(`spots` holds `nothing`). Copy that throws becomes `load-error` finding, as load of package does. Copies stay in result
for `retire!`; abort meanwhile retires them before it unwinds. Copy load waits while copies of other check are live, and
holds `COPIES` until `retire!` of its copies.
"""
function copy_load!(
    sources::Sources, spots::AbstractVector{<:Union{Nothing,BlindSpot}}
)::Loaded
    project, files = sources.project::ProjectFacts, sources.files
    id = package_id(project)
    copies = PlainCopy[]
    # Wait before first copy: copy world starts window whose `@eval` methods retire.
    Base.acquire(COPIES)
    try
        retired()
        root = fresh_copy(id)
        push!(copies, root)
        thrown = failure(() -> evaluate!(root, project.entry))
        if !isnothing(thrown)
            finding = load_error(
                thrown...,
                project.entry,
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
                copies,
            )
        end
        # Copy that throws holds part of extension: rules skip it, as Julia skips extension that throws.
        loads, errors, blind_spots = [root], PlainFinding[], BlindSpot{String}[]
        for (extension, spot) in zip(project.extensions, spots)
            isnothing(spot) || (push!(blind_spots, something(spot)); continue)
            copied = fresh_copy(
                Base.PkgId(Base.uuid5(id.uuid, extension.name), extension.name)
            )
            push!(copies, copied)
            thrown = with_copies(
                () -> failure(() -> evaluate!(copied, extension.file)),
                [root, copied];
                hold=false,
            )
            isnothing(thrown) && (push!(loads, copied); continue)
            finding = load_error(
                thrown...,
                extension.file,
                files,
                "extension `$(extension.name)`",
                "rules did not see extension",
            )
            push!(errors, finding)
            push!(blind_spots, BlindSpot("extension did not load", finding.primary.span))
        end
        return Base.invokelatest(
            copies_loaded,
            sources,
            loads,
            errors,
            [blind_spots; moved_versions(project)],
            copies,
        )::Loaded
    catch
        retire!(copies)
        rethrow()
    end
end

"""`Loaded` of copies `loads` of package of `sources`, in world that sees their bindings; `copies` go to `retire!`."""
function copies_loaded(
    sources::Sources,
    loads::AbstractVector{<:Copy},
    errors::AbstractVector{<:Finding},
    blind_spots::AbstractVector{<:BlindSpot},
    copies::AbstractVector{<:Copy},
)::Loaded
    modules = reduce(vcat, [module_tree(copied.root) for copied in loads])
    included = reduce(
        vcat,
        [copied.files for copied in loads if first(copied.files) in sources.entries];
        init=String[],
    )
    return loaded(sources, modules, included, errors, blind_spots, copies)
end

"""Whether `method` belongs to function or type that `roots` define: no call from outside copies reaches it."""
function owned(method::Method, roots::AbstractSet{Module})::Bool
    head = Base.unwrap_unionall(first(tuple_parameters(method.sig)))
    # Constructor `(::Type{T})(…)` belongs to `T`.
    head isa DataType &&
        head.name === Base.typename(Type) &&
        (head = Base.unwrap_unionall(only(head.parameters)))
    return head isa DataType && Base.moduleroot(head.name.module) in roots
end

"""
Wait until methods of retired copies are gone. Failure of their deletion rethrows once: task leaves `RETIRING` after
wait ends, so concurrent caller waits too.
"""
function retired()::Nothing
    task = @lock COPYING RETIRING[]
    isnothing(task) && return nothing
    try
        wait(something(task))
    finally
        # Interrupted wait leaves running task for next caller.
        @lock COPYING RETIRING[] === task &&
            istaskdone(something(task)) &&
            (RETIRING[] = nothing)
    end
    return nothing
end

"""
Methods that `copies` added to functions outside them: methods of copy modules, and methods that copy files defined in
other modules (`@eval Base`) while their copy loaded. Methods on copy functions stay out: no call from outside reaches
them. Method that Revise defines from copy file after copy load stays: in loaded package (id of copy), or later world.
"""
function copy_methods(copies::AbstractVector{<:Copy})::Vector{Method}
    roots, ids = Base.IdSet{Module}(copied.root for copied in copies),
    Set(Base.PkgId(copied.root) for copied in copies)
    loads = [
        (
            start=copied.world,
            ended=copied.ended[],
            files=Set{Symbol}(Symbol(file) for file in copied.files),
        ) for copied in copies
    ]
    during(method::Method)::Bool = any(
        load ->
            load.start < method.primary_world <= load.ended && method.file in load.files,
        loads,
    )
    found = Method[]
    Base.visit(Core.methodtable) do method
        root = Base.moduleroot(method.module)
        made = root in roots || (!(Base.PkgId(root) in ids) && during(method))
        made && !owned(method, roots) && push!(found, method)
    end
    return found
end

"""
Delete methods that `copies` added to functions outside them (`copy_methods`); deletion of copy method restores loaded
method it replaced. Method that call without package value of copies can match (`requires`) goes before return; rest go
in background task, which next load waits for (`retired`). Failure of earlier deletion rethrows after these copies go.
Call ends with release of `COPIES` that copy load took.
"""
function retire!(copies::AbstractVector{<:Copy})::Nothing
    try
        retired()
    finally
        try
            roots = Base.IdSet{Module}(copied.root for copied in copies)
            found = copy_methods(copies)
            foreach(
                Base.delete_method, filter(method -> !requires(method.sig, roots), found)
            )
            rest = filter(method -> requires(method.sig, roots), found)
            # `RETIRING` holds task before release, so next holder of `COPIES` waits for it.
            @lock COPYING RETIRING[] = Timings.spawn(
                () -> foreach(Base.delete_method, rest)
            )
        finally
            Base.release(COPIES)
        end
    end
    return nothing
end
