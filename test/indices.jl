# Fixtures of `one-based-range` run on offset arrays: code with index proof gives same result; code without throws.
using Corset: Corset
using EvilArrays: EvilArray
using Test: @test, @testset, @test_throws

include(joinpath(@__DIR__, "ui", "one-based-range", "negative", "src", "OneBasedRangeNegative.jl"))
include(joinpath(@__DIR__, "ui", "one-based-range", "positive", "src", "OneBasedRangePositive.jl"))

const Negative = OneBasedRangeNegative
const Positive = OneBasedRangePositive

@testset "index proof holds on offset arrays" begin
    floats, ints, sorted, matrix = [3.0, -1.0, 2.0], [-2, 0, 5, 7], [1, 3, 3, 8], [1.0 2.0; 3.0 4.0]
    @test Negative.total(EvilArray(floats)) == Negative.total(floats)
    @test Negative.head(EvilArray(ints)) == -2
    @test Negative.tail(EvilArray(ints)) == 7
    evil = EvilArray(ints)
    @test parent(Negative.copy_into!(similar(evil), evil)) == ints
    @test parent(Negative.added!(copy(evil), evil)) == 2 .* ints
    @test_throws DimensionMismatch Negative.added!(EvilArray(ints), EvilArray(ints))
    @test_throws ArgumentError Negative.guarded_head(EvilArray(ints))
    @test parent(Negative.doubled(EvilArray(floats))) == 2 .* floats
    for target in -1:9
        offset = EvilArray(sorted)
        @test Negative.first_at_least(offset, target) - firstindex(offset) + 1 == Negative.first_at_least(sorted, target)
    end
    @test Negative.trace(EvilArray(matrix)) == Negative.trace(matrix) == 5.0
    @test all(iszero, Negative.zeroed!(EvilArray(copy(matrix))))
    @test Negative.first_positive(EvilArray(ints)) == 5
    @test Negative.largest(EvilArray(floats)) == 3.0
    rising = EvilArray(floats)
    @test Negative.first_rising(rising, rising .+ 0.5) == Negative.first_rising(floats, floats .+ 0.5) == 3.5
    @test Negative.first_nonzero_column(EvilArray([0.0 2.0; 0.0 4.0])) == 2.0
    @test Negative.best_at(EvilArray(floats)) == 3.0
    offset = EvilArray(floats)
    @test Negative.simd_total(offset, similar(offset) .= offset) == Negative.simd_total(floats, floats)
    @test Negative.column_sums(EvilArray(matrix)) == Negative.column_sums(matrix) == [4.0, 6.0]
    @test sum(Negative.slice(evil, firstindex(evil), firstindex(evil) + 1)) == sum(Negative.slice(ints, 1, 2)) == -2
    @test Negative.capped(evil, typemax(Int)) == Negative.capped(ints, typemax(Int)) == 7
    @test Negative.scaled_head(EvilArray(floats)) == 7.0
    @test_throws ArgumentError Negative.guarded_total(evil)
    @test Negative.ends(evil) == Negative.ends(ints) == 5
    @test Negative.first_at(evil) == -2 && Negative.last_forwarded(evil) == 7
    @test_throws ArgumentError Negative.guarded_at(evil)
    @test Negative.agreed_at(evil, copy(evil)) == -2
    @test Negative.grid_total() == 1.5
    @test_throws DimensionMismatch Negative.agreed_at(evil, EvilArray(ints))
    @test Negative.vector_at(ints) == -2
    @test Negative.second(evil) == 0
end

@testset "code without index proof fails on offset arrays" begin
    floats, ints, matrix = [3.0, -1.0, 2.0], [-2, 0, 5, 7], [1.0 2.0; 3.0 4.0]
    @test_throws BoundsError Positive.total(EvilArray(floats))
    @test_throws BoundsError Positive.head(EvilArray(ints))
    @test_throws BoundsError Positive.doubled!(EvilArray(zeros(3)), floats)
    @test_throws BoundsError Positive.copy_into!(EvilArray(zeros(Int, 4)), ints)
    @test_throws BoundsError Positive.trace(EvilArray(matrix))
    @test_throws BoundsError Positive.picked(Positive.Picks([1, 2]), EvilArray(floats))
    @test_throws BoundsError Positive.first_at_least(EvilArray(ints), 3)
    @test_throws BoundsError Positive.first_negative(EvilArray(floats))
    evil = EvilArray(ints)
    @test_throws BoundsError Positive.parent_of(evil, lastindex(evil))
    @test_throws BoundsError Positive.prefix(evil, 2)
    @test_throws BoundsError Positive.offset_only(evil)
    @test_throws BoundsError Positive.aliased_offset(evil)
    @test_throws BoundsError Positive.both_heads(evil, evil)
    @test_throws BoundsError Positive.capped_by(evil, EvilArray(ints), typemax(Int))
    @test_throws BoundsError Positive.corner(EvilArray(matrix))
    @test_throws BoundsError Positive.first_pick(evil)
    @test_throws BoundsError Positive.forwarded_first(evil)
    @test_throws BoundsError Positive.cross_pick(evil, EvilArray(ints))
    @test_throws BoundsError Positive.offset_pick(evil)
    @test_throws BoundsError Positive.aliased_pick(evil)
    @test_throws BoundsError Positive.renamed_pick(evil)
    @test_throws BoundsError Positive.copied_pick(evil)
    @test_throws BoundsError Positive.computed_pick(evil)
    @test_throws BoundsError Positive.either_pick(evil, false)
    @test_throws BoundsError Positive.tagged_first(evil)
    @test_throws BoundsError Positive.bumped(EvilArray(copy(ints)))
    @test_throws BoundsError Positive.shifted!(EvilArray(copy(ints)))
    @test_throws BoundsError Positive.shifted_row!(EvilArray([1 2 3; 4 5 6; 7 8 9]))
end

using Corset.Effects: Effects, offset_type, offset_signature, OffsetArray
using Corset.StandIns: ArrayStandIn, DenseStandIn
using Corset.Facts: Span, UnprovenIndex, Precision, Confidence, Role
using Corset.Syntax: parse_file

"""Struct whose bound rejects offset array."""
struct Dense{A <: DenseVector{Float64}}
    data::A
end

dense_sum(xs::DenseVector{Float64})::Float64 = sum(xs)
any_sum(xs::AbstractVector{Float64}, ys::DenseVector{Float64})::Float64 = sum(xs) + sum(ys)
same_sum(xs::T, ys::T) where {T <: AbstractVector{Float64}} = sum(xs) + sum(ys)
mixed_sum(xs::T, ys::T, zs::U) where {T <: AbstractVector{Float64}, U <: DenseVector{Float64}} = sum(xs) + sum(ys) + sum(zs)
chained_sum(xs::T, ys::T, zs::S) where {T <: AbstractVector{Float64}, S <: T} = sum(xs) + sum(ys) + sum(zs)
bounded_sum(lookup::Ref{Dict{K, Int}}, xs::T) where {T <: AbstractVector, K >: T} = sum(xs)

"""Index array in tuple on offset branch through alias with open alternative."""
function mixed_index(box, fallback, flag)
    xs = first(box)
    firstindex(xs) == 1 && return 0
    pick = flag ? getindex : fallback
    return pick(xs, 1)
end

"""Pass array to function argument without known indexing alternative."""
open_index(xs, fallback) = fallback(xs, 1)

"""Pass stand-in to alias with captured closure as possible callee."""
function closure_index(xs, flag, index)
    firstindex(xs) == 1 && return xs
    pick = flag ? copy : (values -> values[index])
    return pick(xs)
end

@testset "offset stand-in replaces array stand-in where bounds allow" begin
    vector = ArrayStandIn{Float64, 1}
    @test offset_type(vector) == OffsetArray{Float64, 1, vector}
    @test offset_type(Union{Nothing, vector}) == Union{Nothing, OffsetArray{Float64, 1, vector}}
    @test offset_type(ArrayStandIn{<:Any, 1}) == (OffsetArray{T, 1, ArrayStandIn{T, 1}} where {T})
    @test offset_type(Vector{vector}) == Vector{OffsetArray{Float64, 1, vector}}
    @test offset_type(Dense{DenseStandIn{Float64, 1}}) == Dense{DenseStandIn{Float64, 1}}
    @test offset_type(Int) == Int
    dense, plain = DenseStandIn{Float64, 1}, ArrayStandIn{Float64, 1}
    @test isnothing(offset_signature(only(methods(dense_sum)), Tuple{typeof(dense_sum), dense}))
    @test offset_signature(only(methods(any_sum)), Tuple{typeof(any_sum), plain, dense}) == Tuple{typeof(any_sum), OffsetArray{Float64, 1, plain}, dense}
    # Lowered code keeps indexing that one-based stand-in drops.
    @test Effects.lowered_indexing(only(methods(Positive.offset_only))) && !Effects.lowered_indexing(only(methods(dense_sum)))
    @test Effects.lowered_indexing(only(methods(Positive.aliased_offset)))
    @test Effects.lowered_indexing(only(methods(mixed_index)))
    @test !Effects.lowered_indexing(only(methods(open_index)))
    # Slot read of alias is its own SSA statement before call (`%8 = _3; (%8)(xs, 1)`).
    aliased = Tuple{typeof(Positive.aliased_pick), ArrayStandIn{Int, 1}}
    @test Effects.lowered_passes(only(methods(Positive.aliased_pick)), aliased, Set{Module}([Positive]))
    @test !Effects.lowered_passes(only(methods(dense_sum)), Tuple{typeof(dense_sum), dense}, Set{Module}([Positive]))
    # Slot alias of array argument (`ys = xs`) passes it too.
    @test Effects.lowered_passes(only(methods(Positive.renamed_pick)), Tuple{typeof(Positive.renamed_pick), ArrayStandIn{Int, 1}}, Set{Module}([Positive]))
    @test Effects.lowered_passes(only(methods(Positive.copied_pick)), Tuple{typeof(Positive.copied_pick), ArrayStandIn{Int, 1}}, Set{Module}([Positive]))
    @test Effects.lowered_passes(only(methods(Positive.computed_pick)), Tuple{typeof(Positive.computed_pick), ArrayStandIn{Int, 1}}, Set{Module}([Positive]))
    # Callee slot that holds `copy` or computed function stays unresolved.
    @test Effects.lowered_passes(only(methods(Positive.either_pick)), Tuple{typeof(Positive.either_pick), ArrayStandIn{Int, 1}, Bool}, Set{Module}([Positive]))
    @test Effects.lowered_passes(only(methods(closure_index)), Tuple{typeof(closure_index), plain, Bool, Int}, Set{Module}([@__MODULE__]))
    # Arguments that share type variable change together.
    offset = OffsetArray{Float64, 1, plain}
    @test offset_signature(only(methods(same_sum)), Tuple{typeof(same_sum), plain, plain}) == Tuple{typeof(same_sum), offset, offset}
    # Group of shared type changes without argument that its own bound rejects.
    @test offset_signature(only(methods(mixed_sum)), Tuple{typeof(mixed_sum), plain, plain, dense}) == Tuple{typeof(mixed_sum), offset, offset, dense}
    # Variable bounded by shared variable joins its group.
    @test offset_signature(only(methods(chained_sum)), Tuple{typeof(chained_sum), plain, plain, plain}) == Tuple{typeof(chained_sum), offset, offset, offset}
    # Lower-bounded variable: no intersection, blind spot cause.
    @test offset_signature(only(methods(bounded_sum)), Tuple{typeof(bounded_sum), Ref{Dict{plain, Int}}, plain}) == Effects.OFFSET_LOWER_BOUND
    @test !Effects.lower_bounded(only(methods(chained_sum)).sig)
    # No array stand-in to replace: no blind spot.
    @test isnothing(offset_signature(only(methods(bounded_sum)), Tuple{typeof(bounded_sum), Ref{Dict{Vector{Float64}, Int}}, Vector{Float64}}))
end

@testset "dimension count has no upper limit" begin
    @test Effects.dimension_count(Array{Float64, 9}) == 9
    @test Effects.dimension_count(OffsetArray{Float64, 12, ArrayStandIn{Float64, 12}}) == 12
    @test Effects.dimension_count(Vector) == 1
    @test Effects.dimension_count(Array{Int, 0}) == 0
    @test Effects.dimension_count(Union{Vector{Int}, SubArray{Int, 1}}) == 1
    @test Effects.dimension_count(Union{Vector{T}, Matrix{T}} where {T}) === nothing
    @test Effects.dimension_count(Array{Float64}) === nothing
    @test Effects.dimension_count(Union{Nothing, Vector{Int}}) === nothing
    @test Effects.dimension_count(Union{}) === nothing
end

@testset "one unproven index fact per element and line" begin
    file = parse_file("cases.jl", "xs[i] += 1\nxs[i] += 1\n", Role.package)
    fact(first_byte, last_byte, precision, confidence) = UnprovenIndex(Span("cases.jl", first_byte, last_byte, precision), nothing, "xs", confidence)
    read, store = fact(1, 5, Precision.exact, Confidence.definite), fact(1, 1, Precision.line, Confidence.definite)
    @test Effects.one_per_element([(store, :xs, :i), (read, :xs, :i)], file) == [read]
    # Equal spans cover each other: surer fact stays, then earlier one.
    possible = fact(1, 1, Precision.line, Confidence.possible)
    @test Effects.one_per_element([(possible, :xs, :i), (store, :xs, :i)], file) == [store]
    @test Effects.one_per_element([(store, :xs, :i), (store, :xs, :i)], file) == [store]
    # Other index value, other array or other line: each fact stays.
    @test Effects.one_per_element([(store, :xs, :j), (read, :xs, :i)], file) == [store, read]
    @test Effects.one_per_element([(store, :ys, :i), (read, :xs, :i)], file) == [store, read]
    @test Effects.one_per_element([(store, :xs, (1, 2)), (read, :xs, (1, 3))], file) == [store, read]
    next_line = fact(12, 12, Precision.line, Confidence.definite)
    @test Effects.one_per_element([(next_line, :xs, :i), (read, :xs, :i)], file) == [next_line, read]
end

@testset "search over index range proves key only when keys equal elements" begin
    @test Effects.self_keyed(Base.OneTo{Int})
    @test Effects.self_keyed(typeof(axes(EvilArray([1, 2]), 1)))
    @test Effects.self_keyed(Base.IdentityUnitRange{UnitRange{Int}})
    # `UnitRange` axis `0:2` has keys `1:3`; offset range over it shifts both.
    @test !Effects.self_keyed(UnitRange{Int})
    @test !Effects.self_keyed(Effects.IdOffsetRange{Int, UnitRange{Int}})
    @test Effects.self_keyed(CartesianIndices{2, Tuple{Base.OneTo{Int}, Base.OneTo{Int}}})
    @test !Effects.self_keyed(CartesianIndices{1, Tuple{UnitRange{Int}}})
    @test Effects.self_keyed(LinearIndices{1, Tuple{Base.OneTo{Int}}})
    @test !Effects.self_keyed(AbstractUnitRange{Int})
    @test !Effects.self_keyed(Vector{Int})
    @test !Effects.self_keyed(Union{Base.OneTo{Int}, UnitRange{Int}})
end

@testset "contract key of equal signatures built apart" begin
    # Store record holds signature as new `UnionAll`: equal signature built apart finds same contracts.
    apart = [Corset.Rules.OneBasedRange.Signature(Tuple{typeof(sin), Vector{T}} where {T}) for _ in 1:2]
    @test allequal(apart)
    @test allequal(hash.(apart))
    @test apart[1] != Corset.Rules.OneBasedRange.Signature(Tuple{typeof(sin), Vector{Int}})
end

"""Index proof for statements that need only operand types, claims, and axes roots."""
function proof_for_index_calls(ir::Effects.CC.IRCode)::Effects.Proof
    walk = Effects.Walk(ir, Effects.Value[], Bool[], Dict{Effects.Place.Type, Set{Effects.Place.Type}}(), Set{Module}(), Base.get_world_counter())
    return Effects.Proof(walk, fill(Effects.ClaimState.Pending(), length(ir.stmts)), Dict{Any, Any}(), IdDict{Any, Bool}())
end

@testset "index proof reports unsettled loop claims" begin
    compiler = Effects.CC
    depth = Effects.ROUNDS + 1
    xs, ys, stop = Core.Argument(1), Core.Argument(2), Core.Argument(3)
    first_phi, last_phi = 3, depth + 2
    read, back_edge = last_phi + 1, last_phi + 2
    statements = compiler.InstructionStream(back_edge + 1)
    fill!(statements.type, Int)
    statements.stmt[1] = Expr(:call, firstindex, xs)
    statements.stmt[2] = Expr(:call, firstindex, ys)
    for index in first_phi:last_phi
        carried = Core.SSAValue(index == last_phi ? 2 : index + 1)
        statements.stmt[index] = Core.PhiNode(Int32[2, back_edge], Any[Core.SSAValue(1), carried])
    end
    statements.stmt[read] = Expr(:call, getindex, xs, Core.SSAValue(first_phi))
    statements.stmt[back_edge] = Core.GotoIfNot(stop, first_phi)
    statements.stmt[end] = Core.ReturnNode(Core.SSAValue(read))
    cfg = compiler.compute_basic_blocks(statements.stmt)
    debug = compiler.DebugInfoStream(statements.line)
    array = OffsetArray{Int, 1, ArrayStandIn{Int, 1}}
    ir = compiler.IRCode(statements, cfg, debug, Any[array, array, Bool], Expr[], compiler.VarState[])
    proof = proof_for_index_calls(ir)

    @test !Effects.settle_claims!(proof)
    @test !isempty(Effects.known_claims(proof.claims[first_phi]))
    @test Effects.settle_claims!(proof)
    @test isempty(Effects.known_claims(proof.claims[first_phi]))

    file = parse_file("loop.jl", "read_index(xs, ys, stop)\n", Role.package)
    spot = Span(file.path, 1, 1, Precision.line)
    site = Effects.MethodSite(only(methods(dense_sum)), file, nothing, spot)
    _, blind_spots = Effects.index_facts(proof.walk, site, ones(Int, length(statements)), [spot])
    @test only(blind_spots).cause == Effects.INDEX_CLAIM_LIMIT
    @test only(blind_spots).span == spot
end

@testset "materialize shares axes only in unary form" begin
    ir = Effects.CC.IRCode()
    append!(ir.argtypes, Any[Vector{Int}, Vector{Int}])
    proof = proof_for_index_calls(ir)
    source, other = Core.Argument(1), Core.Argument(2)
    @test isnothing(Effects.shared_root(proof, Broadcast.materialize, Any[]))
    @test something(Effects.shared_root(proof, Broadcast.materialize, Any[source])) === source
    @test isnothing(Effects.shared_root(proof, Broadcast.materialize, Any[source, other]))
end

@testset "index proof visits shared broadcast inputs once" begin
    compiler = Effects.CC
    depth = 40
    source = Core.Argument(1)
    statements = compiler.InstructionStream(depth + 1)
    for index in 1:depth
        input = index == 1 ? source : Core.SSAValue(index - 1)
        statements.stmt[index] = Expr(:call, Broadcast.broadcasted, +, input, input)
        statements.type[index] = Broadcast.Broadcasted
    end
    broadcast = Core.SSAValue(depth)
    statements.stmt[end] = Core.ReturnNode(broadcast)
    statements.type[end] = Broadcast.Broadcasted
    cfg = compiler.compute_basic_blocks(statements.stmt)
    debug = compiler.DebugInfoStream(statements.line)
    ir = compiler.IRCode(statements, cfg, debug, Any[Vector{Int}], Expr[], compiler.VarState[])
    proof = proof_for_index_calls(ir)

    found, seen = Set{Any}(), Set{Int}()
    @test Effects.broadcast_arrays!(found, seen, proof, broadcast)
    @test found == Set{Any}([source])
    @test seen == Set(1:depth)

    # Operand outside broadcast discards roots found before it.
    statements.stmt[1] = Expr(:call, Broadcast.broadcasted, +, source, QuoteNode(:unknown))
    @test isnothing(Effects.shared_root(proof, Broadcast.materialize, Any[broadcast]))
end
