# ==> src/VagueFieldPositive.jl
# runic: off
"""Package whose struct fields have abstract or missing types."""
module VagueFieldPositive

"""Settings with abstract, missing and optional abstract field types."""
mutable struct Settings{S <: Real, V <: AbstractVector{<:Number}, C <: Function, E, F <: Union{Nothing, Real}}
    scale::S
    values::V
    callback::C
    extra::E
    fallback::F
end

Settings(scale::Any, values::Any, callback::Any, extra::Any, fallback::Any)::Settings = Settings(Base.convert(Real, scale), Base.convert(AbstractVector{Float64}, values), Base.convert(Function, callback), extra, Base.convert(Union{Nothing, Real}, fallback))

end
