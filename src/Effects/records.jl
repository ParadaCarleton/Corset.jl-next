using ..Cache: Cache, Frame, deserialized, framed, serialized

"""Call facts of one unit, each keyed by source statement and span, in statement order."""
const CallFacts = Vector{Pair{Tuple{Int,Span},CallFact}}

"""Caller-visible place of call operand, with kind that memory access to it has (`place_kind`)."""
struct OperandPlace
    place::Place.Type
    kind::EffectKind.T
end

"""
RNG that operand of package call passes (`effects.md`, Package calls). `Chosen`: default RNG unit chose itself.
`Passed`: default RNG that argument of unit at that position passed in; it has no place, so position names it.
`Optional`: RNG or `nothing`. `Absent`: `nothing`. `None`: other operand.
"""
@data OperandRng begin
    None()
    Chosen()
    Passed(Int)
    Optional()
    Absent()
end

"""
Operand of package call as facts of callee map onto it (`effects.md`, Package calls): places it can be, places that
fresh operand holds inside (`inner`), whether one object stands behind it (`exact`), and RNG it passes (`rng`).
"""
struct CallOperand
    places::Vector{OperandPlace}
    inner::Vector{OperandPlace}
    exact::Bool
    rng::OperandRng.Type
end

"""
Call that dispatches to package methods only (`effects.md`, Package calls): position of its fact among call facts of
unit, operands with called function first, and positions of its name-trust accesses among writes and reads of unit.
Facts of callees replace those accesses when every callee has facts (`resolved`).
"""
struct PackageCall
    call::Int
    operands::Vector{CallOperand}
    trusted_writes::UnitRange{Int}
    trusted_reads::UnitRange{Int}
end

"""Calls of one unit: call facts, and package calls among them."""
struct UnitCalls
    facts::CallFacts
    packages::Vector{PackageCall}
end

"""
Effects of one unit for facts of its method (`effects.md`, Units and IR): accesses with cause spans, result aliases,
holds throws skip, call facts, package calls, loop writes (F48), self-alias calls (F50), stateful reuses (F51), index facts (F36), arrays it allocates (`lifecycle.md`), blind spots, compiler proof of no write (`effect_free`),
whether return gives new value (`new_result`, `returns_new`), and span of first stand-in cut (`nothing`: none). Unit that always throws on stand-ins gives no verdict (`verdict` false), only its
blind spot. Method store entry of unit keeps record (`record_bytes`), so stored unit needs no typed code.
"""
struct UnitEffects
    verdict::Bool
    writes::Vector{Access}
    reads::Vector{Access}
    aliases::Vector{Place.Type}
    unguarded::Vector{UnguardedHold}
    calls::UnitCalls
    loop_writes::Vector{LoopWrite}
    self_aliases::Vector{SelfAlias}
    stateful_reuses::Vector{StatefulReuse}
    indices::IndexFacts
    arrays::Vector{ArrayLife}
    spots::Vector{BlindSpot}
    effect_free::Bool
    new_result::Bool
    cut::Union{Nothing,Span}
end

"""`record` with call facts `facts`."""
with_calls(record::UnitEffects, facts::CallFacts)::UnitEffects = UnitEffects(
    (
        name === :calls ? UnitCalls(facts, record.calls.packages) : getfield(record, name) for name in fieldnames(UnitEffects)
    )...,
)

"""`fact` with callee `callee`."""
with_callee(fact::CallFact, callee::Callee.Type)::CallFact = CallFact(
    (name === :callee ? callee : getfield(fact, name) for name in fieldnames(CallFact))...,
)

"""
Callee of call fact as method store keeps it: signatures of methods (`Callee.Methods`), or callee itself. Deserialized
`Method` is new object outside method table.
"""
function stored_callee(callee::Callee.Type)::Any
    return @match callee begin
        Callee.Methods(methods) => Type[method.sig for method in methods]
        _ => callee
    end
end

"""
Methods of `world` by signature, as `method_of!` finds them. Stored records name callees by signature, and units share
callees, so one lookup serves every record of run. `IdDict` takes key without specializing: `Dict` compiles `setindex!`
once per signature type.
"""
struct MethodLookup
    world::UInt
    roots::Cache.Roots
    methods::IdDict{Type,Method}
end

"""Empty `MethodLookup` of `world` that reads package modules from `roots` (`Cache.Roots`)."""
MethodLookup(world::UInt, roots::Cache.Roots)::MethodLookup =
    MethodLookup(world, roots, IdDict{Type,Method}())

"""Callee that `stored_callee` keeps as `stored`, methods found by `lookup`."""
loaded_callee!(@nospecialize(stored::Any), lookup::MethodLookup)::Callee.Type =
    stored isa Vector{Type} ?
    methods_callee(Method[method_of!(signature, lookup) for signature in stored]) :
    stored::Callee.Type

"""Method of world of `lookup` whose signature is `signature`; other method or none throws."""
function method_of!(signature::Type, lookup::MethodLookup)::Method
    found = get(lookup.methods, signature, nothing)
    isnothing(found) || return found
    method = Base._which(signature; lookup.world).method
    method.sig == signature || throw(
        ArgumentError(
            "method store names method $signature, which world $(lookup.world) lacks"
        ),
    )
    return lookup.methods[signature] = method
end

"""Call facts of unit as method store keeps them: fact with open callee, and its callee (`stored_callee`)."""
const StoredCalls = Vector{Tuple{Tuple{Int,Span},CallFact,Any}}

"""Record bytes of unit without code (`record_bytes`): store keeps `nothing`."""
codeless_record()::Vector{UInt8} = serialized(nothing)

"""
Method store bytes of unit `record`, spans counted from `frame` (`Cache.framed`). `nothing` record marks unit without
code. Span outside frame in one of `owned` files gives `Outside`.
"""
function record_bytes(
    record::Union{Nothing,UnitEffects}, frame::Frame, owned::Cache.Owned
)::Cache.Framed.Type
    isnothing(record) && return Cache.Framed.Kept(codeless_record())
    calls = StoredCalls([
        (key, with_callee(fact, Callee.Open()), stored_callee(fact.callee)) for
        (key, fact) in record.calls.facts
    ])
    return framed((with_calls(record, CallFacts()), calls), frame, owned)
end

"""
Unit record that method store entry keeps in `bytes` (`record_bytes`), spans back at `frame`; `lookup` finds its
callees. `nothing` for unit without code. Entry without record throws: `effects` run infers such unit instead.
"""
function unit_record!(
    bytes::AbstractVector{UInt8}, lookup::MethodLookup, frame::Frame
)::Union{Nothing,UnitEffects}
    isempty(bytes) && throw(
        ArgumentError(
            "method store entry keeps no effects record; effects run must infer its unit",
        ),
    )
    stored = deserialized(
        Union{Nothing,Tuple{UnitEffects,StoredCalls}}, IOBuffer(bytes), frame, lookup.roots
    )
    isnothing(stored) && return nothing
    record, calls = stored
    return with_calls(
        record,
        CallFacts([
            key => with_callee(fact, loaded_callee!(callee, lookup)) for
            (key, fact, callee) in calls
        ]),
    )
end

"""
Kept record of each `stored` unit (`unit_record!`), in order. Decoding runs on all threads at once, one chunk per
thread. Each chunk has own `MethodLookup` of `world` and `roots`, so tasks share no lookup.
"""
function stored_records(
    stored::AbstractVector{Inference.StoredUnit}, world::UInt, roots::Cache.Roots
)::Vector{Union{Nothing,UnitEffects}}
    size = max(1, cld(length(stored), Threads.nthreads(:default)))
    tasks = [
        spawn(() -> chunk_records(stored[chunk], world, roots)) for
        chunk in Iterators.partition(eachindex(stored), size)
    ]
    return Union{Nothing,UnitEffects}[
        record for task in tasks for
        record in fetch(task)::Vector{Union{Nothing,UnitEffects}}
    ]
end

"""Kept record of each `stored` unit (`unit_record!`), in order; one `MethodLookup` of `world` and `roots` finds callees of all."""
function chunk_records(
    stored::AbstractVector{Inference.StoredUnit}, world::UInt, roots::Cache.Roots
)::Vector{Union{Nothing,UnitEffects}}
    lookup = MethodLookup(world, roots)
    return Union{Nothing,UnitEffects}[
        unit_record!(unit.effects, lookup, unit.frame) for unit in stored
    ]
end

"""
Effects record of each unit in inference order, with its method: typed unit takes its record in `fresh`, stored unit
(`Units.stored`) its record in `stored`. Order keeps first cause per access (`worst`), as run that infers all.
"""
function ordered_records(
    units::Units,
    fresh::AbstractVector{Union{Nothing,UnitEffects}},
    stored::AbstractVector{Union{Nothing,UnitEffects}},
)::Vector{Pair{Method,Union{Nothing,UnitEffects}}}
    positions = [
        [(index, 0) for index in eachindex(units.typed)];
        [(unit.position, 1) for unit in units.stored]
    ]
    methods = Method[
        [typed.site.method for typed in units.typed];
        [unit.site.method for unit in units.stored]
    ]
    records = Union{Nothing,UnitEffects}[fresh; stored]
    return [methods[index] => records[index] for index in sortperm(positions)]
end
