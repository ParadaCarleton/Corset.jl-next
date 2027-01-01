using ConcreteStructs: @concrete
using ...Signatures: Provenance

"""Span of IR statement `cause` of unit `typed` with `code`: its source statement span, else method span."""
function cause_span(typed::TypedCode, code::Code, cause::Integer)::Span
    line = cause in eachindex(code.lines) ? code.lines[cause] : 0
    return line in eachindex(typed.spans) ? typed.spans[line] : typed.site.span
end

"""Blind spot cause of open dispatch whose open types Corset chose (`engine.md`, Provenance)."""
const OPAQUE_DATA = "open dispatch on opaque data"

"""
Provenance of `code` doubt with `sources` in unit with argument `provenance` (`engine.md`, Provenance): `code` when
doubt is in code itself or any source argument is code; else `opaque` when any source is; else `opt_out`.
"""
function source_provenance(
    sources::AbstractSources, provenance::AbstractVector{Provenance.T}
)::Provenance.T
    Base.require_one_based_indexing(provenance)
    sources & INHERENT == 0 || return Provenance.code
    found = sources & OPAQUE == 0 ? Provenance.opt_out : Provenance.opaque
    for position in 1:LAST_PARAMETER
        sources & parameter_source(position) == 0 && continue
        kind = position <= length(provenance) ? provenance[position] : Provenance.code
        kind == Provenance.code && return Provenance.code
        kind == Provenance.opaque && (found = Provenance.opaque)
    end
    return found
end

"""Signatures of package methods every draw of `rng` goes through; none when some draw goes through none."""
drawn_through(rng::DefaultRng)::Vector{Type} =
    iszero(rng.direct) ? Type[method.sig for method in rng.through] : Type[]

"""
Cause statement of default RNG read with first statement `cause`: draw that goes through no package method when other
draws go through one, so label names draw that callee does not report.
"""
drawn_cause(rng::DefaultRng, cause::Integer)::Int =
    iszero(rng.direct) || isempty(rng.through) ? cause : rng.direct

"""
Accesses of root unit as `unit_accesses`: `own` accesses of its code, then each other access of `resolved` summary.
Callable arguments make those when unit runs them: root resolves their callback records.
"""
function verdict_accesses(
    resolved::AbstractDict{Tuple{Place.Type,Bool,EffectKind.T},<:Effect},
    own::Accesses,
    span_of::Function,
    site_of::Function,
    rng::DefaultRng,
    provenance::AbstractVector{Provenance.T},
)::Tuple{Vector{PlainAccess},Vector{PlainBlindAccess}}
    accesses, blind = unit_accesses(own, span_of, site_of, rng, provenance, false)
    resolved === own && return accesses, blind
    called = Accesses(
        key => effect for (key, effect) in resolved if get(own, key, nothing) != effect
    )
    callback, callback_blind = unit_accesses(
        called, span_of, site_of, rng, provenance, true
    )
    return [accesses; callback], unique!([blind; callback_blind])
end

"""
Accesses of unit `effects` with doubt below blind, each marked `callback`, and blind accesses, with cause spans from
`span_of` and dependency draw sites of default RNG accesses from `site_of`. Default RNG facts `rng` of unit give package
methods draws go through (`drawn_through`) and cause (`drawn_cause`). Argument `provenance` judges `code` doubt: opaque
gives blind access (`OPAQUE_DATA`); opt-out gives none.
"""
function unit_accesses(
    effects::Accesses,
    span_of::Function,
    site_of::Function,
    rng::DefaultRng,
    provenance::AbstractVector{Provenance.T},
    callback::Bool,
)::Tuple{Vector{PlainAccess},Vector{PlainBlindAccess}}
    accesses, blind = PlainAccess[], PlainBlindAccess[]
    for ((place, below, effect_kind), effect) in effects
        drawn = effect_kind == EffectKind.default_rng
        cause = drawn ? drawn_cause(rng, effect.cause) : effect.cause
        span, level = span_of(cause), level_of(effect.doubt)
        judged =
            level == Level.code ? source_provenance(sources_of(effect.doubt), provenance) :
            Provenance.code
        if level == Level.blind
            push!(
                blind,
                BlindAccess(place, below, effect_kind, BlindSpot(effect.reason, span)),
            )
        elseif judged == Provenance.opaque
            push!(
                blind, BlindAccess(place, below, effect_kind, BlindSpot(OPAQUE_DATA, span))
            )
        elseif judged == Provenance.code
            push!(
                accesses,
                Access(
                    place,
                    below,
                    effect_kind,
                    level == Level.none ? Confidence.definite : Confidence.possible,
                    callback,
                    span,
                    drawn ? site_of(cause) : nothing,
                    drawn ? drawn_through(rng) : Type[],
                ),
            )
        end
    end
    return accesses, blind
end

"""
Places result of `summary` aliases: caller places and `Elsewhere` (unknown object) it reaches, through slots of fresh
objects too. `view(A, 1:2)` result holds `A`. Link with blind doubt stays out: inexact merge of fresh objects at call
links objects that code keeps apart, so alias through it is blind spot only (`blind_alias_spots`).
"""
result_aliases(summary::Summary)::Vector{Place.Type} = reached_places(summary, false)

"""
Blind spot `ALIAS` at `span` when result of `summary` reaches global of package of `method` through blind links only.
Rule that asks whether result holds package global cannot tell.
"""
function blind_alias_spots(
    summary::Summary, method::Method, span::Span
)::Vector{<:BlindSpot}
    owner = Base.moduleroot(method.module)
    globals(places::AbstractVector{Place.Type})::Set{GlobalRef} = Set{GlobalRef}(
        ref for ref in map(root_global, places) if
        !isnothing(ref) && Base.moduleroot(ref.mod) === owner
    )
    return isempty(
        setdiff(globals(reached_places(summary, true)), globals(result_aliases(summary)))
    ) ? PlainBlindSpot[] : [BlindSpot(ALIAS, span)]
end

"""Caller places and `Elsewhere` that result of `summary` reaches through slots of fresh objects; `blind` takes blind links too."""
function reached_places(summary::Summary, blind::Bool)::Vector{Place.Type}
    found, seen, pending = Place.Type[],
    Set{Node.Type}(),
    linked_nodes(summary.result, blind)
    while !isempty(pending)
        node = pop!(pending)
        node in seen && continue
        push!(seen, node)
        @match node begin
            Node.Placed(place) => push!(found, place)
            Node.Outside() => push!(found, Place.At(Root.Elsewhere(), NO_STEPS))
            Node.Fresh(_) => append!(pending, node_contents(summary, node, blind))
        end
    end
    return found
end

"""
Nodes in every slot of `node` in exported graph of `summary`: fields, memory backing and unknown slot. Link with blind
doubt counts only when `blind`.
"""
function node_contents(summary::Summary, node::Node.Type, blind::Bool)::Vector{Node.Type}
    found = Node.Type[
        content for ((holder, _), nodes) in summary.edges if holder == node for
        content in linked_nodes(nodes, blind)
    ]
    append!(
        found,
        linked_nodes(get(summary.backing, node, Nodes()), blind),
        linked_nodes(get(summary.spread, node, Nodes()), blind),
    )
    return found
end

"""Nodes of `nodes`: those with doubt below blind level, or every node when `blind`."""
linked_nodes(nodes::AbstractNodes, blind::Bool)::Vector{Node.Type} =
    Node.Type[node for (node, doubt) in nodes if blind || level_of(doubt) != Level.blind]

"""
Lock writes of `summary`, cause spans from `span_of` and place kinds from `kind_of` (`engine.md`, Release balance): lock
or semaphore count not 0 at normal exit on caller place. Exact count gives definite write, join gives `possible`, release
pattern gives blind write. Lock inside `IO` gives IO. Fresh lock stays local.
"""
function lock_writes(
    summary::Summary, span_of::Function, kind_of::Function
)::Tuple{Vector{PlainAccess},Vector{PlainBlindAccess}}
    writes, blind = PlainAccess[], PlainBlindAccess[]
    for ((node, resource), hold) in summary.balance.held
        resource == Resource.lock || continue
        place = @match node begin
            Node.Placed(place) => place
            Node.Outside() => Place.At(Root.Elsewhere(), NO_STEPS)
            Node.Fresh(_) => nothing
        end
        isnothing(place) && continue
        span, found = span_of(hold.cause), kind_of(place)::EffectKind.T
        # Lock of field whose type inference widened is lock still.
        kind = found == EffectKind.memory ? EffectKind.synchronization : found
        if hold.level == Level.blind
            push!(blind, BlindAccess(place, false, kind, BlindSpot(hold.reason, span)))
        else
            push!(
                writes,
                Access(
                    place,
                    false,
                    kind,
                    hold.level == Level.none ? Confidence.definite : Confidence.possible,
                    false,
                    span,
                    nothing,
                    Type[],
                ),
            )
        end
    end
    return writes, blind
end

"""
Holds throws skip in `summary` (F98), with spans from `span_of`: exact count gives definite, join gives `possible`.
Lock gives `synchronization` kind, file gives `io`. Release pattern Corset cannot count gives blind spot.
"""
function unguarded_holds(
    summary::Summary, span_of::Function
)::Tuple{Vector{UnguardedHold},Vector{PlainBlindSpot}}
    holds, spots = UnguardedHold[], PlainBlindSpot[]
    for ((_, resource), (; hold, throws)) in summary.balance.unguarded
        if hold.level == Level.blind
            push!(spots, BlindSpot(hold.reason, span_of(hold.cause)))
        else
            kind = resource == Resource.lock ? EffectKind.synchronization : EffectKind.io
            push!(
                holds,
                UnguardedHold(
                    span_of(hold.cause),
                    span_of(throws),
                    hold.level == Level.none ? Confidence.definite : Confidence.possible,
                    kind,
                ),
            )
        end
    end
    return holds, spots
end

"""Order key of access to `place` with `below` and `kind`: places sort by text."""
place_key(
    place::Place.Type, below::Bool, kind::EffectKind.T
)::Tuple{String,Bool,EffectKind.T} = (repr(place), below, kind)

"""
Worst access per place, coverage, kind and callback mark over `accesses` of all units: definite beats possible; first
cause stays. Package methods of draws merge (`Access.through`): unit that draws through none empties them and gives
cause, site and confidence, since its draw is the one callers cannot trust.
"""
function worst(accesses::AbstractVector{<:Access})::Vector{PlainAccess}
    found = Dict{Tuple{Place.Type,Bool,EffectKind.T,Bool},PlainAccess}()
    for access in accesses
        key = (access.place, access.below, access.kind, access.callback)
        old = get(found, key, nothing)
        if isnothing(old)
            found[key] = access
            continue
        end
        mixed = isempty(access.through) != isempty(old.through)
        source = if mixed
            (isempty(access.through) ? access : old)
        elseif access.confidence < old.confidence
            access
        else
            old
        end
        through =
            isempty(old.through) || isempty(access.through) ? Type[] :
            joined_through(old.through, access.through)
        confidence = mixed ? source.confidence : min(old.confidence, access.confidence)
        found[key] = Access(
            source.place,
            source.below,
            source.kind,
            confidence,
            source.callback,
            source.cause,
            source.site,
            through,
        )
    end
    return text_order(
        collect(values(found)), access -> place_key(access.place, access.below, access.kind)
    )
end

"""
Signatures of `first` and `second`, each once, in text order. Loop: package methods invalidate `unique!` on
`Vector{Type}` (`test/invalidation.jl`).
"""
function joined_through(
    first::AbstractVector{<:Type}, second::AbstractVector{<:Type}
)::Vector{Type}
    joined = Type[signature for signature in first]
    for signature in second
        any(known -> known == signature, joined) || push!(joined, signature)
    end
    return text_order(joined, repr)
end

"""Blind accesses of all units, each once, by place."""
blind_order(accesses::AbstractVector{<:BlindAccess})::Vector{PlainBlindAccess} = text_order(
    unique(accesses), access -> place_key(access.place, access.below, access.kind)
)

"""Blind spot cause of method whose verdict writes nothing on path stand-ins cut (`engine.md`, Stand-in cuts)."""
const CUT = "stand-in cuts path"

"""Span of cut that reaches root unit `typed`: first own cut statement, else first call whose callee summary carries cut."""
function cut_span(run::Run, typed::TypedCode, root::AbstractVariant)::Span
    isempty(typed.cuts) || return typed.spans[first(typed.cuts)]
    code = run.codes[root]
    index = findfirst(
        callees -> any(callee -> held_summary(run.slots, callee).cut, callees), code.callees
    )
    # Record that root resolves can carry cut that no direct callee shows.
    return isnothing(index) ? typed.site.span : cause_span(typed, code, index)
end

"""Call summaries of one method by source statement and span."""
const Calls = Dict{Tuple{Int64,Span},<:CallSummary}

(::Type{Calls})(arguments::Any...; keywords...)::Calls =
    (Dict{Tuple{Int64,Span},CallSummary})(arguments...; keywords...)

"""
Accesses of all units of one method: writes, reads, blind writes, blind reads, result aliases, holds throws skip, call
facts.
"""
const Collected = Tuple{
    Array{<:Access,1},
    Array{<:Access,1},
    Array{<:BlindAccess,1},
    Array{<:BlindAccess,1},
    Array{Place.Type,1},
    Array{UnguardedHold,1},
    Dict{Tuple{Int64,Span},<:CallSummary},
}

"""Callee of call statement over two units of method: methods of both; open when either is other callee."""
function merge_callees(first::Callee.Type, second::Callee.Type)::Callee.Type
    first == second && return first
    return @match first begin
        Callee.Methods(left) => @match second begin
            Callee.Methods(right) => methods_callee([left; right])
            _ => Callee.Open()
        end
        _ => Callee.Open()
    end
end

"""Summary of call statement over two units of method (`CallSummary`)."""
function merge_calls(first::CallSummary, second::CallSummary)::CallSummary
    kinds = sort!(union(first.kinds, second.kinds))
    return CallSummary(
        first.span,
        merge_callees(first.callee, second.callee),
        kinds,
        first.throws || second.throws,
        first.terminates && second.terminates,
        first.used || second.used,
    )
end

"""Add call summaries `found` of unit to `calls` of its method: units of method merge (`merge_calls`)."""
function add_calls!(
    calls::Calls, found::Vector{<:Pair{<:Tuple{Integer,Span},<:CallSummary}}
)::Nothing
    for (key, fact) in found
        calls[key] = haskey(calls, key) ? merge_calls(calls[key], fact) : fact
    end
    return nothing
end

"""Call summaries of `calls` in source order."""
call_order(calls::Dict{<:Tuple{Integer,Span},<:CallSummary})::Vector{CallSummary} = [
    fact for (_, fact) in sort!(
        collect(calls);
        by=(((line, span), _),) -> (span.file, span.first_byte, span.last_byte, line),
    )
]

"""
Engine verdict of package method over its units (`engine.md`, Facts): writes, reads, blind writes and reads, places
its result aliases, holds throws skip (`unguarded`), call summaries by span, `complete`, and `closed_world`. Method
with blind access, or incomplete method (inference skipped some argument types, or stand-ins cut path), has no definite
none. Closed-world method joins methods loaded now: its none is at most `possible`.
"""
@concrete struct MethodVerdict
    site <: MethodSite
    writes <: AbstractVector{<:Access}
    reads <: AbstractVector{<:Access}
    blind_writes <: AbstractVector{<:BlindAccess}
    blind_reads <: AbstractVector{<:BlindAccess}
    aliases <: AbstractVector{Place.Type}
    unguarded <: AbstractVector{UnguardedHold}
    calls <: AbstractVector{<:CallSummary}
    complete::Bool
    closed_world::Bool
end

"""
Engine verdicts of methods of `package` from inference `units` and blind spots, with `library` cache (`engine.md`,
Solve and cache). Stored units (`Units.stored`) give their kept records in `stored`. Also verdict record of each typed
unit for method store, `nothing` for unit whose instance earlier unit holds, new library cache entries, and keys of
entries that hit. Run that skipped crashed instance gives no entries: its blind spot holds here only. Crash `journal`
records native inference of instances outside units. Flow past `work_limit` stops (`WORK_LIMIT`). Step times go to
`timings` unless `nothing`.
"""
function cached_effects(
    package::PackageFacts,
    units::Units,
    stored::AbstractVector{<:Union{Nothing,UnitVerdict}},
    journal::Union{Nothing,Journal},
    library::Library;
    work_limit::Integer=WORK_LIMIT,
    timings::Union{Nothing,Sink}=nothing,
)::Tuple{
    Vector{MethodVerdict},
    Vector{BlindSpot},
    Vector{Union{Nothing,UnitVerdict}},
    Library,
    Set{String},
}
    run, typed_of = solved_run(
        package, units, stored, journal, library, work_limit, timings
    )
    fresh, verdicts, spots = timed(
        timings, "effects verdicts"
    ) do
        made = unit_verdicts!(run, units.typed, typed_of)
        (
            made,
            method_facts(
                package, units.incomplete, ordered_records(units, made, stored)
            )...,
        )
    end::Tuple{
        Vector{<:Union{Nothing,UnitVerdict}},Vector{<:MethodVerdict},Vector{<:BlindSpot}
    }
    crashed = !isnothing(journal) && !isempty(journal.crashed)
    return verdicts,
    spots,
    fresh,
    crashed ? Library() :
    timed(() -> library_entries!(run), timings, "effects library")::Library,
    run.cache.hits
end

"""
Run of `cached_effects` after solve, and first typed unit of each instance: roots are those units, with no constants.
"""
function solved_run(
    package::PackageFacts,
    units::Units,
    stored::AbstractVector{<:Union{Nothing,UnitVerdict}},
    journal::Union{Nothing,Journal},
    library::Library,
    work_limit::Integer,
    timings::Union{Nothing,Sink},
)::Tuple{Run,IdDict{Core.MethodInstance,TypedCode}}
    length(stored) == length(units.stored) || throw(
        ArgumentError(
            "$(length(stored)) stored verdicts for $(length(units.stored)) stored units"
        ),
    )
    run, typed_of = timed(
        () -> started_run(package, units, stored, journal, library, work_limit),
        timings,
        "effects start",
    )::Tuple{Run,IdDict{Core.MethodInstance,<:TypedCode}}
    roots = Variant[
        (typed.frame.linfo, Pair{Int,Any}[]) for
        typed in units.typed if typed_of[typed.frame.linfo] === typed
    ]
    # Every unit cut is known before first shortcut check walks callees; unit order keeps first callers fixed.
    timed(timings, "effects bodies") do
        for (instance, _) in roots
            run.bodies[instance] = unit_body!(
                run, typed_of[instance].frame, run.cuts[instance]
            )
        end
    end
    solve!(run, roots; timings)
    return run, typed_of
end

"""
Run of `solved_run` before unit bodies, and first typed unit of each instance. Stored unit with record keeps cut of own
code and unit body, so callers solve as in run that inferred it.
"""
function started_run(
    package::PackageFacts,
    units::Units,
    stored::AbstractVector{<:Union{Nothing,UnitVerdict}},
    journal::Union{Nothing,Journal},
    library::Library,
    work_limit::Integer,
)::Tuple{Run,IdDict{Core.MethodInstance,TypedCode}}
    run = start_run(journal, package.modules, library; work_limit)
    typed_of = IdDict{Core.MethodInstance,TypedCode}()
    for typed in units.typed
        haskey(typed_of, typed.frame.linfo) && continue
        typed_of[typed.frame.linfo] = typed
        run.cuts[typed.frame.linfo] = !isempty(typed.cuts)
    end
    for (unit, record) in zip(units.stored, stored)
        isnothing(record) && continue
        instance = something(Inference.instance(unit.site.method, unit.signature))
        haskey(typed_of, instance) ||
            (run.cuts[instance]=record.own_cut; push!(run.cache.stored, instance))
    end
    return run, typed_of
end

"""
Verdict record of each unit of `typed` in solved `run`, `nothing` for unit whose instance earlier unit holds
(`typed_of`). Roots are distinct instances: verdict reads `run` and writes slot of own root only, so roots run on all
threads.
"""
function unit_verdicts!(
    run::Run,
    typed::AbstractVector{<:TypedCode},
    typed_of::AbstractDict{Core.MethodInstance,<:TypedCode},
)::Vector{Union{Nothing,UnitVerdict}}
    tasks = Union{Nothing,Task}[
        typed_of[unit.frame.linfo] === unit ?
        spawn(() -> unit_verdict!(run, unit, (unit.frame.linfo, Pair{Int,Any}[]))) :
        nothing for unit in typed
    ]
    return Union{Nothing,UnitVerdict}[
        isnothing(task) ? nothing : fetch(task)::UnitVerdict for task in tasks
    ]
end

"""
Verdicts of methods of `package` from verdict `records` of units in inference order, and blind spots: worst over units
of method (`engine.md`, Units and Facts). Method in `incomplete`, or that stand-ins cut, is incomplete; verdict none
with cut gives blind spot `CUT`.
"""
function method_facts(
    package::PackageFacts,
    incomplete::AbstractSet{Method},
    records::AbstractVector{<:Pair{Method,<:Union{Nothing,UnitVerdict}}},
)::Tuple{Vector{MethodVerdict},Vector{PlainBlindSpot}}
    spots = PlainBlindSpot[]
    found, closed, cuts = IdDict{Method,Collected}(),
    IdDict{Method,Bool}(),
    IdDict{Method,Span}()
    for (method, record) in records
        isnothing(record) && continue
        append!(spots, record.spots)
        record.verdict || continue
        writes, reads, blind_writes, blind_reads, aliases, unguarded, calls = get!(
            () -> (
                PlainAccess[],
                PlainAccess[],
                PlainBlindAccess[],
                PlainBlindAccess[],
                Place.Type[],
                UnguardedHold[],
                Calls(),
            ),
            found,
            method,
        )
        append!(writes, record.writes)
        append!(reads, record.reads)
        append!(blind_writes, record.blind_writes)
        append!(blind_reads, record.blind_reads)
        append!(aliases, record.aliases)
        append!(unguarded, record.unguarded)
        add_calls!(calls, record.calls)
        closed[method] = get(closed, method, false) || record.closed_world
        isnothing(record.cut) ||
            haskey(cuts, method) ||
            (cuts[method] = something(record.cut))
    end
    function site_verdict(site::MethodSite)::MethodVerdict
        writes, reads, blind_writes, blind_reads, aliases, unguarded, calls = found[site.method]
        complete = !(site.method in incomplete) && !haskey(cuts, site.method)
        return MethodVerdict(
            site,
            worst(writes),
            worst(reads),
            blind_order(blind_writes),
            blind_order(blind_reads),
            text_order(unique!(aliases), repr),
            text_order(unique!(unguarded), repr),
            call_order(calls),
            complete,
            closed[site.method],
        )
    end
    verdicts = MethodVerdict[]
    for site in package.methods
        haskey(found, site.method) || continue
        verdict = site_verdict(site)
        push!(verdicts, verdict)
        append!(
            spots, (access.spot for access in [verdict.blind_writes; verdict.blind_reads])
        )
        # Write keeps its certainty with cut; only verdict none goes to coverage line.
        haskey(cuts, site.method) &&
            isempty(verdict.writes) &&
            isempty(verdict.blind_writes) &&
            push!(spots, BlindSpot(CUT, cuts[site.method]))
    end
    # Keyword body verdicts serve `EffectsFacts.keyword_bodies`; method that calls body counts its blind spots.
    append!(
        verdicts,
        (
            site_verdict(site) for
            site in package.keyword_bodies if haskey(found, site.method)
        ),
    )
    return verdicts, unique!(spots)
end
