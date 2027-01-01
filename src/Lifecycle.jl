"""`lifecycle` stage (`lifecycle.md`): arrays of each package method, merged over array events of its units."""
module Lifecycle

using AutoHashEquals: @auto_hash_equals
using Moshi.Match: @match
using ..Facts:
    ArrayEvent,
    PlainArrayEvent,
    ArrayEventKind,
    ArrayLife,
    PlainArrayLife,
    Dimensions,
    ArrayPath,
    BlindSpot,
    Coverage,
    FieldKey,
    FieldSource,
    PlainFieldKey,
    LifecycleFacts,
    MethodArrays,
    PlainMethodArrays,
    MethodSite,
    OpenLoad,
    PackageFacts,
    Rebind,
    Span,
    StructSite,
    argument_type,
    tuple_parameters,
    type_key
using ..Effects: HOLD_DEPTH, UnitEffects, can_hold

"""Blind spot cause of array in generated method: units lower other code, so no statement names one array over them."""
const GENERATED_ARRAY = "generated method allocates or loads array"

"""
Merge key of array over units: allocation span bytes, source statement, and loaded field. Mapping can give two
allocations one span; units of abstract argument can load field of other struct at one statement.
"""
@auto_hash_equals struct ArrayKey{F<:AbstractString,F2<:Integer,L<:Integer,S<:Integer}
    file::F
    first_byte::F2
    last_byte::L
    statement::S
    field::FieldSource.Type
end

"""`ArrayKey` with concrete type parameters, for container elements."""
const PlainArrayKey = ArrayKey{String,Int,Int,Int}

"""Merge key of `array` (`ArrayKey`)."""
array_key(array::ArrayLife)::ArrayKey = ArrayKey(
    array.site.file,
    array.site.first_byte,
    array.site.last_byte,
    array.statement,
    array.field,
)

"""
Order of `key`: `FieldKey` has no `isless`, so loads from two structs at one statement compare by type and name;
`OpenLoad` comes after, by receiver text.
"""
function sort_key(key::ArrayKey)::Tuple{String,Int,Int,Int,Int,String,String}
    head = (key.file, key.first_byte, key.last_byte, key.statement)
    return @match key.field begin
        FieldSource.None() => (head..., 0, "", "")
        FieldSource.Known(field) => (head..., 0, field.type, string(field.name))
        FieldSource.Open(load) => (head..., 1, string(load.receiver), string(load.name))
    end
end

"""
Merge key of event over units: every field but path. Integers share one type as in `ArrayEvent`, so hash table code
compiles once for any mix of `nothing` fields; tuple key would compile once per mix.
"""
@auto_hash_equals struct EventKey{I<:Integer,V<:AbstractVector{I}}
    span::Span
    kind::ArrayEventKind.T
    coverage::Coverage.T
    indices::V
    callee::Union{Nothing,Symbol}
    position::Union{Nothing,I}
    operator::Union{Nothing,Symbol}
    view::Bool
    order::I
end

"""`EventKey` with concrete type parameters, for container elements."""
const PlainEventKey = EventKey{Int,Vector{Int}}

"""Merge key of `event` over units (`EventKey`)."""
event_key(event::ArrayEvent)::EventKey = EventKey(
    event.span,
    event.kind,
    event.coverage,
    event.indices,
    event.callee,
    event.position,
    event.operator,
    event.view,
    event.order,
)

"""Rebind pair that every unit gives (`nothing` when one gives none); each condition holds only when it does in each."""
function merged_rebind(
    pairs::AbstractVector{<:Union{Nothing,Rebind}}
)::Union{Nothing,Rebind}
    any(isnothing, pairs) && return nothing
    earlier = unique(pair.earlier for pair in pairs)
    length(earlier) == 1 || return nothing
    return Rebind(
        only(earlier),
        all(pair -> pair.same_axes, pairs),
        all(pair -> pair.same_type, pairs),
        all(pair -> pair.exclusive, pairs),
    )
end

"""
One array from its facts in each unit of method: events of all units, each once with worst path; event that some unit
lacks is `branch` at best, since that unit skips it. Dimensions and rebind pair only when units agree.
"""
function merged_array(units::AbstractVector{<:ArrayLife})::ArrayLife
    events, present = Dict{PlainEventKey,PlainArrayEvent}(), Dict{PlainEventKey,BitSet}()
    for (position, unit) in enumerate(units), event in unit.events
        key = event_key(event)
        found = get(events, key, event)
        events[key] = Int(event.path) > Int(found.path) ? event : found
        push!(get!(BitSet, present, key), position)
    end
    for key in collect(keys(events))
        event = events[key]
        (length(present[key]) < length(units) && event.path == ArrayPath.sure) || continue
        events[key] = ArrayEvent(
            event.span,
            event.kind,
            event.coverage,
            event.indices,
            ArrayPath.branch,
            event.callee,
            event.position,
            event.operator,
            event.view,
            event.order,
        )
    end
    ordered = sort!(
        collect(values(events));
        by=event ->
            (event.order, event.span.first_byte, event.span.last_byte, Int(event.kind)),
    )
    dimensions =
        allequal(unit.dimensions for unit in units) ? first(units).dimensions :
        Dimensions.Unknown()
    return ArrayLife(
        first(units).site,
        first(units).statement,
        first(units).kind,
        first(units).field,
        dimensions,
        ordered,
        merged_rebind(Union{Nothing,Rebind}[unit.rebind for unit in units]),
    )
end

"""
Whether field array of each load `array` holds no state between calls (`lifecycle.md`, Field arrays): no escape, join
or resize (length persists), and `sure` `whole` write on array itself before first `read` or `isassigned` (slot state).
"""
function refilled(array::ArrayLife)::Bool
    any(
        event -> event.kind in
        (ArrayEventKind.escape, ArrayEventKind.joined, ArrayEventKind.resize),
        array.events,
    ) && return false
    filled(event::ArrayEvent)::Bool =
        event.kind == ArrayEventKind.write &&
        event.coverage == Coverage.whole &&
        event.path == ArrayPath.sure &&
        !event.view
    reads(event::ArrayEvent)::Bool =
        event.kind == ArrayEventKind.read ||
        (event.kind == ArrayEventKind.shape && event.callee === :isassigned)
    first_fill = findfirst(filled, array.events)
    unread =
        isnothing(first_fill) ? array.events :
        @view(array.events[1:(something(first_fill) - 1)])
    return !any(reads, unread)
end

"""
Whether text of package method `site` can name field `name`: `.name`, `:name`, or `getfield` or `getproperty` call,
whose name operand can be any field.
"""
function names_field(site::MethodSite, name::Symbol)::Bool
    text = site.file.text[site.span.first_byte:site.span.last_byte]
    return occursin(
        Regex("[.:]\\s*\\Q$(name)\\E(?![\\p{L}\\p{N}_!])|\\bget(field|property)\\b"), text
    )
end

"""
Whether package method `site` can reach value of struct `type` through callable or argument: its type meets struct, or
can hold it (`Any` does both). Callable object `(w::W)()` reaches `W`.
"""
function reaches_struct(site::MethodSite, @nospecialize(type::Type))::Bool
    arguments = length(tuple_parameters(site.method.sig)) - 1
    reaches(argument::Type)::Bool =
        typeintersect(argument, type) !== Union{} || can_hold(argument, type, HOLD_DEPTH)
    callable = Base.rewrap_unionall(
        Base.unwrapva(tuple_parameters(site.method.sig)[1]), site.method.sig
    )
    return reaches(callable) || any(
        position -> reaches(something(argument_type(site.method, position))), 1:arguments
    )
end

"""Load whose receiver can be several structs, and whether it is `refilled` (`full`)."""
const OpenRefill = @NamedTuple{load::OpenLoad, full::Bool}

"""
Loads of struct fields in `methods`: field of each load (`loads`), fields that some load does not refill (`failed`), and
loads whose receiver can be several structs, each with whether it is `refilled` (`open`).
"""
const FieldLoads = @NamedTuple{
    loads::Vector{PlainFieldKey}, failed::Set{PlainFieldKey}, open::Vector{OpenRefill}
}

"""Loads of struct fields in `methods` (`FieldLoads`)."""
function field_loads(methods::AbstractVector{<:MethodArrays})::FieldLoads
    found = FieldLoads((PlainFieldKey[], Set{PlainFieldKey}(), OpenRefill[]))
    for method in methods, array in method.arrays
        full = refilled(array)
        @match array.field begin
            FieldSource.None() => nothing
            FieldSource.Known(key) => begin
                push!(found.loads, key)
                if !full
                    push!(found.failed, key)
                end
            end
            FieldSource.Open(load) => push!(found.open, (; load, full))
        end
    end
    return found
end

"""
Scratch fields of package (`lifecycle.md`, Field arrays), in key order: fields that `methods` load, where each load is
`refilled`, no load of struct has field name that is no constant, and no `unproven` method can name field or reach
struct (`reaches_struct`). `OpenLoad` that is not refilled, or has no name, fails field of its name (any field) in each
struct its receiver meets; struct that its `custom` type meets fails every field. Field of struct missing from `structs`
fails, as does field not declared `Array`: write that proof cannot see can change length of other array type, and shape
read before refill sees it.
"""
function scratch_fields(
    methods::AbstractVector{<:MethodArrays},
    unproven::AbstractVector{<:MethodSite},
    structs::AbstractVector{<:StructSite},
)::Vector{FieldKey}
    (; loads, failed, open) = field_loads(methods)
    dynamic = Set{String}(key.type for key in loads if isnothing(key.name))
    types = Dict{String,Type}(
        type_key(Base.unwrap_unionall(site.type)::DataType) => site.type for site in structs
    )
    function opened(key::FieldKey)::Bool
        meets(type::Type)::Bool = typeintersect(type, types[key.type]) !== Union{}
        return any(
            ((; load, full),) ->
                meets(load.receiver) && (
                    isnothing(load.name) ||
                    meets(load.custom) ||
                    (load.name === key.name && !full)
                ),
            open,
        )
    end
    function kept(key::FieldKey)::Bool
        (key in failed || key.type in dynamic || !haskey(types, key.type) || opened(key)) &&
            return false
        declared = fieldtype(
            Base.unwrap_unionall(types[key.type])::DataType, something(key.name)
        )
        # Parameter field (`buffer::T` with `T <: Vector`, or `T <: S <: Vector`) holds subtype of its bound.
        bound = declared
        while bound isa TypeVar
            bound = bound.ub
        end
        (bound isa Type && bound <: Array) || return false
        return !any(
            site ->
                names_field(site, something(key.name)) ||
                reaches_struct(site, types[key.type]),
            unproven,
        )
    end
    return sort!(
        unique!(filter!(kept, filter(key -> !isnothing(key.name), loads)));
        by=key -> (key.type, something(key.name)),
    )
end

"""
`lifecycle` stage facts of `package` from effects records of its units with their methods, in inference order
(`Effects.effects_facts`). Units without verdict give no arrays, and leave their method unproven for scratch fields,
as do generated methods and methods without units. Arrays of generated method give one blind spot.
"""
function lifecycle_facts(
    package::PackageFacts,
    records::AbstractVector{<:Pair{Method,<:Union{Nothing,UnitEffects}}},
)::LifecycleFacts
    found, generated, unverified = IdDict{
        Method,Dict{PlainArrayKey,Vector{PlainArrayLife}}
    }(),
    Base.IdSet{Method}(),
    Base.IdSet{Method}()
    for (method, record) in records
        (isnothing(record) || !record.verdict) && (push!(unverified, method); continue)
        isempty(record.arrays) && continue
        if Base.hasgenerator(method)
            push!(generated, method)
            continue
        end
        arrays = get!(Dict{PlainArrayKey,Vector{PlainArrayLife}}, found, method)
        foreach(
            array -> push!(get!(Vector{PlainArrayLife}, arrays, array_key(array)), array),
            record.arrays,
        )
    end
    methods = PlainMethodArrays[]
    for site in package.methods
        arrays = get(found, site.method, nothing)
        (isnothing(arrays) || isempty(arrays)) && continue
        push!(
            methods,
            MethodArrays(
                site,
                PlainArrayLife[
                    merged_array(arrays[key]) for
                    key in sort!(collect(keys(arrays)); by=sort_key)
                ],
            ),
        )
    end
    analyzed = Base.IdSet{Method}(first(record) for record in records)
    unproven = eltype(package.methods)[
        site for site in package.methods if site.method in unverified ||
            Base.hasgenerator(site.method) ||
            !(site.method in analyzed)
    ]
    return LifecycleFacts(
        methods,
        scratch_fields(methods, unproven, package.structs),
        BlindSpot{String}[
            BlindSpot(GENERATED_ARRAY, site.span) for
            site in package.methods if site.method in generated
        ],
    )
end

end
