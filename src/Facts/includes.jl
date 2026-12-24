# Include index of package files, and module that each piece of code runs in.

"""Plain `include(path)` call: `file` and `call` node that run file at path in module around call."""
const IncludeSite = NamedTuple{
    (:file, :call),<:Tuple{SyntaxFile,JuliaSyntax.TreeNode{JuliaSyntax.SyntaxData}}
}

"""Wide form of `IncludeSite` for argument annotations."""
const AbstractIncludeSite = NamedTuple{
    (:file, :call),<:Tuple{SyntaxFile,JuliaSyntax.AbstractSyntaxNode}
}

"""Absolute path include `call` in `file` loads; `nothing` when path is computed."""
function include_target(file::SyntaxFile, call::SyntaxNode)::Union{Nothing,String}
    directory = dirname(file.path)
    path = include_path(directory, children_of(call)[end])
    return isnothing(path) ? nothing : normpath(joinpath(directory, path))
end

"""
Path of `node`: string literal, `raw` string, `@__DIR__`, or `joinpath` of those. Return `nothing` for unknown path.
Join each call's arguments before passing its result to enclosing call.
"""
function include_path(directory::String, node::SyntaxNode)::Union{Nothing,String}
    pieces = children_of(node)
    kind = kind_name(node)
    kind == "string" &&
        length(pieces) == 1 &&
        kind_name(pieces[1]) == "String" &&
        return leaf_value(pieces[1])
    kind == "macrocall" &&
        length(pieces) == 2 &&
        leaf_value(pieces[1]) == "@raw_str" &&
        return include_path(directory, pieces[2])
    kind == "macrocall" &&
        length(pieces) == 1 &&
        leaf_value(pieces[1]) == "@__DIR__" &&
        return directory
    (call_head(node) == "joinpath" && length(pieces) > 1) || return nothing
    parts = String[]
    for piece in @view(pieces[2:end])
        part = include_path(directory, piece)
        isnothing(part) && return nothing
        push!(parts, part)
    end
    return joinpath(parts)
end

"""
Bare `include(path)` calls of `files` by target path: each runs target file in module around call. Target that other
include form also loads (`Base.include`, Revise `includet`, module or mapping argument) leaves index: its module is unknown.
"""
function include_sites(
    files::AbstractVector{<:SyntaxFile}
)::Dict{String,Vector{IncludeSite}}
    includes, uncertain = Dict{String,Vector{IncludeSite}}(), Set{String}()
    for file in files, call in include_calls(file)
        parts, target = children_of(call), include_target(file, call)
        isnothing(target) && continue
        if length(parts) != 2 ||
            kind_name(parts[1]) != "Identifier" ||
            source(file, parts[1]) != "include"
            push!(uncertain, target)
            continue
        end
        push!(get!(Vector{IncludeSite}, includes, target), (file=file, call=call))
    end
    for target in uncertain
        delete!(includes, target)
    end
    return includes
end

"""Whether package module of `modules` comes from `form` of `file` and binds Julia `include` (`includes_into`)."""
included_module(
    modules::AbstractVector{Module}, file::SyntaxFile, form::JuliaSyntax.AbstractSyntaxNode
)::Bool = any(mod -> makes_module(mod, file, form) && includes_into(mod), modules)

"""Module that code runs in: path of file and first byte of innermost `module` form around code."""
const ModuleScope = @NamedTuple{path::String, first_byte::Int}

"""
`ModuleScope` of code at `byte` of `file`. Top level of included file runs in module around its include call
(`includes`) when call sits in plain top-level forms and package module there binds Julia `include` (`includes_into`).
`nothing` for unknown or several load paths, and for top level of file that no include loads.
"""
function module_scope(
    includes::AbstractDict{<:AbstractString,<:AbstractVector{<:AbstractIncludeSite}},
    modules::AbstractVector{Module},
    file::SyntaxFile,
    byte::Integer,
)::Union{Nothing,ModuleScope}
    holder, at = file, byte
    # Each step leaves one indexed target file; a longer path repeats a file.
    for depth in 0:length(includes)
        form = enclosing_module(holder, at)
        if !isnothing(form)
            depth == 0 || included_module(modules, holder, form) || return nothing
            return (path=holder.path, first_byte=span(holder, form).first_byte)
        end
        sites = get(includes, holder.path, IncludeSite[])
        length(sites) == 1 || return nothing
        site = only(sites)
        for owner in ancestors(site.call)
            kind = kind_name(owner)
            kind == "module" && break
            kind in STRAIGHT_FORMS || return nothing
        end
        holder, at = site.file, span(site.file, site.call).first_byte
    end
    return nothing
end

"""Innermost `module` form of `file` around `byte`; `nothing` at top level of file."""
function enclosing_module(file::SyntaxFile, byte::Integer)::Union{Nothing,SyntaxNode}
    for node in Iterators.reverse(forms(file, "module"))
        whole = span(file, node)
        whole.first_byte <= byte <= whole.last_byte && return node
    end
    return nothing
end
