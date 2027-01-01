#! format: off
"""Package whose struct fields have concrete types."""
module ConcreteFieldPositive

"""Model with concrete number, container, string and optional fields."""
struct Model
    rate::Float64
    count::Int
    label::String
    weights::Vector{Float64}
    fallback::Union{Nothing, Float64}
end

"""Holder whose container field wraps type parameter; abstract `scale` takes `S`, so field `s` takes `S2`."""
mutable struct Holder{T}
    items::Vector{T}
    scale::Real
    s::Dict{String, Int}
end

"""Alias that takes letter `R`, so parameter for `rate` becomes `R2`."""
const R = Symbol

"""Mutable struct with `const` concrete field, and leaf field through alias."""
mutable struct Tagged
    name::R
    const rate::Float64
end

"""Clock whose inner constructor checks rate: new parameter breaks `new`, so fix is manual."""
struct Clock
    rate::Float64
    Clock(rate) = rate > 0 ? new(rate) : error("rate must be positive")
end

"""Stopwatch whose inner constructor sits in macro call, which can write constructor: fix is manual."""
struct Stopwatch{T}
    start::T
    rate::Float64
    @inline Stopwatch{T}(start, rate) where {T} = new{T}(start, rate)
end

"""Sample whose escaped fields report by name; `var"1count"` gets parameter `F`, since `1` names no parameter."""
struct Sample
    var"rate"::Float64
    var"1count"::Int
end

"""Struct whose `Pair` field has concrete parameters, and field of `DataType`, which widens to `Type`."""
struct Entry
    pair::Pair{Int, String}
    kind::DataType
end

"""Lazy list of users. Later writes replace `nothing` with vector."""
mutable struct Lazy
    users::Union{Nothing, Vector{Int}}
end

"""Users of `lazy`, filled on first call."""
function users!(lazy::Lazy)::Vector{Int}
    isnothing(lazy.users) && (lazy.users = Int[])
    return something(lazy.users)
end

"""Limits with optional fields and flag."""
struct Limits
    strict::Bool
    upper::Union{Nothing, Int}
    lower::Union{Nothing, Float64}
end

"""Optional field of abstract type: constructor has no concrete type to name for empty field, so parameter holds `Nothing`."""
struct Bounds
    scale::Union{Nothing, Real}
end

"""Height that can be absent."""
const Ceiling = Union{Nothing, Int}

"""Optional field declared through alias: constructor writes type of value out."""
struct Roof
    height::Ceiling
end

"""Struct with parameter of its own: parameter of optional field holds `Nothing`."""
struct Window{T}
    left::T
    right::Union{Nothing, Int}
end

"""Field that takes name of new parameter: argument `U` of constructor would hide it, so parameter holds `Nothing`."""
struct Grid
    U::Symbol
    upper::Union{Nothing, Int}
end

"""Struct on one line leaves no line for constructor, so parameter holds `Nothing`."""
struct Edge; weight::Union{Nothing, Int}; end

"""Counter with atomic field: fix keeps `@atomic`, which writes no constructor."""
mutable struct Counter
    @atomic ticks::Int
end

"""Comma ends parameter list: new parameter goes before it."""
struct Panel{
    T,
    (S <: Real), # size of panel
}
    content::T
    size::S
    layer::Int
end

end
