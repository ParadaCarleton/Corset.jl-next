using Corset: Corset
using Corset.Session:
    tracking, revision, session_cache, journal_prefix, journal_lock, file_locked, crash_note
using Corset.Inference: open_journal, record!, start_record
using Scratch: Scratch
using Test: @test, @testset, @test_throws

@testset "session tracking" begin
    # Modes: 0 off, 1 user code, 2 all code, 3 code under tracked path.
    @test !tracking(0, 0, "", "/pkg")
    @test tracking(1, 0, "", "/pkg") && tracking(0, 2, "", "/pkg")
    @test tracking(3, 0, "/pkg/src", "/pkg") && tracking(0, 3, "/pkg", "/pkg/src/a.jl")
    @test !tracking(3, 3, "/corset/src", "/pkg")
end

@testset "session crash note" begin
    @test occursin(
        "crashed during 2 inferences at once; check runs each alone",
        crash_note(
            [start_record("a", "f()", false), start_record("b", "g()", false)], "/journal"
        ),
    )
end

"""Stderr text and result of `f`."""
function with_stderr(f::Function)::Tuple{String,Any}
    path, io = mktemp()
    result = try
        redirect_stderr(f, io)
    finally
        close(io)
    end
    return read(path, String), result
end

"""Library package `name` in `parent` with source `code`; returns its root and source file."""
function sample_package(parent::String, name::String, code::String)::Tuple{String,String}
    root = mkpath(joinpath(parent, name, "src"))
    write(
        joinpath(parent, name, "Project.toml"),
        "name = \"$name\"\nuuid = \"$(Base.UUID(rand(UInt128)))\"\n\n[preferences.Corset]\nkind = \"library\"\n",
    )
    source = joinpath(root, "$name.jl")
    write(source, code)
    return dirname(root), source
end

"""Journal names under `crashes` of in-process runs on `root`."""
journals(crashes::String, root::String)::Vector{String} =
    filter(startswith(journal_prefix(realpath(root))), readdir(crashes))

@testset "session check" begin
    mktempdir(@__DIR__; prefix=".jl_") do scratch
        Scratch.with_scratch_directory(scratch) do
            crashes, cache = Scratch.get_scratch!(Corset, "crashes"),
            joinpath(scratch, "cache")
            root, source = sample_package(
                scratch,
                "SessionSample",
                "module SessionSample\n\"\"\"Whether `x` is zero.\"\"\"\nnear(x::Float64)::Bool = x ≈ 0\nend\n",
            )
            # Journal of earlier revision with crash: first check drops it and prints no note.
            stale = joinpath(crashes, journal_prefix(realpath(root)) * "0"^16)
            opened = open_journal(mkpath(stale))
            record!(opened, start_record("key", "near(::Float64)", true))
            close(opened.io)
            plain, _ = sample_package(
                scratch,
                "PlainSample",
                "__precompile__(false)\nmodule PlainSample\n\"\"\"Twice `x`.\"\"\"\ntwice(x::Int)::Int = 2x\nend\n",
            )
            append!(LOAD_PATH, [root, plain])
            try
                cold_err, cold = with_stderr(() -> @timed Corset.check(root; cache))
                text = repr(MIME"text/plain"(), cold.value)
                @test !occursin("earlier session", cold_err)
                # Report shows as `corset check` text of same analysis.
                @test text ==
                      sprint(Corset.CLI.write_report, Corset.Engine.check(root), "text") &&
                    occursin("approx-zero", text)
                # In-process checks and `corset check` keep separate caches.
                @test session_cache() != Corset.Cache.directory()
                # Run without crash leaves no journal.
                @test isempty(journals(crashes, root))
                # Second check reads cached analysis.
                warm = @timed Corset.check(root; cache)
                println(
                    "session check allocations: cold ", cold.bytes, ", warm ", warm.bytes
                )
                # Warm check measured 10.1 MB (cold 3.7 GB) on laptop.
                @test repr(MIME"text/plain"(), warm.value) == text
                @test warm.bytes <= 2 * 10_070_528
                # Session that checks same path holds journal lock: check waits, since its in-flight start reads as crash.
                release, held = Channel{Nothing}(1), Channel{Nothing}(1)
                holder = @async file_locked(
                    () -> (put!(held, nothing); take!(release)),
                    journal_lock(realpath(root)),
                    "holder waits",
                    devnull,
                )
                @test timedwait(() -> isready(held), 10) === :ok
                note = "corset: other session checks $(realpath(root)); waiting for it"
                waited = mktemp() do log, io
                    waiting = @async redirect_stderr(() -> Corset.check(root; cache), io)
                    # Note shows that check met held lock; `file_locked` flushes it.
                    @test timedwait(() -> occursin(note, read(log, String)), 120) === :ok &&
                        !istaskdone(waiting)
                    put!(release, nothing)
                    @test timedwait(() -> istaskdone(waiting) && istaskdone(holder), 60) ===
                        :ok
                    fetch(waiting)
                end
                @test repr(MIME"text/plain"(), waited) == text
                # Crash of earlier session at this revision stays in journal: check notes it and keeps journal.
                journal = joinpath(
                    crashes,
                    journal_prefix(realpath(root)) * revision(
                        last(Corset.Engine.inputs(realpath(root), Corset.Config.Flags()))
                    ),
                )
                opened = open_journal(mkpath(journal))
                record!(opened, start_record("key", "near(::Float64)", true))
                close(opened.io)
                err, _ = with_stderr(() -> Corset.check(root; cache))
                @test occursin(
                    "earlier session crashed inferring near(::Float64); check skips it", err
                ) && isdir(journal)
                # Method that session adds at REPL to package function: check describes files.
                sample = only(
                    filter(
                        loaded -> nameof(loaded) === :SessionSample,
                        collect(values(Base.loaded_modules)),
                    ),
                )
                # REPL parse puts prompt name in every line node; quoted definition names this file instead.
                swap(part) =
                    if part === :SAMPLE
                        sample
                    elseif part isa Expr
                        Expr(part.head, map(swap, part.args)...)
                    else
                        part
                    end
                Core.eval(
                    Main,
                    swap(
                        Base.parse_input_line(
                            "SAMPLE.near(x::Int)::Bool = x == 0"; filename="REPL[1]"
                        ),
                    ),
                )
                # Check without cache loads copy; copy run alone retires copy methods.
                err, report = with_stderr(
                    () -> Corset.check(root; cache=nothing, timings=true)
                )
                @test occursin("stage copy retire", err)
                @test repr(MIME"text/plain"(), report) == text
                # Edit after load: check reads copy of edited text, and loaded package keeps old code.
                write(source, replace(read(source, String), "x ≈ 0" => "iszero(x)"))
                @test revision(
                    last(Corset.Engine.inputs(realpath(root), Corset.Config.Flags()))
                ) != last(split(basename(journal), '-'))
                @test !occursin(
                    "approx-zero", repr(MIME"text/plain"(), Corset.check(root; cache))
                )
                # Package without image: first check loads it, later check reads copy of edited text.
                @test !occursin(
                    "approx-zero", repr(MIME"text/plain"(), Corset.check(plain; cache))
                )
                plain_source = joinpath(plain, "src", "PlainSample.jl")
                write(
                    plain_source,
                    replace(
                        read(plain_source, String),
                        "twice(x::Int)::Int = 2x" => "twice(x::Int)::Int = 2x\nhalf(x::Float64) = x ≈ 0",
                    ),
                )
                @test occursin(
                    "approx-zero", repr(MIME"text/plain"(), Corset.check(plain; cache))
                )
            finally
                filter!(path -> !startswith(path, scratch), LOAD_PATH)
            end
        end
    end
end

@testset "session copy reads store" begin
    mktempdir(@__DIR__; prefix=".jl_") do scratch
        Scratch.with_scratch_directory(scratch) do
            cache = joinpath(scratch, "cache")
            code = """
            module StoreSample
            \"\"\"Box of one count.\"\"\"
            struct Box
                count::Int
            end
            \"\"\"Count in `box`; untyped, so only calls give it types.\"\"\"
            inner(box) = box.count
            \"\"\"Count in `box`, through `inner`.\"\"\"
            outer(box::Box)::Int = inner(box)
            \"\"\"Edit target.\"\"\"
            other(x::Int)::Int = x
            end
            """
            root, source = sample_package(scratch, "StoreSample", code)
            push!(LOAD_PATH, root)
            try
                Corset.check(root; cache)
                write(
                    source,
                    replace(code, "other(x::Int)::Int = x" => "other(x::Int)::Int = 2x"),
                )
                # Copy check reads stored entries of unedited methods; their types name copy, as fresh check gives.
                stored = repr(MIME"text/plain"(), Corset.check(root; cache))
                fresh = repr(MIME"text/plain"(), Corset.check(root; cache=nothing))
                stored == fresh ||
                    println("stored report:\n", stored, "\nfresh report:\n", fresh)
                @test stored == fresh
            finally
                filter!(path -> !startswith(path, scratch), LOAD_PATH)
            end
        end
    end
end
