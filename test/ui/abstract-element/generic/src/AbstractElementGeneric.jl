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

"""Star on page."""
struct Star <: AbstractMark end

"""Edge with weight."""
struct Edge{W <: Real}
    weight::W
end

"""Edge type that package names already."""
const WholeEdge = Edge{Int}

"""Note of one word."""
note(word::String)::Note = Note(word, length(word))

"""Early return is empty: result annotation opens together with it."""
function notes(words::Vector{String})::Vector{Note}
    isempty(words) && return Note[]
    return [note(word) for word in words]
end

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

"""Package builds two types of this struct: fix stays manual."""
struct Mixed{T}
    value::T
end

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
