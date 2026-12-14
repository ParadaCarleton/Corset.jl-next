using Test: @test, @testset
using Corset: Corset
using Corset.StandIns: ArrayStandIn, DenseStandIn, FloatStandIn, FunctionStandIn, IntStandIn
using Corset.Signatures: LIMIT, TUPLE_LENGTH, Provenance, method_signatures, struct_stand_ins, argument_provenance, arrays, chosen_length

"""Methods whose stand-in signatures tests check."""
module SignatureCases
    abstract type Shape end
    struct Circle{T <: Real} <: Shape
        radius::T
    end
    struct Square <: Shape
        side::Float64
    end
    struct Box{T}
        item::T
    end
    struct Chain{S, T <: S}
        inner::T
    end
    area(shape::Shape) = shape
    scale(x::Real, factor::Integer) = x * factor
    total(values::AbstractVector{<:Real}) = sum(values)
    range(values::AbstractUnitRange) = values
    float_range(values::AbstractUnitRange{Float64}) = values
    first_item(values::AbstractVector) = values[1]
    any_rank(values::AbstractArray) = values
    real_rank(values::AbstractArray{<:Real}) = values
    either(values::AbstractVecOrMat) = values
    labels(values::AbstractVector{<:AbstractString}) = values
    anything(values::AbstractVector{Any}) = values
    bracketed(values::(AbstractVector{T} where {Int <: T <: Real})) = values
    both(x::T, y::T) where {T <: Real} = x + y
    apply(f::Function, x) = f(x)
    kind(::Type{T}) where {T <: AbstractFloat} = T
    strided(values::StridedMatrix{Float64}) = values
    many(xs::Real...) = sum(xs)
    pair(xs::Vararg{Real, 2}) = xs
    text(s::AbstractString) = s
    counts(table::AbstractDict{Symbol, <:Integer}) = table
    members(set::AbstractSet{<:AbstractString}) = set
    either(x::Union{AbstractString, Symbol}) = x
    plain(x::Int) = x
    unbox(box::Box) = box.item
    free(x::T) where {T} = x
    bounded(x::T) where {Int32 <: T <: Integer} = x
    wide(a::Real, b::Real, c::Real, d::Real) = a + b + c + d
    nested(values::V) where {T <: Real, V <: AbstractVector{T}} = values
    counts(values::AbstractMatrix{T}) where {T <: Integer} = values
    cube(values::AbstractArray{Float64, 3}) = values
    tensor(values::AbstractArray{Float64, 4}) = values
    exact(x::T) where {T <: Int} = x
    mixed(x::T, n::Int) where {T} = x
    pick(shape::T) where {T <: Shape} = shape
    struct Bounded{E <: Real, V <: AbstractVector{E}}
        values::V
    end
    paired(::Type{E}, bounded::Bounded{E, V}) where {E <: Real, V <: AbstractVector} = bounded
    struct Holder{S <: Circle}
        inner::S
    end
    hold(holder::Holder) = holder.inner
    struct Sized{N}
        values::NTuple{N, Float64}
    end
    measure(sized::Sized) = sized.values
    struct Wrapped{N}
        inner::Sized{N}
    end
    struct Linked{N, T <: NTuple{N, Int}}
        values::NTuple{N, Float64}
        extra::T
    end
    struct Link{T}
        next::Union{Nothing, Link{T}}
    end
    struct Ring{N}
        next::Union{Nothing, Ring{N}}
        values::NTuple{N, Int}
    end
    tupled(values::NTuple{N, Float64}) where {N} = values
    spread(values::Vararg{Float64, N}) where {N} = values
    open_first(head::Tuple{Vararg}, values::NTuple{N, Int}) where {N} = values
    counted(values::NTuple{N, T}) where {N, T <: Real} = values
    valued(::Val{N}) where {N} = N
    listed(values::Vector{Any}) = values
    listed_deep(table::Dict{Symbol, Vector{Any}}) = table
    first_listed(values::AbstractVector{Vector{Any}}) = values[1]
    abstract type Tree end
    struct Node{C <: Tree} <: Tree
        child::C
    end
end

const CASES = SignatureCases
const STRUCTS = struct_stand_ins(Type[CASES.Circle, CASES.Square, CASES.Box, CASES.Holder, CASES.Sized])

"""Stand-in signatures of only method of `name` in `SignatureCases`."""
signatures_of(name::Symbol) = method_signatures(only(methods(getglobal(CASES, name))), STRUCTS)

"""Signature tuple type for function `name` with `arguments`."""
call(name::Symbol, arguments::Any...)::Type = Tuple{typeof(getglobal(CASES, name)), arguments...}

"""Methods with distinct declared bounds, one per index, for each stand-in path (numbers, arrays, structs), and with `index` arguments."""
module CompileCases
    abstract type Shape end
    struct Square <: Shape end
    for index in 1:6
        @eval $(Symbol(:numbers, index))(x::Union{Real, Val{$index}}) = x
        @eval $(Symbol(:arrays, index))(x::AbstractVector{<:Union{Real, Val{$index}}}) = x
        @eval $(Symbol(:structs, index))(x::Union{Shape, Val{$index}}) = x
        @eval $(Symbol(:arity, index))($((:($(Symbol(:x, position))::Real) for position in 1:index)...)) = nothing
    end
end

include("compilation.jl")

@testset "stand-in signatures" begin
    # Unbounded `T` of `Box` takes bound `Any`; `Holder` takes `Circle` stand-ins of round before.
    # Tuple length `N` of `Sized` takes stand-in length.
    # Union argument cut at `LIMIT` reaches most structs and data: stand-ins without bound first, then first
    # stand-in of each struct before second of any.
    @test STRUCTS == Type[
        CASES.Circle{FloatStandIn}, CASES.Square, CASES.Holder{CASES.Circle{FloatStandIn}}, CASES.Sized{TUPLE_LENGTH},
        CASES.Circle{IntStandIn}, CASES.Holder{CASES.Circle{IntStandIn}}, CASES.Box{Any},
    ]
    # Length passes through struct parameter; recursive struct ends; parameter only recursion uses stays free.
    @test struct_stand_ins(Type[CASES.Wrapped]) == Type[CASES.Wrapped{TUPLE_LENGTH}]
    @test struct_stand_ins(Type[CASES.Ring]) == Type[CASES.Ring{TUPLE_LENGTH}]
    @test struct_stand_ins(Type[CASES.Link]) == Type[CASES.Link{Any}]
    # Bare `Vararg` before length variable: walk skips its undefined count and element type.
    @test all(signature -> fieldtype(signature, 3) == NTuple{TUPLE_LENGTH, Int}, signatures_of(:open_first).signatures)
    @test !isempty(signatures_of(:open_first).signatures)
    # Stand-in length shows where declared type leaves length open, nested too; declared length is no stand-in.
    @test chosen_length(CASES.Sized{TUPLE_LENGTH}, CASES.Sized)
    @test chosen_length(Tuple{CASES.Sized{TUPLE_LENGTH}}, Tuple{CASES.Sized})
    @test chosen_length(ArrayStandIn{Float64, TUPLE_LENGTH}, AbstractArray)
    @test !chosen_length(CASES.Sized{TUPLE_LENGTH}, CASES.Sized{TUPLE_LENGTH})
    @test !chosen_length(Matrix{Float64}, Matrix)
    @test !chosen_length(ArrayStandIn{Float64, TUPLE_LENGTH}, AbstractMatrix)
    @test !chosen_length(Int, Any)
    # Value parameter under type variable (`1` of `Vector{T}`) compares as value.
    @test !chosen_length(Vector{CASES.Sized{TUPLE_LENGTH}}, Vector{<:CASES.Sized{TUPLE_LENGTH}})
    @test chosen_length(Vector{CASES.Sized{TUPLE_LENGTH}}, Vector{<:CASES.Sized})
    # Parameters past last fixed tuple parameter fill `Vararg` element.
    @test chosen_length(Tuple{Int, CASES.Sized{TUPLE_LENGTH}}, Tuple{Int, Vararg{CASES.Sized}})
    @test !chosen_length(Tuple{Int, CASES.Sized{TUPLE_LENGTH}}, Tuple{Int, Vararg{CASES.Sized{TUPLE_LENGTH}}})
    # Other length that bound of later parameter rejects counts as chosen: Corset cannot tell where length came from.
    @test chosen_length(CASES.Linked{TUPLE_LENGTH, NTuple{TUPLE_LENGTH, Int}}, CASES.Linked)
    # Recursive bound nests one level per round, so rounds end.
    @test only(struct_stand_ins(Type[CASES.Node])) == CASES.Node{CASES.Node{CASES.Node{CASES.Node{CASES.Tree}}}}
    # Bound that names other variable stays free, then takes its bound.
    @test struct_stand_ins(Type[CASES.Chain]) == Type[CASES.Chain{Any, Any}]
    expected = Dict(
        :area => [call(:area, CASES.Circle{FloatStandIn}), call(:area, CASES.Square), call(:area, CASES.Circle{IntStandIn})],
        :scale => [call(:scale, FloatStandIn, IntStandIn), call(:scale, IntStandIn, IntStandIn)],
        :total => [call(:total, ArrayStandIn{FloatStandIn, 1}), call(:total, ArrayStandIn{IntStandIn, 1})],
        # Array stand-in keeps what bound leaves open; number element bound takes number stand-ins.
        :first_item => [call(:first_item, ArrayStandIn{<:Any, 1})],
        :range => [call(:range, UnitRange{IntStandIn})],
        :any_rank => [call(:any_rank, ArrayStandIn)],
        :real_rank => [call(:real_rank, ArrayStandIn{FloatStandIn}), call(:real_rank, ArrayStandIn{IntStandIn})],
        :either => [call(:either, ArrayStandIn{<:Any, 1}), call(:either, ArrayStandIn{<:Any, 2})],
        :labels => [call(:labels, ArrayStandIn{<:AbstractString, 1})],
        :anything => [call(:anything, ArrayStandIn{Any, 1})],
        # Lower element bound that no number stand-in meets keeps element open.
        :bracketed => [call(:bracketed, ArrayStandIn{T, 1} where {Int <: T <: Real})],
        :tensor => [call(:tensor, ArrayStandIn{Float64, 4})],
        :both => [call(:both, FloatStandIn, FloatStandIn), call(:both, IntStandIn, IntStandIn)],
        :kind => [call(:kind, Type{FloatStandIn})],
        :strided => [call(:strided, DenseStandIn{Float64, 2})],
        :many => [call(:many, Vararg{FloatStandIn}), call(:many, Vararg{IntStandIn})],
        :pair => [call(:pair, a, b) for b in (FloatStandIn, IntStandIn) for a in (FloatStandIn, IntStandIn)],
        :plain => [call(:plain, Int)],
        :nested => [call(:nested, ArrayStandIn{FloatStandIn, 1}), call(:nested, ArrayStandIn{IntStandIn, 1})],
        :counts => [call(:counts, ArrayStandIn{IntStandIn, 2})],
        :cube => [call(:cube, ArrayStandIn{Float64, 3})],
        :exact => [call(:exact, Int)],
        :unbox => [call(:unbox, CASES.Box{Any})],
        :hold => [call(:hold, CASES.Holder{CASES.Circle{FloatStandIn}}), call(:hold, CASES.Holder{CASES.Circle{IntStandIn}})],
        # Tuple length takes stand-in length: free length makes `map` over tuple give `Any`.
        :measure => [call(:measure, CASES.Sized{TUPLE_LENGTH})],
        :tupled => [call(:tupled, NTuple{TUPLE_LENGTH, Float64})],
        :spread => [call(:spread, Float64, Float64)],
        :counted => [call(:counted, NTuple{TUPLE_LENGTH, FloatStandIn}), call(:counted, NTuple{TUPLE_LENGTH, IntStandIn})],
    )
    @testset "$name" for (name, signatures) in expected
        found = signatures_of(name)
        @test found.signatures == signatures && isempty(found.bare) && !found.over_limit
    end
    @testset "array stand-ins fit bound" begin
        bounds = Any[
            AbstractVector{<:Tuple{Vararg{T}}} where {T}, AbstractVector{Type{T}} where {T}, AbstractVector{Union{T, Nothing}} where {T <: Real},
            AbstractVecOrMat{T} where {T <: AbstractString}, AbstractArray{<:Real, N} where {N}, AbstractArray{Tuple{N}, N} where {N},
            AbstractMatrix{<:Union{Missing, T}} where {T <: Real}, StridedArray{<:Real}, AbstractArray{<:Any, 0},
        ]
        @test all(bound -> !isempty(arrays(bound)) && all(stand_in -> stand_in <: bound, arrays(bound)), bounds)
    end
    @testset "string, dictionary and set argument takes Base collection" begin
        @test signatures_of(:text).signatures == [call(:text, String)] && isempty(signatures_of(:text).bare)
        @test signatures_of(:counts).signatures == [call(:counts, Dict{Symbol, <:Integer})] && isempty(signatures_of(:counts).bare)
        @test signatures_of(:members).signatures == [call(:members, Set{<:AbstractString})] && isempty(signatures_of(:members).bare)
    end
    @testset "argument without stand-in keeps declared type" begin
        @test signatures_of(:apply).signatures == [call(:apply, FunctionStandIn, Any)] && signatures_of(:apply).bare == [2]
        # Union with other type keeps declared type: one member alone would hide the other.
        @test signatures_of(:either).signatures == [call(:either, Union{AbstractString, Symbol})] && signatures_of(:either).bare == [1]
        @test signatures_of(:float_range).signatures == [call(:float_range, AbstractUnitRange{Float64})] && signatures_of(:float_range).bare == [1]
        # `Val` parameter is no tuple length, so it stays free.
        @test signatures_of(:valued).signatures == [only(methods(CASES.valued)).sig]
        free = signatures_of(:free)
        @test free.signatures == [only(methods(CASES.free)).sig] && free.bare == [1]
        # Integer stand-in is no supertype of `Int32`, so lower bound leaves `T` free.
        @test signatures_of(:bounded).signatures == [only(methods(CASES.bounded)).sig] && signatures_of(:bounded).bare == [1]
        # Concrete argument of free signature keeps its type without counting as bare.
        @test signatures_of(:mixed).signatures == [only(methods(CASES.mixed)).sig] && signatures_of(:mixed).bare == [1]
    end
    @testset "combinations stop at limit" begin
        wide = signatures_of(:wide)
        @test length(wide.signatures) == LIMIT && wide.over_limit && first(wide.signatures) == call(:wide, FloatStandIn, FloatStandIn, FloatStandIn, FloatStandIn)
        many_shapes = method_signatures(only(methods(CASES.area)), repeat(STRUCTS, 4))
        @test length(many_shapes.signatures) == LIMIT && many_shapes.over_limit
        many_variables = method_signatures(only(methods(CASES.pick)), repeat(STRUCTS, 4))
        @test length(many_variables.signatures) == LIMIT && many_variables.over_limit
    end
    @testset "compilation independent of signature count" begin
        # Closure capturing type value has type parameter `Type{value}`, so it once compiled anew for each signature.
        # `Iterators.product` over splatted options compiled once per argument count.
        cases = [only(methods(getglobal(CompileCases, Symbol(kind, index)))) for index in 1:6, kind in (:numbers, :arrays, :structs, :arity)]
        structs = Type[CompileCases.Square]
        signatures_of(methods::Vector{Method})::Nothing = foreach(method -> method_signatures(method, structs), methods)
        warm, rest = cases[1, :], vec(cases[2:end, :])
        signatures_of(warm)
        before = specializations(Corset.Signatures, Base)
        signatures_of(rest)
        @test specializations(Corset.Signatures, Base) == before
    end
    @testset "struct bound rejects stand-in" begin
        # Array stand-in with element `Any` fits method bound of `V`, not struct bound `V <: AbstractVector{E}`.
        found = signatures_of(:paired)
        @test found.signatures == [Tuple{typeof(CASES.paired), Type{element}, CASES.Bounded{element, V}} where {V <: AbstractVector} for element in (FloatStandIn, IntStandIn)]
        @test found.bare == [2]
    end
    @testset "argument provenance" begin
        code, opaque, opt_out = Provenance.code, Provenance.opaque, Provenance.opt_out
        provenances(name::Symbol, opted::Vector{Int})::Vector{Vector{Provenance.T}} = [argument_provenance(only(methods(getglobal(CASES, name))), signature, true, opted) for signature in signatures_of(name).signatures]
        # Stand-in with open part Corset chose: function, open array element, struct parameter at bound.
        @test provenances(:apply, Int[]) == [[code, opaque, code]] && provenances(:apply, [2]) == [[code, opaque, opt_out]]
        @test provenances(:first_item, Int[]) == [[code, opaque]] && provenances(:unbox, Int[]) == [[code, opaque]]
        # Stand-ins without open part, and declared concrete types: code.
        @test provenances(:total, Int[]) == [[code, code], [code, code]] && provenances(:kind, Int[]) == [[code, code]]
        @test provenances(:plain, Int[]) == [[code, code]] && provenances(:many, Int[]) == [[code, code], [code, code]]
        # Declared type kept: abstract one and bounded variable are Corset choice; unbounded variable is code.
        @test provenances(:text, Int[]) == [[code, opaque]] && provenances(:bounded, Int[]) == [[code, opaque]]
        @test provenances(:free, Int[]) == [[code, code]] && provenances(:mixed, Int[]) == [[code, code, code]]
        @test provenances(:nested, Int[]) == [[code, code], [code, code]] && provenances(:measure, Int[]) == [[code, code]]
        # Stand-in length expands `Vararg`: later arguments compare with its element type.
        @test provenances(:spread, Int[]) == [[code, code, code]]
        # Declared concrete type with `Any` parameter at any depth opts out.
        @test provenances(:listed, Int[]) == [[code, opt_out]] && provenances(:listed_deep, Int[]) == [[code, opt_out]]
        # Array stand-in with open part below its element: whole argument is Corset choice.
        @test provenances(:first_listed, Int[]) == [[code, opaque]]
        # Signature call reaches carries caller types: only function and array stand-ins are Corset choice.
        @test argument_provenance(only(methods(CASES.first_item)), call(:first_item, AbstractVector), false, Int[]) == [code, code]
        @test argument_provenance(only(methods(CASES.first_item)), call(:first_item, ArrayStandIn{<:Any, 1}), false, Int[]) == [code, opaque]
        @test argument_provenance(only(methods(CASES.first_item)), call(:first_item, ArrayStandIn{Any, 1}), false, Int[]) == [code, opaque]
        @test argument_provenance(only(methods(CASES.apply)), call(:apply, FunctionStandIn, Any), false, [2]) == [code, opaque, code]
        @test argument_provenance(only(methods(CASES.unbox)), call(:unbox, CASES.Box{Any}), false, Int[]) == [code, code]
    end
    @testset "concrete struct list" begin
        # Caller may pass `Vector{DataType}`.
        @test method_signatures(only(methods(CASES.area)), DataType[CASES.Square]).signatures == [call(:area, CASES.Square)]
    end
end
