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
count_leaves(leaves::AbstractVector{Leaf}, offset::Integer = 0)::Int = length(leaves) + offset

"""Names of leaves `holders` hold: repair opens `Holder`, which grows with `Leaf`."""
leaf_names(holders::AbstractVector{Holder})::Vector{String} = [holder.leaf.name for holder in holders]

"""Pick of one leaf: code builds it from literal, so repair opens alias to take grown leaves."""
const Pick = @NamedTuple{leaf::Leaf, count::Int}

"""Name of leaf of `pick`: alias argument takes literal with grown leaf."""
pick_name(pick::Pick)::String = pick.leaf.name

"""Ranked leaf. Alias repair opens type and adds forwarding constructor for old type."""
const Ranked = @NamedTuple{leaf::Leaf, rank::Int}

"""Ranked `leaf` at first rank: call of alias builds value of alias type."""
first_rank(leaf::Leaf)::Ranked = Ranked((leaf, 1))

"""Leaves in order. Opened alias accepts vectors of grown leaves."""
const arguments = Vector{Leaf}

"""Empty vector from alias constructor."""
no_leaves()::arguments = arguments()

"""Count of `leaves`, including vectors of grown leaves."""
leaf_count(leaves::arguments)::Int = length(leaves)

"""Parcel with parameterized item type."""
struct Parcel{T}
    item::T
end

export LeafParcel
"""Public alias for parcels of leaves."""
const LeafParcel = Parcel{Leaf}

"""Parcel of `leaf` from public alias constructor."""
parcel(leaf::Leaf)::LeafParcel = LeafParcel(leaf)

"""Weighed leaf: fix widens `Float64` field to `Number` bound, so `Weighed(leaf, 1)` keeps `Int`."""
struct Weighed
    leaf::Leaf
    weight::Float64
end

"""Wrapper with no `convert` between its parameterizations."""
struct Wrapper{T}
    value::T
end

"""Wrapped `leaf`: result annotation cannot convert grown wrapper, so repair opens it."""
wrap(leaf::Leaf)::Wrapper{Leaf} = Wrapper(leaf)

"""`leaves` as vector of leaves: typeassert never converts, so repair opens it."""
asserted(leaves::AbstractVector)::Int = length(leaves::Vector{Leaf})

"""Annotation operator as symbol: quoted `::` has no type child, so repair passes it."""
annotation_operator()::Symbol = :(::)

"""Name of first leaf of `basket`: argument names `Basket` alone, which needs no repair."""
first_name(basket::Basket)::String = first(basket.leaves).name

end
