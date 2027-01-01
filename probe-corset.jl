include("invalidated.jl")
using Corset
report("ErrorTypes after Corset", invalidated(() -> Core.eval(Main, :(using ErrorTypes: ErrorTypes))))
