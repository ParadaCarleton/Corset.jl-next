# Canonical type variables: equal types print equal text, whichever method made the type object.

"""Type variable uses, depth first: variable, and name of type parameter it fills (`nothing` outside parameter)."""
const Uses = Vector{Pair{TypeVar,Union{Nothing,Symbol}}}

"""Wide form of `Uses` for argument annotations."""
const AbstractUses = AbstractVector{<:Pair{TypeVar,<:Union{Nothing,Symbol}}}

"""
`type` with canonical type variables. Each `where` lists its variables in order of first use; each variable takes name
of parameter it fills (`T`, `N`), anonymous one (`<:Real`) stays anonymous. Equal types give equal objects and text.
"""
function canonical_type(@nospecialize(type::Any))::Any
    canonical = renamed(type, IdDict{TypeVar,TypeVar}())
    Base.has_free_typevars(canonical) &&
        !Base.has_free_typevars(type) &&
        error("canonical form of $type keeps variable it does not bind")
    return canonical
end

"""`type` with each variable of `names` replaced by its image; `where` inside takes canonical variables (`canonical_where`)."""
function renamed(@nospecialize(type::Any), names::IdDict{TypeVar,TypeVar})::Any
    type isa TypeVar && return get(names, type, type)
    # Type name (`Vector`, `Base.FlipArgs`) prints as name only when it stays same object.
    type isa UnionAll && wrapper(type) && return type
    type isa UnionAll && return canonical_where(type, names)
    type isa Union && return Union{renamed(type.a, names),renamed(type.b, names)}
    type isa Core.TypeofVararg &&
        isdefined(type, :N) &&
        return Vararg{renamed(type.T, names),renamed(type.N, names)}
    type isa Core.TypeofVararg &&
        isdefined(type, :T) &&
        return Vararg{renamed(type.T, names)}
    type isa DataType || return type
    isempty(type.parameters) && return type
    parameters = Any[renamed(parameter, names) for parameter in type.parameters]
    all(index -> parameters[index] === type.parameters[index], eachindex(parameters)) &&
        return type
    return Core.apply_type(type.name.wrapper, parameters...)
end

"""
Canonical `where` of `type` inside outer variables `outer` (old variable to its image). Variable comes after variables
its bounds name, so each bound names only outer variables.
"""
function canonical_where(type::UnionAll, outer::IdDict{TypeVar,TypeVar})::UnionAll
    variables, body = peeled(type)
    uses = uses!(Uses(), body, nothing)
    order = TypeVar[]
    foreach(
        variable -> placed!(order, variable, variables),
        [first(use) for use in uses if first(use) in variables],
    )
    foreach(variable -> placed!(order, variable, variables), variables)
    names = copy(outer)
    taken = Set{Symbol}(image.name for image in values(outer))
    for variable in order
        name = fresh_name(variable, uses, taken)
        push!(taken, name)
        names[variable] = TypeVar(
            name, renamed(variable.lb, names), renamed(variable.ub, names)
        )
    end
    canonical = mapfoldr(
        variable -> names[variable], UnionAll, order; init=renamed(body, names)
    )::UnionAll
    # Copy of type name prints in full: name itself replaces it.
    named = Base.unwrap_unionall(canonical)
    return named isa DataType &&
           length(order) == length(named.parameters) &&
           canonical == named.name.wrapper ? named.name.wrapper : canonical
end

"""Whether `type` is type name itself (`Vector`), so `show` prints its name; alias of union (`AbstractVecOrMat`) is not."""
wrapper(type::Type)::Bool =
    (body=Base.unwrap_unionall(type); body isa DataType && body.name.wrapper === type)

"""Variables that `type` binds at its top, outermost first, and its body inside them."""
function peeled(@nospecialize(type::Any))::Tuple{Vector{TypeVar},Any}
    variables = TypeVar[]
    while type isa UnionAll
        push!(variables, type.var)
        type = type.body
    end
    return variables, type
end

"""Adds `variable` to `order` after variables of `bound` that its bounds name; does nothing when `order` holds it."""
function placed!(
    order::AbstractVector{TypeVar}, variable::TypeVar, bound::AbstractVector{TypeVar}
)::Nothing
    variable in order && return nothing
    for (named, _) in uses!(uses!(Uses(), variable.lb, nothing), variable.ub, nothing)
        named in bound && named !== variable && placed!(order, named, bound)
    end
    push!(order, variable)
    return nothing
end

"""
Adds uses of free variables in `type` to `found`; `name` is parameter name `type` fills. Variable at parameter takes its
name; bounds of each use count as uses after it. Closed part, such as type name that binds same variable, adds none.
"""
function uses!(found::Uses, @nospecialize(type::Any), name::Union{Nothing,Symbol})::Uses
    Base.has_free_typevars(type) || return found
    if type isa TypeVar
        push!(found, type => name)
        uses!(uses!(found, type.lb, nothing), type.ub, nothing)
    elseif type isa UnionAll
        uses!(
            uses!(uses!(found, type.var.lb, nothing), type.var.ub, nothing),
            type.body,
            nothing,
        )
    elseif type isa Union
        uses!(uses!(found, type.a, nothing), type.b, nothing)
    elseif type isa Core.TypeofVararg
        isdefined(type, :T) && uses!(found, type.T, :T)
        isdefined(type, :N) && uses!(found, type.N, :N)
    elseif type isa DataType
        declared = first(peeled(type.name.wrapper))
        for (index, parameter) in enumerate(type.parameters)
            uses!(
                found, parameter, index <= length(declared) ? declared[index].name : nothing
            )
        end
    end
    return found
end

"""
Name of `variable` outside `taken`: `#s` and number for anonymous variable, else name of first parameter it fills in
`uses` (`T` when none), with number when taken.
"""
function fresh_name(
    variable::TypeVar, uses::AbstractUses, taken::AbstractSet{Symbol}
)::Symbol
    filled = [name for (used, name) in uses if used === variable && !isnothing(name)]
    base = if startswith(string(variable.name), '#')
        Symbol("#s")
    elseif isempty(filled)
        :T
    else
        first(filled)
    end
    base === Symbol("#s") || base in taken || return base
    return first(
        Iterators.filter(
            !in(taken), (Symbol(base, number) for number in Iterators.countfrom(2))
        ),
    )
end
