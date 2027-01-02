# UI snapshot tests, as in Clippy: test/ui/<rule>/<case>.jl, rendered output in <case>.out,
# fixed source in <case>.fixed.jl; package case puts each changed file there under `# ==> <path>` line.
# Set CORSET_BLESS=1 to rewrite snapshots.
# Package case is directory test/ui/<rule>/<case>/; package loads only for rule after `syntax` stage.
# Package case with own Manifest.toml loads its dependencies from it (path entries).
# Each case file starts with `#! format: off`: formatter must not normalize syntax cases test.
# Cases run on all threads as tasks; `@test` runs in main task, which fetches each result.

using Corset: Corset
using Corset.Facts: FactSet, Tier, Confidence, Role, Ban, Stage
using Corset.Config: Settings, Kind, Level
using ErrorTypes: is_ok_and, none, some
using Moshi.Data: isa_variant
using Moshi.Match: @match
using Test: @test, @testset, @test_logs, @test_throws
using TOML: TOML

const UI = joinpath(@__DIR__, "ui")
const BLESS = get(ENV, "CORSET_BLESS", "") == "1"
"""Settings UI cases render under: library preset with restriction rules and effects engine on, both confidences."""
const UI_SETTINGS = Settings(;
    kind=Kind.library,
    confidence=Confidence.possible,
    tier=Tier.breaking,
    levels=Dict("restriction" => Corset.Config.LevelSetting(Level.warn, "UI cases")),
    deny_warnings=false,
    syntax_only=false,
    effects=true,
    bans=Ban[],
)

"""Bans of `[Corset]` table in `config.toml` next to case, as LocalPreferences.toml holds them; none without file."""
case_bans(directory::String)::Vector{Ban} = Corset.Config.bans(
    Corset.Config.read_table(joinpath(directory, "config.toml"), ("Corset",))
)

"""Guards `LOAD_PATH` while case loads: case that loads at same time would pop path of other case."""
const LOADING = ReentrantLock()

"""Compare `actual` with snapshot `path`; write it when blessing. Missing snapshot means empty expected text."""
function snapshot(path::String, actual::String)::Bool
    BLESS && (isempty(actual) ? (isfile(path) && rm(path)) : write(path, actual))
    return actual == (isfile(path) ? read(path, String) : "")
end

"""Facts of file `case`, as in `corset check case.jl`: `script*.jl` parses as script, other files as package code."""
function file_facts(case::String)::FactSet
    file = Corset.Syntax.parse_file(
        case,
        read(case, String),
        startswith(basename(case), "script") ? Role.script : Role.package,
    )
    return FactSet(
        [file],
        [file.path],
        case_bans(dirname(case)),
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
    )
end

"""
Facts of package directory `case` for rule of `stage`. Package loads, with case directory added to load path, for
stage after `syntax`; fixture must load. Inference facts exist for `inference`, `effects` and `lifecycle` stages;
effects facts for `effects` and `lifecycle`; lifecycle and external facts for their own stage only.
"""
function package_facts(case::String, stage::Stage.T)::FactSet
    sources = Corset.Discovery.discover(case; environment=nothing)
    stage == Stage.syntax && return FactSet(
        sources.files,
        sources.entries,
        case_bans(dirname(case)),
        sources.project,
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
    )
    loaded = @lock LOADING begin
        push!(LOAD_PATH, case)
        try
            Corset.Package.load(sources)
        finally
            pop!(LOAD_PATH)
        end
    end
    isempty(loaded.errors) ||
        error("fixture $case does not load: $(first(loaded.errors).primary.text)")
    inferred =
        stage in (Stage.inference, Stage.effects, Stage.lifecycle) ?
        Corset.Inference.infer_package(
            loaded.facts, loaded.sources.files, nothing, nothing
        ) : nothing
    inference = isnothing(inferred) ? nothing : first(inferred)
    staged =
        stage in (Stage.effects, Stage.lifecycle) ?
        Corset.Effects.effects_facts(
            loaded.facts, inferred[3], nothing, Corset.Effects.Summaries.Library()
        ) : nothing
    effects = isnothing(staged) ? nothing : staged.facts
    lifecycle =
        stage == Stage.lifecycle ?
        Corset.Lifecycle.lifecycle_facts(loaded.facts, staged.ordered) : nothing
    external =
        stage == Stage.external ?
        Corset.External.external_facts(
            loaded.facts, loaded.sources.project.entry, loaded.sources.files
        ) : nothing
    return FactSet(
        loaded.sources.files,
        loaded.sources.entries,
        case_bans(dirname(case)),
        loaded.sources.project,
        loaded.facts,
        inference,
        effects,
        lifecycle,
        external,
    )
end

"""Source file of `case` that must start with `#! format: off`: case file, or module file of package case."""
case_file(case::String)::String =
    isdir(case) ? first(Corset.Discovery.discover(case; environment=nothing).entries) : case

"""
Fixed text of every file `edits` change, from `sources`: file case gives its text; package case gives each file under
`# ==> <path>` line, path relative to `root`, in path order. No edit gives empty text.
"""
function fixed_text(
    edits::AbstractVector{<:Corset.Facts.Edit},
    sources::Dict{String,String},
    root::String,
    package::Bool,
)::String
    files = sort!(unique(edit.span.file for edit in edits))
    fixed = [
        Corset.Fixes.apply_edits(
            sources[file], filter(edit -> edit.span.file == file, edits)
        ) for file in files
    ]
    package || return isempty(fixed) ? "" : only(fixed)
    return join("# ==> $(relpath(file, root))\n$text" for (file, text) in zip(files, fixed))
end

"""
Rendered findings and fixed source for `case` of rule `name`. File case is only entry; directory case is package.
Bans come from `case_bans`.
"""
function run_case(name::Symbol, case::String)::Tuple{String,String}
    facts =
        isdir(case) ? package_facts(case, Corset.Rules.entry(name).fix_stage) :
        file_facts(case)
    findings = Corset.Engine.run_rules(facts, [Corset.Rules.entry(name)])
    sources = Dict(file.path => file.text for file in facts.files)
    # Cause label can point at dependency file, as `Engine.report` reads it.
    for label in
        [label for finding in findings for label in [finding.primary; finding.causes]]
        haskey(sources, label.span.file) ||
            (sources[label.span.file] = read(label.span.file, String))
    end
    root = isdir(case) ? case : dirname(case)
    report = Corset.Engine.Report(
        Corset.Engine.diagnostics(findings, UI_SETTINGS),
        UI_SETTINGS,
        root,
        sources,
        length(sources),
        0,
        Corset.Baseline.Key[],
        Corset.Facts.BlindSpot{String}[],
    )
    # Dependency path prints from home: test folder becomes `$TEST`, so snapshot reads same on every machine.
    rendered = replace(
        sprint(io -> Corset.Render.render_all(io, report)),
        Base.Filesystem.contractuser(@__DIR__) => "\$TEST",
    )
    return rendered,
    fixed_text(
        Corset.Fixes.applicable_edits(findings, Tier.breaking), sources, root, isdir(case)
    )
end

"""
Copy of package `case` in `directory` with `edits` applied, renamed `<name>Fixed` with new uuid, so it loads beside
original and earlier copies. Copy keeps name of `case` when `case` is copy already. Returns path of copy.
"""
function fixed_package(
    case::String, edits::AbstractVector{<:Corset.Facts.Edit}, directory::String
)::String
    project = TOML.parsefile(joinpath(case, "Project.toml"))
    name = project["name"]
    copy = joinpath(directory, "$(name)Fixed$(length(readdir(directory)))")
    cp(case, copy)
    for file in unique(edit.span.file for edit in edits)
        write(
            joinpath(copy, relpath(file, case)),
            Corset.Fixes.apply_edits(
                read(file, String), filter(edit -> edit.span.file == file, edits)
            ),
        )
    end
    fixed = basename(copy)
    entry = joinpath(copy, "src", name * ".jl")
    write(
        joinpath(copy, "src", fixed * ".jl"),
        replace(read(entry, String), "module $name\n" => "module $fixed\n"),
    )
    rm(entry)
    project["name"], project["uuid"] = fixed, string(Base.UUID(rand(UInt128)))
    open(io -> TOML.print(io, project), joinpath(copy, "Project.toml"), "w")
    return copy
end

"""Case names in directory of `rule`: package directories and case files, fixed sources excluded; name order."""
rule_cases(rule::String)::Vector{String} = sort!(
    filter(
        name ->
            isdir(joinpath(UI, rule, name)) ||
            endswith(name, ".jl") && !endswith(name, ".fixed.jl"),
        readdir(joinpath(UI, rule)),
    ),
)

"""Task of each UI case by path: it returns `run_case` text pair. Tasks start now, so cases run on all threads."""
const CASE_TASKS = Dict(
    joinpath(UI, rule, case) =>
        Threads.@spawn(run_case(Symbol(rule), joinpath(UI, rule, case))) for
    rule in readdir(UI) for case in rule_cases(rule)
)

"""Most fix rounds fixes of one case may take: annotation guess of argument lets next run guess result."""
const FIX_ROUNDS = 3

"""Package cases of rules whose fixes rest on inference (`fix_stage`); fixed package must lose each fixed finding."""
const INFERENCE_CASES = [
    (rule, case) for rule in sort!(readdir(UI)) if
    Corset.Rules.entry(Symbol(rule)).fix_stage == Stage.inference for
    case in sort!(readdir(joinpath(UI, rule))) if isdir(joinpath(UI, rule, case))
]

"""Whether `found` holds finding with fix of tier above manual."""
fixable(found::AbstractVector{<:Corset.Facts.Finding})::Bool =
    any(finding -> is_ok_and(fix -> fix.tier != Tier.manual, finding.fix), found)

"""
Finding count of package `name` of `rule`, and findings left after fix rounds of `rules`: each round fixes copy of
package, until no fixable finding is left or `FIX_ROUNDS` pass.
"""
function fix_rounds(
    rule::String, name::String, rules::AbstractVector{Symbol}
)::Tuple{Int,Vector{Corset.Facts.PlainFinding}}
    entries, case = Corset.Rules.entry.(rules), joinpath(UI, rule, name)
    stage = maximum(entry -> entry.fix_stage, entries)
    return mktempdir() do directory
        findings = Corset.Engine.run_rules(package_facts(case, stage), entries)
        initial, rounds = length(findings), 0
        while fixable(findings) && rounds < FIX_ROUNDS
            case, rounds = fixed_package(
                case, Corset.Fixes.applicable_edits(findings, Tier.breaking), directory
            ),
            rounds + 1
            findings = Corset.Engine.run_rules(package_facts(case, stage), entries)
        end
        return initial, findings
    end
end

"""Task of `fix_rounds` for each case of `INFERENCE_CASES`, in order. Tasks start now, beside case tasks."""
const FIX_TASKS = [
    Threads.@spawn(fix_rounds(rule, name, [Symbol(rule)])) for
    (rule, name) in INFERENCE_CASES
]

"""Task of `fix_rounds` with rule that opens arguments: list of `Ticket` waits for argument with its exact type."""
const ARGUMENT_TASK = Threads.@spawn(
    fix_rounds(
        "abstract-element",
        "generic",
        [Symbol("abstract-element"), Symbol("overspecified-type")],
    )
)

"""Rules that report struct fields: both carry one struct fix, so fixed package must pass both."""
const FIELD_RULES = [Symbol("concrete-field"), Symbol("vague-field")]

"""Package cases of `FIELD_RULES`, in rule and name order."""
const FIELD_CASES = [
    (rule, case) for rule in string.(FIELD_RULES) for
    case in sort!(readdir(joinpath(UI, rule))) if isdir(joinpath(UI, rule, case))
]

"""
Findings of `FIELD_RULES` in package `name` of `rule` after one fix pass. Return root module of fixed copy too.
"""
function fixed_fields(
    rule::AbstractString, name::AbstractString
)::@NamedTuple{findings::AbstractVector{<:Corset.Facts.Finding}, mod::Module}
    entries = [Corset.Rules.entry(field) for field in FIELD_RULES]
    directory = mktempdir()
    findings = Corset.Engine.run_rules(
        package_facts(joinpath(UI, rule, name), Stage.package), entries
    )
    facts = package_facts(
        fixed_package(
            joinpath(UI, rule, name),
            Corset.Fixes.applicable_edits(findings, Tier.breaking),
            directory,
        ),
        Stage.package,
    )
    return (
        findings=Corset.Engine.run_rules(facts, entries), mod=first(facts.package.modules)
    )
end

"""Task of `fixed_fields` for each case of `FIELD_CASES`, in order. Tasks start now, beside case tasks."""
const FIELD_TASKS = [
    Threads.@spawn(fixed_fields(rule, name)) for (rule, name) in FIELD_CASES
]

@testset "UI $(rule)" for rule in sort!(readdir(UI))
    directory, cases = joinpath(UI, rule), rule_cases(rule)
    stems = map(case -> chopsuffix(case, ".jl"), cases)
    @test "positive" in stems
    @test "negative" in stems
    # Testset per case: error of one case leaves results of other cases.
    @testset "$stem" for (case, stem) in zip(cases, stems)
        path = joinpath(directory, case)
        @test startswith(read(case_file(path), String), "#! format: off\n")
        rendered, fixed = fetch(CASE_TASKS[path])::Tuple{String,String}
        @test snapshot(joinpath(directory, stem * ".out"), rendered)
        @test snapshot(joinpath(directory, stem * ".fixed.jl"), fixed)
        stem == "negative" && @test isempty(rendered)
        stem == "positive" && @test !isempty(rendered)
    end
end

@testset "UI $(rule) $(name) fixes converge" for ((rule, name), task) in
                                                 zip(INFERENCE_CASES, FIX_TASKS)
    initial, findings = fetch(task)::Tuple{Int,Vector{Corset.Facts.PlainFinding}}
    @test !fixable(findings)
    @test length(findings) <= initial
end

@testset "list takes constant once argument with its exact type opens" begin
    findings = last(fetch(ARGUMENT_TASK)::Tuple{Int,Vector{Corset.Facts.PlainFinding}})
    held = [
        finding.message for
        finding in findings if finding.rule == Symbol("abstract-element")
    ]
    @test !any(contains("`Ticket`"), held)
    # Test for exact list type stays, so this list does too.
    @test any(contains("`Stamp`"), held)
end

@testset "UI $(rule) $(name) fixes in one pass" for ((rule, name), task) in
                                                    zip(FIELD_CASES, FIELD_TASKS)
    fixed = fetch(
        task
    )::@NamedTuple{findings::AbstractVector{<:Corset.Facts.Finding}, mod::Module}
    @test !fixable(fixed.findings)
    call(function_name::Symbol, arguments...)::Any =
        Base.invokelatest(getglobal(fixed.mod, function_name), arguments...)
    if name in ("positive", "concrete") && rule == "concrete-field"
        # Optional fields keep one struct type with and without values, for values of any type bound takes.
        builder, given = if name == "concrete"
            :Plan, (3, 2.5, ["draft"])
        else
            :Limits, (true, 4, 0.5)
        end
        full = call(builder, given...)
        bare = call(builder, first(given), nothing, nothing)
        @test typeof(full) === typeof(bare)
        @test isconcretetype(typeof(bare))
        @test isnothing(getfield(bare, 2))
        @test isnothing(getfield(bare, 3))
        @test getfield(call(builder, given[1], given[2], nothing), 2) === given[2]
        single = call(builder, given[1], big(given[2]), nothing)
        @test getfield(single, 2) isa Union{BigInt,BigFloat}
        optional = Tuple{
            typeof(given[1]),Union{Nothing,typeof(given[2])},Union{Nothing,typeof(given[3])}
        }
        struct_type = getglobal(fixed.mod, builder)
        @test Base.invokelatest(Base.infer_return_type, struct_type, optional) ===
            typeof(full)
    end
    name == "growth" || continue
    # Repairs open code that names grown structs: values of grown types pass where source named old type.
    leaf = call(:Leaf, "oak")
    @test call(:count_leaves, [leaf]) == 1
    @test call(:count_leaves, [leaf], 2) == 3
    @test call(:leaf_names, [call(:Holder, leaf)]) == ["oak"]
    @test call(:first_name, call(:Basket, [leaf])) == "oak"
    @test call(:Box, [leaf]).items == [leaf]
    @test call(:pick_name, (leaf=leaf, count=1)) == "oak"
    @test call(:first_rank, leaf).rank == 1
    @test call(:leaf_count, [leaf]) == 1
    # Calls of opened aliases, direct, through value and by conversion, build old type.
    empty_leaves = call(:no_leaves)
    @test isempty(empty_leaves)
    @test eltype(empty_leaves) === getglobal(fixed.mod, :Leaf)
    @test eltype(call(:no_foliage)) === getglobal(fixed.mod, :Leaf)
    @test eltype(call(:as_leaves, Any[leaf])) === getglobal(fixed.mod, :Leaf)
    @test call(:as_leaves, [leaf]) == [leaf]
    @test call(:parcel, leaf).item === leaf
    @test isempty(getglobal(fixed.mod, :NO_LEAVES))
    # Aliases with other old types open alike: fix of `Seed` is manual, so both aliases still build.
    @test isempty(call(:Rows))
    @test isempty(call(:LooseRows))
    # Caller passes declared element type: fix adds no converting constructor. Widened bound keeps integer as integer.
    @test isempty(call(:Basket, getglobal(fixed.mod, :Leaf)[]).leaves)
    @test_throws MethodError call(:Basket, Any[])
    @test call(:Weighed, leaf, 1).weight === 1
    @test call(:wrap, leaf).value === leaf
    @test call(:asserted, [leaf]) == 1
end

@testset "include that import rules cannot follow" begin
    # Computed `include` makes ExplicitImports.jl skip module: blind spot at call, and no log line in output.
    for rule in ("unused-import", "implicit-import")
        facts = @test_logs package_facts(joinpath(UI, rule, "negative"), Stage.external)
        spot = only(facts.external.blind_spots)
        text = only(file.text for file in facts.files if file.path == spot.span.file)
        @test spot.cause == Corset.External.IMPORT_SKIP
        @test startswith(
            text[spot.span.first_byte:end], "    include(string(\"dyn\", \"amic.jl\"))\n"
        )
    end
    @test isempty(
        package_facts(joinpath(UI, "unused-import", "positive"), Stage.external).external.blind_spots,
    )
end

@testset "operator-consistency distinguishes unknown and empty field reads" begin
    rule = Corset.Rules.OperatorConsistency
    package =
        package_facts(joinpath(UI, "operator-consistency", "negative"), Stage.package).package
    fixture = only(
        mod for mod in package.modules if nameof(mod) === :OperatorConsistencyNegative
    )
    for name in (:Counter, :SingletonKey, :Label)
        type = getglobal(fixture, name)
        method = only(
            site.method for site in package.methods if site.method.name === :hash &&
                Corset.Facts.argument_type(site.method, 1) === type
        )
        reads = rule.read_fields(method, type)
        if name === :Counter
            @test isa_variant(reads, rule.FieldReads.Unknown)
        else
            @test isa_variant(reads, rule.FieldReads.Known)
            @test reads.fields == (name === :SingletonKey ? Set{Symbol}() : Set([:text]))
        end
    end
end

@testset "overspecified-type edits address positional arguments" begin
    rule = Corset.Rules.OverspecifiedType
    edit = rule.ArgumentEdit(2:2, Real)
    @test edit.positions == 2:2
    @test edit.type === Real
    @test rule.edited(Tuple{typeof(identity),Int,Float64}, [edit]) ===
        Tuple{typeof(identity),Int,Real}
end

module ElementFixCases
abstract type Item end
struct Sample <: Item end
const IntegralDict = Dict{K,V} where {K<:Integer,V}
Base.eltype(::Type{Vector{Sample}}) = error("element query runs package code")
"""Stands for `collect` with package method for generators."""
gathered(::Base.Generator) = Int[]
end

@testset "abstract-element uses container parameters for write checks" begin
    (; AbstractElement) = Corset.Rules
    (; Contents, ElementValues, PlainResultAnnotation, Precision, Span) = Corset.Facts
    (; Item, Sample) = ElementFixCases
    span = Span("element-fix.jl", 1, 1, Precision.exact)
    vector = ElementValues(
        span,
        Vector{Item},
        Contents.Untyped(Vector{Sample}),
        Type[Sample],
        Type[],
        none(PlainResultAnnotation),
        false,
        false,
    )
    table = ElementValues(
        span,
        Dict{Int,Item},
        Contents.Untyped(Dict{Int,Sample}),
        Type[Pair{Int,Sample}],
        Type[],
        none(PlainResultAnnotation),
        false,
        false,
    )
    @test AbstractElement.typed_by_values(vector)
    @test AbstractElement.typed_by_values(table)
end

"""Replacement text of each edit in `rewrite`; `nothing` for refused one."""
replacements(
    rewrite::Corset.Rules.AbstractElement.Rewrite.Type
)::Union{Nothing,Vector{String}} = @match rewrite begin
    Corset.Rules.AbstractElement.Rewrite.Edits(edits) =>
        [edit.replacement for edit in edits]
    Corset.Rules.AbstractElement.Rewrite.Refused() => nothing
end

@testset "abstract-element opens element types of result annotation" begin
    rule = Corset.Rules.AbstractElement
    (; Contents, ElementValues, Precision, ResultAnnotation, Span) = Corset.Facts
    span = Span("element-fix.jl", 1, 1, Precision.exact)
    function opened(
        text::AbstractString,
        declared::Type,
        given::Type;
        returned::Type=declared,
        chosen::Bool=false,
        built::Bool=false,
        written::Bool=true,
    )::Union{Nothing,Vector{String}}
        file = Corset.Syntax.parse_file("opened.jl", "f()::$text = 1", Role.package)
        annotation = Corset.Facts.result_annotation(
            only(Corset.Facts.children_of(file.tree))
        )
        fact = ElementValues(
            span,
            declared,
            Contents.Untyped(given),
            Type[],
            Type[],
            some(ResultAnnotation(declared, Type[returned])),
            false,
            chosen,
        )
        edits = rule.annotation_edits(
            rule.Scope(
                Base,
                Set([:T]),
                Corset.Facts.optional(
                    Corset.Facts.SyntaxNode, written ? annotation : nothing
                ),
            ),
            file,
            [fact],
            [given],
            built,
        )
        return replacements(edits)
    end
    lists = Vector{Real}
    for case in (
        (text="Vector{Real}", declared=lists, given=Vector{Int}, expected="Vector{<:Real}"),
        (
            text="(Vector{Real})",
            declared=lists,
            given=Vector{Int},
            expected="Vector{<:Real}",
        ),
        (
            text="Array{Real, 1}",
            declared=lists,
            given=Vector{Int},
            expected="Array{<:Real, 1}",
        ),
        (
            text="Dict{Int, Real}",
            declared=Dict{Int,Real},
            given=Dict{Int,Int},
            expected="Dict{Int, <:Real}",
        ),
        (
            text="Union{Nothing, Vector{Real}}",
            declared=lists,
            given=Vector{Int},
            expected="Union{Nothing, Vector{<:Real}}",
        ),
        (
            text="Dict{<:Integer, Real}",
            declared=Dict{<:Integer,Real},
            given=Dict{Int,Int},
            expected="Dict{<:Integer, <:Real}",
        ),
        (
            text="Vector{Tuple{Int, Real}}",
            declared=Vector{Tuple{Int,Real}},
            given=Vector{Tuple{Int,Int}},
            expected="Vector{<:Tuple{Int, Real}}",
        ),
        (
            text="Vector{Vector{Real}}",
            declared=Vector{Vector{Real}},
            given=Vector{Vector{Int}},
            expected="Vector{<:Vector{<:Real}}",
        ),
    )
        @test opened(case.text, case.declared, case.given) == [case.expected]
    end
    @test opened("Vector{<:Real}", Vector{<:Real}, Vector{Int}) == []
    # Method has no annotation in source that fix could open.
    converted = ElementValues(
        span,
        lists,
        Contents.Untyped(Vector{Int}),
        Type[],
        Type[],
        some(ResultAnnotation(lists, Type[lists])),
        false,
        false,
    )
    bare = Corset.Syntax.parse_file("opened.jl", "f() = 1", Role.package)
    unstated = rule.Scope(Base, Set{Symbol}(), none(Corset.Facts.SyntaxNode))
    edits = rule.annotation_edits(unstated, bare, [converted], [Vector{Int}], false)
    @test isnothing(replacements(edits))
    annotation_file = Corset.Syntax.parse_file("opened.jl", "Vector{Real}", Role.package)
    root_type = only(Corset.Facts.children_of(annotation_file.tree))
    starts = UInt16[]
    scope = rule.Scope(Base, Set{Symbol}(), some(root_type))
    @test rule.opened_type!(starts, scope, annotation_file, root_type, true) ==
        Vector{<:Real}
    @test starts == [8]
    @test isempty(opened("Vector{<:Real}", Vector{<:Real}, Vector{Int}; chosen=true))
    @test opened("Vector{Real}", lists, Vector{Int}; chosen=true) == ["Vector{<:Real}"]
    # Return that chosen argument types skip.
    @test isnothing(opened("Vector{Real}", lists, Vector{Int}; returned=Any, chosen=true))
    # Definition whose source shows no annotation gives no text to edit.
    @test isnothing(opened("Vector{Real}", lists, Vector{Int}; written=false))
    # Local type parameter, unknown name, and other value that needs conversion keep annotation.
    @test isnothing(opened("Vector{T}", lists, Vector{Int}))
    @test isnothing(opened("Unknown{Real}", lists, Vector{Int}))
    @test isnothing(opened("Vector{Real}", lists, Vector{Int}; returned=UnitRange{Int}))
    @test isnothing(opened("Vector{Real}", lists, Vector{Int}; returned=Vector{Int}))
    # Fix that names concrete type makes return of that type lose its conversion.
    @test opened("Vector{Real}", lists, Vector{Int}; returned=Vector{Int}, built=true) ==
        ["Vector{<:Real}"]
    @test isnothing(
        opened("Vector{Real}", lists, Vector{Int}; returned=UnitRange{Int}, built=true)
    )
end

@testset "abstract-element takes one write in unit with chosen argument types" begin
    rule = Corset.Rules.AbstractElement
    (; Contents, ElementValues, PlainResultAnnotation, Precision, Span) = Corset.Facts
    span = Span("element-fill.jl", 1, 1, Precision.exact)
    for case in (
        (written=Type[Int], chosen=false, fills=true),
        (written=Type[Int], chosen=true, fills=true),
        (written=Type[Int, Int], chosen=false, fills=true),
        (written=Type[Int, Int], chosen=true, fills=false),
    )
        fact = ElementValues(
            span,
            Vector{Real},
            Contents.Filled(Vector{Int}),
            case.written,
            Type[],
            none(PlainResultAnnotation),
            false,
            case.chosen,
        )
        @test rule.filled_by_writes(fact) == case.fills
    end
    # Conversion that new container type passes keeps it; other conversion would copy it back.
    for case in
        ((target=AbstractVector{<:Real}, fills=true), (target=Vector{Real}, fills=false))
        fact = ElementValues(
            span,
            Vector{Real},
            Contents.Filled(Vector{Int}),
            Type[Int],
            Type[case.target],
            none(PlainResultAnnotation),
            false,
            false,
        )
        @test rule.filled_by_writes(fact) == case.fills
    end
end

@testset "abstract-element claims no proof for unseen callers" begin
    rule = Corset.Rules.AbstractElement
    (; Contents, ElementValues, PlainResultAnnotation, Precision, Span) = Corset.Facts
    span = Span("element-fill.jl", 1, 1, Precision.exact)
    for case in (
        (escapes=false, chosen=false, tier=Tier.safe),
        (escapes=false, chosen=true, tier=Tier.likely),
        (escapes=true, chosen=false, tier=Tier.breaking),
        (escapes=true, chosen=true, tier=Tier.breaking),
    )
        contents = Contents.Untyped(Vector{Int})
        fact = ElementValues(
            span,
            Vector{Real},
            contents,
            Type[],
            Type[],
            none(PlainResultAnnotation),
            case.escapes,
            case.chosen,
        )
        @test rule.element_tier([fact]) == case.tier
    end
end

@testset "abstract-element trusts Base methods only" begin
    rule = Corset.Rules.AbstractElement
    world = Base.get_world_counter()
    (; Sample) = ElementFixCases
    @test rule.reaches_base(Tuple{Type{Set},Base.Generator}, world)
    @test !rule.reaches_base(Tuple{typeof(identity)}, world)
    @test rule.collects_fill(typeof(collect), world) && rule.collects_fill(Type{Set}, world)
    @test !rule.collects_fill(typeof(ElementFixCases.gathered), world)
    @test !rule.reaches_base(Tuple{typeof(eltype),Type{Vector{Sample}}}, world)
end

@testset "abstract-element distinguishes fill types from literal types" begin
    rule = Corset.Rules.AbstractElement
    (; Contents, ElementValues, PlainResultAnnotation, Precision, Span) = Corset.Facts
    span = Span("element-fill.jl", 1, 1, Precision.exact)
    for case in (
        (contents=Contents.Filled(Vector{Int}), given=Vector{Int}, written=Vector{Int}),
        (contents=Contents.Untyped(Vector{Int}), given=Vector{Int}, written=nothing),
        (contents=Contents.Promoting(), given=nothing, written=nothing),
    )
        fact = ElementValues(
            span,
            Vector{Real},
            case.contents,
            Type[],
            Type[],
            none(PlainResultAnnotation),
            false,
            false,
        )
        @test rule.given_type(fact) === case.given
        @test rule.written_type(fact) === case.written
        @test rule.typed_by_values(fact) ==
            (isnothing(case.written) && !isnothing(case.given))
    end
end

@testset "abstract-element keeps comments inside the empty initializer" begin
    rule = Corset.Rules.AbstractElement
    file = Corset.Syntax.parse_file(
        "element-fill.jl",
        "out = Vector{#= stored type =# Real}() # fill below\nfor x in xs\n    push!(out, x)\nend\nlength(out)",
        Role.package,
    )
    assignment, loop, _ = Corset.Facts.children_of(file.tree)
    edits = rule.moved_assignment(
        file, assignment, loop, SubString("out = [x for x in xs]")
    )
    @test last(replacements(edits)) ==
        "#= stored type =#\n# fill below\nout = [x for x in xs]"
end

@testset "abstract-element keeps code sharing the fill loop's line" begin
    rule = Corset.Rules.AbstractElement
    file = Corset.Syntax.parse_file(
        "element-fill.jl",
        """
        function tally(xs)
            out = Real[] # Keep positives.
            limit = next_limit(); for x in xs
                if x > limit
                    push!(out, x)
                end
            end
            return length(out)
        end
        """,
        Role.package,
    )
    initializer = only(Corset.Facts.forms(file, "ref"))
    filling = rule.filling(file, initializer, Set{String}())
    (; assignment, loop) = something(filling)
    @test isnothing(
        replacements(
            rule.moved_assignment(
                file, assignment, loop, "out = [x for x in xs if x > limit]"
            ),
        ),
    )
end

@testset "abstract-element keeps an initializer before a jump over the fill" begin
    rule = Corset.Rules.AbstractElement
    body = """
    function tally(xs, skip)
        out = Real[]
        if skip
            @goto done
        end
        for x in xs
            if x > 0
                push!(out, x)
            end
        end
        @label done
        return length(out)
    end
    """
    file = Corset.Syntax.parse_file("element-fill.jl", body, Role.package)
    initializer = only(Corset.Facts.forms(file, "ref"))
    @test isnothing(rule.filling(file, initializer, Set{String}()))
end

@testset "abstract-element writes comprehension for loops that it can state" begin
    rule = Corset.Rules.AbstractElement
    Fills = Corset.Facts.Fills
    scope = rule.Scope(ElementFixCases, Set{Symbol}(), none(Corset.Facts.SyntaxNode))
    positive = "for x in xs\n        x > 0 && push!(out, x)\n    end"
    for case in (
        (start="out = Real[]", loop=positive, text="[x for x in xs if x > 0]"),
        (start="out = Vector{Real}()", loop=positive, text="[x for x in xs if x > 0]"),
        (start="out = Set{Real}()", loop=positive, text="Set(x for x in xs if x > 0)"),
        # Array that holds elements before loop.
        (start="out = Vector{Real}(undef, 2)", loop=positive, text=nothing),
        (start="out = Dict{Int, Real}()", loop=positive, text=nothing),
        # `push-loop` reports loop without filter.
        (
            start="out = Real[]",
            loop="for x in xs\n        push!(out, x)\n    end",
            text=nothing,
        ),
        # Comprehension compiles again for each function that caller gives.
        (
            start="out = Real[]",
            loop="for x in xs\n        x > 0 && push!(out, f(x))\n    end",
            text=nothing,
        ),
        # Closure boxes local that code binds twice.
        (
            start="low = 0\n    low = 1\n    out = Real[]",
            loop="for x in xs\n        x > low && push!(out, x)\n    end",
            text=nothing,
        ),
        # First use of list is no loop.
        (start="out = Real[]\n    push!(out, 1)", loop=positive, text=nothing),
        (start="page.items = Real[]", loop=positive, text=nothing),
    )
        file = Corset.Syntax.parse_file(
            "element-fill.jl",
            "function tally(xs, page, f::Function)\n    $(case.start)\n    $(case.loop)\n    return length(out)\nend\n",
            Role.package,
        )
        bound = Fills.bound_names([file])
        index = Fills.FileIndex(
            Fills.binding_positions(file),
            Fills.deferred_names(file),
            Fills.declared_globals(file),
            bound,
        )
        assignment = last(
            node for node in Corset.Facts.forms(file, "=") if
            Corset.Facts.kind_name(last(Corset.Facts.children_of(node))) in ("ref", "call")
        )
        container = last(Corset.Facts.children_of(assignment))
        edits = replacements(
            rule.fill_edits(
                scope,
                file,
                container,
                startswith(case.start, "out = Set") ? Set{Real} : Vector{Real},
                index,
                nothing,
                Base.get_world_counter(),
            ),
        )
        expected = isnothing(case.text) ? nothing : "out = $(case.text)"
        @test (case, isnothing(edits) ? nothing : last(edits)) == (case, expected)
    end
end

@testset "abstract-element preserves the value of a final fill loop" begin
    rule = Corset.Rules.AbstractElement
    file = Corset.Syntax.parse_file(
        "element-fill.jl",
        """
        function tally(xs)
            out = Real[]
            for x in xs
                if x > 0
                    push!(out, x)
                end
            end
        end
        """,
        Role.package,
    )
    definition = only(Corset.Facts.forms(file, "function"))
    body = last(Corset.Facts.children_of(definition))
    assignment, loop = Corset.Facts.children_of(body)
    @test isnothing(
        replacements(
            rule.moved_assignment(file, assignment, loop, "out = [x for x in xs if x > 0]")
        ),
    )
end

@testset "abstract-element indexes constructions by file and line" begin
    rule = Corset.Rules.AbstractElement
    (; Precision, Span, children_of) = Corset.Facts
    file = Corset.Syntax.parse_file(
        "element-fix.jl", "Real[1]; Real[2]\nReal[3]\n", Role.package
    )
    other = Corset.Syntax.parse_file("other-element-fix.jl", "Real[4]\n", Role.package)
    scope = rule.Scope(Base, Set{Symbol}(), none(Corset.Facts.SyntaxNode))
    line = Span(file.path, first(file.starts), first(file.starts), Precision.line)
    next = Span(file.path, file.starts[2], file.starts[2], Precision.line)
    elsewhere = Span(other.path, first(other.starts), first(other.starts), Precision.line)
    constructions = rule.Construction[]
    for (source, location) in ((file, line), (file, line), (file, next), (other, elsewhere))
        push!(
            constructions,
            (
                file=source,
                node=source.tree,
                line=location,
                scope=scope,
                elements=children_of(source.tree),
            ),
        )
    end
    @test rule.line_counts(constructions) == Dict(line => 2, next => 1, elsewhere => 1)
end

@testset "abstract-element span lookup accepts dictionary interfaces" begin
    rule = Corset.Rules.AbstractElement
    (; Contents, ElementValues, PlainResultAnnotation, Precision, Span) = Corset.Facts
    exact = Span("elements.jl", 3, 9, Precision.exact)
    line = Span(exact.file, 1, 1, Precision.line)
    known = ElementValues(
        exact,
        Vector{Real},
        Contents.Untyped(Vector{Int}),
        Type[],
        Type[],
        none(PlainResultAnnotation),
        false,
        false,
    )
    ambiguous = ElementValues(
        line,
        Vector{Real},
        Contents.Promoting(),
        Type[],
        Type[],
        none(PlainResultAnnotation),
        false,
        false,
    )
    by_span = Base.ImmutableDict(Base.ImmutableDict(exact => [known]), line => [ambiguous])
    head = Base.unwrap_unionall(Array).name
    @test rule.construction_facts(exact, line, head, by_span, true) == [known, ambiguous]
    @test isempty(rule.construction_facts(exact, line, head, by_span, false))
end

@testset "abstract-element edits preserve constructor identity" begin
    rule = Corset.Rules.AbstractElement
    scope = rule.Scope(ElementFixCases, Set{Symbol}(), none(Corset.Facts.SyntaxNode))
    file = Corset.Syntax.parse_file(
        "elements.jl",
        "IntegralDict{Int, Real}(pairs)\nDict{Int, Real}(pairs)\nVector{Real}(items)",
        Role.package,
    )
    alias, table, vector = Corset.Facts.children_of(file.tree)
    @test ElementFixCases.IntegralDict{Int,Real} === Dict{Int,Real}
    @test isnothing(rule.drop_edit(scope, file, alias, Dict{Int,Real}))
    @test rule.drop_edit(scope, file, table, Dict{Int,Real}).replacement == "Dict"
    @test rule.drop_edit(scope, file, vector, Vector{Real}).replacement == "Vector"
end

@testset "abstract-element states element type where list can come out empty" begin
    rule = Corset.Rules.AbstractElement
    scope = rule.Scope(ElementFixCases, Set{Symbol}(), none(Corset.Facts.SyntaxNode))
    for case in (
        (
            text="Real[item / 2 for item in items]",
            declared=Vector{Real},
            expected=["", "(item / 2)::Real"],
        ),
        (
            text="Real[(item, 1)[1] for item in items]",
            declared=Vector{Real},
            expected=["", "(item, 1)[1]::Real"],
        ),
        (
            text="Set{Real}(item for item in items)",
            declared=Set{Real},
            expected=["Set", "item::Real"],
        ),
        (text="Real[item, 2item]", declared=Vector{Real}, expected=[""]),
        (text="Real[items...]", declared=Vector{Real}, expected=nothing),
        (text="Vector{Real}(items)", declared=Vector{Real}, expected=nothing),
        (text="IntegralDict{Int, Real}(items)", declared=Dict{Int,Real}, expected=nothing),
    )
        file = Corset.Syntax.parse_file("elements.jl", case.text, Role.package)
        node = only(Corset.Facts.children_of(file.tree))
        head = first(Corset.Facts.children_of(node))
        stated =
            Corset.Facts.kind_name(head) == "curly" ? last(Corset.Facts.children_of(head)) :
            head
        @test replacements(rule.drop_edits(scope, file, node, case.declared, stated)) ==
            case.expected
    end
    (; Contents, ElementValues, PlainResultAnnotation, Precision, ResultAnnotation, Span) =
        Corset.Facts
    absent = none(PlainResultAnnotation)
    annotation = some(ResultAnnotation(Vector{Real}, Type[Vector{Real}]))
    for case in (
        (result=absent, escapes=false, chosen=true, needs=false),
        (result=absent, escapes=true, chosen=true, needs=true),
        (result=annotation, escapes=false, chosen=true, needs=true),
        (result=annotation, escapes=true, chosen=false, needs=false),
    )
        fact = ElementValues(
            Span("element-bound.jl", 1, 1, Precision.exact),
            Vector{Real},
            Contents.Filled(Vector{Int}),
            Type[Int],
            Type[],
            case.result,
            case.escapes,
            case.chosen,
        )
        @test rule.needs_bound([fact]) == case.needs
    end
    @test rule.bound_holds(Vector{Real})
    @test rule.bound_holds(Set{Union{Nothing,AbstractString}})
    @test !rule.bound_holds(Vector{Ref})
    @test !rule.bound_holds(Dict{Int,Real})
end

"""Fixed source of `abstract-element` cases, as callers load it."""
const FixedElements = Module(:FixedElements)
Base.include(FixedElements, joinpath(UI, "abstract-element", "positive.fixed.jl"))

@testset "abstract-element fix keeps element type of list that comes out empty" begin
    (; halves_over, halves_of, halves_in) = FixedElements.AbstractElementPositive
    for halves in (halves_over, halves_of, halves_in), values in (Real[], Real[0.5], Int[])
        found = halves(values)
        @test isempty(found)
        @test eltype(found) <: Real
    end
    @test halves_over(Real[4, 2.5]) == halves_of(Real[4, 2.5]) == [2.0, 1.25]
    @test halves_in(Real[4, 2.5]) == Set([2.0, 1.25])
end

@testset "overspecified-type checks siblings without signature edits" begin
    rule = Corset.Rules.OverspecifiedType
    package =
        package_facts(joinpath(UI, "overspecified-type", "positive"), Stage.package).package
    method = only(
        site.method for site in package.methods if
        site.method.name === :stepped && site.method.sig.parameters[2] === Int
    )
    edit = rule.ArgumentEdit(3:3, Real)
    edits = rule.MethodEdits(IdDict(method => [edit]), Base.IdSet{Method}())
    @test rule.subsets(()) === ((),)
    @test rule.edited(method.sig, ()) === method.sig
    @test rule.dispatch_safe(method, edit, edits, package.world) === true
end

"""Findings from optional-collection on a package built from test source."""
function optional_collection_findings(
    source::AbstractString
)::Vector{Corset.Facts.PlainFinding}
    return mktempdir() do directory
        name = "OptionalCollectionCases"
        # No `rand`: testset reseeds task RNG, so each testset would draw same uuid. Second load of same id
        # loads copy, which holds copy semaphore until `retire!`; next load would wait forever.
        uuid = Base.UUID(UInt128(hash(source)))
        mkpath(joinpath(directory, "src"))
        write(joinpath(directory, "Project.toml"), "name = \"$name\"\nuuid = \"$uuid\"\n")
        write(joinpath(directory, "src", "$name.jl"), "module $name\n$source\nend\n")
        facts = package_facts(directory, Stage.package)
        return Corset.Rules.OptionalCollection.findings(facts)
    end
end

@testset "optional-collection reads result annotations through Facts" begin
    found = optional_collection_findings("""
        function lookup(key::T)::Union{Nothing, Vector{Int}} where {T}
            return nothing
        end
        """)
    @test occursin("Union{Nothing, Vector{Int}}", only(found).message)
end

@testset "optional-collection flattens union members" begin
    found = optional_collection_findings("""
        const Payload = Union{Vector{Int}, Set{Int}}
        explicit(items::Union{Nothing, Union{Vector{Int}, Set{Int}}}) = items
        aliased(items::Union{Nothing, Payload}) = items
        mixed(items::Union{Nothing, Union{Vector{Int}, Int}}) = items
        """)
    @test length(found) == 2
    @test any(finding -> occursin("Payload", finding.message), found)
    @test any(
        finding -> occursin("Nothing, Union{Vector{Int}, Set{Int}", finding.message), found
    )
end

@testset "optional-collection reports distinct aliases of equal types" begin
    found = optional_collection_findings("""
        const Primary = Union{Nothing, Vector{Int}}
        const Backup = Union{Nothing, Vector{Int}}
        primary(items::Primary) = items
        repeated(items::Primary) = items
        backup(items::Backup) = items
        """)
    @test length(found) == 2
    @test count(finding -> occursin("`Primary`", finding.message), found) == 1
    @test count(finding -> occursin("`Backup`", finding.message), found) == 1
end

@testset "optional-collection checks constant fields" begin
    found = optional_collection_findings("""
        mutable struct Tagged
            const tags::Union{Nothing, Vector{String}}
        end
        """)
    @test occursin("Union{Nothing, Vector{String}}", only(found).message)
end

@testset "optional-collection reports alias named through module" begin
    found = optional_collection_findings("""
        module Inner
        const Payload = Union{Nothing, Vector{Int}}
        end
        qualified(items::Inner.Payload) = items
        again(items::Inner.Payload) = items
        """)
    @test occursin("`Inner.Payload`", only(found).message)
end

@testset "optional-collection annotation sites retain source context" begin
    rule = Corset.Rules.OptionalCollection
    facts = package_facts(joinpath(UI, "optional-collection", "positive"), Stage.package)
    sites = rule.annotation_sites(facts.package)
    field = only(
        site for site in sites if
        Corset.Facts.source(site.file, site.node) == "Union{Dict{Symbol, String}, Nothing}"
    )
    @test nameof(field.mod) === :OptionalCollectionPositive
    @test endswith(field.file.path, "OptionalCollectionPositive.jl")
end

@testset "every rule has UI tests" begin
    @test sort!([string(entry.name) for entry in Corset.Rules.REGISTRY]) == sort!(readdir(UI))
end
