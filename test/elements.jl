using Test: @test, @testset
using Corset: Corset
using Corset.Facts: Contents, MethodSite, Precision, Role, Span
using Corset.Elements: constructions!
using Moshi.Data: isa_variant

"""Methods that `Elements` scans: containers built with written element type that is not concrete."""
module ElementCases
struct Holder{A}
    value::A
end
literal(x) = Holder[Holder(x), Holder(x)]
two_literals(x) = (Holder[Holder(x)], Holder[Holder(x)])
promoting(x) = Real[x, 2.0]
comprehension(xs) = Holder[Holder(x) for x in xs if x > 0]
shaped(xs) = Holder[Holder(x) for x in xs]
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
pairs_table(xs) = Dict{Int,Holder}(x => Holder(x) for x in xs)
two_pairs(x) = Dict{Int,Holder}(1 => Holder(x), 2 => Holder(x))
square(n) = Matrix{Holder}(undef, n, n)
scalar_box() = Array{Holder,0}(undef)
function keyed(xs)
    table = Dict{Int,Holder}()
    for x in xs
        table[x] = Holder(x)
    end
    return length(table)
end
struct ThrowingEltype end
Base.IteratorSize(::Type{ThrowingEltype}) = Base.SizeUnknown()
Base.iterate(::ThrowingEltype) = nothing
Base.eltype(::Type{ThrowingEltype}) = error("eltype is unavailable")
struct UnknownItems end
Base.IteratorSize(::Type{UnknownItems}) = Base.SizeUnknown()
Base.IteratorEltype(::Type{UnknownItems}) = Base.EltypeUnknown()
Base.eltype(::Type{UnknownItems}) = Int
Base.iterate(::UnknownItems) = (0.5, nothing)
Base.iterate(::UnknownItems, ::Nothing) = nothing
function opaque_items(items)
    out = Holder[]
    append!(out, items)
    return length(out)
end
function incomplete_insert()
    out = Holder[]
    try
        insert!(out, 1)
    catch err
        err isa MethodError || rethrow()
    end
    return length(out)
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
captured(xs) = (out=Holder[]; foreach(x -> push!(out, Holder(x)), xs); length(out))
const RETAINED = Ref{Any}()
retain(items) = (RETAINED[]=items; nothing)
function written_after_escape()
    out = Holder[Holder(1)]
    retain(out)
    push!(out, Holder(0.5))
    return length(out)
end
function aliased_default(table)
    out = Holder[Holder(1)]
    selected = get(table, :missing, out)
    push!(selected, Holder(0.5))
    return length(out)
end
struct MutationKey end
function Base.haskey(table::Dict{Int,Holder}, ::MutationKey)
    table[1] = Holder(0.5)
    return true
end
function overloaded_read()
    table = Dict{Int,Holder}()
    return haskey(table, MutationKey())
end
function curried_membership()
    out = Holder[Holder(1)]
    return in(out)
end
function Base.:(==)(::MutationKey, items::AbstractVector{Holder})
    push!(items, Holder(0.5))
    return false
end
function compared_membership(keys)
    out = Holder[Holder(1)]
    in(out, keys)
    return length(out)
end
handed(xs) = sum(holder -> holder.value, Holder[Holder(x) for x in xs])
# Comprehension without filter lowers to `Base._array_for` and loop that stores each value.
streamed(items) = Holder[Holder(item) for item in items]
mixed(xs) = Real[x > 0 ? x : 0.5 for x in xs]
function topped(xs)
    out = Holder[Holder(x) for x in xs]
    push!(out, Holder(0.5))
    out[1] = Holder(0x01)
    return length(out)
end
widened(x::Int)::AbstractVector = Integer[x]
# Annotation of other type converts: temporary takes result, which only returns.
narrowed(x::Float64)::Vector{Float64} = Real[x, 2x]
halved(keys::Vector{Int})::Dict{Int,Float64} =
    Dict{Int,Real}(key => key / 2 for key in keys)
function declared_local(x::Float64)
    out::Vector{Float64} = Real[x]
    return length(out)
end
# Conversion result reaches return through type assertion only, or goes to other call.
asserted(x::Int) = (out=Real[x]; convert(Vector{Int}, out)::Vector{Int})
measured(x::Int) = (out=Real[x]; length(convert(Vector{Int}, out)))
function renamed(x::Int)
    out = Real[x]
    other = out
    return length(other)
end
# Value of `flag ? a : b` sits in lowering temporary that both branches assign.
either(flag::Bool, x::Int) = length(flag ? Real[x] : Real[2x])
function guarded(flag::Bool)
    if flag
        out = Real[1]
    end
    return @isdefined(out) ? length(out) : 0
end
checked(x::Int) = (out=Integer[x]; out isa Vector{Integer} ? length(out) : 0)
# No construction: element type settled, or bare constructor names none.
concrete(xs) = Int[x for x in xs]
owned(xs) = Any[x for x in xs]
bare(xs) = Set(xs)
struct CustomIndex{T} end
Base.getindex(::Type{CustomIndex}, number::Int) = string(number)
indexed(number) = CustomIndex[number]
# Call through name: no literal or type application in source spells element type.
called(x) = getindex(Real, x)
collected(xs) = collect(Real, (x for x in xs))
const RealList = Vector{Real}
aliased_list() = RealList()
local_list() = (type=Vector{Real}; type())
applied_type(x) = Core.apply_type(Vector, Real)([x])
abstract type Item end
struct Sample <: Item end
Base.vect(::Sample...) = Sample[]
listed(sample::Sample) = Item[sample]
annotated(x::Int)::Vector{Integer} = Integer[x]
function converted_copy(x::Int)
    out = Real[x]
    copied = convert(Vector{Int}, out)
    push!(copied, 2)
    return length(out)
end
abstract type Marker end
struct Tagged <: Marker end
Base.length(::Vector{Tagged}) = 0
counted_tags() = length(Marker[Tagged()])
struct Counted <: Marker end
Base.append!(items::Vector{Counted}, ::Vector{Int}) = items
function appended()
    out = Marker[Counted()]
    append!(out, Int[], Int[])
    return length(out)
end
struct Paired <: Marker end
Base.push!(items::Vector{Paired}, ::Paired, ::Paired) = items
function pushed_three()
    out = Marker[Paired()]
    push!(out, Paired(), Paired(), Paired())
    return length(out)
end
struct Converted <: Marker end
Base.convert(::Type{AbstractVector}, ::Vector{Converted}) = Converted[]
converted_markers() = convert(AbstractVector, Marker[Converted()])
abstract type Record end
struct Entry <: Record end
Base.length(::Vector{Record}) = 0
counted_records() = length(Record[Entry()])
sliced(x::Int) = Real[x][:]
function written_through_push_result(x::Int)
    out = Real[x]
    alias = push!(out, x)
    push!(alias, 0.5)
    return length(out)
end
end

"""Constructions of `f` called with `types`, from its unoptimized typed code."""
function built(
    f::Function, types::Type, edges::AbstractVector{Any}=Any[]; chosen::Bool=false
)::Vector{Corset.Elements.Built}
    code = first(only(code_typed(f, types; optimize=false)))
    return constructions!(edges, code, Core.Compiler.VarState[], chosen)
end

@testset "constructions with values give untyped type" begin
    holder = ElementCases.Holder{Int}
    edges = Any[]
    literal = only(built(ElementCases.literal, Tuple{Int}, edges))
    @test isa_variant(literal.contents, Contents.Untyped)
    @test literal.contents.type == Vector{holder}
    @test literal.declared == Vector{ElementCases.Holder}
    @test literal.escapes
    @test isempty(literal.written)
    @test count(==(Tuple{typeof(Base.vect),holder,holder}), edges) == 1
    @test any(edge -> edge isa Core.MethodInstance && edge.def.name === :vect, edges)
    comprehension = only(built(ElementCases.comprehension, Tuple{Vector{Int}}))
    @test comprehension.contents.type == Vector{holder}
    shaped = only(built(ElementCases.shaped, Tuple{Matrix{Int}}))
    @test shaped.declared == Matrix{ElementCases.Holder}
    @test shaped.contents.type == Matrix{holder}
    table = only(built(ElementCases.pairs_table, Tuple{Vector{Int}}))
    @test table.contents.type == Dict{Int,holder}
    @test table.declared == Dict{Int,ElementCases.Holder}
    @test only(built(ElementCases.two_pairs, Tuple{Int})).contents.type == Dict{Int,holder}
    @test isa_variant(
        only(built(ElementCases.promoting, Tuple{Int})).contents, Contents.Promoting
    )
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
    scalar = only(built(ElementCases.scalar_box, Tuple{}))
    @test isa_variant(scalar.contents, Contents.Empty)
    @test scalar.declared == Array{ElementCases.Holder,0}
    counted = only(built(ElementCases.counted, Tuple{Vector{Int}}))
    @test counted.written == [holder, holder]
    @test !counted.escapes
    keyed = only(built(ElementCases.keyed, Tuple{Vector{Int}}))
    @test keyed.written == [Pair{Int,holder}]
    @test !keyed.escapes
    placed = filter(
        found -> isa_variant(found.contents, Contents.Empty),
        built(ElementCases.placed, Tuple{Vector{Int}}),
    )
    @test only(placed).written == [holder, holder]
    @test !only(placed).escapes
end

@testset "line fallback requires lone construction" begin
    constructions = built(ElementCases.two_literals, Tuple{Int})
    @test length(constructions) == 2
    first_line = Span("elements.jl", 1, 1, Precision.line)
    second_line = Span("elements.jl", 40, 40, Precision.line)
    exact = Span("elements.jl", 10, 26, Precision.exact)
    spans = fill(first_line, last(constructions).index)
    file = Corset.Syntax.parse_file("elements.jl", repeat(" ", 38) * "\nx\n", Role.package)
    definition = Span(file.path, 1, 40, Precision.exact)
    site = MethodSite(only(methods(ElementCases.two_literals)), file, nothing, definition)
    @test isempty(
        Corset.Inference.placed_elements(constructions, site, spans, Set{Int}(), false)
    )
    spans[first(constructions).index] = exact
    @test only(
        Corset.Inference.placed_elements(constructions, site, spans, Set{Int}(), false)
    ).span == exact
    spans[last(constructions).index] = second_line
    @test [
        fact.span for fact in
        Corset.Inference.placed_elements(constructions, site, spans, Set{Int}(), false)
    ] == [exact, second_line]
    spans[first(constructions).index] = definition
    @test only(
        Corset.Inference.placed_elements(constructions, site, spans, Set{Int}(), false)
    ).span == second_line
    @test only(
        Corset.Inference.placed_elements(constructions, site, spans, Set{Int}(), true)
    ).chosen
end

@testset "comprehension without filter builds through loop stores" begin
    holder = ElementCases.Holder
    # Iterator of unknown size: loop pushes each value.
    streamed = only(built(ElementCases.streamed, Tuple{ElementCases.UnknownItems}))
    @test streamed.declared == Vector{holder}
    @test streamed.contents.type == Vector{holder{Float64}}
    @test isempty(streamed.written)
    # Values of two types: array without element type takes type that values at run time join to.
    mixed = only(built(ElementCases.mixed, Tuple{Vector{Int}}))
    @test mixed.declared == Vector{Real}
    @test isa_variant(mixed.contents, Contents.Promoting)
    # Stores of loop belong to construction; writes after it are writes of unit.
    topped = only(built(ElementCases.topped, Tuple{Vector{Int}}))
    @test topped.contents.type == Vector{holder{Int}}
    @test topped.written == [holder{Float64}, holder{UInt8}]
    @test !topped.escapes
    code = first(only(code_typed(ElementCases.topped, Tuple{Vector{Int}}; optimize=false)))
    uses = Corset.Elements.use_index(code)
    built_at = only(built(ElementCases.topped, Tuple{Vector{Int}})).index
    own = Corset.Elements.fills(code, Core.Compiler.VarState[], built_at, uses)
    @test length(own) == 1
    @test isempty(Corset.Elements.fills(code, Core.Compiler.VarState[], only(own), uses))
end

@testset "aliased or captured containers escape" begin
    @test all(found -> found.escapes, built(ElementCases.reassigned, Tuple{Bool}))
    @test only(built(ElementCases.captured, Tuple{Vector{Int}})).escapes
    # Second variable for same container: its uses stay unseen.
    renamed = only(built(ElementCases.renamed, Tuple{Int}))
    @test renamed.escapes
    @test renamed.written == [Any]
    # Temporary that two branches assign holds either container: each one escapes.
    either = built(ElementCases.either, Tuple{Bool,Int})
    @test length(either) == 2
    @test all(found -> found.escapes && found.written == [Any], either)
    # Variable that code tests with `@isdefined` enters statement that is no plain read.
    guarded = only(built(ElementCases.guarded, Tuple{Bool}))
    @test guarded.escapes
    @test guarded.written == [Any]
    handed = only(built(ElementCases.handed, Tuple{Vector{Int}}))
    @test handed.escapes
    @test handed.contents.type == Vector{ElementCases.Holder{Int}}
    @test handed.written == [Any]
    escaped = only(built(ElementCases.written_after_escape, Tuple{}))
    @test escaped.escapes
    # Unknown call `retain` can write unseen: `Any` first, then known write.
    @test escaped.written == [Any, ElementCases.Holder{Float64}]
end

@testset "write scan infers iterable element types without calling user methods" begin
    edges = Any[]
    opaque = only(
        built(ElementCases.opaque_items, Tuple{ElementCases.ThrowingEltype}, edges)
    )
    @test opaque.written == [Any]
    @test Tuple{typeof(eltype),Type{ElementCases.ThrowingEltype}} in edges
    @test only(built(ElementCases.opaque_items, Tuple{ElementCases.UnknownItems})).written ==
        [Any]
end

@testset "write scan handles reached calls with missing operands" begin
    incomplete = only(built(ElementCases.incomplete_insert, Tuple{}))
    @test incomplete.written == [Any]
end

@testset "use index tracks local reads and assignments separately" begin
    code = first(only(code_typed(ElementCases.counted, Tuple{Vector{Int}}; optimize=false)))
    slot = something(findfirst(isequal(:out), code.slotnames))
    uses = Corset.Elements.use_index(code)
    @test uses.assignments[slot] == 1
    @test !isempty(uses.slot_users[slot])
    @test all(
        position -> !(
            code.code[position] isa Expr &&
            code.code[position].head === :(=) &&
            code.code[position].args[1] === Core.SlotNumber(slot)
        ),
        uses.slot_users[slot],
    )
end

@testset "using a container as lookup default can return it" begin
    table = Dict{Symbol,Vector{ElementCases.Holder}}
    @test only(built(ElementCases.aliased_default, Tuple{table})).escapes
end

@testset "reader overload may write into its argument" begin
    @test only(built(ElementCases.overloaded_read, Tuple{})).escapes
end

@testset "membership can capture or pass container to equality" begin
    @test only(built(ElementCases.curried_membership, Tuple{})).escapes
    @test only(
        built(ElementCases.compared_membership, Tuple{Vector{ElementCases.MutationKey}})
    ).escapes
end

@testset "untyped constructor frees held parameters only" begin
    @test Corset.Elements.untyped_constructor(Matrix{ElementCases.Holder}, 1) == Matrix
    @test Corset.Elements.untyped_constructor(Matrix{ElementCases.Holder}, UInt8(1)) ==
        Matrix
    @test Corset.Elements.untyped_constructor(Dict{Int,ElementCases.Holder}, 2) == Dict
end

@testset "settled element types and bare constructors give no construction" begin
    @test isempty(built(ElementCases.concrete, Tuple{Vector{Int}}))
    @test isempty(built(ElementCases.owned, Tuple{Vector{Int}}))
    @test isempty(built(ElementCases.bare, Tuple{Vector{Int}}))
    @test isempty(built(ElementCases.indexed, Tuple{Int}))
end

@testset "call through name of type or function gives no construction" begin
    @test isempty(built(ElementCases.called, Tuple{Int}))
    @test isempty(built(ElementCases.collected, Tuple{Vector{Int}}))
    @test isempty(built(ElementCases.aliased_list, Tuple{}))
    @test isempty(built(ElementCases.local_list, Tuple{}))
    @test isempty(built(ElementCases.applied_type, Tuple{Int}))
end

@testset "unrelated calls skip operand types" begin
    code = first(only(code_typed(ElementCases.literal, Tuple{Int}; optimize=false)))
    call = Expr(:call, tuple, 1, Expr(:call, sin, 2))
    @test isnothing(
        Corset.Elements.contents!(Any[], call, code, Core.Compiler.VarState[], 1, false)
    )
end

@testset "package method of untyped construction gives overloaded contents" begin
    listed = only(built(ElementCases.listed, Tuple{ElementCases.Sample}))
    @test isa_variant(listed.contents, Contents.Overloaded)
    @test listed.declared == Vector{ElementCases.Item}
end

@testset "result annotation records conversion target" begin
    annotated = only(built(ElementCases.annotated, Tuple{Int}))
    @test annotated.converted == [Vector{Integer}]
    # Concrete target fixes result type, so conversion alone is no escape.
    @test !annotated.escapes
    kept = only(built(ElementCases.converted_copy, Tuple{Int}))
    @test kept.written == [Any]
    @test kept.escapes
    @test isempty(only(built(ElementCases.literal, Tuple{Int})).converted)
    # Abstract target passes narrowed type on to caller.
    widened = only(built(ElementCases.widened, Tuple{Int}))
    @test widened.converted == [AbstractVector]
    @test widened.escapes
    # Annotation that converts: result leaves through temporary and return only.
    narrowed = only(built(ElementCases.narrowed, Tuple{Float64}))
    @test narrowed.converted == [Vector{Float64}]
    @test isempty(narrowed.written)
    @test !narrowed.escapes
    halved = only(built(ElementCases.halved, Tuple{Vector{Int}}))
    @test halved.converted == [Dict{Int,Float64}]
    @test !halved.escapes
    # Declared variable keeps conversion result: fix could turn that copy into alias.
    declared_local = only(built(ElementCases.declared_local, Tuple{Float64}))
    @test declared_local.converted == [Vector{Float64}]
    @test declared_local.written == [Any]
    @test declared_local.escapes
    # Asserted conversion result only leaves through return; result that other call takes can alias container after fix.
    asserted = only(built(ElementCases.asserted, Tuple{Int}))
    @test asserted.converted == [Vector{Int}]
    @test isempty(asserted.written)
    @test !asserted.escapes
    measured = only(built(ElementCases.measured, Tuple{Int}))
    @test measured.written == [Any]
    @test measured.escapes
    # Test that code writes is read, not conversion.
    checked = only(built(ElementCases.checked, Tuple{Int}))
    @test isempty(checked.converted)
    @test !checked.escapes
end

@testset "conversion that package overloads on narrowed type gives overloaded contents" begin
    converted = only(built(ElementCases.converted_markers, Tuple{}))
    @test AbstractVector in converted.converted
    @test isa_variant(converted.contents, Contents.Overloaded)
end

@testset "read that package overloads on narrowed type gives overloaded contents" begin
    edges = Any[]
    tags = only(built(ElementCases.counted_tags, Tuple{}, edges))
    @test isa_variant(tags.contents, Contents.Overloaded)
    @test !tags.escapes
    @test Tuple{typeof(length),Vector{ElementCases.Marker}} in edges
    @test Tuple{typeof(length),Vector{ElementCases.Tagged}} in edges
end

@testset "read that package overloads on original type gives overloaded contents" begin
    record = only(built(ElementCases.counted_records, Tuple{}))
    @test isa_variant(record.contents, Contents.Overloaded)
    @test record.escapes
end

@testset "slice of narrowed container can expose its element type" begin
    sliced = only(built(ElementCases.sliced, Tuple{Int}))
    @test isa_variant(sliced.contents, Contents.Untyped)
    @test sliced.escapes
end

@testset "used writer result can alias container" begin
    aliased = only(built(ElementCases.written_through_push_result, Tuple{Int}))
    @test aliased.written == [Int, Any]
    @test aliased.escapes
end

@testset "variadic writer checks each delegated write after narrowing" begin
    @test isa_variant(
        only(built(ElementCases.appended, Tuple{})).contents, Contents.Overloaded
    )
    @test isa_variant(
        only(built(ElementCases.pushed_three, Tuple{})).contents, Contents.Overloaded
    )
end

@testset "literal of several values in chosen unit can promote" begin
    @test isa_variant(
        only(built(ElementCases.literal, Tuple{Int}; chosen=true)).contents,
        Contents.Promoting,
    )
    @test isa_variant(
        only(built(ElementCases.annotated, Tuple{Int}; chosen=true)).contents,
        Contents.Untyped,
    )
end
