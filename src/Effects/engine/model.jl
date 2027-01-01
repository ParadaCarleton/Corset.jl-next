using ConcreteStructs: @concrete
using AutoHashEquals: @auto_hash_equals
using Moshi.Derive: @derive

"""
Abstract object (`engine.md`, Origins and points-to): `Caller` object at place caller can see, object `Allocation` at
IR statement makes (call statement for all fresh objects of callee), or `Unknown` object open call returns.
"""
@data Origin begin
    Caller(Place.Type)
    Allocation(Int)
    Unknown()
end
@derive Origin[Show]

"""
Whether origins `first` and `second` are equal. Hash tables test key equality on every hit; derived `Eq` finds variant
by subtype test, many times slower than matching.
"""
Base.:(==)(first::Origin.Type, second::Origin.Type)::Bool = @match (first, second) begin
    (Origin.Caller(one), Origin.Caller(other)) => one == other
    (Origin.Allocation(one), Origin.Allocation(other)) => one == other
    (Origin.Unknown(), Origin.Unknown()) => true
    _ => false
end

"""Hash of `origin`: variant tag, then its field (`Place` hash)."""
Base.hash(origin::Origin.Type, seed::UInt)::UInt = @match origin begin
    Origin.Caller(place) => hash(place, hash(0x31, seed))
    Origin.Allocation(index) => hash(index, hash(0x32, seed))
    Origin.Unknown() => hash(0x33, seed)
end

"""Whether `origin` is object instance makes: caller cannot see it before call."""
fresh_origin(origin::Origin.Type)::Bool = @match origin begin
    Origin.Allocation(_) => true
    _ => false
end

"""
Doubt level, least first: `none` (definite), `code` (open call: doubt in code, `possible` finding) and `blind` (Corset
limit: blind spot only).
"""
@enumx Level none code blind

"""Sources of `code` doubt as bits, and bits of `Doubt`."""
const Sources = UInt32

"""Wide form of `Sources` for argument annotations."""
const AbstractSources = Integer

"""Bit of `Doubt` for `blind` level; sources use bits below it."""
const BLIND = Sources(1) << (8 * sizeof(Sources) - 1)

"""
Doubt of chain or effect (`engine.md`, Provenance): level (`level_of`), and for `code` level its sources as bits
(`sources_of`). `INHERENT`: doubt in code itself. `OPAQUE`: type Corset chose. Bit `p` (`parameter_source`): open type
of parameter `p`; caller decides. Packed in 4 bytes, since targets and effects copy it in every round: `none` is 0,
`blind` is `BLIND` alone, `code` doubt is its sources. Constructor stores bits as `Sources`, so equal doubts have one type.
"""
struct Doubt{B<:AbstractSources}
    bits::B
    function Doubt(level::Level.T, sources::AbstractSources)::Doubt{Sources}
        (level == Level.code) == (sources != 0) || throw(
            ArgumentError("doubt has sources exactly at `code` level: $level, $sources")
        )
        sources & BLIND == 0 ||
            throw(ArgumentError("doubt sources use bits below `BLIND`: $sources"))
        return new{Sources}(level == Level.blind ? BLIND : sources)
    end
end

"""Doubt as tables store it."""
const PackedDoubt = Doubt{Sources}

"""Level of `doubt`."""
level_of(doubt::Doubt)::Level.T =
    if doubt.bits == 0
        Level.none
    elseif doubt.bits == BLIND
        Level.blind
    else
        Level.code
    end

"""Sources of `doubt`: none below `code` level and above it."""
sources_of(doubt::Doubt)::Sources = doubt.bits & ~BLIND

"""Source bit of doubt in code itself: no parameter type resolves it."""
const INHERENT = Sources(1)

"""Last parameter with own source bit; later parameters count as `INHERENT`."""
const LAST_PARAMETER = 8 * sizeof(Sources) - 3

"""Source bit of open type Corset chose: `FunctionStandIn` argument."""
const OPAQUE = Sources(1) << (LAST_PARAMETER + 1)

"""Source bits of parameters 1 to `LAST_PARAMETER`."""
const PARAMETERS = (Sources(1) << (LAST_PARAMETER + 1)) - Sources(2)

"""Source bit of parameter `position` (callee is 1); past `LAST_PARAMETER`, `INHERENT`."""
parameter_source(position::Integer)::Sources =
    1 <= position <= LAST_PARAMETER ? Sources(1) << position : INHERENT

"""No doubt: definite."""
const NO_DOUBT = Doubt(Level.none, Sources(0))

"""Doubt in code itself."""
const CODE_DOUBT = Doubt(Level.code, INHERENT)

"""Blind doubt: Corset limit."""
const BLIND_DOUBT = Doubt(Level.blind, Sources(0))

"""
Doubt of chain through steps with `first` and `second`: most doubtful level. Two `code` doubts join sources: doubt is
in code when either source is.
"""
function most(first::Doubt, second::Doubt)::Doubt
    level_of(first) == level_of(second) &&
        return Doubt(level_of(first), sources_of(first) | sources_of(second))
    return level_of(first) > level_of(second) ? first : second
end

"""
Doubt of two chains to one origin: least doubtful level. Two `code` doubts join sources: access through either chain is
`possible` when its source is code.
"""
function least(first::Doubt, second::Doubt)::Doubt
    level_of(first) == level_of(second) &&
        return Doubt(level_of(first), sources_of(first) | sources_of(second))
    return level_of(first) < level_of(second) ? first : second
end

"""
Origins value may point to, each with doubt of chain to it: none when exact, `code` through open call result, `blind`
through collapsed path or merged call result. Two chains to one origin keep less doubt (`least`).
"""
const Targets = Dict{Origin.Type,PackedDoubt}

"""Wide form of `Targets` for argument annotations."""
const AbstractTargets = AbstractDict{Origin.Type,<:Doubt}

"""
Effect on one place: doubt, IR statement where it starts in instance that summary describes, and blind spot cause when
doubt is `blind` (empty otherwise).
"""
@concrete struct Effect{D<:Doubt}
    doubt::D
    cause <: Integer
    reason <: AbstractString
end

"""
Effect of two chains on one place: less doubt (`least`), cause and reason of chain with lower level, then earlier
cause; order is total, so rounds agree.
"""
function stronger(first::Effect, second::Effect)::Effect
    chosen =
        isless(
            (level_of(second.doubt), second.cause, second.reason),
            (level_of(first.doubt), first.cause, first.reason),
        ) ? second : first
    return Effect(least(first.doubt, second.doubt), chosen.cause, chosen.reason)
end

"""
Node of exported points-to graph: object caller can see at place, `Fresh` object instance makes at IR statement, or
object `Outside` every place.
"""
@data Node begin
    Placed(Place.Type)
    Fresh(Int)
    Outside()
end
@derive Node[Show]

"""Whether nodes `first` and `second` are equal."""
Base.:(==)(first::Node.Type, second::Node.Type)::Bool = @match (first, second) begin
    (Node.Placed(one), Node.Placed(other)) => one == other
    (Node.Fresh(one), Node.Fresh(other)) => one == other
    (Node.Outside(), Node.Outside()) => true
    _ => false
end

"""Hash of `node`: variant tag, then its field (`Place` hash)."""
Base.hash(node::Node.Type, seed::UInt)::UInt = @match node begin
    Node.Placed(place) => hash(place, hash(0x41, seed))
    Node.Fresh(index) => hash(index, hash(0x42, seed))
    Node.Outside() => hash(0x43, seed)
end

"""Equality of origins and nodes: their fields hold no floating-point or `missing` value."""
function (Base.isequal(first::T, second::T)::Bool) where {T<:Union{Origin.Type,Node.Type}}
    first == second
end

"""Nodes value may point to, each with doubt as in `Targets`."""
const Nodes = Dict{Node.Type,PackedDoubt}

"""Wide form of `Nodes` for argument annotations."""
const AbstractNodes = AbstractDict{Node.Type,<:Doubt}

"""Effects by place, whether they cover places below, and kind."""
const Accesses = Dict{Tuple{Place.Type,Bool,EffectKind.T},<:Effect}

(::Type{Accesses})(arguments::Any...; keywords...)::Accesses =
    (Dict{Tuple{Place.Type,Bool,EffectKind.T},Effect})(arguments...; keywords...)

"""Stores of exported graph by holder node and slot."""
const Edges = Dict{Tuple{Node.Type,Step.Type},Nodes}

"""Stores of exported graph by holder node, for one slot kind: memory backing or unknown slot."""
const Holds = Dict{Node.Type,Nodes}

"""Resource of release balance (`engine.md`, Release balance): lock or `Semaphore` slot, or file that `open` returns."""
@enumx Resource lock file

"""
Hold count of resource (`engine.md`, Release balance): acquires less releases at `none` level; `code` level is join of
different counts; `blind` level is release pattern Corset cannot count, with `reason`. `cause`: statement that took hold
first. Count is 0 above `none` level, so equal counts compare equal.
"""
struct HoldCount{C<:Integer,S<:Integer,R<:AbstractString}
    count::C
    level::Level.T
    cause::S
    reason::R
    function HoldCount(
        count::C, level::Level.T, cause::S, reason::R
    )::HoldCount{C,S,R} where {C<:Integer,S<:Integer,R<:AbstractString}
        (level == Level.blind) == !isempty(reason) || throw(
            ArgumentError(
                "hold count has reason exactly at `blind` level: $level, $reason"
            ),
        )
        return new{C,S,R}(level == Level.none ? count : zero(count), level, cause, reason)
    end
end

"""Hold count as tables store it."""
const StoredHold = HoldCount{Int,Int,String}

"""
Hold counts by exported node and resource; absent key holds exact 0. Merged fresh node can hold file and its own lock,
so resource is part of key.
"""
const HoldCounts = Dict{Tuple{Node.Type,Resource.T},StoredHold}

"""Hold that throw skips release of (`engine.md`, Release balance, F98): hold count at throw, and throw statement."""
const Unguarded = @NamedTuple{hold::StoredHold, throws::Int}

"""
Instance with constant arguments its callee uses as field name or branch condition, by position (`engine.md`, Calls):
`getproperty(x, :a)` summary loads field `a`. Pre-inlining IR keeps such wrapper calls, so summary without constant
loses field.
"""
const Variant = Tuple{Core.MethodInstance,Vector{Pair{Int,Any}}}

"""Wide form of `Variant` for argument annotations."""
const AbstractVariant = Tuple{Core.MethodInstance,AbstractVector{<:Pair{<:Integer,Any}}}

"""Constant that makes variant: slot name (`Symbol`, `Int`, `Module`) or branch condition (`Bool`)."""
const VariantConstant = Union{Symbol,Int,Module,Bool}

"""
Callback record (`engine.md`, Calls, step 4): static call of callable that holds caller object. Caller applies accesses
of `variant` where callable is fresh. `parameters` holds nodes of each callee parameter, callable first.
"""
const Callback = @NamedTuple{variant::Variant, parameters::Vector{Nodes}}

"""
Default RNG facts of instance: `seeds` when every normal exit follows reseed (`engine.md`, Task bodies); `draws` when
read can come before reseed; `site`: library line that draws (`engine.md`, Effect kinds), `nothing` when none.
`through`: nearest package methods outside closures that draws go through (`draw_paths!`); `direct`: statement of
first draw that goes through none of them, 0 when none. Caller reads only whether it is 0.
"""
@auto_hash_equals struct DefaultRng{T<:AbstractVector{Method},D<:Integer}
    seeds::Bool
    draws::Bool
    site::Union{Nothing,LineNumberNode}
    through::T
    direct::D
end

"""
Release balance of instance: hold counts at normal exit (`held`) and throw exit (`thrown`), and holds own throws skip
(`unguarded`, local resources too).
"""
@auto_hash_equals struct Balance{
    H<:AbstractDict{Tuple{Node.Type,Resource.T},<:HoldCount},
    T<:AbstractDict{Tuple{Node.Type,Resource.T},<:HoldCount},
    U<:AbstractDict{
        Tuple{Node.Type,Resource.T},
        <:NamedTuple{(:hold, :throws),<:Tuple{HoldCount,Integer}},
    },
}
    held::H
    thrown::T
    unguarded::U
end

"""Release balance of instance that holds nothing."""
empty_balance()::Balance =
    Balance(HoldCounts(), HoldCounts(), Dict{Tuple{Node.Type,Resource.T},Unguarded}())

"""
Effect summary of method instance: writes and reads by place and whether they cover places below; stores between
objects caller can see and fresh objects (`edges` by slot, `backing` for memory, `spread` for unknown slot, `bound`
for global binding); callback records whose accesses caller applies; result nodes; count of fresh nodes;
`closed_world`: summary joins methods loaded now, so its "writes nothing" is at most `possible`; `cut`: path
stand-ins cut reaches it, so its "writes nothing" holds for stand-ins only; `returns`: instance can return normally.
Places need parameters and globals only. `balance`: release balance; `rng`: default RNG facts.
"""
@concrete struct Summary
    writes <: AbstractDict{Tuple{Place.Type,Bool,EffectKind.T},<:Effect}
    reads <: AbstractDict{Tuple{Place.Type,Bool,EffectKind.T},<:Effect}
    edges <: AbstractDict{Tuple{Node.Type,Step.Type},<:AbstractDict{Node.Type,<:Doubt}}
    backing <: AbstractDict{Node.Type,<:AbstractDict{Node.Type,<:Doubt}}
    spread <: AbstractDict{Node.Type,<:AbstractDict{Node.Type,<:Doubt}}
    bound <: AbstractDict{GlobalRef,<:AbstractDict{Node.Type,<:Doubt}}
    callbacks <: AbstractSet{
        <:NamedTuple{
            (:variant, :parameters),
            <:Tuple{
                Tuple{Core.MethodInstance,AbstractVector{<:Pair{<:Integer,Any}}},
                AbstractVector{<:AbstractDict{Node.Type,<:Doubt}},
            },
        },
    }
    result <: AbstractDict{Node.Type,<:Doubt}
    fresh <: Integer
    closed_world::Bool
    cut::Bool
    returns::Bool
    balance <: Balance
    rng <: DefaultRng
end

"""
Summary of instance that writes, reads and returns nothing, with reseed fact `seeds` and `returns`. Shortcut unit never reseeds. Call
cycle member that solve reruns starts reseeded: `widen` lowers `seeds` from there, as must analysis needs.
"""
empty_summary(seeds::Bool, returns::Bool)::Summary = Summary(
    Accesses(),
    Accesses(),
    Edges(),
    Holds(),
    Holds(),
    Dict{GlobalRef,Nodes}(),
    Set{Callback}(),
    Nodes(),
    0,
    false,
    false,
    returns,
    empty_balance(),
    DefaultRng(seeds, false, nothing, Method[], 0),
)

"""Package methods draws of instance go through, and statement of first draw that goes through none (`DefaultRng`)."""
const DrawPaths = @NamedTuple{through::Vector{Method}, direct::Int}

"""Wide form of `DrawPaths` for argument annotations."""
const AbstractDrawPaths = NamedTuple{
    (:through, :direct),<:Tuple{AbstractVector{Method},Integer}
}

"""Earlier of statements `first` and `second`; 0 stands for none."""
first_statement(first::Integer, second::Integer)::Int =
    if iszero(first)
        second
    elseif iszero(second)
        first
    else
        min(first, second)
    end

"""Whether summaries `first` and `second` hold same effects, stores, result and causes."""
same(first::Summary, second::Summary)::Bool =
    all(name -> getfield(first, name) == getfield(second, name), fieldnames(Summary))

"""Blind spot cause of access that still changes when call cycle summary widens (`widen`)."""
const UNSETTLED = "unsettled call cycle"

"""Cause of blind spot that alias through blind link gives: access, or package global that result may hold."""
const ALIAS = "alias"

"""Union of `old` and `new` nodes; less doubt wins (`least`)."""
union_nodes(old::Dict{Node.Type,<:Doubt}, new::AbstractNodes)::Nodes =
    mergewith(least, old, new)

"""Union of `old` and `new` stores by holder."""
function (
    union_stores(
        old::AbstractDict{K,<:AbstractNodes}, new::AbstractDict{K,<:AbstractNodes}
    )::Dict{K,Nodes}
) where {K}
    mergewith(union_nodes, old, new)
end

"""Union of `old` and `new` accesses: access that differs between them becomes blind (`UNSETTLED`)."""
widen_accesses(
    old::Accesses, new::AbstractDict{Tuple{Place.Type,Bool,EffectKind.T},<:Effect}
)::Accesses = mergewith(
    (first, second) ->
        first == second ? first : Effect(BLIND_DOUBT, first.cause, UNSETTLED),
    old,
    new,
)

"""
Summary `new` widened by `old`: union of both; access that differs becomes blind. Join of methods is not monotone, so
call cycle can loop; widened summaries only grow through finite values, so cycle settles.
"""
function widen(old::Summary, new::Summary)::Summary
    writes, reads = widen_accesses(old.writes, new.writes),
    widen_accesses(old.reads, new.reads)
    edges, backing, spread = union_stores(old.edges, new.edges),
    union_stores(old.backing, new.backing),
    union_stores(old.spread, new.spread)
    bound, callbacks, result = union_stores(old.bound, new.bound),
    union(old.callbacks, new.callbacks),
    union_nodes(old.result, new.result)
    return Summary(
        writes,
        reads,
        edges,
        backing,
        spread,
        bound,
        callbacks,
        result,
        max(old.fresh, new.fresh),
        old.closed_world || new.closed_world,
        old.cut || new.cut,
        old.returns || new.returns,
        widen_balance(old.balance, new.balance),
        DefaultRng(
            old.rng.seeds && new.rng.seeds,
            old.rng.draws || new.rng.draws,
            isnothing(old.rng.site) ? new.rng.site : old.rng.site,
            ordered_methods([old.rng.through; new.rng.through]),
            first_statement(old.rng.direct, new.rng.direct),
        ),
    )
end

"""Balance `new` widened by `old`: hold count and unguarded hold that differ become blind (`unsettled`)."""
function widen_balance(old::Balance, new::Balance)::Balance
    unguarded = mergewith(
        (first, second) ->
            first == second ? first : (hold=unsettled(first.hold), throws=first.throws),
        old.unguarded,
        new.unguarded,
    )
    return Balance(
        widen_holds(old.held, new.held), widen_holds(old.thrown, new.thrown), unguarded
    )
end

"""Blind hold of resource of `hold` with cause `UNSETTLED`: count that still changes when call cycle widens."""
unsettled(hold::HoldCount)::HoldCount = HoldCount(0, Level.blind, hold.cause, UNSETTLED)

"""Hold counts of `old` and `new` by key, absent key 0: count that differs becomes blind (`unsettled`)."""
function widen_holds(old::HoldCounts, new::HoldCounts)::HoldCounts
    found = HoldCounts()
    for key in union(keys(old), keys(new))
        first, second = get(old, key, nothing), get(new, key, nothing)
        found[key] =
            first == second ? something(first) : unsettled(something(first, second))
    end
    return found
end

"""
Library summary cache (`engine.md`, Solve and cache): serialized `LibraryEntry` by entry key (`variant_key!`,
`instance_entry_key!`), and instance keys of entries (`instance_key!`). Entry deserializes on hit only, since it can
name modules that other environments lack.
"""
@concrete struct Library
    entries <: AbstractDict{<:AbstractString,<:Cache.Stamped}
    instances <: AbstractSet{<:AbstractString}
end

"""Library cache of `entries`."""
Library(entries::AbstractDict{<:AbstractString,<:Cache.Stamped})::Library =
    Library(entries, Set{String}(stamped.instance for stamped in values(entries)))

"""Library cache without entries."""
Library()::Library = Library(Dict{String,Cache.Stamped}())

"""Whether `library` holds no entry."""
Base.isempty(library::Library)::Bool = isempty(library.entries)

"""
Library cache entry: summary of variant (no callback record), variant parameters of instance, or whether
stand-ins cut its code; and throw helper verdict of each callee whose verdict solve read (`helper!`).
"""
@concrete struct LibraryEntry
    value <: Union{Bool,Summary,AbstractSet{<:Integer}}
    helpers <: AbstractVector{Pair{Any,Bool}}
end

"""
Summary of instance with `count` parameters engine cannot analyze, for blind spot `cause`: blind write and read below
every parameter and global state (`Elsewhere`), result anywhere. Without `Elsewhere`, caller of `f()` would lose blind spot.
It may draw and need not reseed.
"""
function open_summary(count::Integer, cause::AbstractString)::Summary
    places = [Place.At(Root.Parameter(position), NO_STEPS) for position in 1:count]
    effects = Accesses(
        (place, true, EffectKind.memory) => Effect(BLIND_DOUBT, 0, cause) for
        place in [places; Place.At(Root.Elsewhere(), NO_STEPS)]
    )
    result = Nodes(Node.Placed(place) => BLIND_DOUBT for place in places)
    result[Node.Outside()] = BLIND_DOUBT
    return Summary(
        effects,
        copy(effects),
        Edges(),
        Holds(),
        Holds(),
        Dict{GlobalRef,Nodes}(),
        Set{Callback}(),
        result,
        0,
        false,
        false,
        true,
        empty_balance(),
        DefaultRng(false, true, nothing, Method[], 1),
    )
end
