"""
Facts of one run include parsed files, entry files, project bans and stage results.
Entry files are files Julia loads directly. Directory walk has no entry files.
`project` holds enclosing package project, or `nothing` outside named project.

Syntax and scope always run. Other stages need loaded package and enabled rules that read their facts.
Skipped stages hold empty facts. Pass `nothing` for each skipped stage.
"""
struct FactSet
    files::Vector{SyntaxFile}
    entries::Vector{String}
    bans::Vector{Ban}
    project::Union{Nothing,ProjectFacts}
    stages::Set{Stage.T}
    package::PackageFacts
    inference::InferenceFacts
    effects::EffectsFacts
    lifecycle::LifecycleFacts
    external::ExternalFacts
    function FactSet(
        files::AbstractVector{SyntaxFile},
        entries::AbstractVector{String},
        bans::AbstractVector{Ban},
        project::Union{Nothing,ProjectFacts},
        package::Union{Nothing,PackageFacts},
        inference::Union{Nothing,InferenceFacts},
        effects::Union{Nothing,EffectsFacts},
        lifecycle::Union{Nothing,LifecycleFacts},
        external::Union{Nothing,ExternalFacts},
    )::FactSet
        ran = (
            Stage.package => package,
            Stage.inference => inference,
            Stage.effects => effects,
            Stage.lifecycle => lifecycle,
            Stage.external => external,
        )
        return new(
            files,
            entries,
            bans,
            project,
            Set(
                Stage.T[
                    Stage.syntax;
                    Stage.scope;
                    Stage.T[stage for (stage, found) in ran if !isnothing(found)]
                ],
            ),
            @something(package, PackageFacts()),
            @something(inference, InferenceFacts()),
            @something(effects, EffectsFacts()),
            @something(lifecycle, LifecycleFacts()),
            @something(external, ExternalFacts()),
        )
    end
end

"""Whether stage `stage` ran for `facts`, so its rules read its facts. Syntax and scope stages always run."""
built(facts::FactSet, stage::Stage.T)::Bool = stage in facts.stages
