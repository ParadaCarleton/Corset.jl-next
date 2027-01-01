# Method store: compiler edges, package methods and names they reach, method and generator digests, store entries.

using ConcreteStructs: @concrete
using Moshi.Match: @match

"""
Package `modules`, real project `root` that store paths count from (`stored_path`), meaning of each package name
(`meanings`), their roots for store reads (`Cache.Roots`), and memos of method store work in one run: answers of `names_package!`, `method_id` of each method of
`method_index`, and digests by method id or staged key.
"""
@concrete struct StoreMemo
    modules <: AbstractSet{Module}
    root <: AbstractString
    meanings <: AbstractDict{<:AbstractString,<:AbstractString}
    roots <: AbstractDict{Base.PkgId,Module}
    named <: AbstractDict{Any,Bool}
    ids <: AbstractDict{Method,<:AbstractString}
    codes <: AbstractDict{<:AbstractString,<:AbstractString}
end

"""Store memo of `package` at project `root` that starts with id of each method of `index` (`method_index`)."""
StoreMemo(
    package::PackageFacts,
    index::AbstractDict{<:AbstractString,Method},
    root::AbstractString,
)::StoreMemo = StoreMemo(
    Set(package.modules),
    root,
    meanings(package),
    Cache.package_roots(package.modules),
    IdDict{Any,Bool}(),
    IdDict{Method,String}(method => id for (id, method) in index),
    Dict{String,String}(),
)

"""Method instance compiler edge `edge` stands for; `nothing` for other edge (binding, method-table lookup)."""
function edge_instance(@nospecialize(edge::Any))::Union{Nothing,Core.MethodInstance}
    edge isa Core.CodeInstance && (edge = edge.def)
    edge isa Core.ABIOverride && (edge = edge.def)
    return edge isa Core.MethodInstance ? edge : nothing
end

"""
Compiler edges of inference behind `edge`: those of code instance, or of Corset code instance of method instance; none
when Corset cache holds none. Edge to limited frame has none, and new inference of it would grow its type without end.
"""
function edges_of(@nospecialize(edge::Any))::Core.SimpleVector
    edge isa Core.CodeInstance && return edge.edges
    instance = edge_instance(edge)
    code = isnothing(instance) ? nothing : cached_code(instance, Base.get_world_counter())
    return isnothing(code) ? Core.svec() : code.edges
end

"""
Whether `type` names type or function of package `modules`, parameters included; `named` caches answers. Parameters
form no cycle: Julia rejects bound that names own type variable.
"""
function names_package!(
    named::AbstractDict{Any,Bool}, @nospecialize(type::Any), modules::AbstractSet{Module}
)::Bool
    haskey(named, type) && return named[type]
    answer = if type isa Union
        names_package!(named, type.a, modules) || names_package!(named, type.b, modules)
    elseif type isa UnionAll
        names_package!(named, type.body, modules)
    elseif type isa TypeVar
        names_package!(named, type.ub, modules)
    elseif type isa Core.TypeofVararg
        isdefined(type, :T) && names_package!(named, type.T, modules)
    elseif type isa DataType
        parentmodule(type) in modules || any(
            index -> names_package!(named, type.parameters[index], modules),
            1:length(type.parameters),
        )
    else
        false
    end
    named[type] = answer
    return answer
end

"""
Package methods in analyzed `files` that inference results behind compiler `edges` read, with instances of `@generated`
ones apart; then package callees and types they read (`package_callee`, `package_types!`). Call signature edge (call
with no method, `invoke`) gives callee and types too. Walk passes through package methods and through dependency
specializations that name package type (`map(f, xs)` with package `f`). `nothing` when method in `files` lies outside
`method_index` (store input `method_code` reads only those), or generated instance has signature store cannot read
back (`holds_gensym`).
"""
function dependency_methods!(
    memo::StoreMemo,
    edges::AbstractVector{Any},
    files::AbstractDict{<:AbstractString,<:SyntaxFile},
)::Union{
    Nothing,
    Tuple{
        Vector{Method},
        Vector{Core.MethodInstance},
        Set{Pair{Symbol,Core.TypeName}},
        Set{Core.TypeName},
    },
}
    found, staged, visited, stack = Method[],
    Core.MethodInstance[], Base.IdSet{Core.MethodInstance}(),
    append!(Any[], edges)
    callees, types = Set{Pair{Symbol,Core.TypeName}}(), Set{Core.TypeName}()
    while !isempty(stack)
        edge = pop!(stack)
        if edge isa Type
            add_callee!(callees, edge, memo.modules)
            package_types!(types, memo.named, edge, memo.modules)
            continue
        end
        instance = edge_instance(edge)
        (isnothing(instance) || instance in visited) && continue
        push!(visited, instance)
        add_callee!(callees, instance.specTypes, memo.modules)
        method = instance.def
        method isa Method || continue
        if haskey(files, string(method.file))
            haskey(memo.ids, method) || return nothing
            if Base.hasgenerator(method)
                holds_gensym(instance.specTypes) && return nothing
                push!(staged, instance)
            else
                push!(found, method)
            end
        else
            names_package!(memo.named, instance.specTypes, memo.modules) || continue
        end
        package_types!(types, memo.named, instance.specTypes, memo.modules)
        append!(stack, edges_of(edge))
    end
    return found, staged, callees, types
end

"""
Type name call `signature` dispatches on: `:call` with type of function or callable object, `:new` with type that
constructor (`Type{T}`) makes. Keyword call (`Core.kwcall`) names its function. `nothing` when type variable, union or
abstract type stands there: call of any name can reach method.
"""
function dispatch_name(
    @nospecialize(signature::Any)
)::Union{Nothing,Pair{Symbol,Core.TypeName}}
    body = Base.unwrap_unionall(signature)
    body isa DataType || return nothing
    (body <: Tuple && !isempty(body.parameters)) || return nothing
    callee = body.parameters[1]
    callee === typeof(Core.kwcall) &&
        length(body.parameters) >= 3 &&
        (callee = body.parameters[3])
    # Parameter can be `UnionAll` itself: `Type{Circle{T}} where T`, or bare `Circle`.
    callee = Base.unwrap_unionall(callee)
    if Base.isType(callee)
        made = Base.unwrap_unionall(callee.parameters[1])
        return made isa DataType ? :new => made.name : nothing
    end
    return callee isa DataType && !isabstracttype(callee) ? :call => callee.name : nothing
end

"""Whether method `signature` has callee (`dispatch_name`) of no package `modules`: Base code can call it, and walk sees no edge."""
function foreign_callee(@nospecialize(signature::Any), modules::AbstractSet{Module})::Bool
    callee = dispatch_name(signature)
    return isnothing(callee) || !(last(callee).module in modules)
end

"""Add callee of call `signature` (`dispatch_name`) to `callees` when package `modules` own it."""
function add_callee!(
    callees::AbstractSet{Pair{Symbol,Core.TypeName}},
    @nospecialize(signature::Any),
    modules::AbstractSet{Module},
)::Nothing
    callee = dispatch_name(signature)
    isnothing(callee) || !(last(callee).module in modules) || push!(callees, callee)
    return nothing
end

"""
Store name of `callee` (`dispatch_name`) of package `modules`: `"call M.f"` or `"new M.T"`; `nothing` for callee of
other module. Name with `#` counts: user can write one. Lowering name (`#g##0`) adds no miss: code of method using it names it.
"""
function package_callee(
    callee::Union{Nothing,Pair{Symbol,Core.TypeName}}, modules::AbstractSet{Module}
)::Union{Nothing,String}
    isnothing(callee) && return nothing
    kind, name = callee
    name.module in modules || return nothing
    return "$kind $(name.module).$(stable_name(name.module, name.singletonname))"
end

"""Whether `type` is type of function bound under its name (`typeof(f)`): it has no layout, and calls name it."""
function named_function(type::DataType)::Bool
    name = type.name
    return isdefined(name.module, name.singletonname) &&
           typeof(getglobal(name.module, name.singletonname)) === type
end

"""
Add each package type `type` names to `found`, field types of package structs included: inference reads their layout
(`type_layout`). Type of named function (`named_function`) stays out. `named` caches `names_package!` answers.
"""
function package_types!(
    found::AbstractSet{Core.TypeName},
    named::AbstractDict{Any,Bool},
    @nospecialize(type::Any),
    modules::AbstractSet{Module},
)::Nothing
    names_package!(named, type, modules) || return nothing
    if type isa Union
        package_types!(found, named, type.a, modules)
        package_types!(found, named, type.b, modules)
    elseif type isa UnionAll
        package_types!(found, named, type.body, modules)
    elseif type isa TypeVar
        package_types!(found, named, type.ub, modules)
    elseif type isa Core.TypeofVararg
        isdefined(type, :T) && package_types!(found, named, type.T, modules)
    elseif type isa DataType
        for parameter in type.parameters
            package_types!(found, named, parameter, modules)
        end
        name = type.name
        (name.module in modules && !named_function(type) && !(name in found)) ||
            return nothing
        push!(found, name)
        bare = Base.unwrap_unionall(name.wrapper)
        # Tuple type with `Vararg` has no field count (`type_layout`).
        bare isa DataType || return nothing
        (isstructtype(bare) && !isnothing(Base.datatype_fieldcount(bare))) || return nothing
        for index in 1:fieldcount(bare)
            package_types!(found, named, fieldtype(bare, index), modules)
        end
    end
    return nothing
end

"""Meaning of each package name of `callees` and `types` (`meanings`), by store name, in name order."""
function read_names(
    memo::StoreMemo,
    callees::AbstractSet{Pair{Symbol,Core.TypeName}},
    types::AbstractSet{Core.TypeName},
)::Vector{Pair{String,String}}
    labels = [
        "type $(name.module).$(stable_name(name.module, name.singletonname))" for
        name in types
    ]
    for callee in callees
        label = package_callee(callee, memo.modules)
        isnothing(label) || push!(labels, label)
    end
    return sort!([label => get(memo.meanings, label, "") for label in labels])
end

"""
Signature of each call in typed `code` of `instance`, widened. Stages look up methods for them (`package_calls`,
`reached`, failure checks), and call with many methods leaves no compiler edge. Unreached call stays out.
"""
function call_signatures(code::Core.CodeInfo, instance::Core.MethodInstance)::Vector{Any}
    parameters = CC.sptypes_from_meth_instance(instance)
    found = Any[]
    for statement in code.code
        call = statement_call(statement)
        isnothing(call) && continue
        types = Any[
            CC.widenconst(code_argextype(argument, code, parameters)) for
            argument in call.args
        ]
        # `Tuple{Union{}}` throws.
        any(type -> type === Union{}, types) || push!(found, Tuple{types...})
    end
    return found
end

"""
Whether `type` names type lowering names, parameters included: closure (`#g##0#g##1`) or keyword body (`#f#1`). Edit can
remove name, and then serialized type cannot load. Function `f` has type `#f`, but its `singletonname` is `f`.
"""
function holds_gensym(@nospecialize(type::Any))::Bool
    type isa Union && return holds_gensym(type.a) || holds_gensym(type.b)
    type isa UnionAll && return holds_gensym(type.body)
    type isa DataType || return false
    return occursin('#', string(type.name.singletonname)) ||
           any(holds_gensym, type.parameters)
end

"""
Digests of `method_id` by method and `entry_key` by method and signature: serializer takes about 44 µs per type, and
each warm check asks again for every unchanged method. Bytes of type depend on type alone outside `Main` anonymous
functions (`Serialization.should_send_whole_type`), so digest stays valid.
"""
const KEYS = Base.Lockable(IdDict{Union{Method,Tuple{Method,Type}},String}())

"""
Digest of `key` in `KEYS`, stored on first call: of method signature, or of method signature and signature of pair.
Hit builds no serializer input. Miss digests outside lock, so threads that infer waves do not wait.
"""
function memo_key!(key::Union{Method,Tuple{Method,Type}})::String
    found = lock(keys -> get(keys, key, nothing), KEYS)
    isnothing(found) || return found
    text = key isa Method ? digest(key.sig) : digest(Any[first(key).sig, last(key)])
    # Thread that stored first wins race, so every caller gets one digest.
    return lock(keys -> get!(keys, key, text), KEYS)
end

"""Store key of `method` on `signature`: digest of both."""
entry_key(method::Method, signature::Type)::String = memo_key!((method, signature))

"""Store name of `method`: digest of its signature. Replaced method (Revise edit, overwrite) shares it with its replacement."""
method_id(method::Method)::String = memo_key!(method)

"""
Digest of lowered code of `method` as package load left it, macro output and `@eval` code included, with text of each
package binding it reads (`package_reads`). Closure renamed by edit has other code, so digest also checks what closure
name means. Lines stay out (`lineless`): edit above method moves them, and entry spans count from `Source` scope.
"""
code_digest(method::Method, modules::AbstractSet{Module})::String = (
    code=Base.uncompressed_ast(method);
    digest(Any[lineless(code), package_reads(code, modules)])
)

"""
Copy of lowered `code` without debug info and without lowering counter in slot names (`slot_name`): line table maps
statements to file lines, and its `def` names file by path. Input `method_file` holds file of method below root, so
copy of project keeps digest.
"""
function lineless(code::Core.CodeInfo)::Core.CodeInfo
    copied = copy(code)
    copied.debuginfo = Core.DebugInfo(:lineless)
    copied.slotnames = map(slot_name, code.slotnames)
    return copied
end

"""
Digest of code generator of `@generated` method gives for `instance`, with package bindings it reads (`package_reads`);
`nothing` digests too when generator throws.
"""
function staged_digest(instance::Core.MethodInstance, modules::AbstractSet{Module})::String
    code = CC.get_staged(instance, Base.get_world_counter())
    return digest(
        code isa Core.CodeInfo ? Any[lineless(code), package_reads(code, modules)] :
        Any[code, String[]],
    )
end

"""
Text of each binding of package `modules` lowered `code` reads (`binding_text`), in order: global reference, or field
of package module (`Sub.C`, `getglobal(Sub, :C)`). Inference reads binding values; code holds names only. Module that
flows elsewhere (slot, argument) counts whole (`module_text`): field read through it hides its name.
"""
function package_reads(code::Core.CodeInfo, modules::AbstractSet{Module})::Vector{String}
    # Slot scan only for code that stores package module in slot: most code has none.
    logged =
        any(statement -> fills_module(code, statement, modules), code.code) ?
        log_module_slots(code, modules) : Set{Int}()
    found = Set{String}()
    for statement in code.code
        # Module of log macro counts by name: log calls fold none of its bindings (`log_module_slots`).
        statement isa Expr &&
            statement.head === :(=) &&
            statement.args[1] isa Core.SlotNumber &&
            statement.args[1].id in logged &&
            continue
        # Statement defines SSA value; its uses decide whether module flows elsewhere.
        if statement isa GlobalRef
            add_binding!(found, statement, modules)
        else
            add_operands!(found, code, statement, modules)
        end
    end
    return sort!(collect(found))
end

"""
Base calls that log macros (`@info`, `@warn`) pass module to. Inference folds none of its bindings there:
`current_logger_for_env` is `@constprop :none`; `handle_message_nothrow` passes module to `invokelatest` only.
"""
const LOG_CALLS = (
    Base.CoreLogging.current_logger_for_env, Base.CoreLogging.handle_message_nothrow
)

"""Log functions that log macros call through `invokelatest`; other `invokelatest` target can read module bindings."""
const LATEST_LOG_CALLS = (Base.CoreLogging.shouldlog, Base.CoreLogging.logging_error)

"""
Arguments of log call `value` of lowered `code`: call or keyword call of `LOG_CALLS`, or `invokelatest` of
`LATEST_LOG_CALLS`, or assignment of either; else empty. Functions and keyword tuple stay out.
"""
function log_arguments(code::Core.CodeInfo, @nospecialize(value::Any))::Vector{Any}
    value isa Expr || return Any[]
    value.head === :(=) && return log_arguments(code, value.args[2])
    (value.head === :call && !isempty(value.args)) || return Any[]
    callee = called_value(code, value.args[1])
    isnothing(callee) && return Any[]
    keyword = something(callee) === Core.kwcall && length(value.args) >= 3
    called = keyword ? called_value(code, value.args[3]) : callee
    first_argument = keyword ? 4 : 2
    isnothing(called) && return Any[]
    any(call -> something(called) === call, LOG_CALLS) &&
        return value.args[first_argument:end]
    something(called) === Base.invokelatest || return Any[]
    invoked =
        length(value.args) >= first_argument ?
        called_value(code, value.args[first_argument]) : nothing
    (isnothing(invoked) || !any(call -> something(invoked) === call, LATEST_LOG_CALLS)) &&
        return Any[]
    return value.args[(first_argument + 1):end]
end

"""Function that operand `value` of lowered `code` names: constant global (`constant_value`) or literal, as macro interpolates it."""
function called_value(
    code::Core.CodeInfo, @nospecialize(value::Any)
)::Union{Nothing,Some{Any}}
    value isa Core.SSAValue && return called_value(code, code.code[value.id])
    return value isa Function ? Some{Any}(value) : constant_value(code, value)
end

"""Whether `statement` of lowered `code` assigns package module to slot."""
fills_module(
    code::Core.CodeInfo, @nospecialize(statement::Any), modules::AbstractSet{Module}
)::Bool =
    statement isa Expr &&
    statement.head === :(=) &&
    statement.args[1] isa Core.SlotNumber &&
    !isnothing(module_value(code, statement.args[2], modules))

"""
Slots of lowered `code` that log macro fills with package module: one assignment of module, and each read of slot,
direct or through SSA load, is argument of log call (`log_arguments`). Any other read makes module flow elsewhere.
"""
function log_module_slots(code::Core.CodeInfo, modules::AbstractSet{Module})::Set{Int}
    filled, other, loads, escaped = Dict{Int,Int}(), Set{Int}(), Dict{Int,Int}(), Set{Int}()
    for (position, statement) in enumerate(code.code)
        statement isa Core.SlotNumber && (loads[position]=statement.id; continue)
        statement isa Core.NewvarNode && continue
        if statement isa Expr &&
            statement.head === :(=) &&
            statement.args[1] isa Core.SlotNumber
            slot = statement.args[1].id
            if fills_module(code, statement, modules)
                filled[slot] = get(filled, slot, 0) + 1
            else
                push!(other, slot)
            end
        end
        arguments = log_arguments(code, statement)
        for read in slot_reads(statement, loads)
            # Assignment target is no read; slot read stays inside log call only as its own argument.
            any(argument -> argument == read.first, arguments) ||
                push!(escaped, read.second)
        end
    end
    return Set(
        slot for
        (slot, count) in filled if count == 1 && !(slot in other) && !(slot in escaped)
    )
end

"""Slot reads in `value`, direct or through SSA `loads` of slot, as operand => slot; assignment target stays out."""
function slot_reads(
    @nospecialize(value::Any), loads::AbstractDict{<:Integer,<:Integer}
)::Vector{Pair{Any,Int}}
    value isa Core.SlotNumber && return Pair{Any,Int}[value => value.id]
    value isa Core.SSAValue &&
        return haskey(loads, value.id) ? Pair{Any,Int}[value => loads[value.id]] :
               Pair{Any,Int}[]
    found = Pair{Any,Int}[]
    if value isa Expr
        operands = value.head === :(=) ? value.args[2:end] : value.args
        foreach(operand -> append!(found, slot_reads(operand, loads)), operands)
    elseif value isa OPERAND_NODES
        foreach(
            index ->
                isdefined(value, index) &&
                append!(found, slot_reads(getfield(value, index), loads)),
            1:nfields(value),
        )
    elseif value isa Vector{Any}
        foreach(operand -> append!(found, slot_reads(operand, loads)), value)
    end
    return found
end

"""Add `binding_text` of global reference `ref` to `found` when package `modules` own it (`add_field!`)."""
add_binding!(
    found::AbstractSet{String}, ref::GlobalRef, modules::AbstractSet{Module}
)::Nothing = ref.mod in modules ? add_field!(found, ref.mod, ref.name, modules) : nothing

"""
Add `binding_text` of binding `name` of `mod` to `found`, and `module_text` of each package module its constant
value holds in fields or elements (`const MODS = (Sub,)`): index into constant can reach module.
"""
function add_field!(
    found::AbstractSet{String}, mod::Module, name::Symbol, modules::AbstractSet{Module}
)::Nothing
    push!(found, binding_text(mod, name))
    (isdefined(mod, name) && isconst(mod, name)) || return nothing
    value = getglobal(mod, name)
    value isa Module || foreach(
        held -> push!(found, module_text(held, modules)), held_modules(value, modules)
    )
    return nothing
end

"""
Address of boxed `value`: names shared part of object graph, so walk counts it once. `objectid` hashes immutable contents,
so deep chain overflows. Caller keeps each value alive: fresh box of inline field can take address of freed box.
"""
heap_address(@nospecialize(value::Any))::Ptr{Cvoid} =
    @ccall jl_value_ptr(value::Any)::Ptr{Cvoid}

"""Package modules that `value` holds in fields or elements, transitively; type values hold none."""
function held_modules(@nospecialize(value::Any), modules::AbstractSet{Module})::Set{Module}
    held, pending, visited, kept = Set{Module}(), Any[value], Set{Ptr{Cvoid}}(), Any[]
    # `kept` holds each visited object, so its `heap_address` stays its own.
    # Work stack: constant linked list can be deeper than call stack.
    while !isempty(pending)
        current = pop!(pending)
        if current isa Module
            current in modules && push!(held, current)
            continue
        end
        (
            isbits(current) ||
            current isa
            Union{Type,Core.TypeName,Method,Core.MethodInstance,Core.CodeInstance}
        ) && continue
        address = heap_address(current)
        address in visited && continue
        push!(visited, address)
        push!(kept, current)
        if current isa Memory
            # Bits element type holds no module: big numeric constants cost nothing. `Tuple{Module}` holds one.
            isbitstype(eltype(current)) && continue
            # Builtins read elements: indexing compiles for each element type, and constants of each run bring new ones.
            for index in 1:length(current)
                element = Core.memoryrefnew(Core.memoryrefnew(current), index, false)
                Core.memoryref_isassigned(element, :not_atomic, false) &&
                    push!(pending, Core.memoryrefget(element, :not_atomic, false))
            end
        else
            for index in 1:nfields(current)
                isdefined(current, index) && push!(pending, getfield(current, index))
            end
        end
    end
    return held
end

"""Lowered statement types whose fields hold operands: `return`, branch, and SSA form nodes."""
const OPERAND_NODES = Union{
    Core.ReturnNode,
    Core.GotoIfNot,
    Core.PiNode,
    Core.UpsilonNode,
    Core.PhiNode,
    Core.PhiCNode,
    Core.EnterNode,
}

"""Add reads of operand `value` of lowered `code` to `found` (`package_reads`): package module operand counts whole."""
function add_reads!(
    found::AbstractSet{String},
    code::Core.CodeInfo,
    @nospecialize(value::Any),
    modules::AbstractSet{Module},
)::Nothing
    held = module_value(code, value, modules)
    isnothing(held) || push!(found, module_text(held, modules))
    if value isa GlobalRef
        add_binding!(found, value, modules)
    else
        add_operands!(found, code, value, modules)
    end
    return nothing
end

"""Add reads of operands of expression or node `value` of lowered `code` to `found` (`add_reads!`)."""
function add_operands!(
    found::AbstractSet{String},
    code::Core.CodeInfo,
    @nospecialize(value::Any),
    modules::AbstractSet{Module},
)::Nothing
    if value isa Expr
        field = module_field(code, value, modules)
        isnothing(field) || add_field!(found, field..., modules)
        # Holder of resolved field only names its module.
        for (position, argument) in enumerate(value.args)
            isnothing(field) || position != 2 || continue
            add_reads!(found, code, argument, modules)
        end
    elseif value isa OPERAND_NODES
        foreach(
            index ->
                isdefined(value, index) &&
                add_reads!(found, code, getfield(value, index), modules),
            1:nfields(value),
        )
    elseif value isa Vector{Any}
        foreach(operand -> add_reads!(found, code, operand, modules), value)
    end
    return nothing
end

"""Package module and name that `getproperty` or `getglobal` call `call` of lowered `code` reads (`Sub.C`); else `nothing`."""
function module_field(
    code::Core.CodeInfo, call::Expr, modules::AbstractSet{Module}
)::Union{Nothing,Tuple{Module,Symbol}}
    (call.head === :call && length(call.args) == 3) || return nothing
    reader = constant_value(code, call.args[1])
    (
        isnothing(reader) ||
        !(something(reader) === getproperty || something(reader) === getglobal)
    ) && return nothing
    holder, field = module_value(code, call.args[2], modules), call.args[3]
    return !isnothing(holder) && field isa QuoteNode && field.value isa Symbol ?
           (holder, field.value::Symbol) : nothing
end

"""Value of constant global that operand `value` of lowered `code` names, directly or through SSA value; else `nothing`."""
function constant_value(
    code::Core.CodeInfo, @nospecialize(value::Any)
)::Union{Nothing,Some{Any}}
    value isa Core.SSAValue && return constant_value(code, code.code[value.id])
    value isa GlobalRef || return nothing
    (isdefined(value.mod, value.name) && isconst(value.mod, value.name)) || return nothing
    return Some{Any}(getglobal(value.mod, value.name))
end

"""Package module that operand `value` of lowered `code` holds: literal, constant global, or its constant field; else `nothing`."""
function module_value(
    code::Core.CodeInfo, @nospecialize(value::Any), modules::AbstractSet{Module}
)::Union{Nothing,Module}
    value isa Module && return value in modules ? value : nothing
    value isa Core.SSAValue && return module_value(code, code.code[value.id], modules)
    place = if value isa GlobalRef
        (value.mod, value.name)
    elseif value isa Expr
        module_field(code, value, modules)
    else
        nothing
    end
    isnothing(place) && return nothing
    holder, name = place
    (isdefined(holder, name) && isconst(holder, name)) || return nothing
    held = getglobal(holder, name)
    return held isa Module && held in modules ? held : nothing
end

"""Text of every binding of package module `mod` and of package modules it holds (`binding_text`): code reads it whole."""
function module_text(mod::Module, modules::AbstractSet{Module})::String
    texts, pending, visited = String[], [mod], Set{Module}()
    while !isempty(pending)
        current = pop!(pending)
        current in visited && continue
        push!(visited, current)
        # Names with `#` count too: `getglobal(holder, Symbol("#C"))` reads them.
        for name in names(current; all=true)
            push!(texts, binding_text(current, name))
            # Module in constant container counts too: index can reach it (`MODS[1].C`).
            isdefined(current, name) &&
                isconst(current, name) &&
                append!(pending, held_modules(getglobal(current, name), modules))
        end
    end
    return "module $mod $(digest(sort!(texts)))"
end

"""Text of binding `name` of `mod` inference reads: shape text of constant (`constant_text`), type of global, or none."""
function binding_text(mod::Module, name::Symbol)::String
    label = "$mod.$(stable_name(mod, name))"
    isdefined(mod, name) || return label
    isconst(mod, name) && return "$label constant $(constant_text(getglobal(mod, name)))"
    return "$label global $(digest(Core.get_binding_type(mod, name)))"
end

"""
Methods package `modules` define in analyzed `files` by `method_id`, keyword bodies and closures included. Replaced
module leaves its methods live under same ids, so methods of other modules stay out. Index holds live methods only:
method table keeps replaced and deleted methods (`dispatch_status` 0), which have old code.
"""
function method_index(
    files::AbstractDict{<:AbstractString,<:SyntaxFile}, modules::AbstractSet{Module}
)::Dict{String,Method}
    index = Dict{String,Method}()
    Base.visit(
        method ->
            method.module in modules &&
            method.dispatch_status != 0 &&
            haskey(files, string(method.file)) &&
            (index[method_id(method)] = method),
        Core.methodtable,
    )
    return index
end

"""
Store entry of `inferred` result of `site` on `signature`, whose inferences gave compiler `edges`, call signatures of
typed code included (`call_signatures`). `nothing` when `site` lies outside `method_index`, result holds span in other
analyzed file (`framed_result`), walk gives none (`dependency_methods!`), or generator crashed earlier run (crash
`journal`). `memo` caches digests; `hashes` give file digests by path.
"""
function entry!(
    memo::StoreMemo,
    site::MethodSite,
    signature::Type,
    inferred::Inferred,
    edges::AbstractVector{Any},
    files::AbstractDict{<:AbstractString,<:SyntaxFile},
    hashes::AbstractDict{<:AbstractString,<:AbstractString},
    journal::Union{Nothing,Journal},
)::Union{Nothing,Entry}
    haskey(memo.ids, site.method) || return nothing
    result = framed_result(site, inferred, hashes, Cache.Owned(keys(files), memo.root))
    isnothing(result) && return nothing
    read = dependency_methods!(memo, edges, files)
    isnothing(read) && return nothing
    found, generated, callees, types = read
    if Base.hasgenerator(site.method)
        holds_gensym(signature) && return nothing
        push!(generated, something(instance(site.method, signature)))
    else
        push!(found, site.method)
    end
    package_types!(types, memo.named, signature, memo.modules)
    # Same journal as lazy input `generated_code`: crashed generator gives no digest to either.
    digests = entry_digests!(memo, found, generated, journal)
    isnothing(digests) && return nothing
    return Entry(
        result.source,
        digests.methods,
        digests.staged,
        read_names(memo, callees, types),
        result.bytes,
        UInt8[],
    )
end

"""
Bytes of `site` definition lines: from start of line where its node starts to end of line where it ends. Site without
node (closure, macro output) takes statement of module code on its first line (`statement_at`); `nothing` without one.
"""
function region(site::MethodSite)::Union{Nothing,UnitRange{Int}}
    node = isnothing(site.node) ? statement_at(site.file, site.span.first_byte) : site.node
    isnothing(node) && return nothing
    bytes = codeunits(site.file.text)
    start = something(findprev(==(UInt8('\n')), bytes, JS.first_byte(node) - 1), 0) + 1
    return start:(something(findnext(==(UInt8('\n')), bytes, JS.last_byte(node) + 1), length(bytes) + 1) - 1)
end

"""
First statement of module code in `file` on line that starts at byte `start`: child of innermost `module` body that
holds line, else top-level statement. `nothing` when no statement touches line.
"""
function statement_at(file::SyntaxFile, start::Integer)::Union{Nothing,SyntaxNode}
    stop =
        something(
            findnext(==(UInt8('\n')), codeunits(file.text), start),
            ncodeunits(file.text) + 1,
        ) - 1
    touches(node::JS.AbstractSyntaxNode)::Bool =
        JS.first_byte(node) <= stop && start <= JS.last_byte(node)
    modules = filter(touches, Facts.forms(file, "module"))
    body = isempty(modules) ? file.tree : last(children_of(last(modules)))
    position = findfirst(touches, children_of(body))
    return isnothing(position) ? nothing : children_of(body)[position]
end

"""
Name of analyzed file `path` in method store: relative to project `root` (`Cache.ROOT_LABEL`), so copy of project
reads entries of original. `run_path` inverts.
"""
stored_path(path::String, root::AbstractString)::String =
    Cache.anchored(path, [root => Cache.ROOT_LABEL])

"""Path in this run of store path `stored` (`stored_path`) below project `root`."""
run_path(stored::String, root::AbstractString)::String =
    Cache.unanchored(stored, [root => Cache.ROOT_LABEL])

"""Digest of `bytes` of `text`."""
text_digest(text::String, bytes::UnitRange{<:Integer})::String =
    bytes2hex(sha256(view(codeunits(text), bytes)))

"""Frame that spans of entry with `source` count from in run where method has `site`; source must hold (`read_inputs!`)."""
function entry_frame(source::Source, site::MethodSite)::Frame
    return Frame(
        site.file.path,
        source.scope == Scope.file ? (1:ncodeunits(site.file.text)) :
        something(region(site)),
    )
end

"""Source and serialized bytes of inferred result (`framed_result`)."""
const FramedResult = @NamedTuple{source::PlainSource, bytes::Vector{UInt8}}

"""
Source and bytes of `inferred` result of `site`: region scope when its spans lie in method lines (`region`), else file
scope when they lie in file of method. `nothing` when span lies in other of `owned` files (`Cache.Owned`). Span in
other file keeps its bytes (`Cache.framed`). `hashes` give file digests by path. Source names file by store path
below owned root.
"""
function framed_result(
    site::MethodSite,
    inferred::Inferred,
    hashes::AbstractDict{<:AbstractString,<:AbstractString},
    owned::Cache.Owned,
)::Union{Nothing,FramedResult}
    path, lines = site.file.path, region(site)
    stored = stored_path(path, owned.root)
    if !isnothing(lines)
        @match framed(inferred, Frame(path, lines), owned) begin
            Cache.Framed.Kept(; bytes) => return (
                source=Source(stored, Scope.region, text_digest(site.file.text, lines)),
                bytes=bytes,
            )
            Cache.Framed.Outside() => nothing
        end
    end
    return @match framed(inferred, Frame(path, 1:ncodeunits(site.file.text)), owned) begin
        Cache.Framed.Kept(; bytes) =>
            (source=Source(stored, Scope.file, hashes[path]), bytes=bytes)
        Cache.Framed.Outside() => nothing
    end
end

"""
Digest of each method in `found` by id, once per id; `memo` caches digests. Every method lies in `method_index`
(`dependency_methods!` checks): method outside throws `KeyError`.
"""
function method_digests!(
    memo::StoreMemo, found::AbstractVector{Method}
)::Vector{Pair{String,String}}
    methods = Dict(memo.ids[method] => method for method in found)
    return [
        id => get!(() -> code_digest(method, memo.modules), memo.codes, id) for
        (id, method) in methods
    ]
end

"""Method and generator digests that store entry reads (`entry_digests!`)."""
const EntryDigests = @NamedTuple{
    methods::Vector{Pair{String,String}}, staged::Vector{PlainStaged}
}

"""
Digests of methods in `found` and records of `generated` instances (`staged_record`) for store entry. `nothing` at
first generator without record: later generators stay unrun.
"""
function entry_digests!(
    memo::StoreMemo,
    found::AbstractVector{Method},
    generated::AbstractVector{Core.MethodInstance},
    journal::Union{Nothing,Journal},
)::Union{Nothing,EntryDigests}
    staged = PlainStaged[]
    for specialized in generated
        record = staged_record(memo, specialized, journal)
        isnothing(record) && return nothing
        push!(staged, record)
    end
    return (methods=method_digests!(memo, found), staged=staged)
end

# corset: allow bang-convention -- memo of method ids and digests; crash journal records progress
"""
Store record of generator instance `specialized`; `memo` caches digests. Generator runs under crash `journal`
(`journaled_digest`); `nothing` when earlier run crashed there, or generator lies outside `method_index`.
"""
function staged_record(
    memo::StoreMemo, specialized::Core.MethodInstance, journal::Union{Nothing,Journal}
)::Union{Nothing,Staged}
    method, key = specialized.def::Method,
    entry_key(specialized.def::Method, specialized.specTypes)
    haskey(memo.ids, method) || return nothing
    code = cached_digest(memo, journal, specialized, key)
    isnothing(code) && return nothing
    return Staged(memo.ids[method], serialized(specialized.specTypes), key, code)
end

# corset: allow bang-convention -- memo of code digests; crash journal records progress
"""`journaled_digest` of `specialized` that `memo` keeps under staged `key`; crashed key keeps none."""
function cached_digest(
    memo::StoreMemo,
    journal::Union{Nothing,Journal},
    specialized::Core.MethodInstance,
    key::AbstractString,
)::Union{Nothing,String}
    haskey(memo.codes, key) && return memo.codes[key]
    code = journaled_digest(journal, specialized, key, memo.modules)
    isnothing(code) || (memo.codes[key] = code)
    return code
end

"""
`staged_digest` of `specialized` with package `modules` between start and finish records of `"staged "` plus staged
`key` in crash `journal`: generator can abort process. `nothing` when earlier run crashed there.
"""
function journaled_digest(
    journal::Union{Nothing,Journal},
    specialized::Core.MethodInstance,
    key::AbstractString,
    modules::AbstractSet{Module},
)::Union{Nothing,String}
    isnothing(journal) && return staged_digest(specialized, modules)
    marked = "staged " * key
    marked in journal.crashed && return nothing
    record!(
        journal,
        start_record(marked, method_label(specialized.def::Method) * " generator", true),
    )
    code = staged_digest(specialized, modules)
    record!(journal, finish_record(marked))
    return code
end

"""
`entry!` of unit `key` between start and finish records of `"entry "` plus `key` in crash `journal`: walk infers edges
(`edges_of`), and generators run. Abort there costs entry only: unit keeps its findings. `nothing` when earlier run
crashed there.
"""
function journaled_entry!(
    journal::Union{Nothing,Journal},
    key::AbstractString,
    memo::StoreMemo,
    site::MethodSite,
    signature::Type,
    inferred::Inferred,
    edges::AbstractVector{Any},
    files::AbstractDict{<:AbstractString,<:SyntaxFile},
    hashes::AbstractDict{<:AbstractString,<:AbstractString},
)::Union{Nothing,Entry}
    isnothing(journal) &&
        return entry!(memo, site, signature, inferred, edges, files, hashes, journal)
    marked = "entry " * key
    marked in journal.crashed && return nothing
    record!(journal, start_record(marked, method_label(site.method) * " store entry", true))
    entry = entry!(memo, site, signature, inferred, edges, files, hashes, journal)
    record!(journal, finish_record(marked))
    return entry
end

"""
`entry` with package methods, generator instances and package names behind compiler `edges`.
Return `nothing` when walk gives none (`dependency_methods!`) or generator crashed (`staged_record`).
Offset inference of effects stage can read methods unit inference never reached. `memo` caches digests.
"""
function with_edges!(
    memo::StoreMemo,
    entry::Entry,
    edges::AbstractVector{Any},
    files::AbstractDict{<:AbstractString,<:SyntaxFile},
    journal::Union{Nothing,Journal},
)::Union{Nothing,Entry}
    isempty(edges) && return entry
    read = dependency_methods!(memo, edges, files)
    isnothing(read) && return nothing
    found, generated, callees, types = read
    digests = entry_digests!(memo, found, generated, journal)
    isnothing(digests) && return nothing
    methods = unique!(append!(copy(entry.methods), digests.methods))
    names = sort!(unique!(append!(copy(entry.names), read_names(memo, callees, types))))
    staged = unique!(record -> record.key, append!(copy(entry.staged), digests.staged))
    return Entry(entry.source, methods, staged, names, entry.inferred, entry.effects)
end

"""
Digest of serialized `data`, names without lowering counter (`digest_bytes`): printed types depend on `Main` imports.
Vector of `Any` compiles serializer once; tuple of types would compile it once per tuple type.
"""
digest(@nospecialize(data::Any))::String = bytes2hex(sha256(digest_bytes(Any[data])))

"""Leading 16 hex digits of `digest`: name meaning (`meanings`) only has to change when name changes."""
short(digest::AbstractString)::String = first(digest, 16)
