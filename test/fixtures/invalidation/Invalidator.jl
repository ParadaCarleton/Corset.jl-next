# Methods like those DataStructures, SparseArrays, ChainRulesCore, StatsBase, SparseConnectivityTracer, PooledArrays,
# Tables, InlineStrings, InitialValues, BlockArrays, StaticArrays, Mooncake and Distributed add: each invalidates code
# that iterates, sizes, converts, promotes, compares, tails, chops, serializes or tests suffix of abstract values.
module Invalidator

using Serialization: Serialization

struct OddDict{K,V} <: AbstractDict{K,V} end
struct OddSet{T} <: AbstractSet{T} end
struct OddVector{T} <: AbstractVector{T} end
struct OddZero end
struct OddDual <: Real end
struct OddStat <: Real end
struct OddPooled{T,R,N} <: AbstractArray{T,N} end
struct OddColumn end
struct OddInline <: AbstractString end
struct OddInitial end
struct OddBlock end
struct OddSized{S,T,N,M,A} <: AbstractArray{T,N} end
struct OddInterpreter <: Core.Compiler.AbstractInterpreter end
struct OddPool end

function Base.iterate(
    ::Union{Base.KeySet{<:Any,<:OddDict},Base.ValueIterator{<:OddDict}}, state::Int=1
)
    nothing
end
Base.valtype(::OddDict{K,V}) where {K,V} = V
Base.IteratorSize(::Type{<:OddSet}) = Base.SizeUnknown()
Base._any(f, ::OddVector, ::Colon) = false
Base._all(f, ::OddVector, ::Colon) = true
function Base._cat(
    dims,
    first::Union{Number,AbstractVecOrMat{<:Number}},
    rest::Union{Number,AbstractVecOrMat{<:Number}}...,
)
    nothing
end
function Base.vcat(
    first::Union{Number,AbstractVecOrMat{<:Number}},
    rest::Union{Number,AbstractVecOrMat{<:Number}}...,
)
    nothing
end
Base.promote_rule(::Type{<:Number}, ::Type{OddZero}) = Number
Base.convert(::Type{N}, ::OddDual) where {N<:Real} = nothing
Base.:(==)(::Tuple{OddDict,Int}, ::Tuple{OddDict,Int}) = false
Base.:*(::Any, zero::OddZero) = zero
Base.tail(zero::OddZero) = zero
Base.isapprox(::Real, ::OddStat; keywords...) = false
Base.convert(::Type{Array{S,N}}, ::OddPooled{T,R,N}) where {S,T,R,N} = nothing
Base.endswith(::OddColumn, ::AbstractString) = false
Base.chop(::OddInline; head::Integer=0, tail::Integer=1) = nothing
Base.convert(::Type{T}, ::OddInitial) where {T<:Union{AbstractString,Number}} = nothing
Base.convert(::Type{T}, ::OddBlock) where {T<:Tuple} = nothing
Base.convert(::Type{Array{T,N}}, ::OddSized{S,T,N,N,Array{T,N}}) where {S,T,N} = nothing
Core.Compiler.cache_owner(::OddInterpreter) = nothing
Serialization.serialize(::Serialization.AbstractSerializer, ::OddPool) = nothing

end
