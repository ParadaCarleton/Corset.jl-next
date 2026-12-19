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
const NAME_LEAVES = (JS.K"Identifier", JS.K"MacroName", JS.K"StringMacroName", JS.K"CmdMacroName")

"""
Last name `node` writes, through module path, parameters and `var"…"`: `:now` for `now`, `Dates.now` and `var"now"`,
`Symbol("@spawn")` for `Threads.@spawn`, `:Vector` for `Vector{Int}`. `nothing` for computed name, pattern variable and
leaf `.`.
"""
function final_name(node::JS.TreeNode)::Union{Nothing, Symbol}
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
function root_head(node::JS.TreeNode)::Union{Nothing, Symbol}
    kind = JS.kind(node)
    kind == JS.K"." && return final_name(node)
    kind in (JS.K"call", JS.K"macrocall", JS.K"ref") || return nothing
    return final_name(JS.children(node)[kind == JS.K"call" && JS.is_infix_op_call(node) ? 2 : 1])
end

"""`pattern` indexed by root alternatives, so matcher tries only candidate nodes."""
function IndexedPattern(pattern::Pattern)::IndexedPattern
    alternatives = root_alternatives(pattern.src)
    any(node -> startswith(kind_name(node), "~"), alternatives) && return IndexedPattern(pattern, Roots.Every())
    unfiltered, heads = Set{Kind}(), Dict{Kind, Set{Symbol}}()
    for node in alternatives
        kind, head = JS.kind(node), root_head(node)
        isnothing(head) ? push!(unfiltered, kind) : push!(get!(Set{Symbol}, heads, kind), head)
    end
    # Kind with alternative of any head takes every node of that kind.
    for kind in unfiltered
        delete!(heads, kind)
    end
    return IndexedPattern(pattern, Roots.Kinds(unfiltered, heads))
end

"""Every match of `indexed` in `file`, in source order. Tries only nodes whose kind and `root_head` pattern root can take."""
function matches(file::SyntaxFile, indexed::IndexedPattern)::Vector{Match}
    found = Match[]
    for node in candidates(file, indexed.roots)
        try_match!(found, indexed, node)
    end
    return sort!(found; by = match -> JS.first_byte(match.node))
end

"""Nodes of `file` that pattern with `roots` can match."""
function candidates(file::SyntaxFile, roots::Roots.Type)::Vector{SyntaxNode}
    return @match roots begin
        Roots.Every() => all_nodes(file)
        Roots.Kinds(unfiltered, heads) => kind_nodes(file, unfiltered, heads)
    end
end

"""Nodes of `file` of kind in `unfiltered`, and nodes of kind in `heads` whose `root_head` that kind lists."""
function kind_nodes(file::SyntaxFile, unfiltered::AbstractSet{Kind}, heads::AbstractDict{Kind, Set{Symbol}})::Vector{SyntaxNode}
    found = SyntaxNode[]
    for index in (file.forms, file.leaves)
        for kind in unfiltered
            append!(found, get(index, kind, SyntaxNode[]))
        end
        for (kind, names) in heads, node in get(index, kind, SyntaxNode[])
            root_head(node) in names && push!(found, node)
        end
    end
    return found
end

"""Push match of `indexed` at `node` to `found` when pattern matches."""
function try_match!(found::AbstractVector{Match}, indexed::IndexedPattern, node::SyntaxNode)::Nothing
    result = Base.inferencebarrier(syntax_match)(indexed.pattern, node)
    result isa BindingSet && push!(found, Match(node, result))
    return nothing
end
