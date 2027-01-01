"""
REPL entry (`architecture.md`, Process model): `check` analyzes in calling Julia process, as `corset check` does in
relaunched one. Session keeps Corset code compiled; check after edit loads copy of current package text
(`Package.copy_load!`) and keeps loaded package as it is.
"""
module Session

using SHA: sha256
using Scratch: get_scratch!
using ..Config: Flags
using ..Discovery: Sources
using ..Inference: Record, records, unfinished, log_file
using ..Engine: Engine, Report, PlainReport
using ..Timings: stage_sink, metrics_note
using ..CLI: CLI

"""
Whether Julia options change optimized code of files under `root`: coverage mode `coverage` or allocation mode `malloc`
(0 off, 1 user code, 2 all code, 3 code under `tracked` path). Path test is prefix test, as Julia's.
"""
tracking(
    coverage::Integer, malloc::Integer, tracked::AbstractString, root::AbstractString
)::Bool = any(
    mode ->
        mode in (1, 2) ||
        (mode == 3 && (startswith(root, tracked) || startswith(tracked, root))),
    (coverage, malloc),
)

"""Path that coverage and allocation mode 3 track in this process; empty when none. Julia keeps option text for process life."""
tracked_path()::String =
    (path=Base.JLOptions().tracked_path; path == C_NULL ? "" : unsafe_string(path))

"""Digest of analyzed files of `sources`, paths and text: name of one source revision."""
revision(sources::Sources)::String =
    bytes2hex(sha256(join(file.path * "\0" * file.text * "\0" for file in sources.files)))[1:16]

"""
Cache directory of in-process checks. Session definitions can shape its entries, so `corset check` keeps its own
(`Cache.directory`) and never reads them.
"""
session_cache()::String = get_scratch!(Base.moduleroot(@__MODULE__), "session-analyses")

"""
Name prefix of crash journal directories of in-process runs on real `path`; source revision (`revision`) ends name.
Journal outlives session, so run after Julia abort skips crash; edit makes new revision, which infers again.
"""
journal_prefix(path::AbstractString)::String = "session-$(path_key(path))-"

"""Key of real `path` in names of its crash journals and their lock."""
path_key(path::AbstractString)::String = bytes2hex(sha256(path))[1:16]

"""
File that session locks (`file_locked`) while it reads and writes crash journals of real `path`. Other session waits:
start record of inference in flight reads as crash.
"""
journal_lock(path::AbstractString)::String = joinpath(
    get_scratch!(Base.moduleroot(@__MODULE__), "session-locks"),
    "$(path_key(path)).lock",
)

@static if Sys.iswindows()
    # Coverage run is Linux only and never reaches this branch: markers keep it out of line count.
    # `file lock - Windows` CI job runs lock test (test/file_lock.jl) on this branch.
    # COV_EXCL_START
    """Whether this process now holds exclusive lock on file of `io`; false when other handle holds it (`LockFileEx`)."""
    function try_lock(io::IOStream)::Bool
        # OVERLAPPED of 64-bit Windows: 32 bytes; zero offset locks from file start.
        overlapped = zeros(UInt8, 32)
        # Flags: LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY; range: one byte.
        held = ccall(
            (:LockFileEx, "kernel32"),
            stdcall,
            Cint,
            (Ptr{Cvoid}, UInt32, UInt32, UInt32, UInt32, Ptr{UInt8}),
            Libc._get_osfhandle(fd(io)),
            0x03,
            0,
            1,
            0,
            overlapped,
        )
        held == 0 || return true
        # ERROR_LOCK_VIOLATION: other handle holds lock.
        Libc.GetLastError() == 33 || Base.windowserror(:LockFileEx, true)
        return false
    end
    # COV_EXCL_STOP
else
    """Whether this process now holds exclusive lock on file of `io`; false when other open file holds it (`flock`)."""
    function try_lock(io::IO)::Bool
        # LOCK_EX | LOCK_NB: same values on Linux and macOS.
        @ccall(flock(fd(io)::RawFD, 6::Cint)::Cint) == 0 && return true
        Libc.errno() == Libc.EAGAIN || throw(SystemError("flock"))
        return false
    end
end

"""
Value of `body`, run while this process holds exclusive lock on file `path`, as Cargo locks build directory. Kernel frees
lock when holder process ends, abort too, so lock never goes stale. Lock of other holder: `note` to `err`, then wait.
"""
function file_locked(
    body::Function, path::AbstractString, note::AbstractString, err::IO
)::Any
    return open(path; write=true, create=true, truncate=false) do io
        if !try_lock(io)
            println(err, note)
            flush(err)
            # Poll: `sleep` yields, so Ctrl-C stops wait.
            while !try_lock(io)
                sleep(0.5)
            end
        end
        # Close of `io` frees lock.
        body()
    end
end

"""
Note on crash of earlier session that unfinished `crash` records of journal `directory` show, as `Launch.supervise`
prints: crash of lone inference skips it; crash beside other inferences runs each alone.
"""
function crash_note(crash::AbstractVector{<:Record}, directory::AbstractString)::String
    what =
        last(crash).alone ?
        "crashed inferring $(last(crash).label); check skips it (blind spot)" :
        "crashed during $(length(crash)) inferences at once; check runs each alone"
    return "corset: earlier session $what. Delete $directory to retry. Report: $(log_file(directory))"
end

"""
Report of `corset check` on `path`, run in this process: package that session loaded serves as target. Level flags,
kind and confidence come from `flags`; `cache` directory serves and stores analyses (`nothing`: off); stage start lines go to
stderr, and `timings` adds stage times. Report displays as `corset check` text output.

Coverage or allocation tracking of target code changes its optimized code, so check refuses to run. Package that
session loaded before edits, or changed at REPL prompt, loads as copy of its current text; check describes files.
Crash journal outlives session: after Julia abort in inference, later checks skip crashed method until edit to analyzed
file. Checks of one path in several sessions take turns (`journal_lock`). Check keeps own cache (`session_cache`).
"""
function check(
    path::AbstractString;
    flags::Flags=Flags(),
    cache::Union{Nothing,AbstractString}=session_cache(),
    timings::Bool=false,
)::PlainReport
    real = realpath(path)
    tracking(
        Base.JLOptions().code_coverage, Base.JLOptions().malloc_log, tracked_path(), real
    ) && error(
        "coverage or allocation tracking changes code of $real; run `corset check` in shell",
    )
    crashes, prefix = get_scratch!(Base.moduleroot(@__MODULE__), "crashes"),
    journal_prefix(real)
    found = Engine.inputs(real, flags)
    name = prefix * revision(last(found))
    report = file_locked(
        journal_lock(real), "corset: other session checks $real; waiting for it", stderr
    ) do
        # Journal of earlier revision names crash in code that edit replaced.
        foreach(
            old -> rm(joinpath(crashes, old); recursive=true),
            filter(old -> startswith(old, prefix) && old != name, readdir(crashes)),
        )
        journal = mkpath(joinpath(crashes, name))
        crash = unfinished(records(journal))
        isempty(crash) || println(stderr, crash_note(crash, journal))
        note = timings ? metrics_note(current_task()) : nothing
        isnothing(note) || println(stderr, note)
        checked = Engine.report(
            Engine.analysis(found, flags, cache, journal, stage_sink(stderr, timings))...,
        )
        # Journal that holds no crash serves no later run.
        isempty(unfinished(records(journal))) &&
            rm(journal; recursive=true)
        checked
    end::PlainReport
    foreach(warning -> println(stderr, warning), CLI.warnings(report))
    return report
end

"""Text of `report` as `corset check` prints it."""
Base.show(io::IO, ::MIME"text/plain", report::Report)::Nothing =
    CLI.write_report(io, report, "text")

end
