# Methods like those DataStructures.jl, SparseArrays.jl, ChainRulesCore.jl and SparseConnectivityTracer.jl add. Each
# invalidates code that iterates or sizes abstract dict or set, reads its value type, concatenates number and vector, or
# promotes or converts abstract number.
module Invalidator

struct OddDict{K, V} <: AbstractDict{K, V} end
struct OddSet{T} <: AbstractSet{T} end
struct OddZero end
struct OddDual <: Real end

Base.iterate(::Union{Base.KeySet{<:Any, <:OddDict}, Base.ValueIterator{<:OddDict}}, state::Int = 1) = nothing
Base.valtype(::OddDict{K, V}) where {K, V} = V
Base.IteratorSize(::Type{<:OddSet}) = Base.SizeUnknown()
Base._cat(dims, first::Union{Number, AbstractVecOrMat{<:Number}}, rest::Union{Number, AbstractVecOrMat{<:Number}}...) = nothing
Base.vcat(first::Union{Number, AbstractVecOrMat{<:Number}}, rest::Union{Number, AbstractVecOrMat{<:Number}}...) = nothing
Base.promote_rule(::Type{<:Number}, ::Type{OddZero}) = Number
Base.convert(::Type{N}, ::OddDual) where {N <: Real} = nothing

end
