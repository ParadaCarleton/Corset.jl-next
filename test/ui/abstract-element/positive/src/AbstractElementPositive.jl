#! format: off
"""Package that builds containers of abstract element types."""
module AbstractElementPositive

export scores, groups, counts, buffer, grid, bounded, maybe

"""Scores of `results` as `Real`."""
scores(results::Vector{Float64})::Vector{Real} = Real[result for result in results]

"""Groups by name, with abstract values."""
groups()::Dict{String, AbstractVector{Int}} = Dict{String, AbstractVector{Int}}()

"""Counts of mixed number types."""
counts()::Set{Number} = Set{Number}()

"""Buffer like `data`, with abstract elements."""
buffer(data::Vector{Int})::Vector{Integer} = similar(data, Integer)

"""Grid of partial array type."""
grid()::Vector{Array{Int}} = Array{Int}[]

"""Bounded element type."""
bounded()::Vector{Vector{<:Real}} = Vector{<:Real}[]

"""Union with abstract member."""
maybe()::Vector{Union{Nothing, Number}} = Union{Nothing, Number}[nothing, 1]

"""Buffer like `data` through qualified `Base.similar`."""
scaled(data::Vector{Int})::Vector{Integer} = Base.similar(data, Integer)

end
