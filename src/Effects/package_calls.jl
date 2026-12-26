# Package calls (`effects.md`, Package calls): call that reaches package methods only takes facts of those methods.

"""
Whether `statement` with `callee` is package call (`PackageCall`): positional call that dispatches to methods of
package modules of `walk` only. Keyword call dispatches to keyword sorter, and splat hides operand positions.
"""
function package_call(walk::Walk, statement::Expr, callee::Callee.Type)::Bool
    statement.head === :call || return false
    constant_value(walk, statement.args[1]) === Core.kwcall && return false
    return @match callee begin
        Callee.Methods(methods) => all(method -> method.module in walk.modules, methods)
        _ => false
    end
end

"""RNG that `operand` of package call in `walk` passes (`OperandRng`)."""
function operand_rng(walk::Walk, @nospecialize(operand::Any))::OperandRng.Type
    type = operand_type(walk, operand)
    type === Nothing && return OperandRng.Absent()
    if type === Random.TaskLocalRNG
        source = underlying(walk, operand)
        return source isa Core.Argument ? OperandRng.Passed(source.n) : OperandRng.Chosen()
    end
    return type isa Union && Nothing <: type && rng_operand(walk, operand) ?
           OperandRng.Optional() : OperandRng.None()
end

"""Operand `operand` of package call in `walk` (`CallOperand`), places in text order."""
function call_operand(walk::Walk, @nospecialize(operand::Any))::CallOperand
    value = operand_value(walk, operand)
    places(found::AbstractSet{Place.Type})::Vector{OperandPlace} = OperandPlace[
        OperandPlace(place, place_kind(walk, place, EffectKind.memory)) for
        place in text_order(collect(found), repr)
    ]
    return CallOperand(
        places(value.places),
        places(value.inner),
        length(value.places) == 1 && !value.fresh,
        operand_rng(walk, operand),
    )
end

"""
Operands of package `call` that `access` of callee `method` at parameter `position` names, each with steps below it,
whether place can lie at any depth below it, and whether operand is sure. Trailing arguments of vararg method sit in
tuple of its last parameter, which caller cannot see: tuple position names one operand; other place below tuple names
each trailing operand, unsure; access to tuple alone names none.
"""
function named_operands(
    call::PackageCall, method::Method, position::Integer, access::Access
)::Vector{Tuple{CallOperand,Vector{Step.Type},Bool,Bool}}
    steps, deep = @match access.place begin
        Place.At(_, path) => (collect(Step.Type, path), false)
        Place.Deep(_) => (Step.Type[], true)
    end
    operands, found = call.operands, Tuple{CallOperand,Vector{Step.Type},Bool,Bool}[]
    if !(method.isva && position == method.nargs)
        position in eachindex(operands) &&
            push!(found, (operands[position], steps, deep, true))
        return found
    end
    index = isempty(steps) ? nothing : @match first(steps) begin
        Step.Position(index) => index
        _ => nothing
    end
    if isnothing(index)
        (deep || access.below || !isempty(steps)) || return found
        # Loop, not comprehension: closure after `@match` would box what it captures.
        for other in position:lastindex(operands)
            push!(found, (operands[other], steps[2:end], deep, false))
        end
        return found
    end
    operand = position + something(index) - 1
    operand in eachindex(operands) &&
        push!(found, (operands[operand], steps[2:end], deep, true))
    return found
end

"""Accesses that facts of one callee give caller of package call: certainty by place, coverage and kind."""
const Mapped = Dict{Tuple{Place.Type,Bool,EffectKind.T},Confidence.T}

"""
Operands of package `call` that pass optional RNG of caller where callee `method` takes `nothing` alone: dispatch runs
that method only when caller got no RNG.
"""
function absent_rngs(call::PackageCall, method::Method)::Vector{CallOperand}
    parameters = Base.unwrap_unionall(method.sig).parameters
    return CallOperand[
        call.operands[position] for
        position in 1:min(length(parameters), length(call.operands)) if
        parameters[position] === Nothing &&
            isa_variant(call.operands[position].rng, OperandRng.Optional)
    ]
end

"""
Place and kind of draw of callee through its RNG parameter, for `operand` that passes RNG of `rng` there; `nothing` for
operand whose places take it, and `missing` when draw cannot run. Default RNG unit chose is global state; default RNG
argument passed in stays at that argument. Callee that got `nothing` draws default RNG where it would with none.
"""
function drawn_place(
    rng::OperandRng.Type, kind::EffectKind.T
)::Union{Nothing,Missing,Place.Type}
    return @match rng begin
        OperandRng.Chosen() => ELSEWHERE
        OperandRng.Passed(position) => Place.At(Root.Parameter(position), NO_STEPS)
        OperandRng.Absent() => kind == EffectKind.default_rng ? ELSEWHERE : missing
        _ => nothing
    end
end

"""
Add accesses that `access` of callee `method` gives caller of package `call` to `found`, most certain per place
(`effects.md`, Package calls). Access below parameter lands on places of its operand, steps kept, sure only on operand
that is one object and place that is no `Place.Deep`. Access below parameter object reaches places that fresh operand
holds inside: `possible`. Draw
through RNG parameter lands where operand names its RNG (`drawn_place`). Access to global state stays, but default RNG
draw of method that dispatch picks for absent RNG lands on optional RNG of caller (`absent_rngs`): its caller chose.
"""
function map_access!(
    found::Mapped, call::PackageCall, method::Method, access::Access
)::Nothing
    function keep!(
        place::Place.Type, below::Bool, kind::EffectKind.T, confidence::Confidence.T
    )::Nothing
        key = (place, below, kind)
        found[key] = min(get(found, key, confidence), confidence)
        return nothing
    end
    position = @match place_root(access.place) begin
        Root.Parameter(found) => found
        _ => nothing
    end
    if isnothing(position)
        chosen =
            access.kind == EffectKind.default_rng && access.place == ELSEWHERE ?
            absent_rngs(call, method) : CallOperand[]
        isempty(chosen) &&
            return keep!(access.place, access.below, access.kind, access.confidence)
        for operand in chosen, target in operand.places
            keep!(target.place, false, EffectKind.default_rng, Confidence.possible)
        end
        return nothing
    end
    drawn = access.kind in (EffectKind.rng_argument, EffectKind.default_rng)
    for (operand, steps, deep, sure) in
        named_operands(call, method, something(position), access)
        place = drawn ? drawn_place(operand.rng, access.kind) : nothing
        ismissing(place) && continue
        if !isnothing(place)
            keep!(
                place,
                false,
                EffectKind.default_rng,
                sure ? access.confidence : Confidence.possible,
            )
            continue
        end
        confidence = sure && operand.exact ? access.confidence : Confidence.possible
        kind(target::OperandPlace)::EffectKind.T =
            access.kind == EffectKind.memory ? target.kind : access.kind
        for target in operand.places
            place = deep ? target.place : foldl(deeper, steps; init=target.place)
            # Place of any depth names no one object.
            keep!(
                place,
                access.below || deep,
                kind(target),
                is_deep(place) ? Confidence.possible : confidence,
            )
        end
        (deep || access.below || !isempty(steps)) || continue
        for target in operand.inner
            keep!(target.place, true, kind(target), Confidence.possible)
        end
    end
    return nothing
end

"""
Accesses of package `call` with `fact` in its caller, from `accesses` of each of `callees` (`map_access!`), with cause
at call. Dispatch picks callee at run time, so access is definite only when every callee gives it so. Default RNG read
(`reads`) names callees that draw (`Access.through`).
"""
function call_accesses(
    call::PackageCall,
    fact::CallFact,
    callees::AbstractVector{Method},
    accesses::AbstractVector{<:AbstractVector{Access}},
    reads::Bool,
)::Vector{Access}
    each = Mapped[]
    for (method, known) in zip(callees, accesses)
        found = Mapped()
        foreach(access -> map_access!(found, call, method, access), known)
        push!(each, found)
    end
    keys_found = text_order(
        unique!([key for found in each for key in keys(found)]), key -> place_key(key...)
    )
    merged = Access[]
    for key in keys_found
        place, below, kind = key
        holders = [index for index in eachindex(each) if haskey(each[index], key)]
        confidence =
            length(holders) == length(each) ?
            maximum(each[index][key] for index in holders) : Confidence.possible
        drawn = reads && kind == EffectKind.default_rng && place == ELSEWHERE
        through =
            drawn ? text_order(Type[callees[index].sig for index in holders], repr) : Type[]
        push!(merged, Access(place, below, kind, confidence, fact.span, through))
    end
    return merged
end

"""
`accesses` where paths below root collapse to one `possible` access that covers every place below it, for kind with
more than `PLACE_LIMIT` paths below root or with place of any depth there (`Place.Deep`), as `bounded` does for places
of value: recursion over linked structure reaches ever longer paths. Place of root itself stays.
"""
function bounded_accesses(accesses::AbstractVector{Access})::Vector{Access}
    path(access::Access)::Bool =
        !is_deep(access.place) &&
        access.place != Place.At(place_root(access.place), NO_STEPS)
    group(access::Access)::Tuple{Root.Type,EffectKind.T} =
        (place_root(access.place), access.kind)
    counts = Dict{Tuple{Root.Type,EffectKind.T},Int}()
    deep = Set{Tuple{Root.Type,EffectKind.T}}()
    for access in accesses
        is_deep(access.place) && push!(deep, group(access))
        path(access) && (counts[group(access)] = get(counts, group(access), 0) + 1)
    end
    wide(access::Access)::Bool =
        path(access) && (counts[group(access)] > PLACE_LIMIT || group(access) in deep)
    any(wide, accesses) || return accesses
    return worst(
        Access[
            wide(access) ?
            Access(
                Place.Deep(place_root(access.place)),
                true,
                access.kind,
                Confidence.possible,
                access.cause,
                access.through,
            ) : access for access in accesses
        ],
    )
end

"""Writes and reads of one method in package pass."""
const Reached = Tuple{Vector{Access},Vector{Access}}

"""Package call that takes facts of its callees: unit record it stands in, call, and callees."""
const Taking = Tuple{UnitEffects,PackageCall,Vector{Method}}

"""
Accesses of method from `records` of its units alone, worst over units (`worst`), and its package calls whose callees
all have records in `units`: facts of callees replace name-trust accesses of those calls. Other package call keeps
name trust.
"""
function own_accesses(
    records::AbstractVector{UnitEffects},
    units::IdDict{Method,<:AbstractVector{UnitEffects}},
)::Tuple{Reached,Vector{Taking}}
    writes, reads, taking = Access[], Access[], Taking[]
    for record in records
        kept_writes, kept_reads = trues(length(record.writes)), trues(length(record.reads))
        for call in record.calls.packages
            fact = last(record.calls.facts[call.call])
            callees = Method[callee for callee in known_methods(fact.callee)]
            all(callee -> haskey(units, callee), callees) || continue
            kept_writes[call.trusted_writes] .= false
            kept_reads[call.trusted_reads] .= false
            push!(taking, (record, call, callees))
        end
        append!(writes, record.writes[kept_writes])
        append!(reads, record.reads[kept_reads])
    end
    return (worst(writes), worst(reads)), taking
end

"""
Accesses that package calls `taking` give their method, from facts `known` of callees (`call_accesses`). Compiler proof
that call writes nothing, on real operand types, drops writes of its callees.
"""
function taken_accesses(
    taking::AbstractVector{Taking}, known::IdDict{Method,Reached}
)::Reached
    writes, reads = Access[], Access[]
    for (record, call, callees) in taking
        fact = last(record.calls.facts[call.call])
        (fact.effect_free && !fact.stand_in) || append!(
            writes,
            call_accesses(
                call, fact, callees, [first(known[callee]) for callee in callees], false
            ),
        )
        append!(
            reads,
            call_accesses(
                call, fact, callees, [last(known[callee]) for callee in callees], true
            ),
        )
    end
    return writes, reads
end

"""Whether `first` and `second` hold same accesses in same order."""
same_accesses(first::AbstractVector{Access}, second::AbstractVector{Access})::Bool =
    length(first) == length(second) && all(
        ((one, other),) ->
            one.place == other.place &&
            one.below == other.below &&
            one.kind == other.kind &&
            one.confidence == other.confidence &&
            one.cause == other.cause &&
            one.through == other.through,
        zip(first, second),
    )

"""
Writes and reads of each method with `units` records, methods in `order` (`effects.md`, Package calls). Method starts
with accesses of its units alone (`own_accesses`). Its package calls add accesses of their callees (`taken_accesses`),
and change of method puts its callers back in line, until no method changes. Accesses that calls gave stay and only
grow, bounded per root (`bounded_accesses`), so pass ends.
"""
function package_pass(
    order::AbstractVector{Method}, units::IdDict{Method,<:AbstractVector{UnitEffects}}
)::IdDict{Method,Reached}
    own, taking = IdDict{Method,Reached}(), IdDict{Method,Vector{Taking}}()
    callers, waiting = IdDict{Method,Vector{Method}}(), IdDict{Method,Bool}()
    for method in order
        own[method], taking[method] = own_accesses(units[method], units)
        waiting[method] = !isempty(taking[method])
        for (_, _, callees) in taking[method], callee in callees
            found = get!(Vector{Method}, callers, callee)
            method in found || push!(found, method)
        end
    end
    known = IdDict{Method,Reached}(method => own[method] for method in order)
    taken = IdDict{Method,Reached}(method => (Access[], Access[]) for method in order)
    line = Method[method for method in order if waiting[method]]
    while !isempty(line)
        method = popfirst!(line)
        waiting[method] = false
        writes, reads = taken_accesses(taking[method], known)
        old_writes, old_reads = taken[method]
        writes = bounded_accesses(worst(Access[old_writes; writes]))
        reads = bounded_accesses(worst(Access[old_reads; reads]))
        same_accesses(writes, old_writes) && same_accesses(reads, old_reads) && continue
        taken[method] = (writes, reads)
        known[method] = (
            worst(Access[first(own[method]); writes]),
            worst(Access[last(own[method]); reads]),
        )
        for caller in get(callers, method, Method[])
            waiting[caller] && continue
            waiting[caller] = true
            push!(line, caller)
        end
    end
    return known
end
