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
without element type converts them to common type.
"""
@data Contents begin
    Empty()
    struct Untyped
        type::Type
    end
    Promoting()
end

"""
Construction in package unit of container whose element type is not `settled` (`inference` stage fact): `span` of
construction, container type it declares (`Vector{Real}` for `Real[]`), values it holds when built (`Contents`), types
that later writes of unit store (`written`), and whether container reaches use that can write into it unseen
(`escapes`): call outside known reads and writes, field, return. One fact per unit: units of one method can disagree.
Span is exact where syntax node spells construction; else `line` precision, kept only for construction alone on its
line in unit.
"""
struct ElementValues
    span::Span
    declared::Type
    contents::Contents.Type
    written::Vector{Type}
    escapes::Bool
end
