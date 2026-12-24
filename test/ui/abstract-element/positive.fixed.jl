# ==> src/AbstractElementPositive.jl
#! format: off
"""Package that builds containers of abstract element types."""
module AbstractElementPositive

export scores, groups, counts, buffer, grid, bounded, maybe, pair, positives, halves, extended, exposed, mixed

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

"""Values pair, typed by values."""
pair(x::Float64)::Vector{Float64} = [x, 2x]

"""Count of positive values, from list kept in method."""
function positives(values::Vector{Int})::Int
    kept = [value for value in values if value > 0]
    return length(kept)
end

"""Halves of `keys`, by key."""
halves(keys::Vector{Int})::Dict{Int, Float64} = Dict(key => key / 2 for key in keys)

"""Count of values and one more: write stores element type values give."""
function extended(values::Vector{Int})::Int
    out = [value for value in values]
    push!(out, 0)
    return length(out)
end

"""Values pair that callers receive as built: fix narrows their element type."""
exposed(x::Float64) = [x, 2x]

"""List whose later write stores other type: fix stays manual."""
function mixed(x::Int)::Vector{Real}
    out = Real[x]
    push!(out, 0.5)
    return out
end

end
