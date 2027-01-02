# Facts of `inference` stage on containers built with element type that is not concrete (`types.md`, Element types from values).

using ConcreteStructs: @concrete
"""Container type names, each with count of leading parameters that name what it holds: element, or key and value."""
const HELD = Dict{Core.TypeName,Int}(
    Base.unwrap_unionall(Array).name => 1,
    Base.unwrap_unionall(Set).name => 1,
    Base.unwrap_unionall(Base.IdSet).name => 1,
    Base.unwrap_unionall(Dict).name => 2,
    Base.unwrap_unionall(IdDict).name => 2,
)

"""
Abstract element types that pass: `Any`, and types whose values each have own type (`Type`, `Function`, `Exception`).
Container of such values has no concrete element type to name.
"""
const OWN_TYPED = (Any, Type, Function, Exception)

"""
Whether container of `type` needs no other element type.
Empty union, concrete types, `OWN_TYPED` types and unions of such types qualify.
Tuple qualifies when all its parameters qualify.
"""
function settled(type::Type)::Bool
    (type === Union{} || isconcretetype(type) || any(own -> type === own, OWN_TYPED)) &&
        return true
    type isa Union && return all(settled, Base.uniontypes(type))
    return type isa DataType &&
           type.name === Tuple.name &&
           all(parameter -> parameter isa Type && settled(parameter), type.parameters)
end

"""
Values that container holds when built. `Empty`: none (`T[]`, `Vector{T}()`, `Vector{T}(undef, n)`).
`Filled`: none when built, and each write of unit stores value of one concrete type. Container of that type has `type`.
`Untyped`: inference gives `type` for construction without element type.
`Promoting`: literal values differ in type, so literal without element type converts them to common type.
`Overloaded`: package method can take construction without element type, or handle use of container before or after fix.
"""
@data Contents begin
    Empty()
    struct Filled
        type::Type
    end
    struct Untyped
        type::Type
    end
    Promoting()
    Overloaded()
end

"""
Result annotation `f(x)::T` that container passes through: `type` is `T` (`Any` when inference does not know it).
`returned` holds types of all values that unit returns through it, before conversion to `T`. `Any` stands for return that
unit with `chosen` argument types never reaches: other callers can.
"""
@concrete struct ResultAnnotation
    type::Type
    returned <: AbstractVector{<:Type}
end

"""`ResultAnnotation` with concrete type parameters, for container elements."""
const PlainResultAnnotation = ResultAnnotation{Vector{Type}}

"""
Construction in package unit of container whose element type is not `settled` (`inference` stage fact).
`span` locates construction: exact where syntax node spells it, else `line` for construction alone on its line in unit.
`declared` is container type construction names (`Vector{Real}` for `Real[]`). `contents` describes values when built.
`written` holds types that writes of unit store; `Any` stands for use that can write unseen (unknown call, closure).
`converted` holds target types of `convert` calls on it. `result` holds the result annotation separately.
`escapes` marks use beyond known reads and writes: return, array-valued read, or unknown use.
`chosen`: unit signature is narrower than method signature. Other callers can give other values and writes.
Units of one method can disagree, so each unit keeps own fact.
"""
@concrete struct ElementValues
    span::Span
    declared::Type
    contents::Contents.Type
    written <: AbstractVector{<:Type}
    converted <: AbstractVector{<:Type}
    result <: Option{<:ResultAnnotation}
    escapes::Bool
    chosen::Bool
end

"""`ElementValues` with concrete type parameters, for container elements."""
const PlainElementValues = ElementValues{
    Vector{Type},Vector{Type},Option{PlainResultAnnotation}
}
