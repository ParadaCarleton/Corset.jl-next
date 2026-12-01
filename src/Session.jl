"""
REPL entry (`architecture.md`, Process model): `check` analyzes in calling Julia process, as `corset check` does in
relaunched one. Session keeps Corset code compiled and target loaded, so check after edit pays for analysis only.
"""
module Session

using SHA: sha256
using Scratch: get_scratch!
using ..Config: Flags
using ..Discovery: Sources
using ..Facts: tuple_parameters
using ..Package: package_id
using ..Inference: Record, records, unfinished, log_file
using ..Engine: Engine, Report
using ..Timings: Sink
using ..CLI: CLI

"""Package of Revise: `revised` finds it among loaded modules, so Corset does not depend on it."""
const REVISE = Base.PkgId(Base.UUID("295af30f-e4ad-537b-8983-00126c2a3abe"), "Revise")

"""
Whether Julia options change optimized code of files under `root`: coverage mode `coverage` or allocation mode `malloc`
(0 off, 1 user code, 2 all code, 3 code under `tracked` path). Path test is prefix test, as Julia's.
"""
tracking(coverage::Integer, malloc::Integer, tracked::String, root::String)::Bool =
    any(mode -> mode in (1, 2) || (mode == 3 && (startswith(root, tracked) || startswith(tracked, root))), (coverage, malloc))

"""Path that coverage and allocation mode 3 track in this process; empty when none. Julia keeps option text for process life."""
tracked_path()::String = (path = Base.JLOptions().tracked_path; path == C_NULL ? "" : unsafe_string(path))

"""Revise module of `loaded` modules, after it applies edits it saw; `nothing` when session has no Revise."""
function revised(loaded::AbstractDict{Base.PkgId, Module})::Union{Nothing, Module}
    revise = get(loaded, REVISE, nothing)
    isnothing(revise) || Base.invokelatest(getglobal(revise, :revise); throw = true)
    return revise
end

"""Whether `revise` module tracks package `id`, so it applies edits to its files. Revise skips package loaded before it."""
tracks(revise::Union{Nothing, Module}, id::Base.PkgId)::Bool = !isnothing(revise) && haskey(getglobal(revise, :pkgdatas), id)

"""
Source files of loaded package `id` whose size or CRC-32c differ from its package image header: loaded methods keep
code from before those edits. `nothing` when package loaded without image, so edits cannot show.
"""
function changed_files(id::Base.PkgId)::Union{Nothing, Vector{String}}
    origin = get(Base.pkgorigins, id, nothing)
    (isnothing(origin) || isnothing(origin.cachepath)) && return nothing
    _, (_, sources, _) = Base.parse_cache_header(origin.cachepath)
    edited(file::String, size::Integer, hash::UInt32)::Bool = !isfile(file) || filesize(file) != size || open(Base._crc32c, file) != hash
    return [source.filename for source in sources if edited(source.filename, source.fsize, source.hash)]
end

"""
Throw when session loaded package `id` before edits to its files, so its methods describe old code, or without package
image, so edits cannot show. Revise applies edits instead (`tracks`).
"""
function require_fresh(id::Base.PkgId)::Nothing
    haskey(Base.loaded_modules, id) || return nothing
    changed, advice = changed_files(id), "load Revise before package, or restart Julia"
    isnothing(changed) && error("$(id.name) loaded without package image, so check cannot see edits since load; $advice")
    isempty(changed) || error("$(id.name) loaded before edits to $(join(changed, ", ")); $advice")
    return nothing
end

"""Digest of analyzed files of `sources`, paths and text: name of one source revision."""
revision(sources::Sources)::String = bytes2hex(sha256(join(file.path * "\0" * file.text * "\0" for file in sources.files)))[1:16]

"""
Cache directory of in-process checks. Session definitions can shape its entries, so `corset check` keeps its own
(`Cache.directory`) and never reads them.
"""
session_cache()::String = get_scratch!(Base.moduleroot(@__MODULE__), "session-analyses")

"""Whether `method` adds to function of package `root` module, wherever method is defined."""
function adds_to(method::Method, root::Module)::Bool
    callee = Base.unwrap_unionall(first(tuple_parameters(method.sig)))
    return callee isa DataType && Base.moduleroot(callee.name.module) === root
end

"""Methods that session defined at REPL in modules of package `root`, or added to its functions."""
function repl_methods(root::Module)::Vector{Method}
    found = Method[]
    Base.visit(Core.methodtable) do method
        # Module test first: file name string allocates, and table holds every method of session.
        (Base.moduleroot(method.module) === root || adds_to(method, root)) && startswith(string(method.file), "REPL[") && push!(found, method)
    end
    return found
end

"""Throw when loaded package `id` holds methods defined at REPL: check describes package files, and cache keeps no session state."""
function require_file_methods(id::Base.PkgId)::Nothing
    root = get(Base.loaded_modules, id, nothing)
    session = isnothing(root) ? Method[] : repl_methods(root)
    isempty(session) || error("$(id.name) holds methods defined at REPL: $(join(session, "; ")); check analyzes package files, so restart Julia")
    return nothing
end

"""
Name prefix of crash journal directories of in-process runs on real `path`; source revision (`revision`) ends name.
Journal outlives session, so run after Julia abort skips crash; edit makes new revision, which infers again.
"""
journal_prefix(path::String)::String = "session-$(path_key(path))-"

"""Key of real `path` in names of its crash journals and their lock."""
path_key(path::String)::String = bytes2hex(sha256(path))[1:16]

"""
File that session locks (`file_locked`) while it reads and writes crash journals of real `path`. Other session waits:
start record of inference in flight reads as crash.
"""
journal_lock(path::String)::String = joinpath(get_scratch!(Base.moduleroot(@__MODULE__), "session-locks"), "$(path_key(path)).lock")

@static if Sys.iswindows()
    """Whether this process now holds exclusive lock on file of `io`; false when other handle holds it (`LockFileEx`)."""
    function try_lock(io::IOStream)::Bool
        # OVERLAPPED of 64-bit Windows: 32 bytes; zero offset locks from file start.
        overlapped = zeros(UInt8, 32)
        # Flags: LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY; range: one byte.
        held = ccall((:LockFileEx, "kernel32"), stdcall, Cint, (Ptr{Cvoid}, UInt32, UInt32, UInt32, UInt32, Ptr{UInt8}), Libc._get_osfhandle(fd(io)), 0x03, 0, 1, 0, overlapped)
        held == 0 || return true
        # ERROR_LOCK_VIOLATION: other handle holds lock.
        Libc.GetLastError() == 33 || Base.windowserror(:LockFileEx, true)
        return false
    end
else
    """Whether this process now holds exclusive lock on file of `io`; false when other open file holds it (`flock`)."""
    function try_lock(io::IOStream)::Bool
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
function file_locked(body::Function, path::String, note::String, err::IO)::Any
    return open(path; write = true, create = true, truncate = false) do io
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
function crash_note(crash::AbstractVector{Record}, directory::String)::String
    what = last(crash).alone ? "crashed inferring $(last(crash).label); check skips it (blind spot)" : "crashed during $(length(crash)) inferences at once; check runs each alone"
    return "corset: earlier session $what. Delete $directory to retry. Report: $(log_file(directory))"
end

"""
Report of `corset check` on `path`, run in this process: package that session loaded serves as target. Level flags,
kind and confidence come from `flags`; `cache` directory serves and stores analyses (`nothing`: off); stage start lines go to
stderr, and `timings` adds stage times. Report displays as `corset check` text output.

Coverage or allocation tracking of target code changes its optimized code, so check refuses to run. Loaded Revise
applies edits first; without it, edits since package load make check refuse. Crash journal outlives session:
after Julia abort in inference, later checks skip crashed method until edit to
analyzed file. Checks of one path in several sessions take turns (`journal_lock`). Package that holds methods defined at
REPL prompt fails check. Check keeps own cache (`session_cache`).
"""
function check(path::AbstractString; flags::Flags = Flags(), cache::Union{Nothing, String} = session_cache(), timings::Bool = false)::Report
    real = realpath(path)
    tracking(Base.JLOptions().code_coverage, Base.JLOptions().malloc_log, tracked_path(), real) &&
        error("coverage or allocation tracking changes code of $real; run `corset check` in shell")
    revise = revised(Base.loaded_modules)
    project = Engine.load_target(real, flags)
    id = isnothing(project) ? nothing : package_id(project)
    isnothing(id) || tracks(revise, id) || require_fresh(id)
    isnothing(id) || require_file_methods(id)
    crashes, prefix = get_scratch!(Base.moduleroot(@__MODULE__), "crashes"), journal_prefix(real)
    found = Engine.inputs(real, flags)
    name = prefix * revision(last(found))
    report = file_locked(journal_lock(real), "corset: other session checks $real; waiting for it", stderr) do
        # Journal of earlier revision names crash in code that edit replaced.
        foreach(old -> rm(joinpath(crashes, old); recursive = true), filter(old -> startswith(old, prefix) && old != name, readdir(crashes)))
        journal = mkpath(joinpath(crashes, name))
        crash = unfinished(records(journal))
        isempty(crash) || println(stderr, crash_note(crash, journal))
        checked = Engine.report(Engine.analysis(found, flags, cache, journal, Sink(stderr, timings))...)
        # Journal that holds no crash serves no later run.
        isempty(unfinished(records(journal))) && rm(journal; recursive = true)
        checked
    end::Report
    warning = CLI.budget_warning(report)
    isnothing(warning) || println(stderr, warning)
    return report
end

"""Text of `report` as `corset check` prints it."""
Base.show(io::IO, ::MIME"text/plain", report::Report)::Nothing = CLI.write_report(io, report, "text")

end
