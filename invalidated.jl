"""Distinct method instances that loading `name` invalidates."""
function invalidated(load)
    log = ccall(:jl_debug_method_invalidation, Any, (Cint,), 1)
    load()
    ccall(:jl_debug_method_invalidation, Any, (Cint,), 0)
    return unique!([item for item in log if item isa Core.MethodInstance])
end
function report(name, found)
    println("CASE invalidated by ", name, ": ", length(found))
    for item in first(found, 12)
        println("CASE    ", first(sprint(show, item), 180))
    end
end
