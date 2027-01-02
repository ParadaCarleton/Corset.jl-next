# Plain type of each generic package struct: one concrete type that package code builds (`types.md`, Plain type of
# generic struct).

using ConcreteStructs: @concrete
using ..Signatures: TUPLE_LENGTH, length_parameter!

"""
Add types of `structs` inside `type` to `found`, parameters of parameters too: `Item{Int}` of `Vector{Item{Int}}`. Bare
struct name says nothing about its parameters, so it adds none. `variables` holds type variables around `type`,
outermost first; `seen` holds types walked before.
"""
function struct_types!(
    found::AbstractVector{<:Type},
    seen::AbstractSet{<:Type},
    @nospecialize(type::Any),
    variables::AbstractVector{TypeVar},
    structs::AbstractSet{Core.TypeName},
)::Nothing
    if type isa Union
        struct_types!(found, seen, type.a, variables, structs)
        struct_types!(found, seen, type.b, variables, structs)
    elseif type isa UnionAll
        struct_types!(found, seen, type.body, [variables; type.var], structs)
    elseif type isa DataType
        closed = foldr(UnionAll, variables; init=type)
        if closed in seen
            return nothing
        end
        push!(seen, closed)
        if type.name in structs && closed != type.name.wrapper
            push!(found, closed)
        end
        for parameter in type.parameters
            struct_types!(found, seen, parameter, variables, structs)
        end
    end
    return nothing
end

"""
Types of `structs` that calls in typed `code` give (`struct_types!`), each once in statement order. Argument counts only
where call returns it: Corset chose its type.
"""
function built_types(code::Core.CodeInfo, structs::AbstractSet{Core.TypeName})::Vector{Type}
    found, seen = Type[], Base.IdSet{Type}()
    if isempty(structs)
        return found
    end
    for (index, statement) in enumerate(code.code)
        if !isnothing(statement_call(statement))
            struct_types!(found, seen, statement_type(code, index), TypeVar[], structs)
        end
    end
    return found
end

"""
Plain types under search. `built` lists types that package code builds by generic struct. `solved` holds answer for each
struct searched so far; `nothing`: no plain type, or search of struct still runs.
"""
@concrete struct PlainSearch
    built <: AbstractDict{Core.TypeName,<:AbstractVector{<:Type}}
    solved <: AbstractDict{Core.TypeName,Union{Nothing,DataType}}
end

"""
What parameter of built struct says about its value, weakest doubt first. `shown`: value that code stores. `chosen`:
stand-in of Corset, so other callers pass any type. `bound`: inference knows bound alone, and value must fit it.
`waiting`: code builds container of open generic struct (`Vector{Item}`); its own fix gives it other type first.
"""
@enumx Evidence shown chosen bound waiting

"""`Evidence` of type parameter, and its value when it is `shown`."""
const Shown = @NamedTuple{evidence::Evidence.T, value::Any}

"""Wide form of `Shown` for argument annotations."""
const AbstractShown = NamedTuple{(:evidence, :value),<:Tuple{Evidence.T,Any}}

"""
Evidence that `type` inside container gives: container keeps element type that code wrote, abstract one included
(`Vector{Real}`), so each part must be `shown` as it stands.
"""
function held_evidence(search::PlainSearch, @nospecialize(type::Any))::Evidence.T
    if type isa TypeVar
        # `Vector{<:Union{Nothing,Item}}` can hold items of plain type: bound waits for no fix.
        return min(held_evidence(search, type.ub), Evidence.bound)
    elseif type isa Union
        return max(held_evidence(search, type.a), held_evidence(search, type.b))
    elseif Base.isvarargtype(type)
        return isdefined(type, :T) ? held_evidence(search, type.T) : Evidence.shown
    end
    body = Base.unwrap_unionall(type)
    if !(body isa DataType)
        # Inference gives `Vector{Union{}}` for comprehension that can be empty: it says nothing about other lists.
        return type isa Type ? Evidence.bound : Evidence.shown
    elseif parentmodule(body) === StandIns
        return Evidence.chosen
    end
    generic = haskey(search.built, body.name)
    if generic && type isa UnionAll
        return Evidence.waiting
    end
    evidence = Evidence.shown
    for (position, parameter) in enumerate(body.parameters)
        # Struct stand-in holds bounds, and tuple length that stand-in signature can hold.
        chosen =
            generic && (
                chosen_count(body.name, position, parameter) ||
                (parameter isa Type && abstract_name(parameter))
            )
        evidence = max(
            evidence, chosen ? Evidence.chosen : held_evidence(search, parameter)
        )
    end
    return evidence
end

"""Evidence of type whose `parts` each give evidence; `joined` makes its value from their values."""
function joined_evidence(joined::Function, parts::AbstractVector{<:AbstractShown})::Shown
    evidence = maximum(part -> part.evidence, parts; init=Evidence.shown)
    value = evidence == Evidence.shown ? joined(Any[part.value for part in parts]) : nothing
    return (evidence=evidence, value=value)
end

"""
Evidence of parameter that holds `type`. Value of generic package struct has its plain type (`plain_type!`), since code
builds no other: struct stand-in and bound show it, tuple element and union member too. `exact` type is one that code
wrote: open struct there stays open.
"""
function shown_type!(search::PlainSearch, @nospecialize(type::Any), exact::Bool)::Shown
    unknown = (evidence=Evidence.bound, value=nothing)
    if type isa Union
        members = Shown[
            shown_type!(search, member, exact) for member in Base.uniontypes(type)
        ]
        return joined_evidence(values -> Union{values...}, members)
    end
    body = Base.unwrap_unionall(type)
    if !(body isa DataType)
        return unknown
    elseif parentmodule(body) === StandIns
        # Check of Corset itself lists stand-in types as package structs, so this test goes first.
        return (evidence=Evidence.chosen, value=nothing)
    elseif haskey(search.built, body.name)
        held = type isa DataType ? held_evidence(search, type) : Evidence.bound
        if held == Evidence.waiting || (exact && type isa UnionAll)
            return (evidence=Evidence.waiting, value=nothing)
        elseif held == Evidence.shown && isconcretetype(type)
            return (evidence=held, value=type)
        end
        plain = plain_type!(search, body.name)
        return isnothing(plain) ? unknown : (evidence=Evidence.shown, value=plain)
    elseif type isa DataType && body.name === Tuple.name
        if any(Base.isvarargtype, body.parameters)
            return unknown
        end
        parts = Shown[shown_type!(search, part, exact) for part in body.parameters]
        return joined_evidence(values -> Tuple{values...}, parts)
    end
    held = held_evidence(search, type)
    if held == Evidence.shown && (isabstracttype(body) || Base.has_free_typevars(type))
        return unknown
    end
    return (evidence=held, value=type)
end

"""Evidence of type `parameter` of built struct: type variable shows its bound."""
function shown_value!(search::PlainSearch, @nospecialize(parameter::Any))::Shown
    if parameter isa TypeVar
        return shown_type!(search, parameter.ub, false)
    elseif parameter isa Type
        return shown_type!(search, parameter, true)
    end
    return (evidence=Evidence.shown, value=parameter)
end

"""Whether `type` is abstract type itself: `Real`, `AbstractVector{Int}`, `Any`, `Type`."""
function abstract_name(@nospecialize(type::Type))::Bool
    body = Base.unwrap_unionall(type)
    return body isa DataType && isabstracttype(body)
end

"""Whether `parameter` of struct `name` is tuple length that stand-in signature can hold (`TUPLE_LENGTH`)."""
chosen_count(name::Core.TypeName, position::Integer, @nospecialize(parameter::Any))::Bool =
    parameter === TUPLE_LENGTH &&
    length_parameter!(name, position, Set{Tuple{Core.TypeName,Int}}())

"""Type `name` with `parameters`; `nothing` when its bounds reject them."""
function applied_type(
    name::Core.TypeName, parameters::AbstractVector
)::Union{Nothing,Some{Any}}
    return try
        Some{Any}(Core.apply_type(name.wrapper, parameters...))
    catch error
        error isa TypeError || rethrow()
        nothing
    end
end

"""
Whether `value` can stand at parameter `position` of `type`, which leaves it open. Variable with `Union` bound says call
gives each member, so value that is one member is not all; value that is `Union` itself is.
"""
function fits_parameter(@nospecialize(value::Any), type::Type, position::Integer)::Bool
    parameter = (Base.unwrap_unionall(type)::DataType).parameters[position]
    bound = parameter isa TypeVar ? parameter.ub : parameter
    if parameter isa TypeVar && bound isa Union && !(value isa Union)
        return false
    end
    return value isa Type ? value <: Base.rewrap_unionall(bound, type) : bound === Any
end

"""
Values that types code builds show at `position` of struct `name`, each once. Type variable shows its bound only where
no type shows value: `found` lists values, `bounds` values of bounds. None when one type is `waiting`, or when type that
leaves parameter open rules out value that others show (`fits_parameter`): optional field gives `Item{Nothing}` and
`Item{<:Note}`. Text from interpolation of value with unknown type is `String` or `AnnotatedString`; only annotated part
gives second one, so `String` stands for both.
"""
function shown_values!(
    search::PlainSearch, name::Core.TypeName, position::Integer
)::Vector{Any}
    found, bounds, loose = Any[], Any[], Type[]
    declared = (Base.unwrap_unionall(name.wrapper)::DataType).parameters[position]::TypeVar
    for type in [search.built[name]; name.wrapper]
        parameter = (Base.unwrap_unionall(type)::DataType).parameters[position]
        if chosen_count(name, position, parameter)
            continue
        end
        (; evidence, value) = shown_value!(search, parameter)
        if evidence == Evidence.waiting
            return Any[]
        elseif evidence == Evidence.chosen
            continue
        end
        shown = evidence == Evidence.shown && !(value isa Type && !Facts.settled(value))
        open = parameter isa TypeVar || parameter === declared.ub
        if type !== name.wrapper && (open || !shown)
            push!(loose, type)
        end
        if !shown || (open && value isa Union)
            continue
        end
        values = open ? bounds : found
        if !any(other -> other == value, values)
            push!(values, value)
        end
    end
    if any(value -> value === String, found)
        filter!(value -> !(value isa Type && value <: Base.AnnotatedString), found)
    end
    values = isempty(found) ? bounds : found
    fits = all(fits_parameter(value, type, position) for value in values, type in loose)
    return fits ? values : Any[]
end

"""
Plain type of generic package struct `name`: concrete type with one value per parameter that package code shows
(`shown_values!`). `nothing` when parameter shows no value or several. Struct whose parameter needs struct itself has none.
"""
function plain_type!(search::PlainSearch, name::Core.TypeName)::Union{Nothing,DataType}
    if haskey(search.solved, name)
        return search.solved[name]
    end
    search.solved[name] = nothing
    parameters = Any[]
    for position in eachindex((Base.unwrap_unionall(name.wrapper)::DataType).parameters)
        values = shown_values!(search, name, position)
        if length(values) != 1
            return nothing
        end
        push!(parameters, only(values))
    end
    applied = applied_type(name, parameters)
    if isnothing(applied) || !isconcretetype(something(applied))
        return nothing
    end
    search.solved[name] = something(applied)
    return search.solved[name]
end

"""Most types that union of `plain_union!` holds: Julia widens inferred union of more types to abstract type."""
const UNION_TYPES = 3

"""
`type` with `String` in place of `AnnotatedString` parameter where one of `types` holds `String`: text from interpolation
of value with unknown type is either.
"""
function plain_text(type::DataType, types::AbstractVector{<:DataType})::DataType
    parameters = Any[
        parameter isa Type &&
        parameter <: Base.AnnotatedString &&
        any(other -> other.parameters[position] === String, types) ? String : parameter for
        (position, parameter) in enumerate(type.parameters)
    ]
    return type.name.wrapper{parameters...}
end

"""
Whether `types` of one struct differ in optional field: `Item{Nothing}` beside `Item{Note}`. Fix of field gives them one
type.
"""
optional_field(types::AbstractVector{<:DataType})::Bool =
    any(eachindex(first(types).parameters)) do position
        values = Any[type.parameters[position] for type in types]
        return Nothing in values && !allequal(values)
    end

"""
Union of types that package code builds of generic struct `name`, two or three (`UNION_TYPES`): list then takes each of
them. `nothing` when type waits for other fix, when type that leaves parameter open can be one more, or when types
differ in optional field (`optional_field`).
"""
function plain_union!(search::PlainSearch, name::Core.TypeName)::Union{Nothing,Union}
    found, loose = DataType[], Type[]
    for type in search.built[name]
        shown = Shown[
            if chosen_count(name, position, parameter)
                (evidence=Evidence.chosen, value=nothing)
            else
                shown_value!(search, parameter)
            end for (position, parameter) in
            enumerate((Base.unwrap_unionall(type)::DataType).parameters)
        ]
        evidence = maximum(part -> part.evidence, shown)
        if evidence == Evidence.waiting
            return nothing
        elseif evidence == Evidence.bound
            push!(loose, type)
        elseif evidence == Evidence.shown
            applied = applied_type(name, Any[part.value for part in shown])
            if isnothing(applied) || !isconcretetype(something(applied))
                return nothing
            end
            push!(found, something(applied))
        end
    end
    types = unique!(DataType[plain_text(type, found) for type in found])
    if !(length(types) in 2:UNION_TYPES) || optional_field(types)
        return nothing
    end
    admitted = all(loose) do type
        any(types) do member
            all(
                position -> fits_parameter(member.parameters[position], type, position),
                eachindex(member.parameters),
            )
        end
    end
    return admitted ? Union{types...} : nothing
end

"""Names of generic structs of `package`: struct fix gives most of them their parameters."""
generic_structs(package::PackageFacts)::Base.IdSet{Core.TypeName} =
    Base.IdSet{Core.TypeName}(
        (Base.unwrap_unionall(site.type)::DataType).name for
        site in package.structs if site.type isa UnionAll
    )

"""
Plain types of generic `structs` in order of their sites in `package`: one type (`plain_type!`) or union of few
(`plain_union!`). `built` lists types units build.
"""
function plain_types(
    package::PackageFacts,
    built::AbstractVector{<:Type},
    structs::AbstractSet{Core.TypeName},
)::Vector{Type}
    search = PlainSearch(
        IdDict{Core.TypeName,Vector{Type}}(name => Type[] for name in structs),
        IdDict{Core.TypeName,Union{Nothing,DataType}}(),
    )
    seen = Base.IdSet{Type}()
    for type in built
        if !(type in seen)
            push!(seen, type)
            push!(search.built[(Base.unwrap_unionall(type)::DataType).name], type)
        end
    end
    found = Type[]
    for site in package.structs
        if site.type isa UnionAll
            name = (Base.unwrap_unionall(site.type)::DataType).name
            plain = @something(
                plain_type!(search, name), plain_union!(search, name), Some(nothing)
            )
            if !isnothing(plain)
                push!(found, plain)
            end
        end
    end
    return found
end
