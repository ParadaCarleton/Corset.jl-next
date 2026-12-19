# Invalidation: methods that target packages add must leave Corset compiled code valid, or relaunched process infers it again.

using Test: @test, @testset

@testset "invalidation" begin
    directory = joinpath(@__DIR__, "fixtures", "invalidation")
    probe = `$(Base.julia_cmd()) --code-coverage=none --startup-file=no --project=$(Base.active_project()) $(joinpath(directory, "probe.jl")) $(joinpath(directory, "Invalidator.jl"))`
    lines = readlines(pipeline(probe; stderr))
    count_of(tag::String)::Int = parse(Int, chopprefix(only(filter(startswith(tag * " "), lines)), tag * " "))
    # Fixture that invalidates nothing would prove nothing.
    @test count_of("total") > 0
    # Wrapper holds Corset's one edge into native Compiler code (`Interpreters.native`), so it goes stale with that code.
    stale = filter(line -> startswith(line, "corset ") && !startswith(line, "corset MethodInstance for Corset.Interpreters.native_method("), lines)
    @test isempty(stale)
    # Native code for Corset interpreter recompiles on first check after load: 25 instances measured on Julia 1.13.4.
    @test count_of("native") <= 50
end
