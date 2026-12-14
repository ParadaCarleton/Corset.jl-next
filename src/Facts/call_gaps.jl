# Calls that lose their method when package method body takes wider argument types (`overspecified-type` fix check).

"""Method and argument tuple type (`signature`, callee type first) whose body `call_gaps!` infers."""
struct BodyKey
    method::Method
    signature::Type
end

"""
Call in package method body that lacks method for some of its argument types. `method` holds it at `statement`.
`call` is its argument tuple type, and `matched` holds methods it matches. `result` is type inference gives call.
`returned`: body passes call value to `return` alone. `ambiguous`: two matched methods are equally specific for some
argument types, so call throws `MethodError` there.
"""
const CallGap = @NamedTuple{method::Method, statement::Int, call::Type, matched::Vector{Method}, result::Any, returned::Bool, ambiguous::Bool}

"""
Package call at `statement`: `key` identifies the callee body and `result` holds the inferred type.
`returned` marks calls whose result goes directly to `return`. `full` means every argument type finds one method.
"""
const CalleeCall = @NamedTuple{key::BodyKey, statement::Int, result::Any, returned::Bool, full::Bool}

"""
One inferred body: statement count, calls without method (`CallGap`), and calls of package callees (`CalleeCall`).
`result` is type body returns. `invokes`: body calls `invoke`, whose type selector inference does not check against
arguments.
"""
const BodyGaps = @NamedTuple{length::Int, gaps::Vector{CallGap}, callees::Vector{CalleeCall}, result::Any, invokes::Bool}

"""Bodies caller already has: walk of `call_gaps!` skips none."""
const NO_BODIES = Dict{BodyKey, BodyGaps}()

"""Memo of inferred bodies (`body_gaps!`) in package `world`; walk follows callees of package `modules`."""
struct GapCache
    world::UInt
    modules::Set{Module}
    bodies::Dict{BodyKey, Union{Nothing, BodyGaps}}
end

GapCache(world::UInt, modules::AbstractVector{Module})::GapCache = GapCache(world, Set(modules), Dict{BodyKey, Union{Nothing, BodyGaps}}())

"""Push method lookups of call `info` to `found`: constant call, splat call and union split unwrap; other kinds give none."""
function lookups!(found::Vector{Core.Compiler.MethodMatchInfo}, info::Core.Compiler.CallInfo)::Nothing
    if info isa Core.Compiler.ConstCallInfo || info isa Core.Compiler.ApplyCallInfo
        lookups!(found, info.call)
    elseif info isa Core.Compiler.UnionSplitApplyCallInfo
        foreach(split -> lookups!(found, split), info.infos)
    elseif info isa Core.Compiler.MethodMatchInfo
        push!(found, info)
    elseif info isa Core.Compiler.UnionSplitInfo
        append!(found, info.split)
    end
    return nothing
end

"""
Frame of `method` body inferred on argument types of `signature` in `world`; `signature` can be wider than method
signature. No optimizer runs: statements keep lowered order. `nothing` when inference gives no frame.
Static parameters take values `signature` gives them where it meets method signature, as Julia call does.
"""
function body_frame(method::Method, @nospecialize(signature::Type), world::UInt)::Union{Nothing, Core.Compiler.InferenceState}
    variables = Any[]
    body = method.sig
    while body isa UnionAll
        push!(variables, body.var)
        body = body.body
    end
    # Fix never widens annotation that names static parameter, so values from narrower part hold for wider body.
    met = ccall(:jl_type_intersection_with_env, Any, (Any, Any), signature, method.sig)::Core.SimpleVector
    # Parameter that call leaves free can name variable outside `signature`: whole method signature keeps its own.
    bound = met[1] !== Union{} && !any(value -> value isa TypeVar, met[2]::Core.SimpleVector)
    specific, parameters = bound ? (met[1], met[2]::Core.SimpleVector) : (method.sig, Core.svec(variables...))
    # Instance of part of `signature` that method signature holds; argument types of `signature` replace its own.
    instance = Core.Compiler.specialize_method(method, specific, parameters)
    result = Core.Compiler.InferenceResult(instance, Core.Compiler.most_general_argtypes(method, signature), nothing)
    interp = Interpreter(world)
    # Barriers: other interpreter type (Mooncake `cache_owner`) invalidates Compiler instances behind typed call.
    frame = Base.inferencebarrier(Core.Compiler.InferenceState)(result, :no, interp)::Union{Nothing, Core.Compiler.InferenceState}
    isnothing(frame) && return nothing
    Base.inferencebarrier(Core.Compiler.typeinf)(interp, frame)
    return Core.Compiler.is_inferred(frame) ? frame : nothing
end

"""Type inference gives `inferred` lattice element, as Julia type; statement never reached gives `Union{}`."""
inferred_type(@nospecialize(inferred::Any))::Any = inferred === Core.Compiler.NOT_FOUND ? Union{} : Core.Compiler.widenconst(Core.Compiler.ignorelimited(inferred))

"""Whether lowered `statement` calls `invoke`: name `invoke` names `Core.invoke` unless module shadows it."""
invoke_call(@nospecialize(statement::Any))::Bool = Meta.isexpr(statement, :call) && statement.args[1] isa GlobalRef && statement.args[1].name === :invoke

"""Push ids of SSA values lowered `statement` names, inside call, condition or return, to `found`."""
function ssa_uses!(found::Vector{Int}, @nospecialize(statement::Any))::Nothing
    if statement isa Core.SSAValue
        push!(found, statement.id)
    elseif statement isa Expr
        foreach(argument -> ssa_uses!(found, argument), statement.args)
    elseif statement isa Core.GotoIfNot
        ssa_uses!(found, statement.cond)
    elseif statement isa Core.PiNode
        ssa_uses!(found, statement.val)
    elseif statement isa Core.ReturnNode && isdefined(statement, :val)
        ssa_uses!(found, statement.val)
    end
    return nothing
end

"""Whether lowered `code` uses value of each statement in `return` alone, in one pass."""
function returned_values(code::AbstractVector{Any})::BitVector
    returned, other, found = falses(length(code)), falses(length(code)), Int[]
    for line in code
        if line isa Core.ReturnNode && isdefined(line, :val) && line.val isa Core.SSAValue
            returned[line.val.id] = true
            continue
        end
        empty!(found)
        ssa_uses!(found, line)
        other[found] .= true
    end
    return returned .& .!other
end

"""Calls without method (`CallGap`) in inferred `frame` of `method` body, and callees of package `modules` it reaches."""
function frame_gaps(frame::Core.Compiler.InferenceState, method::Method, modules::AbstractSet{Module})::BodyGaps
    gaps, callees, found = CallGap[], CalleeCall[], Core.Compiler.MethodMatchInfo[]
    invokes, returned = false, returned_values(frame.src.code)
    for (statement, info) in pairs(frame.stmt_info)
        invokes |= info isa Core.Compiler.InvokeCallInfo || info isa Core.Compiler.InvokeCICallInfo || invoke_call(frame.src.code[statement])
        empty!(found)
        lookups!(found, info)
        isempty(found) && continue
        result = inferred_type(frame.ssavaluetypes[statement])
        for lookup in found
            # Lookup that covers call can still find two methods equally specific: Julia throws there.
            ambiguous = lookup.results.ambig
            full = lookup.fullmatch && !ambiguous
            if !full
                matched = Method[(match::Core.MethodMatch).method for match in lookup.results.matches]
                push!(gaps, (method = method, statement = statement, call = lookup.atype::Type, matched = matched, result = result, returned = returned[statement], ambiguous = ambiguous))
            end
            for match in lookup.results.matches
                callee = (match::Core.MethodMatch).method
                callee.module in modules || continue
                push!(callees, (key = BodyKey(callee, match.spec_types), statement = statement, result = result, returned = returned[statement], full = full))
            end
        end
    end
    return (length = length(frame.src.code), gaps = gaps, callees = callees, result = inferred_type(frame.result.result), invokes = invokes)
end

"""Gaps and package callees of body `key` (`BodyGaps`), inferred once per `cache`; `nothing` without frame."""
function body_gaps!(cache::GapCache, key::BodyKey)::Union{Nothing, BodyGaps}
    haskey(cache.bodies, key) && return cache.bodies[key]
    frame = body_frame(key.method, key.signature, cache.world)
    found = isnothing(frame) ? nothing : frame_gaps(frame, key.method, cache.modules)
    cache.bodies[key] = found
    return found
end

"""
Gaps (`BodyGaps`) of `method` body on `signature`, and of each package callee body it reaches, by body. Walk skips
bodies in `known`: caller has their gaps. `nothing` when one body gives no frame.
Blind spot: package closure that Base code calls (`map(f, xs)`); call with more matching methods than inference
follows counts as covered.
"""
function call_gaps!(cache::GapCache, method::Method, @nospecialize(signature::Type), known::AbstractDict{BodyKey, BodyGaps})::Union{Nothing, Dict{BodyKey, BodyGaps}}
    found = Dict{BodyKey, BodyGaps}()
    pending = [BodyKey(method, signature)]
    while !isempty(pending)
        key = pop!(pending)
        (haskey(found, key) || haskey(known, key)) && continue
        body = body_gaps!(cache, key)
        isnothing(body) && return nothing
        found[key] = body
        append!(pending, BodyKey[call.key for call in body.callees])
    end
    return found
end
