"""
Stage lines of one run: each top-level stage prints its start, so long run shows progress. `--timings` adds line as
each stage ends: wall, task, compile and garbage collection seconds and allocated bytes per stage. Task seconds are
time stage tasks held thread, blocking calls included; over wall seconds they give threads stage held.
"""
module Timings

using Base.ScopedValues: ScopedValue, with
using Printf: @sprintf
using Random: Random

"""
Wall, task (running time of stage tasks, `timed`), compile and garbage collection seconds of `stage`, and bytes it
allocates on all threads.
"""
struct Timing
    stage::String
    seconds::Float64
    tasks::Float64
    compile::Float64
    gc::Float64
    bytes::Int64
end

"""Timing of `stage` from `@timed` result `result` and `tasks` seconds."""
timing(stage::String, result::NamedTuple, tasks::Real)::Timing = Timing(stage, result.time, tasks, result.compile_time, result.gctime, result.bytes)

"""Tasks that one timed stage starts; spin lock, so `spawn` never yields (task inside inference must not)."""
const Started = Base.Lockable{Vector{Task}, Threads.SpinLock}

"""Task lists of timed stages around current task, innermost last (`timed`)."""
const STARTED = ScopedValue{Vector{Started}}(Started[])

"""
Task that runs `work()` on any thread, as `Threads.@spawn` does; each timed stage around caller counts its running
time. Corset starts every task with it (`own_code.jl` test).
"""
function spawn(work::Function)::Task
    task = Threads.@spawn work()
    foreach(started -> @lock(started, push!(started[], task)), STARTED[])
    return task
end

"""Running seconds of `task` so far; `nothing` for task that started while task metrics were off."""
function running_seconds(task::Task)::Union{Nothing, Float64}
    nanoseconds = Base.Experimental.task_running_time_ns(task)
    return isnothing(nanoseconds) ? nothing : nanoseconds / 1.0e9
end

"""Value of finished `task`; its exception rethrown as is, with task failure as cause, so callers catch same type."""
function waited(task::Task)::Any
    try
        return fetch(task)
    catch failure
        failure isa TaskFailedException || rethrow()
        throw(failure.task.exception)
    end
end

"""
Value of `work()` on new task that shares caller's task-local storage and continues its random state, so work runs
as on caller; caller's random state then continues from where task left it.
"""
function on_new_task(work::Function)::Any
    storage, random = task_local_storage(), copy(Random.default_rng())
    task = spawn() do
        current_task().storage = storage
        copy!(Random.default_rng(), random)
        try
            return work()
        finally
            copy!(random, Random.default_rng())
        end
    end
    try
        return waited(task)
    finally
        copy!(Random.default_rng(), random)
    end
end

"""
Stream that stage lines go to; `times` adds `--timings` line as each stage ends. One concrete type for every stream,
so stage functions compile once.
"""
struct Sink
    io::IO
    times::Bool
end

"""Width of stage name column: longest stage name, `method store update`, and one space."""
const STAGE_WIDTH = 20

"""
Print `timing` to `sink` as one line: stage, then wall, task, compile and garbage collection seconds to the
millisecond, then allocated mebibytes to one tenth.
"""
function print_timing(sink::Sink, timing::Timing)::Nothing
    seconds = @sprintf(
        "%10.3f s wall%10.3f s tasks%10.3f s compile%10.3f s gc%10.1f MiB alloc", timing.seconds, timing.tasks, timing.compile, timing.gc, timing.bytes / 2^20
    )
    println(sink.io, "corset: stage ", rpad(timing.stage, STAGE_WIDTH), seconds)
    flush(sink.io)
    return nothing
end

"""
Value of `work()`; prints its timing under `stage` to `sink` when sink takes times (`print_timing`). Task seconds sum
running time of current task and of tasks that `work` starts (`spawn`). Task that started while task metrics were off
has no running time, such as REPL task: `work` then runs on new task (`on_new_task`).
"""
function timed(work::Function, sink::Union{Nothing, Sink}, stage::String)::Any
    (isnothing(sink) || !sink.times) && return work()
    Base.Experimental.task_metrics(true)
    try
        isnothing(running_seconds(current_task())) || return measured(work, sink, stage)
        return on_new_task(() -> measured(work, sink, stage))
    finally
        Base.Experimental.task_metrics(false)
    end
end

"""Value of `work()` on task that has running time; prints its timing under `stage` to `sink` (`timed`)."""
function measured(work::Function, sink::Sink, stage::String)::Any
    started, start = Started(Task[], Threads.SpinLock()), something(running_seconds(current_task()))
    result = with(() -> @timed(work()), STARTED => [STARTED[]; started])
    tasks = @lock started copy(started[])
    own = something(running_seconds(current_task())) - start
    print_timing(sink, timing(stage, result, own + sum(task -> something(running_seconds(task)), tasks; init = 0.0)))
    return result.value
end

"""
Value of top-level stage `work()` named `name`: prints `corset: stage <name> started` to `sink` first, so hours-long
stage shows where run is, then its timing (`timed`).
"""
function stage(work::Function, sink::Union{Nothing, Sink}, name::String)::Any
    isnothing(sink) || (println(sink.io, "corset: stage ", name, " started"); flush(sink.io))
    return timed(work, sink, name)
end

end
