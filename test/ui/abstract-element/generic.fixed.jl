# ==> src/AbstractElementGeneric.jl
#! format: off
"""Containers of generic structs: fix names concrete type that package builds."""
module AbstractElementGeneric

"""Tags in module of their own."""
module Tags

"""Tag with text."""
struct Tag{T <: AbstractString}
    text::T
end

"""`Tag` with concrete type parameters, for container elements."""
const PlainTag = Tag{String}

"""Tag of one word."""
tag(word::String)::Tag = Tag(word)

"""Link with weight."""
struct Link{W <: Real}
    weight::W
end

"""Link type that package names already."""
const WholeLink = Link{Int}

"""Link of weight one."""
link()::Link = Link(1)

"""Shape of pin."""
abstract type AbstractShape end

"""Pin; its concrete type names shape that loads later."""
struct Pin{S <: AbstractShape}
    shape::S
end

"""Loads before constant that fix defines for `Pin`: fix stays manual."""
module Early

using ..Tags: Pin

"""No pin."""
no_pins()::Int = length(Pin[])

end

"""Round pin."""
struct Round <: AbstractShape end

"""Pin with round shape."""
pin()::Pin = Pin(Round())

end

"""Imports structs by name: fix adds constants to import, new one and one that package has."""
module Readers

using Base: OneTo
using ..Tags: Link, WholeLink, Tag, PlainTag, tag

"""Import from other package gains no constant."""
steps()::Int = length(OneTo(3))

"""No tag."""
no_tags()::Int = length(PlainTag[]) + length(tag("one").text)

"""No link."""
no_links()::Int = length(WholeLink[])

end

"""Uses name of new constant for other binding: fix stays manual."""
module Taken

using ..Tags: Tag

"""Number of plain tags."""
const PlainTag = 1

"""No tag."""
no_tags()::Int = length(Tag[]) + PlainTag

end

"""Mark on page."""
abstract type AbstractMark end

"""Note with count; package builds it from `String` and `Int` only."""
struct Note{T <: AbstractString, C <: Integer}
    text::T
    count::C
end

"""`Note` with concrete type parameters, for container elements."""
const PlainNote = Note{String, Int64}

"""Page of notes; its concrete type names mark that loads later."""
struct Page{N <: AbstractVector{<:Note}, M <: AbstractMark}
    notes::N
    mark::M
end

"""Star on page."""
struct Star <: AbstractMark end

"""`Page` with concrete type parameters, for container elements."""
const PlainPage = Page{Vector{PlainNote}, Star}

"""Edge with weight."""
struct Edge{W <: Real}
    weight::W
end

"""Edge type that package names already."""
const WholeEdge = Edge{Int}

"""Package builds two types of this struct: constant is union of them."""
struct Mixed{T}
    value::T
end

"""`Mixed` of each type that package builds, for container elements."""
const PlainMixed = Union{Mixed{Float64}, Mixed{Int64}}

"""Note of one word."""
note(word::String)::Note = Note(word, length(word))

"""Early return is empty: result annotation opens together with it."""
function notes(words::Vector{String})::Vector{<:Note}
    isempty(words) && return PlainNote[]
    return [note(word) for word in words]
end

"""Empty list returns inside tuple: result annotation takes constant too."""
function counted(words::Vector{String})::Tuple{Vector{PlainNote}, Int}
    if isempty(words)
        return PlainNote[], 0
    end
    return [note(word) for word in words], length(words)
end

"""Other struct of tuple has two types: annotation takes constant for `Note` alone."""
paired()::Tuple{Vector{PlainNote}, Vector{Mixed}} = (PlainNote[], [Mixed(1)])

"""Written list returns inside tuple."""
function gathered(words::Vector{String})::Tuple{Int, Vector{PlainNote}}
    found = PlainNote[]
    for word in words
        length(word) > 1 && push!(found, note(word))
    end
    return length(words), found
end

"""Page of words."""
page(words::Vector{String})::Page = Page([note(word) for word in words], Star())

"""Pad of notes."""
struct Pad{N <: AbstractVector{<:Note}}
    notes::N
end

"""Pad of words."""
pad(words::Vector{String})::Pad = Pad([note(word) for word in words])

"""Empty list goes into struct."""
blank()::Pad = Pad(PlainNote[])

"""`blank` builds `Pad` with open list: constant for `Pad` waits for fix of that list."""
no_pads()::Int = length(Pad[])

"""Empty list stands for missing key."""
latest(pages::Dict{String, Vector{Page}}, name::String)::Int = length(get(pages, name, PlainPage[]))

"""Struct of other module: fix names constant through that module."""
tags(groups::Dict{String, Vector{Tags.Tag}})::Int = length(get(groups, "all", Tags.PlainTag[])) + length(Tags.tag("all").text)

"""Optional notes: union keeps `Nothing`."""
function optional(words::Vector{String})::Int
    found = Union{Nothing, PlainNote}[]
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
index()::Int = length(Dict{PlainNote, WholeEdge}())

"""Package has constant for this type: fix adds none."""
edges()::Int = length(WholeEdge[]) + Edge(1).weight

"""Two types of one struct."""
mixed()::Tuple = (Mixed(1), Mixed(0.5))

"""List takes both types."""
no_mixed()::Int = length(PlainMixed[])

"""Written list takes both types too."""
function scores()::Int
    found = PlainMixed[]
    push!(found, Mixed(1))
    push!(found, Mixed(0.5))
    return length(found)
end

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

"""Type of variable takes constant too."""
function annotated()::Int
    found::Vector{PlainNote} = PlainNote[]
    return length(found)
end

"""Variable with other type keeps list: fix stays manual."""
function converted()::Int
    found::Vector{Union{Nothing, Note}} = Note[]
    return length(found)
end

"""Assertion on result of other method opens: list there takes constant."""
asserted(words::Vector{String})::Int = length(notes(words)::Vector{<:Note})

"""Assertion on value of cache opens with its union."""
cached(cache::Dict{String, Any})::Bool = isnothing(cache["notes"]::Union{Nothing, Vector{<:Note}})

"""Memo with text and number of uses."""
struct Memo{T <: AbstractString}
    text::T
end

"""`Memo` with concrete type parameters, for container elements."""
const PlainMemo = Memo{String}

"""Caller picks text type; package itself builds `Memo{String}` only, so constant names that type."""
memo(text::AbstractString)::Memo = Memo(text)

"""Memo of package itself."""
blank_memo()::Memo = Memo("none")

"""List rejects memo of caller with other text type: fix is `breaking`."""
no_memos()::Vector{<:Memo} = PlainMemo[]

"""Stamp with number."""
struct Stamp{N <: Integer}
    number::N
end

"""First stamp."""
stamp()::Stamp = Stamp(1)

"""Tests for exact list type."""
stamped(found::Any)::Bool = found isa Vector{Stamp}

"""Test for `Vector{Stamp}` is false for other list: fix stays manual."""
no_stamps()::Int = length(Stamp[])

"""Number inside element type stays."""
no_pairs()::Int = length(Tuple{PlainNote, Array{Int, 2}}[])

"""List after call that always throws has no facts: fix stays manual."""
function refused()::Int
    error("no notes")
    return length(Note[])
end

"""Suit of card."""
@enum Suit::Int8 hearts spades

"""Card; its concrete type names enum."""
struct Card{S}
    suit::S
end

"""`Card` with concrete type parameters, for container elements."""
const PlainCard = Card{Suit}

"""First card."""
card()::Card = Card(hearts)

"""Constant follows enum and struct."""
no_cards()::Int = length(PlainCard[])

"""Entry; its concrete type names fields of tuple, and type of other module."""
struct Entry{P}
    parts::P
end

"""`Entry` with concrete type parameters, for container elements."""
const PlainEntry = Entry{@NamedTuple{tag::Tags.Tag{String}, page::Int64}}

"""Entry with tag."""
entry()::Entry = Entry((tag = Tags.tag("first"), page = 1))

"""Constant follows module and struct."""
no_entries()::Int = length(PlainEntry[])

"""Claim with number."""
struct Claim{N}
    number::N
end

"""Takes name of constant that fix would define."""
const PlainClaim = 1

"""First claim."""
claim()::Claim = Claim(PlainClaim)

"""Name of constant is taken: fix stays manual."""
no_claims()::Int = length(Claim[])

"""Action to run."""
struct Action{F}
    run::F
end

"""Action with closure."""
action()::Action = Action(number -> number + 1)

"""Source has no definition of closure type: fix stays manual."""
no_actions()::Int = length(Action[])

"""Scale by factor in its type."""
struct Scale{F} end

"""Scale by one and a half."""
scale()::Scale = Scale{1.5}()

"""Corset reads no fraction in type text: fix stays manual."""
no_scales()::Int = length(Scale[])

"""Name of `Note` with one open parameter."""
const TextNote = Note{String}

"""Alias fixes one parameter and leaves other: fix stays manual."""
no_text_notes()::Int = length(TextNote[])

end
