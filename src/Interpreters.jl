"""
Corset type inference: native inference rules over own code cache. Native cache holds what package images and earlier
calls in session inferred, and inference result depends on cache: cached callee escapes recursion limit.
"""
module Interpreters

const CC = Core.Compiler

"""
Code instances of one method instance, newest first, by method instance; spin lock guards table (`Base.Lockable`).
Lock never yields: Julia inference engine keys reservations by thread, so task that moves thread mid-inference deadlocks.
"""
const Shard = Base.Lockable{
    IdDict{Core.MethodInstance,Vector{Core.CodeInstance}},Threads.PaddedSpinLock
}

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
const CACHE = Base.OncePerProcess{CodeCache}(
    () -> CodeCache([
        Shard(
            IdDict{Core.MethodInstance,Vector{Core.CodeInstance}}(),
            Threads.PaddedSpinLock(),
        ) for _ in 1:SHARDS
    ]),
)

"""Shard of `cache` that holds code instances of `instance`."""
shard(cache::CodeCache, instance::Core.MethodInstance)::Shard =
    cache.shards[(objectid(instance) & (SHARDS - 1)) + 1]

"""Newest inferred code instance in `codes` valid in every world of `worlds`; `nothing` when none."""
function valid_code(
    codes::AbstractVector{Core.CodeInstance}, worlds::CC.WorldRange
)::Union{Nothing,Core.CodeInstance}
    index = findfirst(
        code ->
            (@atomic :monotonic code.min_world) <= first(worlds) &&
            last(worlds) <= (@atomic :monotonic code.max_world) &&
            isdefined(code, :inferred),
        codes,
    )
    return isnothing(index) ? nothing : codes[index]
end

"""
View of `CodeCache` over world range. Julia 1.13 has compiler `WorldView`; Julia 1.14 removed it, so Corset keeps
view of its own with same fields.
"""
@static if isdefined(CC, :WorldView)
    const CacheView = CC.WorldView{CodeCache}
else
    struct CacheView
        cache::CodeCache
        worlds::CC.WorldRange
    end
end

"""View of `cache` over `worlds`."""
cache_view(cache::CodeCache, worlds::CC.WorldRange)::CacheView =
    @static isdefined(CC, :WorldView) ? CC.WorldView(cache, worlds) :
            CacheView(cache, worlds)

"""Local inference results of one interpreter: plain vector on Julia 1.13, indexed `InferenceCache` from Julia 1.14."""
const Results = @static if isdefined(CC, :InferenceCache)
    CC.InferenceCache
else
    Vector{CC.InferenceResult}
end

function Base.get(view::CacheView, instance::Core.MethodInstance, default::Any)::Any
    part = shard(view.cache, instance)
    code = @lock part begin
        codes = get(part[], instance, nothing)
        isnothing(codes) ? nothing : valid_code(codes, view.worlds)
    end
    return isnothing(code) ? default : code
end
Base.haskey(view::CacheView, instance::Core.MethodInstance)::Bool =
    !isnothing(get(view, instance, nothing))
function Base.getindex(view::CacheView, instance::Core.MethodInstance)::Core.CodeInstance
    code = get(view, instance, nothing)
    isnothing(code) && throw(KeyError(instance))
    return code
end
function Base.setindex!(
    view::CacheView, code::Core.CodeInstance, instance::Core.MethodInstance
)::CacheView
    code.owner === view.cache ||
        throw(ArgumentError("code instance of other owner than Corset code cache"))
    part = shard(view.cache, instance)
    @lock part pushfirst!(get!(Vector{Core.CodeInstance}, part[], instance), code)
    return view
end

"""
Corset inference at `world`: method lookups cached per interpreter (`methods`), local inference results (`results`).
Holds code `cache` from construction: first `CACHE()` call takes lock that yields, so inference callbacks never call it.
"""
struct Interpreter <: CC.AbstractInterpreter
    world::UInt
    cache::CodeCache
    methods::CC.CachedMethodTable{CC.InternalMethodTable}
    results::Results
    inference::CC.InferenceParams
    optimization::CC.OptimizationParams
end

"""Corset inference at `world` with native parameters."""
Interpreter(world::UInt)::Interpreter = Interpreter(
    world,
    CACHE(),
    CC.CachedMethodTable(CC.InternalMethodTable(world)),
    Results(),
    CC.InferenceParams(),
    CC.OptimizationParams(),
)

CC.InferenceParams(interpreter::Interpreter)::CC.InferenceParams = interpreter.inference
CC.OptimizationParams(interpreter::Interpreter)::CC.OptimizationParams =
    interpreter.optimization
CC.get_inference_world(interpreter::Interpreter)::UInt = interpreter.world
CC.get_inference_cache(interpreter::Interpreter)::Results = interpreter.results
CC.method_table(interpreter::Interpreter)::CC.CachedMethodTable{CC.InternalMethodTable} =
    interpreter.methods
CC.cache_owner(interpreter::Interpreter)::CodeCache = interpreter.cache
CC.code_cache(interpreter::Interpreter)::CacheView =
    cache_view(interpreter.cache, CC.WorldRange(interpreter.world))
# Julia 1.14 inference asks for cache over world range of result it stores.
@static if !isdefined(CC, :WorldView)
    # Coverage run is Julia 1.13 only and never reaches this Julia 1.14 code: markers keep it out of line count.
    # COV_EXCL_START
    CC.code_cache(interpreter::Interpreter, worlds::CC.WorldRange)::CacheView =
        cache_view(interpreter.cache, worlds)
    # COV_EXCL_STOP
end

"""Corset code instance of `instance` valid at `world`; `nothing` when Corset cache holds none."""
cached_code(instance::Core.MethodInstance, world::UInt)::Union{Nothing,Core.CodeInstance} =
    get(cache_view(CACHE(), CC.WorldRange(world)), instance, nothing)

end
