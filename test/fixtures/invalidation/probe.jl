# Print each Corset method instance that loading file ARGS[1] invalidates (`corset`), count of other instances for Corset
# interpreter (`native`), and count of all invalidated instances (`total`). Instance whose invalidated callee lies outside
# Corset names it after `<-`: barrier on that call cuts chain.
using Corset: Corset
using SnoopCompileCore: @snoop_invalidations

invalidations = @snoop_invalidations include(ARGS[1])
corset(instance::Core.MethodInstance)::Bool = instance.def isa Method && Base.moduleroot(instance.def.module) === Corset
log = invalidations.logedges
# Instance followed by `Int32` depth sits below latest instance one level up: that one is its invalidated callee.
latest, callees = Dict{Int32, Core.MethodInstance}(), Dict{Core.MethodInstance, Core.MethodInstance}()
for (index, entry) in enumerate(log)
    entry isa Core.MethodInstance || continue
    depth = index < length(log) && log[index + 1] isa Int32 ? log[index + 1]::Int32 : Int32(0)
    latest[depth] = entry
    haskey(latest, depth - Int32(1)) && !haskey(callees, entry) && (callees[entry] = latest[depth - Int32(1)])
end
instances = unique(entry for entry in [log; invalidations.logmeths] if entry isa Core.MethodInstance)
for instance in instances
    corset(instance) || continue
    callee = get(callees, instance, nothing)
    println("corset ", instance, isnothing(callee) || corset(callee) ? "" : "  <- $callee")
end
for_interpreter(instance::Core.MethodInstance)::Bool = occursin("Corset.Interpreters.Interpreter", string(instance.specTypes))
println("native ", count(instance -> !corset(instance) && for_interpreter(instance), instances))
println("total ", length(instances))
