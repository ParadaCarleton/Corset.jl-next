# ==> src/ConcreteFieldGrowth.jl
# runic: off
"""Package whose struct fix gives `Leaf` type parameters: fix repairs code that names `Leaf` too."""
module ConcreteFieldGrowth

using ConcreteStructs: @concrete
"""Leaf with concrete name: fix gives it parameter."""
@concrete struct Leaf
    name <: AbstractString
end

Leaf(name::Any)::Leaf = Leaf(Base.convert(String, name))

"""Holder of one leaf: field turns abstract once `Leaf` grows, so repair gives it parameter too."""
@concrete struct Holder
    leaf <: Leaf
end

Holder(leaf::Any)::Holder = Holder(Base.convert(Leaf, leaf))

"""Basket of leaves: bound opens `Leaf`."""
@concrete struct Basket
    leaves <: AbstractVector{<:Leaf}
end

Basket(leaves::Any)::Basket = Basket(Base.convert(Vector{Leaf}, leaves))

"""Box whose header bound names `Leaf`: repair opens it."""
struct Box{L <: AbstractVector{<:Leaf}}
    items::L
end

"""Count of `leaves`: repair opens `Leaf`, so vector of grown leaves passes."""
count_leaves(leaves::AbstractVector{<:Leaf}, offset::Integer = 0)::Int = length(leaves) + offset

"""Names of leaves `holders` hold: repair opens `Holder`, which grows with `Leaf`."""
leaf_names(holders::AbstractVector{<:Holder})::Vector{String} = [holder.leaf.name for holder in holders]

"""Pick of one leaf: code builds it from literal, so repair opens alias to take grown leaves."""
const Pick = NamedTuple{(:leaf, :count), <:Tuple{Leaf, Int64}}

(::Type{Pick})(arguments...; keywords...)::Pick = (@NamedTuple{leaf::Leaf, count::Int64})(arguments...; keywords...)

"""Name of leaf of `pick`: alias argument takes literal with grown leaf."""
pick_name(pick::Pick)::String = pick.leaf.name

"""Ranked leaf: repair opens alias and adds method that builds old type."""
const Ranked = NamedTuple{(:leaf, :rank), <:Tuple{Leaf, Int64}}

(::Type{Ranked})(arguments...; keywords...)::Ranked = (@NamedTuple{leaf::Leaf, rank::Int64})(arguments...; keywords...)

"""Ranked `leaf` at first rank: call of alias builds value of alias type."""
first_rank(leaf::Leaf)::Ranked = Ranked((leaf, 1))

"""Leaves in order: repair opens alias, so vectors of grown leaves pass its annotations."""
const Leaves = Vector{<:Leaf}

(::Type{Leaves})(arguments...; keywords...)::Leaves = (Vector{Leaf})(arguments...; keywords...)

"""No leaves, built at load: method for old type must follow `Leaves`, though `Foliage` comes first by name."""
const NO_LEAVES = Leaves()

"""Alias of same type as `Leaves`: both share one method that builds old type."""
const Foliage = Vector{<:Leaf}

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

"""Seed with concrete name: its aliases block repair, so fix is manual."""
struct Seed
    name::String
end

"""Rows of seeds: `LooseRows` opens to same type, and no one method builds both old types."""
const Rows = Vector{Vector{Seed}}

"""Rows of seed vectors of any seed type."""
const LooseRows = Vector{Vector{<:Seed}}

"""Parcel of one item."""
struct Parcel{T}
    item::T
end

export LeafParcel
"""Exported alias: Julia can print `Parcel{Leaf}` by this name, so method that builds old type prints it in full."""
const LeafParcel = Parcel{<:Leaf}

(::Type{LeafParcel})(arguments...; keywords...)::LeafParcel = (Parcel{Leaf})(arguments...; keywords...)

"""Parcel of `leaf`: call of exported alias builds old type."""
parcel(leaf::Leaf)::LeafParcel = LeafParcel(leaf)

"""Weighed leaf: fix widens `Float64` field to `Number` bound, so `Weighed(leaf, 1)` keeps `Int`."""
@concrete struct Weighed
    leaf <: Leaf
    weight <: Number
end

Weighed(leaf::Any, weight::Any)::Weighed = Weighed(Base.convert(Leaf, leaf), Base.convert(Float64, weight))

"""Wrapper with no `convert` between its parameterizations."""
struct Wrapper{T}
    value::T
end

"""Wrapped `leaf`: result annotation cannot convert grown wrapper, so repair opens it."""
wrap(leaf::Leaf)::Wrapper{<:Leaf} = Wrapper(leaf)

"""`leaves` as vector of leaves: typeassert never converts, so repair opens it."""
asserted(leaves::AbstractVector)::Int = length(leaves::Vector{<:Leaf})

"""Annotation operator as symbol: quoted `::` has no type child, so repair passes it."""
annotation_operator()::Symbol = :(::)

"""Name of first leaf of `basket`: argument names `Basket` alone, which needs no repair."""
first_name(basket::Basket)::String = first(basket.leaves).name

end
