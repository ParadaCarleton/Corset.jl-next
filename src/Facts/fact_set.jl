"""
Facts of one run include parsed files, entry files, project bans and stage results.
Entry files are files Julia loads directly. Directory walk has no entry files.
`project` holds enclosing package project, or `nothing` outside named project.

Syntax and scope always run. Other stages need loaded package and enabled rules that read their facts.
Skipped stages hold empty facts. Pass `nothing` for each skipped stage.
"""
@concrete struct FactSet
    files <: AbstractVector{<:SyntaxFile}
    entries <: AbstractVector{<:AbstractString}
    bans <: AbstractVector{<:Ban}
    project <: Union{Nothing,ProjectFacts}
    stages <: AbstractSet{Stage.T}
    package <: PackageFacts
    inference <: InferenceFacts
    effects <: EffectsFacts
    lifecycle <: LifecycleFacts
    external <: ExternalFacts
end

"""Facts of run whose skipped stages are `nothing`: each gets empty facts, and `stages` names built ones."""
function FactSet(
    files::AbstractVector{<:SyntaxFile},
    entries::AbstractVector{<:AbstractString},
    bans::AbstractVector{<:Ban},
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
    stages = Set(
        Stage.T[
            Stage.syntax;
            Stage.scope;
            Stage.T[stage for (stage, found) in ran if !isnothing(found)]
        ],
    )
    return FactSet(
        files,
        entries,
        bans,
        project,
        stages,
        @something(package, PackageFacts()),
        @something(inference, InferenceFacts()),
        @something(effects, EffectsFacts()),
        @something(lifecycle, LifecycleFacts()),
        @something(external, ExternalFacts()),
    )
end

"""Whether stage `stage` ran for `facts`, so its rules read its facts. Syntax and scope stages always run."""
built(facts::FactSet, stage::Stage.T)::Bool = stage in facts.stages
