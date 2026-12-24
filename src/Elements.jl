"""
`inference` stage scan for containers built with element type that is not concrete (`types.md`, Element types from
values; `abstract-element` fix).

Construction: typed literal (`T[a, b]`, `getindex(T, a, b)`), typed comprehension, and constructor of `HELD` container
type with written element type (`Dict{K, V}(pairs)`, `Vector{T}()`). Comprehension with filter lowers to
`collect(T, generator)`; comprehension without one lowers to `Base._array_for(T, itr, size)` and loop that stores each
value (`fills`). Scan records
values each one holds when built (`Contents`), types that later writes of unit store into it, and whether it escapes.
"""
module Elements

using ..Facts: Facts, Contents
using Moshi.Data: isa_variant
using ..Widening:
    statement_call,
    code_argextype,
    argument_type,
    statement_type,
    call_result!,
    reads!,
    temporary,
    MATCHES

const CC = Core.Compiler

"""Calls that store values into container at their first argument: their types count as written."""
const WRITERS = Base.IdSet{Any}([push!, pushfirst!, append!, prepend!, insert!, setindex!])

"""Calls that only read container at their arguments: container stays tracked."""
const READERS = Base.IdSet{Any}([
    iterate,
    length,
    isempty,
    getindex,
    haskey,
    first,
    last,
    size,
    axes,
    eachindex,
    firstindex,
    lastindex,
    isassigned,
    ===,
    !==,
    isnothing,
    isa,
    LinearIndices,
])

"""
Construction at statement `index`: container type it declares, values when built, types that later writes store, and
whether container escapes.
"""
const Built = @NamedTuple{
    index::Int,
    declared::Type,
    contents::Contents.Type,
    written::Vector{Type},
    converted::Vector{Type},
    escapes::Bool,
}

"""Container type that construction declares, and values it holds when built."""
const Declared = @NamedTuple{declared::Type, contents::Contents.Type}

"""
Whether syntax of `call` in `code` spells type of its container. `T[x]` and `T[x for x in xs]` lower to call of Base global in
place; `Vector{T}()` applies type parameters first. Call through other name (`getindex(Real, x)`, `RealList()`) does
neither: no literal or type application in source stands for it.
"""
function spelled(call::Expr, code::Core.CodeInfo)::Bool
    callee = call.args[1]
    callee isa GlobalRef && return true
    callee isa Core.SSAValue || return false
    applied = statement_call(code.code[callee.id])
    # Written call (`Core.apply_type(Vector, Real)`) loads its callee first.
    return !isnothing(applied) && applied.args[1] == GlobalRef(Core, :apply_type)
end

"""
Constructions in typed `code` with sparameter types `parameters` (`Built`), in statement order.
Add dependencies of untyped constructions to `edges`. `chosen`: unit signature is narrower than method signature.
"""
function constructions!(
    edges::AbstractVector{Any},
    code::Core.CodeInfo,
    parameters::AbstractVector{CC.VarState},
    chosen::Bool,
)::Vector{Built}
    found = Built[]
    uses = nothing
    for (index, statement) in enumerate(code.code)
        call = statement_call(statement)
        isnothing(call) && continue
        isnothing(uses) &&
            constant(call.args[1], code, parameters) === Base._array_for &&
            (uses = use_index(code))
        own = isnothing(uses) ? Int[] : fills(code, parameters, index, uses)
        construction = contents!(edges, call, code, parameters, index, chosen, own)
        (isnothing(construction) || !spelled(call, code)) && continue
        isnothing(uses) && (uses = use_index(code))
        narrowed =
            isa_variant(construction.contents, Contents.Untyped) ?
            construction.contents.type : nothing
        (; written, converted, escapes, overloaded) = writes!(
            edges, code, parameters, index, uses, narrowed, own
        )
        # Use that reaches package method at narrowed type would change behavior after fix.
        contents = overloaded ? Contents.Overloaded() : construction.contents
        push!(
            found,
            (
                index=index,
                declared=construction.declared,
                contents=contents,
                written=written,
                converted=converted,
                escapes=escapes,
            ),
        )
    end
    return found
end

"""Constant value of `argument` in typed `code`; `nothing` for argument without constant."""
function constant(
    @nospecialize(argument::Any),
    code::Core.CodeInfo,
    parameters::AbstractVector{CC.VarState},
)::Any
    found = code_argextype(argument, code, parameters)
    return found isa Core.Const ? found.val : nothing
end

"""Written element type of literal or comprehension at `argument`, when it is not `settled`; else `nothing`."""
function vague_type(
    @nospecialize(argument::Any),
    code::Core.CodeInfo,
    parameters::AbstractVector{CC.VarState},
)::Union{Nothing,Type}
    type = constant(argument, code, parameters)
    return type isa Type && !Facts.settled(type) ? type : nothing
end

"""Constructor `callee` with its `held` parameters free: `Vector{T}` gives `Vector`, `Dict{K, V}` gives `Dict`."""
function untyped_constructor(callee::DataType, held::Integer)::Type
    variables = [TypeVar(Symbol(:held, position)) for position in 1:held]
    return foldr(
        UnionAll,
        variables;
        init=callee.name.wrapper{variables...,callee.parameters[(held + 1):end]...},
    )
end

"""Inferred result of `callee` on argument types `arguments`. Add lookup and method dependencies to `edges`."""
function returned!(
    edges::AbstractVector{Any},
    @nospecialize(callee::Any),
    arguments::AbstractVector{<:Type},
)::Type
    types = Any[Core.Typeof(callee); arguments]
    push!(edges, Tuple{types...})
    return call_result!(edges, types)
end

"""Whether all known dispatch of `call` uses Base or Core methods. Open lookup gives no proof. Add lookup to `edges`."""
base_dispatch!(
    edges::AbstractVector{Any},
    call::Expr,
    code::Core.CodeInfo,
    parameters::AbstractVector{CC.VarState},
)::Bool = base_methods!(
    edges, Tuple{(argument_type(code, operand, parameters) for operand in call.args)...}
)

"""Whether all known dispatch of call with `signature` uses Base or Core methods. Record lookup edge."""
function base_methods!(edges::AbstractVector{Any}, @nospecialize(signature::Type))::Bool
    # Method added later for these types changes answer: lookup edge invalidates cached facts.
    push!(edges, signature)
    matches = Base._methods_by_ftype(signature, MATCHES, Base.get_world_counter())
    matches isa Vector || return false
    isempty(matches) && return false
    return all(match -> (match::Core.MethodMatch).method.module in (Base, Core), matches)
end

"""
Values of construction without element type: call of `callee` on argument `types`. `Overloaded` when package method
can take call, since its result need not match inferred container. Add dependencies to `edges`.
"""
function untyped!(
    edges::AbstractVector{Any}, @nospecialize(callee::Any), types::AbstractVector{<:Type}
)::Contents.Type
    arguments = Any[Core.Typeof(callee); types]
    base_methods!(edges, Tuple{arguments...}) || return Contents.Overloaded()
    return Contents.Untyped(call_result!(edges, arguments))
end

"""
Container type that `call` declares and values it puts in container (`Declared`).
Return `nothing` for call that builds no container, or one with `settled` element type.
Infer construction without element type for `Untyped`, and add its dependencies to `edges`. In `chosen` unit, other
callers can give literal values of other types, so literal of several values counts as `Promoting`.
"""
function contents!(
    edges::AbstractVector{Any},
    call::Expr,
    code::Core.CodeInfo,
    parameters::AbstractVector{CC.VarState},
    index::Integer,
    chosen::Bool,
    own::AbstractVector{<:Integer}=Int[],
)::Union{Nothing,Declared}
    argument(position::Integer)::Type = argument_type(code, call.args[position], parameters)
    callee = constant(call.args[1], code, parameters)
    element =
        length(call.args) >= 2 && callee in (getindex, collect, Base._array_for) ?
        vague_type(call.args[2], code, parameters) : nothing
    if callee === Base._array_for && !isnothing(element)
        base_dispatch!(edges, call, code, parameters) || return nothing
        declared = statement_type(code, index)
        declared isa DataType || return nothing
        declared <: Array{element} || return nothing
        return (declared=declared, contents=filled(code, parameters, declared, own))
    end
    if callee === getindex && !isnothing(element)
        base_dispatch!(edges, call, code, parameters) || return nothing
        values = Type[argument(position) for position in 3:length(call.args)]
        isempty(values) && return (declared=Vector{element}, contents=Contents.Empty())
        # Literal without element type promotes values of different types (`[1, 2.0]`): values change.
        (allequal(values) && (length(values) == 1 || !chosen)) ||
            return (declared=Vector{element}, contents=Contents.Promoting())
        return (declared=Vector{element}, contents=untyped!(edges, Base.vect, values))
    end
    if callee === collect && !isnothing(element) && length(call.args) == 3
        base_dispatch!(edges, call, code, parameters) || return nothing
        declared = statement_type(code, index)
        declared isa DataType || return nothing
        declared <: Array{element} || return nothing
        return (declared=declared, contents=untyped!(edges, collect, Type[argument(3)]))
    end
    callee isa DataType || return nothing
    held = get(Facts.HELD, callee.name, 0)
    (held == 0 || all(Facts.settled, callee.parameters[1:held])) && return nothing
    base_dispatch!(edges, call, code, parameters) || return nothing
    (length(call.args) == 1 || argument(2) === UndefInitializer) &&
        return (declared=callee, contents=Contents.Empty())
    values = Type[argument(position) for position in 2:length(call.args)]
    return (
        declared=callee, contents=untyped!(edges, untyped_constructor(callee, held), values)
    )
end

"""Statements reading each SSA value or slot, and assignment count of each slot."""
struct UseIndex
    value_users::Vector{Vector{Int}}
    slot_users::Vector{Vector{Int}}
    assignments::Vector{Int}
end

"""Index reads and assignments in unoptimized `code` once per unit."""
function use_index(code::Core.CodeInfo)::UseIndex
    value_users, slot_users = [Int[] for _ in code.code], [Int[] for _ in code.slotnames]
    assignments = zeros(Int, length(code.slotnames))
    values, slots, lengths = Int[], Int[], BitSet()
    for (position, statement) in enumerate(code.code)
        empty!(values)
        empty!(slots)
        if statement isa Core.ReturnNode && isdefined(statement, :val)
            reads!(values, slots, statement.val, lengths)
        elseif statement isa Core.GotoIfNot
            reads!(values, slots, statement.cond, lengths)
        else
            if statement isa Expr && statement.head === :(=)
                target = statement.args[1]
                target isa Core.SlotNumber && (assignments[target.id] += 1)
            end
            reads!(values, slots, statement, lengths)
        end
        for id in values
            push!(value_users[id], position)
        end
        for id in slots
            push!(slot_users[id], position)
        end
    end
    return UseIndex(value_users, slot_users, assignments)
end

"""
Statements that store values of comprehension without filter into its array, built at statement `index` by
`Base._array_for(T, itr, size)`. Lowering writes two stores after test `size isa Base.SizeUnknown`: `push!(array, value)`
for iterator of unknown size, else `setindex!(array, value, counter)`. Inference marks one of them unreachable.
Store counts when conditional jump on that test sits right before `push!`, or jumps to read of counter that
`setindex!` takes next. Other statement that writes into array is write of unit, as after `T[...]` bound to variable.
"""
function fills(
    code::Core.CodeInfo,
    parameters::AbstractVector{CC.VarState},
    index::Integer,
    uses::UseIndex,
)::Vector{Int}
    call = statement_call(code.code[index])
    (
        !isnothing(call) &&
        length(call.args) == 4 &&
        constant(call.args[1], code, parameters) === Base._array_for
    ) || return Int[]
    array, found = Core.SSAValue(index), Int[]
    for position in uses.value_users[index]
        store = statement_call(code.code[position])
        (!isnothing(store) && length(store.args) >= 3 && store.args[2] == array) || continue
        callee = constant(store.args[1], code, parameters)
        # `setindex!` follows read of counter; jump to that read comes from test.
        jump =
            callee === setindex! ?
            findfirst(
                statement -> statement isa Core.GotoIfNot && statement.dest == position - 1,
                code.code,
            ) : position - 1
        (callee in (setindex!, push!) && !isnothing(jump)) || continue
        guard = code.code[jump]
        guard isa Core.GotoIfNot && guard.cond isa Core.SSAValue || continue
        test = statement_call(code.code[guard.cond.id])
        (
            !isnothing(test) &&
            length(test.args) == 3 &&
            constant(test.args[1], code, parameters) === isa &&
            test.args[2] == call.args[4]
        ) || continue
        push!(found, position)
    end
    return found
end

"""
Values of comprehension without filter, from stores `own` into its array of type `declared` (`fills`).
`Untyped` when each store gives one concrete type: comprehension without element type collects array of that type.
Else `Promoting`: without element type, array takes type that values at run time join to.
"""
function filled(
    code::Core.CodeInfo,
    parameters::AbstractVector{CC.VarState},
    declared::DataType,
    own::AbstractVector{<:Integer},
)::Contents.Type
    values = Type[
        argument_type(code, statement_call(code.code[position]).args[3], parameters) for
        position in own
    ]
    (!isempty(values) && allequal(values) && isconcretetype(first(values))) ||
        return Contents.Promoting()
    return Contents.Untyped(Array{first(values),ndims(declared)})
end

"""Element type inference proves for iterable `type`. Add lookup dependencies to `edges`."""
function iterable_element!(edges::AbstractVector{Any}, @nospecialize(type::Type))::Type
    type_argument = Type[Type{type}]
    returned!(edges, Base.IteratorEltype, type_argument) === Base.HasEltype || return Any
    result = returned!(edges, eltype, type_argument)
    result isa DataType || return Any
    Base.isType(result) || return Any
    element = only(result.parameters)
    return element isa Type ? element : Any
end

"""Types that write `call` to `callee` stores into its first argument. Add dependencies to `edges`."""
function written_types!(
    edges::AbstractVector{Any},
    @nospecialize(callee::Any),
    call::Expr,
    code::Core.CodeInfo,
    parameters::AbstractVector{CC.VarState},
)::Vector{Type}
    argument(position::Integer)::Type = argument_type(code, call.args[position], parameters)
    callee in (push!, pushfirst!) &&
        return Type[argument(position) for position in 3:length(call.args)]
    callee in (append!, prepend!) && return Type[
        iterable_element!(edges, argument(position)) for position in 3:length(call.args)
    ]
    callee === insert! && return Type[length(call.args) == 4 ? argument(4) : Any]
    # `setindex!(d, v, k)` stores pair into dict, value into array.
    length(call.args) >= 3 || return Type[Any]
    argument(2) <: AbstractDict &&
        return Type[length(call.args) == 4 ? Pair{argument(4),argument(3)} : Any]
    return Type[argument(3)]
end

"""
Whether `call` reaches Base or Core methods once container operands (`tracked`) take `narrowed` type, as after fix.
True without `narrowed` type: fix does not apply.
"""
function narrowed_base!(
    edges::AbstractVector{Any},
    call::Expr,
    code::Core.CodeInfo,
    parameters::AbstractVector{CC.VarState},
    tracked::Function,
    @nospecialize(narrowed::Union{Nothing,Type}),
)::Bool
    isnothing(narrowed) && return true
    return base_methods!(
        edges,
        Tuple{
            (
                tracked(operand) ? narrowed : argument_type(code, operand, parameters) for
                operand in call.args
            )...,
        },
    )
end

"""
Whether `call` to writer `callee` stores more than one value (`push!(out, a, b)`, `append!(out, xs, ys)`). Base
delegates such call through other writers (`push!` of fewer values, `append!`), which package can overload once
container narrows.
"""
variadic(@nospecialize(callee::Any), call::Expr)::Bool =
    length(call.args) > 3 && callee in (push!, pushfirst!, append!, prepend!)

"""
Whether value of statement `position` only reaches `return`, directly or through `typeassert`, as result annotation
lowers: `convert(T, x)`, then `typeassert` into lowering temporary, then `return` of that temporary.
Value that statement assigns to variable does not qualify.
"""
function returned_only(code::Core.CodeInfo, uses::UseIndex, position::Integer)::Bool
    statement = code.code[position]
    if Meta.isexpr(statement, :(=))
        slot = statement.args[1]
        # Variable (`copied = convert(T, x)`) keeps value where SSA users miss it.
        slot isa Core.SlotNumber || return false
        temporary(code, slot) || return false
        later = filter(>(position), uses.slot_users[slot.id])
        return all(
            read ->
                code.code[read] == slot &&
                all(user -> code.code[user] isa Core.ReturnNode, uses.value_users[read]),
            later,
        )
    end
    for user in uses.value_users[position]
        statement = code.code[user]
        statement isa Core.ReturnNode && continue
        call = statement_call(statement)
        (
            !isnothing(call) &&
            call.args[1] == GlobalRef(Core, :typeassert) &&
            call.args[2] == Core.SSAValue(position)
        ) || return false
        returned_only(code, uses, user) || return false
    end
    return true
end

"""
Statement where lowering temporary `slot` takes declared conversion of its own value:
`slot = Core.typeassert(convert(T, slot), T)`, as result annotation lowers when value is no `T`.
`slot` has two assignments: `bound` and one other. `nothing` when that other one is no such conversion, as for value
of `flag ? a : b`.
"""
function reconverted(
    code::Core.CodeInfo,
    parameters::AbstractVector{CC.VarState},
    slot::Core.SlotNumber,
    bound::Integer,
)::Union{Nothing,Int}
    position = something(
        findfirst(
            index ->
                index != bound &&
                Meta.isexpr(code.code[index], :(=)) &&
                code.code[index].args[1] == slot,
            eachindex(code.code),
        ),
    )
    assert = statement_call(code.code[position])
    (
        !isnothing(assert) &&
        length(assert.args) == 3 &&
        constant(assert.args[1], code, parameters) === Core.typeassert &&
        assert.args[2] isa Core.SSAValue
    ) || return nothing
    conversion = statement_call(code.code[assert.args[2].id])
    (
        !isnothing(conversion) &&
        length(conversion.args) == 3 &&
        constant(conversion.args[1], code, parameters) === convert
    ) || return nothing
    source = conversion.args[3]
    return source isa Core.SSAValue && code.code[source.id] == slot ? position : nothing
end

"""
Types that statements of `code` write into container at statement `index`.
Use `uses` to check whether container escapes beyond known reads and writes: return, array-valued read, or other use.
Use other than known read, write, conversion or return (unknown call, alias slot, splat) can write unseen: it adds `Any`
to `written`. Container in reassigned slot does too, since later writes can reach it.
`converted` holds target types of `convert` calls on container, as result annotation makes. Call to abstract target
escapes: its result keeps narrowed type.
Used result of writer can alias container. Record unknown write until scan can follow that result.
Known reads, writes and conversions must reach Base or Core methods before and after narrowing to `narrowed`.
Otherwise mark construction `overloaded`.
Statements `own` store values of comprehension as it builds container (`fills`): they are no writes of unit.
Variable that statement of its own binds to construction once (`out = T[f(x) for x in xs]`) holds container as
variable of `out = T[]` does. Result annotation `f(x)::T` keeps container in lowering temporary, tests
`temporary isa T`, and converts only when test
fails. Inference removes conversion that never runs, so test counts as conversion to `T`. Return of that temporary
then escapes as conversion does: only when `T` is not concrete. When test fails, temporary takes conversion result
(`reconverted`): its reads before that statement are container, and reads after it are result.
"""
function writes!(
    edges::AbstractVector{Any},
    code::Core.CodeInfo,
    parameters::AbstractVector{CC.VarState},
    index::Integer,
    uses::UseIndex,
    narrowed::Union{Nothing,Type},
    own::AbstractVector{<:Integer}=Int[],
)::@NamedTuple{
    written::Vector{Type}, converted::Vector{Type}, escapes::Bool, overloaded::Bool
}
    written, converted = Type[], Type[]
    held = Set{Union{Core.SSAValue,Core.SlotNumber}}([Core.SSAValue(index)])
    users = Set{Int}(uses.value_users[index])
    # Reads of lowering temporary that holds container before its declared conversion.
    kept = Set{Core.SSAValue}()
    function follow!(
        slot::Core.SlotNumber, reads::AbstractSet, last::Integer=length(code.code)
    )::Nothing
        push!(held, slot)
        for position in uses.slot_users[slot.id]
            position > last && continue
            if code.code[position] === slot
                push!(held, Core.SSAValue(position))
                push!(reads, Core.SSAValue(position))
                union!(users, uses.value_users[position])
            else
                push!(users, position)
            end
        end
        return nothing
    end
    statement = code.code[index]
    if statement isa Expr && statement.head === :(=)
        slot = statement.args[1]
        (slot isa Core.SlotNumber && uses.assignments[slot.id] == 1) ||
            return (written=Type[Any], converted=converted, escapes=true, overloaded=false)
        follow!(slot, Set{Core.SSAValue}())
    end
    tracked(@nospecialize(operand::Any))::Bool =
        operand isa Union{Core.SlotNumber,Core.SSAValue} && operand in held
    # Lowering can bind value of construction in statement of its own: variable of comprehension, annotation temporary.
    for position in sort!(collect(users))
        alias = code.code[position]
        (
            Meta.isexpr(alias, :(=)) &&
            alias.args[2] == Core.SSAValue(index) &&
            alias.args[1] isa Core.SlotNumber
        ) || continue
        slot = alias.args[1]
        if uses.assignments[slot.id] == 1
            delete!(users, position)
            follow!(slot, temporary(code, slot) ? kept : Set{Core.SSAValue}())
        elseif uses.assignments[slot.id] == 2 && temporary(code, slot)
            last = reconverted(code, parameters, slot, position)
            isnothing(last) && continue
            delete!(users, position)
            follow!(slot, kept, last)
        end
    end
    escapes, overloaded, annotated = false, false, false
    for position in sort!(collect(users))
        (position == index || position in own) && continue
        statement = code.code[position]
        call = statement_call(statement)
        if isnothing(call)
            # Annotation test already decided escape of value that leaves through declared conversion.
            statement isa Core.ReturnNode && annotated && statement.val in kept && continue
            escapes = true
            # Alias slot or field store can take writes this scan does not see.
            statement isa Core.ReturnNode || push!(written, Any)
            continue
        end
        callee = constant(call.args[1], code, parameters)
        if callee === isa &&
            length(call.args) == 3 &&
            call.args[2] in kept &&
            code.ssavaluetypes[position] == Core.Const(true)
            target = constant(call.args[3], code, parameters)
            push!(converted, target isa Type ? target : Any)
            (target isa Type && isconcretetype(target)) || (escapes = true)
            annotated = true
        elseif callee === convert &&
            length(call.args) == 3 &&
            tracked(call.args[3]) &&
            !tracked(call.args[2])
            target = constant(call.args[2], code, parameters)
            push!(converted, target isa Type ? target : Any)
            # Concrete target fixes result type before and after fix; abstract target passes narrowed type on.
            (target isa Type && isconcretetype(target)) || (escapes = true)
            # Fix can turn copy into alias: result that code keeps can write into container.
            if !returned_only(code, uses, position)
                push!(written, Any)
                escapes = true
            end
            if !isnothing(narrowed)
                (
                    base_dispatch!(edges, call, code, parameters) &&
                    narrowed_base!(edges, call, code, parameters, tracked, narrowed)
                ) || (overloaded = true)
            end
        elseif callee in WRITERS &&
            length(call.args) >= 2 &&
            tracked(call.args[2]) &&
            !any(tracked, @view(call.args[3:end]))
            if base_dispatch!(edges, call, code, parameters)
                append!(written, written_types!(edges, callee, call, code, parameters))
                (
                    narrowed_base!(edges, call, code, parameters, tracked, narrowed) &&
                    (isnothing(narrowed) || !variadic(callee, call))
                ) || (overloaded = true)
                if !isempty(uses.value_users[position]) ||
                    Meta.isexpr(code.code[position], :(=))
                    push!(written, Any)
                    escapes = true
                end
            else
                push!(written, Any)
                escapes = true
            end
        elseif callee in READERS
            if !(callee isa Core.Builtin)
                if !base_dispatch!(edges, call, code, parameters)
                    escapes = true
                    isnothing(narrowed) || (overloaded = true)
                else
                    narrowed_base!(edges, call, code, parameters, tracked, narrowed) ||
                        (overloaded = true)
                    if callee === getindex &&
                        typeintersect(statement_type(code, position), AbstractArray) !==
                       Union{}
                        escapes = true
                    end
                end
            end
        else
            # Unknown callee (`_apply_iterate` of splat too) can write into container.
            push!(written, Any)
            escapes = true
        end
    end
    return (; written, converted, escapes, overloaded)
end

end
