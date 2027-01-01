using Test: @test, @test_throws, @testset
using Corset: Corset
using Corset.Facts:
    Facts,
    @match,
    ArrayLife,
    Dimensions,
    AllocationKind,
    ArrayEventKind,
    Coverage,
    ArrayPath
using Corset.Inference: infer_package
using Corset.Effects: Effects
using Corset.Lifecycle: lifecycle_facts

include("compilation.jl")

const CASE = joinpath(@__DIR__, "lifecycle", "LifecycleCases")

"""Fixture module, package facts and `lifecycle` stage facts of `LifecycleCases`."""
function case_facts()::@NamedTuple{
    cases::Module, package::Facts.PackageFacts, lifecycle::Facts.LifecycleFacts
}
    sources = Corset.Discovery.discover(CASE; environment=nothing)
    push!(LOAD_PATH, CASE)
    loaded = try
        Corset.Package.load(sources)
    finally
        pop!(LOAD_PATH)
    end
    _, _, units, _ = infer_package(loaded.facts, loaded.sources.files, nothing, nothing)
    run = Effects.effects_facts(loaded.facts, units, nothing, Effects.Summaries.Library())
    return (;
        cases=first(loaded.facts.modules),
        package=loaded.facts,
        lifecycle=lifecycle_facts(loaded.facts, run.ordered),
    )
end

const FOUND = case_facts()
const CASES, PACKAGE, FACTS = FOUND.cases, FOUND.package, FOUND.lifecycle

"""Arrays that fixture method `name` allocates; fixture names are unique."""
arrays(name::Symbol)::Vector{Facts.PlainArrayLife} =
    only(found for found in FACTS.methods if found.site.method.name == name).arrays

"""Kind, coverage, indices, path and view flag of each event of `array`."""
events(
    array::ArrayLife
)::Vector{Tuple{ArrayEventKind.T,Coverage.T,Vector{Int},ArrayPath.T,Bool}} = [
    (event.kind, event.coverage, event.indices, event.path, event.view) for
    event in array.events
]

const SHAPE, READ, WRITE, RESIZE, ESCAPE, JOINED = ArrayEventKind.shape,
ArrayEventKind.read, ArrayEventKind.write, ArrayEventKind.resize, ArrayEventKind.escape,
ArrayEventKind.joined
const WHOLE, ELEMENT, UNKNOWN = Coverage.whole, Coverage.element, Coverage.unknown
const SURE, BRANCH, LOOP = ArrayPath.sure, ArrayPath.branch, ArrayPath.loop

"""Events of only array that fixture method `name` allocates."""
only_events(
    name::Symbol
)::Vector{Tuple{ArrayEventKind.T,Coverage.T,Vector{Int},ArrayPath.T,Bool}} =
    events(only(arrays(name)))

@testset "allocation kinds and dimensions" begin
    kinds = [
        :undef_read => AllocationKind.undef,
        :similar_sum => AllocationKind.undef,
        :filled_constant => AllocationKind.filled,
        :broadcast_sum => AllocationKind.broadcast,
        :collected_sum => AllocationKind.collected,
        :slice_sum => AllocationKind.slice,
        :copied_head => AllocationKind.copied,
        :filled_whole => AllocationKind.undef,
    ]
    for (name, kind) in kinds
        @test only(arrays(name)).kind == kind
    end
    @test only(arrays(:filled_constant)).dimensions == Dimensions.Constant([3])
    @test only(arrays(:filled_whole)).dimensions == Dimensions.Constant([3])
    @test only(arrays(:resized)).dimensions == Dimensions.Constant([0])
    @test only(arrays(:undef_read)).dimensions == Dimensions.Unknown()
    # `similar(x)` copies size of `x`.
    @test only(arrays(:similar_sum)).dimensions == Dimensions.Unknown()
    @test only(arrays(:similar_scalar)).dimensions == Dimensions.Constant(Int[])
    @test only(arrays(:tuple_size)).dimensions == Dimensions.Constant([2, 3])
    @test only(arrays(:mixed_integer_size)).dimensions == Dimensions.Constant([2, 3])
    # Package call result is no allocation of caller; package method reports its own.
    @test !any(found -> found.site.method.name == :from_helper, FACTS.methods)
    # Generated method lowers other code per unit: its arrays are blind spot.
    @test !any(found -> found.site.method.name == :generated_sum, FACTS.methods) &&
        CASES.generated_sum([1.0]) == 1.0
    @test [spot.cause for spot in FACTS.blind_spots] == fill(Corset.Lifecycle.GENERATED_ARRAY, 2)
    @test only_events(:helper) == [(ESCAPE, UNKNOWN, Int[], SURE, false)]
    @test all(
        found ->
            all(array -> issorted(event.order for event in array.events), found.arrays),
        FACTS.methods,
    )
end

@testset "whole-array reads after element writes" begin
    rule = Corset.Rules.UnwrittenElement
    @test isnothing(rule.placeholder_read(only(arrays(:filled_matrix))))
    @test isnothing(rule.unwritten_read(only(arrays(:written_scalar))))
    @test !isnothing(rule.placeholder_read(only(arrays(:mixed_integer_size))))
    # Linear and Cartesian spellings of first element leave second element unwritten.
    @test !rule.every_element(Set([[1], [1, 1], [1, 2], [4]]), Dimensions.Constant([2, 2]))
    @test !rule.every_element(
        Set([[1, 1], [2], [1, 2], [2, 3]]), Dimensions.Constant([2, 2])
    )
    @test rule.every_element(Set{Vector{Int}}(), Dimensions.Constant([0]))
end

@testset "event kinds" begin
    @test only_events(:undef_read) ==
        [(WRITE, ELEMENT, [1], SURE, false), (READ, ELEMENT, [2], SURE, false)]
    @test only_events(:filled_constant) ==
        [(WRITE, ELEMENT, [1], SURE, false), (READ, WHOLE, Int[], SURE, false)]
    for name in (
        :similar_sum,
        :broadcast_sum,
        :collected_sum,
        :slice_sum,
        :copied_into,
        :guarded_read,
    )
        @test only_events(name) == [(READ, WHOLE, Int[], SURE, false)]
    end
    @test only_events(:copied_head) ==
        [(WRITE, ELEMENT, [1], SURE, false), (ESCAPE, UNKNOWN, Int[], SURE, false)]
    @test only_events(:shape_only) ==
        [(SHAPE, UNKNOWN, Int[], SURE, false), (SHAPE, UNKNOWN, Int[], SURE, false)]
    @test [event.callee for event in only(arrays(:shape_only)).events] == [:length, :size]
    @test [event.position for event in only(arrays(:shape_only)).events] == [1, 1]
    # `isassigned` tests element without read.
    @test only_events(:assigned_only) == [(SHAPE, UNKNOWN, Int[], SURE, false)] &&
        !CASES.assigned_only(1)
    @test only(only(arrays(:copied_into)).events).position == 2
    @test only(only(arrays(:keyword_sum)).events).position == 1
    # Operator through local alias is constant in IR.
    @test only(only(arrays(:concatenated)).events).operator == :vcat
    @test isnothing(only(only(arrays(:keyword_sum)).events).operator)
    @test only_events(:viewed) ==
        [(WRITE, WHOLE, Int[], SURE, true), (READ, WHOLE, Int[], SURE, false)]
    @test only_events(:resized) ==
        [(RESIZE, UNKNOWN, Int[], SURE, false), (ESCAPE, UNKNOWN, Int[], SURE, false)]
    # Collection that keeps array is escape of unknown extent.
    @test only_events(:stored) == [(ESCAPE, UNKNOWN, Int[], SURE, false)]
    # `!` call writes first operand it can write: immutable functor is skipped.
    for name in (:functor_first, :reduced_functors)
        @test only_events(name) ==
            [(WRITE, UNKNOWN, Int[], SURE, false), (READ, WHOLE, Int[], SURE, false)]
    end
    @test only_events(:mapped_functor) ==
        [(WRITE, WHOLE, Int[], SURE, false), (READ, WHOLE, Int[], SURE, false)]
    # Mutable functor can be written: package call can write operands after it, library call writes subject after it.
    for name in (:tallied_first, :tallied_map, :tallied_reduce)
        @test only_events(name) ==
            [(ESCAPE, UNKNOWN, Int[], SURE, false), (READ, WHOLE, Int[], SURE, false)]
    end
    @test events(last(arrays(:second_output))) ==
        [(ESCAPE, UNKNOWN, Int[], SURE, false), (READ, WHOLE, Int[], SURE, false)]
    @test all(
        ==(6.0),
        (
            CASES.functor_first([1.0, 2.0]),
            CASES.mapped_functor([1.0, 2.0]),
            CASES.reduced_functors([1.0, 2.0]),
        ),
    )
    @test all(
        ==(3.0),
        (
            CASES.tallied_first([1.0, 2.0]),
            CASES.tallied_map([1.0, 2.0]),
            CASES.tallied_reduce([1.0, 2.0]),
        ),
    )
    @test CASES.second_output() == 6.0
    # Mapping gives both allocations of `twins` one span.
    @test allequal(array.site for array in arrays(:twins))
    @test events.(arrays(:twins)) ==
        [[(WRITE, WHOLE, Int[], SURE, false)], [(READ, WHOLE, Int[], SURE, false)]]
    @test only_events(:filled_whole) ==
        [(WRITE, WHOLE, Int[], SURE, false), (READ, WHOLE, Int[], SURE, false)]
    @test first(only(arrays(:filled_whole)).events).callee == :fill!
    @test only_events(:unknown_write) == [
        (READ, WHOLE, Int[], SURE, false),
        (WRITE, UNKNOWN, Int[], SURE, false),
        (READ, ELEMENT, [1], SURE, false),
    ]
    @test [events(array) for array in arrays(:joined)] == [[(JOINED, UNKNOWN, Int[], SURE, false)], [(JOINED, UNKNOWN, Int[], SURE, false)]]
    captured, mapped = arrays(:captured)
    # Closure captures array: it escapes, so later uses through closure stay unseen.
    @test events(captured) ==
        [(READ, WHOLE, Int[], SURE, false), (ESCAPE, UNKNOWN, Int[], SURE, false)]
    @test mapped.kind == AllocationKind.collected &&
        events(mapped) == [(ESCAPE, UNKNOWN, Int[], SURE, false)]
end

@testset "prefix writes" begin
    @test only_events(:prefix_copy) ==
        [(WRITE, UNKNOWN, Int[], SURE, false), (ESCAPE, UNKNOWN, Int[], SURE, false)]
    for name in (:source_copy, :counted_map)
        @test only_events(name) ==
            [(WRITE, WHOLE, Int[], SURE, false), (ESCAPE, UNKNOWN, Int[], SURE, false)]
    end
    @test only_events(:self_map) == [
        (READ, WHOLE, Int[], SURE, false),
        (WRITE, WHOLE, Int[], SURE, false),
        (ESCAPE, UNKNOWN, Int[], SURE, false),
    ]
    # `fill!` stores array in itself without reading elements; source that `pop!` shrinks proves no extent.
    @test only_events(:self_fill) == [
        (WRITE, WHOLE, Int[], SURE, false),
        (ESCAPE, UNKNOWN, Int[], SURE, false),
        (ESCAPE, UNKNOWN, Int[], SURE, false),
    ]
    @test only_events(:shrunk_copy) ==
        [(WRITE, UNKNOWN, Int[], SURE, false), (ESCAPE, UNKNOWN, Int[], SURE, false)]
    # `sort!` and one-array `map!` read old elements before they write.
    @test only_events(:sorted) == [
        (READ, WHOLE, Int[], SURE, false),
        (WRITE, UNKNOWN, Int[], SURE, false),
        (ESCAPE, UNKNOWN, Int[], SURE, false),
    ]
    @test only_events(:mapped_in_place) == [
        (READ, WHOLE, Int[], SURE, false),
        (WRITE, WHOLE, Int[], SURE, false),
        (ESCAPE, UNKNOWN, Int[], SURE, false),
    ]
    @test_throws UndefRefError CASES.sorted(2)
    @test_throws UndefRefError CASES.mapped_in_place(2)
    @test isassigned(CASES.self_fill(), 2) && !isassigned(CASES.shrunk_copy(["a", "b"]), 2)
    # Runtime: short source leaves tail unassigned; array as own source reads unassigned element.
    @test !isassigned(CASES.prefix_copy(3), 2) &&
        isassigned(CASES.source_copy(["a", "b"]), 2) &&
        isassigned(CASES.counted_map(["a", "b"]), 2)
    @test_throws UndefRefError CASES.self_map(2)
end

@testset "paths" begin
    @test only_events(:iterated) ==
        [(READ, WHOLE, Int[], SURE, false), (READ, WHOLE, Int[], LOOP, false)]
    @test only_events(:branch_write) ==
        [(WRITE, ELEMENT, [1], BRANCH, false), (READ, WHOLE, Int[], SURE, false)]
    @test only_events(:loop_read) == [(READ, WHOLE, Int[], LOOP, false)]
end

@testset "fill loops" begin
    shaped = [
        (SHAPE, UNKNOWN, Int[], SURE, false),
        (WRITE, WHOLE, Int[], SURE, false),
        (ESCAPE, UNKNOWN, Int[], SURE, false),
    ]
    for name in (:fill_each, :fill_counted, :fill_cartesian)
        @test only_events(name) == shaped
    end
    # Fill loop write is no call: it has no operand position.
    @test isnothing(only(arrays(:fill_each)).events[2].position)
    for name in (:fill_source, :fill_extent)
        @test only_events(name) == shaped[2:3]
    end
    # Source that `pop!` shrinks covers fewer elements than allocation.
    for name in (:partial_fill, :shrunk_fill)
        @test only_events(name) ==
            [(WRITE, UNKNOWN, Int[], LOOP, false), (ESCAPE, UNKNOWN, Int[], SURE, false)]
    end
    for name in (:break_fill, :branch_fill)
        @test only_events(name) == [
            (SHAPE, UNKNOWN, Int[], SURE, false),
            (WRITE, UNKNOWN, Int[], LOOP, false),
            (ESCAPE, UNKNOWN, Int[], SURE, false),
        ]
    end
    # Fill loop writes every element; loop that can skip one leaves it unassigned.
    assigned(array::AbstractArray)::Bool =
        all(index -> isassigned(array, index), eachindex(array))
    strings = ["a", "b", "c"]
    @test assigned(CASES.fill_each(strings)) &&
        assigned(CASES.fill_source(view(strings, 1:2))) &&
        assigned(CASES.fill_extent(3))
    @test assigned(CASES.fill_counted(strings)) &&
        assigned(CASES.fill_cartesian(["a" "b"; "c" "d"]))
    @test !isassigned(CASES.partial_fill(3), 1) &&
        !isassigned(CASES.shrunk_fill(["a", "b"]), 2)
    @test !isassigned(CASES.break_fill(["a", "", "c"]), 2) &&
        !isassigned(CASES.branch_fill(["a", "", "c"]), 2)
    @test_throws UndefRefError CASES.undef_read(2)
end

@testset "rebind pairs" begin
    for (name, same_axes) in (:rebound => false, :scaled => true)
        earlier, later = arrays(name)
        @test isnothing(earlier.rebind) && later.kind == AllocationKind.broadcast
        @test something(later.rebind).earlier == earlier.site &&
            something(later.rebind).same_axes == same_axes
        @test something(later.rebind).same_type && something(later.rebind).exclusive
        @test events(earlier) ==
            [(JOINED, UNKNOWN, Int[], LOOP, false), (JOINED, UNKNOWN, Int[], SURE, false)]
        @test events(later) == [
            (JOINED, UNKNOWN, Int[], SURE, false), (JOINED, UNKNOWN, Int[], BRANCH, false)
        ]
    end
    # Stored array: in-place broadcast would change it.
    @test !something(
        only(array for array in arrays(:shared) if !isnothing(array.rebind)).rebind
    ).exclusive
end

@testset "units merge per method" begin
    span(first_byte::Int)::Facts.Span =
        Facts.Span("case.jl", first_byte, first_byte, Facts.Precision.line)
    event(path::ArrayPath.T)::Facts.ArrayEvent =
        Facts.ArrayEvent(span(5), READ, WHOLE, Int[], path, :sum, 1, nothing, false, 2)
    write = Facts.ArrayEvent(
        span(3), WRITE, ELEMENT, [1], SURE, :setindex!, 1, nothing, false, 1
    )
    life(
        dimensions::Vector{Int},
        events::AbstractVector{<:Facts.ArrayEvent},
        rebind::Union{Nothing,Facts.Rebind},
    )::ArrayLife = ArrayLife(
        span(1),
        1,
        AllocationKind.filled,
        Facts.FieldSource.None(),
        Dimensions.Constant(dimensions),
        events,
        rebind,
    )
    merged = Corset.Lifecycle.merged_array([
        life([2], [event(SURE)], Facts.Rebind(span(9), true, true, false)),
        life([3], [event(LOOP), write], Facts.Rebind(span(9), false, true, true)),
    ])
    # Each event once with its worst path, in statement order; event that one unit lacks is `branch` at best.
    @test events(merged) ==
        [(WRITE, ELEMENT, [1], BRANCH, false), (READ, WHOLE, Int[], LOOP, false)]
    @test events(
        Corset.Lifecycle.merged_array([
            life([2], [write], nothing), life([2], [write], nothing)
        ]),
    ) == [(WRITE, ELEMENT, [1], SURE, false)]
    # Event with new mix of `nothing` fields merges with code that already ran.
    bare = Facts.ArrayEvent(
        span(7), WRITE, ELEMENT, [2], SURE, nothing, nothing, :+, false, 3
    )
    before = specializations(Corset, Base)
    merged_bare = Corset.Lifecycle.merged_array([
        life([2], [bare], nothing), life([2], [bare], nothing)
    ])
    @test specializations(Corset, Base) == before
    @test events(merged_bare) == [(WRITE, ELEMENT, [2], SURE, false)]
    # Source statement tells apart allocations of one span, also when unit lacks one of them.
    @test Corset.Lifecycle.array_key(life([2], [write], nothing)) !=
        Corset.Lifecycle.array_key(
        ArrayLife(
            span(1),
            2,
            AllocationKind.filled,
            Facts.FieldSource.None(),
            Dimensions.Constant([2]),
            [write],
            nothing,
        ),
    )
    # Dimensions only when units agree.
    @test merged.dimensions == Dimensions.Unknown()
    @test merged.rebind == Facts.Rebind(span(9), false, true, false)
    @test Corset.Lifecycle.merged_array([
        life([2], [event(BRANCH)], nothing), life([2], [event(SURE)], nothing)
    ]).dimensions == Dimensions.Constant([2])
    @test isnothing(
        Corset.Lifecycle.merged_rebind(
            Union{Nothing,Facts.Rebind}[Facts.Rebind(span(9), true, true, true), nothing]
        ),
    )
    @test isnothing(
        Corset.Lifecycle.merged_rebind(
            Union{Nothing,Facts.Rebind}[
                Facts.Rebind(span(9), true, true, true),
                Facts.Rebind(span(8), true, true, true),
            ],
        ),
    )
end

@testset "field arrays" begin
    key(type::String, name::Union{Nothing,Symbol})::Facts.FieldKey =
        Facts.FieldKey("LifecycleCases.$type", name)
    loaded = only(arrays(:scratch_sum))
    @test loaded.kind == AllocationKind.field &&
        loaded.field == Facts.FieldSource.Known(key("Work", :buffer)) &&
        loaded.dimensions == Dimensions.Unknown()
    @test events(loaded) == [
        (SHAPE, UNKNOWN, Int[], SURE, false),
        (WRITE, WHOLE, Int[], SURE, false),
        (WRITE, ELEMENT, [1], SURE, false),
        (WRITE, WHOLE, Int[], SURE, false),
        (READ, WHOLE, Int[], SURE, false),
    ]
    # Position names field too; source of other extent writes unknown part.
    again = only(arrays(:scratch_again))
    @test again.field == Facts.FieldSource.Known(key("Work", :buffer)) &&
        first(events(again)) == (SHAPE, UNKNOWN, Int[], SURE, false) &&
        events(again)[2][1:2] == (WRITE, UNKNOWN)
    @test only(arrays(:dynamic_load)).field ==
        Facts.FieldSource.Known(key("Dynamic", nothing))
    @test only(arrays(:leaked)).field == Facts.FieldSource.Known(key("Leaky", :leak))
    # Refill before read: memo read, escape, view write, load of any field, and generated method fail it.
    @test FACTS.scratch == [
        key("Bounded", :bounded),
        key("Circle", :corners),
        key("Gauge", :gauge),
        key("Pan", :pan),
        key("Square", :corners),
        key("Work", :buffer),
    ]
    scratch_method = which(CASES.scratch_sum, (CASES.Work, Vector{Float64}))
    scratch_keys = Set(FACTS.scratch)
    buffer_path = Facts.Step.Type[Facts.Step.Field(:buffer)]
    for (position, expected) in ((1, false), (2, true), (3, false), (4, false))
        place = Facts.Place.At(Facts.Root.Parameter(position), buffer_path)
        @test Corset.Rules.BangConvention.scratch_write(
            scratch_method, place, scratch_keys
        ) == expected
    end
    # Units of abstract argument load fields of two structs at one statement: keys sort by struct name.
    @test [array.field for array in arrays(:corner_total)] == [
        Facts.FieldSource.Known(key("Circle", :corners)),
        Facts.FieldSource.Known(key("Square", :corners)),
    ]
    # Load of `Any` field can be array: its read fails field that other method fills.
    @test only(arrays(:held_read)).field == Facts.FieldSource.Known(key("Holder", :held)) &&
        Corset.Lifecycle.refilled(only(arrays(:held_filled)))
    # Parameter field bounded by `Vector` through other parameter counts as `Array`.
    @test key("Bounded", :bounded) in FACTS.scratch
    # Field not declared `Array`: write can change length of other array type, so refilled load still fails field.
    @test only(arrays(:tape_sum)).field == Facts.FieldSource.Known(key("Tape", :strip)) &&
        Corset.Lifecycle.refilled(only(arrays(:tape_sum)))
    # Receiver of several structs (union, abstract field, `Any`): open load fails field of its name in each struct it
    # meets, unless refilled. Package `getproperty` that receiver can run makes name unknown: it fails every field.
    open_field(name::Symbol)::Facts.OpenLoad = @match only(arrays(name)).field begin
        Facts.FieldSource.Open(load) => load
    end
    @test open_field(:union_read) ==
          Facts.OpenLoad(Union{CASES.Plate,CASES.Dish}, :plate, Union{}) &&
        open_field(:rack_read) == Facts.OpenLoad(CASES.Tray, :rim, Union{})
    # Open load sorts after field loads, by receiver text.
    @test Corset.Lifecycle.sort_key(
        Corset.Lifecycle.array_key(only(arrays(:rack_read)))
    )[5:end] == (1, string(CASES.Tray), "rim")
    # Open load sorts after field loads, by receiver text.
    @test Corset.Lifecycle.sort_key(
        Corset.Lifecycle.array_key(only(arrays(:rack_read)))
    )[5:end] == (1, string(CASES.Tray), "rim")
    @test open_field(:union_read).custom == Union{} &&
        open_field(:any_read) == Facts.OpenLoad(Any, :lid, CASES.Knob)
    @test open_field(:panel_fill) == Facts.OpenLoad(CASES.Dial, :knob, CASES.Knob) &&
        Corset.Lifecycle.refilled(only(arrays(:knob_fill)))
    @test !any(
        in(FACTS.scratch),
        [key("Plate", :plate), key("Cup", :rim), key("Pot", :lid), key("Knob", :knob)],
    )
    @test Corset.Lifecycle.refilled(only(arrays(:union_fill))) &&
        Corset.Lifecycle.refilled(only(arrays(:panel_fill)))
    # Length persists between calls: resize fails field.
    @test first(events(only(arrays(:resized_fill))))[1] == RESIZE &&
        !Corset.Lifecycle.refilled(only(arrays(:resized_fill)))
    # `isassigned` reads slot state that earlier fill leaves: it fails field before refill.
    @test first(events(only(arrays(:slots_seen))))[1] == SHAPE &&
        !Corset.Lifecycle.refilled(only(arrays(:slots_seen)))
    site(name::Symbol)::Facts.MethodSite =
        only(site for site in PACKAGE.methods if site.method.name == name)
    @test only(arrays(:staged_filled)).field ==
          Facts.FieldSource.Known(key("Staged", :staged)) &&
        Corset.Lifecycle.refilled(only(arrays(:staged_filled)))
    # Text of unproven method fails field of name it holds, in every struct: text cannot tell struct.
    scratch(unproven::AbstractVector{<:Facts.MethodSite})::Vector{Facts.FieldKey} =
        Corset.Lifecycle.scratch_fields(FACTS.methods, unproven, PACKAGE.structs)
    @test scratch(Facts.MethodSite[]) == [
        key("Bounded", :bounded),
        key("Circle", :corners),
        key("Gauge", :gauge),
        key("Pan", :pan),
        key("Square", :corners),
        key("Staged", :staged),
        key("Work", :buffer),
    ]
    @test scratch([site(:staged_read), site(:scratch_sum)]) == [
        key("Bounded", :bounded),
        key("Circle", :corners),
        key("Gauge", :gauge),
        key("Pan", :pan),
        key("Square", :corners),
    ]
    # Unproven method that can reach struct through argument fails its fields, named or not.
    @test !Corset.Lifecycle.names_field(site(:work_size), :buffer) &&
        scratch([site(:work_size)]) == [
        key("Bounded", :bounded),
        key("Circle", :corners),
        key("Gauge", :gauge),
        key("Pan", :pan),
        key("Square", :corners),
        key("Staged", :staged),
    ]
    # Callable object reaches own struct.
    callable = only(
        site for site in PACKAGE.methods if site.method.sig <: Tuple{CASES.Work}
    )
    @test scratch([callable]) == [
        key("Bounded", :bounded),
        key("Circle", :corners),
        key("Gauge", :gauge),
        key("Pan", :pan),
        key("Square", :corners),
        key("Staged", :staged),
    ]
    # Abstract argument can hold any struct; concrete struct without such field holds none.
    @test isempty(scratch([site(:corner_total)])) &&
        scratch([site(:memo_first)]) == scratch(Facts.MethodSite[])
    # Struct missing from package structs: proof fails.
    @test isempty(
        Corset.Lifecycle.scratch_fields(
            FACTS.methods, Facts.MethodSite[], Facts.StructSite[]
        ),
    )
    @test Corset.Lifecycle.refilled(loaded)
    @test Corset.Lifecycle.refilled(again)
    @test !any(
        Corset.Lifecycle.refilled,
        [only(arrays(name)) for name in (:memo_first, :leaked, :view_filled)],
    )
    @test CASES.held_read(CASES.Holder{Any}([2.0])) == 2.0 &&
        CASES.resized_fill(CASES.Resized(Float64[]), 2) == 0.0
    @test !CASES.slots_seen(CASES.Slots(Vector{String}(undef, 1)))
    @test CASES.union_read(CASES.Plate([1.0]), CASES.Dish([2.0]), false) ==
        2.0 ==
        CASES.rack_read(CASES.Rack(CASES.Cup([2.0]))) ==
        CASES.any_read(CASES.Pot([2.0]))
    @test CASES.union_fill(CASES.Pan(zeros(2)), CASES.Cup(zeros(2)), true) ==
        2.0 ==
        CASES.panel_fill(CASES.Panel(CASES.Knob(ones(2)))) + 2.0
    @test CASES.plate_fill(CASES.Plate(ones(2))) ==
        CASES.cup_fill(CASES.Cup(ones(2))) ==
        CASES.pot_fill(CASES.Pot(ones(2))) ==
        CASES.pan_fill(CASES.Pan(ones(2))) ==
        CASES.gauge_fill(CASES.Gauge(ones(2))) ==
        CASES.knob_fill(CASES.Knob(ones(2))) ==
        0.0
    @test CASES.corner_total(CASES.Square(zeros(2))) == 2.0 &&
        CASES.tape_sum(CASES.Tape(CASES.Strip(ones(3), 2))) ==
        0.0 ==
        CASES.bounded_sum(CASES.Bounded{Vector{Float64},Vector{Float64}}(ones(2))) &&
        CASES.work_size(CASES.Work(zeros(2), 2)) == 2 == CASES.Work(zeros(2), 2)()
    @test CASES.memo_first(CASES.Memo([3.0])) == 3.0 &&
        CASES.scratch_sum(CASES.Work(zeros(2), 2), [1.0, 2.0]) == 3.0
    @test Corset.Lifecycle.names_field(site(:staged_read), :staged) &&
        !Corset.Lifecycle.names_field(site(:staged_read), :stage)
    @test Corset.Lifecycle.names_field(site(:dynamic_load), :size) &&
        !Corset.Lifecycle.names_field(site(:memo_first), :buffer)
end

@testset "holder types" begin
    held = Vector{Float64}
    @test Effects.can_hold(Vector{Vector{Float64}}, held, Effects.HOLD_DEPTH) &&
        Effects.can_hold(Any, held, Effects.HOLD_DEPTH)
    @test Effects.can_hold(
        Union{Nothing,Tuple{Vector{Float64},Int}}, held, Effects.HOLD_DEPTH
    )
    @test !Effects.can_hold(Vector{Float64}, held, Effects.HOLD_DEPTH) &&
        !Effects.can_hold(Tuple{Int,String}, held, Effects.HOLD_DEPTH)
    @test !Effects.can_hold(Union{}, held, Effects.HOLD_DEPTH) &&
        !Effects.can_hold(Type{Vector{Float64}}, held, Effects.HOLD_DEPTH)
    # Open-length tuple holds what its element type holds.
    @test Effects.can_hold(Tuple{Vararg{Vector{Float64}}}, held, Effects.HOLD_DEPTH) &&
        !Effects.can_hold(Tuple{Vararg{Int}}, held, Effects.HOLD_DEPTH)
    # Past depth limit, holder can hold anything.
    @test Effects.can_hold(Tuple{Tuple{Tuple{Tuple{String}}}}, held, Effects.HOLD_DEPTH)
end

include(
    joinpath(
        @__DIR__,
        "ui",
        "unwritten-element",
        "positive",
        "src",
        "UnwrittenElementPositive.jl",
    ),
)

@testset "unwritten-element fixtures misbehave at runtime" begin
    @test_throws UndefRefError UnwrittenElementPositive.second_name(2)
    # Fill value counts as data in whole read.
    @test UnwrittenElementPositive.half_filled() == 3.0
end

"""Reference type whose promotion with `Int` throws."""
mutable struct Unpromotable end
Base.promote_rule(::Type{Unpromotable}, ::Type{Int}) = error("no promotion")

@testset "concatenation slot reads match Julia" begin
    # Operand at `unset` has unset slots; others are full, so only its slots can throw.
    unset(type::Type, shape::Tuple)::Array = Array{type}(undef, shape...)
    full(type::Type, shape::Tuple)::Array =
        fill!(Array{type}(undef, shape...), type === Int ? 1 : "z")
    cases = [
        (vcat, [(String, (2,)), (String, (2,))], 1),
        (vcat, [(String, (2,)), (String, (2,))], 2),
        (vcat, [(Any, (2,)), (String, (2,))], 1),
        (vcat, [(String, (2,)), (Any, (2,))], 1),
        (vcat, [(Any, (2,)), (String, (2,))], 2),
        (vcat, [(String, (2,)), "x"], 1),
        (vcat, [(String, (2,)), 1], 1),
        (vcat, [(Any, (2,)), 1], 1),
        (vcat, [(String, (2,)), SubString("a")], 1),
        (vcat, [(String, (2, 2)), (String, (2, 2))], 1),
        (vcat, [(String, (2, 2))], 1),
        (vcat, [(String, (2, 2, 2)), (String, (2, 2, 2))], 1),
        (vcat, [(String, (2,)), (Int, (2,))], 1),
        (hcat, [(String, (2,)), (String, (2,))], 1),
        (hcat, [(String, (2,))], 1),
        (hcat, [(String, (2, 2)), (String, (2, 2))], 1),
        (hcat, [(String, (2, 2)), (String, (2,))], 2),
        (hcat, [(Any, (2,)), (String, (2,))], 1),
        (hcat, [(String, (2, 2)), (Any, (2, 2))], 1),
        (hcat, [(String, (2, 2)), (Int, (2, 2))], 1),
        (hcat, [(String, (2,)), (Any, (2, 2))], 1),
        (hcat, [(String, (2, 2, 2)), (String, (2, 2, 2))], 1),
        (vcat, [(String, (2, 2)), (Any, (2, 2))], 1),
        (hcat, [(Any, (2, 2, 2)), (String, (2, 2, 2))], 1),
    ]
    for (callee, specs, position) in cases
        operands = Any[
            spec isa Tuple ? (index == position ? unset(spec...) : full(spec...)) : spec for
            (index, spec) in enumerate(specs)
        ]
        throws = try
            callee(operands...)
            false
        catch error
            error isa UndefRefError || rethrow()
            true
        end
        # `vcat` of vectors that converts slots reads them; model leaves promotion out, so it misses that read.
        vectors = all(
            operand -> !(operand isa AbstractArray) || ndims(operand) == 1, operands
        )
        converts =
            callee === vcat &&
            vectors &&
            !allequal(
                operand isa AbstractArray ? eltype(operand) : typeof(operand) for
                operand in operands
            )
        @test Effects.reads_slots(
            callee, Any[typeof(operand) for operand in operands], typeof(operands[position])
        ) == (throws && !converts)
    end
    # Scalar of abstract type can promote either way: no read.
    @test !Effects.reads_slots(vcat, Any[Vector{String}, Any], Vector{String})
    # Package `promote_rule` that throws never runs.
    @test !Effects.reads_slots(vcat, Any[Vector{Unpromotable}, Int], Vector{Unpromotable})
end
