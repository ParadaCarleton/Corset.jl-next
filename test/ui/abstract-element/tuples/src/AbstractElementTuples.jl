#! format: off
"""Package that builds containers of tuples whose members share type."""
module AbstractElementTuples

export corners, sides, spans, origin, cells, blanks, voids

"""Pair of `x` and its double, in list: `NTuple` names member type once."""
corners(x::Float64)::Vector{NTuple{2, Float64}} = NTuple{2, Real}[(x, 2x)]

"""Same list, with type of each member."""
sides(x::Float64)::Vector{Tuple{Float64, Float64}} = Tuple{Real, Real}[(x, 2x)]

"""Same list, whose element type gives no length."""
spans(x::Float64)::Vector{Tuple{Float64, Float64}} = Tuple{Vararg{Float64}}[(x, 2x)]

"""Concrete member type passes."""
origin()::Vector{NTuple{2, Int}} = NTuple{2, Int}[(0, 0)]

"""`Any` written out passes, as in `Tuple{Any, Int}`."""
cells()::Vector{NTuple{2, Any}} = NTuple{2, Any}[(1, "a")]

"""`NTuple` without members is `Tuple{}`."""
blanks()::Vector{Tuple{}} = NTuple{0, Real}[()]

"""`Vararg` of length zero names no member."""
voids()::Vector{Tuple{}} = Tuple{Vararg{Real, 0}}[()]

end
