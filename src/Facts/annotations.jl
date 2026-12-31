# Type values of annotation text: `overspecified-type` and struct field fixes check their fix text with it.

"""
Value annotation text `expression` names in `mod` with method type `variables` in scope: name, dotted name, curly type
with `<:` parameters, `where` with plain or `<:` variables, integer and symbol literals, tuple of them, module value.
Base `@NamedTuple{a::T, b}` counts too. `nothing` for other syntax: rule runs no code of package.
"""
function annotation_value(
    mod::Module, expression::Any, variables::AbstractDict{Symbol,TypeVar}
)::Union{Nothing,Some{Any}}
    expression isa Symbol &&
        return haskey(variables, expression) ? Some{Any}(variables[expression]) :
               global_value(mod, expression)
    # Module value stands for name that fix imports (`imported_names`).
    expression isa Union{Integer,Module} && return Some{Any}(expression)
    expression isa QuoteNode && return Some{Any}(expression.value)
    if Meta.isexpr(expression, :., 2)
        owner = something(
            annotation_value(mod, expression.args[1], variables), Some{Any}(nothing)
        )
        return owner isa Module ?
               global_value(owner, (expression.args[2]::QuoteNode).value::Symbol) : nothing
    end
    Meta.isexpr(expression, :curly) && return curly_value(mod, expression.args, variables)
    # Names of `NamedTuple{(:a, :b), T}`.
    if Meta.isexpr(expression, :tuple)
        values = Union{Nothing,Some{Any}}[
            annotation_value(mod, argument, variables) for argument in expression.args
        ]
        return any(isnothing, values) ? nothing :
               Some{Any}(Tuple(Any[something(found) for found in values]))
    end
    Meta.isexpr(expression, :where) && return where_value(mod, expression, variables)
    Meta.isexpr(expression, :macrocall) &&
        return named_tuple_value(mod, expression, variables)
    return nothing
end

"""
Value of macro call `expression` when it is Base `@NamedTuple` in `mod`, in braces or `begin` form. Field without type
has type that `Any` names in `mod`, as macro reads it. `nothing` for other macro and field Corset cannot read.
"""
function named_tuple_value(
    mod::Module, expression::Expr, variables::AbstractDict{Symbol,TypeVar}
)::Union{Nothing,Some{Any}}
    # Head is `@NamedTuple` or dotted `Base.@NamedTuple`.
    macro_value = annotation_value(mod, expression.args[1], variables)
    (
        isnothing(macro_value) ||
        something(macro_value) !== getglobal(Base, Symbol("@NamedTuple"))
    ) && return nothing
    body = expression.args[end]
    Meta.isexpr(body, (:braces, :block)) || return nothing
    names, types = Symbol[], Any[]
    for field in body.args
        field isa LineNumberNode && continue
        typed = Meta.isexpr(field, :(::), 2)
        name = typed ? field.args[1] : field
        name isa Symbol || return nothing
        found = annotation_value(mod, typed ? field.args[2] : :Any, variables)
        isnothing(found) && return nothing
        push!(names, name)
        push!(types, something(found))
    end
    return try
        Some{Any}(NamedTuple{Tuple(names),Tuple{types...}})
    catch error
        # Julia rejects field type or repeated name: fixed signature unknown.
        error isa Union{TypeError,ErrorException} || rethrow()
        nothing
    end
end

"""`expression` with each name of `roots` replaced by its module: value as if `mod` ran `using Root: Root` for each."""
imported_names(expression::Any, roots::AbstractDict{Symbol,Module})::Any =
    if expression isa Symbol
        get(roots, expression, expression)
    elseif expression isa Expr
        Expr(
            expression.head,
            Any[imported_names(argument, roots) for argument in expression.args]...,
        )
    else
        expression
    end

"""
Value of constant global `name` in `mod`. `nothing` when `mod` has no such binding (`baremodule` without
`AbstractVector`), or binding is not constant: method signature holds its value at definition, not current one.
"""
global_value(mod::Module, name::Symbol)::Union{Nothing,Some{Any}} =
    isdefinedglobal(mod, name) && isconst(mod, name) ? Some{Any}(getglobal(mod, name)) :
    nothing

"""Whether `value` can bound type variable."""
bound_value(value::Any)::Bool = value isa Union{Type,TypeVar}

"""Value of curly type: head `arguments[1]` applied to the rest; each `<:` parameter becomes new variable."""
function curly_value(
    mod::Module, arguments::AbstractVector, variables::AbstractDict{Symbol,TypeVar}
)::Union{Nothing,Some{Any}}
    values, bound = Any[], TypeVar[]
    for argument in arguments
        upper = Meta.isexpr(argument, :<:, 1)
        found = annotation_value(mod, upper ? only(argument.args) : argument, variables)
        # Name that holds no type (`const Real = 1`) cannot bound variable.
        (isnothing(found) || (upper && !bound_value(something(found)))) && return nothing
        upper && push!(bound, TypeVar(gensym(:T), something(found)))
        push!(values, upper ? last(bound) : something(found))
    end
    applied = try
        Core.apply_type(values...)
    catch error
        # Julia rejects head or parameters (`Vector{Int, 2}`, head `1`): fixed signature unknown.
        error isa Union{TypeError,ErrorException} || rethrow()
        return nothing
    end
    return Some{Any}(foldr(UnionAll, bound; init=applied))
end

"""Value of `where` type `expression`: body with each declaration, `T` or `T <: Bound`, as new variable."""
function where_value(
    mod::Module, expression::Expr, variables::AbstractDict{Symbol,TypeVar}
)::Union{Nothing,Some{Any}}
    inner, bound = Dict{Symbol,TypeVar}(variables), TypeVar[]
    for declaration in expression.args[2:end]
        plain = declaration isa Symbol
        # Other declaration (`T >: Bound`, `A <: T <: B`) leaves value unknown.
        (plain || (Meta.isexpr(declaration, :<:, 2) && declaration.args[1] isa Symbol)) ||
            return nothing
        name, upper =
            plain ? (declaration, Some{Any}(Any)) :
            (declaration.args[1]::Symbol, annotation_value(mod, declaration.args[2], inner))
        (isnothing(upper) || !bound_value(something(upper))) && return nothing
        push!(bound, TypeVar(name, something(upper)))
        inner[name] = last(bound)
    end
    body = annotation_value(mod, expression.args[1], inner)
    return isnothing(body) || !(something(body) isa Type) ? nothing :
           Some{Any}(foldr(UnionAll, bound; init=something(body)))
end
