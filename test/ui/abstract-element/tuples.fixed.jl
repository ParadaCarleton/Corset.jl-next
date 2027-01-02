# ==> src/AbstractElementTuples.jl
#! format: off
"""Package that builds containers of tuples whose members share type."""
module AbstractElementTuples

export corners, sides, origin, cells, blanks

"""Pair of `x` and its double, in list: `NTuple` names member type once."""
corners(x::Float64)::Vector{NTuple{2, Float64}} = [(x, 2x)]

"""Same list, with type of each member."""
sides(x::Float64)::Vector{Tuple{Float64, Float64}} = [(x, 2x)]

"""Concrete member type passes."""
origin()::Vector{NTuple{2, Int}} = NTuple{2, Int}[(0, 0)]

"""`Any` written out passes, as in `Tuple{Any, Int}`."""
cells()::Vector{NTuple{2, Any}} = NTuple{2, Any}[(1, "a")]

"""`NTuple` without members is `Tuple{}`."""
blanks()::Vector{Tuple{}} = NTuple{0, Real}[()]

end
