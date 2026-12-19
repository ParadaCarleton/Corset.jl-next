using Test: @test, @testset
using Corset: Corset
using Corset.Facts: Contents
using Corset.Elements: constructions
using Moshi.Data: isa_variant

"""Methods that `Elements` scans: containers built with written element type that is not concrete."""
module ElementCases
    struct Holder{A}
        value::A
    end
    literal(x) = Holder[Holder(x), Holder(x)]
    promoting(x) = Real[x, 2.0]
    comprehension(xs) = Holder[Holder(x) for x in xs if x > 0]
    function filled(xs)
        out = Holder[]
        for x in xs
            push!(out, Holder(x))
        end
        return out
    end
    function counted(xs)
        out = Holder[]
        for x in xs
            pushfirst!(out, Holder(x))
        end
        append!(out, [Holder(1)])
        return length(out)
    end
    pairs_table(xs) = Dict{Int, Holder}(x => Holder(x) for x in xs)
    two_pairs(x) = Dict{Int, Holder}(1 => Holder(x), 2 => Holder(x))
    square(n) = Matrix{Holder}(undef, n, n)
    function keyed(xs)
        table = Dict{Int, Holder}()
        for x in xs
            table[x] = Holder(x)
        end
        return length(table)
    end
    function placed(xs)
        out = Vector{Holder}(undef, length(xs))
        for (index, x) in enumerate(xs)
            out[index] = Holder(x)
        end
        insert!(out, 1, Holder(0))
        return isempty(out)
    end
    function reassigned(flag)
        out = Holder[]
        flag && (out = Holder[])
        return length(out)
    end
    captured(xs) = (out = Holder[]; foreach(x -> push!(out, Holder(x)), xs); length(out))
    handed(xs) = sum(holder -> holder.value, Holder[Holder(x) for x in xs])
    # No construction: element type settled, or bare constructor names none.
    concrete(xs) = Int[x for x in xs]
    owned(xs) = Any[x for x in xs]
    bare(xs) = Set(xs)
end

"""Constructions of `f` called with `types`, from its unoptimized typed code."""
function built(f::Function, types::Type)::Vector{Corset.Elements.Built}
    code = first(only(code_typed(f, types; optimize = false)))
    return constructions(code, Core.Compiler.VarState[], Corset.Interpreters.Interpreter(Base.get_world_counter()))
end

@testset "constructions with values give untyped type" begin
    holder = ElementCases.Holder{Int}
    literal = only(built(ElementCases.literal, Tuple{Int}))
    @test isa_variant(literal.contents, Contents.Untyped)
    @test literal.contents.type == Vector{holder}
    @test literal.declared == Vector{ElementCases.Holder}
    @test literal.escapes
    @test isempty(literal.written)
    comprehension = only(built(ElementCases.comprehension, Tuple{Vector{Int}}))
    @test comprehension.contents.type == Vector{holder}
    table = only(built(ElementCases.pairs_table, Tuple{Vector{Int}}))
    @test table.contents.type == Dict{Int, holder}
    @test table.declared == Dict{Int, ElementCases.Holder}
    @test only(built(ElementCases.two_pairs, Tuple{Int})).contents.type == Dict{Int, holder}
    @test isa_variant(only(built(ElementCases.promoting, Tuple{Int})).contents, Contents.Promoting)
end

@testset "empty constructions collect later writes" begin
    holder = ElementCases.Holder{Int}
    filled = only(built(ElementCases.filled, Tuple{Vector{Int}}))
    @test isa_variant(filled.contents, Contents.Empty)
    @test filled.written == [holder]
    @test filled.escapes
    square = only(built(ElementCases.square, Tuple{Int}))
    @test isa_variant(square.contents, Contents.Empty)
    @test square.declared == Matrix{ElementCases.Holder}
    counted = only(built(ElementCases.counted, Tuple{Vector{Int}}))
    @test counted.written == [holder, holder]
    @test !counted.escapes
    keyed = only(built(ElementCases.keyed, Tuple{Vector{Int}}))
    @test keyed.written == [Pair{Int, holder}]
    @test !keyed.escapes
    placed = filter(found -> isa_variant(found.contents, Contents.Empty), built(ElementCases.placed, Tuple{Vector{Int}}))
    @test only(placed).written == [holder, holder]
    @test !only(placed).escapes
end

@testset "aliased or captured containers escape" begin
    @test all(found -> found.escapes, built(ElementCases.reassigned, Tuple{Bool}))
    @test only(built(ElementCases.captured, Tuple{Vector{Int}})).escapes
    handed = only(built(ElementCases.handed, Tuple{Vector{Int}}))
    @test handed.escapes
    @test handed.contents.type == Vector{ElementCases.Holder{Int}}
end

@testset "untyped constructor frees held parameters only" begin
    @test Corset.Elements.untyped_constructor(Matrix{ElementCases.Holder}, 1) == Matrix
    @test Corset.Elements.untyped_constructor(Dict{Int, ElementCases.Holder}, 2) == Dict
end

@testset "settled element types and bare constructors give no construction" begin
    @test isempty(built(ElementCases.concrete, Tuple{Vector{Int}}))
    @test isempty(built(ElementCases.owned, Tuple{Vector{Int}}))
    @test isempty(built(ElementCases.bare, Tuple{Vector{Int}}))
end
