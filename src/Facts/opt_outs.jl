# Opt-out comments as syntax stage reads them; `OptOuts` checks rule names and applies them to findings.

using ConcreteStructs: @concrete
"""
Parsed opt-out directive (`opt_out_reads`). Store rule names, comment bytes and scope bytes.
Opt-out check (`OptOuts.apply`) validates rule names.
"""
@concrete struct OptOut
    rules <: AbstractVector{Symbol}
    comment <: AbstractVector{<:Integer}
    scope <: AbstractVector{<:Integer}
end

"""`OptOut` with concrete type parameters, for container elements."""
const PlainOptOut = OptOut{Vector{Symbol},UnitRange{Int64},UnitRange{Int64}}

"""Problem with Corset comment. `rules` holds names from misplaced directive."""
const CommentProblem = @NamedTuple{
    bytes::UnitRange{Int},
    kind::Symbol,
    message::String,
    why::String,
    fix::String,
    rules::Union{Nothing,Vector{Symbol}},
}

"""
Legacy opt-out forms. `# lint: <rule>` covered its line. `<rule>-file` covered its file.
`<rule>-begin` and `<rule>-end` marked span boundaries. Corset reports these comments as problems.
"""
const LEGACY_OPT_OUT = r"^#\s*lint:\s*(?:[a-z0-9]+(?:-[a-z0-9]+)*?(?:-(?<form>file|begin|end))?(?![\w-]))?"

"""Replacement for each old opt-out form: same scope in `# corset:` grammar."""
const LEGACY_OPT_OUT_FIX =
    let block = "put lines in one statement (`begin` block) and write `# corset: allow <rule> -- <reason>` above it"
        Dict(
            "line" => "write `# corset: allow <rule> -- <reason>` after code on that line",
            "file" => "write `# corset: allow-file <rule> -- <reason>` above first code",
            "begin" => block,
            "end" => block,
        )
    end

"""Opt-out grammar: form, comma-separated rule names, optional `--` reason."""
const OPT_OUT_GRAMMAR = r"^#\s*corset:\s*(?<form>allow-file|allow)\s+(?<rules>[a-z0-9-]+(?:\s*,\s*[a-z0-9-]+)*)\s*(?:--(?<reason>.*))?$"

"""Byte layout of file text, built once per file so each opt-out scope lookup stays cheap."""
struct CodeLayout
    "Bytes holding code: anything besides whitespace and comments."
    code::BitVector
    "Last byte of outermost node starting at each byte; `toplevel` excluded."
    stops::Dict{Int,Int}
end

"""Layout of `text` with `comments` and both node indexes."""
function CodeLayout(
    text::AbstractString,
    comments::AbstractVector{<:AbstractUnitRange{<:Integer}},
    forms::AbstractDict{Kind,<:AbstractVector{<:JuliaSyntax.AbstractSyntaxNode}},
    leaves::AbstractDict{Kind,<:AbstractVector{<:JuliaSyntax.AbstractSyntaxNode}},
)::CodeLayout
    source = String(text)
    code = BitVector(byte >= 0x80 || !isspace(Char(byte)) for byte in codeunits(source))
    foreach(comment -> code[comment] .= false, comments)
    stops = Dict{Int,Int}()
    for node in indexed_nodes(forms, leaves)
        kind_name(node) == "toplevel" && continue
        bytes = trimmed_bytes(source, node)
        stops[first(bytes)] = max(last(bytes), get(stops, first(bytes), last(bytes)))
    end
    return CodeLayout(code, stops)
end

"""Whether bytes `range` hold code."""
holds_code(layout::CodeLayout, range::AbstractUnitRange{<:Integer})::Bool =
    any(view(layout.code, range))

"""Bytes of line holding byte `index`, newline excluded."""
function line_bytes(text::AbstractString, index::Integer)::UnitRange{Int}
    start = something(findprev(==(UInt8('\n')), codeunits(text), index), 0) + 1
    stop =
        something(findnext(==(UInt8('\n')), codeunits(text), index), ncodeunits(text) + 1) -
        1
    return start:stop
end

"""Bytes of outermost statement starting at first code after byte `index`; empty range when no code follows."""
function next_statement(layout::CodeLayout, index::Integer)::UnitRange{Int}
    target = findnext(layout.code, index + 1)
    isnothing(target) && return (index + 1):index
    return target:get(layout.stops, target, target)
end

"""View of comment `bytes` in `text`, including its final character."""
opt_out_text(text::AbstractString, bytes::AbstractUnitRange{<:Integer})::SubString =
    SubString(text, first(bytes), thisind(text, last(bytes)))

"""
Read comment at `comment_bytes` in `text`. Return parsed directive or problem for Corset comments.
Return `nothing` for other comments. Use `layout` to resolve scope. Leave rule names for later validation.
"""
function read_opt_out(
    layout::Union{Nothing,CodeLayout},
    text::AbstractString,
    comment_bytes::AbstractUnitRange{<:Integer},
)::Union{Nothing,OptOut,CommentProblem}
    bytes = Int(first(comment_bytes)):Int(last(comment_bytes))
    comment = opt_out_text(text, bytes)
    legacy = match(LEGACY_OPT_OUT, comment)
    isnothing(legacy) || return CommentProblem((
        bytes=bytes,
        kind=:legacy,
        message="old `# lint:` opt-out form",
        why="Corset reads no `# lint:` comment, so finding it names still reports",
        fix=LEGACY_OPT_OUT_FIX[something(legacy[:form], "line")],
        rules=nothing,
    ))
    # Rest of comment that addresses Corset must follow `OPT_OUT_GRAMMAR`.
    occursin(ADDRESSED, comment) || return nothing
    parsed = match(OPT_OUT_GRAMMAR, comment)
    isnothing(parsed) && return CommentProblem((
        bytes=bytes,
        kind=:malformed,
        message="malformed opt-out comment",
        why="Corset cannot tell which rule comment allows",
        fix="write `# corset: allow <rule> -- <reason>`",
        rules=nothing,
    ))
    isempty(strip(something(parsed[:reason], ""))) && return CommentProblem((
        bytes=bytes,
        kind=:no_reason,
        message="opt-out gives no reason",
        why="reason tells later readers why finding does not apply",
        fix="add reason after `--`",
        rules=nothing,
    ))
    rules = Symbol.(split(parsed[:rules], r"\s*,\s*"))
    code = something(layout)
    if parsed[:form] == "allow-file"
        holds_code(code, 1:(first(bytes) - 1)) && return CommentProblem((
            bytes=bytes,
            kind=:late_file,
            message="`allow-file` after code",
            why="file-wide opt-out must open file, so reader sees it first",
            fix="move comment above first code line",
            rules=rules,
        ))
        return OptOut(rules, bytes, 1:ncodeunits(text))
    end
    line = line_bytes(text, first(bytes))
    trailing = holds_code(code, first(line):(first(bytes) - 1))
    return OptOut(rules, bytes, trailing ? line : next_statement(code, last(bytes)))
end

"""
Read Corset comments in source order. Use `forms` and `leaves` to build layout for files with Corset comments.
"""
function opt_out_reads(
    text::AbstractString,
    comments::AbstractVector{<:AbstractUnitRange{<:Integer}},
    forms::AbstractDict{Kind,<:AbstractVector{<:JuliaSyntax.AbstractSyntaxNode}},
    leaves::AbstractDict{Kind,<:AbstractVector{<:JuliaSyntax.AbstractSyntaxNode}},
)::Vector{<:Union{OptOut,CommentProblem}}
    source = String(text)
    addressed = any(bytes -> occursin(ADDRESSED, opt_out_text(source, bytes)), comments)
    layout = addressed ? CodeLayout(source, comments, forms, leaves) : nothing
    reads = Union{PlainOptOut,CommentProblem}[]
    for bytes in comments
        read = read_opt_out(layout, source, bytes)
        isnothing(read) || push!(reads, read)
    end
    return reads
end
