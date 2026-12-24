# ==> src/VagueFieldPositive.jl
#! format: off
"""Package whose struct fields have abstract or missing types."""
module VagueFieldPositive

"""Settings with abstract, missing and optional abstract field types."""
mutable struct Settings{S <: Real, V <: AbstractVector{<:Real}, C <: Function, E, F <: Union{Nothing, Real}}
    scale::S
    values::V
    callback::C
    extra::E
    fallback::F
end

end
