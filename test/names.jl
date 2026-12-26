using Test: @test, @testset, @test_throws, @test_broken
using Corset: Corset
using Corset.Facts:
    Facts,
    MethodEffects,
    Access,
    Callee,
    Place,
    Root,
    Step,
    Confidence,
    EffectKind,
    BlindSpot,
    ArrayOperand,
    OperandIndex,
    IndexSource,
    callee_name,
    place_text,
    root_global,
    subject_position,
    step_child,
    current_objects
using Corset.Inference: infer_package
using Corset.Effects: Effects, record_bytes, unit_record!, place_root, ALWAYS_THROWS
using Moshi.Data: isa_variant
using Supposition: Supposition, Data, @check
using Random: Random, Xoshiro
include("coverage.jl")

const CASE = joinpath(@__DIR__, "names", "NameCases")

"""Fixture module, package facts, inference units, `effects` stage run and method store runtime of `NameCases`."""
function case_facts()::Tuple{
    Module,
    Facts.PackageFacts,
    Corset.Inference.Units,
    Effects.StageRun,
    Corset.Inference.StoreRuntime,
}
    sources = Corset.Discovery.discover(CASE; environment=nothing)
    push!(LOAD_PATH, CASE)
    loaded = try
        Corset.Package.load(sources)
    finally
        pop!(LOAD_PATH)
    end
    _, _, units, runtime = infer_package(
        loaded.facts,
        loaded.sources.files,
        Corset.Inference.StoreRequest(UInt8[], true, realpath(CASE)),
        nothing,
    )
    return first(loaded.facts.modules),
    loaded.facts, units, Effects.effects_facts(loaded.facts, units, nothing),
    something(runtime)
end

const CASES, PACKAGE, UNITS, RUN, RUNTIME = case_facts()
const FACTS, SPOTS, RECORDS, EDGES = RUN.facts, RUN.spots, RUN.fresh, RUN.edges

"""Effects of fixture method `name`; fixture names are unique."""
effects(name::Symbol)::MethodEffects =
    only(found for found in FACTS.methods if found.site.method.name == name)

"""Whether `span` starts inside `outer`."""
within(span::Facts.Span, outer::Facts.Span)::Bool =
    span.file == outer.file && outer.first_byte <= span.first_byte <= outer.last_byte

"""Place at parameter `position` (1 is called function) and `steps`."""
parameter(position::Int, steps::Step.Type...)::Place.Type =
    Place.At(Root.Parameter(position), Step.Type[steps...])

"""Place of fixture global `name`."""
global_place(name::Symbol)::Place.Type =
    Place.At(Root.Global(GlobalRef(CASES, name)), Step.Type[])

"""Place of global state no binding names."""
const ELSEWHERE = Place.At(Root.Elsewhere(), Step.Type[])

"""Place, coverage, kind and confidence of each of `accesses`."""
shape(accesses::Vector{Access})::Vector{Tuple{Place.Type,Bool,EffectKind.T,Confidence.T}} =
    [(access.place, access.below, access.kind, access.confidence) for access in accesses]

const DEFINITE, POSSIBLE, MEMORY = Confidence.definite,
Confidence.possible,
EffectKind.memory

"""Whether inference can prove `effect_free` of fixture: coverage of fixture file counts its counters as effects."""
const PROVES = !instrumented(CASE)

@testset "write sources" begin
    # Field assignment calls `setproperty!` before inlining: `!` name writes object or below.
    @test shape(effects(:set_value!).writes) == [(parameter(2), true, MEMORY, DEFINITE)]
    @test shape(effects(:set_inner!).writes) ==
        [(parameter(2, Step.Field(:box)), true, MEMORY, DEFINITE)]
    # Run-time `pick` decides which argument changes: write is `possible` on each.
    @test Set(shape(effects(:set_either!).writes)) == Set([
        (parameter(2), true, MEMORY, POSSIBLE), (parameter(3), true, MEMORY, POSSIBLE)
    ])
    @test shape(effects(:store_field!).writes) == [(parameter(2), false, MEMORY, DEFINITE)]
    @test shape(effects(:push_value!).writes) == [(parameter(2), true, MEMORY, DEFINITE)]
    @test shape(effects(:map_into!).writes) == [(parameter(2), true, MEMORY, DEFINITE)]
    @test Set(shape(effects(:shuffle_with!).writes)) == Set([
        (parameter(2), true, EffectKind.rng_argument, DEFINITE),
        (parameter(3), true, MEMORY, DEFINITE),
    ])
    # `_rand!` helper of listed owner fills array after sampler; other helper writes first operand.
    @test Effects.fill_call(CASES.__rand!, Set([Base.PkgId(CASES)])) &&
        Effects.fill_call(Random.rand!, Set{Base.PkgId}())
    @test !Effects.fill_call(CASES.__rand!, Effects.FILL_HELPER_OWNERS) &&
        !Effects.fill_call(CASES.optional_jitter!, Set([Base.PkgId(CASES)]))
    # Extension of listed owner keeps its fill helpers (`DistributionsTestExt.__rand!`).
    extension = Base.get_extension(CASES, :NameCasesTestExt)
    @test Effects.fill_call(extension._rand!, Set([Base.PkgId(CASES)])) &&
        !Effects.fill_call(extension._rand!, Effects.FILL_HELPER_OWNERS)
    # Optional RNG operand of library `!` call takes write only when it is present: `possible`.
    @test Set(shape(effects(:optional_shuffle!).writes)) == Set([
        (parameter(2), true, EffectKind.rng_argument, POSSIBLE),
        (parameter(3), true, MEMORY, DEFINITE),
    ])
    # Package callee gives its own facts: draw on RNG that is present is `definite`.
    @test Set(shape(effects(:optional_jitter!).writes)) == Set([
        (parameter(2), false, EffectKind.rng_argument, DEFINITE),
        (parameter(3), true, MEMORY, DEFINITE),
    ])
    # `seed!` without operand writes global state no binding names.
    @test shape(effects(:reseed!).writes) == [(ELSEWHERE, true, MEMORY, DEFINITE)]
    # Position table: `ldiv!` writes right-hand side.
    @test shape(effects(:solve_upper!).writes) == [(parameter(3), true, MEMORY, DEFINITE)]
    @test shape(effects(:call_setter!).writes) == [(parameter(2), true, MEMORY, DEFINITE)]
    # Convention breaker writes; its caller takes that write (package call).
    @test shape(effects(:sneaky).writes) == [(parameter(2), true, MEMORY, DEFINITE)] &&
        shape(effects(:call_sneaky).writes) == [(parameter(2), true, MEMORY, DEFINITE)]
    # Foreign call: `possible` write on roots of pointer operand.
    @test shape(effects(:zero_bytes!).writes) == [(parameter(2), true, MEMORY, POSSIBLE)]
    @test shape(effects(:collect_into!).writes) == [(parameter(2), true, MEMORY, DEFINITE)]
    # Closure that only escapes writes nothing in method that builds it.
    @test isempty(effects(:make_callback).writes) &&
        isempty(effects(:wrap_callback).writes) &&
        isempty(effects(:hash_callback).writes)
    @test shape(effects(:register!).writes) == [(parameter(2), true, MEMORY, DEFINITE)]
    # Store into caller place: later load from it can be stored object.
    @test Set(shape(effects(:store_then_fill!).writes)) == Set([
        (parameter(2), true, MEMORY, DEFINITE),
        (parameter(2, Step.Element()), true, MEMORY, POSSIBLE),
        (parameter(3), true, MEMORY, POSSIBLE),
    ])
    @test shape(effects(:call_callback!).writes) == [(parameter(2), true, MEMORY, DEFINITE)]
    @test shape(effects(:assumed_foreach!).writes) ==
        [(parameter(2), true, MEMORY, DEFINITE)]
    @test shape(effects(:claimed_caller!).writes) ==
        [(parameter(2), true, MEMORY, DEFINITE)]
    @test shape(effects(:keyword_caller!).writes) ==
        [(parameter(2), true, MEMORY, DEFINITE)]
    # Compiler trusts claim of direct callee, so caller gets no proof.
    @test !effects(:claimed_caller!).effect_free && !effects(:keyword_caller!).effect_free
    # Keyword tuple can hold other objects too: write is `possible`.
    @test shape(effects(:forward_keyword!).writes) ==
        [(parameter(2), true, MEMORY, POSSIBLE)]
    @test shape(effects(:poke!).writes) == [(parameter(2), true, MEMORY, DEFINITE)]
    # Element type comes from declared supertype; package `eltype` method throws.
    @test any(
        access -> place_root(access.place) == Root.Parameter(2), effects(:set_first!).writes
    )
    # Tree walk reaches many exact paths; `Deep` of root covers them.
    @test Set(shape(effects(:zero_at!).writes)) == Set([
        (parameter(2), true, MEMORY, POSSIBLE),
        (Place.Deep(Root.Parameter(2)), true, MEMORY, POSSIBLE),
    ])
    # Steps come from tuple position and, for `Ref` load, element.
    @test shape(effects(:zero_left!).writes) ==
        [(parameter(2, Step.Position(1)), true, MEMORY, DEFINITE)]
    @test shape(effects(:zero_ref!).writes) ==
        [(parameter(2, Step.Element()), true, MEMORY, DEFINITE)]
    @test shape(effects(:zero_at_index!).writes) ==
        [(Place.Deep(Root.Parameter(2)), true, MEMORY, DEFINITE)]
    # Interpolated vector literal is one object: write on it is sure.
    @test shape(effects(:push_literal!).writes) == [(ELSEWHERE, true, MEMORY, DEFINITE)]
    # Load from fresh vector can give fresh object, so write is possible.
    @test shape(effects(:fill_wrapped!).writes) == [(parameter(2), true, MEMORY, POSSIBLE)]
    # Splat hides operand positions: `possible` write below each operand.
    @test Set(shape(effects(:push_all!).writes)) == Set([
        (Place.Deep(Root.Parameter(2)), true, MEMORY, POSSIBLE),
        (Place.Deep(Root.Parameter(3)), true, MEMORY, POSSIBLE),
    ])
    @test shape(effects(:collect_local!).writes) == [
        (global_place(:SEEN), true, MEMORY, DEFINITE),
        (parameter(2), true, MEMORY, DEFINITE),
    ]
    # Local holds fresh vector or `out`: write on `out` is `possible`.
    @test shape(effects(:swap_local!).writes) ==
        shape(effects(:loop_local!).writes) ==
        [
            (global_place(:SEEN), true, MEMORY, DEFINITE),
            (parameter(2), true, MEMORY, POSSIBLE),
        ]
    @test isempty(effects(:thread_count_address).writes)
end

@testset "package calls" begin
    box = [(parameter(2), true, MEMORY, DEFINITE)]
    # Write of callee without `!` reaches each caller up chain.
    @test shape(effects(:put).writes) == box
    @test shape(effects(:put_twice).writes) == box &&
        shape(effects(:put_chain).writes) == box
    # Write lands on operand at written parameter of callee.
    @test shape(effects(:put_count).writes) == [(parameter(3), true, MEMORY, DEFINITE)]
    @test shape(effects(:put_swapped).writes) == box
    # Facts of `!` callee replace trust in its name: caller leaves `source` alone.
    @test shape(effects(:move_to!).writes) == [(parameter(3), true, MEMORY, DEFINITE)]
    # Steps of callee place follow steps of operand place.
    @test shape(effects(:put_crated).writes) ==
        [(parameter(2, Step.Field(:holder), Step.Field(:box)), true, MEMORY, DEFINITE)]
    # Dispatch picks callee at run time: write of one of two callees is `possible`.
    @test shape(effects(:sweep_by).writes) == [(parameter(3), true, MEMORY, POSSIBLE)]
    # Recursion settles: self call, and two methods that call each other.
    @test shape(effects(:pop_count).writes) == box
    @test shape(effects(:pop_even).writes) == box && shape(effects(:pop_odd).writes) == box
    # Ever longer paths collapse to one `possible` access below root; write of method itself stays.
    below = (Place.Deep(Root.Parameter(2)), true, MEMORY, POSSIBLE)
    @test Set(shape(effects(:zero_links).writes)) ==
        Set([(parameter(2), true, MEMORY, DEFINITE), below])
    @test Set(shape(effects(:zero_leaves).writes)) ==
        Set([(parameter(2, Step.Field(:leaf)), true, MEMORY, DEFINITE), below])
    # Vararg callee: tuple position names one operand; element of tuple names each, `possible`.
    @test shape(effects(:put_first_of).writes) == box
    @test Set(shape(effects(:put_both).writes)) == Set([
        (parameter(2), true, MEMORY, POSSIBLE), (parameter(3), true, MEMORY, POSSIBLE)
    ])
    # Callee iterates tuple caller cannot see: no read on operands.
    @test shape(effects(:put_all).reads) ==
          [(parameter(2), false, EffectKind.iteration, DEFINITE)] &&
        isempty(effects(:put_both).reads)
    # Write to object caller made stays inside; fresh holder passes write on to what it holds.
    @test isempty(effects(:put_fresh).writes)
    @test shape(effects(:put_wrapped).writes) == [(parameter(2), true, MEMORY, POSSIBLE)]
    # Global state of callee is global state of caller.
    @test shape(effects(:count_twice).writes) ==
        [(global_place(:PUT_COUNT), true, MEMORY, DEFINITE)]
    # Compiler proves read of plain field effect-free on its operand types: write of lazy `getproperty` drops.
    filled = [(parameter(2), false, MEMORY, DEFINITE)]
    @test shape(effects(:getproperty).writes) == filled
    @test shape(effects(:lazy_cache).writes) == filled
    @test isempty(effects(:lazy_seed).writes) == PROVES
    # Callee draws from RNG parameter: default RNG caller chose is global state, drawn through callee.
    drawn(place::Place.Type, kind::EffectKind.T, confidence::Confidence.T) =
        [(place, false, kind, confidence)]
    chosen = only(effects(:roll_default).reads)
    @test shape([chosen]) == drawn(ELSEWHERE, EffectKind.default_rng, DEFINITE) &&
        chosen.through == Type[Tuple{typeof(CASES.roll),Random.AbstractRNG}]
    @test shape(effects(:roll_default).writes) ==
        drawn(ELSEWHERE, EffectKind.default_rng, DEFINITE)
    # Default RNG that argument passed in stays at that argument.
    @test shape(effects(:roll_passed).reads) ==
        drawn(parameter(2), EffectKind.default_rng, DEFINITE)
    # Optional RNG: dispatch draws from it, or from default RNG when caller of method passed none.
    @test Set(shape(effects(:roll_optional).reads)) == Set([
        only(drawn(parameter(2), EffectKind.default_rng, POSSIBLE)),
        only(drawn(parameter(2), EffectKind.rng_argument, POSSIBLE)),
    ])
    # `nothing` for optional RNG: method draws default RNG.
    absent = only(effects(:roll_absent).reads)
    @test shape([absent]) == drawn(ELSEWHERE, EffectKind.default_rng, POSSIBLE) &&
        absent.through ==
          Type[Tuple{typeof(CASES.roll_optional),Union{Nothing,Random.AbstractRNG}}]
    # Random `!` function reads RNG it advances; without RNG operand it draws default RNG.
    @test shape(effects(:fill_noise!).reads) ==
        [(parameter(2), true, EffectKind.rng_argument, DEFINITE)]
    @test shape(effects(:fill_default!).reads) ==
          drawn(ELSEWHERE, EffectKind.default_rng, DEFINITE) &&
        isempty(only(effects(:fill_default!).reads).through)
    @test shape(effects(:shuffle_default!).reads) ==
        drawn(ELSEWHERE, EffectKind.default_rng, DEFINITE)
    @test shape(effects(:optional_shuffle!).reads) ==
        [(parameter(2), true, EffectKind.rng_argument, POSSIBLE)]
end

@testset "call results" begin
    # Iteration result holds element of iterated container.
    @test shape(effects(:zero_all!).writes) ==
        shape(effects(:zero_first_pair!).writes) ==
        [(parameter(2, Step.Element()), true, MEMORY, DEFINITE)]
    # Other result can hold objects below operand, when its type can hold pointing objects.
    @test shape(effects(:zero_copied!).writes) ==
        [(Place.Deep(Root.Parameter(2)), true, MEMORY, POSSIBLE)]
    # Copy of integers holds no caller object: push writes and aliases nothing of caller.
    @test isempty(effects(:grow_copy).writes) && isempty(effects(:grow_copy).aliases)
    # Grown block aliases its buffer only: write into block that `length(items)` sizes writes no place of `items`.
    grown = effects(:grown_buffer!).writes
    @test !isempty(grown) &&
        all(access -> place_root(access.place) == Root.Parameter(2), grown) &&
        isempty(effects(:grown_ones).writes)
    # Element function result: element of container, or other operand; run-time key decides.
    @test shape(effects(:zero_lookup!).writes) ==
        [(parameter(2, Step.Element()), true, MEMORY, POSSIBLE)]
    @test (parameter(2), true, MEMORY, DEFINITE) in shape(effects(:group!).writes) &&
        (parameter(2, Step.Element()), true, MEMORY, POSSIBLE) in
          shape(effects(:group!).writes)
    # Pointer to memory data names memory: no write on field `ptr`, which `Dict` lacks.
    @test all(
        access -> access.place != parameter(2, Step.Field(:ptr)), effects(:group!).writes
    )
    @test shape(effects(:push_lookup!).writes) ==
        [(parameter(2, Step.Element()), true, MEMORY, POSSIBLE)]
    @test Set(shape(effects(:push_handler!).writes)) == Set([
        (parameter(2, Step.Element()), true, MEMORY, POSSIBLE),
        (parameter(4), true, MEMORY, POSSIBLE),
    ])
    @test Set(shape(effects(:push_default!).writes)) == Set([
        (parameter(2, Step.Element()), true, MEMORY, POSSIBLE),
        (parameter(3), true, MEMORY, POSSIBLE),
    ])
    # Sample advances default RNG only.
    @test shape(effects(:push_sample!).writes) ==
        [(ELSEWHERE, false, EffectKind.default_rng, DEFINITE)]
    # `take!` writes `io`; its result can share buffer of `io`, so byte store can land below `io`.
    @test Set(shape(effects(:take_bytes).writes)) == Set([
        (parameter(2), true, EffectKind.io, DEFINITE),
        (Place.Deep(Root.Parameter(2)), true, EffectKind.io, POSSIBLE),
    ])
    @test Set(shape(effects(:zero_larger!).writes)) == Set([
        (parameter(2), true, MEMORY, POSSIBLE), (parameter(3), true, MEMORY, POSSIBLE)
    ])
    @test shape(effects(:zero_chosen!).writes) == [(parameter(3), true, MEMORY, POSSIBLE)]
    @test Set(shape(effects(:reset_either!).writes)) == Set([
        (parameter(3), false, MEMORY, POSSIBLE), (parameter(4), false, MEMORY, POSSIBLE)
    ])
    @test shape(effects(:stock!).writes) ==
        [(parameter(2, Step.Element()), true, MEMORY, DEFINITE)]
    # Vector literal holds `box` itself.
    @test shape(effects(:zero_listed!).writes) ==
        shape(effects(:zero_typed_listed!).writes) ==
        [(parameter(2), true, MEMORY, DEFINITE)]
    # Conversion and promotion give operand itself, or new object: `possible` write.
    @test shape(effects(:zero_converted!).writes) ==
        [(parameter(2), true, MEMORY, POSSIBLE)]
    @test Set(shape(effects(:zero_promoted!).writes)) == Set([
        (parameter(2), true, MEMORY, POSSIBLE), (parameter(3), true, MEMORY, POSSIBLE)
    ])
    # Package call result that is operand itself waits for package result roots (`effects.md`, Roots).
    @test isempty(effects(:push_same!).writes)
end

"""Writing function and confidence of each loop write of fixture method `name`."""
loop_shape(name::Symbol)::Vector{Tuple{String,Confidence.T}} =
    [(write.callee, write.confidence) for write in effects(name).loop_writes]

@testset "generated method" begin
    # Generated method leaves `Method.source` undefined: claim check reads code compiler infers.
    @test isempty(effects(:generated_double).writes)
    # Claim in generated code voids proof of method and of its direct caller.
    @test !effects(:generated_store!).effect_free && !effects(:optional_store!).effect_free
    @test !effects(:generated_caller!).effect_free
    # Index proof infers generated method again with offset stand-in, branch one-based inference drops included.
    @test [index.confidence for index in effects(:generated_head).indices.unproven] == [DEFINITE]
    @test [index.confidence for index in effects(:generated_branch).indices.unproven] == [DEFINITE]
    # Generator gives other code for offset stand-in: spans of first inference do not fit it.
    @test count(spot -> spot.cause == Effects.OFFSET_UNMAPPED, SPOTS) == 1 &&
        isempty(effects(:generated_shifting).indices.unproven)
end

@testset "lower-bounded type variable" begin
    # `typeintersect` with offset stand-in overflows stack in Julia 1.13: unit skips offset inference.
    spot = only(spot for spot in SPOTS if spot.cause == Effects.OFFSET_LOWER_BOUND)
    @test spot.span == effects(:bounded_pick).site.span &&
        isempty(effects(:bounded_pick).indices.unproven)
end

@testset "index contract" begin
    contract = only(effects(:picked_at).indices.contracts)
    @test (
        contract.index, contract.element, contract.array, contract.position, contract.count
    ) == (2, false, 1, 1, 1)
    @test isempty(effects(:shifted_at).indices.contracts) &&
        isempty(effects(:shifted_at).indices.unproven)
    # No contract names index from several arguments, so coverage line counts it.
    @test any(
        spot ->
            spot.cause == Effects.SEVERAL_ARGUMENTS &&
            within(spot.span, effects(:shifted_at).site.span),
        SPOTS,
    )
    @test !any(
        spot ->
            spot.cause == Effects.SEVERAL_ARGUMENTS &&
            within(spot.span, effects(:picked_at).site.span),
        SPOTS,
    )
    @test any(
        spot ->
            spot.cause == Effects.SEVERAL_ARGUMENTS &&
            within(spot.span, effects(:forward_shifted).site.span),
        SPOTS,
    )
    call = only(effects(:literal_pick).indices.calls)
    @test call.callees == [only(methods(CASES.picked_at)).sig] &&
        call.arrays == [ArrayOperand(1, 1, 1)]
    @test call.claims == [OperandIndex(2, false, IndexSource.absolute, 0, 0)]
    # Index of array that call does not pass is index of other array.
    @test !isempty(only(effects(:other_pick).indices.calls).claims) && all(
        claim -> claim.source == IndexSource.other,
        only(effects(:other_pick).indices.calls).claims,
    )
    # Axes agreement makes index of other array index of array operand.
    @test OperandIndex(2, false, IndexSource.array, 1, 0) in
        only(effects(:agreed_pick).indices.calls).claims
end

@testset "offset inference journal" begin
    typed = only(unit for unit in UNITS.typed if unit.site.method.name == :generated_head)
    signature, world = something(
        Effects.offset_signature(typed.site.method, typed.signature)
    ),
    Base.get_world_counter()
    mktempdir() do directory
        journal = Corset.Inference.open_journal(directory)
        @test Effects.offset_inference(typed, signature, journal, world, true) isa
            Corset.Inference.Output
        close(journal.io)
        records = Corset.Inference.records(directory)
        @test [record.finished for record in records] == [false, true] && endswith(first(records).label, "with offset stand-in")
        # Start record that no finish record closes is crash: next run skips inference.
        crashed = Corset.Inference.Journal(
            open(Corset.Inference.journal_file(directory), "a"),
            Set([first(records).key]),
            Set{String}(),
        )
        @test Effects.offset_inference(typed, signature, crashed, world, true) ==
            Effects.OFFSET_CRASHED
        close(crashed.io)
    end
end

@testset "offset inference edges" begin
    position = only(
        index for
        (index, unit) in enumerate(UNITS.typed) if unit.site.method.name == :offset_head
    )
    reaches_helper(edges::AbstractVector{Any})::Bool = any(edges) do edge
        instance = Corset.Inference.edge_instance(edge)
        return !isnothing(instance) &&
               instance.def isa Method &&
               instance.def.name === :offset_helper
    end
    # Only offset inference takes branch to `offset_helper`, so store entry must read it through effects stage edges.
    @test isa_variant(EDGES[position], Effects.OffsetEdges.Known)
    @test !reaches_helper(UNITS.typed[position].frame.edges) &&
        reaches_helper(EDGES[position].edges)
    unindexed = only(
        index for index in eachindex(EDGES) if UNITS.typed[index].site.method.name === :add
    )
    @test isa_variant(EDGES[unindexed], Effects.OffsetEdges.Skipped)
    files = Dict(
        file.path => file for
        file in Corset.Discovery.discover(CASE; environment=nothing).files
    )
    entry = Corset.Inference.Entry(
        Corset.Inference.Source("file", Corset.Inference.Scope.file, "hash"),
        Pair{String,String}[],
        Corset.Inference.Staged[],
        Pair{String,String}[],
        UInt8[],
        UInt8[],
    )
    memo = Corset.Inference.store_context(RUNTIME).memo
    extended = something(
        Corset.Inference.with_edges!(memo, entry, EDGES[position].edges, files, nothing)
    )
    @test Corset.Inference.method_id(only(methods(CASES.offset_helper))) in
        first.(extended.methods)
    @test "call $(CASES).offset_helper" in first.(extended.names)
    @test Corset.Inference.with_edges!(memo, entry, Any[], files, nothing) === entry
    # Failed offset inference leaves callees unknown: store keeps no entry, so fixed callee gets offset inference again.
    typed, world = UNITS.typed[position], Base.get_world_counter()
    offset_key =
        "offset " * Corset.Inference.entry_key(
            typed.site.method,
            something(Effects.offset_signature(typed.site.method, typed.signature)),
        )
    mktempdir() do directory
        crashed = Corset.Inference.Journal(
            open(Corset.Inference.journal_file(directory), "a"),
            Set([offset_key]),
            Set{String}(),
        )
        (; record, edges) = Effects.unit_effects(
            typed, Set(PACKAGE.modules), world, crashed, true
        )
        close(crashed.io)
        @test isa_variant(edges, Effects.OffsetEdges.Failed)
        @test any(spot -> spot.cause == Effects.OFFSET_CRASHED, record.spots)
    end
    # Suspect offset inference runs alone; others run beside each other. Repeat instance gets no record.
    head = only(
        index for
        (index, unit) in enumerate(UNITS.typed) if unit.site.method.name == :generated_head
    )
    mktempdir() do directory
        suspected = Corset.Inference.Journal(
            open(Corset.Inference.journal_file(directory), "a"),
            Set{String}(),
            Set([offset_key]),
        )
        @test Effects.offset_suspect(typed, suspected) &&
            !Effects.offset_suspect(UNITS.typed[head], suspected) &&
            !Effects.offset_suspect(typed, nothing)
        results = Effects.name_records(
            UNITS.typed[[position, position, head]], Set(PACKAGE.modules), world, suspected
        )
        close(suspected.io)
        @test !isnothing(results.fresh[1])
        @test isnothing(results.fresh[2])
        @test isa_variant(results.edges[2], Effects.OffsetEdges.Skipped)
        @test !isnothing(results.fresh[3])
        starts = [
            record for record in Corset.Inference.records(directory) if !record.finished
        ]
        @test length(starts) == 2 && all(
            record ->
                record.alone ==
                (record.key == offset_key || Threads.nthreads(:default) == 1),
            starts,
        )
    end
    key, failed = Corset.Inference.entry_key(typed.site.method, typed.signature),
    copy(EDGES)
    failed[position] = Effects.OffsetEdges.Failed()
    failed_run = Effects.StageRun(RUN.facts, RUN.spots, RUN.fresh, failed, RUN.ordered)
    salsa = Corset.Inference.Salsa
    recorded()::Bool = haskey(
        last(salsa.Inspect.all_inputs_and_derived_vals(salsa.storage(RUNTIME))),
        salsa.DerivedKey{typeof(Corset.Inference.effects_record!)}((key,)),
    )
    @test haskey(Corset.Inference.store_context(RUNTIME).fresh, key)
    short_run = Effects.StageRun(
        RUN.facts, RUN.spots, RUN.fresh[1:(end - 1)], EDGES, RUN.ordered
    )
    @test_throws DimensionMismatch Effects.store_records!(RUNTIME, UNITS, short_run)
    @test !recorded()
    outside_records = copy(RUN.fresh)
    offset_record = something(outside_records[position])
    outside = BlindSpot(
        "outside entry frame",
        Facts.Span(joinpath(realpath(CASE), "other.jl"), 1, 1, Facts.Precision.exact),
    )
    outside_records[position] = Effects.UnitEffects(
        (
            name === :spots ? [outside] : getfield(offset_record, name) for
            name in fieldnames(Effects.UnitEffects)
        )...,
    )
    outside_run = Effects.StageRun(
        RUN.facts, RUN.spots, outside_records, EDGES, RUN.ordered
    )
    Effects.store_records!(RUNTIME, UNITS, outside_run)
    @test !recorded()
    Effects.store_records!(RUNTIME, UNITS, failed_run)
    @test !recorded()
    Effects.store_records!(RUNTIME, UNITS, RUN)
    @test recorded()
end

@testset "generator digest journal" begin
    typed = only(unit for unit in UNITS.typed if unit.site.method.name == :generated_head)
    specialized = something(Corset.Inference.instance(typed.site.method, typed.signature))
    staged_key = Corset.Inference.entry_key(specialized.def, specialized.specTypes)
    mktempdir() do directory
        journal = Corset.Inference.open_journal(directory)
        modules = Set(PACKAGE.modules)
        @test Corset.Inference.journaled_digest(
            journal, specialized, staged_key, modules
        ) == Corset.Inference.staged_digest(specialized, modules)
        close(journal.io)
        @test [
            (record.key, record.finished) for record in Corset.Inference.records(directory)
        ] == [("staged " * staged_key, false), ("staged " * staged_key, true)]
        # Generator that aborted earlier run gives no digest, so entry that needs it drops.
        crashed = Corset.Inference.Journal(
            open(Corset.Inference.journal_file(directory), "a"),
            Set(["staged " * staged_key]),
            Set{String}(),
        )
        files = Dict(
            file.path => file for
            file in Corset.Discovery.discover(CASE; environment=nothing).files
        )
        memo = Corset.Inference.StoreMemo(
            PACKAGE,
            Corset.Inference.method_index(files, Set(PACKAGE.modules)),
            realpath(CASE),
        )
        @test haskey(memo.ids, specialized.def) &&
            isnothing(Corset.Inference.staged_record(memo, specialized, crashed))
        close(crashed.io)
    end
end

@testset "loop writes" begin
    # Size change of same object: argument, view of argument, two loads of one field, narrowed argument.
    @test loop_shape(:loop_push!) == [("push!", DEFINITE)]
    @test loop_shape(:loop_keys!) == [("delete!", DEFINITE)]
    @test loop_shape(:loop_field!) == [("push!", DEFINITE)]
    @test loop_shape(:loop_narrowed!) == [("push!", DEFINITE)]
    @test loop_shape(:loop_zipped!) == [("push!", DEFINITE)]
    # Write after inner loop lies outside inner loop body.
    @test isempty(loop_shape(:loop_after_inner!))
    # Base deletes from `Dict` while iterating; array element replacement keeps indices; size change leaves element.
    @test isempty(loop_shape(:loop_dict!)) &&
        isempty(loop_shape(:loop_replace!)) &&
        isempty(loop_shape(:loop_outer!))
    # Package call on holder, field store, or element that loads can make other object.
    @test loop_shape(:loop_holder!) == [("clear!", POSSIBLE)]
    @test loop_shape(:loop_count!) == [("setfield!", POSSIBLE)]
    @test loop_shape(:loop_element!) == [("push!", POSSIBLE)]
    # Field that name selects is `Deep` place: name tier cannot tell objects apart, so write is blind spot.
    @test isempty(loop_shape(:loop_named!)) &&
        any(spot -> spot.cause == Effects.LOOP_UNKNOWN, SPOTS)
    @test isempty(loop_shape(:loop_literal!))
    @test isempty(loop_shape(:splat_iterate))
    # Loop without `iterate(x)` starts at its step, after write in source.
    resume = only(effects(:loop_resume!).loop_writes)
    @test resume.callee == "push!" && resume.loop.first_byte > resume.write.first_byte
end

"""Resource kind and confidence of each hold that throw skips in fixture method `name`."""
hold_shape(name::Symbol)::Vector{Tuple{EffectKind.T,Confidence.T}} =
    [(hold.kind, hold.confidence) for hold in effects(name).unguarded]

# Branch condition at end of 40 `xor` levels; each level uses value of level before twice.
@eval xor_chain(x::Int)::Bool =
    $(Expr(:block, :(y = x), (:(y = xor(y, y)) for _ in 1:40)..., :(y > 0)))

@testset "dependence walk visits each value once" begin
    # Walk without memo takes 2^40 paths through shared operands.
    ir = first(only(Base.code_ircode(xor_chain, (Int,))))
    condition = Core.SSAValue(findlast(statement -> statement isa Expr, ir.stmts.stmt))
    visited = Set{Int}()
    @test !Effects.may_depend!(visited, ir, condition, Set{Any}([Core.Argument(3)]), 64)
    @test 40 <= length(visited) <= length(ir.stmts)
end

@testset "release balance builds root-user index once" begin
    ir = Effects.CC.IRCode()
    walk = Effects.Walk(
        ir,
        Effects.Value[],
        Bool[],
        Dict{Place.Type,Set{Place.Type}}(),
        Set{Module}(),
        Base.get_world_counter(),
    )
    cache = Effects.Reaches(walk)
    @test isa_variant(cache.users, Effects.RootUsers.Unbuilt)
    users = Effects.built_users!(cache)
    @test isa_variant(cache.users, Effects.RootUsers.Built)
    @test Effects.built_users!(cache) === users
end

@testset "release balance binds each root-user index to its walk" begin
    arg = Core.Argument(2)
    for statement in (Core.ReturnNode(nothing), Core.ReturnNode(arg))
        ir = Effects.CC.IRCode()
        ir.stmts[1][:stmt] = statement
        walk = Effects.Walk(
            ir,
            Effects.Value[],
            Bool[],
            Dict{Place.Type,Set{Place.Type}}(),
            Set{Module}(),
            Base.get_world_counter(),
        )
        cache = Effects.Reaches(walk)
        @test cache.walk === walk
        @test haskey(Effects.built_users!(cache), arg) == (statement.val === arg)
        @test !applicable(Effects.built_users!, cache, walk)
    end
end

@testset "release balance" begin
    # Throw while lock, slot or file is held, outside every `try`: exact count gives `definite`.
    @test hold_shape(:hold_lock!) == [(EffectKind.synchronization, DEFINITE)]
    @test hold_shape(:hold_slot) == [(EffectKind.synchronization, DEFINITE)]
    @test hold_shape(:hold_file) == [(EffectKind.io, DEFINITE)]
    @test hold_shape(:hold_tried!) == [(EffectKind.synchronization, DEFINITE)]
    held = only(effects(:hold_lock!).unguarded)
    @test held.throws.first_byte > held.acquire.first_byte
    # Package function that takes held lock makes count unknown.
    @test hold_shape(:hold_handed!) == [(EffectKind.synchronization, POSSIBLE)]
    # Holder of fresh stream (tuple) that package function takes hands stream on too.
    @test hold_shape(:hold_boxed) == [(EffectKind.io, POSSIBLE)]
    # Global holder escapes stream: package call without operands can release it.
    @test hold_shape(:hold_global) == [(EffectKind.io, POSSIBLE)]
    # Escape after throwing call leaves that throw definite.
    @test hold_shape(:hold_late_global) == [(EffectKind.io, DEFINITE)]
    # Store on other branch leaves escape on this branch counted.
    @test hold_shape(:hold_branch_global) == [(EffectKind.io, POSSIBLE)]
    # Package call can release global lock without operand; `Base` call cannot.
    @test hold_shape(:hold_global_lock) == [(EffectKind.synchronization, POSSIBLE)]
    @test hold_shape(:hold_global_caught) == [(EffectKind.synchronization, POSSIBLE)]
    @test hold_shape(:hold_global_base) == [(EffectKind.synchronization, DEFINITE)]
    # Package type operand of `Base` call runs its constructor; `Base` type (`Int` in `parse`) runs none.
    @test hold_shape(:hold_global_built) == [(EffectKind.synchronization, POSSIBLE)]
    # `Base` type with package constructor method runs package code too.
    @test hold_shape(:hold_global_converted) == [(EffectKind.synchronization, POSSIBLE)]
    # `trylock` forks path: success path holds lock at throw before result test.
    @test hold_shape(:hold_tried_late) == [(EffectKind.synchronization, DEFINITE)]
    # Release through other element load, or of lock path does not hold, leaves count in doubt.
    @test hold_shape(:hold_elements!) == [(EffectKind.synchronization, POSSIBLE)]
    @test hold_shape(:hold_other!) == [(EffectKind.synchronization, POSSIBLE)]
    # Join drops conditions of paths with equal counts; branch on dropped condition blurs path, so fact is `possible`.
    @test hold_shape(:hold_correlated) == [(EffectKind.synchronization, POSSIBLE)]
    @test hold_shape(:hold_negated) == [(EffectKind.synchronization, POSSIBLE)]
    # Branch on argument that join kept apart from dropped condition keeps exact count.
    @test hold_shape(:hold_independent) == [(EffectKind.synchronization, DEFINITE)]
    # Nested acquire and release can each throw while other lock is held; throw after both releases holds nothing.
    @test hold_shape(:hold_elements_balanced!) ==
        [(EffectKind.synchronization, DEFINITE), (EffectKind.synchronization, DEFINITE)]
    # Package call that takes `φ` node of stream can release stream.
    @test hold_shape(:hold_chosen) == [(EffectKind.io, POSSIBLE)]
    # Forks past limit share path; second `trylock` throws while first holds.
    @test hold_shape(:hold_tries!) == [(EffectKind.synchronization, DEFINITE)]
    # Release in `finally` (scope inside `try` included), function forms, same condition, `trylock` sides, loop pass, code that cannot throw.
    # Release after package call that can release: bound 1 leaves none (`hold_global_scoped`, `hold_handed_finally!`).
    for name in (
        :hold_finally!,
        :hold_scoped,
        :hold_forms,
        :hold_same_condition,
        :hold_tried_finally,
        :hold_polled,
        :hold_each!,
        :hold_safe,
        :hold_helper!,
        :hold_global_scoped,
        :hold_handed_finally!,
    )
        @test isempty(hold_shape(name))
    end
end

@testset "place cover" begin
    root, top = Root.Parameter(1), Place.At(Root.Parameter(1), Facts.NO_STEPS)
    field = Effects.deeper(top, Step.Field(:guard))
    @test Effects.covers(top, field) && !Effects.covers(field, top)
    @test Effects.covers(Place.Deep(root), field) &&
        !Effects.covers(Place.Deep(root), Place.Deep(Root.Parameter(2)))
    @test !Effects.covers(top, Place.Deep(root))
end

@testset "path join past limit" begin
    resource, paths = (7, EffectKind.synchronization), Effects.Path[]
    # Five paths with other counts; one holds nothing.
    for count in 0:4
        counts =
            count == 0 ? Effects.Counts() :
            Effects.Counts(resource => Effects.Hold(count, count, count))
        Effects.add_path!(
            paths,
            Effects.Path(counts, Dict{Any,Bool}(:flag => isodd(count)), Set{Any}(), false),
        )
    end
    joined = only(paths)
    # Joins of 0 and 1 keep bound 1; join with 2 passes it, so count grows without bound.
    @test joined.counts == Effects.Counts(resource => Effects.Hold(nothing, nothing, 1))
    @test isempty(joined.conditions) &&
        joined.dropped == Set{Any}([:flag]) &&
        !joined.blurred
end

"""Counts with one hold of `resource`: `count` and bound `most`, acquired at statement 1."""
one_hold(
    resource::Effects.Resource, count::Union{Nothing,Int}, most::Union{Nothing,Int}
)::Effects.Counts = Effects.Counts(resource => Effects.Hold(count, most, 1))

@testset "hold bound" begin
    resource = (7, EffectKind.synchronization)
    # Callee can only release: count becomes unknown, bound stays; own release then frees resource.
    counts = one_hold(resource, 1, 1)
    Effects.forget!(counts, resource)
    @test counts == one_hold(resource, nothing, 1)
    Effects.apply_change!(counts, Effects.HoldChange(resource, -1), 5)
    @test isempty(counts)
    # Acquire raises bound; unknown step drops it.
    counts = one_hold(resource, nothing, 1)
    Effects.apply_change!(counts, Effects.HoldChange(resource, 1), 5)
    @test counts == one_hold(resource, nothing, 2)
    Effects.apply_change!(counts, Effects.HoldChange(resource, nothing), 6)
    @test counts == one_hold(resource, nothing, nothing)
    # Join keeps larger bound, unless it passes bound of unknown side.
    @test Effects.join_counts(one_hold(resource, nothing, 1), Effects.Counts()) ==
        one_hold(resource, nothing, 1)
    @test Effects.join_counts(one_hold(resource, 1, 1), one_hold(resource, 2, 2)) ==
        one_hold(resource, nothing, 2)
    @test Effects.join_counts(one_hold(resource, nothing, 1), one_hold(resource, 2, 2)) ==
        one_hold(resource, nothing, nothing)
end

"""Writing function and confidence of each self-alias call of fixture method `name`."""
alias_shape(name::Symbol)::Vector{Tuple{String,Confidence.T}} =
    [(call.callee, call.confidence) for call in effects(name).self_aliases]

@testset "self aliases" begin
    # Same object to function that breaks on it: library table by module, argument and two loads of one field.
    @test alias_shape(:alias_mul!) == [("mul!", DEFINITE)]
    @test alias_shape(:alias_sum!) == [("sum!", DEFINITE)]
    @test alias_shape(:alias_field!) == [("sum!", DEFINITE)] &&
        alias_shape(:alias_identity!) == [("sum!", DEFINITE)]
    # `splice!` breaks on replacement only; index operand is safe.
    @test alias_shape(:alias_splice!) == [("splice!", DEFINITE)] &&
        isempty(alias_shape(:alias_indices!))
    @test isempty(alias_shape(:alias_index_view!))
    # Overlapping views to warned function: Base docstring, or package docstring with Base warning.
    @test alias_shape(:alias_view!) == [("map!", POSSIBLE)]
    @test alias_shape(:alias_parent!) == [("accumulate!", POSSIBLE)]
    @test alias_shape(:alias_blend!) == [("blend!", POSSIBLE)]
    # Same object to `map!`, unaliasing `copyto!`, unwarned `append!`, other arrays: none.
    # Package submodule named `LinearAlgebra` owns no library function.
    for name in (
        :alias_map!,
        :alias_copy!,
        :alias_append!,
        :alias_append_view!,
        :alias_other!,
        :blend!,
        :alias_lookalike!,
    )
        @test isempty(alias_shape(name))
    end
end

"""Escape kinds, iterator text and confidence of each stateful reuse of fixture method `name`."""
reuse_shape(name::Symbol)::Vector{Tuple{Bool,Bool,Union{Nothing,String},Confidence.T}} = [
    (reuse.earlier_escapes, reuse.later_escapes, reuse.iterator, reuse.confidence) for
    reuse in effects(name).stateful_reuses
]

@testset "call parts require positional operands" begin
    ir = Effects.CC.IRCode()
    walk = Effects.Walk(
        ir,
        Effects.Value[],
        Bool[],
        Dict{Place.Type,Set{Place.Type}}(),
        Set{Module}(),
        Base.get_world_counter(),
    )
    empty_call = something(Effects.call_parts(walk, Expr(:call, zip)))
    @test empty_call.callee === zip
    @test isempty(empty_call.operands)
    keyword_call = Expr(:call, Core.kwcall, (rev=true,), sort, 1:3)
    parts = something(Effects.call_parts(walk, keyword_call))
    @test parts.callee === sort
    @test parts.operands == Any[1:3]
    splat = Expr(:call, Core._apply_iterate, iterate, zip, ())
    @test Effects.call_parts(walk, splat) === nothing
    @test Effects.called_function(walk, splat) === zip
end

@testset "array call metadata names its fields" begin
    ir = Effects.CC.IRCode()
    walk = Effects.Walk(
        ir,
        Effects.Value[],
        Bool[],
        Dict{Place.Type,Set{Place.Type}}(),
        Set{Module}(),
        Base.get_world_counter(),
    )
    array = Core.SSAValue(2)
    ir.stmts[1][:stmt] = Expr(:call, reduce, vcat, array)
    call = Effects.statement_call(walk, 1, array)
    @test call.callee === :reduce
    @test call.position === 2
    @test call.operator === :vcat
    ir.stmts[1][:stmt] = Expr(:call, Core._apply_iterate, iterate, reduce, array)
    splat = Effects.statement_call(walk, 1, array)
    @test splat.callee === :reduce
    @test isnothing(splat.position)
    @test isnothing(splat.operator)
end

@testset "no operand storage for non-iterate statements" begin
    ir = Effects.CC.IRCode()
    walk = Effects.Walk(
        ir,
        Effects.Value[],
        Bool[],
        Dict{Place.Type,Set{Place.Type}}(),
        Set{Module}(),
        Base.get_world_counter(),
    )
    @test Effects.iterate_operands(walk, 1) === ()
    ir.stmts[1][:stmt] = Expr(:call, length, 1:2)
    @test Effects.iterate_operands(walk, 1) === ()
    ir.stmts[1][:stmt] = Expr(:call, Core._apply_iterate, iterate, iterate, (1:2,))
    @test Effects.iterate_operands(walk, 1) === ()
    ir.stmts[1][:stmt] = Expr(:call, iterate, 1:2, 1)
    @test Effects.iterate_operands(walk, 1) == Any[1:2, 1]
end

@testset "underlying operand of direct calls" begin
    ir = Effects.CC.IRCode()
    walk = Effects.Walk(
        ir,
        Effects.Value[],
        Bool[],
        Dict{Place.Type,Set{Place.Type}}(),
        Set{Module}(),
        Base.get_world_counter(),
    )
    result, argument = Core.SSAValue(1), Core.Argument(2)
    ir.stmts[1][:stmt] = Expr(:call, identity, argument)
    @test Effects.underlying(walk, result) === argument
    ir.stmts[1][:stmt] = Expr(:call, Core._apply_iterate, iterate, identity, argument)
    @test Effects.underlying(walk, result) === result
    ir.stmts[1][:stmt] = Expr(:call, Core.kwcall, (;), identity, argument)
    @test Effects.underlying(walk, result) === result
end

@testset "joint operands require direct iterator calls" begin
    ir = Effects.CC.IRCode()
    walk = Effects.Walk(
        ir,
        Effects.Value[],
        Bool[],
        Dict{Place.Type,Set{Place.Type}}(),
        Set{Module}(),
        Base.get_world_counter(),
    )
    result = Core.SSAValue(1)
    @test Effects.joint_operands(walk, result) === ()
    ir.stmts[1][:stmt] = Expr(:call, Core._apply_iterate, iterate, zip, ())
    @test Effects.joint_operands(walk, result) === ()
    ir.stmts[1][:stmt] = Expr(:call, zip)
    @test Effects.joint_operands(walk, result) == Any[]
    ir.stmts[1][:stmt] = Expr(:call, Iterators.product, 1:2)
    @test Effects.joint_operands(walk, result) == Any[1:2]
end

@testset "stateful reuses" begin
    @test isempty(reuse_shape(:reuse_partition_range))
    @test !isempty(reuse_shape(:reuse_partition_stateful))
    # Second start of one argument: `first` then loop, `first` inside loop (restarts each pass), zip with itself.
    @test reuse_shape(:reuse_first) == [(false, false, "itr", DEFINITE)]
    @test reuse_shape(:reuse_loop) == [(false, false, "itr", DEFINITE)]
    @test only(effects(:reuse_loop).stateful_reuses).repeats
    @test reuse_shape(:reuse_zip) == [(false, false, "itr", DEFINITE)]
    joint = only(effects(:reuse_zip).stateful_reuses)
    @test !joint.repeats && joint.earlier == joint.later
    # Caller consumes returned zip; load of same element on each pass can give same iterator.
    @test reuse_shape(:reuse_zip_returned) == [(false, false, "itr", DEFINITE)]
    # `isempty` of zip asks `isdone` of each part; part of any type can give `missing`.
    @test reuse_shape(:reuse_zip_empty) == [(false, false, "itr", POSSIBLE)]
    # Nested `zip(z, z)`: each operand starts at most twice per statement, so events grow with chain length only.
    @test reuse_shape(:reuse_zip_chain) == [(false, false, "itr", DEFINITE)]
    chain = only(
        typed for typed in UNITS.typed if typed.site.method.name == :reuse_zip_chain
    )
    walk = first(
        Effects.unit_walk(
            chain,
            Set{Module}(PACKAGE.modules),
            Corset.Interpreters.Interpreter(Base.get_world_counter()),
            Base.get_world_counter(),
        ),
    )
    @test sum(
        index -> length(Effects.iterator_events(walk, index)), 1:length(walk.ir.stmts)
    ) <= 64
    # Shared part type of nested `zip(z, z)` answers once: 40 levels stay fast.
    nested = foldl((type, _) -> Iterators.Zip{Tuple{type,type}}, 1:40; init=Vector{Int})
    @test Effects.done_missing(walk, nested) == DEFINITE
    # Struct whose field has open parameter type can hold stateful iterator.
    @test reuse_shape(:reuse_relay) == [(false, false, "relays[…]", DEFINITE)]
    # Package `first` of abstract type can iterate field: blind spot, no finding.
    @test any(spot -> spot.cause == Effects.SPECIALIZED_START, SPOTS)
    @test reuse_shape(:reuse_after_dispatched) == [(false, false, "counters[…]", DEFINITE)]
    @test reuse_shape(:reuse_mixed_dispatch) == [(false, false, "sources[…]", POSSIBLE)]
    @test reuse_shape(:reuse_isdone) == [(false, false, "drains[…]", DEFINITE)]
    @test Effects.missing_result(Missing) == DEFINITE &&
        Effects.missing_result(Union{Bool,Missing}) == POSSIBLE
    @test isnothing(Effects.missing_result(Bool)) &&
        isnothing(Effects.missing_result(Union{}))
    # Parameter inside field type: `iterate` body decides kind.
    @test any(spot -> spot.cause == Effects.NESTED_PARAMETER, SPOTS)
    # Field of open parameter is open; parameter inside field type is blind; wrapper of blind family is blind at any depth.
    Pass = Effects.Pass
    kinds = [
        CASES.Twin => Pass.open,
        CASES.Relay => Pass.open,
        CASES.Bag => Pass.blind,
        CASES.Bag{Int} => Pass.multi,
        CASES.Relay{<:Number} => Pass.multi,
    ]
    append!(
        kinds,
        [
            CASES.Relay{<:CASES.Bag} => Pass.blind,
            CASES.Relay{<:CASES.Relay{<:CASES.Bag}} => Pass.blind,
            Union{CASES.Bag,Vector{Int}} => Pass.blind,
        ],
    )
    # Bound that is other parameter resolves through it.
    push!(kinds, CASES.Chain => Pass.open)
    for (type, kind) in kinds
        @test Effects.pass_kind(type) == kind
    end
    # Shared bounds of 16 nested levels answer once: about 8 KB, against 88 MB without memo.
    deep = foldl((type, _) -> CASES.Duo{<:type,<:type}, 1:16; init=Vector{Int})
    warm_bytes(type::Type)::Int =
        (Effects.pass_kind(type); @allocated Effects.pass_kind(type))
    @test Effects.pass_kind(deep) == Pass.multi && warm_bytes(deep) < 1_000_000
    reload = only(effects(:reuse_reload).stateful_reuses)
    @test (reload.repeats, reload.confidence) == (true, POSSIBLE)
    # Element of outer loop starts twice in one pass.
    inner = only(effects(:reuse_inner).stateful_reuses)
    @test (inner.earlier_escapes, inner.later_escapes, inner.repeats, inner.confidence) ==
        (false, false, false, DEFINITE)
    # `isempty` on argument of any type: other `isempty` methods can serve it.
    @test reuse_shape(:reuse_isempty) == [(false, false, "itr", POSSIBLE)]
    # `typeassert` gives its operand: annotated return value and asserted argument are argument itself.
    @test reuse_shape(:reuse_asserted) == [(false, false, "itr", DEFINITE)]
    # Escape after start; start after escape to package function.
    @test reuse_shape(:reuse_return) == [(false, true, "itr", DEFINITE)]
    @test reuse_shape(:reuse_handed) == [(true, false, "itr", DEFINITE)]
    # Stored tuple holds iterator: start after escape of its holder.
    @test reuse_shape(:reuse_stored) == [(true, false, "itr", DEFINITE)]
    # Fresh iterator in returned tuple; union of stateful and multi-pass iterator. Neither has caller name.
    @test reuse_shape(:reuse_fresh) == [(false, true, nothing, DEFINITE)]
    @test reuse_shape(:reuse_mixed) == [(false, false, nothing, DEFINITE)]
    # Multi-pass type, unconsumed `zip`, tuple of fresh value, container built from iterator, threaded state, `popfirst!` write, separate branches, concrete package iterator, stateful kind
    # (`isdone` on `eachline` result, deliberate header skip), new object on each loop pass, `iterate` result, struct family, package `first`, declared field: none.
    kept = (
        :kept_vector,
        :kept_zip,
        :kept_zip_type,
        :kept_shared,
        :kept_collected,
        :kept_state,
        :kept_popped,
        :kept_branches,
        :kept_countdown,
        :kept_lines,
        :kept_peeled,
        :kept_destructured,
        :kept_nested,
    )
    for name in (
        kept...,
        :kept_protocol,
        :kept_family,
        :kept_dispatched,
        :kept_declared,
        :kept_pair,
        :kept_enumerated,
        :kept_marked,
    )
        @test isempty(reuse_shape(name))
    end
end

"""Memory writes of fixture method `name`."""
memory_writes(name::Symbol)::Set{Tuple{Place.Type,Bool,EffectKind.T,Confidence.T}} =
    Set(entry for entry in shape(effects(name).writes) if entry[3] == MEMORY)

@testset "exception table" begin
    @test shape(effects(:print_value).writes) ==
        [(parameter(2), true, EffectKind.io, DEFINITE)]
    @test shape(effects(:shout).writes) == [(
        Place.At(Root.Global(GlobalRef(Base, :stdout)), Step.Type[]),
        true,
        EffectKind.io,
        DEFINITE,
    )]
    @test shape(effects(:draw).writes) ==
        [(parameter(2), false, EffectKind.rng_argument, DEFINITE)]
    @test shape(effects(:draw_default).writes) ==
        [(ELSEWHERE, false, EffectKind.default_rng, DEFINITE)]
    @test (ELSEWHERE, false, EffectKind.default_rng, DEFINITE) in
        shape(effects(:draw_default).reads)
    @test shape(effects(:hold).writes) ==
        [(parameter(2), false, EffectKind.synchronization, DEFINITE)]
    @test (parameter(2), false, EffectKind.iteration, DEFINITE) in
        shape(effects(:take_next).reads)
    # Taking element writes stateful iterator or below.
    for name in (
        :take_next,
        :drain,
        :take_one,
        :zip_drain,
        :flatten_drain,
        :first_of_channel,
        :zip_empty,
        :zip_empty_items,
        :zip_collect_items,
    )
        @test memory_writes(name) == Set([(parameter(2), true, MEMORY, DEFINITE)])
    end
    # `isempty` of zip with `Stateful` takes element of each part, unless `Stateful` is done.
    @test memory_writes(:zip_maybe_empty) == Set([
        (parameter(2), true, MEMORY, POSSIBLE), (parameter(3), true, MEMORY, POSSIBLE)
    ])
    # Vector part of `zip` restarts unchanged: no write.
    @test !any(
        entry -> place_root(entry[1]) == Root.Parameter(3),
        memory_writes(:zip_empty_items) ∪ memory_writes(:zip_collect_items),
    )
end

@testset "aliases and globals" begin
    @test effects(:first_view).aliases == [parameter(2)] &&
        isempty(effects(:first_view).writes)
    @test shape(effects(:zero_view!).writes) == [(parameter(2), true, MEMORY, DEFINITE)]
    @test effects(:wrap).aliases == [parameter(2)] && isempty(effects(:wrap).writes)
    @test isempty(effects(:set_value!).aliases)
    @test shape(effects(:bump!).writes) ==
        [(global_place(:COUNTER), true, MEMORY, DEFINITE)]
    @test (global_place(:COUNTER), false, MEMORY, DEFINITE) in shape(effects(:bump!).reads)
    @test shape(effects(:set_total!).writes) ==
        [(global_place(:total), false, MEMORY, DEFINITE)]
    @test shape(effects(:read_total).reads) ==
        [(global_place(:total), false, MEMORY, DEFINITE)]
end

"""Root module `GPUToolbox` with lazy value holder and dictionary memo of GPUToolbox shape, under package UUID `uuid` or none."""
function toolbox_module(uuid::Union{Nothing,Base.UUID})::Module
    stand_in = ccall(:jl_new_module, Ref{Module}, (Any, Ptr{Cvoid}), :GPUToolbox, C_NULL)
    isnothing(uuid) || ccall(
        :jl_set_module_uuid, Cvoid, (Any, NTuple{2,UInt64}), stand_in, something(uuid)
    )
    Core.eval(stand_in, :(using Base))
    Core.eval(stand_in, :(mutable struct LazyInitialized{T}
        value::Union{Nothing,Some{T}}
    end))
    Core.eval(stand_in, :(mutable struct DictMemo{K,V}
        dict::Dict{K,V}
    end))
    return stand_in
end

"""Name of constant that `@memoize` expansion defines in caller module."""
const MEMO_GLOBAL = Symbol("##global_cache#1")

"""Module that holds `DictMemo` of `toolbox` under name of `@memoize` cache, and under written name `CACHE`."""
function memo_user(toolbox::Module)::Module
    user = Module(:MemoUser)
    for name in (MEMO_GLOBAL, :CACHE)
        Core.eval(user, :(const $name = $toolbox.DictMemo{Int,Int}(Dict{Int,Int}())))
    end
    return user
end

# Top level: test reads bindings in world of its task, so module built mid-call would have none.
const TOOLBOX, UNKNOWN_TOOLBOX = toolbox_module(something(Effects.GPUTOOLBOX.uuid)),
toolbox_module(nothing)
const MEMO_USER, UNKNOWN_USER = memo_user(TOOLBOX), memo_user(UNKNOWN_TOOLBOX)

@testset "memo caches" begin
    root = Root.Global(GlobalRef(MEMO_USER, MEMO_GLOBAL))
    # State of `@memoize` cache is holder and its field: lazy init. Cached value sits deeper.
    @test Effects.memo_state(Place.At(root, Step.Type[])) &&
        Effects.memo_state(Place.At(root, Step.Type[Step.Field(:dict)]))
    @test !Effects.memo_state(
        Place.At(root, Step.Type[Step.Field(:dict), Step.Element()])
    ) && !Effects.memo_state(Place.Deep(root))
    # Holder under written name is state code can change at will; holder type of other package is none.
    @test !Effects.memo_state(
        Place.At(Root.Global(GlobalRef(MEMO_USER, :CACHE)), Step.Type[])
    )
    @test !Effects.memo_state(
        Place.At(Root.Global(GlobalRef(UNKNOWN_USER, MEMO_GLOBAL)), Step.Type[])
    )
    @test Effects.lazy_holder(TOOLBOX.LazyInitialized{Int}) &&
        Effects.lazy_holder(TOOLBOX.DictMemo)
    @test !Effects.lazy_holder(UNKNOWN_TOOLBOX.LazyInitialized{Int})
    @test !Effects.lazy_holder(Some{Int}) && !Effects.lazy_holder(Union{Int,String})
end

@testset "read kinds" begin
    # `ScopedValue` read names `LEVEL`.
    @test shape(effects(:level).reads) ==
        [(global_place(:LEVEL), false, EffectKind.scoped_read, DEFINITE)]
    @test shape(effects(:task_state).reads) ==
        [(ELSEWHERE, false, EffectKind.task_local, DEFINITE)]
    @test shape(effects(:task_value).reads) ==
        [(ELSEWHERE, false, EffectKind.task_local, DEFINITE)]
    @test (parameter(2), false, EffectKind.iteration, DEFINITE) in
        shape(effects(:finished).reads)
    # `first` and `sum` start iteration of their operand.
    @test shape(effects(:first_of).reads) ==
        shape(effects(:total_of).reads) ==
        [(parameter(2), false, EffectKind.iteration, DEFINITE)]
    # Generic `isempty` may consume stateful iterator: start is `possible`.
    @test filter(
        entry -> entry[3] == EffectKind.iteration, shape(effects(:emptiness).reads)
    ) == [(parameter(2), false, EffectKind.iteration, POSSIBLE)]
    # Plain argument loads stay out of facts.
    @test isempty(effects(:set_value!).reads)
end

@testset "compiler effects and call facts" begin
    @test effects(:add).effect_free == PROVES &&
        isempty(effects(:add).writes) &&
        isempty(effects(:add).reads)
    @test !effects(:push_value!).effect_free && effects(:add).complete
    call = only(
        fact for fact in effects(:discard).calls if callee_name(fact.callee) == "length"
    )
    @test !call.used &&
        !call.throws &&
        call.terminates &&
        isempty(call.kinds) &&
        !call.stand_in &&
        !call.open_dispatch &&
        call.effect_free == PROVES
    @test only(
        fact for fact in effects(:discard_open).calls if fact.callee == Callee.Open()
    ).open_dispatch
    # Call without effect and without exact span goes to coverage line.
    unspanned(name::Symbol)::Bool = any(
        spot ->
            spot.cause == Effects.UNSPANNED_CALL &&
            within(spot.span, effects(name).site.span),
        SPOTS,
    )
    @test unspanned(:discard_finally)
    @test unspanned(:discard_computed)
    @test !unspanned(:discard)
    @test only(
        fact for fact in effects(:discard_size).calls if callee_name(fact.callee) == "size"
    ).effect_free == PROVES
    # Claim of callee voids proof of call.
    @test !only(
        fact for
        fact in effects(:claimed_caller!).calls if callee_name(fact.callee) == "run_claimed"
    ).effect_free
    push = only(
        fact for fact in effects(:push_value!).calls if callee_name(fact.callee) == "push!"
    )
    @test push.used && push.kinds == [MEMORY] && push.definite == [MEMORY]
    # Closure operand lends its writes to call that can call it.
    each = only(
        fact for
        fact in effects(:collect_into!).calls if callee_name(fact.callee) == "foreach"
    )
    @test each.kinds == [MEMORY] &&
        each.definite == [MEMORY] &&
        each.closure_kinds == [MEMORY] &&
        each.closure_definite == [MEMORY]
    @test isempty(push.closure_kinds)
    doubled = only(
        fact for fact in effects(:doubled_rest).calls if callee_name(fact.callee) == "map"
    )
    @test !isempty(doubled.kinds) && isempty(doubled.closure_kinds)
    @test (parameter(2), true, MEMORY, DEFINITE) in shape(effects(:sort_logged!).writes)
    @test (global_place(:CLOSURE_CALLS), true, MEMORY, DEFINITE) in
        shape(effects(:counted_sum).writes)
    # Named function operand lends no write: name tier follows closures only.
    @test !any(
        write -> write[1] == global_place(:CLOSURE_CALLS), shape(effects(:named_sum).writes)
    )
    @test (global_place(:CLOSURE_CALLS), true, MEMORY, DEFINITE) in
        shape(effects(:called_in_place).writes)
    @test (global_place(:tally_count), true, MEMORY, DEFINITE) in
        shape(effects(:tallied).writes)
    @test only(
        fact for fact in effects(:seen_once).calls if callee_name(fact.callee) == "filter"
    ).closure_definite == [MEMORY]
    # Block claim makes compiler trust it, so it proves nothing.
    @test !effects(:assumed_store!).effect_free
    @test any(fact -> fact.callee == Callee.Foreign(), effects(:zero_bytes!).calls)
    # Only `eltype` of `BoxRow` always throws.
    @test count(spot -> spot.cause == ALWAYS_THROWS, SPOTS) == 1
end

@testset "name-tier callee lookup" begin
    world = Base.get_world_counter()
    typed = first(
        unit for unit in UNITS.typed if unit.site.method.name == :store_then_fill!
    )
    walk = first(
        Effects.unit_walk(
            typed,
            Set{Module}(PACKAGE.modules),
            Corset.Interpreters.Interpreter(world),
            world,
        ),
    )
    plain = Expr(:call, QuoteNode(identity), 1)
    @test Effects.called_function(walk, plain) === identity
    matched = Effects.call_callee(walk, plain)
    unmatched = Effects.call_callee(walk, Expr(:call, QuoteNode(identity), 1, 2))
    @test matched == Callee.Methods([which(identity, (Int,))])
    # No method matches: call throws.
    @test unmatched == Callee.Methods(Method[])
    @test Effects.known_candidates(Effects.DispatchLookup.TooMany{Core.MethodMatch}()) ===
        ()
end

"""`method` with `calls` in place of its own call facts."""
with_call_facts(method::MethodEffects, calls::Vector{Facts.CallFact})::MethodEffects =
    MethodEffects(
        (
            name === :calls ? calls : getfield(method, name) for
            name in fieldnames(MethodEffects)
        )...,
    )

@testset "hidden-input callees at read cause" begin
    caller = first(found for found in FACTS.methods if !isempty(found.calls))
    cause = first(caller.calls).span
    none = EffectKind.T[]
    call_fact(callee::Callee.Type)::Facts.CallFact = Facts.CallFact(
        cause, callee, none, none, none, none, true, false, true, true, false, false
    )
    package_callees_of(callee::Callee.Type)::Vector{Method} =
        Corset.Rules.HiddenInput.package_callees(
            with_call_facts(caller, [call_fact(callee)]), cause, PACKAGE.modules
        )
    @test package_callees_of(Callee.Methods([caller.site.method])) == [caller.site.method]
    # Open callee can run code of any package.
    @test isempty(package_callees_of(Callee.Open()))
    # Callee in other package: caller cannot know its code.
    @test isempty(package_callees_of(Callee.Methods([which(sum, (Vector{Int},))])))
end

@testset "walk widens past round limit" begin
    world = Base.get_world_counter()
    typed = first(
        unit for unit in UNITS.typed if unit.site.method.name == :store_then_fill!
    )
    walk = first(
        Effects.unit_walk(
            typed,
            Set{Module}(PACKAGE.modules),
            Corset.Interpreters.Interpreter(world),
            world,
        ),
    )
    Effects.walk_values!(walk, 1)
    # Widened value holds every root as root and `Deep`; next round settles.
    @test all(
        value ->
            value.fresh &&
            Place.Deep(Root.Parameter(2)) in value.places &&
            Place.Deep(Root.Parameter(3)) in value.inner,
        walk.values,
    )
    @test all(stored -> Place.Deep(Root.Parameter(3)) in stored, values(walk.stored))
end

"""Globals for `current_objects`: constant cell, non-constant binding that holds it, unassigned binding."""
module ObjectCases
const HELD = Ref(1)
held_now::Base.RefValue{Int} = HELD
global unset::Int
end

"""Place of `ObjectCases` global `name` with `steps`."""
object_place(name::Symbol, steps::Step.Type...)::Place.Type =
    Place.At(Root.Global(GlobalRef(ObjectCases, name)), Step.Type[steps...])

@testset "place helpers" begin
    # Constant root settles path until mutable holder; non-constant root never does.
    @test current_objects(object_place(:HELD), false) ==
        (path=Any[ObjectCases.HELD], settled=true)
    @test current_objects(object_place(:HELD, Step.Element()), false) ==
        (path=Any[ObjectCases.HELD, 1], settled=false)
    @test current_objects(object_place(:held_now), false) ==
        (path=Any[ObjectCases.HELD], settled=false)
    # Write to non-constant binding itself can rebind it.
    @test isnothing(current_objects(object_place(:held_now), true)) &&
        !isnothing(current_objects(object_place(:HELD), true))
    @test isnothing(current_objects(object_place(:unset), false)) &&
        isnothing(current_objects(object_place(:HELD, Step.Field(:missing)), false))
    @test isnothing(
        current_objects(Place.Deep(Root.Global(GlobalRef(ObjectCases, :HELD))), false)
    )
    @test isnothing(current_objects(Place.At(Root.Parameter(2), Step.Type[]), false))
    @test isnothing(
        current_objects(Place.At(Root.Elsewhere(), Step.Type[Step.Element()]), false)
    )
    # Moshi variants are immutable, so table hits compare by `===`; call `==` directly.
    @test Step.Position(1) == Step.Position(1) && Step.Position(1) != Step.Position(2)
    @test Place.Deep(Root.Parameter(2)) == Place.Deep(Root.Parameter(2)) &&
        Place.Deep(Root.Parameter(2)) != Place.Deep(Root.Parameter(3))
    @test hash(Effects.NO_VALUE) ==
        hash(Effects.Value(Set{Place.Type}(), Set{Place.Type}(), false, false))
    @test_throws ArgumentError Facts.NO_STEPS.steps
    counter = GlobalRef(CASES, :COUNTER)
    @test root_global(Place.Deep(Root.Global(counter))) == counter &&
        isnothing(root_global(parameter(2)))
    @test step_child((1, 2), Step.Position(2)) == Some{Any}(2) &&
        isnothing(step_child((1, 2), Step.Position(3)))
    @test step_child((a=1,), Step.Field(:a)) == Some{Any}(1) &&
        isnothing(step_child((a=1,), Step.Field(:b))) &&
        isnothing(step_child([1], Step.Element()))
    @test step_child(Ref(2), Step.Element()) == Some{Any}(2) &&
        isnothing(step_child(Ref{Vector{Int}}(), Step.Element()))
    method = only(methods(CASES.set_inner!))
    @test place_text(
        method, parameter(2, Step.Field(:box), Step.Element(), Step.Position(1))
    ) == "holder.box[…][1]"
    @test place_text(method, Place.Deep(Root.Global(counter))) ==
        "NameCases.COUNTER or below"
    @test place_text(method, ELSEWHERE) == "global state"
    @test place_text(
        only(methods(CASES.make_callback(Int[]))), Place.At(Root.Parameter(1), Step.Type[])
    ) == "closure"
end

"""Method whose subject follows callable argument, as `lock(f, l)`."""
subject_after_callable(f::Function, gate::Vector{Int})::Nothing = nothing
"""Method whose arguments are all callable."""
only_callables(f::Function, type::Type)::Nothing = nothing

@testset "result and name facts" begin
    @test effects(:add).new_result && !effects(:add).name_writes
    # Argument, value below argument, value that holds argument, and `nothing` give no new value.
    @test !any(
        name -> effects(name).new_result, (:returned_point, :first_view, :wrap, :discard)
    )
    @test effects(:bump!).name_writes && effects(:set_value!).name_writes
    # `!` alone negates, and constructor without operands builds fresh object: neither writes.
    @test isempty(effects(:kept_some).writes) && isempty(effects(:buffered).writes)
    # Callers trust `iterate` to write stateful iterator only: methods on package iterators may not write.
    @test !any(
        method -> method.name_writes,
        (method for method in FACTS.methods if method.site.method.name === :iterate),
    )
    # Subject is first argument not declared callable.
    @test subject_position(only(methods(subject_after_callable))) == 2
    @test isnothing(subject_position(only(methods(only_callables))))
end

@testset "plain tuple points nowhere" begin
    # Name tier once kept own copy of `referent`: abstract tuple of plain elements counted as pointing.
    @test !Effects.referent(Tuple{Vararg{Int}}) &&
        !Effects.referent(Tuple{Symbol,Vararg{Union{Int,Float64}}})
    @test Effects.referent(Tuple{Vararg{Vector{Int}}}) &&
        Effects.referent(Tuple{Int,Vararg})
end

@testset "vararg tuple position type" begin
    # `fieldcount` throws on `Vararg` tuple: DataFrames check crashed in name tier.
    @test Effects.step_type(Tuple{Vararg{IOBuffer}}, Step.Position(3)) == IOBuffer
    @test Effects.step_type(Tuple{Int,Vararg{IOBuffer}}, Step.Position(1)) == Int
    @test Effects.step_type(Tuple{Int}, Step.Position(2)) == Any
end

@testset "RNG type facts" begin
    # Argument takes every RNG only when its type covers `AbstractRNG`; untyped and missing arguments count for none.
    draws(
        rng::Random.AbstractRNG,
        maybe::Union{Nothing,Random.AbstractRNG},
        seeded::Xoshiro,
        untyped,
    ) = nothing
    method = only(methods(draws))
    @test Facts.takes_every_rng(method, 1) && Facts.takes_every_rng(method, 2)
    @test !any(position -> Facts.takes_every_rng(method, position), 3:5)
    @test Facts.default_rng_type(Random.default_rng) === typeof(Random.default_rng())
    @test isnothing(Facts.default_rng_type(rand))
    # Type variable takes RNG by its bound, which can be type variable too; `Any` counts for none.
    bounded(
        count::Int, rng::S, other::T, untyped
    ) where {R<:Random.AbstractRNG,S<:R,T<:Integer} = nothing
    @test Facts.rng_positions(only(methods(bounded))) == [2]
end

@testset "unit record round trip" begin
    lookup = Effects.MethodLookup(Base.get_world_counter(), Corset.Cache.Roots())
    owned = Corset.Cache.Owned(
        Set(typed.site.file.path for typed in UNITS.typed), realpath(CASE)
    )
    @test length(RECORDS) == length(UNITS.typed)
    for (typed, record) in zip(UNITS.typed, RECORDS)
        isnothing(record) && continue
        # Spans of every record lie in lines of its method, so entry of region scope keeps record.
        frame = Corset.Cache.Frame(
            typed.site.file.path, something(Corset.Inference.region(typed.site))
        )
        bytes = record_bytes(record, frame, owned).bytes
        loaded = something(unit_record!(bytes, lookup, frame))
        @test record_bytes(loaded, frame, owned).bytes == bytes
        @test [fact.callee for (_, fact) in loaded.calls.facts] == [fact.callee for (_, fact) in record.calls.facts]
        # Method lines that start later move every span with them.
        moved = Corset.Cache.Frame(frame.path, frame.bytes .+ 7)
        shifted = something(unit_record!(bytes, lookup, moved))
        @test record_bytes(shifted, moved, owned).bytes == bytes
        @test [span.first_byte for ((_, span), _) in shifted.calls.facts] == [span.first_byte + 7 for ((_, span), _) in record.calls.facts]
    end
    file = first(UNITS.typed).site.file
    frame = Corset.Cache.Frame(file.path, 1:ncodeunits(file.text))
    @test isnothing(unit_record!(record_bytes(nothing, frame, owned).bytes, lookup, frame))
    position = findfirst(
        record -> !isnothing(record) && !isempty(record.calls.facts), RECORDS
    )
    record = something(RECORDS[position])
    @test_throws ArgumentError unit_record!(UInt8[], lookup, frame)
    # Record with span outside frame stays out of entry.
    @test isa_variant(
        record_bytes(
            record, Corset.Cache.Frame(UNITS.typed[position].site.file.path, 1:0), owned
        ),
        Corset.Cache.Framed.Outside,
    )
    # Decode on threads gives each stored unit record of serial decode, in unit order.
    frames = [
        Corset.Cache.Frame(
            typed.site.file.path, something(Corset.Inference.region(typed.site))
        ) for typed in UNITS.typed
    ]
    stored = [
        Corset.Inference.StoredUnit(
            typed.site,
            typed.signature,
            record_bytes(record, frame, owned).bytes,
            frame,
            position,
        ) for
        (position, (typed, record, frame)) in enumerate(zip(UNITS.typed, RECORDS, frames))
    ]
    first_typed = first(UNITS.typed)
    pushfirst!(
        stored,
        Corset.Inference.StoredUnit(
            first_typed.site,
            first_typed.signature,
            record_bytes(nothing, first(frames), owned).bytes,
            first(frames),
            0,
        ),
    )
    again(
        kept::Union{Nothing,Effects.UnitEffects}, unit::Corset.Inference.StoredUnit
    )::Vector{UInt8} = record_bytes(kept, unit.frame, owned).bytes
    @test [
        again(kept, unit) for (kept, unit) in zip(
            Effects.stored_records(stored, Base.get_world_counter(), Corset.Cache.Roots()),
            stored,
        )
    ] == [unit.effects for unit in stored]
    @test isempty(
        Effects.stored_records(
            Corset.Inference.StoredUnit[], Base.get_world_counter(), Corset.Cache.Roots()
        ),
    )
end

"""State of fixture argument `argument` that writes change."""
function state(argument::Any)::Any
    argument isa CASES.Box && return argument.value
    argument isa CASES.Holder && return argument.box.value
    argument isa CASES.Crate && return argument.holder.box.value
    argument isa CASES.Lazy && return getfield(argument, :filled)
    if argument isa CASES.Link
        next = argument.next
        return (argument.value, isnothing(next) ? nothing : state(next))
    end
    argument isa Vector{CASES.Box} && return [box.value for box in argument]
    return argument isa Dict{Symbol,CASES.Box} ?
           Dict(key => box.value for (key, box) in argument) : argument
end

"""Whether fixture method `name` has write fact rooted at parameter `position`."""
writes_parameter(name::Symbol, position::Int)::Bool = any(
    access -> place_root(access.place) == Root.Parameter(position), effects(name).writes
)

@testset "soundness on fixtures that follow convention" begin
    vectors, numbers = Data.Vectors(Data.Integers(-9, 9); min_size=2, max_size=6),
    Data.Integers(-9, 9)
    @check max_examples = 40 db = false function observed_writes_have_facts(
        items=vectors, number=numbers, pick=Data.Booleans()
    )
        cases = (
            :set_value! => (CASES.Box(0), number),
            :set_inner! => (CASES.Holder(CASES.Box(0)), number),
            :set_either! => (CASES.Box(1), CASES.Box(1), pick),
            :push_value! => (copy(items), number),
            :map_into! => (copy(items), copy(items)),
            :shuffle_with! => (Xoshiro(number), copy(items)),
            :call_setter! => (CASES.Box(number),),
            :zero_view! => (copy(items),),
            :collect_into! => (Int[], copy(items)),
            :first_of => (copy(items),),
            :total_of => (copy(items),),
            :wrap => (CASES.Box(number),),
            :call_callback! => (copy(items),),
            :forward_keyword! => (copy(items),),
            :assumed_store! => (copy(items),),
            :store_then_fill! => ([copy(items)], copy(items)),
            :register! => (Function[], copy(items)),
            :assumed_foreach! => (Int[], copy(items)),
            :claimed_caller! => (copy(items),),
            :keyword_caller! => (copy(items),),
            :fill_wrapped! => (copy(items),),
            :push_all! => (copy(items), copy(items)),
            :collect_local! => (Int[], copy(items)),
            :zero_all! => (CASES.Box.(items),),
            :zero_copied! => (CASES.Box.(items),),
            :grow_copy => (copy(items),),
            :zero_lookup! => (Dict(:a => CASES.Box(number)),),
            :group! => (Dict(:a => copy(items)), :a, number),
            :put_chain => (CASES.Box(0),),
            :put_swapped => (copy(items), number),
            :move_to! => (copy(items), copy(items)),
            :put_crated => (CASES.Crate(CASES.Holder(CASES.Box(0))),),
            :sweep_by => (CASES.Sweeper(pick ? CASES.Full() : CASES.Gentle()), copy(items)),
            :pop_even => (copy(items), 2),
            :put_both => (CASES.Box(1), CASES.Box(1)),
            :put_wrapped => (CASES.Box(0),),
            :zero_links => (CASES.Link(number, CASES.Link(1, nothing)),),
            :lazy_cache => (CASES.Lazy(number, nothing),),
        )
        return all(cases) do (name, arguments)
            before = map(state ∘ deepcopy, arguments)
            getfield(CASES, name)(arguments...)
            changed = [
                index for index in eachindex(arguments) if
                !isequal(before[index], state(arguments[index]))
            ]
            all(index -> writes_parameter(name, index + 1), changed)
        end
    end
end
