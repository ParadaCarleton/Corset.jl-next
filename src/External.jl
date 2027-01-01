"""
`external` stage: run external checks on loaded package; keep their output as facts.

`Test.detect_ambiguities` runs on package modules, as Aqua.jl does. Pair with method outside package methods
(other module, generated method, file outside analyzed files) drops.
Aqua.jl offers piracy check only as `@test`, so stage calls internal `Aqua.Piracy.is_pirate`; compat pins minor version.
ExplicitImports.jl reports non-public qualified accesses and imports, names bare `using` brings, and uses of explicitly
imported names; access inside package passes. One ExplicitImports.jl parse serves every check. It logs warning where
it skips code (`include` it cannot follow, file it cannot parse); each becomes blind spot (`skip_spot`).
"""
module External

using ConcreteStructs: @concrete
using ..Facts:
    ExternalFacts,
    PackageFacts,
    MethodSite,
    InternalAccess,
    PlainInternalAccess,
    BareUsing,
    PlainBareUsing,
    ExplicitImport,
    PlainExplicitImport,
    SyntaxFile,
    SyntaxNode,
    Span,
    Precision,
    BlindSpot
using ..Facts:
    signature_text,
    children_of,
    descendants,
    forms,
    kind_name,
    line_starts,
    span,
    call_head,
    include_target
using Aqua: Aqua
using ExplicitImports: ExplicitImports
using Logging: AbstractLogger, Warn, current_logger, handle_message, with_logger
using Test: Test, LogRecord, TestLogger

"""Source order of method site: file, first byte, then signature text for sites on one line."""
source_order(site::MethodSite)::Tuple{String,Int,String} =
    (site.span.file, site.span.first_byte, signature_text(site.method))

"""
Pairs of `package` method sites `Test.detect_ambiguities` reports: earlier site first, pairs sorted by later site.
It returns pair of methods on one line in both orders; each pair keeps one entry.
"""
function ambiguities(package::PackageFacts)::Vector{<:Tuple{MethodSite,MethodSite}}
    Site = eltype(package.methods)
    sites = IdDict{Method,Site}(site.method => site for site in package.methods)
    found = Tuple{Site,Site}[]
    for (one, other) in Test.detect_ambiguities(package.modules...)
        haskey(sites, one) && haskey(sites, other) || continue
        earlier, later = sort([sites[one], sites[other]]; by=source_order)
        push!(found, (earlier, later))
    end
    return sort!(
        unique!(found); by=pair -> (source_order(last(pair)), source_order(first(pair)))
    )
end

"""Types and functions package `modules` define, by binding; Aqua.jl gives each extension own package id, so extensions need list."""
function owned(modules::AbstractVector{Module})::Vector{Union{Function,Type}}
    package, found = Set(modules), Union{Function,Type}[]
    for mod in modules, name in names(mod; all=true)
        isdefined(mod, name) || continue
        binding = getglobal(mod, name)
        # `Union` alias has no parent module; Aqua.jl reads union members one by one.
        definition = binding isa Function || Base.unwrap_unionall(binding) isa DataType
        definition && parentmodule(binding) in package && push!(found, binding)
    end
    return found
end

"""Sites of `package` methods Aqua.jl calls type piracy: package owns neither function nor any argument type."""
function piracies(package::PackageFacts)::Vector{<:MethodSite}
    own = owned(package.modules)
    # Barrier: package that loads later can invalidate Aqua.jl internals (`promote_rule`) and their callers.
    return filter(
        site -> Base.inferencebarrier(Aqua.Piracy.is_pirate)(
            site.method; treat_as_own=own
        )::Bool,
        package.methods,
    )
end

"""Comment line that makes ExplicitImports.jl drop it and later lines, up to `EXPLICIT_ON` line, before it parses file."""
const EXPLICIT_OFF = "#! explicit-imports: off"

"""Comment line that ends lines ExplicitImports.jl drops (`EXPLICIT_OFF`); it keeps this line."""
const EXPLICIT_ON = "#! explicit-imports: on"

"""Whether ExplicitImports.jl keeps line `source`, from whether it keeps line before (`on`); it matches marker text."""
marker_state(on::Bool, source::AbstractString)::Bool =
    strip(source) == EXPLICIT_OFF ? false : strip(source) == EXPLICIT_ON || on

"""Source line of each line ExplicitImports.jl numbers in `text`, in order (`marker_state`)."""
kept_lines(text::String)::Vector{Int} =
    findall(accumulate(marker_state, eachline(IOBuffer(text)); init=true))

"""
Analyzed files by path, and source line of each line ExplicitImports.jl numbers (`kept_lines`) for each file that holds
`EXPLICIT_OFF`, in strings too. Construction scans each text once; other files keep their numbering.
"""
@concrete struct ImportFiles
    files <: AbstractDict{<:AbstractString,<:SyntaxFile}
    lines <: AbstractDict{<:AbstractString,<:AbstractVector{<:Integer}}
end

"""`ImportFiles` of analyzed `files`."""
ImportFiles(files::AbstractVector{<:SyntaxFile})::ImportFiles = ImportFiles(
    Dict{String,eltype(files)}(file.path => file for file in files),
    Dict{String,Vector{Int}}(
        file.path => kept_lines(file.text) for
        file in files if occursin(EXPLICIT_OFF, file.text)
    ),
)

"""Source line of line `line` that ExplicitImports.jl names in analyzed file `path`."""
source_line(files::ImportFiles, path::AbstractString, line::Integer)::Int =
    haskey(files.lines, path) ? files.lines[path][line] : line

"""
Span of `name` at ExplicitImports.jl `location` (`path:line:column`; column counts characters) in `files` by path.
Macro call location points after `@`, and `var"@name"` at `@`; string macro `@r_str` written `r"…"` gets span of
prefix `r`. `nothing` outside analyzed files; location away from name throws.
"""
function location_span(
    location::AbstractString, name::AbstractString, files::ImportFiles
)::Union{Nothing,Span}
    # Concrete text: parts of abstract string make each `parse` invalidate with packages that add number types.
    path, line, column = rsplit(String(location)::String, ':'; limit=3)
    file = get(files.files, path, nothing)
    isnothing(file) && return nothing
    start = nextind(
        file.text,
        file.starts[source_line(files, path, parse(Int, line))] - 1,
        parse(Int, column),
    )
    text = SubString(file.text, start)
    written = if !startswith(name, '@') || startswith(text, name)
        name
    elseif startswith(text, SubString(name, 2))
        start -= 1
        name
    else
        replace(name[2:end], r"_(str|cmd)$" => "")
    end
    startswith(SubString(file.text, start), written) ||
        error("ExplicitImports.jl location $location does not point at `$name`")
    return Span(path, start, start + ncodeunits(written) - 1, Precision.exact)
end

"""`accesses` in source order, each chain merged: segment that follows `.` right after earlier segment joins it."""
function merged(
    accesses::AbstractVector{<:InternalAccess}, files::ImportFiles
)::Vector{<:InternalAccess}
    found = PlainInternalAccess[]
    for access in sort(accesses; by=access -> (access.span.file, access.span.first_byte))
        previous = isempty(found) ? nothing : last(found)
        # Condition in `if` keeps narrowing of `previous`; stored in variable, it would drop it.
        if !isnothing(previous) &&
            previous.span.file == access.span.file &&
            SubString(
                files.files[access.span.file].text,
                previous.span.last_byte + 1,
                access.span.first_byte - 1,
            ) == "."
            span = Span(
                access.span.file,
                previous.span.first_byte,
                access.span.last_byte,
                Precision.exact,
            )
            found[end] = InternalAccess(
                previous.owner, "$(previous.name).$(access.name)", span, previous.imported
            )
        else
            push!(found, access)
        end
    end
    return found
end

"""
ExplicitImports.jl parse of module file, by path, as its private `file_analysis` keyword takes it. Each call that takes
it adds parse of each submodule file it lacks (`fill_cache!`).
"""
const Analyses = Dict{String,ExplicitImports.FileAnalysis}

"""Wide form of `Analyses` for argument annotations."""
const AbstractAnalyses = AbstractDict{<:AbstractString,ExplicitImports.FileAnalysis}

"""
Accesses of package with module file `entry` to names other modules neither export nor declare `public`, in analyzed
`files`. Module that ExplicitImports.jl cannot analyze fully (dynamic `include`, module macro writes) gives no import rows.
"""
function internal_accesses!(
    analyses::AbstractAnalyses,
    package::PackageFacts,
    entry::AbstractString,
    files::ImportFiles,
)::Vector{InternalAccess}
    root = first(package.modules)
    # Extension reaching parent package is access to own package.
    own = Set{Module}(package.modules)
    found = PlainInternalAccess[]
    # Barriers: ExplicitImports.jl code calls methods that packages add (`*` on `Any`), so its invalidation stays out of
    # Corset callers.
    qualified_accesses!(
        found,
        Base.inferencebarrier(ExplicitImports.improper_qualified_accesses)(
            root, entry; file_analysis=analyses
        ),
        own,
        files,
    )
    explicit_accesses!(
        found,
        Base.inferencebarrier(ExplicitImports.improper_explicit_imports)(
            root, entry; file_analysis=analyses
        ),
        files,
    )
    return merged(found, files)
end

"""
Push accesses to internal names onto `found` from `qualified`, ExplicitImports.jl rows of qualified accesses by module.
Access from `own` module or of module to itself passes.
"""
function qualified_accesses!(
    found::AbstractVector{<:InternalAccess},
    qualified::AbstractVector{<:Pair{Module}},
    own::AbstractSet{Module},
    files::ImportFiles,
)::Nothing
    for (_, rows) in qualified, row in rows
        span = location_span(row.location, string(row.name), files)
        row.self_qualified ||
            row.accessing_from in own ||
            isnothing(span) ||
            push!(
                found,
                InternalAccess(
                    row.accessing_from::Module, string(row.name)::String, span, false
                ),
            )
    end
    return nothing
end

"""Push accesses to internal names onto `found` from `explicit`, ExplicitImports.jl rows of explicit imports by module."""
function explicit_accesses!(
    found::AbstractVector{<:InternalAccess},
    explicit::AbstractVector{<:Pair{Module}},
    files::ImportFiles,
)::Nothing
    for (_, rows) in explicit, row in something(rows, ())
        span = location_span(row.location, string(row.name), files)
        row.public_import ||
            isnothing(span) ||
            push!(
                found,
                InternalAccess(
                    row.importing_from::Module, string(row.name)::String, span, true
                ),
            )
    end
    return nothing
end

"""
`importpath` of bare `using` that brings `exporter` into module `mod`, in analyzed `files` by path; first in row order.
ExplicitImports.jl `analysis` names module of each statement by full path, through `include` and nested modules.
"""
function bare_statement(
    mod::Module,
    exporter::Module,
    analysis::ExplicitImports.FileAnalysis,
    files::ImportFiles,
)::Union{Nothing,Tuple{SyntaxFile,SyntaxNode}}
    module_path = ExplicitImports.module_path(mod)
    for row in analysis.per_usage_info
        # ExplicitImports.jl calls last module of `using X` path `:plain_import`; `import X as Y` gets it too.
        row.import_type === :plain_import &&
        row.name === nameof(exporter) &&
        row.module_path == module_path || continue
        name = location_span(row.location, string(row.name), files)
        isnothing(name) && continue
        file = files.files[name.file]
        statement = statement_of(file, name)
        kind_name(statement) == "using" || continue
        return file,
        only(
            path for path in children_of(statement) if
            span(file, path).first_byte <= name.first_byte <= span(file, path).last_byte
        )
    end
    return nothing
end

"""ExplicitImports.jl locations of global uses of each name, by module path (innermost first) and name."""
const Uses = Dict{Tuple{Vector{Symbol},Symbol},Vector{String}}

"""Wide form of `Uses` for argument annotations."""
const AbstractUses = AbstractDict{
    <:Tuple{AbstractVector{Symbol},Symbol},<:AbstractVector{<:AbstractString}
}

"""
Unqualified global uses ExplicitImports.jl `analysis` finds, in row order. First use of name in scope decides whether
name is global there; later uses in scope follow it.
"""
function global_uses(analysis::ExplicitImports.FileAnalysis)::Uses
    rows = analysis.per_usage_info
    global_in = Set(
        (row.name, map(objectid, row.scope_path)) for
        row in rows if row.external_global_name === true
    )
    uses = Uses()
    for row in rows
        row.import_type == :not_import && isnothing(row.qualified_by) || continue
        # ExplicitImports.jl marks named-tuple key or field name after global use as later use; neither reads name.
        !row.kwarg_name &&
        !row.struct_field_name &&
        (row.name, map(objectid, row.scope_path)) in global_in || continue
        push!(get!(uses, (row.module_path, row.name), String[]), row.location)
    end
    return uses
end

"""Spans of global uses of `names` in module at `path`; `nothing` marks use outside analyzed `files`."""
located(
    uses::AbstractUses,
    path::AbstractVector{Symbol},
    names::AbstractVector{Symbol},
    files::ImportFiles,
)::Vector{Tuple{Symbol,Union{Nothing,Span}}} = [
    (name, location_span(location, string(name), files)) for name in names for
    location in get(uses, (path, name), String[])
]

"""Source order of use: file, then first byte."""
use_order((_, use)::Tuple{Symbol,Span})::Tuple{String,Int} = (use.file, use.first_byte)

"""
Names modules of package with module file `entry` reach through bare `using`, one entry per statement, in source
order: ExplicitImports.jl names them and locates statement, `uses` gives first use of each. Names of `Base`, `Core` and
package pass. Statement outside analyzed `files`, and module ExplicitImports.jl cannot analyze fully, give no entry.
"""
function bare_usings!(
    analyses::Dict{<:AbstractString,ExplicitImports.FileAnalysis},
    package::PackageFacts,
    entry::AbstractString,
    files::ImportFiles,
    uses::AbstractDict{
        <:Tuple{AbstractVector{Symbol},Symbol},<:AbstractVector{<:AbstractString}
    },
)::Vector{BareUsing}
    # Barrier, as in `internal_accesses!`.
    imports = Base.inferencebarrier(ExplicitImports.explicit_imports)(
        first(package.modules), entry; file_analysis=analyses
    )
    return bare_usings_in(imports, analyses[entry], files, uses)
end

"""`bare_usings!` of `imports`, ExplicitImports.jl rows of explicit imports by module of package `analysis`."""
function bare_usings_in(
    imports::AbstractVector{<:Pair{Module}},
    analysis::ExplicitImports.FileAnalysis,
    files::ImportFiles,
    uses::AbstractDict{
        <:Tuple{AbstractVector{Symbol},Symbol},<:AbstractVector{<:AbstractString}
    },
)::Vector{<:BareUsing}
    found = PlainBareUsing[]
    for (mod, rows) in imports
        isnothing(rows) && continue
        for exporter in unique(reduce(vcat, (row.exporters for row in rows); init=Module[]))
            statement = bare_statement(mod, exporter, analysis, files)
            isnothing(statement) && continue
            # Bare `using X` binds `X` too; fix always keeps it, so it is no brought name.
            brought = sort!([
                row.name for
                row in rows if exporter in row.exporters && row.name !== nameof(exporter)
            ])
            # ExplicitImports.jl location of name is one use, picked by set order; take first in source order.
            spans = Tuple{Symbol,Span}[
                entry for
                entry in located(uses, ExplicitImports.module_path(mod), brought, files) if
                !isnothing(last(entry))
            ]
            firsts = [
                first(sort(filter(entry -> first(entry) == name, spans); by=use_order)) for
                name in unique(first.(spans))
            ]
            push!(
                found,
                BareUsing(
                    exporter, span(statement...), brought, sort!(firsts; by=use_order)
                ),
            )
        end
    end
    return sort!(
        found; by=imported -> (imported.statement.file, imported.statement.first_byte)
    )
end

"""`using` or `import` statement of `file` that holds `name`."""
statement_of(file::SyntaxFile, name::Span)::SyntaxNode = only(
    node for kind in ("using", "import") for node in forms(file, kind) if
    span(file, node).first_byte <= name.first_byte <= span(file, node).last_byte
)

"""
Explicit import statements (`using X: a`, `import X: a`, `import X`) in analyzed `files`, each with global `uses` of
names it binds in its module, in source order. Statement with `as`, statement or use outside `files`, and module
ExplicitImports.jl cannot analyze fully give no entry.
"""
function explicit_imports(
    analysis::ExplicitImports.FileAnalysis, files::ImportFiles, uses::AbstractUses
)::Vector{<:ExplicitImport}
    by_path, statements = files.files, Dict{Span,Tuple{Vector{Symbol},Vector{Symbol}}}()
    for row in analysis.per_usage_info
        row.import_type in (:import_RHS, :blanket_using) &&
        row.module_path in analysis.untainted_modules || continue
        name = location_span(row.location, string(row.name), files)
        isnothing(name) && continue
        statement = statement_of(by_path[name.file], name)
        any(node -> kind_name(node) == "as", descendants(statement)) && continue
        push!(
            last(
                get!(
                    statements,
                    span(by_path[name.file], statement),
                    (row.module_path, Symbol[]),
                ),
            ),
            row.name,
        )
    end
    found = PlainExplicitImport[]
    for (statement, (module_path, names)) in statements
        spans = located(uses, module_path, names, files)
        # Use outside analyzed files (`corset check src/one.jl`) would make import look unused or misplaced.
        any(isnothing ∘ last, spans) && continue
        push!(
            found,
            ExplicitImport(
                statement,
                names,
                sort!(Tuple{Symbol,Span}[entry for entry in spans]; by=use_order),
            ),
        )
    end
    return sort!(
        found; by=imported -> (imported.statement.file, imported.statement.first_byte)
    )
end

"""Cause of blind spot where ExplicitImports.jl skips code; import rules skip module that holds it."""
const IMPORT_SKIP = "import rules skip module"

"""Whether log `record` comes from ExplicitImports.jl: it logs warning where it skips code."""
skip_record(record::LogRecord)::Bool =
    Base.moduleroot(record._module::Module) === ExplicitImports

"""Span of line ExplicitImports.jl names `line` in file `path`: analyzed `files` (`source_line`), else disk text."""
function line_span(path::String, line::Integer, files::ImportFiles)::Span
    analyzed = haskey(files.files, path)
    text = analyzed ? files.files[path].text : read(path, String)
    start =
        analyzed ? files.files[path].starts[source_line(files, path, line)] :
        line_starts(text)[kept_lines(text)[line]]
    return Span(path, start, start, Precision.line)
end

"""
Span of first `include` call in analyzed `files`, path order, that loads file `target`; branch Julia skips counts, as
ExplicitImports.jl parses it. `nothing` when none does.
"""
function include_site(target::AbstractString, files::ImportFiles)::Union{Nothing,Span}
    for path in sort!(collect(keys(files.files))), call in forms(files.files[path], "call")
        call_head(call) == "include" &&
            include_target(files.files[path], call) == target &&
            return span(files.files[path], call)
    end
    return nothing
end

"""
Blind spot of ExplicitImports.jl warning `record` (`skip_record`): line of `include` its message names
(`path:line:column`), else `include` of file its `file` keyword names (parse failure), else `entry`. File it cannot
parse may be unreadable, so spot stays out of it.
"""
function skip_spot(record::LogRecord, entry::String, files::ImportFiles)::BlindSpot
    # Barrier: record fields are `Any`; inferred calls on them would let loaded package methods invalidate this one.
    named = match(
        r" at (.+):(\d+):\d+[; ]", Base.inferencebarrier(string)(record.message)::String
    )
    isnothing(named) || return BlindSpot(
        IMPORT_SKIP,
        line_span(normpath(something(named[1])), parse(Int, something(named[2])), files),
    )
    failed = Base.inferencebarrier(get)(record.kwargs, :file, nothing)
    site =
        isnothing(failed) ? nothing :
        include_site(normpath(Base.inferencebarrier(string)(failed)::String), files)
    return BlindSpot(IMPORT_SKIP, something(site, Span(entry, 1, 1, Precision.line)))
end

"""
Blind spots of ExplicitImports.jl warnings in `records` (`skip_spot`) of package with module file `entry` and
analyzed `files`; `logger` gets every other record.
"""
function import_spots!(
    logger::AbstractLogger,
    records::AbstractVector{LogRecord},
    entry::String,
    files::ImportFiles,
)::Vector{BlindSpot{String}}
    for record in Iterators.filter(!skip_record, records)
        # Barrier: untyped record fields reach `convert` methods that later packages add.
        Base.inferencebarrier(handle_message)(
            logger,
            record.level,
            record.message,
            record._module,
            record.group,
            record.id,
            record.file,
            record.line;
            record.kwargs...,
        )
    end
    return unique!([
        skip_spot(record, entry, files) for record in records if skip_record(record)
    ])
end

"""External facts of loaded `package` with module file `entry` and analyzed `files`."""
function external_facts(
    package::PackageFacts, entry::String, files::AbstractVector{<:SyntaxFile}
)::ExternalFacts
    # ExplicitImports.jl warnings become blind spots; record of other module passes on.
    outer, captured = current_logger(), TestLogger(; min_level=Warn)
    imported = ImportFiles(files)
    internal, bare, explicit = with_logger(
        () -> import_facts(package, entry, imported), captured
    )
    return ExternalFacts(
        ambiguities(package),
        piracies(package),
        internal,
        bare,
        explicit,
        import_spots!(outer, captured.logs, entry, imported),
    )
end

"""Internal accesses, bare `using` statements and explicit imports of `external_facts`."""
function import_facts(
    package::PackageFacts, entry::AbstractString, files::ImportFiles
)::Tuple{Vector{InternalAccess},Vector{BareUsing},Vector{ExplicitImport}}
    # Barrier, as in `internal_accesses!`.
    analyses = Analyses(
        entry => Base.inferencebarrier(ExplicitImports.get_names_used)(
            entry
        )::ExplicitImports.FileAnalysis,
    )
    uses = global_uses(analyses[entry])
    internal = internal_accesses!(analyses, package, entry, files)
    bare = bare_usings!(analyses, package, entry, files, uses)
    return internal, bare, explicit_imports(analyses[entry], files, uses)
end

end
