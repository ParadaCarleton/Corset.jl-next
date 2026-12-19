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
