#! format: off
"""Package that builds containers of abstract element types."""
module AbstractElementPositive

export scores, groups, counts, buffer, grid, bounded, maybe, pair, positives, halves, extended, exposed, mixed, halves_above, labels, names_of, assorted, logged, watched, reset, thirds, sixths, chosen, counted, named, tally, Sample, halves_over, halves_of, halves_in, halves_by, samples, running, column_of, negated, weights

"""Scores of `results` as `Real`."""
scores(results::Vector{Float64})::Vector{Real} = Real[result for result in results]

"""Groups by name, with abstract values."""
groups()::Dict{String, AbstractVector{Int}} = Dict{String, AbstractVector{Int}}()

"""Counts of mixed number types."""
counts()::Set{Number} = Set{Number}()

"""Buffer like `data`, with abstract elements."""
buffer(data::Vector{Int})::Vector{Integer} = similar(data, Integer)

"""Grid of partial array type."""
grid()::Vector{Array{Int}} = Array{Int}[]

"""Bounded element type."""
bounded()::Vector{Vector{<:Real}} = Vector{<:Real}[]

"""Union with abstract member."""
maybe()::Vector{Union{Nothing, Number}} = Union{Nothing, Number}[nothing, 1]

"""Buffer like `data` through qualified `Base.similar`."""
scaled(data::Vector{Int})::Vector{Integer} = Base.similar(data, Integer)

"""Values pair, typed by values."""
pair(x::Float64)::Vector{Float64} = Real[x, 2x]

"""Count of positive values, from list kept in method."""
function positives(values::Vector{Int})::Int
    kept = Integer[value for value in values if value > 0]
    return length(kept)
end

"""Count of positive values: other callers can give other argument types."""
function tally(values::AbstractVector{<:Integer})::Int
    kept = Integer[value for value in values if value > 0]
    return length(kept)
end

"""Halves of `keys`, by key."""
halves(keys::Vector{Int})::Dict{Int, Float64} = Dict{Int, Real}(key => key / 2 for key in keys)

"""Count of values and one more: write stores element type values give."""
function extended(values::Vector{Int})::Int
    out = Integer[value for value in values]
    push!(out, 0)
    return length(out)
end

"""Values pair that callers receive as built: fix narrows their element type."""
exposed(x::Float64) = Real[x, 2x]

"""List whose later write stores other type: fix stays manual."""
function mixed(x::Int)::Vector{Real}
    out = Real[x]
    push!(out, 0.5)
    return out
end

"""Count of halves above one: loop fills list that starts empty."""
function halves_above(values::Vector{Int})::Int
    kept = Real[] # halves
    limit = 1
    for value in values
        # Odd value has no half.
        half = iseven(value) ? value ÷ 2 : nothing
        isnothing(half) && continue
        half > limit || continue
        push!(kept, half)
    end
    return length(kept)
end

"""Labels of positive values, which callers receive."""
function labels(values::Vector{Int})
    out = AbstractString[]
    for value in values
        value > 0 || continue
        text = string(value)
        size = length(text)
        push!(out, "$text ($size)")
    end
    return out
end

"""Count of distinct names."""
function names_of(pairs::Vector{Pair{String, Int}})::Int
    found = Set{AbstractString}()
    for (name, count) in pairs
        count > 0 && push!(found, name)
    end
    return length(found)
end

"""Loop stores two types: fix stays manual."""
function assorted(values::Vector{Int})::Int
    out = Real[]
    for value in values
        value > 0 || continue
        push!(out, value)
    end
    push!(out, 0.5)
    return length(out)
end

"""Loop prints too: fix stays manual."""
function logged(values::Vector{Int})::Int
    out = Real[]
    for value in values
        println(value)
        push!(out, value)
    end
    return length(out)
end

"""Closure reads list: comprehension would hide partial list from it, so fix stays manual."""
function watched(values::Vector{Int})::Int
    out = Real[]
    seen() = length(out)
    for value in values
        value > 0 || continue
        push!(out, value)
    end
    return seen()
end

"""List starts anew for each group."""
function reset(groups::Vector{Vector{Int}})::Int
    total = 0
    for group in groups
        kept = Integer[]
        for value in group
            value > 0 && push!(kept, value)
        end
        total += length(kept)
    end
    return total
end

"""Loop fills returned list: result annotation opens together with it."""
function thirds(values::Vector{Int})::Vector{Real}
    found = Real[]
    for value in values
        value > 3 || continue
        push!(found, value / 3)
    end
    return found
end

"""Annotation opens inside union."""
function sixths(values::Vector{Int})::Union{Nothing, Dict{Int, Real}}
    if isempty(values)
        return nothing
    end
    return Dict{Int, Real}(value => value / 6 for value in values)
end

"""Two lists cross one annotation: later round fixes second."""
function chosen(values::Vector{Int}, halve::Bool)::Vector{Real}
    if halve
        return Real[value / 2 for value in values]
    end
    return Real[2value for value in values]
end

"""Early return needs conversion that annotation makes: fix stays manual."""
function counted(values::Vector{Int})::Vector{Real}
    if isempty(values)
        return 1:0
    end
    return Real[value / 5 for value in values]
end

"""Name of list type."""
const Reals = Vector{Real}

"""Annotation spells no element type: fix stays manual."""
named(values::Vector{Int})::Reals = Real[value / 7 for value in values]

"""Halves of values above one: value asserts element type, so empty list keeps it for every caller."""
function halves_over(values::AbstractVector{<:Real})::Vector{Real}
    found = Real[]
    for value in values
        value > 1 || continue
        push!(found, value / 2)
    end
    return found
end

"""Value of comprehension asserts element type too."""
halves_of(values::AbstractVector{<:Real})::Vector{Real} = Real[value / 2 for value in values if value > 1]

"""Value of generator asserts element type too."""
halves_in(values::AbstractVector{<:Real})::Set{Real} = Set{Real}(value / 2 for value in values if value > 1)

"""Empty dict of pairs that inference cannot type is `Dict{Any, Any}`: fix stays manual."""
halves_by(values::AbstractVector{<:Real})::Dict{Int, Real} = Dict{Int, Real}(place => value / 2 for (place, value) in enumerate(values))

"""Running totals: inner loop keeps `total` between iterations, which clauses cannot state, so fix stays manual."""
function running(rows::Vector{Vector{Int}})::Vector{Real}
    found = Real[]
    for row in rows
        total = 0
        for x in row
            total = total + x
            push!(found, total)
        end
    end
    return found
end

"""Comprehension reads `column` from closure, which hides its constant: first fix keeps type, and second stays manual."""
function column_of(rows::Vector{Tuple{Int, String}})::Vector{Real}
    column = 1
    found = Real[]
    for row in rows
        isempty(row[2]) && continue
        push!(found, row[column])
    end
    return found
end

"""Value starts with prefix operator."""
function negated(values::AbstractVector{<:Real})::Vector{Real}
    found = Real[]
    for value in values
        value > 0 || continue
        push!(found, -value)
    end
    return found
end

"""List converts value of caller that Corset chooses, so values give it no type: fix stays manual."""
function weights(values::AbstractVector{<:Real})::Vector{Integer}
    found = Integer[]
    for value in values
        value > 0 || continue
        push!(found, value)
    end
    return found
end

"""Generic struct."""
struct Sample{T}
    value::T
end

"""Assertion of generic struct leaves empty list untyped: fix stays manual."""
samples(values::AbstractVector{<:Real})::Vector{Sample} = Sample[Sample(value) for value in values]

end
