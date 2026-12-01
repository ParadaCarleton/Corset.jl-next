# Revise loads before package so it tracks it.
using Revise: Revise
using Corset: Corset
using Corset.Facts: Facts, MethodSite, PackageFacts, signature_text
using Logging: Logging
using Test: @test, @testset, @test_throws

"""Package text with module `name` and `body`: lines past module line match for every name."""
package_text(name::String, body::String)::String = "module $name\n$body\nend\n"

"""Package directory under `parent` named `name` with `body`; returns directory."""
function write_package(parent::String, name::String, body::String)::String
    root = joinpath(parent, name)
    mkpath(joinpath(root, "src"))
    write(joinpath(root, "Project.toml"), "name = \"$name\"\nuuid = \"$(Base.UUID(rand(UInt128)))\"\n")
    write(joinpath(root, "src", "$name.jl"), package_text(name, body))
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

"""
Site as text without package name: file name, position past module line (`package_text`), precision and signature.
Positions skip module line, whose length differs by package name.
"""
function site_text(site::MethodSite, name::String)::String
    start = ncodeunits("module $name\n")
    return replace("$(basename(site.span.file)) $(site.span.first_byte - start):$(site.span.last_byte - start) $(site.span.precision) $(signature_text(site.method))", name => "PKG")
end

"""Method sites and overwrites of `facts` as text, without package name."""
facts_text(facts::PackageFacts, name::String)::Vector{String} = [
    ["site " * site_text(site, name) for site in facts.methods];
    ["overwrite " * site_text(earlier, name) * " by " * site_text(later, name) for (earlier, later) in facts.overwrites]
]

"""Writes `body` to package at `root` and makes Revise evaluate change; fails when Revise sees no change of its file."""
function revise!(root::String, body::String)::Nothing
    name = basename(root)
    path = joinpath(root, "src", "$name.jl")
    write(path, package_text(name, body))
    # Queue can hold entries of other packages, such as files of deleted directory: wait for this file.
    queued()::Bool = @lock Revise.revise_lock any(((data, file),) -> samefile(joinpath(Revise.basedir(data), file), path), Revise.revision_queue)
    for _ in 1:100
        queued() && break
        sleep(0.05)
    end
    queued() || error("Revise saw no change of $root")
    Revise.revise(; throw = true)
    return nothing
end

const START = """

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

"""Edits in order, each a function of previous body: name and new body."""
const STEPS = [
    # One line above moves every definition; inner constructor sits one line below `struct`.
    "line above" => body -> "# added\n" * body,
    "body edit" => body -> replace(body, "z = y + 1" => "z = y + 2"),
    # Blank line inside body: Revise evaluates nothing, so method lines go stale inside definition.
    "blank inside" => body -> replace(body, "    b = a * 2\n" => "\n    b = a * 2\n"),
    # Second copy spans lines and calls functions: line map of surviving copy pairs each statement.
    "duplicate" => body -> body * "\nfunction near(x::Float64)\n    y = abs(x)\n    return y < 1\nend\n",
    # Deleting first copy makes Revise evaluate surviving copy again, from current text.
    "first copy gone" => body -> replace(body, "near(x::Float64) = 1\n" => ""),
    "lines above again" => body -> "# one\n# two\n" * body,
    "deleted" => body -> replace(body, "plain(x) = x + 1\n" => ""),
    # Revise keys records by signature object: other type variable name gives other key, same signature.
    "renamed type variable" => body -> body * "\nparam(x::T) where {T} = 1\nparam(x::S) where {S} = 2\n",
]

@testset "Revise session facts match fresh load" begin
    mktempdir(@__DIR__; prefix = ".jl_") do parent
        warm = write_package(parent, "WarmRevised", START)
        loaded_facts(warm)
        body = START
        for (index, (step, edit)) in enumerate(STEPS)
            body = edit(body)
            revise!(warm, body)
            cold = write_package(parent, "ColdRevised$index", body)
            @testset "$step" begin
                # Type names print through module bindings: newest world sees package loaded in this call.
                @test Base.invokelatest(facts_text, loaded_facts(warm), "WarmRevised") == Base.invokelatest(facts_text, loaded_facts(cold), "ColdRevised$index")
            end
        end
    end
end

@testset "Revise session code from lost text fails" begin
    mktempdir(@__DIR__; prefix = ".jl_") do parent
        # Surviving copy reads its own line, so its code differs from copy that ran from record; no text holds it.
        body = "\nmarked(x::Float64) = 1\n"
        warm = write_package(parent, "LostRevised", body)
        loaded_facts(warm)
        body *= "marked(x::Float64) = @__LINE__\n"
        revise!(warm, body)
        body = replace(body, "marked(x::Float64) = 1\n" => "")
        revise!(warm, body)
        revise!(warm, "# moved\n" * body)
        @test_throws "code fits no recorded definition" loaded_facts(warm)
    end
end
