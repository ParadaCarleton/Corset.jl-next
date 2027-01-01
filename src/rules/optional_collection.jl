"""
`optional-collection` (F121): `nothing` beside collection.

## Description
Reports field, argument and result annotations of type `Union{Nothing, C}` when every member other than `Nothing` is
array, dict or set. Annotation can name type alias of such union; alias reports at its first use. Range holds position,
not elements: `Union{Nothing, UnitRange{Int}}` passes.

## Rationale
Each reader must tell `nothing` from empty `C`, and missed check throws `MethodError` on `nothing` only. Where `nothing`
means none, empty collection iterates, appends and counts with no check. Where it means unknown or failed, sum type
names each case, and `@match` makes each reader handle each case.

## Example
```julia
struct Order
    tags::Union{Nothing, Vector{String}}
end

tag_count(order::Order)::Int = isnothing(order.tags) ? 0 : length(order.tags)
```

## Alternative
```julia
struct Order
    tags::Vector{String}
end

tag_count(order::Order)::Int = length(order.tags)
```

## Limitations
Reports union at top of annotation only: `Vector{Union{Nothing, Vector{Int}}}` passes. Union under `where` passes.
Fix is `manual`: callers that pass or test `nothing` change too.
"""
module OptionalCollection

using ...Facts

const NAME = Symbol("optional-collection")

"""Collection types whose empty value can stand for none."""
const COLLECTIONS = (AbstractArray, AbstractDict, AbstractSet)

"""Array types that hold position, not elements: empty range `5:4` still says where."""
const POSITIONS = (AbstractRange,)

"""Binding named by identifier or qualified `node` in `mod`."""
function annotation_binding(mod::Module, node::SyntaxNode)::Union{Nothing,GlobalRef}
    path = Facts.module_path(node)
    isnothing(path) && return nothing
    parts = split(path, '.')
    owner = mod
    for part in @view(parts[1:(end - 1)])
        name = Symbol(part)
        isdefined(owner, name) || return nothing
        scope = getglobal(owner, name)
        scope isa Module || return nothing
        owner = scope
    end
    name = Symbol(last(parts))
    defining = binding_owner(owner, name)
    return isnothing(defining) ? nothing : GlobalRef(defining, name)
end

"""Add union members that `node` names to `members`; false when member does not resolve."""
function union_members!(
    members::AbstractVector{<:Type}, mod::Module, file::SyntaxFile, node::SyntaxNode
)::Bool
    if kind_name(node) == "curly"
        parts = children_of(node)
        type = resolve_type(mod, file, first(parts))
        if type === Union
            return all(
                part -> union_members!(members, mod, file, part), @view(parts[2:end])
            )
        end
    else
        type = resolve_type(mod, file, node)
    end
    isnothing(type) && return false
    if type isa Union
        append!(members, Base.uniontypes(type))
    else
        push!(members, type)
    end
    return true
end

"""Whether `type` is collection type of `COLLECTIONS`."""
collection(type::Type)::Bool =
    !any(kind -> type <: kind, POSITIONS) && any(kind -> type <: kind, COLLECTIONS)

"""
Whether union `members` contains `Nothing` and at least one collection. All other members must be collections.
"""
function optional(members::AbstractVector)::Bool
    saw_nothing, saw_collection = false, false
    for member in members
        if member === Nothing
            saw_nothing = true
        elseif collection(member::Type)
            saw_collection = true
        else
            return false
        end
    end
    return saw_nothing && saw_collection
end

"""Whether annotation `node` in `mod` names `Union{Nothing, C}` of collections, written out or through alias."""
function optional_annotation(mod::Module, file::SyntaxFile, node::SyntaxNode)::Bool
    if kind_name(node) == "curly"
        parts = children_of(node)
        resolve_type(mod, file, parts[1]) === Union || return false
        members = Type[]
        return all(part -> union_members!(members, mod, file, part), @view(parts[2:end])) &&
               optional(members)
    end
    type = resolve_type(mod, file, node)
    return type isa Union && optional(Base.uniontypes(type))
end

"""Result annotation node of method definition `definition`: `T` of `f(x)::T`, under `where`; `nothing` when absent."""
function result_annotation(definition::SyntaxNode)::Union{Nothing,SyntaxNode}
    head = children_of(definition)[1]
    while kind_name(head) == "where" && length(children_of(head)) == 2
        head = children_of(head)[1]
    end
    return kind_name(head) == "::" && length(children_of(head)) == 2 ?
           children_of(head)[2] : nothing
end

"""Annotation nodes of method `definition`: argument annotations, keyword ones included, then result annotation."""
function method_annotations(definition::SyntaxNode)::Vector{SyntaxNode}
    found = signature(definition)
    annotations =
        isnothing(found) ? SyntaxNode[] :
        reduce(vcat, map(argument_annotations, found.arguments); init=SyntaxNode[])
    result = result_annotation(definition)
    isnothing(result) || push!(annotations, result)
    return annotations
end

"""Annotation nodes of fields of struct `definition`."""
function field_annotations(definition::SyntaxNode)::Vector{SyntaxNode}
    annotations = SyntaxNode[]
    for field in children_of(last(children_of(definition)))
        holder = field
        while kind_name(holder) in ("const", "=")
            holder = first(children_of(holder))
        end
        kind_name(holder) == "::" &&
            length(children_of(holder)) == 2 &&
            push!(annotations, children_of(holder)[2])
    end
    return annotations
end

"""Fix text: empty collection for none, sum type for unknown or failed."""
const FIX = "use empty collection where `nothing` means none; use sum type with named cases (Moshi `@data`) where it means unknown or failed"

"""Finding for annotation `node` of `file` that names optional collection; `alias` when name stands for union."""
function optional_finding(
    file::SyntaxFile, node::JS.AbstractSyntaxNode, alias::Bool
)::Finding
    text = source(file, node)
    return finding(
        NAME,
        file,
        node;
        kind=:optional_collection,
        confidence=Confidence.definite,
        message="`$text` holds `nothing` beside collection",
        label=alias ? "alias of `nothing` beside collection: change its definition" :
              "`nothing` beside collection",
        why="readers must tell `nothing` from empty collection; missed check throws on `nothing` only",
        fix=manual_fix(FIX),
    )
end

"""Annotation node and context for resolving its names."""
const AnnotationSite = NamedTuple{
    (:mod, :file, :node),<:Tuple{Module,SyntaxFile,JS.TreeNode{JS.SyntaxData}}
}

"""Field and method annotation sites of package code."""
function annotation_sites(package::PackageFacts)::Vector{AnnotationSite}
    sites = AnnotationSite[]
    for site in package.structs, node in field_annotations(site.node)
        push!(
            sites,
            (; mod=parentmodule(Base.unwrap_unionall(site.type)), file=site.file, node),
        )
    end
    for site in package.methods
        definition = site.node
        isnothing(definition) && continue
        for node in method_annotations(definition)
            push!(sites, (; mod=site.method.module, file=site.file, node))
        end
    end
    return sites
end

"""Findings for field, argument and result annotations of package code that name `Union{Nothing, C}` of collections."""
function findings(facts::FactSet)::Vector{PlainFinding}
    package = facts.package
    # Method with default argument values shares its definition node with its shorter methods.
    seen, found = Base.IdSet{SyntaxNode}(), PlainFinding[]
    # Alias reports at its first use only: one definition change fixes every use.
    aliases = Set{GlobalRef}()
    for (; mod, file, node) in annotation_sites(package)
        node in seen && continue
        push!(seen, node)
        optional_annotation(mod, file, node) || continue
        alias = kind_name(node) != "curly"
        if alias
            binding = annotation_binding(mod, node)
            isnothing(binding) && continue
            binding in aliases && continue
            push!(aliases, binding)
        end
        push!(found, optional_finding(file, node, alias))
    end
    return found
end

const ENTRY = RuleEntry(NAME, Group.composability, [121], Stage.package, findings)

end
