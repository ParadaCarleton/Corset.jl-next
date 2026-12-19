"""
`bang-convention` (F53, F86): method writes argument or global state without `!`, or `!` method writes nothing.

## Description
Reports package method whose function name has no `!`, but whose code writes caller-visible state (`missing`):
- memory of argument, of global, or of object no binding names;
- task-local storage.
IO, RNG, synchronization and iteration writes need no `!`.
Write to private global needs no `!`: binding is not public, no package method result holds its state, and code of
global's own package writes it: method there, or call to methods there only whose names have no `!`. Result holds
global's state when it holds global or binding of same object. Result that holds non-const binding of same package
may hold any global's state: package code can rebind it. Write into object of non-const global may reach any held
state: code can rebind global to it.
Write to non-const global of bits type (`global calls::Int += 1`) assigns binding and stays private.
Write into array of scratch field (`w.buffer .= x`) needs no `!`: each package method that reads field array refills
it first, and no method lets array escape, so caller sees no change.
Method added to Base function may write its subject (first argument not declared callable) when callers trust name
for it: IO function on `IO`, RNG function on `AbstractRNG`, `iterate` on stateful iterator, synchronization function.
Other writes there need `!` as above: `close` on type that is not `IO` writes what callers cannot see.
Reports package method of `!` function that compiler proves writes nothing, and whose result is new value (`spurious`).
Result `nothing`, argument, or value that holds or lies below argument passes: hook, or method with nothing to change.
`!!` functions (mutate when possible) and `sizehint!` (hint) pass.

## Rationale
Caller reads `!` as promise that call can change argument. Missing `!` hides write, and Corset name trust misses it in
callers too. Spurious `!` makes caller drop result, which holds new state.

## Example
```julia
normalize(v::Vector{Float64}) = (v ./= sum(v); v)
```

## Alternative
```julia
normalize!(v::Vector{Float64}) = (v ./= sum(v); v)
```

## Limitations
Fix is manual: rename definition, call sites and exports by hand.
Constructor and callable object pass: their name cannot take `!`. `__init__` passes: it sets state once, at load.
Macro passes: it owns expression it rewrites. `iterate` may write its state: loop passes state back and sees nothing else.
Write that only may happen (`possible`) gives no finding.
Global whose object sits inside container that package result holds (`const C = (A,)`) counts as private.
Global whose object package code hands to other module counts as private: rule does not follow object there.
`spurious` needs compiler proof of no write for every unit. Method that always throws on stand-ins passes.
Scratch proof treats array that caller hands to constructor as struct contents. Code outside package can read field.
"""
module BangConvention

using ...Facts

const NAME = Symbol("bang-convention")

"""Write kinds that need `!` (`effects.md`, `!` convention): memory and task-local storage."""
const STATE_KINDS = (EffectKind.memory, EffectKind.task_local)

"""`!` functions exempt from `spurious`: hint that may write nothing."""
const HINTS = (:sizehint!,)

"""Function `method` adds to: singleton function instance, or `nothing` for constructor or callable object."""
function method_function(method::Method)::Union{Nothing,Function}
    type = tuple_parameters(method.sig)[1]
    (type isa DataType && isdefined(type, :instance)) || return nothing
    callee = type.instance
    return callee isa Function ? callee : nothing
end

"""Globals whose state package method result holds (`aliases`): caller gets reference to it."""
returned_globals(effects::EffectsFacts)::Set{GlobalRef} = Set{GlobalRef}(
    ref for method in effects.methods for
    ref in map(root_global, method.aliases) if !isnothing(ref)
)

"""Object that global `ref` holds now; `nothing` when unassigned."""
held_object(ref::GlobalRef)::Union{Nothing,Some{Any}} =
    isdefinedglobal(ref.mod, ref.name) ? Some{Any}(getglobal(ref.mod, ref.name)) : nothing

"""
Whether write to `place` of global `ref` assigns binding itself: place has no steps, and binding type is bits type, so
no object sits there (`global calls::Int += 1`). Place without steps is also object that binding holds: `Ref`
contents (`COUNTER[] = 0`) and container writes (`push!(LOG, x)`) share it.
"""
function binding_write(ref::GlobalRef, place::Place.Type)::Bool
    steps = place_steps(place)
    return !isnothing(steps) &&
           isempty(steps) &&
           isbitstype(Core.get_binding_type(ref.mod, ref.name))
end

"""
Whether package method result can hold state that write to `place` of global `ref` changes: result holds `ref`, binding
of same object, or non-const binding of package of `ref`, which its code may rebind to any object later. Code can rebind
non-const `ref` to object that result holds, so write into its object may reach any held state. Bits binding
assignment reaches none.
"""
function exposed(ref::GlobalRef, place::Place.Type, returned::AbstractSet{GlobalRef})::Bool
    binding_write(ref, place) && return false
    ref in returned && return true
    !isempty(returned) && !isconst(ref.mod, ref.name) && return true
    held = held_object(ref)
    same(other::GlobalRef)::Bool = (
        object=held_object(other);
        !isnothing(held) && !isnothing(object) && something(object) === something(held)
    )
    return any(
        other ->
            (!isconst(other.mod, other.name) && same_package(other.mod, ref)) ||
            same(other),
        returned,
    )
end

"""Whether module `owner` belongs to package of global `ref`: same root module."""
same_package(owner::Module, ref::GlobalRef)::Bool =
    Base.moduleroot(owner) === Base.moduleroot(ref.mod)

"""
Whether code of package of `ref` makes write `access` of `method`: method belongs there, or call at write reaches methods
of that package only, whose names have no `!`. Other code holds reference to global, so global escapes its package.
Dependency `!` function promises visible write, so its caller needs `!` too.
"""
function own_write(method::MethodEffects, access::Access, ref::GlobalRef)::Bool
    same_package(method.site.method.module, ref) && return true
    hidden(callee::Method)::Bool =
        same_package(callee.module, ref) && !endswith(string(callee.name), '!')
    function hidden_call(call::CallFact)::Bool
        call.span == access.cause || return false
        callees = callee_methods(call.callee)
        return !isnothing(callees) && !isempty(callees) && all(hidden, callees)
    end
    return any(hidden_call, method.calls)
end

"""
Whether `access` of `method` writes private state: global of any module, not public, whose state no package result
holds, that code of its package writes (`own_write`).
"""
function private_write(
    method::MethodEffects, access::Access, returned::AbstractSet{GlobalRef}
)::Bool
    ref = root_global(access.place)
    isnothing(ref) && return false
    return !Base.ispublic(ref.mod, ref.name) &&
           !exposed(ref, access.place, returned) &&
           own_write(method, access, ref)
end

"""
Whether `access` of `method` writes array of scratch field (`lifecycle.md`, Field arrays): place is argument, then
field steps through declared concrete field types. Write to array object writes its elements. Each package reader
refills that array first.
"""
function scratch_write(
    method::MethodEffects, access::Access, scratch::AbstractSet{FieldKey}
)::Bool
    steps = place_steps(access.place)
    (isnothing(steps) || isempty(steps)) && return false
    # Argument at `position` is parameter `position + 1`: parameter 1 is called function.
    arguments = length(tuple_parameters(method.site.method.sig)) - 1
    position = findfirst(
        position -> place_root(access.place) == Root.Parameter(position + 1), 1:arguments
    )
    isnothing(position) && return false
    type = argument_type(method.site.method, something(position))
    key = nothing
    for step in steps
        # Parameter field (`inner::T` with `T <: Inner`) holds subtype of its bound.
        while type isa TypeVar
            type = type.ub
        end
        body = Base.unwrap_unionall(type)
        body isa DataType || return false
        isabstracttype(body) && return false
        name = findfirst(field -> step == Step.Field(field), fieldnames(body))
        isnothing(name) && return false
        field = fieldname(body, something(name))
        key, type = FieldKey(type_key(body), field), fieldtype(body, field)
    end
    return something(key) in scratch
end

"""
Whether `access` of `method` needs `!`: definite state write to argument, global or unnamed global state, not private
state, not scratch field write.
"""
function state_write(
    method::MethodEffects,
    access::Access,
    returned::AbstractSet{GlobalRef},
    scratch::AbstractSet{FieldKey},
)::Bool
    (access.kind in STATE_KINDS && access.confidence == Confidence.definite) || return false
    place_root(access.place) == Root.Parameter(1) && return false
    return !private_write(method, access, returned) &&
           !scratch_write(method, access, scratch)
end

"""Whether `access` of `iterate` method writes iteration state: loop that passes state back owns it."""
iteration_state(access::Access)::Bool = place_root(access.place) == Root.Parameter(3)

"""Whether name trust covers `access` of `method`: write to subject of method of name-trust function (`name_writes`)."""
function trusted_write(method::MethodEffects, access::Access)::Bool
    method.name_writes || return false
    position = subject_position(method.site.method)
    return !isnothing(position) &&
           place_root(access.place) == Root.Parameter(something(position) + 1)
end

"""Fix for method of `callee`: rename for package function, manual change of method for function of other module."""
function rename_fix(
    callee::Function, modules::AbstractVector{Module}, own::String, other::String
)::Fix
    return manual_fix(parentmodule(callee) in modules ? own : other)
end

"""`missing` finding for `method` of `callee` with first definite state write `access`."""
function missing_finding(
    method::MethodEffects, callee::Function, access::Access, modules::AbstractVector{Module}
)::Finding
    name, text = string(nameof(callee)::Symbol),
    place_text(method.site.method, access.place)
    return Finding(
        NAME,
        :missing,
        Confidence.definite,
        "method of `$name` writes `$text`, but name has no `!`",
        Label(name_span(method.site), "name has no `!`"),
        [Label(access.cause, "writes `$text`")],
        "caller reads name without `!` as promise that call changes nothing it can see",
        rename_fix(
            callee,
            modules,
            "rename `$name` to `$(name)!`, with call sites",
            "copy argument before write, or move write to `!` function",
        ),
    )
end

"""`spurious` finding for `method` of `!` function `callee` that writes nothing and returns new value."""
function spurious_finding(
    method::MethodEffects, callee::Function, modules::AbstractVector{Module}
)::Finding
    name = string(nameof(callee)::Symbol)
    return Finding(
        NAME,
        :spurious,
        Confidence.definite,
        "method of `$name` writes nothing, but name ends in `!`",
        Label(name_span(method.site), "`!` promises write"),
        [Label(method.site.span, "compiler proves no write; result is new value")],
        "caller trusts `!` and drops result, which holds new state",
        rename_fix(
            callee,
            modules,
            "rename `$name` to `$(chop(name))`, with call sites",
            "write argument that `$name` promises to change",
        ),
    )
end

"""Findings of package methods that break `!` convention, in method order."""
function findings(facts::FactSet)::Vector{Finding}
    effects, package, lifecycle = facts.effects, facts.package, facts.lifecycle
    modules, found, scratch = package.modules, Finding[], Set{FieldKey}(lifecycle.scratch)
    returned = returned_globals(effects)
    for method in effects.methods
        callee = method_function(method.site.method)
        isnothing(callee) && continue
        name = string(nameof(callee)::Symbol)
        (startswith(name, '#') || startswith(name, '@') || name == "__init__") && continue
        if method.name_writes && endswith(name, "!")
            (endswith(name, "!!") || nameof(callee) in HINTS) && continue
            method.effect_free &&
                isempty(method.writes) &&
                method.new_result &&
                push!(found, spurious_finding(method, callee, modules))
        else
            # Flag, not `callee`: closure over function value compiles once per function.
            iterating = callee === iterate
            # Base names higher-order functions without `!` (`map`, `foreach`): callable argument owns its writes.
            kept = [
                access for access in method.writes if !access.callback &&
                    state_write(method, access, returned, scratch) &&
                    !trusted_write(method, access) &&
                    !(iterating && iteration_state(access))
            ]
            writes = sort(kept; by=access -> access.cause.first_byte)
            isempty(writes) ||
                push!(found, missing_finding(method, callee, first(writes), modules))
        end
    end
    return found
end

const ENTRY = RuleEntry(NAME, Group.correctness, [53, 86], Stage.lifecycle, findings)

end
