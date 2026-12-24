#! format: off
# Constructions that share statement: type name alone maps to no node.
function tuple_bound(x::Int)
    left, right = Real[],
    Integer[]
    push!(left, x)
    push!(right, x)
    return length(left) + length(right)
end
same_type(x::Int) = (Real[x], Real[0.5x])
function argument_lines(x::Int)
    return tuple(
        x,
        Real[],
        Dict{Int,Real}(),
        Set{Union{Nothing,Real}}(),
        Vector{Tuple{Int,Real}}(),
    )
end
summed_lengths(xs::AbstractVector; more::AbstractVector) = length(xs) + length(more)
# Keyword argument runs before positional one, and value of assignment before its target.
keyword_first(x::Int) = summed_lengths(Real[]; more=Real[])
function target_last(x::Int)
    lengths = [x, x]
    lengths[1 + length(Real[])] = length(Real[])
    return lengths
end
closure_beside(x::Int) = (Real[], foreach(y -> push!(Real[], y), (x,)))
# `finally` body lowers twice: after `return`, and after throw. Inference drops second one when `try` body cannot throw.
function lowered_once(x::Int)
    try
        return x
    finally
        length(Real[]); length(Integer[])
    end
end
function lowered_twice(x::Int)
    try
        return div(10, x)
    finally
        length(Real[]); length(Integer[])
    end
end
# Statement mapping cannot tell literals of one type apart, and four constructions share two literals.
function lowered_alike(x::Int)
    try
        return div(10, x)
    finally
        length(Real[]); length(Real[])
    end
end
other_names(x::Int) = (Array{Real,1}(), Tuple{Int,Real}[], x)
# Inference drops branch with literal: construction of other branch has no literal in source.
const EMITS = true
macro real_list()
    return :(Real[1])
end
emitted_beside(x::Int) = EMITS ? (@real_list()) : Integer[x]
applied_beside(x::Int) = EMITS ? Core.apply_type(Vector, Real)([1]) : Real[x]
