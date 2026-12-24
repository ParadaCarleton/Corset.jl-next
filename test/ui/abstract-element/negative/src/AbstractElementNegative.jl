#! format: off
"""Package that builds containers of concrete element types."""
module AbstractElementNegative

export scores, anything, kinds, optional, typed, nested, indexed, Pair2

"""Scores of `results`."""
scores(results::Vector{Float64})::Vector{Float64} = Float64[result for result in results]

"""Elements with no common type: `Any` passes."""
anything()::Vector{Any} = Any[1, "a"]

"""Type objects: `Type` passes."""
kinds()::Vector{Type} = Type[Int, String]

"""Union of concrete types stores inline."""
optional()::Vector{Union{Nothing, Int}} = Union{Nothing, Int}[nothing, 1]

"""Tuple of concrete unions stores as tagged union."""
const Resource = Tuple{Union{Symbol, Int}, Bool}

"""Resources, none yet."""
resources()::Vector{Resource} = Resource[]

"""Values that each have own type pass: functions, types, exceptions, and unions of them."""
handlers()::Vector{Function} = Function[sin, cos]

"""Failures of tries."""
failures()::Vector{Exception} = Exception[]

"""Callables of package."""
callables()::Vector{Union{Function, Type}} = Union{Function, Type}[sin, Int]

abstract type Handler <: Function end
const HandlerUnion = Union{Function, Handler}

"""Redundant subtype keeps its parent exemption."""
written_handlers()::Vector{HandlerUnion} = Union{Function, Handler}[]
aliased_handlers()::Vector{HandlerUnion} = HandlerUnion[]

const NoValues = Union{}

"""Empty union has no element to box."""
empty_written()::Vector{NoValues} = Union{}[]
empty_aliased()::Vector{NoValues} = NoValues[]

"""Rows with explicit `Any` cell, written out and through alias."""
const Row = Tuple{Any, Int}
rows()::Vector{Row} = Row[]
cells()::Vector{Tuple{Any, Int}} = Tuple{Any, Int}[]

"""Type parameter of method passes."""
function typed(::Type{T}, count::Int)::Vector{T} where {T}
    return Vector{T}(undef, count)
end

"""Type parameter binds in full method, even when default wrapper lacks it."""
function default_type(values::Vector{Number} = Int[]) where {Number}
    return Number[]
end

"""Vector of vectors: each inner vector is concrete type."""
nested()::Dict{String, Vector{Int}} = Dict{String, Vector{Int}}()

"""Indexing passes."""
indexed(values::Vector{Int})::Int = values[1]

"""Index argument whose name also denotes a Base type."""
indexed_argument(Real::Vector{Int})::Int = Real[1]

"""Index a local whose name also denotes a Base type."""
function indexed_local(values::Vector{Int})::Int
    Number = values
    return Number[1]
end

"""Call an argument whose name also denotes a Base function."""
call_local(similar::F, values::Vector{Int}) where {F} = similar(values, Real)

"""Type expression fits signature, outside method body."""
signature_only(values::typeof(Real[]))::Int = length(values)

baremodule LocalAPI
using Base: Int, Real, Vector

"""Return same values in local API."""
similar(values::Vector{Int}, ::Type{Real})::Vector{Int} = values

"""Call local helper with a type argument."""
reuse(values::Vector{Int})::Vector{Int} = similar(values, Real)
end

"""Point with own `getindex` on its type: `Pair2[1, 2]` builds no vector."""
struct Pair2{T}
    first::T
    second::T
end
Base.getindex(::Type{Pair2}, first::Int, second::Int) = Pair2{Int}(first, second)

"""Point built through own `getindex`."""
origin()::Pair2{Int} = Pair2[0, 0]

"""Point built through own `getindex` after splatting indices."""
splat_point(coordinates::Tuple{Int, Int})::Pair2{Int} = Pair2[coordinates...]

end
