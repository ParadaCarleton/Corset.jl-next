# ==> src/AbstractElementExact.jl
#! format: off
"""Package whose own code takes some containers by exact type."""
module AbstractElementExact

export tripled, total, initials, first_initial, flags, is_flags, Basket, basket, sizes, count_sizes, tally

"""List that `total` takes by exact type: fix stays manual."""
tripled(values::Vector{Int})::Vector{Real} = Real[3value for value in values]

"""Argument takes `Vector{Real}` only."""
total(scores::Vector{Real})::Real = sum(scores; init=0)

"""List that `first_initial` asserts by exact type: fix stays manual."""
initials(names::Vector{String})::Vector{AbstractString} = AbstractString[first(name, 1) for name in names]

"""Assertion names exact type."""
first_initial(names::Vector{String})::String = String(first(initials(names)::Vector{AbstractString}))

"""Set that `is_flags` tests by exact type: fix stays manual."""
flags(values::Vector{Int})::Set{Integer} = Set{Integer}(value for value in values if value > 0)

"""Test names exact type."""
is_flags(found)::Bool = found isa Set{Integer}

"""Field holds exact type."""
struct Basket
    prices::Vector{Number}
end

"""Field converts narrower list back: fix stays manual."""
basket(prices::Vector{Float64})::Basket = Basket(Number[price for price in prices])

"""Argument of `count_sizes` takes each element type, so fix applies."""
sizes(names::Vector{String})::Dict{String, <:Integer} = Dict(name => length(name) for name in names)

"""Open argument type."""
count_sizes(found::Dict{String, <:Integer})::Int = length(found)

"""Other caller can give each element type, and `is_flags` takes one: fix stays manual."""
tally(values::AbstractVector{<:Integer})::Set{Integer} = Set{Integer}(value for value in values if value > 0)

end
