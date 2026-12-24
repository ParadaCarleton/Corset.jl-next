# Facts of methods and lowered code: tuple parameters, argument types, values of lowered operands.

"""
Parameters of tuple type `type` under its `where`: callee type, then argument types. Declared result type lets callers
infer `SimpleVector`; with `Any`, they dispatch at run time, and package that loads later can invalidate them.
"""
tuple_parameters(type::Type)::Core.SimpleVector = Base.unwrap_unionall(type).parameters

"""Positional arguments of `method` as source declares them: signature expands `Vararg{T, N}` into `N` parameters, `nargs` does not."""
source_arguments(method::Method)::Int = Int(method.nargs) - 1

"""Value local `slot` gets in lowered `code` when one statement assigns it; else `nothing`."""
function assigned_once(code::AbstractVector, slot::Core.SlotNumber)::Any
    found = nothing
    for statement in code
        statement isa Expr || continue
        (statement.head === :(=) && statement.args[1] == slot) || continue
        isnothing(found) || return nothing
        found = Some(statement.args[2])
    end
    return isnothing(found) ? nothing : something(found)
end

"""
Value of `operand` in lowered `code`: global it names, directly, through statement, through local assigned once or
as `Module.name`; else `nothing`.
"""
function lowered_value(code::AbstractVector, operand::Any)::Any
    Base.require_one_based_indexing(code)
    # Lowering reads local into statement of its own: `%4 = _3`.
    operand isa Core.SSAValue && (operand = code[operand.id])
    operand isa Core.SlotNumber && (operand = assigned_once(code, operand))
    operand isa Core.SSAValue && (operand = code[operand.id])
    operand isa GlobalRef &&
        return isdefined(operand.mod, operand.name) ? getglobal(operand.mod, operand.name) :
               nothing
    # Lowering turns `Base.f` into `getproperty(Base, :f)`.
    operand isa Expr || return nothing
    (
        operand.head === :call &&
        length(operand.args) == 3 &&
        lowered_value(code, operand.args[1]) isa typeof(getproperty)
    ) || return nothing
    owner, name = lowered_value(code, operand.args[2]), operand.args[3]
    owner isa Module || return nothing
    name isa QuoteNode || return nothing
    symbol = name.value
    symbol isa Symbol || return nothing
    return isdefined(owner, symbol) ? getglobal(owner, symbol) : nothing
end

"""
Type of argument `position` of `method`, wrapped in signature `where`: element type for `Vararg`, bound for type variable.
`nothing` when method has no such argument. Julia reduces `T where T <: Walk` to `Walk`, and drops type variables
argument does not use. One line: inlined calls leave `function` line of longer form uncovered.
"""
argument_type(method::Method, position::Integer)::Union{Nothing,Type} = (
    parameters=tuple_parameters(method.sig);
    length(parameters) > position ?
    Base.rewrap_unionall(Base.unwrapva(parameters[position + 1]), method.sig) : nothing
)

"""
Argument position name trust lets `method` write (`effects.md`, Writes, source 3).
Choose first argument whose declared type can hold non-callable values, such as streams and locks.
Positions start at 1 after callee. Return `nothing` when every argument is callable.
"""
function subject_position(method::Method)::Union{Nothing,Int}
    for position in 1:(length(tuple_parameters(method.sig)) - 1)
        something(argument_type(method, position)) <: Base.Callable || return position
    end
    return nothing
end
