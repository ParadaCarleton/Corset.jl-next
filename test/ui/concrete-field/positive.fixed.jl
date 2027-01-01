# ==> src/ConcreteFieldPositive.jl
#! format: off
"""Package whose struct fields have concrete types."""
module ConcreteFieldPositive

"""Model with concrete number, container, string and optional fields."""
struct Model{R2 <: Real, C <: Integer, L <: AbstractString, W <: AbstractVector{<:Real}, F <: Real}
    rate::R2
    count::C
    label::L
    weights::W
    fallback::Union{Nothing, F}

    function Model(rate::R2, count::C, label::L, weights::W, fallback::Union{Nothing, Real}) where {R2 <: Real, C <: Integer, L <: AbstractString, W <: AbstractVector{<:Real}}
        F = isnothing(fallback) ? Float64 : typeof(fallback)
        return new{R2, C, L, W, F}(rate, count, label, weights, fallback)
    end
end

"""Holder whose container field wraps type parameter; abstract `scale` takes `S`, so field `s` takes `S2`."""
mutable struct Holder{T, I <: AbstractArray{T, 1}, S <: Real, S2 <: AbstractDict{<:AbstractString, <:Integer}}
    items::I
    scale::S
    s::S2
end

"""Alias that takes letter `R`, so parameter for `rate` becomes `R2`."""
const R = Symbol

"""Mutable struct with `const` concrete field, and leaf field through alias."""
mutable struct Tagged{R2 <: Real}
    name::R
    const rate::R2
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
struct Sample{R2 <: Real, F <: Integer}
    var"rate"::R2
    var"1count"::F
end

"""Struct whose `Pair` field has concrete parameters, and field of `DataType`, which widens to `Type`."""
struct Entry{P <: Pair{<:Integer, <:AbstractString}}
    pair::P
    kind::Type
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
struct Limits{U <: Integer, L <: Real}
    strict::Bool
    upper::Union{Nothing, U}
    lower::Union{Nothing, L}

    function Limits(strict, upper::Union{Nothing, Integer}, lower::Union{Nothing, Real})
        U = isnothing(upper) ? Int : typeof(upper)
        L = isnothing(lower) ? Float64 : typeof(lower)
        return new{U, L}(strict, upper, lower)
    end
end

"""Optional field of abstract type: constructor has no concrete type to name for empty field, so parameter holds `Nothing`."""
struct Bounds
    scale::Union{Nothing, Real}
end

"""Height that can be absent."""
const Ceiling = Union{Nothing, Int}

"""Optional field declared through alias: constructor writes type of value out."""
struct Roof{H <: Integer}
    height::Union{Nothing, H}

    function Roof(height::Union{Nothing, Integer})
        H = isnothing(height) ? Int64 : typeof(height)
        return new{H}(height)
    end
end

"""Struct with parameter of its own: parameter of optional field holds `Nothing`."""
struct Window{T, R2 <: Union{Nothing, Integer}}
    left::T
    right::R2
end

"""Field that takes name of new parameter: argument `U` of constructor would hide it, so parameter holds `Nothing`."""
struct Grid{U <: Union{Nothing, Integer}}
    U::Symbol
    upper::U
end

"""Struct on one line leaves no line for constructor, so parameter holds `Nothing`."""
struct Edge{W <: Union{Nothing, Integer}}; weight::W; end

"""Counter with atomic field: fix keeps `@atomic`, which writes no constructor."""
mutable struct Counter{T <: Integer}
    @atomic ticks::T
end

"""Comma ends parameter list: new parameter goes before it."""
struct Panel{
    T,
    (S <: Real), L <: Integer, # size of panel
}
    content::T
    size::S
    layer::L
end

end
