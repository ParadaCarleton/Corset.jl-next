"""Render diagnostics as Rust-style text messages."""
module Render

using ErrorTypes: iter
using ..Facts: Span, Precision, Confidence, BlindSpot
using ..Config: Level
using ..Engine: Diagnostic, Report
using ..Rules: REGISTRY
using ..Baseline: Baseline

"""Header word for `level`, as in rustc."""
const HEADER = Dict(Level.deny => "error", Level.warn => "warning")

"""Line and code-point column of byte `byte` in source `file` of `report`; `byte` may sit one past end."""
function line_column(report::Report, file::AbstractString, byte::Integer)::Tuple{Int,Int}
    text, starts = report.sources[file], report.starts[file]
    line = searchsortedlast(starts, byte)
    return line, length(text, starts[line], prevind(text, byte)) + 1
end

"""Text of line `line` without its newline."""
function line_text(
    text::AbstractString, starts::AbstractVector{<:Integer}, line::Integer
)::String
    # Index into `starts` is line number.
    Base.require_one_based_indexing(starts)
    stop = line < lastindex(starts) ? starts[line + 1] - 2 : ncodeunits(text)
    return replace(
        chopsuffix(text[starts[line]:thisind(text, max(stop, starts[line] - 1))], "\r"),
        '\t' => TAB,
    )
end

"""Display width of `text` between byte `first` and byte `stop`, inclusive."""
width_between(text::String, first::Integer, stop::Integer)::Int =
    stop < first ? 0 : textwidth(replace(text[first:thisind(text, stop)], '\t' => TAB))

"""Tab stop used for source lines; renderer expands tabs so underlines align."""
const TAB = "    "

"""1-based display column of byte `byte` on line that starts at byte `line_start`."""
column(text::String, line_start::Integer, byte::Integer)::Int =
    width_between(text, line_start, byte - 1) + 1

"""Line, column and underline width of `span`; multi-line span underlines to end of first line."""
function placement(
    text::AbstractString, starts::AbstractVector{<:Integer}, span::Span
)::Tuple{Int,Int,Int}
    # Index into `starts` is line number.
    Base.require_one_based_indexing(starts)
    line = searchsortedlast(starts, span.first_byte)
    content = line_text(text, starts, line)
    if span.precision == Precision.line
        indent = length(content) - length(lstrip(content))
        return line, indent + 1, max(textwidth(strip(content)), 1)
    end
    line_end = starts[line] + ncodeunits(content) - 1
    first_col = column(text, starts[line], span.first_byte)
    return line,
    first_col,
    max(width_between(text, span.first_byte, min(span.last_byte, line_end)), 1)
end

"""Write source lines that `marked` entries (line, column, width, marker, label) point at, each followed by its markers."""
function write_lines(
    io::IO,
    text::AbstractString,
    starts::AbstractVector{<:Integer},
    marked::AbstractVector,
    gutter::String,
)::Nothing
    previous = 0
    for line in sort!(unique(first.(marked)))
        if previous > 0 && line - previous == 2
            println(
                io, lpad(line - 1, length(gutter)), " | ", line_text(text, starts, line - 1)
            )
        elseif previous > 0 && line - previous > 2
            println(io, "...")
        end
        println(io, lpad(line, length(gutter)), " | ", line_text(text, starts, line))
        for (_, col, width, marker, label) in
            sort!(filter(entry -> entry[1] == line, marked); by=entry -> entry[2])
            println(
                io, rstrip(string(gutter, " | ", " "^(col - 1), marker^width, " ", label))
            )
        end
        previous = line
    end
    return nothing
end

"""
Path of `file` as text output prints it: relative to package `root` inside it, else absolute with home as `~`, so
dependency file reads from any folder.
"""
function shown_path(file::AbstractString, root::AbstractString)::String
    relative = relpath(file, root)
    return first(splitpath(relative)) == ".." ?
           Base.Filesystem.contractuser(abspath(file)) : relative
end

"""
Write `diagnostic` to `io` with source text of `report` by path; paths print as `shown_path` gives from report root.
Primary file comes first (`-->`); labels in other files follow, one snippet per file (`:::`), as in rustc.
`note` adds lines saying where level was set and how to opt out.
"""
function render(io::IO, diagnostic::Diagnostic, report::Report, note::Bool)::Nothing
    sources, starts, root = report.sources, report.starts, report.root
    finding = diagnostic.finding
    labels = [(finding.primary, '^'); [(cause, '-') for cause in finding.causes]]
    files = unique(label.span.file for (label, _) in labels)
    marked = Dict(
        file => [
            (placement(sources[file], starts[file], label.span)..., marker, label.text)
            for (label, marker) in labels if label.span.file == file
        ] for file in files
    )
    gutter =
        " "^maximum(
            ndigits(first(entry)) for entries in values(marked) for entry in entries
        )
    println(io, HEADER[diagnostic.level], "[", finding.rule, "]: ", finding.message)
    for (index, file) in enumerate(files)
        line, col = marked[file][1][1], marked[file][1][2]
        println(
            io,
            gutter,
            index == 1 ? "--> " : "::: ",
            shown_path(file, root),
            ":",
            line,
            ":",
            col,
        )
        println(io, gutter, " |")
        write_lines(io, sources[file], starts[file], marked[file], gutter)
        println(io, gutter, " |")
    end
    println(io, gutter, " = why: ", finding.why)
    finding.confidence == Confidence.possible &&
        println(io, gutter, " = confidence: possible")
    for fix in iter(finding.fix)
        println(io, gutter, " = fix: ", fix.text, "   [", fix.tier, "]")
    end
    println(io, gutter, " = docs: corset explain ", finding.rule)
    note && println(io, gutter, " = note: ", diagnostic.level, " from ", diagnostic.source)
    # Opt-outs cover registry rules only; always-on checks (opt-out, parse-error) have none.
    note &&
        any(rule -> rule.name == finding.rule, REGISTRY) &&
        println(
            io,
            gutter,
            " = note: opt out with `# corset: allow ",
            finding.rule,
            " -- <reason>`",
        )
    return nothing
end

"""Write every diagnostic of `report`, blank line after each; level note appears once per rule."""
function render_all(io::IO, report::Report)::Nothing
    noted = Set{Symbol}()
    for diagnostic in report.diagnostics
        render(io, diagnostic, report, diagnostic.finding.rule ∉ noted)
        push!(noted, diagnostic.finding.rule)
        println(io)
    end
    isempty(report.stale) || render_stale(io, report.stale)
    return nothing
end

"""Write closing line: counts of errors, warnings and baselined findings."""
function render_summary(io::IO, report::Report)::Nothing
    errors =
        count(diagnostic -> diagnostic.level == Level.deny, report.diagnostics) +
        length(report.stale)
    warnings = count(diagnostic -> diagnostic.level == Level.warn, report.diagnostics)
    println(
        io,
        "corset: ",
        errors,
        errors == 1 ? " error, " : " errors, ",
        warnings,
        warnings == 1 ? " warning, " : " warnings, ",
        report.baselined,
        " baselined",
    )
    return nothing
end

"""Blind spots coverage line lists per cause; JSON and SARIF reports list each one."""
const LISTED = 3

"""Write coverage line: analyzed file count and blind spots by cause, then first `LISTED` blind spots of each cause."""
function render_coverage(io::IO, report::Report)::Nothing
    files = report.analyzed
    print(io, "coverage: analyzed ", files, files == 1 ? " file" : " files")
    by_cause = Dict{String,Vector{BlindSpot{String}}}()
    foreach(
        spot -> push!(get!(Vector{BlindSpot{String}}, by_cause, spot.cause), spot),
        report.blind_spots,
    )
    causes = sort!(collect(keys(by_cause)))
    # Count follows cause, so verb phrase reads right in singular and plural.
    isempty(causes) || print(
        io,
        "; skipped ",
        length(report.blind_spots),
        " (",
        join(("$cause: $(length(by_cause[cause]))" for cause in causes), ", "),
        ")",
    )
    println(io)
    for cause in causes
        spots = by_cause[cause]
        for spot in first(spots, LISTED)
            line, column = line_column(report, spot.span.file, spot.span.first_byte)
            println(
                io,
                "  - ",
                shown_path(spot.span.file, report.root),
                ":",
                line,
                ":",
                column,
                ": ",
                cause,
            )
        end
        length(spots) > LISTED &&
            println(io, "  - ", length(spots) - LISTED, " more: ", cause)
    end
    return nothing
end

"""Write message for baseline entries no finding matches."""
function render_stale(io::IO, stale::AbstractVector{<:Baseline.Key})::Nothing
    println(
        io,
        "error[baseline]: ",
        length(stale),
        " baseline ",
        length(stale) == 1 ? "entry matches" : "entries match",
        " no finding",
    )
    foreach(
        key -> println(
            io,
            "  - `",
            key.rule,
            "` in ",
            key.file,
            isempty(key.definition) ? "" : " ($(key.definition))",
        ),
        stale,
    )
    println(io, "  = why: stale entry would hide later finding with same key")
    println(io, "  = fix: run `corset baseline` to rewrite baseline")
    println(io)
    return nothing
end

end
