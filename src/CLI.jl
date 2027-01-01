"""
Command line: `corset check | fix | baseline | explain`.

Exit codes follow Cargo: 0 pass, 1 failing finding, 2 usage or config error, 101 internal error.
Level flags work as in rustc: `-A`, `-W`, `-D` take group or rule name and apply in order; `-D warnings` fails on warnings.
"""
module CLI

using ConcreteStructs: @concrete
using ArgParse: ArgParseSettings, ArgParseError, @add_arg_table!, parse_args
using JSON: JSON
using ..Facts: Confidence, Tier
using ..Config: Config, ConfigError, Flags, Kind, Level
using ..Rules: Rules
using ..Engine: Engine, Report, Analysis
using ..Config: Settings
using ..Cache: Cache
using ..Render: render_all, render_summary, render_coverage
using ..Output: json_report, sarif_report
using ..OptOuts: OptOuts
using ..Baseline: Baseline
using ..Syntax: Syntax
using ..Package: Package
using ..Launch: Launch
using ..Timings: Timing, Sink, stage_sink, timed, print_timing
using ..Effects.Summaries: BUDGET
using ..Skill: Skill

const EXIT_PASS = 0
const EXIT_FAIL = 1
const EXIT_USAGE = 2
const EXIT_INTERNAL = 101
"""Relaunched `fix` edited files of loaded package; relaunching process checks them in fresh process. Never user-facing."""
const EXIT_RECHECK = 3

"""
Most rounds of one `fix`, as `cargo fix` runs. Fix of one rule can expose finding of another: struct fix lets
`overspecified-type` widen argument that code stores in grown field. Next round fixes it.
"""
const FIX_ROUNDS = 4

"""Bad command line that ArgParse cannot catch, such as path that does not exist."""
@concrete struct UsageError <: Exception
    message <: AbstractString
end

Base.showerror(io::IO, error::UsageError)::Nothing = print(io, error.message)

"""Level each level flag sets."""
const LEVEL_FLAGS = Dict(
    "-A" => Level.allow,
    "--allow" => Level.allow,
    "-W" => Level.warn,
    "--warn" => Level.warn,
    "-D" => Level.deny,
    "--deny" => Level.deny,
)

"""Text `corset explain` prints for checks that are not registry rules."""
const BUILTIN_DOCS = Dict(
    String(OptOuts.NAME) => "opt-out (always on)\n\nReports malformed opt-out comments, missing reasons, unknown rules, late `allow-file`, `private` after code, old `# lint:` form, and opt-outs that suppress nothing.",
    String(Syntax.PARSE_ERROR) => "parse-error (always on)\n\nReports code JuliaSyntax cannot parse. Rules still run on recovered tree; no level, opt-out or baseline hides parse error.",
    String(Package.LOAD_ERROR) => "load-error (always on)\n\nReports package or extension that throws while loading. Failed package: rules after `syntax` stage do not run. No level, opt-out or baseline hides load error.",
    "baseline" => "baseline (always on)\n\nReports `$(Baseline.FILE)` entries that match no finding. Run `corset baseline` to rewrite file.",
)

"""Level flags of `args` in order, whether `-D warnings` appears, and remaining arguments."""
function level_flags(
    args::AbstractVector{String}
)::Tuple{Vector{Pair{String,Level.T}},Bool,Vector{String}}
    levels, deny_warnings, rest = Pair{String,Level.T}[], false, String[]
    index = firstindex(args)
    while index <= lastindex(args)
        level = get(LEVEL_FLAGS, args[index], nothing)
        if isnothing(level)
            push!(rest, args[index])
            index += 1
            continue
        end
        index < lastindex(args) ||
            throw(ArgParseError("$(args[index]) needs group or rule name"))
        name = args[index + 1]
        if level == Level.deny && name == "warnings"
            deny_warnings = true
        else
            push!(levels, name => level)
        end
        index += 2
    end
    return levels, deny_warnings, rest
end

"""ArgParse settings for every command; errors throw so `execute` maps them to exit code 2."""
function argument_settings()::ArgParseSettings
    settings = ArgParseSettings(;
        prog="corset",
        description="Julia code-quality checker. Level flags: -A, -W, -D <group or rule>; -D warnings fails on warnings.",
        exc_handler=(_, error) -> throw(error),
        exit_after_help=false,
    )
    @add_arg_table! settings begin
        "check"
        help = "report findings"
        action = :command
        "fix"
        help = "apply fixes up to fix tier, then report what remains"
        action = :command
        "baseline"
        help = "write current findings to $(Baseline.FILE)"
        action = :command
        "explain"
        help = "print rule documentation"
        action = :command
        "skill"
        help = "install or update Claude Code skill of Corset"
        action = :command
    end
    for command in ("check", "fix", "baseline")
        @add_arg_table! settings[command] begin
            "path"
            help = "file or directory to check"
            default = "."
            "--confidence"
            help = "lowest confidence to report: definite or possible"
            range_tester = in(["definite", "possible"])
            "--kind"
            help = "project kind: library, application or script"
            range_tester = in(["library", "application", "script"])
            "--format"
            help = "output format: text, json or sarif"
            default = "text"
            range_tester = in(["text", "json", "sarif"])
            "--no-cache"
            help = "analyze again; read and write no cached analysis"
            action = :store_true
            "--timings"
            help = "print seconds of each stage to standard error as it ends"
            action = :store_true
            "--effects"
            help = "run effects engine and its rules; config `effects` sets default"
            action = :store_true
            "--no-effects"
            help = "skip effects engine and its rules"
            action = :store_true
        end
    end
    @add_arg_table! settings["check"] begin
        "--output"
        help = "write report to file in place of standard output"
        "--syntax-only"
        help = "run only rules that read syntax; package does not load"
        action = :store_true
    end
    @add_arg_table! settings["fix"] begin
        "--tier"
        help = "highest fix tier to apply: safe, likely or breaking"
        range_tester = in(["safe", "likely", "breaking"])
    end
    @add_arg_table! settings["explain"] begin
        "rule"
        help = "rule name"
        required = true
    end
    return settings
end

"""Enum value of `T` named by option `name` in `options`; `nothing` when option is absent."""
function (
    enum_option(
        ::Type{T}, options::AbstractDict{<:AbstractString,Any}, name::AbstractString
    )::Union{Nothing,T}
) where {T<:Enum}
    isnothing(get(options, name, nothing)) ? nothing :
    only(filter(value -> string(value) == options[name], collect(instances(T))))
end

"""Docstring text of module `mod`, read from docsystem metadata; every rule module has one (test enforces)."""
function module_doc(mod::Module)::String
    docs = Base.Docs.meta(mod)[Base.Docs.Binding(mod, nameof(mod))].docs
    return join((join(docstring.text) for docstring in values(docs)), "\n")
end

"""Write documentation of rule `name` to `out`."""
function explain(out::IO, name::AbstractString)::Int
    haskey(BUILTIN_DOCS, name) && (println(out, BUILTIN_DOCS[name]); return EXIT_PASS)
    index = findfirst(entry -> string(entry.name) == name, Rules.REGISTRY)
    isnothing(index) && throw(UsageError("no rule named $(repr(name))"))
    entry = Rules.REGISTRY[index]
    footguns = join(("F$id" for id in entry.footguns), ", ")
    println(
        out, name, " (", entry.group, " group, ", entry.stage, " stage, ", footguns, ")\n"
    )
    println(out, strip(module_doc(parentmodule(entry.run))))
    return EXIT_PASS
end

"""Write `report` to `out` in `format`. Rendering targets buffer, so precompiled code serves every stream type."""
function write_report(out::IO, report::Report, format::AbstractString)::Nothing
    buffer = IOBuffer()
    if format == "text"
        render_all(buffer, report)
        render_summary(buffer, report)
        render_coverage(buffer, report)
    else
        data =
            format == "json" ? json_report(report) :
            sarif_report(report, string(pkgversion(Base.moduleroot(@__MODULE__))))
        # Barrier keeps JSON writer out of this method's inference, so packages that target loads cannot invalidate it.
        println(buffer, Base.inferencebarrier(JSON.json)(data; pretty=true)::String)
    end
    write(out, take!(buffer))
    return nothing
end

"""
Arguments of `check` after `fix` with `args`. Drop every `--tier` option. Keep arguments after `--`.
Command name comes before path, and no option value is `fix`.
"""
function recheck_arguments(args::AbstractVector{String})::Vector{String}
    checked = String[]
    index = firstindex(args)
    while index <= lastindex(args)
        arg = args[index]
        arg == "--" && (append!(checked, @view(args[index:end])); break)
        # ArgParse accepts `--tie` as abbreviation; `--ti` also matches `--timings`.
        if arg in ("--tier", "--tie")
            index += 2
            continue
        end
        (startswith(arg, "--tier=") || startswith(arg, "--tie=")) || push!(checked, arg)
        index += 1
    end
    return replace!(checked, "fix" => "check"; count=1)
end

"""Exit code of finished relaunched `process`; signal that ended it is internal error."""
exit_code(process::Base.Process)::Int =
    process.termsignal == 0 ? process.exitcode : EXIT_INTERNAL

"""
Run `fix` rounds through `relaunch(args, stage)` while edits require fresh package load. At limit, report with
`check` so last edits appear in report.
"""
function relaunch_fix(relaunch::Function, args::AbstractVector{String}, err::IO)::Int
    for _ in 1:FIX_ROUNDS
        code = relaunch(args, "analysis process")
        code == EXIT_RECHECK || return code
    end
    println(
        err, "corset: reached fix limit of ", FIX_ROUNDS, " rounds; checking edited files"
    )
    flush(err)
    return relaunch(recheck_arguments(args), "check process")
end

"""Warning when work limit stopped effects analysis in `report`, with count of its `BUDGET` blind spots; else `nothing`."""
function budget_warning(report::Report)::Union{Nothing,String}
    budget = count(spot -> spot.cause == BUDGET, report.blind_spots)
    budget == 0 && return nothing
    return "corset: warning: effects work limit gave $budget blind $(budget == 1 ? "spot" : "spots"); calls to those methods trust `!` names (`possible`)"
end

"""Warning when config or flags of `settings` set rules of effects engine by name, though engine is off (`unrun_rules`)."""
function off_warning(settings::Settings)::Union{Nothing,String}
    named = Config.unrun_rules(settings, Rules.REGISTRY)
    isempty(named) && return nothing
    return "corset: warning: effects engine is off, so $(join(("`$name`" for name in named), ", ")) report nothing; pass `--effects` to run it"
end

"""Warnings of run that gave `report`, as `corset check` and `Corset.check` print them: `off_warning`, `budget_warning`."""
warnings(report::Report)::Vector{String} = String[
    something(warning) for
    warning in (off_warning(report.settings), budget_warning(report)) if !isnothing(warning)
]

"""Effects switch of parsed `options`: `--effects` on, `--no-effects` off, neither leaves config to decide. Both throw."""
function effects_option(options::AbstractDict{<:AbstractString,Any})::Union{Nothing,Bool}
    on, off = options["effects"]::Bool, options["no-effects"]::Bool
    on && off && throw(UsageError("give one of --effects and --no-effects"))
    return if on
        true
    elseif off
        false
    else
        nothing
    end
end

"""
Throw `UsageError` when report file `output` cannot take report of `analyzed`: directory, missing parent directory, or
analyzed source, also through link.
"""
function check_output(output::AbstractString, analyzed::Analysis)::Nothing
    isdir(output) && throw(UsageError("--output $output is directory"))
    isdir(dirname(abspath(output))) ||
        throw(UsageError("--output $output: no such directory"))
    # `samefile` compares device and inode, so symbolic and hard links match too.
    ispath(output) &&
        any(file -> ispath(file) && samefile(file, output), analyzed.files) &&
        throw(UsageError("--output $output is analyzed source"))
    return nothing
end

"""
Finish `command` on `analyzed` under `settings`: write baseline, or write report in `format` to file `output`
(`nothing`: to `out`). Return exit code.
"""
function finish(
    command::AbstractString,
    settings::Settings,
    analyzed::Analysis,
    @nospecialize(out::IO),
    @nospecialize(err::IO),
    format::AbstractString,
    output::Union{Nothing,AbstractString},
)::Int
    if command == "baseline"
        warning = off_warning(settings)
        isnothing(warning) || println(err, warning)
        println(
            err,
            "corset: wrote ",
            Engine.baseline(settings, analyzed),
            " findings to ",
            Baseline.FILE,
        )
        return EXIT_PASS
    end
    isnothing(output) || check_output(output, analyzed)
    report = Engine.report(settings, analyzed)
    if isnothing(output)
        write_report(out, report, format)
    else
        open(io -> write_report(io, report, format), output, "w")
    end
    foreach(warning -> println(err, warning), warnings(report))
    return Engine.failed(report) ? EXIT_FAIL : EXIT_PASS
end

"""
Exit code of `command` on path `path` with parsed `options`, level `flags` and command line `args`, as `execute` runs
it; `cache` is `nothing` when off. Stage times go to `timings` unless `nothing`.
"""
function run_command(
    command::AbstractString,
    path::String,
    options::AbstractDict{<:AbstractString,Any},
    flags::Flags,
    args::AbstractVector{String},
    launch::Bool,
    cache::Union{Nothing,String},
    journal::Union{Nothing,AbstractString},
    timings::Union{Nothing,Sink},
    @nospecialize(out::IO),
    @nospecialize(err::IO),
)::Int
    output = get(options, "output", nothing)::Union{Nothing,String}
    target = launch ? Engine.load_target(path, flags) : nothing
    if !isnothing(target)
        env = timed(() -> Launch.relocated(target, err), timings, "environment")
        # Fix writes files and checks again, so it always runs in relaunched process.
        stored =
            command == "fix" || isnothing(cache) ? nothing :
            timed(
                () -> Engine.cached(path, flags, cache, Launch.load_path(env)),
                timings,
                "cache lookup",
            )
        isnothing(stored) ||
            return finish(command, stored..., out, err, options["format"], output)
        function relaunch(round_args::AbstractVector{<:AbstractString}, stage::String)::Int
            timed(() -> Launch.build_images(env, target, err), timings, "package images")
            return exit_code(
                timed(
                    () ->
                        Launch.supervise(env, round_args, cache, out, err, Launch.CRASHES),
                    timings,
                    stage,
                ),
            )
        end
        return command == "fix" ? relaunch_fix(relaunch, args, err) :
               relaunch(args, "analysis process")
    end
    stored =
        command == "fix" || isnothing(cache) ? nothing :
        timed(
            () -> Engine.cached(path, flags, cache, Base.load_path()),
            timings,
            "cache lookup",
        )
    isnothing(stored) ||
        return finish(command, stored..., out, err, options["format"], output)
    # Method store makes rerun after edit fast; first run of path has none.
    isnothing(cache) ||
        !Cache.cold(cache, Engine.method_entry(realpath(path))) ||
        println(
            err,
            "corset: no cached analysis of ",
            path,
            "; first run can be slow, later runs reuse it",
        )
    if command == "fix"
        fixed = Engine.fix!(path; flags, cache, journal, timings)
        println(err, "corset: applied ", fixed.count, " edits")
        # Round that applies no edit leaves analysis current, so it reports.
        fixed.count == 0 && return finish(
            command, fixed.settings, fixed.analyzed, out, err, options["format"], output
        )
        # Process loaded package before edits, so its methods are stale; only relaunched child gets here.
        if fixed.stale
            launch && error("fix loaded package without relaunch")
            return EXIT_RECHECK
        end
    end
    return finish(
        command,
        Engine.analysis(path, flags, cache, journal, timings)...,
        out,
        err,
        options["format"],
        output,
    )
end

"""
Install Claude Code skill into configuration directory of environment `env` (`Skill`), and print outcome. Pkg runs
same install on each new version; command covers version already in depot. Kept, missing or read-only target fails.
"""
function install_skill(
    out::IO, err::IO, env::AbstractDict{<:AbstractString,<:AbstractString}
)::Int
    config = Skill.config_directory(env)
    outcome = Skill.install_skill(Skill.SOURCE, config)
    done = outcome in (Skill.installed, Skill.current)
    println(done ? out : err, "corset: ", Skill.message(outcome, config))
    return done ? EXIT_PASS : EXIT_FAIL
end

"""
Run command line `args`: report to `out`, messages to `err`. Return exit code. `cache` directory holds analyses;
`nothing` or `--no-cache` turns cache off.

With `launch`, run that loads package builds temporary environment and runs again in new Julia process there,
unless cache holds analysis for that process; native abort reruns it (`Launch.supervise`). Without `launch`, current
environment must load package from its root: relaunched process and tests. Relaunched process gets crash `journal`,
and `loading` time of Corset, which `--timings` prints first.
"""
function execute(
    args::AbstractVector{String},
    @nospecialize(out::IO),
    @nospecialize(err::IO);
    launch::Bool,
    cache::Union{Nothing,String},
    journal::Union{Nothing,AbstractString}=nothing,
    loading::Union{Nothing,Timing}=nothing,
)::Int
    try
        levels, deny_warnings, rest = level_flags(args)
        parsed = parse_args(rest, argument_settings())
        isnothing(parsed) && return EXIT_PASS
        haskey(parsed, "%COMMAND%") ||
            throw(UsageError("give command: check, fix, baseline, explain or skill"))
        command = parsed["%COMMAND%"]
        options = parsed[command]
        command == "explain" && return explain(out, options["rule"])
        command == "skill" && return install_skill(out, err, ENV)
        path = options["path"]
        ispath(path) || throw(UsageError("no such file or directory: $path"))
        flags = Flags(;
            levels,
            deny_warnings,
            kind=enum_option(Kind.T, options, "kind"),
            confidence=enum_option(Confidence.T, options, "confidence"),
            tier=enum_option(Tier.T, options, "tier"),
            syntax_only=get(options, "syntax-only", false)::Bool,
            effects=effects_option(options),
        )
        timings = stage_sink(err, options["timings"])
        # Relaunched process prints own load of Corset before its stages.
        timings.times && !isnothing(loading) && print_timing(timings, loading)
        return run_command(
            command,
            path,
            options,
            flags,
            args,
            launch,
            options["no-cache"] ? nothing : cache,
            journal,
            timings,
            out,
            err,
        )
    catch error
        if error isa ArgParseError || error isa ConfigError || error isa UsageError
            println(err, "corset: ", sprint(showerror, error))
            return EXIT_USAGE
        end
        println(
            err, "corset: internal error: ", sprint(showerror, error, catch_backtrace())
        )
        return EXIT_INTERNAL
    end
end

end
