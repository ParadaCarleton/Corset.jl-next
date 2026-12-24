#! format: off
"""Package whose struct fields are type parameters, leaf types, `Any` written out, or concrete (other rule)."""
module VagueFieldNegative

"""Model with parameter fields, optional parameter and tuple of parameters."""
struct Model{W <: AbstractVector{<:Real}, R <: Real, C}
    weights::W
    rate::R
    cached::Union{Nothing, C}
    pair::Tuple{R, C}
    kind::Type{C}
    Model(weights::W, rate::R) where {W <: AbstractVector{<:Real}, R <: Real} = new{W, R, Float64}(weights, rate, nothing, (rate, 0.0), Float64)
end

"""Colors of node."""
@enum Color red green

"""Node with leaf fields and field that takes any value on purpose."""
struct Node
    name::Symbol
    parent::Nothing
    missing_mark::Missing
    payload::Any
    unit::Type{Float64}
    element::Type
    number::Type{<:Number}
    tag::Some{Symbol}
    size::Val{3}
    link::typeof(sin)
    flag::Bool
    color::Color
    rate::Float64
end

end
