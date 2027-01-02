# Unit tests for skeleton pieces that UI snapshots do not reach.

using Corset: Corset
using Corset.Facts:
    Facts,
    Span,
    Label,
    Edit,
    Fix,
    Finding,
    Precision,
    Tier,
    Confidence,
    Group,
    Role,
    IndexedPattern,
    @pattern,
    BlindSpot
using Corset.Config: Config, ConfigError, Flags, Kind, Level, Settings
using Corset.Engine: Diagnostic, Report
using Corset.Rules: REGISTRY, entry
using EvilArrays: EvilArray
using Logging: Logging, with_logger
using Moshi.Data: isa_variant
using Moshi.Match: @match
using Test: @test, @testset, @test_throws, LogRecord, TestLogger

include("helpers.jl")

"""Finding in file `name` with primary span `bytes`, causes `causes` and fix `fix`."""
function sample_finding(
    bytes::UnitRange{Int}; precision=Precision.exact, causes=Label[], fix=nothing
)::Finding
    return Finding(
        :sample,
        :kind,
        Confidence.definite,
        "headline",
        Label(Span("f.jl", first(bytes), last(bytes), precision), "primary"),
        causes,
        "reason",
        fix,
    )
end

@testset "fixes" begin
    text = "abc def"
    edit(first, last, replacement) =
        Edit(Span("f.jl", first, last, Precision.exact), replacement)
    @test Corset.Fixes.apply_edits(text, [edit(5, 7, "xyz"), edit(1, 1, "A")]) == "Abc xyz"
    @test_throws ArgumentError Corset.Fixes.apply_edits(
        text, [edit(1, 3, "x"), edit(3, 4, "y")]
    )
    @test Corset.Fixes.apply_edits(text, [edit(1, 4, ""), edit(1, 0, "new ")]) == "new def"
    # Check after fix keeps every option but `--tier`, which `check` rejects.
    @test Corset.CLI.recheck_arguments(["fix", "src", "--tier", "safe", "-A", "x"]) ==
        ["check", "src", "-A", "x"]
    @test Corset.CLI.recheck_arguments(["fix", "--tier=likely", "src"]) == ["check", "src"]
    findings = [
        sample_finding(1:1; fix=Fix("t", [edit(1, 1, "A")], Tier.safe)),
        sample_finding(5:7; fix=Fix("t", [edit(5, 7, "xyz")], Tier.breaking)),
        sample_finding(2:2; fix=Fix("t", Edit[], Tier.manual)),
        sample_finding(3:3),
    ]
    @test length(Corset.Fixes.applicable_edits(findings, Tier.safe)) == 1
    @test length(Corset.Fixes.applicable_edits(findings, Tier.manual)) == 2
    @test_throws ArgumentError Corset.Fixes.apply_edits(
        text, [edit(1, 1, "A"), Edit(Span("g.jl", 5, 7, Precision.exact), "y")]
    )
    # Fix spanning two files applies whole or not at all; overlap in either file skips it.
    moved(bytes) = Fix(
        "t",
        [edit(bytes, bytes, ""), Edit(Span("g.jl", 1, 0, Precision.exact), "x")],
        Tier.safe,
    )
    @test Corset.Fixes.applicable_edits(
        [sample_finding(1:1; fix=moved(1)), sample_finding(1:1; fix=moved(1))], Tier.safe
    ) == moved(1).edits
    # Equal insertion of two fixes (same import) applies once.
    @test Corset.Fixes.applicable_edits(
        [sample_finding(1:1; fix=moved(1)), sample_finding(3:3; fix=moved(3))], Tier.safe
    ) == [moved(1).edits; edit(3, 3, "")]
end

@testset "explicit import with use outside analyzed files gives no fact" begin
    root = joinpath(@__DIR__, "ui", "misplaced-import", "positive", "src")
    main = joinpath(root, "MisplacedImportPositive.jl")
    analysis = Corset.External.ExplicitImports.get_names_used(main)
    parsed(path) = Corset.Syntax.parse_file(path, read(path, String), Role.package)
    # `import Dates` in module file has its only use in `clock.jl`; without it, import would look unused.
    imports(files) = Corset.External.explicit_imports(
        analysis,
        Corset.External.ImportFiles(files),
        Corset.External.global_uses(analysis),
    )
    dates(files) = filter(imported -> imported.names == [:Dates], imports(files))
    @test length(dates([parsed(main), parsed(joinpath(root, "clock.jl"))])) == 1
    @test isempty(dates([parsed(main)]))
end

@testset "bare using outside analyzed files gives no statement" begin
    case = joinpath(@__DIR__, "ui", "implicit-import", "positive")
    main = joinpath(case, "src", "ImplicitImportPositive.jl")
    push!(LOAD_PATH, case)
    mod = try
        Base.require(
            Base.PkgId(
                Base.UUID("ec46480a-c2ea-4146-87ea-013ef373755c"),
                "ImplicitImportPositive",
            ),
        )
    finally
        pop!(LOAD_PATH)
    end
    analysis = Corset.External.ExplicitImports.get_names_used(main)
    files(paths::String...) = Corset.External.ImportFiles([
        Corset.Syntax.parse_file(path, read(path, String), Role.package) for path in paths
    ])
    statement(paths::String...) =
        Corset.External.bare_statement(mod, mod.LinearAlgebra, analysis, files(paths...))
    @test first(statement(main)).path == main
    @test isnothing(statement(joinpath(case, "src", "geometry.jl")))
end

@testset "ExplicitImports.jl skips" begin
    mktempdir(@__DIR__; prefix=".jl_") do directory
        write(joinpath(directory, "broken.jl"), "f(\n")
        write(joinpath(directory, "dynamic.jl"), "include(string(\"b\", \".jl\"))\n")
        main = joinpath(directory, "main.jl")
        write(
            main,
            "module M\ninclude(\"dynamic.jl\")\ninclude(\"missing.jl\")\ninclude(\"broken.jl\")\nconst later = :(include(name))\nend\n",
        )
        logger = TestLogger(; min_level=Logging.Warn)
        with_logger(() -> Corset.External.ExplicitImports.get_names_used(main), logger)
        @test all(Corset.External.skip_record, logger.logs)
        # Computed, missing, unparsable and quoted `include`; file with no name gives its own. Unparsable file gets
        # spot at its `include`, from analyzed file; out of analyzed files, at module file.
        none, analyzed = Corset.External.ImportFiles(Facts.SyntaxFile[]),
        Corset.External.ImportFiles([
            Corset.Syntax.parse_file(main, read(main, String), Role.package)
        ])
        spots = unique!([
            Corset.External.skip_spot(record, main, analyzed) for record in logger.logs
        ])
        line(spot::BlindSpot)::Int =
            count(==('\n'), read(spot.span.file, String)[1:(spot.span.first_byte - 1)]) + 1
        @test Set((basename(spot.span.file), line(spot)) for spot in spots) ==
            Set([("dynamic.jl", 1), ("main.jl", 3), ("main.jl", 4), ("main.jl", 5)])
        @test all(spot -> spot.cause == Corset.External.IMPORT_SKIP, spots)
        failed = only(record for record in logger.logs if haskey(record.kwargs, :file))
        @test Corset.External.skip_spot(failed, main, analyzed).span ==
            Span(main, 54, 73, Precision.exact)
        @test Corset.External.skip_spot(failed, main, none).span ==
            Span(main, 1, 1, Precision.line)
        # Text of analyzed file serves line lookup.
        text = "x = 1\ninclude(name)\n"
        file = Corset.Syntax.parse_file(
            joinpath(directory, "absent.jl"), text, Role.package
        )
        record = LogRecord(
            Logging.Warn,
            "Dynamic `include` found at $(file.path):2:1; not recursing",
            Corset.External.ExplicitImports,
            nothing,
            :id,
            "",
            0,
            NamedTuple(),
        )
        @test Corset.External.skip_spot(
            record, main, Corset.External.ImportFiles([file])
        ).span == Span(file.path, 7, 7, Precision.line)
        # Warning with no place: blind spot at module file.
        limit = LogRecord(
            Logging.Warn,
            "default_param_context reached recursion limit",
            Corset.External.ExplicitImports,
            nothing,
            :id,
            "",
            0,
            (leaf=1,),
        )
        @test Corset.External.skip_spot(limit, main, none).span ==
            Span(main, 1, 1, Precision.line)
        # Record of other module passes on to outer logger.
        other, outer = LogRecord(
            Logging.Warn, "other", Base, nothing, :id, "", 0, NamedTuple()
        ),
        TestLogger(; min_level=Logging.Warn)
        @test !Corset.External.skip_record(other)
        @test Corset.External.import_spots!(outer, [logger.logs; other], main, analyzed) ==
            spots
        @test only(outer.logs).message == "other" && only(outer.logs)._module === Base
        # ExplicitImports.jl drops lines from off marker up to on marker, so it numbers later lines lower.
        marked = joinpath(directory, "marked.jl")
        write(
            marked,
            "module N\n#! explicit-imports: off\nusing Hidden\n#! explicit-imports: on\ninclude(name)\nend\n",
        )
        logger = TestLogger(; min_level=Logging.Warn)
        with_logger(() -> Corset.External.ExplicitImports.get_names_used(marked), logger)
        @test Corset.External.skip_spot(only(logger.logs), marked, none).span ==
            Span(marked, 72, 72, Precision.line)
        @test Corset.External.kept_lines(
            "a\n #! explicit-imports: off\nb\n#! explicit-imports: on\nc\n"
        ) == [1, 4, 5]
    end
end

@testset "render" begin
    text = "a = 1\nb = 2\nc = 3\nd = 4\ne = 5\n"
    sources = Dict("f.jl" => text, "g.jl" => "x = 1\ny = 2\n")
    settings = Config.settings(nothing, Flags(), REGISTRY)
    shown(finding::Finding, texts::Dict{String,String})::String = sprint(
        io -> Corset.Render.render(
            io,
            Diagnostic(finding, Level.warn, "test"),
            Report([], settings, ".", texts, 0, 0, [], []),
            false,
        ),
    )
    render(finding::Finding)::String = shown(finding, sources)
    adjacent = render(
        sample_finding(13:17; causes=[Label(Span("f.jl", 1, 5, Precision.exact), "cause")])
    )
    @test occursin("2 | b = 2", adjacent)
    gap = render(
        sample_finding(25:29; causes=[Label(Span("f.jl", 1, 5, Precision.exact), "cause")])
    )
    @test occursin("...", gap)
    whole_line = render(sample_finding(15:15; precision=Precision.line))
    @test occursin("  | ^^^^^ primary", whole_line)
    multi_line = render(sample_finding(1:9))
    @test occursin("  | ^^^^^ primary", multi_line)
    # Cause in other file gets own snippet, with its own lines; once drew on primary file text.
    elsewhere = render(
        sample_finding(
            13:17;
            causes=[
                Label(Span("g.jl", 7, 7, Precision.exact), "there"),
                Label(Span("f.jl", 1, 1, Precision.exact), "here"),
            ],
        ),
    )
    @test occursin(
        " --> f.jl:3:1\n  |\n1 | a = 1\n  | - here\n2 | b = 2\n3 | c = 3\n  | ^^^^^ primary\n  |\n ::: g.jl:2:1\n  |\n2 | y = 2\n  | - there\n  |\n  = why",
        elsewhere,
    )
    # File outside root prints from home: `../` chain read only from root.
    package = joinpath(homedir(), "work", "Package")
    @test Corset.Render.shown_path(joinpath(package, "src", "a.jl"), package) ==
        joinpath("src", "a.jl")
    @test Corset.Render.shown_path(
        joinpath(homedir(), "depot", "Dep", "dep.jl"), package
    ) == joinpath("~", "depot", "Dep", "dep.jl")
    @test Corset.Render.shown_path(joinpath(package, "..notes", "b.jl"), package) ==
        joinpath("..notes", "b.jl")
    @test Corset.Render.shown_path("/opt/elsewhere/c.jl", package) == "/opt/elsewhere/c.jl"
    @test Corset.Render.line_text("x\r\n", [1, 4], 1) == "x"
    tabbed = "\ty = 1\n"
    @test occursin(
        "1 |     y = 1\n  |     ^ primary",
        shown(sample_finding(2:2), Dict("f.jl" => tabbed)),
    )
    # Report holds line starts, so position costs no scan of its file; JSON output once scanned file twice per label.
    long = Report([], settings, ".", Dict("long.jl" => "x = 1\n"^1000), 0, 0, [], [])
    @test long.starts["long.jl"] == Facts.line_starts(long.sources["long.jl"])
    Corset.Render.line_column(long, "long.jl", 3001)
    @test Corset.Render.line_column(long, "long.jl", 3001) == (501, 1) &&
        @allocated(Corset.Render.line_column(long, "long.jl", 3001)) < 1000
end

@testset "widened arguments take offset vectors" begin
    key, other = (
        Corset.Baseline.Key("rule", "f.jl", "f", snippet) for snippet in ("a", "b")
    )
    @test Corset.Baseline.cover(Dict(key => 1), EvilArray([key, other])) ==
        ([true, false], Corset.Baseline.Key[])
    @test Corset.Rules.Docstring.as_docstring("# note\n", EvilArray([1:6]), "") ==
        "\"\"\"note\"\"\""
    @test_throws ArgumentError Corset.Render.line_text("a\nb", EvilArray([1, 3]), 1)
    instance = Base.method_instance(first, (Vector{Int},))
    site = Facts.MethodSite(
        instance.def,
        Corset.Syntax.parse_file("f.jl", "f(x) = x\n", Role.package),
        nothing,
        Span("f.jl", 1, 1, Precision.line),
    )
    nodes = Union{Nothing,Facts.SyntaxNode}[nothing]
    @test_throws ArgumentError Corset.Inference.spans(
        only(code_lowered(first, (Vector{Int},))), instance, site, EvilArray([1, 4]), nodes
    )
end

@testset "swapped types keep element types of caller" begin
    @test Corset.Widening.with_swaps([Int, Float64], Dict(1 => Float32), (1,)) ==
        Any[Float32, Float64]
end

"""Match each call in `file` against `indexed` without collecting candidates."""
function scan_call_matches(
    file::Facts.SyntaxFile, indexed::IndexedPattern
)::Vector{Facts.Match}
    found = Facts.Match[]
    for node in Facts.forms(file, "call")
        Facts.try_match!(found, indexed, node)
    end
    return found
end

"""Kinds of `indexed` roots that take any node, and head names of each other kind; throws for `Every`."""
function root_kinds(
    indexed::IndexedPattern
)::@NamedTuple{
    unfiltered::Set{Corset.Syntax.JS.Kind}, heads::Dict{Corset.Syntax.JS.Kind,Set{Symbol}}
}
    return @match indexed.roots begin
        Facts.Roots.Kinds(; unfiltered, heads) => (; unfiltered, heads)
    end
end

@testset "facts" begin
    @test isa_variant(IndexedPattern(@pattern {x}).roots, Facts.Roots.Every)
    @test isa_variant(IndexedPattern(@pattern ~or(f({x}), {y})).roots, Facts.Roots.Every)
    mixed = root_kinds(IndexedPattern(@pattern ~or(f({x}), g({x}), [], {a}.b({x}), h({x}))))
    @test mixed.heads[Corset.Syntax.JS.K"call"] == Set([:f, :g, :b, :h])
    # Root keys on last written name, so module path keeps filter: `Dates.now()` alternative once tried every call.
    stamped = IndexedPattern(
        @pattern ~or(
            now(),
            Dates.now(),
            ENV[{_}],
            Sys.CPU_THREADS,
            Turing.@addlogprob!({_}...),
            raw"x",
        )
    )
    @test isempty(stamped.roots.unfiltered)
    @test stamped.roots.heads == Dict(
        Corset.Syntax.JS.K"call" => Set([:now]),
        Corset.Syntax.JS.K"ref" => Set([:ENV]),
        Corset.Syntax.JS.K"." => Set([:CPU_THREADS]),
        Corset.Syntax.JS.K"macrocall" => Set(Symbol.(["@addlogprob!", "@raw_str"])),
    )
    @test root_kinds(IndexedPattern(@pattern {f}(1))).unfiltered ==
        Set([Corset.Syntax.JS.K"call"])
    @test root_kinds(IndexedPattern(@pattern {a}.{b})).unfiltered ==
        Set([Corset.Syntax.JS.K"."])
    # Relative import path holds leaf `.` nodes, which once crashed root name lookup.
    code = Corset.Syntax.parse_file(
        "t.jl",
        "using ..Facts: x\nimport .A\nDates.now()\nnow()\nMine.later()\nENV[\"a\"]\nx[1]\nSys.CPU_THREADS\nTuring.@addlogprob!(1)\nraw\"x\"\n" *
        "f(1)\n"^1000,
        Role.package,
    )
    dated = IndexedPattern(@pattern Dates.now())
    @test length(Facts.matches(code, stamped)) == 6 &&
        length(Facts.matches(code, dated)) == 1
    # Unrelated calls cost no match attempt: 1000 Argus matches allocate megabytes.
    @test @allocated(Facts.matches(code, dated)) < 10_000
    # All calls reach matcher, but none match. Compare allocation with a direct scan of same calls.
    many_calls = Corset.Syntax.parse_file("calls.jl", "g(2)\n"^4096, Role.package)
    any_head = IndexedPattern(@pattern {f}(1))
    @test isempty(scan_call_matches(many_calls, any_head))
    @test isempty(Facts.matches(many_calls, any_head))
    @test @allocated(Facts.matches(many_calls, any_head)) <=
        @allocated(scan_call_matches(many_calls, any_head)) + 4096
    @test mixed.unfiltered == Set([Corset.Syntax.JS.K"vect"])
    @test root_kinds(IndexedPattern(@pattern ~or(f({x}), g({x})))).heads[Corset.Syntax.JS.K"call"] ==
        Set([:f, :g])
    # Alternative with any head lifts head filter of its kind.
    @test root_kinds(IndexedPattern(@pattern ~or(f({x}), {g}(1)))) == (
        unfiltered=Set([Corset.Syntax.JS.K"call"]),
        heads=Dict{Corset.Syntax.JS.Kind,Set{Symbol}}(),
    )
    operator_pattern = @pattern {left} ≎ {right}
    operator_code = Corset.Syntax.parse_file("operators.jl", "1 + 2\n3 * 4\n", Role.package)
    @test [
        Facts.source(operator_code, match.node) for
        match in Facts.matches(operator_code, IndexedPattern(operator_pattern))
    ] == ["1 + 2", "3 * 4"]
    file = Corset.Syntax.parse_file("f.jl", "g(1)\n", Role.package)
    @test length(Facts.matches(file, IndexedPattern(@pattern {x}))) > 1
    exact = only(Facts.matches(file, IndexedPattern(@pattern g({x}))))
    @test Facts.source(file, Facts.binding(exact, :x)) == "1"
    call_kind = Corset.Syntax.JS.K"call"
    overlapping = Facts.Roots.Kinds(;
        unfiltered=Set([call_kind]), heads=Dict(call_kind => Set([:g]))
    )
    @test length(Facts.matches(file, IndexedPattern(@pattern(g({x})), overlapping))) == 1
    # Parse keeps line starts, so line lookup scans no text: ExplicitImports.jl row once scanned whole file.
    long = Corset.Syntax.parse_file("long.jl", "x = 1\n"^1000, Role.package)
    rows = Corset.External.ImportFiles([long])
    @test long.starts == Facts.line_starts(long.text) &&
        Corset.External.location_span("long.jl:501:1", "x", rows) ==
          Span("long.jl", 3001, 3001, Precision.exact)
    @test @allocated(Corset.External.location_span("long.jl:501:1", "x", rows)) < 2000
    # Off marker shifts ExplicitImports.jl line numbers, marker lines inside string too; file without marker keeps numbering.
    marked = Corset.Syntax.parse_file(
        "marked.jl",
        "#! explicit-imports: off\na = 1\n#! explicit-imports: on\nx = 1\n",
        Role.package,
    )
    @test Corset.External.location_span(
        "marked.jl:2:1", "x", Corset.External.ImportFiles([marked])
    ) == Span("marked.jl", 56, 56, Precision.exact)
    quoted = Corset.Syntax.parse_file(
        "quoted.jl",
        "s = \"\"\"\n#! explicit-imports: off\nhidden\n#! explicit-imports: on\n\"\"\"\nx = 1\n",
        Role.package,
    )
    @test Corset.External.location_span(
        "quoted.jl:4:1", "x", Corset.External.ImportFiles([quoted])
    ) == Span("quoted.jl", 69, 69, Precision.exact)
    # Macro name written `var"@name"`: location points at `@` itself.
    named = Corset.Syntax.parse_file(
        "named.jl", "const var\"@meta\" = Base.var\"@inline\"\n", Role.package
    )
    @test Corset.External.location_span(
        "named.jl:1:11", "@meta", Corset.External.ImportFiles([named])
    ) == Span("named.jl", 11, 15, Precision.exact)
    @test isempty(rows.lines)
    @test Facts.identifier_name(only(Facts.leaves(file, "Integer"))) === nothing
    @test isempty(Facts.children_of(only(Facts.leaves(file, "Integer"))))
    text = "a = :(b = 1)\nc = :(f(\$(d = 2)))\n@dsl {e} = 3\n@test (g = 4)\nquote quote \$(h = 5) end end\n"
    quoted = Corset.Syntax.parse_file("q.jl", text, Role.package)
    @test [Facts.source(quoted, node) for node in Facts.forms(quoted, "=")] == ["a = :(b = 1)", "c = :(f(\$(d = 2)))", "(d = 2)", "(g = 4)"]
    # Grouping parentheses belong to parent in JuliaSyntax tree; source keeps them, span does not.
    grouped = Corset.Syntax.parse_file(
        "g.jl", "f((x), y, (( a + b )), (c, d), (p)(q))\n", Role.package
    )
    call = first(Facts.forms(grouped, "call"))
    @test [Facts.source(grouped, node) for node in Facts.children_of(call)] == ["f", "(x)", "y", "(( a + b ))", "(c, d)", "(p)(q)"]
    @test [
        Facts.source(grouped, node) for
        node in Facts.children_of(Facts.children_of(call)[6])
    ] == ["(p)", "q"]
    @test Facts.span(grouped, Facts.children_of(call)[2]).first_byte == 4
    wrapped = "( #= é =# ((answer)) )"
    parens = Corset.Syntax.JS.parsestmt(Corset.Syntax.JS.GreenNode, wrapped)
    @test Corset.Syntax.content(wrapped, parens, 1) == findfirst("answer", wrapped)
    @test @allocated(Corset.Syntax.content(wrapped, parens, 1)) < 64
    # Parse error leaves empty parentheses: they group nothing.
    @test isempty(Corset.Syntax.parse_file("e.jl", "x = (end)\n", Role.package).groups)
    # Children are shared with tree: mutation must fail loud.
    @test_throws MethodError push!(Facts.children_of(call), call)
    # String macro name has no `@`; at file start, byte before it does not exist.
    macros = Corset.Syntax.parse_file(
        "m.jl", "raw\"x\"\n@async f()\nThreads.@async f()\n@. x + 1\n", Role.package
    )
    @test [Facts.macro_name(macros, node) for node in Facts.forms(macros, "macrocall")] == ["raw", "@async", "Threads.@async", "@."]
    # Base macro reads module path as written; macro of other module and other nodes give `nothing`.
    calls = Corset.Syntax.parse_file(
        "c.jl",
        "@spawn f()\nBase.Threads.@spawn f()\n@Threads.spawn f()\nMine.@spawn f()\n",
        Role.package,
    )
    @test [Facts.base_macro(node) for node in Facts.forms(calls, "macrocall")] == ["@spawn", "@spawn", "@spawn", nothing]
    @test isnothing(Facts.base_macro(only(Facts.forms(calls, "toplevel"))))
    # Call head reads Base module path as written; function of other module gives `nothing`.
    heads = Corset.Syntax.parse_file(
        "h.jl",
        "error(1)\nBase.include(@__MODULE__, \"c.jl\")\nCore.Task(f)\nMine.error(1)\na == b\n",
        Role.package,
    )
    @test [Facts.call_head(node) for node in Facts.forms(heads, "call")] == ["error", "include", "Task", nothing, "=="]
    @test length(Facts.include_calls(heads)) == 1
    paths = Corset.Syntax.parse_file(
        joinpath(@__DIR__, "paths.jl"),
        """
        include(joinpath(joinpath("sub", "nested"), "part.jl"))
        include(joinpath())
        include(joinpath("sub", name, "part.jl"))
        """,
        Role.package,
    )
    @test [Facts.include_target(paths, call) for call in Facts.include_calls(paths)] == [joinpath(@__DIR__, "sub", "nested", "part.jl"), nothing, nothing]
    if Sys.iswindows()
        drive = Corset.Syntax.parse_file(
            raw"C:\repo\src\entry.jl",
            raw"""include(joinpath(raw"D:\unused", raw"c:part.jl"))""",
            Role.package,
        )
        @test Facts.include_target(drive, only(Facts.include_calls(drive))) ==
            raw"C:\repo\src\part.jl"
    end
    # Version tests settle on running Julia and every later release; platform tests and future bounds stay open.
    conditions = [
        "isdefined(Base, :get_extension)" => true,
        "!isdefined(Core, :get_extension)" => nothing,
        "isdefined(Base, :no_such_name)" => nothing,
        "isdefined(Base, :(a.b))" => nothing,
        "isdefined(Mine, :x)" => nothing,
        "!isdefined(Base, :get_extension)" => false,
        "VERSION >= v\"1.9\"" => true,
        "v\"1.9\" <= VERSION" => true,
        "VERSION < v\"1.9\"" => false,
        "VERSION < v\"99\"" => nothing,
        "VERSION >= v\"99\"" => nothing,
        "VERSION < x" => nothing,
        "a < b" => nothing,
        "VERSION == v\"1.9\"" => nothing,
        "Sys.iswindows()" => nothing,
        "VERSION < v\"1.9\" && Sys.iswindows()" => false,
        "VERSION >= v\"1.9\" || x" => true,
        "VERSION > v\"1.0\" && isdefined(Base, :get_extension)" => true,
        "VERSION <= v\"1.0\" || VERSION < v\"1.9\"" => false,
        "x && y" => nothing,
        "!x" => nothing,
    ]
    for (text, expected) in conditions
        @test Facts.settled(
            Facts.children_of(
                Corset.Syntax.parse_file("v.jl", text * "\n", Role.package).tree
            )[1],
        ) === expected
    end
    branches = Corset.Syntax.parse_file(
        "i.jl",
        """
if VERSION < v"1.9"
    include("old.jl")
elseif VERSION >= v"1.9"
    include("new.jl")
else
    include("old.jl")
end
if Sys.iswindows()
    include("windows.jl")
end
""",
        Role.package,
    )
    @test [Facts.source(branches, call) for call in Facts.include_calls(branches)] == ["include(\"new.jl\")", "include(\"windows.jl\")"]
    # Binding sites: destructured names bind; anonymous `::T` binds nothing.
    bound = Corset.Syntax.parse_file(
        "b.jl",
        "f(::Int, (a, b), c::Int = 1; d = 2, e...) = 1\ntmp, (other, x...) = pair\nfor (i, item) in pairs end\n(; k, l) = nt\nv[1] = 2\n",
        Role.package,
    )
    @test [Facts.identifier_name(site.name) for site in bound.bindings] == ["a", "b", "c", "d", "e", "tmp", "other", "x", "k", "l", "i", "item", "f"]
    # Normalized source: layout run becomes one space; comments drop; string contents and significant spaces stay.
    shapes = Corset.Syntax.parse_file(
        "n.jl", "a = [1 -2]\nb = [1 - 2]\nc = x == \"a  b\" #= c =#  &&  y\n", Role.package
    )
    @test [Facts.normalized_source(shapes, node) for node in Facts.forms(shapes, "=")] == ["a = [1 -2]", "b = [1 - 2]", "c = x == \"a  b\" && y"]
    # Discarded value: branch, chain tail, `let` and `begin` body follow their construct; conditions and results stay used.
    flow = Corset.Syntax.parse_file(
        "d.jl",
        """
for t in ts
    ready(t) && @async run(t)
    if a
        b ? c() : d()
    elseif e
        let g = 1
            begin
                h()
            end
        end
    end
end
f(x) = x > 0 || k()
y = p ? q() : r()
if s() || u()
    v()
end
w = let
    m()
end
""",
        Role.package,
    )
    gone = [
        Facts.source(flow, node) for kind in ("call", "macrocall") for
        node in Facts.forms(flow, kind) if Facts.discarded(node)
    ]
    @test sort(gone) == ["@async run(t)", "c()", "d()", "h()", "v()"]
    # File value: `include` returns last top-level statement, also from inside `begin`.
    tail = Corset.Syntax.parse_file(
        "t.jl", "f() || g()\nbegin\n    h()\nend\n", Role.package
    )
    @test [
        Facts.source(tail, node) => Facts.discarded(node) for
        node in Facts.forms(tail, "call")
    ] == ["f()" => false, "g()" => true, "h()" => false]
end

@testset "canonical type text" begin
    text(type::Any)::String = string(Facts.canonical_type(type))
    variable(name::String, bound::Any=Any)::TypeVar = TypeVar(Symbol(name), bound)
    A, B, M = variable("A"), variable("B"), variable("M")
    # Lowering numbers anonymous variables per session (`#s812`): text of each session must agree.
    first_real, second_real = variable("#s812", Real), variable("#s5", Real)
    @test text(UnionAll(first_real, Tuple{Vector{first_real},first_real})) ==
        "Tuple{Vector{var\"#s2\"}, var\"#s2\"} where var\"#s2\"<:Real"
    @test text(UnionAll(second_real, Tuple{Vector{second_real},second_real})) ==
        "Tuple{Vector{var\"#s2\"}, var\"#s2\"} where var\"#s2\"<:Real"
    # Variable takes name of parameter it fills; number tells two apart.
    @test text(UnionAll(A, UnionAll(B, Tuple{Vector{A},Set{B}}))) ==
        "Tuple{Vector{T}, Set{T2}} where {T, T2}"
    # Variable comes after variables its bound names.
    bounded = TypeVar(:B, AbstractVector{A})
    @test text(UnionAll(A, UnionAll(bounded, Tuple{Vector{bounded},A}))) ==
        "Tuple{Vector{T2}, T} where {T, T2<:AbstractVector{T}}"
    @test text(UnionAll(A, UnionAll(M, Tuple{Vararg{A,M}}))) == "NTuple{N, T} where {T, N}"
    @test text(UnionAll(A, Tuple{Vararg{A}})) == "Tuple{Vararg{T}} where T"
    @test text(UnionAll(A, Union{Vector{A},Set{A}})) == "Union{Set{T}, Vector{T}} where T"
    inner = TypeVar(:W, A)
    @test text(UnionAll(A, Tuple{A,UnionAll(inner, Vector{inner})})) ==
        "Tuple{T, Vector{T2} where T2<:T} where T"
    # Copy of type name becomes type name itself.
    @test Facts.canonical_type(UnionAll(A, UnionAll(B, Array{A,B}))) === Array
    @test Facts.canonical_type(UnionAll(A, Vector{A})) === Vector
    for type in (Tuple{Int,Vector}, AbstractVecOrMat, Vector{<:Real}, Tuple{Vararg})
        @test Facts.canonical_type(type) == type
    end
end

@testset "engine" begin
    mktempdir(@__DIR__; prefix=".jl_") do directory
        write(joinpath(directory, "a.jl"), "x ≈ 0\n")
        write(joinpath(directory, "notes.txt"), "x ≈ 0\n")
        report = Corset.Engine.check(directory)
        @test [diagnostic.finding.rule for diagnostic in report.diagnostics] == [Symbol("approx-zero")]
        @test report.settings.kind == Kind.application
        @test Corset.Engine.failed(report)
        @test_throws ArgumentError Corset.Rules.entry(:no_such_check)
    end
end

"""Paths, relative to `root`, of files `Discovery.discover` picks for `path`."""
discovered(root::String, path::String=root)::Vector{String} = [
    relpath(file.path, root) for
    file in Corset.Discovery.discover(path; environment=nothing).files
]

"""Flags that allow every rule after `syntax` stage, so run loads no package: discovery fixtures are not loadable."""
const SYNTAX_ONLY = Corset.Config.Flags(;
    levels=[
        string(entry.name) => Corset.Config.Level.allow for
        entry in Corset.Rules.REGISTRY if entry.fix_stage != Corset.Facts.Stage.syntax
    ],
)

@testset "fix stage" begin
    @test_throws ArgumentError Facts.RuleEntry(
        :early,
        Group.readability,
        Int[],
        Facts.Stage.inference,
        Facts.Stage.syntax,
        identity,
    )
    # Registry builds entries at precompile time, where coverage cannot see them.
    @test Facts.RuleEntry(:same, Group.readability, Int[], Facts.Stage.syntax, identity).fix_stage ==
        Facts.Stage.syntax
    @test Facts.RuleEntry(
        :later,
        Group.readability,
        Int[],
        Facts.Stage.syntax,
        Facts.Stage.inference,
        identity,
    ).fix_stage == Facts.Stage.inference
    # `annotation` alone needs inference facts for its fix, though its findings read syntax only.
    alone = Dict{String,Config.LevelSetting}(
        string(rule.name) => Config.LevelSetting(Level.allow, "test") for
        rule in REGISTRY if rule.name != :annotation
    )
    settings = Settings(;
        kind=Kind.library,
        confidence=Confidence.definite,
        tier=Tier.likely,
        levels=alone,
        deny_warnings=false,
        syntax_only=false,
        effects=false,
        bans=Facts.Ban[],
    )
    @test Corset.Engine.wants(settings, Facts.Stage.inference)
    @test Corset.Engine.needs_package(settings)
    none = Settings(;
        kind=Kind.library,
        confidence=Confidence.definite,
        tier=Tier.likely,
        levels=merge(alone, Dict("annotation" => Config.LevelSetting(Level.allow, "test"))),
        deny_warnings=false,
        syntax_only=false,
        effects=false,
        bans=Facts.Ban[],
    )
    @test !Corset.Engine.wants(none, Facts.Stage.inference)
    @test !Corset.Engine.needs_package(none)
end

@testset "defined name" begin
    # Parenthesized operator once lost exact method site: `(==)` never matched method name `==`.
    text = "Base.:(==)(a, b) = true\nBase.:+(a, b) = a\nfunction Base.show(io, x) end\n(!=)(a, b) = false\nlocal_name(x) = x\n"
    # Infix definition once named its first argument; callable object method named its instance.
    text *= "left ⊕ right = left\n(s::S)(x) = x\n(::S{T})(x) where {T} = x\n"
    file = Corset.Syntax.parse_file("names.jl", text, Role.package)
    definitions = Corset.Facts.forms(file, "function")
    @test [Corset.Package.defined_name(file, node) for node in definitions] == ["==", "+", "show", "!=", "local_name", "⊕", "S", "S"]
    @test [
        Facts.source(file, node) for node in Facts.signature(definitions[6]).arguments
    ] == ["left", "right"]
    # Infix operator is no parameter; callable object binds instance and defines no name.
    bound = Corset.Syntax.parse_file(
        "bound.jl", "left ⊕ right = left\n(s::S)(x) = x\n", Role.package
    )
    @test [(Facts.source(bound, site.name), site.kind) for site in bound.bindings] == [
        ("left", Facts.BindingKind.parameter),
        ("right", Facts.BindingKind.parameter),
        ("s", Facts.BindingKind.parameter),
        ("x", Facts.BindingKind.parameter),
        ("⊕", Facts.BindingKind.definition),
    ]
end

@testset "discovery" begin
    mktempdir(@__DIR__; prefix=".jl_") do root
        files = Dict(
            "Project.toml" => "name = \"Pkg\"\n\n[weakdeps]\nA = \"$(Base.UUID(rand(UInt128)))\"\nB = \"$(Base.UUID(rand(UInt128)))\"\n\n[extensions]\nFlatExt = \"A\"\nNestedExt = \"B\"\n\n[preferences.Corset]\nkind = \"library\"\n",
            "src/Pkg.jl" => "module Pkg\ninclude(\"a.jl\")\ninclude(joinpath(@__DIR__, \"sub\", \"b.jl\"))\ninclude(name)\ninclude(\"gone.jl\")\nend\n",
            "src/a.jl" => "include(\"a.jl\")\n",
            "src/sub/b.jl" => "x = 1\n",
            "src/orphan.jl" => "y = 2\n",
            "ext/FlatExt.jl" => "module FlatExt end\n",
            "ext/NestedExt/NestedExt.jl" => "module NestedExt end\n",
            "test/runtests.jl" => "include(\"cases.jl\")\n",
            "test/cases.jl" => "z = 3\n",
            "test/fixtures/bad.jl" => "x ≈ 0\n",
            ".hidden/c.jl" => "w = 4\n",
            "lib/Other/Project.toml" => "",
            "lib/Other/d.jl" => "v = 5\n",
            "scripts/e.jl" => "u = 6\n",
        )
        for (path, text) in files
            mkpath(dirname(joinpath(root, path)))
            write(joinpath(root, path), text)
        end
        @test discovered(root) == [
            "src/Pkg.jl",
            "ext/FlatExt.jl",
            "ext/NestedExt/NestedExt.jl",
            "test/runtests.jl",
            "src/a.jl",
            "src/sub/b.jl",
            "test/cases.jl",
        ]
        roles = [
            (relpath(file.path, root), file.role) for
            file in Corset.Discovery.discover(root; environment=nothing).files
        ]
        @test sort!([path for (path, role) in roles if role == Role.package]) == [
            "ext/FlatExt.jl",
            "ext/NestedExt/NestedExt.jl",
            "src/Pkg.jl",
            "src/a.jl",
            "src/sub/b.jl",
        ]
        @test only(
            Corset.Discovery.discover(joinpath(root, "lib", "Other"); environment=nothing).files,
        ).role == Role.script
        @test [
            spot.cause for
            spot in Corset.Discovery.discover(root; environment=nothing).blind_spots
        ] == ["include with computed path", "include of missing file"]
        @test discovered(root, joinpath(root, "src", "a.jl")) == ["src/a.jl"]
        @test [
            relpath(entry, root) for
            entry in Corset.Discovery.discover(root; environment=nothing).entries
        ] == [
            "src/Pkg.jl", "ext/FlatExt.jl", "ext/NestedExt/NestedExt.jl", "test/runtests.jl"
        ]
        @test Corset.Discovery.discover(
            joinpath(root, "src", "a.jl"); environment=nothing
        ).entries == [joinpath(root, "src", "a.jl")]
        @test isempty(
            Corset.Discovery.discover(joinpath(root, "scripts"); environment=nothing).entries,
        )
        @test sprint(
            Corset.Render.render_coverage, Corset.Engine.check(root; flags=SYNTAX_ONLY)
        ) == """
coverage: analyzed 7 files; skipped 2 (include of missing file: 1, include with computed path: 1)
  - src/Pkg.jl:5:1: include of missing file
  - src/Pkg.jl:4:1: include with computed path
"""
        rm(joinpath(root, "Project.toml"))
        @test all(
            file -> file.role == Role.script,
            Corset.Discovery.discover(root; environment=nothing).files,
        )
        @test discovered(root) == [
            "ext/FlatExt.jl",
            "ext/NestedExt/NestedExt.jl",
            "scripts/e.jl",
            "src/Pkg.jl",
            "src/a.jl",
            "src/orphan.jl",
            "src/sub/b.jl",
            "test/cases.jl",
            "test/fixtures/bad.jl",
            "test/runtests.jl",
        ]
        write(joinpath(root, "Project.toml"), "name = \"Missing\"\n")
        @test_throws Corset.Config.ConfigError Corset.Discovery.discover(
            root; environment=nothing
        )
        # Broken Project.toml stops every run inside project, as in Cargo.
        write(
            joinpath(root, "Project.toml"),
            "name = \"Pkg\"\n\n[weakdeps]\nC = \"$(Base.UUID(rand(UInt128)))\"\n\n[extensions]\nGoneExt = \"C\"\n\n[preferences.Corset]\nkind = \"library\"\n",
        )
        @test_throws "extension GoneExt has no file ext/GoneExt.jl" Corset.Discovery.discover(
            root; environment=nothing
        )
        @test_throws "extension GoneExt has no file ext/GoneExt.jl" Corset.Engine.check(
            joinpath(root, "src"); flags=SYNTAX_ONLY
        )
        write(
            joinpath(root, "Project.toml"),
            "name = \"Pkg\"\n\n[weakdeps]\nA = \"$(Base.UUID(rand(UInt128)))\"\nB = \"$(Base.UUID(rand(UInt128)))\"\n\n[extensions]\nFlatExt = [\"A\", \"B\"]\n",
        )
        @test [
            id.name for id in
            only(Corset.Discovery.project_facts(root; environment=nothing).extensions).triggers
        ] == ["A", "B"]
        # TOML parses empty list as `Vector{Any}`; extension without trigger never loads.
        write(
            joinpath(root, "Project.toml"), "name = \"Pkg\"\n\n[extensions]\nFlatExt = []\n"
        )
        @test_throws "extension FlatExt needs trigger name or list of names" Corset.Discovery.discover(
            root; environment=nothing
        )
    end
end

"""
Entry of package `name` with computed includes: loop, branch, function body and macro argument, which load can skip;
file beside package root, outside project, which load always includes; quoted include, which is data.
"""
loop_entry(name::String)::String = """
module $name
for part in ("a", "b")
    include("\$part.jl")
end
if get(ENV, "CORSET_EXTRA", "0") == "1"
    include(string("c", ".jl"))
end
load_c() = include(string("c", ".jl"))
include(joinpath(dirname(dirname(@__DIR__)), string("shared", ".jl")))
const later = :(include(string("c", ".jl")))
@eval include(string("c", ".jl"))
end
"""

@testset "computed includes resolve from precompile cache" begin
    # `a.jl` includes `e.jl` only when called: cache omits it, discovery follows it.
    parts = [
        "src/a.jl" => "load_e() = include(\"e.jl\")\n",
        "src/b.jl" => "b = 1\n",
        "src/c.jl" => "c = 1\n",
        "src/e.jl" => "e = 1\n",
    ]
    extension =
        "ext/LoopsExt.jl" => "module LoopsExt\nusing Random: Random\ninclude(string(\"x\", \".jl\"))\nend\n"
    mktempdir(@__DIR__; prefix=".jl_") do parent
        write(joinpath(parent, "shared.jl"), "shared = 1\n")
        with_package(
            parent,
            "Loops",
            "src/Loops.jl" => loop_entry("Loops"),
            parts...,
            extension,
            "ext/x.jl" => "x = 1\n",
        ) do package
            triggers = "\n[weakdeps]\nRandom = \"9a3f8284-a2c9-5f02-9a11-845980a1fd5c\"\n\n[extensions]\nLoopsExt = \"Random\"\n"
            write(
                joinpath(package, "Project.toml"),
                read(joinpath(package, "Project.toml"), String) * triggers,
            )
            loaded = Corset.Package.load(
                Corset.Discovery.discover(package; environment=nothing)
            )
            @test isempty(loaded.errors)
            # Package facts without project would throw in `external` stage; constructor rejects them first.
            projectless = Corset.Discovery.Sources(
                loaded.sources.files,
                loaded.sources.blind_spots,
                loaded.sources.entries,
                nothing,
            )
            @test_throws ArgumentError Corset.Package.Loaded(
                projectless, loaded.facts, loaded.errors, loaded.blind_spots, loaded.copies
            )
            @test sort!([relpath(file.path, package) for file in loaded.sources.files]) == [
                "ext/LoopsExt.jl",
                "ext/x.jl",
                "src/Loops.jl",
                "src/a.jl",
                "src/b.jl",
                "src/c.jl",
                "src/e.jl",
            ]
            line(span::Span)::Int =
                count(
                    ==(UInt8('\n')),
                    codeunits(read(span.file, String))[1:(span.first_byte - 1)],
                ) + 1
            spots = [
                (relpath(spot.span.file, package), line(spot.span), spot.cause) for
                spot in loaded.sources.blind_spots
            ]
            # Loop includes files, but empty loop would not: its spot stays, as spots of branch, function body and macro do.
            @test [spot for spot in spots if last(spot) == "include with computed path"] == [
                ("src/Loops.jl", line, "include with computed path") for
                line in (3, 6, 8, 11)
            ]
            @test last(spots) == ("../shared.jl", 1, "computed include outside project") &&
                length(spots) == 5
            @test Set(site.file.path for site in loaded.facts.methods) ⊇
                Set(joinpath(package, "src", name) for name in ("a.jl", "Loops.jl"))
            # Run of one file checks its include closure only.
            single = Corset.Package.load(
                Corset.Discovery.discover(
                    joinpath(package, "src", "a.jl"); environment=nothing
                ),
            )
            @test [relpath(file.path, package) for file in single.sources.files] == ["src/a.jl", "src/e.jl"]
        end
        # Package without precompile cache gives no include list: computed includes stay blind spots.
        with_package(
            parent,
            "Uncached",
            "src/Uncached.jl" => "__precompile__(false)\n" * loop_entry("Uncached"),
            parts...,
        ) do package
            loaded = Corset.Package.load(
                Corset.Discovery.discover(package; environment=nothing)
            )
            @test [relpath(file.path, package) for file in loaded.sources.files] == ["src/Uncached.jl"]
            @test [spot.cause for spot in loaded.sources.blind_spots] == fill("include with computed path", 5)
        end
    end
end

@testset "load lists submodules of package it loads" begin
    # Load without precompile cache binds names after testset began; `names` in old world lists none of them.
    mktempdir(@__DIR__; prefix=".jl_") do parent
        entry = "__precompile__(false)\nmodule Nested\nmodule Inner\nf(x) = 1\nend\ng(x) = 2\nend\n"
        with_package(parent, "Nested", "src/Nested.jl" => entry) do package
            loaded = Corset.Package.load(
                Corset.Discovery.discover(package; environment=nothing)
            )
            @test [nameof(mod) for mod in loaded.facts.modules] == [:Nested, :Inner]
            @test sort!([site.method.name for site in loaded.facts.methods]) == [:f, :g]
        end
    end
end

"""Package copy of package `name` with fresh UUID, empty file list and current world."""
fresh_copy(name::String)::Corset.Package.Copy = Corset.Package.Copy(
    Corset.Package.stand_in(Base.PkgId(Base.UUID(rand(UInt128)), name)),
    String[],
    Base.get_world_counter(),
    Ref(typemax(UInt)),
)

@testset "copy load evaluates package entry as Julia loads it" begin
    mktempdir(@__DIR__; prefix=".jl_") do directory
        entry(name::String, text::String)::String =
            (path=joinpath(directory, "$name.jl"); write(path, text); path)
        # `__precompile__()` runs outside module; docstring documents module; `baremodule` imports no Base.
        copied = fresh_copy("Bare")
        # Docstring expression runs inside module after its code, as `@doc` expands it.
        Corset.Package.evaluate!(
            copied,
            entry(
                "Bare",
                "__precompile__()\n\"\"\"Bare docs \$(X).\"\"\"\nbaremodule Bare\nconst X = 1\nend\n",
            ),
        )
        root = copied.root
        @test Base.invokelatest(() -> root.X == 1 && !isdefined(root, :include))
        @test Base.invokelatest(
            () -> haskey(Base.Docs.meta(root), Base.Docs.Binding(root, :Bare))
        )
        # `module` binds `eval` and `include` objects, as Julia binds them.
        copied = fresh_copy("Plain")
        path = entry(
            "Plain",
            "Base.@doc \"Plain docs \$(Y).\"\nmodule Plain\nconst Y = eval(:(1 + 1))\nend\n",
        )
        Corset.Package.evaluate!(copied, path)
        @test Base.invokelatest(
            () ->
                copied.root.Y == 2 &&
                haskey(Base.Docs.meta(copied.root), Base.Docs.Binding(copied.root, :Plain)),
        )
        @test Base.invokelatest(
            () ->
                copied.root.eval === Core.EvalInto(copied.root) &&
                copied.root.include === Base.IncludeInto(copied.root),
        )
        # Callback that entry code registers stays after load; copy files reach none.
        paths = String[]
        added = (_, file) -> push!(paths, file)
        Core.eval(Main, :(corset_added_callback = $added))
        Corset.Package.evaluate!(
            fresh_copy("Hooked"),
            entry(
                "Hooked",
                "module Hooked\ninclude(\"Bare.jl\")\npush!(Base.include_callbacks, Main.corset_added_callback)\nend\n",
            ),
        )
        @test last(Base.include_callbacks) === added && isempty(paths)
        pop!(Base.include_callbacks)
        # Callback from before load sees file that copy includes into other module.
        other = entry("Other", "corset_other_included = true\n")
        push!(Base.include_callbacks, added)
        try
            Corset.Package.evaluate!(
                fresh_copy("Includer"),
                entry(
                    "Includer", "module Includer\nBase.include(Main, $(repr(other)))\nend\n"
                ),
            )
        finally
            pop!(Base.include_callbacks)
        end
        @test paths == [other]
        # Check that copy code starts would wait for own copies: it fails loud.
        Core.eval(Main, :(corset_nested_check = $(Corset.Package.copies_gone)))
        @test_throws "check would wait for own copies" Corset.Package.evaluate!(
            fresh_copy("Nested"),
            entry("Nested", "module Nested\nMain.corset_nested_check()\nend\n"),
        )
        # Method that copy file defines in other module (`@eval Base`) during copy load goes with copy.
        Core.eval(Main, :(Base.repr(::Val{:corset_eval}) = "loaded"))
        # `retire!` releases hold that copy load takes.
        Base.acquire(Corset.Package.COPIES)
        pirate = fresh_copy("Pirate")
        Corset.Package.evaluate!(
            pirate,
            entry(
                "Pirate",
                "module Pirate\n@eval Base repr(::Val{:corset_eval}) = \"copied\"\nend\n",
            ),
        )
        @test Base.invokelatest(repr, Val(:corset_eval)) == "copied"
        Corset.Package.retire!([pirate])
        @test Base.invokelatest(repr, Val(:corset_eval)) == "loaded"
        Corset.Package.retired()
        # Entry without module of package name, with two modules, or with parse error fails as Julia load fails.
        @test_throws "did not define the expected module `Right`" Corset.Package.evaluate!(
            fresh_copy("Right"), entry("Wrong", "module Wrong\nend\n")
        )
        @test_throws "did not define the expected module `Right`" Corset.Package.evaluate!(
            fresh_copy("Right"), entry("Empty", "x = 1\n")
        )
        @test_throws "more than one module" Corset.Package.evaluate!(
            fresh_copy("Right"), entry("Twice", "module Right\nend\nmodule Right\nend\n")
        )
        # Parse error comes wrapped, as `include` of package entry wraps it.
        @test_throws LoadError Corset.Package.evaluate!(
            fresh_copy("Right"), entry("Broken", "module Right\nf( = 1\nend\n")
        )
    end
end

@testset "copy load names package values and REPL methods" begin
    # Copy root is its own root module, as package module is.
    holder = Corset.Package.stand_in(Base.PkgId(Base.UUID(rand(UInt128)), "Holder"))
    Core.eval(holder, :(struct Thing
        value::Int
    end))
    roots = Base.IdSet{Module}([holder])
    @test Corset.Package.mentions(Tuple{Type{holder.Thing},String}, roots) &&
        Corset.Package.mentions(Tuple{typeof(repr),Vector{<:holder.Thing}}, roots)
    @test !Corset.Package.mentions(Tuple{typeof(repr),Val{:x}}, roots)
    # `Vararg` element and value parameter name package type too.
    @test Corset.Package.mentions(Tuple{typeof(repr),Vararg{holder.Thing}}, roots) &&
        Corset.Package.mentions(Tuple{typeof(repr),Val{holder.Thing(1)}}, roots)
    @test Corset.Package.mentions(Tuple{typeof(repr),Val{holder}}, roots)
    # Call without package value can match union, type variable and `Vararg`; Julia expands fixed `Vararg` into parameters.
    @test !Corset.Package.requires(Tuple{typeof(repr),Union{Int,holder.Thing}}, roots) &&
        !Corset.Package.requires(Tuple{typeof(repr),T} where {T>:holder.Thing}, roots)
    @test !Corset.Package.requires(Tuple{typeof(repr),Vararg{holder.Thing}}, roots) &&
        Corset.Package.requires(Tuple{typeof(repr),Vararg{holder.Thing,1}}, roots)
    @test Corset.Package.requires(Tuple{typeof(repr),Vector{holder.Thing}}, roots) &&
        Corset.Package.requires(Tuple{typeof(repr),Val{holder.Thing(1)}}, roots)
    # REPL constructor names package type in `Type{T}`, not in function type.
    swap(part) =
        if part === :HOLDER
            holder
        elseif part isa Expr
            Expr(part.head, map(swap, part.args)...)
        else
            part
        end
    Core.eval(
        Main,
        swap(
            Base.parse_input_line(
                "HOLDER.Thing(x::String) = HOLDER.Thing(length(x))"; filename="REPL[1]"
            ),
        ),
    )
    @test only(Corset.Package.repl_methods(roots)).sig == Tuple{Type{holder.Thing},String}
end

@testset "load copies package edited after load" begin
    mktempdir(@__DIR__; prefix=".jl_") do parent
        entry = """
        module Edited
        const STARTED = Ref(false)
        __init__() = (STARTED[] = true)
        include("part.jl")
        module Inner
        include("inner.jl")
        end
        struct Thing
            value::Int
        end
        Thing(x::Float64) = Thing(round(Int, x))
        Base.Int(thing::Thing) = thing.value
        Base.repr(::Val{:corset_copy}) = "loaded"
        end
        """
        extension =
            "ext/EditedExt.jl" => "module EditedExt\nusing Edited: Edited\nusing Random: AbstractRNG\nEdited.extended(::AbstractRNG) = Edited.part()\n_rand!(values) = values\nend\n"
        files = (
            "src/Edited.jl" => entry,
            "src/part.jl" => "function extended end\npart() = 1\n",
            "src/inner.jl" => "using Edited: part\ninner() = part()\n",
            extension,
        )
        with_package(parent, "Edited", files...) do package
            triggers = "\n[weakdeps]\nRandom = \"9a3f8284-a2c9-5f02-9a11-845980a1fd5c\"\n\n[extensions]\nEditedExt = \"Random\"\n"
            write(
                joinpath(package, "Project.toml"),
                read(joinpath(package, "Project.toml"), String) * triggers,
            )
            sources() = Corset.Discovery.discover(package; environment=nothing)
            first_load = Corset.Package.load(sources())
            original = first(first_load.facts.modules)
            @test isempty(first_load.copies) && nameof(original) === :Edited
            @test isempty(first_load.blind_spots) &&
                !isnothing(Base.get_extension(original, :EditedExt))
            original_extension, id = Base.get_extension(original, :EditedExt),
            Base.PkgId(original)
            # Unchanged package that session loaded before: facts of loaded module.
            @test first(Corset.Package.load(sources()).facts.modules) === original
            # Loaded package keeps path of image that cache cleanup can delete.
            origin = Base.pkgorigins[id]
            image = origin.cachepath
            without_image = try
                origin.cachepath = joinpath(package, "pruned.ji")
                Corset.Package.load(sources())
            finally
                origin.cachepath = image
            end
            @test length(without_image.copies) == 2
            Corset.Package.retire!(without_image.copies)
            # Edit to extension alone: package image of root still matches, extension image does not.
            ext_file = joinpath(package, "ext", "EditedExt.jl")
            write(
                ext_file,
                replace(
                    read(ext_file, String), "end\n" => "Edited.extended(::Int) = 0\nend\n"
                ),
            )
            ext_edit = Corset.Package.load(sources())
            @test length(ext_edit.copies) == 2 &&
                count(site -> site.method.name === :extended, ext_edit.facts.methods) == 2
            Corset.Package.retire!(ext_edit.copies)
            write(
                joinpath(package, "src", "part.jl"),
                "function extended end\npart() = 2\nadded() = 3\n",
            )
            write(
                joinpath(package, "src", "Edited.jl"),
                replace(entry, "\"loaded\"" => "\"copied\""),
            )
            # Revise would track files that copy includes as package files.
            seen = String[]
            push!(Base.include_callbacks, (_, path) -> push!(seen, path))
            copied = try
                Corset.Package.load(sources())
            finally
                pop!(Base.include_callbacks)
            end
            @test isempty(seen) && isempty(copied.errors) && isempty(copied.blind_spots)
            root = first(copied.facts.modules)
            @test root !== original &&
                nameof(root) === :Edited &&
                Base.PkgId(root) == Base.PkgId(original) &&
                root.STARTED[]
            @test [nameof(mod) for mod in copied.facts.modules] == [:Edited, :Inner, :EditedExt] &&
                length(copied.copies) == 2
            names = Set(site.method.name for site in copied.facts.methods)
            @test issubset([:added, :inner, :extended], names)
            # Extension copy extends copy of its parent.
            @test all(
                method -> method.module === last(copied.facts.modules),
                methods(root.extended),
            )
            # Table of loaded packages holds copies only inside `with_copies`, as fresh process holds package and extension.
            standing = Corset.Package.facts_copies(copied)
            @test Corset.Package.with_copies(
                () -> Base.get_extension(root, :EditedExt), standing; hold=true
            ) === last(copied.facts.modules)
            # Copy of package session never loaded leaves table without it afterward.
            unloaded = Corset.Package.fresh_copy(
                Base.PkgId(Base.UUID(0xc0de), "NeverLoaded")
            )
            @test Corset.Package.with_copies(
                () -> haskey(Base.loaded_modules, Base.PkgId(unloaded.root)),
                [unloaded];
                hold=false,
            )
            @test !haskey(Base.loaded_modules, Base.PkgId(unloaded.root))
            # Submodule import of own package binds copy: Julia resolves own name by module root, as in fresh process.
            @test Base.invokelatest(() -> root.Inner.part === root.part !== original.part)
            @test Base.loaded_modules[id] === original &&
                Base.get_extension(original, :EditedExt) === original_extension
            # Extension reaching internal names of its parent copy is access to own package.
            external = Corset.Package.with_copies(
                () -> Corset.External.external_facts(
                    copied.facts, copied.sources.project.entry, copied.sources.files
                ),
                standing;
                hold=true,
            )
            @test isempty(external.internal_accesses)
            # Fill helper of extension copy belongs to package, as helper of loaded extension does.
            @test Base.invokelatest(
                () -> Corset.Effects.fill_call(last(copied.facts.modules)._rand!, Set([id]))
            )
            # Method Revise defines in loaded package from copied file meanwhile stays after retire.
            part_file = only(
                filter(file -> endswith(file, "part.jl"), first(copied.copies).files)
            )
            Core.eval(
                original,
                Expr(:toplevel, LineNumberNode(1, Symbol(part_file)), :(revised() = 4)),
            )
            # Revise `@eval Base` from copied file after copy load ended stays too.
            Core.eval(
                Base,
                Expr(
                    :toplevel,
                    LineNumberNode(1, Symbol(part_file)),
                    :(Base.repr(::Val{:corset_revised}) = "revised"),
                ),
            )
            @test Set(relpath(file.path, package) for file in copied.sources.files) ⊇
                Set(["src/Edited.jl", "src/part.jl", "src/inner.jl", "ext/EditedExt.jl"])
            # Copy methods replace methods of loaded package until retired; loaded package keeps old code.
            @test Base.invokelatest(repr, Val(:corset_copy)) == "copied" &&
                Base.invokelatest(original.part) == 1
            # Method that can replace loaded one goes before `retire!` returns; other outside methods go in background.
            Corset.Package.retire!(copied.copies)
            @test Base.invokelatest(repr, Val(:corset_copy)) == "loaded" &&
                Base.invokelatest(() -> original.revised()) == 4
            @test Base.invokelatest(repr, Val(:corset_revised)) == "revised"
            Corset.Package.retired()
            @test !any(method -> method.module === root, methods(Int)) &&
                any(method -> method.module === root, methods(root.Thing))
            # Load of other check waits until copies of earlier check are gone, then loads its own copies.
            live = Corset.Package.load(sources())
            waiting = Threads.@spawn Corset.Package.load(sources())
            @test timedwait(
                () -> !isempty(Corset.Package.COPIES.cond_wait.waitq), 600.0
            ) === :ok && !istaskdone(waiting)
            Corset.Package.retire!(live.copies)
            later = fetch(waiting)
            @test length(later.copies) == 2 &&
                first(later.facts.modules) !== first(live.facts.modules)
            Corset.Package.retire!(later.copies)
            # Extension edit that throws: `load-error` finding; facts leave extension out, and its copy still goes.
            write(
                ext_file,
                replace(
                    read(ext_file, String), "end\n" => "error(\"broken extension\")\nend\n"
                ),
            )
            partial = Corset.Package.load(sources())
            @test [nameof(mod) for mod in partial.facts.modules] == [:Edited, :Inner] && length(partial.copies) == 2
            @test only(partial.errors).message == "extension `EditedExt` does not load" &&
                "extension did not load" in [spot.cause for spot in partial.blind_spots]
            # Julia skips extension that throws: its copy stays out of table for facts.
            @test Corset.Package.facts_copies(partial) == [first(partial.copies)]
            Corset.Package.retire!(partial.copies)
            # Edit that throws during load: `load-error` finding at line in included file.
            write(
                joinpath(package, "src", "part.jl"),
                "function extended end\npart() = 2\nerror(\"broken edit\")\n",
            )
            broken = Corset.Package.load(sources())
            @test isnothing(broken.facts) && length(broken.copies) == 1
            failed = only(broken.errors)
            @test failed.message == "package does not load" &&
                endswith(failed.primary.span.file, "part.jl") &&
                occursin("broken edit", failed.primary.text)
            Corset.Package.retire!(broken.copies)
            # Interrupt in included file passes through `LoadError`; copy load retires copies before it unwinds.
            write(
                joinpath(package, "src", "part.jl"),
                "function extended end\npart() = 2\nthrow(InterruptException())\n",
            )
            stopped = try
                Corset.Package.load(sources())
            catch error
                error
            end
            # Entry and `part.jl` each wrap it in `LoadError`.
            @test stopped isa LoadError &&
                stopped.error isa LoadError &&
                Corset.Package.interrupt(stopped)
            Corset.Package.retired()
            @test Corset.Package.COPIES.curr_cnt == 0 &&
                Base.loaded_modules[id] === original
        end
    end
end

@testset "pipeline runs on Corset sources" begin
    # Real code finds crashes that fixtures miss.
    mktempdir(@__DIR__; prefix=".jl_") do directory
        cp(joinpath(dirname(@__DIR__), "src"), joinpath(directory, "src"))
        write(
            joinpath(directory, "Project.toml"),
            "name = \"Corset\"\n\n[preferences.Corset]\nkind = \"library\"\n",
        )
        # Corpus tests syntax stage only; copy has no dependencies, so it cannot load. Opt-in rule that Corset code
        # breaks on purpose gives each output format real findings.
        flags = Corset.Config.Flags(;
            levels=[
                SYNTAX_ONLY.levels;
                "short-circuit-statement" => Corset.Config.Level.warn
            ],
        )
        report = Corset.Engine.check(directory; flags)
        @test any(
            diagnostic -> diagnostic.finding.rule == Symbol("short-circuit-statement"),
            report.diagnostics,
        )
        @test length(report.sources) == count(
            endswith(".jl"),
            [
                name for (_, _, names) in walkdir(joinpath(directory, "src")) for
                name in names
            ],
        )
        # `Package.load` loads target entry with `Base.include(container, entry)`: path is computed.
        @test [spot.cause for spot in report.blind_spots] == ["include with computed path"]
        @test isnothing(Corset.Render.render_all(devnull, report))
        @test length(Corset.Output.json_report(report)["diagnostics"]) ==
            length(report.diagnostics)
        @test length(only(Corset.Output.sarif_report(report, "0")["runs"])["results"]) ==
            length(report.diagnostics)
    end
end

const CONFIG = joinpath(@__DIR__, "config")
# Package stage loads `library` fixture in place, so test environment must load it from its root.
joinpath(CONFIG, "library") in LOAD_PATH || push!(LOAD_PATH, joinpath(CONFIG, "library"))

"""Settings of config fixture `name` with command-line `flags`."""
fixture_settings(name::String, flags::Flags=Flags())::Settings =
    Config.settings(joinpath(CONFIG, name), flags, REGISTRY)

"""Level of rule `name` under `settings`."""
level(settings::Settings, name::String)::Level.T =
    first(Config.level_of(settings, entry(Symbol(name))))

@testset "config" begin
    library = fixture_settings("library")
    @test (library.kind, library.confidence, library.tier) ==
        (Kind.library, Confidence.possible, Tier.safe)
    @test level(library, "one-letter") == Level.deny
    @test level(library, "file-length") == Level.warn
    @test level(library, "docstring") == Level.allow
    @test level(library, "approx-zero") == Level.deny
    @test level(library, "untyped-empty") == Level.warn
    @test Config.level_of(library, entry(Symbol("one-letter")))[2] ==
        "`one-letter` set in config"
    @test Config.level_of(library, entry(:docstring))[2] ==
        "readability group set in config"
    @test Config.level_of(library, entry(Symbol("approx-zero")))[2] ==
        "correctness group, library preset"
    nameless = fixture_settings("nameless")
    @test (nameless.kind, nameless.confidence, nameless.tier) ==
        (Kind.application, Confidence.definite, Tier.breaking)
    for broken in (
        "missing-kind",
        "bad-level",
        "unknown-rule",
        "unknown-key",
        "broken-toml",
        "not-table",
    )
        @test_throws ConfigError fixture_settings(broken)
    end
    # `--syntax-only` sets rules whose findings read later stage to `allow`; rules that read syntax keep levels.
    quick = fixture_settings("library", Flags(; syntax_only=true))
    @test quick.syntax_only &&
        level(quick, "approx-zero") == Level.deny &&
        level(quick, "annotation") == level(library, "annotation")
    @test Config.level_of(quick, entry(Symbol("overspecified-type"))) ==
        (Level.allow, "`overspecified-type` set in --syntax-only")
    # Effects engine starts off: its rules report `allow` even when config names them, so run skips effects stage.
    named = fixture_settings("library", Flags(; levels=["hidden-input" => Level.deny]))
    @test !named.effects &&
        Config.level_of(named, entry(Symbol("hidden-input"))) ==
          (Level.allow, "effects engine off")
    @test Config.level_of(library, entry(Symbol("bang-convention"))) ==
        (Level.allow, "effects engine off")
    @test !Corset.Engine.needs_effects(named) && !Corset.Engine.needs_lifecycle(library)
    @test Config.unrun_rules(named, REGISTRY) == [Symbol("hidden-input")] &&
        isempty(Config.unrun_rules(library, REGISTRY))
    @test Corset.CLI.off_warning(named) ==
        "corset: warning: effects engine is off, so `hidden-input` report nothing; pass `--effects` to run it"
    @test isnothing(Corset.CLI.off_warning(library))
    # `--effects` turns engine on; config key `effects` too, and flag beats it.
    running = fixture_settings(
        "library", Flags(; levels=["hidden-input" => Level.deny], effects=true)
    )
    @test level(running, "hidden-input") == Level.deny &&
        Corset.Engine.needs_effects(running) &&
        isempty(Config.unrun_rules(running, REGISTRY))
    @test fixture_settings("effects").effects &&
        !fixture_settings("effects", Flags(; effects=false)).effects
    @test Corset.CLI.effects_option(
        Dict{String,Any}("effects" => true, "no-effects" => false)
    ) === true
    @test Corset.CLI.effects_option(
        Dict{String,Any}("effects" => false, "no-effects" => true)
    ) === false
    @test isnothing(
        Corset.CLI.effects_option(
            Dict{String,Any}("effects" => false, "no-effects" => false)
        ),
    )
    @test_throws Corset.CLI.UsageError Corset.CLI.effects_option(
        Dict{String,Any}("effects" => true, "no-effects" => true)
    )
    # Kind flag gives package its kind and beats config; preset and fix tier follow it.
    @test fixture_settings("missing-kind", Flags(; kind=Kind.library)).kind == Kind.library
    scripted = fixture_settings("library", Flags(; kind=Kind.script))
    @test scripted.kind == Kind.script &&
        Config.level_of(scripted, entry(Symbol("untyped-empty"))) ==
          (Level.allow, "performance group, script preset")
    @test sprint(showerror, ConfigError("bad")) == "config error: bad"
    flags = Flags(;
        levels=["readability" => Level.deny, "approx-zero" => Level.warn],
        confidence=Confidence.possible,
        tier=Tier.safe,
        deny_warnings=true,
    )
    script = Config.settings(nothing, flags, REGISTRY)
    @test (script.kind, script.confidence, script.tier, script.deny_warnings) ==
        (Kind.script, Confidence.possible, Tier.safe, true)
    @test level(script, "one-letter") == Level.deny
    @test Config.level_of(script, entry(Symbol("approx-zero"))) ==
        (Level.warn, "`approx-zero` set in command line")
    @test level(Config.settings(nothing, Flags(), REGISTRY), "untyped-empty") == Level.allow
    @test_throws ConfigError Config.settings(
        nothing, Flags(; levels=["no-such-rule" => Level.deny]), REGISTRY
    )
    @test Config.preset_level(Kind.application, Group.composability) == Level.allow
    # Safety is `warn` in every kind; only correctness denies.
    @test all(
        Config.preset_level(kind, Group.safety) == Level.warn for kind in instances(Kind.T)
    )
    # Restriction rules are opt-in in every kind.
    @test all(
        Config.preset_level(kind, Group.restriction) == Level.allow for
        kind in instances(Kind.T)
    )
    @test level(library, "broad-catch") == Level.warn
    @test Config.project_root(joinpath(CONFIG, "library", "a.jl")) ==
        joinpath(CONFIG, "library")
    @test Config.project_root("/") === nothing
    @test isempty(
        intersect(string.(instances(Group.T)), [string(rule.name) for rule in REGISTRY])
    )
    # Ban entry: one of `pattern` and `name`, reason with text, valid pattern or regex. Name regex matches whole name.
    @test Config.ban(Config.BanTable(; name="tmp.*", reason="r")).target == r"^(?:tmp.*)$"
    @test Config.ban(Config.BanTable(; pattern="eval", reason="r")).text == "eval"
    for (pattern, name, reason) in (
        (nothing, nothing, "r"),
        ("f()", "x", "r"),
        (nothing, "x", " "),
        ("f(", nothing, "r"),
        ("a b", nothing, "r"),
        ("", nothing, "r"),
        ("@esc(x, :some)", nothing, "r"),
        (nothing, "(", "r"),
        (nothing, "a)|(b", "r"),
    )
        @test_throws ConfigError Config.ban(Config.BanTable(; pattern, name, reason))
    end
    @test_throws "banned name \"(\": PCRE compilation error" Config.ban(
        Config.BanTable(; name="(", reason="r")
    )
    # Tables that omit `levels` and `banned` get own collections.
    first_table, second_table = Config.parse_table(Dict{String,Any}(), "first.toml"),
    Config.parse_table(Dict{String,Any}(), "second.toml")
    @test first_table.banned !== second_table.banned
    @test first_table.levels !== second_table.levels
    initial = Base.ImmutableDict{String,Any}("kind", "library")
    overridden = Base.ImmutableDict(initial, "kind" => "script")
    @test Config.parse_table(overridden, "settings.toml").kind == "script"
    mktempdir(@__DIR__; prefix=".jl_") do directory
        # LocalPreferences.toml merges as in Preferences.jl: `levels` name by name, `banned` list whole.
        write(
            joinpath(directory, "Project.toml"),
            "[preferences.Corset]\nbanned = [{ name = \"a\", reason = \"r\" }]\nlevels = { a = \"warn\" }\n",
        )
        write(
            joinpath(directory, "LocalPreferences.toml"),
            "[Corset]\nlevels = { b = \"deny\" }\n",
        )
        @test length(Config.project_table(directory).banned) == 1
        @test Config.project_table(directory).levels == Dict("a" => "warn", "b" => "deny")
        write(joinpath(directory, "LocalPreferences.toml"), "[Corset]\nbanned = []\n")
        @test isempty(Config.project_table(directory).banned)
        # Error in one file names that file.
        write(joinpath(directory, "LocalPreferences.toml"), "[Corset]\nkind = 1\n")
        @test_throws "LocalPreferences.toml: " Config.project_table(directory)
        write(
            joinpath(directory, "LocalPreferences.toml"),
            "[Corset]\nbanned = [{ name = \"x\", reason = \"r\", group = \"correctness\" }]\n",
        )
        @test_throws ConfigError Config.read_table(
            joinpath(directory, "LocalPreferences.toml"), ("Corset",)
        )
        # PrecompileTools switch shares table: config reads past it.
        write(
            joinpath(directory, "LocalPreferences.toml"),
            "[Corset]\nprecompile_workload = false\nkind = \"script\"\n",
        )
        @test Config.read_table(
            joinpath(directory, "LocalPreferences.toml"), ("Corset",)
        ).kind == "script"
        # Missing key means defaults; key holding other value than table is error.
        project_file = joinpath(directory, "Project.toml")
        write(project_file, "name = \"P\"\n")
        @test Config.read_table(project_file, ("preferences", "Corset")) == Config.Table()
        # Field of wrong TOML type is config error: text field, level, ban text.
        for text in (
            "kind = 1\n",
            "levels = 1\n",
            "levels = { readability = 1 }\n",
            "banned = [{ name = 1, reason = \"r\" }]\n",
            "precompile_workload = 1\n",
        )
            write(joinpath(directory, "LocalPreferences.toml"), "[Corset]\n" * text)
            @test_throws "FieldTypeConversionError" Config.read_table(
                joinpath(directory, "LocalPreferences.toml"), ("Corset",)
            )
        end
        for text in ("preferences = 1\n", "[preferences]\nCorset = \"library\"\n")
            write(project_file, text)
            @test_throws ConfigError Config.read_table(
                project_file, ("preferences", "Corset")
            )
        end
    end
end

@testset "levels and report" begin
    report = Corset.Engine.check(joinpath(CONFIG, "library"))
    @test [
        (diagnostic.finding.rule, diagnostic.level) for diagnostic in report.diagnostics
    ] == [
        (Symbol("untyped-empty"), Level.warn),
        (Symbol("approx-zero"), Level.deny),
        (Symbol("approx-zero"), Level.deny),
    ]
    @test Corset.Engine.failed(report)
    rendered = sprint(io -> Corset.Render.render_all(io, report))
    @test startswith(rendered, "warning[untyped-empty]")
    @test occursin("error[approx-zero]", rendered)
    @test count("= note: deny from correctness group, library preset", rendered) == 1
    possible = Finding(
        Symbol("approx-zero"),
        :kind,
        Confidence.possible,
        "m",
        Label(Span("f.jl", 1, 1, Precision.exact), "l"),
        Label[],
        "w",
        nothing,
    )
    definite_only = Config.settings(nothing, Flags(), REGISTRY)
    @test isempty(Corset.Engine.diagnostics([possible], definite_only))
    warned = Report(
        [Diagnostic(possible, Level.warn, "test")],
        definite_only,
        @__DIR__,
        Dict{String,String}(),
        0,
        0,
        [],
        [],
    )
    @test !Corset.Engine.failed(warned)
    strict = Config.settings(nothing, Flags(; deny_warnings=true), REGISTRY)
    @test Corset.Engine.failed(
        Report(warned.diagnostics, strict, @__DIR__, Dict{String,String}(), 0, 0, [], [])
    )
end

@testset "coverage line lists three blind spots per cause" begin
    path = joinpath(@__DIR__, "f.jl")
    spot(line::Int, cause::String)::BlindSpot =
        BlindSpot(cause, Span(path, 2line - 1, 2line - 1, Precision.line))
    spots = [spot(5, "macro"); [spot(line, "include") for line in 1:5]]
    report = Report(
        [],
        Config.settings(nothing, Flags(), REGISTRY),
        @__DIR__,
        Dict(path => "a\nb\nc\nd\ne\n"),
        1,
        0,
        [],
        spots,
    )
    @test sprint(Corset.Render.render_coverage, report) == """
        coverage: analyzed 1 file; skipped 6 (include: 5, macro: 1)
          - f.jl:1:1: include
          - f.jl:2:1: include
          - f.jl:3:1: include
          - 2 more: include
          - f.jl:5:1: macro
        """
    # Work limit blind spots add warning: calls to those methods trust names.
    @test isnothing(Corset.CLI.budget_warning(report))
    budget = Report(
        [],
        report.settings,
        @__DIR__,
        report.sources,
        1,
        0,
        [],
        [spot(1, "effects budget"), spot(2, "effects budget"), spot(3, "macro")],
    )
    @test Corset.CLI.budget_warning(budget) ==
        "corset: warning: effects work limit gave 2 blind spots; calls to those methods trust `!` names (`possible`)"
    @test endswith(
        something(
            Corset.CLI.budget_warning(
                Report(
                    [],
                    report.settings,
                    @__DIR__,
                    report.sources,
                    1,
                    0,
                    [],
                    [spot(1, "effects budget")],
                ),
            ),
        ),
        "gave 1 blind spot; calls to those methods trust `!` names (`possible`)",
    )
end

@testset "opt-outs" begin
    report = Corset.Engine.check(joinpath(@__DIR__, "optout", "cases.jl"))
    lines = Dict(path => Corset.Facts.line_starts(text) for (path, text) in report.sources)
    located = [
        (
            diagnostic.finding.rule,
            diagnostic.finding.kind,
            searchsortedlast(
                lines[diagnostic.finding.primary.span.file],
                diagnostic.finding.primary.span.first_byte,
            ),
        ) for diagnostic in report.diagnostics
    ]
    optout = Symbol("opt-out")
    @test located == [
        (Symbol("approx-zero"), :literal_zero, 10),
        (optout, :unused, 11),
        (optout, :no_reason, 12),
        (optout, :unknown_rule, 13),
        (optout, :malformed, 14),
        (optout, :late_file, 15),
        (optout, :legacy, 16),
        (optout, :legacy, 17),
        (optout, :legacy, 18),
        (optout, :late_private, 19),
    ]
    # Fix of old `# lint:` comment keeps its scope: line, file, or block.
    legacy = [
        something(diagnostic.finding.fix).text for
        diagnostic in report.diagnostics if diagnostic.finding.kind == :legacy
    ]
    @test legacy == [Corset.OptOuts.LEGACY_FIX[form] for form in ("line", "file", "begin")]
    @test all(diagnostic.level == Level.deny for diagnostic in report.diagnostics)
    @test occursin(
        "= note: deny from opt-out check, always on",
        sprint(io -> Corset.Render.render_all(io, report)),
    )
    file = Corset.Syntax.parse_file(
        "end.jl", "x = 1\n# corset: allow one-letter -- nothing follows\n", Role.package
    )
    bare = Facts.FactSet(
        [file], String[], Facts.Ban[], nothing, nothing, nothing, nothing, nothing, nothing
    )
    kept, problems = Corset.OptOuts.apply(
        bare, Finding[], Set([Symbol("one-letter")]), Set([Symbol("one-letter")])
    )
    @test isempty(kept) && [problem.kind for problem in problems] == [:unused]
    # Opt-out of rule whose stage did not run suppresses nothing, but is not unused: run did not check it.
    hidden = Corset.Syntax.parse_file(
        "hidden.jl",
        "# corset: allow hidden-input -- reads global
f() = 1
",
        Role.package,
    )
    unbuilt = Facts.FactSet(
        [hidden],
        String[],
        Facts.Ban[],
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
    )
    @test Facts.built(unbuilt, Facts.Stage.syntax)
    @test !Facts.built(unbuilt, Facts.Stage.effects)
    # Rules also accept empty facts when called directly.
    @test isempty(unbuilt.package.methods)
    @test isempty(unbuilt.effects.methods)
    @test isempty(unbuilt.external.blind_spots)
    @test all(
        rule -> rule.stage == Facts.Stage.syntax || isempty(rule.run(unbuilt)), REGISTRY
    )
    syntax_rule = Facts.RuleEntry(
        :syntax_rule,
        Group.correctness,
        Int[],
        Facts.Stage.syntax,
        Facts.Stage.inference,
        (::Facts.FactSet) -> [sample_finding(1:1)],
    )
    skipped_rule = Facts.RuleEntry(
        :skipped_rule,
        Group.correctness,
        Int[],
        Facts.Stage.effects,
        (::Facts.FactSet) -> error("rule with unbuilt stage ran"),
    )
    @test only(Corset.Engine.run_rules(unbuilt, [skipped_rule, syntax_rule])).rule ==
        :sample
    @test isempty(
        last(
            Corset.OptOuts.apply(
                unbuilt, Finding[], Set([Symbol("hidden-input")]), Set{Symbol}()
            ),
        ),
    )
end

@testset "baseline" begin
    nested = Corset.Syntax.parse_file(
        "d.jl",
        "module M\nstruct S{T} <: A\n    x::T\nend\nf(x::T)::T where {T} = x\nend\n",
        Role.package,
    )
    @test Corset.Baseline.definition_name(
        Corset.Baseline.Definitions(nested), first(findfirst("x::T\nend", nested.text))
    ) == "S"
    @test Corset.Baseline.definition_name(
        Corset.Baseline.Definitions(nested), last(findfirst("= x", nested.text))
    ) == "f"
    @test Corset.Baseline.definition_name(Corset.Baseline.Definitions(nested), 1) == "M"
    @test Corset.Baseline.definition_name(
        Corset.Baseline.Definitions(
            Corset.Syntax.parse_file("t.jl", "x = 1\n", Role.package)
        ),
        1,
    ) == ""
    mktempdir(@__DIR__; prefix=".jl_") do directory
        write(joinpath(directory, "Project.toml"), "[deps]\n")
        source = "near(value::Real)::Bool = value ≈ 0\nfunction far(value::Real)::Bool\n    return value ≈ 0\nend\n"
        write(joinpath(directory, "a.jl"), source)
        @test Corset.Engine.baseline(directory) == 2
        clean = Corset.Engine.check(directory)
        @test isempty(clean.diagnostics) &&
            clean.baselined == 2 &&
            isempty(clean.stale) &&
            !Corset.Engine.failed(clean)
        write(
            joinpath(directory, "a.jl"),
            "# moved down\n\n" * source * "extra(value::Real)::Bool = value ≈ 0\n",
        )
        moved = Corset.Engine.check(directory)
        @test moved.baselined == 2
        definitions = Corset.Baseline.Definitions(
            Corset.Syntax.parse_file(
                joinpath(directory, "a.jl"),
                read(joinpath(directory, "a.jl"), String),
                Role.script,
            ),
        )
        @test [
            Corset.Baseline.key(definitions, directory, d.finding).definition for
            d in moved.diagnostics
        ] == ["extra"]
        write(joinpath(directory, "a.jl"), "near(value::Real)::Bool = value ≈ 0\n")
        fixed = Corset.Engine.check(directory)
        @test fixed.baselined == 1 &&
            [key.definition for key in fixed.stale] == ["far"] &&
            Corset.Engine.failed(fixed)
        @test occursin(
            "error[baseline]: 1 baseline entry matches no finding",
            sprint(io -> Corset.Render.render_all(io, fixed)),
        )
        # Entry of rule that run leaves at `allow` is not stale: run did not check it.
        allowed = Corset.Engine.check(
            directory; flags=Flags(; levels=["approx-zero" => Level.allow])
        )
        @test isempty(allowed.stale) && !Corset.Engine.failed(allowed)
        write(joinpath(directory, Corset.Baseline.FILE), "[[finding]]\nrule = 1\n")
        @test_throws ConfigError Corset.Engine.check(directory)
        write(
            joinpath(directory, Corset.Baseline.FILE),
            "[[finding]]\nrule = 1\nfile = \"a.jl\"\ndefinition = \"\"\nsnippet = \"s\"\ncount = 1\n",
        )
        @test_throws ConfigError Corset.Engine.check(directory)
    end
end

"""Cases of `Package.probed`: package code tests each `probed_` function for methods, and no `kept_` function."""
module ProbedCases
probed_direct(x::Float64) = x
probed_qualified(x::Float64) = x
probed_wrapped(x::Float64) = x
probed_rewrapped(x::Float64) = x
probed_splat(x::Float64) = x
probed_local(x::Float64) = x
probed_bare(x::Float64) = x
probed_interrupt(x::Float64) = x
probed_method_error(x::Float64) = x
probed_guarded(x::Float64) = x
probed_object(x::Float64) = x
probed_alias(x::Float64) = x
probed_parametric(x::Float64) = x
kept_filtered(x::Float64) = x
kept_finally(x::Float64) = x
kept_called(x::Float64) = x
kept_scoped(x::Float64) = x
const SCOPE = Base.ScopedValues.ScopedValue(0)
direct(x) = applicable(probed_direct, x)
qualified(x) = Base.hasmethod(probed_qualified, Tuple{typeof(x)})
accepts(f, x) = applicable(f, x)
accepts_again(f, x) = accepts(f, x)
wrapped(x) = accepts(probed_wrapped, x)
rewrapped(x) = accepts_again(probed_rewrapped, x)
splat(xs...) = applicable(probed_splat, xs...)
function aliased(x)
    target = probed_local
    return applicable(target, x)
end
bare(x) =
    try
        probed_bare(x)
    catch
        0
    end
interrupt(x) =
    try
        probed_interrupt(x)
    catch caught
        caught isa InterruptException && rethrow()
        0
    end
method_error(x) =
    try
        probed_method_error(x)
    catch caught
        caught isa MethodError ? 0 : rethrow()
    end
filtered(x) =
    try
        kept_filtered(x)
    catch caught
        caught isa ArgumentError || rethrow()
        0
    end
finally_only(x) =
    try
        kept_finally(x)
    finally
        flush(stdout)
    end
called(x) = kept_called(x)
call_or_zero(f, x) =
    try
        f(x)
    catch
        0
    end
guarded(x) = call_or_zero(probed_guarded, x)
function call_alias_or_zero(f, x)
    target = f
    return try
        target(x)
    catch
        0
    end
end
guarded_alias(x) = call_alias_or_zero(probed_alias, x)
struct Guard
    fallback::Int
end
(guard::Guard)(f, x) =
    try
        f(x)
    catch
        guard.fallback
    end
const guard = Guard(0)
guarded_object(x) = guard(probed_object, x)
struct Wrapper{T}
    fallback::T
end
(wrapper::Wrapper)(f, x) =
    try
        f(x)
    catch
        wrapper.fallback
    end
const wrapper = Wrapper(0)
guarded_parametric(x) = wrapper(probed_parametric, x)
# `@with` opens `try` with scope; its handler rethrows.
scoped(x) = Base.ScopedValues.@with SCOPE => 1 kept_scoped(x)
end

@testset "probed functions" begin
    bindings = [getglobal(ProbedCases, name) for name in names(ProbedCases; all=true)]
    owned = [
        value for
        value in bindings if value isa Function && parentmodule(value) === ProbedCases
    ]
    # Methods of functions, types and callable objects, as package stage collects them.
    found = Corset.Package.probed(
        Corset.Package.lowered_bodies(
            unique!([
                method for value in bindings for
                method in methods(value) if method.module === ProbedCases
            ]),
        ),
    )
    @test sort!([String(nameof(value)) for value in owned if value in found]) == [
        "probed_alias",
        "probed_bare",
        "probed_direct",
        "probed_guarded",
        "probed_interrupt",
        "probed_local",
        "probed_method_error",
        "probed_object",
        "probed_parametric",
        "probed_qualified",
        "probed_rewrapped",
        "probed_splat",
        "probed_wrapped",
    ]
    # Lowering pops exception before return; optimized IR can return from handler directly.
    @test Corset.Package.swallows(Any[Core.EnterNode(2), Core.ReturnNode(0)], 1, 2)
    @test !Corset.Package.swallows(Any[Core.EnterNode(2), Core.ReturnNode()], 1, 2)
end

module UseCases
struct Entry
    value::Union{Int,Set{Int}}
end
struct Wrapped{V}
    items::V
end
struct Boxed{T}
    values::Set{Int}
    tag::T
    Boxed{T}(values::Set{Int}, tag::T) where {T} = new{T}(values, tag)
end
abstract type Shape end
Shape(items::Vector{Int}) = Wrapped(items)
stored(values::Set{Int}) = Entry(values)
forwarded(values::Set{Int}) = stored(values)
function aliased(values::Set{Int})
    alias = values
    return Entry(alias)
end
captured(values::Set{Int}, keys::Vector{Int}) = map(key -> Entry(values), keys)
keyword(values::Set{Int}; count::Int=1) = Entry(values)
keyword_caller(values::Set{Int}) = keyword(values; count=2)
# Default-argument method calls own function through `#self#`.
stored_default(values::Set{Int}, count::Int=1) = Entry(values)
counted(values::Set{Int}, start::Int=0) = start + length(values)
dispatched(values::Vector{Int}) = sum(values)
dispatched(values::Set{Int}) = Entry(values)
overloaded(values::Vector{Int}) = dispatched(values)
keyed(values::Set{Int}, count::Int) = Entry(values)
keyed(values::Set{Int}, name::Symbol) = length(values)
by_name(values::Set{Int}) = keyed(values, :total)
by_literal(values::Set{Int}) = keyed(values, 1)
mode = :total
by_global(values::Set{Int}) = keyed(values, mode)
by_constant_module(values::Set{Int}) = UseCases.stored(values)
# Type application of constant values reaches its constructors; repeated local in one application is no cycle.
boxed_int(values::Set{Int}) = Boxed{Int}(values, 1)
boxed_paired(values::Set{Int}) = (T=Int; Boxed{Pair{T,T}}(values, 1 => 1))
# Non-constant global callee: store through its current value counts.
action = Entry
by_open_global(values::Set{Int}) = action(values)
# Blind spots: open callee, splat, vararg, keyword value, element.
by_argument(callback, values::Set{Int}) = callback(values)
holder = UseCases
by_module(values::Set{Int}) = holder.stored(values)
splatted(values::Set{Int}, counts::Tuple{Int}) = keyed(values, counts...)
spread(lists::Set{Int}...) = length(lists)
into_vararg(values::Set{Int}) = spread(values)
named(; values::Set{Int}) = Entry(values)
by_keyword(values::Set{Int}) = named(; values=values)
nested(rows::Vector{Set{Int}}) = Entry(rows[1])
each_closure(rows::Vector{Set{Int}}) = foreach(row -> Entry(row), rows)
converted(::Type{T}, values::Set{Int}) where {T} = T(values)
# Julia expands fixed-count `Vararg` into two signature parameters; site still ties to definition.
paired_counts(counts::Vararg{Int,2}) = counts
malformed(values::Set{Int}) = Vector{Int,Int}(values)
self_assigned(values::Set{Int}) = (local callback; callback=callback; callback(values))
self_applied(values::Set{Int}) = (local T; T=Vector{T}; T(values))
# Other expressions need nothing: copy, parameter-typed field, resize.
built(values::Set{Int}) = Entry(Set(values))
wrapped(items::Vector{Int}) = Wrapped(items)
shaped(items::Vector{Int}) = Shape(items)
pushed(items::Vector{Int}) = (push!(items, 1); nothing)
end

@testset "argument uses" begin
    modules = Set([UseCases])
    fixed = Tuple{Corset.Package.Origin,Facts.ArgumentUse}[]
    held = [Corset.Package.Origin[1]]
    Corset.Package.push_field_uses!(fixed, Set, held, modules)
    @test isempty(fixed)
    @test @allocated(Corset.Package.push_field_uses!(fixed, Set, held, modules)) < 64
    uses = Corset.Package.argument_uses(
        Corset.Package.lowered_bodies(Corset.Package.module_methods([UseCases])),
        Set([UseCases]),
    )
    use(f::Function, position::Integer) = get(
        get(uses, only(Base.methods(f)), Dict{Int,Facts.ArgumentUse}()),
        position,
        nothing,
    )
    stored(found::Union{Nothing,Facts.ArgumentUse}) =
        isnothing(found) ? nothing : found.stored
    entry, boxed = Any[Union{Int,Set{Int}}], Any[Set{Int}]
    @test all(
        f -> stored(use(f, 1)) == entry,
        [
            UseCases.stored,
            UseCases.forwarded,
            UseCases.aliased,
            UseCases.captured,
            UseCases.keyword,
            UseCases.keyword_caller,
            UseCases.by_literal,
            UseCases.by_global,
            UseCases.by_constant_module,
            UseCases.by_open_global,
        ],
    )
    @test stored(use(UseCases.boxed_int, 1)) ==
        stored(use(UseCases.boxed_paired, 1)) ==
        boxed
    @test all(
        method -> stored(uses[method][1]) == entry, Base.methods(UseCases.stored_default)
    ) && length(Base.methods(UseCases.stored_default)) == 2
    @test isnothing(use(UseCases.captured, 2)) &&
        !any(method -> haskey(uses, method), Base.methods(UseCases.counted))
    # Callee method for other argument type and other `keyed` method store nothing.
    @test isnothing(use(UseCases.overloaded, 1)) && isnothing(use(UseCases.by_name, 1))
    blind = [
        UseCases.by_module,
        UseCases.splatted,
        UseCases.into_vararg,
        UseCases.by_keyword,
        UseCases.nested,
        UseCases.each_closure,
        UseCases.malformed,
        UseCases.self_assigned,
        UseCases.self_applied,
    ]
    @test all(f -> isnothing(use(f, 1)), blind) &&
        isnothing(use(UseCases.by_argument, 2)) &&
        isnothing(use(UseCases.converted, 2))
    @test all(
        f -> isnothing(use(f, 1)),
        [UseCases.built, UseCases.wrapped, UseCases.shaped, UseCases.pushed],
    )
    # Package facts read closure bodies, which have no method site.
    facts = Corset.Package.package_facts(
        [UseCases],
        [Corset.Syntax.parse_file(@__FILE__, read(@__FILE__, String), Role.package)],
    )
    @test facts.uses[only(Base.methods(UseCases.captured))][1].stored == entry
    paired_site = only(
        site for
        site in facts.methods if site.method === only(Base.methods(UseCases.paired_counts))
    )
    @test !isnothing(paired_site.node)
    # Inference reads source arguments of site: one here, though signature has two parameters.
    @test !Corset.Inference.untyped(paired_site, false)
    @test !Corset.Inference.forwards(paired_site)
end

module VarargCases
# Julia expands fixed-count `Vararg` into two signature parameters; definition declares one argument.
paired_counts(counts::Vararg{Int,2}) = counts
end

@testset "fixed-count Vararg through inference" begin
    files = [Corset.Syntax.parse_file(@__FILE__, read(@__FILE__, String), Role.package)]
    facts = Corset.Package.package_facts([VarargCases], files)
    @test !isnothing(
        only(site for site in facts.methods if site.method.name === :paired_counts).node
    )
    # Inference reads source arguments of site: slice past one declared argument threw.
    _, spots, _, _ = Corset.Inference.infer_package(facts, files, nothing, nothing)
    @test isempty(spots)
end

@testset "private marker covers next statement" begin
    text = """
    # corset: private
    struct A end
    # corset: private
    # Note between marker and code.
    \"\"\"Documented.\"\"\"
    Base.@kwdef struct B
        x::Int = 1
    end
    struct C end
    # corset: private
    module Inner
    struct D end
    end
    module Outer
    # corset: private
    struct E end
    struct F end
    end
    struct G end  # corset: private
    struct H end
    #= note =# # corset: private
    struct I end
    # corset: private
    struct J end; struct K end
    # corset: private
    # corset: private
    struct L end
    """
    file = Corset.Syntax.parse_file("private.jl", text, Role.package)
    marked = Facts.private_starts(file)
    private = [
        Facts.source(file, Facts.definition_name(node)) =>
            Facts.marked_private(file, node, marked) for node in Facts.forms(file, "struct")
    ]
    # Marker covers struct, `@kwdef` and docstring around it, or whole module; trailing marker covers nothing.
    @test private[1:8] == [
        "A" => true,
        "B" => true,
        "C" => false,
        "D" => true,
        "E" => true,
        "F" => false,
        "G" => false,
        "H" => false,
    ]
    # Block comment before marker counts as blank, as opt-out check reads it; `;` chain marks first statement only.
    @test private[9:11] == ["I" => true, "J" => true, "K" => false]
    # Second marker before same statement reuses first scan.
    @test private[12:end] == ["L" => true]
    @test length(marked) == 7
end

include(joinpath(@__DIR__, "private", "PrivateSites.jl"))

@testset "private module covers files it includes" begin
    paths = [
        joinpath(@__DIR__, "private", name) for
        name in ("PrivateSites.jl", "internal_part.jl", "open_part.jl")
    ]
    files = [
        Corset.Syntax.parse_file(path, read(path, String), Role.package) for path in paths
    ]
    package = Corset.Package.package_facts(Corset.Package.module_tree(PrivateSites), files)
    private = Dict(nameof(site.type) => site.private for site in package.structs)
    @test private == Dict(:Hidden => true, :Shown => false, :Semi => true, :After => false)
    # `Generated` comes from `@eval` with `$name`: no form matches, so it stays public.
    marked = Dict(file.path => Facts.private_starts(file) for file in files)
    hidden = Corset.Package.private_modules(
        Corset.Package.module_tree(PrivateSites), files, marked
    )
    @test hidden == Base.IdSet{Module}([PrivateSites.Internal])
    @test isdefined(PrivateSites, :Generated)
end

module WorldCases
struct Point end
shown(::Point) = 1
end

@testset "dispatch lookups at package world" begin
    facts = Corset.Package.package_facts([WorldCases], Facts.SyntaxFile[])
    signature = Tuple{typeof(WorldCases.shown),Vararg{Any}}
    loaded = Facts.matching_methods(signature, facts.world)
    @test loaded == collect(Base.methods(WorldCases.shown))
    # Definitions after package load stay out of package world.
    Core.eval(WorldCases, :(shown(::Int) = 2))
    @test Facts.matching_methods(signature, facts.world) == loaded &&
        length(Base.methods(WorldCases.shown)) == 2
    @test Facts.invoked_method(
        Tuple{typeof(WorldCases.shown),WorldCases.Point}, facts.world
    ) === only(loaded)
    @test_throws ErrorException Facts.invoked_method(
        Tuple{typeof(WorldCases.shown),Int}, facts.world
    )
    # Lookup in world past latest finds nothing: fails loud.
    @test_throws ErrorException Facts.matching_methods(signature, typemax(UInt))
    world = Base.get_world_counter()
    # Worker can hold `!` method of other test file: `iseven` has none.
    @test Facts.reaches_base(Tuple{typeof(iseven),Int}, world)
    # Package method, and call without method.
    @test !Facts.reaches_base(Tuple{typeof(Facts.reaches_base),Type,UInt}, world)
    @test !Facts.reaches_base(Tuple{typeof(iseven)}, world)
    @test Facts.binding_owner(WorldCases, :Point) === WorldCases &&
        Facts.binding_owner(WorldCases, :println) === Base &&
        isnothing(Facts.binding_owner(WorldCases, :absent))
end
