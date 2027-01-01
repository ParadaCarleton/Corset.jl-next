using ConcreteStructs: @concrete
"""
Access Corset cannot judge (`engine.md`, Facts): place, whether it covers places below, kind, and blind spot with cause
(`alias` for collapsed path or merged call result). It counts on coverage line only.
"""
@concrete struct BlindAccess
    place::Place.Type
    below::Bool
    kind::EffectKind.T
    spot <: BlindSpot
end

"""`BlindAccess` with concrete type parameters, for container elements."""
const PlainBlindAccess = BlindAccess{BlindSpot{String}}

"""
Call statement as engine resolves it (`engine.md`, Facts): span, callee, kinds of writes call makes at any certainty,
holds it leaves included. Compiler effects give `throws` (may throw) and `terminates`. `used`: code reads result.
"""
@concrete struct CallSummary
    span::Span
    callee::Callee.Type
    kinds <: AbstractVector{EffectKind.T}
    throws::Bool
    terminates::Bool
    used::Bool
end

"""`CallSummary` with concrete type parameters, for container elements."""
const PlainCallSummary = CallSummary{Vector{EffectKind.T}}

"""Call summaries of one unit, each keyed by source statement and span, in statement order (`add_calls!`)."""
const UnitCalls = Vector{<:Pair{Tuple{Int64,Span},<:CallSummary}}

"""Wide form of `UnitCalls` for argument annotations."""
const AbstractUnitCalls = AbstractVector{<:Pair{<:Tuple{Integer,Span},<:CallSummary}}

(::Type{UnitCalls})(arguments::Any...; keywords...)::UnitCalls =
    (Vector{Pair{Tuple{Int64,Span},CallSummary}})(arguments...; keywords...)

"""
Verdict of one unit for verdict of its method (`engine.md`, Units): accesses with cause spans, result aliases, holds
throws skip, call summaries, blind spots, `closed_world`, span of cut that reaches unit (`nothing`: none), and whether
stand-ins cut own code (`own_cut`). Unit that always throws on stand-ins gives no verdict (`verdict` false), only its
blind spot. Method store entry of unit keeps record (`record_bytes`), so stored unit needs no typed code.
"""
@concrete struct UnitVerdict
    verdict::Bool
    writes <: AbstractVector{<:Access}
    reads <: AbstractVector{<:Access}
    blind_writes <: AbstractVector{<:BlindAccess}
    blind_reads <: AbstractVector{<:BlindAccess}
    aliases <: AbstractVector{Place.Type}
    unguarded <: AbstractVector{UnguardedHold}
    calls <: AbstractVector{<:Pair{<:Tuple{Integer,Span},<:CallSummary}}
    spots <: AbstractVector{<:BlindSpot}
    closed_world::Bool
    cut::Union{Nothing,Span}
    own_cut::Bool
end

"""`UnitVerdict` with concrete type parameters, for container elements."""
const PlainUnitVerdict = UnitVerdict{
    Vector{Access{Vector{Type}}},
    Vector{Access{Vector{Type}}},
    Vector{PlainBlindAccess},
    Vector{PlainBlindAccess},
    Vector{Place.Type},
    Vector{UnguardedHold},
    Vector{Pair{Tuple{Int64,Span},PlainCallSummary}},
    Vector{BlindSpot{String}},
}

"""Call facts of `root` with code in `run`, with spans from `span_of` (`root_calls!`)."""
function unit_calls!(run::Run, root::AbstractVariant, span_of::Function)::UnitCalls
    lines, found = run.codes[root].lines, UnitCalls()
    for (index, record) in root_calls!(run, root)
        fact = CallSummary(span_of(index), record...)
        push!(found, (lines[index], fact.span) => fact)
    end
    return found
end

"""Whether `statement` builds value that holds its operands: tuple, new object (closure) or narrowed copy."""
function holds_operands(@nospecialize(statement::Any))::Bool
    statement isa Core.PiNode && return true
    statement isa Expr || return false
    statement.head in (:new, :splatnew) && return true
    return statement.head === :call &&
           statement.args[1] in (GlobalRef(Core, :tuple), Core.tuple)
end

"""
Whether constant `value` holds `TaskLocalRNG` in field, at most `depth` levels down: closure or tuple that captured
RNG. `TaskLocalRNG` is singleton, so inference folds closure over RNG argument to constant.
"""
function holds_task_rng(@nospecialize(value::Any), depth::Integer)::Bool
    (depth == 0 || value isa Type || value isa Module) && return false
    for index in 1:nfields(value)
        isdefined(value, index) || continue
        field = getfield(value, index)
        (field isa Random.TaskLocalRNG || holds_task_rng(field, depth - 1)) && return true
    end
    return false
end

"""
Arguments at `positions` that each call statement of `code` passes: argument itself, tuple or new object (closure)
built from it, or constant that holds `TaskLocalRNG` (`holds_task_rng`).
"""
function passed_arguments(
    code::Code, positions::AbstractVector{<:Integer}
)::Dict{Int,Set{Int}}
    held, passed = Dict{Int,Set{Int}}(), Dict{Int,Set{Int}}()
    for index in 1:length(code.ir.stmts)
        statement, carried = code.ir.stmts[index][:stmt], Set{Int}()
        for reference in CC.userefs(statement)
            operand = reference[]
            operand isa Core.Argument && operand.n in positions && push!(carried, operand.n)
            operand isa Core.SSAValue && union!(carried, get(held, operand.id, Set{Int}()))
            operand isa Union{Core.Argument,Core.SSAValue,GlobalRef,Expr} && continue
            # Bare `TaskLocalRNG()` constant is `default_rng()`; constant that holds it captured RNG argument.
            holds_task_rng(operand isa QuoteNode ? operand.value : operand, 3) &&
                union!(carried, positions)
        end
        isempty(carried) && continue
        isnothing(code.outcomes[index]) || (passed[index] = carried)
        holds_operands(statement) && (held[index] = carried)
    end
    return passed
end

"""Whether `summary` draws from default RNG: reads it. Write alone draws nothing: new task advances caller RNG."""
reaches_default_rng(summary::Summary)::Bool =
    any(((_, _, kind),) -> kind == EffectKind.default_rng, keys(summary.reads))

"""
Whether call statement `index` of `code` in `run` reaches default RNG: callee summary does, or builtin gets `Task`.
Task body (`Spawn`) reaches it only when body draws before reseed: new task holds own RNG.
"""
function reaches_default_rng(run::Run, code::Code, index::Integer)::Bool
    outcome = code.outcomes[index]
    spawned = !isnothing(outcome) && isa_variant(something(outcome), Outcome.Spawn)
    for callee in code.callees[index]
        summary = held_summary(run.slots, callee)
        reaches_default_rng(summary) && (!spawned || summary.rng.draws) && return true
    end
    isnothing(outcome) && return false
    return @match something(outcome) begin
        Outcome.Builtin(_, operands) =>
            any(@nospecialize(operand) -> operand_type(code.ir, operand) <: Task, operands)
        _ => false
    end
end

"""
Arguments of root `root` that hold default RNG by caller choice (`engine.md`, Effect kinds): `TaskLocalRNG` where
method declares type that takes any RNG. Empty unless each call that reaches default RNG gets one of them.
"""
function chosen_rng_arguments(run::Run, root::AbstractVariant)::Vector{Int}
    instance, code = first(root), run.codes[root]
    types = tuple_parameters(instance.specTypes)
    method = instance.def::Method
    # Method that declares `TaskLocalRNG` chose default RNG itself.
    positions = [
        position + 1 for
        position in rng_positions(method) if position + 1 <= length(types) &&
            types[position + 1] === Random.TaskLocalRNG &&
            takes_every_rng(method, position)
    ]
    isempty(positions) && return positions
    passed = passed_arguments(code, positions)
    reaching = filter(
        index -> reaches_default_rng(run, code, index), eachindex(code.outcomes)
    )
    all(index -> haskey(passed, index), reaching) || return Int[]
    return sort!(
        collect(reduce(union, (passed[index] for index in reaching); init=Set{Int}()))
    )
end

"""
`accesses` with each default RNG access moved to argument at each of `positions` (`chosen_rng_arguments`): kind stays
default RNG, since draw still touches `Task` state; `possible` when several arguments share it.
"""
function chosen_rng(
    accesses::AbstractVector{<:Access}, positions::AbstractVector{<:Integer}
)::Vector{Access}
    isempty(positions) && return accesses
    moved(access::Access, position::Integer)::Access = Access(
        Place.At(Root.Parameter(position), NO_STEPS),
        false,
        EffectKind.default_rng,
        length(positions) == 1 ? access.confidence : Confidence.possible,
        access.callback,
        access.cause,
        access.site,
        access.through,
    )
    return [
        found for access in accesses for found in (
            access.kind == EffectKind.default_rng ?
            [moved(access, position) for position in positions] : [access]
        )
    ]
end

"""
Whether call with `signature` offers caller own RNG, as `world` dispatches (`engine.md`, Effect kinds): method that call
reaches takes RNG keyword of every RNG (`rng_keyword`), or method of same function takes every RNG in place of
`TaskLocalRNG` argument or as added argument, and reads it (`reads_argument`). Keyword call: its positional call decides.
"""
function offers_rng(signature::Type, world::UInt)::Bool
    types = tuple_parameters(signature)
    first(types) === typeof(Core.kwcall) &&
        return offers_rng(Base.rewrap_unionall(Tuple{types[3:end]...}, signature), world)
    # Added argument goes before trailing varargs.
    added = Base.isvarargtype(last(types)) ? length(types) - 1 : length(types)
    for method in matching_methods(
        Base.rewrap_unionall(Tuple{first(types),Vararg{Any}}, signature), world
    )
        signature <: method.sig && rng_keyword(method, true, world) && return true
        for position in rng_positions(method)
            reads_argument(method, position) || continue
            passed = position < length(types) && types[position + 1] === Random.TaskLocalRNG
            passed || position <= added || continue
            rest = types[(position + (passed ? 2 : 1)):end]
            Base.rewrap_unionall(
                Tuple{types[1:position]...,Random.AbstractRNG,rest...}, signature
            ) <: method.sig && return true
        end
    end
    return false
end

"""
Dependency line that draws default RNG at statement `cause` of `root` in `run`: site of first callee summary that holds
one, and whether that callee offers own RNG (`offers_rng`). `nothing` without such callee, or when file lost that line.
"""
function draw_span(run::Run, root::AbstractVariant, cause::Integer)::Union{Nothing,DrawSite}
    code = run.codes[root]
    cause in eachindex(code.callees) || return nothing
    for callee in code.callees[cause]
        site = held_summary(run.slots, callee).rng.site
        isnothing(site) && continue
        file = string(site.file::Symbol)
        starts = isfile(file) ? line_starts(read(file, String)) : Int[]
        site.line in eachindex(starts) || return nothing
        return DrawSite(
            Span(file, starts[site.line], starts[site.line], Precision.line),
            offers_rng(first(callee).specTypes, run.world),
        )
    end
    return nothing
end

"""Verdict record of root unit `typed` with variant `root` in solved `run`."""
function unit_verdict!(run::Run, typed::TypedCode, root::AbstractVariant)::UnitVerdict
    own_cut = !isempty(typed.cuts)
    # Unit that always throws on stand-ins shows no behavior of declared signature.
    typed.result === Union{} && return UnitVerdict(
        false,
        PlainAccess[],
        PlainAccess[],
        PlainBlindAccess[],
        PlainBlindAccess[],
        Place.Type[],
        UnguardedHold[],
        UnitCalls(),
        [BlindSpot("always throws on stand-ins", typed.site.span)],
        false,
        nothing,
        own_cut,
    )
    summary, own = root_summary!(run, root), held_summary(run.slots, root)
    span_of(cause::Integer)::Span = cause_span(typed, run.codes[root], cause)
    site_of(cause::Integer)::Union{Nothing,DrawSite} = draw_span(run, root, cause)
    kind_of(place::Place.Type)::EffectKind.T =
        path_kind(run.codes[root].ir, first(root).def::Method, place)
    writes, blind_writes = verdict_accesses(
        summary.writes, own.writes, span_of, site_of, summary.rng, typed.provenance
    )
    held_writes, held_blind = lock_writes(summary, span_of, kind_of)
    unguarded, spots = unguarded_holds(summary, span_of)
    append!(spots, blind_alias_spots(summary, first(root).def::Method, typed.site.span))
    reads, blind_reads = verdict_accesses(
        summary.reads, own.reads, span_of, site_of, summary.rng, typed.provenance
    )
    chosen = chosen_rng_arguments(run, root)
    cut = summary.cut ? cut_span(run, typed, root) : nothing
    return UnitVerdict(
        true,
        [chosen_rng(writes, chosen); held_writes],
        chosen_rng(reads, chosen),
        [blind_writes; held_blind],
        blind_reads,
        result_aliases(summary),
        unguarded,
        unit_calls!(run, root, span_of),
        spots,
        summary.closed_world,
        cut,
        own_cut,
    )
end

"""`record` with call facts `calls`."""
with_calls(record::UnitVerdict, calls::AbstractUnitCalls)::UnitVerdict = UnitVerdict(
    (
        name === :calls ? calls : getfield(record, name) for
        name in fieldnames(UnitVerdict)
    )...,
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
@concrete struct MethodLookup
    world <: Integer
    roots <: AbstractDict{Base.PkgId,Module}
    methods <: AbstractDict{<:Type,Method}
end

"""Empty `MethodLookup` of `world` that reads package modules from `roots` (`Cache.Roots`)."""
MethodLookup(world::Integer, roots::AbstractDict{Base.PkgId,Module})::MethodLookup =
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

"""Call summary `fact` with callee `callee`."""
with_callee(fact::CallSummary, callee::Callee.Type)::CallSummary = CallSummary(
    (
        name === :callee ? callee : getfield(fact, name) for
        name in fieldnames(CallSummary)
    )...,
)

"""Call facts of unit as method store keeps them: fact with open callee, and its callee (`stored_callee`)."""
const StoredCalls = Vector{<:Tuple{Tuple{Int64,Span},CallSummary,Any}}

(::Type{StoredCalls})(arguments::Any...; keywords...)::StoredCalls =
    (Vector{Tuple{Tuple{Int64,Span},CallSummary,Any}})(arguments...; keywords...)

"""Record bytes of unit without code (`record_bytes`): name tier and engine both keep `nothing`."""
codeless_record()::Vector{UInt8} = serialized(nothing)

"""
Method store bytes of unit `record`, spans counted from `frame` (`Cache.framed`). `nothing` record marks unit without
code. Span outside frame in one of `owned` files gives `Outside`. Dependency line (`DrawSite`) keeps its bytes.
"""
function record_bytes(
    record::Union{Nothing,UnitVerdict}, frame::Cache.Frame, owned::Cache.Owned
)::Cache.Framed.Type
    isnothing(record) && return Cache.Framed.Kept(codeless_record())
    calls = StoredCalls([
        (key, with_callee(fact, Callee.Open()), stored_callee(fact.callee)) for
        (key, fact) in record.calls
    ])
    return Cache.framed((with_calls(record, UnitCalls()), calls), frame, owned)
end

"""
Unit record that method store entry keeps in `bytes` (`record_bytes`), spans back at `frame`; `lookup` finds its
callees. `nothing` for unit without code. Entry without record throws: `effects` run infers such unit instead.
"""
function unit_record!(
    bytes::AbstractVector{UInt8}, lookup::MethodLookup, frame::Cache.Frame
)::Union{Nothing,UnitVerdict}
    isempty(bytes) && throw(
        ArgumentError(
            "method store entry keeps no effects record; effects run must infer its unit",
        ),
    )
    stored = deserialized(
        Union{Nothing,Tuple{UnitVerdict,StoredCalls}}, IOBuffer(bytes), frame, lookup.roots
    )
    isnothing(stored) && return nothing
    record, calls = stored
    return with_calls(
        record,
        UnitCalls([
            key => with_callee(fact, loaded_callee!(callee, lookup)) for
            (key, fact, callee) in calls
        ]),
    )
end

"""
Effects record of each unit in inference order, with its method: typed unit takes its record in `fresh`, stored unit
(`Units.stored`) its record in `stored`. Order keeps first cause per access (`worst`), as run that infers all.
"""
function ordered_records(
    units::Units,
    fresh::AbstractVector{Union{Nothing,T}},
    stored::AbstractVector{Union{Nothing,T}},
)::Vector{Pair{Method,Union{Nothing,T}}} where {T}
    positions = [
        [(index, 0) for index in eachindex(units.typed)];
        [(unit.position, 1) for unit in units.stored]
    ]
    methods = Method[
        [typed.site.method for typed in units.typed];
        [unit.site.method for unit in units.stored]
    ]
    records = Union{Nothing,T}[fresh; stored]
    return [methods[index] => records[index] for index in sortperm(positions)]
end
