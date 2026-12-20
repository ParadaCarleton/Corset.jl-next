# Install of Corset copies its Claude Code skill into Claude Code configuration (`src/Skill.jl`).
include(joinpath(dirname(@__DIR__), "src", "Skill.jl"))

let config = Skill.config_directory(ENV),
    outcome = Skill.install_skill(Skill.SOURCE, config)
    # File of user blocks every later update, and read-only target blocks install, so both warn; build passes.
    outcome in (Skill.kept, Skill.unwritable) ? @warn(Skill.message(outcome, config)) :
    @info(Skill.message(outcome, config))
end
