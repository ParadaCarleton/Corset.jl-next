# ==> src/ConcreteFieldPositive.jl
# runic: off
"""Package whose struct fields have concrete types."""
module ConcreteFieldPositive

"""Model with concrete number, container, string and optional fields."""
struct Model{R2 <: Number, C <: Number, L <: AbstractString, W <: AbstractVector{<:Number}, F <: Union{Nothing, Number}}
    rate::R2
    count::C
    label::L
    weights::W
    fallback::F
end

"""Holder whose container field wraps type parameter; abstract `scale` takes `S`, so field `s` takes `S2`."""
mutable struct Holder{T, I <: AbstractArray{T, 1}, S <: Real, S2 <: AbstractDict{<:AbstractString, <:Number}}
    items::I
    scale::S
    s::S2
end

"""Alias that takes letter `R`, so parameter for `rate` becomes `R2`."""
const R = Symbol

"""Mutable struct with `const` concrete field, and leaf field through alias."""
mutable struct Tagged{R2 <: Number}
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
struct Sample{R2 <: Number, F <: Number}
    var"rate"::R2
    var"1count"::F
end

"""Struct whose `Pair` field has concrete parameters, and field of `DataType`, which widens to `Type`."""
struct Entry{P <: Pair{<:Number, <:AbstractString}, K <: Type}
    pair::P
    kind::K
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

"""Counter with atomic field: fix keeps `@atomic`, which writes no constructor."""
mutable struct Counter{T <: Number}
    @atomic ticks::T
end

end
