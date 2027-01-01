"""
`inference` stage scan for weak values that widen input types (`type-disruption`, `intermediate-widening`).

Weak value: number literal, constant, call of weak values only (`sqrt(2)`), variable assigned one, or Base number type
name. Inputs combine by normal promotion; weak value must not change result type. Only float input counts: Julia
promotes small integers to `Int` on purpose (`sum(Int32[1])`, index math).
Scan converts each weak value that meets input to stand-in type in copy of lowered code, and native inference runs on
it. Rounds repeat until no new weak value meets input, so `x * 2.0 + 1.0` converts both. Then each weak value stays
unconverted alone: changed type of returned or stored value is escape; changed number intermediate only is widening.
"""
module Widening

using ..Facts: Weak, Exit, tuple_parameters
using ..StandIns: StandIns, FloatStandIn
using ..Signatures: TUPLE_LENGTH, chosen_length, counts_length!
using ..Interpreters: Interpreter

const CC = Core.Compiler

"""
Most rounds of meeting search; each round adds weak values that meet input once earlier ones convert. Nested
polynomial `a + x * (b + x * c)` needs one round per level, so bound only stops runaway search.
"""
const ROUNDS = 32

"""Most methods one call may match for meeting test; beyond it, result counts as unknown."""
const MATCHES = 4

"""
Weak value at statement `index`: call argument `position` (1 is callee), or 0 for right side of variable assignment.
`value` is number, or number type for name. `replacement` takes its place: `value` converted to float stand-in, or
float stand-in itself for name. `site` is first statement where weak value meets input.
"""
struct Origin
    index::Int
    position::Int
    kind::Weak.T
    value::Any
    replacement::Any
    site::Int
end

"""Replacement in lowered code: `value` takes argument `position` of statement `index`; 0 is right side of assignment."""
const Swap = @NamedTuple{index::Int, position::Int, value::Any}

"""Replacement of `origin`: its converted value at its position."""
swap(origin::Origin)::Swap =
    (index=origin.index, position=origin.position, value=origin.replacement)

"""Replacements of `origins`."""
swaps(origins::AbstractVector{Origin})::Vector{Swap} =
    Swap[swap(origin) for origin in origins]

"""
Effect of leaving `origin` unconverted while other weak values convert: type changes at statement `at`, as `exit` says.
`found` is type there with `origin` unconverted; `expected` is type with every weak value converted.
"""
struct Change
    origin::Origin
    exit::Exit.T
    at::Int
    found::Type
    expected::Type
end

"""Whether `type` holds float stand-in, parameters, variable bounds and union members included."""
function holds_float(@nospecialize(type::Any))::Bool
    type === FloatStandIn && return true
    type isa TypeVar && return holds_float(type.ub)
    type isa Union && return holds_float(type.a) || holds_float(type.b)
    type isa UnionAll && return holds_float(type.body)
    return type isa DataType && any(holds_float, type.parameters)
end

"""
`type` with float stand-in replaced by `Float64`, parameters, variable bounds and union members included (as
`holds_float` reads them); `nothing` when parameter bound rejects `Float64`. Meeting test swaps input to it.
"""
swapped(@nospecialize(type::Any))::Any = swapped!(IdDict{TypeVar,TypeVar}(), type)

"""`swapped` of `type`; `variables` maps each type variable to one with swapped bounds."""
function swapped!(variables::IdDict{TypeVar,TypeVar}, @nospecialize(type::Any))::Any
    type === FloatStandIn && return Float64
    type isa TypeVar && return get(variables, type, type)
    if type isa Union
        members = (swapped!(variables, type.a), swapped!(variables, type.b))
        return any(isnothing, members) ? nothing : Union{members...}
    end
    if type isa UnionAll
        bounds = (swapped!(variables, type.var.lb), swapped!(variables, type.var.ub))
        any(isnothing, bounds) && return nothing
        variable = variables[type.var] = TypeVar(type.var.name, bounds...)
        body = swapped!(variables, type.body)
        return isnothing(body) ? nothing : UnionAll(variable, body)
    end
    type isa DataType || return type
    isempty(type.parameters) && return type
    parameters = Any[swapped!(variables, parameter) for parameter in type.parameters]
    # `nothing` is valid parameter value (`Ref{nothing}`), so failed parameter must stop here.
    any(isnothing, parameters) && return nothing
    return try
        type.name.wrapper{parameters...}
    catch error
        error isa TypeError || rethrow()
        nothing
    end
end

"""Argument after hoisted reads: lowering reads globals and variables into statements (`%3 = Main.HALF`)."""
function resolved(code::Core.CodeInfo, @nospecialize(argument::Any))::Any
    while argument isa Core.SSAValue
        statement = code.code[argument.id]
        statement isa Union{GlobalRef,Core.SlotNumber} || break
        argument = statement
    end
    return argument
end

"""
Whether `value` is weak data: number, or tuple of numbers (`evalpoly` coefficients). `Bool` promotes to any number type,
so it never widens; leaving it out saves meeting tests.
"""
function weak_data(@nospecialize(value::Any))::Bool
    value isa Number && return !(value isa Bool)
    value isa Tuple || return false
    isempty(value) && return false
    for element in value
        (element isa Number && !(element isa Bool)) || return false
    end
    return true
end

"""Weak value of argument (`weak`): data or type name, with its kind."""
const WeakValue = @NamedTuple{value::Any, kind::Weak.T}

"""
Weak value `argument` of `code` holds, with its kind: number literal, constant, or call of weak values that inference
folds (`sqrt(2)`, `2π`, `(1.0, 2.0)`); concrete Base number type for name. `nothing` for other argument.
"""
function weak(code::Core.CodeInfo, @nospecialize(argument::Any))::Union{Nothing,WeakValue}
    argument = resolved(code, argument)
    argument isa Number &&
        !(argument isa Bool) &&
        return WeakValue((value=argument, kind=Weak.literal))
    if argument isa GlobalRef
        (isdefined(argument.mod, argument.name) && isconst(argument.mod, argument.name)) ||
            return nothing
        value = getglobal(argument.mod, argument.name)
        weak_data(value) && return WeakValue((value=value, kind=Weak.constant))
        # Package number type defines its own promotion.
        value isa DataType &&
            value <: Number &&
            isconcretetype(value) &&
            parentmodule(value) === Core &&
            return WeakValue((value=value, kind=Weak.name))
    elseif argument isa Core.SSAValue
        call, type = statement_call(code.code[argument.id]), code.ssavaluetypes[argument.id]
        isnothing(call) && return nothing
        length(call.args) >= 2 || return nothing
        type isa Core.Const || return nothing
        weak_data(type.val) || return nothing
        reads_input(code, call.args[1]) && return nothing
        # Typed vector: vector typed by part values (`Tuple{Log2π, Weak.T}`) compiles once per package number type.
        parts = Union{Nothing,WeakValue}[weak(code, part) for part in call.args[2:end]]
        any(isnothing, parts) && return nothing
        # Tuple of literals (`@evalpoly` coefficients) reads as literal in source.
        tupled =
            resolved(code, call.args[1]) == GlobalRef(Core, :tuple) &&
            all(part -> something(part).kind == Weak.literal, parts)
        return WeakValue((value=type.val, kind=tupled ? Weak.literal : Weak.constant))
    end
    return nothing
end

"""Right side of assignment `statement`; statement itself otherwise."""
assigned(@nospecialize(statement::Any))::Any =
    statement isa Expr && statement.head === :(=) ? statement.args[2] : statement

"""
Whether `argument` of `code` can read input: static parameter, variable, or call of one. Callee from input (`T(4)`,
`typeof(x)(4)`) follows input type; `Base.sqrt` does not. Local variable counts: its value at call needs flow analysis.
"""
function reads_input(code::Core.CodeInfo, @nospecialize(argument::Any))::Bool
    argument isa Core.SSAValue && return reads_input(code, assigned(code.code[argument.id]))
    argument isa Expr && return argument.head === :static_parameter || (
        argument.head === :call && any(part -> reads_input(code, part), argument.args)
    )
    return argument isa Union{Core.SlotNumber,Core.Argument}
end

"""
Call expression of `statement`, through slot assignment (`_4 = f(x)`); `nothing` for other statement. Inference drops
`isa` narrowing after `(x isa Expr && …) || continue`; `isnothing` test on this result keeps it.
"""
function statement_call(@nospecialize(statement::Any))::Union{Nothing,Expr}
    call = assigned(statement)
    return call isa Expr && call.head === :call ? call : nothing
end

"""Whether `statement` reads `slot`: holds it anywhere but as target of assignment."""
function reads_slot(@nospecialize(statement::Any), slot::Core.SlotNumber)::Bool
    statement === slot && return true
    statement isa Core.ReturnNode &&
        return isdefined(statement, :val) && statement.val === slot
    statement isa Core.GotoIfNot && return statement.cond === slot
    statement isa Expr || return false
    parts = statement.head === :(=) ? @view(statement.args[2:end]) : statement.args
    return any(part -> reads_slot(part, slot), parts)
end

"""
Whether `slot` of `code` is lowering temporary: value of `c ? 0.5 : 1.5`, or result before declared conversion. Its
name is empty or starts with `#`. Julia 1.14 lowering names temporary of declared conversion `tmp`, as source can
name variable too; lowering records no source read of temporary (`Base.SLOT_USED`), though code reads it.
"""
function temporary(code::Core.CodeInfo, slot::Core.SlotNumber)::Bool
    name = string(code.slotnames[slot.id])
    (isempty(name) || startswith(name, '#')) && return true
    code.slotflags[slot.id] & Base.SLOT_USED == 0 || return false
    return any(statement -> reads_slot(statement, slot), code.code)
end

"""Weak value assigned to variable at `statement` (`variable_origins`), with its kind."""
const AssignmentOrigin = @NamedTuple{statement::Int, value::Any, kind::Weak.T}

"""
Weak values each variable of `code` takes from assignment (`AssignmentOrigin`): `s = 0` makes `s` weak. Kind is
`Weak.variable`; lowering temporary has no source name, so it keeps kind of its value. Variable without weak assignment
has no entry, so no entry holds empty list.
"""
function variable_origins(code::Core.CodeInfo)::Dict{Int,Vector{AssignmentOrigin}}
    found = Dict{Int,Vector{AssignmentOrigin}}()
    for (index, statement) in enumerate(code.code)
        statement isa Expr || continue
        statement.head === :(=) || continue
        slot = statement.args[1]
        slot isa Core.SlotNumber || continue
        assigned_weak = weak(code, statement.args[2])
        # Type name holds no number, so `replacement` drops it.
        isnothing(assigned_weak) && continue
        kind = temporary(code, slot) ? assigned_weak.kind : Weak.variable
        push!(
            get!(Vector{AssignmentOrigin}, found, slot.id),
            (statement=index, value=assigned_weak.value, kind=kind),
        )
    end
    return found
end

"""
Weak assignment origins of `argument` (`variable_origins`); `empty_origins` for argument other than slot, or slot
without weak assignment. Caller reads result only: it may be list of `variables` or shared `empty_origins`.
"""
function held_origins(
    code::Core.CodeInfo,
    variables::AbstractDict{<:Integer,<:AbstractVector{AssignmentOrigin}},
    @nospecialize(argument::Any),
    empty_origins::AbstractVector{AssignmentOrigin},
)::AbstractVector{AssignmentOrigin}
    read = resolved(code, argument)
    return read isa Core.SlotNumber ? get(variables, read.id, empty_origins) : empty_origins
end

"""
Value that replaces weak `value`: real number converted to float stand-in, tuple element-wise; `nothing` for other
value and for number without conversion.
"""
function replacement(@nospecialize(value::Any))::Union{Nothing,Some{Any}}
    if value isa Tuple
        elements = Any[]
        for element in value
            swap = replacement(element)
            isnothing(swap) && return nothing
            push!(elements, something(swap))
        end
        return Some{Any}(Tuple(elements))
    end
    value isa Real || return nothing
    return try
        # Barrier: `convert` of abstract `Real` reads methods that packages add (SparseConnectivityTracer `Dual`).
        Some{Any}(Base.inferencebarrier(convert)(FloatStandIn, value))
    catch error
        # Package number type without `Float32` conversion cannot take input type.
        error isa MethodError || rethrow()
        nothing
    end
end

"""
Whether Base number type `name` widens float input: `Float64(x)`. Conversion to narrower type (`Float16(x)`) or other
kind (`Int(x)`) changes input on purpose; `Float32` absorbs both.
"""
function renames(name::Type)::Bool
    model = StandIns.model(FloatStandIn)
    return name !== model && promote_type(name, model) === name
end

"""Whether position `position` of call to `callee` takes type name that converts: callee, `convert(T, x)`, `T.(x)`."""
conversion(@nospecialize(callee::Any), position::Integer)::Bool =
    position == 1 ||
    (position == 2 && (callee === convert || callee === Base.Broadcast.broadcasted))

"""
Result type of call with argument types `types`, callee first, over at most `MATCHES` methods; `Any` when unknown.
Adds instances it infers to compiler `edges`.
"""
function call_result!(edges::AbstractVector{Any}, types::AbstractVector{Any})::Type
    world = Base.get_world_counter()
    matches = Base._methods_by_ftype(Tuple{types...}, MATCHES, world)
    matches isa Vector || return Any
    isempty(matches) && return Any
    interpreter, result = Interpreter(world), Union{}
    for match in matches
        instance = CC.specialize_method(match::Core.MethodMatch)
        push!(edges, instance)
        result = Union{
            result,
            something(Base.inferencebarrier(CC.typeinf_type)(interpreter, instance), Any),
        }
    end
    return result
end

"""Whether call result type `type` tells meeting test something: call neither throws nor infers `Any`."""
known(type::Type)::Bool = type !== Union{} && type !== Any

"""
Type call result `type` stands for: array that lazy broadcast materializes to, else `type`. Adds to `edges`.
`Union{}` (call throws) is subtype of `Broadcasted` too, yet stands for itself.
"""
materialized!(edges::AbstractVector{Any}, type::Type)::Type =
    type !== Union{} && type <: Base.Broadcast.Broadcasted ?
    call_result!(edges, Any[typeof(Base.Broadcast.materialize), type]) : type

"""Argument `types` with type of each of `positions` replaced by its converted type in `swaps`."""
function with_swaps(
    types::AbstractVector, swaps::AbstractDict{<:Integer}, positions::Any
)::Vector{Any}
    # Positions count arguments from one.
    Base.require_one_based_indexing(types)
    converted = Vector{Any}(types)
    for position in positions
        converted[position] = swaps[position]
    end
    return converted
end

"""Whether argument has neither own weak value (`weak`) nor weak assignment origins (`variable_origins`)."""
untracked_argument(@nospecialize(weak_value::Any), origins::AbstractVector)::Bool =
    isnothing(weak_value) && isempty(origins)

"""
Add to `found` weak values of typed `code` that meet input, except `dropped` keys; whether any is new. Call meets
input when argument holds float stand-in, weak value converts, and result type changes with weak values converted.
Input must also absorb them: with input swapped to `Float64`, conversion changes nothing. So `x => 0.5` and
`get(table, x, 0.5)` do not meet `x`. Name that converts input meets it at once. Builtins (`getfield(t, 2)`) change no result type, so scan
skips them. Adds instances meeting test infers to compiler `edges`.
"""
function meetings!(
    found::AbstractDict{<:Tuple{Integer,Integer},Origin},
    dropped::AbstractSet{<:Tuple{Integer,Integer}},
    edges::AbstractVector{Any},
    code::Core.CodeInfo,
    parameters::AbstractVector{CC.VarState},
)::Bool
    variables = variable_origins(code)
    empty_origins = AssignmentOrigin[]
    count = length(found)
    for (index, statement) in enumerate(code.code)
        call = statement_call(statement)
        isnothing(call) && continue
        callee = code_argextype(call.args[1], code, parameters)
        callee = callee isa Core.Const ? callee.val : nothing
        callee isa Core.Builtin && continue
        types = Any[
            CC.widenconst(code_argextype(argument, code, parameters)) for
            argument in call.args
        ]
        values = Union{Nothing,WeakValue}[weak(code, argument) for argument in call.args]
        held = Vector{AssignmentOrigin}[
            held_origins(code, variables, argument, empty_origins) for argument in call.args
        ]
        any(
            position ->
                untracked_argument(values[position], held[position]) &&
                holds_float(types[position]),
            eachindex(types),
        ) || continue
        # Origins by call position, and type each position takes once its weak value converts.
        new, swaps, named = Pair{Int,Origin}[], Dict{Int,Any}(), false
        for position in eachindex(call.args)
            if !isnothing(values[position])
                (; value, kind) = something(values[position])
                if kind == Weak.name
                    (conversion(callee, position) && renames(value)) || continue
                    push!(
                        new,
                        position =>
                            Origin(index, position, kind, value, FloatStandIn, index),
                    )
                    swaps[position], named = Type{FloatStandIn}, true
                else
                    swap = replacement(value)
                    position > 1 && !isnothing(swap) || continue
                    push!(
                        new,
                        position =>
                            Origin(index, position, kind, value, something(swap), index),
                    )
                    swaps[position] = typeof(something(swap))
                end
            else
                for origin in held[position]
                    swap = replacement(origin.value)
                    isnothing(swap) || (
                        push!(
                            new,
                            position => Origin(
                                origin.statement,
                                0,
                                origin.kind,
                                origin.value,
                                something(swap),
                                index,
                            ),
                        );
                        swaps[position]=typeof(something(swap))
                    )
                end
            end
        end
        isempty(new) && continue
        if !named
            positions = Set(keys(swaps))
            result = call_result!(edges, with_swaps(types, swaps, positions))
            if !known(result)
                # Count argument cannot convert (`hvcat((2, 2), x, 0.5, 1, 2)`): keep positions that convert alone.
                filter!(
                    position ->
                        known(call_result!(edges, with_swaps(types, swaps, (position,)))),
                    positions,
                )
                filter!(pair -> first(pair) in positions, new)
                isempty(new) && continue
                result = call_result!(edges, with_swaps(types, swaps, positions))
            end
            known(result) || continue
            # Variable type itself changes (`s = 0` then `s += x`), so call result need not. Lazy broadcast type holds
            # argument types, so `xs .+ 1` changes it; array it materializes to stays same.
            all(pair -> last(pair).position > 0, new) &&
                materialized!(edges, result) ==
                materialized!(edges, statement_type(code, index)) &&
                continue
            wide = Any[
                untracked_argument(values[position], held[position]) ?
                swapped(types[position]) : types[position] for position in eachindex(types)
            ]
            any(isnothing, wide) && continue
            absorbed = call_result!(edges, wide)
            known(absorbed) &&
            materialized!(edges, absorbed) ==
            materialized!(edges, call_result!(edges, with_swaps(wide, swaps, positions))) ||
                continue
        end
        for (_, origin) in new
            key = (origin.index, origin.position)
            haskey(found, key) || key in dropped || (found[key] = origin)
        end
    end
    return length(found) > count
end

"""
Typed code of `instance` with each of `swaps` applied to copy of lowered code; `nothing` when inference gives none.
Adds compiler edges of inference to `edges`.
"""
function converted!(
    edges::AbstractVector{Any}, instance::Core.MethodInstance, swaps::AbstractVector{Swap}
)::Union{Nothing,Core.CodeInfo}
    interpreter = Interpreter(Base.get_world_counter())
    source = CC.retrieve_code_info(instance, CC.get_inference_world(interpreter))
    isnothing(source) && return nothing
    # Copy copies statement expressions too, so edits below leave method's code alone.
    source = copy(source)
    for swap in swaps
        statement = source.code[swap.index]::Expr
        # Assignment `s = 0` holds value at argument 2.
        if swap.position == 0
            statement.args[2] = swap.value
        else
            (assigned(statement)::Expr).args[swap.position] = swap.value
        end
    end
    frame = CC.InferenceState(
        CC.InferenceResult(instance, CC.typeinf_lattice(interpreter)),
        source,
        #=cache_mode=#
        :no,
        interpreter,
    )
    isnothing(frame) && return nothing
    Base.inferencebarrier(CC.typeinf)(interpreter, frame)
    append!(edges, frame.edges)
    return CC.is_inferred(frame) ? frame.src : nothing
end

"""Type of statement `index` of typed `code`, widened."""
statement_type(code::Core.CodeInfo, index::Integer)::Type =
    CC.widenconst(code.ssavaluetypes[index])

"""
Whether `changed` code throws at reached statement that returns in `code`: weak value was index or field number.
Inference wraps unreached statement in `Core.Const`; branch that conversion turns off leaves only such statements.
"""
breaks(changed::Core.CodeInfo, code::Core.CodeInfo)::Bool =
    any(eachindex(code.code)) do index
        !(changed.code[index] isa Core.Const) &&
            statement_type(changed, index) === Union{} &&
            statement_type(code, index) !== Union{}
    end

"""Type of `argument` in typed `code`, widened."""
argument_type(
    code::Core.CodeInfo,
    @nospecialize(argument::Any),
    parameters::AbstractVector{CC.VarState},
)::Type = CC.widenconst(code_argextype(argument, code, parameters))

"""
Type of call `argument` in typed `code` or IR (`CC.argextype`). Library tuple of `cglobal` stays nested `Core.tuple`
call, which `CC.argextype` rejects: it gives tuple of element types. Other nested call fails loud.
"""
function code_argextype(
    @nospecialize(argument::Any),
    code::Union{Core.CodeInfo,CC.IRCode},
    parameters::AbstractVector{CC.VarState},
)::Any
    if argument isa Expr && argument.head === :call
        CC.argextype(argument.args[1], code, parameters) == Core.Const(Core.tuple) ||
            error("nested call in argument position: $argument")
        return Tuple{
            (
                CC.widenconst(code_argextype(element, code, parameters)) for
                element in argument.args[2:end]
            )...,
        }
    end
    return CC.argextype(argument, code, parameters)
end

"""
Store callees with position of stored value; target converts value when its element or field type is concrete.
`out .= xs .* 0.5` lowers to `materialize!`.
"""
const STORES = IdDict{Any,Int}(
    setindex! => 3,
    setfield! => 4,
    setproperty! => 4,
    push! => 3,
    pushfirst! => 3,
    append! => 3,
    fill! => 3,
    copyto! => 3,
    Base.Broadcast.materialize! => 3,
)

"""Whether typed `code` returns local variable `slot`: container stored there leaves method."""
returns_slot(code::Core.CodeInfo, slot::Core.SlotNumber)::Bool = any(
    statement ->
        statement isa Core.ReturnNode &&
        isdefined(statement, :val) &&
        resolved(code, statement.val) == slot,
    code.code,
)

"""
Value statement of typed `code` returns or stores in argument, global or returned local container: (value, store
target type, store); target `nothing` for return, store `callee => call` for container and `nothing` for global.
`nothing` for other statement.
"""
function exit_value(
    code::Core.CodeInfo,
    @nospecialize(statement::Any),
    parameters::AbstractVector{CC.VarState},
    arguments::Integer,
)::Union{Nothing,Tuple{Any,Any,Any}}
    statement isa Core.ReturnNode &&
        return isdefined(statement, :val) ? (statement.val, nothing, nothing) : nothing
    call = statement_call(statement)
    isnothing(call) && return nothing
    callee = code_argextype(call.args[1], code, parameters)
    callee isa Core.Const || return nothing
    # Lowering turns `global g = v` into `setglobal!(module, :g, v)`.
    if callee.val === Core.setglobal! && length(call.args) == 4
        owner, name = code_argextype(call.args[2], code, parameters),
        code_argextype(call.args[3], code, parameters)
        owner isa Core.Const || return nothing
        name isa Core.Const || return nothing
        return call.args[4], Core.get_binding_type(owner.val, name.val), nothing
    end
    (haskey(STORES, callee.val) && length(call.args) >= STORES[callee.val]) ||
        return nothing
    target = resolved(code, call.args[2])
    target isa Core.SlotNumber || return nothing
    # `out = Any[]; push!(out, v); out` returns what it stores.
    (
        2 <= target.id <= arguments || (target.id > arguments && returns_slot(code, target))
    ) || return nothing
    return call.args[STORES[callee.val]],
    argument_type(code, target, parameters),
    callee.val => call
end

"""Whether each variant of dictionary `target` fixes concrete stored value type."""
function dictionary_converts(@nospecialize(target::Type{<:AbstractDict}))::Bool
    target === Union{} && return false
    target isa DataType && return isconcretetype(valtype(target))
    body = Base.unwrap_unionall(target)
    if body isa Union
        return dictionary_converts(Base.rewrap_unionall(body.a, target)) &&
               dictionary_converts(Base.rewrap_unionall(body.b, target))
    end
    while body.name !== Base.typename(AbstractDict)
        body = supertype(body)
    end
    stored = body.parameters[2]
    while stored isa TypeVar
        stored = stored.ub
    end
    return isconcretetype(stored)
end

"""Whether store of `exit_value` converts value: concrete global, field, dictionary value or element type."""
function converts(
    code::Core.CodeInfo,
    @nospecialize(target::Any),
    @nospecialize(store::Any),
    parameters::AbstractVector{CC.VarState},
)::Bool
    isnothing(store) && return isconcretetype(target)
    callee, call = store
    # Identity test: `in` compares with `==`, which gives `missing` for `missing` callee.
    if !(callee === setfield! || callee === setproperty!)
        target <: AbstractDict && return dictionary_converts(target)
        return isconcretetype(eltype(target))
    end
    field = code_argextype(call.args[3], code, parameters)
    field isa Core.Const || return false
    target isa DataType || return false
    (isconcretetype(target) && hasfield(target, field.val)) || return false
    return isconcretetype(fieldtype(target, field.val))
end

"""
First statement of typed `left` that returns or stores value whose type differs in `baseline`, with `Exit` kind;
`nothing` when none. Store counts when it writes into argument, global or returned local container whose type does not
convert value (`converts`).
"""
function exit_statement(
    left::Core.CodeInfo,
    baseline::Core.CodeInfo,
    parameters::AbstractVector{CC.VarState},
    arguments::Integer,
)::Union{Nothing,Tuple{Int,Exit.T}}
    for (index, statement) in enumerate(left.code)
        exit = exit_value(left, statement, parameters, arguments)
        isnothing(exit) && continue
        value, target, store = exit
        !isnothing(target) && converts(left, target, store, parameters) && continue
        # Converted code that infers `Any` lost precision; it shows no type.
        expected = argument_type(baseline, value, parameters)
        known(expected) &&
            argument_type(left, value, parameters) != expected &&
            return index, isnothing(target) ? Exit.returned : Exit.stored
    end
    return nothing
end

"""Types of value statement `index` returns, stores or computes, in `left` and in `baseline`."""
function exit_types(
    left::Core.CodeInfo,
    baseline::Core.CodeInfo,
    parameters::AbstractVector{CC.VarState},
    arguments::Integer,
    index::Integer,
)::Tuple{Type,Type}
    exit = exit_value(left, left.code[index], parameters, arguments)
    isnothing(exit) && return statement_type(left, index), statement_type(baseline, index)
    return argument_type(left, exit[1], parameters),
    argument_type(baseline, exit[1], parameters)
end

"""Whether call result `type` can carry widened number: number, array, or lazy broadcast."""
carries_number(type::Type)::Bool =
    type !== Union{} &&
    (type <: Number || type <: AbstractArray || type <: Base.Broadcast.Broadcasted)

"""
First call of typed `left` that computes number, with other number type in `baseline`; `nothing` when none. Slot read
computes nothing: `x::T = 0.5` converts constant.
"""
function widened_statement(
    left::Core.CodeInfo, baseline::Core.CodeInfo, parameters::AbstractVector{CC.VarState}
)::Union{Nothing,Int}
    for (index, statement) in enumerate(left.code)
        call = statement_call(statement)
        isnothing(call) && continue
        found, expected = statement_type(left, index), statement_type(baseline, index)
        carries_number(found) &&
            carries_number(expected) &&
            found != expected &&
            return index
    end
    return nothing
end

"""`statement` of typed code without `Core.Const` inference wraps around unreached statement."""
unwrapped(@nospecialize(statement::Any))::Any =
    statement isa Core.Const ? statement.val : statement

"""Whether `statement` calls function `callee` (`GlobalRef`)."""
calls(@nospecialize(statement::Any), callee::GlobalRef)::Bool =
    statement isa Expr && statement.head === :call && statement.args[1] == callee

"""
Whether `isa` test `call` of `code` is conversion lowering adds for declared result or local type: `v isa T` guards
`v = Core.typeassert(convert(T, v), T)` on same slot `v`.
"""
function declared_conversion(code::Core.CodeInfo, call::Expr)::Bool
    tested = call.args[2]
    tested isa Core.SSAValue && (tested = code.code[tested.id])
    tested isa Core.SlotNumber || return false
    for statement in code.code
        statement = unwrapped(statement)
        (statement isa Expr && statement.head === :(=) && statement.args[1] == tested) ||
            continue
        assertion = statement.args[2]
        (
            calls(assertion, GlobalRef(Core, :typeassert)) &&
            assertion.args[2] isa Core.SSAValue
        ) || continue
        calls(unwrapped(code.code[assertion.args[2].id]), GlobalRef(Base, :convert)) &&
            return true
    end
    return false
end

"""Whether `argument` of `code` is result of `Core.get_binding_type`: declared type of global."""
function binding_type(
    code::Core.CodeInfo,
    @nospecialize(argument::Any),
    parameters::AbstractVector{CC.VarState},
)::Bool
    argument isa Core.SSAValue || return false
    call = statement_call(code.code[argument.id])
    return !isnothing(call) &&
           code_argextype(call.args[1], code, parameters) ==
           Core.Const(Core.get_binding_type)
end

"""Type tests that make findings `possible`: branch on type can pick other code for other input type."""
const TYPE_TESTS = Base.IdSet{Any}([isa, <:, ===, ==, !=, isequal])

"""
Whether typed `code` tests type: `x isa Float64`, `T <: Integer`, `T === Float32`, or branch on tuple length stand-in
(`length_branch`). Tests lowering adds for declared types do not count: global (`global g = v`), result (`f(x)::Real`)
and local (`y::Real = v`).
"""
function type_branch(code::Core.CodeInfo, instance::Core.MethodInstance)::Bool
    parameters = CC.sptypes_from_meth_instance(instance)
    for statement in code.code
        call = statement_call(statement)
        isnothing(call) && continue
        callee = code_argextype(call.args[1], code, parameters)
        callee isa Core.Const || continue
        callee.val in TYPE_TESTS || continue
        any(
            argument -> binding_type(code, argument, parameters), @view(call.args[2:end])
        ) && continue
        callee.val === isa && declared_conversion(code, call) && continue
        any(
            argument -> argument_type(code, argument, parameters) <: Type,
            @view(call.args[2:end]),
        ) && return true
    end
    return length_branch(code, instance, parameters)
end

"""
Push ids of SSA values and slots that `argument` of typed code reads to `values` and `slots`; whether it reads static
parameter in `lengths`. Assignment reads its value only.
"""
function reads!(
    values::AbstractVector{<:Integer},
    slots::AbstractVector{<:Integer},
    @nospecialize(argument::Any),
    lengths::BitSet,
)::Bool
    argument isa Core.SSAValue && (push!(values, argument.id); return false)
    argument isa Core.SlotNumber && (push!(slots, argument.id); return false)
    argument isa Expr || return false
    argument.head === :static_parameter && return argument.args[1] in lengths
    direct = false
    for inner in (argument.head === :(=) ? argument.args[2:2] : argument.args)
        direct |= reads!(values, slots, inner, lengths)
    end
    return direct
end

"""Type variables of `type`, outermost first: static parameter order."""
function type_variables(@nospecialize(type::Any))::Vector{TypeVar}
    found = TypeVar[]
    while type isa UnionAll
        push!(found, type.var)
        type = type.body
    end
    return found
end

"""
Whether typed `code` of `instance` branches on tuple length stand-in: static parameter of value `TUPLE_LENGTH`, or
argument whose type holds stand-in length (`chosen_length`), reaches condition through SSA values and slots, and
inference folds condition. Other length can take other branch (`N == 3`, `length(xs) == 3`). `parameters`: static
parameter types of `instance`.
"""
function length_branch(
    code::Core.CodeInfo,
    instance::Core.MethodInstance,
    parameters::AbstractVector{CC.VarState},
)::Bool
    method = instance.def::Method
    variables = type_variables(method.sig)
    # Only variable that counts tuple length takes stand-in length: `Val{N}` with `N == 2` came from call.
    lengths = BitSet(
        index for
        (index, parameter) in enumerate(parameters) if parameter.typ isa Core.Const &&
            parameter.typ.val === TUPLE_LENGTH &&
            counts_length!(method.sig, variables[index], Set{Tuple{Core.TypeName,Int}}())
    )
    units, declared = tuple_parameters(instance.specTypes), tuple_parameters(method.sig)
    arguments = 2:min(Int(method.nargs), length(units), length(declared))
    # Argument types carry static parameter length too (`NTuple{N}`): each argument starts tainted then.
    slots =
        isempty(lengths) ?
        BitSet(
            position for position in arguments if chosen_length(
                Base.unwrapva(units[position]),
                Base.rewrap_unionall(Base.unwrapva(declared[position]), method.sig),
            )
        ) : BitSet(2:Int(method.nargs))
    isempty(lengths) && isempty(slots) && return false
    # Statements that read each SSA value and slot: taint spreads along them once (worklist).
    value_users, slot_users = [Int[] for _ in code.code], [Int[] for _ in code.slotnames]
    pending, values, read_slots = Int[], Int[], Int[]
    for (index, statement) in enumerate(code.code)
        empty!(values)
        empty!(read_slots)
        reads!(values, read_slots, unwrapped(statement), lengths) && push!(pending, index)
        foreach(id -> push!(value_users[id], index), values)
        foreach(id -> push!(slot_users[id], index), read_slots)
    end
    foreach(slot -> append!(pending, slot_users[slot]), slots)
    statements = BitSet()
    while !isempty(pending)
        index = pop!(pending)
        index in statements && continue
        push!(statements, index)
        append!(pending, value_users[index])
        statement = unwrapped(code.code[index])
        Meta.isexpr(statement, :(=)) || continue
        target = statement.args[1]
        target isa Core.SlotNumber || continue
        target.id in slots && continue
        push!(slots, target.id)
        append!(pending, slot_users[target.id])
    end
    for statement in code.code
        statement = unwrapped(statement)
        statement isa Core.GotoIfNot || continue
        condition = statement.cond
        condition isa Union{Core.SSAValue,Core.SlotNumber} || continue
        condition.id in (condition isa Core.SSAValue ? statements : slots) || continue
        code_argextype(condition, code, parameters) isa Core.Const && return true
    end
    return false
end

"""
Changes typed `code` of `instance` makes by weak values (`Change`), ordered by statement and position, and whether it
tests type (`type_branch`). Adds compiler edges of every inference scan runs to `edges`. Weak value whose conversion
makes statement throw is dropped: it was index or field number there.
"""
function changes!(
    edges::AbstractVector{Any}, instance::Core.MethodInstance, code::Core.CodeInfo
)::Tuple{Vector{Change},Bool}
    parameters = CC.sptypes_from_meth_instance(instance)
    found, dropped = Dict{Tuple{Int,Int},Origin}(), Set{Tuple{Int,Int}}()
    meetings!(found, dropped, edges, code, parameters) || return Change[], false
    origins() = sort!(collect(values(found)); by=origin -> (origin.index, origin.position))
    baseline, rounds = code, 0
    while true
        baseline = converted!(edges, instance, swaps(origins()))
        if isnothing(baseline) || breaks(baseline, code)
            for (key, origin) in collect(found)
                alone = converted!(edges, instance, [swap(origin)])
                isnothing(alone) || breaks(alone, code) || continue
                push!(dropped, key)
                delete!(found, key)
            end
            baseline =
                isempty(found) ? nothing : converted!(edges, instance, swaps(origins()))
            (isnothing(baseline) || breaks(baseline, code)) && return Change[], false
        end
        (rounds += 1) < ROUNDS && meetings!(found, dropped, edges, baseline, parameters) ||
            break
    end
    arguments = Int(instance.def.nargs)
    changed = Change[]
    for origin in origins()
        rest = filter(other -> other !== origin, origins())
        left = isempty(rest) ? code : converted!(edges, instance, swaps(rest))
        isnothing(left) && continue
        exit = exit_statement(left, baseline, parameters, arguments)
        if isnothing(exit)
            widened = widened_statement(left, baseline, parameters)
            isnothing(widened) && continue
            exit = (widened, Exit.intermediate)
        end
        at, kind = exit
        push!(
            changed,
            Change(
                origin, kind, at, exit_types(left, baseline, parameters, arguments, at)...
            ),
        )
    end
    return changed, type_branch(code, instance)
end

end
