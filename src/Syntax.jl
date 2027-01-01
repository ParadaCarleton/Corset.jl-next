"""`syntax` stage: parse files with JuliaSyntax and index nodes by kind."""
module Syntax

using JuliaSyntax: JuliaSyntax as JS, SyntaxNode, Kind
using ..Facts:
    SyntaxFile,
    Role,
    FactSet,
    Finding,
    PlainFinding,
    Label,
    Span,
    Precision,
    Confidence,
    BindingKind,
    BindingSite,
    PlainBindingSite
using ..Facts:
    manual_fix,
    trimmed,
    trimmed_bytes,
    children_of,
    kind_name,
    parent_of,
    identifier_name,
    definition_name,
    struct_fields
using ..Facts: signature, callee_node, line_starts, opt_out_reads

"""Rule name parse errors report under; outside registry, like opt-out problems."""
const PARSE_ERROR = Symbol("parse-error")

"""Level source parse errors name; they always have level `deny`."""
const PARSE_SOURCE = "parse check, always on"

"""
Parse `text` of file `path` with `role` into lossless tree with kind index, comment ranges, opt-out reads and parse
errors.
Parser recovers from errors: tree holds error nodes there, and rules still run.
"""
function parse_file(path::String, text::String, role::Role.T)::SyntaxFile
    stream = JS.ParseStream(text)
    JS.parse!(stream; rule=:all)
    tree = JS.build_tree(SyntaxNode, stream; filename=path)
    errors = [
        error_label(path, text, diagnostic) for
        diagnostic in stream.diagnostics if JS.is_error(diagnostic)
    ]
    forms, leaves = Dict{Kind,Vector{SyntaxNode}}(), Dict{Kind,Vector{SyntaxNode}}()
    walk(tree) do node
        push!(
            get!(() -> SyntaxNode[], JS.is_leaf(node) ? leaves : forms, JS.kind(node)), node
        )
    end
    comments = [
        Int(first(token.range)):Int(last(token.range)) for
        token in JS.tokenize(text) if JS.kind(token) == JS.K"Comment"
    ]
    groups = IdDict{SyntaxNode,UnitRange{Int}}()
    groups!(groups, text, tree)
    return SyntaxFile(
        path,
        text,
        line_starts(text),
        role,
        tree,
        forms,
        leaves,
        comments,
        groups,
        errors,
        binding_sites(forms),
        opt_out_reads(text, comments, forms, leaves),
    )
end

"""
Identifiers `node` binds once `x::T`, default `= value` and splat `...` are stripped; tuple binds each element, `(; a, b)` too.
Anonymous `::T` binds nothing; so do targets such as `a[i]` and `a.b`.
"""
function bound_identifiers(node::SyntaxNode)::Vector{SyntaxNode}
    kind, children = kind_name(node), children_of(node)
    if kind in ("tuple", "parameters")
        # Typed list: package that adds `convert` to array type invalidates `reduce(vcat, …)`.
        return SyntaxNode[name for child in children for name in bound_identifiers(child)]
    end
    (kind in ("=", "kw", "...") || (kind == "::" && length(children) == 2)) &&
        return bound_identifiers(children[1])
    return isnothing(identifier_name(node)) ? SyntaxNode[] : [node]
end

"""Kinds whose first child names definition."""
const NAMED = ("function", "macro", "struct", "abstract", "primitive", "module")

"""Names code in `forms` binds: parameters, assignment targets, loop variables, then definition names and struct fields."""
function binding_sites(
    forms::AbstractDict{Kind,<:AbstractVector{<:JS.AbstractSyntaxNode}}
)::Vector{<:BindingSite}
    sites = PlainBindingSite[]
    nodes(kind::AbstractString)::Vector{SyntaxNode} =
        get(forms, JS.Kind(kind), SyntaxNode[])
    site!(node::SyntaxNode, kind::BindingKind.T)::Nothing = (
        foreach(name -> push!(sites, BindingSite(name, kind)), bound_identifiers(node));
        nothing
    )
    callables = Base.IdSet{SyntaxNode}()
    for definition in nodes("function")
        parts = signature(definition)
        isnothing(parts) && continue
        # Callable object method `(s::S)(x)` binds `s` as parameter and defines no name.
        callee = callee_node(parts.call)
        kind_name(callee) == "::" &&
            (push!(callables, definition); site!(callee, BindingKind.parameter))
        for parameter in parts.arguments,
            node in
            (kind_name(parameter) == "parameters" ? children_of(parameter) : [parameter])

            site!(node, BindingKind.parameter)
        end
    end
    for assignment in nodes("=")
        parent = parent_of(assignment)
        kind_name(parent) in ("call", "parameters", "function") && continue
        site!(
            children_of(assignment)[1],
            kind_name(parent) in ("iteration", "for") ? BindingKind.loop :
            BindingKind.assignment,
        )
    end
    for clause in nodes("in")
        kind_name(parent_of(clause)) == "iteration" &&
            site!(children_of(clause)[1], BindingKind.loop)
    end
    for kind in NAMED, definition in nodes(kind)
        definition in callables ||
            site!(definition_name(definition), BindingKind.definition)
    end
    for definition in nodes("struct"), field in struct_fields(definition)
        push!(sites, BindingSite(field, BindingKind.field))
    end
    return sites
end

"""Label of parse error `diagnostic`; empty range (missing token) widens to byte there, or to last byte at end of file."""
function error_label(path::String, text::AbstractString, diagnostic::JS.Diagnostic)::Label
    first_byte = clamp(JS.first_byte(diagnostic), 1, max(ncodeunits(text), 1))
    last_byte = min(max(first_byte, JS.last_byte(diagnostic)), max(ncodeunits(text), 1))
    return Label(Span(path, first_byte, last_byte, Precision.exact), diagnostic.message)
end

"""Findings for parse errors of `facts`, always `deny`."""
parse_problems(facts::FactSet)::Vector{PlainFinding} = [
    Finding(
        PARSE_ERROR,
        :parse_error,
        Confidence.definite,
        "code does not parse",
        label,
        Label{String}[],
        "Julia rejects file at load; rules see recovered tree only",
        manual_fix("fix syntax at marked place"),
    ) for file in facts.files for label in file.parse_errors
]

"""
Record in `found` bytes of grouping parentheses that wrap only one child of `node` and its descendants.
JuliaSyntax keeps them as `parens` green children of parent and drops them from `SyntaxNode` tree.
"""
function groups!(
    found::AbstractDict{SyntaxNode,<:UnitRange{<:Integer}},
    text::AbstractString,
    node::SyntaxNode,
)::Nothing
    JS.is_leaf(node) && return nothing
    children, index, offset = JS.children(node), 1, JS.first_byte(node)
    for green in JS.children(node.raw)
        range = offset:(offset + JS.span(green) - 1)
        offset += JS.span(green)
        JS.kind(green) == JS.K"parens" || continue
        inner = content(text, green, first(range))
        isnothing(inner) && continue
        # Children and parens both follow source order, so one pass pairs them.
        while index <= length(children) &&
              first(trimmed_bytes(text, children[index])) < first(inner)
            index += 1
        end
        index <= length(children) &&
            trimmed_bytes(text, children[index]) == inner &&
            (found[children[index]] = range)
    end
    foreach(child -> groups!(found, text, child), children)
    return nothing
end

"""Bytes of only code inside `parens` node `green` at byte `offset`, through nested parentheses; `nothing` for other contents."""
function content(
    text::AbstractString, green::JS.GreenNode, offset::Integer
)::Union{Nothing,UnitRange{Int}}
    part, start = nothing, offset
    for child in JS.children(green)
        if !JS.is_trivia(child)
            isnothing(part) || return nothing
            part, start = child, offset
        end
        offset += JS.span(child)
    end
    isnothing(part) && return nothing
    return JS.kind(part) == JS.K"parens" ? content(text, part, start) :
           trimmed(text, start:(start + JS.span(part) - 1))
end

"""
Kinds lowering always rejects; macro argument with one is DSL input (Argus `{x}`).
Stopgap: plan.md later row replaces it with check for any code Julia rejects as written.
"""
const DSL_KINDS = (JS.K"braces", JS.K"bracescat")

"""
Call `visit` on code nodes of `node`, parents first. Skips quoted code outside `\$` interpolation
and macro arguments that hold `DSL_KINDS`. `quotes` counts open quotes around `node`.
"""
function walk(visit::Function, node::SyntaxNode, quotes::Integer=0)::Nothing
    quotes == 0 && visit(node)
    JS.is_leaf(node) && return nothing
    kind = JS.kind(node)
    inner = if kind == JS.K"quote"
        quotes + 1
    elseif kind == JS.K"$"
        max(quotes - 1, 0)
    else
        quotes
    end
    for (position, child) in enumerate(JS.children(node))
        kind == JS.K"macrocall" && position > 1 && holds_dsl(child) && continue
        walk(visit, child, inner)
    end
    return nothing
end

"""Whether `node` or any descendant has kind in `DSL_KINDS`."""
holds_dsl(node::SyntaxNode)::Bool =
    JS.kind(node) in DSL_KINDS || (!JS.is_leaf(node) && any(holds_dsl, JS.children(node)))

end
