# Compilation counts: tests that code compiles once, independent of how many types it handles.

"""Whether module `inner` is `outer` or nested inside it."""
inside(inner::Module, outer::Module)::Bool =
    inner === outer || (parentmodule(inner) !== inner && inside(parentmodule(inner), outer))

"""Specializations of methods that `modules` and their submodules define, closures included."""
function specializations(modules::Module...)::Int
    total = Ref(0)
    Base.visit(Core.methodtable) do method
        any(mod -> inside(method.module, mod), modules) &&
            (total[] += count(!isnothing, Base.specializations(method)))
    end
    return total[]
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

"""Specializations of methods that `modules` and their submodules define, with and without machine code."""
function specialized(modules::Module...)::Vector{Core.MethodInstance}
    found = Core.MethodInstance[]
    Base.visit(Core.methodtable) do method
        if any(mod -> inside(method.module, mod), modules)
            append!(
                found,
                (
                    instance for instance in Base.specializations(method) if
                    instance isa Core.MethodInstance
                ),
            )
        end
    end
    return found
end
