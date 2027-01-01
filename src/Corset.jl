"""
Julia code-quality checker; rewrite in progress.

Stages build facts (`Facts`), rules turn facts into findings (`Rules`), `Config` sets levels, `Engine` runs them.
"""
module Corset

include("Interpreters.jl")
include("Facts.jl")
include("StandIns.jl")
include("Signatures.jl")
include("Syntax.jl")
include("Rules.jl")
include("Config.jl")
include("Discovery.jl")
include("Timings.jl")
include("Package.jl")
include("Widening.jl")
include("HardArrays.jl")
include("Elements.jl")
include("Guesses.jl")
include("Narrowing.jl")
include("Cache.jl")
include("Inference.jl")
include("Launch.jl")
include("Effects/Effects.jl")
include("Lifecycle.jl")
include("External.jl")
include("Fixes.jl")
include("OptOuts.jl")
include("Baseline.jl")
include("Engine.jl")
include("Render.jl")
include("Output.jl")
include("Skill.jl")
include("CLI.jl")
include("Session.jl")
include("PackageSample.jl")

using .Session: check
public check
using PrecompileTools: @compile_workload, @setup_workload

"""Script precompile workload checks: rules find something in it, and every output format and fix path runs."""
const SAMPLE = """
const WORKERS = Threads.nthreads()
values = []
total = 1.0
total ≈ 0
reach(value::Real)::Bool = value ≈ 0
task = @async reach(1)
ENV["MODE"] = "fast"
function pick(flag::Bool)
    flag && return 1
    "no"
end
"""

"""
Run command line on `SAMPLE` in empty `directory`: every format, then fix, baseline, check and explain. Then ask cache
for sample analysis, as relaunching process does before relaunch. Last, check with crash journal and load time, as
relaunched process does.
"""
function workload(directory::AbstractString)::Nothing
    # Own Project.toml makes `directory` project root, so baseline cannot land in project above it.
    write(joinpath(directory, "Project.toml"), "[preferences.Corset]\nkind = \"library\"\n")
    script = joinpath(directory, "sample.jl")
    write(script, SAMPLE)
    commands = [
        ["check", script, "--format", format] for format in ("text", "json", "sarif")
    ]
    for args in [
        commands;
        [
            ["fix", script],
            ["baseline", script],
            ["check", script],
            ["explain", "approx-zero"],
        ]
    ]
        err = IOBuffer()
        code = CLI.execute(
            args, IOBuffer(), err; launch=false, cache=joinpath(directory, "cache")
        )
        code in (CLI.EXIT_PASS, CLI.EXIT_FAIL) || error(
            "precompile workload: `corset $(join(args, ' '))` exited with $code:\n$(String(take!(err)))",
        )
    end
    isnothing(
        Engine.cached(
            script, Config.Flags(), joinpath(directory, "cache"), Base.load_path()
        ),
    ) && error("precompile workload: cache missed sample analysis")
    # Fresh cache outside sample project: hit of first cache skips analysis, and files in project change its inputs.
    mktempdir() do outside
        loading, err = Timings.timing("load Corset", @timed(nothing), 0.0), IOBuffer()
        code = CLI.execute(
            ["check", script, "--timings"],
            IOBuffer(),
            err;
            launch=false,
            cache=joinpath(outside, "cache"),
            journal=mkpath(joinpath(outside, "journal")),
            loading,
        )
        printed = String(take!(err))
        code in (CLI.EXIT_PASS, CLI.EXIT_FAIL) || error(
            "precompile workload: relaunched `corset check` exited with $code:\n$printed",
        )
        (occursin("load Corset", printed) && occursin("stage rules", printed)) || error(
            "precompile workload: relaunched `corset check` printed no analysis timings"
        )
    end
    return nothing
end

"""
Run `external` stage and every rule on `package`, `inference`, `effects` and `lifecycle` facts of analyzed `files`,
their `entries`, module file `entry` and `project`.
"""
function package_rules(
    package::Facts.PackageFacts,
    inference::Union{Nothing,Facts.InferenceFacts},
    effects::Union{Nothing,Facts.EffectsFacts},
    lifecycle::Union{Nothing,Facts.LifecycleFacts},
    files::AbstractVector{<:Facts.SyntaxFile},
    entries::AbstractVector{<:AbstractString},
    entry::String,
    project::Union{Nothing,Facts.ProjectFacts},
)::Nothing
    Engine.run_rules(
        Facts.FactSet(
            files,
            entries,
            Facts.PlainBan[],
            project,
            package,
            inference,
            effects,
            lifecycle,
            External.external_facts(package, entry, files),
        ),
    )
    return nothing
end

"""
Run package stages and every rule on Corset itself, then on `PackageSample` with `inference` stage. Own
source covers wide range of syntax and project shape; sample covers interfaces and inference of Base callees on stand-in
types. Own project also keys temporary environment, as relaunching process does before cache lookup. Second sample run
goes through package analysis with crash journal, as relaunched process runs it.
"""
function package_workload()::Nothing
    root = dirname(@__DIR__)
    own = Discovery.discover(root; environment=joinpath(root, "Project.toml"))
    package_rules(
        Package.package_facts(Package.module_tree(Corset), own.files),
        nothing,
        nothing,
        nothing,
        own.files,
        own.entries,
        own.project.entry,
        own.project,
    )
    Launch.cache_key(own.project)
    path = joinpath(@__DIR__, "PackageSample.jl")
    files = [Syntax.parse_file(path, read(path, String), Facts.Role.package)]
    package = Package.package_facts([PackageSample], files)
    # Second run takes method store from first, as rerun of `corset check` does. Effects engine is off by default.
    mktempdir() do cache
        Engine.stage_facts(
            path, package, files, true, false, false, cache, nothing, nothing, nothing
        )
        saved = Engine.read_store(path, package, files, cache).saved
        isempty(Inference.stored_keys(saved, Inference.unit_summary!)) &&
            error("precompile workload: inference stage stored no sample method")
        # Sample project has no Project.toml; relaunched run always has project, and `external` stage reads its entry.
        project = Facts.ProjectFacts(
            "PackageSample",
            nothing,
            @__DIR__,
            path,
            Base.PkgId[],
            # Types match those of real run: analysis compiles again for each other type.
            empty(own.project.extensions),
            Facts.TestDeps.none,
            Base.PkgId[],
            Facts.TestLoads.Unresolved(),
        )
        sources = Discovery.Sources(files, Facts.BlindSpot{String}[], [path], project)
        settings = Config.settings(
            nothing, Config.Flags(; kind=Config.Kind.library), Rules.REGISTRY
        )
        loaded = Package.Loaded(
            sources,
            package,
            Facts.PlainFinding[],
            Facts.BlindSpot{String}[],
            Package.PlainCopy[],
        )
        facts, _ = Engine.analyze_loaded(
            path,
            settings,
            cache,
            mktempdir(),
            Timings.stage_sink(IOBuffer(), false),
            loaded,
        )
        Facts.built(facts, Facts.Stage.effects) && error(
            "precompile workload: package analysis ran effects stage, which is off by default",
        )
    end
    return nothing
end

@setup_workload @compile_workload (mktempdir(workload); package_workload())

"""Command-line entry point for `corset` app and `julia -m Corset`; package runs relaunch in temporary environment."""
function (@main)(args::Vector{String})::Int
    return CLI.execute(args, stdout, stderr; launch=true, cache=Cache.directory())
end

end
