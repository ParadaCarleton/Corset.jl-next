"""
Stage lines of one run: each top-level stage prints its start, so long run shows progress. `--timings` adds line as
each stage ends: wall, task, compile and garbage collection seconds and allocated bytes per stage. Task seconds are
time stage tasks held thread, blocking calls included; over wall seconds they give threads stage held.
"""
module Timings

using ConcreteStructs: @concrete
using Base.ScopedValues: ScopedValue, with
using Printf: @sprintf

"""
Wall, task (running time of stage tasks, `timed`; `nothing` when caller task has no running time), compile and garbage
collection seconds of `stage`, and bytes it allocates on all threads.
"""
@concrete struct Timing
    stage <: AbstractString
    seconds <: Real
    tasks <: Union{Nothing,Real}
    compile <: Real
    gc <: Real
    bytes <: Integer
end

"""Timing of `stage` from `@timed` result `result` and `tasks` seconds."""
timing(stage::AbstractString, result::NamedTuple, tasks::Union{Nothing,Real})::Timing =
    Timing(stage, result.time, tasks, result.compile_time, result.gctime, result.bytes)

"""Tasks that one timed stage starts; spin lock, so `spawn` never yields (task inside inference must not)."""
const Started = Base.Lockable{Vector{Task},Threads.SpinLock}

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
function running_seconds(task::Task)::Union{Nothing,Float64}
    nanoseconds = Base.Experimental.task_running_time_ns(task)
    return isnothing(nanoseconds) ? nothing : nanoseconds / 1.0e9
end

"""Note for `--timings` on `task` without running time: its stages print no task seconds; `nothing` otherwise."""
metrics_note(task::Task)::Union{Nothing,String} =
    isnothing(running_seconds(task)) ?
    "corset: task seconds need Julia started with `--task-metrics=yes`" : nothing

"""
Stream that stage lines go to; `times` adds `--timings` line as each stage ends. Build it with `stage_sink`.
"""
@concrete struct Sink
    io <: IO
    times::Bool
end

"""
`Sink` that writes to `io` through `IOContext{IO}`: one sink type for every stream. Stage functions take sink, so sink
type per stream (terminal, file, pipe) would compile whole analysis again on first check.
"""
stage_sink(io::IO, times::Bool)::Sink =
    Sink(IOContext{IO}(io, Base.ImmutableDict{Symbol,Any}()), times)

"""Stream below every `IOContext` around `stream`."""
underlying(stream::IO)::IO = stream
underlying(context::IOContext)::IO = underlying(context.io)

"""Whether `sink` writes to same stream as `stream`; either can carry `IOContext`, as `stderr` of test worker does."""
writes_to(sink::Sink, stream::IO)::Bool = underlying(sink.io) === underlying(stream)

"""Width of stage name column: longest stage name, `method store update`, and one space."""
const STAGE_WIDTH = 20

"""
Print `timing` to `sink` as one line: stage, then wall, task, compile and garbage collection seconds to the
millisecond (`-` for unknown task seconds), then allocated mebibytes to one tenth.
"""
function print_timing(sink::Sink, timing::Timing)::Nothing
    tasks = isnothing(timing.tasks) ? lpad("-", 10) : @sprintf("%10.3f", timing.tasks)
    seconds = @sprintf(
        "%10.3f s wall%s s tasks%10.3f s compile%10.3f s gc%10.1f MiB alloc",
        timing.seconds,
        tasks,
        timing.compile,
        timing.gc,
        timing.bytes / 2^20
    )
    println(sink.io, "corset: stage ", rpad(timing.stage, STAGE_WIDTH), seconds)
    flush(sink.io)
    return nothing
end

"""
Value of `work()`; prints its timing under `stage` to `sink` when sink takes times (`print_timing`). Task seconds sum
running time of current task and of tasks that `work` starts (`spawn`). Work stays on current task, which locks it
holds name. Task that started while task metrics were off has no running time, such as REPL task of Julia started
without `--task-metrics=yes`: its stages print no task seconds.
"""
function timed(work::Function, sink::Union{Nothing,Sink}, stage::String)::Any
    (isnothing(sink) || !sink.times) && return work()
    start = running_seconds(current_task())
    if isnothing(start)
        result = @timed work()
        print_timing(sink, timing(stage, result, nothing))
        return result.value
    end
    Base.Experimental.task_metrics(true)
    try
        started = Started(Task[], Threads.SpinLock())
        result = with(() -> @timed(work()), STARTED => [STARTED[]; started])
        tasks = @lock started copy(started[])
        own = something(running_seconds(current_task())) - something(start)
        print_timing(
            sink,
            timing(
                stage,
                result,
                own + sum(task -> something(running_seconds(task)), tasks; init=0.0),
            ),
        )
        return result.value
    finally
        Base.Experimental.task_metrics(false)
    end
end

"""
Value of top-level stage `work()` named `name`: prints `corset: stage <name> started` to `sink` first, so hours-long
stage shows where run is, then its timing (`timed`).
"""
function stage(work::Function, sink::Union{Nothing,Sink}, name::String)::Any
    isnothing(sink) ||
        (println(sink.io, "corset: stage ", name, " started"); flush(sink.io))
    return timed(work, sink, name)
end

end
