# Claude Code skill: install of Corset copies `skills/corset/SKILL.md` into Claude Code configuration.

include("helpers.jl")

using Test: @test, @testset, @test_throws
using Corset: Corset
using Corset.Skill:
    Skill, SOURCE, MARK, config_directory, skill_target, install_skill, message

"""Value of `f()` under process umask `mask`; old umask comes back after."""
function with_umask(f::Function, mask::UInt32)::Any
    old = ccall(:umask, Cuint, (Cuint,), mask)
    try
        return f()
    finally
        ccall(:umask, Cuint, (Cuint,), old)
    end
end

@testset "skill" begin
    @test startswith(read(SOURCE, String), "---\nname: corset\n") &&
        occursin(MARK, read(SOURCE, String))
    @test config_directory(Dict("CLAUDE_CONFIG_DIR" => "/c")) == "/c" &&
        config_directory(Dict{String,String}()) == joinpath(homedir(), ".claude")
    mktempdir(@__DIR__; prefix=".jl_") do scratch
        config = joinpath(scratch, "claude")
        target = skill_target(config)
        @test install_skill(SOURCE, config) == Skill.no_claude && !ispath(config)
        mkdir(config)
        # New file gets mode that umask gives.
        @test with_umask(() -> install_skill(SOURCE, config), UInt32(0o077)) ==
            Skill.installed
        @test read(target, String) == read(SOURCE, String)
        @test filemode(target) & 0o777 == 0o600
        rm(target)
        @test with_umask(() -> install_skill(SOURCE, config), UInt32(0o022)) ==
            Skill.installed
        @test filemode(target) & 0o777 == 0o644
        # Copy that Corset wrote: update replaces it and keeps its mode.
        write(target, MARK * "\nold text")
        chmod(target, 0o640)
        @test install_skill(SOURCE, config) == Skill.installed &&
            read(target, String) == read(SOURCE, String)
        @test filemode(target) & 0o777 == 0o640
        chmod(target, 0o644)
        # Umask without owner read: write handle reads file back.
        write(target, MARK * "\nold text")
        @test with_umask(() -> install_skill(SOURCE, config), UInt32(0o400)) ==
            Skill.installed
        @test read(target, String) == read(SOURCE, String)
        # File that user wrote stays.
        write(target, "own skill")
        @test install_skill(SOURCE, config) == Skill.kept &&
            read(target, String) == "own skill"
        # Source without mark fails before it writes.
        unmarked = joinpath(scratch, "SKILL.md")
        write(unmarked, "no mark")
        rm(target)
        @test_throws ErrorException install_skill(unmarked, config)
        @test !ispath(target)
        # Current copy stays unwritten: read-only home of sandbox holds it.
        @test install_skill(SOURCE, config) == Skill.installed
        chmod(target, 0o444)
        @test install_skill(SOURCE, config) == Skill.current
        # Stale copy in read-only directory: install gives up without error.
        chmod(target, 0o644)
        write(target, MARK * "\nold text")
        chmod(target, 0o444)
        chmod(dirname(target), 0o555)
        @test install_skill(SOURCE, config) == Skill.unwritable
        @test read(target, String) == MARK * "\nold text"
        chmod(dirname(target), 0o755)
        chmod(target, 0o644)
        # Other write failure throws and leaves no temporary file: rename onto full directory fails.
        rm(target)
        mkpath(joinpath(target, "inner"))
        @test_throws Base.IOError install_skill(SOURCE, config)
        @test readdir(dirname(target)) == ["SKILL.md"]
        rm(target; recursive=true)
        # Read-only parent refuses directory of skill: `mkpath` throws `IOError`.
        rm(dirname(target))
        chmod(dirname(dirname(target)), 0o555)
        @test install_skill(SOURCE, config) == Skill.unwritable
        @test !ispath(dirname(target))
        chmod(dirname(dirname(target)), 0o755)
        # Symbolic link to shared skill file stays; install updates file it names.
        shared = joinpath(scratch, "shared.md")
        write(shared, MARK * "\nold text")
        mkpath(dirname(target))
        symlink(shared, target)
        @test install_skill(SOURCE, config) == Skill.installed
        @test islink(target)
        @test read(shared, String) == read(SOURCE, String)
        # Dangling link: install writes file it names. Link loop fails: `isfile` throws, and so does `link_target`.
        rm(shared)
        @test install_skill(SOURCE, config) == Skill.installed
        @test islink(target)
        @test read(shared, String) == read(SOURCE, String)
        rm(target)
        rm(shared)
        symlink(target, shared)
        symlink(shared, target)
        @test_throws Base.IOError install_skill(SOURCE, config)
        @test_throws ErrorException Skill.link_target(target)
        rm(target)
        rm(shared)
        # Link through directory link: `..` leaves link target, so install writes file of `other`, and none beside link.
        other = joinpath(scratch, "other")
        mkpath(joinpath(other, "subdir"))
        write(joinpath(other, "shared.md"), MARK * "\nold text")
        symlink(joinpath(other, "subdir"), joinpath(dirname(target), "alias"))
        symlink(joinpath("alias", "..", "shared.md"), target)
        @test install_skill(SOURCE, config) == Skill.installed
        @test read(joinpath(other, "shared.md"), String) == read(SOURCE, String)
        @test !ispath(joinpath(dirname(target), "shared.md"))
        rm(target)
        @test message(Skill.installed, config) == "installed Claude Code skill at $target"
        @test message(Skill.current, config) == "Claude Code skill at $target is current"
        @test message(Skill.unwritable, config) ==
            "could not write $target; Corset skill not installed"
        @test startswith(message(Skill.kept, config), "kept $target:") &&
            message(Skill.no_claude, config) ==
              "no Claude Code configuration at $config; Corset skill not installed"
    end
    # `corset skill` installs into directory of `CLAUDE_CONFIG_DIR`; kept file and missing directory fail.
    mktempdir(@__DIR__; prefix=".jl_") do config
        installed = withenv(() -> corset("skill"), "CLAUDE_CONFIG_DIR" => config)
        @test installed == (0, "corset: $(message(Skill.installed, config))\n", "") &&
            read(skill_target(config), String) == read(SOURCE, String)
        @test withenv(() -> corset("skill"), "CLAUDE_CONFIG_DIR" => config) ==
            (0, "corset: $(message(Skill.current, config))\n", "")
        write(skill_target(config), MARK * "\nold text")
        chmod(dirname(skill_target(config)), 0o555)
        @test withenv(() -> corset("skill"), "CLAUDE_CONFIG_DIR" => config) ==
            (1, "", "corset: $(message(Skill.unwritable, config))\n")
        chmod(dirname(skill_target(config)), 0o755)
        write(skill_target(config), "own skill")
        @test withenv(() -> corset("skill"), "CLAUDE_CONFIG_DIR" => config) ==
            (1, "", "corset: $(message(Skill.kept, config))\n")
        absent = joinpath(config, "absent")
        @test withenv(() -> corset("skill"), "CLAUDE_CONFIG_DIR" => absent) ==
            (1, "", "corset: $(message(Skill.no_claude, absent))\n")
    end
    # Build script that Pkg runs on install copies skill into directory of `CLAUDE_CONFIG_DIR`.
    mktempdir(@__DIR__; prefix=".jl_") do config
        build = joinpath(pkgdir(Corset), "deps", "build.jl")
        @test success(
            addenv(
                `$(Base.julia_cmd()) --startup-file=no $build`,
                "CLAUDE_CONFIG_DIR" => config,
            ),
        )
        @test read(skill_target(config), String) == read(SOURCE, String)
        # Read-only target with stale copy: build warns and passes, so Pkg install of Corset goes on.
        write(skill_target(config), MARK * "\nold text")
        chmod(dirname(skill_target(config)), 0o555)
        build_log = joinpath(config, "build.log")
        # Color codes split log line: CI runs Julia with `--color=yes`, and `julia_cmd` passes it on.
        @test success(
            pipeline(
                addenv(
                    `$(Base.julia_cmd()) --color=no --startup-file=no $build`,
                    "CLAUDE_CONFIG_DIR" => config,
                );
                stderr=build_log,
            ),
        )
        @test occursin(
            "Warning: $(message(Skill.unwritable, config))", read(build_log, String)
        )
        chmod(dirname(skill_target(config)), 0o755)
    end
end
