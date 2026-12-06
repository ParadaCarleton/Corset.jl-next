# corset: private
"""Rule registry: one pure function per rule. Each rule file imports only `Facts`."""
module Rules

using ..Facts: RuleEntry

include("rules/addlogprob.jl")
include("rules/ambiguous_concat.jl")
include("rules/and_or_precedence.jl")
include("rules/annotation.jl")
include("rules/approx_zero.jl")
include("rules/baked_state.jl")
include("rules/bang_convention.jl")
include("rules/banned.jl")
include("rules/bracketed_range.jl")
include("rules/broad_catch.jl")
include("rules/broadcast_rebind.jl")
include("rules/c_type.jl")
include("rules/closed_struct.jl")
include("rules/concrete_field.jl")
include("rules/constant_array.jl")
include("rules/docstring.jl")
include("rules/double_include.jl")
include("rules/duplicate_statement.jl")
include("rules/false_effects.jl")
include("rules/field_prefix.jl")
include("rules/file_length.jl")
include("rules/guard_result.jl")
include("rules/hidden_input.jl")
include("rules/implicit_import.jl")
include("rules/impure_lambda.jl")
include("rules/inference_dependent.jl")
include("rules/intermediate_widening.jl")
include("rules/internal_access.jl")
include("rules/invariant_parameter.jl")
include("rules/iteration_mutation.jl")
include("rules/iterator_traits.jl")
include("rules/juxtaposition.jl")
include("rules/lost_narrowing.jl")
include("rules/method_ambiguity.jl")
include("rules/method_overwrite.jl")
include("rules/misplaced_import.jl")
include("rules/missing_interface.jl")
include("rules/mixed_return.jl")
include("rules/module_inception.jl")
include("rules/nan_compare.jl")
include("rules/never_succeeds.jl")
include("rules/one_based_range.jl")
include("rules/one_letter.jl")
include("rules/operator_consistency.jl")
include("rules/orphan_task.jl")
include("rules/overspecified_type.jl")
include("rules/pinned_task.jl")
include("rules/piracy.jl")
include("rules/process_state.jl")
include("rules/push_loop.jl")
include("rules/repeated_concat.jl")
include("rules/self_alias.jl")
include("rules/shadowed_base.jl")
include("rules/short_circuit_statement.jl")
include("rules/slice_copy.jl")
include("rules/stateful_iterate.jl")
include("rules/stateful_reuse.jl")
include("rules/temporary_array.jl")
include("rules/ternary_statement.jl")
include("rules/threadid_buffer.jl")
include("rules/type_disruption.jl")
include("rules/unguarded_release.jl")
include("rules/unreachable.jl")
include("rules/untested_extension.jl")
include("rules/untyped_empty.jl")
include("rules/unused_call.jl")
include("rules/unused_import.jl")
include("rules/unused_literal.jl")
include("rules/unwritten_element.jl")
include("rules/vague_field.jl")
include("rules/where_binding.jl")
include("rules/wide_struct.jl")
include("rules/world_age.jl")

"""Every rule, in name order (test enforces order)."""
const REGISTRY = RuleEntry[
    Addlogprob.ENTRY,
    AmbiguousConcat.ENTRY,
    AndOrPrecedence.ENTRY,
    Annotation.ENTRY,
    ApproxZero.ENTRY,
    BakedState.ENTRY,
    BangConvention.ENTRY,
    Banned.ENTRY,
    BracketedRange.ENTRY,
    BroadCatch.ENTRY,
    BroadcastRebind.ENTRY,
    CType.ENTRY,
    ClosedStruct.ENTRY,
    ConcreteField.ENTRY,
    ConstantArray.ENTRY,
    Docstring.ENTRY,
    DoubleInclude.ENTRY,
    DuplicateStatement.ENTRY,
    FalseEffects.ENTRY,
    FieldPrefix.ENTRY,
    FileLength.ENTRY,
    GuardResult.ENTRY,
    HiddenInput.ENTRY,
    ImplicitImport.ENTRY,
    ImpureLambda.ENTRY,
    InferenceDependent.ENTRY,
    IntermediateWidening.ENTRY,
    InternalAccess.ENTRY,
    InvariantParameter.ENTRY,
    IterationMutation.ENTRY,
    IteratorTraits.ENTRY,
    Juxtaposition.ENTRY,
    LostNarrowing.ENTRY,
    MethodAmbiguity.ENTRY,
    MethodOverwrite.ENTRY,
    MisplacedImport.ENTRY,
    MissingInterface.ENTRY,
    MixedReturn.ENTRY,
    ModuleInception.ENTRY,
    NanCompare.ENTRY,
    NeverSucceeds.ENTRY,
    OneBasedRange.ENTRY,
    OneLetter.ENTRY,
    OperatorConsistency.ENTRY,
    OrphanTask.ENTRY,
    OverspecifiedType.ENTRY,
    PinnedTask.ENTRY,
    Piracy.ENTRY,
    ProcessState.ENTRY,
    PushLoop.ENTRY,
    RepeatedConcat.ENTRY,
    SelfAlias.ENTRY,
    ShadowedBase.ENTRY,
    ShortCircuitStatement.ENTRY,
    SliceCopy.ENTRY,
    StatefulIterate.ENTRY,
    StatefulReuse.ENTRY,
    TemporaryArray.ENTRY,
    TernaryStatement.ENTRY,
    ThreadidBuffer.ENTRY,
    TypeDisruption.ENTRY,
    UnguardedRelease.ENTRY,
    Unreachable.ENTRY,
    UntestedExtension.ENTRY,
    UntypedEmpty.ENTRY,
    UnusedCall.ENTRY,
    UnusedImport.ENTRY,
    UnusedLiteral.ENTRY,
    UnwrittenElement.ENTRY,
    VagueField.ENTRY,
    WhereBinding.ENTRY,
    WideStruct.ENTRY,
    WorldAge.ENTRY,
]

"""Registry entry named `name`; throws for unknown rule."""
function entry(name::Symbol)::RuleEntry
    index = findfirst(entry -> entry.name == name, REGISTRY)
    isnothing(index) && throw(ArgumentError("unknown rule: $name"))
    return REGISTRY[index]
end

end
