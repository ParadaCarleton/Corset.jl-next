# Lock that `Corset.check` holds on journals of one path (`Session.file_locked`). Own file: CI runs it on Windows too
# (`file lock - Windows` job), since Linux jobs never reach `LockFileEx` branch of `Session.try_lock`.

using Corset: Corset
using Corset.Session: file_locked
using Test: @test, @testset

@testset "session file lock" begin
    mktempdir() do directory
        path = joinpath(directory, "probe.lock")
        hold = "using Corset: Corset; Corset.Session.file_locked(() -> (println(\"held\"); flush(stdout); sleep(600)), ARGS[1], \"\", devnull)"
        holder = open(
            `$(Base.julia_cmd()) --code-coverage=none --startup-file=no --project=$(Base.active_project()) -e $hold $path`,
        )
        try
            @test readline(holder) == "held"
            notes = IOBuffer()
            waiting = @async file_locked(
                () -> :acquired, path, "other process holds lock", notes
            )
            # Note shows that waiter met held lock; then it polls. Write moves buffer position, so no bytes stay available.
            @test timedwait(() -> position(notes) > 0, 60) === :ok
            @test !istaskdone(waiting)
            # Kill as Julia abort ends process: kernel frees lock at once, with no stale age to wait out.
            kill(holder, Base.SIGKILL)
            @test timedwait(() -> istaskdone(waiting), 10) === :ok &&
                fetch(waiting) === :acquired
            @test String(take!(notes)) == "other process holds lock\n"
        finally
            kill(holder, Base.SIGKILL)
            close(holder)
        end
    end
end
