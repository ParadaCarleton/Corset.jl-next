# `# corset: private` marker: struct, function or module that package code alone uses.

"""Comment that marks next statement private: package code alone uses struct, function or module there."""
const PRIVATE = r"^#\s*corset:\s*private\s*$"

"""Comment that addresses Corset: own-line form covers next statement, `allow-file` form covers file."""
const ADDRESSED = r"^#\s*corset:"

"""Corset comment that covers whole file: no code may come before it."""
const FILE_WIDE = r"^#\s*corset:\s*allow-file\b"

"""Comment of `file` that holds byte `index`, or `nothing`."""
function comment_at(file::SyntaxFile, index::Integer)::Union{Nothing, UnitRange{Int}}
    slot = searchsortedlast(file.comments, index:index; by = first)
    return slot > 0 && index in file.comments[slot] ? file.comments[slot] : nothing
end

"""First byte from `index` through `stop` of `file` that holds code, as opt-out check reads it; `stop + 1` when none."""
function next_code(file::SyntaxFile, index::Integer, stop::Integer)::Int
    bytes = codeunits(file.text)
    while index <= stop
        comment = comment_at(file, index)
        if !isnothing(comment)
            index = last(comment) + 1
        elseif bytes[index] < 0x80 && isspace(Char(bytes[index]))
            index += 1
        else
            return index
        end
    end
    return stop + 1
end

"""Whether no code comes before `comment` of `file` on its line."""
function own_line(file::SyntaxFile, comment::AbstractVector{<:Integer})::Bool
    line = something(findprev(==(UInt8('\n')), codeunits(file.text), first(comment) - 1), 0) + 1
    return next_code(file, line, first(comment) - 1) == first(comment)
end

"""First code byte after each own-line `# corset: private` comment of `file`: statement starting there is private."""
function private_starts(file::SyntaxFile)::Set{Int}
    marked, stop, code = Set{Int}(), ncodeunits(file.text), 0
    for comment in file.comments
        occursin(PRIVATE, String(codeunits(file.text)[comment])) && own_line(file, comment) || continue
        # Marker before code that earlier scan found marks same statement: each byte scans once.
        first(comment) < code && continue
        code = next_code(file, last(comment) + 1, stop)
        code <= stop && push!(marked, code)
    end
    return marked
end

"""Whether `node`, or node around it in `file` (`@kwdef`, docstring, block, module), starts at byte in `marked`."""
function marked_private(file::SyntaxFile, node::JS.TreeNode{<:JS.AbstractSyntaxData}, marked::AbstractSet{<:Integer})::Bool
    isempty(marked) && return false
    current = node
    while !isnothing(current)
        # `a; b` parses as `toplevel` around both: marker above it covers `a` alone.
        kind_name(current) != "toplevel" && first(trimmed_bytes(file.text, current)) in marked && return true
        current = parent_of(current)
    end
    return false
end
