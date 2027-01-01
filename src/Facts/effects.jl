using ConcreteStructs: @concrete
using Random: Random, AbstractRNG

"""Step of access path: named `Field`, tuple `Position`, or `Element` of array memory."""
@data Step begin
    Field(Symbol)
    Position(Int)
    Element()
end
@derive Step[Show]

"""
Object access starts from: `Parameter` by argument position (1 is called function), `Global` binding, or `Elsewhere`:
global state no binding names (`Random.seed!()`, foreign call).
"""
@data Root begin
    Parameter(Int)
    Global(GlobalRef)
    Elsewhere()
end
@derive Root[Show]

"""Read-only access steps and their precomputed hash."""
struct PlaceSteps{S<:AbstractVector{Step.Type},F<:Unsigned} <: AbstractVector{Step.Type}
    steps::S
    fingerprint::F
    """Copy `steps` and cache their hash."""
    function PlaceSteps(steps::AbstractVector{Step.Type})::PlaceSteps
        copied = Vector{Step.Type}(steps)
        return new{Vector{Step.Type},UInt}(copied, steps_hash(copied, UInt(0)))
    end
    """Path of `steps` then `step`: one allocation; hash extends hash of `steps`."""
    function PlaceSteps(steps::PlaceSteps, step::Step.Type)::PlaceSteps
        return new{Vector{Step.Type},UInt}(
            [getfield(steps, :steps); step], hash(step, getfield(steps, :fingerprint))
        )
    end
end

"""Path as `Place` stores it: constructors build this type alone."""
const StoredSteps = PlaceSteps{Vector{Step.Type},UInt}

"""Copy `steps` into a read-only path."""
Base.convert(::Type{StoredSteps}, steps::AbstractVector{Step.Type})::StoredSteps =
    PlaceSteps(steps)
"""Fields are private: steps behind cached hash must not change. Code inside `Facts` reads them with `getfield`."""
Base.getproperty(::PlaceSteps, name::Symbol)::Union{} =
    throw(ArgumentError("PlaceSteps field `$name` is private"))
"""Size of `steps`."""
Base.size(steps::PlaceSteps)::Tuple{Int} = (length(getfield(steps, :steps)),)
"""Step at `index` in `steps`."""
Base.getindex(steps::PlaceSteps, index::Int)::Step.Type = getfield(steps, :steps)[index]
"""Index `PlaceSteps` by position."""
Base.IndexStyle(::Type{<:PlaceSteps})::IndexLinear = IndexLinear()
"""Show `steps` as a vector."""
Base.show(io::IO, steps::PlaceSteps)::Nothing = show(io, getfield(steps, :steps))

"""Object reached from root: exact `At` path, or `Deep`: some object below root past exact path."""
@data Place begin
    At(Root.Type, StoredSteps)
    Deep(Root.Type)
end
@derive Place[Show]

# Hash tables test key equality on every hit. Derived `Eq` finds variant by subtype test; matching is many times faster.

"""Whether steps `first` and `second` are equal."""
Base.:(==)(first::Step.Type, second::Step.Type)::Bool = @match (first, second) begin
    (Step.Field(one), Step.Field(other)) => one === other
    (Step.Position(one), Step.Position(other)) => one == other
    (Step.Element(), Step.Element()) => true
    _ => false
end

"""Whether roots `first` and `second` are equal."""
Base.:(==)(first::Root.Type, second::Root.Type)::Bool = @match (first, second) begin
    (Root.Parameter(one), Root.Parameter(other)) => one == other
    (Root.Global(one), Root.Global(other)) => one == other
    (Root.Elsewhere(), Root.Elsewhere()) => true
    _ => false
end

"""Whether places `first` and `second` are equal: same root and steps."""
Base.:(==)(first::Place.Type, second::Place.Type)::Bool = @match (first, second) begin
    (Place.At(one, steps), Place.At(other, others)) => one == other && steps == others
    (Place.Deep(one), Place.Deep(other)) => one == other
    _ => false
end

"""Equality of steps, roots and places: their fields hold no floating-point or `missing` value."""
function (
    Base.isequal(first::T, second::T)::Bool
) where {T<:Union{Step.Type,Root.Type,Place.Type}}
    first == second
end

# Derived `Hash` hashes steps through generic array hash and module by object id; tags and loops are faster.

"""Hash of `step`: variant tag, then its field."""
Base.hash(step::Step.Type, seed::UInt)::UInt = @match step begin
    Step.Field(name) => hash(name, hash(0x01, seed))
    Step.Position(index) => hash(index, hash(0x02, seed))
    Step.Element() => hash(0x03, seed)
end

"""Hash of `root`: variant tag, then its field; global by module name and binding name."""
Base.hash(root::Root.Type, seed::UInt)::UInt = @match root begin
    Root.Parameter(position) => hash(position, hash(0x11, seed))
    Root.Global(binding) =>
        hash(binding.name, hash(nameof(binding.mod), hash(0x12, seed)))
    Root.Elsewhere() => hash(0x13, seed)
end

"""Hash of `place`: variant tag, root, then precomputed steps hash."""
Base.hash(place::Place.Type, seed::UInt)::UInt = @match place begin
    Place.At(root, steps) =>
        hash(getfield(steps, :fingerprint), hash(root, hash(0x21, seed)))
    Place.Deep(root) => hash(root, hash(0x22, seed))
end

"""Hash of `steps` after `seed`, one step at a time."""
function steps_hash(steps::AbstractVector{Step.Type}, seed::Integer)::UInt
    for step in steps
        seed = hash(step, seed)
    end
    return seed
end

"""Empty path; read-only, so every root place shares it."""
const NO_STEPS = PlaceSteps(Step.Type[])

"""Steps of longest exact path; longer path collapses to `Deep` (`effects.md`, Roots)."""
const PATH_DEPTH = 8

"""Source text of `step` after its object: `.field`, `[position]` or `[…]` for array element."""
step_text(step::Step.Type)::String = @match step begin
    Step.Field(name) => "." * string(name)
    Step.Position(position) => "[$position]"
    Step.Element() => "[…]"
end

"""
Source text of `root` in `method`: argument name (closure itself for argument 1 of anonymous function), qualified
global name, or global state.
"""
root_text(method::Method, root::Root.Type)::String = @match root begin
    Root.Parameter(position) => (
        name=Base.method_argnames(method)[position];
        name === Symbol("#self#") ? "closure" : string(name)
    )
    Root.Global(binding) => string(binding.mod, ".", binding.name)
    Root.Elsewhere() => "global state"
end

"""Source text of `place` in `method`, as code writes path to it: `items.data[…]`; `Deep` place adds `or below`."""
place_text(method::Method, place::Place.Type)::String = @match place begin
    Place.At(root, steps) => root_text(method, root) * join(step_text.(steps))
    Place.Deep(root) => root_text(method, root) * " or below"
end

"""Root of `place`."""
place_root(place::Place.Type)::Root.Type = @match place begin
    Place.At(root, _) => root
    Place.Deep(root) => root
end

"""Object `step` names in `holder`; `nothing` for field `holder` lacks, or element step of other holder than `Ref`."""
step_child(@nospecialize(holder::Any), step::Step.Type)::Union{Nothing,Some{Any}} =
    @match step begin
        Step.Field(name) =>
            hasfield(typeof(holder), name) && isdefined(holder, name) ?
            Some{Any}(getfield(holder, name)) : nothing
        Step.Position(position) =>
            1 <= position <= nfields(holder) && isdefined(holder, position) ?
            Some{Any}(getfield(holder, position)) : nothing
        # `Ref` holds one element: `r[]` loads it.
        Step.Element() =>
            holder isa Base.RefValue && isdefined(holder, :x) ? Some{Any}(holder.x) :
            nothing
    end

"""
Objects `place` passes now in value of global, root value first and object at place last, and whether values settle
path: constant root, no mutable holder on it. Code can rebind other root or repoint holder. `nothing` for unknown value,
and for `written` place that is non-constant global itself: write there can rebind global, so it names no object.
"""
function current_objects(
    place::Place.Type, written::Bool
)::Union{Nothing,@NamedTuple{path::Vector{Any},settled::Bool}}
    (; ref, steps) = @match place begin
        Place.At(Root.Global(ref), steps) => (; ref, steps)
        _ => return nothing
    end
    isdefined(ref.mod, ref.name) || return nothing
    fixed = isconst(ref.mod, ref.name)
    written && !fixed && isempty(steps) && return nothing
    found, settled = Any[getglobal(ref.mod, ref.name)], fixed
    for step in steps
        settled &= !ismutable(last(found))
        next = step_child(last(found), step)
        isnothing(next) && return nothing
        push!(found, something(next))
    end
    return (path=found, settled=settled)
end

"""Whether argument of declared `type` can hold random number generator; `Any` counts for none."""
takes_rng(@nospecialize(type::Any))::Bool =
    type !== Any && typeintersect(type, AbstractRNG) !== Union{}

"""
Whether `method` declares type at argument `position` (1 is first after callee) that takes every random number generator;
`Any` and missing argument count for none.
"""
function takes_every_rng(method::Method, position::Integer)::Bool
    declared = argument_type(method, position)
    return !isnothing(declared) && declared !== Any && AbstractRNG <: declared
end

"""Type of RNG that call of `callee` without arguments returns, when `callee` is `Random.default_rng`; else `nothing`."""
default_rng_type(@nospecialize(callee::Any))::Union{Nothing,Type} =
    callee === Random.default_rng ? Random.TaskLocalRNG : nothing

"""Positions of arguments of `method` (1 is first after callee) whose declared type can hold `AbstractRNG`; `Any` counts for none."""
function rng_positions(method::Method)::Vector{Int}
    parameters, found = tuple_parameters(method.sig), Int[]
    for position in 1:(length(parameters) - 1)
        declared = Base.unwrapva(parameters[position + 1])
        # Bound of type variable can be type variable (`S <: T`): follow bounds to type.
        while declared isa TypeVar
            declared = declared.ub
        end
        takes_rng(declared) && push!(found, position)
    end
    return found
end

"""Whether lowered body of `method` reads its argument at `position` (1 is first after callee); `false` without body."""
function reads_argument(method::Method, position::Integer)::Bool
    # Generated method without fallback keeps no lowered body.
    (isdefined(method, :source) && !isnothing(method.source)) || return false
    # Slot 1 holds callee; argument at `position` sits in slot `position + 1`.
    return Base.uncompressed_ast(method).slotflags[position + 1] & Base.SLOT_USED != 0
end

"""
Whether keyword body of `method` declares keyword whose type can hold `AbstractRNG` (`rng_positions`), and reads it
(`reads_argument`): caller passes own RNG by name. With `every`, keyword type must take every RNG (`takes_every_rng`).
Keyword body methods come from `world`.
"""
function rng_keyword(method::Method, every::Bool, world::UInt)::Bool
    keywords = length(Base.kwarg_decl(method))
    keywords == 0 && return false
    body = Base.bodyfunction(method)
    isnothing(body) && return false
    for other in matching_methods(Base.signature_type(body, Tuple), world)
        # Keyword body takes keywords first, before callee and positional arguments.
        any(
            position ->
                position <= keywords &&
                (!every || takes_every_rng(other, position)) &&
                reads_argument(other, position),
            rng_positions(other),
        ) && return true
    end
    return false
end

"""Global binding `place` starts at; `nothing` for place at argument or elsewhere."""
root_global(place::Place.Type)::Union{Nothing,GlobalRef} = @match place begin
    Place.At(Root.Global(ref), _) => ref
    Place.Deep(Root.Global(ref)) => ref
    _ => nothing
end

"""
Line in dependency that draws default RNG (`span`), and whether call at cause offers RNG argument or keyword (`offered`).
Offer is unproven: engine does not summarize offered method, so it can still draw default RNG.
"""
struct DrawSite
    span::Span
    offered::Bool
end

"""
Access to caller-visible object (`effects` stage fact): place, whether it covers every place below it too, kind,
confidence, whether callable argument makes it, cause span in package code, and line in dependency that draws default
RNG (`site`, `nothing` otherwise). Default RNG access names signatures of package methods every draw of unit goes
through (`through`, `engine.md`, Effect kinds); empty when some draw goes through none. `possible` access: value can hold
more than one object, or foreign call. Callable argument access: unit runs callable that caller passes (`map(f, xs)`).
"""
@concrete struct Access
    place::Place.Type
    below::Bool
    kind::EffectKind.T
    confidence::Confidence.T
    callback::Bool
    cause::Span
    site::Union{Nothing,DrawSite}
    through <: AbstractVector{<:Type}
end

"""`Access` with concrete type parameters, for container elements."""
const PlainAccess = Access{Vector{Type}}

"""
Resource hold that throw skips release of (`effects` stage fact, F98): span of acquire, span of statement that may
throw while method holds resource, confidence (definite count, or `possible` from unknown count), and kind of resource:
lock or semaphore slot (`synchronization`), or file (`io`).
"""
struct UnguardedHold
    acquire::Span
    throws::Span
    confidence::Confidence.T
    kind::EffectKind.T
end

"""
Write to collection inside loop that iterates it (`effects` stage fact, F48): span of loop start, span of write, name of
writing function, and confidence: size change of same object gives `definite`.
"""
@concrete struct LoopWrite
    loop::Span
    write::Span
    callee <: AbstractString
    confidence::Confidence.T
end

"""`LoopWrite` with concrete type parameters, for container elements."""
const PlainLoopWrite = LoopWrite{String}

"""
`!` call that writes operand while it reads same memory through other operand (`effects` stage fact, F50): call span,
name of writing function, and confidence: same object to function in `ALIAS_BREAKS` gives `definite`.
"""
@concrete struct SelfAlias
    call::Span
    callee <: AbstractString
    confidence::Confidence.T
end

"""`SelfAlias` with concrete type parameters, for container elements."""
const PlainSelfAlias = SelfAlias{String}

"""
Iterator that package method starts twice, or lets escape after start (`effects` stage fact, F51): span of earlier and
later event, whether each escapes (`false`: starts iteration), whether later event is earlier event on next loop pass,
source name of iterator (`none`: no name), and confidence: definite starts of one object give `definite`.
"""
@concrete struct StatefulReuse
    earlier::Span
    later::Span
    earlier_escapes::Bool
    later_escapes::Bool
    repeats::Bool
    iterator <: Option{<:AbstractString}
    confidence::Confidence.T
end

"""`StatefulReuse` with concrete type parameters, for container elements."""
const PlainStatefulReuse = StatefulReuse{Option{String}}

"""
Index into array argument with offset axes that has no proof it comes from those axes (`effects` stage fact, F36):
span of indexing call, span where index comes from (`nothing`: literal, argument or compiler value), source name of
array (`none`: no name), and confidence: absolute index or index of other array gives `definite`.
"""
@concrete struct UnprovenIndex
    site::Span
    source::Union{Nothing,Span}
    array <: Option{<:AbstractString}
    confidence::Confidence.T
end

"""`UnprovenIndex` with concrete type parameters, for container elements."""
const PlainUnprovenIndex = UnprovenIndex{Option{String}}

"""
Index argument contract (`effects` stage fact, F36): parameter `index` (its elements when `element`) indexes array
parameter `array` at index position `position` of `count`, in indexing call `site`. Callers must pass index of that array.
"""
@concrete struct IndexContract
    index <: Integer
    element::Bool
    array <: Integer
    position <: Integer
    count <: Integer
    site::Span
end

"""`IndexContract` with concrete type parameters, for container elements."""
const PlainIndexContract = IndexContract{Int,Int,Int,Int}

"""
Where index operand of package call comes from: index of array operand, parameter of caller, absolute number, or index
of other array.
"""
@enumx IndexSource array parameter absolute other

"""
Index claim of call operand `operand` (its elements when `element`): index of operand `target` in `dimension` (0:
linear), parameter `target` of caller (0: arithmetic of several), absolute number or index of other array (`target` 0).
"""
@concrete struct OperandIndex
    operand <: Integer
    element::Bool
    source::IndexSource.T
    target <: Integer
    dimension <: Integer
end

"""`OperandIndex` with concrete type parameters, for container elements."""
const PlainOperandIndex = OperandIndex{Int,Int,Int}

"""Array operand of package call whose axes can start anywhere: position, dimension count (`none`: open), and caller parameter it is (0: other value)."""
@concrete struct ArrayOperand
    operand <: Integer
    dimensions <: Option{<:Integer}
    parameter <: Integer
end

"""`ArrayOperand` with concrete type parameters, for container elements."""
const PlainArrayOperand = ArrayOperand{Int,Option{Int},Int}

"""
Package call with array operand whose axes can start anywhere (`effects` stage fact, F36): call span, signatures of
package methods it can run, such array operands, and index claims of operands.
"""
@concrete struct IndexCall
    site::Span
    callees <: AbstractVector{<:Type}
    arrays <: AbstractVector{<:ArrayOperand}
    claims <: AbstractVector{<:OperandIndex}
end

"""`IndexCall` with concrete type parameters, for container elements."""
const PlainIndexCall = IndexCall{
    Vector{Type},Vector{PlainArrayOperand},Vector{PlainOperandIndex}
}

"""Index facts of unit or method (F36): indices without proof, index argument contracts, and package calls that pass indices."""
@concrete struct IndexFacts
    unproven <: AbstractVector{<:UnprovenIndex}
    contracts <: AbstractVector{<:IndexContract}
    calls <: AbstractVector{<:IndexCall}
end

"""`IndexFacts` with concrete type parameters, for container elements."""
const PlainIndexFacts = IndexFacts{
    Vector{PlainUnprovenIndex},Vector{PlainIndexContract},Vector{PlainIndexCall}
}

"""Index facts without entries."""
IndexFacts()::IndexFacts =
    IndexFacts(PlainUnprovenIndex[], PlainIndexContract[], PlainIndexCall[])

"""
Callee of call statement: `Methods` that dispatch reaches (none when no method matches: call throws), `Builtin` or
intrinsic function, `Foreign` C function, or `Open` dispatch (Base contract, open or unresolved call).
"""
@data Callee begin
    Methods(Vector{Method})
    Builtin(Core.Builtin)
    Foreign()
    Open()
end
@derive Callee[Hash, Eq, Show]

"""
Source order key of `method`: module, file, line, name, argument count. Default arguments and keywords give methods on one
line; name and argument count tell them apart without printed signature.
"""
callee_key(method::Method)::Tuple{String,Symbol,Int32,Symbol,Int32} =
    (string(method.module), method.file, method.line, method.name, method.nargs)

"""
Callee `Methods` of `methods`, each once, in source order (`callee_key`, then signature). Dispatch and unit merge give
methods in varying order, so facts and their equality depend on none.
"""
methods_callee(methods::AbstractVector{Method})::Callee.Type =
    Callee.Methods(ordered_methods(methods))

"""`methods` each once, in source order (`callee_key`, then signature), as `methods_callee` keeps them."""
ordered_methods(methods::AbstractVector{Method})::Vector{Method} =
    tie_order(unique(methods), callee_key, signature_text)

"""Name of function `callee` calls: method name shared by every method, or builtin name; else `nothing`."""
callee_name(callee::Callee.Type)::Union{Nothing,String} = @match callee begin
    Callee.Methods(methods) => (
        names=unique(method.name for method in methods);
        length(names) == 1 ? string(only(names)) : nothing
    )
    Callee.Builtin(builtin) => string(nameof(builtin))::String
    _ => nothing
end

"""
Methods of `callee` that dispatch reaches.
Builtin, foreign and open callees give empty tuple.
Match `Callee` directly when absence of methods needs explanation.
"""
known_methods(callee::Callee.Type)::Union{Tuple{},Vector{Method}} = @match callee begin
    Callee.Methods(methods) => methods
    _ => ()
end

"""
Call statement of package method (`effects` stage fact, F54, F56, F86): span, callee, kinds of writes call makes at any
certainty, and kinds of its definite writes (`definite`). `closure_kinds` and `closure_definite` hold same for writes of
package closures call invokes, writes to fresh captured objects included. Compiler effects give `effect_free` (proof of
no write caller sees; claim of callee voids it), `throws` (may throw) and `terminates`. `used`: code reads result.
`stand_in`: operand type holds stand-in, so compiler effects describe stand-in only. `open_dispatch`: operand types are
not concrete, so compiler effects join methods loaded now. Units of method merge: any unit that may throw, writes, uses
result or lacks proof decides.
"""
@concrete struct CallFact
    span::Span
    callee::Callee.Type
    kinds <: AbstractVector{EffectKind.T}
    definite <: AbstractVector{EffectKind.T}
    closure_kinds <: AbstractVector{EffectKind.T}
    closure_definite <: AbstractVector{EffectKind.T}
    effect_free::Bool
    throws::Bool
    terminates::Bool
    used::Bool
    stand_in::Bool
    open_dispatch::Bool
end

"""`CallFact` with concrete type parameters, for container elements."""
const PlainCallFact = CallFact{
    Vector{EffectKind.T},Vector{EffectKind.T},Vector{EffectKind.T},Vector{EffectKind.T}
}

"""
Whether `call` has no effect: code drops its result, and compiler proves it writes nothing, cannot throw and terminates.
Name trust must see no write either. `Core.donotdelete` is exempt.
"""
no_effect(call::CallFact)::Bool =
    !call.used &&
    call.effect_free &&
    isempty(call.kinds) &&
    !call.throws &&
    call.terminates &&
    call.callee != Callee.Builtin(Core.donotdelete)

"""
Effects of package method over its units (`effects.md`, Name trust): writes, reads, places its result can lie beneath
(`aliases`), holds throws skip (`unguarded`), call statements in source order, writes to collection its loop iterates
(`loop_writes`), calls that read memory they write (`self_aliases`), iterators it starts twice or lets escape
after start (`stateful_reuses`), index facts (`indices`), `complete` (no unit incomplete or cut), `effect_free` (compiler proves every unit writes nothing caller
sees), `new_result` (some unit returns value other than `nothing`, argument, or value that holds argument or lies below it), `name_writes` (name
trust lets calls of its function write: `!` name, or Base IO, synchronization, RNG or `iterate` function), and effects its
`@assume_effects` claims.
"""
@concrete struct MethodEffects
    site <: MethodSite
    writes <: AbstractVector{<:Access}
    reads <: AbstractVector{<:Access}
    aliases <: AbstractVector{Place.Type}
    unguarded <: AbstractVector{UnguardedHold}
    calls <: AbstractVector{<:CallFact}
    loop_writes <: AbstractVector{<:LoopWrite}
    self_aliases <: AbstractVector{<:SelfAlias}
    stateful_reuses <: AbstractVector{<:StatefulReuse}
    indices <: IndexFacts
    complete::Bool
    effect_free::Bool
    new_result::Bool
    name_writes::Bool
    claims <: AbstractVector{Symbol}
end

"""`MethodEffects` with concrete type parameters, for container elements."""
const PlainMethodEffects = MethodEffects{
    PlainMethodSite,
    Vector{PlainAccess},
    Vector{PlainAccess},
    Vector{Place.Type},
    Vector{UnguardedHold},
    Vector{PlainCallFact},
    Vector{PlainLoopWrite},
    Vector{PlainSelfAlias},
    Vector{PlainStatefulReuse},
    PlainIndexFacts,
    Vector{Symbol},
}

"""
`effects` stage facts: facts per package method with units. `keyword_bodies`: facts of keyword bodies (`#f#1`) of
package methods with keywords. Method with keywords calls its body, so rules follow calls into it; no rule reports it.
"""
@concrete struct EffectsFacts
    methods <: AbstractVector{<:MethodEffects}
    keyword_bodies <: AbstractVector{<:MethodEffects}
end

"""Effects facts of run without `effects` stage: no method effects."""
EffectsFacts()::EffectsFacts = EffectsFacts(PlainMethodEffects[], PlainMethodEffects[])
