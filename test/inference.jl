using Test: @test, @testset, @test_throws
using Moshi.Data: isa_variant
using Corset: Corset
using Corset.Facts:
    InferenceFacts,
    Precision,
    BlindSpot,
    SyntaxFile,
    Role,
    PackageFacts,
    MethodSite,
    FailingCall,
    Confidence,
    call_arguments,
    source
using Corset.StandIns:
    FloatStandIn, IntStandIn, ArrayStandIn, DenseStandIn, FunctionStandIn, model_type
using Corset.Package: source_name, keyword_body
using Corset.Signatures: LIMIT
using Corset.Inference:
    TypedCode,
    infer_package,
    infer,
    mappings,
    statement_nodes,
    broadcast_node,
    callee_name,
    spells,
    untyped,
    throw_helper,
    callable,
    callee_text,
    settled,
    holds_stand_in,
    typed_code!,
    helper_verdict!,
    HelperVerdicts
using Corset.Widening: statement_call, code_argextype
using Corset.Inference: reached, single_calls
using Base.Broadcast: broadcasted
using Corset.Inference:
    Salsa,
    StoreRequest,
    saved_store!,
    stored_keys,
    store_context,
    STORE_VERSION,
    unit_summary!,
    generated_code,
    name_meaning,
    set_method_code!,
    set_generated_code!,
    set_name_meaning!,
    method_code_now!,
    method_file_now,
    method_text_now!,
    generated_code_now!,
    file_digest_now,
    method_digests!,
    staged_record,
    entry_key,
    method_id,
    code_digest,
    staged_digest,
    method_index,
    instance,
    shape,
    constant_text,
    digest,
    names_package!,
    holds_gensym,
    Inferred,
    Source,
    Scope,
    framed_result,
    region,
    Outcome,
    Tally,
    tally!,
    tally_line
using Corset.Inference:
    meanings,
    dispatch_name,
    package_callee,
    package_types!,
    package_reads,
    binding_text,
    stable_name,
    module_text,
    held_modules,
    plain_digest,
    type_layout,
    short,
    constant_value,
    slot_reads
using Corset.Inference:
    start_record,
    records,
    crashed,
    suspects,
    unfinished,
    open_journal,
    record!,
    method_label,
    log_file,
    journal_file

const CASE = joinpath(@__DIR__, "inference", "InferenceCases")

# Qualified callees: module chain gives name; field read and computed name give none.
peeled(xs::Vector{Int}) = Base.Iterators.peel(xs)
const HOLDER = Ref(sin)
held_call(x::Float64) = HOLDER.x(x)
boxed_call(x::Float64) = Ref(sin).x(x)
argument_call(holder::Base.RefValue{typeof(sin)}, x::Float64) = holder.x(x)
computed_call(name::Symbol, x::Float64) = getproperty(Base, name)(x)

# Twin modules: nested `quadgk` hits recursion limit unless cached `g` spares walk into it. Only `Primed` runs `g`.
for name in (:Primed, :Unprimed)
    @eval module $name
    using QuadGK: quadgk
    g(x::Real) = 2x - quadgk(y -> exp(-y * (2x + y)), 0.0, Inf)[1]
    pdf(x::Real) = g(x) * g(-x)
    cdf(x::Real) = x < 0.0 ? cdfbar(-x) : 0.5 + quadgk(pdf, 0.0, x)[1]
    cdfbar(x::Real) = x < 0.0 ? cdf(x) : quadgk(pdf, x, Inf)[1]
    end
end
Primed.g(0.5)
# Native run gives `natively_run(::Float64)` native code instance and no Corset one.
natively_run(x::Float64) = x + 1.0
natively_run(0.5)
"""Corset code instance of `instance` at current world; `nothing` when Corset cache holds none."""
corset_code(instance::Core.MethodInstance)::Union{Nothing,Core.CodeInstance} =
    Core.Compiler.get(
        Core.Compiler.code_cache(Corset.Interpreters.Interpreter(Base.get_world_counter())),
        instance,
        nothing,
    )
"""Corset code instances in native method instance chains: package image would carry them from precompile workload."""
function chained_codes()::Int
    chained = 0
    Base.visit(Core.methodtable) do method
        method isa Method || return nothing
        for instance in Base.specializations(method)
            code = isdefined(instance, :cache) ? instance.cache : nothing
            while !isnothing(code)
                chained += code.owner isa Corset.Interpreters.CodeCache
                code = isdefined(code, :next) ? code.next : nothing
            end
        end
    end
    return chained
end
"""Return type that inference with `interpreter` gives `cdf(::Float64)` of `twin` module."""
twin_cdf(twin::Module, interpreter::Core.Compiler.AbstractInterpreter)::Type =
    Core.Compiler.widenconst(
        Core.Compiler.ignorelimited(
            Core.Compiler.typeinf_frame(
                interpreter, Base.method_instance(twin.cdf, (Float64,)), false
            ).result.result,
        ),
    )

# Keyword body: full wrapper calls it; wrapper for omitted default and method without keywords have none.
both(a, b=1; k::Int=2) = a + b + k
summed(x) = sum(x)
struct Scaler end
(::Scaler)(x::Int; k::Int=1) = x * k
struct Wrapped
    x::Int
    Wrapped(x::Int; scale::Int=1) = new(x * scale)
end

"""C symbol address and length: `cglobal` keeps library tuple as nested call in typed code."""
symbol_and_length(x::AbstractVector) = (cglobal((:strlen, "libc"), Cint), length(x))

"""Inference facts, blind spots and typed code of `InferenceCases` fixture package, loaded with case directory on load path."""
function case_facts()::Tuple{
    Module,
    Vector{Corset.Facts.PlainSyntaxFile},
    PackageFacts,
    InferenceFacts,
    Vector{BlindSpot{String}},
    Vector{TypedCode},
}
    sources = Corset.Discovery.discover(CASE; environment=nothing)
    push!(LOAD_PATH, CASE)
    loaded = try
        Corset.Package.load(sources)
    finally
        pop!(LOAD_PATH)
    end
    facts, spots, units, _ = infer_package(
        loaded.facts, loaded.sources.files, nothing, nothing
    )
    return first(loaded.facts.modules),
    loaded.sources.files, loaded.facts, facts, spots,
    units.typed
end

const MODULE, FILES, PACKAGE, FACTS, SPOTS, TYPED = case_facts()
const FILE = only(file for file in FILES if basename(file.path) == "InferenceCases.jl")

"""Plain method overwrites keyword wrapper: on later line, with tail call, on same line. Keyword sorter of old definition stays."""
module Overwritten
label(count::Int; plural::Bool=true) = plural ? "items" : "item"
label(count::Int) = "items"
tail(x::Int; k::Int=1) = x + k
tail(x::Int) = string(x)
# One line: sorter and replacement method share file and line.
include_string(@__MODULE__, "same(x::Int; k::Int = 1) = x + k; same(x::Int) = x")
end

"""Package types and reads for store names: `Outer` holds `Inner`, `Node` holds itself, `Twin` shares parts; `read_*` methods read `Sub` bindings."""
module Layered
module Other
    const C = 5
end
module Sub
    const C = 3
    # Sibling module only inside container: no binding names it.
    const MODS = (getglobal(parentmodule(@__MODULE__), :Other),)
    const var"#C" = 7
    module Deep
        const D = 4
    end
end
struct Inner
    a::Int
end
struct Outer
    inner::Inner
end
struct Node
    next::Union{Nothing,Node}
end
struct Twin
    left::Any
    right::Any
end
# Container element type that no other test walks.
struct Wrapped
    held::Module
end
const CHAIN = foldl((next, _) -> Node(next), 1:200_000; init=nothing)
read_chain() = CHAIN
const SHARED = foldl((inner, _) -> Twin(inner, inner), 1:64; init=1)
read_shared() = SHARED
@enum Speed quick crawl
# Package `write` of boxed value writes same byte for each value: digest must not call it.
@enum Shade light dark
Base.write(io::IO, ::Base.RefValue{Shade}) = write(io, 0x00)
# Primitive type of 3 bytes: `reinterpret` of its vector into bytes throws on padding.
primitive type Triple 24 end
# Serializer calls package `write` of primitive number, which throws here.
primitive type Gauge <: Number 8 end
Base.write(::IO, ::Gauge) = error("`Gauge` has no byte form")
const CONFIG = (quick,)
read_config() = CONFIG[1] == quick ? 1 : 2
read_constant() = Sub.C + 1
read_global() = getglobal(Sub, :C)
read_deep() = Sub.Deep.D
read_alias() = (holder=Sub; holder.C)
read_contained() = (holder=Sub; holder.MODS[1].C)
read_hidden() = (holder=Sub; getglobal(holder, Symbol("#C")))
read_logged(x::Int)::Int = (x > 1 && @warn "large" x; @debug "seen" x; x)
read_logged_alias()::Int = (@info "read"; holder=Sub; holder.C)
read_latest()::Int = (holder=Sub; invokelatest(getglobal, holder, :C))
var"#hash"(x::Int) = x
struct var"#Hashed"
    a::Int
end
struct Callable <: Function
    payload::Int
end
read_here() = getglobal(@__MODULE__, :Inner)
const MODULES = (Sub, [(Sub.Deep,)])
const NUMBERS = [1.0, 2.0]
read_held() = MODULES[1].C
end

"""Module whose type test renames in serialized bytes, as edit that deletes or rebinds type would."""
module Haunted
struct Ghost end
Gh0st() = 1
end
"""`bytes` with only run of first name swapped for second name of same length: serialized name edit."""
function renamed(bytes::Vector{UInt8}, names::Pair{String,String})::Vector{UInt8}
    text = String(copy(bytes))
    (
        count(first(names), text) == 1 &&
        ncodeunits(first(names)) == ncodeunits(last(names))
    ) || throw(ArgumentError("name must occur once, with same length"))
    return Vector{UInt8}(codeunits(replace(text, names)))
end
"""Code that tests redefine, as edit and reload would: struct `Point`, methods `f` and `leveled`. `Partial` leaves its field undefined."""
module Redefined
struct Point
    x::Int
end
f(x::Int) = 1
@generated leveled(x) = :(1)
struct Partial
    text::String
    Partial() = new()
end
end

"""Holder of module `Twice` that test loads twice from one text: second lowering numbers gensyms on."""
module Relowered end

"""Method whose signature holds intrinsic function as type parameter, as Mooncake rules do."""
module IntrinsicSignature
translate(::Val{Core.Intrinsics.add_int}) = 1
end

"""Typed code of method named `name` (source name for keyword body) on signature with argument types `arguments`."""
function typed(name::AbstractString, arguments::Type...)::TypedCode
    return only(
        code for code in TYPED if source_name(code.site.method) == name &&
            collect(Base.unwrap_unionall(code.signature).parameters[2:end]) ==
            collect(arguments)
    )
end

"""Source text of `span` in its file."""
text(span::Corset.Facts.Span)::String = (
    file=only(file for file in FILES if file.path == span.file);
    file.text[span.first_byte:thisind(file.text, span.last_byte)]
)

"""Source text of each exact span of `code`."""
exact(code::TypedCode)::Vector{String} =
    [text(span) for span in code.spans if span.precision == Precision.exact]

"""Line of byte `byte` in `file`."""
line(file::SyntaxFile, byte::Int)::Int =
    count(==(UInt8('\n')), codeunits(file.text)[1:byte]) + 1

"""Lines of blind spots with `cause`."""
spot_lines(cause::String)::Vector{Int} =
    sort!([line(FILE, spot.span.first_byte) for spot in SPOTS if spot.cause == cause])

"""Method sites of methods with source name `name`; keyword bodies sit in `PACKAGE.keyword_bodies`."""
sites(name::String)::Vector{MethodSite} =
    [site for site in PACKAGE.methods if source_name(site.method) == name]

"""Line where definition of function `name` starts in fixture."""
line_of(name::String)::Int = findfirst(
    line -> occursin(Regex("^(@generated )?$name\\("), line), split(FILE.text, '\n')
)

"""Lazy broadcast that method returns unconsumed."""
lazy_scaled(xs) = broadcasted(*, xs, 0.5)

"""Span of first statement of `code` that calls function `name`."""
call_span(code::TypedCode, name::Symbol)::Corset.Facts.Span = code.spans[findfirst(
    statement -> (
        call=statement_call(statement);
        !isnothing(call) && callee_name(code.code, call) === name
    ),
    code.code.code,
),]

module PlacementCases
abstract type Marker end
Base.eltype(::Type{Vector{Marker}}) = error("placement must not run package eltype")
const Flipped{Value,Key} = Dict{Key,Value}
const Different = Float64
anchor(x) = x
end

"""Place synthetic units in parsed fixture to isolate fallback from TypedSyntax.jl."""
function placed_fixture(
    source::AbstractString,
    constructions::AbstractVector{Corset.Elements.Built},
    lines::AbstractVector{<:Integer};
    locals::AbstractSet{String}=Set{String}(),
)::@NamedTuple{nodes::Dict{Int,Corset.Facts.SyntaxNode}, unsure::Set{Int}}
    file = Corset.Syntax.parse_file("placement.jl", String(source), Role.package)
    definition = only(Corset.Facts.forms(file, "function"))
    site = MethodSite(
        only(methods(PlacementCases.anchor)),
        file,
        definition,
        Corset.Facts.span(file, definition),
    )
    spans = [
        Corset.Facts.Span(file.path, file.starts[line], file.starts[line], Precision.line)
        for line in lines
    ]
    return Corset.Inference.construction_nodes(site, constructions, spans, locals)
end

"""Empty construction fixture at statement `position`."""
empty_construction(position::Integer)::Corset.Elements.Built = (
    index=position,
    declared=Vector{Real},
    contents=Corset.Facts.Contents.Empty(),
    written=Type[],
    converted=Type[],
    result=nothing,
    escapes=false,
)

@testset "method sites with and without definition node share one concrete type" begin
    @test Set(isnothing(site.node) for site in PACKAGE.methods) == Set((false, true))
    for sites in (PACKAGE.methods, PACKAGE.keyword_bodies)
        @test !isempty(sites)
        @test isconcretetype(eltype(sites))
    end
    # Empty list keeps type of its files, abstract file type included: inference gives `Any` there.
    unread = Corset.Package.method_sites(Method[], Corset.Facts.SyntaxFile[])
    @test eltype(unread) == Corset.Package.site_type(Corset.Facts.SyntaxFile)
    @test isempty(Corset.Package.keyword_body_sites(unread))
    # `case_facts` widens its file list; `identity.` gives back list of concrete type, as in real run.
    none = Corset.Package.method_sites(Method[], identity.(FILES))
    @test typeof(none) == typeof(PACKAGE.methods)
    @test typeof(Corset.Package.overwrites(none)) ==
        Vector{NTuple{2,eltype(PACKAGE.methods)}}
end

@testset "statement that overlaps macro call places no construction" begin
    built = [empty_construction(1), empty_construction(2)]
    # Literals inside macro call alone keep line span.
    reversed = "function anchor(x)\n    @reverse_pair(Real[], Real[])\nend"
    @test placed_fixture(reversed, built, [2, 2]) == (nodes=Dict(), unsure=Set())
    # Macro can drop its literal, or emit construction that source does not show.
    # Rule matches line fact by `Array` alone, so literal of other element type counts too.
    for statement in (
        "(Real[], @dropped(Real[]))",
        "x ? (@emitted()) : Real[]",
        "x ? (@emitted()) : Integer[x]",
        "x ? (@emitted()) : Union{Real,T}[x]",
        "x ? (@emitted()) : Integer[y for y in x]",
        "x ? (@emitted()) : Matrix{Integer}(undef, 1, 1)",
    )
        beside = "function anchor(x)\n    $statement\nend"
        @test placed_fixture(beside, built[1:1], [2]) == (nodes=Dict(), unsure=Set(1))
    end
    # Indexing and other containers take no list fact.
    for statement in ("x ? (@emitted()) : x[1]", "x ? (@emitted()) : Set{Real}()")
        beside = "function anchor(x)\n    $statement\nend"
        @test placed_fixture(beside, built[1:1], [2]; locals=Set(["x"])) ==
            (nodes=Dict(), unsure=Set())
    end
    apart = "function anchor(x)\n    @checked(x)\n    Real[]\nend"
    @test only(keys(placed_fixture(apart, built[2:2], [2, 3]).nodes)) == 2
    # Literal after macro call that spans lines starts no statement of its own.
    after = "function anchor(x)\n    tuple(@checked(begin\n        Real[]\n    end), Real[])\nend"
    @test placed_fixture(after, built, [2, 3]) == (nodes=Dict(), unsure=Set(2))
end

@testset "construction placement respects local type shadowing" begin
    source = """
    function anchor(x)
        Real = Float64
        Different = Base.Real
        (Real[x], Different[x])
    end
    """
    @test isempty(
        placed_fixture(
            source, [empty_construction(1)], [4]; locals=Set(["Real", "Different"])
        ).nodes,
    )
end

@testset "construction placement groups independent statements by line" begin
    lines = 2:41
    source = "function anchor(x)\n" * join(("    Real[$line]\n" for line in lines)) * "end"
    matches = placed_fixture(source, empty_construction.(eachindex(lines)), lines).nodes
    @test length(matches) == length(lines)
    file = Corset.Syntax.parse_file("placement.jl", source, Role.package)
    @test [Corset.Facts.source(file, matches[index]) for index in eachindex(lines)] == ["Real[$line]" for line in lines]
end

@testset "construction placement reads array type parameters" begin
    file = Corset.Syntax.parse_file("placement.jl", "Marker[]", Role.package)
    node = only(Corset.Facts.forms(file, "ref"))
    @test Corset.Inference.spells_construction(
        PlacementCases, file, node, Vector{PlacementCases.Marker}, Set{String}()
    )
end

@testset "construction placement checks literal parameters" begin
    file = Corset.Syntax.parse_file(
        "placement.jl", "Array{Real,1}(); Val{Unbound}()[]", Role.package
    )
    array, unknown = Corset.Facts.forms(file, "curly")
    locals = Set{String}()
    @test Corset.Inference.spells_type(PlacementCases, file, array, Vector{Real}, locals)
    @test !Corset.Inference.spells_type(PlacementCases, file, array, Matrix{Real}, locals)
    @test !Corset.Inference.spells_type(PlacementCases, file, unknown, Val{nothing}, locals)
end

@testset "type spelling reads dotted names, unions and tuples" begin
    for (text, type, spelled) in (
        ("Base.Vector{Core.Int}", Vector{Int}, true),
        ("Core.Int", Float64, false),
        ("Union{Nothing, Real}", Union{Nothing,Real}, true),
        ("Union{Real, Nothing}", Union{Nothing,Real}, true),
        ("Union{Nothing, Real}", Union{Nothing,Integer}, false),
        ("Union{Nothing, Real}", Real, false),
        ("Tuple{Int, Real}", Tuple{Int,Real}, true),
        ("Tuple{Int, Real}", Tuple{Real,Int}, false),
        ("Tuple{Int, Real}", Tuple{Int}, false),
        ("Tuple{Int, Real}", Union{Nothing,Real}, false),
    )
        file = Corset.Syntax.parse_file("spelled.jl", text, Role.package)
        node = only(Corset.Facts.children_of(file.tree))
        @test Corset.Inference.spells_type(Main, file, node, type, Set{String}()) == spelled
    end
    # Local named as module hides it.
    file = Corset.Syntax.parse_file("spelled.jl", "Core.Int", Role.package)
    node = only(Corset.Facts.children_of(file.tree))
    @test !Corset.Inference.spells_type(Main, file, node, Int, Set(["Core"]))
end

@testset "construction placement follows alias binder order" begin
    file = Corset.Syntax.parse_file(
        "placement.jl", "Flipped{Real,Int}(); AbstractArray{Real,1}()", Role.package
    )
    node, abstract_call = Corset.Facts.forms(file, "call")
    locals = Set{String}()
    @test Corset.Inference.spells_construction(
        PlacementCases, file, node, Dict{Int,Real}, locals
    )
    @test !Corset.Inference.spells_construction(
        PlacementCases, file, node, Dict{Real,Int}, locals
    )
    @test !Corset.Inference.spells_construction(
        PlacementCases, file, abstract_call, Vector{Real}, locals
    )
end

@testset "inference stage" begin
    @testset "unit without constructions needs no placement" begin
        unit = typed("literal", Int)
        instance = something(Corset.Inference.instance(unit.site.method, unit.signature))
        @test isempty(Corset.Inference.element_values!(Any[], unit, instance))
    end
    @testset "call-reached element facts exclude other callers" begin
        unit = typed("partial_elements", Float64)
        definition = unit.site.span
        fact = only(
            fact for fact in FACTS.element_values if fact.span.file == definition.file &&
                definition.first_byte <= fact.span.first_byte <= definition.last_byte
        )
        @test fact.chosen
        @test fact.written == [Float64]
    end
    @testset "constructions that share statement take exact spans" begin
        """Source text, known element type and writes of element facts with exact span in fixture `name`, in source order."""
        function placed(
            name::AbstractString
        )::Vector{
            @NamedTuple{text::String,untyped::Union{Nothing,Type},written::Vector{Type}}
        }
            definition = typed(name, Int).site.span
            facts = sort!(
                filter(
                    fact ->
                        fact.span.file == definition.file &&
                        fact.span.precision == Corset.Facts.Precision.exact &&
                        definition.first_byte <=
                        fact.span.first_byte <=
                        definition.last_byte,
                    FACTS.element_values,
                );
                by=fact -> fact.span.first_byte,
            )
            return [
                (
                    text=text(fact.span),
                    untyped=isa_variant(fact.contents, Corset.Facts.Contents.Untyped) ?
                            fact.contents.type : nothing,
                    written=fact.written,
                ) for fact in facts
            ]
        end
        @test placed("tuple_bound") == [
            (text="Real[]", untyped=nothing, written=[Int]),
            (text="Integer[]", untyped=nothing, written=[Int]),
        ]
        same_type = placed("same_type")
        @test placed(SubString("same_type")) == same_type
        @test [fact.text for fact in same_type] == ["Real[x]", "Real[0.5x]"]
        @test [fact.untyped for fact in same_type] == [Vector{Int}, Vector{Float64}]
        @test [fact.text for fact in placed("argument_lines")] == [
            "Real[]",
            "Dict{Int,Real}()",
            "Set{Union{Nothing,Real}}()",
            "Vector{Tuple{Int,Real}}()",
        ]
        @test isempty(placed("keyword_first"))
        @test isempty(placed("target_last"))
        @test [fact.text for fact in placed("closure_beside")] == ["Real[]"]
        @test [fact.text for fact in placed("lowered_once")] == ["Real[]", "Integer[]"]
        # Each copy of `finally` body takes places of its literals.
        @test [fact.text for fact in placed("lowered_twice")] == ["Real[]", "Real[]", "Integer[]", "Integer[]"]
        @test isempty(placed("lowered_alike"))
        # Inference drops branch that holds only literal in source.
        for name in ("emitted_beside", "applied_beside")
            definition = typed(name, Int).site.span
            @test !any(
                fact ->
                    fact.span.file == definition.file &&
                    definition.first_byte <= fact.span.first_byte <= definition.last_byte,
                FACTS.element_values,
            )
        end
        @test [fact.text for fact in placed("other_names")] == ["Array{Real,1}()", "Tuple{Int,Real}[]"]
    end
    @testset "native code cache leaves results alone" begin
        # Fixture still shows native dependence: cached `g` of `Primed` gives other result.
        @test twin_cdf(Primed, Core.Compiler.NativeInterpreter()) !=
            twin_cdf(Unprimed, Core.Compiler.NativeInterpreter())
        @test something(
            infer(only(methods(Primed.cdf)), Tuple{typeof(Primed.cdf),Float64})
        ).returned == something(
            infer(only(methods(Unprimed.cdf)), Tuple{typeof(Unprimed.cdf),Float64})
        ).returned
        # Store edges come from Corset inference: native entry of called method stays unread.
        run = Base.method_instance(natively_run, (Float64,))
        @test isdefined(run, :cache) &&
            isnothing(corset_code(run)) &&
            isempty(Corset.Inference.edges_of(run))
        @test_throws KeyError Core.Compiler.code_cache(
            Corset.Interpreters.Interpreter(Base.get_world_counter())
        )[run]
        code = Core.Compiler.typeinf_ext(
            Corset.Interpreters.Interpreter(Base.get_world_counter()),
            run,
            Core.Compiler.SOURCE_MODE_NOT_REQUIRED,
        )
        @test corset_code(run) === code &&
            Corset.Inference.edges_of(run) === code.edges &&
            !isempty(code.edges)
        # Compiler reads cached code by index only when other thread cached same instance first; read here so each run does.
        @test Core.Compiler.code_cache(
            Corset.Interpreters.Interpreter(Base.get_world_counter())
        )[run] === code
        @test chained_codes() == 0
        # Engine keys inference reservations by thread: shard lock that yields lets task move thread, and two waves deadlocked.
        @test all(
            shard -> shard.lock isa Base.Threads.AbstractSpinLock,
            Corset.Interpreters.CACHE().shards,
        )
        # First `CACHE()` call takes lock that yields: interpreter holds cache, so callbacks never make that call.
        @test Corset.Interpreters.Interpreter(Base.get_world_counter()).cache ===
            Corset.Interpreters.CACHE()
    end
    @testset "stand-in signatures infer" begin
        @test typed("scale", FloatStandIn, IntStandIn).result == FloatStandIn
        @test typed("scale", IntStandIn, IntStandIn).result == IntStandIn
        @test typed("area", MODULE.Circle{FloatStandIn}).result == FloatStandIn
        @test typed("broken", FloatStandIn).result == Union{}
        @test typed("total", ArrayStandIn{IntStandIn,1}).result == IntStandIn
        @test typed("explicit", Any, FloatStandIn).result == FloatStandIn
        # `_` binds nothing, so method counts as typed.
        @test typed("ignored", Any, FloatStandIn).result == FloatStandIn
        # Free type variable keeps declared signature.
        @test only(
            code.result for
            code in TYPED if code.signature == only(methods(MODULE.free)).sig
        ) == Any
    end
    @testset "calls reach untyped methods" begin
        @test typed("helper", FloatStandIn).result == FloatStandIn
        # Literal `2` is `Int`, which integer stand-in loses to, as `Int32` does.
        @test typed("helper", IntStandIn).result == Int
        @test typed("keyed", Int, typeof(MODULE.keyed), FloatStandIn).result == FloatStandIn
        # Typed keyword: body units take stand-ins; call with default `Int` stays inside wrapper unit.
        bodies = Set(site.method for site in PACKAGE.keyword_bodies)
        weights = Set(
            Base.unwrap_unionall(code.signature).parameters[2] for code in TYPED if
            source_name(code.site.method) == "weighted" && code.site.method in bodies
        )
        @test weights == Set([IntStandIn, FloatStandIn])
        # Method for omitted default value calls full method with default.
        @test typed("defaulted", FloatStandIn, Int).result == FloatStandIn
        @test typed("assigned", FloatStandIn).result == FloatStandIn
        @test typed("radius_of", MODULE.Circle{FloatStandIn}).result == FloatStandIn
        unreached = ("lonely", "splatted", "first_of", "joined", "hk")
        @test !any(code -> source_name(code.site.method) in unreached, TYPED)
        # Wrapper passes empty keyword splat, so body gets concrete signature.
        slurpy = [code for code in TYPED if source_name(code.site.method) == "slurpy"]
        @test length(slurpy) == 4 && all(code -> isconcretetype(code.signature), slurpy)
        # Open stand-in array and its view reach untyped helper: argument families of concrete types settle call.
        @test typed("first_value", ArrayStandIn{<:Any,1}).result == Any
        @test count(code -> source_name(code.site.method) == "first_value", TYPED) == 2
        @test typed("tallied", Vector).result == Int
        # Call with concrete types and no stand-in reaches untyped package method, and default-argument stub reaches full method.
        @test typed("literal", Int).result == Int
        @test typed("advanced", Float64).result ==
            typed("advanced", Float64, Nothing).result ==
            Float64
        @test any(
            guess -> text(guess.cause) == "collected" && guess.type == "AbstractVector",
            FACTS.guesses,
        )
        # Calls reach `nest` with ever deeper tuples until limit.
        @test count(code -> code.site.method.name === :nest, TYPED) == LIMIT
        # Own signatures come before reached ones.
        @test findfirst(code -> code.site.method.name === :helper, TYPED) >
            findfirst(code -> code.site.method.name === :caller, TYPED)
    end
    @testset "keyword bodies" begin
        @test source_name(something(keyword_body(which(both, Tuple{Any,Any})))) == "both"
        @test isnothing(keyword_body(which(both, Tuple{Any}))) &&
            isnothing(keyword_body(only(methods(summed))))
        # Callable object body has name `#_#1`; inner constructor calls closure instance.
        @test !isnothing(keyword_body(only(methods(Scaler())))) &&
            !isnothing(keyword_body(which(Wrapped, Tuple{Int})))
        # Overwritten wrapper: plain method keeps keyword names of old sorter, but forwards to no body.
        @test !isempty(Base.kwarg_decl(which(Overwritten.label, Tuple{Int})))
        @test isnothing(keyword_body(which(Overwritten.label, Tuple{Int}))) &&
            isnothing(keyword_body(which(Overwritten.tail, Tuple{Int})))
        @test isnothing(keyword_body(which(Overwritten.same, Tuple{Int})))
        # Body takes site of its definition.
        body = only(
            site for
            site in PACKAGE.keyword_bodies if source_name(site.method) == "weighted"
        )
        @test body.method !== only(sites("weighted")).method &&
            body.span == only(sites("weighted")).span &&
            !isnothing(body.node)
        @test isdisjoint(
            Set(site.method for site in PACKAGE.methods),
            Set(site.method for site in PACKAGE.keyword_bodies),
        )
        # Inner constructor body `_` takes constructor site; site of its own once gave store two regions.
        constructor = only(sites("Bounded"))
        inner = only(
            site for site in PACKAGE.keyword_bodies if
            site.method === keyword_body(constructor.method)
        )
        @test inner.method.name === :_ &&
            inner.span == constructor.span &&
            !isnothing(inner.node)
        @test !any(site -> site.method.name === :_, PACKAGE.methods)
    end
    @testset "definition sites" begin
        # Infix definition and callable object method once got no definition node.
        @test !isnothing(only(sites("⊕")).node) &&
            typed("⊕", FloatStandIn, FloatStandIn).result == FloatStandIn
        @test !isnothing(
            only(
                site for site in PACKAGE.methods if
                Base.unwrap_unionall(site.method.sig).parameters[1] <: MODULE.Circle
            ).node,
        )
    end
    @testset "untyped arguments" begin
        # Typed keyword leaves positional `x` untyped.
        @test untyped(only(sites("hk")), false) &&
            !untyped(only(sites("keyed")), false) &&
            !untyped(only(sites("slurpy")), false)
        # Keyword body counts keywords: untyped `factor` and slurped `options` leave body untyped.
        body(name::String)::MethodSite = only(
            site for site in PACKAGE.keyword_bodies if source_name(site.method) == name
        )
        @test untyped(body("hk"), true) &&
            untyped(body("keyed"), true) &&
            untyped(body("slurpy"), true) &&
            !untyped(body("weighted"), true)
        # Evaluator that macro adds at definition line takes more arguments than definition, so it gets line site.
        @test sort!([isnothing(site.node) for site in sites("evaluated")]) == [false, true]
        # Method for omitted default leaves out untyped `y`.
        @test sort!(untyped.(sites("defaulted"), false)) == [false, true]
    end
    @testset "callee check" begin
        file = Corset.Syntax.parse_file(
            "calls.jl", "f(a, b)\na + b + c\nf(a; k = 1)\n-a\nf[a]\n", Role.package
        )
        call(index::Int)::Corset.Facts.SyntaxNode =
            Corset.Facts.children_of(file.tree)[index]
        @test spells(file, call(1), :f, 2) &&
            !spells(file, call(1), :f, 1) &&
            !spells(file, call(1), :g, 2)
        @test spells(file, call(2), :+, 3) &&
            spells(file, call(3), :f, 1) &&
            spells(file, call(4), :-, 1)
        # Lowering inserts `getindex`, so any node passes.
        @test spells(file, call(1), :getindex, 5) &&
            !spells(file, file.tree, :f, 0) &&
            !spells(file, call(5), :f, 1)
        @test [source(file, argument) for argument in call_arguments(call(2))] == ["a", "b", "c"]
    end
    @testset "spans" begin
        # Callee read maps to operator; call maps to whole expression.
        @test exact(typed("scale", FloatStandIn, IntStandIn)) == ["*", "x * factor"]
        @test ["shape.radius", "pi * shape.radius^2"] ⊆
            exact(typed("area", MODULE.Circle{FloatStandIn}))
        @test "x * factor" in exact(typed("keyed", Int, typeof(MODULE.keyed), FloatStandIn))
        # Repeated `abs(x)` maps to two nodes, so neither call gets exact span.
        @test exact(typed("nested", FloatStandIn)) ==
            ["+", "abs(abs(x))", "abs(abs(x)) + abs(x)"]
        # Wrapper call into keyword body maps to no node that spells it.
        wrapper = typed("keyed", FloatStandIn)
        @test isempty(exact(wrapper)) &&
            all(span -> span.precision == Precision.line, wrapper.spans)
        @test all(
            span -> span.precision == Precision.line, typed("doubled", FloatStandIn).spans
        )
        made = typed("made", FloatStandIn)
        @test isnothing(made.site.node) &&
            all(span -> span.precision == Precision.line, made.spans)
        @test length(Set(line(FILE, span.first_byte) for span in made.spans)) == 2
        # Lowering gives method for omitted default first body line; its statements sit on definition line.
        @test all(
            span -> line(FILE, span.first_byte) == line_of("function padded"),
            typed("padded", FloatStandIn).spans,
        )
        # Loop statements without exact span sit on their own line inside definition.
        loop = typed("total", ArrayStandIn{FloatStandIn,1})
        lines = Set(line(FILE, span.first_byte) for span in loop.spans)
        @test lines ⊆ line_of("function total"):(line_of("function total") + 6) &&
            length(lines) > 2
        # Same-file macro body line lies outside definition; method span stands in.
        bumped = typed("bumped", FloatStandIn)
        @test call_span(bumped, :+) == bumped.site.span
        # Macro of other file: outermost scope is call site.
        twice = typed("bumped_twice", FloatStandIn)
        uses = twice.site.file
        @test call_span(twice, :+).precision == Precision.line &&
            line(uses, call_span(twice, :+).first_byte) == 2
        # TypedSyntax.jl maps no discarded call; lone discarded statement on its line that spells call gets exact span.
        dropped = typed("dropped", FloatStandIn)
        @test text(call_span(dropped, :abs)) == "abs(x)"
        @test count(
            span ->
                span.precision == Precision.line &&
                line(FILE, span.first_byte) == line_of("function dropped") + 2,
            dropped.spans,
        ) >= 2
        # Two discarded calls of one callee on one line map in evaluation order.
        sums = [
            span for span in dropped.spans if
            span.precision == Precision.exact && text(span) == "abs(x) + 1"
        ]
        @test length(sums) == 2 && sums[1].first_byte < sums[2].first_byte
        unreached = call_span(typed("dropped_unreached", Int), :abs)
        # Reached call is first on line, right after opening parenthesis.
        @test text(unreached) == "abs(x)" &&
            FILE.text[unreached.first_byte - 1] == '(' &&
            line(FILE, unreached.first_byte) == line_of("dropped_unreached")
        @test text(call_span(typed("dropped_qualified", FloatStandIn), :abs)) ==
            "Base.abs(x)"
    end
    @testset "calls of one callee map in evaluation order" begin
        code = typed("twice", FloatStandIn)
        instance = something(infer(code.site.method, code.signature)).instance
        mapped = mappings(code.code, instance, code.site)
        calls = findall(
            statement -> (
                call=statement_call(statement);
                !isnothing(call) && callee_name(code.code, call) === :abs
            ),
            code.code.code,
        )
        @test text.(code.spans[calls]) == ["abs(x)", "abs(-x)"]
        mapped[calls] = mapped[reverse(calls)]
        swapped = statement_nodes(code.code, mapped, code.site.file)
        @test !isnothing(swapped[first(calls)]) && isnothing(swapped[last(calls)])
    end
    @testset "lazy broadcast" begin
        # Returned lazy broadcast has no consumer call, so it maps to no node.
        lazy = first(only(code_typed(lazy_scaled, (Vector{Float64},); optimize=false)))
        index = findfirst(
            statement -> (
                call=statement_call(statement);
                !isnothing(call) && callee_name(lazy, call) === :broadcasted
            ),
            lazy.code,
        )
        @test isnothing(
            broadcast_node(
                lazy,
                Union{Nothing,Corset.Facts.SyntaxNode}[nothing for _ in lazy.code],
                something(index),
            ),
        )
    end
    @testset "qualified callee" begin
        """Callee names of calls in typed code of `f` at `types`, in statement order."""
        function names(f::Function, types::Tuple)::Vector{Union{Nothing,Symbol}}
            code = first(only(code_typed(f, types; optimize=false)))
            return [
                callee_name(code, call) for
                call in filter(!isnothing, map(statement_call, code.code)) if
                call.args[1] isa Core.SSAValue
            ]
        end
        @test names(peeled, (Vector{Int},)) == [:peel]
        # Last call is call of field or computed name; `Ref(sin)` and `getproperty` come first.
        @test isnothing(last(names(held_call, (Float64,))))
        @test names(boxed_call, (Float64,)) == [:Ref, nothing]
        @test isnothing(last(names(argument_call, (Base.RefValue{typeof(sin)}, Float64))))
        @test names(computed_call, (Symbol, Float64)) == [:getproperty, nothing]
    end
    @testset "blind spots" begin
        unreached = ["lonely", "splatted", "first_of", "joined", "hk"]
        @test spot_lines("untyped method no call reaches") == sort!(line_of.(unreached))
        @test spot_lines("argument without stand-in") ==
            sort!(line_of.(["text", "mixed", "rewrapped"]))
        @test spot_lines("signatures over limit") == sort!(line_of.(["wide", "nest"]))
        @test spot_lines("inference gave no code") == [line_of("refused")]
        @test spot_lines("call fails on stand-in only") == [line_of("halved")]
        @test length(SPOTS) == 12
    end
    @testset "failing calls" begin
        failing(name::String)::Vector{FailingCall} =
            [call for call in FACTS.failing if text(call.declared) == name]
        # Two stand-in signatures fail at one statement: one fact. Span is exact though no later code reads call.
        broken = only(failing("broken"))
        @test (broken.callee, broken.confidence, text(broken.span)) ==
            ("+", Confidence.definite, "x + nothing")
        # Splatted and keyword calls name inner callee; constructor with unknown parameters names its type.
        @test [only(failing(name)).callee for name in ("spread", "boxed", "rewrapped")] == ["max", "Circle", "Wrap"]
        @test only(failing("called_unit")).callee == repr(MODULE.unit)
        # Method for `UInt8` intersects declared `Integer`, so call may succeed.
        @test only(failing("oddly")).confidence == Confidence.possible
        @test all(name -> isempty(failing(name)), ("halved", "checked"))
    end
    @testset "endless cycles" begin
        cycles = Dict(text(cycle.span) => cycle for cycle in FACTS.endless)
        # Caller of cycle inherits it, so cycle reports once, at first method. Stand-in signatures share call spans.
        # `nest` wraps its argument at each call and has no base case either.
        @test sort!(collect(keys(cycles))) ==
              ["bounce", "branching", "endless_var", "forever", "nest", "spin", "spiral"] &&
            all(name -> cycles[name].name == name, keys(cycles))
        # Call into other cycle closes no cycle, so it gets no label.
        @test [text(label.span) for label in cycles["branching"].calls] == ["branching(x)"]
        @test [text(label.span) for label in cycles["nest"].calls] == ["nest((x,))"]
        @test [(text(label.span), label.text) for label in cycles["endless_var"].calls] == [
            ("endless_std(x)", "calls `endless_std`, which never returns"),
            ("endless_var(x)", "calls `endless_var`, which never returns"),
        ]
        @test [text(label.span) for label in cycles["forever"].calls] == ["forever(x)"] && isempty(cycles["spin"].calls)
        @test all(
            name -> cycles[name].confidence == Confidence.definite,
            ("endless_var", "forever", "spin"),
        ) && cycles["bounce"].confidence == Confidence.possible
        @test [text(label.span) for label in cycles["bounce"].calls] == ["bounce(x)"]
        # Unit that ends gets no verdict; nor does stand-in unit whose declared and model signatures end.
        bounce, endless = only(methods(MODULE.bounce)),
        infer(only(methods(MODULE.bounce)), Tuple{typeof(MODULE.bounce),Float64})
        @test isnothing(
            first(
                Corset.Inference.endless_verdict(
                    bounce,
                    Tuple{typeof(MODULE.bounce),Int},
                    infer(bounce, Tuple{typeof(MODULE.bounce),Int}),
                ),
            ),
        )
        @test isnothing(
            first(
                Corset.Inference.endless_verdict(
                    bounce, Tuple{typeof(MODULE.bounce),IntStandIn}, endless
                ),
            ),
        )
    end
    @testset "engine infers only for rule whose findings or fixes read inference or effects" begin
        # `effects` stage reads inference units and `lifecycle` reads effects, so their rules need inference too.
        stages = (
            Corset.Facts.Stage.inference,
            Corset.Facts.Stage.effects,
            Corset.Facts.Stage.lifecycle,
        )
        rules = [entry.name for entry in Corset.Rules.REGISTRY if entry.fix_stage in stages]
        causes(level::Corset.Config.Level.T)::Set{String} = Set(
            spot.cause for spot in Corset.Engine.check(
                CASE;
                flags=Corset.Config.Flags(;
                    levels=[string(rule) => level for rule in rules]
                ),
            ).blind_spots
        )
        push!(LOAD_PATH, CASE)
        try
            @test "untyped method no call reaches" in causes(Corset.Config.Level.warn)
            @test !("untyped method no call reaches" in causes(Corset.Config.Level.allow))
        finally
            pop!(LOAD_PATH)
        end
    end
    @testset "method store" begin
        facts, spots, units, runtime = infer_package(
            PACKAGE,
            FILES,
            StoreRequest(UInt8[], false, realpath(CASE); tally=true),
            nothing,
        )
        fresh, saved = units.typed, saved_store!(something(runtime))
        kept = stored_keys(saved, unit_summary!)
        stored(code::TypedCode)::Bool = entry_key(code.site.method, code.signature) in kept
        named(codes)::Vector{String} =
            sort!(unique([source_name(code.site.method) for code in codes]))
        @test facts.failing == FACTS.failing &&
            facts.disruptions == FACTS.disruptions &&
            spots == SPOTS &&
            isnothing(last(infer_package(PACKAGE, FILES, nothing, nothing)))
        # Store keeps closures, keyword bodies and generated code, but no generated instance on closure type.
        @test named(code for code in fresh if !stored(code)) ==
            ["generated_apply", "regenerated"]
        again = infer_package(
            PACKAGE, FILES, StoreRequest(saved, false, realpath(CASE); tally=true), nothing
        )
        @test again[1].failing == facts.failing &&
            again[1].disruptions == facts.disruptions &&
            again[2] == spots &&
            stored_keys(saved_store!(something(again[4])), unit_summary!) == kept &&
            !any(stored, again[3].typed)
        # Run after edit builds package facts from edited files; method sites read their text.
        run_on(files::AbstractVector{<:SyntaxFile}, store::Vector{UInt8}) = infer_package(
            Corset.Package.package_facts(PACKAGE.modules, files),
            files,
            StoreRequest(store, false, realpath(CASE); tally=true),
            nothing,
        )
        run_without_store(files::AbstractVector{<:SyntaxFile}) = infer_package(
            Corset.Package.package_facts(PACKAGE.modules, files),
            files,
            nothing,
            nothing,
        )
        refreshed(
            files::AbstractVector{<:SyntaxFile}, store::Vector{UInt8}
        )::Vector{String} =
            named(code for code in run_on(files, store)[3].typed if stored(code))
        # Edit outside method lines keeps summaries; edit in its lines invalidates that method alone.
        # Edit changes text only: loaded methods keep their code, so callers stay stored (`stale` changes code input).
        edited(change::Function) = [
            basename(file.path) == "callees.jl" ?
            Corset.Syntax.parse_file(file.path, change(file.text), file.role) : file for
            file in FILES
        ]
        appended, doubled = edited(text -> text * "\n"),
        edited(text -> replace(text, "2x\n" => "2x # doubled\n"))
        both = edited(
            text -> replace(
                text, "2x\n" => "2x # doubled\n", "x + 1\n" => "x + 1 # plus one\n"
            ),
        )
        @test isempty(refreshed(appended, saved)) &&
            refreshed(doubled, saved) == ["step_of"]
        # Two-function edit reruns summaries of edited units alone: callers read code, which comment keeps.
        @test refreshed(both, saved) == ["increment", "step_of"]
        # Store run counts units by outcome (`Tally`): cold store infers each unit, rerun serves each unit with entry.
        # Unit whose inference gives no code has entry but no typed code, so counts compare with store entries.
        tallied(
            counted::Union{Nothing,Corset.Inference.StoreRuntime}
        )::Dict{Outcome.T,Int} = something(store_context(something(counted)).tally).units
        only_in(counts::Dict{Outcome.T,Int}, outcomes::Outcome.T...)::Bool = all(
            outcome -> outcome in outcomes || counts[outcome] == 0, instances(Outcome.T)
        )
        cold, served = tallied(runtime), tallied(again[4])
        @test cold[Outcome.new] == length(kept)
        @test cold[Outcome.entryless] == count(!stored, fresh)
        @test cold[Outcome.entryless] > 0
        @test only_in(cold, Outcome.new, Outcome.entryless)
        @test served[Outcome.stored] == cold[Outcome.new]
        @test served[Outcome.entryless] == cold[Outcome.entryless]
        @test only_in(served, Outcome.stored, Outcome.entryless)
        # Text edit changes source of edited units: their summaries count `changed`.
        retexted = tallied(run_on(doubled, saved)[4])
        @test retexted[Outcome.changed] > 0
        @test retexted[Outcome.changed] + retexted[Outcome.stored] == cold[Outcome.new]
        @test only_in(retexted, Outcome.stored, Outcome.changed, Outcome.entryless)
        # Store without effects records infers each unit with entry again when run needs records.
        recorded_run = tallied(
            last(
                infer_package(
                    PACKAGE,
                    FILES,
                    StoreRequest(saved, true, realpath(CASE); tally=true),
                    nothing,
                ),
            ),
        )
        @test recorded_run[Outcome.record] == cold[Outcome.new]
        @test only_in(recorded_run, Outcome.record, Outcome.entryless)
        # Line gives units per outcome and seconds of inferred ones.
        sample = Tally()
        tally!(sample, Outcome.stored, 0.0)
        tally!(sample, Outcome.same, 1.25)
        tally!(sample, Outcome.same, 0.5)
        @test tally_line(sample) ==
            "corset: inference units 1 stored, 0 new (0.000 s), 0 record (0.000 s), 2 same (1.750 s), 0 changed (0.000 s), 0 entryless (0.000 s)"
        @test length(store_context(something(run_on(both, saved)[4])).fresh) == count(
            code ->
                stored(code) && source_name(code.site.method) in ("increment", "step_of"),
            fresh,
        )
        # Rerun after edit gives answer of run without store.
        @test all(
            files -> repr(run_on(files, saved)[1:2]) == repr(run_without_store(files)[1:2]),
            (appended, doubled, both),
        )
        # Saved store whose inputs `change!` sets: units that read changed input infer again.
        function tampered(change!::Function)::Vector{UInt8}
            loaded = Corset.Inference.store_runtime(
                store_context(something(runtime)), saved
            )
            change!(loaded)
            io = IOBuffer()
            Salsa.save(io, loaded; version=STORE_VERSION)
            return take!(io)
        end
        inputs, derived = Salsa.Inspect.all_inputs_and_derived_vals(
            Salsa.storage(something(runtime))
        )
        input_args(input::Function)::Vector{Tuple} =
            [key.args for key in keys(inputs) if key isa Salsa.InputKey{typeof(input)}]
        # Method whose code changed invalidates callers that read it, through `map` too.
        stale(name::String)::Vector{UInt8} = tampered(
            loaded -> set_method_code!(
                loaded,
                method_id(only(methods(getglobal(MODULE, Symbol(name))))),
                "stale",
            ),
        )
        @test refreshed(FILES, stale("increment")) == ["increment", "stepped"] &&
            refreshed(FILES, stale("step_of")) == ["mapped", "step_of"]
        # Code input change that keeps answer infers readers again to equal summary (`same`): early cutoff would skip them.
        kept_answer = tallied(run_on(FILES, stale("increment"))[4])
        @test kept_answer[Outcome.same] > 0
        @test kept_answer[Outcome.same] + kept_answer[Outcome.stored] == cold[Outcome.new]
        @test only_in(kept_answer, Outcome.stored, Outcome.same, Outcome.entryless)
        # Generator that gives other code invalidates summaries that read its output.
        @test refreshed(
            FILES,
            tampered(
                loaded -> foreach(
                    args -> set_generated_code!(loaded, args..., "stale"),
                    input_args(generated_code),
                ),
            ),
        ) == ["doubled", "redoubled"]
        # Generator that crashed earlier run gives no digest: its readers infer again, and store keeps none of them.
        mktempdir() do directory
            journal = Corset.Inference.Journal(
                open(journal_file(directory), "a"),
                Set("staged " * first(args) for args in input_args(generated_code)),
                Set{String}(),
            )
            _, _, rerun, kept_runtime = infer_package(
                PACKAGE, FILES, StoreRequest(saved, false, realpath(CASE)), journal
            )
            close(journal.io)
            readers = [code for code in rerun.typed if stored(code)]
            # Request without tally counts nothing.
            @test isnothing(store_context(something(kept_runtime)).tally)
            @test named(readers) == ["doubled", "redoubled"]
            @test isdisjoint(
                stored_keys(saved_store!(something(kept_runtime)), unit_summary!),
                [entry_key(code.site.method, code.signature) for code in readers],
            )
        end
        # Summary reads meaning of package names: callees, and types of signature and walked instances.
        reads(key::String)::Vector{String} = [
            only(read.args) for
            read in last(derived[Salsa.DerivedKey{typeof(unit_summary!)}((key,))]) if
            read isa Salsa.InputKey{typeof(name_meaning)}
        ]
        recorded(name::String)::Vector{String} = sort!(
            unique(
                read for
                code in fresh if stored(code) && source_name(code.site.method) == name
                for read in reads(entry_key(code.site.method, code.signature))
            ),
        )
        @test recorded("stepped") == ["call $MODULE.increment"] &&
            recorded("mapped") == ["call $MODULE.step_of"] &&
            recorded("radius_of") == ["type $MODULE.Circle"]
        @test all(
            inputs[Salsa.InputKey{typeof(name_meaning)}(args)].value ==
            get(meanings(PACKAGE), only(args), "") for args in input_args(name_meaning)
        )
        # Name whose meaning changed invalidates only summaries that read it: new method of `increment` reaches `stepped` alone.
        @test refreshed(
            FILES,
            tampered(
                loaded -> set_name_meaning!(loaded, "call $MODULE.increment", "stale")
            ),
        ) == ["stepped"]
        # Method gone from table reads empty input, so summary that read it infers again. Entry never reads method outside index.
        context, signature = store_context(something(runtime)),
        Corset.Cache.serialized(Tuple{Int})
        @test method_code_now!(context, "gone") ==
            method_file_now(context, "gone") ==
            method_text_now!(context, "gone") ==
            generated_code_now!(context, "gone", "gone", signature) ==
            file_digest_now(context, "/gone.jl") ==
            ""
        # Method without site gets one, and its lines give same digest.
        sited = minimum(
            id for (id, method) in context.index if
            haskey(context.sites, method) && !startswith(string(method.name), '#')
        )
        sited_method, sited_text = context.index[sited], method_text_now!(context, sited)
        delete!(context.sites, sited_method)
        @test !isempty(sited_text)
        @test method_text_now!(context, sited) == sited_text
        @test haskey(context.sites, sited_method)
        # Signature this world cannot rebuild reads empty input: deleted type, name bound to function, bytes cut short.
        id, ghost = minimum(keys(context.index)),
        Corset.Cache.serialized(Tuple{Haunted.Ghost})
        @test generated_code_now!(
            context, "ghost", id, renamed(ghost, "Ghost" => "Ghast")
        ) == ""
        @test generated_code_now!(
            context, "ghost", id, renamed(ghost, "Ghost" => "Gh0st")
        ) == ""
        @test generated_code_now!(context, "ghost", id, ghost[1:(end - 4)]) == ""
        # Query reads only entry this run made; store key without one throws.
        @test_throws "run made no inference entry of store key gone" unit_summary!(
            Corset.Inference.StoreRuntime(context), "gone"
        )
        for unindexed in (Redefined.f, Redefined.leveled)
            method = only(methods(unindexed))
            specialized = something(instance(method, Tuple{typeof(unindexed),Int}))
            files = Dict(string(method.file) => FILE)
            @test isnothing(
                Corset.Inference.dependency_methods!(context.memo, Any[specialized], files)
            )
        end
        @test_throws KeyError method_digests!(context.memo, [only(methods(Redefined.f))])
        @test isnothing(
            staged_record(
                context.memo,
                something(
                    instance(
                        only(methods(Redefined.leveled)),
                        Tuple{typeof(Redefined.leveled),Int},
                    ),
                ),
                nothing,
            ),
        )
        # Redefined method keeps its id, so stored entry finds it; its code digest changes.
        before = only(methods(Redefined.f))
        Core.eval(Redefined, :(f(x::Int) = 2))
        after = invokelatest(() -> only(methods(Redefined.f)))
        @test method_id(before) == method_id(after) &&
            code_digest(before, Set([Redefined])) != code_digest(after, Set([Redefined]))
        # Signature with intrinsic function (Mooncake `Val{add_int}`) has id and entry key.
        translate = only(methods(IntrinsicSignature.translate))
        @test method_id(translate) == digest(translate.sig) != method_id(before) &&
            entry_key(translate, translate.sig) != method_id(translate)
        # Memo hit allocates 0 to 64 bytes (tuple key); serializer input built on hit allocates 144, digest 2 KiB or more.
        @test (@allocated method_id(translate)) < 128
        @test (@allocated entry_key(translate, translate.sig)) < 128
        # Generator that gives other code for same signature changes staged digest.
        generated() = something(
            instance(
                only(methods(Redefined.leveled)), Tuple{typeof(Redefined.leveled),Int}
            ),
        )
        old = generated()
        Core.eval(Redefined, :(@generated leveled(x) = :(2)))
        @test staged_digest(old, Set([Redefined])) !=
            staged_digest(invokelatest(generated), Set([Redefined]))
        # Index holds methods of analyzed files only, keyword bodies and closures included.
        index = method_index(
            Dict(file.path => file for file in FILES), Set(PACKAGE.modules)
        )
        @test all(
            method -> any(file -> file.path == string(method.file), FILES), values(index)
        ) && length(index) > length(PACKAGE.methods)
        @test all(
            site -> haskey(
                Corset.Inference.StoreMemo(PACKAGE, index, realpath(CASE)).ids,
                site.method,
            ),
            PACKAGE.methods,
        )
        # Revise edits leave replaced methods of same id in table, and deleted ones; index names live method only.
        path = first(FILES).path
        replaced = Module()
        definitions = [
            include_string(replaced, "f(x::Int) = $value", path) for value in 1:20
        ]
        include_string(replaced, "g(x::Int) = 1", path)
        Base.delete_method(invokelatest(() -> only(methods(getglobal(replaced, :g)))))
        live = invokelatest(() -> only(methods(getglobal(replaced, :f))))
        index = method_index(Dict(path => first(FILES)), Set([replaced]))
        dead = Method[]
        Base.visit(
            method ->
                method.module === replaced &&
                method.dispatch_status == 0 &&
                push!(dead, method),
            Core.methodtable,
        )
        @test length(dead) == length(definitions) && only(values(index)) === live
        # Memo guard matches index, which store inputs read: digest of replaced or deleted method drops entry.
        memo = Corset.Inference.StoreMemo(PACKAGE, index, realpath(CASE))
        @test !any(method -> haskey(memo.ids, method), dead)
        @test haskey(memo.ids, live)
        @test length(method_digests!(memo, [live])) == 1
        # Result span past method lines in same file takes file scope; span in other analyzed file stores nothing.
        spanned(span::Corset.Facts.Span) = Inferred(
            Any,
            Tuple{Type,Type}[],
            Type[],
            Pair{Int,Union{BlindSpot,FailingCall}}[],
            nothing,
            [span => Tuple{}],
            false,
            false,
            Corset.Facts.Disruption[],
            Corset.Facts.HardArray[],
            Corset.Facts.NarrowingLoss[],
            Corset.Facts.StatefulIterate[],
            Corset.Facts.ElementValues[],
            Type[],
        )
        site = first(
            site for site in PACKAGE.methods if
            !isnothing(region(site)) && first(something(region(site))) > 1
        )
        hashes, owned = Dict(site.file.path => "digest"),
        Corset.Cache.Owned(
            Set([site.file.path, "/elsewhere.jl"]), dirname(dirname(site.file.path))
        )
        outside_region = Corset.Facts.Span(site.file.path, 1, 1, Precision.exact)
        framed = something(framed_result(site, spanned(outside_region), hashes, owned))
        @test framed.source ==
            Source("@root/src/" * basename(site.file.path), Scope.file, "digest")
        frame = Corset.Inference.entry_frame(framed.source, site)
        restored = Corset.Cache.deserialized(
            Inferred, IOBuffer(framed.bytes), frame, Corset.Cache.Roots()
        )
        @test first(only(restored.endless_calls)) == outside_region
        @test isnothing(
            framed_result(
                site,
                spanned(Corset.Facts.Span("/elsewhere.jl", 1, 1, Precision.exact)),
                hashes,
                owned,
            ),
        )
        # Span in file outside run keeps region scope.
        @test something(
            framed_result(
                site,
                spanned(Corset.Facts.Span("/dependency.jl", 1, 1, Precision.exact)),
                hashes,
                owned,
            ),
        ).source.scope == Scope.region

        @testset "store digests stop at previously crashed generator" begin
            failed_method = only(methods(MODULE.refused))
            ready_method = only(methods(MODULE.doubled))
            failed = something(instance(failed_method, Tuple{typeof(MODULE.refused),Int}))
            ready = something(instance(ready_method, Tuple{typeof(MODULE.doubled),Int}))
            failed_key = entry_key(failed_method, failed.specTypes)
            ready_key = entry_key(ready_method, ready.specTypes)
            staged_memo = Corset.Inference.StoreMemo(PACKAGE, context.index, realpath(CASE))
            mktempdir() do directory
                journal = open_journal(directory)
                try
                    push!(journal.crashed, "staged " * failed_key)
                    @test isnothing(
                        Corset.Inference.entry_digests!(
                            staged_memo, Method[], [failed, ready], journal
                        ),
                    )
                    @test isempty(records(directory))
                    @test !haskey(staged_memo.codes, ready_key)
                    available = something(
                        Corset.Inference.entry_digests!(
                            staged_memo, Method[], [ready], journal
                        ),
                    )
                    @test only(available.staged).key == ready_key
                finally
                    close(journal.io)
                end
            end
        end
    end
    @testset "crash journal" begin
        mktempdir() do directory
            @test isempty(records(directory)) && isempty(unfinished(records(directory)))
            @test_throws ArgumentError infer_package(
                PACKAGE, FILES, nothing, open_journal(directory)
            )
            journal = open_journal(directory)
            facts, spots, _, runtime = infer_package(
                PACKAGE, FILES, StoreRequest(UInt8[], false, realpath(CASE)), journal
            )
            # Each inference records start, then end.
            written = records(directory)
            @test isempty(crashed(written)) &&
                isempty(suspects(written)) &&
                isempty(unfinished(written)) &&
                stored_keys(saved_store!(something(runtime)), unit_summary!) ⊆
                Set(record.key for record in written if record.finished)
            @test count(record -> !record.finished, written) ==
                count(record -> record.finished, written)
            # Start without end is crash; next run gives that key blind spot and no inference.
            site = only(sites("scale"))
            key = entry_key(
                site.method,
                first(code.signature for code in TYPED if code.site.method === site.method),
            )
            record!(journal, start_record(key, method_label(site.method), true))
            close(journal.io)
            crash = only(unfinished(records(directory)))
            @test crash.key == key &&
                crash.label ==
                  "InferenceCases.scale at InferenceCases.jl:$(line_of("scale"))"
            # Kill during write leaves torn record; reading drops it and keeps earlier records.
            whole = length(records(directory))
            open(
                io -> write(io, [reinterpret(UInt8, [1000]); zeros(UInt8, 10)]),
                journal_file(directory),
                "a",
            )
            @test length(records(directory)) == whole &&
                only(unfinished(records(directory))).key == key
            open(io -> write(io, UInt8[1, 2]), journal_file(directory), "a")
            @test length(records(directory)) == whole
            again = open_journal(directory)
            @test again.crashed == Set([key]) && isempty(again.suspects)
            facts, spots, units, _ = infer_package(
                PACKAGE, FILES, StoreRequest(UInt8[], false, realpath(CASE)), again
            )
            close(again.io)
            @test only(
                spot.span for spot in spots if spot.cause == "inference crashed process"
            ) == site.span
            @test !any(
                code -> entry_key(code.site.method, code.signature) == key, units.typed
            )
            # Open cut torn tail, so records of run after it stay readable.
            @test length(records(directory)) > whole &&
                crashed(records(directory)) == Set([key])
        end
        # Crash in store entry costs entry only: next run keeps unit and its findings, and stores no summary of it.
        mktempdir() do directory
            journal = open_journal(directory)
            _, spots, _, runtime = infer_package(
                PACKAGE, FILES, StoreRequest(UInt8[], false, realpath(CASE)), journal
            )
            close(journal.io)
            key = first(
                sort!(collect(stored_keys(saved_store!(something(runtime)), unit_summary!)))
            )
            @test any(
                record -> record.key == "entry " * key && record.finished,
                records(directory),
            )
            again = Corset.Inference.Journal(
                open(journal_file(directory), "a"), Set(["entry " * key]), Set{String}()
            )
            _, again_spots, units, again_runtime = infer_package(
                PACKAGE, FILES, StoreRequest(UInt8[], false, realpath(CASE)), again
            )
            close(again.io)
            @test again_spots == spots && any(
                code -> entry_key(code.site.method, code.signature) == key, units.typed
            )
            @test key ∉ stored_keys(saved_store!(something(again_runtime)), unit_summary!)
        end
        # Crash beside other inferences: next run infers each inference in flight alone; each finishes.
        mktempdir() do directory
            journal = open_journal(directory)
            keys_in_flight = [
                entry_key(code.site.method, code.signature) for code in TYPED[1:2]
            ]
            foreach(
                key -> record!(journal, start_record(key, "in flight", false)),
                keys_in_flight,
            )
            close(journal.io)
            crash = unfinished(records(directory))
            @test [record.key for record in crash] == keys_in_flight && !any(record -> record.alone, crash)
            again = open_journal(directory)
            @test isempty(again.crashed) && again.suspects == Set(keys_in_flight)
            _, spots, units, _ = infer_package(
                PACKAGE, FILES, StoreRequest(UInt8[], false, realpath(CASE)), again
            )
            close(again.io)
            written = records(directory)
            @test !any(spot -> spot.cause == "inference crashed process", spots) &&
                isempty(crashed(written)) &&
                isempty(suspects(written))
            @test all(
                key -> any(
                    record -> record.key == key && !record.finished && record.alone,
                    written[3:end],
                ),
                keys_in_flight,
            )
            @test all(
                key -> any(
                    code -> entry_key(code.site.method, code.signature) == key,
                    units.typed,
                ),
                keys_in_flight,
            )
        end
        # Stderr of inference goes to crash log; normal end copies it to stderr.
        mktempdir() do directory
            empty = (
                Corset.Facts.InferenceFacts(
                    FailingCall[],
                    Corset.Facts.EndlessCycle[],
                    Corset.Facts.Disruption[],
                    Corset.Facts.HardArray[],
                    Corset.Facts.NarrowingLoss[],
                    Corset.Facts.AnnotationGuess[],
                    Corset.Facts.StatefulIterate[],
                    Corset.Facts.ElementValues[],
                    DataType[],
                ),
                Corset.Facts.BlindSpot{String}[],
                Corset.Inference.Units(
                    TypedCode[], Set{Method}(), Corset.Inference.StoredUnit[]
                ),
                nothing,
            )
            text = mktemp() do path, io
                result = redirect_stderr(io) do
                    Corset.Engine.journaled(
                        (journal, sink) -> (println(stderr, "inner note"); empty),
                        directory,
                        nothing,
                    )
                end
                close(io)
                @test result == empty
                read(path, String)
            end
            @test text == "inner note\n" &&
                read(log_file(directory), String) == "inner note\n"
            # Julia exception copies log text of its run too, then propagates.
            thrown = mktemp() do path, io
                redirect_stderr(io) do
                    @test_throws "inference failed" Corset.Engine.journaled(
                        (journal, sink) ->
                            (println(stderr, "failing note"); error("inference failed")),
                        directory,
                        nothing,
                    )
                end
                close(io)
                read(path, String)
            end
            @test thrown == "failing note\n"
        end
        # Stage line reaches stderr of caller while stage runs, past redirect to crash log.
        mktempdir() do directory
            mktemp() do path, io
                probe(journal::Corset.Inference.Journal, sink::Corset.Timings.Sink)::Tuple =
                    Corset.Timings.stage(() -> (read(path, String),), sink, "probe")
                # Note before journal stays in file stream buffer unless journal flushes it.
                noted() = (
                    println(stderr, "corset: note");
                    Corset.Engine.journaled(
                        probe, directory, Corset.Timings.stage_sink(stderr, false)
                    )
                )
                seen = redirect_stderr(noted, io)
                @test only(seen) == "corset: note\ncorset: stage probe started\n"
                @test isempty(read(log_file(directory), String))
            end
        end
    end
    @testset "package shape" begin
        parts = shape(PACKAGE, realpath(CASE))
        # Files count below root: copy of project keeps shape.
        whole(name::String)::Bool = any(startswith("piracy @root/src/$name "), parts)
        @test !any(contains(realpath(CASE)), parts)
        # Pirate method makes its file count whole; macro output counts through code of methods that hold it.
        @test whole("callees.jl") && !whole("macros.jl") && !whole("callers.jl")
        # Method on callee of other module counts by id (`@enum` defines `typemax`); package constructor and callable do not.
        foreign(signature::Type)::Bool = any(
            site ->
                site.method.sig == signature &&
                "foreign @root/src/$(basename(site.file.path)) $(method_id(site.method))" in
                parts,
            PACKAGE.methods,
        )
        @test foreign(Tuple{typeof(typemax),Type{MODULE.Mode}}) &&
            !foreign(Tuple{MODULE.Circle,Real}) &&
            allunique(parts)
        @test !any(
            startswith("foreign "), (part for part in parts if contains(part, "callers.jl"))
        )
        # Meanings: ids of package methods per callee, layout per type.
        meant = meanings(PACKAGE)
        @test meant["call $MODULE.increment"] ==
              short(digest([method_id(only(methods(MODULE.increment)))])) &&
            meant["type $MODULE.Circle"] == short(type_layout(MODULE.Circle))
        @test haskey(meant, "new $MODULE.Circle") && haskey(meant, "call $MODULE.Circle")
        @test dispatch_name(Tuple{typeof(Core.kwcall),NamedTuple,typeof(sin),Int}) ==
              (:call => typeof(sin).name) &&
            dispatch_name(Tuple{Type{Int},Int}) == (:new => Int.name)
        @test isnothing(dispatch_name(Tuple{Type{T},Int} where {T})) &&
            isnothing(dispatch_name(Tuple{Function,Int})) &&
            isnothing(dispatch_name(Tuple{}))
        # Name with `#` counts: user writes `var"#hash"`; lowering names closure.
        closure = x -> x
        closure_module = parentmodule(typeof(closure))
        @test isnothing(package_callee(dispatch_name(Tuple{typeof(sin)}), Set([MODULE])))
        @test package_callee(
            dispatch_name(Tuple{typeof(closure)}), Set([closure_module])
        ) ==
            "call $closure_module.$(stable_name(closure_module, typeof(closure).name.singletonname))"
        # Name with `#` and no lowering counter takes `#S` prefix (`stable_name`).
        @test package_callee(
            dispatch_name(Tuple{typeof(Layered.var"#hash"),Int}), Set([Layered])
        ) == "call $Layered.#S#hash"
        # Types: field types of package structs count; self-reference stops.
        types(type::Type)::Set{Core.TypeName} = (
            found=Set{Core.TypeName}();
            package_types!(found, IdDict{Any,Bool}(), type, Set([Layered]));
            found
        )
        @test types(Tuple{typeof(sin),Vector{Layered.Outer}}) ==
              Set([Layered.Outer.name, Layered.Inner.name]) &&
            types(Tuple{typeof(sin),Layered.Node}) == Set([Layered.Node.name])
        @test isempty(types(Tuple{typeof(sin),Int})) &&
            types(Tuple{typeof(sin),Layered.var"#Hashed"}) ==
              Set([Layered.var"#Hashed".name])
        # Splatted argument (`xs::Inner...`) names its element type.
        @test types(Tuple{typeof(sin),Vararg{Layered.Inner}}) == Set([Layered.Inner.name])
        # Callable struct has layout; type of named function has none.
        @test types(Tuple{typeof(sin),Layered.Callable}) == Set([Layered.Callable.name]) &&
            isempty(types(Tuple{typeof(sin),typeof(Layered.read_chain)}))
        callable = short(type_layout(Layered.Callable))
        Core.eval(Layered, :(struct Callable <: Function
            payload::String
        end))
        @test invokelatest(() -> short(type_layout(Layered.Callable))) != callable
        # Code digest reads package bindings: constant of package submodule too.
        layered = Set([Layered, Layered.Other, Layered.Sub, Layered.Sub.Deep])
        lowered(reader::Function)::Core.CodeInfo =
            Base.uncompressed_ast(only(methods(reader)))
        reads(reader::Function)::Vector{String} = package_reads(lowered(reader), layered)
        whole(reads::Vector{String})::Bool = any(startswith("module "), reads)
        @test binding_text(Layered.Sub, :C) in reads(Layered.read_constant) &&
            binding_text(Layered, :Sub) in reads(Layered.read_constant) &&
            !whole(reads(Layered.read_constant))
        @test binding_text(Layered.Sub, :C) in reads(Layered.read_global) &&
            binding_text(Layered, :Inner) in reads(Layered.read_here) &&
            binding_text(Layered.Sub.Deep, :D) in reads(Layered.read_deep)
        @test !any(
            whole ∘ reads, (Layered.read_global, Layered.read_here, Layered.read_deep)
        ) && isempty(package_reads(lowered(Layered.read_constant), Set([Redefined])))
        # Module in slot hides field name, so code reads module whole, submodules too.
        @test module_text(Layered.Sub, layered) in reads(Layered.read_alias) &&
            module_text(Layered.Sub, layered) != module_text(Layered.Sub.Deep, layered)
        # Log macro passes module to log calls only: code reads no binding of it. Other read of same code still counts.
        @test !whole(reads(Layered.read_logged)) &&
            module_text(Layered.Sub, layered) in reads(Layered.read_logged_alias)
        @test !(module_text(Layered, layered) in reads(Layered.read_logged_alias))
        # Other `invokelatest` target can read binding through module.
        @test module_text(Layered.Sub, layered) in reads(Layered.read_latest)
        # Premises of `LOG_CALLS`: no constant propagation into logger lookup; message handler reads module through `invokelatest` only.
        @test only(methods(Base.CoreLogging.current_logger_for_env)).constprop == 0x02
        handled = Base.uncompressed_ast(
            only(
                methods(
                    Base.bodyfunction(
                        only(methods(Base.CoreLogging.handle_message_nothrow))
                    ),
                ),
            ),
        )
        loads = Dict(
            position => statement.id for (position, statement) in enumerate(handled.code) if
            statement isa Core.SlotNumber
        )
        passed = something(findfirst(==(:_module), handled.slotnames))
        function latest(call::Any)::Bool
            callee =
                call isa Expr && call.head === :call ?
                constant_value(handled, call.args[1]) : nothing
            keyword = !isnothing(callee) && something(callee) === Core.kwcall
            called = keyword ? constant_value(handled, call.args[3]) : callee
            return !isnothing(called) && any(
                entry -> entry === something(called),
                (Base.invokelatest, Base.invokelatest_gr),
            )
        end
        @test all(handled.code) do statement
            call =
                statement isa Expr && statement.head === :(=) ? statement.args[2] :
                statement
            all(
                read ->
                    read.second != passed ||
                    (latest(call) && any(argument -> argument === read.first, call.args)),
                slot_reads(statement, loads),
            )
        end
        # Phi node keeps operands in vector: load there is read too.
        @test slot_reads(
            Core.PhiNode(Int32[1, 2], Any[Core.SSAValue(4), 1]), Dict(4 => 2)
        ) == [Core.SSAValue(4) => 2]
        # Module inside constant container counts whole: index can reach it. Bits element type holds none.
        held(value::Any)::Set{Module} = held_modules(value, layered)
        # Whole module counts modules in its constant containers.
        # Testset calls see latest world, so each read comes before its redefinition.
        contained = module_text(Layered.Sub, layered)
        @test contained in reads(Layered.read_contained)
        Core.eval(Layered.Other, :(const C = 6))
        @test invokelatest(module_text, Layered.Sub, layered) != contained
        # Name with `#` counts: alias reads it by computed symbol.
        hidden = invokelatest(module_text, Layered.Sub, layered)
        @test hidden in invokelatest(reads, Layered.read_hidden)
        Core.eval(Layered.Sub, :(const $(Symbol("#C")) = 8))
        @test invokelatest(module_text, Layered.Sub, layered) != hidden
        @test module_text(Layered.Sub, layered) in reads(Layered.read_held) &&
            held(Layered.MODULES) == Set([Layered.Sub, Layered.Sub.Deep])
        @test isempty(held(Layered.NUMBERS)) &&
            isempty(held(Layered.Outer)) &&
            isempty(held((Base, Layered.Inner(1))))
        # Walk compiles nothing for container of new element type: about 4 KB. Generator closures compiled 6 MB.
        wrapped = Dict(:key => Layered.Wrapped(Layered.Sub))
        @test @allocated(held_modules(wrapped, layered)) < 10_000
        @test held_modules(wrapped, layered) == Set([Layered.Sub])
        # Walk keeps own stack: linked list deeper than call stack holds no module. Shared part counts once: 2^64 paths, 64 objects.
        @test isempty(held(foldl((next, _) -> Layered.Node(next), 1:200_000; init=nothing)))
        @test isempty(
            held(foldl((inner, _) -> Layered.Twin(inner, inner), 1:64; init=1))
        ) && held(Layered.Twin(Layered.Twin(Layered.Sub, 1), 2)) == Set([Layered.Sub])
        # Deep plain constant counts by value without recursion; shared part counts once (2^64 paths).
        @test binding_text(Layered, :CHAIN) in reads(Layered.read_chain) &&
            constant_text(Layered.CHAIN) != constant_text(something(Layered.CHAIN.next))
        @test binding_text(Layered, :SHARED) in reads(Layered.read_shared) &&
            constant_text(Layered.SHARED) != constant_text(Layered.SHARED.left)
        # Enum value inside constant counts by value: redefined constant changes code digest of reader.
        @test constant_text((MODULE.fast,)) != constant_text((MODULE.slow,)) &&
            constant_text(Layered.Twin(MODULE.fast, 1)) !=
              constant_text(Layered.Twin(MODULE.slow, 1))
        configured = code_digest(only(methods(Layered.read_config)), layered)
        Core.eval(Layered, :(const CONFIG = (crawl,)))
        @test invokelatest(code_digest, only(methods(Layered.read_config)), layered) !=
            configured
        # Lowering puts globals in own statements; nodes that hold operands count too.
        returned = copy(lowered(Layered.read_deep))
        returned.code[end] = Core.ReturnNode(GlobalRef(Layered.Sub, :C))
        @test !(binding_text(Layered.Sub, :C) in reads(Layered.read_deep)) &&
            binding_text(Layered.Sub, :C) in package_reads(returned, layered)
        # Phi node keeps its operands in vector.
        returned.code[end] = Core.PhiNode(Int32[1], Any[GlobalRef(Layered.Sub, :C)])
        @test binding_text(Layered.Sub, :C) in package_reads(returned, layered)
        @test binding_text(Layered, :absent) == "$Layered.absent" &&
            binding_text(MODULE, :counter) == "$MODULE.counter global $(digest(Int))"
        @test constant_text(MODULE.Circle) != constant_text(MODULE.Wrap) &&
            constant_text(+) == "Base.+"
        @test constant_text(Union{Int,String}) == digest(Union{Int,String}) &&
            constant_text(Int) != constant_text(Int32)
        # `Vararg` tuple type has no field count, so layout reads parameters only.
        @test constant_text(Tuple{Vararg{Int}}) !=
            constant_text(Tuple{Vararg{Float64}}) !=
            constant_text(Tuple{Int,Vararg{Float64}}) !=
            constant_text(NTuple)
        @test constant_text(1) != constant_text(2) &&
            constant_text("a") != constant_text("b") &&
            constant_text((:a,)) != constant_text((:b,))
        @test constant_text(MODULE.fast) != constant_text(MODULE.slow) &&
            constant_text((1, ("a", 'b'))) != constant_text((1, ("a", 'c')))
        @test plain_digest(Layered.light) != plain_digest(Layered.dark)
        @test plain_digest(reinterpret(Layered.Triple, (0x01, 0x02, 0x03))) !=
            plain_digest(reinterpret(Layered.Triple, (0x01, 0x02, 0x04)))
        @test plain_digest(reinterpret(Layered.Gauge, 0x01)) !=
              plain_digest(reinterpret(Layered.Gauge, 0x02)) &&
            plain_digest(big(1)) != plain_digest(big(2))
        # Value of other type counts by type: run can change mutable value.
        @test constant_text([1]) == constant_text([2]) != constant_text([1.0]) &&
            constant_text((1, [2])) == constant_text((1, [3]))
        @test constant_text(MODULE.Wrap(1)) != constant_text(MODULE.Wrap(2)) &&
            constant_text(MODULE.Wrap([1])) == constant_text(MODULE.Wrap([2]))
        @test constant_text(Redefined.Partial()) == plain_digest(Redefined.Partial()) &&
            constant_text(Ref(1)) == constant_text(Ref(2)) &&
            isnothing(plain_digest([1]))
        # Struct that edit redefines serializes as before; its layout differs.
        point = Redefined.Point
        Core.eval(Redefined, :(struct Point
            x::Float64
        end))
        redefined = invokelatest(getglobal, Redefined, :Point)
        @test digest(point) == digest(redefined) &&
            constant_text(point) != constant_text(redefined)
    end
    @testset "gensyms and package types" begin
        closure = typeof(x -> x)
        @test holds_gensym(closure) &&
            holds_gensym(Union{Int,closure}) &&
            holds_gensym(Vector{closure}) &&
            holds_gensym(Tuple{closure,T} where {T})
        @test !holds_gensym(typeof(sin)) &&
            !holds_gensym(Vector{Int}) &&
            !holds_gensym(TypeVar(:T))
        named(type::Any)::Bool = names_package!(IdDict{Any,Bool}(), type, Set([MODULE]))
        @test named(Union{Int,MODULE.Wrap{Int}}) &&
            named(Vector{T} where {T<:MODULE.Shape}) &&
            named(Tuple{Vararg{MODULE.Shape}})
        @test !named(Tuple{Vararg}) && !named(Vector{Int}) && !named(1)
        # `names_package!` walks parameters without cycle guard: bound that names own variable must stay invalid.
        @test_throws UndefVarError Core.eval(
            Module(), :(struct Holder{T<:AbstractVector{T}} end)
        )
        @test_throws UndefVarError Core.eval(
            Module(), :(held(x::T) where {T<:AbstractVector{T}} = x)
        )
    end
    @testset "lowering counter" begin
        # Lowering numbers gensyms per module (keyword body, temporary slot, macro hygiene): edit that adds one renumbers
        # later ones. Store keys of unedited methods skip the number.
        methods_below = quote
            kw(x::Int; by::Int=1) = x + by
            mapped(xs::Vector{Int}) = map(x -> x + 1, xs)
            locked(guard::ReentrantLock, xs::Vector{Int}) = @lock guard copy(xs)
            bounded(xs::Vector{<:Real}) = sum(xs)
        end
        loaded(added::Expr)::Module = redirect_stderr(
            () -> Core.eval(
                Relowered,
                Expr(:module, true, :Twice, Expr(:block, added, methods_below.args...)),
            ),
            devnull,
        )
        functions(mod::Module)::Vector{Symbol} = [
            name for name in names(mod; all=true) if isdefined(mod, name) &&
                getglobal(mod, name) isa Function &&
                !(name in (:eval, :include, :added))
        ]
        function store_keys(mod::Module)::Vector{Tuple{Int,String,String}}
            found = Tuple{Int,String,String}[]
            for name in functions(mod), method in methods(getglobal(mod, name))
                method.module === mod && push!(
                    found,
                    (Int(method.line), method_id(method), code_digest(method, Set([mod]))),
                )
            end
            return sort!(found)
        end
        callees(mod::Module)::Vector{Union{Nothing,String}} = sort!(
            [
                package_callee(:call => typeof(getglobal(mod, name)).name, Set([mod]))
                for name in functions(mod)
            ];
            by=string,
        )
        texts(mod::Module)::Vector{String} =
            sort!([binding_text(mod, name) for name in functions(mod)])
        before = loaded(:(added(xs::Vector{Int}) = sum(xs)))
        # Anonymous type variable of edit (`#s1`) renumbers one of `bounded`.
        after = loaded(:(added(xs::Vector{<:Integer}) = sum(x -> 2x, xs)))
        @test invokelatest(functions, before) != invokelatest(functions, after)
        @test invokelatest(store_keys, before) == invokelatest(store_keys, after)
        @test invokelatest(callees, before) == invokelatest(callees, after)
        @test invokelatest(texts, before) == invokelatest(texts, after)
        # Type variable keeps user name; anonymous one loses counter, and shared stable name keeps structure.
        anonymous(name::String)::UnionAll =
            (variable=TypeVar(Symbol(name), Real); UnionAll(variable, Vector{variable}))
        @test digest(anonymous("#s1")) ==
            digest(anonymous("#s875")) !=
            digest(anonymous("T"))
        @test digest(anonymous("#s1")) != digest(anonymous("#s1x")) &&
            Corset.Cache.serialized(anonymous("#s1")) !=
              Corset.Cache.serialized(anonymous("#s2"))
        @test digest(anonymous("T#1")) != digest(anonymous("T#2")) &&
            digest(anonymous("#s1")) != digest(anonymous("#s"))
        function paired(same::Bool)::UnionAll
            first_variable, second_variable = TypeVar(Symbol("#s1")), TypeVar(Symbol("#s2"))
            return UnionAll(
                first_variable,
                UnionAll(
                    second_variable,
                    same ? Pair{first_variable,first_variable} :
                    Pair{first_variable,second_variable},
                ),
            )
        end
        @test digest(paired(true)) != digest(paired(false))
        # Closure names count per function, so two closures of one function keep two names.
        @test stable_name(Relowered, Symbol("#f##0#f##1")) !==
            stable_name(Relowered, Symbol("#f##2#f##3"))
        # Distinct names stay distinct: counter becomes rank among names of same shape.
        distinct = Core.eval(
            Relowered, :(module Distinct
            struct $(Symbol("#1")) end
            struct $(Symbol("#2")) end
            struct $(Symbol("#999999999999999999999999")) end
            struct $(Symbol("#١")) end
            global $(Symbol("#1#x"))::Int = 1
            global $(Symbol("#2#x"))::Int = 2
            first_read() = $(Symbol("#1#x"))
            second_read() = $(Symbol("#2#x"))
            end)
        )
        function distinct_keys(mod::Module)::Vector{String}
            reads = [
                code_digest(only(methods(getglobal(mod, name))), Set([mod])) for
                name in (:first_read, :second_read)
            ]
            types = [
                digest(getglobal(mod, Symbol(name))) for
                name in ("#1", "#2", "#999999999999999999999999", "#١")
            ]
            return [
                types...,
                binding_text(mod, Symbol("#1#x")),
                binding_text(mod, Symbol("#2#x")),
                reads...,
            ]
        end
        distinct_found = invokelatest(distinct_keys, distinct)
        types, globals, reads = distinct_found[1:4],
        distinct_found[5:6],
        distinct_found[7:8]
        @test allunique(types) && allunique(globals) && allunique(reads)
        # Name that module lacks never meets ranked name: `var"#_#1"` once fell back to text that `var"#1"` ranks to.
        @test invokelatest(
            () ->
                digest(GlobalRef(distinct, Symbol("#1"))) !=
                digest(GlobalRef(distinct, Symbol("#_#1"))),
        )
        @test invokelatest(
            () ->
                stable_name(distinct, Symbol("#1")) !==
                stable_name(distinct, Symbol("#R1##")),
        )
        # Rank stays once given: lower counter defined later in session takes next rank.
        grown = Core.eval(Relowered, :(module Grown
        ;struct $(Symbol("#2")) end;
        end))
        given = stable_name(grown, Symbol("#2"))
        Core.eval(grown, :(struct $(Symbol("#1")) end))
        @test invokelatest(stable_name, grown, Symbol("#2")) === given &&
            invokelatest(stable_name, grown, Symbol("#1")) !== given
        # Symbol literals and type parameters are values: their counter stays.
        @test digest(Symbol("#1")) != digest(Symbol("#2")) &&
            digest(Val{Symbol("#1")}) != digest(Val{Symbol("#2")})
        literals = Core.eval(Relowered, :(module Literals
        ;first_literal() = $(QuoteNode(Symbol("#1")));
        second_literal() = $(QuoteNode(Symbol("#2")));
        end))
        @test code_digest(only(methods(literals.first_literal)), Set([literals])) !=
            code_digest(only(methods(literals.second_literal)), Set([literals]))
    end
    @testset "failing call helpers" begin
        helper(callee::Any)::Bool = first(throw_helper(callee))
        @test helper(throw) && helper(error) && helper(rethrow)
        # Builtin, function without methods, and function that returns for some argument types are no helpers.
        @test !helper(Core.tuple) && !helper(MODULE.declared) && !helper(MODULE.single)
        # Threads share verdicts: second lookup reads cache, so edges are same object.
        shared = HelperVerdicts()
        @test first(helper_verdict!(shared, error)) &&
            helper_verdict!(shared, error)[2] === helper_verdict!(shared, error)[2]
        # Each signature infers once per unit: second statement reads typed code, so edges grow once.
        codes, edges, method = IdDict{Any,Union{Nothing,Core.CodeInfo}}(),
        Any[],
        only(methods(MODULE.single))
        code = typed_code!(codes, edges, method, method.sig)
        grown = length(edges)
        @test typed_code!(codes, edges, method, method.sig) === code &&
            length(edges) == grown &&
            length(codes) == 1
        @test isnothing(
            typed_code!(codes, edges, method, Tuple{typeof(MODULE.single),Float64})
        ) && length(codes) == 2
        # Signature that misses method gives no code.
        @test isnothing(
            infer(only(methods(MODULE.single)), Tuple{typeof(MODULE.single),Float64})
        )
        @test callable(Core.Const(sin)) === sin && callable(Type{Int}) === Int
        @test callable(Type{MODULE.Wrap{T}} where {T}) === MODULE.Wrap
        @test isnothing(callable(Type{<:MODULE.Wrap})) && isnothing(callable(Function))
        @test callee_text(MODULE.Wrap, MODULE) == "Wrap" &&
            callee_text(Union{Int,String}, MODULE) == "Union{Int64, String}"
        # Parametric type callee once printed as bare `Array`; source spells `Vector{Float64}`.
        @test callee_text(Vector{Float64}, MODULE) == "Vector{Float64}" &&
            callee_text(sin, MODULE) == "sin"
        @test callee_text(MODULE.Wrap{Int}, Main) == "$(nameof(MODULE)).Wrap{Int64}"
        @test model_type(
            Tuple{
                typeof(sin),
                FloatStandIn,
                ArrayStandIn{IntStandIn,2},
                MODULE.Circle{FloatStandIn},
            },
        ) == Tuple{typeof(sin),Float32,Matrix{Int32},MODULE.Circle{Float32}}
        @test model_type(DenseStandIn{FloatStandIn,1}) == Vector{Float32} &&
            model_type(FunctionStandIn) == FunctionStandIn
        # Open stand-ins model as families; variable bound models too, so view of stand-in models as view of `Array`.
        slice = Tuple{Base.Slice{Base.OneTo{Int}},Int}
        view_type = SubArray{T,1,P,slice,true} where {T,P<:ArrayStandIn{<:Any,2}}
        @test model_type(ArrayStandIn{<:Real,1}) == Vector{<:Real} &&
            model_type(ArrayStandIn) == Array
        @test model_type(Union{Nothing,ArrayStandIn{Float64,1}}) ==
            Union{Nothing,Vector{Float64}}
        @test model_type(view_type) == (SubArray{T,1,P,slice,true} where {T,P<:Matrix}) &&
            !holds_stand_in(model_type(view_type))
        @test holds_stand_in(view_type) &&
            holds_stand_in(ArrayStandIn{<:Any,1}) &&
            !holds_stand_in(Vector{<:Real})
        # Struct family settles; abstract type and tuple family do not. Named tuple family once threw on bound test.
        @test settled(ArrayStandIn{<:Any,1}) &&
            settled(view_type) &&
            settled(Int) &&
            settled(Vector{<:Real})
        @test !settled(AbstractVector) &&
            !settled(NTuple{N,Int} where {N}) &&
            !settled(Any) &&
            !settled(Tuple{T} where {T})
        @test settled(NamedTuple{names,T} where {names,T<:Tuple}) &&
            !settled(Type{T} where {T}) &&
            !settled(Union{Int,String})
    end
    @testset "output type" begin
        # Result types `DataType`, `UnionAll`, `Union` and `Union{}` give one output type, so its callers compile once.
        kinds = Function[
            flag::Bool -> 1,
            flag::Bool -> Base.inferencebarrier(Int[])::Vector,
            flag::Bool -> flag ? 1 : nothing,
            flag::Bool -> error("never returns"),
        ]
        outputs = [something(infer(only(methods(f)), Tuple{typeof(f),Bool})) for f in kinds]
        @test [typeof(output.returned) for output in outputs] == [DataType, UnionAll, Union, Core.TypeofBottom]
        @test allequal(typeof, outputs)
        with, without = (
            Corset.Inference.JobOutput(
                first(outputs), Corset.Inference.CallVerdict[], Any[], endless, Any[]
            ) for endless in (Confidence.possible, nothing)
        )
        @test typeof(with) === typeof(without)
        @test isconcretetype(typeof(with))
    end
    @testset "nested library tuple" begin
        # `argextype` asserted on nested library tuple of `cglobal` (FFTW corpus run).
        code = only(code_typed(symbol_and_length, (Vector{Int},); optimize=false))[1]
        instance = Base.method_instance(symbol_and_length, (Vector{Int},))
        parameters = Core.Compiler.sptypes_from_meth_instance(instance)
        call = only(
            call for call in statement_call.(code.code) if
            !isnothing(call) && any(argument -> argument isa Expr, call.args)
        )
        @test isempty(
            reached(single_calls(code, instance, Dict{String,Corset.Facts.SyntaxFile}()))
        ) && code_argextype(call.args[2], code, parameters) == Tuple{Symbol,String}
        @test_throws ErrorException code_argextype(
            Expr(:call, GlobalRef(Base, :identity), 1), code, parameters
        )
        # Raw `argextype` outside `Widening` would assert again; effects stage reads IR through its own `value_type`.
        root = joinpath(pkgdir(Corset), "src")
        files = [
            joinpath(directory, file) for (directory, _, names) in walkdir(root) for
            file in names if endswith(file, ".jl")
        ]
        raw = [
            file for file in files if !startswith(file, joinpath(root, "Effects")) &&
                file != joinpath(root, "Widening.jl") &&
                occursin("CC.argextype(", read(file, String))
        ]
        @test isempty(raw)
    end
end
