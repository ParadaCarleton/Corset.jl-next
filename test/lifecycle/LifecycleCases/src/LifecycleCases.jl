#! format: off
"""Fixture package of `lifecycle` stage: method per allocation kind, event kind, path, fill-loop form and rebind pair."""
module LifecycleCases

# Allocation kinds.
undef_read(n::Int) = (v = Vector{String}(undef, n); v[1] = "a"; length(v[2]))
similar_sum(x::Vector{Float64}) = (a = similar(x); sum(a))
similar_scalar(x::Vector{Float64}) = (a = similar(x, ()); a[] = first(x); sum(a))
filled_constant() = (z = zeros(3); z[1] = 1.0; sum(z))
broadcast_sum(x::Vector{Float64}) = sum(abs.(x))
collected_sum(xs::Vector{Int}) = sum([x^2 for x in xs])
slice_sum(A::Matrix{Float64}, j::Int) = sum(A[:, j])
copied_head(x::Vector{Float64}) = (c = copy(x); c[1] = 0.0; c)
tuple_size() = (t = zeros((2, 3)); sum(t))
mixed_integer_size(x::Float64) = (a = fill(0.0, (Int32(2), UInt8(3))); a[1, 1] = x; sum(a))
filled_matrix(x::Float64) = (a = zeros(2, 2); a[1, 1] = x; a[2] = x; a[1, 2] = x; a[4] = x; sum(a))
written_scalar(x::Float64) = (a = Array{Float64, 0}(undef); a[] = x; sum(a))

# Package call result is no allocation; package method allocates its own.
helper(x::Vector{Float64}) = x .+ 1.0
from_helper(x::Vector{Float64}) = (h = helper(x); sum(h))

# Generated method allocates: blind spot, no array.
@generated generated_sum(x::Vector{Float64}) = :(a = zeros(2); sum(a) + sum(x))

# Event kinds.
shape_only(x::Vector{Float64}) = (a = similar(x); length(a) + size(a, 1))
assigned_only(n::Int) = (a = Vector{String}(undef, n); isassigned(a, 1))
viewed() = (a = zeros(4); view(a, 1:2) .= 1.0; sum(a))
resized() = (a = zeros(0); push!(a, 1.0); a)
stored(x::Vector{Vector{Float64}}) = (a = zeros(2); push!(x, a); nothing)
copied_into(b::Vector{Float64}) = (a = ones(2); copyto!(b, a); nothing)
keyword_sum(x::Vector{Float64}) = sum(abs.(x); init = 0.0)
concatenated(x::Vector{Vector{Float64}}) = (glue = vcat; reduce(glue, map(reverse, x)))
filled_whole() = (a = Vector{Float64}(undef, 3); fill!(a, 0.0); sum(a))
unknown_write(x::Vector{Float64}) = (a = copy(x); sort!(a); a[1])
joined(flag::Bool) = (a = flag ? zeros(2) : ones(2); sum(a))
captured(x::Vector{Float64}) = (a = zeros(2); map(y -> y + a[1], x))
iterated() = (a = ones(2); s = 0.0; for y in a; s += y; end; s)
# Identical allocations on one line stay two arrays.
twins() = (a = Vector{Float64}(undef, 2); b = Vector{Float64}(undef, 2); fill!(a, 1.0); sum(b))

# Package `!` call can write operands after first one.
struct Scale; factor::Float64; end
(scale::Scale)(x::Float64) = scale.factor * x
scaled!(scale::Scale, r::Vector{Float64}, x::Vector{Float64}) = (r .= scale.(x); r)
functor_first(x::Vector{Float64}) = (r = similar(x); scaled!(Scale(2.0), r, x); sum(r))
both_filled!(a::Vector{Float64}, b::Vector{Float64}) = (fill!(a, 1.0); fill!(b, 2.0); nothing)
function second_output()
    a = Vector{Float64}(undef, 2)
    b = Vector{Float64}(undef, 3)
    both_filled!(a, b)
    return sum(b)
end

# Library `!` call writes subject after functors.
struct Add end
(::Add)(x::Float64, y::Float64) = x + y
mapped_functor(x::Vector{Float64}) = (r = similar(x); map!(Scale(2.0), r, x); sum(r))
reduced_functors(x::Vector{Float64}) = (r = zeros(1); Base.mapreducedim!(Scale(2.0), Add(), r, x); sum(r))

# Mutable functor can be written operand: call can write it or operands after it.
mutable struct Tally; count::Int; end
(tally::Tally)(x::Float64) = (tally.count += 1; x)
tallied!(tally::Tally, r::Vector{Float64}, x::Vector{Float64}) = (r .= tally.(x); r)
tallied_first(x::Vector{Float64}) = (r = similar(x); tallied!(Tally(0), r, x); sum(r))
tallied_map(x::Vector{Float64}) = (r = similar(x); map!(Tally(0), r, x); sum(r))
tallied_reduce(x::Vector{Float64}) = (r = zeros(1); Base.mapreducedim!(Tally(0), Add(), r, x); sum(r))

# Prefix writes cover whole array only when source has same extent; array as own source is read first.
prefix_copy(n::Int) = (a = Vector{String}(undef, n); copyto!(a, ["x"]); a)
source_copy(x::Vector{String}) = (a = similar(x); copyto!(a, x); a)
counted_map(x::Vector{String}) = (a = Vector{String}(undef, length(x)); map!(uppercase, a, x); a)
self_map(n::Int) = (a = Vector{String}(undef, n); map!(identity, a, a); a)
self_fill() = (a = Vector{Any}(undef, 2); fill!(a, a); a)
shrunk_copy(x::Vector{String}) = (a = similar(x); pop!(x); copyto!(a, x); a)
sorted(n::Int) = (a = Vector{String}(undef, n); sort!(a); a)
mapped_in_place(n::Int) = (a = Vector{String}(undef, n); map!(uppercase, a); a)

# Paths.
branch_write(flag::Bool) = (a = zeros(2); flag && (a[1] = 1.0); sum(a))
guarded_read(n::Int) = (a = Vector{Float64}(undef, n); n > 0 || throw(ArgumentError("n")); sum(a))
loop_read(n::Int) = (a = zeros(2); s = 0.0; for _ in 1:n; s += sum(a); end; s)

# Fill loops: every element written; runtime test checks `isassigned`.
fill_each(x::Vector{String}) = (a = similar(x); for i in eachindex(a); a[i] = x[i]; end; a)
fill_source(x::AbstractVector{String}) = (a = similar(x); for i in eachindex(x); a[i] = x[i]; end; a)
fill_extent(n::Int) = (a = Vector{String}(undef, n); for i in 1:n; a[i] = string(i); end; a)
fill_counted(x::Vector{String}) = (a = Vector{String}(undef, length(x)); for i in 1:length(a); a[i] = x[i]; end; a)
fill_cartesian(A::Matrix{String}) = (B = similar(A); for i in CartesianIndices(B); B[i] = A[i]; end; B)
shrunk_fill(x::Vector{String}) = (a = similar(x); pop!(x); for i in eachindex(x); a[i] = x[i]; end; a)

# Loops that can skip elements: no fill loop.
partial_fill(n::Int) = (a = Vector{String}(undef, n); for i in 2:n; a[i] = string(i); end; a)
break_fill(x::Vector{String}) = (a = similar(x); for i in eachindex(a); isempty(x[i]) && break; a[i] = x[i]; end; a)
branch_fill(x::Vector{String}) = (a = similar(x); for i in eachindex(a); isempty(x[i]) || (a[i] = x[i]); end; a)

# Rebind pairs: broadcast in loop replaces array allocated before loop.
rebound(x::Vector{Float64}, n::Int) = (y = zeros(length(x)); for _ in 1:n; y = y .+ x; end; y)
scaled(x::Vector{Float64}, n::Int) = (y = copy(x); for _ in 1:n; y = 2 .* y; end; y)
shared(n::Int) = (y = ones(2); kept = Vector{Float64}[]; for _ in 1:n; y = 2 .* y; push!(kept, y); end; kept)

# Field arrays: scratch field, memo, escape, view write, load with name that is no constant, generated method.
struct Work; buffer::Vector{Float64}; size::Int; end
scratch_sum(w::Work, x::Vector{Float64}) = (b = w.buffer; length(b); fill!(b, 0.0); b[1] = 1.0; b .= x; sum(b))
work_size(w::Work) = w.size
(w::Work)() = w.size
scratch_again(w::Work) = (b = getfield(w, 1); copyto!(b, 1:length(b)); b[1] = 2.0; fill!(b, 1.0); sum(b))
struct Memo; cache::Vector{Float64}; end
memo_first(m::Memo) = (c = m.cache; isempty(c) ? 0.0 : c[1])
struct Leaky; leak::Vector{Float64}; end
leaked(l::Leaky) = (b = l.leak; fill!(b, 0.0); b)
struct Viewed; viewed::Vector{Float64}; end
view_filled(v::Viewed) = (b = v.viewed; fill!(view(b, :), 0.0); sum(b))
struct Dynamic; dynamic::Vector{Float64}; end
dynamic_filled(d::Dynamic) = (b = d.dynamic; fill!(b, 0.0); sum(b))
dynamic_load(d::Dynamic, name::Symbol) = getfield(d, name)
struct Staged; staged::Vector{Float64}; end
staged_filled(s::Staged) = (b = s.staged; fill!(b, 0.0); sum(b))
@generated staged_read(s::Staged) = :(sum(s.staged))
struct Resized; resized::Vector{Float64}; end
resized_fill(r::Resized, n::Int) = (b = r.resized; resize!(b, n); fill!(b, 0.0); sum(b))
struct Holder{T}; held::T; end
held_filled(h::Holder{Vector{Float64}}) = (b = h.held; fill!(b, 0.0); sum(b))
held_read(h::Holder) = h.held[1]
mutable struct Strip <: AbstractVector{Float64}; data::Vector{Float64}; len::Int; end
Base.size(s::Strip) = (s.len,)
Base.getindex(s::Strip, i::Int) = s.data[i]
Base.setindex!(s::Strip, x::Float64, i::Int) = (s.data[i] = x; s)
struct Tape; strip::Strip; end
tape_sum(t::Tape) = (s = t.strip; fill!(s, 0.0); sum(s))
struct Bounded{S <: Vector{Float64}, T <: S}; bounded::T; end
bounded_sum(b::Bounded{Vector{Float64}, Vector{Float64}}) = (v = b.bounded; fill!(v, 0.0); sum(v))
abstract type Shape end
struct Square <: Shape; corners::Vector{Float64}; end
struct Circle <: Shape; corners::Vector{Float64}; end
corner_total(s::Shape) = (b = s.corners; fill!(b, 1.0); sum(b))
struct Slots; slots::Vector{String}; end
# Open loads: receiver of several structs (union, abstract field, `Any`).
struct Plate; plate::Vector{Float64}; end
struct Dish; plate::Vector{Float64}; end
plate_fill(p::Plate) = (b = p.plate; fill!(b, 0.0); sum(b))
union_read(p::Plate, d::Dish, flag::Bool) = (flag ? p : d).plate[1]
abstract type Tray end
struct Cup <: Tray; rim::Vector{Float64}; end
cup_fill(c::Cup) = (b = c.rim; fill!(b, 0.0); sum(b))
struct Rack; tray::Tray; end
rack_read(r::Rack) = r.tray.rim[1]
struct Pot; lid::Vector{Float64}; end
pot_fill(p::Pot) = (b = p.lid; fill!(b, 0.0); sum(b))
any_read(x::Any) = x.lid[1]
struct Pan; pan::Vector{Float64}; end
pan_fill(p::Pan) = (b = p.pan; fill!(b, 0.0); sum(b))
union_fill(p::Pan, c::Cup, flag::Bool) = (b = (flag ? p : c).pan; fill!(b, 1.0); sum(b))
abstract type Dial end
struct Knob <: Dial; knob::Vector{Float64}; end
Base.getproperty(k::Knob, name::Symbol) = getfield(k, name)
knob_fill(k::Knob) = (b = getfield(k, :knob); fill!(b, 0.0); sum(b))
struct Gauge <: Dial; gauge::Vector{Float64}; end
gauge_fill(g::Gauge) = (b = g.gauge; fill!(b, 0.0); sum(b))
struct Panel; dial::Dial; end
panel_fill(p::Panel) = (b = p.dial.knob; fill!(b, 0.0); sum(b))
slots_seen(s::Slots) = (b = s.slots; seen = isassigned(b, 1); fill!(b, ""); seen)

end
