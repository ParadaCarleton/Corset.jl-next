# Invalidation: methods that target packages add must leave Corset compiled code valid, or relaunched process infers it again.

using Test: @test, @testset

@testset "invalidation" begin
    directory = joinpath(@__DIR__, "fixtures", "invalidation")
    probe = `$(Base.julia_cmd()) --code-coverage=none --startup-file=no --project=$(Base.active_project()) $(joinpath(directory, "probe.jl")) $(joinpath(directory, "Invalidator.jl"))`
    lines = readlines(pipeline(probe; stderr))
    # The fixture must invalidate native inference before it can check preservation of Corset's native results.
    @test parse(Int, last(lines)) > 0
    stale = lines[1:(end - 1)]
    # Failed test cuts long vector short: print each method, and compare count.
    foreach(method -> println(stderr, "invalidated: ", method), stale)
    @test length(stale) == 0
end
