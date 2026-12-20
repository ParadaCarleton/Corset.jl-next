#! format: off
"""Package that marks no elements with empty collections."""
module OptionalCollectionNegative

export Order, tags, pick

"""Order with tags, optional label and optional parent."""
struct Order
    tags::Vector{String}
    label::Union{Nothing, String}
    parent::Union{Nothing, Ref{Order}}
    choice::Union{Nothing, Int, Vector{Int}}
    slots::Vector{Union{Nothing, Vector{Int}}}
end

"""Tags of `order`; empty when it has none."""
tags(order::Order)::Vector{String} = order.tags

"""First of `values`, or `missing` when `values` is missing."""
pick(values::Union{Missing, Vector{Int}})::Union{Missing, Int} = ismissing(values) ? missing : first(values)

"""Length of `values`; union under `where` passes."""
function size_of(values::Union{Nothing, V})::Int where {V <: AbstractVector}
    return isnothing(values) ? 0 : length(values)
end

"""Byte span of `name` in `text`; range holds position, so `nothing` is no empty collection."""
span_of(text::String, name::String)::Union{Nothing, UnitRange{Int}} = findfirst(name, text)

"""Text of `name`: `nothing` beside string is no collection."""
label_text(name::Union{Nothing, String})::String = something(name, "")

end
