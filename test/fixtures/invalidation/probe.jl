# Print invalidated native Corset instances, then count all invalidated native instances.
# Instance whose invalidated callee lies outside Corset names it after `<-`: barrier on that call cuts chain.
using Corset: Corset
using SnoopCompileCore: @snoop_invalidations

invalidations = @snoop_invalidations include(ARGS[1])
corset(instance::Core.MethodInstance)::Bool =
    instance.def isa Method && Base.moduleroot(instance.def.module) === Corset
# Instance with no code instance in Julia cache only holds entries of Corset inference cache, which each process starts
# empty: Julia never inferred it, so its loss costs no inference.
native(instance::Core.MethodInstance)::Bool = isdefined(instance, :cache)
log = invalidations.logedges
# Instance followed by `Int32` depth sits below latest instance one level up: that one is its invalidated callee.
latest, callees = Dict{Int32,Core.MethodInstance}(),
Dict{Core.MethodInstance,Core.MethodInstance}()
for (index, entry) in enumerate(log)
    entry isa Core.MethodInstance || continue
    depth =
        index < length(log) && log[index + 1] isa Int32 ? log[index + 1]::Int32 : Int32(0)
    latest[depth] = entry
    haskey(latest, depth - Int32(1)) &&
        !haskey(callees, entry) &&
        (callees[entry] = latest[depth - Int32(1)])
end
instances = unique(
    entry for
    entry in [log; invalidations.logmeths] if entry isa Core.MethodInstance && native(entry)
)
for instance in instances
    corset(instance) || continue
    callee = get(callees, instance, nothing)
    println(instance, isnothing(callee) || corset(callee) ? "" : "  <- $callee")
end
println(length(instances))
