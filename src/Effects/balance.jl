# Release balance of name tier (`effects.md`, Release balance): hold counts per resource over paths of one unit.

using ConcreteStructs: @concrete
"""
Resource of hold: caller place that holds it, or IR statement of value that names it (`open` result, local lock); and
its kind: lock or `Semaphore` slot (`synchronization`), or file (`io`).
"""
const Resource = Tuple{Union{Place.Type,Int},EffectKind.T}

"""Wide form of `Resource` for argument annotations."""
const AbstractResource = Tuple{Union{Integer,Place.Type},EffectKind.T}

"""
Hold count of resource on one path: `count`, `none` when unknown; upper bound `most` (`count` when exact, `none` when
unbounded); IR statement of acquire that started hold.
"""
@concrete struct Hold
    count <: Option{<:Integer}
    most <: Option{<:Integer}
    acquire <: Integer
end

"""`Hold` with concrete type parameters, for container elements."""
const PlainHold = Hold{Option{Int},Option{Int},Int}

"""Hold counts by resource on one path; absent resource holds exact 0."""
const Counts = Dict{Tuple{Union{Int,Place.Type},EffectKind.T},PlainHold}

"""Change of call to hold of `resource`: `step` of count, or `nothing` when count becomes unknown."""
@concrete struct HoldChange
    resource <: Tuple{Union{Integer,Place.Type},EffectKind.T}
    step <: Union{Nothing,Integer}
end

"""Acquire and release functions of one operand, by function: kind of resource, then step of count."""
const PRIMITIVES = IdDict{Any,Tuple{EffectKind.T,Int}}(
    lock => (EffectKind.synchronization, 1),
    unlock => (EffectKind.synchronization, -1),
    Base.acquire => (EffectKind.synchronization, 1),
    Base.release => (EffectKind.synchronization, -1),
    close => (EffectKind.io, -1),
)

"""Paths per block entry before they join into one: count that grows round loop collapses there."""
const PATH_LIMIT = 4

"""
Path state of release balance (property simulation, as in ESP): hold counts, values of branch conditions path took,
conditions that join dropped, and `blurred`. `l && lock(x); …; l && unlock(x)` balances: path that holds knows `l`.
Branch on dropped condition can pair counts of one joined path with side of other, so path becomes `blurred`: its
facts are `possible`.
"""
@concrete struct Path
    counts <: AbstractDict{<:Tuple{Union{Integer,Place.Type},EffectKind.T},<:Hold}
    conditions <: AbstractDict{Any,Bool}
    dropped <: AbstractSet{Any}
    blurred::Bool
end

"""`Path` with concrete type parameters, for container elements."""
const PlainPath = Path{Counts,Dict{Any,Bool},Set{Any}}

"""Copy of `path` that edits leave `path` unchanged."""
copy_path(path::Path)::Path =
    Path(copy(path.counts), copy(path.conditions), copy(path.dropped), path.blurred)

"""
Identity of resource that IR `operand` of `walk` names: its one caller place, else IR statement of its value
(`resource_root`); `nothing` for literal object. Place that summarizes several objects (`summarized`) names none of
them: each load is its own resource.
"""
function resource_identity(
    walk::Walk, @nospecialize(operand::Any)
)::Union{Nothing,Place.Type,Int}
    value = operand_value(walk, operand)
    !value.fresh &&
        length(value.places) == 1 &&
        !summarized(only(value.places)) &&
        return only(value.places)
    root = resource_root(walk, operand)
    return root isa Core.SSAValue ? root.id : nothing
end

"""
IR value of `operand` under `π` nodes (`underlying`) and catch entry: `PhiC` node whose `ϒ` nodes all pass one value
gives that value. Value live into catch block passes `PhiC`, so release in `finally` names value of `try` body.
"""
function resource_root(walk::Walk, @nospecialize(operand::Any))::Any
    root = underlying(walk, operand)
    root isa Core.SSAValue || return root
    statement = walk.ir.stmts[root.id][:stmt]
    statement isa Core.PhiCNode || return root
    sources = Set{Any}()
    for upsilon in statement.values
        upsilon isa Core.SSAValue || return root
        node = walk.ir.stmts[upsilon.id][:stmt]
        node isa Core.UpsilonNode || return root
        isdefined(node, :val) || return root
        push!(sources, underlying(walk, node.val))
    end
    return length(sources) == 1 ? only(sources) : root
end

"""
Hold change of statement `index` of `walk`: acquire or release of one operand (`PRIMITIVES`), or `open` that gives file.
Function form (`lock(f, l)`, `open(f, path)`) releases inside callee. `trylock` forks path (`unguarded_holds`).
"""
function hold_change(walk::Walk, index::Integer)::Union{Nothing,HoldChange}
    statement = walk.ir.stmts[index][:stmt]
    statement isa Expr || return nothing
    statement.head === :call || return nothing
    parts = call_parts(walk, statement)
    isnothing(parts) && return nothing
    (; callee, operands) = parts
    (isempty(operands) || callable(walk, operands[1])) && return nothing
    callee === open && return operand_type(walk, Core.SSAValue(index)) <: IOStream ?
           HoldChange((index, EffectKind.io), 1) : nothing
    entry = get(PRIMITIVES, callee, nothing)
    (isnothing(entry) || length(operands) != 1) && return nothing
    kind, step = entry
    kind === EffectKind.io &&
        !(operand_type(walk, operands[1]) <: IOStream) &&
        return nothing
    identity = resource_identity(walk, operands[1])
    # Acquire of literal object starts hold of unknown count; its release ends hold of no tracked resource.
    return isnothing(identity) ? HoldChange((index, kind), step > 0 ? nothing : step) :
           HoldChange((identity, kind), step)
end

"""Resource that `trylock` statement `index` of `walk` tries; `nothing` for other statement or literal lock."""
function try_resource(walk::Walk, index::Integer)::Union{Nothing,Resource}
    operand = only_operand(walk, index, trylock)
    isnothing(operand) && return nothing
    identity = resource_identity(walk, something(operand))
    return isnothing(identity) ? nothing : (identity, EffectKind.synchronization)
end

"""Operand of call statement `index` of `walk` to `callee` with one operand; `nothing` for other statement."""
function only_operand(
    walk::Walk, index::Integer, @nospecialize(callee::Any)
)::Union{Nothing,Some{Any}}
    statement = walk.ir.stmts[index][:stmt]
    statement isa Expr || return nothing
    statement.head === :call || return nothing
    parts = call_parts(walk, statement)
    isnothing(parts) && return nothing
    called, operands = parts.callee, parts.operands
    return called === callee && length(operands) == 1 ? Some{Any}(operands[1]) : nothing
end

"""Whether `place` can name several objects: summary of elements (`Element` step) or whole subtree (`Deep`)."""
summarized(place::Place.Type)::Bool = @match place begin
    Place.Deep(_) => true
    Place.At(_, steps) => any(step -> (@match step begin
        Step.Element() => true
        _ => false
    end), steps)
end

"""
Roots that can hold fresh resource value, and statements where caller-visible root (argument, global, value with place)
takes it: code elsewhere can reach value after them, so package call they can run before can release it.
"""
@concrete struct ValueReach
    holders <: AbstractSet{Any}
    escapes <: AbstractSet{<:Integer}
end

"""`ValueReach` with concrete type parameters, for container elements."""
const PlainValueReach = ValueReach{Set{Any},BitSet}

"""Statement users of each root (`root_users`): `Unbuilt` until first value asks, then `Built`. Most units never ask."""
@data RootUsers begin
    Unbuilt()
    Built(Dict{Any,Vector{Int}})
end

"""Reach of fresh resource values of `walk`, kept per value; `users` of each root serve all."""
mutable struct Reaches{W<:Walk,V<:AbstractDict{<:Integer,<:ValueReach}}
    const walk::W
    users::RootUsers.Type
    const values::V
end

"""Reaches of `walk` before any value asks."""
Reaches(walk::Walk)::Reaches =
    Reaches(walk, RootUsers.Unbuilt(), Dict{Int,PlainValueReach}())

"""Reach of resource value `identity` of walk of `reaches`; computes and keeps it first time."""
function value_reach!(reaches::Reaches, identity::Integer)::ValueReach
    haskey(reaches.values, identity) && return reaches.values[identity]
    return reaches.values[identity] = value_reach(
        reaches.walk, identity, built_users!(reaches)
    )
end

"""Statement users of each root of walk of `reaches`; builds them on first call."""
function built_users!(reaches::Reaches)::Dict{Any,Vector{Int}}
    return @match reaches.users begin
        RootUsers.Built(users) => users
        RootUsers.Unbuilt() =>
            (built=root_users(reaches.walk); reaches.users=RootUsers.Built(built); built)
    end
end

"""Statements of `walk` that use each root (`resource_root`) as operand."""
function root_users(walk::Walk)::Dict{Any,Vector{Int}}
    users = Dict{Any,Vector{Int}}()
    for index in 1:length(walk.ir.stmts),
        reference in CC.userefs(walk.ir.stmts[index][:stmt])

        push!(get!(Vector{Int}, users, resource_root(walk, reference[])), index)
    end
    return users
end

"""
Reach of resource value `identity` of `walk` with statement `users` of each root: value itself, result of tuple, `new`,
holding call (`held_operands`) or `φ` node that takes holder, and result and mutable operands of call that takes holder:
call can store holder there. Stream and lock calls (`IO_FUNCTIONS`, `SYNC_FUNCTIONS`) store their operands nowhere.
"""
function value_reach(
    walk::Walk, identity::Integer, users::AbstractDict{Any,<:AbstractVector{<:Integer}}
)::ValueReach
    holders, pending, escapes = Set{Any}(Any[Core.SSAValue(identity)]),
    Any[Core.SSAValue(identity)],
    BitSet()
    while !isempty(pending)
        for index in get(users, pop!(pending), Int[]),
            root in holder_roots(walk, index, holders)
            # Each store escapes on own path, even into root earlier store already reached.
            (root isa Core.SSAValue && isempty(walk.values[root.id].places)) ||
                push!(escapes, index)
            root in holders && continue
            push!(holders, root)
            push!(pending, root)
        end
    end
    return ValueReach(holders, escapes)
end

"""Whether statement `from` of `cfg` can run before statement `to`: earlier in same block, or path from its block."""
function may_run_before(cfg::CC.CFG, from::Integer, to::Integer)::Bool
    source, target = CC.block_for_inst(cfg, from), CC.block_for_inst(cfg, to)
    source == target && from < to && return true
    seen, pending = BitSet(), copy(cfg.blocks[source].succs)
    while !isempty(pending)
        block = pop!(pending)
        block == target && return true
        block in seen && continue
        push!(seen, block)
        append!(pending, cfg.blocks[block].succs)
    end
    return false
end

# corset: allow bang-convention -- memo of reach answers; result never changes
"""
Whether IR `operand` of walk of `reach` can reach `resource`: root that can hold resource value (`value_reach`, kept per value in
`reach`), or caller place at or above resource place, or above place of resource value (`locks` reaches `locks[1]`).
"""
function reaches(
    reach::Reaches, @nospecialize(operand::Any), resource::AbstractResource
)::Bool
    walk = reach.walk
    identity = first(resource)
    identity isa Int &&
        resource_root(walk, operand) in value_reach!(reach, identity).holders &&
        return true
    targets = identity isa Int ? walk.values[identity].places : Set{Place.Type}([identity])
    value = operand_value(walk, operand)
    return any(
        place -> any(target -> covers(place, target), targets),
        Iterators.flatten((value.places, value.inner)),
    )
end

"""Roots that statement `index` of `walk` makes hold value that one of `holders` holds (`value_reach`)."""
function holder_roots(walk::Walk, index::Integer, holders::AbstractSet)::Vector{Any}
    statement = walk.ir.stmts[index][:stmt]
    holds(@nospecialize(operand::Any))::Bool = resource_root(walk, operand) in holders
    if statement isa Core.PhiNode
        return any(
            position ->
                isassigned(statement.values, position) && holds(statement.values[position]),
            eachindex(statement.values),
        ) ? Any[Core.SSAValue(index)] : Any[]
    end
    statement isa Expr || return Any[]
    any(holds, held_operands(walk, statement)) && return Any[Core.SSAValue(index)]
    statement.head === :call || return Any[]
    parts = call_parts(walk, statement)
    isnothing(parts) && return Any[]
    (; callee, operands) = parts
    any(holds, operands) || return Any[]
    (callee in IO_FUNCTIONS || callee in SYNC_FUNCTIONS) && return Any[]
    roots = Any[
        resource_root(walk, operand) for
        operand in operands if may_hold(operand_type(walk, operand))
    ]
    may_hold(operand_type(walk, Core.SSAValue(index))) && push!(roots, Core.SSAValue(index))
    # Literal mutable object (constant global inferred into code) is caller-visible too.
    return Any[
        root for root in roots if root isa Union{Core.SSAValue,Core.Argument,GlobalRef} ||
            ismutable(root isa QuoteNode ? root.value : root)
    ]
end

"""Whether value of `type` can hold other object: neither plain (`PLAIN`) nor concrete bits type."""
may_hold(@nospecialize(type::Any))::Bool =
    !(type <: PLAIN) && !(isconcretetype(type) && isbitstype(type))

"""Whether object at `place` holds object at `other`: same place, `Deep` of its root, or exact path that `other` extends."""
function covers(place::Place.Type, other::Place.Type)::Bool
    place == other && return true
    return @match (place, other) begin
        (Place.Deep(root), Place.At(other_root, _)) => root == other_root
        (Place.Deep(root), Place.Deep(other_root)) => root == other_root
        (Place.At(root, steps), Place.At(other_root, other_steps)) =>
            root == other_root &&
            length(steps) <= length(other_steps) &&
            steps == @view(other_steps[1:length(steps)])
        _ => false
    end
end

"""Whether call of `callee` on `operands` in `walk` runs builtin, or one `Base` or `Core` method: neither releases resource."""
function trusted_call(
    walk::Walk, @nospecialize(callee::Any), operands::AbstractVector{Any}
)::Bool
    callee isa Core.Builtin && return true
    matches = Base._methods_by_ftype(
        Tuple{
            Core.Typeof(callee),Any[operand_type(walk, operand) for operand in operands]...
        },
        1,
        walk.world,
    )
    return matches isa Vector &&
           length(matches) == 1 &&
           Base.moduleroot(only(matches).method.module) in (Base, Core)
end

"""
Whether trusted call can run package code through `operand`: function, or type whose constructor package can define.
Concrete `Base` or `Core` type runs none (`Int` in `parse(Int, text)`), unless package adds constructor method to it.
"""
function runs_code(walk::Walk, @nospecialize(operand::Any))::Bool
    type = present_type(walk, operand)
    type <: Function && return true
    type <: Type || return false
    built =
        type isa DataType && type.name.wrapper === Type ? only(type.parameters) : nothing
    built isa DataType || return true
    Base.moduleroot(parentmodule(built)) in (Base, Core) || return true
    constructors = Base._methods_by_ftype(Tuple{Type{built},Vararg{Any}}, -1, walk.world)
    return !(constructors isa Vector) ||
           any(found -> found.method.module in walk.modules, constructors)
end

"""
Resources of `counts` that call or allocation statement `index` of walk of `reach` hands on: callee can release them. Trusted
call (`trusted_call`) hands on only what operands that run code reach (`runs_code`); `trusted` keeps answer per statement, `reach`
holders per resource value. Call that can run package code hands on resource value that escaped before it (`ValueReach`),
and global resource: package code reaches global without operand.
"""
function handed(
    reach::Reaches, index::Integer, counts::Counts, trusted::AbstractDict{<:Integer,Bool}
)::Vector{Resource}
    walk = reach.walk
    isempty(counts) && return Resource[]
    statement = walk.ir.stmts[index][:stmt]
    statement isa Expr || return Resource[]
    statement.head in (:call, :new) || return Resource[]
    operands, runs = statement.head === :new ? statement.args[2:end] : statement.args,
    statement.head === :call
    parts = statement.head === :call ? call_parts(walk, statement) : nothing
    if !isnothing(parts) &&
        !isnothing(parts.callee) &&
        get!(() -> trusted_call(walk, parts.callee, parts.operands), trusted, index)
        operands = Any[operand for operand in parts.operands if runs_code(walk, operand)]
        runs = !isempty(operands)
    end
    function escaped(resource::Resource)::Bool
        identity = first(resource)
        identity isa Int || return !isnothing(root_global(identity))
        return any(
            escape -> may_run_before(walk.ir.cfg, escape, index),
            value_reach!(reach, identity).escapes,
        )
    end
    # Loop, not comprehension: comprehension would capture `operands` and `runs`, which code above assigns twice.
    found = Resource[]
    for resource in keys(counts)
        (
            (runs && escaped(resource)) ||
            any(@nospecialize(operand) -> reaches(reach, operand, resource), operands)
        ) && push!(found, resource)
    end
    return found
end

"""Make count of `resource` in `counts` unknown, if path holds it. Code it calls can only release, so bound stays."""
function forget!(
    counts::AbstractDict{Tuple{Union{Int64,Place.Type},EffectKind.T},<:Hold},
    resource::AbstractResource,
)::Nothing
    hold = get(counts, resource, nothing)
    isnothing(hold) || (counts[resource] = Hold(none(Int), hold.most, hold.acquire))
    return nothing
end

"""
Apply `change` of statement `index` to `counts`: exact sum, unknown step gives unknown count. Release lowers bound:
release of free resource throws and leaves it free, so bound 0 frees resource. Release of resource path does not
hold may release any hold of its kind, so those counts become unknown.
"""
function apply_change!(
    counts::AbstractDict{Tuple{Union{Int64,Place.Type},EffectKind.T},<:Hold},
    change::HoldChange,
    index::Integer,
)::Nothing
    (; resource, step) = change
    old = get(counts, resource, nothing)
    if isnothing(old) && something(step, 0) < 0
        foreach(
            key -> last(key) == last(resource) && forget!(counts, key),
            collect(keys(counts)),
        )
        return nothing
    end
    free = some(0)
    old = something(old, Hold(free, free, index))
    count, most = if isnothing(step)
        none(Int), none(Int)
    else
        map_or(held -> some(held + step), old.count, none(Int)),
        map_or(bound -> some(max(bound + step, 0)), old.most, none(Int))
    end
    if count == free || most == free
        delete!(counts, resource)
    else
        counts[resource] = Hold(count, most, old.count == free ? index : old.acquire)
    end
    return nothing
end

"""
Join of hold counts `first` and `second`: equal exact counts stay, else unknown; earlier acquire stays. Bound is
larger bound of both, unless it passes bound of unknown side: count that grows round loop gets none.
"""
function join_counts(
    first::AbstractDict{<:Tuple{Union{Integer,Place.Type},EffectKind.T},<:Hold},
    second::AbstractDict{<:Tuple{Union{Integer,Place.Type},EffectKind.T},<:Hold},
)::Counts
    found = Counts()
    for resource in union(keys(first), keys(second))
        left, right = get(first, resource, nothing), get(second, resource, nothing)
        acquire = minimum(hold.acquire for hold in (left, right) if !isnothing(hold))
        count =
            !isnothing(left) && !isnothing(right) && left.count == right.count ?
            left.count : none(Int)
        bounds = Option{Int}[
            isnothing(hold) ? some(0) : hold.most for hold in (left, right)
        ]
        most = any(is_error, bounds) ? none(Int) : some(maximum(unwrap, bounds))
        grown = any(
            hold -> !isnothing(hold) && is_error(hold.count) && hold.most != most,
            (left, right),
        )
        found[resource] = Hold(count, grown ? none(Int) : most, acquire)
    end
    return found
end

"""Conditions both `first` and `second` paths agree on."""
agreed(first::AbstractDict{Any,Bool}, second::AbstractDict{Any,Bool})::Dict{Any,Bool} =
    Dict{Any,Bool}(
        key => value for (key, value) in first if get(second, key, !value) == value
    )

"""
Join `path` into `paths`: path with equal counts and blur keeps conditions both agree on, and drops others (`Path`);
past `PATH_LIMIT` paths, all join into one (`joined_path`). Return whether `paths` changed.
"""
function add_path!(paths::AbstractVector{<:Path}, path::Path)::Bool
    at = findfirst(
        existing -> existing.counts == path.counts && existing.blurred == path.blurred,
        paths,
    )
    if isnothing(at)
        push!(paths, copy_path(path))
    else
        existing = paths[at]
        kept = agreed(existing.conditions, path.conditions)
        dropped = union(
            existing.dropped,
            path.dropped,
            setdiff(union(keys(existing.conditions), keys(path.conditions)), keys(kept)),
        )
        kept == existing.conditions && dropped == existing.dropped && return false
        paths[at] = Path(existing.counts, kept, dropped, existing.blurred)
    end
    if length(paths) > PATH_LIMIT
        joined = joined_path(paths)
        empty!(paths)
        push!(paths, joined)
    end
    return true
end

"""One path for all `paths`: joined counts, conditions all agree on; conditions some path knew or dropped stay dropped."""
function joined_path(paths::AbstractVector{<:Path})::Path
    conditions, dropped = mapreduce(path -> path.conditions, agreed, paths), Set{Any}()
    # Typed loop: `union` of splatted key sets iterates abstract sets, which package methods invalidate.
    for path in paths, known in (keys(path.conditions), path.dropped), condition in known
        haskey(conditions, condition) || push!(dropped, condition)
    end
    return Path(
        mapreduce(path -> path.counts, join_counts, paths),
        conditions,
        dropped,
        any(path -> path.blurred, paths),
    )
end

"""
Successors of `block` of `ir` that `path` reaches, each with path state there. Branch on known condition takes one
side; branch on condition that can depend on condition join dropped (`may_depend!`) blurs path (`Path`). Catch block of `enter` takes states of statements that throw only.
"""
function path_successors(ir::CC.IRCode, block::Integer, path::Path)::Vector{Pair{Int,Path}}
    terminator = ir.stmts[last(ir.cfg.blocks[block].stmts)][:stmt]
    successors = ir.cfg.blocks[block].succs
    if terminator isa Core.GotoIfNot && terminator.dest != block + 1
        condition = terminator.cond
        value = condition isa Bool ? condition : get(path.conditions, condition, nothing)
        isnothing(value) ||
            return [(something(value) ? block + 1 : terminator.dest) => copy_path(path)]
        blurred =
            path.blurred ||
            may_depend!(Set{Int}(), ir, condition, path.dropped, DEPEND_DEPTH)
        taken(side::Bool)::Path = Path(
            copy(path.counts),
            merge(path.conditions, Dict{Any,Bool}(condition => side)),
            setdiff(path.dropped, (condition,)),
            blurred,
        )
        return [block + 1 => taken(true), terminator.dest => taken(false)]
    end
    skipped = terminator isa Core.EnterNode ? terminator.catch_dest : 0
    return [
        successor => copy_path(path) for successor in successors if successor != skipped
    ]
end

"""Statements `may_depend!` follows back from branch condition before it assumes dependence."""
const DEPEND_DEPTH = 16

"""
Whether branch `condition` of `ir` can depend on conditions in `dropped`, within `depth` statements: dropped value,
`φ` node (it picks value by path), call without compiler `:consistent` proof (it can read state branches wrote),
non-constant global, or operand that can depend. Adds each SSA value it walks to `visited`; walked value adds nothing,
so shared operands cost one visit.
"""
function may_depend!(
    visited::AbstractSet{<:Integer},
    ir::CC.IRCode,
    @nospecialize(condition::Any),
    dropped::AbstractSet,
    depth::Integer,
)::Bool
    isempty(dropped) && return false
    condition in dropped && return true
    condition isa GlobalRef && return !isconst(condition)
    condition isa Core.SSAValue || return false
    # Walk that found dependence ended search, so walked value found none.
    condition.id in visited && return false
    push!(visited, condition.id)
    depth > 0 || return true
    statement = ir.stmts[condition.id][:stmt]
    statement isa Union{Core.PhiNode,Core.PhiCNode,Core.UpsilonNode} && return true
    calls = statement isa Expr && statement.head in (:call, :invoke, :foreigncall)
    calls && ir.stmts[condition.id][:flag] & CC.IR_FLAG_CONSISTENT == 0 && return true
    return any(
        reference -> may_depend!(visited, ir, reference[], dropped, depth - 1),
        CC.userefs(statement),
    )
end

"""Heads of IR expressions that can throw: calls and allocations. Flag `nothrow` decides whether each one does."""
const THROWING_HEADS = (:call, :invoke, :foreigncall, :new, :splatnew, :throw_undef_if_not)

"""Whether statement `index` of `ir` may throw: call or global read without compiler `nothrow` flag."""
function may_throw(ir::CC.IRCode, index::Integer)::Bool
    statement = ir.stmts[index][:stmt]
    statement isa GlobalRef ||
        (statement isa Expr && statement.head in THROWING_HEADS) ||
        return false
    return ir.stmts[index][:flag] & CC.IR_FLAG_NOTHROW == 0
end

"""
Catch block of statement `index` of `ir` with `handlers` (`CC.compute_trycatch`): block of innermost `try` or scope
that catches; 0 outside every one.
"""
function catch_block(
    ir::CC.IRCode, handlers::Union{Nothing,CC.HandlerInfo}, index::Integer
)::Int
    isnothing(handlers) && return 0
    handler = handlers.handler_at[index][1]
    handler == 0 && return 0
    enter = CC.get_enter_idx(handlers.handlers[handler])
    destination = (ir.stmts[enter][:stmt]::Core.EnterNode).catch_dest
    # Lowering gives each `enter` catch block, scope `enter` too; optimizer, which walk stops before, drops it.
    destination > 0 ||
        error("`enter` without catch block at statement $enter of unoptimized code")
    return destination
end

"""
Holds that throw skips in unit `walk` with `spans` of its IR statements (F98): forward dataflow of hold counts over
CFG blocks, one state per path (`Path`). `trylock` forks path: success holds one more, and each side knows result.
Statement that may throw outside every `try` while path holds resource gives fact, unless statement changes that hold.
Exact count gives `definite`; unknown count, blurred path, or release of untracked resource of same kind, `possible`. First throw
per resource, `definite` first, stays.
"""
function unguarded_holds(walk::Walk, spans::AbstractVector{Span})::Vector{UnguardedHold}
    ir = walk.ir
    blocks, handlers = ir.cfg.blocks, CC.compute_trycatch(ir)
    entries, trusted, reach = [PlainPath[] for _ in blocks], Dict{Int,Bool}(), Reaches(walk)
    push!(entries[1], Path(Counts(), Dict{Any,Bool}(), Set{Any}(), false))
    pending, found = BitSet(1), Dict{Resource,Tuple{Confidence.T,Int,Int}}()
    while !isempty(pending)
        block = popfirst!(pending)
        for entry in copy(entries[block])
            forks, forked = [(copy_path(entry), first(blocks[block].stmts))], 0
            while !isempty(forks)
                path, start = pop!(forks)
                state, known = path.counts, path.conditions
                for index in start:last(blocks[block].stmts)
                    # Statement in loop defines its value again: condition path took on old value no longer holds.
                    delete!(known, Core.SSAValue(index))
                    delete!(path.dropped, Core.SSAValue(index))
                    change = hold_change(walk, index)
                    target = isnothing(change) ? nothing : change.resource
                    untracked =
                        !isnothing(change) &&
                        something(change.step, 0) < 0 &&
                        !haskey(state, target)
                    foreach(
                        resource -> resource == target || forget!(state, resource),
                        handed(reach, index, state, trusted),
                    )
                    if may_throw(ir, index) && !isempty(state)
                        destination = catch_block(ir, handlers, index)
                        if destination == 0
                            for (resource, hold) in state
                                resource == target && continue
                                sure =
                                    !is_error(hold.count) &&
                                    !path.blurred &&
                                    !(untracked && last(resource) == last(target))
                                fact = (
                                    sure ? Confidence.definite : Confidence.possible,
                                    index,
                                    hold.acquire,
                                )
                                old = get(found, resource, nothing)
                                (isnothing(old) || fact[1:2] < old[1:2]) &&
                                    (found[resource] = fact)
                            end
                        else
                            # Release that throws leaves its resource free: catch block sees it released.
                            thrown = path
                            if change isa HoldChange && something(change.step, 0) < 0
                                thrown = copy_path(path)
                                apply_change!(thrown.counts, change, index)
                            end
                            add_path!(entries[destination], thrown) &&
                                push!(pending, destination)
                        end
                    end
                    isnothing(change) || apply_change!(state, change, index)
                    negated = only_operand(walk, index, !)
                    if !isnothing(negated) && haskey(known, something(negated))
                        known[Core.SSAValue(index)] = !known[something(negated)]
                    end
                    tried = try_resource(walk, index)
                    if !isnothing(tried) && forked < PATH_LIMIT
                        forked += 1
                        push!(
                            forks,
                            (
                                Path(
                                    copy(state),
                                    merge(
                                        known, Dict{Any,Bool}(Core.SSAValue(index) => false)
                                    ),
                                    copy(path.dropped),
                                    path.blurred,
                                ),
                                index + 1,
                            ),
                        )
                        known[Core.SSAValue(index)] = true
                        apply_change!(state, HoldChange(something(tried), 1), index)
                    elseif !isnothing(tried)
                        # Forks past limit: success and failure share path, so count is unknown.
                        apply_change!(state, HoldChange(something(tried), nothing), index)
                    end
                end
                for (successor, taken) in path_successors(ir, block, path)
                    add_path!(entries[successor], taken) && push!(pending, successor)
                end
            end
        end
    end
    return UnguardedHold[
        UnguardedHold(spans[acquire], spans[throws], confidence, last(resource)) for
        (resource, (confidence, throws, acquire)) in found
    ]
end
