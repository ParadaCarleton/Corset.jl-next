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

using ErrorTypes: @unwrap_or
using ..Facts:
    Facts,
    SyntaxFile,
    FactSet,
    Finding,
    PlainFinding,
    Fix,
    Label,
    Span,
    Precision,
    Confidence,
    Tier,
    OptOut
using IntervalTrees: IntervalTrees, IntervalTree, IntervalValue

"""Rule name problems report under."""
const NAME = Symbol("opt-out")

"""Level source problems name; problems always have level `deny`."""
const SOURCE = "opt-out check, always on"

"""Problem finding at comment `bytes` of `file`."""
problem(
    file::SyntaxFile,
    bytes::AbstractVector{<:Integer},
    kind::Symbol,
    message::String,
    why::String,
    fix::String,
)::Finding = Finding(
    NAME,
    kind,
    Confidence.definite,
    message,
    Label(Span(file.path, first(bytes), last(bytes), Precision.exact), "opt-out comment"),
    Label{String}[],
    why,
    Facts.manual_fix(fix),
)

"""File and rule whose opt-outs share one interval tree."""
const OptOutKey = @NamedTuple{file::String, rule::Symbol}

"""Wide form of `OptOutKey` for argument annotations."""
const AbstractOptOutKey = NamedTuple{(:file, :rule),<:Tuple{AbstractString,Symbol}}

"""Interval tree of scopes with opt-out positions in comment order."""
const ScopeTree = IntervalTree{Int,IntervalValue{Int,Int}}

"""Wide form of `ScopeTree` for argument annotations."""
const AbstractScopeTree = IntervalTree{
    <:Integer,<:IntervalTrees.AbstractInterval{<:Integer}
}

"""Index of opt-out scopes by file and rule."""
const OptOutIndex = Dict{OptOutKey,ScopeTree}

"""Opt-out used to suppress one or more findings of `rule`."""
const UsedOptOut = @NamedTuple{file::String, comment::UnitRange{Int}, rule::Symbol}

"""
Index `optouts` by file and rule. Keep first directive for each repeated scope.
Skip empty scopes.
"""
function opt_out_index(
    optouts::AbstractDict{<:AbstractString,<:AbstractVector{<:OptOut}}
)::OptOutIndex
    intervals = Dict{OptOutKey,Vector{IntervalValue{Int,Int}}}()
    for (path, listed) in optouts,
        (position, optout) in enumerate(listed),
        rule in optout.rules

        isempty(optout.scope) && continue
        key = OptOutKey((file=path, rule=rule))
        push!(
            get!(Vector{IntervalValue{Int,Int}}, intervals, key),
            IntervalValue(first(optout.scope), last(optout.scope), position),
        )
    end
    # Stable sort preserves comment order among equal scopes.
    return OptOutIndex(
        key => ScopeTree(unique!(hit -> first(hit):last(hit), sort!(found))) for
        (key, found) in intervals
    )
end

"""Iterator over scopes meeting `bytes`, or `nothing` for empty query or absent tree."""
function intersecting_scopes(
    index::AbstractDict{<:AbstractOptOutKey,<:AbstractScopeTree},
    file::AbstractString,
    rule::Symbol,
    bytes::AbstractUnitRange{<:Integer},
)::Union{Nothing,IntervalTrees.IntervalIntersectionIterator}
    isempty(bytes) && return nothing
    tree = get(index, (file=file, rule=rule), nothing)
    return isnothing(tree) ? nothing : intersect(tree, Int(first(bytes)), Int(last(bytes)))
end

"""Position in comment order of first opt-out meeting `bytes`, or `nothing` on miss."""
function first_covering(
    index::AbstractDict{<:AbstractOptOutKey,<:AbstractScopeTree},
    file::AbstractString,
    rule::Symbol,
    bytes::AbstractUnitRange{<:Integer},
)::Union{Nothing,Int}
    scopes = intersecting_scopes(index, file, rule, bytes)
    isnothing(scopes) && return nothing
    first_position = typemax(Int)
    for hit in scopes
        first_position = min(first_position, IntervalTrees.value(hit))
    end
    return first_position == typemax(Int) ? nothing : first_position
end

"""
`finding` with manual fix when opt-out covers its main edits (opt-outs in `index`). Fix can carry edits of other findings.
Opt-out that covers repair unit drops unit: waived holder keeps declared types, and its constructor converts.
"""
function guarded(
    finding::Finding, index::AbstractDict{<:AbstractOptOutKey,<:AbstractScopeTree}
)::Finding
    fix = @unwrap_or(finding.fix, return finding)
    if fix.tier == Tier.manual
        return finding
    end
    function kept_code(edit::Facts.Edit, rules::AbstractVector{Symbol})::Bool
        span = edit.span
        touched = span.first_byte:max(span.first_byte, span.last_byte)
        for rule in rules
            scopes = intersecting_scopes(index, span.file, rule, touched)
            !isnothing(scopes) && !isempty(scopes) && return true
        end
        return false
    end
    rules = finding.rule in Facts.FIELD_RULES ? Facts.FIELD_RULES : [finding.rule]
    if any(edit -> kept_code(edit, rules), fix.edits)
        manual = Facts.manual_fix(
            "$(fix.text); opt-out covers code fix edits, so apply it by hand"
        )
        return Finding(
            finding.rule,
            finding.kind,
            finding.confidence,
            finding.message,
            finding.primary,
            finding.causes,
            finding.why,
            manual,
        )
    end
    repairs = filter(
        unit -> !any(edit -> kept_code(edit, unit.rules), unit.edits), fix.repairs
    )
    length(repairs) == length(fix.repairs) && return finding
    return Finding(
        finding.rule,
        finding.kind,
        finding.confidence,
        finding.message,
        finding.primary,
        finding.causes,
        finding.why,
        Fix(fix.text, fix.edits, fix.tier, repairs),
    )
end

"""
Findings no opt-out covers, each fix `guarded`, and problems: bad comments plus opt-out rules that suppressed nothing.
`known` holds rule names; `checked` holds rules whose stage facts exist, so opt-out of other rule never counts as unused.
"""
function apply(
    facts::FactSet,
    findings::AbstractVector{<:Finding},
    known::AbstractSet{Symbol},
    checked::AbstractSet{Symbol},
)::Tuple{Vector{PlainFinding},Vector{PlainFinding}}
    problems = PlainFinding[]
    optouts = Dict(file.path => Facts.PlainOptOut[] for file in facts.files)
    for file in facts.files, read in file.opt_outs
        unknown = isnothing(read.rules) ? nothing : filter(∉(known), read.rules)
        if isnothing(unknown) || isempty(unknown)
            if read isa OptOut
                push!(optouts[file.path], read)
            else
                push!(
                    problems,
                    problem(file, read.bytes, read.kind, read.message, read.why, read.fix),
                )
            end
            continue
        end
        bytes = read isa OptOut ? read.comment : read.bytes
        push!(
            problems,
            problem(
                file,
                bytes,
                :unknown_rule,
                "opt-out names no rule: `$(join(unknown, "`, `"))`",
                "misspelled rule name suppresses nothing",
                "use rule name that `corset explain` lists",
            ),
        )
    end
    kept, used, index = PlainFinding[], Set{UsedOptOut}(), opt_out_index(optouts)
    for finding in findings
        span = finding.primary.span
        listed = optouts[span.file]
        cover = first_covering(
            index, span.file, finding.rule, span.first_byte:span.first_byte
        )
        if isnothing(cover)
            push!(kept, guarded(finding, index))
        else
            push!(used, (file=span.file, comment=listed[cover].comment, rule=finding.rule))
        end
    end
    for file in facts.files, optout in optouts[file.path], rule in optout.rules
        (
            rule in checked &&
            !((file=file.path, comment=optout.comment, rule=rule) in used)
        ) && push!(
            problems,
            problem(
                file,
                optout.comment,
                :unused,
                "opt-out for `$rule` suppresses nothing",
                "stale opt-out would hide later findings of `$rule` here",
                "delete `$rule` from comment, or move comment to code it covers",
            ),
        )
    end
    return kept, problems
end

end
