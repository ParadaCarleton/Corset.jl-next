#! format: off
module BangConventionNegative

using Random: Random, AbstractRNG
using Serialization: Serialization, AbstractSerializer, serialize
using PoolCases: PoolCases

# `!` name tells caller.
normalize!(v::Vector{Float64}) = (v ./= sum(v); v)

# Fresh vector: nothing caller sees changes.
normalized(v::Vector{Float64}) = (w = copy(v); w ./= sum(w); w)

# IO write needs no `!`.
report(io::IO, x::Int) = println(io, x)

# RNG advance needs no `!`.
draw(rng::AbstractRNG) = rand(rng)

# Callable argument owns its writes, as for Base `map` and `foreach`.
feed(push_to::Base.Fix1{typeof(push!), Vector{Int}}, x::Int) = (push_to(x); nothing)

# Cache: private global that only `square` touches.
const SQUARES = Dict{Int, Int}()
square(n::Int) = get!(() -> n^2, SQUARES, n)

# Result may hold non-const `Core._parse` of other module, which package code never rebinds: `SQUARES` stays private.
parsed(text::String) = Meta.parse(text)

# One call fills memo and regex state of `normpath`: Corset merges both into one object, which regex result may hold.
# Alias through merge is blind spot, so `LINES` stays private.
const LINES = Base.Lockable(Dict{String, Vector{String}}())
clean_lines(text::String) = lock(memo -> normpath.(get!(() -> String.(split(text, '\n')), memo, text)), LINES)
first_word(text::String) = (clean_lines(text); match(r"\w+", text))

# Private global that two methods touch: `total` returns its contents, never global itself.
const TOTAL = Ref(0)
record(x::Int) = (TOTAL[] += x; nothing)
total() = TOTAL[]

# Result holds `LOG`, but assignment to bits binding `calls` changes no object, so it stays private.
const LOG = Int[]
log_entries() = LOG
global calls::Int = 0
count_call() = (global calls += 1; nothing)

# Dependency writes own private state on first call.
device_gib() = PoolCases.memory() / 2^30

# Base IO function may write its `IO` stream.
mutable struct Sink <: IO
    count::Int
end
Base.write(sink::Sink, byte::UInt8) = (sink.count += 1; 1)

# Name trust lets `lock` write its lock, after callable argument.
mutable struct Gate
    held::Bool
end
Base.lock(f::Function, gate::Gate) = (gate.held = true; f())

# Serializer stream state is IO, also through type with free parameters.
mutable struct Renaming{I <: IO, P <: Union{Nothing, String}} <: AbstractSerializer
    io::I
    counter::Int
    table::IdDict{Any, Any}
    pending_refs::Vector{Int}
    known_object_data::Dict{UInt64, Any}
    version::Int
    from::P
    to::String
end
const Replacing = Renaming{<:IO, String}
Serialization.serialize(s::Replacing, text::String) = invoke(serialize, Tuple{AbstractSerializer, String}, s, replace(text, s.from => s.to))

# `__init__` sets state once, at load.
const WORKERS = Ref(1)
__init__() = (WORKERS[] = Threads.nthreads(); nothing)
workers() = WORKERS[]

# Hook returns `nothing`; method with nothing to change returns argument.
update!(state::Vector{Int}) = nothing
reset!(point::Tuple{Float64}) = point

# `!!` mutates when possible, else returns new value.
grow!!(items::Vector{Int}) = vcat(items, 0)

# Range index copies: sorting copy writes nothing caller sees.
smallest(x::Vector{Float64}, n::Int) = (head = x[1:n]; sort!(head); head)

# Optional RNG is RNG operand: `jitter!` writes fresh array.
jitter!(rng::Union{Nothing, AbstractRNG}, x::Vector{Float64}) = (x .+= 1.0; x)
jittered(rng::Union{Nothing, AbstractRNG}, n::Int) = jitter!(rng, zeros(n))

# `rand!` writes array after sampler, as Distributions orders it.
abstract type Sampler end
Random.rand!(rng::AbstractRNG, s::Sampler, x::AbstractVector{Float64}) = (x .= 1.0; x)
sampled(rng::AbstractRNG, s::Sampler, n::Int) = Random.rand!(rng, s, zeros(n))

# `!` call on immutable operands writes no global state.
struct Device end
launch!(device::Device, n::Int) = n
launched(n::Int) = launch!(Device(), n)

# Macro owns expression it rewrites.
macro strip(expression)
    expression isa Expr && filter!(argument -> !(argument isa LineNumberNode), expression.args)
    return expression
end

# `iterate` reuses its state as buffer: loop owns state.
struct Countdown
    from::Int
end
Base.iterate(countdown::Countdown) = countdown.from < 1 ? nothing : (countdown.from, [countdown.from - 1])
function Base.iterate(::Countdown, state::Vector{Int})
    state[1] < 1 && return nothing
    current = state[1]
    state[1] -= 1
    return (current, state)
end

# Constructor and callable object cannot take `!`.
struct Log
    lines::Vector{String}
end
Log(line::String, lines::Vector{String}) = (push!(lines, line); Log(lines))
(log::Log)(line::String) = (push!(log.lines, line); nothing)

# Scratch field: each method that reads buffer refills it first, and none lets it escape.
struct Smoother
    buffer::Vector{Float64}
end
smoothed(smoother::Smoother, x::Vector{Float64}) = (buffer = smoother.buffer; buffer .= x; sum(buffer) / length(buffer))
# Scratch field behind bounded parameter: bound gives struct of field.
struct Wrapped{T <: Smoother}
    inner::T
end
wrapped_smoothed(wrapped::Wrapped, x::Vector{Float64}) = (buffer = wrapped.inner.buffer; buffer .= x; sum(buffer) / length(buffer))

# `@timed` turns lock profiling on, then off: Base bookkeeping, no state caller sees.
seconds_to_sum(values::Vector{Int}) = (@timed sum(values)).time

end
