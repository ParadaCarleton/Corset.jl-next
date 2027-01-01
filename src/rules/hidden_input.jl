"""
`hidden-input` (F55): method reads default RNG, or package state that other package method writes.

## Description
Reports package method that reads input no argument passes:
- default RNG: `rand()`, `randn()` or `shuffle!(v)` without RNG argument;
- object in package global that other package method writes: `const SCALE = Ref(1.0)` that `set_scale!` sets.
Default RNG read passes when caller controls RNG: package method of same function takes RNG argument beside same
arguments (`f(rng, x)` beside convenience method `f(x) = f(default_rng(), x)`), or method takes RNG keyword
(`f(x; rng::AbstractRNG = default_rng())`). Method that takes RNG and draws without it gets finding.
Method that only returns call of own function passes too, when each method that call reaches takes any RNG at value
body computes: `f(x) = f(default_rng(), x)`, or `f(x)` that `f(x, n = 10, rng = nothing)` defines. Caller makes same
call with own values there, though each RNG method covers part of calls.
Draw inside dependency code labels dependency line. Fix reports it upstream, or passes RNG where dependency offers RNG method.
Default RNG read passes when each draw goes through package methods that draw too, in closures and comprehensions as
well: callee gets finding. Draw in dependency code passes on to package method that calls it.
Global read through call to package method that reads same global passes.
Method with keywords passes when package callee of its keyword body (`#f#1`) gets finding.
Method that writes global it reads passes: `bang-convention` covers it.

## Rationale
Result depends on state caller cannot see or set. Test cannot fix seed per call.
Concurrent callers race on package global that other method writes.

## Example
```julia
jitter(x::Float64) = x + randn()
```

## Alternative
```julia
jitter(rng::AbstractRNG, x::Float64) = x + randn(rng)
jitter(x::Float64) = jitter(Random.default_rng(), x)
```

## Limitations
RNG keyword that keyword body reads passes, even when body draws default RNG too: rule does not tell draws apart.
Untyped RNG argument or keyword counts for none: declare `rng::AbstractRNG`.
Wrapper that passes keywords, or whose body does more than compute arguments of call, passes only through RNG method
that covers every call. Default RNG after splat in wrapper gets finding: count of splat sets its position.
Sibling that only seeds its RNG argument counts as drawing from it: facts give one kind to every RNG access.
Global no package method writes passes: lookup table stays constant. Write in `__init__` sets state once, so it passes too.
Cache write passes: cache read is invisible to caller.
Task-local storage and `ScopedValue` reads pass: logging reads both for every message.
Finding takes weaker certainty of read and write: global that other method may write gives `possible` finding.
Write to other path below same global gives `possible` finding, unless constant values settle both paths.
Read through mutable holder or non-constant global that now holds written object gives `possible` finding: code can repoint it.
Read of one field of mutable object gives finding when other method writes other field: facts name objects, not fields.
"""
module HiddenInput

using ConcreteStructs: @concrete
using ...Facts

const NAME = Symbol("hidden-input")

"""Write of package method with method."""
const Write = Tuple{MethodEffects,Access}

"""Writes of package methods to package globals, by root global and by each object their path passes now."""
@concrete struct Writes
    by_root <: AbstractDict{GlobalRef,<:AbstractVector{<:Tuple{MethodEffects,Access}}}
    by_object <: AbstractDict{Any,<:AbstractVector{<:Tuple{MethodEffects,Access}}}
end

"""Write that changes object read loads, with certainty; `nothing` for default RNG read."""
const Match = Union{Nothing,Tuple{MethodEffects,Access,Confidence.T}}

"""Hidden input of read, read access, and write that changes it."""
const Hidden = NamedTuple{
    (:input, :access, :match),
    <:Tuple{
        Union{GlobalRef,Symbol},
        Access,
        Union{Nothing,Tuple{MethodEffects,Access,Confidence.T}},
    },
}

(::Type{Hidden})(arguments::Any...; keywords...)::Hidden = (@NamedTuple{
    input::Union{GlobalRef,Symbol},
    access::Access,
    match::Union{Nothing,Tuple{MethodEffects,Access,Confidence.T}},
})(
    arguments...; keywords...
)

"""Wide form of `Hidden` for argument annotations."""
const AbstractHidden = NamedTuple{
    (:input, :access, :match),<:Tuple{Union{GlobalRef,Symbol},Access,Match}
}

"""
Input `access` reads: `:default_rng`, package global (`GlobalRef`) in `modules`, or `nothing` for other read. Default
RNG at argument is caller choice, so it hides nothing.
"""
function input(
    access::Access, modules::AbstractVector{Module}
)::Union{Nothing,Symbol,GlobalRef}
    access.kind == EffectKind.default_rng &&
        place_root(access.place) == Root.Elsewhere() &&
        return :default_rng
    ref = root_global(access.place)
    return access.kind == EffectKind.memory && !isnothing(ref) && ref.mod in modules ? ref :
           nothing
end

"""Writes of package methods to package globals. Write in `__init__` sets state once and counts for none."""
function writers(effects::EffectsFacts, modules::AbstractVector{Module})::Writes
    found = Writes(Dict{GlobalRef,Vector{Write}}(), IdDict{Any,Vector{Write}}())
    for method in effects.methods, access in method.writes
        ref = root_global(access.place)
        ref isa GlobalRef || continue
        (
            access.kind == EffectKind.memory &&
            ref.mod in modules &&
            method.site.method.name !== :__init__
        ) || continue
        push!(get!(Vector{Write}, found.by_root, ref), (method, access))
        passed = current_objects(access.place, true)
        isnothing(passed) && continue
        for object in passed.path
            shares(object) &&
                push!(get!(Vector{Write}, found.by_object, object), (method, access))
        end
    end
    return found
end

"""Whether write can share `object`: `===` compares value of `isbits` type by content, so it names no object."""
shares(@nospecialize(object::Any))::Bool = !isbits(object)

"""Whether `one` and `other` are one object that write can share (`shares`)."""
same_object(@nospecialize(one::Any), @nospecialize(other::Any))::Bool =
    shares(one) && one === other

"""Whether object paths meet: both end on one object, or path of access that covers objects below ends on other path."""
function meet(
    read::Access, loaded::AbstractVector, write::Access, written::AbstractVector
)::Bool
    same_object(last(loaded), last(written)) && return true
    read.below && any(object -> same_object(object, last(loaded)), written) && return true
    return write.below && any(object -> same_object(object, last(written)), loaded)
end

"""
Certainty that `write` changes object `read` loads when values cannot settle both paths; `nothing` when it cannot. On
same root, paths compare; else `possible` when current objects `meets`.
"""
function path_overlap(read::Access, write::Access, meets::Bool)::Union{Nothing,Confidence.T}
    place_root(read.place) == place_root(write.place) ||
        return meets ? Confidence.possible : nothing
    # Place that covers everything below its root can hold object of any path.
    return @match read.place begin
        Place.Deep(_) => Confidence.possible
        Place.At(_, steps) => @match write.place begin
            Place.Deep(_) => Confidence.possible
            Place.At(_, others) => step_overlap(read, write, steps, others, meets)
        end
    end
end

"""Certainty that path `others` of `write` changes object at path `steps` of `read` on same root (`path_overlap`)."""
function step_overlap(
    read::Access,
    write::Access,
    steps::AbstractVector{Step.Type},
    others::AbstractVector{Step.Type},
    meets::Bool,
)::Union{Nothing,Confidence.T}
    shared = 1:min(length(steps), length(others))
    all(index -> steps[index] == others[index], shared) || return Confidence.possible
    # Two element steps can name other elements.
    any(index -> steps[index] == Step.Element(), shared) && return Confidence.possible
    length(steps) == length(others) && return Confidence.definite
    covered = length(steps) > length(others) ? write.below : read.below
    covered && return Confidence.definite
    return meets ? Confidence.possible : nothing
end

"""
Certainty that `write` changes object `read` loads; `nothing` when it cannot. Access covers object at its place, and
objects below it when `below`. Constant values settle both paths (`current_objects`): `definite` when covered objects meet.
Else on same root: `definite` when path of one starts other and covers rest; `possible` when paths part, since parted
paths can reach one object. Else `possible` when current objects meet through mutable holder.
"""
function overlap(read::Access, write::Access)::Union{Nothing,Confidence.T}
    loaded, written = current_objects(read.place, false), current_objects(write.place, true)
    (isnothing(loaded) || isnothing(written)) && return path_overlap(read, write, false)
    meets = meet(read, loaded.path, write, written.path)
    loaded.settled && written.settled && return meets ? Confidence.definite : nothing
    return path_overlap(read, write, meets)
end

"""Writes in `written` that can change object `access` loads: same root, or path through object read path passes."""
function candidates(written::Writes, access::Access)::Vector{Write}
    found = copy(get(written.by_root, root_global(access.place), Write[]))
    loaded = current_objects(access.place, false)
    isnothing(loaded) && return found
    for object in loaded.path
        shares(object) && append!(found, get(written.by_object, object, Write[]))
    end
    return found
end

"""
Write in `written` that changes object `access` loads (`overlap`), with weaker certainty of write and overlap; most
certain first. `nothing` when none does.
"""
function writer(written::Writes, access::Access)::Match
    found = nothing
    for (method, write) in candidates(written, access)
        meets = overlap(access, write)
        isnothing(meets) && continue
        certainty = max(write.confidence, meets)
        (isnothing(found) || certainty < last(found)) &&
            (found = (method, write, certainty))
    end
    return found
end

"""
Whether method with `reads` draws from its RNG argument at `position` and never surely from default RNG it chose
itself. Default RNG at argument is RNG caller passed there. Method whose callee `possible` draws default RNG (one method
of open dispatch) still takes caller RNG. Draw reads RNG; write alone (task build advances caller RNG) draws nothing.
"""
function draws_from(reads::AbstractVector{<:Access}, position::Integer)::Bool
    any(
        access ->
            access.kind == EffectKind.default_rng &&
            place_root(access.place) == Root.Elsewhere() &&
            access.confidence == Confidence.definite,
        reads,
    ) && return false
    return any(
        access ->
            access.kind in (EffectKind.rng_argument, EffectKind.default_rng) &&
            place_root(access.place) == Root.Parameter(position + 1),
        reads,
    )
end

"""
Whether statement `id` of straight-line lowered `source` reads each earlier statement, directly or through others: body
only computes arguments of that statement.
"""
function reads_all_before(source::Core.CodeInfo, id::Integer)::Bool
    code = source.code
    used = falses(id)
    used[id] = true
    for index in id:-1:1
        used[index] || continue
        statement = code[index]
        statement isa Expr || continue
        for argument in statement.args
            argument isa Core.SSAValue && (used[argument.id] = true)
        end
    end
    return all(used)
end

"""Argument of wrapped call: argument `slot` of method, splatted when `splat`."""
@concrete struct Forwarded
    slot <: Integer
    splat::Bool
end

"""Value body computes for wrapped call, of `type`; `rng` when value is default RNG."""
struct Computed
    type::Any
    rng::Bool
end

"""Argument of wrapped call: argument of method or value body computes."""
const Passed = Union{Forwarded,Computed}

"""Call of own function with `arguments`."""
@concrete struct Wrapped
    arguments <: AbstractVector{<:Union{Forwarded,Computed}}
end

"""Argument that lowered `meaning` passes: constant gives `Computed` of its type; tuple or call result gives `Any`."""
function passed(@nospecialize(meaning::Any))::Passed
    meaning isa Passed && return meaning
    meaning isa Some && return Computed(Core.Typeof(something(meaning)), false)
    return Computed(Any, false)
end

"""
Meaning of lowered `value` in method of function type `own`, with meanings of earlier statements `meanings`: constant
(`Some`), `Forwarded` argument, `Computed` value, tuple of arguments, or `Wrapped` call of own function.
"""
function lowered_meaning(
    @nospecialize(value::Any), meanings::AbstractVector{Any}, own::Type
)::Any
    value isa Core.SSAValue && return meanings[value.id]
    value isa Core.SlotNumber && return Forwarded(value.id, false)
    value isa QuoteNode && return Some{Any}(value.value)
    value isa GlobalRef && return isconst(value.mod, value.name) ?
           Some{Any}(getglobal(value.mod, value.name)) : Computed(Any, false)
    value isa Expr || return Some{Any}(value)
    value.head === :call || return Computed(Any, false)
    callee, arguments... = value.args
    target = lowered_meaning(callee, meanings, own)
    parts = Any[lowered_meaning(argument, meanings, own) for argument in arguments]
    # Slot 1 holds own function: methods that default positional arguments make call it.
    target == Forwarded(1, false) && return Wrapped(Passed[passed(part) for part in parts])
    target isa Some || return Computed(Any, false)
    return call_meaning(something(target), parts, own)
end

"""
Meaning of call of constant `callee` on argument meanings `parts` in method of function type `own`: module property,
default RNG, tuple of arguments, or `Wrapped` call of own function, with splatted tuples spread; else `Computed`.
"""
function call_meaning(
    @nospecialize(callee::Any), parts::AbstractVector{Any}, own::Type
)::Any
    if callee === Base.getproperty
        (length(parts) == 2 && all(part -> part isa Some, parts)) ||
            return Computed(Any, false)
        holder, name = map(something, parts)
        return holder isa Module && name isa Symbol && isconst(holder, name) ?
               Some{Any}(getglobal(holder, name)) : Computed(Any, false)
    end
    rng = default_rng_type(callee)
    isnothing(rng) || return isempty(parts) ? Computed(rng, true) : Computed(Any, false)
    callee === Core.tuple && return Passed[passed(part) for part in parts]
    callee isa own && return Wrapped(Passed[passed(part) for part in parts])
    callee === Core._apply_iterate || return Computed(Any, false)
    length(parts) >= 2 || return Computed(Any, false)
    iterator, target, splatted... = parts
    iterator isa Some || return Computed(Any, false)
    target isa Some || return Computed(Any, false)
    (something(iterator) === Base.iterate && something(target) isa own) ||
        return Computed(Any, false)
    arguments = Passed[]
    for part in splatted
        if part isa Vector{Passed}
            append!(arguments, part)
        elseif part isa Forwarded
            push!(arguments, Forwarded(part.slot, true))
        elseif part isa Some && something(part) isa Tuple
            append!(
                arguments,
                Passed[
                    Computed(Core.Typeof(element), false) for element in something(part)
                ],
            )
        else
            push!(arguments, Computed(Vararg{Any}, false))
        end
    end
    return Wrapped(arguments)
end

"""
Call of own function that body of `method` returns, as in `f(x) = f(default_rng(), x)` or `f(x) = f(x, nothing)` of
default positional argument: each earlier statement computes argument of that call (`reads_all_before`). `nothing` for
other body.
"""
function wrapped_call(method::Method)::Union{Nothing,Wrapped}
    (Base.hasgenerator(method) || isnothing(method.source)) && return nothing
    source = Base.uncompressed_ast(method)
    code = source.code
    returned = last(code)
    returned isa Core.ReturnNode || return nothing
    isdefined(returned, :val) || return nothing
    position = returned.val
    position isa Core.SSAValue || return nothing
    position.id == length(code) - 1 || return nothing
    reads_all_before(source, position.id) || return nothing
    own = Base.rewrap_unionall(first(tuple_parameters(method.sig)), method.sig)
    meanings = Vector{Any}(nothing, position.id)
    for index in 1:position.id
        meanings[index] = lowered_meaning(code[index], meanings, own)
    end
    call = last(meanings)
    call isa Wrapped || return nothing
    # Lowered body reads local slot only after statement that assigns it, which call does not read.
    return all(
        argument -> argument isa Computed || argument.slot <= method.nargs, call.arguments
    ) ? call : nothing
end

"""Whether `argument` of wrapped call passes values of open count: splatted argument of method, or splatted value."""
splatted(argument::Passed)::Bool =
    argument isa Forwarded ? argument.splat : argument.type isa Core.TypeofVararg

"""
Types that splat of value of declared `type` passes: element types of tuple, else any count of any type. Rule runs no
`eltype` method of package, which can throw: wider type reaches more methods, so it only keeps findings.
"""
function splat_types(@nospecialize(type::Any))::Vector{Any}
    unwrapped = Base.unwrap_unionall(type)
    return unwrapped isa DataType && unwrapped <: Tuple ?
           collect(Any, unwrapped.parameters) : Any[Vararg{Any}]
end

"""
Argument types of wrapped `call` in `method`, own function first: computed type, declared type of argument, and types
that splat of argument passes (`splat_types`). Open count before other argument widens to one `Vararg` of later types.
"""
function forwarded_types(method::Method, call::Wrapped)::Type
    parameters = tuple_parameters(method.sig)
    types, tuples = Any[first(parameters)], Any[]
    for argument in call.arguments
        if argument isa Computed
            push!(types, argument.type)
            continue
        end
        declared = parameters[argument.slot]
        # Signature declares vararg as `Vararg`: splat passes it as is, plain use passes one tuple.
        if declared isa Core.TypeofVararg
            push!(types, argument.splat ? declared : Tuple{declared})
        elseif argument.splat
            append!(types, splat_types(declared))
            push!(tuples, declared)
        else
            push!(types, declared)
        end
    end
    # Tuple type takes `Vararg` only last.
    open = findfirst(type -> type isa Core.TypeofVararg, types)
    if !isnothing(open) && open < length(types)
        types = Any[
            first(types, open - 1);
            Vararg{
                Union{(Base.unwrapva(type) for type in Iterators.drop(types, open - 1))...}
            }
        ]
    end
    return Base.rewrap_unionall(
        foldl(
            (wrapped, tuple) -> Base.rewrap_unionall(wrapped, tuple),
            tuples;
            init=Tuple{types...},
        ),
        method.sig,
    )
end

"""
Whether `method` wraps own function (`wrapped_call`) so caller can make same call with own values where body computes
them: each method that call can reach in `world` takes any RNG at one computed value before first splat, and at each
default RNG.
"""
function wraps_rng(method::Method, world::UInt)::Bool
    call = wrapped_call(method)
    isnothing(call) && return false
    # Splat moves later arguments by its length: only values before first splat have fixed positions.
    fixed = something(findfirst(splatted, call.arguments), length(call.arguments) + 1) - 1
    positions = findall(argument -> argument isa Computed, first(call.arguments, fixed))
    reached = matching_methods(forwarded_types(method, call), world)
    isempty(reached) && return false
    takers = filter(
        position -> all(other -> takes_every_rng(other, position), reached), positions
    )
    rngs = findall(argument -> argument isa Computed && argument.rng, call.arguments)
    return !isempty(takers) && issubset(rngs, takers)
end

"""
Argument types of `method` from its signature `parameters` (callee first), without argument `position` (1 is first
after callee); `0` drops none.
"""
kept_arguments(method::Method, parameters::Core.SimpleVector, position::Integer)::Type =
    Base.rewrap_unionall(
        Tuple{
            (
                parameters[index] for index in 2:length(parameters) if index != position + 1
            )...,
        },
        method.sig,
    )

"""
Whether caller of `method` can pass RNG instead: `method` takes no RNG argument, and takes RNG keyword (`rng_keyword`),
wraps own function that takes any RNG where caller can pass one (`wraps_rng`), or package method of same function in
`methods` draws from its RNG argument (`draws_from`) and, without it, accepts every call of `method`. `nothing` in place
of RNG argument counts as no argument. Keyword bodies and wrapped methods come from package `world`.
"""
function chooses_rng(
    method::Method, methods::AbstractVector{<:MethodEffects}, world::UInt
)::Bool
    isempty(rng_positions(method)) || return false
    (rng_keyword(method, false, world) || wraps_rng(method, world)) && return true
    parameters = tuple_parameters(method.sig)
    for other in methods
        sibling = other.site.method
        others = tuple_parameters(sibling.sig)
        others[1] == parameters[1] || continue
        for position in rng_positions(sibling)
            own =
                length(others) == length(parameters) &&
                parameters[position + 1] === Nothing ? position : 0
            kept_arguments(method, parameters, own) <:
            kept_arguments(sibling, others, position) &&
                draws_from(other.reads, position) &&
                return true
        end
    end
    return false
end

"""Package methods call at `cause` of `method` reaches; none when call reaches other callee too."""
function package_callees(
    method::MethodEffects, cause::Span, modules::AbstractVector{Module}
)::Vector{Method}
    found = Method[]
    for call in method.calls
        call.span == cause || continue
        # Builtin, foreign or open callee can run code of any package.
        @match call.callee begin
            Callee.Methods(callees) => append!(found, callees)
            _ => return Method[]
        end
    end
    for callee in found
        callee.module in modules || return Method[]
    end
    return found
end

"""
Reads of `method` that take hidden input, certain read first: default RNG caller cannot replace (`chooses_rng`), or
global memory other method writes (`writer`) and method itself does not. RNG choice reads package `world`.
"""
function hidden_reads(
    method::MethodEffects,
    written::Writes,
    effects::EffectsFacts,
    modules::AbstractVector{Module},
    world::UInt,
)::Vector{Hidden}
    found, chooses = Hidden[], nothing
    for access in sort(method.reads; by=access -> access.confidence)
        read = input(access, modules)
        if read isa Symbol
            isnothing(chooses) &&
                (chooses = chooses_rng(method.site.method, effects.methods, world))
            chooses || push!(found, Hidden((read, access, nothing)))
        elseif read isa GlobalRef &&
            all(write -> isnothing(overlap(access, write)), method.writes)
            match = writer(written, access)
            isnothing(match) || push!(found, Hidden((read, access, match)))
        end
    end
    return found
end

"""
Whether package callees of hidden read `entry` of `method` take same input (`hides`), so they report read. Default RNG:
every package method its draws go through (`Access.through`), closures and library calls between included. Global:
callee at cause of read. Draw in other package goes through no package method: its caller cannot know that code.
"""
function reported_below(
    method::MethodEffects,
    entry::AbstractHidden,
    hides::AbstractDict{Method,<:AbstractSet{<:Union{GlobalRef,Symbol}}},
    signatures::AbstractDict{<:AbstractString,Method},
    modules::AbstractVector{Module},
)::Bool
    read, access = entry.input, entry.access
    reports(callee::Method)::Bool = haskey(hides, callee) && read in hides[callee]
    read isa Symbol || return any(reports, package_callees(method, access.cause, modules))
    return !isempty(access.through) && all(
        signature ->
            haskey(signatures, string(signature)) && reports(signatures[string(signature)]),
        access.through,
    )
end

"""Findings for each package method that reads default RNG or package state, one per input; certain read first."""
function findings(facts::FactSet)::Vector{PlainFinding}
    effects, package = facts.effects, facts.package
    modules, found = package.modules, PlainFinding[]
    written = writers(effects, modules)
    reads = [
        hidden_reads(method, written, effects, modules, package.world) for
        method in effects.methods
    ]
    # Callee that reads same hidden input reports it. Stored records rebuild signatures, so text finds their method.
    hides = IdDict{Method,Set{Union{Symbol,GlobalRef}}}()
    signatures = Dict(
        string(known.site.method.sig) => known.site.method for
        known in [effects.methods; effects.keyword_bodies]
    )
    for (method, entries) in zip(effects.methods, reads), entry in entries
        push!(get!(Set{Union{Symbol,GlobalRef}}, hides, method.site.method), entry.input)
    end
    # Keyword body reports nothing itself: it takes input on behalf of its method only when its callee reports read.
    for body in effects.keyword_bodies
        entries = hidden_reads(body, written, effects, modules, package.world)
        hides[body.site.method] = Set{Union{Symbol,GlobalRef}}(
            entry.input for
            entry in entries if reported_below(body, entry, hides, signatures, modules)
        )
    end
    for (method, entries) in zip(effects.methods, reads)
        kept = Dict{Union{Symbol,GlobalRef},Hidden}()
        for entry in entries
            haskey(kept, entry.input) ||
                reported_below(method, entry, hides, signatures, modules) ||
                (kept[entry.input] = entry)
        end
        entries = collect(values(kept))
        sort!(entries; by=entry -> (entry.access.cause.first_byte, string(entry.input)))
        for entry in entries
            push!(found, input_finding(method, entry))
        end
    end
    return found
end

"""Finding for hidden read `entry` of `method`; global read names method that writes it and takes weaker certainty."""
function input_finding(method::MethodEffects, entry::AbstractHidden)::Finding
    read, access, match = entry.input, entry.access, entry.match
    if read === :default_rng
        takes = !isempty(rng_positions(method.site.method))
        own = Label(
            method.site.span,
            takes ? "takes RNG argument but draws without it" : "takes no RNG argument",
        )
        fix =
            takes ? "pass RNG argument to each draw" :
            "take `rng::AbstractRNG` argument and pass it to each draw"
        site = access.site
        # Dependency line draws itself: package passes RNG only where dependency offers it, and offer is unproven.
        if !isnothing(site)
            fix =
                site.offered ?
                "$fix; report upstream if dependency still draws default RNG" :
                "dependency draws without RNG; report upstream or allow with reason"
        end
        return Finding(
            NAME,
            :rng,
            access.confidence,
            "method draws from default RNG",
            Label(access.cause, "reads default RNG"),
            isnothing(site) ? [own] :
            [own, Label(site.span, "dependency draws without RNG")],
            "caller cannot seed draws or pass own RNG",
            manual_fix(fix),
        )
    end
    writing, write, certainty = something(match)
    text = place_text(method.site.method, access.place)
    return Finding(
        NAME,
        :global,
        max(access.confidence, certainty),
        "method reads `$text`, which other method writes",
        Label(access.cause, "reads `$text`"),
        [
            Label(
                writing.site.span,
                "writes `$(place_text(writing.site.method, write.place))`",
            ),
        ],
        "result depends on state caller cannot see; caller that changes it affects every other caller",
        manual_fix("pass state as argument"),
    )
end

const ENTRY = RuleEntry(NAME, Group.correctness, [55], Stage.effects, findings)

end
