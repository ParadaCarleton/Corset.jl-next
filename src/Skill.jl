"""
Claude Code skill of Corset (`skills/corset/SKILL.md`), which install of Corset and `corset skill` copy to Claude Code
skill directory. `deps/build.jl` includes this file alone, before Corset loads, so module uses Base only.
"""
module Skill

"""Skill file of Corset repository."""
const SOURCE = joinpath(dirname(@__DIR__), "skills", "corset", "SKILL.md")

"""Line of skill file that Corset wrote: install replaces only file that holds it."""
const MARK = "<!-- Corset install writes this file and replaces it on update. Edit skills/corset/SKILL.md in the Corset repository. -->"

"""Outcome of `install_skill`: file written, file of user kept, or no Claude Code configuration directory."""
@enum Outcome installed kept no_claude

"""Claude Code configuration directory of environment `env`: `CLAUDE_CONFIG_DIR`, else `.claude` in home directory."""
config_directory(env::AbstractDict{String, String})::String = get(() -> joinpath(homedir(), ".claude"), env, "CLAUDE_CONFIG_DIR")

"""Path of Corset skill below Claude Code configuration directory `config`."""
skill_target(config::String)::String = joinpath(config, "skills", "corset", "SKILL.md")

"""
Copy skill `source` to `skill_target` of `config`. Missing `config` installs nothing. File there without `MARK`
stays, since user wrote it. Source without `MARK` fails: next install could not replace it.
"""
function install_skill(source::String, config::String)::Outcome
    isdir(config) || return no_claude
    target = skill_target(config)
    isfile(target) && !occursin(MARK, read(target, String)) && return kept
    text = read(source, String)
    occursin(MARK, text) || error("skill file $source holds no install mark")
    mkpath(dirname(target))
    write(target, text)
    return installed
end

"""Build log line of install `outcome` into configuration directory `config`."""
function message(outcome::Outcome, config::String)::String
    outcome == installed && return "installed Claude Code skill at $(skill_target(config))"
    outcome == kept && return "kept $(skill_target(config)): it holds no Corset install mark. Delete it to install Corset skill"
    return "no Claude Code configuration at $config; Corset skill not installed"
end

end
