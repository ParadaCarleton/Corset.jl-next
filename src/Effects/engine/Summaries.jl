"""
Effects engine (`engine.md`): effect summary of each package method from its inference units.

Engine builds SSA IR before inlining for each unit and each instance it reaches, then solves call graph bottom-up.
Summary holds writes, reads and result aliases by caller place, with doubt: definite, `possible`, or blind spot.
"""
module Summaries

using EnumX: @enumx
using Moshi.Data: @data, isa_variant
using Moshi.Match: @match
using ...Facts:
    PackageFacts,
    text_order,
    MethodSite,
    Access,
    PlainAccess,
    DrawSite,
    UnguardedHold,
    Callee,
    methods_callee,
    ordered_methods,
    Step,
    Root,
    Place,
    PlaceSteps,
    NO_STEPS,
    PATH_DEPTH,
    BlindSpot,
    PlainBlindSpot,
    Confidence,
    Span,
    Precision,
    line_starts,
    EffectKind,
    rng_positions,
    rng_keyword,
    reads_argument,
    takes_every_rng,
    tuple_parameters,
    matching_methods,
    root_global
using ...Inference:
    Inference,
    TypedCode,
    Units,
    Journal,
    start_record,
    finish_record,
    record!,
    method_label,
    holds_stand_in,
    never_returning,
    throw_helper,
    called,
    dead_calls
using ...StandIns: StandIns, FunctionStandIn, model_type
using ...Cache: Cache, serialized, deserialized
using ...Timings: Sink, spawn, timed

const CC = Core.Compiler

include("ir.jl")
include("model.jl")
include("kinds.jl")
include("calls.jl")
include("flow.jl")
include("transfer.jl")
include("apply.jl")
include("balance.jl")
include("summary.jl")
include("solve.jl")
include("library.jl")
include("records.jl")
include("verdict.jl")

end
