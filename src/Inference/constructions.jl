# Places of container constructions in source (`Elements` scan): element facts of `inference` stage.

using ..Elements: Elements

"""Scopes whose code runs apart from statement around them: closure, nested definition, loop of comprehension."""
const APART = (
    "function", "->", "do", "macro", "generator", "comprehension", "typed_comprehension"
)

"""
Add construction nodes at or below `node` outside `APART` scopes to `found`, and macro calls to `macros`. Nodes inside
macro call count for neither: expansion can reorder, drop or copy them.
"""
function spelled_constructions!(
    found::AbstractVector{SyntaxNode}, macros::AbstractVector{SyntaxNode}, node::SyntaxNode
)::Nothing
    kind = kind_name(node)
    if kind == "macrocall"
        push!(macros, node)
        return nothing
    end
    (
        kind in ("ref", "typed_comprehension") ||
        (kind == "call" && kind_name(callee_node(node)) == "curly")
    ) && push!(found, node)
    kind in APART && return nothing
    foreach(child -> spelled_constructions!(found, macros, child), children_of(node))
    return nothing
end

"""Type of `node` when no local shadows its leftmost name."""
function unshadowed_type(
    mod::Module, file::SyntaxFile, node::SyntaxNode, locals::AbstractSet{<:AbstractString}
)::Union{Nothing,Type}
    root = node
    while kind_name(root) == "."
        root = first(children_of(root))
    end
    identifier_name(root) in locals && return nothing
    return resolve_type(mod, file, node)
end

"""Whether `node` spells `type` through a name, dotted name, or type application."""
function spells_type(
    mod::Module,
    file::SyntaxFile,
    node::SyntaxNode,
    @nospecialize(type::Any),
    locals::AbstractSet{<:AbstractString},
)::Bool
    kind_name(node) in Facts.LITERAL_LEAVES && return node.val === type
    isnothing(type) && return false
    kind_name(node) == "curly" || return unshadowed_type(mod, file, node, locals) === type
    name, parameters... = children_of(node)
    head = unshadowed_type(mod, file, name, locals)
    isnothing(head) && return false
    if head === Union
        type isa Union || return false
        members = Base.uniontypes(type)
        return length(members) == length(parameters) && all(
            member -> any(part -> spells_type(mod, file, part, member, locals), parameters),
            members,
        )
    end
    type isa DataType || return false
    type <: head || return false
    if head === Tuple
        return length(type.parameters) == length(parameters) && all(
            ((part, parameter),) -> spells_type(mod, file, part, parameter, locals),
            zip(parameters, type.parameters),
        )
    end
    # Written parameters follow alias binders, which can fix or reorder underlying parameters.
    body = Base.unwrap_unionall(head)
    body isa DataType || return false
    body.name === type.name || return false
    for part in parameters
        head isa UnionAll || return false
        position = findfirst(Base.Fix2(===, head.var), body.parameters)
        isnothing(position) && return false
        spells_type(mod, file, part, type.parameters[position], locals) || return false
        head = head.body
    end
    return !(head isa UnionAll)
end

"""Whether `node` spells construction of container type `declared` in `mod`."""
function spells_construction(
    mod::Module,
    file::SyntaxFile,
    node::SyntaxNode,
    @nospecialize(declared::Type),
    locals::AbstractSet{<:AbstractString},
)::Bool
    kind_name(node) == "call" &&
        return spells_type(mod, file, callee_node(node), declared, locals)
    held = kind_name(node) == "ref" ? Vector : Array
    return declared isa DataType &&
           declared <: held &&
           spells_type(mod, file, children_of(node)[1], declared.parameters[1], locals)
end

"""
Whether `node` constructs container with type name of `declared`, whatever its element type: `abstract-element` matches
line facts by that name. `xs[1]` reads array.
"""
function names_container(
    mod::Module,
    file::SyntaxFile,
    node::SyntaxNode,
    @nospecialize(declared::Type),
    locals::AbstractSet{<:AbstractString},
)::Bool
    name = Base.unwrap_unionall(declared).name
    if kind_name(node) == "call"
        head = unshadowed_type(mod, file, first(children_of(callee_node(node))), locals)
        body = Base.unwrap_unionall(head)
        return body isa DataType && body.name === name
    end
    name === Base.unwrap_unionall(Array).name || return false
    kind_name(node) == "typed_comprehension" && return true
    element = first(children_of(node))
    return kind_name(element) == "curly" ||
           !isnothing(unshadowed_type(mod, file, element, locals))
end

"""
Whether code below `node` can run out of source order.
Keyword arguments can run before positional arguments. Assignment evaluates its value before its target.
"""
function runs_early(node::JS.AbstractSyntaxNode, definition::JS.AbstractSyntaxNode)::Bool
    child, around = node, parent_of(node)
    while !isnothing(around) && child !== definition
        kind = kind_name(around)
        kind in ("parameters", "kw") && return true
        kind == "=" &&
            (
                child === first(children_of(around)) ||
                kind_name(parent_of(around)) == "call"
            ) &&
            return true
        child, around = around, parent_of(around)
    end
    return false
end

"""`nodes` by first byte of statement that holds each: last of sorted `statements` at or before it."""
function nodes_by_statement(
    file::SyntaxFile,
    nodes::AbstractVector{<:JS.AbstractSyntaxNode},
    statements::AbstractVector{<:Integer},
)::Dict{Int,Vector{SyntaxNode}}
    found = Dict{Int,Vector{SyntaxNode}}()
    for node in nodes
        start = get(
            statements, searchsortedlast(statements, Facts.span(file, node).first_byte), 0
        )
        push!(get!(Vector{SyntaxNode}, found, start), node)
    end
    return found
end

"""First bytes of sorted `statements` that overlap macro call of `macros`."""
function macro_statements(
    file::SyntaxFile,
    macros::AbstractVector{<:JS.AbstractSyntaxNode},
    statements::AbstractVector{<:Integer},
)::Set{Int}
    found = Set{Int}()
    for node in macros
        (; first_byte, last_byte) = Facts.span(file, node)
        positions =
            max(1, searchsortedlast(statements, first_byte)):searchsortedlast(
                statements, last_byte
            )
        union!(found, view(statements, positions))
    end
    return found
end

"""
Source nodes for constructions `built` with no exact statement span. Type name alone can make TypedSyntax.jl mapping
ambiguous.
Match constructions and source nodes of each declared type in evaluation order. Require equal counts.
Statement holds nodes from its line up to line of next statement. A `finally` body can lower twice.

Macro can emit construction that source does not show. Statement that overlaps macro call therefore gives no nodes.
`unsure`: constructions of such statement that can belong to macro or to literal beside it.
"""
function construction_nodes(
    site::MethodSite,
    built::AbstractVector{
        <:NamedTuple{
            (:index, :declared, :contents, :written, :converted, :result, :escapes),
            <:Tuple{
                Integer,
                Type,
                Facts.Contents.Type,
                AbstractVector{<:Type},
                AbstractVector{<:Type},
                Union{Nothing,Facts.ResultAnnotation},
                Bool,
            },
        },
    },
    spans::AbstractVector{Span},
    locals::AbstractSet{<:AbstractString},
)::@NamedTuple{nodes::Dict{Int,SyntaxNode}, unsure::Set{Int}}
    Base.require_one_based_indexing(spans)
    found = (nodes=Dict{Int,SyntaxNode}(), unsure=Set{Int}())
    isnothing(site.node) && return found
    groups = Dict{Int,IdDict{Type,Vector{Elements.Built}}}()
    for construction in built
        span = spans[construction.index]
        span.precision == Precision.line || continue
        types = get!(IdDict{Type,Vector{Elements.Built}}, groups, span.first_byte)
        push!(get!(Vector{Elements.Built}, types, construction.declared), construction)
    end
    isempty(groups) && return found
    file, mod = site.file, site.method.module
    taken = Set(spans[construction.index] for construction in built)
    statements = sort!(
        unique(span.first_byte for span in spans if span.precision == Precision.line)
    )
    candidates, macros = SyntaxNode[], SyntaxNode[]
    spelled_constructions!(candidates, macros, last(children_of(site.node)))
    expanded = macro_statements(file, macros, statements)
    by_start = nodes_by_statement(file, candidates, statements)
    for (start, types) in groups, (declared, same) in types
        beside = get(by_start, start, SyntaxNode[])
        if start in expanded
            any(node -> names_container(mod, file, node, declared, locals), beside) &&
                union!(found.unsure, (construction.index for construction in same))
            continue
        end
        nodes = filter(
            node ->
                !(Facts.span(file, node) in taken) &&
                spells_construction(mod, file, node, declared, locals),
            beside,
        )
        length(nodes) == length(same) || continue
        length(nodes) > 1 && any(node -> runs_early(node, site.node), nodes) && continue
        # Inner construction runs first and ends first.
        sort!(nodes; by=node -> Facts.span(file, node).last_byte)
        for (construction, node) in zip(same, nodes)
            found.nodes[construction.index] = node
        end
    end
    return found
end

"""
Element facts of `typed` code of `instance` (`Elements.constructions!`), at statement spans of `typed`. Add
dependencies of untyped constructions to `edges`. Construction without exact span takes span of its node
(`construction_nodes`). One with `line` span that shares line with other construction of unit gets none: rule could not
tell them apart.
"""
function element_values!(
    edges::AbstractVector{Any}, typed::TypedCode, instance::Core.MethodInstance
)::Vector{<:ElementValues}
    # Unit narrower than method signature (stand-in, or call that package makes) leaves other callers unseen.
    chosen = !(typed.site.method.sig <: typed.signature)
    built = Elements.constructions!(
        edges, typed.code, CC.sptypes_from_meth_instance(instance), chosen
    )
    isempty(built) && return Facts.PlainElementValues[]
    any(
        construction -> typed.spans[construction.index].precision == Precision.line, built
    ) || return placed_elements(built, typed.site, typed.spans, Set{Int}(), chosen)
    locals = Set(String(name) for name in typed.code.slotnames)
    union!(
        locals,
        (
            String(variable.name) for
            variable in Widening.type_variables(typed.site.method.sig)
        ),
    )
    (; nodes, unsure) = construction_nodes(typed.site, built, typed.spans, locals)
    spans = Span[
        haskey(nodes, index) ? Facts.span(typed.site.file, nodes[index]) : span for
        (index, span) in enumerate(typed.spans)
    ]
    return placed_elements(built, typed.site, spans, unsure, chosen)
end

"""
Keep exact construction spans and line spans on lines with one construction. Skip whole definition span, and
statement indexes in `unsure`. `chosen`: unit signature is narrower than method signature.
"""
function placed_elements(
    built::AbstractVector{
        <:NamedTuple{
            (:index, :declared, :contents, :written, :converted, :result, :escapes),
            <:Tuple{
                Integer,
                Type,
                Facts.Contents.Type,
                AbstractVector{<:Type},
                AbstractVector{<:Type},
                Union{Nothing,Facts.ResultAnnotation},
                Bool,
            },
        },
    },
    site::MethodSite,
    spans::AbstractVector{Span},
    unsure::AbstractSet{<:Integer},
    chosen::Bool,
)::Vector{<:ElementValues}
    starts = site.file.starts
    lines = Dict{Int,Int}()
    if any(construction -> spans[construction.index].precision == Precision.line, built)
        for construction in built
            line = searchsortedlast(starts, spans[construction.index].first_byte)
            lines[line] = get(lines, line, 0) + 1
        end
    end
    found = Facts.PlainElementValues[]
    for construction in built
        construction.index in unsure && continue
        span = spans[construction.index]
        span.precision == Precision.exact && span == site.span && continue
        span.precision == Precision.line &&
            lines[searchsortedlast(starts, span.first_byte)] != 1 &&
            continue
        push!(
            found,
            ElementValues(
                span,
                construction.declared,
                construction.contents,
                construction.written,
                construction.converted,
                if isnothing(construction.result)
                    none(PlainResultAnnotation)
                else
                    some(construction.result)
                end,
                construction.escapes,
                chosen,
            ),
        )
    end
    return found
end
