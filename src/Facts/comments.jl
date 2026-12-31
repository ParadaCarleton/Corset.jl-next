# Placement of comments that address Corset: own line, code after them, file-wide form.

"""Comment that addresses Corset: own-line form covers next statement, `allow-file` form covers file."""
const ADDRESSED = r"^#\s*corset:"

"""Corset comment that covers whole file: no code may come before it."""
const FILE_WIDE = r"^#\s*corset:\s*allow-file\b"

"""Comment of `file` that holds byte `index`, or `nothing`."""
function comment_at(file::SyntaxFile, index::Integer)::Union{Nothing,UnitRange{Int}}
    slot = searchsortedlast(file.comments, index:index; by=first)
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
    line =
        something(findprev(==(UInt8('\n')), codeunits(file.text), first(comment) - 1), 0) +
        1
    return next_code(file, line, first(comment) - 1) == first(comment)
end
