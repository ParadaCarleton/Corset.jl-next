"""
`inference` stage scan for containers built with element type that is not concrete (`types.md`, Element types from
values; `abstract-element` fix).

Construction: typed literal (`T[a, b]`, `getindex(T, a, b)`), typed comprehension (`collect(T, generator)`), and
constructor of `HELD` container type with written element type (`Dict{K, V}(pairs)`, `Vector{T}()`). Scan records
values each one holds when built (`Contents`), types that later writes of unit store into it, and whether it escapes.
"""
module Elements

using ..Facts: Facts, Contents
using ..Interpreters: Interpreter
using ..Widening: statement_call, code_argextype

const CC = Core.Compiler

"""Calls that store values into container at their first argument: their types count as written."""
const WRITERS = Base.IdSet{Any}([push!, pushfirst!, append!, prepend!, insert!, setindex!])

"""Calls that only read container at their arguments: container stays tracked."""
const READERS = Base.IdSet{Any}([iterate, length, isempty, getindex, haskey, get, in, keys, values, pairs, first, last, size, axes, eachindex, firstindex, lastindex, isassigned, ===, !==, isnothing])

"""
Construction at statement `index`: container type it declares, values when built, types that later writes store, and
whether container escapes.
"""
const Built = @NamedTuple{index::Int, declared::Type, contents::Contents.Type, written::Vector{Type}, escapes::Bool}

"""Container type that construction declares, and values it holds when built."""
const Declared = @NamedTuple{declared::Type, contents::Contents.Type}

"""
Constructions in typed `code` with sparameter types `parameters` (`Built`), in statement order. `interpreter` infers
constructions without element type.
"""
function constructions(code::Core.CodeInfo, parameters::AbstractVector{CC.VarState}, interpreter::Interpreter)::Vector{Built}
    found = Built[]
    for (index, statement) in enumerate(code.code)
        call = statement_call(statement)
        isnothing(call) && continue
        construction = contents(call, code, parameters, interpreter)
        isnothing(construction) && continue
        (; written, escapes) = writes(code, parameters, index)
        push!(found, (index = index, declared = construction.declared, contents = construction.contents, written = written, escapes = escapes))
    end
    return found
end

"""Constant value of `argument` in typed `code`; `nothing` for argument without constant."""
function constant(@nospecialize(argument::Any), code::Core.CodeInfo, parameters::AbstractVector{CC.VarState})::Any
    found = code_argextype(argument, code, parameters)
    return found isa Core.Const ? found.val : nothing
end

"""
Written element type of literal or comprehension at `argument`, when it is not `settled`; else `nothing`.
"""
function vague_type(@nospecialize(argument::Any), code::Core.CodeInfo, parameters::AbstractVector{CC.VarState})::Union{Nothing, Type}
    type = constant(argument, code, parameters)
    return type isa Type && !Facts.settled(type) ? type : nothing
end

"""Constructor `callee` with its `held` parameters free: `Vector{T}` gives `Vector`, `Dict{K, V}` gives `Dict`."""
function untyped_constructor(callee::DataType, held::Int)::Type
    variables = [TypeVar(Symbol(:held, position)) for position in 1:held]
    return foldr(UnionAll, variables; init = callee.name.wrapper{variables..., callee.parameters[(held + 1):end]...})
end

"""Type that `interpreter` infers for call of `callee` with argument types `arguments`."""
function returned(interpreter::Interpreter, @nospecialize(callee::Any), arguments::AbstractVector{Type})::Type
    # Barrier: inferred call of compiler entry joins invalidation edges of every package that extends compiler.
    return Base.inferencebarrier(CC._return_type)(interpreter, Tuple{Core.Typeof(callee), arguments...})::Type
end

"""
Container type that `call` declares and values it puts in container (`Declared`); `nothing` when `call` builds no
container with written element type that is not `settled`. `Untyped` type comes from inference by `interpreter` of
construction without element type.
"""
function contents(call::Expr, code::Core.CodeInfo, parameters::AbstractVector{CC.VarState}, interpreter::Interpreter)::Union{Nothing, Declared}
    argument(position::Int)::Type = CC.widenconst(code_argextype(call.args[position], code, parameters))
    values = Type[argument(position) for position in 3:length(call.args)]
    callee = constant(call.args[1], code, parameters)
    element = length(call.args) >= 2 && callee in (getindex, collect) ? vague_type(call.args[2], code, parameters) : nothing
    if callee === getindex && !isnothing(element)
        isempty(values) && return (declared = Vector{element}, contents = Contents.Empty())
        # Literal without element type promotes values of different types (`[1, 2.0]`): values change.
        allequal(values) || return (declared = Vector{element}, contents = Contents.Promoting())
        return (declared = Vector{element}, contents = Contents.Untyped(returned(interpreter, Base.vect, values)))
    end
    if callee === collect && !isnothing(element) && length(values) == 1
        return (declared = Vector{element}, contents = Contents.Untyped(returned(interpreter, collect, values)))
    end
    callee isa DataType || return nothing
    held = get(Facts.HELD, callee.name, 0)
    (held == 0 || all(Facts.settled, callee.parameters[1:held])) && return nothing
    (length(call.args) == 1 || argument(2) === UndefInitializer) && return (declared = callee, contents = Contents.Empty())
    pushfirst!(values, argument(2))
    return (declared = callee, contents = Contents.Untyped(returned(interpreter, untyped_constructor(callee, held), values)))
end

"""
Whether `statement` of unoptimized code reads one of `held` values: container or its slot. Unoptimized code has slots,
no φ or π nodes; condition of branch is `Bool`.
"""
function mentions(@nospecialize(statement::Any), held::AbstractVector{Any})::Bool
    statement isa Expr && return any(argument -> argument in held || mentions(argument, held), statement.args)
    return statement isa Core.ReturnNode && isdefined(statement, :val) && statement.val in held
end

"""Types that write `call` to `callee` (in `WRITERS`) stores into container at its first argument."""
function written_types(callee::Any, call::Expr, code::Core.CodeInfo, parameters::AbstractVector{CC.VarState})::Vector{Type}
    argument(position::Int)::Type = CC.widenconst(code_argextype(call.args[position], code, parameters))
    callee in (push!, pushfirst!) && return Type[argument(position) for position in 3:length(call.args)]
    callee in (append!, prepend!) && return Type[eltype(argument(position)) for position in 3:length(call.args)]
    callee === insert! && return Type[argument(4)]
    # `setindex!(d, v, k)` stores pair into dict, value into array.
    argument(2) <: AbstractDict && return Type[length(call.args) == 4 ? Pair{argument(4), argument(3)} : Any]
    return Type[argument(3)]
end

"""
Types that later statements of `code` write into container that statement `index` builds, and whether it escapes:
reaches statement other than read or write of `READERS` and `WRITERS` at first argument. Container in slot that
code assigns twice escapes, since later reads can see other value.
"""
function writes(code::Core.CodeInfo, parameters::AbstractVector{CC.VarState}, index::Int)::@NamedTuple{written::Vector{Type}, escapes::Bool}
    written, held, statement = Type[], Any[Core.SSAValue(index)], code.code[index]
    if statement isa Expr && statement.head === :(=)
        slot = statement.args[1]
        assignments = count(other -> other isa Expr && other.head === :(=) && other.args[1] == slot, code.code)
        (slot isa Core.SlotNumber && assignments == 1) || return (written = written, escapes = true)
        push!(held, slot)
        # Unoptimized code loads slot into SSA value before each use.
        append!(held, Core.SSAValue(position) for (position, other) in enumerate(code.code) if other == slot)
    end
    for (position, other) in enumerate(code.code)
        (position == index || other in held || !mentions(other, held)) && continue
        call = statement_call(other)
        isnothing(call) && return (written = written, escapes = true)
        callee = constant(call.args[1], code, parameters)
        operands = [operand for operand in 2:length(call.args) if call.args[operand] in held]
        if callee in WRITERS && operands == [2]
            append!(written, written_types(callee, call, code, parameters))
        elseif !(callee in READERS)
            return (written = written, escapes = true)
        end
    end
    return (written = written, escapes = false)
end

end
