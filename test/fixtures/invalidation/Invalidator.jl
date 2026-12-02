# Methods like those DataStructures, SparseArrays, ChainRulesCore, StatsBase, SparseConnectivityTracer, PooledArrays,
# Tables and InlineStrings add: each invalidates code that iterates, sizes, converts, promotes, compares, tails, chops
# or tests suffix of abstract values.
module Invalidator

struct OddDict{K, V} <: AbstractDict{K, V} end
struct OddSet{T} <: AbstractSet{T} end
struct OddVector{T} <: AbstractVector{T} end
struct OddZero end
struct OddDual <: Real end
struct OddStat <: Real end
struct OddPooled{T, R, N} <: AbstractArray{T, N} end
struct OddColumn end
struct OddInline <: AbstractString end

Base.iterate(::Union{Base.KeySet{<:Any, <:OddDict}, Base.ValueIterator{<:OddDict}}, state::Int = 1) = nothing
Base.valtype(::OddDict{K, V}) where {K, V} = V
Base.IteratorSize(::Type{<:OddSet}) = Base.SizeUnknown()
Base._any(f, ::OddVector, ::Colon) = false
Base._all(f, ::OddVector, ::Colon) = true
Base._cat(dims, first::Union{Number, AbstractVecOrMat{<:Number}}, rest::Union{Number, AbstractVecOrMat{<:Number}}...) = nothing
Base.vcat(first::Union{Number, AbstractVecOrMat{<:Number}}, rest::Union{Number, AbstractVecOrMat{<:Number}}...) = nothing
Base.promote_rule(::Type{<:Number}, ::Type{OddZero}) = Number
Base.convert(::Type{N}, ::OddDual) where {N <: Real} = nothing
Base.:(==)(::Tuple{OddDict, Int}, ::Tuple{OddDict, Int}) = false
Base.:*(::Any, zero::OddZero) = zero
Base.tail(zero::OddZero) = zero
Base.isapprox(::Real, ::OddStat; keywords...) = false
Base.convert(::Type{Array{S, N}}, ::OddPooled{T, R, N}) where {S, T, R, N} = nothing
Base.endswith(::OddColumn, ::AbstractString) = false
Base.chop(::OddInline; head::Integer = 0, tail::Integer = 1) = nothing

end
