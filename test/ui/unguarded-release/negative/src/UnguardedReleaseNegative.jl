#! format: off
module UnguardedReleaseNegative

# Nothing between acquire and release.
function touch(cache_lock::ReentrantLock)
    lock(cache_lock)
    unlock(cache_lock)
    return nothing
end

# Release in `finally` of `try` after acquire.
function store!(cache::Dict{String, Int}, cache_lock::ReentrantLock, key::String)
    lock(cache_lock)
    try
        cache[key] = parse(Int, key)
    finally
        unlock(cache_lock)
    end
    return nothing
end

# Do-block forms and `@lock` release on exception.
function save(path::String, data::Vector{UInt8}, cache_lock::ReentrantLock)
    lock(cache_lock) do
        parse(Int, path)
    end
    @lock cache_lock parse(Int, path)
    open(path, "w") do io
        write(io, data)
    end
    return nothing
end

# Code between cannot throw.
function mark(guard::ReentrantLock, count::Int)
    lock(guard)
    total = count + 1
    unlock(guard)
    return total
end

# Lock and release on same condition: path that holds knows condition.
function guarded(guard::ReentrantLock, shared::Bool, key::String)
    shared && lock(guard)
    total = 1
    shared && unlock(guard)
    return total + parse(Int, key)
end

# Failed `trylock` holds nothing; success side releases in `finally`.
function tried(guard::ReentrantLock, key::String)
    trylock(guard) || return 0
    try
        return parse(Int, key)
    finally
        unlock(guard)
    end
end

# Negated `trylock` returns on failure; throw after balanced `if` holds nothing.
function polled(guard::ReentrantLock, key::String)
    if !trylock(guard)
        return 0
    end
    try
        parse(Int, key)
    finally
        unlock(guard)
    end
    return parse(Int, key)
end

# Lock per loop pass, released in `finally`.
function each!(guards::Vector{ReentrantLock}, keys::Vector{String})
    for (guard, key) in zip(guards, keys)
        lock(guard)
        try
            parse(Int, key)
        finally
            unlock(guard)
        end
    end
    return nothing
end

# Throwing work runs before `open`; caller owns returned stream.
struct Opened
    io::IOStream
    count::Int
end
function opened(path::String, text::String)::Opened
    count = parse(Int, text)
    return Opened(open(path, "a"), count)
end

# Throw of `write` can leave stream lock held (`@_lock_ios`); throw-exit hold reaches `finally` but gives no fact.
function appended(path::String, text::String)::Int
    stream = opened(path, text)
    try
        return write(stream.io, text)
    finally
        close(stream.io)
    end
end

# `@lock` inside outer `try`: throwing `unlock` leaves lock free, so outer `finally` holds nothing.
function copied(guard::ReentrantLock, held::Vector{Int}, key::String)::Int
    try
        found = @lock guard copy(held)
        return parse(Int, key) + length(found)
    finally
        println("done")
    end
end

# Package call inside `@lock` of global lock: `finally` releases lock, even after callee that can release it.
const SHARED_LOCK = ReentrantLock()
note(key::String)::Nothing = println(key)
function noted(key::String)::Int
    @lock SHARED_LOCK note(key)
    return parse(Int, key)
end

# Limitation: helper that acquires for caller gives caller no finding.
hold!(cache_lock::ReentrantLock) = lock(cache_lock)
function store_held!(cache::Dict{String, Int}, cache_lock::ReentrantLock, key::String)
    hold!(cache_lock)
    cache[key] = parse(Int, key)
    unlock(cache_lock)
    return nothing
end

end
