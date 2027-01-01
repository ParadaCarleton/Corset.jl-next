# Inference job waves: step of each queued signature, and jobs that infer on all threads at once.

using ConcreteStructs: @concrete
using ..Timings: spawn

"""
Step for queued signature: seen before, over `LIMIT`, crashed earlier run, served by store, or inferred. Store that
holds summary without effects record that run needs infers too (`unrecorded`).
"""
@enumx Step seen over_limit crashed stored inferred unrecorded

"""Queued signatures per thread in one wave: wave keeps compiler frame of each inference until its merge."""
const WAVE = 4

"""
Step for method of `site` on `call_signature`, with store key and unit store `runtime` keeps (`kept_unit!`); unit
without record that run needs `effects` infers again. Marks signature seen and counts it. Calls can reach one method with ever new types
(`f(x) = f((x,))`), so reached signatures stop at limit.
"""
function next_step!(
    seen::AbstractSet{Tuple{Method,Type}},
    counts::AbstractDict{Method,<:Integer},
    site::MethodSite,
    call_signature::Type,
    runtime::Union{Nothing,Salsa.Runtime{<:StoreContext}},
    effects::Bool,
    journal::Union{Nothing,Journal},
)::Tuple{Step.T,String,Union{Nothing,Kept}}
    method = site.method
    (method, call_signature) in seen && return Step.seen, "", nothing
    push!(seen, (method, call_signature))
    counts[method] = get(counts, method, 0) + 1
    counts[method] > LIMIT && return Step.over_limit, "", nothing
    key = isnothing(runtime) ? "" : entry_key(method, call_signature)
    isnothing(journal) || !(key in journal.crashed) || return Step.crashed, key, nothing
    kept = isnothing(runtime) ? nothing : kept_unit!(something(runtime), key)
    isnothing(kept) && return Step.inferred, key, nothing
    return effects && isempty(last(kept)) ? (Step.unrecorded, key, nothing) :
           (Step.stored, key, kept)
end

"""
Inference `output` of wave job with verdicts on its calls that never return (`call_verdicts!`) and on whether it ends
(`endless_verdict`), each with compiler edges. Struct has one concrete type with or without `endless` verdict.
"""
@concrete struct JobOutput
    output <: Output
    verdicts <: AbstractVector{<:CallVerdict}
    verdict_edges <: AbstractVector{Any}
    endless::Union{Nothing,Confidence.T}
    endless_edges <: AbstractVector{Any}
end

"""`JobOutput` of every wave job."""
const PlainJobOutput = JobOutput{
    Output{Vector{Any}},Vector{PlainCallVerdict},Vector{Any},Vector{Any}
}

"""Output of one wave job (`none` when inference gives no code) and seconds job took on its thread."""
@concrete struct TimedJob
    output <: Option{<:JobOutput}
    seconds <: Real
end

"""`TimedJob` with concrete type parameters, for container elements."""
const PlainTimedJob = TimedJob{Option{PlainJobOutput},Float64}

"""
`infer` of each `(method, signature, key)` in `jobs`, in order, with verdicts on its calls that never return
(`call_verdicts!`) and on whether it ends (`endless_verdict`), each with compiler edges. Suspect of crash `journal` runs alone, first; so does each job of one-job wave or one-thread run.
Others run on all threads at once; `helpers` caches throw-helper verdicts across them (`HelperVerdicts`), and package `files` decide own calls.
"""
function infer_wave!(
    journal::Union{Nothing,Journal},
    jobs::AbstractVector{<:Tuple{Method,Type,String}},
    helpers::HelperVerdicts,
    files::AbstractDict{String,<:SyntaxFile},
)::Vector{<:TimedJob}
    solo = length(jobs) == 1 || Threads.nthreads(:default) == 1
    alone = [
        solo || (!isnothing(journal) && key in journal.suspects) for (_, _, key) in jobs
    ]
    single = Dict{Int,PlainTimedJob}(
        position => journaled_infer!(journal, helpers, files, jobs[position]..., true) for
        position in findall(alone)
    )
    shared = Dict(
        position => spawn(
            () -> journaled_infer!(journal, helpers, files, jobs[position]..., false)
        ) for position in findall(!, alone)
    )
    return PlainTimedJob[
        alone[position] ? single[position] : fetch(shared[position]) for
        position in eachindex(jobs)
    ]
end

"""
`infer` of `method` on `signature`, verdicts on its calls that never return (`call_verdicts!`) and on whether it ends
(`endless_verdict`), between start and finish records of store `key` in crash `journal`, with seconds it took;
`alone` when no other inference runs beside it.
"""
function journaled_infer!(
    journal::Union{Nothing,Journal},
    helpers::HelperVerdicts,
    files::AbstractDict{String,<:SyntaxFile},
    method::Method,
    signature::Type,
    key::AbstractString,
    alone::Bool,
)::TimedJob
    start = time_ns()
    isnothing(journal) || record!(journal, start_record(key, method_label(method), alone))
    result = infer(method, signature)
    verdicts = if isnothing(result)
        none(PlainJobOutput)
    else
        some(
            JobOutput(
                result,
                call_verdicts!(helpers, method, signature, result, files)...,
                endless_verdict(method, signature, result)...,
            ),
        )
    end
    isnothing(journal) || record!(journal, finish_record(key))
    return TimedJob(verdicts, (time_ns() - start) / 1.0e9)
end
