# Summary cache: library summaries and method store records give facts of cold run (`engine.md`, Solve and cache).

using Test: @test, @testset, @test_throws
using Corset: Corset
using Corset.Cache: Cache, serialized, deserialized
using Corset.Facts: Facts, MethodEffects, Callee, BlindSpot, known_methods
using Corset.Inference:
    Inference,
    infer_package,
    StoreRequest,
    saved_store!,
    stored_keys,
    unit_summary!,
    effects_record!,
    entry_key,
    edge_instance
using Corset.Effects.Summaries:
    Summaries,
    MethodVerdict,
    UnitVerdict,
    Library,
    LibraryEntry,
    Summary,
    Run,
    Variant,
    Closure,
    start_run,
    solve!,
    dispatch,
    known_candidates,
    root_summary!,
    same,
    cached_effects,
    library_entries!,
    unshared!,
    closure_key!,
    variant_key!,
    instance_key!,
    instance_node,
    record_text!,
    stored_value!,
    type_text!,
    inferred!,
    record_bytes,
    unit_record!,
    structure_text!,
    held_summary,
    solved_run,
    unit_verdict!,
    unit_verdicts!,
    MethodLookup,
    loaded_callee!,
    WORK_LIMIT
using EvilArrays: EvilArray
using Moshi.Data: isa_variant
using Moshi.Match: @match
using Random: RandomDevice

const CASE = joinpath(@__DIR__, "effects", "EffectsCases")

"""Fixture module, files and package facts of `EffectsCases`, loaded with case on load path."""
function case_package()::Tuple{Module,Vector{Facts.SyntaxFile},Facts.PackageFacts}
    sources = Corset.Discovery.discover(CASE; environment=nothing)
    push!(LOAD_PATH, CASE)
    loaded = try
        Corset.Package.load(sources)
    finally
        pop!(LOAD_PATH)
    end
    return first(loaded.facts.modules), loaded.sources.files, loaded.facts
end

const CASES, FILES, PACKAGE = case_package()

"""Units and runtime for inference that needs records. Empty `saved` bytes start a fresh store."""
function inferred(
    saved::AbstractVector{UInt8}
)::Tuple{Inference.Units,Inference.StoreRuntime}
    _, _, units, runtime = infer_package(
        PACKAGE, FILES, StoreRequest(saved, true, realpath(CASE)), nothing
    )
    return units, something(runtime)
end

"""Saved method store `saved` where file input of each method in `methods` changed: their units infer again."""
function moved(saved::Vector{UInt8}, methods::AbstractVector{Method})::Vector{UInt8}
    loaded = Inference.store_runtime(Inference.store_context(RUNTIME), saved)
    foreach(
        method -> Inference.set_method_file!(loaded, Inference.method_id(method), "moved"),
        methods,
    )
    io = IOBuffer()
    Inference.Salsa.save(io, loaded; version=Inference.STORE_VERSION)
    return take!(io)
end

"""Stored verdicts of inference run that infers every unit: none."""
const NONE_STORED = Union{Nothing,UnitVerdict}[]

"""Index and names of differing fields (`:nothing` when one is `nothing`) of each verdict pair whose text differs."""
function mismatches(
    left::Vector{Union{Nothing,UnitVerdict}}, right::Vector{Union{Nothing,UnitVerdict}}
)::Vector{Tuple{Int,Vector{Symbol}}}
    differing(x::UnitVerdict, y::UnitVerdict)::Vector{Symbol} = [
        name for name in fieldnames(UnitVerdict) if
        repr(getfield(x, name)) != repr(getfield(y, name))
    ]
    differing(x::Any, y::Any)::Vector{Symbol} = [:nothing]
    return [
        (index, differing(x, y)) for
        (index, (x, y)) in enumerate(zip(left, right)) if repr(x) != repr(y)
    ]
end

const UNITS, RUNTIME = inferred(UInt8[])
const FACTS, SPOTS, RECORDS, LIBRARY = cached_effects(
    PACKAGE, UNITS, NONE_STORED, nothing, Library()
)

"""`effects` stage run of every unit without library cache: name tier records with engine verdicts."""
const RUN = Corset.Effects.effects_facts(PACKAGE, UNITS, nothing, Library())

"""Text of verdict of each method, method in place of site: runs that agree give same text."""
fact_text(facts::AbstractVector{MethodVerdict})::Vector{String} = [
    repr(
        Any[
            found.site.method;
            [getfield(found, name) for name in fieldnames(MethodVerdict)[2:end]]
        ],
    ) for found in facts
]

"""Text of `effects` stage facts of each method, method in place of site: runs that agree give same text."""
fact_text(facts::Facts.EffectsFacts)::Vector{String} = [
    repr(
        Any[
            found.site.method;
            [getfield(found, name) for name in fieldnames(MethodEffects)[2:end]]
        ],
    ) for found in facts.methods
]

"""`data` after round trip through bytes, as disk cache keeps it."""
function reread(data::T) where {T}
    deserialized(T, IOBuffer(serialized(data)), nothing, Corset.Cache.Roots())
end

"""Whether call fact names intrinsic function as `callee`."""
intrinsic_callee(callee::Callee.Type)::Bool = @match callee begin
    Callee.Builtin(builtin) => builtin isa Core.IntrinsicFunction
    _ => false
end

"""Instance of method of `f` on argument `types`."""
instance_of(f::Any, types::Type...)::Core.MethodInstance =
    only(known_candidates(dispatch(Any[typeof(f), types...], Base.get_world_counter(), 1)))

"""Run with library cache `library` for package `modules`, solved from instance of `f` on `types`, and its root."""
function solved(
    library::Library, modules::Vector{Module}, f::Any, types::Type...
)::Tuple{Run,Variant}
    run = start_run(nothing, modules, library)
    root = (instance_of(f, types...), Pair{Int,Any}[])
    solve!(run, [root])
    return run, root
end

relay_add(x::Int)::Int = CASES.add(x, 1)
relay_twice(x::Int)::Int = relay_add(x) + relay_add(x)

"""New package UUID: test sets reseed default random generator, so it would repeat UUID of earlier test set."""
fresh_uuid()::Base.UUID = Base.UUID(rand(RandomDevice(), UInt128))

"""Closure key state without rejected instances."""
fresh()::Closure = Closure(Base.IdSet{Core.MethodInstance}())

"""Calls whose native edges show each record form of Julia 1.13 (`record_text!`)."""
module Forms
single_target(x::Int) = x + 1
single(x::Int) = single_target(x)
several_target(x::Int) = 1
several_target(x::Int8) = 2
several_target(x::Int16) = 3
several(x::Signed) = several_target(x)
covering_target(x::Int) = 1
covering_target(x::Signed) = 2
covering(x::Signed) = covering_target(x)
many_target(x::Int) = 1
many_target(x::Int8) = 2
many_target(x::Int16) = 3
many_target(x::Int32) = 4
many(x::Signed) = many_target(x)
invoked_target(x::Any) = x
invoked(x::Int) = invoke(invoked_target, Tuple{Any}, x)
global counter::Int = 0
bound() = getglobal(Forms, :counter)
# Serializer calls package `write` of enum value, which throws here.
@enum Mode plain fancy
Base.write(::IO, ::Mode) = error("`Mode` has no byte form")
end

"""Native edges of `f` on `types` that `run` infers, and text of each record (`record_text!`)."""
function record_texts(run::Run, f::Any, types::Type...)::Tuple{Vector{Any},Vector{String}}
    instance = instance_of(f, types...)
    inferred!(run, instance)
    edges, texts, position = collect(Any, run.cache.edges[instance]), String[], 1
    while position <= length(edges)
        text, position = something(record_text!(run, edges, position, Module[], Any[]))
        push!(texts, text)
    end
    return edges, texts
end

"""Write package `name` with `uuid`, `source` and project `sections` under `parent`; load it with `roots` on load path."""
function load_package(
    parent::String,
    name::String,
    uuid::Base.UUID,
    source::String,
    sections::String,
    roots::Vector{String},
)::Tuple{Module,String}
    root = joinpath(parent, name)
    mkpath(joinpath(root, "src"))
    write(joinpath(root, "Project.toml"), "name = \"$name\"\nuuid = \"$uuid\"\n$sections")
    write(joinpath(root, "src", "$name.jl"), source)
    append!(LOAD_PATH, [roots; root])
    try
        return Base.require(Base.PkgId(uuid, name)), root
    finally
        filter!(path -> path != root && !(path in roots), LOAD_PATH)
    end
end

const LIB_SOURCE = """
module Lib
target(x::Signed) = 1
call(x::Int8) = target(x)
wide(x::Int) = 1
wide(x::Int8) = 2
wide(x::Int16) = 3
call_wide(x::Vector{Signed}) = wide(x[1])
ping(n::Int) = n <= 0 ? 0 : pong(n - 1)
pong(n::Int) = n <= 0 ? 1 : ping(n - 1)
unused(x::Int) = x + 1
mismatch(x::String) = x
missing_call(x::Vector{Int}) = (push!(x, 1); mismatch(x))
end
"""

const PIRATE_SOURCE = """
module Pirate
using Lib: Lib
Lib.target(x::Int8) = 2
Lib.wide(x::Int32) = 4
end
"""

"""Infer `f` on argument `types` with Corset interpreter, so Corset code cache holds result: `precompile` fills native cache."""
corset_precompile(f::Any, types::Type...)::Core.CodeInstance = Base.Compiler.typeinf_ext(
    Corset.Interpreters.Interpreter(Base.get_world_counter()),
    instance_of(f, types...),
    Base.Compiler.SOURCE_MODE_NOT_REQUIRED,
)

"""Library cache entries of solve of `f` on `types` with empty cache, after round trip through bytes."""
library_of(f::Any, types::Type...)::Library =
    reread(library_entries!(first(solved(Library(), Module[], f, types...))))

"""Whether solve of `f` on `types` with `library` takes summary of its root from library cache."""
function root_hit(library::Library, f::Any, types::Type...)::Bool
    run, root = solved(library, Module[], f, types...)
    key = variant_key!(run, fresh(), root)
    return !isnothing(key) && something(key) in run.cache.hits
end

@testset "summary cache" begin
    @testset "edge forms" begin
        run = start_run(nothing, Module[], Library())
        edges, texts = record_texts(run, Forms.single, Int)
        @test only(edges) isa Core.CodeInstance && startswith(only(texts), "call instance ")
        # Lookup without covering match marks call type with method table, then lists matches with negative count.
        edges, texts = record_texts(run, Forms.several, Signed)
        @test any(edge -> edge === Core.methodtable, edges) &&
            sort!(first.(split.(texts))) == ["lookup", "table"] &&
            any(startswith("lookup -3 "), texts)
        edges, texts = record_texts(run, Forms.covering, Signed)
        @test any(startswith("lookup 2 "), texts)
        # Too many matches leave no record.
        @test isempty(first(record_texts(run, Forms.many, Signed)))
        edges, texts = record_texts(run, Forms.invoked, Int)
        @test first(edges) isa Type && startswith(only(texts), "instance ")
        edges, texts = record_texts(run, Forms.bound)
        @test only(edges) isa Core.Binding &&
            only(texts) == "binding $(join(fullname(Forms), '.')) counter"
        method = which(Forms.single_target, (Int,))
        @test startswith(
            first(something(record_text!(run, Any[method], 1, Module[], Any[]))),
            "call method ",
        )
        # Other form, or call type without target, has no text.
        @test isnothing(record_text!(run, Any[:other], 1, Module[], Any[])) &&
            isnothing(record_text!(run, Any[Int], 1, Module[], Any[]))
    end

    @testset "type texts" begin
        run = start_run(nothing, Module[], Library())
        text(type::Any)::String = first(type_text!(run, type))
        first_variable, second_variable, inner = TypeVar(:T), TypeVar(:S), TypeVar(:T)
        # Renamed variable gives same text; variable counts by binding depth, so inner variable shadows outer one.
        @test text(UnionAll(first_variable, Tuple{first_variable,first_variable})) ==
            text(UnionAll(second_variable, Tuple{second_variable,second_variable}))
        @test text(UnionAll(first_variable, Tuple{first_variable,Int})) !=
            text(UnionAll(first_variable, Tuple{Int,first_variable}))
        @test text(
            UnionAll(first_variable, UnionAll(inner, Tuple{first_variable,inner}))
        ) != text(UnionAll(first_variable, UnionAll(inner, Tuple{inner,first_variable})))
        # Free variable counts by name and bounds.
        @test text(first_variable) == text(TypeVar(:T)) != text(TypeVar(:T, Integer))
        # Depth counts from innermost variable, also in offset bound stack.
        @test structure_text!(
                run, first_variable, EvilArray(TypeVar[first_variable, inner]), Module[]
            ) ==
            structure_text!(
                run, first_variable, TypeVar[first_variable, inner], Module[]
            ) ==
            "bound 1"
        values = Any[
            Val{1},
            Val{Int32(1)},
            Val{1.0},
            Val{true},
            Val{:a},
            Val{(:a, 1)},
            Val{(:a, 2)},
            Val{Forms.plain},
            Val{Forms.fancy},
            Union{},
            Nothing,
            Union{Int,String},
            Union{Int,Symbol},
            Tuple{Vararg{Int}},
            NTuple{2,Int},
            Val{Base.Iterators},
            Val{Base},
        ]
        @test allunique(map(text, values))
        # Text holds content alone: other run agrees.
        @test map(text, values) == [
            first(type_text!(start_run(nothing, Module[], Library()), type)) for
            type in values
        ]
        # Type names root modules: module parameter, name and parameters.
        @test Set(
            last(
                type_text!(
                    run, Tuple{typeof(Forms.single),Val{Base.Iterators},Core.SimpleVector}
                ),
            ),
        ) == Set([Main, Base, Core])
    end

    @testset "closure keys" begin
        mktempdir(@__DIR__; prefix=".jl_") do scratch
            lib, _ = load_package(scratch, "Lib", fresh_uuid(), LIB_SOURCE, "", String[])
            corset_precompile(lib.ping, Int)
            run = start_run(nothing, Module[], Library())
            ping, pong = instance_of(lib.ping, Int), instance_of(lib.pong, Int)
            # Mutual recursion gives one component: either walk order gives same keys.
            @test any(
                edge -> edge_instance(edge) === pong, instance_node(run, ping).edges
            ) && any(edge -> edge_instance(edge) === ping, instance_node(run, pong).edges)
            forward, backward = fresh(), fresh()
            keys_forward = [
                closure_key!(run, forward, ping), closure_key!(run, forward, pong)
            ]
            keys_backward = reverse([
                closure_key!(run, backward, pong), closure_key!(run, backward, ping)
            ])
            @test keys_forward == keys_backward &&
                allunique(keys_forward) &&
                !any(isnothing, keys_forward)
            @test closure_key!(start_run(nothing, Module[], Library()), fresh(), ping) ==
                first(keys_forward)
            # Rejected member, package code, or `Main` code has no key.
            @test isnothing(
                closure_key!(run, Closure(Base.IdSet{Core.MethodInstance}([pong])), ping)
            )
            @test isnothing(
                closure_key!(start_run(nothing, [lib], Library()), fresh(), ping)
            )
            # Caller of callee without key has no key either.
            corset_precompile(lib.call, Int8)
            called = instance_of(lib.call, Int8)
            @test !isnothing(closure_key!(run, fresh(), called)) && isnothing(
                closure_key!(
                    run,
                    Closure(
                        Base.IdSet{Core.MethodInstance}([instance_of(lib.target, Int8)])
                    ),
                    called,
                ),
            )
            corset_precompile(relay_add, Int)
            @test isnothing(closure_key!(run, fresh(), instance_of(relay_add, Int)))
            # Instance without node has no key until run infers it; then run edges give key.
            unused = instance_of(lib.unused, Int)
            @test isnothing(instance_node(run, unused)) &&
                isnothing(closure_key!(run, fresh(), unused))
            @test inferred!(run, unused) isa Tuple &&
                instance_node(run, unused) === unused &&
                !isnothing(closure_key!(run, fresh(), unused))
            # Body that calls outside native edges cannot share: call without method dispatches nowhere.
            missing_run, missing_root = solved(
                Library(), Module[], lib.missing_call, Vector{Int}
            )
            called, called_root = solved(Library(), Module[], lib.ping, Int)
            @test missing_root in unshared!(missing_run, fresh()) &&
                !(called_root in unshared!(called, fresh()))
        end
        # Compiler of system image is own root module without package directory: Julia version covers it, as Base.
        corset_precompile(Base.Compiler.widenconst, Core.Const)
        @test !isnothing(
            closure_key!(
                start_run(nothing, Module[], Library()),
                fresh(),
                instance_of(Base.Compiler.widenconst, Core.Const),
            ),
        )
        # Other process with other loaded packages gives same key.
        corset_precompile(push!, Vector{Int}, Int)
        here = closure_key!(
            start_run(nothing, Module[], Library()),
            fresh(),
            instance_of(push!, Vector{Int}, Int),
        )
        code = "using Corset: Corset; using Corset.Effects.Summaries: Summaries; instance = Base.method_instance(push!, Tuple{Vector{Int}, Int}); Base.Compiler.typeinf_ext(Corset.Interpreters.Interpreter(Base.get_world_counter()), instance, Base.Compiler.SOURCE_MODE_NOT_REQUIRED); print(Summaries.closure_key!(Summaries.start_run(nothing, Module[], Summaries.Library()), Summaries.Closure(Base.IdSet{Core.MethodInstance}()), instance))"
        @test !isnothing(here) &&
            readchomp(
            `$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) -e $code`,
        ) == here
    end

    @testset "library entries" begin
        cold, root = solved(Library(), Module[], push!, Vector{Int}, Int)
        entries = reread(library_entries!(cold))
        key = something(variant_key!(cold, fresh(), root))
        @test haskey(entries.entries, key) &&
            instance_key!(cold, first(root)) in entries.instances
        # Hit needs no body: walk stops at it, and run finds no new entry.
        warm, _ = solved(entries, Module[], push!, Vector{Int}, Int)
        @test key in warm.cache.hits &&
            isempty(warm.codes) &&
            isempty(warm.bodies) &&
            same(root_summary!(warm, root), root_summary!(cold, root))
        @test isempty(library_entries!(warm))
        # Summary with callback record stays out.
        corset_precompile(CASES.call_setter!, CASES.Setter, Int)
        setter, setter_root = solved(
            Library(), Module[], CASES.call_setter!, CASES.Setter, Int
        )
        setter_key = variant_key!(setter, fresh(), setter_root)
        @test !isempty(held_summary(setter.slots, setter_root).callbacks) &&
            !isnothing(setter_key) &&
            !haskey(library_entries!(setter).entries, something(setter_key))
        # Caller of package method stays out, though its own signature names no package type.
        relay, relay_root = solved(Library(), [CASES], relay_twice, Int)
        @test relay_root in unshared!(relay, fresh())
        # Variant with package module as constant stays out.
        named, _ = solved(Library(), [CASES], CASES.read_module)
        moduled = [
            variant for variant in keys(named.slots) if
            any(constant -> last(constant) === CASES, last(variant))
        ]
        @test !isempty(moduled) && issubset(moduled, unshared!(named, fresh()))
        # Entry holds throw helper verdicts its closure read, and hits only while each holds.
        instance = first(root)
        for (verdict, hit) in [(true, true), (false, false)]
            bytes = serialized(LibraryEntry(Set([1]), Pair{Any,Bool}[error => verdict]))
            run = start_run(
                nothing,
                Module[],
                Library(Dict("entry" => Cache.Stamped("instance", bytes, 0.0))),
            )
            @test (stored_value!(run, Set{Int}, "entry", instance) == Set([1])) == hit &&
                ("entry" in run.cache.hits) == hit
        end
    end

    @testset "empty stored parameters skip body scan" begin
        corset_precompile(push!, Vector{Int}, Int)
        instance = instance_of(push!, Vector{Int}, Int)
        cold = start_run(nothing, Module[])
        key = something(
            Summaries.instance_entry_key!(cold, cold.cache.closure, "parameters", instance)
        )
        listing = instance_key!(cold, instance)
        bytes = serialized(LibraryEntry(Set{Int}(), Pair{Any,Bool}[]))
        entry = Cache.Stamped(listing, bytes, 0.0)

        hit = start_run(nothing, Module[], Library(Dict(key => entry)))
        parameters = Summaries.variant_parameters!(hit, instance)
        @test isempty(parameters)
        @test key in hit.cache.hits
        @test !haskey(hit.bodies, instance)

        push!(parameters, 2)
        another = start_run(nothing, Module[], hit.cache.library)
        @test isempty(Summaries.variant_parameters!(another, instance))
        @test key in another.cache.hits

        miss = start_run(nothing, Module[], Library(Dict("other" => entry)))
        @test Summaries.listed!(miss, instance)
        ir = Summaries.CC.IRCode()
        operands = Summaries.Operand.Type[
            Summaries.Operand.Value(Core.Argument(2)),
            Summaries.Operand.Value(QuoteNode(:field)),
        ]
        outcome = Summaries.Outcome.Builtin(Core.getfield, operands)
        miss.bodies[instance] = Summaries.Body(
            ir,
            Int[],
            nothing,
            Union{Nothing,Summaries.Outcome.Type}[outcome],
            [false],
            [false],
            false,
            false,
            true,
        )
        @test Summaries.variant_parameters!(miss, instance) == Set([2])
        @test isempty(miss.cache.hits)
    end

    @testset "portable entries" begin
        # Entry marks depot of RNG site file, so summary built under other depot reads file of local depot.
        mktempdir(@__DIR__; prefix=".jl_") do depot
            file = joinpath(depot, "packages", "Lib", "slug", "src", "Lib.jl")
            mkpath(dirname(file))
            write(file, "draw() = rand()\n")
            empty = Summaries.empty_summary(false, true)
            drawing = Summary(
                (
                    name === :rng ?
                    Summaries.DefaultRng(
                        false, true, LineNumberNode(1, Symbol(file)), Method[], 1
                    ) : getfield(empty, name) for name in fieldnames(Summary)
                )...,
            )
            pushfirst!(DEPOT_PATH, depot)
            try
                portable = Summaries.with_site_file(drawing, Cache.portable_file)
                @test string(portable.rng.site.file) ==
                    "$(Cache.DEPOT_MARK)/packages/Lib/slug/src/Lib.jl"
                bytes = serialized(LibraryEntry(portable, Pair{Any,Bool}[]))
                run = start_run(
                    nothing,
                    Module[],
                    Library(Dict("entry" => Cache.Stamped("instance", bytes, 0.0))),
                )
                @test same(
                    something(
                        stored_value!(
                            run, Summary, "entry", instance_of(push!, Vector{Int}, Int)
                        ),
                    ),
                    drawing,
                )
            finally
                popfirst!(DEPOT_PATH)
            end
        end
    end

    @testset "library hit" begin
        stored = reread(LIBRARY)
        found = [
            deserialized(
                LibraryEntry, IOBuffer(stamped.bytes), nothing, Corset.Cache.Roots()
            ).value for stamped in values(stored.entries)
        ]
        @test any(entry -> entry isa Summary, found) &&
            any(entry -> entry isa Set{Int}, found) &&
            any(entry -> entry isa Bool, found)
        @test all(entry -> !(entry isa Summary) || isempty(entry.callbacks), found)
        # Unrelated package loaded after store keeps every hit.
        mktempdir(@__DIR__; prefix=".jl_") do scratch
            load_package(
                scratch,
                "Unrelated",
                fresh_uuid(),
                "module Unrelated\nf() = 1\nend\n",
                "",
                String[],
            )
            facts, spots, records, new, hits = cached_effects(
                PACKAGE, UNITS, NONE_STORED, nothing, stored
            )
            @test fact_text(facts) == fact_text(FACTS) &&
                spots == SPOTS &&
                repr(records) == repr(RECORDS)
            @test isempty(new) && !isempty(hits) && issubset(hits, keys(stored.entries))
        end
        # Run that skipped crashed instance keeps blind spot of this run only, so it stores nothing.
        mktempdir(@__DIR__; prefix=".jl_") do directory
            journal = Inference.Journal(
                open(joinpath(directory, "journal"), "a"),
                Set(["effects\nother"]),
                Set{String}(),
            )
            try
                @test isempty(
                    cached_effects(PACKAGE, UNITS, NONE_STORED, journal, Library())[4]
                )
            finally
                close(journal.io)
            end
        end
    end

    @testset "package edits" begin
        mktempdir(@__DIR__; prefix=".jl_") do scratch
            lib_uuid = fresh_uuid()
            lib, lib_root = load_package(scratch, "Lib", lib_uuid, LIB_SOURCE, "", String[])
            _, other_root = load_package(
                scratch, "Other", fresh_uuid(), "module Other\nf() = 1\nend\n", "", String[]
            )
            corset_precompile(lib.ping, Int)
            corset_precompile(lib.call, Int8)
            corset_precompile(lib.call_wide, Vector{Signed})
            pinged, called, widened = library_of(lib.ping, Int),
            library_of(lib.call, Int8),
            library_of(lib.call_wide, Vector{Signed})
            @test root_hit(pinged, lib.ping, Int) &&
                root_hit(called, lib.call, Int8) &&
                root_hit(widened, lib.call_wide, Vector{Signed})
            # Edit of unrelated package keeps hit; edit of package that owns reached method misses.
            write(joinpath(other_root, "src", "Other.jl"), "module Other\nf() = 2\nend\n")
            @test root_hit(pinged, lib.ping, Int)
            write(joinpath(lib_root, "src", "Lib.jl"), LIB_SOURCE * "# edited\n")
            @test !root_hit(pinged, lib.ping, Int)
            write(joinpath(lib_root, "src", "Lib.jl"), LIB_SOURCE)
            @test root_hit(pinged, lib.ping, Int)
            # Method of other package changes dispatch of library call, and pushes other call past method limit.
            load_package(
                scratch,
                "Pirate",
                fresh_uuid(),
                PIRATE_SOURCE,
                "\n[deps]\nLib = \"$lib_uuid\"\n",
                [lib_root],
            )
            corset_precompile(lib.call, Int8)
            corset_precompile(lib.call_wide, Vector{Signed})
            @test !root_hit(called, lib.call, Int8)
            @test !root_hit(widened, lib.call_wide, Vector{Signed})
            @test root_hit(pinged, lib.ping, Int)
        end
    end

    @testset "unit records" begin
        # One lookup serves every record: each callee signature costs one method table search per run.
        lookup = MethodLookup(Base.get_world_counter(), Corset.Cache.Roots())
        frames = [
            Cache.Frame(typed.site.file.path, something(Inference.region(typed.site))) for
            typed in UNITS.typed
        ]
        owned = Cache.Owned(Set(file.path for file in FILES), realpath(CASE))
        round_trip(record::Union{Nothing,UnitVerdict}, frame::Cache.Frame) =
            unit_record!(record_bytes(record, frame, owned).bytes, lookup, frame)
        @test all(
            repr(round_trip(record, frame)) == repr(record) for
            (record, frame) in zip(RECORDS, frames)
        )
        signatures = Set(
            method.sig for record in RECORDS if !isnothing(record) for
            (_, fact) in record.calls for method in known_methods(fact.callee)
        )
        @test !isempty(signatures) && keys(lookup.methods) == signatures
        decode_all(lookup::MethodLookup)::Nothing = foreach(
            (record, frame) ->
                unit_record!(record_bytes(record, frame, owned).bytes, lookup, frame),
            RECORDS,
            frames,
        )
        decode_all(lookup)
        # Warm decode allocates 7.1 MB on 1, 4 and 16 threads; bound keeps twice that.
        @test @allocated(decode_all(lookup)) < 14_000_000
        # Signatures new to process compile nothing: `Dict` key compiles `setindex!` once per signature type.
        # Warm call takes as many methods as timed call, so both run same code.
        probes = Module()
        foreach(index -> Core.eval(probes, :(probe(::Val{$index}) = $index)), 1:6)
        probe_type = Core.eval(probes, :(typeof(probe)))
        fresh = MethodLookup(Base.get_world_counter(), Corset.Cache.Roots())
        warm, rest = (
            Type[Tuple{probe_type,Val{index}} for index in indices] for
            indices in (1:3, 4:6)
        )
        loaded_callee!(warm, fresh)
        @test (@timed loaded_callee!(rest, fresh)).compile_time == 0 &&
            length(fresh.methods) == 6
        # Verdicts on all threads match serial verdicts of fresh solve, and serial rerun on same run.
        run, typed_of = solved_run(
            PACKAGE, UNITS, NONE_STORED, nothing, Library(), WORK_LIMIT, nothing
        )
        threaded = unit_verdicts!(run, UNITS.typed, typed_of)
        serial_verdicts(
            solved::Run, roots::AbstractDict{Core.MethodInstance}
        )::Vector{Union{Nothing,UnitVerdict}} = Union{Nothing,UnitVerdict}[
            roots[typed.frame.linfo] === typed ?
            unit_verdict!(solved, typed, (typed.frame.linfo, Pair{Int,Any}[])) :
            nothing for typed in UNITS.typed
        ]
        serial = serial_verdicts(
            solved_run(
                PACKAGE, UNITS, NONE_STORED, nothing, Library(), WORK_LIMIT, nothing
            )...,
        )
        @test count(!isnothing, threaded) > 1
        @test isempty(mismatches(threaded, serial))
        @test isempty(mismatches(threaded, serial_verdicts(run, typed_of)))
        # Records of file setup ran before test loads other packages.
        @test isempty(mismatches(RECORDS, serial))
        calls = [
            fact for record in RECORDS if !isnothing(record) for (_, fact) in record.calls
        ]
        # Round trip covers callee methods, dead call and intrinsic function.
        @test any(fact -> !isempty(known_methods(fact.callee)), calls)
        @test any(fact -> fact.callee == Callee.Methods(Method[]), calls)
        @test any(fact -> intrinsic_callee(fact.callee), calls)
        @test isnothing(round_trip(nothing, first(frames)))
        @test_throws ArgumentError unit_record!(UInt8[], lookup, first(frames))
        # Draw line in dependency keeps its bytes when method lines move; draw line in analyzed file keeps record out.
        position = findfirst(
            record -> !isnothing(record) && !isempty(record.writes), RECORDS
        )
        verdict, frame = something(RECORDS[position]), frames[position]
        access, site = first(verdict.writes),
        Facts.DrawSite(
            Facts.Span("/dependency/Draws.jl", 40, 40, Facts.Precision.line), false
        )
        drawn_writes = [
            Facts.Access(
                access.place,
                access.below,
                access.kind,
                access.confidence,
                access.callback,
                access.cause,
                site,
                access.through,
            );
            verdict.writes[2:end]
        ]
        drawn = UnitVerdict(
            (
                name == :writes ? drawn_writes : getfield(verdict, name) for
                name in fieldnames(UnitVerdict)
            )...,
        )
        loaded = unit_record!(
            record_bytes(drawn, frame, owned).bytes,
            lookup,
            Cache.Frame(frame.path, frame.bytes .+ 7),
        )
        @test first(something(loaded).writes).site == site
        @test isa_variant(
            record_bytes(
                drawn,
                frame,
                Cache.Owned(Set([owned.files..., "/dependency/Draws.jl"]), owned.root),
            ),
            Cache.Framed.Outside,
        )
    end

    @testset "stored units" begin
        @test !isempty(UNITS.typed)
        @test isempty(UNITS.stored)
        @test isempty(stored_keys(UInt8[], unit_summary!))
        @test isempty(stored_keys(UInt8[], effects_record!))
        # Run that keeps records needs store: check before stages run.
        @test_throws "needs store request" Corset.Engine.run_stages(
            PACKAGE, FILES, nothing, true, true, false, Library(), nothing, nothing
        )
        @test isempty(stored_keys(saved_store!(RUNTIME), effects_record!))
        Corset.Effects.store_records!(RUNTIME, UNITS, RUN)
        filled = saved_store!(RUNTIME)
        @test stored_keys(filled, effects_record!) == stored_keys(filled, unit_summary!)
        units, runtime = inferred(filled)
        @test isempty(units.typed) &&
            !isempty(units.stored) &&
            stored_keys(saved_store!(runtime), effects_record!) ==
            stored_keys(filled, unit_summary!)
        run = Corset.Effects.effects_facts(PACKAGE, units, nothing, Library())
        @test fact_text(run.facts) == fact_text(RUN.facts) &&
            run.spots == RUN.spots &&
            isempty(run.fresh) &&
            isempty(run.verdicts)
        # Callers infer again while their callees stay stored: callee keeps unit body, so facts agree.
        callers = unique!([
            typed.site.method for
            typed in UNITS.typed if startswith(string(typed.site.method.name), "call_")
        ])
        units, _ = inferred(moved(filled, callers))
        @test !isempty(units.typed) && !isempty(units.stored)
        run = Corset.Effects.effects_facts(PACKAGE, units, nothing, reread(LIBRARY))
        @test fact_text(run.facts) == fact_text(RUN.facts) && run.spots == RUN.spots
    end

    @testset "comment edit" begin
        # Comment lines above methods move their lines: entries hold, spans move, and run infers and solves nothing. Constant
        # or macro edit changes code of methods that read it: they infer again, as does edited macro method.
        mktempdir(@__DIR__; prefix=".jl_") do scratch
            original, copied = joinpath.(realpath(scratch), ["original", "copied"])
            # Package files of project at `directory`: run reads it as root.
            function reloaded(
                directory::String, prefix::String, scale::String, factor::String
            )::Tuple{Facts.PackageFacts,Vector{Facts.SyntaxFile}}
                callee, caller = joinpath(mkpath(directory), "callee.jl"),
                joinpath(directory, "caller.jl")
                write(
                    caller,
                    "fails(x::Int) = shifted(x) + \"text\"\ngrown(xs::Vector{Int}) = grow!(xs)\n",
                )
                definitions = "const SCALE = $scale\nmacro times(x)\n    return esc(:($factor * \$x))\nend\n"
                functions = "shifted(x::Int) = x + 1\nfailing(x::Int) = x + \"text\"\ntwin(x::Int) = x; twin(x::Float64) = x\nscaled(x::Int) = x * SCALE\nmultiplied(x::Int) = @times x\n"
                write(
                    callee,
                    prefix *
                    definitions *
                    functions *
                    "function grow!(xs::Vector{Int})\n    push!(xs, shifted(1))\n    return xs\nend\n",
                )
                # Same module name keeps method signatures, as rerun in new process does; quiet replacement warning.
                redirect_stderr(
                    () -> Core.eval(
                        Main,
                        Expr(
                            :module,
                            true,
                            :StableStore,
                            Expr(:block, :(include($callee)), :(include($caller))),
                        ),
                    ),
                    devnull,
                )
                files = [
                    Corset.Syntax.parse_file(path, read(path, String), Facts.Role.package)
                    for path in (callee, caller)
                ]
                return invokelatest(
                    Corset.Package.package_facts,
                    Module[invokelatest(getglobal, Main, :StableStore)],
                    files,
                ),
                files
            end
            stage(
                package::Facts.PackageFacts,
                files::AbstractVector{<:Facts.SyntaxFile},
                saved::Vector{UInt8},
                root::String=original,
            ) = invokelatest(
                infer_package,
                package,
                files,
                StoreRequest(saved, true, realpath(root)),
                nothing,
            )
            uncached(
                package::Facts.PackageFacts, files::AbstractVector{<:Facts.SyntaxFile}
            ) = invokelatest(infer_package, package, files, nothing, nothing)
            package, files = reloaded(original, "", "2", "2")
            _, _, units, runtime = stage(package, files, UInt8[])
            run = invokelatest(
                Corset.Effects.effects_facts, package, units, nothing, Library()
            )
            invokelatest(Corset.Effects.store_records!, something(runtime), units, run)
            context, filled = Inference.store_context(something(runtime)),
            invokelatest(saved_store!, something(runtime))
            @test !isempty(units.typed) &&
                keys(context.records) == keys(context.fresh) &&
                all(
                    ((_, entry),) -> entry.source.scope == Inference.Scope.region,
                    values(context.fresh),
                )
            # Two definitions on one line leave site without node; region is statement on that line.
            twins = [site for site in package.methods if site.method.name === :twin]
            @test length(twins) == 2 && all(
                site ->
                    isnothing(site.node) &&
                    site.file.text[something(Inference.region(site))] ==
                    "twin(x::Int) = x; twin(x::Float64) = x",
                twins,
            )
            package, files = reloaded(original, "# moved\n\n", "2", "2")
            # Old module keeps its methods live under same ids; index holds methods of new module only.
            # Latest world: testset world predates new module, so its bindings warn there.
            index = invokelatest(
                Inference.method_index,
                Dict(file.path => file for file in files),
                Set(package.modules),
            )
            @test !isempty(index) &&
                all(method -> method.module in package.modules, values(index))
            facts, spots, again, _ = stage(package, files, filled)
            fresh, fresh_spots, fresh_units, _ = uncached(package, files)
            @test isempty(again.typed) && length(again.stored) == length(units.typed)
            @test facts.failing == fresh.failing &&
                spots == fresh_spots &&
                !isempty(facts.failing)
            @test all(
                call ->
                    call.span.first_byte > ncodeunits("# moved\n\n") ||
                    call.span.file == joinpath(original, "caller.jl"),
                facts.failing,
            )
            effects = invokelatest(
                Corset.Effects.effects_facts, package, again, nothing, Library()
            )
            fresh_effects = invokelatest(
                Corset.Effects.effects_facts, package, fresh_units, nothing, Library()
            )
            # Bounds keep twice measured bytes, same on 1, 4 and 16 threads: inference from store 2.0 MB,
            # effects of stored units 0.34 MB (fresh solve 5.9 MB).
            @test @allocated(stage(package, files, filled)) < 4_000_000
            @test @allocated(
                invokelatest(
                    Corset.Effects.effects_facts, package, again, nothing, Library()
                )
            ) < 700_000
            # Latest world: `repr` of method reads its binding, newer than testset world.
            @test isempty(effects.fresh) &&
                isempty(effects.verdicts) &&
                invokelatest(fact_text, effects.facts) ==
                invokelatest(fact_text, fresh_effects.facts)
            # Copy of project reads store of original: store paths count from root, and spans land in copy.
            package, files = reloaded(copied, "# moved\n\n", "2", "2")
            facts, spots, relocated, _ = stage(package, files, filled, copied)
            fresh, fresh_spots, _, _ = uncached(package, files)
            @test isempty(relocated.typed)
            @test length(relocated.stored) == length(units.typed)
            @test facts.failing == fresh.failing &&
                spots == fresh_spots &&
                all(call -> startswith(call.span.file, copied), facts.failing)
            package, files = reloaded(original, "# moved\n\n", "\"text\"", "3")
            facts, _, edited, _ = stage(package, files, filled)
            fresh, _, _, _ = uncached(package, files)
            @test sort!([string(typed.site.method.name) for typed in edited.typed]) == ["@times", "multiplied", "scaled"]
            @test facts.failing == fresh.failing
        end
    end

    @testset "engine stage" begin
        none = (nothing, BlindSpot{String}[], nothing, BlindSpot{String}[], nothing)
        # Run without package or effects stage reads no shipped library, so missing artifact cannot fail it.
        unread()::Dict{String,Cache.Stamped} = error("shipped library read")
        @test Corset.Engine.stage_facts(
            CASE, nothing, FILES, true, true, false, nothing, unread, nothing, nothing
        ) == none
        @test Corset.Engine.stage_facts(
            CASE, PACKAGE, FILES, false, true, false, nothing, unread, nothing, nothing
        ) == none
        mktempdir(@__DIR__; prefix=".jl_") do cache
            staged(effects::Bool)::Tuple = Corset.Engine.stage_facts(
                CASE,
                PACKAGE,
                FILES,
                true,
                effects,
                false,
                cache,
                effects ? nothing : unread,
                nothing,
                nothing,
            )
            entry = Corset.Engine.method_entry(CASE)
            saved() = something(
                Cache.lookup(
                    Vector{UInt8},
                    cache,
                    entry,
                    readline(Cache.entry(cache, entry));
                    root=nothing,
                ),
            )
            miss = Corset.Engine.read_store(CASE, PACKAGE, FILES, cache)
            @test isempty(miss.saved)
            Cache.store!(cache, entry, miss.key, UInt8[]; root=nothing)
            @test_throws "holds no saved bytes" staged(false)
            rm(Cache.entry(cache, entry))
            # Inference run keeps no records; effects run infers their units again.
            @test isnothing(staged(false)[3]) &&
                !isempty(stored_keys(saved(), unit_summary!)) &&
                isempty(stored_keys(saved(), effects_record!))
            hit = Corset.Engine.read_store(CASE, PACKAGE, FILES, cache)
            @test hit.key == miss.key && hit.saved == saved()
            _, _, facts, spots = staged(true)
            @test fact_text(facts) == fact_text(RUN.facts) &&
                spots == RUN.spots &&
                stored_keys(saved(), effects_record!) == stored_keys(saved(), unit_summary!)
            @test length(readdir(Cache.library_directory(cache))) == 1
            # Stored units keep their records through inference run.
            staged(false)
            @test stored_keys(saved(), effects_record!) ==
                stored_keys(saved(), unit_summary!)
            # Fresh units with library summaries, then stored units only.
            rm(Cache.entry(cache, entry))
            @test fact_text(staged(true)[3]) == fact_text(RUN.facts)
            @test fact_text(staged(true)[3]) == fact_text(RUN.facts)
            @test length(readdir(Cache.library_directory(cache))) == 1
            # Shipped entries serve run, and cache keeps no copy of them.
            shipped = Cache.read_library(
                Cache.library_directory(cache), Cache.library_partition()
            )
            mktempdir(@__DIR__; prefix=".jl_") do fresh
                @test fact_text(
                    Corset.Engine.stage_facts(
                        CASE,
                        PACKAGE,
                        FILES,
                        true,
                        true,
                        false,
                        fresh,
                        () -> shipped,
                        nothing,
                        nothing,
                    )[3],
                ) == fact_text(RUN.facts)
                @test !isdir(Cache.library_directory(fresh))
            end
        end
        mktempdir(@__DIR__; prefix=".jl_") do directory
            mktempdir(@__DIR__; prefix=".jl_") do cache
                @test fact_text(
                    Corset.Engine.stage_facts(
                        CASE,
                        PACKAGE,
                        FILES,
                        true,
                        true,
                        false,
                        cache,
                        nothing,
                        directory,
                        nothing,
                    )[3],
                ) == fact_text(RUN.facts)
            end
        end
    end
end
