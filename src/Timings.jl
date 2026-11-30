"""
Stage lines of one run: each top-level stage prints its start, so long run shows progress. `--timings` adds line as
each stage ends: wall, compile and garbage collection seconds and allocated bytes per stage.
"""
module Timings

using Printf: @sprintf

"""Wall, compile and garbage collection seconds of `stage`, and bytes it allocates on all threads."""
struct Timing
    stage::String
    seconds::Float64
    compile::Float64
    gc::Float64
    bytes::Int64
end

"""Timing of `stage` from `@timed` result `result`."""
timing(stage::String, result::NamedTuple)::Timing = Timing(stage, result.time, result.compile_time, result.gctime, result.bytes)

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
Print `timing` to `sink` as one line: stage, then wall, compile and garbage collection seconds to the millisecond, then
allocated mebibytes to one tenth.
"""
function print_timing(sink::Sink, timing::Timing)::Nothing
    seconds = @sprintf("%10.3f s wall%10.3f s compile%10.3f s gc%10.1f MiB alloc", timing.seconds, timing.compile, timing.gc, timing.bytes / 2^20)
    println(sink.io, "corset: stage ", rpad(timing.stage, STAGE_WIDTH), seconds)
    flush(sink.io)
    return nothing
end

"""Value of `work()`; prints its timing under `stage` to `sink` when sink takes times (`print_timing`)."""
function timed(work::Function, sink::Union{Nothing, Sink}, stage::String)::Any
    (isnothing(sink) || !sink.times) && return work()
    result = @timed work()
    print_timing(sink, timing(stage, result))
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
