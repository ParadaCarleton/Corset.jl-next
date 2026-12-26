"""
`effects` stage (`effects.md`): engine verdicts (`Summaries`) give method writes, reads and result aliases; name tier
gives per-unit records and other method facts.
"""
module Effects

using Moshi.Data: @data, isa_variant
using Moshi.Match: @match
using ..Facts:
    text_order,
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

"""
Whether whole-program engine (`Summaries`) runs on this Julia. Engine reads compiler IR as Julia 1.13 lowers it and has
no port to Julia 1.14 (new lowering, `foreignglobal` statements): there name tier alone gives effects of each method
(`name_verdicts`).
"""
const ENGINE = VERSION < v"1.14.0-"

# Engine reads Base function contracts of name tier (`IO_FUNCTIONS`).
include("tables.jl")
include("engine/Summaries.jl")
# Name tier reads IR through engine helpers: one copy of each.
using .Summaries:
    Summaries,
    stored_callee,
    loaded_callee!,
    merge_callees,
    ordered_records,
    PLAIN,
    call_statement,
    constant,
    frame_ir,
    referent,
    statement_users,
    value_type,
    memo_state
using .Summaries: DispatchLookup, known_candidates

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
include("units.jl")

end
