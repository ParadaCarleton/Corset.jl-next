# Bytes and compile time of repeated `Corset.check` on tiny package. ARGS: arm name, `plain` or `invalidated`.
using Corset: Corset
using Profile: Profile
using Scratch: Scratch
function sample(parent::String, name::String, code::String)::String
    root = mkpath(joinpath(parent, name, "src"))
    write(joinpath(parent, name, "Project.toml"), "name = \"$name\"\nuuid = \"$(Base.UUID(rand(UInt128)))\"\n\n[preferences.Corset]\nkind = \"library\"\n")
    write(joinpath(root, "$name.jl"), code)
    return dirname(root)
end
function measure(arm::String, mode::String)::Nothing
    scratch = mktempdir(; prefix=".jl_")
    Scratch.with_scratch_directory(scratch) do
        cache = joinpath(scratch, "cache")
        root = sample(scratch, "SessionSample", "module SessionSample\n\"\"\"Whether `x` is zero.\"\"\"\nnear(x::Float64)::Bool = x ≈ 0\nend\n")
        push!(LOAD_PATH, root)
        for round in 1:4
            run = @timed Corset.check(root; cache)
            println("WARM $arm $mode round $round bytes $(run.bytes) compile $(round_text(run.compile_time)) recompile $(round_text(run.recompile_time)) total $(round_text(run.time))")
        end
        mode == "plain" || return nothing
        Profile.Allocs.clear()
        Profile.Allocs.@profile sample_rate = 1 Corset.check(root; cache)
        totals = Dict{String,Tuple{Int,Int}}()
        for allocation in Profile.Allocs.fetch().allocs
            frame = findfirst(f -> !f.from_c && occursin("/src/", string(f.file)) && occursin("Corset", string(f.file)) || occursin("/w/src/", string(f.file)) || occursin("/base/src/", string(f.file)), allocation.stacktrace)
            place = isnothing(frame) ? "outside" : (f = allocation.stacktrace[frame]; "$(f.func) $(basename(string(f.file))):$(f.line)")
            count, bytes = get(totals, place, (0, 0))
            totals[place] = (count + 1, bytes + allocation.size)
        end
        println("PROFILE $arm total ", sum(last, values(totals)))
        for (place, (count, bytes)) in first(sort!(collect(totals); by=pair -> -pair[2][2]), 40)
            println("PROFILE $arm $bytes bytes $count allocs  $place")
        end
    end
    return nothing
end
round_text(seconds::Real)::String = string(round(seconds; digits=3))
ARGS[2] == "invalidated" && include(joinpath(pwd(), "test/fixtures/invalidation/Invalidator.jl"))
measure(ARGS[1], ARGS[2])
