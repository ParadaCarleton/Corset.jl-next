"""Package that depends on ConcreteStructs.jl: struct fix writes `@concrete` where macro can take struct."""
module ConcreteFieldConcrete

"""Model with concrete number and container fields, flag and untyped field: fix marks it `@concrete`."""
struct Model
    rate::Float64
    weights::Vector{Float64}
    flag::Bool
    label
end

"""Mutable struct with field of own parameter: parameter stays whole field type, so macro takes it."""
mutable struct Counter{T}
    start::T
    count::Int
end

"""Struct whose parameter appears only inside widened field bound: macro constructor needs it written, so fix spells parameters."""
struct Holder{T}
    items::Vector{T}
end

"""Mutable struct with `const` field: macro leaves it out of constructor, so fix spells parameters."""
mutable struct Tagged
    const rate::Float64
    name::String
end

end
