using Test: @test, @testset
using Corset: Corset
using Corset.Facts: Facts, Role
using Corset.Inference: PlainSearch, built_types, plain_type!, plain_union!
using Corset.Signatures: TUPLE_LENGTH
using Corset.StandIns: ArrayStandIn, IntStandIn

"""Generic structs whose concrete types tests search, and code that builds them."""
module PlainCases
struct Leaf{T<:AbstractString}
    text::T
end
struct Branch{L<:AbstractVector{<:Leaf},N}
    leaves::L
    count::N
end
struct Holder{B<:Branch}
    branch::B
end
struct Fixed{N,T}
    values::NTuple{N,T}
end
struct Shelf{L<:AbstractVector{<:Union{Nothing,Leaf}}}
    leaves::L
end
struct Ring{R}
    next::R
end
struct Narrow{T<:Real,V<:AbstractVector{T}}
    values::V
end
leaf(word::String) = Leaf(word)
leaves(words::Vector{String}) = map(leaf, words)
same(leaf::Leaf) = (leaf; 1)
end

"""Name of struct `type`."""
struct_name(type::Type)::Core.TypeName = Base.unwrap_unionall(type).name

"""Search of plain types when package code builds `built` types of `PlainCases` structs."""
function plain_search(built::Type...)::PlainSearch
    search = PlainSearch(
        IdDict{Core.TypeName,Vector{Type}}(
            struct_name(getglobal(PlainCases, name)) => Type[] for
            name in (:Leaf, :Branch, :Holder, :Fixed, :Shelf, :Ring, :Narrow)
        ),
        IdDict{Core.TypeName,Union{Nothing,DataType}}(),
    )
    # Package under check can be Corset itself: stand-in types are structs of package there.
    search.built[struct_name(ArrayStandIn)] = Type[]
    for item in built
        push!(search.built[struct_name(item)], item)
    end
    return search
end

"""Concrete type of `type` when package code builds `built` types of `PlainCases` structs."""
function plain(type::Type, built::Type...)::Union{Nothing,DataType}
    search = plain_search(built...)
    found = plain_type!(search, struct_name(type))
    # Second search of same struct reads memo.
    @test plain_type!(search, struct_name(type)) === found
    return found
end

@testset "plain type of generic struct" begin
    (; Leaf, Branch, Holder, Fixed, Shelf, Ring, Narrow) = PlainCases
    @testset "one value per parameter" begin
        @test plain(Leaf, Leaf{String}) === Leaf{String}
        @test isnothing(plain(Leaf))
        @test isnothing(plain(Leaf, Leaf{String}, Leaf{SubString{String}}))
        # Two calls each show one parameter.
        @test plain(
            Branch,
            Branch{Vector{Leaf{String}},N} where {N},
            Branch{L,Int} where {L<:AbstractVector{<:Leaf}},
        ) === Branch{Vector{Leaf{String}},Int}
    end
    @testset "types Corset chose count for nothing" begin
        @test isnothing(plain(Leaf, Leaf{AbstractString}))
        @test plain(Leaf, Leaf{AbstractString}, Leaf{String}) === Leaf{String}
        @test isnothing(plain(Ring, Ring{IntStandIn}))
        @test isnothing(plain(Ring, Ring{ArrayStandIn{IntStandIn,1}}))
        @test plain(Ring, Ring{ArrayStandIn{IntStandIn,1}}, Ring{Int}) === Ring{Int}
        @test isnothing(plain(Ring, Ring{Vector{IntStandIn}}))
        @test plain(Ring, Ring{Vector{IntStandIn}}, Ring{Int}) === Ring{Int}
        @test plain(Ring, Ring{A} where {A<:ArrayStandIn{<:Real,1}}, Ring{Int}) ===
            Ring{Int}
        @test plain(Ring, Ring{ArrayStandIn{T,1} where {T<:Leaf}}, Ring{Int}) === Ring{Int}
        @test isnothing(plain(Ring, Ring{Any}))
        @test isnothing(plain(Fixed, Fixed{TUPLE_LENGTH,Int}))
        @test plain(Fixed, Fixed{TUPLE_LENGTH,Int}, Fixed{3,Int}) === Fixed{3,Int}
    end
    @testset "parameter names other generic struct" begin
        built = (Leaf{String}, Branch{Vector{Leaf{String}},Int})
        @test plain(Branch, built...) === Branch{Vector{Leaf{String}},Int}
        # Bound names struct; no call shows its type.
        @test plain(Holder, built...) === Holder{Branch{Vector{Leaf{String}},Int}}
        @test isnothing(plain(Holder))
        # Struct stand-in holds bounds: plain type of struct takes its place.
        @test plain(Ring, Ring{Leaf{AbstractString}}, Leaf{String}) === Ring{Leaf{String}}
        @test plain(Ring, Ring{Tuple{Int,Leaf{AbstractString}}}, Leaf{String}) ===
            Ring{Tuple{Int,Leaf{String}}}
        @test plain(Ring, Ring{Union{Nothing,Leaf{AbstractString}}}, Leaf{String}) ===
            Ring{Union{Nothing,Leaf{String}}}
        # `Leaf` has no plain type.
        @test isnothing(plain(Ring, Ring{Leaf{AbstractString}}))
        @test isnothing(plain(Ring, Ring{Union{Nothing,Leaf{AbstractString}}}))
        # Type cannot hold itself.
        @test isnothing(plain(Ring, Ring{Ring{AbstractString}}))
    end
    @testset "list of open struct waits for its own fix" begin
        open = Branch{Vector{Leaf},Int}
        @test isnothing(plain(Branch, open, Leaf{String}))
        # One call builds open list; `Branch` still has two types.
        @test isnothing(plain(Branch, open, Branch{Vector{Leaf{String}},Int}, Leaf{String}))
        @test isnothing(plain(Ring, Ring{Vector{Leaf}}, Ring{Int}, Leaf{String}))
        @test isnothing(plain(Ring, Ring{Dict{String,Vector{Leaf}}}, Leaf{String}))
        @test isnothing(plain(Ring, Ring{Vector{Union{Nothing,Leaf}}}, Leaf{String}))
        @test isnothing(plain(Ring, Ring{Tuple{Int,Leaf}}, Leaf{String}))
        @test isnothing(plain(Ring, Ring{Union{Nothing,Leaf}}, Leaf{String}))
        @test isnothing(plain(Ring, Ring{Branch{Vector{Leaf},Int}}, Leaf{String}))
        @test isnothing(plain(Ring, Ring{Vector{Ring}}))
    end
    @testset "list of struct stand-in counts for nothing" begin
        @test isnothing(plain(Ring, Ring{Vector{Leaf{AbstractString}}}, Leaf{String}))
        @test plain(Ring, Ring{Vector{Leaf{AbstractString}}}, Ring{Int}) === Ring{Int}
        # Tuple length of struct inside container is choice of Corset.
        @test isnothing(plain(Ring, Ring{Vector{Fixed{TUPLE_LENGTH,Int}}}, Fixed{3,Int}))
        # Bound of field names open struct in union: value of call still counts.
        mixed = Shelf{Vector{Union{Nothing,Leaf{String}}}}
        @test plain(Shelf, mixed) === mixed
        # Bound of variable inside container names struct; list fits it.
        @test plain(
            Branch, Branch{Vector{Leaf{String}},Int}, Branch{Vector{L},Int} where {L<:Leaf}
        ) === Branch{Vector{Leaf{String}},Int}
    end
    @testset "type without value rules out value of other call" begin
        # Optional field: call gives `nothing` or leaf.
        optional = Ring{R} where {R<:Union{Nothing,Leaf}}
        @test isnothing(plain(Ring, Ring{Nothing}, optional, Leaf{String}))
        @test isnothing(plain(Ring, Ring{Nothing}, optional))
        # Builder that gives every value one type covers both.
        @test plain(Ring, Ring{Union{Nothing,Leaf{String}}}, optional, Leaf{String}) ===
            Ring{Union{Nothing,Leaf{String}}}
        # Inference splits union: bound names type of second call.
        @test isnothing(plain(Ring, Ring{Nothing}, Ring{R} where {R<:Leaf}, Leaf{String}))
        @test plain(Ring, Ring{R} where {R<:Leaf}, Leaf{String}) === Ring{Leaf{String}}
        # `Branch` has no concrete type, and it is not `Nothing`.
        @test isnothing(plain(Ring, Ring{Nothing}, Ring{Branch}))
        # Third call rules out one of two values: struct still has two types.
        @test isnothing(plain(Ring, Ring{Nothing}, Ring{Int}, Ring{R} where {R<:Integer}))
        # Other callers choose these types.
        @test plain(Ring, Ring{Int}, Ring{IntStandIn}) === Ring{Int}
        @test plain(Ring, Ring{Int}, Ring{R} where {R<:Integer}) === Ring{Int}
        @test plain(Fixed, Fixed{3,Int}, Fixed{N,Int} where {N}) === Fixed{3,Int}
        # Bound names other parameter.
        @test plain(
            Narrow,
            Narrow{Int,Vector{Int}},
            Narrow{T,V} where {T<:Integer,V<:AbstractVector{T}},
        ) === Narrow{Int,Vector{Int}}
    end
    @testset "containers keep element types code wrote" begin
        @test plain(Ring, Ring{Vector{Real}}) === Ring{Vector{Real}}
        @test plain(Ring, Ring{Vector{Any}}) === Ring{Vector{Any}}
        @test plain(Ring, Ring{Vector{Type}}) === Ring{Vector{Type}}
        @test plain(Ring, Ring{Vector{Union{Nothing,Int}}}) ===
            Ring{Vector{Union{Nothing,Int}}}
        @test plain(Ring, Ring{Vector{Tuple{Vararg{Int}}}}) ===
            Ring{Vector{Tuple{Vararg{Int}}}}
        # Dimension count equals `TUPLE_LENGTH`, and `Array` holds it as tuple length.
        @test plain(Ring, Ring{Array{Int,2}}) === Ring{Array{Int,2}}
        @test isnothing(plain(Ring, Ring{Type}))
        # Comprehension that can be empty.
        @test isnothing(plain(Ring, Ring{Vector{Union{}}}))
        @test isnothing(plain(Ring, Ring{Vector{Union{}}}, Ring{Vector{Int}}))
        @test isnothing(plain(Ring, Ring{Vector{T}} where {T<:Real}))
        @test isnothing(plain(Ring, Ring{Tuple{Vararg{Int}}}))
        @test plain(Ring, Ring{:name}) === Ring{:name}
        @test plain(Ring, Ring{nothing}) === Ring{nothing}
    end
    @testset "text of unknown value is plain string" begin
        annotated = Base.AnnotatedString{String}
        @test plain(Leaf, Leaf{String}, Leaf{annotated}) === Leaf{String}
        @test plain(Leaf, Leaf{annotated}) === Leaf{annotated}
    end
    @testset "bounds reject parameters that separate calls show" begin
        @test isnothing(
            plain(
                Narrow,
                Narrow{Int,V} where {V<:AbstractVector{Int}},
                Narrow{T,Vector{Float64}} where {T<:Real},
            ),
        )
        # Stand-in admits any storage; bound of struct does not.
        @test isnothing(
            plain(
                Narrow,
                Narrow{Int,ArrayStandIn{Int,1}},
                Narrow{T,Vector{Float64}} where {T<:Real},
            ),
        )
    end
end

@testset "struct with few types takes union of them" begin
    (; Leaf, Branch, Ring) = PlainCases
    few(type::Type, built::Type...)::Union{Nothing,Union} =
        plain_union!(plain_search(built...), struct_name(type))
    @test few(Ring, Ring{Int}, Ring{Float64}) === Union{Ring{Int},Ring{Float64}}
    @test few(Ring, Ring{Int}, Ring{Float64}, Ring{Bool}) ===
        Union{Ring{Int},Ring{Float64},Ring{Bool}}
    # Inference widens union of four types.
    @test isnothing(few(Ring, Ring{Int}, Ring{Float64}, Ring{Bool}, Ring{Char}))
    @test isnothing(few(Ring, Ring{Int}))
    @test isnothing(few(Ring))
    # Callers choose third type.
    @test few(Leaf, Leaf{String}, Leaf{SubString{String}}, Leaf{AbstractString}) ===
        Union{Leaf{String},Leaf{SubString{String}}}
    # Parameters of one call stay together.
    leaves = Vector{Leaf{String}}
    @test few(Branch, Branch{leaves,Int}, Branch{leaves,UInt8}, Leaf{String}) ===
        Union{Branch{leaves,Int},Branch{leaves,UInt8}}
    # Open type can be one that no call shows.
    @test few(Ring, Ring{Int}, Ring{Float64}, Ring{R} where {R<:Integer}) ===
        Union{Ring{Int},Ring{Float64}}
    @test isnothing(few(Ring, Ring{Int}, Ring{Float64}, Ring{R} where {R<:Leaf}))
    # Open list waits for its own fix.
    @test isnothing(few(Ring, Ring{Int}, Ring{Float64}, Ring{Vector{Leaf}}, Leaf{String}))
    # Fix of optional field gives struct one type.
    @test isnothing(few(Ring, Ring{Nothing}, Ring{Int}))
    # Interpolated text of unknown value is plain string.
    annotated = Base.AnnotatedString{String}
    @test isnothing(few(Leaf, Leaf{String}, Leaf{annotated}))
end

@testset "container takes plain types for its open parameters" begin
    (; Leaf) = PlainCases
    plain_container = Corset.Rules.AbstractElement.plain_container
    @test plain_container(Dict{String,Leaf}, [Leaf{String}]) === Dict{String,Leaf{String}}
    # Line can hold facts of other construction: they name other types.
    @test isnothing(plain_container(Dict{String,Int}, [Leaf{String}]))
end

"""Typed code of `method` on argument `types`."""
code(method::Function, types::Type...)::Core.CodeInfo =
    first(only(code_typed(method, types; optimize=false)))

@testset "types that calls build" begin
    (; Leaf, leaf, leaves, same) = PlainCases
    structs = Base.IdSet{Core.TypeName}([struct_name(Leaf)])
    @test built_types(code(leaf, String), structs) == [Leaf{String}]
    @test built_types(code(leaves, Vector{String}), structs) == [Leaf{String}]
    # Argument type is choice of caller.
    @test isempty(built_types(code(same, Leaf{String}), structs))
    @test isempty(built_types(code(leaf, String), Base.IdSet{Core.TypeName}()))
    (; Branch) = PlainCases
    push!(structs, struct_name(Branch))
    """Types of `structs` inside `type`."""
    function inside(type::Type)::Vector{Type}
        found = Type[]
        Corset.Inference.struct_types!(found, Base.IdSet{Type}(), type, TypeVar[], structs)
        return found
    end
    # Bare struct name shows no parameter.
    @test isempty(inside(Union{Nothing,Leaf}))
    @test inside(Dict{String,Leaf{String}}) == [Leaf{String}]
    @test inside(Tuple{Leaf{String},Vector{Leaf{String}}}) == [Leaf{String}]
    @test inside(Union{Nothing,Branch{Vector{Leaf{String}},Int}}) ==
        [Branch{Vector{Leaf{String}},Int}, Leaf{String}]
    # Type variables around struct close it.
    @test inside(Ref{Branch{Vector{Leaf},N}} where {N<:Integer}) ==
        [Branch{Vector{Leaf},N} where {N<:Integer}]
end
