#! format: off
"""Package whose annotations name what code needs, or fast paths beside generic methods."""
module OverspecifiedTypeNegative

export scale, norm2, area, reduced, labeled, painted, zero_of, half, bounded, anything, Counter, Geometry, generic

"""Scaled copy of values."""
scale(values::AbstractVector{<:Real}, factor::Real) = values .* factor

"""Euclidean norm; `Vector{Float64}` method is fast path beside generic one."""
norm2(values::AbstractVector) = sqrt(sum(abs2, values))
norm2(values::Vector{Float64}) = sqrt(sum(abs2, values))

"""Area of circle; abstract annotation passes."""
area(radius::AbstractFloat) = pi * radius^2

"""Reduction by `sum`; type with one value passes."""
reduced(::typeof(sum), values::AbstractVector) = sum(values)

"""Name with tag; concrete types without wider type of same shape pass."""
labeled(name::Symbol, tag::Some{Symbol}, parent::Nothing) = name

"""Colors to paint."""
@enum Color red green

"""Painted color; enum and `Bool` pass."""
painted(color::Color, bright::Bool) = color

"""Exact type and value parameters pass."""
zero_of(::Type{Float64}, ::Val{3}) = 0.0

"""Result type, `where` bound, `Any` and tuple of abstract types pass."""
half(x::Real)::Float64 = x / 2
bounded(x::T) where {T <: AbstractFloat} = x
anything(x::Any, pair::Tuple{Real, Real}) = (x, pair)

"""Smallest of values: abstract parameter alone is `invariant-parameter` finding."""
smallest(values::AbstractVector{Real}) = minimum(values)

"""Counter of items."""
struct Counter
    count::Int
end

# Methods of Base functions follow Base signatures.
Base.getindex(counter::Counter, index::Int) = index
Base.iterate(counter::Counter, state::Int = 1) = state > counter.count ? nothing : (state, state + 1)

"""Sum through private helper whose `Vector{Float64}` method is fast path beside generic one."""
generic(values) = generic_sum(values)
generic_sum(values) = sum(values)
generic_sum(values::Vector{Float64}) = sum(values)

"""Methods on Base constructor of Base type follow Base signatures."""
Base.Float64(counter::Counter) = Float64(counter.count)

"""Holder of names."""
struct Names
    names::Vector{Symbol}
end

"""Wraps names; field type `Vector{Symbol}` needs argument type."""
wrap_names(names::Vector{Symbol}) = Names(names)

"""Holder of samples."""
struct Samples
    samples::Vector{Float64}
end

"""Wraps samples; field type `Vector{Float64}` needs argument type, though `Float64` alone widens."""
wrap_samples(samples::Vector{Float64}) = Samples(samples)

"""Names or flag; result annotation converts argument, and `Union` converts no member to `Vector{Symbol}`."""
names_or_flag(names::Union{Vector{Symbol}, Bool})::Union{Vector{Symbol}, Bool} = names

"""Copy of names; `convert` to `Vector{Symbol}` needs argument type."""
copied_names(names::Vector{Symbol}) = convert(Vector{Symbol}, names)

"""Names through `names_or_flag`, whose parameter type needs argument type."""
forwarded_names(names::Vector{Symbol}) = names_or_flag(names)

"""Own `Vector` type; annotation names it, not Base `Vector`."""
module Geometry
export Vector, squared

"""Vector in plane."""
struct Vector
    x::Float64
    y::Float64
end

"""Squared length."""
squared(vector::Vector) = vector.x^2 + vector.y^2
end

"""Shape with concrete subtype; `Shape` lacks field `radius` that body reads, and `Circle` has no parameter to widen."""
abstract type Shape end
"""Circle of radius."""
struct Circle <: Shape
    radius::Float64
end
"""Circumference of circle."""
circumference(circle::Circle) = 2pi * circle.radius
"""Radius of circle, read by field position."""
radius(circle::Circle) = getfield(circle, 1)
"""Radius through callee: `radius` rejects other shapes."""
circle_radius(circle::Circle) = radius(circle)

"""Plane figure whose properties read as zero; field read still needs stored field."""
abstract type Plane end
Base.getproperty(::Plane, ::Symbol) = 0.0
"""Square of side."""
struct Square <: Plane
    side::Float64
end
"""Side of square, read as stored field."""
side(square::Square) = getfield(square, :side)

"""Name of type; `Type` lacks field `name`, so `DataType` passes."""
type_name(type::DataType) = type.name

"""Two floats through alias of `Vararg`: fix has no element type to replace, so it passes."""
const TwoFloats = Vararg{Float64, 2}
paired_alias(xs::TwoFloats) = xs

"""No floats: `Vararg{Float64, 0}` fills no position of signature, so annotation rejects no caller."""
no_floats(xs::Vararg{Float64, 0}) = xs

"""Set bits of integer; `count_ones` takes machine integers alone, so `Number` loses its method and `Int` passes."""
ones_of(value::Int) = count_ones(value)

end
