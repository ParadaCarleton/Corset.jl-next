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

"""Ranked leaf: repair opens alias and adds method that builds old type."""
const Ranked = @NamedTuple{leaf::Leaf, rank::Int}

"""Ranked `leaf` at first rank: call of alias builds value of alias type."""
first_rank(leaf::Leaf)::Ranked = Ranked((leaf, 1))

"""Leaves in order: repair opens alias, so vectors of grown leaves pass its annotations."""
const Leaves = Vector{Leaf}

"""No leaves, built at load: method for old type must follow `Leaves`, though `Foliage` comes first by name."""
const NO_LEAVES = Leaves()

"""Alias of same type as `Leaves`: both share one method that builds old type."""
const Foliage = Vector{Leaf}

"""No leaves: call of opened alias builds old type."""
no_leaves()::Leaves = Leaves()

"""No foliage: call of alias through value builds old type too."""
function no_foliage()::Foliage
    build = Foliage
    return build()
end

"""`values` as leaves: return conversion to opened alias calls its method."""
as_leaves(values::AbstractVector)::Leaves = values

"""Count of `leaves`: argument takes vector of grown leaves."""
leaf_count(leaves::Leaves)::Int = length(leaves)

"""Shelves of leaves: `LooseShelves` opens to same type, so neither alias gains method for old type."""
const Shelves = Vector{Vector{Leaf}}

"""Shelves of leaf vectors of any leaf type."""
const LooseShelves = Vector{Vector{<:Leaf}}

"""Count of `shelves`: argument takes shelves of grown leaves."""
shelf_count(shelves::Shelves)::Int = length(shelves)

"""Parcel of one item."""
struct Parcel{T}
    item::T
end

export LeafParcel
"""Exported alias: Julia can print `Parcel{Leaf}` by this name, so method that builds old type prints it in full."""
const LeafParcel = Parcel{Leaf}

"""Parcel of `leaf`: call of exported alias builds old type."""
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
