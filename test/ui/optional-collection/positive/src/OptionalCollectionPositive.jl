#! format: off
"""Package that marks no elements with `nothing`."""
module OptionalCollectionPositive

export Order, tags, keep, total

"""Order with optional tags and notes."""
struct Order
    tags::Union{Nothing, Vector{String}}
    notes::Union{Dict{Symbol, String}, Nothing}
end

"""Tags of `order` and `extra`; `nothing` when both lack tags."""
function tags(order::Order, extra::Union{Nothing, Set{String}})::Union{Nothing, Vector{String}}
    isnothing(order.tags) && isnothing(extra) && return nothing
    return vcat(something(order.tags, String[]), collect(something(extra, Set{String}())))
end

"""Lines or none."""
const MaybeLines = Union{Nothing, AbstractVector{String}}

"""Count of kept `lines`."""
keep(lines::MaybeLines)::Int = isnothing(lines) ? 0 : length(lines)

"""Sum of `items`, with default; keyword names optional vector."""
total(scale::Int = 1; items::Union{Nothing, Vector{Int}} = nothing)::Int = isnothing(items) ? 0 : scale * sum(items)

"""Count of kept `lines`, twice: alias reports at first use only."""
keep_twice(lines::MaybeLines)::Int = 2 * keep(lines)

end
