#! format: off
include("geometry.jl")
include("solvers.jl")
include("./geometry.jl")
include(joinpath(@__DIR__, "solvers.jl"))
include(joinpath("ext", "plots.jl"))
include(joinpath("ext", "plots.jl"))
include(raw"meshes.jl")
include("meshes.jl")
includet("render.jl")
include("render.jl")
include(identity, "positive.jl")

# Platform test differs between hosts: branch may run.
@static if Sys.iswindows()
    include("solvers.jl")
end
