# Claude Code skill: install of Corset copies `skills/corset/SKILL.md` into Claude Code configuration.

include("helpers.jl")

using Test: @test, @testset, @test_throws
using Corset: Corset
using Corset.Skill: Skill, SOURCE, MARK, config_directory, skill_target, install_skill, message

@testset "skill" begin
    @test startswith(read(SOURCE, String), "---\nname: corset\n") && occursin(MARK, read(SOURCE, String))
    @test config_directory(Dict("CLAUDE_CONFIG_DIR" => "/c")) == "/c" && config_directory(Dict{String, String}()) == joinpath(homedir(), ".claude")
    mktempdir(@__DIR__; prefix = ".jl_") do scratch
        config = joinpath(scratch, "claude")
        target = skill_target(config)
        @test install_skill(SOURCE, config) == Skill.no_claude && !ispath(config)
        mkdir(config)
        @test install_skill(SOURCE, config) == Skill.installed && read(target, String) == read(SOURCE, String)
        # Copy that Corset wrote: update replaces it.
        write(target, MARK * "\nold text")
        @test install_skill(SOURCE, config) == Skill.installed && read(target, String) == read(SOURCE, String)
        # File that user wrote stays.
        write(target, "own skill")
        @test install_skill(SOURCE, config) == Skill.kept && read(target, String) == "own skill"
        # Source without mark fails before it writes.
        unmarked = joinpath(scratch, "SKILL.md")
        write(unmarked, "no mark")
        rm(target)
        @test_throws ErrorException install_skill(unmarked, config)
        @test !ispath(target)
        @test message(Skill.installed, config) == "installed Claude Code skill at $target"
        @test startswith(message(Skill.kept, config), "kept $target:") && message(Skill.no_claude, config) == "no Claude Code configuration at $config; Corset skill not installed"
    end
    # `corset skill` installs into directory of `CLAUDE_CONFIG_DIR`; kept file and missing directory fail.
    mktempdir(@__DIR__; prefix = ".jl_") do config
        installed = withenv(() -> corset("skill"), "CLAUDE_CONFIG_DIR" => config)
        @test installed == (0, "corset: $(message(Skill.installed, config))\n", "") && read(skill_target(config), String) == read(SOURCE, String)
        write(skill_target(config), "own skill")
        @test withenv(() -> corset("skill"), "CLAUDE_CONFIG_DIR" => config) == (1, "", "corset: $(message(Skill.kept, config))\n")
        absent = joinpath(config, "absent")
        @test withenv(() -> corset("skill"), "CLAUDE_CONFIG_DIR" => absent) == (1, "", "corset: $(message(Skill.no_claude, absent))\n")
    end
    # Build script that Pkg runs on install copies skill into directory of `CLAUDE_CONFIG_DIR`.
    mktempdir(@__DIR__; prefix = ".jl_") do config
        build = joinpath(pkgdir(Corset), "deps", "build.jl")
        @test success(addenv(`$(Base.julia_cmd()) --startup-file=no $build`, "CLAUDE_CONFIG_DIR" => config))
        @test read(skill_target(config), String) == read(SOURCE, String)
    end
end
