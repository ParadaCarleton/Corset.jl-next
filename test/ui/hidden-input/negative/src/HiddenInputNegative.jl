#! format: off
module HiddenInputNegative

using Random: Random, AbstractRNG

# Nothing writes table: it stays constant.
const WEIGHTS = [0.5, 0.25, 0.25]
weight(index::Int) = WEIGHTS[index]

# Caller passes RNG; convenience method names default RNG.
jitter(rng::AbstractRNG, x::Float64) = x + randn(rng)
jitter(x::Float64) = jitter(Random.default_rng(), x)

# Convenience caller passes default RNG through argument.
shuffled!(rng::AbstractRNG, items::Vector{Int}) = Random.shuffle!(rng, items)
shuffled!(items::Vector{Int}) = shuffled!(Random.default_rng(), items)

# Method of same function takes RNG first, so caller can pass one.
struct Die
    sides::Int
end
roll(rng::AbstractRNG, die::Die) = rand(rng, 1:die.sides)
roll(die::Die) = rand(1:die.sides)

# Writer reads its own state: `!` tells caller.
const COUNT = Ref(0)
bump!() = (COUNT[] += 1; COUNT[])

# `__init__` sets state once, at load.
const WORKERS = Ref(1)
__init__() = (WORKERS[] = Threads.nthreads(); nothing)
workers() = WORKERS[]

# Cache read: caller cannot see it.
const SQUARES = Dict{Int, Int}()
square(n::Int) = get!(() -> n^2, SQUARES, n)

# Writer changes other field: field reader sees constant state.
const DATA = (stable = Ref(1), changing = Ref(1))
bump_changing!() = (DATA.changing[] += 1; nothing)
stable() = DATA.stable[]

# Tuple positions settle cells: writer of first cell leaves second cell reader alone.
const PAIR = (Ref(1), Ref(2))
set_first!(x::Int) = (PAIR[1][] = x; nothing)
second_of_pair() = PAIR[2][]

# Binding is not constant but holds cell no method writes.
const QUIET = Ref(0)
current_quiet::Base.RefValue{Int} = QUIET
quiet_now() = current_quiet[]

# Write to binding can rebind it, so it names no object; equal number in other cell is no shared object.
level_count::Int = 0
set_level_count!(count::Int) = (global level_count = count; nothing)
const ZERO_CELL = Ref(0)
zero_cell() = ZERO_CELL[]

# Trailing optional RNG: caller can pass one.
tail_draw(x::Float64, rng::AbstractRNG = Random.default_rng()) = x + randn(rng)

# Keyword RNG: caller can pass one.
keyword_draw(n::Int; rng::AbstractRNG = Random.default_rng()) = rand(rng, n)
scaled_draw(n::Int; scale::Float64 = 1.0, rng::AbstractRNG = Random.default_rng()) = scale * rand(rng, n)

# Forwarder passes default RNG to own function: caller makes same call with own RNG, though each RNG method covers part.
abstract type Coin end
struct Fair <: Coin end
struct Bent <: Coin end
spin(rng::AbstractRNG, ::Fair) = rand(rng, Bool)
spin(rng::AbstractRNG, ::Bent) = rand(rng) < 0.9
spin(coin::Coin) = spin(Random.default_rng(), coin)

# Vararg passes as one tuple: caller writes `whole(rng, dims)`.
whole(rng::AbstractRNG, dims::Tuple{Vararg{Int}}) = rand(rng, dims)
whole(dims::Int...) = whole(Random.default_rng(), dims)

# Wrapper reorders arguments: caller writes `swap(rng, coin, count)`.
swap(rng::AbstractRNG, ::Fair, count::Int) = rand(rng, count)
swap(rng::AbstractRNG, ::Bent, count::Int) = rand(rng, count) .< 0.9
swap(count::Int, coin::Coin) = swap(Random.default_rng(), coin, count)

# Limitation: draw through splatted call gives no finding, so splat cases without other draw stay clean without rule.
# Count of `dims` sets position of default RNG, which caller cannot match to RNG argument: wanted finding.
stretch(count::Int, rng::AbstractRNG) = rand(rng, count)
stretch(dims::Int...) = stretch(dims..., Random.default_rng())

# Splat of `Vector` passes any count of values after RNG: caller writes `scatter(rng, values...)`.
scatter(rng::AbstractRNG, values::Int...) = rand(rng, values)
scatter(values::Vector{Int}) = scatter(Random.default_rng(), values...)
# Rule runs no `eltype` of package iterator, which throws here: caller writes `hop(rng, steps...)`.
struct Steps end
Base.iterate(::Steps, state::Int = 1) = state > 3 ? nothing : (state, state + 1)
Base.eltype(::Type{Steps}) = error("element type of `Steps` is unknown")
Base.IteratorSize(::Type{Steps}) = Base.SizeUnknown()
hop(rng::AbstractRNG, values::Int...) = rand(rng, values)
hop(steps::Steps) = hop(Random.default_rng(), steps...)

# Splat before other argument widens to any count of `Int`: caller writes `tile(rng, dims..., count)`.
tile(rng::AbstractRNG, values::Int...) = rand(rng, values)
tile(dims::Dims, count::Int) = tile(Random.default_rng(), dims..., count)

# Splat of value body computes: caller writes `rows(rng, size(grid)...)`.
rows(rng::AbstractRNG, height::Int, width::Int) = rand(rng, 1:height, width)
rows(grid::Matrix{Int}) = rows(Random.default_rng(), size(grid)...)

# Tuple that body builds: caller writes `framed(x, (0, 1), rng)`.
framed(x::Int, bounds::Tuple{Int, Int}, rng::AbstractRNG) = clamp(x + rand(rng, -1:1), bounds...)
framed(x::Int) = framed(x, (0, 1), Random.default_rng())

# Default RNG at two places that each take any RNG: caller writes `twice(rng, rng)`.
twice(rng::AbstractRNG, other::AbstractRNG) = rand(rng) + rand(other)
twice() = twice(Random.default_rng(), Random.default_rng())

# Splat of constant tuple computes arguments, as default value does: caller writes `sized(rng, 2, 3, label)`.
const SIZES = (2, 3)
sized(rng::AbstractRNG, rows::Int, columns::Int, label::String) = rand(rng, rows:columns) * length(label)
sized(label::String) = sized(Random.default_rng(), SIZES..., label)

# Splat after RNG keeps RNG first: caller writes `tint(rng, shade, dims...)`.
abstract type Shade end
tint(rng::AbstractRNG, ::Shade, count::Int, more::Int...) = rand(rng, count, more...)
tint(shade::Shade, dims::Int...) = tint(Random.default_rng(), shade, dims...)
tint(shade::Shade, dims::Dims) = tint(Random.default_rng(), shade, dims...)

# Draw in argument beside splat of vararg: caller writes `strew(rng, rand(rng, Bool), dims...)`.
strew(rng::AbstractRNG, flip::Bool, dims::Int...) = flip ? rand(rng, dims...) : zeros(dims...)
strew(dims::Int...) = strew(Random.default_rng(), rand(Bool), dims...)

# Draw in argument after splat of tuple: caller writes `speckle(rng, dims..., rand(rng, 1:6))`.
speckle(rng::AbstractRNG, values::Int...) = rand(rng, values)
speckle(dims::Dims) = speckle(Random.default_rng(), dims..., rand(1:6))

# Draw in argument before splat of constant tuple and of value body computes: caller writes `cast(rng, rand(rng, Bool), 4, 6, size(grid)...)`.
const FACES = (4, 6)
cast(rng::AbstractRNG, flip::Bool, values::Int...) = flip ? rand(rng, values) : first(values)
cast(grid::Matrix{Int}) = cast(Random.default_rng(), rand(Bool), FACES..., size(grid)...)

# Sibling draws through open call on its RNG argument.
struct Mix
    means::Vector{Float64}
end
draw(rng::AbstractRNG, mix::Mix) = mix.means[1] + randn(rng)
draw(mix::Mix) = mix.means[1] + randn()

# Default positional arguments define one method per arity: caller of `spread(values)` can call `spread(values, 2.0, rng)`.
pick(::Nothing, values::Vector{Float64}) = rand(values)
pick(rng::AbstractRNG, values::Vector{Float64}) = rand(rng, values)
spread(values::Vector{Float64}, scale::Float64 = 2.0^3, rng::Union{AbstractRNG, Nothing} = nothing) = scale * pick(rng, values)
# Keywords keep shorter methods calling own function: `sample(values)` calls `sample(values, nothing)`.
sample(values::Vector{Float64}, rng::Union{AbstractRNG, Nothing} = nothing; scale::Float64 = 1.0) = scale * pick(rng, values)
# Default value may call `default_rng()`: caller of `reordered(values)` can pass own RNG.
reordered(values::Vector{Float64}, rng::AbstractRNG = Random.default_rng()) = Random.shuffle(rng, values)
# Default value that draws runs only when caller passes no RNG: `nudge(x, shift, rng)` replaces draw.
nudge(x::Float64, shift::Float64 = rand(), rng::Union{AbstractRNG, Nothing} = nothing) = x + shift

# Limitation: draw inside closure, as body of comprehension, gives enclosing method no finding.
jittered(points::Vector{Float64}) = [jitter(point) for point in points]

# Limitation: draw inside task body gives no finding, so task cases stay clean without rule. Wanted findings: task
# derives its RNG from caller RNG, reseed after draw comes too late, and `seed!()` takes system entropy.
spawned() = fetch(Threads.@spawn rand())
late_seed(seed::Int) = fetch(Threads.@spawn (drawn = rand(); Random.seed!(seed); drawn))
entropy_seed() = fetch(Threads.@spawn (Random.seed!(); rand()))

# Task body reseeds before each draw on every path: draws follow its own seed.
seeded_task(seed::Int) = fetch(Threads.@spawn (Random.seed!(seed); rand()))

# Helper reseeds RNG it gets, both branches reseed, and `@threads` body reseeds per thread.
reseed!(rng::AbstractRNG, seed::Int) = (Random.seed!(rng, seed); nothing)
helper_task(seed::Int) = fetch(Threads.@spawn (reseed!(Random.default_rng(), seed); rand()))
branch_task(flag::Bool) = fetch(Threads.@spawn (flag ? Random.seed!(1) : Random.seed!(2); rand()))
function threaded_draws(seed::Int)::Vector{Float64}
    drawn = zeros(Threads.nthreads())
    Threads.@threads for thread in 1:Threads.nthreads()
        Random.seed!(seed + thread)
        drawn[thread] = rand()
    end
    return drawn
end

end
