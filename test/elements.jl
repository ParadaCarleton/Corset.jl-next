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
function Base.pop!(table::Dict{Int,Holder}, ::MutationKey)
    table[1] = Holder(0.5)
    return table[1]
end
function overloaded_take()
    table = Dict{Int,Holder}()
    pop!(table, MutationKey())
    return length(table)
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
abstract type ReadMarker end
struct ReadItem <: ReadMarker
    tag::Int
end
Base.first(items::Vector{ReadItem}) = (items[1]=ReadItem(2); 0)
function read_copy(x::ReadItem)
    out = ReadMarker[x]
    first(convert(Vector{ReadItem}, out))
    return out[1].tag
end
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
checked_abstract(x::Int) = Real[x] isa AbstractVector{<:Real}
converted_abstract(x::Int) = convert(AbstractVector{<:Real}, Real[x])
annotated_abstract(x::Int)::AbstractVector{<:Real} = Real[x]
unknown_target(x::Int, type::Type) = convert(type, Real[x])
converted_empty() = convert(AbstractVector{Real}, Real[])
unknown_check(x::Int, type::Type) = (out=Real[x]; out isa type)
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
function annotated_early(x::Integer, done::Bool)::Vector{Real}
    if done
        return [x]
    end
    return Real[x]
end
function annotated_by_type(x)::Vector{Real}
    if x isa AbstractFloat
        return 1:0
    end
    return Real[x]
end
# Each branch of returned conditional has `return` of its own.
annotated_conditional(x)::Vector{Real} = (x isa AbstractFloat ? (1:0) : Real[x])
# Branches of assigned conditional share one lowering temporary.
function assigned_conditional(x)::Vector{Real}
    out = x isa AbstractFloat ? (1:0) : Real[x]
    return out
end
# Unit for `Int` never reaches branch that floats take.
function reassigned_by_type(x)::Vector{Real}
    out = Real[x]
    x isa AbstractFloat && (out = [1])
    return out
end
function written_by_type(x)
    out = Real[x]
    x isa AbstractFloat && push!(out, 1)
    return length(out)
end
function filled_by_type(x)
    out = Real[]
    push!(out, x)
    x isa AbstractFloat && push!(out, 1)
    return length(out)
end
function returned_by_type(x)
    out = Real[x]
    if x isa AbstractFloat
        return out
    end
    return length(out)
end
passed_by_type(x) = tuple(Real[x], x isa AbstractFloat ? 1 : error("no float"))
comprehended(x) = (out=Real[x for _ in 1:3]; length(out))
function annotated_alternatives(x, done)::AbstractVector
    if done
        return Integer[x]
    end
    return Real[x]
end
annotated_filled(xs::AbstractVector{<:Integer})::Vector{Real} = (
    out=Real[];
    foreach(identity, xs);
    for x in xs
        push!(out, x)
    end;
    out
)
function annotated_local(x::Integer)::Vector{Real}
    y::Vector{Real} = Real[x]
    return y
end
function converted_copy(x::Int)
    out = Real[x]
    copied = convert(Vector{Int}, out)
    push!(copied, 2)
    return length(out)
end
refill!(items) = (empty!(items); push!(items, 0.5))
refilled(x::Int) = (out=Real[x]; refill!(out); length(out))
handed_over(x::Int, receiver::Function) = (out=Real[x]; receiver(out); length(out))
# Type `NamedTuple` names no keyword, so `init` can be among them.
spread_keywords(x::Int, options::NamedTuple) = (out=Real[x]; sum(out; options...))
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
# Calls that move elements return container; keyword call hides function behind `Core.kwcall`.
function reordered(x::Int)
    out = Real[x]
    sort!(out; by=abs)
    unique!(out)
    return length(out)
end
returned_sorted(x::Int) = sort!(Real[x])
returned_filtered(x::Int) = filter!(isodd, Real[x])
kept_by_indices() = keepat!([1], Real[true])
function emptied(x::Int)
    out = Real[x]
    last = pop!(out)
    return last
end
function emptied_at(x::Int)
    out = Real[x]
    last = popat!(out, 1)
    return last
end
# Container inside tuple or struct that only returns.
struct Report{V<:AbstractVector{<:Real}}
    items::V
end
struct RealReport
    items::Vector{Real}
end
struct NumberReport <: Number
    items::AbstractVector
end
paired(x::Int) = (Real[x], x)
reported(x::Int) = Report(Real[x])
nested_report(x::Int) = (Report(Real[x]), x)
real_report(x::Int) = RealReport(Real[x])
annotated_pair(x::Int)::Tuple{Vector{Real},Int} = (Real[x], x)
open_pair(x::Int)::Tuple{Vector{<:Real},Int} = (Real[x], x)
function unpacked(x::Int)
    alias = (Real[x], 1)[1]
    push!(alias, 0.5)
    return length(alias)
end
function kept_report(x::Int)
    report = Report(Real[x])
    push!(report.items, 0.5)
    return report
end
function kept_number_report(x::Int)
    out = Real[x]
    report = NumberReport(out)
    push!(report.items, 0.5)
    return length(out)
end
# Named functions without `!` keep their arguments; closure given whole container does not prove that.
total(items) = sum(items)
exact_total(items::Vector{Real}) = sum(items)
forwarded_total(items) = exact_total(items)
summed(x::Int) = total(Real[x])
exactly_summed(x::Int) = exact_total(Real[x])
# Lists that start empty: type of container comes from writes.
function partially_initialized(x::Integer)
    out = Vector{Real}(undef, 2)
    out[1] = x
    return isassigned(out, 2)
end
struct FillKey end
abstract type FillValue end
struct FillItem <: FillValue end
Base.setindex!(table::Dict{FillKey,FillItem}, ::FillItem, ::FillKey) = table
function filled_dictionary()
    out = Dict{FillKey,FillValue}()
    push!(out, FillKey() => FillItem())
    return length(out)
end
function filled_abstract_pair(key::Real, item::Real)
    out = Dict{Real,Real}()
    push!(out, Pair{Real,Real}(key, item))
    return length(out)
end
function pushed_pair(x::Int, pair::Pair{Int})
    out = Dict{Int,Real}(1 => x)
    push!(out, pair)
    return length(out)
end
filled_sum(x::Integer) = (out=Real[]; push!(out, x); total(out))
filled_exactly(x::Integer) = (out=Real[]; push!(out, x); exact_total(out))
filled_twice(x::Integer) = (out=Real[]; push!(out, x); push!(out, 0.5); length(out))
filled_checked(x) = (out=Real[]; push!(out, x); out isa Vector{Real} ? length(out) : 0)
filled_vaguely(xs::AbstractVector{<:Real}) = (out=Real[]; push!(out, xs[1]); length(out))
filled_converted(x::Integer) = (out=AbstractFloat[]; push!(out, x); length(out))
inspected(items) = eltype(items) === Int ? 1 : 0
inspects(x::Int) = inspected(Real[x])
forwarded(x::Int) = forwarded_total(Real[x])
piped(x::Int) = Real[x] |> items -> length(push!(items, 0.5))
piped_name(x::Int) = Real[x] |> total
grow!(items) = push!(items, 0.5)
grown(x::Int) = (out=Real[x]; grow!(out); length(out))
applied(f::Function, items) = f(items)
grown_by_name(x::Int) = applied(grow!, Real[x])
tapped(items; tap) = (tap(items); length(items))
grown_by_keyword(x::Int) = tapped(Real[x]; tap=items -> push!(items, 0.5))
function grown_by_reduction(x::Int, values::Vector{Float64})
    out = Real[x]
    foldl(push!, values; init=out)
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
    @test isa_variant(filled.contents, Contents.Filled)
    @test filled.contents.type == Vector{holder}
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
    @test counted.contents.type == Vector{holder}
    @test !counted.escapes
    keyed = only(built(ElementCases.keyed, Tuple{Vector{Int}}))
    @test keyed.written == [Pair{Int,holder}]
    @test keyed.contents.type == Dict{Int,holder}
    @test !keyed.escapes
    # Element of `undef` array can stay unassigned, so writes give array no type.
    placed = only(built(ElementCases.placed, Tuple{Vector{Int}}))
    @test isa_variant(placed.contents, Contents.Empty)
    @test placed.written == [holder, holder]
    @test !placed.escapes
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
    uses = Corset.Elements.use_index(code, false)
    built_at = only(built(ElementCases.topped, Tuple{Vector{Int}})).index
    own = Corset.Elements.fills(code, Core.Compiler.VarState[], built_at, uses)
    @test length(own) == 1
    @test isempty(Corset.Elements.fills(code, Core.Compiler.VarState[], only(own), uses))
end

@testset "aliased or captured containers escape" begin
    @test all(found -> found.escapes, built(ElementCases.reassigned, Tuple{Bool}))
    @test only(built(ElementCases.captured, Tuple{Vector{Int}})).escapes
    # Scan follows second variable for same container.
    renamed = only(built(ElementCases.renamed, Tuple{Int}))
    @test !renamed.escapes
    @test isempty(renamed.written)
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
    @test isempty(handed.written)
    escaped = only(built(ElementCases.written_after_escape, Tuple{}))
    @test escaped.escapes
    # Name `retain` has no `!`: call keeps container and writes nothing.
    @test escaped.written == [ElementCases.Holder{Float64}]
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

@testset "target type reads constant and abstract type arguments" begin
    code = first(
        only(code_typed(ElementCases.unknown_target, Tuple{Int,Type}; optimize=false))
    )
    parameters = Core.Compiler.VarState[]
    for (argument, type) in (
        (GlobalRef(Core, :Int), Int),
        (QuoteNode(AbstractVector{<:Real}), AbstractVector{<:Real}),
        (QuoteNode(:name), nothing),
        # `type::Type` argument names no one type.
        (Core.SlotNumber(3), nothing),
    )
        @test Corset.Elements.target_type(argument, code, parameters) == type
    end
end

@testset "use index tracks local reads and assignments separately" begin
    code = first(only(code_typed(ElementCases.counted, Tuple{Vector{Int}}; optimize=false)))
    slot = something(findfirst(isequal(:out), code.slotnames))
    uses = Corset.Elements.use_index(code, false)
    assignments = uses.assignments[slot]
    @test assignments.count == 1
    @test assignments.first == assignments.last
    @test code.code[assignments.first].args[1] === Core.SlotNumber(slot)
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

@testset "skipped assignment can replace a temporary even when it reads it" begin
    code = copy(only(code_lowered(ElementCases.filled_sum, Tuple{Int})))
    code.slotnames = [Symbol("#merged")]
    slot = Core.SlotNumber(1)
    code.code = Any[
        Core.Const(slot),
        Core.Const(Expr(:call, GlobalRef(Base, :copy), Core.SSAValue(1))),
        Core.Const(Expr(:(=), slot, Core.SSAValue(2))),
    ]
    @test slot.id in Corset.Elements.skipped_uses(code).slots
end

@testset "branch that chosen argument types skip is unknown use" begin
    for f in (
        ElementCases.reassigned_by_type,
        ElementCases.written_by_type,
        ElementCases.assigned_conditional,
        ElementCases.returned_by_type,
        ElementCases.passed_by_type,
    )
        @test isempty(only(built(f, Tuple{Int})).written)
        @test only(built(f, Tuple{Int}; chosen=true)).written == [Any]
    end
    @test isa_variant(
        only(built(ElementCases.filled_by_type, Tuple{Int})).contents, Contents.Filled
    )
    @test isa_variant(
        only(built(ElementCases.filled_by_type, Tuple{Int}; chosen=true)).contents,
        Contents.Empty,
    )
    # Store that lowering adds for iterator of unknown size, and conversion that value needs not, are no other use.
    @test isempty(only(built(ElementCases.comprehended, Tuple{Int}; chosen=true)).written)
    @test isempty(
        only(built(ElementCases.annotated_early, Tuple{Int,Bool}; chosen=true)).written
    )
end

@testset "using a container as lookup default can return it" begin
    table = Dict{Symbol,Vector{ElementCases.Holder}}
    @test only(built(ElementCases.aliased_default, Tuple{table})).escapes
end

@testset "reader overload may write into its argument" begin
    @test only(built(ElementCases.overloaded_read, Tuple{})).escapes
    @test only(built(ElementCases.overloaded_take, Tuple{})).written == [Any]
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

@testset "call that can write into its arguments adds unknown write" begin
    @test only(built(ElementCases.refilled, Tuple{Int})).written == [Any]
    @test only(built(ElementCases.handed_over, Tuple{Int,Function})).written == [Any]
    @test only(built(ElementCases.spread_keywords, Tuple{Int,NamedTuple})).written == [Any]
end

@testset "second assignment of lowering temporary counts only when it converts" begin
    code = first(only(code_typed(ElementCases.narrowed, Tuple{Float64}; optimize=false)))
    uses = Corset.Elements.use_index(code, false)
    slot = only(id for id in eachindex(uses.assignments) if uses.assignments[id].count == 2)
    assignments = uses.assignments[slot]
    """Statement of `typed` that converts value of `slot`, as `reconverted` finds it."""
    converted(typed::Core.CodeInfo)::Union{Nothing,Int} = Corset.Elements.reconverted(
        typed,
        Core.Compiler.VarState[],
        Core.SlotNumber(slot),
        assignments.first,
        assignments,
    )
    @test converted(code) == assignments.last
    other = copy(code)
    operand = other.code[assignments.last].args[2].args[2]::Core.SSAValue
    other.code[operand.id] = Expr(:call, GlobalRef(Base, :identity), Core.SlotNumber(slot))
    @test isnothing(converted(other))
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
    @test isempty(annotated.converted)
    @test annotated.result.type == Vector{Integer}
    @test annotated.result.returned == [Vector{Integer}]
    # Concrete target fixes result type, so conversion alone is no escape.
    @test !annotated.escapes
    kept = only(built(ElementCases.converted_copy, Tuple{Int}))
    @test kept.written == [Any]
    @test kept.escapes
    @test isempty(only(built(ElementCases.literal, Tuple{Int})).converted)
    # Abstract target passes narrowed type on to caller.
    widened = only(built(ElementCases.widened, Tuple{Int}))
    @test isempty(widened.converted)
    @test widened.result.type == AbstractVector
    @test widened.escapes
    # Annotation that converts: result leaves through temporary and return only.
    narrowed = only(built(ElementCases.narrowed, Tuple{Float64}))
    @test isempty(narrowed.converted)
    @test narrowed.result.type == Vector{Float64}
    @test narrowed.result.returned == [Vector{Real}]
    @test isempty(narrowed.written)
    @test !narrowed.escapes
    halved = only(built(ElementCases.halved, Tuple{Vector{Int}}))
    @test isempty(halved.converted)
    @test halved.result.type == Dict{Int,Float64}
    @test !halved.escapes
    # Declared variable keeps conversion result: fix could turn that copy into alias.
    declared_local = only(built(ElementCases.declared_local, Tuple{Float64}))
    @test declared_local.converted == [Vector{Float64}]
    @test isnothing(declared_local.result)
    @test declared_local.written == [Any]
    @test declared_local.escapes
    # Asserted conversion result only leaves through return; length of result keeps nothing.
    asserted = only(built(ElementCases.asserted, Tuple{Int}))
    @test asserted.converted == [Vector{Int}]
    @test isempty(asserted.written)
    @test !asserted.escapes
    measured = only(built(ElementCases.measured, Tuple{Int}))
    @test isempty(measured.written)
    @test !measured.escapes
    read_copy = only(built(ElementCases.read_copy, Tuple{ElementCases.ReadItem}))
    @test Any in read_copy.written
    @test read_copy.escapes
    # Narrowing falsifies an explicit test of the original element type.
    checked = only(built(ElementCases.checked, Tuple{Int}))
    @test isempty(checked.converted)
    @test checked.written == [Any]
    stable = only(built(ElementCases.checked_abstract, Tuple{Int}))
    @test isempty(stable.written)
    @test !stable.escapes
    # Target with bound on its parameter has no constant in inferred code, but its type is known.
    called = only(built(ElementCases.converted_abstract, Tuple{Int}))
    @test called.converted == [AbstractVector{<:Real}]
    @test called.escapes
    bounded = only(built(ElementCases.annotated_abstract, Tuple{Int}))
    @test bounded.result.type == AbstractVector{<:Real}
    @test bounded.escapes
    @test only(built(ElementCases.unknown_target, Tuple{Int,Type})).converted == [Any]
    # Nothing writes this list, so scan has no narrowed type to check conversion at.
    empty_list = only(built(ElementCases.converted_empty, Tuple{}))
    @test empty_list.converted == [AbstractVector{Real}]
    @test empty_list.escapes
    @test isempty(empty_list.written)
    # Check against type that caller gives can change after fix.
    @test only(built(ElementCases.unknown_check, Tuple{Int,Type})).written == [Any]
end

@testset "only conversion that lowering adds keeps container in its temporary" begin
    (; reconverted, reconverts_slot) = Corset.Elements
    code = only(code_lowered(identity, Tuple{Int}))
    slot = Core.SlotNumber(2)
    asserted(operand::Any)::Expr = Expr(:call, GlobalRef(Core, :typeassert), operand, Int)
    @test !reconverts_slot(code, slot, slot)
    @test !reconverts_slot(code, slot, asserted(slot))
    # First statement returns slot: it is no conversion.
    @test !reconverts_slot(code, slot, asserted(Core.SSAValue(1)))
    @test isnothing(reconverted(code, slot, 1, (count=3, first=1, last=3)))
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

@testset "scan follows result of writer and of call that moves elements" begin
    aliased = only(built(ElementCases.written_through_push_result, Tuple{Int}))
    @test aliased.written == [Int, Float64]
    @test !aliased.escapes
    for f in (ElementCases.reordered, ElementCases.emptied, ElementCases.emptied_at)
        found = only(built(f, Tuple{Int}))
        @test isa_variant(found.contents, Contents.Untyped)
        @test isempty(found.written)
        @test !found.escapes
    end
    for f in (ElementCases.returned_sorted, ElementCases.returned_filtered)
        returned = only(built(f, Tuple{Int}))
        @test isempty(returned.written)
        @test returned.escapes
    end
    indices = only(built(ElementCases.kept_by_indices, Tuple{}))
    @test Any in indices.written
end

"""Whether scan of `f(::Int)` finds container that fix can narrow: no unknown write, no method that needs declared type."""
function narrows(f::Function)::Bool
    found = only(built(f, Tuple{Int}))
    return isa_variant(found.contents, Contents.Untyped) &&
           isempty(found.written) &&
           all(target -> found.contents.type <: target, found.converted) &&
           (isnothing(found.result) || found.contents.type <: found.result.type)
end

@testset "result annotation lists types of all returned values" begin
    early = only(built(ElementCases.annotated_early, Tuple{Int,Bool}))
    @test early.result.type == Vector{Real}
    @test Set(early.result.returned) == Set([Vector{Int}, Vector{Real}])
    # Float argument reaches range that annotation converts; unit for `Int` never sees it.
    for case in (
        (chosen=false, returned=[Vector{Real}]), (chosen=true, returned=[Any, Vector{Real}])
    )
        skipped = only(
            built(ElementCases.annotated_by_type, Tuple{Int}; chosen=case.chosen)
        )
        @test skipped.result.returned == case.returned
    end
    @test Any in
        only(built(ElementCases.annotated_conditional, Tuple{Int}; chosen=true)).result.returned
    @test Any ∉
        only(built(ElementCases.annotated_early, Tuple{Int,Bool}; chosen=true)).result.returned
    first_return, second_return = built(
        ElementCases.annotated_alternatives, Tuple{Int,Bool}
    )
    @test first_return.result.returned === second_return.result.returned
    @test Set(first_return.result.returned) == Set([Vector{Integer}, Vector{Real}])
    filled = only(built(ElementCases.annotated_filled, Tuple{Vector{Int}}))
    @test filled.contents.type == Vector{Int}
    @test filled.result.type == Vector{Real}
    # Typed local converts apart from result.
    kept = only(built(ElementCases.annotated_local, Tuple{Int}))
    @test kept.converted == [Vector{Real}]
    @test kept.result.type == Vector{Real}
end

@testset "container inside returned tuple or struct escapes without unknown write" begin
    for f in (
        ElementCases.paired,
        ElementCases.reported,
        ElementCases.nested_report,
        ElementCases.open_pair,
    )
        @test narrows(f)
        @test only(built(f, Tuple{Int})).escapes
    end
    # Annotation of tuple with declared container type would copy narrowed container back.
    @test !narrows(ElementCases.annotated_pair)
    # Constructor for declared type alone takes narrowed container through other method.
    @test !narrows(ElementCases.real_report)
    # Read of tuple gives container back; field of struct in variable takes later writes.
    @test Any in first(built(ElementCases.unpacked, Tuple{Int})).written
    @test Any in only(built(ElementCases.kept_report, Tuple{Int})).written
    @test Any in only(built(ElementCases.kept_number_report, Tuple{Int})).written
end

@testset "named function without bang keeps its arguments" begin
    @test narrows(ElementCases.summed)
    @test narrows(ElementCases.piped_name)
    # Callee can read element type, as caller of returned container can: container escapes, so fix is `breaking`.
    @test narrows(ElementCases.inspects)
    @test only(built(ElementCases.inspects, Tuple{Int})).escapes
    # Method for declared type alone, reached directly or through other function, would throw after fix.
    @test !narrows(ElementCases.exactly_summed)
    @test !narrows(ElementCases.forwarded)
    # Closure, function with `!` name and such function as argument can write.
    for f in (
        ElementCases.piped,
        ElementCases.grown,
        ElementCases.grown_by_name,
        ElementCases.grown_by_keyword,
    )
        found = only(built(f, Tuple{Int}))
        @test Any in found.written
        @test found.escapes
    end
    reduced = only(built(ElementCases.grown_by_reduction, Tuple{Int,Vector{Float64}}))
    @test Any in reduced.written
    @test reduced.escapes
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

@testset "element fixtures accept integer and vector subtypes" begin
    @test applicable(ElementCases.filled_sum, Int16(1))
    @test applicable(ElementCases.annotated_filled, view([1], :))
    @test applicable(ElementCases.annotated_filled, view(Int16[1], :))
    @test applicable(ElementCases.filled_vaguely, view(Real[1], :))
    @test applicable(ElementCases.filled_vaguely, view([1.0], :))
end

@testset "writes of empty container give its type" begin
    partial = only(built(ElementCases.partially_initialized, Tuple{Int}))
    @test isa_variant(partial.contents, Contents.Empty)
    @test partial.written == [Int]
    @test !ElementCases.partially_initialized(1)
    dictionary = only(built(ElementCases.filled_dictionary, Tuple{}))
    @test isa_variant(dictionary.contents, Contents.Overloaded)
    # Pair of unknown value type can reach other `setindex!` method after fix.
    pushed = only(built(ElementCases.pushed_pair, Tuple{Int,Pair{Int}}))
    @test isa_variant(pushed.contents, Contents.Overloaded)
    vague_pair = only(built(ElementCases.filled_abstract_pair, Tuple{Int,Int}))
    @test vague_pair.written == [Pair{Real,Real}]
    @test isa_variant(vague_pair.contents, Contents.Empty)
    summed = only(built(ElementCases.filled_sum, Tuple{Int}))
    @test isa_variant(summed.contents, Contents.Filled)
    @test summed.contents.type == Vector{Int}
    @test summed.written == [Int]
    @test summed.escapes
    # Method for `Vector{Real}` alone takes no `Vector{Int}`.
    @test isa_variant(
        only(built(ElementCases.filled_exactly, Tuple{Int})).contents, Contents.Overloaded
    )
    checked = only(built(ElementCases.filled_checked, Tuple{Int}))
    @test isa_variant(checked.contents, Contents.Empty)
    @test Set(checked.written) == Set([Int, Any])
    # Two types, abstract type, and value that `push!` converts give no container type.
    for case in (
        (method=ElementCases.filled_twice, arguments=Tuple{Int}, written=[Int, Float64]),
        (method=ElementCases.filled_vaguely, arguments=Tuple{Vector{Real}}, written=[Real]),
        (method=ElementCases.filled_converted, arguments=Tuple{Int}, written=[Int]),
    )
        open = only(built(case.method, case.arguments))
        @test isa_variant(open.contents, Contents.Empty)
        @test open.written == case.written
    end
end
