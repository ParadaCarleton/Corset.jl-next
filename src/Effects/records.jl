using ConcreteStructs: @concrete
using ..Cache: Cache, Frame, deserialized, framed
using Moshi.Data: isa_variant

"""Call facts of one unit, each keyed by source statement and span, in statement order."""
const UnitCalls = Vector{Pair{Tuple{Int,Span},PlainCallFact}}

"""Wide form of `UnitCalls` for argument annotations."""
const AbstractUnitCalls = AbstractVector{<:Pair{<:Tuple{Integer,Span},<:CallFact}}

"""
Effects of one unit for facts of its method (`effects.md`, Units and IR): accesses with cause spans, result aliases,
holds throws skip, call facts, loop writes (F48), self-alias calls (F50), stateful reuses (F51), index facts (F36), arrays it allocates (`lifecycle.md`), blind spots, compiler proof of no write (`effect_free`),
whether return gives new value (`new_result`, `returns_new`), and span of first stand-in cut (`nothing`: none). Unit that always throws on stand-ins gives no verdict (`verdict` false), only its
blind spot. Method store entry of unit keeps record (`record_bytes`), so stored unit needs no typed code.
"""
@concrete struct UnitEffects
    verdict::Bool
    writes <: AbstractVector{<:Access}
    reads <: AbstractVector{<:Access}
    aliases <: AbstractVector{Place.Type}
    unguarded <: AbstractVector{UnguardedHold}
    calls <: AbstractVector{<:Pair{<:Tuple{Integer,Span},<:CallFact}}
    loop_writes <: AbstractVector{<:LoopWrite}
    self_aliases <: AbstractVector{<:SelfAlias}
    stateful_reuses <: AbstractVector{<:StatefulReuse}
    indices <: IndexFacts
    arrays <: AbstractVector{<:ArrayLife}
    spots <: AbstractVector{<:BlindSpot}
    effect_free::Bool
    new_result::Bool
    cut::Union{Nothing,Span}
end

"""`UnitEffects` with concrete type parameters, for container elements."""
const PlainUnitEffects = UnitEffects{
    Vector{PlainAccess},
    Vector{PlainAccess},
    Vector{Place.Type},
    Vector{UnguardedHold},
    UnitCalls,
    Vector{PlainLoopWrite},
    Vector{PlainSelfAlias},
    Vector{PlainStatefulReuse},
    PlainIndexFacts,
    Vector{PlainArrayLife},
    Vector{PlainBlindSpot},
}

"""`record` with call facts `calls`."""
with_calls(record::UnitEffects, calls::AbstractUnitCalls)::UnitEffects = UnitEffects(
    (
        name === :calls ? calls : getfield(record, name) for
        name in fieldnames(UnitEffects)
    )...,
)

"""`fact` with callee `callee`."""
with_callee(fact::CallFact, callee::Callee.Type)::CallFact = CallFact(
    (name === :callee ? callee : getfield(fact, name) for name in fieldnames(CallFact))...,
)

"""Call facts of unit as method store keeps them: fact with open callee, and its callee (`stored_callee`)."""
const StoredCalls = Vector{Tuple{Tuple{Int,Span},PlainCallFact,Any}}

"""
Method store bytes of unit `record` and engine `verdict`, spans counted from `frame`. Both tiers judge same units, so
record without verdict throws. `nothing` for both marks unit without code (`Summaries.codeless_record`). Span outside
frame in one of `owned` files gives `Outside`. Dependency line (`DrawSite`) keeps its bytes (`Cache.framed`).
"""
function record_bytes(
    record::Union{Nothing,UnitEffects},
    verdict::Union{Nothing,Summaries.UnitVerdict},
    frame::Frame,
    owned::Cache.Owned,
)::Cache.Framed.Type
    isnothing(record) == isnothing(verdict) || throw(
        ArgumentError(
            isnothing(record) ? "unit has engine verdict without name record" :
            "unit has name record without engine verdict",
        ),
    )
    isnothing(record) && return Cache.Framed.Kept(Summaries.codeless_record())
    engine = Summaries.record_bytes(verdict, frame, owned)
    isa_variant(engine, Cache.Framed.Outside) && return engine
    calls = StoredCalls([
        (key, with_callee(fact, Callee.Open()), stored_callee(fact.callee)) for
        (key, fact) in record.calls
    ])
    return framed((with_calls(record, UnitCalls()), calls, engine.bytes), frame, owned)
end

"""Unit record and engine verdict that method store entry keeps (`unit_record!`); `nothing` for unit without record."""
const KeptRecord = Union{Nothing,Tuple{UnitEffects,Summaries.UnitVerdict}}

"""
Unit record and engine verdict that method store entry keeps in `bytes` (`record_bytes`), spans back at `frame`;
`lookup` finds their callees. `nothing` for unit without record. Entry without record throws: `effects` run infers
such unit instead.
"""
function unit_record!(
    bytes::AbstractVector{UInt8}, lookup::Summaries.MethodLookup, frame::Frame
)::KeptRecord
    isempty(bytes) && throw(
        ArgumentError(
            "method store entry keeps no effects record; effects run must infer its unit",
        ),
    )
    stored = deserialized(
        Union{Nothing,Tuple{UnitEffects,StoredCalls,Vector{UInt8}}},
        IOBuffer(bytes),
        frame,
        lookup.roots,
    )
    isnothing(stored) && return nothing
    record, calls, verdict = stored
    loaded = with_calls(
        record,
        UnitCalls([
            key => with_callee(fact, loaded_callee!(callee, lookup)) for
            (key, fact, callee) in calls
        ]),
    )
    return loaded, something(Summaries.unit_record!(verdict, lookup, frame))
end

"""
Kept record of each `stored` unit (`unit_record!`), in order. Decoding runs on all threads at once, one chunk per
thread. Each chunk has own `MethodLookup` of `world` and `roots`, so tasks share no lookup.
"""
function stored_records(
    stored::AbstractVector{<:Inference.StoredUnit},
    world::Integer,
    roots::AbstractDict{Base.PkgId,Module},
)::Vector{KeptRecord}
    size = max(1, cld(length(stored), Threads.nthreads(:default)))
    tasks = [
        spawn(() -> chunk_records(stored[chunk], world, roots)) for
        chunk in Iterators.partition(eachindex(stored), size)
    ]
    return KeptRecord[
        record for task in tasks for record in fetch(task)::Vector{<:KeptRecord}
    ]
end

"""Kept record of each `stored` unit (`unit_record!`), in order; one `MethodLookup` of `world` and `roots` finds callees of all."""
function chunk_records(
    stored::AbstractVector{<:Inference.StoredUnit},
    world::Integer,
    roots::AbstractDict{Base.PkgId,Module},
)::Vector{KeptRecord}
    lookup = Summaries.MethodLookup(world, roots)
    return KeptRecord[unit_record!(unit.effects, lookup, unit.frame) for unit in stored]
end
