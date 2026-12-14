"""
Opt-out comments, modeled on Rust lint attributes:

- `# corset: allow <rule>, <rule> -- <reason>` after code covers that line.
- Same comment on own line covers next statement: function, struct, block or expression.
- `# corset: allow-file <rule> -- <reason>` before first code covers whole file.

Malformed comment, missing reason, unknown rule, late `allow-file`, old `# lint:` form, and opt-out that suppresses
nothing are problems.
Problems always fail run, as rustc fails on unfulfilled `#[expect]` under `-D warnings`.
"""
module OptOuts

using ..Facts: Facts, SyntaxFile, FactSet, Finding, Fix, Label, Span, Precision, Confidence, Tier

"""Rule name problems report under."""
const NAME = Symbol("opt-out")

"""Level source problems name; problems always have level `deny`."""
const SOURCE = "opt-out check, always on"

"""
Old opt-out form: `# lint: <rule>` covered own line, `<rule>-file` whole file, `<rule>-begin` … `<rule>-end` lines
between. Corset reads no such comment, so its finding still reports.
"""
const LEGACY = r"^#\s*lint:\s*(?:[a-z0-9]+(?:-[a-z0-9]+)*?(?:-(?<form>file|begin|end))?(?![\w-]))?"

"""Replacement for each old form: same scope in `# corset:` grammar."""
const LEGACY_FIX = let block = "put lines in one statement (`begin` block) and write `# corset: allow <rule> -- <reason>` above it"
    Dict(
        "line" => "write `# corset: allow <rule> -- <reason>` after code on that line",
        "file" => "write `# corset: allow-file <rule> -- <reason>` above first code", "begin" => block, "end" => block,
    )
end

"""Opt-out grammar: form, comma-separated rule names, optional `--` reason."""
const GRAMMAR = r"^#\s*corset:\s*(?<form>allow-file|allow)\s+(?<rules>[a-z0-9-]+(?:\s*,\s*[a-z0-9-]+)*)\s*(?:--(?<reason>.*))?$"

"""Valid opt-out: rules it allows, comment bytes, and bytes it covers."""
struct OptOut
    rules::Vector{Symbol}
    comment::UnitRange{Int}
    scope::UnitRange{Int}
end

"""Problem finding at comment `bytes` of `file`."""
problem(file::SyntaxFile, bytes::AbstractVector{<:Integer}, kind::Symbol, message::String, why::String, fix::String)::Finding = Finding(
    NAME, kind, Confidence.definite, message, Label(Span(file.path, first(bytes), last(bytes), Precision.exact), "opt-out comment"),
    Label[], why, Facts.manual_fix(fix),
)

"""Byte layout of `file`, built once per file so each lookup stays cheap."""
struct Layout
    file::SyntaxFile
    "Bytes holding code: anything besides whitespace and comments."
    code::BitVector
    "Last byte of outermost node starting at each byte; `toplevel` excluded."
    stops::Dict{Int, Int}
end

function Layout(file::SyntaxFile)::Layout
    code = BitVector(byte >= 0x80 || !isspace(Char(byte)) for byte in codeunits(file.text))
    foreach(comment -> code[comment] .= false, file.comments)
    stops = Dict{Int, Int}()
    for node in Facts.all_nodes(file)
        Facts.kind_name(node) == "toplevel" && continue
        bytes = Facts.trimmed_bytes(file.text, node)
        stops[first(bytes)] = max(last(bytes), get(stops, first(bytes), last(bytes)))
    end
    return Layout(file, code, stops)
end

"""Whether bytes `range` hold code."""
holds_code(layout::Layout, range::AbstractVector{<:Integer})::Bool = any(view(layout.code, range))

"""Bytes of line holding byte `index`, newline excluded."""
function line_bytes(text::AbstractString, index::Integer)::UnitRange{Int}
    start = something(findprev(==(UInt8('\n')), codeunits(text), index), 0) + 1
    stop = something(findnext(==(UInt8('\n')), codeunits(text), index), ncodeunits(text) + 1) - 1
    return start:stop
end

"""Bytes of outermost statement starting at first code after byte `index`; empty range when no code follows."""
function next_statement(layout::Layout, index::Integer)::UnitRange{Int}
    target = findnext(layout.code, index + 1)
    isnothing(target) && return (index + 1):index
    return target:get(layout.stops, target, target)
end

"""Opt-out in comment `bytes` of layout's file, problem finding, or `nothing` when comment does not address Corset."""
function read_comment(layout::Layout, bytes::UnitRange{<:Integer}, known::AbstractSet{Symbol})::Union{OptOut, Finding, Nothing}
    file = layout.file
    text = String(codeunits(file.text)[bytes])
    legacy = match(LEGACY, text)
    isnothing(legacy) || return problem(
        file, bytes, :legacy, "old `# lint:` opt-out form", "Corset reads no `# lint:` comment, so finding it names still reports",
        LEGACY_FIX[something(legacy[:form], "line")],
    )
    # Rest of comment that addresses Corset must follow `GRAMMAR`.
    occursin(Facts.ADDRESSED, text) || return nothing
    parsed = match(GRAMMAR, text)
    isnothing(parsed) && return problem(
        file, bytes, :malformed, "malformed opt-out comment", "Corset cannot tell which rule comment allows",
        "write `# corset: allow <rule> -- <reason>`",
    )
    isempty(strip(something(parsed[:reason], ""))) && return problem(
        file, bytes, :no_reason, "opt-out gives no reason", "reason tells later readers why finding does not apply",
        "add reason after `--`",
    )
    rules = Symbol.(split(parsed[:rules], r"\s*,\s*"))
    unknown = filter(∉(known), rules)
    isempty(unknown) || return problem(
        file, bytes, :unknown_rule, "opt-out names no rule: `$(join(unknown, "`, `"))`", "misspelled rule name suppresses nothing",
        "use rule name that `corset explain` lists",
    )
    if parsed[:form] == "allow-file"
        holds_code(layout, 1:(first(bytes) - 1)) && return problem(
            file, bytes, :late_file, "`allow-file` after code", "file-wide opt-out must open file, so reader sees it first",
            "move comment above first code line",
        )
        return OptOut(rules, bytes, 1:ncodeunits(file.text))
    end
    line = line_bytes(file.text, first(bytes))
    trailing = holds_code(layout, first(line):(first(bytes) - 1))
    return OptOut(rules, bytes, trailing ? line : next_statement(layout, last(bytes)))
end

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
    for file in facts.files
        layout = Layout(file)
        for bytes in file.comments
            read = read_comment(layout, bytes, known)
            read isa OptOut && push!(optouts[file.path], read)
            read isa Finding && push!(problems, read)
        end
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
