# Root names of Argus patterns and code nodes: matcher tries only nodes whose root name pattern can take.

"""Root nodes of pattern, with `~or` alternatives flattened."""
function root_alternatives(node::JS.TreeNode)::Vector{Any}
    kind_name(node) == "~or" || return Any[node]
    # Accumulator keeps result type `Vector{Any}`: package that adds `convert` to array type invalidates `reduce(vcat, …)`.
    alternatives = Any[]
    for child in JS.children(node)
        append!(alternatives, root_alternatives(child))
    end
    return alternatives
end

"""Kinds of leaves that write name: identifier and macro names."""
const NAME_LEAVES = (
    JS.K"Identifier", JS.K"MacroName", JS.K"StringMacroName", JS.K"CmdMacroName"
)

"""
Last name `node` writes, through module path, parameters and `var"…"`: `:now` for `now`, `Dates.now` and `var"now"`,
`Symbol("@spawn")` for `Threads.@spawn`, `:Vector` for `Vector{Int}`. `nothing` for computed name, pattern variable and
leaf `.`.
"""
function final_name(node::JS.TreeNode)::Union{Nothing,Symbol}
    kind = JS.kind(node)
    kind in NAME_LEAVES && return node.val::Symbol
    # Leaf `.` of relative import path (`using ..Facts`) writes no name.
    (kind in (JS.K".", JS.K"curly", JS.K"var") && !JS.is_leaf(node)) || return nothing
    return final_name(JS.children(node)[kind == JS.K"." ? end : 1])
end

"""
Name that indexes `node` as pattern root: `final_name` of callee for call, of macro for macro call, of indexed value
for `ref`, of field for `.`; `nothing` for other kinds. Pattern and code that it matches give same name. Kinds
compare as `Kind`: matcher computes head of each candidate node, and `kind_name` allocates.
"""
function root_head(node::JS.TreeNode)::Union{Nothing,Symbol}
    kind = JS.kind(node)
    kind == JS.K"." && return final_name(node)
    kind in (JS.K"call", JS.K"macrocall", JS.K"ref") || return nothing
    return final_name(
        JS.children(node)[kind == JS.K"call" && JS.is_infix_op_call(node) ? 2 : 1]
    )
end

"""`pattern` indexed by root alternatives, so matcher tries only candidate nodes."""
function IndexedPattern(pattern::Pattern)::IndexedPattern
    alternatives = root_alternatives(pattern.src)
    any(node -> startswith(kind_name(node), "~"), alternatives) &&
        return IndexedPattern(pattern, Roots.Every())
    unfiltered, heads = Set{Kind}(), Dict{Kind,Set{Symbol}}()
    for node in alternatives
        kind, head = JS.kind(node), root_head(node)
        # Argus uses `≎` to match any infix operator.
        if isnothing(head) || head === :≎
            push!(unfiltered, kind)
        else
            push!(get!(Set{Symbol}, heads, kind), head)
        end
    end
    # Kind with alternative of any head takes every node of that kind.
    for kind in unfiltered
        delete!(heads, kind)
    end
    return IndexedPattern(pattern, Roots.Kinds(; unfiltered, heads))
end

"""Every match of `indexed` in `file`, in source order. Tries only nodes whose kind and `root_head` pattern root can take."""
function matches(file::SyntaxFile, indexed::IndexedPattern)::Vector{<:Match}
    found = PlainMatch[]
    @match indexed.roots begin
        Roots.Every() => begin
            for index in (file.forms, file.leaves), nodes in values(index), node in nodes
                try_match!(found, indexed, node)
            end
        end
        Roots.Kinds(; unfiltered, heads) => begin
            for index in (file.forms, file.leaves)
                for kind in unfiltered, node in get(index, kind, ())
                    try_match!(found, indexed, node)
                end
                for (kind, names) in heads
                    kind in unfiltered && continue
                    for node in get(index, kind, ())
                        root_head(node) in names && try_match!(found, indexed, node)
                    end
                end
            end
        end
    end
    return sort!(found; by=match -> JS.first_byte(match.node))
end

"""Push match of `indexed` at `node` to `found` when pattern matches."""
function try_match!(
    found::AbstractVector{<:Match}, indexed::IndexedPattern, node::SyntaxNode
)::Nothing
    result = Base.inferencebarrier(syntax_match)(indexed.pattern, node)
    result isa BindingSet && push!(found, Match(node, result))
    return nothing
end
