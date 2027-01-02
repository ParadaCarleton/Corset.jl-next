# ==> src/OverspecifiedTypePositive.jl
#! format: off
"""Package whose functions annotate narrower types than their code needs."""
module OverspecifiedTypePositive

export scale, encode, total, middle, weighted, present, rows, absolute, Point, power, code, rounded, forwarded, halve, third, quarter, doubled
public counted, sizes, members, mean

"""Scaled copy of values."""
scale(values::AbstractVector{<:Real}, factor::Real) = values .* factor

"""Bytes, characters, text and C integers widen too; `Bool` flag passes."""
encode(flag::Bool, byte::Integer, letter::AbstractChar, text::AbstractString, code::Integer) = (flag, byte, letter, text, code)

"""Sum of counts."""
total(counts::AbstractDict{<:AbstractString, <:Integer}) = sum(values(counts))

"""Midpoint of two integers."""
middle(low::Integer, high::Real) = (low + high) / 2

"""Half sum of pair, times weight."""
weighted(pair::Tuple{Real, Real}; weight::Real = 1.0f0) = weight * sum(pair) / 2

"""Whether value is present."""
present(value::Union{Nothing, Real}) = value !== nothing

"""Row count of grid."""
rows(grid::AbstractMatrix{<:Real}) = size(grid, 1)

"""Largest of values; fix opens abstract parameter too, so `invariant-parameter` has nothing left to fix."""
largest(values::AbstractVector{<:Real}) = maximum(values)

"""Vector of exactly `Real` through alias: `invariant-parameter` reads no alias, so this rule reports it."""
const ExactReals = AbstractVector{Real}

"""Wide form of `ExactReals` for argument annotations."""
const AbstractExactReals = AbstractVector{<:Real}

"""First of values."""
first_real(values::AbstractExactReals) = first(values)

"""Sum of absolute values."""
absolute(values::AbstractVector{<:Real}) = sum(abs, values)

"""Count plus start; two methods, one report per annotation."""
counted(items::AbstractVector{<:Integer}, start::Integer = 0) = start + length(items)

"""Point in plane; inner constructor takes only `Float64`."""
struct Point
    x::Float64
    y::Float64
    Point(x::Real, y::Real) = new(x, y)
end

"""Member count of vector or set."""
members(collection::Union{AbstractSet, AbstractVector}) = length(collection)

"""Mean of values with float elements."""
mean(values::AbstractVector{<:Real}) = sum(values) / length(values)

"""Power of base; widened method would overlap `Integer` method, so call `power(2, 3)` becomes ambiguous."""
power(base::Float64, exponent::Int) = base^exponent
power(base::Integer, exponent) = base^exponent

"""Codes of byte and word; both widen to `Integer`, so later method would replace earlier one."""
code(value::Int8) = 1
code(value::Int) = 2

"""Rounded value; widened `Float64` method nests `Integer` method, so dispatch keeps both."""
rounded(value::Real) = round(Int, value)
rounded(value::Integer) = value

"""Length of values; private helper takes only `Vector{Float64}`, so public function does too."""
forwarded(values) = forwarded_length(values)
forwarded_length(values::AbstractVector{<:Real}) = length(values)

"""Private helper."""
helper(x::Real) = 2x

"""Private struct; its constructor takes only `Float64`."""
struct Hidden
    value::Float64
    Hidden(value::Real) = new(value)
end

"""Lengths of named groups."""
sizes(groups::AbstractDict{Symbol, <:AbstractVector{<:Real}}) = Dict(name => length(group) for (name, group) in groups)

"""Half of float, else zero; widened private `halved` would change `applicable` answer, so fix is manual."""
halve(x) = Base.applicable(halved, x) ? halved(x) : 0
halved(x::Float64) = x / 2

"""Third of float, else zero; widened private `thirded` would throw no `MethodError` to catch, so fix is manual."""
function third(x)
    try
        return thirded(x)
    catch error
        error isa MethodError || rethrow()
        return 0
    end
end
thirded(x::Float64) = x / 3

"""Quarter of float, else zero; bare `catch` swallows `MethodError` from private `quartered`, so fix is manual."""
function quarter(x)
    try
        return quartered(x)
    catch
        return 0
    end
end
quartered(x::Float64) = x / 4

"""Callable that scales floats by `factor`."""
struct Scaler
    factor::Real
end
(scaler::Scaler)(x::Float64) = scaler.factor * x
const doubler = Scaler(2)

"""Double of float, else zero; widened call method of `Scaler` would change `applicable` answer, so fix is manual."""
doubled(x) = applicable(doubler, x) ? doubler(x) : 0


"""Count as float; result annotation converts number by value, so `Real` caller fits."""
as_float(count::Real)::Float64 = count

"""Appends one; resized argument widens container, element type stays."""
appended(items::AbstractVector{Float64}) = push!(items, 1.0)

"""Appends one through bounded element type: argument type is `UnionAll`, widened as whole."""
appended_bound(items::AbstractVector{<:Float64}) = push!(items, 1.0)

"""Appends zero to each row; rows and outer container widen."""
function padded(rows::AbstractVector{<:AbstractVector{<:Real}})
    for row in rows
        push!(row, 0.0)
    end
    return rows
end

"""Tags float vector after append; widened method keeps element type, so it stays apart from integer method."""
tagged(items::AbstractVector{Float64}) = (push!(items, 1.0); :float)
tagged(items::AbstractVector{<:Integer}) = :integer

"""Registers name; inserted dictionary widens."""
register(table::AbstractDict{Symbol, Any}, name::Symbol) = (table[name] = nothing; table)

"""Pushes values through closure that captures resized vector."""
collect_into(items::AbstractVector{Any}, values) = foreach(value -> push!(items, value), values)

"""Forwards resized vector to package function."""
forward_into(items::AbstractVector{Any}) = collect_into(items, (1, 2))

"""Float vector under alias name; both methods widen to same signature, so fixes are manual."""
const FloatValues = Vector{Float64}

"""Wide form of `FloatValues` for argument annotations."""
const AbstractFloatValues = AbstractVector{<:Real}

aliased(values::AbstractFloatValues, factor::Float64) = factor
aliased(values::AbstractVector{Float64}, factor::Int) = factor

"""Shapes values; fixed signature keeps literals, `where` and method variables."""
shaped(cell::Ref{<:Real}, mode::Tuple{Val{:fast}, AbstractMatrix{<:Real}}, pair::Tuple{Real, T}, table::AbstractDict{<:Real, <:Ref{U} where U<:Integer}) where {T} = pair

"""Picks first; both methods widen to `Tuple{Number, Val{2}}`, so fixes are manual."""
picked(pair::Tuple{Real, Val{2}}) = pair[1]
picked(pair::Tuple{Integer, Val{2}}) = pair[1]

"""Zeroes bytes, gives empty integers."""
pick(bytes::Vector{UInt8}) = (fill!(bytes, 0x00); Int[])
"""Empty bytes; with both fixes, first method would take view from this one, so fixes are manual."""
pick(bytes::SubArray{UInt8, 1}) = UInt8[]
"""Stream over bytes that `pick` gives for view."""
read_view() = IOBuffer(pick(view(UInt8[1], :)))

"""Module without `Base` binding: fix cannot name `Base.AbstractVector`, so it is manual."""
baremodule Bare
import Base: Vector, Int, first
"""First item."""
head(items::Vector{Int}) = first(items)
end

TagType = Int
"""Tags pair; signature holds `Int`, which `TagType` names at definition; `Tuple` head rules out `Vararg`."""
tupled(pair::Tuple{Integer, Real}) = :tagged
tupled(pair::Tuple{Signed, Integer}) = :signed

"""Scales count; `factor` fix makes `scaled(1, "x", 1)` ambiguous, so fixes are manual."""
scaled(count::Int, label::String, factor::Float64) = count
scaled(count::Signed, label::String, factor::Int) = count

"""Steps count; `step` and `factor` fixes together make `stepped(1, 0x01, 1)` ambiguous, so both are manual."""
stepped(count::Int, step::Int, factor::Float64) = count
stepped(count::Signed, step::UInt8, factor::Signed) = count

"""First of six; two methods have 12 fixes, too many combinations to check, so each fix is manual."""
sixth(a::Int, b::Int, c::Int, d::Int, e::Int, f::Int) = a
sixth(a::Float64, b::Float64, c::Float64, d::Float64, e::Float64, f::Float64) = a

"""Module whose `Number` names no type: fix names `Core.Number`."""
module NoNumber
const Number = 1
"""First item."""
first_number(items::AbstractVector{<:Real}) = first(items)
"""Keyword count."""
counted(; count::Integer = 1) = count
end

"""Module whose `AbstractVector` names no type: fix names `Base.AbstractVector`."""
module NoVector
const AbstractVector = 1
"""First item."""
first_item(items::Base.AbstractVector{<:Real}) = first(items)
end

"""First item; `where` inside annotation widens too."""
first_of(items::(Union{AbstractSet{T}, AbstractVector{T}} where T)) = first(items)

"""Module that binds `Date` alone: fix names `Dates.AbstractTime` and adds `using Dates: Dates`."""
module Dated
using Dates: Dates
using Dates: Date
"""Day itself."""
day_of(day::Dates.AbstractTime) = day
end

"""Dates whose first statement has opt-out: import goes above opt-out, so opt-out still covers that statement."""
module Marked
using Dates: Dates
# corset: allow overspecified-type -- fixture keeps day count narrow
"""Day count as given."""
count_of(day::Integer) = day
using Dates: Date
"""Empty holder for day."""
holder_of(day::Dates.AbstractTime) = 0
end

"""Sum of named pair; widened `NamedTuple` keeps fields `a` and `b` that body reads."""
pair_sum(pair::NamedTuple{(:a, :b), <:Tuple{Integer, Integer}}) = pair.a + pair.b

"""Mark with labeled subtype; `Mark` lacks field `value` that body reads, so fix keeps `Labeled` and widens parameter."""
abstract type Mark end
"""Labeled value."""
struct Labeled{T} <: Mark
    value::T
end
"""Value of label."""
label_value(labeled::Labeled{<:Real}) = labeled.value

"""Table of string-keyed pairs; widened `Pair{String}` prints as `Pair{<:AbstractString}`, so splat stays valid."""
tabled(pairs::Pair{<:AbstractString}...) = Dict(pairs)

"""Pair of floats as fixed-count vararg; fix widens element type and keeps count."""
paired(xs::Vararg{Real, 2}) = xs

OneFloat = Vararg{Float64, 1}
"""Packs one float into tuple; `OneFloat` is not constant and holds `Vararg`, so fix is manual."""
packed(xs::OneFloat) = xs

"""Line of bytes; `IOBuffer` takes byte vectors alone, so fix keeps element type `UInt8`."""
read_line(bytes::AbstractVector{UInt8}) = readline(IOBuffer(bytes))

"""Buffer of bytes through untyped helper, whose `IOBuffer` call takes byte vectors alone."""
buffered(bytes::AbstractVector{UInt8}) = buffer_of(bytes)
buffer_of(bytes) = IOBuffer(bytes)

"""Greeting through package function that takes `String`: both fixes widen together."""
greeted(name::AbstractString) = greeting(name)
greeting(name::AbstractString) = "hello " * name

"""Framed bytes; keyword body holds `IOBuffer` call, so fix keeps `UInt8`."""
framed(bytes::AbstractVector{UInt8}; width::Integer = 1) = (IOBuffer(bytes), width)

"""Buffer of keyword bytes; keyword body passes them to `IOBuffer`, so fix keeps `UInt8`."""
keyed_buffer(; bytes::AbstractVector{UInt8} = UInt8[]) = IOBuffer(bytes)

"""Bytes as given; widened method returns wider type, so caller `open_bytes` passes."""
pass_bytes(bytes::AbstractVector{<:Integer}) = bytes
"""Stream over bytes; `IOBuffer` would take wider result of widened `pass_bytes` alone."""
open_bytes(bytes::Vector{UInt8}) = IOBuffer(pass_bytes(bytes))
"""Bytes through untyped package function, which returns result of `pass_bytes` alone."""
relay_bytes(bytes) = pass_bytes(bytes)
"""Stream over relayed bytes; wider result of widened `pass_bytes` reaches `IOBuffer` through `relay_bytes`."""
open_relayed(bytes::Vector{UInt8}) = IOBuffer(relay_bytes(bytes))

"""Count down to one; recursive call returns its value alone."""
tally(count::Integer) = count <= 0 ? 1 : tally(count - 1)
"""Bytes with tally; recursive `tally` returns no wider type once fixes apply, so fix widens bytes."""
tallied(bytes::AbstractVector{<:Integer}, count::Integer) = (bytes, tally(count))

"""Stream over bytes."""
relay(bytes) = IOBuffer(bytes)
"""Stream over bytes or over empty integers; second call lacks method, first keeps it, so fix keeps `UInt8`."""
ingest(bytes::AbstractVector{UInt8}, ok::Bool) = ok ? relay(bytes) : relay(Int[])

"""Count as given; `takes_count` tests it with `applicable`, so fix is manual."""
probed_count(count::Int) = count
"""Count through `probed_count`, whose manual fix applies no edit: annotation passes."""
count_through(count::Int) = probed_count(count)
"""Whether `probed_count` takes `x`."""
takes_count(x) = applicable(probed_count, x)

"""Count through `identity` method for `Int`; `invoke` does not check widened argument, so fix is manual."""
forward(count::Int) = invoke(identity, Tuple{Int}, count)

"""Fill with one half; `map!` writes destination, so fix keeps `Float64`."""
paint(dest::AbstractVector{Float64}) = map!(_ -> 0.5, dest, 1:1)

"""Integer, then number."""
joined(a::Integer, b::Number) = a
"""Number, then integer."""
joined(a::Number, b::Integer) = b
"""`Number` lets two integers reach both `joined` methods, which Julia finds ambiguous: annotation passes."""
join_float(x::Float64, y::Integer) = joined(x, y)

"""Length of text."""
text_length(text::AbstractString) = length(text)
"""Length of text, zero on failure; guarded call finds method for each `String`, so both fixes apply."""
length_or_zero(text::AbstractString) = try
    text_length(text)
catch
    0
end

"""Counts by name."""
const Tally = Dict{Symbol, Int}

"""Wide form of `Tally` for argument annotations."""
const AbstractTally = AbstractDict{Symbol, <:Integer}

"""Sum of counts; fix names widened `Tally` through alias `AbstractTally`, which it defines after `Tally`."""
total(counts::AbstractTally) = sum(values(counts))
"""Sum of each tally; widened element takes wide alias too."""
grand_total(groups::AbstractVector{<:AbstractTally}) = sum(total, groups)
"""Adds empty tally; `push!` writes vector, so fix keeps element, and text keeps alias name `Tally`."""
add_tally!(groups::AbstractVector{Tally}) = push!(groups, Tally())

"""Size of text; guarded call in `size_or_zero` can lack method, so fix is manual."""
text_size(text::String) = sizeof(text)
"""Size of value, zero on failure."""
size_or_zero(value) = try
    text_size(value)
catch
    0
end

"""Buffer per label; generator body calls `IOBuffer`, which takes byte vectors alone, so fix keeps `UInt8`."""
buffers(bytes::AbstractVector{UInt8}, labels) = Tuple((label, IOBuffer(bytes)) for label in labels)

"""Label beside count."""
labeled_count(label::AbstractString, count::Integer) = (label, count)
"""Count per label; labels have unknown type, yet each text that found method still finds one, so fix widens."""
labeled_counts(count::Integer, labels) = map(label -> labeled_count(label, count), labels)

"""Label beside buffer."""
labeled_buffer(label::AbstractString, bytes::AbstractVector{UInt8}) = (label, IOBuffer(bytes))
"""Buffer per label through package function that takes `Vector{UInt8}`: both fixes widen together."""
labeled_buffers(bytes::AbstractVector{UInt8}, labels) = map(label -> labeled_buffer(label, bytes), labels)

"""Streams over bytes and integers; second call can lack method already, first keeps it, so fix keeps `UInt8`."""
relay_both(bytes::AbstractVector{UInt8}, items::AbstractVector{<:Integer}) = (relay(bytes), relay(items))

"""Stream over bytes or integers; integers lacked method before fix, bytes keep it, so fix keeps both parameters."""
stream_either(items::Union{AbstractVector{Int}, AbstractVector{UInt8}}) = (IOBuffer(items), true)

"""Size of bytes."""
opened(bytes::Vector{UInt8}) = length(bytes)
"""Stream over other vector."""
opened(bytes::AbstractVector) = IOBuffer(bytes)
"""Opened bytes; wider argument reaches second method of `opened`, whose body takes byte vectors alone."""
open_pair(bytes::AbstractVector{UInt8}) = (opened(bytes), true)

end
