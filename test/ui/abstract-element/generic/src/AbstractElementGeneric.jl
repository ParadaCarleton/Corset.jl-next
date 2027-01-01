#! format: off
"""Containers of generic structs: fix names concrete type that package builds."""
module AbstractElementGeneric

"""Tags in module of their own."""
module Tags

"""Tag with text."""
struct Tag{T <: AbstractString}
    text::T
end

"""Tag of one word."""
tag(word::String)::Tag = Tag(word)

end

"""Mark on page."""
abstract type AbstractMark end

"""Note with count; package builds it from `String` and `Int` only."""
struct Note{T <: AbstractString, C <: Integer}
    text::T
    count::C
end

"""Page of notes; its concrete type names mark that loads later."""
struct Page{N <: AbstractVector{<:Note}, M <: AbstractMark}
    notes::N
    mark::M
end

"""Loads before constant that fix defines for `Page`: fix stays manual."""
module Early

using ..AbstractElementGeneric: Page

"""No page."""
no_pages()::Int = length(Page[])

end

"""Star on page."""
struct Star <: AbstractMark end

"""Imports struct by name: fix adds constant to import."""
module Readers

using ..AbstractElementGeneric: AbstractMark, Note, Star

"""No note."""
no_notes()::Int = length(Note[])

"""Mark for page."""
mark()::AbstractMark = Star()

end

"""Edge with weight."""
struct Edge{W <: Real}
    weight::W
end

"""Edge type that package names already."""
const WholeEdge = Edge{Int}

"""Imports struct with constant that package has: fix adds that constant to import."""
module Graphs

using ..AbstractElementGeneric: Edge

"""No edge."""
no_edges()::Int = length(Edge[])

end

"""Uses name of new constant for other binding: fix stays manual."""
module Taken

using ..AbstractElementGeneric: Note

"""Number of plain notes."""
const PlainNote = 1

"""No note."""
no_notes()::Int = length(Note[]) + PlainNote

end

"""Package builds two types of this struct: fix stays manual."""
struct Mixed{T}
    value::T
end

"""Note of one word."""
note(word::String)::Note = Note(word, length(word))

"""Early return is empty: result annotation opens together with it."""
function notes(words::Vector{String})::Vector{Note}
    isempty(words) && return Note[]
    return [note(word) for word in words]
end

"""Empty list returns inside tuple: result annotation takes constant too."""
function counted(words::Vector{String})::Tuple{Vector{Note}, Int}
    if isempty(words)
        return Note[], 0
    end
    return [note(word) for word in words], length(words)
end

"""Annotation converts other struct of tuple, which has two types: fix stays manual."""
paired()::Tuple{Vector{Note}, Vector{Mixed}} = (Note[], [Mixed(1)])

"""Page of words."""
page(words::Vector{String})::Page = Page([note(word) for word in words], Star())

"""Empty list goes into struct."""
blank()::Page = Page(Note[], Star())

"""Empty list stands for missing key."""
latest(pages::Dict{String, Vector{Page}}, name::String)::Int = length(get(pages, name, Page[]))

"""Struct of other module: fix names constant through that module."""
tags(groups::Dict{String, Vector{Tags.Tag}})::Int = length(get(groups, "all", Tags.Tag[])) + length(Tags.tag("all").text)

"""Optional notes: union keeps `Nothing`."""
function optional(words::Vector{String})::Int
    found = Union{Nothing, Note}[]
    push!(found, nothing)
    for word in words
        push!(found, note(word))
    end
    return length(found)
end

"""Name of union that holds generic struct."""
const MaybeNote = Union{Nothing, Note}

"""Alias hides struct name: fix stays manual."""
no_notes()::Int = length(MaybeNote[])

"""Keys and values both name generic structs."""
index()::Int = length(Dict{Note, Edge}())

"""Package has constant for this type: fix adds none."""
edges()::Int = length(Edge[]) + Edge(1).weight

"""Two types of one struct."""
mixed()::Tuple = (Mixed(1), Mixed(0.5))

"""Fix stays manual."""
no_mixed()::Int = length(Mixed[])

"""Callers choose text type: fix stays manual."""
struct Quote{T <: AbstractString}
    text::T
end

"""Quote of caller text."""
quoted(text::AbstractString)::Quote = Quote(text)

"""Fix stays manual."""
no_quotes()::Int = length(Quote[])

"""Struct fix gives `rows` type parameter first: constant waits for it."""
struct Sheet{T <: AbstractString}
    title::T
    rows::AbstractVector{Int}
end

"""Sheet with one row."""
sheet()::Sheet = Sheet("first", [1])

"""Fix stays manual."""
no_sheets()::Int = length(Sheet[])

"""Ticket with number."""
struct Ticket{N <: Integer}
    number::N
end

"""First ticket."""
ticket()::Ticket = Ticket(1)

"""Takes lists of `Vector{Ticket}` only."""
queued(tickets::Vector{Ticket})::Int = length(tickets)

"""List with concrete element type fits no method: fix stays manual."""
no_tickets()::Int = queued(Ticket[])

end
