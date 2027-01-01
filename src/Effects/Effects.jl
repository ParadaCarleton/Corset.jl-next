"""
`effects` stage (`effects.md`): engine verdicts (`Summaries`) give method writes, reads and result aliases; name tier
gives per-unit records and other method facts.
"""
module Effects

using ErrorTypes: Option, is_error, map_or, none, some, unwrap
using Moshi.Data: @data, isa_variant
using Moshi.Match: @match
using ..Facts:
    text_order,
    MethodSite,
    argument_type,
    subject_position,
    RESIZE_FUNCTIONS,
    Access,
    PlainAccess,
    UnguardedHold,
    LoopWrite,
    PlainLoopWrite,
    SelfAlias,
    PlainSelfAlias,
    StatefulReuse,
    PlainStatefulReuse,
    UnprovenIndex,
    PlainUnprovenIndex,
    IndexContract,
    PlainIndexContract,
    IndexSource,
    OperandIndex,
    PlainOperandIndex,
    ArrayOperand,
    PlainArrayOperand,
    IndexCall,
    PlainIndexCall,
    IndexFacts,
    PlainIndexFacts,
    AllocationKind,
    ArrayEventKind,
    Coverage,
    ArrayPath,
    ArrayEvent,
    PlainArrayEvent,
    Rebind,
    ArrayLife,
    PlainArrayLife,
    Dimensions,
    FieldKey,
    OpenLoad,
    FieldSource,
    type_key,
    Callee,
    methods_callee,
    CallFact,
    PlainCallFact,
    no_effect,
    MethodEffects,
    PlainMethodEffects,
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
    PlainBlindSpot,
    Span,
    Precision,
    SyntaxFile
using ..Inference: Inference, TypedCode, Units, called, holds_stand_in
using ..Interpreters: Interpreter

const CC = Core.Compiler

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
