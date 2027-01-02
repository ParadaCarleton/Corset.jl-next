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

using ConcreteStructs: @concrete
using ..Facts: Facts, Contents, PlainResultAnnotation, ResultAnnotation
using Moshi.Data: isa_variant
using ..Widening:
    statement_call,
    code_argextype,
    argument_type,
    statement_type,
    call_result!,
    reads!,
    temporary,
    unwrapped,
    calls,
    MATCHES

const CC = Core.Compiler

"""Calls that store values into container at their first argument: their types count as written."""
const WRITERS = Base.IdSet{Any}([push!, pushfirst!, append!, prepend!, insert!, setindex!])

"""Calls that drop or move elements of container and return it: no new element type. Predicate or index can come first."""
const REORDERERS = Base.IdSet{Any}([
    sort!,
    unique!,
    filter!,
    reverse!,
    permute!,
    deleteat!,
    keepat!,
    delete!,
    empty!,
    sizehint!,
])

"""Calls that take element out of container and return it."""
const TAKERS = Base.IdSet{Any}([pop!, popfirst!, popat!])

"""Calls that give function argument elements of container, never container itself."""
const ELEMENTWISE = Base.IdSet{Any}([
    map,
    foreach,
    filter,
    sum,
    prod,
    any,
    all,
    count,
    maximum,
    minimum,
    extrema,
    argmax,
    argmin,
    findfirst,
    findlast,
    findall,
    reduce,
    mapreduce,
    foldl,
    foldr,
    mapfoldl,
    mapfoldr,
    sort,
    sortperm,
    unique,
    allunique,
    allequal,
])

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
Construction at statement `index`: container type it declares, values when built, types that later writes store,
conversions, result annotation it passes, and whether it escapes.
"""
const Built = @NamedTuple{
    index::Int,
    declared::Type,
    contents::Contents.Type,
    written::Vector{Type},
    converted::Vector{Type},
    result::Union{Nothing,PlainResultAnnotation},
    escapes::Bool,
}

"""Container type that construction declares, and values it holds when built."""
const Declared = @NamedTuple{declared::Type, contents::Contents.Type}

"""
Type that container of `declared` type takes when it holds only what writes store (`written`): `Vector{Int}` for
`Real[]` that takes `Int` values. `nothing` unless all writes store one concrete type that `declared` admits.
"""
function written_container(
    declared::Type, written::AbstractVector{<:Type}
)::Union{Nothing,DataType}
    if !(declared isa DataType) || isempty(written) || !allequal(written)
        return nothing
    end
    stored = first(written)
    held = Facts.HELD[declared.name]
    if !isconcretetype(stored) || (held != 1 && !(stored <: Pair))
        return nothing
    end
    parts = held == 1 ? Core.svec(stored) : stored.parameters
    if !all(
        position ->
            isconcretetype(parts[position]) &&
            parts[position] <: declared.parameters[position],
        1:held,
    )
        return nothing
    end
    return declared.name.wrapper{parts...,declared.parameters[(held + 1):end]...}
end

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
    parameters::Vector{CC.VarState},
    chosen::Bool,
)::Vector{Built}
    found = Built[]
    uses = nothing
    returned = nothing
    for (index, statement) in enumerate(code.code)
        call = statement_call(statement)
        isnothing(call) && continue
        isnothing(uses) &&
            constant(call.args[1], code, parameters) === Base._array_for &&
            (uses = use_index(code, chosen))
        own = isnothing(uses) ? Int[] : fills(code, parameters, index, uses)
        construction = contents!(edges, call, code, parameters, index, chosen, own)
        (isnothing(construction) || !spelled(call, code)) && continue
        isnothing(uses) && (uses = use_index(code, chosen))
        narrowed =
            isa_variant(construction.contents, Contents.Untyped) ?
            construction.contents.type : nothing
        (; written, converted, result, escapes, overloaded) = writes!(
            edges, code, parameters, index, uses, narrowed, own
        )
        contents = construction.contents
        starts_empty =
            isa_variant(contents, Contents.Empty) && (
                length(call.args) == 1 ||
                argument_type(code, call.args[2], parameters) !== UndefInitializer
            )
        filled_type =
            starts_empty ? written_container(construction.declared, written) : nothing
        if !isnothing(filled_type)
            # Writes give type of container, so uses need second look at that type.
            (; written, converted, result, escapes, overloaded) = writes!(
                edges, code, parameters, index, uses, filled_type, own
            )
            # Use that can change at that type adds `Any` to writes.
            written_container(construction.declared, written) === filled_type &&
                (contents = Contents.Filled(filled_type))
        end
        # Use that reaches package method at narrowed type would change behavior after fix.
        overloaded && (contents = Contents.Overloaded())
        push!(
            found,
            (
                index=index,
                declared=construction.declared,
                contents=contents,
                written=written,
                converted=converted,
                result=if isnothing(result)
                    nothing
                else
                    isnothing(returned) &&
                        (returned = returned_types(code, parameters, uses, chosen))
                    ResultAnnotation(result, returned)
                end,
                escapes=escapes,
            ),
        )
    end
    return found
end

"""Constant value of `argument` in typed `code`; `nothing` for argument without constant."""
function constant(
    @nospecialize(argument::Any), code::Core.CodeInfo, parameters::Vector{CC.VarState}
)::Any
    found = code_argextype(argument, code, parameters)
    return found isa Core.Const ? found.val : nothing
end

"""
Type that `argument` of `isa` or `convert` names in typed `code`; `nothing` when inference does not know it. Inference has
no constant for `Vector{<:Real}`: it gives `Type{Vector{<:Real}}`.
"""
function target_type(
    @nospecialize(argument::Any), code::Core.CodeInfo, parameters::Vector{CC.VarState}
)::Union{Nothing,Type}
    found = code_argextype(argument, code, parameters)
    found isa Core.Const && return found.val isa Type ? found.val : nothing
    return Base.isType(found) && !Base.has_free_typevars(found) ? found.parameters[1] :
           nothing
end

"""Written element type of literal or comprehension at `argument`, when it is not `settled`; else `nothing`."""
function vague_type(
    @nospecialize(argument::Any), code::Core.CodeInfo, parameters::Vector{CC.VarState}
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
    parameters::Vector{CC.VarState},
)::Bool = base_methods!(
    edges, Tuple{(argument_type(code, operand, parameters) for operand in call.args)...}
)

"""Methods that call with `signature` can reach; none for open lookup. Record lookup edge."""
function reached!(
    edges::AbstractVector{Any}, @nospecialize(signature::Type)
)::Vector{Method}
    # Method added later for these types changes answer: lookup edge invalidates cached facts.
    push!(edges, signature)
    matches = Base._methods_by_ftype(signature, MATCHES, Base.get_world_counter())
    matches isa Vector || return Method[]
    return Method[(match::Core.MethodMatch).method for match in matches]
end

"""Whether all known dispatch of call with `signature` uses Base or Core methods. Record lookup edge."""
function base_methods!(edges::AbstractVector{Any}, @nospecialize(signature::Type))::Bool
    found = reached!(edges, signature)
    return !isempty(found) &&
           all(method -> Base.moduleroot(method.module) in (Base, Core), found)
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
    parameters::Vector{CC.VarState},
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

"""Assignment count and first and last assignment positions of a slot."""
const SlotAssignments = @NamedTuple{count::Int, first::Int, last::Int}

"""Wide form of `SlotAssignments` for argument annotations."""
const AbstractSlotAssignments = NamedTuple{
    (:count, :first, :last),<:Tuple{Integer,Integer,Integer}
}

"""
Slots and SSA values that unreached statements use, in unit with chosen argument types: other callers can reach them.
"""
const SkippedUses = @NamedTuple{slots::BitSet, values::BitSet}

"""
Statements reading each SSA value or slot, and assignments of each slot. `skipped` holds uses out of reach.
"""
@concrete struct UseIndex{
    S<:NamedTuple{(:slots, :values),<:Tuple{AbstractSet{<:Integer},AbstractSet{<:Integer}}}
}
    value_users <: AbstractVector{<:AbstractVector{<:Integer}}
    slot_users <: AbstractVector{<:AbstractVector{<:Integer}}
    assignments <: AbstractVector{SlotAssignments}
    skipped::S
end

"""Push ids of SSA values and slots that `statement` reads to `values` and `slots` (`reads!`): returned value and jump condition too."""
function statement_reads!(
    values::AbstractVector{<:Integer},
    slots::AbstractVector{<:Integer},
    @nospecialize(statement::Any),
    lengths::AbstractSet{<:Integer},
)::Nothing
    if statement isa Core.ReturnNode
        isdefined(statement, :val) && reads!(values, slots, statement.val, lengths)
    elseif statement isa Core.GotoIfNot
        reads!(values, slots, statement.cond, lengths)
    else
        reads!(values, slots, statement, lengths)
    end
    return nothing
end

"""Whether `assertion` converts value of `slot` to declared type: `Core.typeassert(Base.convert(T, slot), T)` of lowering."""
function reconverts_slot(
    code::Core.CodeInfo, slot::Core.SlotNumber, @nospecialize(assertion::Any)
)::Bool
    if !calls(assertion, GlobalRef(Core, :typeassert)) || length(assertion.args) != 3
        return false
    end
    converted = assertion.args[2]
    if !(converted isa Core.SSAValue)
        return false
    end
    conversion = unwrapped(code.code[converted.id])
    if !calls(conversion, GlobalRef(Base, :convert)) || length(conversion.args) != 3
        return false
    end
    source = conversion.args[3]
    return source === slot ||
           (source isa Core.SSAValue && unwrapped(code.code[source.id]) === slot)
end

"""
Uses in unreached statements of `code`. Inference wraps such statements in `Core.Const`.
Variable counts when statement reads or assigns it.
Lowering temporary counts when statement assigns it, as branch of `c ? (1:0) : Real[x]` does.
Conversion of temporary to declared type (`reconverts_slot`) is out of reach for value that has that type already.
"""
function skipped_uses(code::Core.CodeInfo)::SkippedUses
    values, slots, lengths, assigned = Int[], Int[], BitSet(), BitSet()
    for statement in code.code
        statement isa Core.Const || continue
        skipped = statement.val
        if Meta.isexpr(skipped, :(=)) && skipped.args[1] isa Core.SlotNumber
            slot = skipped.args[1]
            (temporary(code, slot) && reconverts_slot(code, slot, skipped.args[2])) ||
                push!(assigned, slot.id)
        end
        statement_reads!(values, slots, skipped, lengths)
    end
    variables = Iterators.filter(slot -> !temporary(code, Core.SlotNumber(slot)), slots)
    return (slots=union!(assigned, variables), values=BitSet(values))
end

"""Index reads and assignments in unoptimized `code` once per unit. `chosen`: other callers can give other argument types."""
function use_index(code::Core.CodeInfo, chosen::Bool)::UseIndex
    value_users, slot_users = [Int[] for _ in code.code], [Int[] for _ in code.slotnames]
    assignments = fill((count=0, first=0, last=0), length(code.slotnames))
    values, slots, lengths = Int[], Int[], BitSet()
    for (position, statement) in enumerate(code.code)
        empty!(values)
        empty!(slots)
        if statement isa Expr && statement.head === :(=)
            target = statement.args[1]
            if target isa Core.SlotNumber
                (; count, first) = assignments[target.id]
                assignments[target.id] = (
                    count=count + 1, first=iszero(count) ? position : first, last=position
                )
            end
        end
        statement_reads!(values, slots, statement, lengths)
        for id in values
            push!(value_users[id], position)
        end
        for id in slots
            push!(slot_users[id], position)
        end
    end
    skipped = chosen ? skipped_uses(code) : (slots=BitSet(), values=BitSet())
    return UseIndex(value_users, slot_users, assignments, skipped)
end

"""
Statements that store values of comprehension without filter into its array, built at statement `index` by
`Base._array_for(T, itr, size)`. Lowering writes two stores after test `size isa Base.SizeUnknown`: `push!(array, value)`
for iterator of unknown size, else `setindex!(array, value, counter)`. Inference marks one of them unreachable.
Store counts when conditional jump on that test sits right before `push!`, or jumps to read of counter that
`setindex!` takes next. Other statement that writes into array is write of unit, as after `T[...]` bound to variable.
"""
function fills(
    code::Core.CodeInfo, parameters::Vector{CC.VarState}, index::Integer, uses::UseIndex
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
    parameters::Vector{CC.VarState},
    declared::Type,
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
    parameters::Vector{CC.VarState},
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
    parameters::Vector{CC.VarState},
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
Function that `call` reaches, and position of its first argument. Keyword call `sort!(xs; by=f)` lowers to
`Core.kwcall((by=f,), sort!, xs)`: function is `sort!`. Function is `nothing` when inference gives no constant.
"""
function called(
    call::Expr, code::Core.CodeInfo, parameters::Vector{CC.VarState}
)::@NamedTuple{callee::Any, first::Int}
    callee = constant(call.args[1], code, parameters)
    callee === Core.kwcall && length(call.args) >= 3 || return (callee=callee, first=2)
    return (callee=constant(call.args[3], code, parameters), first=4)
end

"""Whether value of `type` can be function that writes its argument: closure, unknown function, or name that ends in `!`."""
function can_write(@nospecialize(type::Type))::Bool
    typeintersect(type, Function) === Union{} && return false
    Base.issingletontype(type) || return true
    name = string(nameof(type.instance))
    return startswith(name, '#') || endswith(name, '!')
end

"""
Whether call qualifies under naming convention for arguments without writes (`bang-convention`).
Tuple, constructor, and named function without `!` qualify. Builtins such as `setfield!` and splat do not qualify.
Potentially writing function arguments disqualify call unless positional `ELEMENTWISE` callee gives them only elements.
"""
function keeps_arguments(
    call::Expr, code::Core.CodeInfo, parameters::Vector{CC.VarState}
)::Bool
    (; callee, first) = called(call, code, parameters)
    if callee === tuple
        return true
    elseif callee isa Function
        if callee isa Core.Builtin || can_write(typeof(callee))
            return false
        end
    elseif !(callee isa Type)
        return false
    end
    # Keyword `init` can pass the whole container to reduction callback.
    first == 2 && callee in ELEMENTWISE && return true
    types = Type[
        argument_type(code, operand, parameters) for operand in @view(call.args[first:end])
    ]
    if first == 4
        keywords = argument_type(code, call.args[2], parameters)
        if !(keywords isa DataType) || !isconcretetype(keywords)
            return false
        end
        append!(types, fieldtypes(keywords))
    end
    return !any(can_write, types)
end

"""Whether `type` cannot hold container: bits value, immutable string or symbol."""
function holds_none(@nospecialize(type::Type))::Bool
    isbitstype(type) && return true
    type <: Union{String,Symbol} && return true
    return type isa Union && all(holds_none, Base.uniontypes(type))
end

"""
Statement where lowering temporary `slot` takes declared conversion of its own value.
Result annotation can lower to `slot = Core.typeassert(convert(T, slot), T)`.
`slot` has two assignments, including `bound`. Return `nothing` when other assignment is no such conversion.
"""
function reconverted(
    code::Core.CodeInfo,
    slot::Core.SlotNumber,
    bound::Integer,
    assignments::AbstractSlotAssignments,
)::Union{Nothing,Int}
    if assignments.count != 2
        return nothing
    end
    position = bound == assignments.first ? assignments.last : assignments.first
    assignment = code.code[position]
    return reconverts_slot(code, slot, assignment.args[2]) ? position : nothing
end

"""
Whether lowering temporary `slot` takes result of `f(x)::T`: code returns its reads. Typed local (`y::T = x`) assigns
read of its temporary to variable.
"""
function takes_result(code::Core.CodeInfo, uses::UseIndex, slot::Core.SlotNumber)::Bool
    returned = false
    for read in uses.slot_users[slot.id]
        code.code[read] === slot || continue
        for user in uses.value_users[read]
            reader = code.code[user]
            if Meta.isexpr(reader, :(=))
                return false
            end
            returned |= reader isa Core.ReturnNode
        end
    end
    return returned
end

"""
Whether inference reached no `return` of some value in `code`.
Lowering ends path that never returns with `return nothing`, which returns no value.
"""
skips_return(code::Core.CodeInfo)::Bool = any(code.code) do statement
    statement isa Core.Const &&
        statement.val isa Core.ReturnNode &&
        isdefined(statement.val, :val) &&
        statement.val.val isa Union{Core.SSAValue,Core.SlotNumber}
end

"""
Types of values that `code` returns through result annotation, before conversion. Unit with `chosen` argument types can
skip return that other callers reach: `Any` stands for it. Types can repeat.
"""
function returned_types(
    code::Core.CodeInfo, parameters::Vector{CC.VarState}, uses::UseIndex, chosen::Bool
)::Vector{Type}
    found = Type[]
    chosen && skips_return(code) && push!(found, Any)
    for (position, statement) in enumerate(code.code)
        Meta.isexpr(statement, :(=)) || continue
        slot, bound = statement.args
        slot isa Core.SlotNumber || continue
        (temporary(code, slot) && takes_result(code, uses, slot)) || continue
        # Second assignment stores conversion of first.
        assignments = uses.assignments[slot.id]
        (
            assignments.count == 1 ||
            !isnothing(reconverted(code, slot, position, assignments))
        ) && push!(found, argument_type(code, bound, parameters))
    end
    return found
end

"""
Uses of one container that scan follows (`writes!`). `held` records values and variables that hold container.
`open` records statements that use them and wait for scan; `done` holds statements scan saw. `kept` records temporary reads before declared conversion.
"""
@kwdef mutable struct Trace{
    E<:AbstractVector{Any},
    P<:Vector{CC.VarState},
    U<:UseIndex,
    H<:AbstractSet{<:Union{Core.SSAValue,Core.SlotNumber}},
    O<:AbstractSet{<:Integer},
    D<:AbstractSet{<:Integer},
    K<:AbstractSet{Core.SSAValue},
    W<:AbstractVector{<:Type},
    C<:AbstractVector{<:Type},
}
    const edges::E
    const code::Core.CodeInfo
    const parameters::P
    const uses::U
    const narrowed::Union{Nothing,Type}
    const held::H
    const open::O
    const done::D
    const kept::K = Set{Core.SSAValue}()
    const written::W = Type[]
    const converted::C = Type[]
    result::Union{Nothing,Type} = nothing
    escapes::Bool = false
    overloaded::Bool = false
    annotated::Bool = false
end

"""Whether `operand` is container of `trace`."""
tracked(trace::Trace, @nospecialize(operand::Any))::Bool =
    operand isa Union{Core.SlotNumber,Core.SSAValue} && operand in trace.held

"""Add statements `positions` that use container to work of `trace`, unless scan saw them."""
await!(trace::Trace, positions::AbstractVector{<:Integer})::Nothing =
    (union!(trace.open, Iterators.filter(!in(trace.done), positions)); nothing)

"""Container leaves view of scan at use that can write into it."""
function lose!(trace::Trace)::Nothing
    push!(trace.written, Any)
    trace.escapes = true
    return nothing
end

"""Follow reads of variable `slot`, up to statement `last`: it holds container. Reads go to `reads` too."""
function follow!(
    trace::Trace,
    slot::Core.SlotNumber,
    reads::AbstractSet{Core.SSAValue},
    last::Integer=length(trace.code.code),
)::Nothing
    push!(trace.held, slot)
    for position in trace.uses.slot_users[slot.id]
        position > last && continue
        if trace.code.code[position] === slot
            push!(trace.held, Core.SSAValue(position))
            push!(reads, Core.SSAValue(position))
            await!(trace, trace.uses.value_users[position])
        else
            await!(trace, [position])
        end
    end
    return nothing
end

"""
Follow `slot` that statement `position` binds to container: variable with one assignment, or lowering temporary up to its declared
conversion (`reconverted`). Other slot can hold other value, and slot that unreached statements use (`skipped_uses`) can
have other uses: container is lost.
"""
function bound!(trace::Trace, slot::Core.SlotNumber, position::Integer)::Nothing
    if slot.id in trace.uses.skipped.slots
        return lose!(trace)
    end
    assignments, short = trace.uses.assignments[slot.id], temporary(trace.code, slot)
    if assignments.count == 1
        return follow!(trace, slot, short ? trace.kept : Set{Core.SSAValue}())
    end
    last = short ? reconverted(trace.code, slot, position, assignments) : nothing
    if isnothing(last)
        return lose!(trace)
    end
    return follow!(trace, slot, trace.kept, last)
end

"""
Follow result of statement `position`, which is container itself (`push!`, `sort!`). Container that unreached statement
uses is lost. Comprehension has such statement always: lowering writes two stores, and `fills` finds reached one.
"""
function result!(trace::Trace, position::Integer)::Nothing
    statement = trace.code.code[position]
    if position in trace.uses.skipped.values
        call = statement_call(statement)
        comprehension =
            !isnothing(call) &&
            constant(call.args[1], trace.code, trace.parameters) === Base._array_for
        if !comprehension
            return lose!(trace)
        end
    end
    if Meta.isexpr(statement, :(=))
        return statement.args[1] isa Core.SlotNumber ?
               bound!(trace, statement.args[1], position) : lose!(trace)
    end
    push!(trace.held, Core.SSAValue(position))
    await!(trace, trace.uses.value_users[position])
    return nothing
end

"""Whether `call` reaches Base or Core methods, at types it has and at `narrowed` type after fix."""
base_call!(trace::Trace, call::Expr)::Bool =
    base_dispatch!(trace.edges, call, trace.code, trace.parameters)

"""Record that fix changes behavior of `call` unless it reaches Base or Core methods at `narrowed` type too."""
function check_narrowed!(trace::Trace, call::Expr)::Nothing
    narrowed_base!(
        trace.edges,
        call,
        trace.code,
        trace.parameters,
        operand -> tracked(trace, operand),
        trace.narrowed,
    ) || (trace.overloaded = true)
    return nothing
end

"""
Result type of `call` at `position` once operands accepted by `holds` take type `narrowed`.
Mark construction overloaded when fix changes methods or prevents call from returning.
"""
function result_after!(
    trace::Trace,
    call::Expr,
    position::Integer,
    holds::Function,
    @nospecialize(narrowed::Type),
)::Type
    before = Type[
        argument_type(trace.code, operand, trace.parameters) for operand in call.args
    ]
    after = Type[
        holds(operand) ? narrowed : type for (operand, type) in zip(call.args, before)
    ]
    called(call, trace.code, trace.parameters).callee === tuple &&
        return Tuple{after[2:end]...}
    methods = reached!(trace.edges, Tuple{before...})
    result = call_result!(trace.edges, Any[after...])
    (
        !isempty(methods) &&
        methods == reached!(trace.edges, Tuple{after...}) &&
        (result !== Union{} || statement_type(trace.code, position) === Union{})
    ) || (trace.overloaded = true)
    return result
end

"""Value that only `return` can take (`only_returned!`): its statement, and its type after fix when that differs."""
const Handed = @NamedTuple{position::Int, after::Union{Nothing,Type}}

"""
Whether result of statement `position` reaches only recognized reads or returns.
Follow tuples, structs and lowering of result annotations. Reads must return values that cannot hold container.
`after` gives result type after fix. Record conversion when annotation excludes `after`.
Assignment to a source variable disqualifies result.
"""
function only_returned!(
    trace::Trace, position::Integer, @nospecialize(after::Union{Nothing,Type})
)::Bool
    (; code, parameters, uses) = trace
    pending, seen = Handed[(position=position, after=after)], BitSet()
    while !isempty(pending)
        current = pop!(pending)
        current.position in seen && continue
        push!(seen, current.position)
        statement, users = code.code[current.position], uses.value_users[current.position]
        if Meta.isexpr(statement, :(=))
            slot = statement.args[1]
            # Variable (`copied = convert(T, x)`) keeps value for later writes.
            slot isa Core.SlotNumber || return false
            temporary(code, slot) || return false
            users = uses.slot_users[slot.id]
        end
        for user in users
            follower = code.code[user]
            follower isa Core.ReturnNode && continue
            call = statement_call(follower)
            if isnothing(call)
                # Read of temporary, or temporary that takes value.
                follower isa Core.SlotNumber ||
                    (Meta.isexpr(follower, :(=)) && follower.args[2] isa Core.SSAValue) ||
                    return false
                push!(pending, (position=user, after=current.after))
                continue
            end
            callee = called(call, code, parameters).callee
            if callee in (isa, convert) && length(call.args) == 3
                target = target_type(call.args[callee === isa ? 3 : 2], code, parameters)
                isnothing(target) && return false
                isnothing(current.after) ||
                    current.after <: target ||
                    push!(trace.converted, target)
            end
            holds =
                operand ->
                    operand == Core.SSAValue(current.position) ||
                    (Meta.isexpr(statement, :(=)) && operand == statement.args[1])
            if callee in READERS
                holds_none(statement_type(code, user)) || return false
                if !(callee isa Core.Builtin)
                    base_call!(trace, call) || return false
                    narrowed_base!(
                        trace.edges, call, code, parameters, holds, current.after
                    ) || return false
                end
            elseif callee in (convert, Core.typeassert)
                push!(pending, (position=user, after=current.after))
            elseif callee === tuple || callee isa Type
                result =
                    isnothing(current.after) ? nothing :
                    result_after!(trace, call, user, holds, current.after)
                push!(pending, (position=user, after=result))
            else
                return false
            end
        end
    end
    return true
end

"""Record conversion to `target` of container that `operand` reads: result annotation, or other conversion."""
function target!(trace::Trace, @nospecialize(operand::Any), target::Type)::Nothing
    (; code, uses) = trace
    slot = operand isa Core.SSAValue ? code.code[operand.id] : operand
    if slot isa Core.SlotNumber && temporary(code, slot) && takes_result(code, uses, slot)
        trace.result = target
    else
        push!(trace.converted, target)
    end
    return nothing
end

"""Conversion of container at statement `position`: `convert(T, container)`."""
function conversion!(trace::Trace, call::Expr, position::Integer)::Nothing
    target = target_type(call.args[2], trace.code, trace.parameters)
    target!(trace, call.args[3], something(target, Any))
    # Concrete target fixes result type before and after fix; abstract target passes narrowed type on.
    fixed = !isnothing(target) && isconcretetype(target)
    fixed || (trace.escapes = true)
    # Fix can turn copy into alias: result that code keeps can write into container.
    only_returned!(trace, position, fixed ? nothing : trace.narrowed) || lose!(trace)
    if isnothing(trace.narrowed)
        return nothing
    end
    base_call!(trace, call) || (trace.overloaded = true)
    return check_narrowed!(trace, call)
end

"""Whether Base dictionary `push!` delegates to Base `setindex!` at both container types."""
function dictionary_push_kept!(trace::Trace, call::Expr, narrowed::Type)::Bool
    # `push!` of no pair writes none: `Union{}` is no concrete type.
    pair =
        length(call.args) == 3 ? argument_type(trace.code, call.args[3], trace.parameters) :
        Union{}
    if !(isconcretetype(pair) && pair <: Pair)
        return false
    end
    key, item = pair.parameters
    declared = argument_type(trace.code, call.args[2], trace.parameters)
    return base_methods!(trace.edges, Tuple{typeof(setindex!),declared,item,key}) &&
           base_methods!(trace.edges, Tuple{typeof(setindex!),narrowed,item,key})
end

"""Write of `callee` into container at statement `position`; result is container."""
function store!(
    trace::Trace, @nospecialize(callee::Any), call::Expr, position::Integer
)::Nothing
    if !base_call!(trace, call)
        return lose!(trace)
    end
    append!(
        trace.written,
        written_types!(trace.edges, callee, call, trace.code, trace.parameters),
    )
    check_narrowed!(trace, call)
    narrowed = trace.narrowed
    if !isnothing(narrowed)
        dictionary_push = callee === push! && narrowed <: AbstractDict
        if variadic(callee, call) ||
            (dictionary_push && !dictionary_push_kept!(trace, call, narrowed))
            trace.overloaded = true
        end
    end
    return result!(trace, position)
end

"""Read of container at statement `position`. Overloaded read can write or keep container; array-valued read shares element type."""
function read!(
    trace::Trace, @nospecialize(callee::Any), call::Expr, position::Integer
)::Nothing
    callee isa Core.Builtin && return nothing
    if !base_call!(trace, call)
        trace.escapes = true
        isnothing(trace.narrowed) || (trace.overloaded = true)
        return nothing
    end
    check_narrowed!(trace, call)
    callee === getindex &&
        typeintersect(statement_type(trace.code, position), AbstractArray) !== Union{} &&
        (trace.escapes = true)
    return nothing
end

"""
Work for `call` at `position` accepted by `keeps_arguments`. Callee can store container, so it escapes.
Check result uses through `only_returned!` unless result cannot hold container.
"""
function handed!(trace::Trace, call::Expr, position::Integer)::Nothing
    trace.escapes = true
    narrowed = trace.narrowed
    after =
        isnothing(narrowed) ? nothing :
        result_after!(trace, call, position, operand -> tracked(trace, operand), narrowed)
    (
            holds_none(statement_type(trace.code, position)) &&
            (isnothing(after) || holds_none(after))
        ) ||
        only_returned!(trace, position, after) ||
        lose!(trace)
    return nothing
end

"""Record use of container at statement `position` (`writes!`)."""
function use!(trace::Trace, position::Integer)::Nothing
    (; code, parameters) = trace
    statement = code.code[position]
    call = statement_call(statement)
    if isnothing(call)
        if Meta.isexpr(statement, :(=)) &&
            tracked(trace, statement.args[2]) &&
            statement.args[1] isa Core.SlotNumber
            return bound!(trace, statement.args[1], position)
        end
        # Field store or closure can take writes this scan does not see.
        if !(statement isa Core.ReturnNode)
            return lose!(trace)
        end
        # Annotation test already decided escape of value that leaves through declared conversion.
        trace.annotated && statement.val in trace.kept || (trace.escapes = true)
        return nothing
    end
    (; callee, first) = called(call, code, parameters)
    operands = @view(call.args[first:end])
    if callee === isa &&
        length(call.args) == 3 &&
        call.args[2] in trace.kept &&
        code.ssavaluetypes[position] == Core.Const(true)
        target = target_type(call.args[3], code, parameters)
        target!(trace, call.args[2], something(target, Any))
        (!isnothing(target) && isconcretetype(target)) || (trace.escapes = true)
        trace.annotated = true
    elseif callee === isa &&
        length(call.args) == 3 &&
        !isnothing(trace.narrowed) &&
        !(call.args[2] in trace.kept)
        target = target_type(call.args[3], code, parameters)
        before = code.ssavaluetypes[position]
        if isnothing(target) || !(before isa Core.Const)
            return lose!(trace)
        end
        after = trace.narrowed
        stable =
            before.val === true ? after <: target : typeintersect(after, target) === Union{}
        if !stable
            return lose!(trace)
        end
    elseif callee === convert &&
        length(call.args) == 3 &&
        tracked(trace, call.args[3]) &&
        !tracked(trace, call.args[2])
        conversion!(trace, call, position)
    elseif callee in WRITERS &&
        first == 2 &&
        length(call.args) >= 2 &&
        tracked(trace, call.args[2]) &&
        !any(operand -> tracked(trace, operand), @view(call.args[3:end]))
        store!(trace, callee, call, position)
    elseif callee in REORDERERS
        predicate_first =
            callee === filter! || (callee === unique! && length(operands) == 2)
        destination = first + Int(predicate_first)
        if !(
            destination <= length(call.args) &&
            tracked(trace, call.args[destination]) &&
            count(operand -> tracked(trace, operand), operands) == 1 &&
            base_call!(trace, call)
        )
            return lose!(trace)
        end
        check_narrowed!(trace, call)
        result!(trace, position)
    elseif callee in TAKERS &&
        first == 2 &&
        tracked(trace, call.args[2]) &&
        !any(operand -> tracked(trace, operand), @view(call.args[3:end]))
        if !base_call!(trace, call)
            return lose!(trace)
        end
        check_narrowed!(trace, call)
    elseif callee in READERS && first == 2
        read!(trace, callee, call, position)
    elseif keeps_arguments(call, code, parameters)
        handed!(trace, call, position)
    else
        # Unknown callee (`_apply_iterate` of splat too) can write into container.
        lose!(trace)
    end
    return nothing
end

"""
Types that statements of `code` write into container at statement `index`.
Use `uses` to check whether container escapes beyond known reads and writes: return, array-valued read, or other use.
Call that keeps its arguments unwritten by its name (`keeps_arguments`) escapes only. Its result can hold container, so it
must reach `return` alone (`only_returned!`). Use other than known read, write, conversion, such call or return can write
unseen: it adds `Any` to `written`. Container in reassigned slot does too, since later writes can reach it.
`converted` holds target types of `convert` calls on container.
`result` holds target of result annotation. Call to abstract target escapes because its result keeps narrowed type.
Result of writer (`push!`) and of call that moves elements (`sort!`) is container: scan follows it, and variables that
statements bind to it once.
Known reads, writes and conversions must reach Base or Core methods before and after narrowing to `narrowed`. Other
call must reach same methods. Otherwise mark construction `overloaded`.
Statements `own` store values of comprehension as it builds container (`fills`): they are no writes of unit.
Result annotation `f(x)::T` keeps container in lowering temporary, tests `temporary isa T`, and converts only when test
fails. Inference removes conversion that never runs, so test counts as conversion to `T`. Return of that temporary
then escapes as conversion does: only when `T` is not concrete. When test fails, temporary takes conversion result
(`reconverted`): its reads before that statement are container, and reads after it are result.
"""
function writes!(
    edges::AbstractVector{Any},
    code::Core.CodeInfo,
    parameters::Vector{CC.VarState},
    index::Integer,
    uses::UseIndex,
    narrowed::Union{Nothing,Type},
    own::AbstractVector{<:Integer}=Int[],
)::@NamedTuple{
    written::Vector{Type},
    converted::Vector{Type},
    result::Union{Nothing,Type},
    escapes::Bool,
    overloaded::Bool,
}
    trace = Trace(;
        edges,
        code,
        parameters,
        uses,
        narrowed,
        held=Set{Union{Core.SSAValue,Core.SlotNumber}}(),
        open=BitSet(),
        # Packages add number methods of `vcat`: `[index; own]` would lose compiled code when they load.
        done=push!(BitSet(own), index),
    )
    result!(trace, index)
    # Use can add later uses: take first open one each time.
    while !isempty(trace.open)
        position = popfirst!(trace.open)
        push!(trace.done, position)
        use!(trace, position)
    end
    (; written, converted, result, escapes, overloaded) = trace
    return (; written, converted, result, escapes, overloaded)
end

end
