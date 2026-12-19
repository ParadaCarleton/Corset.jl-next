"""
`abstract-element` (F122): container built with abstract element type.

## Description
Reports typed literal and comprehension (`Real[]`, `Real[x for x in xs]`), container constructor (`Vector{Real}()`,
`Dict{String, Number}()`, `Set{Function}()`) and `similar(x, Real)` in package methods, when element, key or value
type is not concrete. Abstract type, bare or partial parametric type (`Vector`, `Array{Int}`), bound (`Vector{<:Real}`)
and union with such member are not concrete.

## Rationale
Container of abstract element type boxes each element, and each read infers as abstract type: calls on it dispatch at
run time. Concrete element type stores values inline, and code that reads them compiles once.

## Example
```julia
scores(results) = Real[result.score for result in results]
```

## Alternative
```julia
scores(results) = Float64[result.score for result in results]
```

## Limitations
`Any` and `Type` pass: write `Any[]` where elements have no common type. Type parameter of method passes. Union of
concrete types (`Union{Nothing, Int}[]`) and tuple of such types pass. Code outside method bodies passes. Fix is
`manual`.
"""
module AbstractElement

using ...Facts

const NAME = Symbol("abstract-element")

"""Container type names, each with count of leading parameters that name what it holds: element, or key and value."""
const HELD = Dict{Core.TypeName, Int}(
    Base.unwrap_unionall(Array).name => 1, Base.unwrap_unionall(Set).name => 1, Base.unwrap_unionall(Base.IdSet).name => 1,
    Base.unwrap_unionall(Dict).name => 2, Base.unwrap_unionall(IdDict).name => 2,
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
    return Symbol(first(split(source(file, node), '.'; limit = 2))) in scope.variables
end

"""Type of name `node` when method has no local binding of its leftmost name."""
scoped_type(scope::Scope, file::SyntaxFile, node::SyntaxNode)::Union{Nothing, Type} =
    locally_bound(scope, file, node) ? nothing : resolve_type(scope.mod, file, node)

"""Names of type parameters of method `method`: `T` of `f(x::T) where {T}`."""
function parameter_names(method::Method)::Set{Symbol}
    names, signature = Set{Symbol}(), method.sig
    while signature isa UnionAll
        push!(names, signature.var.name)
        signature = signature.body
    end
    return names
end

"""Count of type parameters that `type` leaves free: 1 for `Vector`, 2 for `Array`, 0 for `Int`."""
function free_parameters(type::Type)::Int
    count = 0
    while type isa UnionAll
        count, type = count + 1, type.body
    end
    return count
end

"""
Whether type syntax `node` of `file` names element type that is not concrete in `scope`: abstract type, bare or partial
parametric type, bound, or union with such member. `Any`, `Type`, type parameter and syntax that names no type pass.
"""
function vague(scope::Scope, file::SyntaxFile, node::SyntaxNode)::Bool
    kind_name(node) in ("<:", ">:") && return true
    if kind_name(node) == "curly"
        parts = children_of(node)
        head = scoped_type(scope, file, parts[1])
        isnothing(head) && return false
        head === Union && return any(part -> vague(scope, file, part), parts[2:end])
        head <: Type && return false
        head === Tuple && return any(part -> vague(scope, file, part), parts[2:end])
        any(part -> kind_name(part) in ("<:", ">:"), parts[2:end]) && return true
        return isabstracttype(Base.unwrap_unionall(head)) || free_parameters(head) > length(parts) - 1
    end
    type = scoped_type(scope, file, node)
    (isnothing(type) || type === Any || type === Type) && return false
    return !settled(type)
end

"""
Whether container stores values of `type` inline or as tagged union: concrete type, union of such types, or tuple of
such types (`Tuple{Union{Nothing, Int}, Int}` is union of two concrete tuples).
"""
function settled(type::Type)::Bool
    isconcretetype(type) && return true
    type isa Union && return all(settled, Base.uniontypes(type))
    return type isa DataType && type.name === Tuple.name && all(parameter -> parameter isa Type && settled(parameter), type.parameters)
end

"""Whether `node` names literal element type and applicable indexing methods belong to Base."""
function literal_type(scope::Scope, file::SyntaxFile, node::SyntaxNode, items::AbstractVector{SyntaxNode}, world::UInt)::Bool
    head = kind_name(node) == "curly" ? children_of(node)[1] : node
    type = scoped_type(scope, file, head)
    isnothing(type) && return false
    selector = Type{type}
    if head !== node
        if type === Union
            members = [scoped_type(scope, file, member) for member in children_of(node)[2:end]]
            all(member -> member isa Type, members) || return false
            selector = Type{Union{members...}}
        else
            selector = Type{<:type}
        end
    end
    indices = any(item -> kind_name(item) == "...", items) ? Vararg{Any} : Vararg{Any, length(items)}
    return all(method -> method.module === Base, matching_methods(Tuple{typeof(getindex), selector, indices}, world))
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
function vague_elements(scope::Scope, file::SyntaxFile, node::SyntaxNode, world::UInt)::Vector{SyntaxNode}
    kind, parts = kind_name(node), children_of(node)
    if kind == "ref"
        return vague(scope, file, parts[1]) && literal_type(scope, file, parts[1], @view(parts[2:end]), world) ? [parts[1]] : SyntaxNode[]
    end
    if kind in TYPED_LITERALS
        return vague(scope, file, parts[1]) ? [parts[1]] : SyntaxNode[]
    end
    kind == "call" || return SyntaxNode[]
    if calls_similar(scope, file, node)
        arguments = filter(part -> kind_name(part) != "parameters", parts[2:end])
        return length(arguments) >= 2 && vague(scope, file, arguments[2]) ? [arguments[2]] : SyntaxNode[]
    end
    callee = parts[1]
    kind_name(callee) == "curly" || return SyntaxNode[]
    head = scoped_type(scope, file, children_of(callee)[1])
    held = isnothing(head) ? 0 : get(HELD, Base.unwrap_unionall(head).name, 0)
    return SyntaxNode[part for part in children_of(callee)[2:min(end, 1 + held)] if vague(scope, file, part)]
end

"""Finding for element type `node` of construction in `file`."""
function element_finding(file::SyntaxFile, node::SyntaxNode)::Finding
    text = source(file, node)
    return finding(
        NAME, file, node; kind = :abstract_element, confidence = Confidence.definite,
        message = "container holds `$text`, which is not concrete", label = "abstract element type",
        why = "container boxes each element, and each read infers as `$text`",
        fix = manual_fix("name concrete element type, or type parameter of method; write `Any` where elements share no type"),
    )
end

"""Scope of each method definition node of `package`: module of method and its type parameter names."""
function definition_scopes(package::PackageFacts)::IdDict{SyntaxNode, Scope}
    scopes = IdDict{SyntaxNode, Scope}()
    for site in package.methods
        definition = site.node
        isnothing(definition) || get!(() -> Scope(site.method.module, parameter_names(site.method)), scopes, definition)
    end
    return scopes
end

"""Innermost loaded method definition around `node` and its child on path to `node`."""
function enclosing_definition(scopes::IdDict{SyntaxNode, Scope}, node::SyntaxNode)::Union{Nothing, @NamedTuple{definition::SyntaxNode, child::SyntaxNode}}
    child, around = node, parent_of(node)
    while !isnothing(around)
        haskey(scopes, around) && return (definition = around, child = child)
        child, around = around, parent_of(around)
    end
    return nothing
end

"""Add names of local bindings to method scopes."""
function bind_locals!(scopes::IdDict{SyntaxNode, Scope}, files::AbstractVector{SyntaxFile})::Nothing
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
    isnothing(package) && return Finding[]
    scopes, found = definition_scopes(package), Finding[]
    bind_locals!(scopes, facts.files)
    for file in facts.files, kind in ("ref", "call", TYPED_LITERALS...), node in forms(file, kind)
        owner = enclosing_definition(scopes, node)
        isnothing(owner) && continue
        owner.child === first(children_of(owner.definition)) && continue
        scope = scopes[owner.definition]
        append!(found, [element_finding(file, element) for element in vague_elements(scope, file, node, package.world)])
    end
    return found
end

const ENTRY = RuleEntry(NAME, Group.performance, [122], Stage.package, findings)

end
