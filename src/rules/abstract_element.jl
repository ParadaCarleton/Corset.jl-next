"""
`abstract-element` (F122): container built with abstract element type.

## Description
Reports containers with abstract element, key or value types in package methods.
Checks typed literals, comprehensions, container constructors and `similar`.
Bare and partial parametric types count, as do bounds and unions with abstract members.

## Rationale
Abstract element types can require boxed storage and leave concrete types unknown on read.
Concrete element types can help compiler specialize code that reads elements.

## Example
```julia
scores(results) = Real[result.score for result in results]
```

## Alternative
```julia
scores(results, ::Type{T}) where {T} = T[result.score for result in results]
```

## Limitations
`Any`, `Type`, `Function` and `Exception` pass, alone or in unions: their values each have own type. Write `Any[]`
where elements share no type. Type parameter of method passes. Union of concrete types (`Union{Nothing, Int}[]`) and
tuple of such types pass. Code outside method bodies passes. Fix is `manual`.
"""
module AbstractElement

using ...Facts

const NAME = Symbol("abstract-element")

"""Container type names, each with count of leading parameters that name what it holds: element, or key and value."""
const HELD = Dict{Core.TypeName,Int}(
    Base.unwrap_unionall(Array).name => 1,
    Base.unwrap_unionall(Set).name => 1,
    Base.unwrap_unionall(Base.IdSet).name => 1,
    Base.unwrap_unionall(Dict).name => 2,
    Base.unwrap_unionall(IdDict).name => 2,
)

"""Syntax kinds of typed literal and comprehension: `T[a b]`, `T[a; b]`, `T[x for x in xs]`. `T[a, b]` is `ref`."""
const TYPED_LITERALS = ("typed_hcat", "typed_vcat", "typed_ncat", "typed_comprehension")

"""Module of method and names bound inside it."""
struct Scope
    mod::Module
    variables::Set{Symbol}
end

"""Whether leftmost name of `node` is bound inside method."""
function locally_bound(scope::Scope, file::SyntaxFile, node::SyntaxNode)::Bool
    kind_name(node) in ("Identifier", ".") || return false
    return Symbol(first(split(source(file, node), '.'; limit=2))) in scope.variables
end

"""Type of name `node` when method has no local binding of its leftmost name."""
scoped_type(scope::Scope, file::SyntaxFile, node::SyntaxNode)::Union{Nothing,Type} =
    locally_bound(scope, file, node) ? nothing : resolve_type(scope.mod, file, node)

"""Add type parameter names of `method` to `names`."""
function parameter_names!(names::AbstractSet{Symbol}, method::Method)::Nothing
    signature = method.sig
    while signature isa UnionAll
        push!(names, signature.var.name)
        signature = signature.body
    end
    return nothing
end

"""Count of type parameters that `type` leaves free: 1 for `Vector`, 2 for `Array`, 0 for `Int`."""
function free_parameters(type::Type)::Int
    count = 0
    while type isa UnionAll
        count, type = count + 1, type.body
    end
    return count
end

"""Union of resolved member types, or `nothing` when any member is unresolved."""
function resolved_union(
    scope::Scope, file::SyntaxFile, members::AbstractVector{SyntaxNode}
)::Union{Nothing,Type}
    types = Type[]
    for member in members
        type = scoped_type(scope, file, member)
        isnothing(type) && return nothing
        push!(types, type)
    end
    return Union{types...}
end

"""
Whether `node` names abstract element type in `scope`.
Includes bare and partial parametric types, bounds and unions with abstract members.
`Any`, `Type`, `Function`, `Exception`, type parameters and unresolved syntax pass.
"""
function vague(scope::Scope, file::SyntaxFile, node::SyntaxNode)::Bool
    kind_name(node) in ("<:", ">:") && return true
    if kind_name(node) == "curly"
        parts = children_of(node)
        head = scoped_type(scope, file, parts[1])
        isnothing(head) && return false
        if head === Union
            members = @view parts[2:end]
            type = resolved_union(scope, file, members)
            return isnothing(type) ? any(part -> vague(scope, file, part), members) :
                   !settled(type)
        end
        head <: Type && return false
        head === Tuple && return any(part -> vague(scope, file, part), parts[2:end])
        any(part -> kind_name(part) in ("<:", ">:"), parts[2:end]) && return true
        return isabstracttype(Base.unwrap_unionall(head)) ||
               free_parameters(head) > length(parts) - 1
    end
    type = scoped_type(scope, file, node)
    return !isnothing(type) && !settled(type)
end

"""
Abstract element types that pass: `Any`, and types whose values each have own type (`Type`, `Function`, `Exception`).
Container of such values has no concrete element type to name.
"""
const OWN_TYPED = (Any, Type, Function, Exception)

"""
Whether container of `type` needs no other element type.
Empty union, concrete types, `OWN_TYPED` types and unions of such types qualify.
Tuple qualifies when all its parameters qualify.
"""
function settled(type::Type)::Bool
    (type === Union{} || isconcretetype(type) || any(own -> type === own, OWN_TYPED)) &&
        return true
    type isa Union && return all(settled, Base.uniontypes(type))
    return type isa DataType &&
           type.name === Tuple.name &&
           all(parameter -> parameter isa Type && settled(parameter), type.parameters)
end

"""Whether `node` names literal element type and applicable indexing methods belong to Base."""
function literal_type(
    scope::Scope,
    file::SyntaxFile,
    node::SyntaxNode,
    items::AbstractVector{SyntaxNode},
    world::UInt,
)::Bool
    head = kind_name(node) == "curly" ? children_of(node)[1] : node
    type = scoped_type(scope, file, head)
    isnothing(type) && return false
    selector = Type{type}
    if head !== node
        if type === Union
            parameters = children_of(node)
            element = resolved_union(scope, file, @view(parameters[2:end]))
            isnothing(element) && return false
            selector = Type{element}
        else
            selector = Type{<:type}
        end
    end
    indices =
        any(item -> kind_name(item) == "...", items) ? Vararg{Any} :
        Vararg{Any,length(items)}
    return all(
        method -> method.module === Base,
        matching_methods(Tuple{typeof(getindex),selector,indices}, world),
    )
end

"""Whether call head resolves to Base `similar` in method scope."""
function calls_similar(scope::Scope, file::SyntaxFile, node::SyntaxNode)::Bool
    call_head(node) == "similar" || return false
    callee = callee_node(node)
    locally_bound(scope, file, callee) && return false
    owner = scope.mod
    if kind_name(callee) == "."
        qualifier = first(children_of(callee))
        identifier_name(qualifier) == "Base" || return false
        isdefined(owner, :Base) && getglobal(owner, :Base) === Base || return false
        owner = Base
    end
    return isdefined(owner, :similar) && getglobal(owner, :similar) === Base.similar
end

"""Element type nodes of construction `node` that are not concrete in `scope`."""
function vague_elements(
    scope::Scope, file::SyntaxFile, node::SyntaxNode, world::UInt
)::Vector{SyntaxNode}
    kind, parts = kind_name(node), children_of(node)
    if kind == "ref"
        return vague(scope, file, parts[1]) &&
               literal_type(scope, file, parts[1], @view(parts[2:end]), world) ?
               [parts[1]] : SyntaxNode[]
    end
    if kind in TYPED_LITERALS
        return vague(scope, file, parts[1]) ? [parts[1]] : SyntaxNode[]
    end
    kind == "call" || return SyntaxNode[]
    if calls_similar(scope, file, node)
        arguments = filter(part -> kind_name(part) != "parameters", parts[2:end])
        return length(arguments) >= 2 && vague(scope, file, arguments[2]) ? [arguments[2]] :
               SyntaxNode[]
    end
    callee = parts[1]
    kind_name(callee) == "curly" || return SyntaxNode[]
    head = scoped_type(scope, file, children_of(callee)[1])
    held = isnothing(head) ? 0 : get(HELD, Base.unwrap_unionall(head).name, 0)
    return SyntaxNode[
        part for
        part in children_of(callee)[2:min(end, 1 + held)] if vague(scope, file, part)
    ]
end

"""Finding for element type `node` of construction in `file`."""
function element_finding(file::SyntaxFile, node::SyntaxNode)::Finding
    text = source(file, node)
    return finding(
        NAME,
        file,
        node;
        kind=:abstract_element,
        confidence=Confidence.definite,
        message="container holds `$text`, which is not concrete",
        label="abstract element type",
        why="abstract storage can box elements and leave concrete types unknown on read",
        fix=manual_fix(
            "name concrete element type, or type parameter of method; write `Any` where elements share no type",
        ),
    )
end

"""Scope of each method definition node of `package`: module of method and its type parameter names."""
function definition_scopes(package::PackageFacts)::IdDict{SyntaxNode,Scope}
    scopes = IdDict{SyntaxNode,Scope}()
    for site in package.methods
        definition = site.node
        isnothing(definition) && continue
        scope = get!(() -> Scope(site.method.module, Set{Symbol}()), scopes, definition)
        parameter_names!(scope.variables, site.method)
    end
    return scopes
end

"""Innermost loaded method definition around `node` and its child on path to `node`."""
function enclosing_definition(
    scopes::IdDict{SyntaxNode,Scope}, node::SyntaxNode
)::Union{Nothing,@NamedTuple{definition::SyntaxNode,child::SyntaxNode}}
    child, around = node, parent_of(node)
    while !isnothing(around)
        haskey(scopes, around) && return (definition=around, child=child)
        child, around = around, parent_of(around)
    end
    return nothing
end

"""Add names of local bindings to method scopes."""
function bind_locals!(
    scopes::IdDict{SyntaxNode,Scope}, files::AbstractVector{SyntaxFile}
)::Nothing
    for file in files, binding in file.bindings
        binding.kind == BindingKind.field && continue
        owner = enclosing_definition(scopes, binding.name)
        isnothing(owner) && continue
        name = identifier_name(binding.name)
        isnothing(name) || push!(scopes[owner.definition].variables, Symbol(name))
    end
    return nothing
end

"""Findings for containers that package methods build with element type that is not concrete."""
function findings(facts::FactSet)::Vector{Finding}
    package = facts.package
    scopes, found = definition_scopes(package), Finding[]
    bind_locals!(scopes, facts.files)
    for file in facts.files,
        kind in ("ref", "call", TYPED_LITERALS...),
        node in forms(file, kind)

        owner = enclosing_definition(scopes, node)
        isnothing(owner) && continue
        owner.child === first(children_of(owner.definition)) && continue
        scope = scopes[owner.definition]
        append!(
            found,
            [
                element_finding(file, element) for
                element in vague_elements(scope, file, node, package.world)
            ],
        )
    end
    return found
end

const ENTRY = RuleEntry(NAME, Group.performance, [122], Stage.package, findings)

end
