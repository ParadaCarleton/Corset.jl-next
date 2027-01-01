# Calls that lose their method when package method body takes wider argument types (`overspecified-type` fix check).

using ConcreteStructs: @concrete
"""
Method and argument tuple type (`signature`, callee type first) whose body `call_gaps!` infers. Static parameters bind
where `signature` meets `planned`: method signature, or wider one that fix plans (`body_frame`).
"""
struct BodyKey
    method::Method
    signature::Type
    planned::Type
end

"""`BodyKey` of `method` body on `signature`; static parameters bind against method signature."""
BodyKey(method::Method, @nospecialize(signature::Type))::BodyKey =
    BodyKey(method, signature, method.sig)

"""
Call in package method body that lacks method for some of its argument types. `method` holds it at `statement`.
`call` is its argument tuple type, and `matched` holds methods it matches. `result` is type inference gives call.
`returned`: body passes call value to `return` alone. `ambiguous`: two matched methods are equally specific for some
argument types, so call throws `MethodError` there.
"""
const CallGap = @NamedTuple{
    method::Method,
    statement::Int,
    call::Type,
    matched::Vector{Method},
    result::Any,
    returned::Bool,
    ambiguous::Bool,
}

"""Wide form of `CallGap` for argument annotations."""
const AbstractCallGap = NamedTuple{
    (:method, :statement, :call, :matched, :result, :returned, :ambiguous),
    <:Tuple{Method,Integer,Type,AbstractVector{Method},Any,Bool,Bool},
}

"""
Package call at `statement`: `key` identifies the callee body and `result` holds the inferred type.
`returned` marks calls whose result goes directly to `return`. `full` means every argument type finds one method.
Closure that `statement` builds counts as callee too, never `full`: nothing tells its argument types (`closure_bodies`).
"""
const CalleeCall = @NamedTuple{
    key::BodyKey, statement::Int, result::Any, returned::Bool, full::Bool
}

"""Wide form of `CalleeCall` for argument annotations."""
const AbstractCalleeCall = NamedTuple{
    (:key, :statement, :result, :returned, :full),<:Tuple{BodyKey,Integer,Any,Bool,Bool}
}

"""
One inferred body: statement count, calls without method (`CallGap`), and calls of package callees (`CalleeCall`).
`result` is type body returns. `invokes`: body calls `invoke`, whose type selector inference does not check against
arguments.
"""
const BodyGaps = @NamedTuple{
    length::Int,
    gaps::Vector{CallGap},
    callees::Vector{CalleeCall},
    result::Any,
    invokes::Bool,
}

"""Wide form of `BodyGaps` for argument annotations."""
const AbstractBodyGaps = NamedTuple{
    (:length, :gaps, :callees, :result, :invokes),
    <:Tuple{
        Integer,
        AbstractVector{<:AbstractCallGap},
        AbstractVector{<:AbstractCalleeCall},
        Any,
        Bool,
    },
}

"""Bodies caller already has: walk of `call_gaps!` skips none."""
const NO_BODIES = Dict{BodyKey,BodyGaps}()

"""Memo of inferred bodies (`body_gaps!`) in package `world`; walk follows callees of package `modules`."""
@concrete struct GapCache
    world <: Integer
    modules <: AbstractSet{Module}
    bodies <: AbstractDict{
        BodyKey,
        <:Union{
            Nothing,
            NamedTuple{
                (:length, :gaps, :callees, :result, :invokes),
                <:Tuple{
                    Integer,
                    AbstractVector{
                        <:NamedTuple{
                            (
                                :method,
                                :statement,
                                :call,
                                :matched,
                                :result,
                                :returned,
                                :ambiguous,
                            ),
                            <:Tuple{
                                Method,Integer,Type,AbstractVector{Method},Any,Bool,Bool
                            },
                        },
                    },
                    AbstractVector{
                        <:NamedTuple{
                            (:key, :statement, :result, :returned, :full),
                            <:Tuple{BodyKey,Integer,Any,Bool,Bool},
                        },
                    },
                    Any,
                    Bool,
                },
            },
        },
    }
end

GapCache(world::Integer, modules::AbstractVector{Module})::GapCache =
    GapCache(world, Set(modules), Dict{BodyKey,Union{Nothing,BodyGaps}}())

"""Push method lookups of call `info` to `found`: constant call, splat call and union split unwrap; other kinds give none."""
function lookups!(
    found::AbstractVector{Base.Compiler.MethodMatchInfo}, info::Core.Compiler.CallInfo
)::Nothing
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
Static parameters take values `signature` gives them where it meets `planned` signature, as Julia call does.
"""
function body_frame(
    method::Method,
    @nospecialize(signature::Type),
    @nospecialize(planned::Type),
    world::Integer,
)::Union{Nothing,Core.Compiler.InferenceState}
    variables = Any[]
    body = method.sig
    while body isa UnionAll
        push!(variables, body.var)
        body = body.body
    end
    # Widened argument can bind parameter (`Vararg{T, N}` keeps `N`): values come from planned signature. Instance needs
    # part inside method signature with same values; else parameters stay variables of whole method signature.
    wide, narrow = (
        ccall(
            :jl_type_intersection_with_env, Any, (Any, Any), signature, bound
        )::Core.SimpleVector for bound in (planned, method.sig)
    )
    values = narrow[2]::Core.SimpleVector
    bound =
        wide[1] !== Union{} &&
        narrow[1] !== Union{} &&
        !any(value -> value isa TypeVar, values) &&
        all(
            ((a, b),) -> a === b || (a isa Type && b isa Type && a == b),
            zip(wide[2]::Core.SimpleVector, values),
        )
    specific, parameters =
        bound ? (narrow[1], values) : (method.sig, Core.svec(variables...))
    # Argument types of `signature` replace those of instance.
    instance = Core.Compiler.specialize_method(method, specific, parameters)
    result = Core.Compiler.InferenceResult(
        instance, Core.Compiler.most_general_argtypes(method, signature), nothing
    )
    interp = Interpreter(world)
    # Barriers: other interpreter type (Mooncake `cache_owner`) invalidates Compiler instances behind typed call.
    frame = Base.inferencebarrier(Core.Compiler.InferenceState)(
        result, :no, interp
    )::Union{Nothing,Core.Compiler.InferenceState}
    isnothing(frame) && return nothing
    Base.inferencebarrier(Core.Compiler.typeinf)(interp, frame)
    return Core.Compiler.is_inferred(frame) ? frame : nothing
end

"""Type inference gives `inferred` lattice element, as Julia type; statement never reached gives `Union{}`."""
inferred_type(@nospecialize(inferred::Any))::Any =
    inferred === Core.Compiler.NOT_FOUND ? Union{} :
    Core.Compiler.widenconst(Core.Compiler.ignorelimited(inferred))

"""Whether lowered `statement` calls `invoke`: name `invoke` names `Core.invoke` unless module shadows it."""
invoke_call(@nospecialize(statement::Any))::Bool =
    Meta.isexpr(statement, :call) &&
    statement.args[1] isa GlobalRef &&
    statement.args[1].name === :invoke

"""Push ids of SSA values lowered `statement` names, inside call, condition or return, to `found`."""
function ssa_uses!(found::AbstractVector{Int}, @nospecialize(statement::Any))::Nothing
    if statement isa Core.SSAValue
        push!(found, statement.id)
    elseif statement isa Expr
        foreach(argument -> ssa_uses!(found, argument), statement.args)
    elseif statement isa Core.GotoIfNot
        ssa_uses!(found, statement.cond)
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

"""
Bodies of closure type `built` that lowered `statement` builds in `world`; none for other statement. Base code calls closure
(`map(f, xs)`) past reach of walk, so each method takes every argument type it declares. Captured types come from `built`.
"""
function closure_bodies(
    @nospecialize(statement::Any), @nospecialize(built::Type), world::Integer
)::Vector{BodyKey}
    value = Meta.isexpr(statement, :(=)) ? statement.args[2] : statement
    found = BodyKey[]
    # `Union{}`: inference never reaches statement.
    if !Meta.isexpr(value, :new) || built === Union{} || !(built <: Function)
        return found
    end
    # Captured `DataType` splits closure type in two.
    for closure in Base.uniontypes(built)
        matches = Base._methods_by_ftype(Tuple{closure,Vararg{Any}}, -1, world)::Vector
        for match in matches
            push!(
                found,
                BodyKey(
                    (match::Core.MethodMatch).method, (match::Core.MethodMatch).spec_types
                ),
            )
        end
    end
    return found
end

"""
Calls without method (`CallGap`) in inferred `frame` of `method` body in `world`, and callees of package `modules` it
reaches, closures it builds included.
"""
function frame_gaps(
    frame::Core.Compiler.InferenceState,
    method::Method,
    modules::AbstractSet{Module},
    world::Integer,
)::BodyGaps
    gaps, callees, found = CallGap[], CalleeCall[], Core.Compiler.MethodMatchInfo[]
    invokes, returned = false, returned_values(frame.src.code)
    for (statement, info) in pairs(frame.stmt_info)
        invokes |=
            info isa Core.Compiler.InvokeCallInfo ||
            info isa Core.Compiler.InvokeCICallInfo ||
            invoke_call(frame.src.code[statement])
        result = inferred_type(frame.ssavaluetypes[statement])
        for key in closure_bodies(frame.src.code[statement], result, world)
            push!(
                callees,
                (key=key, statement=statement, result=result, returned=false, full=false),
            )
        end
        empty!(found)
        lookups!(found, info)
        for lookup in found
            # Lookup that covers call can still find two methods equally specific: Julia throws there.
            ambiguous = lookup.results.ambig
            full = lookup.fullmatch && !ambiguous
            if !full
                matched = Method[
                    (match::Core.MethodMatch).method for match in lookup.results.matches
                ]
                push!(
                    gaps,
                    (
                        method=method,
                        statement=statement,
                        call=lookup.atype::Type,
                        matched=matched,
                        result=result,
                        returned=returned[statement],
                        ambiguous=ambiguous,
                    ),
                )
            end
            for match in lookup.results.matches
                callee = (match::Core.MethodMatch).method
                callee.module in modules || continue
                push!(
                    callees,
                    (
                        key=BodyKey(callee, match.spec_types),
                        statement=statement,
                        result=result,
                        returned=returned[statement],
                        full=full,
                    ),
                )
            end
        end
    end
    return (
        length=length(frame.src.code),
        gaps=gaps,
        callees=callees,
        result=inferred_type(frame.result.result),
        invokes=invokes,
    )
end

"""Gaps and package callees of body `key` (`BodyGaps`), inferred once per `cache`; `nothing` without frame."""
function body_gaps!(cache::GapCache, key::BodyKey)::Union{Nothing,BodyGaps}
    haskey(cache.bodies, key) && return cache.bodies[key]
    frame = body_frame(key.method, key.signature, key.planned, cache.world)
    found =
        isnothing(frame) ? nothing :
        frame_gaps(frame, key.method, cache.modules, cache.world)
    cache.bodies[key] = found
    return found
end

"""
Answer of `call_gaps!`. `Walked`: gaps of each body that walk reached, without bodies caller knows.
`Unframed`: inference gave no frame for one body, so gaps are unknown.
"""
@data GapWalk begin
    struct Walked
        bodies::Dict{BodyKey,BodyGaps}
    end
    Unframed()
end

"""
Gaps (`BodyGaps`) of `method` body on `signature`, and of each package callee body it reaches, by body (`GapWalk`).
Walk skips bodies in `known`: caller has their gaps.
Blind spot: call with more matching methods than inference follows counts as covered.
"""
function call_gaps!(
    cache::GapCache,
    method::Method,
    @nospecialize(signature::Type),
    known::AbstractDict{BodyKey,<:AbstractBodyGaps},
)::GapWalk.Type
    found = Dict{BodyKey,BodyGaps}()
    # Root body runs on signature fix plans.
    pending = [BodyKey(method, signature, signature)]
    while !isempty(pending)
        key = pop!(pending)
        (haskey(found, key) || haskey(known, key)) && continue
        body = body_gaps!(cache, key)
        isnothing(body) && return GapWalk.Unframed()
        found[key] = body
        append!(pending, BodyKey[call.key for call in body.callees])
    end
    return GapWalk.Walked(found)
end

"""
`gap` for argument types `call` alone, in world of `cache`: methods they match, or `nothing` when one method takes each of
them.
"""
function narrowed_gap(
    cache::GapCache, gap::AbstractCallGap, @nospecialize(call::Type)
)::Union{Nothing,CallGap}
    ambiguous = Ref{Int32}(0)
    matches = Base._methods_by_ftype(
        call,
        nothing,
        -1,
        cache.world,
        false,
        Ref{UInt}(typemin(UInt)),
        Ref{UInt}(typemax(UInt)),
        ambiguous,
    )::Vector
    if iszero(ambiguous[]) && any(match -> (match::Core.MethodMatch).fully_covers, matches)
        return nothing
    end
    return (
        method=gap.method,
        statement=gap.statement,
        call=call,
        matched=Method[(match::Core.MethodMatch).method for match in matches],
        result=gap.result,
        returned=gap.returned,
        ambiguous=!iszero(ambiguous[]),
    )
end
