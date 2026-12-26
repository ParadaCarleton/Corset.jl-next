# Package calls (`effects.md`, Package calls): caller takes facts of package methods its call reaches.

# Chain of calls without `!`: write reaches each caller.
"""Store `value` into `box`: name hides write."""
put(box::Box, value::Int)::Nothing = (box.value=value; nothing)
"""Call writer twice."""
put_twice(box::Box)::Nothing = (put(box, 1); put(box, 2))
"""Call caller of writer."""
put_chain(box::Box)::Nothing = put_twice(box)

# Operand order: callee writes its second argument, which caller takes first.
"""Store `count` into `items`."""
put_count(count::Int, items::Vector{Int})::Nothing = (items[1]=count; nothing)
"""Pass own first argument second."""
put_swapped(items::Vector{Int}, count::Int)::Nothing = put_count(count, items)

# `!` callee writes operand its name does not point at: facts replace name trust.
"""Push last element of `source` onto `target`."""
move_last!(source::Vector{Int}, target::Vector{Int})::Nothing =
    (push!(target, source[end]); nothing)
"""Caller writes `target` only."""
move_to!(source::Vector{Int}, target::Vector{Int})::Nothing = move_last!(source, target)

# Path: callee writes below field of its argument; caller passes field of own argument.
"""Holder of holder."""
struct Crate
    holder::Holder
end
"""Store into box of `holder`."""
put_held(holder::Holder)::Nothing = (holder.box.value=1; nothing)
"""Store into box of holder of `crate`."""
put_crated(crate::Crate)::Nothing = put_held(crate.holder)

# Dispatch: call reaches two methods, one writes.
"""Sweep that keeps items."""
struct Gentle end
"""Sweep that removes items."""
struct Full end
"""Holder of either sweep."""
struct Sweeper
    mode::Union{Gentle,Full}
end
sweep(::Gentle, items::Vector{Int})::Nothing = nothing
sweep(::Full, items::Vector{Int})::Nothing = (empty!(items); nothing)
"""Write happens in one of two methods."""
sweep_by(sweeper::Sweeper, items::Vector{Int})::Nothing = sweep(sweeper.mode, items)

# Recursion settles: method that calls itself, and two methods that call each other.
"""Pop `count` items."""
function pop_count(items::Vector{Int}, count::Int)::Nothing
    count == 0 && return nothing
    pop!(items)
    return pop_count(items, count - 1)
end
"""Pop while `count` lasts, in turns with `pop_odd`."""
pop_even(items::Vector{Int}, count::Int)::Nothing =
    count == 0 ? nothing : pop_odd(items, count - 1)
"""Pop one item, then give turn back."""
pop_odd(items::Vector{Int}, count::Int)::Nothing = (pop!(items); pop_even(items, count))

# Recursion over linked cells reaches ever longer paths: one access covers them.
"""Cell of linked list."""
mutable struct Link
    value::Int
    next::Union{Nothing,Link}
end
"""Zero each cell from `link` on."""
function zero_links(link::Link)::Nothing
    link.value = 0
    next = link.next
    isnothing(next) || zero_links(next)
    return nothing
end
"""Cell of binary tree."""
mutable struct Tree
    leaf::Box
    left::Union{Nothing,Tree}
    right::Union{Nothing,Tree}
end
"""Zero leaf of each cell from `tree` down: paths double with each level."""
function zero_leaves(tree::Tree)::Nothing
    tree.leaf.value = 0
    left, right = tree.left, tree.right
    isnothing(left) || zero_leaves(left)
    isnothing(right) || zero_leaves(right)
    return nothing
end

# Vararg callee: tuple position names one operand; loop over tuple names each.
"""Store into first of `boxes`."""
put_first(boxes::Box...)::Nothing = (boxes[1].value=1; nothing)
"""First operand takes write."""
put_first_of(one::Box, other::Box)::Nothing = put_first(one, other)
"""Store into each of `boxes`."""
function put_all(boxes::Box...)::Nothing
    for box in boxes
        box.value = 0
    end
    return nothing
end
"""Each operand can take write."""
put_both(one::Box, other::Box)::Nothing = put_all(one, other)

# Fresh operand: write to object caller made is none its own caller sees; fresh holder passes write on.
"""Store into new box."""
put_fresh()::Int = (box=Box(0); put(box, 1); box.value)
"""Store into `box` through new holder."""
put_wrapped(box::Box)::Nothing = put_held(Holder(box))

# Global state of callee is global state of caller.
"""Count of `count_put` calls."""
const PUT_COUNT = Ref(0)
"""Count one call: name hides write."""
count_put()::Nothing = (PUT_COUNT[] += 1; nothing)
"""Count two calls."""
count_twice()::Nothing = (count_put(); count_put())

# Compiler proof on real operand types drops callee write: field read through lazy `getproperty`.
"""Holder that fills `filled` on first read of `cache`."""
mutable struct Lazy
    seed::Int
    filled::Union{Nothing,Vector{Int}}
end
function Base.getproperty(lazy::Lazy, name::Symbol)
    name === :cache || return getfield(lazy, name)
    filled = getfield(lazy, :filled)
    isnothing(filled) || return filled
    made = [getfield(lazy, :seed)]
    setfield!(lazy, :filled, made)
    return made
end
"""Read of plain field writes nothing."""
lazy_seed(lazy::Lazy)::Int = lazy.seed
"""Read of `cache` can fill it."""
lazy_cache(lazy::Lazy)::Vector{Int} = lazy.cache

# RNG of callee: default RNG caller chose, default RNG argument passed in, optional RNG, and `nothing`.
"""Draw from `generator`."""
roll(generator::AbstractRNG)::Float64 = rand(generator)
"""Draw from default RNG method chose."""
roll_default()::Float64 = roll(Random.default_rng())
"""Draw from default RNG caller passed."""
roll_passed(generator::Random.TaskLocalRNG)::Float64 = roll(generator)
roll_or(::Nothing)::Float64 = rand()
roll_or(generator::AbstractRNG)::Float64 = rand(generator)
"""Draw from `generator`, or from default RNG without one: dispatch decides."""
roll_optional(generator::Union{Nothing,AbstractRNG})::Float64 = roll_or(generator)
"""Draw without RNG."""
roll_absent()::Float64 = roll_optional(nothing)

# Random `!` function reads RNG it advances, or default RNG without one.
"""Fill `items` with draws from `generator`."""
fill_noise!(generator::AbstractRNG, items::Vector{Float64})::Vector{Float64} =
    Random.rand!(generator, items)
"""Fill `items` with draws from default RNG."""
fill_default!(items::Vector{Float64})::Vector{Float64} = Random.rand!(items)
"""Shuffle `items` with default RNG method chose."""
shuffle_default!(items::Vector{Float64})::Vector{Float64} =
    Random.shuffle!(Random.default_rng(), items)
# Optional RNG operand of library `!` call takes write only when it is present.
"""Shuffle `items` with `generator` when there is one."""
optional_shuffle!(
    generator::Union{Nothing,AbstractRNG}, items::Vector{Float64}
)::Vector{Float64} = Random.shuffle!(generator, items)
