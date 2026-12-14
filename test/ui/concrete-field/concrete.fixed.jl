# ==> src/ConcreteFieldConcrete.jl
# runic: off
"""Package that depends on ConcreteStructs.jl: struct fix writes `@concrete` where macro can take struct."""
module ConcreteFieldConcrete

using ConcreteStructs: @concrete
"""Model with concrete number and container fields, flag and untyped field: fix marks it `@concrete`."""
@concrete struct Model
    rate <: Number
    weights <: AbstractVector{<:Number}
    flag::Bool
    label
end

"""Mutable struct with field of own parameter: parameter stays whole field type, so macro takes it."""
@concrete mutable struct Counter{T}
    start::T
    count <: Number
end

"""Clock with documented inner constructor: new parameter breaks its `new` call, so fix is manual."""
struct Clock
    rate::Float64
    """Clock that checks `rate`."""
    Clock(rate::Real) = rate > 0 ? new(rate) : error("rate must be positive")
end

"""Options under `Base.@kwdef`: macro call holds struct, so fix spells parameters."""
Base.@kwdef struct Options{D <: Number}
    depth::D = 1
end

end
