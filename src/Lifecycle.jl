"""`lifecycle` stage (`lifecycle.md`): arrays of each package method, merged over array events of its units."""
module Lifecycle

using AutoHashEquals: @auto_hash_equals
using ..Facts: ArrayEvent, ArrayEventKind, ArrayLife, ArrayPath, BlindSpot, Coverage, LifecycleFacts, MethodArrays, PackageFacts, Rebind, Span
using ..Effects: UnitEffects

"""Blind spot cause of array in generated method: units lower other code, so no statement names one array over them."""
const GENERATED_ARRAY = "generated method allocates array"

"""Merge key of array over units: allocation span bytes and source statement; mapping can give two allocations one span."""
array_key(array::ArrayLife)::Tuple{String, Int, Int, Int} = (array.site.file, array.site.first_byte, array.site.last_byte, array.statement)

"""
Merge key of event over units: every field but path. Concrete struct, so hash table code compiles once for any mix of
`nothing` fields; tuple key would compile once per mix.
"""
@auto_hash_equals struct EventKey
    span::Span
    kind::ArrayEventKind.T
    coverage::Coverage.T
    indices::Vector{Int}
    callee::Union{Nothing, Symbol}
    position::Union{Nothing, Int}
    operator::Union{Nothing, Symbol}
    view::Bool
    order::Int
end

"""Merge key of `event` over units (`EventKey`)."""
event_key(event::ArrayEvent)::EventKey = EventKey(event.span, event.kind, event.coverage, event.indices, event.callee, event.position, event.operator, event.view, event.order)

"""Rebind pair that every unit gives (`nothing` when one gives none); each condition holds only when it does in each."""
function merged_rebind(pairs::AbstractVector{Union{Nothing, Rebind}})::Union{Nothing, Rebind}
    any(isnothing, pairs) && return nothing
    earlier = unique(pair.earlier for pair in pairs)
    length(earlier) == 1 || return nothing
    return Rebind(only(earlier), all(pair -> pair.same_axes, pairs), all(pair -> pair.same_type, pairs), all(pair -> pair.exclusive, pairs))
end

"""
One array from its facts in each unit of method: events of all units, each once with worst path; event that some unit
lacks is `branch` at best, since that unit skips it. Dimensions and rebind pair only when units agree.
"""
function merged_array(units::AbstractVector{ArrayLife})::ArrayLife
    events, present = Dict{EventKey, ArrayEvent}(), Dict{EventKey, BitSet}()
    for (position, unit) in enumerate(units), event in unit.events
        key = event_key(event)
        found = get(events, key, event)
        events[key] = Int(event.path) > Int(found.path) ? event : found
        push!(get!(BitSet, present, key), position)
    end
    for key in collect(keys(events))
        event = events[key]
        (length(present[key]) < length(units) && event.path == ArrayPath.sure) || continue
        events[key] = ArrayEvent(event.span, event.kind, event.coverage, event.indices, ArrayPath.branch, event.callee, event.position, event.operator, event.view, event.order)
    end
    ordered = sort!(collect(values(events)); by = event -> (event.order, event.span.first_byte, event.span.last_byte, Int(event.kind)))
    dimensions = allequal(unit.dimensions for unit in units) ? first(units).dimensions : nothing
    return ArrayLife(first(units).site, first(units).statement, first(units).kind, dimensions, ordered, merged_rebind(Union{Nothing, Rebind}[unit.rebind for unit in units]))
end

"""
`lifecycle` stage facts of `package` from effects records of its units with their methods, in inference order
(`Effects.effects_facts`). Units without verdict give no arrays. Arrays of generated method give one blind spot.
"""
function lifecycle_facts(package::PackageFacts, records::AbstractVector{Pair{Method, Union{Nothing, UnitEffects}}})::LifecycleFacts
    found, generated = IdDict{Method, Dict{Tuple{String, Int, Int, Int}, Vector{ArrayLife}}}(), Base.IdSet{Method}()
    for (method, record) in records
        (isnothing(record) || !record.verdict || isempty(record.arrays)) && continue
        if Base.hasgenerator(method)
            push!(generated, method)
            continue
        end
        arrays = get!(Dict{Tuple{String, Int, Int, Int}, Vector{ArrayLife}}, found, method)
        foreach(array -> push!(get!(Vector{ArrayLife}, arrays, array_key(array)), array), record.arrays)
    end
    methods = MethodArrays[]
    for site in package.methods
        arrays = get(found, site.method, nothing)
        (isnothing(arrays) || isempty(arrays)) && continue
        push!(methods, MethodArrays(site, ArrayLife[merged_array(arrays[key]) for key in sort!(collect(keys(arrays)))]))
    end
    return LifecycleFacts(methods, BlindSpot[BlindSpot(GENERATED_ARRAY, site.span) for site in package.methods if site.method in generated])
end

end
