"""
Facts of one run: parsed files, entry files Julia loads directly (empty for directory walk, where any file may be included),
project bans from config, enclosing package project (`nothing` outside project with `name`), stages that ran, loaded
package, inference facts, effects facts, lifecycle facts and external tool output.

Stage that did not run holds empty facts: rule of that stage then finds nothing, with no check. Package stage does not
run for scripts, nameless projects, failed load, or run without package rules; later stages need loaded package and
their rules. Constructor takes `nothing` for stage that did not run.
"""
struct FactSet
    files::Vector{SyntaxFile}
    entries::Vector{String}
    bans::Vector{Ban}
    project::Union{Nothing, ProjectFacts}
    stages::Set{Stage.T}
    package::PackageFacts
    inference::InferenceFacts
    effects::EffectsFacts
    lifecycle::LifecycleFacts
    external::ExternalFacts
    function FactSet(
            files::AbstractVector{SyntaxFile}, entries::AbstractVector{String}, bans::AbstractVector{Ban},
            project::Union{Nothing, ProjectFacts}, package::Union{Nothing, PackageFacts}, inference::Union{Nothing, InferenceFacts},
            effects::Union{Nothing, EffectsFacts}, lifecycle::Union{Nothing, LifecycleFacts}, external::Union{Nothing, ExternalFacts},
        )::FactSet
        ran = (Stage.package => package, Stage.inference => inference, Stage.effects => effects, Stage.lifecycle => lifecycle, Stage.external => external)
        return new(
            files, entries, bans, project, Set(Stage.T[Stage.syntax; Stage.scope; Stage.T[stage for (stage, found) in ran if !isnothing(found)]]),
            something(package, PackageFacts()), something(inference, InferenceFacts()), something(effects, EffectsFacts()),
            something(lifecycle, LifecycleFacts()), something(external, ExternalFacts()),
        )
    end
end

"""Whether stage `stage` ran for `facts`, so its rules read its facts. Syntax and scope stages always run."""
built(facts::FactSet, stage::Stage.T)::Bool = stage in facts.stages
