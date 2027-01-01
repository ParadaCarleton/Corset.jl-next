#! format: off
"""Package that depends on ConcreteStructs.jl: struct fix writes `@concrete` where macro can take struct."""
module ConcreteFieldConcrete

"""Model with concrete number and container fields, flag and untyped field: fix marks it `@concrete`."""
struct Model
    rate::Float64
    weights::Vector{Float64}
    flag::Bool
    label
end

"""Plan with optional fields: struct keeps one type with and without values, and constructor names type of missing value."""
struct Plan
    steps::Int
    budget::Union{Nothing, Float64}
    notes::Union{Nothing, Vector{String}}
end

"""Mutable struct with field of own parameter: parameter stays whole field type, so macro takes it."""
mutable struct Counter{T}
    start::T
    count::Int
end

"""Clock with documented inner constructor: new parameter breaks its `new` call, so fix is manual."""
struct Clock
    rate::Float64
    """Clock that checks `rate`."""
    Clock(rate::Real) = rate > 0 ? new(rate) : error("rate must be positive")
end

"""Options under `Base.@kwdef`: macro call holds struct, so fix spells parameters."""
Base.@kwdef struct Options
    depth::Int = 1
end

end
