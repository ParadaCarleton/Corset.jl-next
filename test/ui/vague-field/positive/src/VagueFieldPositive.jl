#! format: off
"""Package whose struct fields have abstract or missing types."""
module VagueFieldPositive

"""Settings with abstract, missing and optional abstract field types."""
mutable struct Settings
    scale::Real
    values::AbstractVector{Float64}
    callback::Function
    extra
    fallback::Union{Nothing, Real}
end

end
