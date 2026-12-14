"""
Opt-out comments, modeled on Rust lint attributes:

- `# corset: allow <rule>, <rule> -- <reason>` after code covers that line.
- Same comment on own line covers next statement: function, struct, block or expression.
- `# corset: allow-file <rule> -- <reason>` before first code covers whole file.

Malformed comment, missing reason, unknown rule, late `allow-file`, old `# lint:` form, and opt-out that suppresses
nothing are problems.
Problems always fail run, as rustc fails on unfulfilled `#[expect]` under `-D warnings`.
Syntax stage reads comments (`Facts.opt_out_reads`). This check validates rule names and applies opt-outs to findings.
"""
module OptOuts

using ..Facts: Facts, SyntaxFile, FactSet, Finding, Fix, Label, Span, Precision, Confidence, Tier, OptOut

"""Rule name problems report under."""
const NAME = Symbol("opt-out")

"""Level source problems name; problems always have level `deny`."""
const SOURCE = "opt-out check, always on"

"""Problem finding at comment `bytes` of `file`."""
problem(file::SyntaxFile, bytes::UnitRange{<:Integer}, kind::Symbol, message::String, why::String, fix::String)::Finding = Finding(
    NAME, kind, Confidence.definite, message, Label(Span(file.path, first(bytes), last(bytes), Precision.exact), "opt-out comment"),
    Label[], why, Facts.manual_fix(fix),
)

"""
`finding` with manual fix when opt-out covers its main edits (`optouts` by file). Fix can carry edits of other findings.
Opt-out that covers repair unit drops unit: waived holder keeps declared types, and its constructor converts.
"""
function guarded(finding::Finding, optouts::AbstractDict{String, <:AbstractVector{OptOut}})::Finding
    fix = finding.fix
    (isnothing(fix) || fix.tier == Tier.manual) && return finding
    function kept_code(edit::Facts.Edit, rules::AbstractVector{Symbol})::Bool
        span = edit.span
        touched = span.first_byte:max(span.first_byte, span.last_byte)
        return any(optout -> !isdisjoint(rules, optout.rules) && !isdisjoint(touched, optout.scope), get(optouts, span.file, OptOut[]))
    end
    rules = finding.rule in Facts.FIELD_RULES ? Facts.FIELD_RULES : [finding.rule]
    if any(edit -> kept_code(edit, rules), fix.edits)
        manual = Facts.manual_fix("$(fix.text); opt-out covers code fix edits, so apply it by hand")
        return Finding(finding.rule, finding.kind, finding.confidence, finding.message, finding.primary, finding.causes, finding.why, manual)
    end
    repairs = filter(unit -> !any(edit -> kept_code(edit, unit.rules), unit.edits), fix.repairs)
    length(repairs) == length(fix.repairs) && return finding
    return Finding(finding.rule, finding.kind, finding.confidence, finding.message, finding.primary, finding.causes, finding.why, Fix(fix.text, fix.edits, fix.tier, repairs))
end

"""
Findings no opt-out covers, each fix `guarded`, and problems: bad comments plus opt-out rules that suppressed nothing.
`known` holds rule names; `checked` holds rules whose stage facts exist, so opt-out of other rule never counts as unused.
"""
function apply(facts::FactSet, findings::AbstractVector{Finding}, known::AbstractSet{Symbol}, checked::AbstractSet{Symbol})::Tuple{Vector{Finding}, Vector{Finding}}
    problems = Finding[]
    optouts = Dict(file.path => OptOut[] for file in facts.files)
    for file in facts.files, read in file.opt_outs
        unknown = isnothing(read.rules) ? nothing : filter(∉(known), read.rules)
        if isnothing(unknown) || isempty(unknown)
            if read isa OptOut
                push!(optouts[file.path], read)
            else
                push!(problems, problem(file, read.bytes, read.kind, read.message, read.why, read.fix))
            end
            continue
        end
        bytes = read isa OptOut ? read.comment : read.bytes
        push!(
            problems, problem(
                file, bytes, :unknown_rule, "opt-out names no rule: `$(join(unknown, "`, `"))`",
                "misspelled rule name suppresses nothing", "use rule name that `corset explain` lists",
            )
        )
    end
    kept, used = Finding[], Set{Tuple{String, UnitRange{Int}, Symbol}}()
    for finding in findings
        span = finding.primary.span
        cover = findfirst(optout -> finding.rule in optout.rules && span.first_byte in optout.scope, optouts[span.file])
        if isnothing(cover)
            push!(kept, guarded(finding, optouts))
        else
            push!(used, (span.file, optouts[span.file][cover].comment, finding.rule))
        end
    end
    for file in facts.files, optout in optouts[file.path], rule in optout.rules
        (rule in checked && !((file.path, optout.comment, rule) in used)) && push!(
            problems, problem(
                file, optout.comment, :unused, "opt-out for `$rule` suppresses nothing",
                "stale opt-out would hide later findings of `$rule` here", "delete `$rule` from comment, or move comment to code it covers",
            )
        )
    end
    return kept, problems
end

end
