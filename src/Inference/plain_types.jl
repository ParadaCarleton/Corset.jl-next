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
Value that type parameter shows, with plain type for each generic package struct inside (`plain_type!`): `Vector{Item}`
gives `Vector{Item{Int}}`. Type variable shows its bound. `nothing` where part of `value` shows no type that code stores:
stand-in, abstract type.
"""
function shown_value!(
    search::PlainSearch, @nospecialize(value::Any)
)::Union{Nothing,Some{Any}}
    if value isa TypeVar
        return shown_type!(search, value.ub)
    elseif value isa Type
        return shown_type!(search, value)
    end
    return Some{Any}(value)
end

"""`shown_value!` of type: abstract type shows none, and container keeps abstract element type code wrote (`Vector{Real}`)."""
function shown_type!(
    search::PlainSearch, @nospecialize(type::Any)
)::Union{Nothing,Some{Any}}
    if type isa Union
        left, right = shown_type!(search, type.a), shown_type!(search, type.b)
        return isnothing(left) || isnothing(right) ? nothing :
               Some{Any}(Union{something(left),something(right)})
    end
    body = Base.unwrap_unionall(type)
    if !(body isa DataType) || parentmodule(body) === StandIns
        return nothing
    elseif haskey(search.built, body.name)
        if type isa DataType && shows_all!(search, type)
            return Some{Any}(type)
        end
        plain = plain_type!(search, body.name)
        return isnothing(plain) ? nothing : Some{Any}(plain)
    elseif isabstracttype(body)
        return nothing
    elseif isempty(body.parameters)
        return Some{Any}(type)
    end
    parameters, same = Any[], type isa DataType
    for parameter in body.parameters
        if Base.isvarargtype(parameter)
            return nothing
        end
        # Container of abstract type is type code builds; stand-in or open struct inside still counts.
        found = if !(parameter isa Type)
            shown_value!(search, parameter)
        elseif abstract_name(parameter)
            Some{Any}(parameter)
        else
            shown_type!(search, parameter)
        end
        if isnothing(found)
            return nothing
        end
        push!(parameters, something(found))
        same &= something(found) === parameter
    end
    return same ? Some{Any}(type) : applied_type(body.name, parameters)
end

"""Whether `type` is abstract type itself: `Real`, `AbstractVector{Int}`, `Any`, `Type`."""
function abstract_name(@nospecialize(type::Type))::Bool
    body = Base.unwrap_unionall(type)
    return body isa DataType && isabstracttype(body)
end

"""Whether each parameter of struct type `type` shows its own value: struct stand-in holds bounds that no code builds."""
function shows_all!(search::PlainSearch, type::DataType)::Bool
    for (position, parameter) in enumerate(type.parameters)
        if chosen_count(type.name, position, parameter)
            return false
        end
        found = shown_value!(search, parameter)
        if isnothing(found) || something(found) !== parameter
            return false
        end
    end
    return isconcretetype(type)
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
Whether `value` can stand at parameter `position` of `type`, which leaves it open. Stand-in and bound leave choice to
other callers. Variable with `Union` bound says call gives each member, so value that is one member is not
all; value that is `Union` itself is.
"""
function fits_parameter(@nospecialize(value::Any), type::Type, position::Integer)::Bool
    parameter = (Base.unwrap_unionall(type)::DataType).parameters[position]
    bound = parameter isa TypeVar ? parameter.ub : parameter
    if holds_stand_in(bound)
        return true
    elseif parameter isa TypeVar && bound isa Union && !(value isa Union)
        return false
    end
    return value isa Type ? value <: Base.rewrap_unionall(bound, type) : bound === Any
end

"""
Values that types code builds (`types`) show at `position` of struct `name`, each once. Type variable shows its bound
only where no type shows value: `found` lists values, `bounds` values of bounds. None when type that leaves parameter
open rules out value that others show (`fits_parameter`): optional field gives `Item{Nothing}` and `Item{<:Note}`.
Text from interpolation of value with unknown type is `String` or `AnnotatedString`; only annotated part gives second
one, so `String` stands for both.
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
        value = shown_value!(search, parameter)
        shown =
            !isnothing(value) &&
            !(something(value) isa Type && !Facts.settled(something(value)))
        open = parameter isa TypeVar || parameter === declared.ub
        if type !== name.wrapper && (open || !shown)
            push!(loose, type)
        end
        if !shown || (open && something(value) isa Union)
            continue
        end
        values = open ? bounds : found
        if !any(other -> other == something(value), values)
            push!(values, something(value))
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

"""Names of generic structs of `package`: struct fix gives most of them their parameters."""
generic_structs(package::PackageFacts)::Base.IdSet{Core.TypeName} =
    Base.IdSet{Core.TypeName}(
        (Base.unwrap_unionall(site.type)::DataType).name for
        site in package.structs if site.type isa UnionAll
    )

"""Plain types (`plain_type!`) of generic `structs` in order of their sites in `package`; `built` lists types units build."""
function plain_types(
    package::PackageFacts,
    built::AbstractVector{<:Type},
    structs::AbstractSet{Core.TypeName},
)::Vector{DataType}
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
    found = DataType[]
    for site in package.structs
        if site.type isa UnionAll
            plain = plain_type!(search, (Base.unwrap_unionall(site.type)::DataType).name)
            isnothing(plain) || push!(found, plain)
        end
    end
    return found
end
