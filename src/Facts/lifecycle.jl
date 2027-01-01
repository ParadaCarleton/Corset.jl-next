using ConcreteStructs: @concrete
using AutoHashEquals: @auto_hash_equals

# Facts of `lifecycle` stage (`lifecycle.md`): arrays that package methods allocate, and events on each.

"""Kind of array allocation (`lifecycle.md`, Allocations); `field` is load of field array (`lifecycle.md`, Field arrays)."""
@enumx AllocationKind undef filled broadcast collected slice copied field

"""
Kind of array event (`lifecycle.md`, Events): `shape` read, element `read`, `write`, `resize`, `escape`, or `joined` by
`φ` node, after which uses stay unseen.
"""
@enumx ArrayEventKind shape read write resize escape joined

"""Elements that read or write covers: `whole` array, `element` at constant indices, or `unknown`."""
@enumx Coverage whole element unknown

"""
Path of event from its allocation (`lifecycle.md`, Paths): `sure` (runs once on every path that returns), `branch`
(allocation run can skip it), or `loop` (loop that allocation lies outside repeats it).
"""
@enumx ArrayPath sure branch loop

"""
Event on allocated array: statement span, kind, coverage, constant index tuple of `element` coverage, path, Base function
statement calls (`nothing`: other callee or no call), first position of array among positional call operands (`nothing`:
no call or splat), Base function call takes as first operand (`operator`: `vcat` in `reduce(vcat, a)`), whether event
acts through view or wrapper of array (`view`), and source statement that orders events (`order`). Integers share one type,
so event has one type for any mix of `nothing` fields: code that reads events compiles once.
"""
struct ArrayEvent{I<:Integer,V<:AbstractVector{I}}
    span::Span
    kind::ArrayEventKind.T
    coverage::Coverage.T
    indices::V
    path::ArrayPath.T
    callee::Union{Nothing,Symbol}
    position::Union{Nothing,I}
    operator::Union{Nothing,Symbol}
    view::Bool
    order::I
end

"""`ArrayEvent` with concrete type parameters, for container elements."""
const PlainArrayEvent = ArrayEvent{Int,Vector{Int}}

"""
Rebind pair (F41): span of array before loop that loop `φ` joins with this broadcast; whether every array operand of
broadcast is that `φ` value (`same_axes`), so `.=` keeps axes; whether both arrays have one concrete type (`same_type`);
and whether loop alone sees them (`exclusive`): no code reads old array after rebind, and none escapes but by return.
"""
struct Rebind
    earlier::Span
    same_axes::Bool
    same_type::Bool
    exclusive::Bool
end

"""
Field of package struct (`lifecycle.md`, Field arrays): name of struct family (`type_key`) and field name. Load with
field name that is no constant has name `nothing`: it can load any field.
"""
@auto_hash_equals struct FieldKey{T<:AbstractString}
    type::T
    name::Union{Nothing,Symbol}
end

"""`FieldKey` with concrete type parameters, for container elements."""
const PlainFieldKey = FieldKey{String}

"""
Field load whose receiver can be several structs (`Union`, abstract type, `Any`): receiver type, field name (`nothing`:
any field), and `custom` receiver types that package `getproperty` methods serve (name there can mean any field).
"""
@auto_hash_equals struct OpenLoad
    receiver::Type
    name::Union{Nothing,Symbol}
    custom::Type
end

"""Key of struct family of `type` in `FieldKey`: module path and name, same for each parameter and for copy of module."""
type_key(type::DataType)::String = "$(type.name.module).$(type.name.name)"

"""
Struct field that array comes from: `None` for allocation, `Known` field of one struct, or `Open` load whose receiver
can be several structs.
"""
@data FieldSource begin
    None()
    Known(PlainFieldKey)
    Open(OpenLoad)
end
@derive FieldSource[Hash, Eq, Show]

"""
Dimensions of array: `Constant` sizes (none: zero-dimensional array), or `Unknown` when size is not constant, comes from
other array (`similar(x)`) or from field load.
"""
@data Dimensions begin
    Constant(Vector{Int})
    Unknown()
end
@derive Dimensions[Hash, Eq, Show]

"""
Array allocation or field load in package method. Span and source statement locate it. Source statement stays same
across units. Events follow source statement order. Rebind pair is `nothing` when absent.
"""
@concrete struct ArrayLife
    site::Span
    statement <: Integer
    kind::AllocationKind.T
    field::FieldSource.Type
    dimensions::Dimensions.Type
    events <: AbstractVector{<:ArrayEvent}
    rebind::Union{Nothing,Rebind}
end

"""`ArrayLife` with concrete type parameters, for container elements."""
const PlainArrayLife = ArrayLife{Int,Vector{PlainArrayEvent}}

"""Arrays that one package method allocates, over its units."""
@concrete struct MethodArrays
    site <: MethodSite
    arrays <: AbstractVector{<:ArrayLife}
end

"""`MethodArrays` with concrete type parameters, for container elements."""
const PlainMethodArrays = MethodArrays{PlainMethodSite,Vector{PlainArrayLife}}

"""
`lifecycle` stage facts: arrays of each package method that allocates or loads one, scratch fields of package
(`lifecycle.md`, Field arrays) in key order, and blind spots of stage.
"""
@concrete struct LifecycleFacts
    methods <: AbstractVector{<:MethodArrays}
    scratch <: AbstractVector{<:FieldKey}
    blind_spots <: AbstractVector{<:BlindSpot}
end

"""Lifecycle facts of run without `lifecycle` stage: no arrays, no scratch fields."""
LifecycleFacts()::LifecycleFacts =
    LifecycleFacts(PlainMethodArrays[], PlainFieldKey[], BlindSpot{String}[])
