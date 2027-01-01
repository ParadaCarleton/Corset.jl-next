"""Discover files, build facts, run registered rules; apply opt-outs, levels, confidence setting and baseline."""
module Engine

using ConcreteStructs: @concrete
using ErrorTypes: Option, none, some, unwrap
using ..Facts:
    Facts,
    FactSet,
    Finding,
    PlainFinding,
    BlindSpot,
    line_starts,
    RuleEntry,
    Confidence,
    Stage,
    ProjectFacts,
    PackageFacts,
    InferenceFacts,
    EffectsFacts,
    LifecycleFacts,
    ExternalFacts,
    ExplicitImport,
    SyntaxFile,
    Span,
    Edit,
    Fix,
    PlainFix,
    Label
using ..Rules: REGISTRY, entry
using ..Rules.UnusedImport: UnusedImport
using ..Rules.MisplacedImport: MisplacedImport
using ..Config: Config, Flags, Settings, PlainSettings, Level, level_of, project_root
using ..OptOuts: OptOuts
using ..Fixes: Fixes
using ..Baseline: Baseline
using ..Discovery: Discovery
using ..Syntax: Syntax
using ..Package: Package
using ..Inference: Inference
using ..Effects: Effects
using ..Lifecycle: Lifecycle
using ..External: External
using ..Cache: Cache
using ..Timings: Sink, stage_sink, writes_to, timed, stage
using SHA: sha256
using TOML: TOML

"""Finding with level from settings. `source` says where level was set."""
@concrete struct Diagnostic
    finding <: Finding
    level::Level.T
    source <: AbstractString
end

"""`Diagnostic` with `String` texts: element type of lists."""
const PlainDiagnostic = Diagnostic{PlainFinding,String}

"""
Result of one run: diagnostics, settings, project root, source text per file and its line starts, analyzed file count,
baselined count, stale baseline keys and blind spots. Sources also hold files that labels and blind spots outside analyzed
files point at. Constructor computes line starts once per source, so positions of labels cost no scan of text.
"""
@concrete struct Report
    diagnostics <: AbstractVector{<:Diagnostic}
    settings <: Settings
    root <: AbstractString
    sources <: AbstractDict{<:AbstractString,<:AbstractString}
    starts <: AbstractDict{<:AbstractString,<:AbstractVector{<:Integer}}
    analyzed <: Integer
    baselined <: Integer
    stale <: AbstractVector{<:Baseline.Key}
    blind_spots <: AbstractVector{<:BlindSpot}
end

"""`Report` of run: names of fields hold `String`, so code that prints it compiles once."""
const PlainReport = Report{
    Vector{PlainDiagnostic},
    PlainSettings,
    String,
    Dict{String,String},
    Dict{String,Vector{Int}},
    Int,
    Int,
    Vector{Baseline.PlainKey},
    Vector{BlindSpot{String}},
}

"""Report with line starts of each of `sources`."""
function Report(
    diagnostics::AbstractVector{<:Diagnostic},
    settings::Settings,
    root::AbstractString,
    sources::AbstractDict{<:AbstractString,<:AbstractString},
    analyzed::Integer,
    baselined::Integer,
    stale::AbstractVector{<:Baseline.Key},
    blind_spots::AbstractVector{<:BlindSpot},
)::Report
    starts = Dict{String,Vector{Int}}(file => line_starts(text) for (file, text) in sources)
    return Report(
        diagnostics,
        settings,
        root,
        sources,
        starts,
        analyzed,
        baselined,
        stale,
        blind_spots,
    )
end

"""Findings of `rules` with built stages, sorted by file and position."""
function run_rules(
    facts::FactSet, rules::AbstractVector{<:RuleEntry}=REGISTRY
)::Vector{PlainFinding}
    # Accumulator keeps result type `Vector{PlainFinding}`: package that adds `convert` to array type invalidates `reduce(vcat, …)`.
    findings = PlainFinding[]
    for entry in rules
        Facts.built(facts, entry.stage) || continue
        append!(findings, entry.run(facts))
    end
    return sort!(
        findings;
        by=finding ->
            (finding.primary.span.file, finding.primary.span.first_byte, finding.rule),
    )
end

"""Diagnostics for `findings` under `settings`: drops `allow` findings and findings below confidence setting."""
function diagnostics(
    findings::AbstractVector{<:Finding}, settings::Settings
)::Vector{PlainDiagnostic}
    reported = PlainDiagnostic[]
    for finding in findings
        settings.confidence == Confidence.definite &&
            finding.confidence == Confidence.possible &&
            continue
        level, source = level_of(settings, entry(finding.rule))
        level == Level.allow || push!(reported, Diagnostic(finding, level, source))
    end
    return reported
end

"""`leveled` with repairs of each fix joined to its edits (`Fixes.repaired`), as fix run at tier of `settings` applies them."""
function repaired(
    leveled::Vector{<:Diagnostic}, settings::Settings
)::Vector{PlainDiagnostic}
    findings = Fixes.repaired(
        PlainFinding[diagnostic.finding for diagnostic in leveled], settings.tier
    )
    return [
        Diagnostic(finding, diagnostic.level, diagnostic.source) for
        (finding, diagnostic) in zip(findings, leveled)
    ]
end

"""Whether text of `edit` names `name` bare: outside dotted names, as code that uses import of `name` does."""
names_bare(edit::Edit, name::Symbol)::Bool =
    occursin(Regex("(?<![\\w!.])\\Q$name\\E(?![\\w!])"), edit.replacement)

"""Whether `edit` drops `use` of imported `name`: edit covers use, and its text does not name `name` bare."""
function drops_use(edit::Edit, name::Symbol, use::Span)::Bool
    covers =
        edit.span.file == use.file &&
        edit.span.first_byte <= use.first_byte &&
        use.last_byte <= edit.span.last_byte
    return covers && !names_bare(edit, name)
end

"""Applicable edits in module of import (`scoped`), and edits Corset cannot place in any module (`uncertain`)."""
const ImportEdits = NamedTuple{(:scoped, :uncertain),<:Tuple{Vector{<:Edit},Vector{<:Edit}}}

"""Wide form of `ImportEdits` for argument annotations."""
const AbstractImportEdits = NamedTuple{
    (:scoped, :uncertain),<:Tuple{AbstractVector{<:Edit},AbstractVector{<:Edit}}
}

"""Whether replacement of edit in `edits` names `name` bare."""
names_bare(
    edits::NamedTuple{
        (:scoped, :uncertain),<:Tuple{AbstractVector{<:Edit},AbstractVector{<:Edit}}
    },
    name::Symbol,
)::Bool =
    any(edit -> names_bare(edit, name), edits.scoped) ||
    any(edit -> names_bare(edit, name), edits.uncertain)

"""`diagnostic` whose finding carries `fix` in place of its own."""
function with_fix(diagnostic::Diagnostic, fix::Option{<:Fix})::Diagnostic
    finding = diagnostic.finding
    return Diagnostic(
        Finding(
            finding.rule,
            finding.kind,
            finding.confidence,
            finding.message,
            finding.primary,
            finding.causes,
            finding.why,
            fix,
        ),
        diagnostic.level,
        diagnostic.source,
    )
end

"""
`misplaced-import` diagnostic of `imported`, without its move when edit in `others` names import bare: fixed code uses
name in more files, and moved macro import would come after its use. Later round of fix run moves import still misplaced.
"""
held(
    diagnostic::Diagnostic, imported::ExplicitImport, others::AbstractImportEdits
)::Diagnostic =
    any(name -> names_bare(others, name), imported.names) ?
    with_fix(diagnostic, none(PlainFix)) : diagnostic

"""
`unused-import` diagnostic of `imported` in `file` whose fix keeps each name that edit in `others` names bare: fixed
code uses it. `others` holds applicable edits of other code in module of import. Fix is `none` when it keeps every
name. `diagnostic` itself when none.
"""
function revived(
    diagnostic::Diagnostic,
    imported::ExplicitImport,
    file::SyntaxFile,
    others::AbstractImportEdits,
    sole::AbstractSet{<:NamedTuple{(:role, :package),<:Tuple{Facts.Role.T,AbstractString}}},
)::Diagnostic
    statement = UnusedImport.statement_node(file, imported)
    unused = UnusedImport.unused_paths(file, statement, imported)
    kept = [
        path for path in unused if !names_bare(others, UnusedImport.bound_name(file, path))
    ]
    length(kept) == length(unused) && return diagnostic
    if isempty(kept)
        return with_fix(diagnostic, none(PlainFix))
    end
    return with_fix(diagnostic, some(UnusedImport.removal_fix(file, statement, kept, sole)))
end

"""
Import fix that fixes of diagnostics at `contributors` need: they drop uses of names of import `statement`. `rule`
gives `fix`: `unused-import` removal, or `misplaced-import` move; `reason` names what fixes leave. `deleted` lists
packages whose loader `fix` deletes (`UnusedImport.deleted_loads`).
"""
const FollowUp = @NamedTuple{
    contributors::Vector{Int64},
    statement::Span,
    rule::Symbol,
    fix::PlainFix,
    reason::String,
    deleted::Vector{@NamedTuple{role::Facts.Role.T,package::String}},
}

"""Wide form of `FollowUp` for argument annotations."""
const AbstractFollowUp = NamedTuple{
    (:contributors, :statement, :rule, :fix, :reason, :deleted),
    <:Tuple{
        AbstractVector{<:Integer},
        Span,
        Symbol,
        Fix,
        AbstractString,
        AbstractVector{
            <:NamedTuple{(:role, :package),<:Tuple{Facts.Role.T,AbstractString}}
        },
    },
}

"""
Import fix of `imported` in `file` once fixes of `leveled` at `applicable` apply. Fixes drop every use of name:
removal as `unused-import` gives. Fixes leave names in one other file only: move as `misplaced-import` gives. Name
that edit in `others` (`revived`) names bare stays: fixed code uses it.
`nothing` when fixes drop no use, another fix edits the statement, or the import fix is disabled or above the selected tier.
"""
function import_follow_up(
    imported::ExplicitImport,
    file::SyntaxFile,
    files::AbstractDict{<:AbstractString,<:SyntaxFile},
    leveled::AbstractVector{<:Diagnostic},
    applicable::AbstractVector{Int},
    others::NamedTuple{
        (:scoped, :uncertain),<:Tuple{AbstractVector{<:Edit},AbstractVector{<:Edit}}
    },
    sole::AbstractSet{<:NamedTuple{(:role, :package),<:Tuple{Facts.Role.T,AbstractString}}},
    settings::Settings,
)::Union{Nothing,FollowUp}
    edits(index::Integer)::Vector{Edit{String}} = unwrap(leveled[index].finding.fix).edits
    dropped = Dict{Symbol,Vector{Int}}()
    kept = @NamedTuple{name::Symbol, span::Span}[]
    for (name, use) in imported.uses
        index = findfirst(
            index -> any(edit -> drops_use(edit, name, use), edits(index)), applicable
        )
        if isnothing(index)
            push!(kept, (name=name, span=use))
        else
            push!(get!(Vector{Int}, dropped, name), applicable[index])
        end
    end
    isempty(dropped) && return nothing
    whole = imported.statement
    any(
        index -> any(edit -> Fixes.overlap(edit, Edit(whole, "")), edits(index)), applicable
    ) && return nothing
    introduced(name::Symbol)::Bool = names_bare(others, name)
    remaining = Set{Symbol}(item.name for item in kept)
    gone = sort!(
        filter(name -> !(name in remaining || introduced(name)), collect(keys(dropped)))
    )
    named = join(
        ("`$name`" for name in (isempty(gone) ? sort!(collect(keys(dropped))) : gone)), ", "
    )
    if !isempty(gone)
        enabled(settings, entry(UnusedImport.NAME)) || return nothing
        statement = UnusedImport.statement_node(file, imported)
        paths = [
            path for path in UnusedImport.bound_paths(statement) if
            UnusedImport.bound_name(file, path) in gone
        ]
        fix, rule, reason = UnusedImport.removal_fix(file, statement, paths, sole),
        UnusedImport.NAME,
        "fix leaves $named unused"
        contributors, deleted = Int[index for name in gone for index in dropped[name]],
        UnusedImport.deleted_loads(file, statement, paths)
    else
        any(introduced, imported.names) && return nothing
        users = unique(use.span.file for use in kept)
        (
            length(users) == 1 &&
            only(users) != whole.file &&
            enabled(settings, entry(MisplacedImport.NAME))
        ) || return nothing
        target = files[only(users)]
        fix, rule, reason = MisplacedImport.move_fix(file, whole, target, first(kept).span),
        MisplacedImport.NAME,
        "fix leaves $named used only in `$(basename(target.path))`"
        contributors, deleted = Int[
            index for indices in values(dropped) for index in indices
        ],
        UnusedImport.PackageLoad[]
    end
    Fixes.applies(fix, settings.tier) || return nothing
    return (
        contributors=sort!(unique!(contributors)),
        statement=whole,
        rule=rule,
        fix=fix,
        reason=reason,
        deleted=deleted,
    )
end

"""Attach import fixes in `follows` and their contributors. Keep the original diagnostic if the combined edits conflict."""
function followed(
    diagnostic::Diagnostic,
    follows::AbstractVector{<:AbstractFollowUp},
    leveled::AbstractVector{<:Diagnostic},
)::Diagnostic
    own = unwrap(diagnostic.finding.fix)
    fixes = PlainFix[
        own;
        [follow.fix for follow in follows];
        [
            unwrap(leveled[index].finding.fix) for follow in follows for
            index in follow.contributors
        ]
    ]
    edits = unique!(Edit{String}[edit for each in fixes for edit in each.edits])
    for index in eachindex(edits), prior in 1:(index - 1)
        Fixes.overlap(edits[index], edits[prior]) && return diagnostic
    end
    text = join(
        [own.text; ["$(follow.reason): $(follow.fix.text)" for follow in follows]], "; "
    )
    fix = Fix(text, edits, maximum(each.tier for each in fixes))
    return with_fix(diagnostic, some(fix))
end

"""
`leveled` with import follow-ups (`import_follow_up`): fixes that drop uses of import also fix import, as
`unused-import` and `misplaced-import` would after fixes apply. Fix run applies all in one pass. Each fix that drops
use carries edits of every other: import changes only when all apply. Opt-out of import rule at statement skips it.
First, `unused-import` fixes keep names other fixes start to use (`revived`), and `misplaced-import` fixes wait (`held`).
"""
function import_follow_ups(
    facts::FactSet, leveled::Vector{<:Diagnostic}, settings::Settings
)::Vector{PlainDiagnostic}
    external = facts.external
    applies(diagnostic::Diagnostic)::Bool =
        Fixes.applies(diagnostic.finding.fix, settings.tier)
    applicable = Int[
        index for (index, diagnostic) in enumerate(leveled) if applies(diagnostic)
    ]
    isempty(applicable) && return leveled
    files, sole, includes = Dict(file.path => file for file in facts.files),
    UnusedImport.sole_loaders(facts.files),
    Facts.include_sites(facts.files)
    modules = facts.package.modules
    function scope(span::Span)::Union{Nothing,Facts.ModuleScope}
        haskey(files, span.file) || return nothing
        file, inserted = files[span.file], span.first_byte > span.last_byte
        # Insertion text lands after byte before its own: it runs in module around that byte.
        first_byte, last_byte =
            inserted ? (span.first_byte - 1, span.first_byte - 1) :
            (span.first_byte, span.last_byte)
        # Edit that crosses `module` form, or insertion just after its `end`, has no single module.
        crosses_module = any(Facts.forms(file, "module")) do form
            body = Facts.span(file, form)
            inserted && return body.last_byte == first_byte
            return first_byte <= body.first_byte <= last_byte ||
                   first_byte <= body.last_byte <= last_byte
        end
        crosses_module && return nothing
        for kind in ("macrocall", "quote"), form in Facts.forms(file, kind)
            body = Facts.span(file, form)
            body.first_byte <= last_byte && first_byte <= body.last_byte && return nothing
        end
        return Facts.module_scope(includes, modules, file, first_byte)
    end
    # Import fixes rewrite statements, which name what they keep: only fixes of other code use names.
    written, by_scope = Edit{String}[],
    Dict{Union{Nothing,Facts.ModuleScope},Vector{Edit{String}}}()
    for index in applicable
        finding = leveled[index].finding
        finding.rule in (UnusedImport.NAME, MisplacedImport.NAME) && continue
        for edit in unwrap(finding.fix).edits
            push!(written, edit)
            push!(get!(Vector{Edit{String}}, by_scope, scope(edit.span)), edit)
        end
    end
    # Bare name binds in own module only; edit Corset cannot place in module counts in every module.
    unwritten = Edit{String}[]
    uncertain = get(by_scope, nothing, unwritten)
    function others(statement::Span)::ImportEdits
        at = scope(statement)
        isnothing(at) && return (scoped=written, uncertain=unwritten)
        return (scoped=get(by_scope, at, unwritten), uncertain=uncertain)
    end
    # Finding of `unused-import` labels names inside its statement first.
    within(imported::ExplicitImport, span::Span)::Bool =
        span.file == imported.statement.file &&
        imported.statement.first_byte <= span.first_byte <= imported.statement.last_byte
    statements = [
        findfirst(
            imported -> within(imported, diagnostic.finding.primary.span),
            external.explicit_imports,
        ) for diagnostic in leveled
    ]
    function reconciled(
        diagnostic::Diagnostic, statement::Union{Nothing,Integer}
    )::Diagnostic
        finding = diagnostic.finding
        isnothing(statement) && return diagnostic
        applies(diagnostic) || return diagnostic
        imported, at = external.explicit_imports[statement], finding.primary.span
        finding.rule == UnusedImport.NAME &&
            return revived(diagnostic, imported, files[at.file], others(at), sole)
        finding.rule == MisplacedImport.NAME &&
            return held(diagnostic, imported, others(at))
        return diagnostic
    end
    checked = PlainDiagnostic[
        reconciled(diagnostic, statement) for
        (diagnostic, statement) in zip(leveled, statements)
    ]
    leveled, applicable = checked,
    Int[index for (index, diagnostic) in enumerate(checked) if applies(diagnostic)]
    found = FollowUp[]
    for imported in external.explicit_imports
        follow = import_follow_up(
            imported,
            files[imported.statement.file],
            files,
            leveled,
            applicable,
            others(imported.statement),
            sole,
            settings,
        )
        isnothing(follow) || push!(found, follow)
    end
    isempty(found) && return leveled
    # Check the import edits against opt-outs of the import rule, including waivers inside a statement.
    probes = PlainFinding[
        Finding(
            follow.rule,
            :follow_up,
            Confidence.definite,
            "",
            Label(follow.statement, ""),
            Label{String}[],
            "",
            follow.fix,
        ) for follow in found
    ]
    names = Set(rule.name for rule in REGISTRY)
    allowed = Set(
        (probe.rule, probe.primary.span) for
        probe in first(OptOuts.apply(facts, probes, names, names)) if
        Fixes.applies(probe.fix, settings.tier)
    )
    filter!(follow -> (follow.rule, follow.statement) in allowed, found)
    # Deletions leave each package one loader, as `unused-import` asks: count its own deletions of whole statements too.
    removed = Dict{UnusedImport.PackageLoad,Int}()
    for (index, diagnostic) in enumerate(leveled)
        (
            diagnostic.finding.rule == UnusedImport.NAME &&
            index in applicable &&
            !isnothing(statements[index])
        ) || continue
        imported = external.explicit_imports[something(statements[index])]
        file = files[imported.statement.file]
        statement = UnusedImport.statement_node(file, imported)
        for load in UnusedImport.deleted_loads(
            file, statement, UnusedImport.unused_paths(file, statement, imported)
        )
            removed[load] = get(removed, load, 0) + 1
        end
    end
    for load in (load for follow in found for load in follow.deleted)
        removed[load] = get(removed, load, 0) + 1
    end
    counts = UnusedImport.loader_counts(facts.files)
    # `loader_counts` leaves out `Base` and `Core`, which load before any package.
    filter!(
        follow ->
            all(load -> removed[load] < get(counts, load, typemax(Int)), follow.deleted),
        found,
    )
    extra = Dict{Int,Vector{FollowUp}}()
    for follow in found, index in follow.contributors
        push!(get!(Vector{FollowUp}, extra, index), follow)
    end
    return PlainDiagnostic[
        haskey(extra, index) ? followed(diagnostic, extra[index], leveled) : diagnostic for
        (index, diagnostic) in enumerate(leveled)
    ]
end

"""Whether `report` fails run: stale baseline entry, any `deny` diagnostic, or any `warn` diagnostic under `--deny warnings`."""
failed(report::Report)::Bool =
    !isempty(report.stale) || any(report.diagnostics) do diagnostic
        diagnostic.level == Level.deny ||
        (report.settings.deny_warnings && diagnostic.level == Level.warn)
    end

"""Whether `settings` enable rule `entry`: its level is not `allow`."""
enabled(settings::Settings, entry::RuleEntry)::Bool =
    first(level_of(settings, entry)) != Level.allow

"""Whether `settings` enable any rule whose findings read `stage` last, or whose fixes read it."""
wants(settings::Settings, stage::Stage.T)::Bool = any(
    entry ->
        (entry.stage == stage || entry.fix_stage == stage) && enabled(settings, entry),
    REGISTRY,
)

"""Whether `settings` enable rule that reads `inference` stage, or stage built on its units: `effects`, `lifecycle`."""
needs_inference(settings::Settings)::Bool =
    any(stage -> wants(settings, stage), (Stage.inference, Stage.effects, Stage.lifecycle))

"""Whether `settings` enable rule that reads `effects` stage, or `lifecycle` stage built on it."""
needs_effects(settings::Settings)::Bool =
    wants(settings, Stage.effects) || wants(settings, Stage.lifecycle)

"""Whether `settings` enable rule that reads `lifecycle` stage."""
needs_lifecycle(settings::Settings)::Bool = wants(settings, Stage.lifecycle)

"""Whether `settings` enable any rule whose findings or fixes read stage after `syntax`."""
needs_package(settings::Settings)::Bool =
    any(entry -> entry.fix_stage != Stage.syntax && enabled(settings, entry), REGISTRY)

"""Whether run under `settings` loads package of `project`: package project, and enabled rule after `syntax` stage."""
loads(project::Union{Nothing,ProjectFacts}, settings::Settings)::Bool =
    !isnothing(project) && !settings.syntax_only && needs_package(settings)

"""
Loaded package of `sources` with method sites in its files, and its load errors and blind spots.
Nothing loads outside package project, and when no enabled rule reads package: `sources` stay as discovered.
"""
load_package(sources::Discovery.Sources, settings::Settings)::Package.Loaded =
    loads(sources.project, settings) ? Package.load(sources) :
    Package.Loaded(
        sources, nothing, PlainFinding[], BlindSpot{String}[], Package.PlainCopy[]
    )

"""
Name of method store entry of checked real `path` in cache directory: package name and UUID of its project, and `path`
relative to project root. Copy of project shares entry, so its store key decides hit (`Cache.method_key`). Path
outside project, which has no store, names itself.
"""
function method_entry(path::String)::String
    found = project_root(path)
    isnothing(found) && return "$path\nmethod store"
    root = realpath(something(found))
    project = TOML.parsefile(joinpath(root, "Project.toml"))
    # Read of file, unlike `Base.project_file_name_uuid`: that gives project without UUID one derived from its path.
    name, uuid = get(project, "name", "")::String, get(project, "uuid", "")::String
    return "$name $uuid\n$(Cache.anchored(path, [root => Cache.ROOT_LABEL]))\nmethod store"
end

"""Key of method store entry of checked `path` with `package` in analyzed `files` in cache directory `cache`."""
function store_key(
    path::String,
    package::PackageFacts,
    files::AbstractVector{<:Facts.SyntaxFile},
    cache::AbstractString,
)::String
    root = realpath(something(project_root(path)))
    return Cache.method_key(
        path,
        root,
        [file.path for file in files],
        Inference.shape(package, root),
        Base.load_path(),
        cache,
    )
end

"""Key of method store and bytes of store cache holds under it (`read_store`): empty on miss."""
const StoreRead = @NamedTuple{key::String, saved::Vector{UInt8}}

"""
Key of method store of checked `path` with `package` and analyzed `files` in cache `cache`, and bytes of store it holds
(`Inference.saved_store!`): empty on miss. Entry with empty bytes throws: saved store is never empty.
"""
function read_store(
    path::String,
    package::PackageFacts,
    files::AbstractVector{<:Facts.SyntaxFile},
    cache::AbstractString,
)::StoreRead
    key = store_key(path, package, files, cache)
    saved = Cache.lookup(Vector{UInt8}, cache, method_entry(path), key; root=nothing)
    isnothing(saved) && return (key=key, saved=UInt8[])
    isempty(saved) &&
        throw(ArgumentError("method store entry for $path holds no saved bytes"))
    return (key=key, saved=saved)
end

"""
Inference and effects facts of `package` in analyzed `files`, each with its blind spots, then lifecycle facts:
inference facts when `inference` holds, effects facts when `effects` holds too, lifecycle facts when `lifecycle` holds
too; else none. Cache directory `cache` keeps method store of checked `path` and library summaries (`architecture.md`;
`engine.md`, Solve and cache); `nothing` turns both off. Library entries that `shipped` reads sit below entries of `cache`;
only effects stage calls it, and `nothing` reads none.
Crash journal `directory` of relaunched process records each inference (`journaled`); `nothing` records none.
Stage times go to `timings` unless `nothing`.
"""
function stage_facts(
    path::String,
    package::Union{Nothing,PackageFacts},
    files::AbstractVector{<:Facts.SyntaxFile},
    inference::Bool,
    effects::Bool,
    lifecycle::Bool,
    cache::Union{Nothing,AbstractString},
    shipped::Union{Nothing,Function},
    directory::Union{Nothing,AbstractString},
    timings::Union{Nothing,Sink},
)::Tuple{
    Union{Nothing,InferenceFacts},
    Vector{BlindSpot{String}},
    Union{Nothing,EffectsFacts},
    Vector{BlindSpot{String}},
    Union{Nothing,LifecycleFacts},
}
    (isnothing(package) || !inference) &&
        return nothing, BlindSpot{String}[], nothing, BlindSpot{String}[], nothing
    method_store =
        isnothing(cache) ? (key="", saved=UInt8[]) :
        timed(() -> read_store(path, package, files, cache), timings, "method store read")
    # Crash journal records store keys, so journal run keeps store without cache too.
    counting = !isnothing(timings) && timings.times
    store =
        isnothing(cache) && isnothing(directory) ? nothing :
        Inference.StoreRequest(
            method_store.saved,
            effects,
            realpath(something(project_root(path)));
            tally=counting,
        )
    library_directory = isnothing(cache) ? "" : Cache.library_directory(cache)
    # Library summaries serve effects stage alone: run without it hashes and reads none.
    partition = isnothing(cache) || !effects ? "" : Cache.library_partition()
    cached_library =
        isnothing(cache) || !effects ? Dict{String,Cache.Stamped}() :
        timed(
            () -> Cache.read_library(library_directory, partition), timings, "library read"
        )
    read_shipped = effects && !isnothing(shipped)
    library = Effects.Summaries.Library(
        read_shipped ?
        merge(
            timed(
                something(shipped), timings, "shipped library read"
            )::Dict{String,<:Cache.Stamped},
            cached_library,
        ) : cached_library,
    )
    stages(journal::Union{Nothing,Inference.Journal}, sink::Union{Nothing,Sink}) =
        run_stages(
            package,
            files,
            store,
            !isnothing(cache),
            effects,
            lifecycle,
            library,
            journal,
            sink,
        )
    facts, spots, runtime, run, lifecycle_found =
        isnothing(directory) ? stages(nothing, timings) :
        journaled(stages, directory, timings)
    isnothing(cache) || timed(
        () -> Cache.store!(
            cache,
            method_entry(path),
            method_store.key,
            Inference.saved_store!(something(runtime));
            root=nothing,
        ),
        timings,
        "method store write",
    )
    isnothing(cache) ||
        isnothing(run) ||
        timed(
            () -> Cache.keep_library!(
                library_directory,
                partition,
                run.library.entries,
                run.hits,
                Cache.LIBRARY_BYTES,
            ),
            timings,
            "library write",
        )
    return isnothing(run) ? (facts, spots, nothing, BlindSpot{String}[], lifecycle_found) :
           (facts, spots, run.facts, run.spots, lifecycle_found)
end

"""
Facts and blind spots of `inference` stage on `package` with method `store` request, store runtime of this run
(`nothing` without `store`), `effects` stage run when `effects` (`Effects.StageRun`) with `library` cache, and
`lifecycle` stage facts when `lifecycle` too. Runtime takes effects records when run `keep`s store; `keep` without
`store` throws. Crash `journal` covers effects stage and store records too: index proof infers again, engine infers
library instances, and records run generators. Stage times go to `timings` unless `nothing`.
"""
function run_stages(
    package::PackageFacts,
    files::AbstractVector{<:Facts.SyntaxFile},
    store::Union{Nothing,Inference.StoreRequest},
    keep::Bool,
    effects::Bool,
    lifecycle::Bool,
    library::Effects.Summaries.Library,
    journal::Union{Nothing,Inference.Journal},
    timings::Union{Nothing,Sink},
)::Tuple{
    InferenceFacts,
    Vector{BlindSpot{String}},
    Union{Nothing,Inference.StoreRuntime},
    Union{Nothing,Effects.StageRun},
    Union{Nothing,LifecycleFacts},
}
    keep &&
        isnothing(store) &&
        throw(ArgumentError("run that keeps store records needs store request"))
    facts, spots, units, runtime = stage(
        () -> Inference.infer_package(package, files, store, journal), timings, "inference"
    )
    print_tally(timings, runtime)
    effects || return facts, spots, runtime, nothing, nothing
    run = stage(
        () -> Effects.effects_facts(package, units, journal, library; timings),
        timings,
        "effects",
    )
    # Run without cache saves no store, so it keeps no records.
    keep && timed(
        () -> Effects.store_records!(something(runtime), units, run),
        timings,
        "method store update",
    )
    return facts,
    spots, runtime, run,
    lifecycle ?
    timed(() -> Lifecycle.lifecycle_facts(package, run.ordered), timings, "lifecycle") :
    nothing
end

"""Print units of inference run by outcome (`Inference.tally_line`) to `timings` when store `runtime` counts them."""
function print_tally(
    timings::Union{Nothing,Sink}, runtime::Union{Nothing,Inference.StoreRuntime}
)::Nothing
    tally = isnothing(runtime) ? nothing : Inference.store_context(something(runtime)).tally
    (isnothing(timings) || isnothing(tally)) && return nothing
    println(timings.io, Inference.tally_line(tally))
    flush(timings.io)
    return nothing
end

"""
Facts that `stages(journal, sink)` gives with journal of crash journal `directory`. Stderr goes to crash log meanwhile,
so Julia abort report of crash stays there; return or Julia exception copies log text of this run to stderr. Stage
lines of `timings` on stderr go to copy of stderr from before redirect, so caller sees them while stage runs.
"""
function journaled(
    stages::Function, directory::AbstractString, timings::Union{Nothing,Sink}
)::Tuple
    log = Inference.log_file(directory)
    start = isfile(log) ? filesize(log) : 0
    journal = Inference.open_journal(directory)
    # Earlier notes sit in stderr buffer when stderr is file; they must precede stage lines and stay out of log.
    flush(stderr)
    # Copy of descriptor 2 keeps writing where stderr wrote before redirect. Barrier: `open(::RawFD)` infers
    # `Any`, so later string methods would invalidate it and this function.
    live =
        isnothing(timings) || !writes_to(timings, stderr) ? nothing :
        Base.inferencebarrier(open)(Libc.dup(RawFD(2)))::IO
    try
        sink = isnothing(live) ? timings : stage_sink(live, timings.times)
        return open(
            stream -> redirect_stderr(() -> stages(journal, sink), stream), log, "a"
        )
    finally
        isnothing(live) || close(live)
        close(journal.io)
        write(stderr, open(stream -> (seek(stream, start); read(stream)), log))
    end
end

"""
External facts of `package` that `project` loads, with analyzed `files`, when `settings` enable `external` rule;
`nothing` otherwise.
"""
function external_facts(
    project::Union{Nothing,ProjectFacts},
    package::Union{Nothing,PackageFacts},
    files::AbstractVector{<:Facts.SyntaxFile},
    settings::Settings,
)::Union{Nothing,ExternalFacts}
    return isnothing(package) || !wants(settings, Stage.external) ? nothing :
           External.external_facts(package, project.entry, files)
end

"""Project facts of package run on `path` with `flags` loads; `nothing` when run loads no package."""
function load_target(path::AbstractString, flags::Flags)::Union{Nothing,ProjectFacts}
    root = project_root(path)
    project = isnothing(root) ? nothing : Discovery.project_facts(root; environment=nothing)
    return loads(project, Config.settings(root, flags, REGISTRY)) ? project : nothing
end

"""
Analysis of checked path that disk cache stores: baseline root, analyzed files, leveled diagnostics with their baseline
keys, always-on check problems and blind spots.
"""
@concrete struct Analysis
    root <: AbstractString
    files <: AbstractVector{<:AbstractString}
    leveled <: AbstractVector{<:Diagnostic}
    keys <: AbstractVector{<:Baseline.Key}
    problems <: AbstractVector{<:Diagnostic}
    blind_spots <: AbstractVector{<:BlindSpot}
end

"""`Analysis` of run, as disk cache stores it: inference knows its type after read."""
const PlainAnalysis = Analysis{
    String,
    Vector{String},
    Vector{PlainDiagnostic},
    Vector{Baseline.PlainKey},
    Vector{PlainDiagnostic},
    Vector{BlindSpot{String}},
}

"""
Facts and analysis of real `path` with discovered `sources` under `settings`. Opt-outs apply before levels. Cache
directory `cache` keeps method store and library summaries unless `nothing`; crash `journal` directory as in `stage_facts`.
Stage times go to `timings` unless `nothing`. Methods of package copies go after rules run (`Package.retire!`).
"""
function analyze(
    path::AbstractString,
    settings::Settings,
    sources::Discovery.Sources,
    cache::Union{Nothing,AbstractString},
    journal::Union{Nothing,AbstractString},
    timings::Union{Nothing,Sink},
)::Tuple{FactSet,PlainAnalysis}
    loaded = stage(() -> load_package(sources, settings), timings, "package load")
    try
        # Target methods are newer than this call; in its world, `Float32(::TargetIrrational)` throws and `show` falls back.
        return Base.invokelatest(
            analyze_loaded, path, settings, cache, journal, timings, loaded
        )::Tuple{FactSet,PlainAnalysis}
    finally
        isempty(loaded.copies) ||
            timed(() -> Package.retire!(loaded.copies), timings, "copy retire")
    end
end

"""Facts and analysis of `analyze` once package of its sources is `loaded`; runs in world that sees package methods."""
function analyze_loaded(
    path::String,
    settings::Settings,
    cache::Union{Nothing,AbstractString},
    journal::Union{Nothing,AbstractString},
    timings::Union{Nothing,Sink},
    loaded::Package.Loaded,
)::Tuple{FactSet,PlainAnalysis}
    sources = loaded.sources
    shipped = isnothing(cache) ? nothing : Cache.shipped_library
    stages = stage_facts(
        path,
        loaded.facts,
        sources.files,
        needs_inference(settings),
        needs_effects(settings),
        needs_lifecycle(settings),
        cache,
        shipped,
        journal,
        timings,
    )
    inference, inference_spots, effects, effects_spots, lifecycle = stages
    # ExplicitImports.jl finds extensions in table of loaded packages: copies stand there meanwhile.
    external = stage(
        () -> Package.with_copies(
            () ->
                external_facts(sources.project, loaded.facts, sources.files, settings),
            Package.facts_copies(loaded);
            hold=true,
        ),
        timings,
        "external",
    )
    facts = FactSet(
        sources.files,
        sources.entries,
        settings.bans,
        sources.project,
        loaded.facts,
        inference,
        effects,
        lifecycle,
        external,
    )
    checked = Set(rule.name for rule in REGISTRY if Facts.built(facts, rule.stage))
    kept, problems = stage(
        () -> OptOuts.apply(
            facts, run_rules(facts), Set(rule.name for rule in REGISTRY), checked
        ),
        timings,
        "rules",
    )
    leveled = import_follow_ups(
        facts, repaired(diagnostics(kept, settings), settings), settings
    )
    root = something(project_root(path), isdir(path) ? path : dirname(path))
    keys = Baseline.finding_keys(
        facts, root, PlainFinding[diagnostic.finding for diagnostic in leveled]
    )
    # Element type stated: inference picks type of untyped empty comprehension, which can be `Any`.
    checks = PlainDiagnostic[
        [
            Diagnostic(problem, Level.deny, Syntax.PARSE_SOURCE) for
            problem in Syntax.parse_problems(facts)
        ];
        [Diagnostic(problem, Level.deny, Package.LOAD_SOURCE) for problem in loaded.errors];
        [Diagnostic(problem, Level.deny, OptOuts.SOURCE) for problem in problems]
    ]
    blind_spots = BlindSpot{String}[
        sources.blind_spots;
        loaded.blind_spots;
        inference_spots;
        effects_spots;
        facts.lifecycle.blind_spots;
        facts.external.blind_spots
    ]
    return facts,
    Analysis(
        root,
        String[file.path for file in sources.files],
        leveled,
        keys,
        checks,
        blind_spots,
    )
end

"""
Key in cache directory `cache` of run on real `path` with `flags` and discovered `sources`, in process with `load_path`,
and project root that entry relocates (`Cache.key`). Flags count by serialized bytes: `repr` names types relative to
`Main` imports, which differ between processes.
"""
function cache_key(
    path::String,
    flags::Flags,
    sources::Discovery.Sources,
    load_path::AbstractVector{<:AbstractString},
    cache::AbstractString,
)::Tuple{String,Union{Nothing,String}}
    flags_hash = bytes2hex(sha256(Cache.serialized(flags)))
    return Cache.key(
        path,
        flags_hash,
        project_root(path),
        [file.path for file in sources.files],
        load_path,
        cache,
    )
end

"""
Real `path`, settings from config of enclosing project and command-line `flags`, and sources `Discovery.discover` picks.
Project facts come from active environment, which package stage loads package from.
"""
function inputs(
    path::AbstractString, flags::Flags
)::Tuple{String,PlainSettings,Discovery.Sources}
    # Relaunch develops package at real path, so Julia records method files there; analyzed files must match.
    path = realpath(path)
    return path,
    Config.settings(project_root(path), flags, REGISTRY),
    Discovery.discover(path; environment=Base.active_project())
end

"""
Settings and analysis of `path` with `flags`; cache directory `cache` serves and stores analysis unless `nothing`.
Entry is named by key and keeps paths relative to project root (`Cache.key`), so copy of project hits too. Store
prunes cache.
Crash `journal` directory of relaunched process records inferences (`stage_facts`); `nothing` records none.
Stage times go to `timings` unless `nothing`.
"""
analysis(
    path::AbstractString,
    flags::Flags,
    cache::Union{Nothing,AbstractString},
    journal::Union{Nothing,AbstractString},
    timings::Union{Nothing,Sink},
)::Tuple{PlainSettings,PlainAnalysis} = analysis(
    timed(() -> inputs(path, flags), timings, "discovery"),
    flags,
    cache,
    journal,
    timings,
)

"""Settings and analysis as `analysis` of path gives, from its real path, settings and sources `found` (`inputs`)."""
function analysis(
    found::Tuple{String,Settings,Discovery.Sources},
    flags::Flags,
    cache::Union{Nothing,AbstractString},
    journal::Union{Nothing,AbstractString},
    timings::Union{Nothing,Sink},
)::Tuple{PlainSettings,PlainAnalysis}
    real, settings, sources = found
    isnothing(cache) &&
        return settings, last(analyze(real, settings, sources, nothing, journal, timings))
    key, root, stored = timed(timings, "cache lookup") do
        entry, anchor = cache_key(real, flags, sources, Base.load_path(), cache)
        entry, anchor, Cache.lookup(PlainAnalysis, cache, entry, entry; root=anchor)
    end
    isnothing(stored) || return settings, stored
    fresh = last(analyze(real, settings, sources, cache, journal, timings))
    timed(timings, "cache write") do
        Cache.store!(cache, key, key, fresh; root)
        Cache.prune!(cache, Cache.ENTRY_BYTES)
    end
    return settings, fresh
end

"""
Settings and analysis that cache directory `cache` holds for run on `path` with `flags`, in process with `load_path`;
`nothing` when cache misses. Relaunching process asks before it relaunches: hit loads no package.
"""
function cached(
    path::String,
    flags::Flags,
    cache::AbstractString,
    load_path::AbstractVector{<:AbstractString},
)::Union{Nothing,Tuple{PlainSettings,PlainAnalysis}}
    path = realpath(path)
    sources = Discovery.discover(path; environment=nothing)
    key, root = cache_key(path, flags, sources, load_path, cache)
    stored = Cache.lookup(PlainAnalysis, cache, key, key; root)
    return isnothing(stored) ? nothing :
           (Config.settings(project_root(path), flags, REGISTRY), stored)
end

"""Whether baseline `key` names rule that `settings` leave at `allow`: run did not check it, so its entry is not stale."""
unchecked(settings::Settings, key::Baseline.Key)::Bool =
    any(entry -> string(entry.name) == key.rule && !enabled(settings, entry), REGISTRY)

"""Report of `analyzed` under `settings`; baseline at project root hides known findings."""
function report(settings::Settings, analyzed::Analysis)::PlainReport
    covered, stale = Baseline.cover(Baseline.read_baseline(analyzed.root), analyzed.keys)
    filter!(key -> !unchecked(settings, key), stale)
    reported = [@view(analyzed.leveled[.!covered]); analyzed.problems]
    sort!(
        reported;
        by=diagnostic -> (
            diagnostic.finding.primary.span.file,
            diagnostic.finding.primary.span.first_byte,
            diagnostic.finding.rule,
        ),
    )
    sources = Dict{String,String}(file => read(file, String) for file in analyzed.files)
    # Load error, cause label and blind spot can point at file checked path leaves out.
    labels = [
        [diagnostic.finding.primary; diagnostic.finding.causes] for diagnostic in reported
    ]
    for path in [
        [label.span.file for group in labels for label in group];
        [spot.span.file for spot in analyzed.blind_spots]
    ]
        haskey(sources, path) || (sources[path] = read(path, String))
    end
    return Report(
        reported,
        settings,
        analyzed.root,
        sources,
        length(analyzed.files),
        count(covered),
        stale,
        analyzed.blind_spots,
    )
end

"""
Report for files discovered from `path`; cache directory `cache` serves and stores analysis unless `nothing`. Only
relaunched process passes crash `journal` directory. Stage times go to `timings` unless `nothing`.
"""
check(
    path::AbstractString;
    flags::Flags=Flags(),
    cache::Union{Nothing,AbstractString}=nothing,
    journal::Union{Nothing,AbstractString}=nothing,
    timings::Union{Nothing,Sink}=nothing,
)::PlainReport = report(analysis(path, flags, cache, journal, timings)...)

"""
Write baseline of `analyzed` at its project root: every reported finding, and old entries of rules `settings` leave
unchecked (`unchecked`), which run can neither confirm nor retire. Return entry count.
"""
function baseline(settings::Settings, analyzed::Analysis)::Int
    kept = Baseline.PlainKey[
        key for
        (key, count) in Baseline.read_baseline(analyzed.root) if unchecked(settings, key)
        for _ in 1:count
    ]
    keys = [analyzed.keys; kept]
    Baseline.write_baseline(analyzed.root, keys)
    return length(keys)
end

"""Write baseline at project root of `path` as `baseline` of its analysis does; return entry count. `cache` as in `check`."""
baseline(
    path::AbstractString; flags::Flags=Flags(), cache::Union{Nothing,AbstractString}=nothing
)::Int = baseline(analysis(path, flags, cache, nothing, nothing)...)

"""
Apply fixes of reported findings under `path` up to fix tier. Return edit count, settings and analysis before edits,
and whether report of edited files needs fresh process. `cache`, `journal`, `timings` as in `check`.
"""
function fix!(
    path::AbstractString;
    flags::Flags=Flags(),
    cache::Union{Nothing,AbstractString}=nothing,
    journal::Union{Nothing,AbstractString}=nothing,
    timings::Union{Nothing,Sink}=nothing,
)::@NamedTuple{count::Int, stale::Bool, settings::PlainSettings, analyzed::PlainAnalysis}
    found = timed(() -> inputs(path, flags), timings, "discovery")
    settings, analyzed = analysis(found, flags, cache, journal, timings)
    before = report(settings, analyzed)
    edits = Fixes.applicable_edits(
        PlainFinding[diagnostic.finding for diagnostic in before.diagnostics], settings.tier
    )
    # Fix may span files; edit in unread file throws `KeyError` before any write.
    files = unique(edit.span.file for edit in edits)
    fixed = Dict(
        file => Fixes.apply_edits(
            before.sources[file], filter(edit -> edit.span.file == file, edits)
        ) for file in files
    )
    foreach(((file, text),) -> write(file, text), fixed)
    return (
        count=length(edits),
        stale=!isempty(edits) && loads(last(found).project, settings),
        settings,
        analyzed,
    )
end

end
