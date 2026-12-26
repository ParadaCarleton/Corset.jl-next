"""
`effects` stage (`effects.md`): name tier reads each package method alone and gives per-unit records and method facts.
"""
module Effects

using Moshi.Data: @data, isa_variant
using Moshi.Match: @match
using ..Facts:
    text_order,
    tuple_parameters,
    MethodSite,
    argument_type,
    subject_position,
    RESIZE_FUNCTIONS,
    Access,
    UnguardedHold,
    LoopWrite,
    SelfAlias,
    StatefulReuse,
    UnprovenIndex,
    IndexContract,
    IndexSource,
    OperandIndex,
    ArrayOperand,
    IndexCall,
    IndexFacts,
    AllocationKind,
    ArrayEventKind,
    Coverage,
    ArrayPath,
    ArrayEvent,
    Rebind,
    ArrayLife,
    Dimensions,
    FieldKey,
    OpenLoad,
    type_key,
    Callee,
    methods_callee,
    known_methods,
    CallFact,
    no_effect,
    MethodEffects,
    EffectsFacts,
    PackageFacts,
    Place,
    PlaceSteps,
    place_root,
    root_global,
    place_text,
    Root,
    Step,
    NO_STEPS,
    PATH_DEPTH,
    EffectKind,
    Confidence,
    BlindSpot,
    Span,
    Precision,
    SyntaxFile
using ..Inference: Inference, TypedCode, Units, called, holds_stand_in
using ..Interpreters: Interpreter

const CC = Core.Compiler

include("tables.jl")
include("ir.jl")
include("memo.jl")
include("records.jl")
include("names.jl")
include("closures.jl")
include("loops.jl")
include("aliasing.jl")
include("reuse.jl")
include("indices.jl")
include("lowered.jl")
include("balance.jl")
include("arrays.jl")
include("package_calls.jl")
include("units.jl")

end
