# Temporary probe: prints internal error of precompile workload command on Windows.
using Corset: Corset
directory = mktempdir()
write(joinpath(directory, "Project.toml"), "[preferences.Corset]\nkind = \"library\"\n")
script = joinpath(directory, "sample.jl")
write(script, Corset.SAMPLE)
for args in (["check", script, "--format", "text"], ["check", script, "--format", "json"], ["fix", script], ["baseline", script], ["explain", "approx-zero"])
    out, err = IOBuffer(), IOBuffer()
    code = Corset.CLI.execute(args, out, err; launch = false, cache = joinpath(directory, "cache"))
    println("=== ", join(args, ' '), " => ", code)
    code in (0, 1) || (println(String(take!(err))); println(first(String(take!(out)), 2000)))
end
