# Lowered-code prefilter of offset inference: lowered calls that pass stand-in array or index. Typed code can miss them.

"""
Whether lowered `calls` pass array stand-in to open callee, function of `modules`, or function they add method to.
`aliases` (`lowered_aliases`) resolve array and callee aliases. `signature` gives argument types.
"""
function lowered_passes(
    aliases::AbstractDict{Any,<:AbstractSet{Any}},
    calls::AbstractVector{Expr},
    arguments::Integer,
    @nospecialize(signature::Type),
    modules::AbstractSet{Module},
)::Bool
    parameters = (Base.unwrap_unionall(signature)::DataType).parameters
    arrays = Set{Any}(
        Core.SlotNumber(position) for
        position in eachindex(parameters) if array_stand_in_type(parameters[position])
    )
    isempty(arrays) && return false
    # Only callee that takes array resolves, so check stays cheap.
    for call in calls
        any(
            @nospecialize(operand) -> !isdisjoint(lowered_roots(aliases, operand), arrays),
            @view(call.args[2:end]),
        ) || continue
        callees = callee_globals(aliases, call.args[1], arguments)
        # Callee that can be call result or argument (`getfield(M, :f)(xs, 1)`) can be package function.
        isa_variant(callees, CalleeGlobals.Open) && return true
        any(
            callee ->
                isdefined(callee.mod, callee.name) &&
                package_function(getglobal(callee.mod, callee.name), modules),
            known_globals(callees),
        ) && return true
    end
    return false
end

"""
Globals and slots that each slot or SSA value of lowered `code` can hold. Slot assignments and reads carry function
aliases (`g = getindex`) and array aliases (`ys = xs`). Call result holds slots of its operands: it can keep their
axes (`copy(xs)`). Rounds run until no set grows, so loops count.
"""
function lowered_aliases(code::AbstractVector{Any})::Dict{Any,Set{Any}}
    aliases = Dict{Any,Set{Any}}()
    grown = true
    while grown
        grown = false
        for (index, statement) in enumerate(code)
            target =
                statement isa Expr && statement.head === :(=) ? statement.args[1] :
                Core.SSAValue(index)
            found = lowered_roots(
                aliases,
                statement isa Expr && statement.head === :(=) ? statement.args[2] :
                statement,
            )
            isempty(found) && continue
            held = get!(Set{Any}, aliases, target)
            issubset(found, held) && continue
            union!(held, found)
            grown = true
        end
    end
    return aliases
end

"""Root of computed value with no known global name, such as `getfield(M, :f)` result or closure."""
struct Computed end

"""Only `Computed` value."""
const COMPUTED = Computed()

"""
Globals and slots reachable from lowered `operand` through `aliases` (`lowered_aliases`). Slots also hold themselves.
Call results and constructed objects hold `COMPUTED`.
"""
function lowered_roots(
    aliases::AbstractDict{Any,<:AbstractSet{Any}}, @nospecialize(operand::Any)
)::Set{Any}
    operand isa GlobalRef && return Set{Any}([operand])
    operand isa Core.SlotNumber &&
        return union(Set{Any}([operand]), get(aliases, operand, Set{Any}()))
    operand isa Core.SSAValue && return get(aliases, operand, Set{Any}())
    operand isa Expr || return Set{Any}()
    operand.head in (:new, :splatnew) && return Set{Any}([COMPUTED])
    operand.head === :call || return Set{Any}()
    # Nested loop keeps `Set` iteration state `Int`; `Iterators.Flatten` state infers `Any`, which package methods invalidate.
    roots = Set{Any}([COMPUTED])
    for argument in @view(operand.args[2:end]), root in lowered_roots(aliases, argument)
        root isa Core.SlotNumber && push!(roots, root)
    end
    return roots
end

"""Call expressions of lowered `code`: call statements and calls whose value slot assignment takes (`_4 = f(x)`)."""
lowered_calls(code::AbstractVector{Any})::Vector{Expr} = Expr[
    call for statement in code for call in
    (statement isa Expr && statement.head === :(=) ? statement.args[2] : statement,) if
    call isa Expr && call.head === :call
]

"""
Known globals of lowered callee. `Open` also allows unknown alternatives, such as call results or argument slots.
"""
@data CalleeGlobals begin
    Open(Set{GlobalRef})
    Only(Set{GlobalRef})
end

"""Globals that lowered `callee` operand can be, through `aliases` (`lowered_aliases`); first `arguments` slots are open."""
function callee_globals(
    aliases::AbstractDict{Any,<:AbstractSet{Any}},
    @nospecialize(callee::Any),
    arguments::Integer,
)::CalleeGlobals.Type
    roots = lowered_roots(aliases, callee)
    globals = Set{GlobalRef}(root for root in roots if root isa GlobalRef)
    isempty(globals) && return CalleeGlobals.Open(globals)
    unresolved = any(
        root -> root === COMPUTED || (root isa Core.SlotNumber && root.id <= arguments),
        roots,
    )
    return unresolved ? CalleeGlobals.Open(globals) : CalleeGlobals.Only(globals)
end

"""Known globals of `found`, including when callee is open."""
function known_globals(found::CalleeGlobals.Type)::Set{GlobalRef}
    return @match found begin
        CalleeGlobals.Only(globals) => globals
        CalleeGlobals.Open(globals) => globals
    end
end

"""Whether signature `parameter` is array type that holds stand-in."""
array_stand_in_type(@nospecialize(parameter::Any))::Bool =
    parameter isa Type && parameter <: AbstractArray && holds_stand_in(parameter)

"""Whether `callee` is function of `modules`, or function they add method to."""
function package_function(@nospecialize(callee::Any), modules::AbstractSet{Module})::Bool
    callee isa Function || return false
    parentmodule(callee) in modules && return true
    return any(method -> method.module in modules, methods(callee))
end

"""
Whether lowered code of `method` calls indexing function (`INDEXING`) or passes array stand-in to open or package call
(`lowered_passes`). Typed code can miss both: inference with one-based stand-in drops branch on `firstindex(x) == 1`.
Both checks share one alias analysis.
"""
function lowered_reaches(
    method::Method, @nospecialize(signature::Type), modules::AbstractSet{Module}
)::Bool
    # Method without source (built from `CodeInfo`) can index: infer again.
    isdefined(method, :source) || return true
    code = Base.uncompressed_ast(method).code
    aliases = lowered_aliases(code)
    calls = lowered_calls(code)
    indexing(callee::GlobalRef)::Bool =
        isdefined(callee.mod, callee.name) &&
        haskey(INDEXING, getglobal(callee.mod, callee.name))
    # Unknown alternatives alone do not imply indexing. Known indexing alternatives still count.
    any(
        call -> any(
            indexing, known_globals(callee_globals(aliases, call.args[1], method.nargs))
        ),
        calls,
    ) && return true
    return lowered_passes(aliases, calls, method.nargs, signature, modules)
end
