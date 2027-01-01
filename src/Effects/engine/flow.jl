using ConcreteStructs: @concrete
"""Effects by origin, whether they cover objects below, and kind at access statement."""
const OriginAccesses = Dict{Tuple{Origin.Type,Bool,EffectKind.T},<:Effect}

(::Type{OriginAccesses})(arguments::Any...; keywords...)::OriginAccesses =
    (Dict{Tuple{Origin.Type,Bool,EffectKind.T},Effect})(arguments...; keywords...)

"""Targets by holder origin, for one slot kind: memory backing or unknown slot."""
const OriginHolds = Dict{Origin.Type,Targets}

"""Callback record during fixpoint: variant and targets of each callee parameter, callable first (`Callback`)."""
const Deferred = @NamedTuple{variant::Variant, arguments::Vector{Targets}}

"""Wide form of `Deferred` for argument annotations."""
const AbstractDeferred = NamedTuple{
    (:variant, :arguments),<:Tuple{AbstractVariant,AbstractVector{<:AbstractTargets}}
}

"""Heap location read by a trace: origin, slot (`nothing` for unknown), and backing flag."""
const TraceDependency = Tuple{Origin.Type,Union{Nothing,Step.Type},Bool}

"""Maximum dependency memberships indexed by one flow."""
const TRACE_MEMBERSHIP_LIMIT = 10_000

"""Cached trace, its dependencies, and its work; `generation` holds cache generation that last charged that work."""
@concrete struct Follow
    targets <: AbstractDict{Origin.Type,<:Doubt}
    dependencies <: AbstractVector{<:Tuple{Origin.Type,Union{Nothing,Step.Type},Bool}}
    work <: Integer
    generation <: Ref{<:Integer}
end

"""
Counters and flags of `Flow` that change while fixpoint runs. `changed` records growth of targets in current round;
`closed_world` records join over methods loaded now, and `cut` path stand-ins cut (`Summary`). `memberships` counts
dependency memberships that traces index (`TRACE_MEMBERSHIP_LIMIT`). `stale` and `generation` preserve work accounting
after heap growth. `work` counts links rounds follow (`over_budget`); `traces` counts trace executions.
`settled`: round after one that changed nothing, so it applies callee accesses and skips callee stores (`apply!`).
"""
mutable struct FlowProgress{M<:Integer,G<:Integer,W<:Integer,T<:Integer}
    memberships::M
    generation::G
    changed::Bool
    stale::Bool
    settled::Bool
    closed_world::Bool
    cut::Bool
    work::W
    traces::T
end

# corset: allow wide-struct -- points-to state of one fixpoint: every field lives exactly as long as that fixpoint
"""
Points-to state of one instance during its fixpoint (`engine.md`, Origins and points-to). Each statement has call outcome,
message flag and release primitive. IR values and arguments have targets. IR values and static parameters have type sources.
Track heap slots by origin, memory backing, unknown-slot stores and global bindings. Store result targets, accesses and
callback records. `progress` tracks counters and round flags. `flush` resolves every callback record here:
root unit has no caller to resolve them. `record` keeps kinds of writes each call statement makes (`call_kinds`).
`scheduler`: instance whose access to scheduler fields of `Task` is audited state (`scheduler_method`). `draws` holds
statements that read default RNG, callee reads before reseed included (`draw!`). `resolved` holds drawing callback
variants each call statement resolves in settled round (`resolve!`).
`follows` keeps slot targets by origin and step (`load!`); `dependents` indexes traces by origins they read.
`below` keeps caller place one step below caller place (`caller_below!`).
`coarse` holds traces beyond `TRACE_MEMBERSHIP_LIMIT`; any heap growth invalidates them.
"""
@concrete struct Flow
    ir::CC.IRCode
    outcomes <: AbstractVector{<:Union{Nothing,Outcome.Type}}
    message <: AbstractVector{Bool}
    primitives <: AbstractVector{<:Union{Nothing,Primitive}}
    values <: AbstractVector{<:AbstractDict{Origin.Type,<:Doubt}}
    derived <: AbstractVector{<:Integer}
    statics <: AbstractVector{<:Integer}
    arguments <: AbstractVector{<:AbstractDict{Origin.Type,<:Doubt}}
    heap <:
    AbstractDict{Origin.Type,<:AbstractDict{Step.Type,<:AbstractDict{Origin.Type,<:Doubt}}}
    backing <: AbstractDict{Origin.Type,<:AbstractDict{Origin.Type,<:Doubt}}
    spread <: AbstractDict{Origin.Type,<:AbstractDict{Origin.Type,<:Doubt}}
    bound <: AbstractDict{GlobalRef,<:AbstractDict{Origin.Type,<:Doubt}}
    result <: AbstractDict{Origin.Type,<:Doubt}
    writes <: AbstractDict{Tuple{Origin.Type,Bool,EffectKind.T},<:Effect}
    reads <: AbstractDict{Tuple{Origin.Type,Bool,EffectKind.T},<:Effect}
    callbacks <: AbstractDict{
        <:Integer,
        <:AbstractVector{
            <:NamedTuple{
                (:variant, :arguments),
                <:Tuple{
                    Tuple{Core.MethodInstance,AbstractVector{<:Pair{<:Integer,Any}}},
                    AbstractVector{<:AbstractDict{Origin.Type,<:Doubt}},
                },
            },
        },
    }
    referent <: AbstractDict{Any,Bool}
    flush::Bool
    record::Bool
    scheduler::Bool
    call_kinds <: AbstractDict{<:Integer,<:AbstractSet{EffectKind.T}}
    draws <: AbstractSet{<:Integer}
    resolved <: AbstractDict{
        <:Integer,
        <:AbstractVector{
            <:Tuple{Core.MethodInstance,AbstractVector{<:Pair{<:Integer,Any}}}
        },
    }
    follows <: AbstractDict{Tuple{Origin.Type,Step.Type},<:Follow}
    below <: AbstractDict{Tuple{Place.Type,Step.Type},<:Union{Nothing,Place.Type}}
    dependents <: AbstractDict{
        <:Tuple{Origin.Type,Union{Nothing,Step.Type},Bool},
        <:AbstractSet{Tuple{Origin.Type,Step.Type}},
    }
    coarse <: AbstractSet{Tuple{Origin.Type,Step.Type}}
    caught <: AbstractSet{<:Integer}
    limit <: Integer
    progress <: FlowProgress
end

"""
Flow of `ir` with call `outcomes` and `message` statements before first round: each referent argument points to its
parameter. Flow keeps own `referent!` answers. `flush` resolves callback records in this instance; `cut` marks instance
whose own code stand-ins cut; `statics` holds sources of each static parameter (`static_sources`); `record` keeps write
kinds of each call; `scheduler` marks scheduler instance (`Flow`). Rounds stop once `work` passes `limit` (`over_budget`).
`caught`: statements inside `try` that catches, so callee throw there need not end instance.
"""
function start_flow(
    ir::CC.IRCode,
    outcomes::AbstractVector{Union{Nothing,Outcome.Type}},
    message::AbstractVector{Bool},
    flush::Bool,
    cut::Bool,
    statics::AbstractVector{<:Integer},
    record::Bool,
    scheduler::Bool,
    limit::Integer,
)::Flow
    Base.require_one_based_indexing(outcomes)
    referent = IdDict{Any,Bool}()
    arguments = [
        referent!(referent, CC.widenconst(type)) ?
        Targets(Origin.Caller(Place.At(Root.Parameter(position), NO_STEPS)) => NO_DOUBT) :
        Targets() for (position, type) in enumerate(ir.argtypes)
    ]
    heap = Dict{Origin.Type,Dict{Step.Type,Targets}}()
    callbacks = Dict{Int,Vector{Deferred}}()
    primitives = Union{Nothing,Primitive}[
        statement_primitive(ir, index, outcomes[index]) for index in 1:length(ir.stmts)
    ]
    handlers = CC.compute_trycatch(ir)
    caught = BitSet(
        index for index in 1:length(ir.stmts) if catch_block(ir, handlers, index) != 0
    )
    progress = FlowProgress(0, 0, false, false, false, false, cut, 0, 0)
    return Flow(
        ir,
        outcomes,
        message,
        primitives,
        [Targets() for _ in 1:length(ir.stmts)],
        zeros(Sources, length(ir.stmts)),
        statics,
        arguments,
        heap,
        OriginHolds(),
        OriginHolds(),
        Dict{GlobalRef,Targets}(),
        Targets(),
        OriginAccesses(),
        OriginAccesses(),
        callbacks,
        referent,
        flush,
        record,
        scheduler,
        Dict{Int,Set{EffectKind.T}}(),
        BitSet(),
        Dict{Int,Vector{Variant}}(),
        Dict{Tuple{Origin.Type,Step.Type},Follow}(),
        Dict{Tuple{Place.Type,Step.Type},Union{Nothing,Place.Type}}(),
        Dict{TraceDependency,Set{Tuple{Origin.Type,Step.Type}}}(),
        Set{Tuple{Origin.Type,Step.Type}}(),
        caught,
        limit,
        progress,
    )
end

"""Release balance primitive of statement `index` of `ir` with call `outcome`: dispatched call only (`primitive`)."""
function statement_primitive(
    ir::CC.IRCode, index::Integer, outcome::Union{Nothing,Outcome.Type}
)::Union{Nothing,Primitive}
    isnothing(outcome) && return nothing
    return @match something(outcome) begin
        Outcome.Dispatch(_, operands) => primitive(ir, operands, ir.stmts[index][:type])
        _ => nothing
    end
end

"""
Solve state of one variant: its summary once library cache or solve gives one, whether its flow passed work limit
(`BUDGET`), and whether summary is final (`solved`). Reach gives each variant its slot, so solve threads write slots and
never table that holds them.
"""
mutable struct Slot
    summary::Union{Nothing,Summary}
    over_budget::Bool
    solved::Bool
end

"""Slot of variant before any summary."""
Slot()::Slot = Slot(nothing, false, false)

"""Summary that slot of `variant` in `slots` holds; error when no solve gave one yet."""
function held_summary(
    slots::AbstractDict{<:AbstractVariant,Slot}, variant::AbstractVariant
)::Summary
    summary = slots[variant].summary
    isnothing(summary) && error("summary of $(first(variant)) read before solve gave one")
    return something(summary)
end

"""
Callee summaries for one instance solve: variants each call statement reaches, one per matching method; solve slot by
variant (`Slot`); and variants whose summaries solve read, so call cycle reruns readers when they change.
"""
@concrete struct Callees
    variants <: AbstractVector{
        <:AbstractVector{<:Tuple{Core.MethodInstance,AbstractVector{<:Pair{<:Integer,Any}}}}
    }
    slots <:
    AbstractDict{<:Tuple{Core.MethodInstance,AbstractVector{<:Pair{<:Integer,Any}}},Slot}
    read <: AbstractSet{<:Tuple{Core.MethodInstance,AbstractVector{<:Pair{<:Integer,Any}}}}
end

"""Summary of `variant` from `callees`, recorded as read."""
function summary!(callees::Callees, variant::AbstractVariant)::Summary
    push!(callees.read, variant)
    return held_summary(callees.slots, variant)
end

"""Add `origin` with `doubt` to `targets`; chain with less doubt wins (`least`). Return whether `targets` changed."""
function add!(targets::Targets, origin::Origin.Type, doubt::Doubt)::Bool
    old = get(targets, origin, nothing)
    new = isnothing(old) ? doubt : least(old, doubt)
    new == old && return false
    targets[origin] = new
    return true
end

"""Union of `parts`, least doubt per origin."""
function union_targets(parts::Any)::Targets
    found = Targets()
    for part in parts, (origin, doubt) in part
        add!(found, origin, doubt)
    end
    return found
end

"""Targets of `targets` with each doubt raised to at least `doubt`."""
raised(targets::AbstractTargets, doubt::Doubt)::Targets =
    Targets(origin => most(flag, doubt) for (origin, flag) in targets)

"""
Unknown object with chain `doubt`: `code` from open call; none for current task and for outside node of callee. Steps
from it and callee nodes for it add no doubt (`trace!`, `map_node!`), so sources of chain stay. Its slots hold stores into
every unknown object, so stored targets take `code` doubt (`stored_doubt`).
"""
unknown(doubt::Doubt)::Targets = Targets(Origin.Unknown() => doubt)

"""Root of `place`."""
root_of(place::Place.Type)::Root.Type = @match place begin
    Place.At(root, _) => root
    Place.Deep(root) => root
end

"""
Join `source` into `target`, each doubt raised to at least `doubt`; mark `flow` changed when `target` changes. Return
whether `target` changed.
"""
function join!(
    flow::Flow, target::Targets, source::Dict{Origin.Type,<:Doubt}, doubt::Doubt=NO_DOUBT
)::Bool
    flow.progress.work += length(source)
    grew = false
    for (origin, flag) in source
        add!(target, origin, most(flag, doubt)) && (grew = true)
    end
    grew && (flow.progress.changed = true)
    return grew
end

"""Targets stored under `key` of `table`, created empty on first use."""
function slot!(table::AbstractDict{K,Targets}, key::K)::Targets where {K}
    return get!(Targets, table, key)
end

"""Add each origin of `source` with its doubt raised to at least `doubt` to `found`."""
function add_all!(found::Targets, source::Dict{Origin.Type,<:Doubt}, doubt::Doubt)::Nothing
    for (origin, flag) in source
        add!(found, origin, most(flag, doubt))
    end
    return nothing
end

"""Add targets stored under `key` of `table`, as `add_all!` adds `source`; absent key adds none."""
function add_all!(
    found::Targets, table::AbstractDict{K,<:AbstractTargets}, key::K, doubt::Doubt
)::Nothing where {K}
    source = get(table, key, nothing)
    isnothing(source) || add_all!(found, source, doubt)
    return nothing
end

"""Call `visit` on targets of every slot of `origin`: fields, memory backing, then unknown slot."""
function foreach_content(visit::F, flow::Flow, origin::Origin.Type)::Nothing where {F}
    slots = get(flow.heap, origin, nothing)
    isnothing(slots) || foreach(visit, values(slots))
    backing = get(flow.backing, origin, nothing)
    isnothing(backing) || visit(backing)
    spread = get(flow.spread, origin, nothing)
    isnothing(spread) || visit(spread)
    return nothing
end

"""
Origins `objects` hold, through slots of fresh objects: access below fresh object (open call operand, vararg tuple)
reaches caller objects inside it. Without fresh object, result is `objects` itself: callers only read it. Fresh object
whose doubt changes is visited again; each change lowers level or adds source, so walk ends.
"""
function beneath(flow::Flow, objects::Targets)::Targets
    any(fresh_origin, keys(objects)) || return objects
    found, pending = copy(objects), filter(fresh_origin, collect(keys(objects)))
    while !isempty(pending)
        origin = pop!(pending)
        foreach_content(flow, origin) do targets
            for (target, doubt) in targets
                add!(found, target, most(doubt, found[origin])) &&
                    fresh_origin(target) &&
                    push!(pending, target)
            end
        end
    end
    return found
end

"""Whether `flow` value of `type` can point to object."""
points!(flow::Flow, @nospecialize(type::Any))::Bool =
    referent!(flow.referent, CC.widenconst(type))

"""Whether global `binding` is constant null pointer (`C_NULL`): pointer into no object."""
null_pointer(binding::GlobalRef)::Bool =
    isconst(binding) &&
    (pointer=getglobal(binding.mod, binding.name); pointer isa Ptr && pointer == C_NULL)

"""Targets of global `binding`: object caller sees there, and objects instance binds to it. Null pointer has none."""
function global_targets(flow::Flow, binding::GlobalRef)::Targets
    null_pointer(binding) && return Targets()
    found = Targets(Origin.Caller(Place.At(Root.Global(binding), NO_STEPS)) => NO_DOUBT)
    add_all!(found, flow.bound, binding, NO_DOUBT)
    return found
end

"""
Targets of IR `value`: SSA value, argument, global binding, or constant object. Constant object is one object outside
caller places: `unknown`, without doubt. Constant null pointer (`C_NULL` that compiler inlines) points into no object.
"""
function value_targets!(flow::Flow, @nospecialize(value::Any))::Targets
    value isa Core.SSAValue && return flow.values[value.id]
    value isa Core.Argument && return flow.arguments[value.n]
    points!(flow, value_lattice(flow.ir, value)) || return Targets()
    value isa GlobalRef && return global_targets(flow, value)
    constant = value isa QuoteNode ? value.value : value
    (constant isa Ptr && constant == C_NULL) && return Targets()
    return unknown(NO_DOUBT)
end

"""
Targets of call `operand`: value, slot at position of spread tuple, or every element of `Rest`. Slot or element whose
type holds no object (`Int` of `push!(v, xs...)`) has none.
"""
function operand_targets!(flow::Flow, operand::Operand.Type)::Targets
    return @match operand begin
        Operand.Value(value) => value_targets!(flow, value)
        Operand.Part(value, position) =>
            points!(flow, operand_type(flow.ir, operand)) ?
            load!(flow, value_targets!(flow, value), Step.Position(position)) : Targets()
        Operand.Rest(value) =>
            points!(flow, operand_type(flow.ir, operand)) ? spread_elements!(flow, value) :
            Targets()
    end
end

"""Targets of every element of spread tuple or array `value`: tuple position is unknown, so any slot (`load_any`)."""
function spread_elements!(flow::Flow, @nospecialize(value::Any))::Targets
    objects = value_targets!(flow, value)
    return value_type(flow.ir, value) <: Tuple ? load_any(flow, objects) :
           load!(flow, objects, Step.Element())
end

"""
Place one `step` below `place` in instance with IR `ir`: exact path while it stays exact (`exact_path`), else `Deep`
of its root. Collapse adds no doubt: object stays below same root (`engine.md`, Origins and points-to).
"""
function extend(ir::CC.IRCode, place::Place.Type, step::Step.Type)::Place.Type
    return @match place begin
        Place.At(root, steps) => (
            extended=PlaceSteps(steps, step);
            exact_path(ir, root, extended) ? Place.At(root, extended) : Place.Deep(root)
        )
        Place.Deep(root) => place
    end
end

"""
Whether object can sit in `step` slot below caller `place`: declared types of place and slot can point (`points!`).
Bits field, or field that concrete type lacks (`Union{}`), holds none. `Deep` place can hold any object.
"""
function slot_holds_objects!(flow::Flow, place::Place.Type, step::Step.Type)::Bool
    return @match place begin
        Place.At(root, steps) => (
            type=foldl(step_type, steps; init=root_type(flow.ir, root));
            points!(flow, type) && points!(flow, step_type(type, step))
        )
        Place.Deep(_) => true
    end
end

"""
Caller place one `step` below caller `place` (`extend`), or `nothing` when that slot holds no object
(`slot_holds_objects!`). Both read declared types only, so flow keeps each answer.
"""
caller_below!(flow::Flow, place::Place.Type, step::Step.Type)::Union{Nothing,Place.Type} =
    get!(
        () ->
            slot_holds_objects!(flow, place, step) ? extend(flow.ir, place, step) : nothing,
        flow.below,
        (place, step),
    )

"""Abstract steps in a row that path keeps: next one collapses it."""
const ABSTRACT_STEPS = 2

"""
Whether path `steps` below `root` in instance with IR `ir` stays exact: path follows declared field types; it collapses
at step into concrete type it already passed (recursive type), at abstract step past `ABSTRACT_STEPS` in a row, or past
`PATH_DEPTH` steps.
"""
function exact_path(ir::CC.IRCode, root::Root.Type, steps::AbstractVector{Step.Type})::Bool
    length(steps) <= PATH_DEPTH || return false
    type, passed, run = root_type(ir, root), Any[], 0
    for step in steps
        isconcretetype(type) && push!(passed, type)
        type = step_type(type, step)
        run = isconcretetype(type) ? 0 : run + 1
        run > ABSTRACT_STEPS && return false
        isconcretetype(type) && type in passed && return false
    end
    return true
end

"""
Targets of `step` slot of `origin`: place below caller object, stored targets, and element of each memory backing
chain reaches, with doubt of chain. Each origin walk counts as work.
"""
function trace!(flow::Flow, origin::Origin.Type, step::Step.Type)::Follow
    flow.progress.traces += 1
    found, reached, pending = Targets(), Targets(), [origin => NO_DOUBT]
    while !isempty(pending)
        current, chain = pop!(pending)
        # Walk origin again only when chain lowers its doubt: result does not depend on visit order.
        add!(reached, current, chain) || continue
        doubt = reached[current]
        @match current begin
            Origin.Caller(place) => (
                below=caller_below!(flow, place, step);
                isnothing(below) || add!(found, Origin.Caller(below), doubt)
            )
            Origin.Unknown() => add!(found, current, doubt)
            Origin.Allocation(_) => nothing
        end
        slots = get(flow.heap, current, nothing)
        isnothing(slots) || add_all!(found, slots, step, doubt)
        add_all!(found, flow.spread, current, doubt)
        backing = get(flow.backing, current, nothing)
        (step == Step.Element() && !isnothing(backing)) || continue
        for (memory, flag) in backing
            push!(pending, memory => most(flag, doubt))
        end
    end
    flow.progress.work += length(reached)
    dependencies = TraceDependency[]
    per_origin = step == Step.Element() ? 3 : 2
    if length(reached) <= (TRACE_MEMBERSHIP_LIMIT - flow.progress.memberships) ÷ per_origin
        for current in keys(reached)
            push!(dependencies, (current, step, false), (current, nothing, false))
            step == Step.Element() && push!(dependencies, (current, nothing, true))
        end
    end
    return Follow(found, dependencies, length(reached), Ref(flow.progress.generation))
end

"""
Targets of `step` slot over every origin of `objects`. Reuse traces until a dependency changes. Charge work as if heap
growth cleared all traces, so the work limit keeps its original behavior.
"""
function load!(flow::Flow, objects::Dict{Origin.Type,<:Doubt}, step::Step.Type)::Targets
    flow.progress.stale && (flow.progress.generation += 1; flow.progress.stale=false)
    found = Targets()
    for (origin, doubt) in objects
        over_budget(flow) && break
        key = (origin, step)
        followed = get(flow.follows, key, nothing)
        if isnothing(followed)
            followed = trace!(flow, origin, step)
            flow.follows[key] = followed
            flow.progress.memberships += length(followed.dependencies)
            isempty(followed.dependencies) && push!(flow.coarse, key)
            for dependency in followed.dependencies
                push!(
                    get!(Set{Tuple{Origin.Type,Step.Type}}, flow.dependents, dependency),
                    key,
                )
            end
        elseif followed.generation[] != flow.progress.generation
            flow.progress.work += followed.work
            followed.generation[] = flow.progress.generation
        end
        flow.progress.work += length(followed.targets)
        for (target, flag) in followed.targets
            add!(found, target, most(flag, doubt))
        end
    end
    return found
end

"""Discard traces that read `dependency` after its heap contents grow."""
function invalidate!(flow::Flow, dependency::TraceDependency)::Nothing
    foreach(key -> delete!(flow.follows, key), flow.coarse)
    empty!(flow.coarse)
    for key in pop!(flow.dependents, dependency, Set{Tuple{Origin.Type,Step.Type}}())
        followed = pop!(flow.follows, key)
        flow.progress.memberships -= length(followed.dependencies)
        for other in followed.dependencies
            other == dependency && continue
            dependents = flow.dependents[other]
            delete!(dependents, key)
            isempty(dependents) && delete!(flow.dependents, other)
        end
    end
    flow.progress.stale = true
    return nothing
end

"""
Targets of any slot of `objects`: caller objects collapse to `Deep`, doubt kept; allocations give every stored slot, through memory
backing too. Serves loads whose slot is not constant. Merged callee objects can back themselves, so walk keeps `seen`.
"""
function load_any(flow::Flow, objects::Dict{Origin.Type,<:Doubt})::Targets
    found, reached, pending = Targets(), Targets(), collect(objects)
    while !isempty(pending)
        origin, chain = pop!(pending)
        # Walk origin again only when chain lowers its doubt: result does not depend on visit order.
        add!(reached, origin, chain) || continue
        doubt = reached[origin]
        @match origin begin
            Origin.Caller(place) =>
                add!(found, Origin.Caller(Place.Deep(root_of(place))), doubt)
            Origin.Unknown() => add!(found, origin, doubt)
            Origin.Allocation(_) => nothing
        end
        slots = get(flow.heap, origin, nothing)
        if !isnothing(slots)
            for targets in values(slots)
                add_all!(found, targets, doubt)
            end
        end
        add_all!(found, flow.spread, origin, doubt)
        backing = get(flow.backing, origin, nothing)
        if !isnothing(backing)
            for (memory, flag) in backing
                push!(pending, memory => most(flag, doubt))
            end
        end
    end
    return found
end

"""
Record access of `kind` in `table` (writes or reads) on each origin of `objects`. Chain doubt raises effect doubt;
blind chain gives cause `alias` unless effect is blind already.
"""
function access!(
    table::OriginAccesses,
    objects::Dict{Origin.Type,<:Doubt},
    below::Bool,
    effect::Effect,
    kind::EffectKind.T,
)::Nothing
    for (origin, doubt) in objects
        reason = if level_of(effect.doubt) == Level.blind
            effect.reason
        elseif level_of(doubt) == Level.blind
            ALIAS
        else
            ""
        end
        found = Effect(most(effect.doubt, doubt), effect.cause, reason)
        key = (origin, below, kind)
        table[key] = haskey(table, key) ? stronger(table[key], found) : found
    end
    return nothing
end

"""Record statement `index` as draw (`Flow`) when it reads with `kind` default RNG."""
draw!(flow::Flow, index::Integer, kind::EffectKind.T)::Nothing =
    (kind == EffectKind.default_rng && push!(flow.draws, index); nothing)

"""
Record write as `access!` on `objects`, when write lands on one of `direct` origins (`y = flag ? a : b; push!(y, 1)`).
Several origins make write on each at least `possible`: run-time values pick one. Blind origin counts too, as in join
of blind and exact member. Known origins all below one caller root keep write below their common place. Write below
fresh object lands somewhere below it, maybe on fresh object alone: caller objects inside it get `possible` write.
"""
function alternative_access!(
    table::OriginAccesses,
    direct::Targets,
    objects::Dict{Origin.Type,<:Doubt},
    below::Bool,
    effect::Effect,
    kind::EffectKind.T,
)::Nothing
    if length(direct) <= 1
        inside =
            below ?
            Targets(
                origin => doubt for (origin, doubt) in objects if !haskey(direct, origin)
            ) : Targets()
        access!(table, isempty(inside) ? objects : direct, below, effect, kind)
        # Doubt in code already covers choice of target: callee it names picks it.
        maybe = level_of(effect.doubt) == Level.none ? CODE_DOUBT : effect.doubt
        access!(table, inside, below, Effect(maybe, effect.cause, effect.reason), kind)
        return nothing
    end
    access!(
        table,
        objects,
        below,
        Effect(most(effect.doubt, CODE_DOUBT), effect.cause, effect.reason),
        kind,
    )
    known = [
        (origin, doubt) for (origin, doubt) in direct if level_of(doubt) != Level.blind
    ]
    length(known) <= 1 && return nothing
    common = common_place(first.(known))
    isnothing(common) && return nothing
    # Run-time choice may pick blind origin outside common place: write below it is then `possible` only.
    chains = reduce(most, (doubt for (_, doubt) in known))
    access!(
        table,
        Targets(
            Origin.Caller(common) =>
                length(known) < length(direct) ? most(chains, CODE_DOUBT) : chains,
        ),
        true,
        effect,
        kind,
    )
    return nothing
end

"""Longest place that holds every caller place of `origins` below it; `nothing` when any origin is no caller place or roots differ."""
function common_place(origins::AbstractVector{Origin.Type})::Union{Nothing,Place.Type}
    places = Place.Type[]
    for origin in origins
        place = @match origin begin
            Origin.Caller(place) => place
            _ => nothing
        end
        isnothing(place) && return nothing
        push!(places, place)
    end
    root = root_of(first(places))
    all(place -> root_of(place) == root, places) || return nothing
    return Place.At(
        root, PlaceSteps(reduce(common_steps, (exact_steps(place) for place in places)))
    )
end

"""Exact steps of `place`; `Deep` place has none, since its path is past exact steps."""
exact_steps(place::Place.Type)::Vector{Step.Type} = @match place begin
    Place.At(_, steps) => collect(steps)
    Place.Deep(_) => Step.Type[]
end

"""Longest common start of step paths `one` and `other`."""
common_steps(
    one::AbstractVector{Step.Type}, other::AbstractVector{Step.Type}
)::Vector{Step.Type} =
    Step.Type[step for (step, _) in Iterators.takewhile(splat(==), zip(one, other))]

"""
Store `values` into `step` slot of every origin of `objects`; `nothing` step stores into unknown slot. Growth makes
slot targets `load!` found stale.
"""
function store!(
    flow::Flow,
    objects::Dict{Origin.Type,<:Doubt},
    step::Union{Nothing,Step.Type},
    values::Targets,
)::Nothing
    for (origin, doubt) in objects
        target =
            isnothing(step) ? slot!(flow.spread, origin) :
            slot!(get!(Dict{Step.Type,Targets}, flow.heap, origin), step)
        join!(flow, target, values, stored_doubt(origin, doubt)) &&
            invalidate!(flow, (origin, step, false))
    end
    return nothing
end

"""
Doubt of targets stored into `origin` reached with `doubt`: at least `code` for unknown object, whose slots merge stores
into every object outside caller places.
"""
stored_doubt(origin::Origin.Type, doubt::Doubt)::Doubt =
    origin == Origin.Unknown() ? most(doubt, CODE_DOUBT) : doubt

"""Store `values` into memory backing of every origin of `objects`; growth makes slot targets `load!` found stale."""
function store_backing!(
    flow::Flow, objects::Dict{Origin.Type,<:Doubt}, values::Targets
)::Nothing
    for (origin, doubt) in objects
        join!(flow, slot!(flow.backing, origin), values, stored_doubt(origin, doubt)) &&
            invalidate!(flow, (origin, nothing, true))
    end
    return nothing
end

"""Bind `values` to global `binding`."""
function bind!(flow::Flow, binding::GlobalRef, values::Targets)::Nothing
    join!(flow, slot!(flow.bound, binding), values)
    return nothing
end

"""Set targets of statement `index` to include `targets`, raised to `doubt`, when its type can point to object."""
function assign!(
    flow::Flow, index::Integer, targets::Targets, doubt::Doubt=NO_DOUBT
)::Nothing
    points!(flow, flow.ir.stmts[index][:type]) &&
        join!(flow, flow.values[index], targets, doubt)
    return nothing
end

"""
One round over every statement of `flow`, with callee summaries from `callees`. Accesses start empty: last round records
them from settled targets and sources, so code doubt of early round with sources still unknown stays out.
"""
function round!(flow::Flow, callees::Callees)::Nothing
    empty!(flow.writes)
    empty!(flow.reads)
    empty!(flow.call_kinds)
    empty!(flow.draws)
    empty!(flow.resolved)
    for index in 1:length(flow.ir.stmts)
        statement!(flow, index, flow.ir.stmts[index][:stmt], callees)
        over_budget(flow) && return nothing
    end
    return nothing
end

"""
Whether `flow` did more work than its limit: targets that loads trace and joins read (`engine.md`, Solve and cache).
Count grows with heap size times call count, so one large body with large callee summaries stops here.
"""
over_budget(flow::Flow)::Bool = flow.progress.work > flow.limit

"""Expression heads that move no object: control, scope, metadata and coverage markers."""
const INERT = (
    :boundscheck,
    :pop_exception,
    :leave,
    :throw_undef_if_not,
    :gc_preserve_begin,
    :gc_preserve_end,
    :loopinfo,
    :meta,
    :inbounds,
    :code_coverage_effect,
    :isdefined,
    :aliasscope,
    :popaliasscope,
    :undefcheck,
    :cfunction,
    :latestworld,
)

"""Transfer statement `index` of `flow` (`engine.md`, Calls)."""
function statement!(
    flow::Flow, index::Integer, @nospecialize(statement::Any), callees::Callees
)::Nothing
    if statement isa Expr
        head = statement.head
        if head in (:call, :foreigncall)
            call!(flow, index, something(flow.outcomes[index]), callees)
        elseif head === :new
            new!(
                flow,
                index,
                statement.args[1],
                Operand.Type[Operand.Value(value) for value in statement.args[2:end]],
            )
        elseif head === :splatnew
            type = value_type(flow.ir, statement.args[2])
            if definite_tuple(type)
                new!(
                    flow,
                    index,
                    statement.args[1],
                    Operand.Type[
                        Operand.Part(statement.args[2], position) for
                        position in 1:fieldcount(type)
                    ],
                )
            else
                # Field count unknown: any field may hold any slot of tuple.
                allocate!(flow, index)
                store!(
                    flow,
                    flow.values[index],
                    nothing,
                    load_any(flow, value_targets!(flow, statement.args[2])),
                )
            end
        elseif head === :new_opaque_closure || head === :copyast
            allocate!(flow, index)
            store!(
                flow,
                flow.values[index],
                nothing,
                union_targets(value_targets!(flow, value) for value in statement.args),
            )
        elseif head === :the_exception
            assign!(flow, index, unknown(CODE_DOUBT))
        elseif head === :static_parameter
            derive!(flow, index, flow.statics[statement.args[1]::Int])
        elseif !(head in INERT)
            throw(
                ArgumentError(
                    "effects engine has no transfer for IR statement head `$head`"
                ),
            )
        end
    elseif statement isa Core.PhiNode
        for position in eachindex(statement.values)
            isassigned(statement.values, position) &&
                pass!(flow, index, statement.values[position])
        end
    elseif statement isa Core.PhiCNode
        for upsilon in statement.values
            node = flow.ir.stmts[(upsilon::Core.SSAValue).id][:stmt]::Core.UpsilonNode
            isdefined(node, :val) && pass!(flow, index, node.val)
        end
    elseif statement isa Core.PiNode
        pass!(flow, index, statement.val)
    elseif statement isa Core.ReturnNode
        isdefined(statement, :val) &&
            join!(flow, flow.result, value_targets!(flow, statement.val))
    elseif statement isa GlobalRef
        isconst(statement) || access!(
            flow.reads,
            global_targets(flow, statement),
            false,
            definite(index),
            EffectKind.memory,
        )
        assign!(flow, index, value_targets!(flow, statement))
    elseif !(
        statement isa
        Union{Nothing,Core.GotoNode,Core.GotoIfNot,Core.EnterNode,Core.UpsilonNode}
    )
        throw(
            ArgumentError(
                "effects engine has no transfer for IR statement of type `$(typeof(statement))`",
            ),
        )
    end
    return nothing
end

"""Pass IR `value` to statement `index` (phi or pi node): its targets and derived type sources."""
function pass!(flow::Flow, index::Integer, @nospecialize(value::Any))::Nothing
    assign!(flow, index, value_targets!(flow, value))
    derive!(flow, index, value_derived(flow, value))
    return nothing
end

"""Add `sources` to derived type sources of statement `index`; mark `flow` changed when they grow."""
function derive!(flow::Flow, index::Integer, sources::AbstractSources)::Nothing
    grown = flow.derived[index] | sources
    grown == flow.derived[index] && return nothing
    flow.derived[index], flow.progress.changed = grown, true
    return nothing
end

"""
Type sources IR `value` derives without object (`engine.md`, Provenance): sources of call or phi that made SSA value;
parameter source of argument, since caller chose its type.
"""
function value_derived(flow::Flow, @nospecialize(value::Any))::Sources
    value isa Core.SSAValue && return flow.derived[value.id]
    value isa Core.Argument && return parameter_source(value.n)
    return Sources(0)
end

"""
Parameter sources of each static parameter of `method` (`engine.md`, Provenance): every parameter whose declared type
holds its type variable, since caller chose that type.
"""
function static_sources(method::Method)::Vector{Sources}
    signature, variables = method.sig, TypeVar[]
    while signature isa UnionAll
        push!(variables, signature.var)
        signature = signature.body
    end
    sources = zeros(Sources, length(variables))
    for (position, type) in enumerate((signature::DataType).parameters),
        (at, variable) in enumerate(variables)

        CC.has_typevar(type, variable) && (sources[at] |= parameter_source(position))
    end
    return sources
end

"""Derived type sources of call `operand` (`value_derived`): spread part and elements take sources of spread value."""
derived_of(flow::Flow, operand::Operand.Type)::Sources = @match operand begin
    Operand.Value(value) => value_derived(flow, value)
    Operand.Part(value, _) => value_derived(flow, value)
    Operand.Rest(value) => value_derived(flow, value)
end

"""Make statement `index` an allocation: its value points to fresh object `Allocation(index)`."""
function allocate!(flow::Flow, index::Integer)::Nothing
    assign!(flow, index, Targets(Origin.Allocation(index) => NO_DOUBT))
    return nothing
end

"""Allocation of `%new(type, operands...)` at `index`: each operand goes into its field, memory fields into backing."""
function new!(
    flow::Flow,
    index::Integer,
    @nospecialize(type_value::Any),
    operands::AbstractVector{Operand.Type},
)::Nothing
    allocate!(flow, index)
    type = CC.instanceof_tfunc(value_lattice(flow.ir, type_value))[1]
    object = flow.values[index]
    for (position, operand) in enumerate(operands)
        targets = operand_targets!(flow, operand)
        isempty(targets) && continue
        if backing_field(type, position)
            store_backing!(flow, object, targets)
        else
            store!(flow, object, field_step(type, position), targets)
        end
    end
    return nothing
end

"""
Struct type that gives fields of object of `type`: concrete `type`, or body of struct family (`Box{<:Function}`),
whose members share field names. Named tuple and tuple families name no fixed fields. `nothing` for other type.
"""
function layout(@nospecialize(type::Any))::Union{Nothing,DataType}
    isconcretetype(type) && return type
    type isa UnionAll || return nothing
    body = Base.unwrap_unionall(type)
    return body isa DataType && isstructtype(body) && !(body <: Union{Tuple,NamedTuple}) ?
           body : nothing
end

"""Whether field `field` of `type` holds memory backing (`GenericMemory` or `GenericMemoryRef`): it adds no path step."""
function backing_field(@nospecialize(type::Any), field::Union{Symbol,Integer})::Bool
    fields = layout(type)
    isnothing(fields) && return false
    fields <: Tuple && return false
    field isa Symbol && !hasfield(fields, field) && return false
    field isa Int && !(1 <= field <= fieldcount(fields)) && return false
    # Field type of family body names its variables; rewrap keeps them bound.
    return Base.rewrap_unionall(fieldtype(fields, field), type) <:
           Union{GenericMemory,GenericMemoryRef}
end

"""
Step for constant field `field` of object of `type`: tuple `Position`, else named `Field` (index becomes name when type
is concrete). `nothing` for field that is not constant.
"""
function field_step(
    @nospecialize(type::Any), @nospecialize(field::Any)
)::Union{Nothing,Step.Type}
    if type isa DataType && type <: Tuple
        return field isa Int ? Step.Position(field) : nothing
    end
    field isa Symbol && return Step.Field(field)
    field isa Int || return nothing
    fields = layout(type)
    isnothing(fields) && return Step.Position(field)
    return 1 <= field <= fieldcount(fields) ? Step.Field(fieldname(fields, field)) :
           Step.Position(field)
end

"""Definite effect starting at statement `index`."""
definite(index::Integer)::Effect = Effect(NO_DOUBT, index, "")
