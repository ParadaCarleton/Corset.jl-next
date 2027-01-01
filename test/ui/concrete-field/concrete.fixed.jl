# ==> src/ConcreteFieldConcrete.jl
#! format: off
"""Package that depends on ConcreteStructs.jl: struct fix writes `@concrete` where macro can take struct."""
module ConcreteFieldConcrete

using ConcreteStructs: @concrete
"""Model with concrete number and container fields, flag and untyped field: fix marks it `@concrete`."""
@concrete struct Model
    rate <: Real
    weights <: AbstractVector{<:Real}
    flag::Bool
    label
end

"""Plan with optional fields: struct keeps one type with and without values, and constructor names type of missing value."""
@concrete struct Plan{B <: Real, N <: AbstractVector{<:AbstractString}}
    steps <: Integer
    budget::Union{Nothing, B}
    notes::Union{Nothing, N}
end

function Plan(steps, budget, notes)
    B = isnothing(budget) ? Float64 : typeof(budget)
    N = isnothing(notes) ? Vector{String} : typeof(notes)
    return Plan{B, N}(steps, budget, notes)
end

"""Mutable struct with field of own parameter: parameter stays whole field type, so macro takes it."""
@concrete mutable struct Counter{T}
    start::T
    count <: Integer
end

"""Clock with documented inner constructor: new parameter breaks its `new` call, so fix is manual."""
struct Clock
    rate::Float64
    """Clock that checks `rate`."""
    Clock(rate::Real) = rate > 0 ? new(rate) : error("rate must be positive")
end

"""Options under `Base.@kwdef`: macro call holds struct, so fix spells parameters."""
Base.@kwdef struct Options{D <: Integer}
    depth::D = 1
end

end
