"""
Corset type inference: native inference rules over own code cache. Native cache holds what package images and earlier
calls in session inferred, and inference result depends on cache: cached callee escapes recursion limit.
"""
module Interpreters

const CC = Core.Compiler

"""Owner of Corset code cache entries (`CC.cache_owner`); each load makes new one (`__init__`)."""
mutable struct Owner end

"""
Owner of this process. Entries that image of Corset holds (precompile workload) name owner of image build, so no run
reads them.
"""
const OWNER = Ref(Owner())

__init__()::Nothing = (OWNER[] = Owner(); nothing)

"""Corset inference at `world`: method lookups cached per interpreter (`methods`), local inference results (`results`)."""
struct Interpreter <: CC.AbstractInterpreter
    world::UInt
    methods::CC.CachedMethodTable{CC.InternalMethodTable}
    results::Vector{CC.InferenceResult}
    inference::CC.InferenceParams
    optimization::CC.OptimizationParams
end

"""Corset inference at `world` with native parameters."""
Interpreter(world::UInt)::Interpreter = Interpreter(world, CC.CachedMethodTable(CC.InternalMethodTable(world)), CC.InferenceResult[], CC.InferenceParams(), CC.OptimizationParams())

CC.InferenceParams(interpreter::Interpreter)::CC.InferenceParams = interpreter.inference
CC.OptimizationParams(interpreter::Interpreter)::CC.OptimizationParams = interpreter.optimization
CC.get_inference_world(interpreter::Interpreter)::UInt = interpreter.world
CC.get_inference_cache(interpreter::Interpreter)::Vector{CC.InferenceResult} = interpreter.results
CC.method_table(interpreter::Interpreter)::CC.CachedMethodTable{CC.InternalMethodTable} = interpreter.methods
CC.cache_owner(::Interpreter)::Owner = OWNER[]

"""
Keep `code` in Corset code cache. Native insert also lists entry for package image (`jl_push_newly_inferred`); entry
names owner of image build, so image would carry dead entries of precompile workload.
"""
function CC.cache_result!(::Interpreter, result::CC.InferenceResult, code::Core.CodeInstance)::Nothing
    ccall(:jl_mi_cache_insert, Cvoid, (Any, Any), result.linfo, code)
    return nothing
end

"""Code instance that Corset inference gives `instance` at `world`: cached one, else new inference; `nothing` when none."""
code_instance(instance::Core.MethodInstance, world::UInt)::Union{Nothing, Core.CodeInstance} =
    CC.typeinf_ext(Interpreter(world), instance, CC.SOURCE_MODE_NOT_REQUIRED)

end
