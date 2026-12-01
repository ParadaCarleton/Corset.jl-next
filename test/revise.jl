# Revise loads before package so it tracks it.
using Revise: Revise
using Corset: Corset
using Corset.Facts: Facts, MethodSite, PackageFacts, signature_text
using Logging: Logging
using Test: @test, @testset, @test_throws

"""Package directory under `parent` named `name`: module file includes `files` (name and text) in order."""
function write_package(parent::String, name::String, files::Vector{Pair{String, String}})::String
    root = joinpath(parent, name)
    mkpath(joinpath(root, "src"))
    write(joinpath(root, "Project.toml"), "name = \"$name\"\nuuid = \"$(Base.UUID(rand(UInt128)))\"\n")
    write(joinpath(root, "src", "$name.jl"), "module $name\n" * join("include(\"$file\")\n" for (file, _) in files) * "end\n")
    for (file, text) in files
        write(joinpath(root, "src", file), text)
    end
    return root
end

"""Package facts of package at `root`, loaded with `root` on load path; logs of failed precompile go."""
function loaded_facts(root::String)::PackageFacts
    sources = Corset.Discovery.discover(root; environment = nothing)
    loaded = Logging.with_logger(Logging.NullLogger()) do
        pushfirst!(LOAD_PATH, dirname(root))
        try
            Corset.Package.load(sources)
        finally
            popfirst!(LOAD_PATH)
        end
    end
    isempty(loaded.errors) || error("$root does not load: $(first(loaded.errors).primary.text)")
    return something(loaded.facts)
end

"""`loaded_facts` of `root` while Revise tracks no new package, as in session without Revise."""
function untracked_facts(root::String)::PackageFacts
    packages, includes = copy(Base.package_callbacks), copy(Base.include_callbacks)
    filter!(callback -> callback !== Revise.watch_package_callback, Base.package_callbacks)
    filter!(callback -> callback !== Revise.watch_includes, Base.include_callbacks)
    try
        return loaded_facts(root)
    finally
        append!(empty!(Base.package_callbacks), packages)
        append!(empty!(Base.include_callbacks), includes)
    end
end

"""
Lowered code of `method`; generated method gives none, since generator makes its code. Quoted code and log ids hold
lines of text that ran: Revise runs nothing on line shift, so text leaves them out.
"""
function body_text(method::Method)::String
    isdefined(method, :generator) && return "generated"
    return replace(string(Base.uncompressed_ast(method).code), r"\.jl:\d+" => ".jl:N", r"_[0-9a-f]{8}\b" => "_ID")
end

"""
Site as text without package name and closure numbers: file name, byte span, precision, signature, and lowered code
when `bodies`, so site that holds code of other definition differs.
"""
site_text(site::MethodSite, name::String, bodies::Bool)::String = replace(
    "$(basename(site.span.file)) $(site.span.first_byte):$(site.span.last_byte) $(site.span.precision) $(signature_text(site.method))" *
        (bodies ? " " * body_text(site.method) : ""),
    name => "PKG", r"#\d+" => "#N"
)

"""Method sites and overwrites of `facts` as text, without package name; `bodies` adds lowered code (`site_text`)."""
facts_text(facts::PackageFacts, name::String, bodies::Bool)::Vector{String} = [
    ["site " * site_text(site, name, bodies) for site in facts.methods];
    ["overwrite " * site_text(earlier, name, bodies) * " by " * site_text(later, name, bodies) for (earlier, later) in facts.overwrites]
]

"""Writes `text` to `file` of package at `root` and waits until Revise queues change; fails when Revise sees no change."""
function write_queued(root::String, file::String, text::String)::Nothing
    path = joinpath(root, "src", file)
    write(path, text)
    # Queue can hold entries of other packages, such as files of deleted directory: wait for this file.
    queued()::Bool = @lock Revise.revise_lock any(((data, name),) -> samefile(joinpath(Revise.basedir(data), name), path), Revise.revision_queue)
    for _ in 1:100
        queued() && break
        sleep(0.05)
    end
    queued() || error("Revise saw no change of $path")
    return nothing
end

"""Writes `text` to `file` of package at `root` and makes Revise evaluate change (`write_queued`)."""
function revise!(root::String, file::String, text::String)::Nothing
    write_queued(root, file, text)
    Revise.revise(; throw = true)
    return nothing
end

"""Package files (name and text), edits in order (file and function of its previous text), and code run after load."""
struct Scenario
    files::Vector{Pair{String, String}}
    edits::Vector{Pair{String, Function}}
    after_load::Function
end

Scenario(files::Vector{Pair{String, String}}, edits::Vector{Pair{String, Function}})::Scenario = Scenario(files, edits, (_::Module) -> nothing)

"""Edit that puts `text` above previous text."""
prepend(text::String)::Function = previous -> text * previous

"""Edit that replaces `old` by `new`; fails when previous text lacks `old`."""
replacing(old::String, new::String)::Function = previous -> (occursin(old, previous) || error("edit target missing: $old"); replace(previous, old => new))

"""Edit that puts `text` below previous text."""
append(text::String)::Function = previous -> previous * text

const MIXED = """

plain(x) = x + 1

function long(x)
    y = x * 2
    z = y + 1
    return z
end

function spread(x)
    a = x + 1
    b = a * 2
    return b
end

struct Inner
    Inner() = new()
end

Base.@kwdef struct Options
    size::Int = 1
end

keyword(x; scale = 2) = x * scale

for name in (:first_made, :second_made)
    @eval \$name(x) = x
end

near(x::Float64) = 1
"""

const SCENARIOS = [
    "mixed definitions" => Scenario(
        ["a.jl" => MIXED], Pair{String, Function}[
            # One line above moves every definition; inner constructor sits one line below `struct`.
            "a.jl" => prepend("# added\n"),
            "a.jl" => replacing("z = y + 1", "z = y + 2"),
            # Blank line inside body: Revise evaluates nothing, so method lines go stale inside definition.
            "a.jl" => replacing("    b = a * 2\n", "\n    b = a * 2\n"),
            # Second copy spans lines and calls functions: line map of surviving copy pairs each statement.
            "a.jl" => append("\nfunction near(x::Float64)\n    y = abs(x)\n    return y < 1\nend\n"),
            # Deleting first copy makes Revise evaluate surviving copy again, from current text.
            "a.jl" => replacing("near(x::Float64) = 1\n", ""),
            "a.jl" => prepend("# one\n# two\n"),
            "a.jl" => replacing("plain(x) = x + 1\n", ""),
            # Revise keys records by signature object: other type variable name gives other key, same signature.
            "a.jl" => append("\nparam(x::T) where {T} = 1\nparam(x::S) where {S} = 2\n"),
        ]
    ),
    # Load replaces first copy: package loads without precompile cache, and Revise holds no signatures until edit.
    "adjacent duplicates" => Scenario(["a.jl" => "f(x) = 1\nf(x) = 2\n"], Pair{String, Function}["a.jl" => prepend("# added\n")]),
    "duplicate in later file" => Scenario(
        ["a.jl" => "# a\nf(x::Int) = 1\n", "b.jl" => "# b\nf(x::Int) = 2\n"],
        Pair{String, Function}["b.jl" => append("# c\n"), "a.jl" => prepend("# top\n")]
    ),
    # Edit of file with replaced copy leaves live copy in file Revise never parsed.
    "live copy in unedited file" => Scenario(["a.jl" => "f(x::Int) = 1\n", "b.jl" => "\n\n\nf(x::Int) = 2\n"], Pair{String, Function}["a.jl" => prepend("# top\n")]),
    "generated function replaces method" => Scenario(["a.jl" => "f(x) = 1\n@generated f(x) = :(2)\n"], Pair{String, Function}[]),
    "method replaced from REPL" => Scenario(
        ["a.jl" => "f(x) = 1\n"], Pair{String, Function}["a.jl" => prepend("# top\n")], mod -> Core.eval(Main, :($mod.f(x) = 2))
    ),
    # Julia writes `Vararg{Int, 2}` as two parameters: both definitions make one signature.
    "vararg of fixed length" => Scenario(["a.jl" => "f(x::Int, y::Int) = 1\nf(xs::Vararg{Int, 2}) = 2\n"], Pair{String, Function}["a.jl" => prepend("# top\n")]),
    "struct without fields" => Scenario(["a.jl" => "struct Empty end\ng(x) = 1\n"], Pair{String, Function}["a.jl" => prepend("# added\n")]),
    "survivor moves down" => Scenario(
        ["a.jl" => "function near(x::Float64)\n    y = abs(x)\n    return y < 1\nend\nnear(x::Float64) = 1\n"],
        Pair{String, Function}["a.jl" => previous -> "# c1\n" * replace(previous, "near(x::Float64) = 1\n" => ""), "a.jl" => prepend("# c2\n")]
    ),
    "duplicate at old line" => Scenario(["a.jl" => "# comment\nf(x) = 1\n"], Pair{String, Function}["a.jl" => _ -> "f(x) = 1\nf(x) = 2\n"]),
    "same code in two submodules" => Scenario(
        ["a.jl" => "module Sub1\nf(x) = x + 1\nend\nmodule Sub2\nf(x) = x + 1\nend\n"], Pair{String, Function}["a.jl" => prepend("#\n"^10)]
    ),
    # Quoted code of macro body holds line nodes of text that ran.
    "macro body" => Scenario(
        ["a.jl" => "macro gen(name)\n    :(\$(esc(name))(x) = x)\nend\nfoo(x) = x\n"], Pair{String, Function}["a.jl" => replacing("foo(x)", "#\n#\n#\n#\n#\nfoo(x)")]
    ),
    "eval with splatted arguments" => Scenario(
        ["a.jl" => "for args in ((:(x::Int),), (:(x::Int), :(y::Int)))\n    @eval f(\$(args...)) = 1\nend\n"], Pair{String, Function}["a.jl" => prepend("# top\n")]
    ),
    "method from macro quote" => Scenario(
        ["a.jl" => "macro def_f(v)\n    quote\n        f(x) = x + \$(esc(v))\n    end\nend\n@def_f 1\n"], Pair{String, Function}["a.jl" => prepend("# top\n")]
    ),
    "last method of file deleted" => Scenario(
        ["b.jl" => "f(x) = 1\ng(x) = 1\n", "a.jl" => "f(x) = 2\n"], Pair{String, Function}["b.jl" => append("# t\n"), "a.jl" => _ -> "# removed\n"]
    ),
    "statements split over lines" => Scenario(
        ["a.jl" => "f(x::Float64) = 1\nfunction f(x::Float64)\n    a = x + 1; b = a * 2\n    return b\nend\n"],
        Pair{String, Function}["a.jl" => previous -> replace(previous, "f(x::Float64) = 1\n" => "", "a = x + 1; b = a * 2" => "a = x + 1\n    b = a * 2")]
    ),
    # Each lowering makes its own `Regex` object.
    "regex literal in survivor" => Scenario(
        ["a.jl" => "f(x::String) = false\nf(x::String) = occursin(r\"abc\", x)\n"],
        Pair{String, Function}["a.jl" => replacing("f(x::String) = false\n", ""), "a.jl" => prepend("# one\n# two\n")]
    ),
    # Revise evaluates new struct and keeps constructors of type it replaced.
    "struct field added" => Scenario(
        ["a.jl" => "struct Point\n    x::Int\nend\nfirst_of(p::Point) = p.x\n"], Pair{String, Function}["a.jl" => replacing("    x::Int\n", "    x::Int\n    y::Int\n"), "a.jl" => prepend("# top\n")]
    ),
    "kwdef default changed" => Scenario(
        ["a.jl" => "Base.@kwdef struct Options\n    size::Int = 1\nend\n"], Pair{String, Function}["a.jl" => prepend("# top\n"), "a.jl" => replacing("size::Int = 1", "size::Int = 2")]
    ),
    "docstring above method" => Scenario(
        ["a.jl" => "\"\"\"doc\"\"\"\ndocumented(x) = x\nplain(x) = 1\n"], Pair{String, Function}["a.jl" => prepend("# top\n"), "a.jl" => replacing("plain(x) = 1", "plain(x) = 2")]
    ),
    # Generated function stores code of its generator closure.
    "generated function moves" => Scenario(
        ["a.jl" => "@generated gen(x) = :(x)\nother(x) = 1\n"], Pair{String, Function}["a.jl" => prepend("# top\n"), "a.jl" => replacing("other(x) = 1", "other(x) = 2")]
    ),
    "default constructors move" => Scenario(["a.jl" => "struct Plain{T}\n    x::T\nend\nstruct Empty end\n"], Pair{String, Function}["a.jl" => prepend("# top\n# two\n")]),
    # Method of macro quote takes line in macro file, which Revise parsed; file that calls macro stays unparsed.
    "macro in other file" => Scenario(
        ["m.jl" => "macro make(name)\n    :(\$(esc(name))(x) = x)\nend\n", "a.jl" => "@make made\n"], Pair{String, Function}["m.jl" => prepend("# top\n")]
    ),
    "closure and keyword body" => Scenario(
        ["a.jl" => "outer(x; scale = 2) = map(y -> y * scale, x)\n"], Pair{String, Function}["a.jl" => prepend("# top\n"), "a.jl" => replacing("scale = 2", "scale = 3")]
    ),
    # No definition makes method of `__init__`: line of its code in `__init__` moves with text.
    "eval in init" => Scenario(
        ["a.jl" => "# c\nfunction __init__()\n    @eval made_at_init(x) = x\nend\n"], Pair{String, Function}["a.jl" => prepend("# top\n"), "a.jl" => replacing("# c\n", "# c\n# d\n")]
    ),
    # Surviving copy reads its own line: Revise runs it anew with record of older text.
    "survivor reads own line" => Scenario(
        ["a.jl" => "\nmarked(x::Float64) = 1\n"],
        Pair{String, Function}["a.jl" => append("marked(x::Float64) = @__LINE__\n"), "a.jl" => replacing("marked(x::Float64) = 1\n", ""), "a.jl" => prepend("# moved\n")]
    ),
    "duplicate in later file, earlier file edited" => Scenario(
        ["a.jl" => "# 1\n# 2\n# 3\nf(x::Int) = 1\n", "b.jl" => "f(x::Int) = 1\n"], Pair{String, Function}["a.jl" => prepend("# 0\n")]
    ),
    "inner constructors with same body" => Scenario(
        ["a.jl" => "struct Box\n    x::Int\n    Box(x::Int) = new(x)\n    Box(x::Float64) = new(x)\nend\n"], Pair{String, Function}["a.jl" => prepend("# top\n")]
    ),
    # Lowered code of macro method holds lines of macro body, which sit above line of macro call.
    "macro makes two methods" => Scenario(
        ["a.jl" => "macro two(name)\n    esc(quote\n        \$name(x::Int) = x\n        \$name(x::Float64) = x\n    end)\nend\n@two g\n"], Pair{String, Function}["a.jl" => prepend("# top\n")]
    ),
    "struct edit with callable" => Scenario(
        ["a.jl" => "struct Point\n    x::Int\nend\n(p::Point)(z) = p.x + z\n"], Pair{String, Function}["a.jl" => replacing("    x::Int\n", "    x::Int\n    y::Int\n")]
    ),
    "struct edit with method in other file" => Scenario(
        ["a.jl" => "struct Point\n    x::Int\nend\n", "b.jl" => "first_of(p::Point) = p.x\n"], Pair{String, Function}["a.jl" => replacing("    x::Int\n", "    x::Int\n    y::Int\n")]
    ),
    "closure captures new keyword" => Scenario(
        ["a.jl" => "outer(x; scale = 2) = map(y -> y * scale, x)\n"],
        Pair{String, Function}["a.jl" => replacing("outer(x; scale = 2) = map(y -> y * scale, x)", "outer(x; scale = 2, bias = 0) = map(y -> y * scale + bias, x)")]
    ),
    "earlier duplicate edited" => Scenario(["a.jl" => "f(x::Int) = 1\nf(x::Int) = 2\n"], Pair{String, Function}["a.jl" => replacing("f(x::Int) = 1", "f(x::Int) = 3")]),
    # Logging macros put line of call site in code.
    "logging macros in functions" => Scenario(
        ["a.jl" => "function check_input(x)\n    x < 0 && @warn \"negative\" x\n    return x\nend\nfunction note(x)\n    @info \"value\" x\n    return x\nend\nother(x) = 1\n"],
        Pair{String, Function}["a.jl" => prepend("# top\n"), "a.jl" => replacing("other(x) = 1", "other(x) = 2")]
    ),
    "structs from eval loop" => Scenario(["a.jl" => "for name in (:Foo, :Bar)\n    @eval struct \$name\n        x::Int\n    end\nend\n"], Pair{String, Function}["a.jl" => prepend("# comment\n")]),
    # Each method of template has same shape: order of template parts gives line of each.
    "eval template of same shapes" => Scenario(
        ["a.jl" => "for (f, g) in ((:foo, :bar),)\n    @eval begin\n        \$f(x::Int) = x + 1\n        \$g(x::Int) = x + 1\n    end\nend\n"], Pair{String, Function}["a.jl" => prepend("# comment\n")]
    ),
    "opaque closure" => Scenario(["a.jl" => "make(x) = Base.Experimental.@opaque y -> x + y\n"], Pair{String, Function}["a.jl" => prepend("# comment\n")]),
    # Revise runs `let` block anew: new closure type replaces old one.
    "generated function in let" => Scenario(["a.jl" => "let\n    @generated gl(x) = :(x + 1)\nend\n"], Pair{String, Function}["a.jl" => prepend("# comment\n")]),
    # Method of submodule function defined in parent module after submodule.
    "submodule between definitions" => Scenario(["a.jl" => "x = 1\nmodule Sub\n    f(x) = 1\nend\nSub.f(x) = 1\n"], Pair{String, Function}["a.jl" => prepend("# top\n")]),
    "loop that returns" => Scenario(["a.jl" => "function unreachable_tail(x)\n    while true\n        x > 0 && return x\n    end\nend\n"], Pair{String, Function}["a.jl" => prepend("# top\n")]),
    "local function of let" => Scenario(["a.jl" => "const F = let\n    local_fn(x::Int) = x\nend\nother(x) = 1\n"], Pair{String, Function}["a.jl" => prepend("# top\n")]),
    "structs without fields from eval loop" => Scenario(["a.jl" => "for name in (:Foo, :Bar)\n    @eval struct \$name end\nend\n"], Pair{String, Function}["a.jl" => prepend("# top\n# two\n")]),
    "generated survivor moves down" => Scenario(
        ["a.jl" => "f(x) = 1\n@generated function f(x)\n    y = :(x + 1)\n    return y\nend\n"],
        Pair{String, Function}["a.jl" => previous -> "# c1\n# c2\n" * replace(previous, "f(x) = 1\n" => ""), "a.jl" => prepend("# c3\n")]
    ),
]

# Edits after which session code differs from text: check fails and asks restart.
const DIVERGED = [
    # Revise sees same set of definitions and runs nothing: live method holds code of other line.
    "swapped duplicates" => Scenario(["a.jl" => "f(x::Int) = 1\nf(x::Int) = 2\n"], Pair{String, Function}["a.jl" => _ -> "f(x::Int) = 2\nf(x::Int) = 1\n"]),
    # Revise runs edited copy anew: it replaces copy of later file, which fresh load keeps live.
    "earlier copy edited, later file never parsed" => Scenario(["a.jl" => "f(x::Int) = 1\n", "b.jl" => "f(x::Int) = 2\n"], Pair{String, Function}["a.jl" => replacing("= 1", "= 3")]),
    # Revise defines `__init__` anew but does not call it: method it made keeps old code.
    "eval in init edited" => Scenario(
        ["a.jl" => "# c\nfunction __init__()\n    @eval made_at_init(x) = x\nend\n"], Pair{String, Function}["a.jl" => replacing("made_at_init(x) = x", "made_at_init(x) = x + 1")]
    ),
]

# Code that holds its own line (`@__LINE__`, logging macros) keeps line of text that ran: compare sites without code.
const LINE_READERS = Set(["survivor reads own line", "logging macros in functions"])

# Packages of all testsets: Revise revises deleted file of earlier testset at next `revise`, so delete them at end.
const PACKAGES = mktempdir(@__DIR__; prefix = ".jl_", cleanup = false)

# Each package has own name: Revise and precompile caches keep packages apart.
@testset "Revise session facts match fresh load: $label" for (index, (label, scenario)) in enumerate(SCENARIOS)
    let parent = mkpath(joinpath(PACKAGES, label))
        name = "Warm$index"
        warm = write_package(parent, name, scenario.files)
        loaded_facts(warm)
        Base.invokelatest(scenario.after_load, only(mod for (id, mod) in Base.loaded_modules if id.name == name))
        files = copy(scenario.files)
        # Step 0 compares load alone.
        for step in 0:length(scenario.edits)
            if step > 0
                file, edit = scenario.edits[step]
                position = findfirst(entry -> first(entry) == file, files)
                files[position] = file => edit(last(files[position]))
                revise!(warm, file, last(files[position]))
            end
            cold = write_package(parent, "Cold$(index)_$step", files)
            @testset "step $step" begin
                # Type names print through module bindings: newest world sees package loaded in this call.
                bodies = !(label in LINE_READERS)
                @test Base.invokelatest(facts_text, loaded_facts(warm), name, bodies) == Base.invokelatest(facts_text, untracked_facts(cold), "Cold$(index)_$step", bodies)
            end
        end
    end
end

@testset "Revise session that differs from text fails: $label" for (index, (label, scenario)) in enumerate(DIVERGED)
    let parent = mkpath(joinpath(PACKAGES, "diverged " * label))
        warm = write_package(parent, "Diverged$index", scenario.files)
        loaded_facts(warm)
        files = copy(scenario.files)
        for (file, edit) in scenario.edits
            position = findfirst(entry -> first(entry) == file, files)
            files[position] = file => edit(last(files[position]))
            revise!(warm, file, last(files[position]))
        end
        @test_throws "restart Julia" loaded_facts(warm)
    end
end

@testset "Revise edit that waits or failed fails" begin
    root = write_package(mkpath(joinpath(PACKAGES, "queue")), "Queued", ["a.jl" => "f(x) = 1\n"])
    other = write_package(mkpath(joinpath(PACKAGES, "queue-other")), "QueuedOther", ["a.jl" => "g(x) = 1\n"])
    loaded_facts(other)
    loaded_facts(root)
    # Queued and failed edits of other package leave check of this one alone.
    write_queued(other, "a.jl", "g(x) = 2\n")
    @test Base.invokelatest(facts_text, loaded_facts(root), "Queued", false) == ["site a.jl 1:8 exact Tuple{typeof(PKG.f), Any}"]
    write_queued(other, "a.jl", "g(x) = (\n")
    Logging.with_logger(Revise.revise, Logging.NullLogger())
    @test Base.invokelatest(facts_text, loaded_facts(root), "Queued", false) == ["site a.jl 1:8 exact Tuple{typeof(PKG.f), Any}"]
    write_queued(root, "a.jl", "f(x) = 2\n")
    @test_throws "waits for Revise" loaded_facts(root)
    write_queued(root, "a.jl", "f(x) = (\n")
    # Revise logs parse error and keeps it in its error queue.
    Logging.with_logger(Revise.revise, Logging.NullLogger())
    @test_throws "Revise failed to apply edit" loaded_facts(root)
    write_queued(other, "a.jl", "g(x) = 3\n")
    revise!(root, "a.jl", "f(x) = 3\n")
    @test Base.invokelatest(facts_text, loaded_facts(root), "Queued", false) == ["site a.jl 1:8 exact Tuple{typeof(PKG.f), Any}"]
end

"""Method that test line maps: defined at line of this file."""
mapped(x::Int)::Int = x

"""Method defined after `mapped`: definition that made `mapped` changed after it ran."""
remade(x::Int)::Int = x

"""Definition in `path` of `mapped` signature: code that ran with `mapped` line at `ran` holds it at `current` now."""
moved(path::String, ran::Int32, current::Int32)::Corset.Package.Definition = Corset.Package.Definition(
    path, @__MODULE__, Expr(:block, LineNumberNode(Int(current), Symbol(path)), :made),
    [Corset.Package.DefinedSignature(Tuple{typeof(mapped), Int}, [Expr(:block, LineNumberNode(Int(ran), Symbol(path)), :made)])]
)

@testset "Revise session lines of code made at run time" begin
    method = only(methods(mapped))
    path = string(method.file)
    @test Corset.Package.made_line(method, [moved(path, method.line, Int32(7))], Vector{Method}[]) == 7
    # Code that made method changed after it ran: method holds older code.
    later = Corset.Package.Definition(
        path, @__MODULE__, Expr(:block, LineNumberNode(7, Symbol(path)), :made),
        [Corset.Package.DefinedSignature(Tuple{typeof(remade), Int}, [Expr(:block, LineNumberNode(Int(method.line), Symbol(path)), :made)])]
    )
    @test_throws "changed after its code made it" Corset.Package.made_line(method, [later], [[only(methods(remade))]])
    @test Corset.Package.made_line(method, [moved(path, method.line + Int32(1), Int32(7))], Vector{Method}[]) == method.line
    # Two current lines held code of one line: code of other text ran there.
    @test_throws "ran at its line" Corset.Package.made_line(method, [moved(path, method.line, Int32(7)), moved(path, method.line, Int32(9))], Vector{Method}[])
end

@testset "splat of eval template takes shortest run of code that fits" begin
    current = Expr(:call, :f, Expr(Symbol("\$"), Expr(:..., :parts)), LineNumberNode(2, :x), :b)
    ran = Expr(:call, :f, LineNumberNode(9, :x), :a, LineNumberNode(5, :x), :b)
    shifts = Corset.Package.LineShift[]
    # Empty run pairs line 9, then fails at `a`: its pair leaves `shifts`.
    @test Corset.Package.pair_lines!(shifts, current, ran)
    @test shifts == [Corset.Package.LineShift(:x, 5, 2)]
    # No run fits: `c` matches no tail of code that ran.
    @test !Corset.Package.pair_lines!(Corset.Package.LineShift[], Expr(:call, :f, Expr(Symbol("\$"), Expr(:..., :parts)), :c), ran)
end

# Two methods on one line; first one deleted.
twin(x::Int)::Int = x; twin(x::Float64)::Int = 1
const DELETED = which(twin, (Int,))
Base.delete_method(DELETED)

@testset "Revise session code that fits no text fails" begin
    method = only(methods(mapped))
    other = moved("other.jl", Int32(1), Int32(2))
    table = Corset.Package.SessionTable(Set(["other.jl"]), [other])
    define = Corset.Package.Defines(1, other, only(other.signatures))
    # Plain definition in other file cannot make method of this file.
    @test_throws "method sits in other file" Corset.Package.defined_lines(method, define, table, Vector{Method}[])
    @test_throws "2 lines of current text keep order" Corset.Package.ordered_placed([Corset.Package.Candidate(method, 1, Int32[3, 4])])
    never_parsed = Corset.Package.SessionTable(Set{String}(), Corset.Package.Definition[])
    @test_throws "struct edit replaced" Corset.Package.kept_definitions([method], Corset.Package.Defines[], never_parsed, _ -> true, _ -> true, Vector{Method}[])
    parsed = Corset.Package.SessionTable(Set([string(method.file)]), [other])
    @test_throws "2 definitions of its signature, 1 methods" Corset.Package.kept_definitions([method], [define, define], parsed, _ -> false, _ -> false, Vector{Method}[])
    # Text at line of deleted method defines it, and no method of session sits there.
    text_at = (_, _) -> (node = :text,)
    @test_throws "file it never parsed still defines it" Corset.Package.session_placed(Method[], [DELETED], never_parsed, text_at)
    kept = which(twin, (Float64,))
    @test [placed.method for placed in Corset.Package.session_placed([kept], [DELETED], never_parsed, text_at)] == [kept]
    @test isempty(Corset.Package.session_placed(Method[], [DELETED], never_parsed, (_, _) -> (node = nothing,)))
    @test isempty(Corset.Package.session_placed(Method[], [DELETED], Corset.Package.SessionTable(Set([string(DELETED.file)]), Corset.Package.Definition[]), text_at))
end

"""Callable struct: function name is its type name."""
struct Callable <: Function end
(callable::Callable)(x::Int)::Int = x

const LOCAL_FUNCTION = let
    local_function(x::Int)::Int = x
end

@testset "closure methods of Revise session" begin
    @test Corset.Package.closure_method(only(methods(LOCAL_FUNCTION)))
    @test !Corset.Package.closure_method(only(methods(mapped)))
    @test !Corset.Package.closure_method(only(methods(Callable())))
    # Constructor signature starts with `Type{Callable}`.
    @test !Corset.Package.closure_method(only(methods(Callable)))
end

@testset "struct types that edit replaced" begin
    replaced = IdDict{Core.TypeName, Bool}()
    @test !Corset.Package.stale_type(Tuple{Vararg{Union{Int, Vector{T}} where {Int <: T <: Real}}}, replaced)
    @test !Corset.Package.stale_type(Tuple{Vararg}, replaced)
end

rm(PACKAGES; recursive = true)
