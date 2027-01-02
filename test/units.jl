# Unit tests for skeleton pieces that UI snapshots do not reach.

using Corset: Corset
using Corset.Facts:
    Facts,
    Span,
    Label,
    Edit,
    Fix,
    PlainFix,
    Finding,
    PlainFinding,
    Precision,
    Tier,
    Confidence,
    Group,
    Role,
    IndexedPattern,
    @pattern,
    BlindSpot
using Corset.Config: Config, ConfigError, Flags, Kind, Level, Settings
using Corset.Engine: Diagnostic, PlainDiagnostic, Report
using Corset.Rules: REGISTRY, entry
using ErrorTypes: is_error, none, unwrap
using EvilArrays: EvilArray
using Logging: Logging, with_logger
using Moshi.Data: isa_variant
using Moshi.Match: @match
using Test: @test, @testset, @test_throws, LogRecord, TestLogger

include("helpers.jl")

"""Structs for growth tests: `Leaf` stands for struct that struct fix gives type parameters."""
module GrowthCases
"""Struct that grows."""
struct Leaf
    name::String
end

struct Escaped
    var"sample value"::String
end

mutable struct ConstField
    const flag::Bool
    name::String
end

mutable struct AtomicField
    @atomic name::String
end

"""Struct whose fields hold type values, with constructor of its own."""
mutable struct Tagged
    kind::DataType
    other::Union{Nothing,DataType}
    Tagged(kind) = new(kind, nothing)
end

"""Struct with field that takes parameter beside field that holds type value."""
struct Labeled
    label::String
    kind::DataType
end

"""Mutable struct with constant label and writable users."""
mutable struct Lazy
    const label::String
    users::Union{Nothing,Vector{Int}}
end

mutable struct Link
    label::String
    next::Union{Nothing,Link}
end

"""Wrapper with no `convert` between its parameterizations."""
struct Wrapper{T}
    value::T
end

"""Crate of one item, for exported alias alone."""
struct Crate{T}
    item::T
end
export LeafCrate
"""Exported alias: Julia prints `Crate{Leaf}` by its name."""
const LeafCrate = Crate{Leaf}

"""Seed whose aliases name other old types but open to one type: they block its growth."""
struct Seed
    name::String
end
const Rows = Vector{Vector{Seed}}
const LooseRows = Vector{Vector{<:Seed}}

"""Bud with alias of one type in two modules: place of shared method for old type stays unknown."""
struct Bud
    name::String
end
const Buds = Vector{Bud}
module Nursery
    using ..GrowthCases: Bud
    const Buds = Vector{Bud}
end

"""Sprout in pot: aliases open alike only once `Pot` grows with `Sprout`."""
struct Sprout
    name::String
end
struct Pot
    sprout::Sprout
end
const Bed = Tuple{Vector{Sprout},Vector{Vector{Pot}}}
const LooseBed = Tuple{Vector{Sprout},Vector{Vector{<:Pot}}}

module ConcreteStructs
    macro concrete(definition)
        return esc(definition)
    end

    struct Shadowed
        name::String
    end
end
end

"""External facts that hold explicit `imports` only."""
imports_only(imports::AbstractVector{<:Facts.ExplicitImport})::Facts.ExternalFacts =
    Facts.ExternalFacts(
        Tuple{Facts.MethodSite,Facts.MethodSite}[],
        Facts.MethodSite[],
        Facts.InternalAccess[],
        Facts.BareUsing[],
        imports,
        Facts.BlindSpot{String}[],
    )

"""Finding in file `name` with primary span `bytes`, causes `causes` and fix `fix`."""
function sample_finding(
    bytes::UnitRange{Int};
    precision=Precision.exact,
    causes=Label{String}[],
    fix=none(PlainFix),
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

"""Field writes of package that writes no field after construction."""
const NO_WRITES = (selectors=Set{Facts.FieldName}(), computed=false)

"""Field writes of package that writes fields `selectors` by literal selector alone."""
literal_writes(selectors::AbstractVector{<:Facts.FieldName})::Facts.FieldWrites =
    (selectors=Set{Facts.FieldName}(selectors), computed=false)

@testset "findings with and without fix share one concrete type" begin
    fixed = sample_finding(
        1:1; fix=Fix("t", [Edit(Span("f.jl", 1, 1, Precision.exact), "A")], Tier.safe)
    )
    waiting = sample_finding(1:1)
    @test isconcretetype(PlainFinding)
    # Inference reads type of analysis that disk cache gives back, so printing code compiles for one type.
    @test isconcretetype(Corset.Engine.PlainAnalysis)
    @test isconcretetype(Corset.Engine.PlainReport)
    @test eltype([fixed, waiting]) == typeof(fixed) == typeof(waiting) == PlainFinding
    @test is_error(waiting.fix) && unwrap(fixed.fix).tier == Tier.safe
    # Reader of optional fix knows its result type.
    @test Base.promote_op(Corset.Fixes.applies, typeof(waiting.fix), Tier.T) == Bool
    @test !Corset.Fixes.applies(waiting.fix, Tier.breaking)
    @test Corset.Fixes.applies(fixed.fix, Tier.safe)
end

@testset "fix round limit reports edited files" begin
    mktemp() do path, err
        cli = Corset.CLI
        args = ["fix", "src", "--tier", "breaking"]
        stages = String[]
        code = cli.relaunch_fix(args, err) do round_args, stage
            push!(stages, stage)
            if first(round_args) == "fix"
                @test round_args == args
                return cli.EXIT_RECHECK
            end
            @test round_args == ["check", "src"]
            @test read(path, String) ==
                "corset: reached fix limit of $(cli.FIX_ROUNDS) rounds; checking edited files\n"
            return cli.EXIT_FAIL
        end
        @test code == cli.EXIT_FAIL
        @test stages == [fill("analysis process", cli.FIX_ROUNDS); "check process"]
    end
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
    @test Corset.CLI.recheck_arguments([
        "fix", "--tier", "safe", "--tier=likely", "--tier", "breaking", "src"
    ]) == ["check", "src"]
    @test Corset.CLI.recheck_arguments(["fix", "--tier", "safe", "--", "--tier=source"]) ==
        ["check", "--", "--tier=source"]
    @test Corset.CLI.recheck_arguments([
        "fix", "--tie", "safe", "--tie=likely", "--timings", "src"
    ]) == ["check", "--timings", "src"]
    findings = [
        sample_finding(1:1; fix=Fix("t", [edit(1, 1, "A")], Tier.safe)),
        sample_finding(5:7; fix=Fix("t", [edit(5, 7, "xyz")], Tier.breaking)),
        sample_finding(2:2; fix=Fix("t", Edit{String}[], Tier.manual)),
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
    # Fix that carries edit of other fix applies beside it; equal replacement applies once.
    own, carried = Fix("t", [edit(1, 3, "x")], Tier.likely),
    Fix("t", [edit(5, 7, "y"), edit(1, 3, "x")], Tier.likely)
    @test Corset.Fixes.applicable_edits(
        [sample_finding(1:3; fix=own), sample_finding(5:7; fix=carried)], Tier.likely
    ) == [edit(1, 3, "x"), edit(5, 7, "y")]
    # Other replacement of same bytes still skips fix whole.
    rival = Fix("t", [edit(5, 7, "y"), edit(1, 3, "z")], Tier.likely)
    @test Corset.Fixes.applicable_edits(
        [sample_finding(1:3; fix=own), sample_finding(5:7; fix=rival)], Tier.likely
    ) == [edit(1, 3, "x")]
    # Equal insertion twice in one fix applies once.
    twice = Fix(
        "t",
        [edit(1, 0, "using A\n"), edit(5, 7, "y"), edit(1, 0, "using A\n")],
        Tier.likely,
    )
    @test Corset.Fixes.applicable_edits([sample_finding(5:7; fix=twice)], Tier.likely) ==
        [edit(1, 0, "using A\n"), edit(5, 7, "y")]
end

@testset "repairs join chosen fix" begin
    edit(first, last, replacement) =
        Edit(Span("f.jl", first, last, Precision.exact), replacement)
    unit(edits::Edit...; rules::Vector{Symbol}=Symbol[]) =
        (edits=Edit{String}[edits...], rules=rules)
    grows = Fix(
        "t",
        [edit(2, 3, "XY")],
        Tier.breaking,
        [unit(edit(10, 9, "<:")), unit(edit(20, 19, "<:"), edit(30, 29, "<:"))],
    )
    # Unit that no chosen edit overlaps joins main edits of its fix.
    @test Corset.Fixes.applicable_edits([sample_finding(1:1; fix=grows)], Tier.breaking) ==
        [edit(2, 3, "XY"), edit(10, 9, "<:"), edit(20, 19, "<:"), edit(30, 29, "<:")]
    # Other fix rewrites code of unit: unit drops whole, later in finding order too; other unit still joins.
    rival = Fix("t", [edit(25, 32, "AbstractVector{<:Span}")], Tier.likely)
    @test Corset.Fixes.applicable_edits(
        [sample_finding(1:1; fix=grows), sample_finding(25:25; fix=rival)], Tier.breaking
    ) == [edit(2, 3, "XY"), edit(10, 9, "<:"), edit(25, 32, "AbstractVector{<:Span}")]
    # Unit equal to edit of other fix joins: equal edits apply once.
    carried = Fix("t", [edit(10, 9, "<:")], Tier.likely)
    @test Corset.Fixes.applicable_edits(
        [sample_finding(5:5; fix=carried), sample_finding(1:1; fix=grows)], Tier.breaking
    ) == [edit(10, 9, "<:"), edit(2, 3, "XY"), edit(20, 19, "<:"), edit(30, 29, "<:")]
    # Fix that run skips, by overlap or by tier, carries no unit.
    blocker = Fix("t", [edit(1, 2, "x")], Tier.safe)
    @test Corset.Fixes.applicable_edits(
        [sample_finding(1:1; fix=blocker), sample_finding(1:1; fix=grows)], Tier.breaking
    ) == [edit(1, 2, "x")]
    @test isempty(
        Corset.Fixes.applicable_edits([sample_finding(1:1; fix=grows)], Tier.likely)
    )
    # Repaired finding shows units among its edits and carries no repair left.
    shown = unwrap(
        only(Corset.Fixes.repaired([sample_finding(1:1; fix=grows)], Tier.breaking)).fix
    )
    @test isempty(shown.repairs) && length(shown.edits) == 4
    # Opt-out of rule of unit drops unit: waived holder keeps declared types, and its constructor converts.
    kept = unit(edit(40, 39, "<:"); rules=[:field])
    held = Fix(
        "t", [edit(1, 0, "@concrete ")], Tier.breaking, [kept, unit(edit(50, 49, "<:"))]
    )
    optouts(rule::Symbol) =
        Corset.OptOuts.opt_out_index(Dict("f.jl" => [Facts.OptOut([rule], 35:36, 38:45)]))
    @test unwrap(
        Corset.OptOuts.guarded(sample_finding(1:1; fix=held), optouts(:field)).fix
    ).repairs == [unit(edit(50, 49, "<:"))]
    @test unwrap(
        Corset.OptOuts.guarded(sample_finding(1:1; fix=held), optouts(:other)).fix
    ).repairs == held.repairs
    # Both field findings carry one struct fix. Either field rule can waive code in its main edits.
    shared = Fix("rewrite fields", [edit(2, 3, "T"), edit(40, 39, "::U")], Tier.breaking)
    finding = sample_finding(1:1; fix=shared)
    concrete = Finding(
        Symbol("concrete-field"),
        finding.kind,
        finding.confidence,
        finding.message,
        finding.primary,
        finding.causes,
        finding.why,
        shared,
    )
    waived = Corset.OptOuts.guarded(concrete, optouts(Symbol("vague-field")))
    @test isempty(Corset.Fixes.applicable_edits([waived], Tier.breaking))
end

@testset "grown structs open invariant parameters" begin
    grown = Base.IdSet{Core.TypeName}([GrowthCases.Leaf.name])
    opened(type) = Facts.opened_grown(type, grown)
    @test opened(GrowthCases.Leaf) === GrowthCases.Leaf
    @test opened(Vector{GrowthCases.Leaf}) == Vector{<:GrowthCases.Leaf}
    @test opened(Vector{Vector{GrowthCases.Leaf}}) == Vector{<:Vector{<:GrowthCases.Leaf}}
    @test opened(Dict{String,GrowthCases.Leaf}) == Dict{String,<:GrowthCases.Leaf}
    # Covariant members stay in place, and `Type` holds type value.
    @test opened(Tuple{GrowthCases.Leaf,Vector{GrowthCases.Leaf}}) ==
        Tuple{GrowthCases.Leaf,Vector{<:GrowthCases.Leaf}}
    @test opened(Union{Nothing,Vector{GrowthCases.Leaf}}) ==
        Union{Nothing,Vector{<:GrowthCases.Leaf}}
    @test opened(Type{Vector{GrowthCases.Leaf}}) === Type{Vector{GrowthCases.Leaf}}
    @test opened(AbstractVector{<:Pair{GrowthCases.Leaf,Int}}) ==
        AbstractVector{<:Pair{<:GrowthCases.Leaf,Int}}
    # Opened parameter nests inside old variable; text keeps `{<:Bound}` form only in parameter order.
    @test opened(Pair{GrowthCases.Leaf,<:Integer}) == Pair{<:GrowthCases.Leaf,<:Integer}
    @test !occursin("where", string(opened(Pair{GrowthCases.Leaf,<:Integer})))
    @test opened(Vector{Int}) === Vector{Int}
    @test isempty(Facts.grown_names!(Core.TypeName[], Vararg, grown))
    # Field that names grown struct gets issue; `Type{Leaf}` field holds type value and passes.
    @test Facts.isa_variant(
        something(Facts.grown_problem(GrowthCases.Leaf, true, grown)),
        Facts.FieldProblem.Concrete,
    )
    @test Facts.isa_variant(
        something(Facts.grown_problem(Union{Nothing,GrowthCases.Leaf}, true, grown)),
        Facts.FieldProblem.Concrete,
    )
    @test isnothing(Facts.grown_problem(Type{GrowthCases.Leaf}, true, grown))
    @test isnothing(Facts.grown_problem(TypeVar(:Field), false, grown))
    @test Facts.isa_variant(
        something(Facts.grown_problem(Any, false, grown)), Facts.FieldProblem.Vague
    )
    @test isnothing(
        Facts.grown_problem(GrowthCases.Leaf, true, Base.IdSet{Core.TypeName}())
    )
end

@testset "concrete fix preserves escaped field name" begin
    text = "module GrowthCases\nstruct Escaped\n    var\"sample value\"::String\nend\nend\n"
    file = Corset.Syntax.parse_file("f.jl", text, Role.package)
    site = Facts.StructSite(GrowthCases.Escaped, file, only(Facts.forms(file, "struct")))
    grown = Base.IdSet{Core.TypeName}()
    issues = Facts.field_issues([site], grown)
    fix = Facts.struct_fix(issues, site, true, grown, NO_WRITES)
    @test any(
        edit -> edit.replacement == "var\"sample value\" <: AbstractString", fix.edits
    )
end

@testset "bounded field syntax belongs to concrete structs" begin
    text = """
    struct Checked
        Int <: Number
        count::Int
    end
    @concrete struct Bounded
        count <: Integer
    end
    ConcreteStructs.@concrete Base.@kwdef struct Qualified
        count <: Integer = 0
    end
    """
    file = Corset.Syntax.parse_file("fields.jl", text, Role.package)
    for definition in Facts.forms(file, "struct")
        @test Facts.identifier_name.(Facts.struct_fields(definition)) == ["count"]
    end
    @test length(Facts.forms(file, "struct")) == 3
end

@testset "growth repairs open Vararg element containers" begin
    text = "f(groups::Vararg{Vector{Leaf}}) = length(groups)\n"
    file = Corset.Syntax.parse_file("f.jl", text, Role.package)
    definition = only(Facts.forms(file, "function"))
    argument = only(something(Facts.signature(definition)).arguments)
    edits, names = Edit{String}[], Core.TypeName[]
    grown = Base.IdSet{Core.TypeName}([GrowthCases.Leaf.name])
    Facts.opening_edits!(
        edits,
        names,
        GrowthCases,
        file,
        only(Facts.argument_annotations(argument)),
        Dict{Symbol,TypeVar}(),
        grown,
    )
    @test Corset.Fixes.apply_edits(text, edits) ==
        replace(text, "Vector{Leaf}" => "Vector{<:Leaf}")
end

@testset "growth repairs open containers inside inline where clauses" begin
    text = "f(groups::Vector{Tuple{Leaf, T}} where T) = length(groups)\n"
    file = Corset.Syntax.parse_file("f.jl", text, Role.package)
    definition = only(Facts.forms(file, "function"))
    argument = only(something(Facts.signature(definition)).arguments)
    edits, names = Edit{String}[], Core.TypeName[]
    grown = Base.IdSet{Core.TypeName}([GrowthCases.Leaf.name])
    Facts.opening_edits!(
        edits,
        names,
        GrowthCases,
        file,
        only(Facts.argument_annotations(argument)),
        Dict{Symbol,TypeVar}(),
        grown,
    )
    @test Corset.Fixes.apply_edits(text, edits) ==
        replace(text, "Vector{Tuple" => "Vector{<:Tuple")
end

@testset "growth repairs open bounds of where clause" begin
    text = "f(groups::Vector{T} where {T<:Vector{Leaf}}) = length(groups)\n"
    file = Corset.Syntax.parse_file("f.jl", text, Role.package)
    argument = only(
        something(Facts.signature(only(Facts.forms(file, "function")))).arguments
    )
    edits, names = Edit{String}[], Core.TypeName[]
    Facts.opening_edits!(
        edits,
        names,
        GrowthCases,
        file,
        only(Facts.argument_annotations(argument)),
        Dict{Symbol,TypeVar}(),
        Base.IdSet{Core.TypeName}([GrowthCases.Leaf.name]),
    )
    @test occursin("T<:Vector{<:Leaf}", Corset.Fixes.apply_edits(text, edits))
end

@testset "growth repairs open type of grown struct in trait method" begin
    # `eltype(typeof(leaf))` passes `Leaf{T}` once `Leaf` grows: `Type{Leaf}` matches only `UnionAll`.
    open_text(text::AbstractString)::String = begin
        file = Corset.Syntax.parse_file("f.jl", String(text), Role.package)
        edits, names = Edit{String}[], Core.TypeName[]
        grown = Base.IdSet{Core.TypeName}([
            GrowthCases.Leaf.name, Base.unwrap_unionall(GrowthCases.Wrapper).name
        ])
        for argument in
            something(Facts.signature(only(Facts.forms(file, "function")))).arguments

            Facts.opening_edits!(
                edits,
                names,
                GrowthCases,
                file,
                only(Facts.argument_annotations(argument)),
                Dict{Symbol,TypeVar}(),
                grown,
            )
        end
        Corset.Fixes.apply_edits(file.text, edits)
    end
    @test open_text("Base.eltype(::Type{Leaf}) = Int\n") ==
        "Base.eltype(::Type{<:Leaf}) = Int\n"
    @test open_text("Base.eltype(::Type{Wrapper{Int}}) = Int\n") ==
        "Base.eltype(::Type{<:Wrapper{Int}}) = Int\n"
    @test open_text("Base.eltype(::Type{Wrapper}) = Any\n") ==
        "Base.eltype(::Type{Wrapper}) = Any\n"
    @test open_text(SubString("Base.eltype(::Type{<:Leaf}) = Int\n")) ==
        "Base.eltype(::Type{<:Leaf}) = Int\n"
    # Type of other struct, and `Val`, hold one value.
    @test open_text("f(::Type{Int}, ::Val{Leaf}) = 0\n") ==
        "f(::Type{Int}, ::Val{Leaf}) = 0\n"
end

@testset "alias builder names no argument after type name" begin
    @test Facts.builder_text(:Leaves, "Vector{Leaf}", "Type", "Any") ==
        "(::Type{Leaves})(arguments::Any...; keywords...)::Leaves = (Vector{Leaf})(arguments...; keywords...)"
    # Argument named as alias or as name of old type would shadow it in return annotation or body.
    @test Facts.builder_text(:arguments, "Vector{keywords}", "Core.Type", "Core.Any") ==
        "(::Core.Type{arguments})(arguments2::Core.Any...; keywords2...)::arguments = (Vector{keywords})(arguments2...; keywords2...)"
end

@testset "alias builder only for alias that code uses as value" begin
    text = "const Runs = Vector{Run}\nconst Used = Vector{Run}\nf(r::Runs, s::Vector{Runs}, t::Boxes.Runs)::Runs = Runs[]\nusing .Boxes: Runs\nmake() = Used()\nkeep = Boxes.Used\n"
    file = Corset.Syntax.parse_file("aliases.jl", text, Role.package)
    @test Facts.value_names([file], Set([:Runs, :Used])) == Set([:Used])
    @test isempty(Facts.value_names([file], Set([:Runs])))
end

module ExportedGrowth
export ExportedLeaves

struct Leaf
    name::String
end
const ExportedLeaves = Vector{Leaf}
end

@testset "renamed import keeps builder for source alias" begin
    text = "using .Boxes: ImportedLeaves as LocalLeaves\nmake() = LocalLeaves()\n"
    file = Corset.Syntax.parse_file("imports.jl", text, Role.package)
    @test Facts.value_names([file], Set([:ImportedLeaves])) == Set([:ImportedLeaves])
end

@testset "public alias keeps constructor for outside callers" begin
    file = Corset.Syntax.parse_file(@__FILE__, read(@__FILE__, String), Role.package)
    package = Corset.Package.package_facts([ExportedGrowth], [file])
    repaired = Facts.alias_units(package, [file], package.growth.grown)
    @test any(
        edit -> occursin("::Type{ExportedLeaves}", edit.replacement),
        only(repaired.units).edits,
    )
end

const CROWDED_TEXT = """
module CrowdedGrowth
export CrowdedLeaves
struct Leaf
    name::String
end
const CrowdedLeaves = Vector{Leaf}; const LIMIT = 3
end
"""
const CROWDED = Base.include_string(@__MODULE__, CROWDED_TEXT, "/p/crowded.jl")

@testset "public alias that shares its line leaves growth manual" begin
    file = Corset.Syntax.parse_file("/p/crowded.jl", CROWDED_TEXT, Role.package)
    package = Corset.Package.package_facts([CROWDED], [file])
    reason = "then add method that builds old type of alias `CrowdedLeaves` by hand"
    repaired = Facts.alias_units(package, [file], package.growth.grown)
    @test isempty(repaired.units)
    @test repaired.blocked[CROWDED.Leaf.name] == reason
    facts = Facts.FactSet(
        [file], String[], Facts.Ban[], nothing, package, nothing, nothing, nothing, nothing
    )
    fix = unwrap(only(Corset.Rules.ConcreteField.findings(facts)).fix)
    @test fix.tier == Tier.manual && endswith(fix.text, reason)
end

@testset "result annotation under where clause converts, dictionary converts its values" begin
    signature = Corset.Syntax.parse_file(
        "h.jl", "(h(x::T)::Vector{Leaf}) where {T} = x\n", Role.package
    )
    @test count(Facts.converting_annotation, Facts.forms(signature, "::")) == 1
    file = Corset.Syntax.parse_file(
        "g.jl", "g(x) = (table::Dict{String, Leaf} = x; table)\n", Role.package
    )
    @test Facts.converts_grown(
        GrowthCases,
        file,
        Facts.children_of(only(Facts.forms(file, "::")))[2],
        Dict{Symbol,TypeVar}(),
        Base.IdSet{Core.TypeName}([GrowthCases.Leaf.name]),
        Tuple{},
        Base.get_world_counter(),
    )
end

@testset "growth repair opens body annotations that cannot convert" begin
    text = """
    function f(x)::Vector{Leaf}
        y::Vector{Leaf} = x
        (left::Vector{Leaf}, tail) = (Any[], x)
        local z::Wrapper{Leaf}
        nested_tuple::Tuple{Wrapper{Leaf}} = (Wrapper(x),)
        nested_array::Vector{Wrapper{Leaf}} = [Wrapper(x)]
        abstract_array::AbstractVector{Wrapper{Leaf}} = [Wrapper(x)]
        named::NamedTuple{(:leaf,), Tuple{Wrapper{Leaf}}} = (leaf = Wrapper(x),)
        g(w::Vector{Leaf} = w) = w
        return (x::Vector{Leaf}, ((v::Vector{Leaf}) -> v))
    end
    """
    file = Corset.Syntax.parse_file("f.jl", text, Role.package)
    converting = Dict(
        Facts.source(file, node) => Facts.converting_annotation(node) for
        node in Facts.forms(file, "::")
    )
    @test converting == Dict(
        "f(x)::Vector{Leaf}" => true,
        "y::Vector{Leaf}" => true,
        "left::Vector{Leaf}" => true,
        "z::Wrapper{Leaf}" => true,
        "nested_tuple::Tuple{Wrapper{Leaf}}" => true,
        "nested_array::Vector{Wrapper{Leaf}}" => true,
        "abstract_array::AbstractVector{Wrapper{Leaf}}" => true,
        "named::NamedTuple{(:leaf,), Tuple{Wrapper{Leaf}}}" => true,
        "w::Vector{Leaf}" => false,
        "x::Vector{Leaf}" => false,
        "v::Vector{Leaf}" => false,
    )
    grown = Base.IdSet{Core.TypeName}([GrowthCases.Leaf.name])
    type_node(text) = Facts.children_of(
        only(filter(node -> Facts.source(file, node) == text, Facts.forms(file, "::")))
    )[2]
    # `Vector` converts grown vector into old type, so name stays; `Wrapper` has no such method, so it opens.
    variables, world = Dict{Symbol,TypeVar}(), Base.get_world_counter()
    @test Facts.converts_grown(
        GrowthCases, file, type_node("y::Vector{Leaf}"), variables, grown, Tuple{}, world
    )
    @test !Facts.converts_grown(
        GrowthCases, file, type_node("z::Wrapper{Leaf}"), variables, grown, Tuple{}, world
    )
    @test !Facts.converts_grown(
        GrowthCases,
        file,
        type_node("nested_tuple::Tuple{Wrapper{Leaf}}"),
        variables,
        grown,
        Tuple{},
        world,
    )
    @test !Facts.converts_grown(
        GrowthCases,
        file,
        type_node("nested_array::Vector{Wrapper{Leaf}}"),
        variables,
        grown,
        Tuple{},
        world,
    )
    @test !Facts.converts_grown(
        GrowthCases,
        file,
        type_node("abstract_array::AbstractVector{Wrapper{Leaf}}"),
        variables,
        grown,
        Tuple{},
        world,
    )
    @test !Facts.converts_grown(
        GrowthCases,
        file,
        type_node("named::NamedTuple{(:leaf,), Tuple{Wrapper{Leaf}}}"),
        variables,
        grown,
        Tuple{},
        world,
    )
    generic = Corset.Syntax.parse_file(
        "f.jl",
        "wrap(leaf, item::Ref{T})::Wrapper{Tuple{Leaf, T}} where T = Wrapper((leaf, item[]))",
        Role.package,
    )
    returned = only(
        node for
        node in Facts.forms(generic, "::") if length(Facts.children_of(node)) == 2 &&
            Facts.kind_name(first(Facts.children_of(node))) == "call"
    )
    declared = Tuple{Any,Ref{T}} where {T}
    variables = Facts.signature_variables(declared)
    @test !Facts.converts_grown(
        GrowthCases,
        generic,
        last(Facts.children_of(returned)),
        variables,
        grown,
        declared,
        world,
    )
end

@testset "growth repair respects macro and quotation boundaries" begin
    text = """
    function sample(value)
        @exact value::Vector{Leaf}
        return quote
            raw::Vector{Leaf}
            \$(value::Vector{Leaf})
        end
    end
    """
    file = Corset.Syntax.parse_file("f.jl", text, Role.package)
    visited = String[]
    Facts.visit_annotations(only(Facts.forms(file, "function")), 0) do node
        push!(visited, Facts.source(file, node))
    end
    @test visited == ["(value::Vector{Leaf})"]
end

@testset "growth repair protects locally bound annotation types" begin
    text = """
    function checked(Leaf, values)
        local Container = Vector
        return (values::Vector{Leaf}, values::Container{GlobalLeaf}, values::Other.Leaf)
    end
    """
    file = Corset.Syntax.parse_file("f.jl", text, Role.package)
    definition = only(Facts.forms(file, "function"))
    bindings = Facts.annotation_locals(file)[definition]
    protected = String[]
    Facts.visit_annotations(definition, 0) do node
        annotation = last(Facts.children_of(node))
        Facts.reads_annotation_local(file, annotation, bindings) &&
            push!(protected, Facts.source(file, annotation))
    end
    @test protected == ["Vector{Leaf}", "Container{GlobalLeaf}"]
end

@testset "growth repair protects static parameters of nested definitions" begin
    text = """
    function outer(argument)
        inner(value::Wrapper{Leaf}, ::Type{Leaf}) where {Leaf} = value
        return inner(argument, Real)
    end
    """
    file = Corset.Syntax.parse_file("f.jl", text, Role.package)
    outer, inner = Facts.forms(file, "function")
    locals = Facts.annotation_locals(file)
    @test :Leaf in locals[outer]
    @test :Leaf ∉ locals[inner]
end

@testset "concrete fix checks macro package identity" begin
    text = "module ConcreteStructs\nstruct Shadowed\n    name::String\nend\nend\n"
    file = Corset.Syntax.parse_file("f.jl", text, Role.package)
    site = Facts.StructSite(
        GrowthCases.ConcreteStructs.Shadowed, file, only(Facts.forms(file, "struct"))
    )
    grown = Base.IdSet{Core.TypeName}()
    fix = Facts.struct_fix(Facts.field_issues([site], grown), site, true, grown, NO_WRITES)
    @test any(edit -> startswith(edit.replacement, "Shadowed{"), fix.edits)
    @test all(edit -> !occursin("@concrete", edit.replacement), fix.edits)
end

@testset "concrete import must execute before the struct" begin
    for case in (
        (before="using ConcreteStructs: @concrete\n", after="", earlier=true),
        (before="", after="using ConcreteStructs: @concrete\n", earlier=false),
        (
            before="if false\nusing ConcreteStructs: @concrete\nend\n",
            after="",
            earlier=false,
        ),
    )
        text = "module Package\n$(case.before)struct Model\n    field::String\nend\n$(case.after)end\n"
        file = Corset.Syntax.parse_file("f.jl", text, Role.package)
        start = Facts.span(file, only(Facts.forms(file, "struct"))).first_byte
        @test Facts.earlier_concrete_import(file, start) == case.earlier
    end
end

"""
Struct fix of sole struct of `type` in module `GrowthCases` with body `fields`, and file text. Code writes fields
after construction as `written` lists.
"""
function growth_fix(
    type::Type, fields::AbstractString; written::Facts.FieldWrites=NO_WRITES
)::@NamedTuple{fix::Facts.Fix, text::String}
    grown = Base.IdSet{Core.TypeName}()
    text = "module GrowthCases\n$(ismutabletype(type) ? "mutable " : "")struct $(nameof(type))\n$fields\nend\nend\n"
    file = Corset.Syntax.parse_file("f.jl", text, Role.package)
    site = Facts.StructSite(type, file, only(Facts.forms(file, "struct")))
    return (
        fix=Facts.struct_fix(Facts.field_issues([site], grown), site, true, grown, written),
        text=text,
    )
end

@testset "struct fix of written mutable field is manual" begin
    text = """
    function update!(x, y, name)
        x.users = Int[]
        x.count += 1
        x.left, y.right = 1, 2
        (x.middle, y.inner), x.outer = (1, 2), 3
        @atomic x.ticks = 1
        @atomicreplace x.slot nothing => Int[]
        @atomic :monotonic x.total + 1
        @atomic x.other + 1
        @atomic x.highest max 3
        seen = @atomic x.seen
        setproperty!(x, :label, "a")
        setproperty!(x, :var"other field", 1)
        Core.setfield!(x, 2, Int[])
        read = x.read
        return read
    end
    """
    file = Corset.Syntax.parse_file("f.jl", text, Role.package)
    found = Facts.written_fields([file])
    @test found.selectors == Set([
        :users,
        :count,
        :left,
        :right,
        :middle,
        :inner,
        :outer,
        :ticks,
        :slot,
        :total,
        :other,
        :highest,
        :label,
        Symbol("other field"),
        2,
    ])
    @test !found.computed
    # Run-time value picks field of write call: it can write any field.
    for call in ("setfield!(x, name, 1)", "setproperty!(x, QuoteNode(:users), 1)")
        computed = Facts.written_fields([
            Corset.Syntax.parse_file("g.jl", "update!(x, name) = $call\n", Role.package)
        ])
        @test isempty(computed.selectors)
        @test computed.computed
    end
    fields = "    const label::String\n    users::Union{Nothing, Vector{Int}}"
    # Parameter of `users` would take `Nothing` from `Lazy("a", nothing)`, so later write of vector fails.
    written = growth_fix(GrowthCases.Lazy, fields; written=literal_writes([:users])).fix
    @test written.tier == Tier.manual
    @test isempty(written.edits)
    @test occursin("later writes of `users` must fit type of first value", written.text)
    @test growth_fix(GrowthCases.Lazy, fields; written=literal_writes([2])).fix.tier ==
        Tier.manual
    @test growth_fix(
        GrowthCases.Lazy, fields; written=(selectors=Set{Facts.FieldName}(), computed=true)
    ).fix.tier == Tier.manual
    # `const` field takes no write after construction.
    @test growth_fix(GrowthCases.Lazy, fields; written=literal_writes([:label])).fix.tier ==
        Tier.breaking
    @test growth_fix(
        GrowthCases.Leaf,
        "    name::String";
        written=(selectors=Set{Facts.FieldName}(), computed=true),
    ).fix.tier == Tier.breaking
end

@testset "field that holds type value gets no type parameter" begin
    # Neither inner constructor nor later write needs parameter, so fix stays automatic.
    held = "    kind::DataType\n    other::Union{Nothing,DataType}\n    Tagged(kind) = new(kind, nothing)"
    fix = growth_fix(GrowthCases.Tagged, held; written=literal_writes([:kind])).fix
    @test fix.tier == Tier.breaking
    @test fix.text == "declare `kind::Type`, `other::Union{Nothing, Type}` in `Tagged`"
    @test [edit.replacement for edit in fix.edits] == ["Type", "Union{Nothing, Type}"]
    text = "module GrowthCases\nstruct Labeled\n    label::String\n    kind::DataType\nend\nend\n"
    file = Corset.Syntax.parse_file("f.jl", text, Role.package)
    site = Facts.StructSite(GrowthCases.Labeled, file, only(Facts.forms(file, "struct")))
    growth = Facts.struct_growth([site], NO_WRITES, Module[])
    @test GrowthCases.Labeled.name in growth.grown
    mixed(concrete) =
        Facts.struct_fix(growth.issues, site, concrete, growth.grown, growth.written)
    @test occursin("declare `label::L`, `kind::Type`", mixed(false).text)
    @test occursin("declare `label <: AbstractString`, `kind::Type`", mixed(true).text)
    @test "kind::Type" in [edit.replacement for edit in mixed(true).edits]
    # Struct without new parameter keeps its concrete type, so nothing that names it needs repair.
    plain = "module GrowthCases\nmutable struct Tagged\n    kind::DataType\nend\nend\n"
    plain_file = Corset.Syntax.parse_file("g.jl", plain, Role.package)
    plain_site = Facts.StructSite(
        GrowthCases.Tagged, plain_file, only(Facts.forms(plain_file, "struct"))
    )
    @test isempty(Facts.struct_growth([plain_site], NO_WRITES, Module[]).grown)
end

@testset "growth of written self-reference stays manual" begin
    text = """
    mutable struct Link
        label::String
        next::Union{Nothing, Link}
    end
    connect!(link, next) = (link.next = next)
    """
    file = Corset.Syntax.parse_file("link.jl", text, Role.package)
    site = Facts.StructSite(GrowthCases.Link, file, only(Facts.forms(file, "struct")))
    growth = Facts.struct_growth([site], Facts.written_fields([file]), Module[])
    @test isempty(growth.grown)
    @test only(growth.issues).field === :label
    fix = Facts.struct_fix(growth.issues, site, false, growth.grown, growth.written)
    @test fix.tier == Tier.manual && isempty(fix.edits)
end

"""Exported alias `Open` defined after `Closed`: Julia prints `Crate{<:Leaf}` as `Open`."""
module LateAlias
struct Leaf
    name::String
end
struct Crate{T}
    item::T
end
const Closed = Crate{Leaf}
export Open
const Open = Crate{<:Leaf}
"""Alias of `Crate` in other module under same name."""
module Inner
    import ..Crate as OuterCrate
    import ..Leaf
    const Crate = OuterCrate{Leaf}
end
end

@testset "alias repair prints package aliases in full" begin
    aliases = Facts.package_alias_names([GrowthCases])
    @test :LeafCrate in aliases
    @test :Rows in aliases
    @test !(:Leaf in aliases)
    @test !(:Crate in aliases)
    @test Facts.unaliased_text(Vector{GrowthCases.Leaf}, GrowthCases, aliases) ==
        "Vector{Leaf}"
    @test Facts.unaliased_text(
        GrowthCases.Crate{GrowthCases.Leaf}, GrowthCases, Set{Symbol}()
    ) == "LeafCrate"
    # Opened alias would stand for opened type, so text names old type in full.
    @test Facts.unaliased_text(GrowthCases.Crate{GrowthCases.Leaf}, GrowthCases, aliases) ==
        "Crate{Leaf}"
    nested = Some{GrowthCases.Crate{GrowthCases.Leaf}}
    @test Facts.reads_alias(Meta.parse("Some{GrowthCases.LeafCrate}"), aliases)
    @test !Facts.reads_alias(Meta.parse("Val{:LeafCrate}"), aliases)
    @test Facts.unaliased_text(nested, @__MODULE__, aliases) ==
        Facts.enclosed_text(nested, @__MODULE__; aliases=false)
    # Opened `Closed` printed as `Open` would read `Open` before its definition loads.
    @test Facts.enclosed_text(LateAlias.Crate{<:LateAlias.Leaf}, LateAlias) == "Open"
    @test Facts.unaliased_text(
        LateAlias.Crate{<:LateAlias.Leaf}, LateAlias, Facts.package_alias_names([LateAlias])
    ) == "Crate{<:Leaf}"
    @test :Crate in Facts.package_alias_names([LateAlias.Inner])
end

@testset "aliases that need two methods of one signature block growth" begin
    seed, bud, leaf = (
        Base.unwrap_unionall(type).name for
        type in (GrowthCases.Seed, GrowthCases.Bud, GrowthCases.Leaf)
    )
    modules = [GrowthCases, GrowthCases.Nursery]
    blocked = Facts.alias_conflicts(modules, Base.IdSet{Core.TypeName}([seed, bud, leaf]))
    @test occursin(
        "aliases `LooseRows`, `Rows` by hand: they name other old types but open to one type",
        blocked[seed],
    )
    @test occursin("they lie in several modules", blocked[bud])
    @test !haskey(blocked, leaf)
    text = "module GrowthCases\nstruct Seed\n    name::String\nend\nend\n"
    file = Corset.Syntax.parse_file("f.jl", text, Role.package)
    site = Facts.StructSite(GrowthCases.Seed, file, only(Facts.forms(file, "struct")))
    growth = Facts.struct_growth([site], NO_WRITES, modules)
    @test isempty(growth.grown)
    @test haskey(growth.blocked, seed)
    @test only(growth.issues).field === :name
end

@testset "struct that holder brings into alias conflict stays blocked" begin
    # Round 1 grows `Sprout`; round 2 adds `Pot`, so aliases open alike and block both; blocks stay, so growth ends.
    text = "module GrowthCases\nstruct Sprout\n    name::String\nend\nstruct Pot\n    sprout::Sprout\nend\nend\n"
    file = Corset.Syntax.parse_file("f.jl", text, Role.package)
    sites = [
        Facts.StructSite(type, file, node) for (type, node) in
        zip((GrowthCases.Sprout, GrowthCases.Pot), Facts.forms(file, "struct"))
    ]
    growth = Facts.struct_growth(sites, NO_WRITES, [GrowthCases])
    @test isempty(growth.grown)
    @test issetequal(
        keys(growth.blocked),
        [Base.unwrap_unionall(type).name for type in (GrowthCases.Sprout, GrowthCases.Pot)],
    )
end

@testset "opt-out of field rule keeps struct and its holders out of growth" begin
    sprout, pot = (
        Base.unwrap_unionall(type).name for type in (GrowthCases.Sprout, GrowthCases.Pot)
    )
    function grown_with(comment::AbstractString, trailing::AbstractString)::Facts.Growth
        text = "module GrowthCases\n$(comment)struct Sprout\n    name::String$trailing\nend\nstruct Pot\n    sprout::Sprout\nend\nend\n"
        file = Corset.Syntax.parse_file("f.jl", text, Role.package)
        sites = [
            Facts.StructSite(type, file, node) for (type, node) in
            zip((GrowthCases.Sprout, GrowthCases.Pot), Facts.forms(file, "struct"))
        ]
        return Facts.struct_growth(sites, NO_WRITES, Module[])
    end
    @test issetequal(grown_with("", "").grown, [sprout, pot])
    for (comment, trailing) in (
        (SubString("# corset: allow concrete-field -- kept\n", 1), ""),
        ("", "  # corset: allow vague-field -- kept"),
    )
        growth = grown_with(comment, trailing)
        @test isempty(growth.grown)
        @test growth.blocked[sprout] == "opt-out covers code fix edits, so apply it by hand"
        # `Sprout` keeps its type, so `Pot` field that names it passes.
        @test [issue.field for issue in growth.issues] == [:name]
    end
    @test issetequal(
        grown_with("# corset: allow one-letter -- other rule\n", "").grown, [sprout, pot]
    )
end

@testset "opt-out at import anchor leaves explicit struct fix applicable" begin
    text = """
    module GrowthCases
    struct Kept; item::String; end # corset: allow concrete-field -- keep field type
    struct Leaf
        name::String
    end
    end
    """
    file = Corset.Syntax.parse_file("f.jl", text, Role.package)
    site = Facts.StructSite(GrowthCases.Leaf, file, last(Facts.forms(file, "struct")))
    grown = Facts.struct_growth([site], NO_WRITES, Module[])
    @test GrowthCases.Leaf.name in grown.grown
    planned = Facts.struct_fix(grown.issues, site, true, grown.grown, grown.written)
    @test any(edit -> startswith(edit.replacement, "Leaf{"), planned.edits)
    finding = Finding(
        Symbol("concrete-field"),
        :field,
        Confidence.definite,
        "headline",
        Label(Facts.span(file, only(grown.issues).node), "field"),
        Label{String}[],
        "reason",
        planned,
    )
    scopes = Corset.OptOuts.opt_out_index(
        Dict(file.path => Facts.OptOut[only(file.opt_outs)])
    )
    @test unwrap(Corset.OptOuts.guarded(finding, scopes).fix).tier == Tier.breaking
end

@testset "concrete fix keeps const fields and leaves atomic declarations" begin
    # Macro takes `const` field; it leaves `@atomic` declaration as is, so atomic struct gets explicit parameters.
    @test any(
        edit -> edit.replacement == "@concrete ",
        growth_fix(GrowthCases.ConstField, "    const flag::Bool\n    name::String").fix.edits,
    )
    atomic = growth_fix(GrowthCases.AtomicField, SubString("    @atomic name::String")).fix
    @test any(edit -> startswith(edit.replacement, "AtomicField{"), atomic.edits)
    @test all(edit -> !occursin("@concrete", edit.replacement), atomic.edits)
end

@testset "struct fix adds no converting constructor" begin
    # Caller passes declared type: fix keeps no call that relied on conversion, such as `Any[]` for `Vector{Leaf}`.
    fixed = growth_fix(GrowthCases.ConstField, "    const flag::Bool\n    name::String")
    @test fixed.fix.tier == Tier.breaking
    @test !occursin("Base.convert", Corset.Fixes.apply_edits(fixed.text, fixed.fix.edits))
    @test !occursin("constructor", fixed.fix.text)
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

@testset "import follow-up keeps names introduced by another edit" begin
    engine = Corset.Engine
    code = "using .Boxes: IntBox\nf(x::IntBox) = x\ng(x::Any) = x\n"
    file = Corset.Syntax.parse_file("f.jl", code, Role.package)
    using_span = Facts.span(file, only(Facts.forms(file, "using")))
    function last_span(name::String)::Span
        bytes = something(findlast(name, code))
        return Span(file.path, first(bytes), last(bytes), Precision.exact)
    end
    use = last_span("IntBox")
    imported = Facts.ExplicitImport(using_span, [:IntBox], [(:IntBox, use)])
    drop = Diagnostic(
        sample_finding(
            use.first_byte:use.last_byte; fix=Fix("widen", [Edit(use, "Number")], Tier.safe)
        ),
        Level.deny,
        "test",
    )
    add_at = last_span("Any")
    add = Diagnostic(
        sample_finding(
            add_at.first_byte:add_at.last_byte;
            fix=Fix("use alias", [Edit(add_at, "IntBox")], Tier.safe),
        ),
        Level.deny,
        "test",
    )
    files, sole = Dict(file.path => file), Set{Corset.Rules.UnusedImport.PackageLoad}()
    load = Corset.Syntax.parse_file("import.jl", "using Solo\n", Role.package)
    @test Corset.Rules.UnusedImport.sole_loaders([load]) ==
        Set([(role=Role.package, package="Solo")])
    settings = Config.settings(
        nothing,
        Flags(;
            kind=Kind.library, tier=Tier.likely, levels=["unused-import" => Level.deny]
        ),
        REGISTRY,
    )
    no_edits = (scoped=Edit{String}[], uncertain=Edit{String}[])
    uncertain = (scoped=Edit{String}[], uncertain=unwrap(add.finding.fix).edits)
    @test !isnothing(
        engine.import_follow_up(
            imported, file, files, [drop], [1], no_edits, sole, settings
        ),
    )
    @test isnothing(
        engine.import_follow_up(
            imported, file, files, [drop, add], [1, 2], uncertain, sole, settings
        ),
    )
    partial = Corset.Syntax.parse_file(
        "partial.jl", "using .Boxes: IntBox, RealBox\n", Role.package
    )
    partial_statement = Facts.span(partial, only(Facts.forms(partial, "using")))
    partial_import = Facts.ExplicitImport(
        partial_statement, [:IntBox, :RealBox], Tuple{Symbol,Span}[]
    )
    unused = Corset.Rules.UnusedImport.unused_finding(partial, partial_import, sole)
    revived = engine.revived(
        Diagnostic(something(unused), Level.deny, "test"),
        partial_import,
        partial,
        uncertain,
        sole,
    )
    @test only(unwrap(revived.finding.fix).edits).replacement == "using .Boxes: IntBox"
    safe = Config.settings(
        nothing,
        Flags(; kind=Kind.library, tier=Tier.safe, levels=["unused-import" => Level.deny]),
        REGISTRY,
    )
    @test isnothing(
        engine.import_follow_up(imported, file, files, [drop], [1], no_edits, sole, safe)
    )
    rival = Diagnostic(
        sample_finding(
            use.first_byte:use.last_byte;
            fix=Fix("different widening", [Edit(use, "Integer")], Tier.safe),
        ),
        Level.deny,
        "test",
    )
    follow = (
        contributors=[1, 2],
        statement=using_span,
        rule=Symbol("unused-import"),
        fix=Fix("remove import", [Edit(using_span, "")], Tier.likely),
        reason="name becomes unused",
        deleted=Corset.Rules.UnusedImport.PackageLoad[],
    )
    @test engine.followed(drop, [follow], [drop, rival]) === drop
    waived_code = "using .Boxes:\n    IntBox # corset: allow unused-import -- keep alias\nf(x::IntBox) = x\n"
    waived = Corset.Syntax.parse_file("f.jl", waived_code, Role.package)
    waived_statement = Facts.span(waived, only(Facts.forms(waived, "using")))
    waived_use = something(findlast("IntBox", waived_code))
    waived_span = Span(waived.path, first(waived_use), last(waived_use), Precision.exact)
    waived_import = Facts.ExplicitImport(
        waived_statement, [:IntBox], [(:IntBox, waived_span)]
    )
    external = imports_only([waived_import])
    facts = Facts.FactSet(
        [waived],
        String[],
        Facts.Ban[],
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
        external,
    )
    contributor = Diagnostic(
        sample_finding(
            waived_use; fix=Fix("widen", [Edit(waived_span, "Number")], Tier.safe)
        ),
        Level.deny,
        "test",
    )
    @test only(engine.import_follow_ups(facts, [contributor], settings)) === contributor
    # Fix of other rule inside import statement stays as it is.
    inside = Diagnostic(
        sample_finding(
            1:5;
            fix=Fix(
                "rewrite",
                [Edit(Span(waived.path, 1, 5, Precision.exact), "using")],
                Tier.safe,
            ),
        ),
        Level.deny,
        "test",
    )
    @test only(engine.import_follow_ups(facts, [inside], settings)) === inside
    # Fix drops use in file of import: other file alone uses name, so import moves there.
    near = Corset.Syntax.parse_file(
        "near.jl", "using .Boxes: IntBox\nf(x::IntBox) = x\n", Role.package
    )
    far = Corset.Syntax.parse_file("far.jl", "g(x::IntBox) = x\n", Role.package)
    function box_use(file::Facts.SyntaxFile)::Span
        bytes = something(findlast("IntBox", file.text))
        return Span(file.path, first(bytes), last(bytes), Precision.exact)
    end
    shared = Facts.ExplicitImport(
        Facts.span(near, only(Facts.forms(near, "using"))),
        [:IntBox],
        [(:IntBox, box_use(near)), (:IntBox, box_use(far))],
    )
    leaving = Diagnostic(
        sample_finding(1:1; fix=Fix("widen", [Edit(box_use(near), "Number")], Tier.safe)),
        Level.deny,
        "test",
    )
    moving = Config.settings(
        nothing,
        Flags(;
            kind=Kind.library, tier=Tier.likely, levels=["misplaced-import" => Level.deny]
        ),
        REGISTRY,
    )
    moved = engine.import_follow_up(
        shared,
        near,
        Dict(file.path => file for file in (near, far)),
        [leaving],
        [1],
        no_edits,
        sole,
        moving,
    )
    @test moved.rule == Symbol("misplaced-import") && isempty(moved.deleted)
    @test moved.reason == "fix leaves `IntBox` used only in `far.jl`"
    # Fix in same module starts to use macro whose import moves to other file: move waits for next round.
    parent = Corset.Syntax.parse_file(
        "parent.jl", "using Marks: @mark\nstruct Plain end\n", Role.package
    )
    child = Corset.Syntax.parse_file("child.jl", "@mark struct Marked end\n", Role.package)
    macro_use = Span(child.path, 1, 5, Precision.exact)
    macro_import = Facts.ExplicitImport(
        Facts.span(parent, only(Facts.forms(parent, "using"))),
        [Symbol("@mark")],
        [(Symbol("@mark"), macro_use)],
    )
    macro_facts = Facts.FactSet(
        [parent, child],
        String[],
        Facts.Ban[],
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
        imports_only([macro_import]),
    )
    misplaced = Diagnostic(
        only(Corset.Rules.MisplacedImport.findings(macro_facts)), Level.warn, "test"
    )
    function marking(replacement::String)::Diagnostic
        start = first(something(findfirst("struct", parent.text)))
        before = Span(parent.path, start, start - 1, Precision.exact)
        return Diagnostic(
            sample_finding(
                start:start; fix=Fix("mark", [Edit(before, replacement)], Tier.safe)
            ),
            Level.warn,
            "test",
        )
    end
    waits, _ = engine.import_follow_ups(
        macro_facts, [misplaced, marking("@mark ")], settings
    )
    @test is_error(waits.finding.fix)
    moves, _ = engine.import_follow_ups(
        macro_facts, [misplaced, marking("mutable ")], settings
    )
    @test moves === misplaced && !isempty(unwrap(moves.finding.fix).edits)
    commented = Corset.Syntax.parse_file(
        "f.jl", "using .Boxes: IntBox # café\n", Role.package
    )
    commented_span = Facts.span(commented, only(Facts.forms(commented, "using")))
    target_code = "g(x::IntBox) = x\n"
    target = Corset.Syntax.parse_file("g.jl", target_code, Role.package)
    target_use = something(findfirst("IntBox", target_code))
    opening = Span(target.path, first(target_use), last(target_use), Precision.exact)
    move = Corset.Rules.MisplacedImport.move_fix(commented, commented_span, target, opening)
    @test move.tier == Tier.likely && occursin(
        "# café\n",
        only(edit.replacement for edit in move.edits if edit.span.file == target.path),
    )
    # Bare name that fix writes in other module binds there: import of `Inner` still goes.
    nested_code = "module Inner\nusing ..Boxes: IntBox\nf(x::IntBox) = x\nend\nmodule Other\ng(x::Any) = x\nend\n"
    nested = Corset.Syntax.parse_file("f.jl", nested_code, Role.package)
    nested_statement = Facts.span(nested, only(Facts.forms(nested, "using")))
    nested_bytes, any_bytes = something(findlast("IntBox", nested_code)),
    something(findlast("Any", nested_code))
    nested_use, any_span = (
        Span(nested.path, first(bytes), last(bytes), Precision.exact) for
        bytes in (nested_bytes, any_bytes)
    )
    nested_import = Facts.ExplicitImport(
        nested_statement, [:IntBox], [(:IntBox, nested_use)]
    )
    widen = Diagnostic(
        sample_finding(
            nested_bytes; fix=Fix("widen", [Edit(nested_use, "Number")], Tier.safe)
        ),
        Level.deny,
        "test",
    )
    elsewhere = Diagnostic(
        sample_finding(
            any_bytes; fix=Fix("use alias", [Edit(any_span, "IntBox")], Tier.safe)
        ),
        Level.deny,
        "test",
    )
    nested_facts = Facts.FactSet(
        [nested],
        String[],
        Facts.Ban[],
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
        imports_only([nested_import]),
    )
    @test occursin(
        "leaves `IntBox` unused",
        unwrap(
            first(engine.import_follow_ups(nested_facts, [widen, elsewhere], settings)).finding.fix,
        ).text,
    )
    # Files that include each other run in no known module and have no load order.
    cycle = [
        Corset.Syntax.parse_file(path, code, Role.package) for (path, code) in
        (("/p/one.jl", "include(\"two.jl\")\n"), ("/p/two.jl", "include(\"one.jl\")\n"))
    ]
    looped, call = Facts.wide_aliases(cycle), only(Facts.forms(cycle[1], "call"))
    @test isnothing(Facts.module_scope(looped.includes, Module[], cycle[1], 1))
    @test isempty(Facts.load_key(looped, Main, cycle[1], call, false))
    @test isnothing(Facts.package_key(looped, cycle[1], call))
    # Included file runs in module around its include call.
    parts = [
        Corset.Syntax.parse_file(path, code, Role.package) for (path, code) in (
            ("/p/main.jl", "module Main2\ninclude(\"part.jl\")\nend\n"),
            ("/p/part.jl", "f() = 1\n"),
        )
    ]
    includes = Facts.include_sites(parts)
    included = only(Facts.forms(parts[2], "function"))
    @test Facts.package_key(Facts.wide_aliases(parts), parts[2], included) ==
        (root="/p/main.jl", key=[1 + length("module Main2\n"), 1])
    standard = Base.include_string(@__MODULE__, "module Main2\nend\n", "/p/main.jl")
    @test Facts.module_scope(includes, [standard], parts[2], 1) ==
        (path="/p/main.jl", first_byte=1)
    @test isnothing(
        Facts.module_scope(includes, [standard], parts[1], length(parts[1].text))
    )
    custom = Base.include_string(
        @__MODULE__,
        "baremodule CustomScopeInclude\ninclude(path) = path\nend\n",
        "/p/custom.jl",
    )
    custom_file = Corset.Syntax.parse_file(
        "/p/custom.jl",
        "baremodule CustomScopeInclude\ninclude(path) = path\ninclude(\"part.jl\")\nend\n",
        Role.package,
    )
    @test isnothing(
        Facts.module_scope(
            Facts.include_sites([custom_file, parts[2]]), [custom], parts[2], 1
        ),
    )
    local_include = Corset.Syntax.parse_file(
        "/p/main.jl",
        "module Main2\nlet include = identity\ninclude(\"part.jl\")\nend\nend\n",
        Role.package,
    )
    @test isnothing(
        Facts.module_scope(
            Facts.include_sites([local_include, parts[2]]), [standard], parts[2], 1
        ),
    )
    other_load = Corset.Syntax.parse_file(
        "/p/other.jl", "Base.include(Other, \"part.jl\")\n", Role.package
    )
    @test isnothing(
        Facts.module_scope(
            Facts.include_sites([parts; other_load]), [standard], parts[2], 1
        ),
    )
    # An unindexed include may still run the other file in the import's module.
    qualified_code = "module Inner\nusing ..Boxes: IntBox\nf(x::IntBox) = x\nBase.include(@__MODULE__, \"part.jl\")\nend\n"
    qualified = Corset.Syntax.parse_file("f.jl", qualified_code, Role.package)
    part = Corset.Syntax.parse_file("part.jl", "g(x::Any) = x\n", Role.package)
    part_bytes = something(findfirst("Any", part.text))
    part_span = Span(part.path, first(part_bytes), last(part_bytes), Precision.exact)
    qualified_facts = Facts.FactSet(
        [qualified, part],
        String[],
        Facts.Ban[],
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
        nested_facts.external,
    )
    added = Diagnostic(
        sample_finding(
            part_bytes; fix=Fix("use alias", [Edit(part_span, "IntBox")], Tier.safe)
        ),
        Level.deny,
        "test",
    )
    @test first(engine.import_follow_ups(qualified_facts, [widen, added], settings)) ===
        widen
    # Text inserted before a module header runs outside that module.
    boundary = Corset.Syntax.parse_file(
        "f.jl",
        "module Inner\nusing ..Boxes: IntBox\nf(x::IntBox) = x\nmodule Child\nend\nend\n",
        Role.package,
    )
    child = last(Facts.forms(boundary, "module"))
    child_span = Facts.span(boundary, child)
    @test Facts.enclosing_module(boundary, child_span.first_byte) === child
    insertion = Span(
        boundary.path, child_span.first_byte, child_span.first_byte - 1, Precision.exact
    )
    boundary_facts = Facts.FactSet(
        [boundary],
        String[],
        Facts.Ban[],
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
        nested_facts.external,
    )
    for edited in (insertion, child_span)
        added = Diagnostic(
            sample_finding(
                edited.first_byte:edited.first_byte;
                fix=Fix("use alias", [Edit(edited, "const saved = IntBox\n")], Tier.safe),
            ),
            Level.deny,
            "test",
        )
        @test first(engine.import_follow_ups(boundary_facts, [widen, added], settings)) ===
            widen
    end
    # Insertion runs in module around byte before it: inside `Other`, name binds there; just after `end`, place is unknown.
    other_at = first(something(findfirst("g(x::Any)", nested_code)))
    inner_end = Facts.span(nested, first(Facts.forms(nested, "module"))).last_byte
    for (at, removed) in ((other_at, true), (inner_end + 1, false))
        inserted = Diagnostic(
            sample_finding(
                at:at;
                fix=Fix(
                    "define",
                    [
                        Edit(
                            Span(nested.path, at, at - 1, Precision.exact),
                            "const saved = IntBox\n",
                        ),
                    ],
                    Tier.safe,
                ),
            ),
            Level.deny,
            "test",
        )
        result = first(engine.import_follow_ups(nested_facts, [widen, inserted], settings))
        @test (result !== widen) == removed
    end
    # Evaluation in another module can make an edit use its imports.
    evaluated_code = replace(
        nested_code, "g(x::Any)" => "using ..Inner: Inner\n@eval Inner g(x::Any)"
    )
    evaluated = Corset.Syntax.parse_file("f.jl", evaluated_code, Role.package)
    evaluated_bytes = something(findlast("Any", evaluated_code))
    evaluated_span = Span(
        evaluated.path, first(evaluated_bytes), last(evaluated_bytes), Precision.exact
    )
    evaluated_facts = Facts.FactSet(
        [evaluated],
        String[],
        Facts.Ban[],
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
        nested_facts.external,
    )
    added = Diagnostic(
        sample_finding(
            evaluated_bytes;
            fix=Fix("use alias", [Edit(evaluated_span, "IntBox")], Tier.safe),
        ),
        Level.deny,
        "test",
    )
    @test first(engine.import_follow_ups(evaluated_facts, [widen, added], settings)) ===
        widen
    # Fixes may delete one of two loaders of `Solo`, never both: package keeps loading.
    loaders = [
        Corset.Syntax.parse_file(name, code, Role.package) for (name, code) in (
            ("one.jl", "using Solo: a\nf(x::a) = x\n"),
            ("two.jl", "using Solo: b\ng(x::b) = x\n"),
        )
    ]
    function loader_case(
        file::Facts.SyntaxFile, name::String
    )::Tuple{Facts.ExplicitImport,Diagnostic}
        statement = Facts.span(file, only(Facts.forms(file, "using")))
        bytes = something(findlast(name, file.text))
        use = Span(file.path, first(bytes), last(bytes), Precision.exact)
        return Facts.ExplicitImport(statement, [Symbol(name)], [(Symbol(name), use)]),
        Diagnostic(
            sample_finding(bytes; fix=Fix("widen", [Edit(use, "Number")], Tier.safe)),
            Level.deny,
            "test",
        )
    end
    cases = [loader_case(loaders[1], "a"), loader_case(loaders[2], "b")]
    loading(imports::AbstractVector{<:Facts.ExplicitImport})::Facts.FactSet = Facts.FactSet(
        loaders,
        String[],
        Facts.Ban[],
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
        imports_only(imports),
    )
    contributors = last.(cases)
    @test engine.import_follow_ups(loading(first.(cases)), contributors, settings) ==
        contributors
    @test only(
        engine.import_follow_ups(loading(first.(cases)), contributors[1:1], settings)
    ) !== contributors[1]
    # Rule deletes other loader itself: follow-up would delete last one, so it waits.
    idle = Facts.ExplicitImport(cases[2][1].statement, [:b], Tuple{Symbol,Span}[])
    removal = Diagnostic(
        something(
            Corset.Rules.UnusedImport.unused_finding(
                loaders[2], idle, Set{Corset.Rules.UnusedImport.PackageLoad}()
            ),
        ),
        Level.deny,
        "test",
    )
    @test first(
        engine.import_follow_ups(
            loading([cases[1][1], idle]), [contributors[1], removal], settings
        ),
    ) === contributors[1]
    # Rule itself keeps both unused loaders for person to decide.
    unused = [
        Facts.ExplicitImport(imported.statement, imported.names, Tuple{Symbol,Span}[]) for
        imported in first.(cases)
    ]
    @test all(
        finding -> unwrap(finding.fix).tier == Tier.manual,
        Corset.Rules.UnusedImport.findings(loading(unused)),
    )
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
            Report(
                PlainDiagnostic[],
                settings,
                ".",
                texts,
                0,
                0,
                Corset.Baseline.PlainKey[],
                BlindSpot{String}[],
            ),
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
    long = Report(
        PlainDiagnostic[],
        settings,
        ".",
        Dict("long.jl" => "x = 1\n"^1000),
        0,
        0,
        Corset.Baseline.PlainKey[],
        BlindSpot{String}[],
    )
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
        ([true, false], Corset.Baseline.PlainKey[])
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

@testset "file lists hold one concrete type" begin
    @test isconcretetype(Base.promote_op(Corset.Discovery.load, String))
    # Entry closure, sole file and plain directory each build list of their own.
    root = dirname(@__DIR__)
    for path in (root, joinpath(root, "src", "Corset.jl"), joinpath(root, "benchmark"))
        files = Corset.Discovery.discover(path; environment=nothing).files
        @test !isempty(files)
        @test isconcretetype(eltype(files))
        @test isconcretetype(valtype(Corset.External.ImportFiles(files).files))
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
        @test Config.read_table(project_file, ("preferences", "Corset")) ==
            Config.WrittenTable()
        # Field of wrong TOML type is config error: text field, level, ban text.
        for (text, message) in (
            "kind = 1\n" => "`kind` holds Int64, needs String",
            "levels = 1\n" => "`levels` holds Int64, needs Dict{String, String}",
            "levels = { readability = 1 }\n" => "`levels` holds Int64, needs String",
            "banned = [{ name = 1, reason = \"r\" }]\n" => "`name` holds Int64, needs String",
            "precompile_workload = 1\n" => "`precompile_workload` holds Int64, needs Bool",
        )
            write(joinpath(directory, "LocalPreferences.toml"), "[Corset]\n" * text)
            @test_throws message Config.read_table(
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
    @test typeof(report) === Corset.Engine.PlainReport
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
        Label{String}[],
        "w",
        none(PlainFix),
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
        Corset.Baseline.PlainKey[],
        BlindSpot{String}[],
    )
    @test !Corset.Engine.failed(warned)
    strict = Config.settings(nothing, Flags(; deny_warnings=true), REGISTRY)
    @test Corset.Engine.failed(
        Report(
            warned.diagnostics,
            strict,
            @__DIR__,
            Dict{String,String}(),
            0,
            0,
            Corset.Baseline.PlainKey[],
            BlindSpot{String}[],
        ),
    )
end

@testset "coverage line lists three blind spots per cause" begin
    path = joinpath(@__DIR__, "f.jl")
    spot(line::Int, cause::String)::BlindSpot =
        BlindSpot(cause, Span(path, 2line - 1, 2line - 1, Precision.line))
    spots = [spot(5, "macro"); [spot(line, "include") for line in 1:5]]
    report = Report(
        PlainDiagnostic[],
        Config.settings(nothing, Flags(), REGISTRY),
        @__DIR__,
        Dict(path => "a\nb\nc\nd\ne\n"),
        1,
        0,
        Corset.Baseline.PlainKey[],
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
        PlainDiagnostic[],
        report.settings,
        @__DIR__,
        report.sources,
        1,
        0,
        Corset.Baseline.PlainKey[],
        [spot(1, "effects budget"), spot(2, "effects budget"), spot(3, "macro")],
    )
    @test Corset.CLI.budget_warning(budget) ==
        "corset: warning: effects work limit gave 2 blind spots; calls to those methods trust `!` names (`possible`)"
    @test endswith(
        something(
            Corset.CLI.budget_warning(
                Report(
                    PlainDiagnostic[],
                    report.settings,
                    @__DIR__,
                    report.sources,
                    1,
                    0,
                    Corset.Baseline.PlainKey[],
                    [spot(1, "effects budget")],
                ),
            ),
        ),
        "gave 1 blind spot; calls to those methods trust `!` names (`possible`)",
    )
end

@testset "opt-outs" begin
    unicode = Corset.Syntax.parse_file(
        "unicode.jl", "x = 1 # corset: allow one-letter -- café", Role.package
    )
    comment = Facts.opt_out_text(unicode.text, only(unicode.comments))
    @test comment isa SubString && endswith(comment, "café")
    directive = only(unicode.opt_outs)::Facts.OptOut
    bytes = directive.comment
    narrow_bytes = [Int32(first(bytes)):Int32(last(bytes))]
    from_view = only(
        Facts.opt_out_reads(
            SubString(unicode.text, 1), narrow_bytes, unicode.forms, unicode.leaves
        ),
    )::Facts.OptOut
    @test from_view.rules == directive.rules &&
        from_view.comment == directive.comment &&
        from_view.scope == directive.scope
    nodes = Facts.indexed_nodes(unicode.forms, unicode.leaves)
    @test !(nodes isa AbstractVector) && collect(nodes) == Facts.all_nodes(unicode)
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
    ]
    # Fix of old `# lint:` comment keeps its scope: line, file, or block.
    legacy = [
        unwrap(diagnostic.finding.fix).text for
        diagnostic in report.diagnostics if diagnostic.finding.kind == :legacy
    ]
    @test legacy == [Facts.LEGACY_OPT_OUT_FIX[form] for form in ("line", "file", "begin")]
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
        bare, PlainFinding[], Set([Symbol("one-letter")]), Set([Symbol("one-letter")])
    )
    @test isempty(kept) && [problem.kind for problem in problems] == [:unused]
    misplaced = Corset.Syntax.parse_file(
        "late.jl",
        "x = 1\n# corset: allow-file one-letter, unknown -- reason\n",
        Role.package,
    )
    bare_late = Facts.FactSet(
        [misplaced],
        String[],
        Facts.Ban[],
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
    )
    known = Set([Symbol("one-letter")])
    @test only(last(Corset.OptOuts.apply(bare_late, PlainFinding[], known, known))).kind ===
        :unknown_rule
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
                unbuilt, PlainFinding[], Set([Symbol("hidden-input")]), Set{Symbol}()
            ),
        ),
    )
    # Fix that edits code opt-out of its rule covers turns manual; fix of own code stays.
    guard = Corset.Syntax.parse_file(
        "guard.jl",
        "f(x::Int) = x # corset: allow sample -- kept\ng(y::Int) = f(y)\n",
        Role.package,
    )
    at(bytes::AbstractUnitRange{<:Integer}) =
        Span("guard.jl", first(bytes), last(bytes), Precision.exact)
    function widened(
        bytes::AbstractUnitRange{<:Integer}, edits::AbstractVector{<:Edit}
    )::Finding
        fix = Fix("widen", convert(Vector{Edit{String}}, edits), Tier.likely)
        return Finding(
            :sample,
            :kind,
            Confidence.definite,
            "headline",
            Label(at(bytes), "primary"),
            Label{String}[],
            "reason",
            fix,
        )
    end
    callee, caller = 6:8, Int32(51):Int32(53)
    findings = [
        widened(callee, [Edit(at(callee), "Integer")]),
        widened(caller, [Edit(at(caller), "Integer"), Edit(at(callee), "Integer")]),
        widened(caller, [Edit(at(caller), "Integer")]),
    ]
    guarded, guard_problems = Corset.OptOuts.apply(
        Facts.FactSet(
            [guard],
            String[],
            Facts.Ban[],
            nothing,
            nothing,
            nothing,
            nothing,
            nothing,
            nothing,
        ),
        findings,
        Set([:sample]),
        Set([:sample]),
    )
    @test [unwrap(finding.fix).tier for finding in guarded] == [Tier.manual, Tier.likely]
    @test isempty(guard_problems)
    # Replacement can cross into opted-out code from an earlier line.
    scope = Corset.OptOuts.opt_out_index(
        Dict("guard.jl" => [Facts.OptOut([:sample], 1:1, callee)])
    )
    crossing_edits = [Edit(at((first(callee) - 1):first(callee)), "Integer")]
    crossing = widened(caller, view(crossing_edits, :))
    @test unwrap(Corset.OptOuts.guarded(crossing, scope).fix).tier == Tier.manual
    # First comment wins even if its scope starts later. Empty and repeated scopes add no intervals.
    nested = Corset.OptOuts.opt_out_index(
        Dict(
            "n.jl" => [
                Facts.OptOut([:sample], 1:1, 10:20),
                Facts.OptOut([:sample], 2:2, 5:40),
                Facts.OptOut([:sample], 3:3, 4:3),
                Facts.OptOut([:sample], 4:4, 10:20),
            ],
        ),
    )
    @test only(keys(nested)) == (file="n.jl", rule=:sample)
    @test length(only(values(nested))) == 2
    @test Corset.OptOuts.first_covering(nested, SubString("n.jl", 1), :sample, 12:12) === 1
    @test Corset.OptOuts.first_covering(nested, "n.jl", :sample, 30:30) === 2
    @test isnothing(Corset.OptOuts.first_covering(nested, "n.jl", :sample, 12:11))
    @test isnothing(Corset.OptOuts.first_covering(nested, "n.jl", :sample, 41:50))
    @test isnothing(Corset.OptOuts.first_covering(nested, "n.jl", :other, 12:12))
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
    probed_names(tested::AbstractSet)::Vector{String} =
        sort!([String(nameof(value)) for value in owned if value in tested])
    @test probed_names(found.values) == [
        "probed_alias",
        "probed_direct",
        "probed_guarded",
        "probed_local",
        "probed_object",
        "probed_parametric",
        "probed_qualified",
        "probed_rewrapped",
        "probed_splat",
        "probed_wrapped",
    ]
    # Guarded call names its callee: rule checks with inference whether call can lack method.
    @test probed_names(Base.IdSet{Any}(call.callee for call in found.calls)) ==
        ["probed_bare", "probed_interrupt", "probed_method_error"]
    bare = only(call for call in found.calls if call.callee === ProbedCases.probed_bare)
    @test bare.caller === only(methods(ProbedCases.bare))
    @test bare.statement in
        Corset.Package.guarded_statements(Base.uncompressed_ast(bare.caller).code)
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
# Functor that holds array: `!` call can write it.
struct Scale
    factors::Vector{Float64}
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
# Other expressions need nothing: copy, parameter-typed field.
built(values::Set{Int}) = Entry(Set(values))
wrapped(items::Vector{Int}) = Wrapped(items)
shaped(items::Vector{Int}) = Shape(items)
# `!` call writes its first argument: directly, by `x[k] = v`, through package `!` callee; second argument stays.
pushed(items::Vector{Int}) = (push!(items, 1); nothing)
assigned(table::Dict{Symbol,Int}) = (table[:a]=1; table)
pushed_through(items::Vector{Int}) = pushed(items)
appended(items::Vector{Int}, more::Vector{Int}) = append!(items, more)
# `map!` writes destination after function; functor before it can be destination too, so both count.
painted(dest::Vector{Float64}) = map!(_ -> 0.5, dest, 1:1)
function scaled(scale::Scale, dest::Vector{Float64}, source::Vector{Float64})
    map!(scale, dest, source)
end
# Property reads: direct, through package callee, through closure capture, by `getfield`.
read_value(entry::Entry) = entry.value
read_untyped(entry) = entry.value
read_through(entry::Entry) = read_untyped(entry)
# Callee read counts: widened caller would pass values that callee rejects.
read_guarded(entry::Entry) = read_value(entry)
read_captured(entry::Entry, keys::Vector{Int}) = map(key -> entry.value, keys)
# Closure field has type of captured argument: `String` reaches no `Figure` method, in nested closure too.
abstract type Figure end
Base.isempty(figure::Figure) = figure.side == 0
empty_figure(figure::Figure, keys::Vector{Int}) = filter(key -> isempty(figure), keys)
empty_name(name::String, keys::Vector{Int}) = filter(key -> isempty(name), keys)
function empty_nested(name::String, rows::Vector{Vector{Int}})
    map(row -> filter(key -> isempty(name), row), rows)
end
read_field(entry::Entry) = getfield(entry, :value)
# Field read by position names that field; computed name names every field.
read_position(entry::Entry) = getfield(entry, 1)
read_computed(entry::Entry, name::Symbol) = getfield(entry, name)
# No field 2, tuple position, abstract type: no field to name.
read_missing(entry::Entry) = getfield(entry, 2)
read_tuple(pair::Tuple{Int,Int}) = getfield(pair, 1)
read_abstract(shape::Shape, name::Symbol) = getfield(shape, name)
# Package `getproperty` gives every property; `getfield` still needs stored field.
abstract type Virtual end
Base.getproperty(::Virtual, ::Symbol) = 0
struct Solid <: Virtual
    size::Int
end
# `Union` has several field lists: position stays position; computed name reads fields of each member.
read_union_position(item::Union{Entry,Solid}) = getfield(item, 1)
read_union_computed(item::Union{Entry,Solid}, name::Symbol) = getfield(item, name)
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
        f -> isnothing(use(f, 1)), [UseCases.built, UseCases.wrapped, UseCases.shaped]
    )
    written(found::Union{Nothing,Facts.ArgumentUse})::Bool =
        !isnothing(found) && found.written
    @test all(
        f -> written(use(f, 1)),
        [UseCases.pushed, UseCases.assigned, UseCases.pushed_through, UseCases.appended],
    )
    @test isempty(stored(use(UseCases.pushed, 1)))
    @test isnothing(use(UseCases.appended, 2))
    @test written(use(UseCases.painted, 1))
    @test written(use(UseCases.scaled, 1))
    @test written(use(UseCases.scaled, 2))
    @test isnothing(use(UseCases.scaled, 3))
    @test !written(use(UseCases.read_value, 1))
    property_names(found::Union{Nothing,Facts.ArgumentUse}) =
        isnothing(found) ? nothing : found.properties
    field_names(found::Union{Nothing,Facts.ArgumentUse}) =
        isnothing(found) ? nothing : found.fields
    @test all(
        f -> property_names(use(f, 1)) == [:value] && isempty(field_names(use(f, 1))),
        [
            UseCases.read_value,
            UseCases.read_through,
            UseCases.read_guarded,
            UseCases.read_captured,
        ],
    )
    @test all(
        f -> field_names(use(f, 1)) == [:value] && isempty(property_names(use(f, 1))),
        [UseCases.read_field, UseCases.read_position, UseCases.read_computed],
    )
    @test all(
        f -> isnothing(use(f, 1)),
        [UseCases.read_missing, UseCases.read_tuple, UseCases.read_abstract],
    )
    @test field_names(use(UseCases.read_union_position, 1)) == [1]
    # `Union` orders members its own way.
    @test Set(field_names(use(UseCases.read_union_computed, 1))) == Set([:value, :size])
    @test property_names(use(UseCases.empty_figure, 1)) == [:side]
    @test isnothing(use(UseCases.empty_name, 1)) && isnothing(use(UseCases.empty_nested, 1))
    @test isempty(property_names(use(UseCases.stored, 1)))
    @test isnothing(use(UseCases.read_captured, 2))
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

@testset "lowered operands accept a typed code vector" begin
    slot = Core.SlotNumber(2)
    source = GlobalRef(Base, :sin)
    code = [Expr(:(=), slot, source)]
    @test Facts.assigned_once(code, slot) === source
    @test Facts.lowered_value(code, slot) === sin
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

module ValueParameter
# Value parameter `NaN` differs from itself under `==`.
struct Tagged{K}
    flag::Bool
end
end

@testset "widened type keeps value parameter" begin
    @test Corset.Facts.widened_type(ValueParameter.Tagged{NaN}) ===
        ValueParameter.Tagged{NaN}
end

module BoundedParameter
# Parameter bound narrower than widened type: `AbstractSet{<:AbstractString}` holds no `Owned` parameter.
struct Owned{S<:AbstractSet{String}}
    files::S
end
struct Linked{T,V<:AbstractVector{T}}
    first::T
    rest::V
end
end

@testset "widened type stays inside declared bounds" begin
    (; Owned, Linked) = BoundedParameter
    @test Corset.Facts.widened_type(Owned) === Owned &&
        Corset.Facts.widened_type(Owned{Set{String}}) == Owned
    @test Corset.Facts.widened_type(Vector{Owned{Set{String}}}; keep_name=true) ==
        Vector{<:Owned}
    # Bound that names other parameter keeps link between them.
    @test Corset.Facts.widened_type(Linked{Int,Vector{Int}}) ==
        (Linked{T,<:AbstractVector{T}} where {T<:Integer})
end

@testset "widened type keeps parameter with type variable at covariant place" begin
    T = TypeVar(:T)
    @test Corset.Facts.widened_type(AbstractVector{Union{Nothing,T}}) ==
        AbstractVector{Union{Nothing,T}}
    @test Corset.Facts.widened_type(Vector{Union{Float64,T}}) ==
        AbstractVector{Union{Float64,T}}
    @test Corset.Facts.widened_type(Vector{Tuple{T,Float64}}) ==
        AbstractVector{Tuple{T,Float64}}
    # Invariant type pins variable, so its parameter still widens.
    @test Corset.Facts.widened_type(Vector{Vector{T}}) ==
        AbstractVector{<:AbstractVector{T}}
    # Own variable of `UnionAll` is not free.
    @test !Corset.Facts.covariant_variable(Tuple{S,Int} where {S})
    locally_bound = UnionAll(T, Tuple{T,T})
    @test !Corset.Facts.covariant_variable(Tuple{locally_bound})
    @test Corset.Facts.covariant_variable(Tuple{locally_bound,T})
    @test !Corset.Facts.covariant_variable(Vararg)
    @test Corset.Facts.widened_type(Vararg) === Vararg
    @test Corset.Facts.abstract_parameter(Tuple{Vararg})
    @test !Corset.Facts.abstract_parameter(Union{Nothing,T}) &&
        Corset.Facts.abstract_parameter(Union{Nothing,Int})
    # Element of `UnionAll` type: opened parameter finds no method, exact one does.
    element = Union{Nothing,Some}
    @test !(Vector{element}<:(AbstractVector{<:Union{Nothing,X}} where {X}))
    @test Vector{element} <:
        UnionAll(T, Corset.Facts.widened_type(AbstractVector{Union{Nothing,T}}))
end

@testset "widened type keeps type names" begin
    wide(type::Type)::Any = Corset.Facts.widened_type(type; keep_name=true)
    @test wide(Vector{Float64}) == Vector{<:Real} &&
        wide(Union{Nothing,Vector{Int}}) == Union{Nothing,Vector{<:Integer}}
    @test wide(Vector{<:Integer}) == Vector{<:Integer} && wide(Float64) === Float64
end

@testset "widened type keeps parameters of written container" begin
    wide(type::Type)::Any = Corset.Facts.widened_type(type; keep_parameters=true)
    @test wide(Vector{Float64}) == AbstractVector{Float64} &&
        wide(Dict{Symbol,Vector{Int}}) == AbstractDict{Symbol,Vector{Int}}
    @test wide(Union{Nothing,Vector{UInt8}}) == Union{Nothing,AbstractVector{UInt8}} &&
        wide(Float64) === Real
end

@testset "number widens to family that keeps its operations" begin
    wide(type::Type)::Any = Corset.Facts.widened_type(type)
    # Integer indexes and counts; `Real` orders and holds autodiff numbers.
    @test wide(Int) === Integer &&
        wide(UInt8) === Integer &&
        wide(Float32) === Real &&
        wide(Rational{Int}) === Real
    @test wide(ComplexF64) === Number &&
        wide(String) === AbstractString &&
        wide(Union{Int32,Float64}) == Real
    @test Corset.Facts.widening_family(Vector) == AbstractVector
end

module GapCases
reader(bytes::Vector{UInt8}) = readline(IOBuffer(bytes))
buffered(bytes) = IOBuffer(bytes)
wrapped(bytes::Vector{UInt8}) = buffered(bytes)
splatted(parts::Tuple{Vector{UInt8}}) = IOBuffer(parts...)
forward(count::Int) = invoke(identity, Tuple{Int}, count)
paired(a::Integer, b::Number) = a
paired(a::Number, b::Integer) = b
pair_float(x::Float64, y::Integer) = paired(x, y)
@enum Fruit apple pear
function parsed(::Type{T}, name::String)::T where {T<:Enum}
    return instances(T)[findfirst(value -> string(value) == name, instances(T))]
end
arity(xs::Vararg{Int,N}) where {N} = N == 0 ? 0 : "nonempty"
tagged(::Val{Tag}, name::String) where {Tag} = (Tag, name)
each(bytes::Vector{UInt8}, labels) = Tuple((label, IOBuffer(bytes)) for label in labels)
convert_each(type::DataType, items) = map(item -> convert(type, item), items)
end

"""Bodies that `signature` call of method `f` reaches, with gaps of each, inferred through `cache`."""
function walked(
    cache::Corset.Facts.GapCache, f::Function, signature::Type
)::Dict{Corset.Facts.BodyKey,Corset.Facts.BodyGaps}
    bodies = Dict{Corset.Facts.BodyKey,Corset.Facts.BodyGaps}()
    pending = [Corset.Facts.BodyKey(only(Base.methods(f)), signature, signature)]
    while !isempty(pending)
        key = pop!(pending)
        haskey(bodies, key) && continue
        bodies[key] = something(Corset.Facts.body_gaps!(cache, key))
        append!(pending, [call.key for call in bodies[key].callees])
    end
    return bodies
end

@testset "call gaps of widened body" begin
    cache = Corset.Facts.GapCache(Base.get_world_counter(), [GapCases])
    gaps(f::Function, signature::Type)::Vector{Facts.CallGap} =
        [gap for body in values(walked(cache, f, signature)) for gap in body.gaps]
    @test isempty(gaps(GapCases.reader, Tuple{typeof(GapCases.reader),Vector{UInt8}}))
    # Body infers on signature wider than its own: `IOBuffer` has no method for every number vector.
    found = gaps(GapCases.reader, Tuple{typeof(GapCases.reader),AbstractVector{<:Number}})
    @test only(found).call == Tuple{Type{IOBuffer},AbstractVector{<:Number}}
    @test only(found).method === only(Base.methods(GapCases.reader))
    @test isempty(
        gaps(GapCases.reader, Tuple{typeof(GapCases.reader),AbstractVector{UInt8}})
    )
    # Gap in package callee body counts, at callee method.
    @test only(
        gaps(GapCases.wrapped, Tuple{typeof(GapCases.wrapped),AbstractVector{<:Number}})
    ).method === only(Base.methods(GapCases.buffered))
    # `reader` passes `IOBuffer` value to `readline`; `buffered` returns it alone.
    @test !only(found).returned
    @test only(
        gaps(GapCases.wrapped, Tuple{typeof(GapCases.wrapped),AbstractVector{<:Number}})
    ).returned
    # Call of untyped package callee: lookup covers it, and `wrapped` returns its value alone.
    wrapped_body = something(
        Corset.Facts.body_gaps!(
            cache,
            Corset.Facts.BodyKey(
                only(Base.methods(GapCases.wrapped)),
                Tuple{typeof(GapCases.wrapped),AbstractVector{<:Number}},
            ),
        ),
    )
    @test only(wrapped_body.callees).full
    @test only(wrapped_body.callees).returned
    @test Corset.Facts.returned_values(
        Any[Expr(:call, :f), Core.ReturnNode(Core.SSAValue(1))]
    ) == [true, false]
    @test Corset.Facts.returned_values(
        Any[
            Expr(:call, :f),
            Expr(:call, :g, Core.SSAValue(1)),
            Core.ReturnNode(Core.SSAValue(1)),
        ],
    ) == [false, false, false]
    # Return of argument uses no statement.
    @test Corset.Facts.returned_values(
        Any[Expr(:call, :f), Core.ReturnNode(Core.SlotNumber(2))]
    ) == [false, false]
    # `invoke` selects method by type it names, which inference does not check against widened argument.
    forward = Corset.Facts.body_gaps!(
        cache,
        Corset.Facts.BodyKey(
            only(Base.methods(GapCases.forward)), Tuple{typeof(GapCases.forward),Number}
        ),
    )
    @test something(forward).invokes
    @test !something(
        Corset.Facts.body_gaps!(
            cache,
            Corset.Facts.BodyKey(
                only(Base.methods(GapCases.reader)),
                Tuple{typeof(GapCases.reader),Vector{UInt8}},
            ),
        ),
    ).invokes
    # Splat call unwraps to its method lookup.
    @test isempty(
        gaps(GapCases.splatted, Tuple{typeof(GapCases.splatted),Tuple{Vector{UInt8}}})
    )
    @test only(
        gaps(
            GapCases.splatted,
            Tuple{typeof(GapCases.splatted),Tuple{AbstractVector{<:Number}}},
        ),
    ).call == Tuple{Type{IOBuffer},AbstractVector{<:Number}}
    # Lookup covers call, yet both methods are equally specific for two integers.
    @test isempty(
        gaps(GapCases.pair_float, Tuple{typeof(GapCases.pair_float),Float64,Integer})
    )
    @test only(gaps(GapCases.pair_float, Tuple{typeof(GapCases.pair_float),Number,Integer})).ambiguous
    @test !only(found).ambiguous
    # Type argument binds static parameter `T` in widened body too, as call binds it.
    parse_method, widened_parse = only(Base.methods(GapCases.parsed)),
    Tuple{typeof(GapCases.parsed),Type{T},AbstractString} where {T<:Enum}
    parsed = Corset.Facts.BodyKey(
        parse_method,
        Tuple{typeof(GapCases.parsed),Type{GapCases.Fruit},AbstractString},
        widened_parse,
    )
    @test something(Corset.Facts.body_gaps!(cache, parsed)).result === GapCases.Fruit
    # Signature that leaves `T` free infers on method signature: result covers every `T`.
    free = Corset.Facts.BodyKey(
        parse_method,
        Tuple{typeof(GapCases.parsed),Type{<:Enum},AbstractString},
        widened_parse,
    )
    @test Enum <: something(Corset.Facts.body_gaps!(cache, free)).result
    # Widened `Vararg{Int, N}` keeps `N`: splat of unknown length meets old signature at `N = 0` only, so `N` stays free.
    arity_method = only(Base.methods(GapCases.arity))
    splat = Corset.Facts.BodyKey(
        arity_method,
        Tuple{typeof(GapCases.arity),Vararg{Float64}},
        Tuple{typeof(GapCases.arity),Vararg{Number,N}} where {N},
    )
    @test something(Corset.Facts.body_gaps!(cache, splat)).result == Union{Int,String}
    # Value parameter (`Tag = missing`) binds by identity: `==` on `missing` gives no Bool.
    tag_method = only(Base.methods(GapCases.tagged))
    tag = Corset.Facts.BodyKey(
        tag_method,
        Tuple{typeof(GapCases.tagged),Val{missing},AbstractString},
        Tuple{typeof(GapCases.tagged),Val{Tag},AbstractString} where {Tag},
    )
    @test something(Corset.Facts.body_gaps!(cache, tag)).result ===
        Tuple{Missing,AbstractString}
end

@testset "call gaps of closure that Base calls" begin
    cache = Corset.Facts.GapCache(Base.get_world_counter(), [GapCases])
    wide = Tuple{typeof(GapCases.each),AbstractVector{<:Number},Any}
    found = [
        gap for body in values(walked(cache, GapCases.each, wide)) for gap in body.gaps
    ]
    # Generator body sees captured argument with type that fix gives it.
    @test Tuple{Type{IOBuffer},AbstractVector{<:Number}} == only(
        gap.call for gap in found if gap.method !== only(Base.methods(GapCases.each))
    )
    # Captured `DataType` gives closure type with two members; each has body.
    split = Tuple{typeof(GapCases.convert_each),DataType,Any}
    method = only(Base.methods(GapCases.convert_each))
    @test count(
        key -> key.method !== method, keys(walked(cache, GapCases.convert_each, split))
    ) == 2
end

@testset "fix keeps calls that found method" begin
    rule = Corset.Rules.OverspecifiedType
    f = typeof(GapCases.paired)
    @test rule.widened_call(Tuple{f,Any,Int}, Tuple{f,Any,Integer})
    # Other union split of same call, and call with other argument count.
    @test !rule.widened_call(Tuple{f,String,Int}, Tuple{f,Int,Integer})
    @test !rule.widened_call(Tuple{f,Any,String}, Tuple{f,Any,Union{Integer,String}})
    @test !rule.widened_call(Tuple{f,Any}, Tuple{f,Any,Integer})
    pair_float = only(Base.methods(GapCases.pair_float))
    g = typeof(GapCases.pair_float)
    wide = Tuple{g,Any,Number}
    @test rule.kept_part(Tuple{g,Any,Int}, pair_float, wide) == Tuple{g,Float64,Number}
    # Method of other function takes no part; call with unknown argument count has no part to compare.
    @test rule.kept_part(Tuple{f,Any,Int}, pair_float, wide) == wide
    @test rule.kept_part(Tuple{g,Vararg{Any}}, pair_float, Tuple{g,Vararg{Any}}) ==
        Tuple{g,Vararg{Any}}
    cache = Corset.Facts.GapCache(Base.get_world_counter(), [GapCases])
    body = something(
        Corset.Facts.body_gaps!(
            cache, Corset.Facts.BodyKey(pair_float, Tuple{g,Number,Integer})
        ),
    )
    gap = only(body.gaps)
    @test isnothing(Corset.Facts.narrowed_gap(cache, gap, Tuple{f,Float64,Integer}))
    # Both methods take two integers, and neither is more specific: call has no method there.
    @test !isnothing(Corset.Facts.narrowed_gap(cache, gap, Tuple{f,Integer,Integer}))
    both = something(Corset.Facts.narrowed_gap(cache, gap, Tuple{f,Number,Integer}))
    @test both.ambiguous
    none = something(Corset.Facts.narrowed_gap(cache, gap, Tuple{f,String,Integer}))
    @test isempty(none.matched)
    @test !none.ambiguous
end

module ReturnChains
source(bytes::Vector{UInt8}) = bytes
relay(bytes) = source(bytes)
chained(bytes) = relay(bytes)
ping(bytes, count) = count <= 0 ? source(bytes) : pong(bytes, count - 1)
pong(bytes, count) = ping(bytes, count)
end

@testset "return chain walk memoizes bodies outside cycles" begin
    rule = Corset.Rules.OverspecifiedType
    cache, wide = Corset.Facts.GapCache(Base.get_world_counter(), [ReturnChains]),
    AbstractVector{<:Number}
    edits = IdDict{Method,Vector{rule.ArgumentEdit}}(
        only(Base.methods(ReturnChains.source)) => [rule.ArgumentEdit(1:1, wide)]
    )
    planned = rule.Planned((edits, Dict{Corset.Facts.BodyKey,Any}()))
    key(f::Function, types::Type...) =
        Corset.Facts.BodyKey(only(Base.methods(f)), Tuple{typeof(f),types...})
    walk(f::Function, types::Type...) =
        rule.widened_extra!(cache, key(f, types...), planned, Set{Corset.Facts.BodyKey}())
    # `chained` returns `relay` value alone, which returns value of widened `source` alone.
    @test walk(ReturnChains.chained, wide) == (type=wide, whole=true)
    @test planned.extras[key(ReturnChains.relay, wide)] == wide
    # Each cycle body meets other one: neither answer goes to memo, and walk from either finds `source` type.
    @test walk(ReturnChains.ping, wide, Int).type == wide
    @test !haskey(planned.extras, key(ReturnChains.pong, wide, Int))
    @test walk(ReturnChains.pong, wide, Int).type == wide
end

module GrowingTypes
nest(x, count) = count == 0 ? x : nest((x,), count - 1)
depth(x, count) = count == 0 ? 0 : depth((x,), count - 1) + 1
spread(x, count) = count == 0 ? 0 : sum(y -> spread((x, y), count - 1), 1:2)
nested(x::Int, count) = (nest(x, count), 1)
deep(x::Int, count) = (depth(x, count), 1)
spreading(x::Int, count) = (spread(x, count), 1)
@generated failing(x::Int, count) = error("generator gives no code")
end

@testset "walk over calls ends when argument type grows with each call" begin
    rule = Corset.Rules.OverspecifiedType
    cache = Corset.Facts.GapCache(Base.get_world_counter(), [GrowingTypes])
    function kept(f::Function)::Union{Nothing,Bool}
        method = only(Base.methods(f))
        edits = [rule.ArgumentEdit(1:1, Integer)]
        planned = rule.Planned((
            IdDict{Method,Vector{rule.ArgumentEdit}}(method => edits),
            Dict{Corset.Facts.BodyKey,Any}(),
        ))
        return rule.calls_kept!(cache, method, edits, planned, Base.IdSet{Method}())
    end
    # Type that `nest` returns has no end, so caller that uses it cannot widen.
    @test kept(GrowingTypes.nested) === false
    # Recursive call, direct or in closure that Base calls: Corset cannot check each body, so fix is manual.
    @test isnothing(kept(GrowingTypes.deep))
    @test isnothing(kept(GrowingTypes.spreading))
    # Generator that throws gives inference no body to compare.
    @test isnothing(kept(GrowingTypes.failing))
end

@testset "widened type opens abstract parameters" begin
    @test Corset.Facts.widened_type(Vector{Real}) == AbstractVector{<:Real} &&
        Corset.Facts.widened_type(Vector{Real}; keep_name=true) == Vector{<:Real}
    # `Any` holds mixed values on purpose; `Tuple` is covariant.
    @test Corset.Facts.widened_type(Vector{Any}) == AbstractVector{Any} &&
        Corset.Facts.widened_type(Tuple{Real}) == Tuple{Real}
    @test Corset.Facts.opened_parameters(AbstractVector{Real}) == AbstractVector{<:Real} &&
        Corset.Facts.opened_parameters(Type{Real}) == Type{Real}
    # Type without abstract parameter stays, also type without parameters.
    @test Corset.Facts.opened_parameters(String) === String &&
        Corset.Facts.opened_parameters(Vector{Int}) === Vector{Int}
end

@testset "grouped widening keeps replacements and one shared import" begin
    rule = Corset.Rules.OverspecifiedType
    text = "caller(xs::Vector{Int}) = callee(xs)\ncallee(xs::Vector{Int}) = xs\n"
    file = Corset.Syntax.parse_file("grouped.jl", text, Role.package)
    caller, callee = (last(Facts.children_of(form)) for form in Facts.forms(file, "::"))
    wider = "AbstractVector{<:Number}"
    sites = @NamedTuple{method::Method, edit::Union{Nothing,rule.PlainArgumentEdit}}[]
    report = rule.Report(
        file, wider, [Base], Facts.WideAlias[], wider, Facts.SyntaxNode[], false, sites
    )
    carried = rule.CarriedFix[(annotation=callee, report=report)]
    fixed = unwrap(rule.overspecified_finding(report, caller, nothing, carried).fix)
    @test [edit.replacement for edit in fixed.edits] == [wider, "using Base: Base\n", wider]
    @test Corset.Fixes.apply_edits(text, fixed.edits) ==
        "using Base: Base\ncaller(xs::$wider) = callee(xs)\ncallee(xs::$wider) = xs\n"
end

@testset "callee fixes that one fix carries follow source order" begin
    rule = Corset.Rules.OverspecifiedType
    text = "caller(xs::Vector{Int}) = callee(xs) + other(xs)\ncallee(xs::Vector{Int}) = 1\nother(xs::Vector{Int}) = 2\n"
    file = Corset.Syntax.parse_file("carried.jl", text, Role.package)
    caller, callee, other = (
        last(Facts.children_of(form)) for form in Facts.forms(file, "::")
    )
    wider = "AbstractVector{<:Number}"
    sites = @NamedTuple{method::Method, edit::Union{Nothing,rule.PlainArgumentEdit}}[]
    report = rule.Report(
        file, wider, Module[], Facts.WideAlias[], wider, Facts.SyntaxNode[], false, sites
    )
    needed = IdDict{Facts.SyntaxNode,Vector{Facts.SyntaxNode}}(caller => [other, callee])
    carried = rule.carried_fixes(caller, needed, IdDict(callee => report, other => report))
    @test length(carried) == 2
    @test first(carried).annotation === callee
    @test last(carried).annotation === other
    @test isempty(rule.carried_fixes(callee, needed, IdDict(callee => report)))
end

@testset "type text names types through bindings module sees" begin
    text(type::Type, mod::Module)::String = Corset.Facts.type_text(type, mod)
    rule = Corset.Rules.OverspecifiedType
    # Alias of imported module (`JuliaSyntax as JS`), Moshi type through `Type` binding, EnumX type, constant module alias.
    tree = Corset.Facts.JS.TreeNode{<:Corset.Facts.JS.AbstractSyntaxData}
    # Facts binds module under own name and as `JS`: own name wins.
    @test text(Vector{tree}, Corset.Facts) ==
        "Vector{JuliaSyntax.TreeNode{<:JuliaSyntax.AbstractSyntaxData}}"
    # Rule module names syntax types through `JS` that Facts exports: rule files import Facts only.
    @test text(tree, rule) == "JS.TreeNode{<:JS.AbstractSyntaxData}"
    @test text(Vector{Corset.Facts.Place.Type}, rule) == "Vector{Place.Type}"
    @test text(Confidence.T, rule) == "Confidence.T"
    @test text(Core.Compiler.AbstractInterpreter, Corset.Interpreters) ==
        "CC.AbstractInterpreter"
    # Module that sees no binding on path to type keeps text Julia prints.
    @test text(Corset.Facts.Place.Type, Corset.Interpreters) ==
        sprint(show, Corset.Facts.Place.Type; context=:module => Corset.Interpreters)
end

"""Package aliases for `wide_alias!`: module `AliasCases` that file `aliases.jl` holds."""
const ALIAS_TEXT = """
module AliasCases
const Tally = Dict{Symbol, Int}
const Tallies = Vector{Tally}
const Taken = Vector{Int}
const AbstractTaken = 1
total(counts::Tally, groups::Vector{Tally}) = 0
module Boxes
struct Box{T}
    item::T
end
const IntBox = Box{Int}
const RealBox = Box{<:Real}
end
using .Boxes: Boxes, IntBox
unbox(box::IntBox) = 0
end
"""

Base.include_string(@__MODULE__, ALIAS_TEXT, "aliases.jl")

"""Package whose sibling alias `NumberBox` comes from `@eval` after code that could name it."""
const LATE_TEXT = """
module LateBoxes
module Boxes
struct Box{T}
    item::T
end
const IntBox = Box{Int}
end
module Unboxing
using ..Boxes: Boxes, IntBox
unbox(box::IntBox) = 0
end
@eval Boxes const NumberBox = Box{<:Number}
end
"""

Base.include_string(@__MODULE__, LATE_TEXT, "late.jl")

"""Module that binds own `include`: bare call there need not run file in module."""
baremodule OwnInclude
include(path) = path
end

@testset "type naming names package aliases" begin
    alias_file(path::String, text::String)::Facts.SyntaxFile =
        Corset.Syntax.parse_file(path, text, Role.package)
    wide_in(
        files::AbstractVector{<:Facts.SyntaxFile}
    )::Union{Nothing,Corset.Facts.WideAlias} =
        Corset.Facts.wide_alias!(Corset.Facts.wide_aliases(files), AliasCases, :Tally)
    file, none = alias_file("aliases.jl", ALIAS_TEXT), Dict{Symbol,TypeVar}()
    memo = Corset.Facts.wide_aliases([file])
    wide(name::Symbol)::Union{Nothing,Corset.Facts.WideAlias} =
        Corset.Facts.wide_alias!(memo, AliasCases, name)
    tally = something(wide(:Tally))
    @test tally.wider === :AbstractTally
    @test tally.type == AbstractDict{Symbol,<:Integer}
    # Definition goes on new lines after alias: blank line, docstring, `const`, blank line before next code.
    @test only(tally.edits).replacement ==
        "\n\n\"\"\"Wide form of `Tally` for argument annotations.\"\"\"\nconst AbstractTally = AbstractDict{Symbol, <:Integer}\n"
    # `Tallies` definition names `Tally`, so its wide alias names `AbstractTally` and carries its definition too.
    tallies = something(wide(:Tallies))
    @test occursin(
        "const AbstractTallies = AbstractVector{<:AbstractTally}",
        first(tallies.edits).replacement,
    )
    @test length(tallies.edits) == 2
    # Name `AbstractTaken` is taken.
    @test isnothing(wide(:Taken))
    # Block comment after alias would swallow definition; Unicode line comment does not.
    @test isnothing(
        wide_in([
            alias_file(
                "aliases.jl",
                "module AliasCases\nconst Tally = Dict{Symbol, Int} #= note\n=#\nend\n",
            ),
        ]),
    )
    @test !isnothing(
        wide_in([
            alias_file(
                "aliases.jl",
                "module AliasCases\nconst Tally = Dict{Symbol, Int} # café\nend\n",
            ),
        ]),
    )
    # Alias in other file runs in module of bare `include`; `includet`, `Base.include`, mapping argument and other module do not.
    inner = alias_file("inner.jl", "const Tally = Dict{Symbol, Int}\n")
    outers = (
        "include(\"inner.jl\")" => true,
        "include(identity, \"inner.jl\")" => false,
        "includet(\"inner.jl\")" => false,
        "Base.include(\"inner.jl\")" => false,
        "module Neighbor\ninclude(\"inner.jl\")\nend" => false,
    )
    for (outer, found) in outers
        @test !isnothing(
            wide_in([alias_file("aliases.jl", "module AliasCases\n$outer\nend\n"), inner])
        ) == found
    end
    # `baremodule` can bind own `include`; Julia binds one into each other module.
    @test Corset.Facts.includes_into(AliasCases) && !Corset.Facts.includes_into(OwnInclude)
    # The generated binding can select a package overload of its callable type.
    @eval (loader::Base.IncludeInto)(path::String) = (loader.m, path)
    redirected = Base._which(Tuple{Base.IncludeInto,String}).method
    try
        @test !Base.invokelatest(Corset.Facts.includes_into, AliasCases)
    finally
        Base.delete_method(redirected)
    end
    # File without include runs outside package; `module` form of other name makes other module.
    @test isnothing(wide_in([inner]))
    @test isnothing(
        wide_in([
            alias_file(
                "aliases.jl", "module Neighbor\nconst Tally = Dict{Symbol, Int}\nend\n"
            ),
        ]),
    )
    # Definition that `if` can skip gives no wide alias, nor does include that `if` can skip.
    @test isnothing(
        wide_in([
            alias_file(
                "aliases.jl",
                "module AliasCases\nif false\nconst Tally = Dict{Symbol, Int}\nend\nend\n",
            ),
        ]),
    )
    @test isnothing(
        wide_in([
            alias_file(
                "aliases.jl",
                "module AliasCases\nif flag\ninclude(\"inner.jl\")\nend\nend\n",
            ),
            inner,
        ]),
    )
    # Code that loads before alias definition keeps alias name alone.
    ordered = alias_file(
        "aliases.jl",
        "module AliasCases\nf(x::Tally) = 0\nconst Tally = Dict{Symbol, Int}\ng(x::Tally) = 0\nend\n",
    )
    ordered_memo = Corset.Facts.wide_aliases([ordered])
    uses = [Corset.Facts.children_of(form)[2] for form in Corset.Facts.forms(ordered, "::")]
    @test [
        length(Corset.Facts.alias_names!(ordered_memo, AliasCases, ordered, use)) for
        use in uses
    ] == [1, 2]
    groups = Corset.Facts.children_of(Corset.Facts.forms(file, "::")[2])[2]
    names = Corset.Facts.alias_names!(memo, AliasCases, file, groups)
    function named(type::Type, planned::Bool)::String
        available = planned ? names : filter(alias -> isnothing(alias.wide), names)
        return Corset.Facts.aliased_naming(
            Corset.Facts.type_naming(type, AliasCases, Corset.Facts.NO_IMPORTS),
            type,
            AliasCases,
            available,
            none,
        ).text
    end
    # Widened element takes wide alias; kept element keeps alias name.
    @test named(AbstractVector{<:AbstractDict{Symbol,<:Integer}}, true) ==
        "AbstractVector{<:AbstractTally}"
    @test named(AbstractVector{Dict{Symbol,Int}}, true) == "AbstractVector{Tally}"
    @test named(AbstractVector{<:AbstractDict{Symbol,<:Integer}}, false) ==
        "AbstractVector{<:AbstractDict{Symbol, <:Integer}}"
    # Method type variable of same name shadows wide alias.
    shadowed = Dict(:AbstractTally => TypeVar(:AbstractTally))
    wider = AbstractVector{<:AbstractDict{Symbol,<:Integer}}
    original = Corset.Facts.type_naming(wider, AliasCases, Corset.Facts.NO_IMPORTS)
    @test Corset.Facts.aliased_naming(original, wider, AliasCases, names, shadowed).text ==
        original.text
    # Alias of other module takes alias that module defines for wider type of same family.
    boxed = Corset.Facts.alias_names!(
        memo,
        AliasCases,
        file,
        Corset.Facts.children_of(Corset.Facts.forms(file, "::")[end])[2],
    )
    @test [alias.text for alias in boxed] == ["IntBox", "Boxes.RealBox"]
    real = AliasCases.Boxes.Box{<:Real}
    @test Corset.Facts.aliased_naming(
        Corset.Facts.type_naming(real, AliasCases, Corset.Facts.NO_IMPORTS),
        real,
        AliasCases,
        boxed,
        none,
    ).text == "Boxes.RealBox"
    # Sibling alias of package needs definition that loads before code; `@eval` gives none.
    late = alias_file("late.jl", LATE_TEXT)
    unboxed = Corset.Facts.children_of(
        only(
            filter(
                form -> occursin("IntBox", Corset.Facts.source(late, form)),
                Corset.Facts.forms(late, "::"),
            ),
        ),
    )[2]
    @test [
        alias.text for alias in Corset.Facts.alias_names!(
            Corset.Facts.wide_aliases([late]), LateBoxes.Unboxing, late, unboxed
        )
    ] == ["IntBox"]
end

module ShadowedAny
const Any = Int
end

module SyntaxOnly
using Corset.Facts: SyntaxNode
end

module TakenRoot
# Name of root module holds other value: fix cannot import it.
const JuliaSyntax = 1
end

@testset "type naming imports root module" begin
    syntax, none = Corset.Facts.JS, Dict{Symbol,TypeVar}()
    tree = syntax.TreeNode{<:syntax.AbstractSyntaxData}
    loadable = Set([Base.PkgId(syntax)])
    # Module that binds `SyntaxNode` alone names `JuliaSyntax` after fix imports it.
    @test Corset.Facts.type_naming(tree, SyntaxOnly, loadable) ==
        (text="JuliaSyntax.TreeNode{<:JuliaSyntax.AbstractSyntaxData}", imports=[syntax])
    @test Corset.Facts.enclosed_naming(tree, SyntaxOnly, loadable).imports == [syntax]
    @test isempty(Corset.Facts.type_naming(tree, TakenRoot, loadable).imports)
    # Package that does not load `JuliaSyntax` gets no import.
    @test isempty(Corset.Facts.type_naming(tree, SyntaxOnly, Set{Base.PkgId}()).imports)
    # Package binds direct dependencies; its extension also binds triggers and package itself.
    dependency, trigger = Base.PkgId(Base.UUID(2), "Dependency"),
    Base.PkgId(Base.UUID(3), "Trigger")
    project = Facts.ProjectFacts(
        "Host",
        Base.UUID(1),
        "",
        "",
        [dependency],
        [Facts.Extension("HostExtension", "", [trigger])],
        Facts.TestDeps.none,
        Base.PkgId[],
        Facts.TestLoads.Unresolved(),
    )
    @test Corset.Facts.loadable_packages(project, Module(:Host)) == Set([dependency])
    @test Corset.Facts.loadable_packages(project, Module(:HostExtension)) ==
        Set([dependency, trigger, Base.PkgId(Base.UUID(1), "Host")])
    @test isempty(Corset.Facts.loadable_packages(nothing, Module(:Host)))
    resolved = Corset.Facts.imported_names(
        Meta.parse("JuliaSyntax.TreeNode{<:JuliaSyntax.AbstractSyntaxData}"),
        Dict(:JuliaSyntax => syntax),
    )
    @test something(Corset.Facts.annotation_value(Corset.Discovery, resolved, none)) == tree
    # Names of `NamedTuple` parse as tuple of symbols; unknown element leaves value unknown.
    @test Corset.Facts.annotation_value(Main, :((:a, :b)), none) == Some{Any}((:a, :b))
    # Base `@NamedTuple` reads; field without type is `Any`; repeated name and `begin` form stay unknown.
    @test Corset.Facts.annotation_value(Main, :(@NamedTuple{a::Int, b}), none) ==
        Some{Any}(NamedTuple{(:a, :b),Tuple{Int,Any}})
    @test isnothing(
        Corset.Facts.annotation_value(Main, :(@NamedTuple{a::Int, a::Int}), none)
    )
    @test Corset.Facts.annotation_value(
        Main, Meta.parse("@NamedTuple begin a::Int end"), none
    ) == Some{Any}(NamedTuple{(:a,),Tuple{Int}})
    @test Corset.Facts.annotation_value(Main, :(Base.@NamedTuple{a::Int}), none) ==
        Some{Any}(NamedTuple{(:a,),Tuple{Int}})
    # Field without type reads `Any` of module, as macro does.
    @test Corset.Facts.annotation_value(ShadowedAny, :(@NamedTuple{a}), none) ==
        Some{Any}(NamedTuple{(:a,),Tuple{Int}})
    @test isnothing(Corset.Facts.annotation_value(Main, :((:a, no_such_name)), none))
    # Julia rejects second parameter of `Vector`.
    @test isnothing(Corset.Facts.annotation_value(Main, :(Vector{Int,2}), none))
end

@testset "module top insertion goes above Corset comments" begin
    function inserted(text::String)::Union{Nothing,String}
        file = Corset.Syntax.parse_file("insertion.jl", text, Role.package)
        edit = Corset.Facts.module_top_insertion(file, 1, "using A: A")
        return isnothing(edit) ? nothing : Corset.Fixes.apply_edits(file.text, [edit])
    end
    file_wide = "# corset: allow-file one-letter -- short names\n"
    @test inserted(file_wide * "# corset: allow vague-field -- test\nstruct S end\n") ==
        file_wide * "using A: A\n# corset: allow vague-field -- test\nstruct S end\n"
    # `allow-file` after other Corset comment leaves no line for import.
    @test isnothing(
        inserted("# corset: allow vague-field -- test\n" * file_wide * "struct S end\n")
    )
    # Block comment that ends on opt-out line holds line start.
    @test isnothing(
        inserted("#= Note\n=# # corset: allow vague-field -- test\nstruct S end\n")
    )
    @test inserted("# Header.\nf() = 1\n") == "# Header.\nusing A: A\nf() = 1\n"
end

@testset "keyword sorter and field reads of widened arguments" begin
    rule, world = Corset.Rules.OverspecifiedType, Base.get_world_counter()
    @test isnothing(rule.keyword_sorter(only(Base.methods(GapCases.forward)), world))
    reads(fields::AbstractVector{<:Facts.FieldName}) =
        (properties=Symbol[], fields=Facts.FieldName[fields...], written=false)
    @test rule.reads_kept(Union{}, UseCases.Solid, reads([:size]), world)
    @test !rule.reads_kept(UseCases.Solid, UseCases.Virtual, reads([:size]), world)
    # Inference alone reads these bodies elsewhere.
    @test Facts.property_read((size=1,), Val(:size)) ==
        Facts.field_read((size=1,), Val(1)) ==
        1
end

@testset "property kept" begin
    kept(declared::Type, wide::Type, name::Symbol)::Bool = Corset.Facts.property_kept(
        Corset.Facts.property_read, declared, wide, name, Base.get_world_counter()
    )
    field_kept(declared::Type, wide::Type, name::Facts.FieldName)::Bool =
        Corset.Facts.property_kept(
            Corset.Facts.field_read, declared, wide, name, Base.get_world_counter()
        )
    @test kept(UseCases.Solid, UseCases.Virtual, :size) &&
        !field_kept(UseCases.Solid, UseCases.Virtual, :size) &&
        field_kept(Union{}, UseCases.Solid, :size)
    # Position needs field there; abstract member can lack it.
    @test field_kept(Union{}, Union{UseCases.Entry,UseCases.Solid}, 1) &&
        !field_kept(UseCases.Solid, UseCases.Virtual, 1)
    @test kept(Union{}, UseCases.Entry, :value) && !kept(Union{}, UseCases.Entry, :other)
    @test kept(Union{}, DataType, :name) && !kept(DataType, Type, :name)
    # Member inside declared type passes: code reads its values already.
    @test kept(Union{Nothing,DataType}, Union{Nothing,DataType}, :name) &&
        !kept(DataType, Union{Nothing,DataType}, :name)
end

@testset "widened type prints as one type" begin
    text(type::Type)::String =
        Corset.Facts.enclosed_text(Corset.Facts.widened_type(type), @__MODULE__)
    # Widening nests new variables inside old ones; reorder prints each as `<:Bound`.
    @test text(Dict{String,<:Tuple{Int,Vector{UInt8}}}) ==
        "AbstractDict{<:AbstractString, <:Tuple{Integer, AbstractVector{<:Integer}}}"
    @test text(Pair{String}) == "Pair{<:AbstractString}"
    # `where` inside braces needs no parentheses.
    @test text(Dict{Float64,Ref{U} where {U<:Integer}}) ==
        "AbstractDict{<:Real, <:Ref{U} where U<:Integer}"
    # `where` text gets parentheses: `Union` body and bound that names other variable keep variable order.
    @test text(Union{Vector{T},Set{T}} where {T}) ==
        "(Union{AbstractSet{T}, AbstractVector{T}} where T)"
    @test text((Tuple{T,Vector{S}} where {S<:Vector{T}}) where {T}) ==
        "(Tuple{T, AbstractVector{S}} where {T, S<:AbstractVector{T}})"
end

module MixedFields
# Concrete and untyped field: `concrete-field` and `vague-field` both report struct.
struct Mixed
    rate::Float64
    callback
end
end

@testset "field rules fix struct in one pass" begin
    text = read(@__FILE__, String)
    files = [Corset.Syntax.parse_file(@__FILE__, text, Role.package)]
    package = Corset.Package.package_facts([MixedFields], files)
    facts = Facts.FactSet(
        files, String[], Facts.Ban[], nothing, package, nothing, nothing, nothing, nothing
    )
    found = [
        Corset.Rules.ConcreteField.findings(facts);
        Corset.Rules.VagueField.findings(facts)
    ]
    @test length(found) == 2
    # Both findings carry one fix, so second rule's edits never wait for another `corset fix` run.
    fixed = Corset.Fixes.apply_edits(
        text, Corset.Fixes.applicable_edits(found, Tier.breaking)
    )
    @test occursin("struct Mixed{R <: Real, C}\n    rate::R\n    callback::C\nend", fixed)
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
    @test Facts.binding_owner(WorldCases, :Point) === WorldCases &&
        Facts.binding_owner(WorldCases, :println) === Base &&
        isnothing(Facts.binding_owner(WorldCases, :absent))
end
