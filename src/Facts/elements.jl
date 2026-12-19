# Facts of `inference` stage on containers built with element type that is not concrete (`types.md`, Element types from values).

"""Container type names, each with count of leading parameters that name what it holds: element, or key and value."""
const HELD = Dict{Core.TypeName, Int}(
    Base.unwrap_unionall(Array).name => 1, Base.unwrap_unionall(Set).name => 1, Base.unwrap_unionall(Base.IdSet).name => 1,
    Base.unwrap_unionall(Dict).name => 2, Base.unwrap_unionall(IdDict).name => 2,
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
    (type === Union{} || isconcretetype(type) || any(own -> type === own, OWN_TYPED)) && return true
    type isa Union && return all(settled, Base.uniontypes(type))
    return type isa DataType && type.name === Tuple.name && all(parameter -> parameter isa Type && settled(parameter), type.parameters)
end

"""
Values that container holds when built. `Empty`: none (`T[]`, `Vector{T}()`, `Vector{T}(undef, n)`). `Untyped`:
construction without element type gives `type`, from inference. `Promoting`: literal values differ in type, so literal
without element type converts them to common type. `Overloaded`: package method can take construction without element
type, or reads or writes container once it takes inferred type; fix would change behavior.
"""
@data Contents begin
    Empty()
    struct Untyped
        type::Type
    end
    Promoting()
    Overloaded()
end

"""
Construction in package unit of container whose element type is not `settled` (`inference` stage fact).
`span` locates construction: exact where syntax node spells it, else `line` for construction alone on its line in unit.
`declared` is container type construction names (`Vector{Real}` for `Real[]`). `contents` describes values when built.
`written` holds types that known writes of unit store. `converted` holds target types of `convert` calls on it.
`escapes` marks uses beyond known reads and writes. `chosen`: unit signature is narrower than method signature
(stand-in, or call that package makes), so other callers can give other values and writes.
Field stores and returns are such uses. Units of one method can disagree, so each unit keeps own fact.
"""
struct ElementValues
    span::Span
    declared::Type
    contents::Contents.Type
    written::Vector{Type}
    converted::Vector{Type}
    escapes::Bool
    chosen::Bool
end
