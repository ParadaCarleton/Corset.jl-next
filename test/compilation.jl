# Compilation counts: tests that code compiles once, independent of how many types it handles.

"""Whether module `inner` is `outer` or nested inside it."""
inside(inner::Module, outer::Module)::Bool =
    inner === outer || (parentmodule(inner) !== inner && inside(parentmodule(inner), outer))

const COUNTED = Ref(Base.IdSet{Core.MethodInstance}())
const COUNTS = Ref(-2)

"""Specializations of methods of `modules`. Every second call logs instances that call before it did not see."""
function specializations(modules::Module...)::Int
    # Two calls first, so that code of this function is compiled before it counts.
    COUNTS[] == -2 && (COUNTS[] = -1; specializations(modules...); specializations(modules...); COUNTS[] = 0)
    found = Core.MethodInstance[]
    Base.visit(Core.methodtable) do method
        any(mod -> inside(method.module, mod), modules) || return nothing
        for instance in Base.specializations(method)
            isnothing(instance) || push!(found, instance)
        end
    end
    fresh = Core.MethodInstance[instance for instance in found if !(instance in COUNTED[])]
    COUNTED[] = Base.IdSet{Core.MethodInstance}(found)
    COUNTS[] < 0 && return length(found)
    COUNTS[] += 1
    if iseven(COUNTS[])
        open(joinpath(get(ENV, "GITHUB_WORKSPACE", pwd()), "out", "guards.log"), "a") do io
            println(io, "CALL ", COUNTS[], " new ", length(fresh))
            foreach(instance -> println(io, "NEW ", first(string(instance), 900)), first(fresh, 100))
        end
    end
    return length(found)
end

"""Whether some code instance of `instance` holds machine code: inference alone leaves none."""
function compiled(instance::Core.MethodInstance)::Bool
    code = isdefined(instance, :cache) ? instance.cache : nothing
    while !isnothing(code)
        (@atomic :acquire code.invoke) == C_NULL || return true
        code = isdefined(code, :next) ? (@atomic :acquire code.next) : nothing
    end
    return false
end

"""
Compiled specializations of methods that `modules` and their submodules define. Inference of target code adds
specializations to `Base` without machine code, so this count keeps only what ran.
"""
function compiled_specializations(modules::Module...)::Vector{Core.MethodInstance}
    found = Core.MethodInstance[]
    Base.visit(Core.methodtable) do method
        any(mod -> inside(method.module, mod), modules) || return nothing
        append!(
            found,
            (
                instance for instance in Base.specializations(method) if
                !isnothing(instance) && compiled(instance)
            ),
        )
    end
    return found
end
