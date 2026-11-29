# Methods like those DataStructures.jl, SparseArrays.jl, ChainRulesCore.jl, StatsBase.jl and SparseConnectivityTracer.jl
# add. Each one invalidates code that iterates, sizes or tests elements of abstract collection, reads its value type,
# concatenates number and vector, compares tuples, or promotes, converts, multiplies, tails or `isapprox` abstract value.
module Invalidator

struct OddDict{K, V} <: AbstractDict{K, V} end
struct OddSet{T} <: AbstractSet{T} end
struct OddVector{T} <: AbstractVector{T} end
struct OddZero end
struct OddDual <: Real end
struct OddStat <: Real end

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

end
