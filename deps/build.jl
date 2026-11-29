# Install of Corset copies its Claude Code skill into Claude Code configuration (`src/Skill.jl`).
include(joinpath(dirname(@__DIR__), "src", "Skill.jl"))

let config = Skill.config_directory(ENV), outcome = Skill.install_skill(Skill.SOURCE, config)
    # File of user blocks every later update, so it warns.
    outcome == Skill.kept ? @warn(Skill.message(outcome, config)) : @info(Skill.message(outcome, config))
end
