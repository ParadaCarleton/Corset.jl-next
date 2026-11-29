# Sort orders that compute each key once: `sort!(items; by = key)` runs `key` at every comparison.

"""
`items` sorted by `key`, each key computed once; equal keys keep input order. `repr` of place allocates on each call.
Type parameter `F` makes Julia specialize on `key`, so key vector is concrete: abstract one leaves `sortperm` open
to invalidation.
"""
function text_order(items::AbstractVector{T}, key::F)::Vector{T} where {T, F <: Function}
    return items[sortperm(map(key, items))]
end

"""
`items` sorted by `key`, then by `tie` among items with equal key. Key runs once per item, and `tie` once per item that
shares its key: printed signature is costly `tie`, since printing type searches loaded modules for alias. Shared keys
take key and tie order first, so ties of different keys never compare; stable sort by key keeps it. Key and tie vectors stay concrete, as in `text_order`.
"""
function tie_order(items::AbstractVector{T}, key::F, tie::G)::Vector{T} where {T, F <: Function, G <: Function}
    keys = [key(item) for item in items]
    counts = Dict{eltype(keys), Int}()
    for item_key in keys
        counts[item_key] = get(counts, item_key, 0) + 1
    end
    shared = findall(item_key -> counts[item_key] > 1, keys)
    order = collect(eachindex(items))
    order[shared] = shared[sortperm([(keys[index], tie(items[index])) for index in shared])]
    return items[order[sortperm(keys[order])]]
end
