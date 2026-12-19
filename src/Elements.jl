"""
`inference` stage scan for containers built with element type that is not concrete (`types.md`, Element types from
values; `abstract-element` fix).

Construction: typed literal (`T[a, b]`, `getindex(T, a, b)`), typed comprehension (`collect(T, generator)`), and
constructor of `HELD` container type with written element type (`Dict{K, V}(pairs)`, `Vector{T}()`). Scan records
values each one holds when built (`Contents`), types that later writes of unit store into it, and whether it escapes.
"""
module Elements

using ..Facts: Facts, Contents
using ..Widening: statement_call, code_argextype, call_result!

const CC = Core.Compiler

"""Calls that store values into container at their first argument: their types count as written."""
const WRITERS = Base.IdSet{Any}([push!, pushfirst!, append!, prepend!, insert!, setindex!])

"""Calls that only read container at their arguments: container stays tracked."""
const READERS = Base.IdSet{Any}([iterate, length, isempty, getindex, haskey, get, in, keys, values, pairs, first, last, size, axes, eachindex, firstindex, lastindex, isassigned, ===, !==, isnothing])

"""Construction at statement `index`: values when built, types that later writes store, and whether container escapes."""
const Built = @NamedTuple{index::Int, contents::Contents.Type, written::Vector{Type}, escapes::Bool}

"""
Constructions in typed `code` with sparameter types `parameters` (`Built`), in statement order.
Add dependencies of untyped constructions to `edges`.
"""
function constructions!(edges::AbstractVector{Any}, code::Core.CodeInfo, parameters::AbstractVector{CC.VarState})::Vector{Built}
    found = Built[]
    for (index, statement) in enumerate(code.code)
        call = statement_call(statement)
        isnothing(call) && continue
        construction = contents!(edges, call, code, parameters)
        isnothing(construction) && continue
        (; written, escapes) = writes!(edges, code, parameters, index)
        push!(found, (index = index, contents = construction, written = written, escapes = escapes))
    end
    return found
end

"""Constant value of `argument` in typed `code`; `nothing` for argument without constant."""
function constant(@nospecialize(argument::Any), code::Core.CodeInfo, parameters::AbstractVector{CC.VarState})::Any
    found = code_argextype(argument, code, parameters)
    return found isa Core.Const ? found.val : nothing
end

"""Element type value of `argument` that is not `settled`: written element type of literal or comprehension."""
function vague_type(@nospecialize(argument::Any), code::Core.CodeInfo, parameters::AbstractVector{CC.VarState})::Bool
    type = constant(argument, code, parameters)
    return type isa Type && !Facts.settled(type)
end

"""Inferred result of `callee` on argument types `arguments`. Add lookup and method dependencies to `edges`."""
function returned!(edges::AbstractVector{Any}, @nospecialize(callee::Any), arguments::AbstractVector{Type})::Type
    types = Any[Core.Typeof(callee); arguments]
    push!(edges, Tuple{types...})
    return call_result!(edges, types)
end

"""
Values that `call` puts in container it builds (`Contents`).
Return `nothing` for a non-construction or a settled element type.
Infer construction without element type for `Untyped`, and add its dependencies to `edges`.
"""
function contents!(edges::AbstractVector{Any}, call::Expr, code::Core.CodeInfo, parameters::AbstractVector{CC.VarState})::Union{Nothing, Contents.Type}
    argument(position::Int)::Type = CC.widenconst(code_argextype(call.args[position], code, parameters))
    callee = constant(call.args[1], code, parameters)
    if callee === getindex && length(call.args) >= 2 && vague_type(call.args[2], code, parameters)
        values = Type[argument(position) for position in 3:length(call.args)]
        isempty(values) && return Contents.Empty()
        # Literal without element type promotes values of different types (`[1, 2.0]`): values change.
        allequal(values) || return Contents.Promoting()
        return Contents.Untyped(returned!(edges, Base.vect, values))
    end
    if callee === collect && length(call.args) == 3 && vague_type(call.args[2], code, parameters)
        return Contents.Untyped(returned!(edges, collect, Type[argument(3)]))
    end
    callee isa DataType || return nothing
    held = get(Facts.HELD, callee.name, 0)
    (held == 0 || all(Facts.settled, callee.parameters[1:held])) && return nothing
    length(call.args) == 1 && return Contents.Empty()
    argument(2) === UndefInitializer && return Contents.Empty()
    length(call.args) == 2 || return nothing
    return Contents.Untyped(returned!(edges, callee.name.wrapper, Type[argument(2)]))
end

"""
Whether `statement` of unoptimized code reads one of `held` values: container or its slot. Unoptimized code has slots,
no φ or π nodes; condition of branch is `Bool`.
"""
function mentions(@nospecialize(statement::Any), held::AbstractVector{Any})::Bool
    statement isa Expr && return any(argument -> argument in held || mentions(argument, held), statement.args)
    return statement isa Core.ReturnNode && isdefined(statement, :val) && statement.val in held
end

"""Element type inference proves for iterable `type`. Add lookup dependencies to `edges`."""
function iterable_element!(edges::AbstractVector{Any}, @nospecialize(type::Type))::Type
    result = returned!(edges, eltype, Type[Type{type}])
    result isa DataType && Base.isType(result) || return Any
    element = only(result.parameters)
    return element isa Type ? element : Any
end

"""Types that write `call` to `callee` stores into its first argument. Add dependencies to `edges`."""
function written_types!(edges::AbstractVector{Any}, @nospecialize(callee::Any), call::Expr, code::Core.CodeInfo, parameters::AbstractVector{CC.VarState})::Vector{Type}
    argument(position::Int)::Type = CC.widenconst(code_argextype(call.args[position], code, parameters))
    callee in (push!, pushfirst!) && return Type[argument(position) for position in 3:length(call.args)]
    callee in (append!, prepend!) && return Type[iterable_element!(edges, argument(position)) for position in 3:length(call.args)]
    callee === insert! && return Type[length(call.args) == 4 ? argument(4) : Any]
    # `setindex!(d, v, k)` stores pair into dict, value into array.
    length(call.args) >= 3 || return Type[Any]
    argument(2) <: AbstractDict && return Type[length(call.args) == 4 ? Pair{argument(4), argument(3)} : Any]
    return Type[argument(3)]
end

"""
Types that later statements of `code` write into container that statement `index` builds, and whether it escapes:
reaches statement other than read or write of `READERS` and `WRITERS` at first argument. Container in slot that
code assigns twice escapes, since later reads can see other value.
"""
function writes!(edges::AbstractVector{Any}, code::Core.CodeInfo, parameters::AbstractVector{CC.VarState}, index::Integer)::@NamedTuple{written::Vector{Type}, escapes::Bool}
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
            append!(written, written_types!(edges, callee, call, code, parameters))
        elseif !(callee in READERS)
            return (written = written, escapes = true)
        end
    end
    return (written = written, escapes = false)
end

end
