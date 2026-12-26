# Unit records and method facts of name tier (`effects.md`, Units and IR, Facts).

using ..Timings: Sink, spawn, timed

"""Blind spot cause of unit that always throws on stand-ins: it shows no behavior of declared signature."""
const ALWAYS_THROWS = "always throws on stand-ins"

"""Blind spot cause of method whose facts hold no write on path stand-ins cut (`effects.md`, Stand-in cuts)."""
const CUT = "stand-in cuts path"

"""Blind spot cause of discarded call without effect that mapping cannot place: `unused-call` cannot name it."""
const UNSPANNED_CALL = "call without effect lacks exact span"

"""Most methods call statement callee joins: compiler `max_methods`. More gives open callee."""
const DISPATCH_LIMIT = 3

"""Method lookup up to limit: `Found` matches (empty: call throws), `TooMany` past limit."""
@data DispatchLookup{T} begin
    Found(Vector{T})
    TooMany()
end

"""Candidates of `lookup`; none past limit. Reader that calls this answers "no" for call with too many methods."""
function known_candidates(
    lookup::DispatchLookup.Type{T}
)::Union{Tuple{},Vector{T}} where {T}
    return @match lookup begin
        DispatchLookup.Found(candidates) => candidates
        DispatchLookup.TooMany() => ()
    end
end

"""Name tier record and offset edges of one unit."""
const UnitEffectsResult = @NamedTuple{record::UnitEffects, edges::OffsetEdges.Type}

"""
Effects record of unit `typed` (`effects.md`, Units and IR): events of each IR statement, result aliases and call
facts. `effect_free`: compiler proves unit writes nothing caller sees; stand-in signature, claim in method, or claim of
direct callee gives no proof. Crash `journal` records offset inference of index proof (`unit_indices`, `alone`).
Result includes its compiler edges (`OffsetEdges`). Unit that always throws on stand-ins gives no verdict, only blind
spot. Own interpreter in `world`: units run on several tasks at once (`name_records`).
"""
function unit_effects(
    typed::TypedCode,
    modules::AbstractSet{Module},
    world::UInt,
    journal::Union{Nothing,Inference.Journal},
    alone::Bool,
)::UnitEffectsResult
    cut = isempty(typed.cuts) ? nothing : typed.spans[first(typed.cuts)]
    if typed.result === Union{}
        record = UnitEffects(
            false,
            Access[],
            Access[],
            Place.Type[],
            UnguardedHold[],
            UnitCalls(CallFacts(), PackageCall[]),
            LoopWrite[],
            SelfAlias[],
            StatefulReuse[],
            IndexFacts(),
            ArrayLife[],
            [BlindSpot(ALWAYS_THROWS, typed.site.span)],
            false,
            false,
            cut,
        )
        return (; record, edges=OffsetEdges.Skipped())
    end
    interpreter = Interpreter(world)
    walk, lines, used, claimed = unit_walk(typed, modules, interpreter, world)
    ir = walk.ir
    walk_values!(walk, 2 * length(ir.stmts) + 10)
    users = statement_users(ir)
    writes, reads, aliases, calls, callee_claimed, new_result = Access[],
    Access[], Set{Place.Type}(), CallFacts(), false,
    false
    packages = PackageCall[]
    spans = Span[
        line in eachindex(typed.spans) ? typed.spans[line] : typed.site.span for
        line in lines
    ]
    for index in 1:length(ir.stmts)
        line, span = lines[index], spans[index]
        (; trusted, other, closures) = statement_events(walk, index)
        events = [other; trusted]
        add(event::Event)::Vector{Access} = push!(
            event.write ? writes : reads,
            Access(event.place, event.below, event.kind, event.confidence, span, Type[]),
        )
        foreach(add, other)
        # Name-trust accesses of call go last, so package call names them by range.
        before = (length(writes), length(reads))
        foreach(add, trusted)
        statement = ir.stmts[index][:stmt]
        if statement isa Core.ReturnNode && isdefined(statement, :val)
            returned = operand_value(walk, statement.val)
            union!(aliases, held(returned))
            new_result |= returns_new(walk, statement.val, returned)
        end
        statement isa Expr || continue
        statement.head in (:call, :foreigncall) || continue
        # Compiler trusts claim of direct callee too (`@assume_effects`); keyword call hides its callee, so it counts.
        fact = call_fact(
            walk,
            index,
            events,
            closures,
            span,
            iszero(line) ? !isempty(users[index]) : used[line],
        )
        callee_claimed |=
            statement.head === :call && callee_claims(walk, statement, fact.callee)
        push!(calls, (line, span) => fact)
        package_call(walk, statement, fact.callee) && push!(
            packages,
            PackageCall(
                length(calls),
                CallOperand[call_operand(walk, operand) for operand in statement.args],
                (before[1] + 1):length(writes),
                (before[2] + 1):length(reads),
            ),
        )
    end
    effect_free =
        CC.is_effect_free(typed.frame.ipo_effects) &&
        !claimed &&
        !holds_stand_in(typed.signature) &&
        !callee_claimed
    loops, loop_spots = loop_writes(walk, spans)
    reuses, reuse_spots = stateful_reuses(walk, typed.site.method, spans)
    indices = unit_indices(typed, walk, interpreter, journal, alone)
    unspanned = [
        BlindSpot(UNSPANNED_CALL, span) for
        ((line, span), fact) in calls if line in typed.unmapped && no_effect(fact)
    ]
    unguarded = unguarded_holds(walk, spans)
    record = UnitEffects(
        true,
        writes,
        reads,
        text_order(collect(aliases), repr),
        unguarded,
        UnitCalls(calls, packages),
        loops,
        self_aliases(walk, spans),
        reuses,
        indices.facts,
        unit_arrays(walk, lines, spans),
        [loop_spots; reuse_spots; indices.spots; unspanned],
        effect_free,
        new_result,
        cut,
    )
    return (; record, edges=indices.edges)
end

"""
Whether returned `operand` of `walk`, of `value`, gives caller new value (F86): not `nothing`, and neither argument
nor value that holds argument or lies below it.
"""
function returns_new(walk::Walk, @nospecialize(operand::Any), value::Value)::Bool
    operand_type(walk, operand) <: Nothing && return false
    root = underlying(walk, operand)
    root isa Core.Argument && root.n >= 2 && return false
    return !any(place -> argument_root(place_root(place)), held(value))
end

"""Whether `root` is argument of method; first parameter is called function."""
argument_root(root::Root.Type)::Bool = @match root begin
    Root.Parameter(position) => position >= 2
    _ => false
end

"""
Walk of unit `typed` before `walk_values!`, source line of each IR statement, use of each source line, and whether method
claims `:effect_free` (`frame_walk`).
"""
unit_walk(
    typed::TypedCode, modules::AbstractSet{Module}, interpreter::Interpreter, world::UInt
)::Tuple{Walk,Vector{Int},Vector{Bool},Bool} =
    frame_walk(typed.frame, typed.site.method, modules, interpreter, world)

"""
Walk of inference `frame` of `method` before `walk_values!`, source line of each IR statement, use of each source line,
and whether method claims `:effect_free`.
"""
function frame_walk(
    frame::CC.InferenceState,
    method::Method,
    modules::AbstractSet{Module},
    interpreter::Interpreter,
    world::UInt,
)::Tuple{Walk,Vector{Int},Vector{Bool},Bool}
    ir, lines, used = frame_ir(
        frame, interpreter, Bool[call_statement(statement) for statement in frame.src.code]
    )
    # Source flags keep compiler `effect_free`, which `frame_ir` clears on kept calls. Claim in method voids proof.
    # Inferred flags reuse claim bits, so claim reads code before inference.
    flags, claimed = frame.src.ssaflags,
    claims_effect_free(method, CC.retrieve_code_info(frame.linfo, world))
    proven = Bool[
        !claimed && line in eachindex(flags) && flags[line] & CC.IR_FLAG_EFFECT_FREE != 0
        for line in lines
    ]
    walk = Walk(
        ir,
        fill(NO_VALUE, length(ir.stmts)),
        proven,
        Dict{Place.Type,Set{Place.Type}}(),
        modules,
        world,
    )
    return walk, lines, used, claimed
end

"""
Fact of call statement `index` in `walk` with its `events` (`CallFact`): write kinds include writes of package closures
it takes or calls. Closure kinds come from closure `writes`, fresh captured objects included. Compiler flags give
`effect_free`, `throws` and `terminates`. Builtin and foreign callee have no dispatch to open.
"""
function call_fact(
    walk::Walk,
    index::Integer,
    events::AbstractVector{Event},
    writes::AbstractVector{ClosureWrite},
    span::Span,
    used::Bool,
)::CallFact
    statement = walk.ir.stmts[index][:stmt]::Expr
    operands, callee = call_operands(statement), call_callee(walk, statement)
    flag = walk.ir.stmts[index][:flag]
    stand_in = any(
        @nospecialize(operand) -> holds_stand_in(operand_type(walk, operand)), operands
    )
    dispatched =
        statement.head === :call &&
        !(constant_value(walk, statement.args[1]) isa Core.Builtin)
    open_dispatch =
        dispatched &&
        !Base.isdispatchtuple(
            Tuple{Any[operand_type(walk, operand) for operand in statement.args]...}
        )
    throws, terminates = flag & CC.IR_FLAG_NOTHROW == 0, flag & CC.IR_FLAG_TERMINATES != 0
    proven = proven_call(walk, index, statement, callee)
    return CallFact(
        span,
        callee,
        write_kinds(events)...,
        closure_kinds(writes)...,
        proven,
        throws,
        terminates,
        used,
        stand_in,
        open_dispatch,
    )
end

"""Kinds of closure `writes` at any certainty, and kinds of exact writes."""
function closure_kinds(
    writes::AbstractVector{ClosureWrite}
)::Tuple{Vector{EffectKind.T},Vector{EffectKind.T}}
    return sort!(unique!([write.kind for write in writes])),
    sort!(unique!([write.kind for write in writes if write.exact]))
end

"""Kinds of writes among `events` at any certainty, and kinds of definite writes."""
function write_kinds(
    events::AbstractVector{Event}
)::Tuple{Vector{EffectKind.T},Vector{EffectKind.T}}
    writes = [event for event in events if event.write]
    return sort!(unique!([event.kind for event in writes])),
    sort!(
        unique!([event.kind for event in writes if event.confidence == Confidence.definite])
    )
end

"""Operands of call `statement`, callee first; foreign call gives its argument operands."""
function call_operands(statement::Expr)::Vector{Any}
    statement.head === :call && return statement.args
    return statement.args[6:(5 + length(statement.args[3]::Core.SimpleVector))]
end

"""
Callee of call `statement` in `walk` (`Callee`): builtin, foreign function, methods of up to `DISPATCH_LIMIT` matches,
else open. Splatted call and call of function stand-in, which stands for any function, are open.
"""
function call_callee(walk::Walk, statement::Expr)::Callee.Type
    statement.head === :foreigncall && return Callee.Foreign()
    head = constant_value(walk, statement.args[1])
    head === Core._apply_iterate && return Callee.Open()
    head isa Core.Builtin && return Callee.Builtin(head)
    holds_stand_in(operand_type(walk, statement.args[1])) && return Callee.Open()
    return @match call_matches(walk, statement) begin
        DispatchLookup.Found(matches) =>
            methods_callee(Method[match.method for match in matches])
        DispatchLookup.TooMany() => Callee.Open()
    end
end

"""Method matches of call `statement` in `walk` by operand types."""
function call_matches(walk::Walk, statement::Expr)::DispatchLookup.Type{Core.MethodMatch}
    matches = Base._methods_by_ftype(
        Tuple{Any[operand_type(walk, operand) for operand in statement.args]...},
        DISPATCH_LIMIT,
        walk.world,
    )
    return matches isa Vector ?
           DispatchLookup.Found{Core.MethodMatch}(
        Core.MethodMatch[match for match in matches]
    ) : DispatchLookup.TooMany{Core.MethodMatch}()
end

"""
Whether `@assume_effects` claims `:effect_free` on `method` or on block of `code`, code compiler infers for instance of
`method` (`nothing`: none). Compiler then trusts claim. Generated method gives code per instance, not `Method.source`.
"""
function claims_effect_free(method::Method, code::Union{Nothing,Core.CodeInfo})::Bool
    CC.decode_effects_override(method.purity).effect_free && return true
    return !isnothing(code) && any(
        flag -> CC.decode_statement_effects_override(flag).effect_free, code.ssaflags
    )
end

"""
Facts over all units of method, one per `key` in key order: definite in any unit decides. Key leads with source
position of fact, so order is source order.
"""
function surest(
    facts::AbstractVector{T}, key::F
)::Vector{
    T
} where {
    T<:Union{LoopWrite,SelfAlias,StatefulReuse,UnguardedHold,UnprovenIndex},F<:Function
}
    found = Dict{Tuple{String,Int,Int,Int,String},T}()
    for fact in facts
        slot = key(fact)
        (!haskey(found, slot) || fact.confidence < found[slot].confidence) &&
            (found[slot] = fact)
    end
    return T[found[slot] for slot in sort!(collect(keys(found)))]
end

"""Merge key of loop write: write bytes, loop start, writing function."""
loop_key(loop::LoopWrite)::Tuple{String,Int,Int,Int,String} = (
    loop.write.file,
    loop.write.first_byte,
    loop.write.last_byte,
    loop.loop.first_byte,
    loop.callee,
)

"""Merge key of self-alias call: call bytes, writing function."""
alias_key(call::SelfAlias)::Tuple{String,Int,Int,Int,String} =
    (call.call.file, call.call.first_byte, call.call.last_byte, 0, call.callee)

"""Merge key of stateful reuse: later event bytes, earlier event start, kinds of both events."""
reuse_key(reuse::StatefulReuse)::Tuple{String,Int,Int,Int,String} = (
    reuse.later.file,
    reuse.later.first_byte,
    reuse.later.last_byte,
    reuse.earlier.first_byte,
    string(reuse.earlier_escapes, reuse.later_escapes),
)

"""Merge key of hold throw skips: throwing statement bytes, acquire start, resource kind."""
hold_key(hold::UnguardedHold)::Tuple{String,Int,Int,Int,String} = (
    hold.throws.file,
    hold.throws.first_byte,
    hold.throws.last_byte,
    hold.acquire.first_byte,
    string(hold.kind),
)

"""Index facts of method from facts of its units: surest unproven index per call, each contract and call once."""
function merged_indices(units::AbstractVector{IndexFacts})::IndexFacts
    unproven, contracts, calls = UnprovenIndex[], IndexContract[], IndexCall[]
    for unit in units
        append!(unproven, unit.unproven)
        append!(contracts, unit.contracts)
        append!(calls, unit.calls)
    end
    distinct = unique!(call -> (call.site, call.callees, call.arrays, call.claims), calls)
    return IndexFacts(surest(unproven, index_key), unique!(contracts), distinct)
end

"""Merge key of unproven index: indexing call bytes."""
index_key(unproven::UnprovenIndex)::Tuple{String,Int,Int,Int,String} =
    (unproven.site.file, unproven.site.first_byte, unproven.site.last_byte, 0, "")

"""Call facts of one method by source statement and span."""
const Calls = Dict{Tuple{Int,Span},CallFact}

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

"""Fact of call statement over two units of method: unit that may throw, writes, uses result or lacks proof decides."""
function merge_calls(first::CallFact, second::CallFact)::CallFact
    kinds, definite = sort!(union(first.kinds, second.kinds)),
    sort!(union(first.definite, second.definite))
    closure_kinds, closure_definite = sort!(
        union(first.closure_kinds, second.closure_kinds)
    ),
    sort!(union(first.closure_definite, second.closure_definite))
    return CallFact(
        first.span,
        merge_callees(first.callee, second.callee),
        kinds,
        definite,
        closure_kinds,
        closure_definite,
        first.effect_free && second.effect_free,
        first.throws || second.throws,
        first.terminates && second.terminates,
        first.used || second.used,
        first.stand_in || second.stand_in,
        first.open_dispatch || second.open_dispatch,
    )
end

"""Add call facts `found` of unit to `calls` of its method (`merge_calls`)."""
function add_calls!(calls::Calls, found::CallFacts)::Nothing
    for (key, fact) in found
        calls[key] = haskey(calls, key) ? merge_calls(calls[key], fact) : fact
    end
    return nothing
end

"""Call facts of `calls` in source order."""
call_order(calls::Calls)::Vector{CallFact} = [
    fact for (_, fact) in sort!(
        collect(calls);
        by=(((line, span), _),) -> (span.file, span.first_byte, span.last_byte, line),
    )
]

"""Effects `@assume_effects` on `method` claims, as `Base.EffectsOverride` field names in field order; block claims excluded."""
claimed_effects(method::Method)::Vector{Symbol} = (
    claim=CC.decode_effects_override(method.purity);
    Symbol[
        name for name in fieldnames(CC.EffectsOverride) if getfield(claim, name) === true
    ]
)

"""Order key of access to `place` with `below` and `kind`: places sort by text."""
place_key(
    place::Place.Type, below::Bool, kind::EffectKind.T
)::Tuple{String,Bool,EffectKind.T} = (repr(place), below, kind)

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

"""
Worst access per place, coverage and kind over `accesses` of all units: definite beats possible; first cause stays.
Package methods of draws merge (`Access.through`): unit that draws through none empties them and gives cause and
confidence, since its draw is the one callers cannot trust.
"""
function worst(accesses::AbstractVector{Access})::Vector{Access}
    found = Dict{Tuple{Place.Type,Bool,EffectKind.T},Access}()
    for access in accesses
        key = (access.place, access.below, access.kind)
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
            source.place, source.below, source.kind, confidence, source.cause, through
        )
    end
    return text_order(
        collect(values(found)), access -> place_key(access.place, access.below, access.kind)
    )
end

"""Facts of all units of one method: result aliases, holds throws skip, call facts, loop writes, self aliases, stateful reuses, index facts."""
const Collected = Tuple{
    Vector{Place.Type},
    Vector{UnguardedHold},
    Calls,
    Vector{LoopWrite},
    Vector{SelfAlias},
    Vector{StatefulReuse},
    Vector{IndexFacts},
}

"""
Facts of methods of `package` from effects `records` of units in inference order, and blind spots (`effects.md`,
Facts). Writes and reads come from package pass over units (`package_pass`); other facts merge over units of method,
each result alias once. Method in `incomplete`, or that stand-ins cut, is incomplete; no write with cut gives blind
spot `CUT`. Method is effect-free when compiler proves every unit effect-free.
"""
function method_facts(
    package::PackageFacts,
    incomplete::AbstractSet{Method},
    records::AbstractVector{Pair{Method,Union{Nothing,UnitEffects}}},
)::Tuple{EffectsFacts,Vector{BlindSpot}}
    spots = BlindSpot[]
    found, free, cuts, new_results = IdDict{Method,Collected}(),
    IdDict{Method,Bool}(), IdDict{Method,Span}(),
    IdDict{Method,Bool}()
    order, units = Method[], IdDict{Method,Vector{UnitEffects}}()
    for (method, record) in records
        isnothing(record) && continue
        append!(spots, record.spots)
        record.verdict || continue
        haskey(units, method) || push!(order, method)
        push!(get!(Vector{UnitEffects}, units, method), record)
        aliases, unguarded, calls, loops, selves, reuses, indices = get!(
            () -> (
                Place.Type[],
                UnguardedHold[],
                Calls(),
                LoopWrite[],
                SelfAlias[],
                StatefulReuse[],
                IndexFacts[],
            ),
            found,
            method,
        )
        append!(aliases, record.aliases)
        append!(unguarded, record.unguarded)
        add_calls!(calls, record.calls.facts)
        append!(loops, record.loop_writes)
        append!(selves, record.self_aliases)
        append!(reuses, record.stateful_reuses)
        push!(indices, record.indices)
        free[method] = get(free, method, true) && record.effect_free
        new_results[method] = get(new_results, method, false) || record.new_result
        isnothing(record.cut) ||
            haskey(cuts, method) ||
            (cuts[method] = something(record.cut))
    end
    reached = package_pass(order, units)
    function site_effects(site::MethodSite)::MethodEffects
        aliases, unguarded, calls, loops, selves, reuses, indices = found[site.method]
        writes, reads = reached[site.method]
        return MethodEffects(
            site,
            writes,
            reads,
            text_order(unique(aliases), repr),
            surest(unguarded, hold_key),
            call_order(calls),
            surest(loops, loop_key),
            surest(selves, alias_key),
            surest(reuses, reuse_key),
            merged_indices(indices),
            !(site.method in incomplete) && !haskey(cuts, site.method),
            free[site.method],
            new_results[site.method],
            name_writes(site.method),
            claimed_effects(site.method),
        )
    end
    methods = MethodEffects[]
    for site in package.methods
        haskey(found, site.method) || continue
        effects = site_effects(site)
        push!(methods, effects)
        # Write keeps its certainty with cut; only method without write goes to coverage line.
        haskey(cuts, site.method) &&
            isempty(effects.writes) &&
            push!(spots, BlindSpot(CUT, cuts[site.method]))
    end
    bodies = MethodEffects[
        site_effects(site) for site in package.keyword_bodies if haskey(found, site.method)
    ]
    return EffectsFacts(methods, bodies), unique!(spots)
end

"""
Facts and blind spots of one `effects` stage run (`effects_facts`). `fresh` holds records in typed unit order.
Duplicate instances have no new record. `edges` holds offset inference edges for each typed unit.
`ordered` pairs records of all units with their methods in inference order (`ordered_records`).
"""
struct StageRun
    facts::EffectsFacts
    spots::Vector{BlindSpot}
    fresh::Vector{Union{Nothing,UnitEffects}}
    edges::Vector{OffsetEdges.Type}
    ordered::Vector{Pair{Method,Union{Nothing,UnitEffects}}}
end

"""Name tier records and offset edges in typed unit order."""
const NameRecords = @NamedTuple{
    fresh::Vector{Union{Nothing,UnitEffects}}, edges::Vector{OffsetEdges.Type}
}

"""
Name records of `units` (`unit_effects`), each with compiler edges of its effects stage. Duplicate instance gets
`nothing` record and `Skipped` edges. Unit whose offset inference crash `journal` suspects runs alone, first; so does
each unit of one-thread run. Others run on all threads at once, as `Inference.infer_wave!` runs inference.
"""
function name_records(
    units::AbstractVector{TypedCode},
    modules::AbstractSet{Module},
    world::UInt,
    journal::Union{Nothing,Inference.Journal},
)::NameRecords
    firsts = unique(position -> units[position].frame.linfo, eachindex(units))
    alone = Dict(
        position =>
            Threads.nthreads(:default) == 1 || offset_suspect(units[position], journal) for
        position in firsts
    )
    # Typed tables and loops: untyped element store converts through `convert(::Type{<:Tuple}, ::Any)`, which packages extend.
    fresh = Union{Nothing,UnitEffects}[nothing for _ in eachindex(units)]
    edges = fill(OffsetEdges.Skipped(), length(units))
    for position in firsts
        alone[position] || continue
        result = unit_effects(units[position], modules, world, journal, true)
        fresh[position], edges[position] = result.record, result.edges
    end
    shared = Dict{Int,Task}(
        position =>
            spawn(() -> unit_effects(units[position], modules, world, journal, false)) for
        position in firsts if !alone[position]
    )
    for (position, task) in shared
        result = fetch(task)::UnitEffectsResult
        fresh[position], edges[position] = result.record, result.edges
    end
    return (; fresh, edges)
end

"""
`effects` stage run on `package` from inference `units` (`StageRun`). Stored units give their kept records. Crash
`journal` records offset inferences; `nothing` none. Step times go to `timings` unless `nothing`.
"""
function effects_facts(
    package::PackageFacts,
    units::Units,
    journal::Union{Nothing,Inference.Journal};
    timings::Union{Nothing,Sink}=nothing,
)::StageRun
    world = Base.get_world_counter()
    (; fresh, edges) = timed(
        () -> name_records(units.typed, Set{Module}(package.modules), world, journal),
        timings,
        "effects name tier",
    )
    stored = timed(
        () -> stored_records(units.stored, world, Cache.package_roots(package.modules)),
        timings,
        "effects records",
    )::Vector{Union{Nothing,UnitEffects}}
    ordered = ordered_records(units, fresh, stored)
    facts, spots = timed(
        () -> method_facts(package, units.incomplete, ordered), timings, "effects facts"
    )::Tuple{EffectsFacts,Vector{BlindSpot}}
    return StageRun(facts, spots, fresh, edges, ordered)
end

"""Effects record of unit before store keeps it (`store_records!`), with compiler edges of its effects stage."""
const PendingRecord = @NamedTuple{framed::Cache.Framed.Type, edges::OffsetEdges.Type}

"""
Keep effects record of each unit that inference of store `runtime` made (`Inference.keep_record!`). Typed unit of
`units` takes its record from `run`. Unit without code takes `codeless_record`. Record also
reads methods behind compiler edges of its effects stage (`Inference.with_edges!`): unit with unknown edges keeps no
record, and so does unit whose record spans leave its frame. Generators run under crash journal of store context.
Units that store served keep their records.
"""
function store_records!(
    runtime::Inference.StoreRuntime, units::Inference.Units, run::StageRun
)::Nothing
    context = Inference.store_context(runtime)
    pending = Dict{String,PendingRecord}()
    for index in eachindex(units.typed, run.fresh, run.edges)
        typed, record = units.typed[index], run.fresh[index]
        key = Inference.entry_key(typed.site.method, typed.signature)
        # Unit that repeats method instance of earlier unit has no record of its own.
        isnothing(record) && haskey(pending, key) && continue
        made = get(context.fresh, key, nothing)
        isnothing(made) && continue
        framed = record_bytes(
            record,
            Inference.entry_frame(last(made).source, typed.site),
            Cache.Owned(keys(context.files), context.memo.root),
        )
        pending[key] = (framed=framed, edges=run.edges[index])
    end
    codeless = (framed=Cache.Framed.Kept(codeless_record()), edges=OffsetEdges.Skipped())
    for (key, (id, entry)) in context.fresh
        record = get(pending, key, codeless)
        bytes = @match record.framed begin
            Cache.Framed.Kept(; bytes=kept) => kept
            # Next effects run infers this unit again.
            Cache.Framed.Outside() => continue
        end
        extended = Inference.Entry(
            entry.source, entry.methods, entry.staged, entry.names, entry.inferred, bytes
        )
        filled = @match record.edges begin
            OffsetEdges.Known(; edges) => Inference.with_edges!(
                context.memo, extended, edges, context.files, context.journal
            )
            OffsetEdges.Skipped() => extended
            # Failed offset inference leaves callees unknown, so store cannot check record.
            OffsetEdges.Failed() => continue
        end
        isnothing(filled) || Inference.keep_record!(runtime, key, id, something(filled))
    end
    return nothing
end
