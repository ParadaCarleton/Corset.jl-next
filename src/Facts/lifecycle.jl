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
acts through view or wrapper of array (`view`), and source statement that orders events (`order`).
"""
struct ArrayEvent
    span::Span
    kind::ArrayEventKind.T
    coverage::Coverage.T
    indices::Vector{Int}
    path::ArrayPath.T
    callee::Union{Nothing, Symbol}
    position::Union{Nothing, Int}
    operator::Union{Nothing, Symbol}
    view::Bool
    order::Int
end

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
@auto_hash_equals struct FieldKey
    type::String
    name::Union{Nothing, Symbol}
end

"""
Field load whose receiver can be several structs (`Union`, abstract type, `Any`): receiver type, field name (`nothing`:
any field), and `custom` receiver types that package `getproperty` methods serve (name there can mean any field).
"""
@auto_hash_equals struct OpenLoad
    receiver::Type
    name::Union{Nothing, Symbol}
    custom::Type
end

"""Key of struct family of `type` in `FieldKey`: module path and name, same for each parameter and for copy of module."""
type_key(type::DataType)::String = "$(type.name.module).$(type.name.name)"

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
Array that package method allocates or loads from field: allocation span, source statement of allocation (`statement`:
same in each unit), kind, loaded field (`nothing` for allocation; `OpenLoad` for receiver of several structs),
dimensions, events in source statement order, and rebind pair (`nothing`: none).
"""
struct ArrayLife
    site::Span
    statement::Int
    kind::AllocationKind.T
    field::Union{Nothing, FieldKey, OpenLoad}
    dimensions::Dimensions.Type
    events::Vector{ArrayEvent}
    rebind::Union{Nothing, Rebind}
end

"""Arrays that one package method allocates, over its units."""
struct MethodArrays
    site::MethodSite
    arrays::Vector{ArrayLife}
end

"""
`lifecycle` stage facts: arrays of each package method that allocates or loads one, scratch fields of package
(`lifecycle.md`, Field arrays) in key order, and blind spots of stage.
"""
struct LifecycleFacts
    methods::Vector{MethodArrays}
    scratch::Vector{FieldKey}
    blind_spots::Vector{BlindSpot}
end

"""Lifecycle facts of run without `lifecycle` stage: no arrays, no scratch fields."""
LifecycleFacts()::LifecycleFacts = LifecycleFacts(MethodArrays[], FieldKey[], BlindSpot[])
