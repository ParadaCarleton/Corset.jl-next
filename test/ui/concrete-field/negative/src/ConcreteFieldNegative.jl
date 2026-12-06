# runic: off
"""Package whose struct fields are type parameters, leaf types, `Any` written out, abstract (other rule), or private."""
module ConcreteFieldNegative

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
    tag::Some{Symbol}
    size::Val{3}
    link::typeof(sin)
    flag::Bool
    color::Color
    rate::Real
end

# corset: private
"""Cache that package code alone builds: concrete fields pass."""
struct Cache
    hits::Int
    keys::Vector{String}
end

# corset: private
module Internals
"""Counter inside private module."""
struct Counter
    count::Int
end
end

end
