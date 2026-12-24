"""Apply fix edits to source text, filtered by tier."""
module Fixes

using ..Facts: Finding, Fix, Edit, Tier

"""Whether edits `left` and `right` touch same bytes of one file."""
overlap(left::Edit, right::Edit)::Bool =
    left.span.file == right.span.file &&
    left.span.first_byte <= right.span.last_byte &&
    right.span.first_byte <= left.span.last_byte

"""Whether fix run at fix tier `tier` applies `fix`: its tier is at most `tier`, and `manual` fix never applies."""
applies(fix::Union{Nothing,Fix}, tier::Tier.T)::Bool =
    !isnothing(fix) && fix.tier <= (tier == Tier.manual ? Tier.breaking : tier)

"""
Main edits of `findings` in every file whose fix tier is at most `tier`; `manual` fixes never apply.
Fix whose edits overlap other edit chosen earlier, in any file, is skipped whole; next fix run applies it.
Equal edits apply once: two fixes, or one, can add same import, or carry same edit of other finding.
"""
function chosen_edits(findings::AbstractVector{<:Finding}, tier::Tier.T)::Vector{Edit}
    chosen = Edit[]
    for finding in findings
        applies(finding.fix, tier) || continue
        edits = something(finding.fix).edits
        any(edit -> any(other -> other != edit && overlap(edit, other), chosen), edits) &&
            continue
        for edit in edits
            edit in chosen || push!(chosen, edit)
        end
    end
    return chosen
end

"""
Join repairs to edits of each finding. Select main edits first with `chosen_edits`. Check repairs in finding order.
Skip a whole repair when it overlaps another chosen edit. Fixes outside chosen edits lose their repairs.
"""
function repaired(findings::AbstractVector{<:Finding}, tier::Tier.T)::Vector{Finding}
    any(finding -> !isnothing(finding.fix) && !isempty(finding.fix.repairs), findings) ||
        return findings
    chosen = chosen_edits(findings, tier)
    return map(findings) do finding
        fix = finding.fix
        (isnothing(fix) || isempty(fix.repairs)) && return finding
        edits = copy(fix.edits)
        if applies(fix, tier) && all(edit -> edit in chosen, fix.edits)
            for unit in fix.repairs
                any(
                    edit -> !(edit in chosen) && any(other -> overlap(edit, other), chosen),
                    unit.edits,
                ) && continue
                for edit in unit.edits
                    edit in chosen || push!(chosen, edit)
                    edit in edits || push!(edits, edit)
                end
            end
        end
        return Finding(
            finding.rule,
            finding.kind,
            finding.confidence,
            finding.message,
            finding.primary,
            finding.causes,
            finding.why,
            Fix(fix.text, edits, fix.tier),
        )
    end
end

"""Edits of `findings` that fix run applies at `tier`: `chosen_edits` of findings with their repairs joined (`repaired`)."""
applicable_edits(findings::AbstractVector{<:Finding}, tier::Tier.T)::Vector{Edit} =
    chosen_edits(repaired(findings, tier), tier)

"""`text` of one file with its `edits` applied. Overlapping edits throw: two fixes would fight over same bytes."""
function apply_edits(text::String, edits::AbstractVector{<:Edit})::String
    allequal(edit.span.file for edit in edits) ||
        throw(ArgumentError("edits of several files"))
    # Insertion (empty span) before edit at same byte goes first.
    ordered = sort(edits; by=edit -> (edit.span.first_byte, edit.span.last_byte))
    for (left, right) in zip(ordered, Iterators.drop(ordered, 1))
        left.span.last_byte < right.span.first_byte ||
            throw(ArgumentError("overlapping edits at byte $(right.span.first_byte)"))
    end
    bytes = codeunits(text)
    pieces = String[]
    cursor = 1
    for edit in ordered
        push!(pieces, String(bytes[cursor:(edit.span.first_byte - 1)]), edit.replacement)
        cursor = edit.span.last_byte + 1
    end
    push!(pieces, String(bytes[cursor:end]))
    return join(pieces)
end

end
