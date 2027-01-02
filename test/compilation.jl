# Compilation counts: tests that code compiles once, independent of how many types it handles.

"""Whether module `inner` is `outer` or nested inside it."""
inside(inner::Module, outer::Module)::Bool =
    inner === outer || (parentmodule(inner) !== inner && inside(parentmodule(inner), outer))

"""Specializations of methods that `modules` and their submodules define, closures included."""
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

"""
Specializations that methods of `modules` have now and lack in `known` (`known_specializations`). Empty when code that ran
in between compiled before: failed test names each method that compiled again.
"""
added_specializations(
    known::Base.IdSet{Core.MethodInstance}, modules::Module...
)::Vector{Core.MethodInstance} =
    filter(instance -> !(instance in known), specialized(modules...))

"""Specializations that methods of `modules` have now, for `added_specializations`."""
function known_specializations(modules::Module...)::Base.IdSet{Core.MethodInstance}
    # This comparison compiles its own code first, so second count holds that code.
    added_specializations(
        Base.IdSet{Core.MethodInstance}(specialized(modules...)), modules...
    )
    return Base.IdSet{Core.MethodInstance}(specialized(modules...))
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
