# Field analysis of `package` stage: `FieldIssue` of each package struct field, built once per run.

"""
Field name nodes of struct definition `definition`, `const` fields included; inner constructors skipped. `named` gives
name of node, `nothing` for node that names no field: identifier name by default, so `var"name"` field drops.
"""
function struct_fields(definition::JS.TreeNode{<:JS.AbstractSyntaxData}, named::Function = identifier_name)::Vector{SyntaxNode}
    names = SyntaxNode[]
    for field in children_of(children_of(definition)[end])
        # `const` field of mutable struct wraps its declaration.
        field = kind_name(field) == "const" ? children_of(field)[1] : field
        node = kind_name(field) == "=" ? children_of(field)[1] : field
        node = kind_name(node) == "::" ? children_of(node)[1] : node
        isnothing(named(node)) || push!(names, node)
    end
    return names
end

"""
`type` with `where` variables in order of their parameters, so Julia prints `{<:Bound}` for each: widening nests new
variables inside old ones. Variable bound that names other variable keeps order; so does body other than `DataType`.
"""
function ordered_variables(type::Type)::Any
    variables, body = TypeVar[], type
    while body isa UnionAll
        push!(variables, body.var)
        body = body.body
    end
    body isa DataType || return type
    any(variable -> any(other -> Base.has_typevar(variable.lb, other) || Base.has_typevar(variable.ub, other), variables), variables) && return type
    position(variable::TypeVar)::Int = something(findfirst(parameter -> parameter === variable, collect(body.parameters)), length(body.parameters) + 1)
    return foldr(UnionAll, sort(variables; by = position); init = body)
end

"""
Most generic type of same shape as `type`: each concrete type becomes topmost abstract supertype below `Any`, and each
changed parameter of invariant type becomes `<:` parameter. Leaf type (concrete, supertype `Any` alone), type with one
value (`Type{X}`, `Val{3}`, `typeof(sum)`), `Bool`, `Enum` and type variable stay. `Tuple` parameters widen in place.
With `keep_name`, each type keeps its name and only parameters widen: `Vector{Float64}` becomes `Vector{<:Number}`.
"""
function widened_type(@nospecialize(type::Any); keep_name::Bool = false)::Any
    Base.isvarargtype(type) && return isdefined(type, :N) ? Vararg{widened_type(type.T), type.N} : Vararg{widened_type(type.T)}
    if type isa UnionAll
        variable = TypeVar(type.var.name, type.var.lb, widened_type(type.var.ub))
        wider = UnionAll(variable, widened_type(type{variable}; keep_name))
        return wider == type ? type : ordered_variables(wider)
    end
    type isa Union && return Union{widened_type(type.a; keep_name), widened_type(type.b; keep_name)}
    # Type with one value (`Type{Float64}`, `Val{3}`, `typeof(sum)`) is value: no wider type holds it.
    (type isa DataType && type.name !== Type.body.name && !Base.issingletontype(type)) || return type
    # `Bool` marks flag and enum names fixed set of values: neither needs generic type.
    (type === Bool || type <: Enum) && return type
    type <: Tuple && return Tuple{Any[widened_type(parameter) for parameter in type.parameters]...}
    top = type
    keep_name || isabstracttype(type) || while supertype(top) !== Any
        top = supertype(top)
    end
    # Supertype with variable of its own (`DataType <: Type{T}`): only its name stays.
    !Base.has_free_typevars(type) && Base.has_free_typevars(top) && return top.name.wrapper
    variables = TypeVar[]
    parameters = map(top.parameters) do parameter
        wider = widened_type(parameter)
        # Value parameter stays as is (`NaN` differs from itself under `==`); type parameter compares as type.
        (wider === parameter || (parameter isa Type && wider == parameter)) && return parameter
        # Name starting `#` prints as `{<:Bound}`, as Julia prints anonymous parameters.
        push!(variables, TypeVar(Symbol("#s", length(variables) + 1), wider))
        return last(variables)
    end
    top === type && isempty(variables) && return type
    return foldr(UnionAll, variables; init = isempty(parameters) ? top : top.name.wrapper{parameters...})
end

"""Text of `type` as code of `mod` writes it: names `mod` sees stay unqualified."""
type_text(@nospecialize(type::Any), mod::Module)::String = sprint(show, type; context = :module => mod)

"""
`type_text` of `type` in `mod` that stays one type inside annotation or bound: text with `where` gets parentheses, since
`x::T where S...` splats `S`.
"""
function enclosed_text(@nospecialize(type::Any), mod::Module)::String
    text = type_text(type, mod)
    return occursin(" where ", text) ? "($text)" : text
end

"""Problem of `Union` or `Tuple` from problems of `members`: `Vague` beats `Concrete`, which beats none."""
function worst_problem(members::AbstractVector{<:Union{Nothing, FieldProblem.Type}})::Union{Nothing, FieldProblem.Type}
    found = [member for member in members if !isnothing(member)]
    isempty(found) && return nothing
    return any(problem -> isa_variant(problem, FieldProblem.Vague), found) ? FieldProblem.Vague() : FieldProblem.Concrete()
end

"""
Problem with declared field `type`: `nothing` when it passes. Missing annotation
(`annotated` false) is vague, though Julia reflects it as `Any`; `Any` written out passes. Concrete type passes when
nothing wider keeps its shape: `Symbol`, `Type{Float64}`, `Some{Symbol}`.
"""
function field_problem(type::Any, annotated::Bool)::Union{Nothing, FieldProblem.Type}
    annotated || return FieldProblem.Vague()
    type isa TypeVar && return nothing
    type === Any && return nothing
    type isa Union && return worst_problem(Union{Nothing, FieldProblem.Type}[field_problem(member, true) for member in Base.uniontypes(type)])
    # `Type`, `Type{<:X}` and `Type{C}` hold type value: parameter for it makes one struct type per value it holds.
    (body = Base.unwrap_unionall(type); body isa DataType && body.name === Type.body.name) && return nothing
    type isa DataType || return FieldProblem.Vague()
    type <: Tuple && !isabstracttype(type) && return worst_problem(Union{Nothing, FieldProblem.Type}[field_problem(Base.unwrapva(member), true) for member in type.parameters])
    isabstracttype(type) && return FieldProblem.Vague()
    return widened_type(type) == type ? nothing : FieldProblem.Concrete()
end

"""
Name for new type parameter of field `field`: first letter upper case, numbered past `taken` and globals of `mod`. First
character that starts no identifier (`var"1rate"`) gives `F`.
"""
function parameter_name(field::Symbol, taken::AbstractSet{Symbol}, mod::Module)::Symbol
    letter = string(uppercase(first(string(field))))
    base = Symbol(Base.isidentifier(letter) ? letter : "F")
    free(name::Symbol)::Bool = !(name in taken) && !isdefinedglobal(mod, name)
    free(base) && return base
    return first(name for name in (Symbol(base, number) for number in Iterators.countfrom(2)) if free(name))
end

"""Name of field declaration node `node`: identifier, or name inside `var"name"`; `nothing` for other node."""
field_name(node::SyntaxNode)::Union{Nothing, String} = kind_name(node) == "var" ? identifier_name(only(children_of(node))) : identifier_name(node)

"""
Fields of package `structs` whose declared type is not type parameter, in struct and field order. Concrete field of
private struct passes.
"""
function field_issues(structs::AbstractVector{StructSite})::Vector{FieldIssue}
    found = FieldIssue[]
    for site in structs
        body = Base.unwrap_unionall(site.type)
        body isa DataType || continue
        nodes = Dict(Symbol(something(field_name(node))) => node for node in struct_fields(site.node, field_name))
        taken = Set{Symbol}(variable.name for variable in body.parameters if variable isa TypeVar)
        for (field, type) in zip(fieldnames(body), fieldtypes(body))
            node = get(nodes, field, nothing)
            isnothing(node) && continue
            annotated = kind_name(parent_of(node)) == "::"
            problem = field_problem(type, annotated)
            isnothing(problem) && continue
            # Package code alone builds private struct, so concrete field rejects no caller value.
            site.private && isa_variant(problem, FieldProblem.Concrete) && continue
            parameter = parameter_name(field, taken, body.name.module)
            push!(taken, parameter)
            push!(found, FieldIssue(site, field, node, type, annotated, problem, parameter))
        end
    end
    return found
end

"""
Whether struct `definition` has inner constructor, or macro call that can write one (`@inline Model(x) = new(x)`): new
type parameter breaks its `new` call.
"""
function inner_constructor(definition::JS.TreeNode{<:JS.AbstractSyntaxData})::Bool
    for statement in children_of(children_of(definition)[end])
        kind_name(statement) in ("function", "macrocall") && return true
        kind_name(statement) == "=" || continue
        head = children_of(statement)[1]
        while kind_name(head) in ("where", "::") && !isempty(children_of(head))
            head = children_of(head)[1]
        end
        kind_name(head) == "call" && return true
    end
    return false
end

"""Type annotation node of field `issue`: `Vector{T}` of `items::Vector{T}`. Error for field without type."""
function annotation(issue::FieldIssue)::SyntaxNode
    issue.annotated || error("field `$(issue.field)` has no type annotation")
    return children_of(parent_of(issue.node))[2]
end

"""Declared type of field `issue` as source writes it: `Vector{T}`, `Int`; Julia prints `Array{T, 1}`, `Int64`."""
written_type(issue::FieldIssue)::String = source(issue.site.file, annotation(issue))

"""Bound text of new parameter for `issue` in `mod`: widened declared type; `nothing` when field has no type."""
function bound_text(issue::FieldIssue, mod::Module)::Union{Nothing, String}
    issue.annotated || return nothing
    return enclosed_text(widened_type(issue.type), mod)
end

"""Whether `text` names type `type` in `mod`, where struct parameters `variables` are in scope: fix can write it."""
function writable(text::AbstractString, @nospecialize(type::Any), mod::Module, variables::AbstractDict{Symbol, TypeVar})::Bool
    parsed = annotation_value(mod, Meta.parse(text; raise = false), variables)
    return !isnothing(parsed) && something(parsed) == type
end

"""
Fix of field `issues` of struct `site`, concrete and vague alike: each gets new type parameter, bounded by its widened
type. Both field rules give this one fix, so their edits never overlap and one pass applies it.
Tier `breaking`: constructor keeps argument type (`Model(1)` stores `Int`), and code that names `Model{...}` breaks.
Bound may name struct parameter (`D <: AbstractVector{T}`): default constructor still infers it. Manual for inner
constructor, or bound that module cannot name.
"""
function struct_fix(chosen::AbstractVector{FieldIssue}, site::StructSite)::Fix
    body = Base.unwrap_unionall(site.type)
    mod = body.name.module
    variables = Dict{Symbol, TypeVar}(variable.name => variable for variable in body.parameters if variable isa TypeVar)
    owner = source(site.file, definition_name(site.node))
    bounds = [bound_text(issue, mod) for issue in chosen]
    declarations = [isnothing(bound) ? "$(issue.parameter)" : "$(issue.parameter) <: $bound" for (issue, bound) in zip(chosen, bounds)]
    declared = join(("`$(source(site.file, issue.node))::$(issue.parameter)`" for issue in chosen), ", ")
    text = "add type parameter$(length(chosen) > 1 ? "s" : "") $(join(("`$declaration`" for declaration in declarations), ", ")) to `$owner` and declare $declared"
    inner_constructor(site.node) && return manual_fix("$text, then add parameters to `new` calls of inner constructors")
    for (issue, bound) in zip(chosen, bounds)
        isnothing(bound) || writable(bound, widened_type(issue.type), mod, variables) || return manual_fix("$text, after naming bound in module: Corset cannot write it")
    end
    header = children_of(site.node)[1]
    kind_name(header) == "<:" && (header = children_of(header)[1])
    whole = span(site.file, header)
    list = join(declarations, ", ")
    # Parametric header gains parameters before `}`; plain name gains whole list.
    edits = [kind_name(header) == "curly" ? Edit(Span(whole.file, whole.last_byte, whole.last_byte - 1, Precision.exact), ", $list") : Edit(whole, "$(source(site.file, header)){$list}")]
    for issue in chosen
        if issue.annotated
            push!(edits, Edit(span(site.file, annotation(issue)), string(issue.parameter)))
        else
            name = span(site.file, issue.node)
            push!(edits, Edit(Span(name.file, name.last_byte + 1, name.last_byte, Precision.exact), "::$(issue.parameter)"))
        end
    end
    return Fix(text, edits, Tier.breaking)
end

"""Fix of each struct among field `issues`, by struct node: `struct_fix` of its fields, in field order."""
function struct_fixes(issues::AbstractVector{FieldIssue})::IdDict{SyntaxNode, Fix}
    groups = IdDict{SyntaxNode, Vector{FieldIssue}}()
    for issue in issues
        push!(get!(Vector{FieldIssue}, groups, issue.site.node), issue)
    end
    return IdDict{SyntaxNode, Fix}(node => struct_fix(chosen, first(chosen).site) for (node, chosen) in groups)
end
