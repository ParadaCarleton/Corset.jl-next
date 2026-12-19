"""
Corset type inference: native inference rules over own code cache, with cache reads that keep result order-free.
Native limit and cycle checks read inference stack; cached callee skips them. So each entry carries `Callees`: stack
conditions under which those checks of its inference would read frame below it. Cache stores entry only when no frame
below it meets them, and serves entry only when no frame of current stack meets them. Then cache hit gives same answer as
new inference, and result of call depends on call and stack alone, never on calls inferred before (`docs/design/types.md`,
Inference). Finished entry that meets cached frame below joins cycle of that frame (`join!`), so cycle infers it once.
Entry that met other frame stays with interpreter, keyed by frames it met, and serves later call on same frames.
"""
module Interpreters

const CC = Core.Compiler

"""
Code instances of one method instance, newest first, by method instance; spin lock guards table (`Base.Lockable`).
Lock never yields: Julia inference engine keys reservations by thread, so task that moves thread mid-inference deadlocks.
"""
const Shard = Base.Lockable{IdDict{Core.MethodInstance, Vector{Core.CodeInstance}}, Threads.PaddedSpinLock}

"""
Corset code cache, split in shards by method instance. Cache also owns its entries (`CC.cache_owner`), so native
cache never serves them, and native method instance chain never holds them.
"""
mutable struct CodeCache
    const shards::Vector{Shard}
end

"""Shard count of `CodeCache`: power of two, so method instance id picks shard by mask."""
const SHARDS = 64

"""
Code cache of this process. Each process starts empty one, so package image holds no entry of precompile workload, and
no run reads entry that other load inferred.
"""
const CACHE = Base.OncePerProcess{CodeCache}(() -> CodeCache([Shard(IdDict{Core.MethodInstance, Vector{Core.CodeInstance}}(), Threads.PaddedSpinLock()) for _ in 1:SHARDS]))

"""Method numbers of this process for `Callees` sets; spin lock guards table, as in `Shard`."""
const Numbers = Base.Lockable{IdDict{Method, Int}, Threads.PaddedSpinLock}

"""Method numbers of this process, empty at start like `CACHE`."""
const NUMBERS = Base.OncePerProcess{Numbers}(() -> Numbers(IdDict{Method, Int}(), Threads.PaddedSpinLock()))

"""Shard of `cache` that holds code instances of `instance`."""
shard(cache::CodeCache, instance::Core.MethodInstance)::Shard = cache.shards[(objectid(instance) & (SHARDS - 1)) + 1]

"""Newest inferred code instance in `codes` valid in every world of `worlds`; `nothing` when none."""
function valid_code(codes::AbstractVector{Core.CodeInstance}, worlds::CC.WorldRange)::Union{Nothing, Core.CodeInstance}
    index = findfirst(code -> (@atomic :monotonic code.min_world) <= first(worlds) && last(worlds) <= (@atomic :monotonic code.max_world) && isdefined(code, :inferred), codes)
    return isnothing(index) ? nothing : codes[index]
end

function Base.get(view::CC.WorldView{CodeCache}, instance::Core.MethodInstance, default::Any)::Any
    part = shard(view.cache, instance)
    code = @lock part begin
        codes = get(part[], instance, nothing)
        isnothing(codes) ? nothing : valid_code(codes, view.worlds)
    end
    return isnothing(code) ? default : code
end
function Base.setindex!(view::CC.WorldView{CodeCache}, code::Core.CodeInstance, instance::Core.MethodInstance)::CC.WorldView{CodeCache}
    code.owner === view.cache || throw(ArgumentError("code instance of other owner than Corset code cache"))
    part = shard(view.cache, instance)
    @lock part pushfirst!(get!(Vector{Core.CodeInstance}, part[], instance), code)
    return view
end

"""
Stack conditions that inference of code instance or local result leaves to frames below it; native check reads frame
that meets one (`record_call!`). Methods by number (`number!`). `hard`: callee methods of hard-limit calls that frame
of callee method changes. `pairs`: caller and callee methods of soft-limit calls (`pair`), sorted. `instances`:
`objectid` of instances that inference called or inferred, own included, sorted: frame of one forms cycle. Id collision
only refuses entry. `limited`: methods of limited calls, which constant inference checks against constant frames.
"""
struct Callees
    hard::BitSet
    pairs::Vector{UInt64}
    instances::Vector{UInt64}
    limited::BitSet
end

"""Stack conditions that open frame collects, unsorted with repeats; `freeze` makes `Callees`."""
mutable struct Collected
    const hard::BitSet
    const pairs::Vector{UInt64}
    const instances::Vector{UInt64}
    const limited::BitSet
    "Lengths of `pairs` and `instances` after last sort."
    sorted::@NamedTuple{pairs::Int, instances::Int}
end
Collected()::Collected = Collected(BitSet(), UInt64[], UInt64[], BitSet(), (pairs = 0, instances = 0))

"""Sort repeats out of `ids` when it doubled since last sort at length `sorted`; gives length after last sort."""
function compact!(ids::Vector{UInt64}, sorted::Int)::Int
    length(ids) > max(1024, 2 * sorted) || return sorted
    unique!(sort!(ids))
    return length(ids)
end

"""Soft-limit pair of `caller` and `callee` method numbers."""
pair(caller::Integer, callee::Integer)::UInt64 = UInt64(caller) << 32 | UInt64(callee)

"""Add conditions of `callees` to `collected`, then sort repeats out of grown id lists (`compact!`)."""
function gather!(collected::Collected, callees::Union{Callees, Collected})::Collected
    union!(collected.hard, callees.hard)
    append!(collected.pairs, callees.pairs)
    append!(collected.instances, callees.instances)
    union!(collected.limited, callees.limited)
    collected.sorted = (pairs = compact!(collected.pairs, collected.sorted.pairs), instances = compact!(collected.instances, collected.sorted.instances))
    return collected
end

"""Conditions of `collected` as `Callees`; reuses its storage."""
freeze(collected::Collected)::Callees =
    Callees(collected.hard, unique!(sort!(collected.pairs)), unique!(sort!(collected.instances)), collected.limited)

"""Stack frame that conditions of entry meet, with cycle id: native checks read frame and its cycle."""
const Met = @NamedTuple{frame::CC.AbsIntState, cycle::Int}

"""Code instance that stays out of cache, and frames below it that its callees met (`context`)."""
struct Volatile
    context::Vector{Met}
    code::Core.CodeInstance
end

"""
Inference state of one `Interpreter`; one task uses interpreter at a time. `current`: frame whose stack cache reads check
(`nothing`: empty stack). `callees`: conditions each open frame collected so far, by frame result. `sealed`: root frames that
native rules would limit as callee (`seal_root!`). `members`: code instance of each frame of finishing cycle.
`volatile`: code instances whose callees met stack, by instance. `contexts`: frames that local results met.
"""
mutable struct Track
    current::Union{Nothing, CC.AbsIntState}
    const callees::IdDict{CC.InferenceResult, Collected}
    const sealed::Base.IdSet{CC.InferenceState}
    members::IdDict{Core.MethodInstance, Core.CodeInstance}
    const volatile::IdDict{Core.MethodInstance, Vector{Volatile}}
    const contexts::IdDict{CC.InferenceResult, Vector{Met}}
    const numbers::Numbers
    const known::IdDict{Method, Int}
end

"""Empty inference state over method `numbers`."""
Track(numbers::Numbers)::Track = Track(
    nothing, IdDict{CC.InferenceResult, Collected}(), Base.IdSet{CC.InferenceState}(), IdDict{Core.MethodInstance, Core.CodeInstance}(),
    IdDict{Core.MethodInstance, Vector{Volatile}}(), IdDict{CC.InferenceResult, Vector{Met}}(), numbers, IdDict{Method, Int}(),
)

"""
Code cache of `Interpreter`: reads serve entry only when no frame of stack of `track.current` meets its conditions
(`served!`), else volatile entry whose frames that stack holds (`recall!`).
"""
struct CheckedCache
    cache::CodeCache
    track::Track
end

"""
Corset inference at `world`: method lookups cached per interpreter (`methods`), local inference results (`results`).
Holds code `cache` and method numbers from construction: first `CACHE()` and `NUMBERS()` calls take lock that yields,
so inference callbacks never call them.
"""
struct Interpreter <: CC.AbstractInterpreter
    world::UInt
    cache::CodeCache
    methods::CC.CachedMethodTable{CC.InternalMethodTable}
    results::Vector{CC.InferenceResult}
    inference::CC.InferenceParams
    optimization::CC.OptimizationParams
    track::Track
end

"""
Corset inference at `world` with native parameters, except inliner: it reads `invoke` target of compiled signature,
which no inference of run reaches, so cache presence of target depends on calls inferred before.
"""
Interpreter(world::UInt)::Interpreter = Interpreter(
    world, CACHE(), CC.CachedMethodTable(CC.InternalMethodTable(world)), CC.InferenceResult[], CC.InferenceParams(),
    CC.OptimizationParams(; compilesig_invokes = false), Track(NUMBERS()),
)

CC.InferenceParams(interpreter::Interpreter)::CC.InferenceParams = interpreter.inference
CC.OptimizationParams(interpreter::Interpreter)::CC.OptimizationParams = interpreter.optimization
CC.get_inference_world(interpreter::Interpreter)::UInt = interpreter.world
CC.get_inference_cache(interpreter::Interpreter)::Vector{CC.InferenceResult} = interpreter.results
CC.method_table(interpreter::Interpreter)::CC.CachedMethodTable{CC.InternalMethodTable} = interpreter.methods
CC.cache_owner(interpreter::Interpreter)::CodeCache = interpreter.cache
CC.code_cache(interpreter::Interpreter)::CC.WorldView{CheckedCache} = CC.WorldView(CheckedCache(interpreter.cache, interpreter.track), CC.WorldRange(interpreter.world))

function Base.get(view::CC.WorldView{CheckedCache}, instance::Core.MethodInstance, default::Any)::Any
    track = view.cache.track
    code = get(CC.WorldView(view.cache.cache, view.worlds), instance, nothing)
    isnothing(code) || !served!(track, code) || return code
    recalled = recall!(track, instance)
    return isnothing(recalled) ? default : recalled
end
Base.haskey(view::CC.WorldView{CheckedCache}, instance::Core.MethodInstance)::Bool = !isnothing(get(view, instance, nothing))
function Base.getindex(view::CC.WorldView{CheckedCache}, instance::Core.MethodInstance)::Core.CodeInstance
    code = get(view, instance, nothing)
    isnothing(code) && throw(KeyError(instance))
    return code
end
function Base.setindex!(view::CC.WorldView{CheckedCache}, code::Core.CodeInstance, instance::Core.MethodInstance)::CC.WorldView{CheckedCache}
    CC.WorldView(view.cache.cache, view.worlds)[instance] = code
    return view
end

"""Compiler functions that Corset overrides, with argument types of native method that override calls (`native`)."""
const NATIVE = (
    CC.abstract_call_method => Tuple{CC.AbstractInterpreter, Method, Any, Core.SimpleVector, Bool, CC.StmtInfo, CC.AbsIntState},
    CC.return_cached_result => Tuple{CC.AbstractInterpreter, Method, Core.CodeInstance, CC.AbsIntState, Bool, Bool},
    CC.return_localcache_result => Tuple{CC.AbstractInterpreter, CC.InferenceResult, CC.AbsIntState},
    CC.typeinf_edge => Tuple{CC.AbstractInterpreter, Method, Any, Core.SimpleVector, CC.AbsIntState, Bool, Bool},
    CC.const_prop_methodinstance_heuristic => Tuple{CC.AbstractInterpreter, Core.MethodInstance, CC.ArgInfo, CC.AbsIntState},
    CC.semi_concrete_eval_call => Tuple{CC.AbstractInterpreter, Core.MethodInstance, CC.MethodCallResult, CC.ArgInfo, CC.AbsIntState},
    CC.const_prop_call => Tuple{CC.AbstractInterpreter, Core.MethodInstance, CC.MethodCallResult, CC.ArgInfo, CC.AbsIntState, Union{Nothing, CC.ConstCallResult}},
    CC.finish_nocycle => Tuple{CC.AbstractInterpreter, CC.InferenceState, UInt64},
    CC.finish_cycle => Tuple{CC.AbstractInterpreter, Vector{CC.AbsIntState}, Int, UInt64},
    CC.result_edges => Tuple{CC.AbstractInterpreter, CC.InferenceState},
    CC.abstract_eval_invoke_inst => Tuple{CC.AbstractInterpreter, CC.Instruction, CC.IRInterpretationState},
    CC.abstract_call_method_with_const_args => Tuple{CC.AbstractInterpreter, CC.MethodCallResult, Any, CC.ArgInfo, CC.StmtInfo, Core.MethodMatch, CC.AbsIntState, Union{Nothing, CC.InvokeCall}},
)

"""Native method of Compiler function, with its `invoke` compiled in: one method per row of `NATIVE`."""
function native_method end

# Type value argument (`Any`) stays unspecialized. Dynamic `invoke` caches each type value apart, so its lookup grows.
for (f, types) in NATIVE
    names = [Symbol(:argument, index) for index in eachindex(types.parameters)]
    declared = [type === Any ? :(@nospecialize($name)) : name for (name, type) in zip(names, types.parameters)]
    @eval native_method(::typeof($f), $(declared...)) = invoke($f, $types, $(names...))
end

"""
Native method of Compiler function `f` (`NATIVE`), called through barrier: override keeps no edge to native code, which
methods of other interpreters (`cache_owner`) invalidate.
"""
native(@nospecialize(f::Function), @nospecialize(arguments...))::Any = Base.inferencebarrier(native_method)(f, arguments...)

"""Number of `method` in this process; first request gives next free number."""
function number!(track::Track, method::Method)::Int
    found = get(track.known, method, 0)
    iszero(found) || return found
    found = @lock track.numbers get!(track.numbers[], method, length(track.numbers[]) + 1)
    track.known[method] = found
    return found
end

"""Number of `definition` (`number!`); 0 for module of top-level code, which no call names."""
method_number(track::Track, definition::Union{Method, Module})::Int = definition isa Method ? number!(track, definition) : 0

"""Stack conditions of code instance or local result; `nothing` when inference of it has not finished."""
callees_of(code::Union{Core.CodeInstance, CC.InferenceResult})::Union{Nothing, Callees} =
    CC.traverse_analysis_results(result -> result isa Callees ? result : nothing, code)

"""Whether soft-limit pair of `caller` frame and `callee` method number is among `pairs` (`pair`)."""
pairs_hold(track::Track, pairs::Vector{UInt64}, caller::CC.AbsIntState, callee::Integer)::Bool =
    insorted(pair(method_number(track, CC.frame_instance(caller).def), callee), pairs)

"""
Whether native check of call that `callees` record reads `frame` below entry: frame is instance of call, has method of
hard-limit call, is constant frame of limited call, or has callee method of soft-limit pair whose caller method its cycle
parent or cycle member has (`CC.edge_matches_sv`).
"""
function holds(track::Track, callees::Callees, frame::CC.AbsIntState)::Bool
    instance = CC.frame_instance(frame)
    insorted(objectid(instance), callees.instances) && return true
    method = method_number(track, instance.def)
    method in callees.hard && return true
    method in callees.limited && CC.is_constproped(frame) && return true
    isempty(callees.pairs) && return false
    parent = CC.cycle_parent(frame)
    !isnothing(parent) && pairs_hold(track, callees.pairs, parent, method) && return true
    return any(member -> pairs_hold(track, callees.pairs, member, method), CC.callers_in_cycle(frame))
end

"""
Whether soft-limit pairs of `callees` hold method of `parent` as caller: entry under `parent` makes it cycle parent of
own cycle frames, so soft check of call from frame of that method finds them.
"""
function adopts(track::Track, callees::Callees, parent::CC.AbsIntState)::Bool
    caller = UInt64(method_number(track, CC.frame_instance(parent).def))
    index = searchsortedfirst(callees.pairs, caller << 32)
    return index <= length(callees.pairs) && callees.pairs[index] >> 32 == caller
end

"""Whether native checks of entry with `callees` under `parent` read `frame`, one of frames below entry."""
reads(track::Track, callees::Callees, frame::CC.AbsIntState, parent::Union{Nothing, CC.AbsIntState})::Bool =
    holds(track, callees, frame) || (frame === parent && adopts(track, callees, frame))

"""Whether native checks of entry with `callees` under `parent` read some frame of `frames[1:upto]`."""
function meets!(track::Track, callees::Callees, frames::AbstractVector{CC.AbsIntState}, upto::Integer, parent::Union{Nothing, CC.AbsIntState})::Bool
    for index in 1:upto
        reads(track, callees, frames[index], parent) && return true
    end
    return false
end

"""Frames of `frames[1:upto]` that native checks of entry with `callees` under `parent` read, with cycle ids."""
function context(track::Track, callees::Callees, frames::AbstractVector{CC.AbsIntState}, upto::Integer, parent::Union{Nothing, CC.AbsIntState})::Vector{Met}
    met = Met[]
    for frame in @view frames[1:upto]
        reads(track, callees, frame, parent) && push!(met, (frame = frame, cycle = frame isa CC.InferenceState ? frame.cycleid : 0))
    end
    return met
end

"""
Whether cache may serve `code` to stack of `track.current`: no frame of stack meets its conditions, so new inference
there would run same checks and give same answer. Empty stack takes any entry.
"""
function served!(track::Track, code::Core.CodeInstance)::Bool
    frame = track.current
    isnothing(frame) && return true
    callees = callees_of(code)
    isnothing(callees) && return false
    frames = frame.callstack::Vector{CC.AbsIntState}
    return !meets!(track, callees, frames, length(frames), frame)
end

"""
Volatile code instance of `instance` whose context stack of `track.current` repeats: same frames answer same checks,
so new inference there gives same answer. Drops entries whose frames left stack.
"""
function recall!(track::Track, instance::Core.MethodInstance)::Union{Nothing, Core.CodeInstance}
    frame = track.current
    isnothing(frame) && return nothing
    entries = get(track.volatile, instance, nothing)
    isnothing(entries) && return nothing
    frames = frame.callstack::Vector{CC.AbsIntState}
    filter!(entry -> all(met -> met.frame.frameid <= length(frames) && frames[met.frame.frameid] === met.frame, entry.context), entries)
    for entry in entries
        context(track, callees_of(entry.code)::Callees, frames, length(frames), frame) == entry.context && return entry.code
    end
    return nothing
end

"""
Result of nearest inference frame at or above `frame`: semi-concrete frame records into frame that called it. `nothing`
under root that stays off stack (`CC.typeinf_frame`): native checks never see that root.
"""
function owner(frame::CC.AbsIntState)::Union{Nothing, CC.InferenceResult}
    while !(frame isa CC.InferenceState)
        frame = CC.frame_parent(frame)
        isnothing(frame) && return nothing
    end
    return frame.result
end

"""Add conditions of `callees` to those of open frame that owns `frame`."""
function absorb!(track::Track, frame::CC.AbsIntState, callees::Callees)::Nothing
    result = owner(frame)
    isnothing(result) || gather!(get!(Collected, track.callees, result), callees)
    return nothing
end

"""Whether native `abstract_call_method` runs stack checks on `signature`; it gives up first on others."""
function checked_signature(@nospecialize(signature::Any))::Bool
    tuple = Base.unwrap_unionall(signature)
    return tuple isa DataType && all(parameter -> CC.isvarargtype(parameter) || CC.valid_as_lattice(parameter, true), tuple.parameters)
end

"""Whether native limit (`CC.limit_type_size`) changes `signature` against `comparison` within `width` parameters."""
widens(interpreter::Interpreter, @nospecialize(signature::Any), @nospecialize(comparison::Type), width::Integer)::Bool =
    CC.limit_type_size(signature, comparison, comparison, CC.InferenceParams(interpreter).tuple_complexity_limit_depth, width) !== signature

"""
Record stack conditions of call from `frame` to `method` (`CC.abstract_call_method`). Frame of call instance cancels
limit and forms cycle. Limit check finds frame of `method`: any one for hard limit, one whose cycle parent or member
has caller method for soft limit. Found frame sets cycle flag and widens signature when limit changes it. Flag alone
changes constant inference of unused result and of opaque closure; other readers of flag check call instance.
"""
function record_call!(track::Track, interpreter::Interpreter, method::Method, @nospecialize(signature::Any), parameters::Core.SimpleVector, hardlimit::Bool, info::CC.StmtInfo, frame::CC.AbsIntState)::Nothing
    checked_signature(signature) || return nothing
    CC.is_nospecializeinfer(method) && (signature = CC.get_nospecializeinfer_sig(method, signature, parameters))
    # One instance per signature (`CC.specialize_method`): instance identity is native signature equality.
    collected = called!(track, frame, method, signature, parameters)
    isnothing(collected) && return nothing
    caller = CC.frame_instance(frame)
    callee = number!(track, method)
    flag = CC.call_result_unused(info) || method.is_for_opaque_closure
    width = length((Base.unwrap_unionall(method.sig)::DataType).parameters) + 1
    if method === caller.def
        # Hard self call finds caller frame or frame above it first; generator can give frames other limit methods.
        hardlimit && !CC.hasgenerator(method) && return nothing
        width = max(width, length((Base.unwrap_unionall(caller.specTypes)::DataType).parameters))
        (flag || widens(interpreter, signature, caller.specTypes, width)) || return nothing
        hardlimit ? push!(collected.hard, callee) : push!(collected.pairs, pair(callee, callee))
    elseif hardlimit
        (flag || widens(interpreter, signature, method.sig, width)) && push!(collected.hard, callee)
    else
        # Soft limit compares signature with found frame, so any found frame can widen it.
        push!(collected.pairs, pair(method_number(track, caller.def), callee))
    end
    return nothing
end

"""Add instance of `method` for `signature` to instances of open frame that owns `frame`; returns that open record."""
function called!(track::Track, frame::CC.AbsIntState, method::Method, @nospecialize(signature::Any), parameters::Core.SimpleVector)::Union{Nothing, Collected}
    result = owner(frame)
    isnothing(result) && return nothing
    collected = get!(Collected, track.callees, result)
    push!(collected.instances, objectid(CC.specialize_method(method, signature, parameters)))
    return collected
end

"""Add `method` to limited methods of open frame that owns `frame`."""
function limited!(track::Track, frame::CC.AbsIntState, method::Method)::Nothing
    result = owner(frame)
    isnothing(result) || push!(get!(Collected, track.callees, result).limited, number!(track, method))
    return nothing
end

"""
Seal root frame when native rules limit call to its method at root itself (`CC.abstract_call_method`). Root has no
parent, so limit marks root alone and native store keeps it; same frame as callee marks its parent and stays unstored.
Seal makes root unstored too, so cache presence of instance never depends on how inference first reached it. Constant
call result drops native limit and callee enters cache, but seal still holds root out: re-inference, same result.
"""
function seal_root!(track::Track, interpreter::Interpreter, method::Method, @nospecialize(signature::Any), parameters::Core.SimpleVector, hardlimit::Bool, info::CC.StmtInfo, frame::CC.AbsIntState)::Nothing
    frame isa CC.InferenceState || return nothing
    frames = frame.callstack::Vector{CC.AbsIntState}
    isempty(frames) && return nothing
    root = first(frames)
    root isa CC.InferenceState || return nothing
    root.parentid == 0 || return nothing
    CC.frame_instance(root).def === method || return nothing
    # Native call gives up before limit on these signatures.
    tuple = Base.unwrap_unionall(signature)
    tuple isa DataType || return nothing
    all(parameter -> CC.isvarargtype(parameter) || CC.valid_as_lattice(parameter, true), tuple.parameters) || return nothing
    CC.is_nospecializeinfer(method) && (signature = CC.get_nospecializeinfer_sig(method, signature, parameters))
    topmost = nothing
    for other in CC.AbsIntStackUnwind(frame)
        instance = CC.frame_instance(other)
        method === instance.def || continue
        instance.specTypes::Type == signature::Type && return nothing
        isnothing(topmost) && Base.inferencebarrier(CC.edge_matches_sv)(interpreter, other, method, signature, parameters, hardlimit, frame)::Bool && (topmost = other)
    end
    topmost === root || return nothing
    # Same limit as native `abstract_call_method`.
    width = length((Base.unwrap_unionall(method.sig)::DataType).parameters) + 1
    caller = CC.frame_instance(frame)
    hard = hardlimit || isdefined(method, :recursion_relation)
    comparison = if method === caller.def
        width = max(width, length((Base.unwrap_unionall(caller.specTypes)::DataType).parameters))
        caller.specTypes
    else
        hard ? method.sig : CC.frame_instance(root).specTypes
    end
    limited = CC.limit_type_size(signature, comparison, hard ? comparison : caller.specTypes, CC.InferenceParams(interpreter).tuple_complexity_limit_depth, width)
    limited === signature || CC.call_result_unused(info) || push!(track.sealed, root)
    return nothing
end

function CC.abstract_call_method(interpreter::Interpreter, method::Method, @nospecialize(signature::Any), parameters::Core.SimpleVector, hardlimit::Bool, info::CC.StmtInfo, frame::CC.AbsIntState)
    track = interpreter.track
    record_call!(track, interpreter, method, signature, parameters, hardlimit, info, frame)
    seal_root!(track, interpreter, method, signature, parameters, hardlimit, info, frame)
    return native(CC.abstract_call_method, interpreter, method, signature, parameters, hardlimit, info, frame)::CC.Future{CC.MethodCallResult}
end

# Constant inference of limited call looks for constant frame of its method anywhere on stack (`CC.is_constprop_recursed`).
function CC.abstract_call_method_with_const_args(interpreter::Interpreter, result::CC.MethodCallResult, @nospecialize(f::Any), arguments::CC.ArgInfo, info::CC.StmtInfo, match::Core.MethodMatch, frame::CC.AbsIntState, invoked::Union{Nothing, CC.InvokeCall} = nothing)
    result.edgecycle && result.edgelimited && limited!(interpreter.track, frame, match.method)
    return native(CC.abstract_call_method_with_const_args, interpreter, result, f, arguments, info, match, frame, invoked)::Union{Nothing, CC.ConstCallResult}
end

function CC.return_cached_result(interpreter::Interpreter, method::Method, code::Core.CodeInstance, caller::CC.AbsIntState, edgecycle::Bool, edgelimited::Bool)
    absorb!(interpreter.track, caller, callees_of(code)::Callees)
    return native(CC.return_cached_result, interpreter, method, code, caller, edgecycle, edgelimited)::CC.Future{CC.MethodCallResult}
end

function CC.return_localcache_result(interpreter::Interpreter, result::CC.InferenceResult, frame::CC.AbsIntState)
    absorb!(interpreter.track, frame, callees_of(result)::Callees)
    return native(CC.return_localcache_result, interpreter, result, frame)::CC.ConstCallResult
end

# Wrappers below set frame whose stack cache reads check; closure over signature type would compile per type.
function CC.typeinf_edge(interpreter::Interpreter, method::Method, @nospecialize(signature::Any), parameters::Core.SimpleVector, caller::CC.AbsIntState, edgecycle::Bool, edgelimited::Bool)
    track = interpreter.track
    # Limit can widen signature, and cycle check reads frame of widened instance.
    called!(track, caller, method, signature, parameters)
    saved, track.current = track.current, caller
    try
        return native(CC.typeinf_edge, interpreter, method, signature, parameters, caller, edgecycle, edgelimited)::CC.Future{CC.MethodCallResult}
    finally
        track.current = saved
    end
end

function CC.const_prop_methodinstance_heuristic(interpreter::Interpreter, instance::Core.MethodInstance, arguments::CC.ArgInfo, frame::CC.AbsIntState)
    track = interpreter.track
    saved, track.current = track.current, frame
    try
        return native(CC.const_prop_methodinstance_heuristic, interpreter, instance, arguments, frame)::Bool
    finally
        track.current = saved
    end
end

function CC.semi_concrete_eval_call(interpreter::Interpreter, instance::Core.MethodInstance, result::CC.MethodCallResult, arguments::CC.ArgInfo, frame::CC.AbsIntState)
    track = interpreter.track
    saved, track.current = track.current, frame
    try
        return native(CC.semi_concrete_eval_call, interpreter, instance, result, arguments, frame)::Union{Nothing, CC.ConstCallResult}
    finally
        track.current = saved
    end
end

"""
Local results of `instance` whose context differs from frames that their callees meet on stack of `frame`, taken out of
`results`. Unfinished results stay: they belong to frames on stack, and native lookup reads them as cycle.
"""
function hide!(results::Vector{CC.InferenceResult}, instance::Core.MethodInstance, track::Track, frame::CC.AbsIntState)::Vector{CC.InferenceResult}
    hidden = CC.InferenceResult[]
    any(result -> result.linfo === instance, results) || return hidden
    frames = frame.callstack::Vector{CC.AbsIntState}
    filter!(results) do result
        callees = result.linfo === instance ? callees_of(result) : nothing
        isnothing(callees) && return true
        met = context(track, callees, frames, length(frames), frame)
        keep = met == get(track.contexts, result, Met[])
        keep || push!(hidden, result)
        return keep
    end
    return hidden
end

function CC.const_prop_call(interpreter::Interpreter, instance::Core.MethodInstance, result::CC.MethodCallResult, arguments::CC.ArgInfo, frame::CC.AbsIntState, concrete::Union{Nothing, CC.ConstCallResult})
    results = interpreter.results
    hidden = hide!(results, instance, interpreter.track, frame)
    mark = length(results)
    try
        found = native(CC.const_prop_call, interpreter, instance, result, arguments, frame, concrete)::Union{Nothing, CC.ConstCallResult}
        # Native frame that hits cycle leaves unfinished result, which later lookup reads as cycle on other stack.
        # Constant frame never joins cycle (`CC.resolve_call_cycle!` limits it), so that path stays closed.
        all(entry -> !isnothing(entry.result), @view(results[(mark + 1):end])) || error("constant inference left unfinished result")
        return found
    finally
        append!(results, hidden)
    end
end

"""Conditions of finished `frames` (cycle members): those they collected, and own instances."""
function conditions(track::Track, frames::AbstractVector{CC.InferenceState})::Callees
    collected = Collected()
    for frame in frames
        own = get(track.callees, frame.result, nothing)
        isnothing(own) || gather!(collected, own)
        push!(collected.instances, objectid(frame.linfo))
    end
    return freeze(collected)
end

"""
Frame whose cycle finished frames up to `top` join: lowest frame that their conditions `met`. Native cycle holds cached
inference frames alone (`CC.resolve_call_cycle!`), so `nothing` when other frame lies between; frames stay volatile.
"""
function join_target(met::Vector{Met}, top::CC.InferenceState)::Union{Nothing, CC.InferenceState}
    isempty(met) && return nothing
    lowest = first(met).frame
    frames = top.callstack::Vector{CC.AbsIntState}
    all(frame -> frame isa CC.InferenceState && CC.is_cached(frame), @view frames[lowest.frameid:top.frameid]) || return nothing
    return lowest::CC.InferenceState
end

"""
Join finished `frames` (cycle members, `entry` first) to cycle of lowest frame below that their conditions meet, as
native check joins call that finds own instance on stack. Result of call then depends on frames below that cycle
alone, so it stays order-free without new inference per stack. Gives whether frames joined; joined frames stay open.
"""
function join!(interpreter::Interpreter, frames::AbstractVector{CC.InferenceState}, entry::CC.InferenceState, callees::Callees)::Bool
    met = context(interpreter.track, callees, entry.callstack::Vector{CC.AbsIntState}, entry.frameid - 1, CC.frame_parent(entry))
    target = join_target(met, last(frames))
    isnothing(target) && return false
    CC.merge_call_chain!(interpreter, last(frames), target)
    return true
end

"""
Freeze `callees` of finished `frames` (cycle members, `entry` first) into their results, and add them to parent of
`entry`. Only `entry` may stay in cache, and only when no frame below it meets them and `seal_root!` did not seal it.
Other frames turn volatile: inliner still reads their code. Gives frames below `entry` that conditions met (`context`).
"""
function settle!(track::Track, frames::AbstractVector{CC.InferenceState}, entry::CC.InferenceState, callees::Callees)::Vector{Met}
    for frame in frames
        delete!(track.callees, frame.result)
    end
    parent = CC.frame_parent(entry)
    met = context(track, callees, entry.callstack::Vector{CC.AbsIntState}, entry.frameid - 1, parent)
    visible = entry in track.sealed || !isempty(met)
    delete!(track.sealed, entry)
    for frame in frames
        CC.stack_analysis_result!(frame.result, callees)
        (frame !== entry || visible) && CC.is_cached(frame) && (frame.cache_mode = CC.CACHE_MODE_VOLATILE)
    end
    isnothing(parent) || absorb!(track, parent, callees)
    return met
end

"""
Keep finished `entry` with frames `met` that its callees met, so later call on stack with same frames reuses it: code
instance in `track.volatile`, local result in `track.contexts`. Entry that met no frame needs neither. Limited entry
(`tombstone`) stays out of `track.volatile`: its code instance holds widened type, and caller would lose limit.
"""
function remember!(track::Track, entry::CC.InferenceState, met::Vector{Met})::Nothing
    isempty(met) && return nothing
    if entry.cache_mode == CC.CACHE_MODE_LOCAL
        track.contexts[entry.result] = met
    elseif isdefined(entry.result, :ci) && !entry.result.tombstone
        push!(get!(Vector{Volatile}, track.volatile, entry.linfo), Volatile(met, entry.result.ci))
    end
    return nothing
end

"""
Drop kept entries when stack of `track` empties: frames they met never return. Local results with frames leave
`results` too, since no later stack holds their frames.
"""
function forget!(track::Track, results::Vector{CC.InferenceResult})::Nothing
    empty!(track.volatile)
    isempty(track.contexts) && return nothing
    filter!(result -> !haskey(track.contexts, result), results)
    empty!(track.contexts)
    return nothing
end

function CC.finish_nocycle(interpreter::Interpreter, frame::CC.InferenceState, time_before::UInt64)
    track = interpreter.track
    frames = CC.InferenceState[frame]
    callees = conditions(track, frames)
    join!(interpreter, frames, frame, callees) && return nothing
    met = settle!(track, frames, frame, callees)
    saved, track.current = track.current, frame
    try
        native(CC.finish_nocycle, interpreter, frame, time_before)
    finally
        track.current = saved
    end
    remember!(track, frame, met)
    frame.frameid == 1 && forget!(track, interpreter.results)
    return nothing
end

function CC.finish_cycle(interpreter::Interpreter, frames::Vector{CC.AbsIntState}, cycleid::Int, time_before::UInt64)
    track = interpreter.track
    members = CC.InferenceState[frames[index]::CC.InferenceState for index in cycleid:length(frames)]
    entry = first(members)
    callees = conditions(track, members)
    join!(interpreter, members, entry, callees) && return nothing
    met = settle!(track, members, entry, callees)
    track.members = IdDict{Core.MethodInstance, Core.CodeInstance}(member.linfo => member.result.ci for member in members if isdefined(member.result, :ci))
    saved, track.current = track.current, entry
    try
        native(CC.finish_cycle, interpreter, frames, cycleid, time_before)
    finally
        track.current = saved
        track.members = IdDict{Core.MethodInstance, Core.CodeInstance}()
    end
    remember!(track, entry, met)
    cycleid == 1 && forget!(track, interpreter.results)
    return nothing
end

"""
Edges of finished `frame`, with method instance edge replaced by code instance of same instance: of finishing cycle
member, else of other edge of frame. Members stay out of cache, and inliner adds method instance edge when cache
lookup at its stack misses; reader would find no edges behind it.
"""
function CC.result_edges(interpreter::Interpreter, frame::CC.InferenceState)::Core.SimpleVector
    edges = native(CC.result_edges, interpreter, frame)::Core.SimpleVector
    any(edge -> edge isa Core.MethodInstance, edges) || return edges
    codes = copy(interpreter.track.members)
    for edge in edges
        edge isa Core.CodeInstance && get!(codes, CC.get_ci_mi(edge), edge)
    end
    return Core.svec(Any[edge isa Core.MethodInstance ? get(codes, edge, edge) : edge for edge in edges]...)
end

# Store check reads every entry: stack of finishing frame holds its own method, so checked read would miss it.
CC.is_already_cached(interpreter::Interpreter, result::CC.InferenceResult, ::Core.CodeInstance)::Bool =
    !isnothing(get(CC.WorldView(interpreter.cache, result.valid_worlds), result.linfo, nothing))

"""
Invoke target of call that inliner keeps: code that inference of call gave (`code`). Native inliner reads cache
instead, so target would depend on calls inferred before.
"""
function CC.compileable_specialization(code::Union{Core.MethodInstance, Core.CodeInstance}, effects::CC.Effects, edges::CC.InliningEdgeTracker, info::CC.CallInfo, state::CC.InliningState{Interpreter})
    instance = code isa Core.CodeInstance ? CC.get_ci_mi(code) : code
    any(parameter -> parameter isa TypeVar, instance.sparam_vals) && return nothing
    CC.add_inlining_edge!(edges, code)
    return CC.InvokeCase(code, effects, info)
end

"""
Semi-concrete result of `invoke` statement: none for method instance target. Target names call that inference of code
left without code instance, so cache presence of target depends on calls inferred before.
"""
function CC.abstract_eval_invoke_inst(interpreter::Interpreter, instruction::CC.Instruction, state::CC.IRInterpretationState)
    (instruction[:stmt]::Expr).args[1] isa Core.MethodInstance && return Pair{Any, Tuple{Bool, Bool}}(nothing, (false, false))
    return native(CC.abstract_eval_invoke_inst, interpreter, instruction, state)::Pair{Any, Tuple{Bool, Bool}}
end

"""
Escape facts for optimizer: those of code instance edge; none for method instance edge. Inlined callee code can name
method instance that inference of this frame never reached, so its cache presence depends on calls inferred before.
"""
struct EscapeFacts
    native::CC.GetNativeEscapeCache{CC.WorldView{CheckedCache}}
end
(facts::EscapeFacts)(code::Union{Core.CodeInstance, Core.MethodInstance})::Any = code isa Core.MethodInstance ? false : facts.native(code)
CC.get_escape_cache(interpreter::Interpreter)::EscapeFacts = EscapeFacts(CC.GetNativeEscapeCache(interpreter))

end
