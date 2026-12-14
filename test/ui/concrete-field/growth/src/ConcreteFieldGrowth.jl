# runic: off
"""Package whose struct fix gives `Leaf` type parameters: fix repairs code that names `Leaf` too."""
module ConcreteFieldGrowth

"""Leaf with concrete name: fix gives it parameter."""
struct Leaf
    name::String
end

"""Holder of one leaf: field turns abstract once `Leaf` grows, so repair gives it parameter too."""
struct Holder
    leaf::Leaf
end

"""Basket of leaves: bound opens `Leaf`."""
struct Basket
    leaves::Vector{Leaf}
end

"""Box whose header bound names `Leaf`: repair opens it."""
struct Box{L <: AbstractVector{Leaf}}
    items::L
end

"""Count of `leaves`: repair opens `Leaf`, so vector of grown leaves passes."""
count_leaves(leaves::AbstractVector{Leaf})::Int = length(leaves)

"""Names of leaves `holders` hold: repair opens `Holder`, which grows with `Leaf`."""
leaf_names(holders::AbstractVector{Holder})::Vector{String} = [holder.leaf.name for holder in holders]

"""Pick of one leaf: code builds it from literal, so repair opens alias to take grown leaves."""
const Pick = @NamedTuple{leaf::Leaf, count::Int}

"""Name of leaf of `pick`: alias argument takes literal with grown leaf."""
pick_name(pick::Pick)::String = pick.leaf.name

"""Name of first leaf of `basket`: argument names `Basket` alone, which needs no repair."""
first_name(basket::Basket)::String = first(basket.leaves).name

end
