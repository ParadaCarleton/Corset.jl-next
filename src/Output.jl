"""Machine-readable reports: Corset JSON and SARIF 2.1.0. Columns count code points; byte offsets are exact."""
module Output

using ..Facts: Finding, Label, Fix
using ..Config: Level
using ..Rules: REGISTRY
using ..Engine: Diagnostic, Report
using ..Render: line_column
using ..Baseline: Baseline, record

"""Report format version of Corset JSON."""
const JSON_VERSION = 1

"""Location of `label` as plain data: file, start and end positions (end exclusive), bytes, precision and text."""
function label_data(report::Report, label::Label, primary::Bool)::Dict{String,Any}
    span = label.span
    line, column = line_column(report, span.file, span.first_byte)
    end_line, end_column = line_column(report, span.file, span.last_byte + 1)
    return record(
        "file" => relpath(span.file, report.root),
        "line" => line,
        "column" => column,
        "end_line" => end_line,
        "end_column" => end_column,
        "first_byte" => span.first_byte,
        "last_byte" => span.last_byte,
        "precision" => string(span.precision),
        "text" => label.text,
        "primary" => primary,
    )
end

"""Fix of finding as plain data; `nothing` without fix."""
fix_data(report::Report, fix::Union{Nothing,Fix})::Union{Nothing,Dict{String,Any}} =
    isnothing(fix) ? nothing :
    record(
        "text" => fix.text,
        "tier" => string(fix.tier),
        "edits" => [
            record(
                "file" => relpath(edit.span.file, report.root),
                "first_byte" => edit.span.first_byte,
                "last_byte" => edit.span.last_byte,
                "replacement" => edit.replacement,
            ) for edit in fix.edits
        ],
    )

"""Corset JSON report: one entry per diagnostic, baselined count and stale baseline entries."""
function json_report(report::Report)::Dict{String,Any}
    diagnostics = map(report.diagnostics) do diagnostic
        finding = diagnostic.finding
        return record(
            "rule" => string(finding.rule),
            "kind" => string(finding.kind),
            "level" => string(diagnostic.level),
            "level_source" => diagnostic.source,
            "confidence" => string(finding.confidence),
            "message" => finding.message,
            "why" => finding.why,
            "labels" => [
                label_data(report, finding.primary, true);
                [label_data(report, cause, false) for cause in finding.causes]
            ],
            "fix" => fix_data(report, finding.fix),
        )
    end
    stale = [
        record("rule" => key.rule, "file" => key.file, "definition" => key.definition) for
        key in report.stale
    ]
    blind_spots = map(report.blind_spots) do spot
        location = filter(
            pair -> first(pair) ∉ ("text", "primary"),
            label_data(report, Label(spot.span, spot.cause), true),
        )
        return merge(location, record("cause" => spot.cause))
    end
    coverage = record("files" => report.analyzed, "blind_spots" => blind_spots)
    return record(
        "version" => JSON_VERSION,
        "diagnostics" => diagnostics,
        "baselined" => report.baselined,
        "stale" => stale,
        "coverage" => coverage,
    )
end

"""SARIF physical location of `label`."""
function sarif_location(report::Report, label::Label)::Dict{String,Any}
    data = label_data(report, label, true)
    region = record(
        "startLine" => data["line"],
        "startColumn" => data["column"],
        "endLine" => data["end_line"],
        "endColumn" => data["end_column"],
        "byteOffset" => label.span.first_byte - 1,
        "byteLength" => label.span.last_byte - label.span.first_byte + 1,
    )
    return record(
        "physicalLocation" =>
            record("artifactLocation" => record("uri" => data["file"]), "region" => region),
    )
end

"""SARIF fixes of `finding`: one artifact change per edited file."""
function sarif_fixes(report::Report, finding::Finding)::Vector{Dict{String,Any}}
    (isnothing(finding.fix) || isempty(finding.fix.edits)) && return Dict{String,Any}[]
    files = unique(edit.span.file for edit in finding.fix.edits)
    changes = map(files) do file
        replacements = [
            record(
                "deletedRegion" => record(
                    "byteOffset" => edit.span.first_byte - 1,
                    "byteLength" => edit.span.last_byte - edit.span.first_byte + 1,
                ),
                "insertedContent" => record("text" => edit.replacement),
            ) for edit in finding.fix.edits if edit.span.file == file
        ]
        return record(
            "artifactLocation" => record("uri" => relpath(file, report.root)),
            "replacements" => replacements,
        )
    end
    return [
        record(
            "description" => record("text" => finding.fix.text),
            "artifactChanges" => changes,
        ),
    ]
end

"""SARIF result for `diagnostic`."""
function sarif_result(report::Report, diagnostic::Diagnostic)::Dict{String,Any}
    finding = diagnostic.finding
    # Typed comprehensions: untyped one infers element type through `iterate` with unknown state, which packages invalidate.
    related = Dict{String,Any}[
        merge(
            sarif_location(report, cause),
            record("id" => index, "message" => record("text" => cause.text)),
        ) for (index, cause) in enumerate(finding.causes)
    ]
    return record(
        "ruleId" => string(finding.rule),
        "level" => diagnostic.level == Level.deny ? "error" : "warning",
        "message" => record("text" => "$(finding.message): $(finding.why)"),
        "locations" => [sarif_location(report, finding.primary)],
        "relatedLocations" => related,
        "fixes" => sarif_fixes(report, finding),
    )
end

"""SARIF result for baseline entry no finding matches."""
stale_result(key::Baseline.Key)::Dict{String,Any} = record(
    "ruleId" => "baseline",
    "level" => "error",
    "message" => record(
        "text" => "baseline entry for `$(key.rule)` in $(key.file) matches no finding; run `corset baseline`",
    ),
    "locations" => [
        record(
            "physicalLocation" =>
                record("artifactLocation" => record("uri" => Baseline.FILE)),
        ),
    ],
)

"""SARIF 2.1.0 log of `report`, produced by Corset `version`."""
function sarif_report(report::Report, version::String)::Dict{String,Any}
    groups = Dict(string(entry.name) => string(entry.group) for entry in REGISTRY)
    names = sort!(
        unique(
            [
                [string(diagnostic.finding.rule) for diagnostic in report.diagnostics];
                isempty(report.stale) ? String[] : ["baseline"]
            ],
        ),
    )
    rules = [
        record(
            "id" => name,
            "properties" => record("group" => get(groups, name, "correctness")),
        ) for name in names
    ]
    driver = record(
        "name" => "Corset",
        "informationUri" => "https://github.com/ParadaCarleton/Corset.jl-next",
        "version" => version,
        "rules" => rules,
    )
    results = [
        Dict{String,Any}[
            sarif_result(report, diagnostic) for diagnostic in report.diagnostics
        ];
        Dict{String,Any}[stale_result(key) for key in report.stale]
    ]
    notifications = [
        record(
            "level" => "note",
            "message" => record("text" => "skipped: $(spot.cause)"),
            "locations" => [sarif_location(report, Label(spot.span, spot.cause))],
        ) for spot in report.blind_spots
    ]
    invocation = record(
        "executionSuccessful" => true, "toolExecutionNotifications" => notifications
    )
    run = record(
        "tool" => record("driver" => driver),
        "columnKind" => "unicodeCodePoints",
        "results" => results,
        "invocations" => [invocation],
    )
    return record(
        "\$schema" => "https://json.schemastore.org/sarif-2.1.0.json",
        "version" => "2.1.0",
        "runs" => [run],
    )
end

end
