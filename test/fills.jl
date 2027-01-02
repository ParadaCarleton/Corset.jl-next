using Test: @test, @testset
using Corset: Corset
using Corset.Facts: Role, forms
using Corset.Facts.Fills: bound_names, fill_of

"""Loops that fill `out`, each with comprehension that states same values."""
const FITTING = [
    "for x in xs\n    push!(out, 2x)\nend" => "2x for x in xs",
    "for x in xs\n    y = half(x)\n    isnothing(y) && continue\n    push!(out, y)\nend" => "y for x in xs for y in (half(x),) if !isnothing(y)",
    "for x in xs\n    x > 1 || continue\n    x > 2 || x < 2 || continue\n    push!(out, x)\nend" => "x for x in xs if x > 1 && (x > 2 || x < 2)",
    "for x in xs\n    x > 3 && x < 5 && continue\n    if x == 6\n        continue\n    end\n    push!(out, x)\nend" => "x for x in xs if !(x > 3 && x < 5) && !(x == 6)",
    "for x in xs\n    (x == 1 || x == 2) && continue\n    x == 3 || push!(out, x)\nend" => "x for x in xs if !(x == 1) && !(x == 2) && !(x == 3)",
    "for x in xs\n    if iseven(x)\n        x > 2 && push!(out, x)\n    end\nend" => "x for x in xs if iseven(x) && x > 2",
    "for x in xs\n    for y in 1:x, z in 1:y\n        y > 1 && push!(out, (x, y, z))\n    end\nend" => "(x, y, z) for x in xs for y in 1:x for z in 1:y if y > 1",
    "for x in xs\n    a, b = x, 2x\n    b > 2 || continue\n    push!(out, a => b)\nend" => "a => b for x in xs for (a, b) in ((x, 2x),) if b > 2",
    "for x in xs\n    a, b = x, 2x\n    c = x + 1\n    x > 1 || continue\n    push!(out, (a, b, c))\nend" => "(a, b, c) for x in xs for (a, b) in ((x, 2x),) for c in (x + 1,) if x > 1",
    # Name no guard reads shares clause with other one; name guard tests keeps its own.
    "for x in xs\n    a = x + 1\n    b = x + 2\n    x > 1 || continue\n    push!(out, (a, b))\nend" => "(a, b) for x in xs for (a, b) in ((x + 1, x + 2),) if x > 1",
    "for x in xs\n    a = half(x)\n    b = x + 2\n    isnothing(a) && continue\n    push!(out, (a, b))\nend" => "(a, b) for x in xs for a in (half(x),) for b in (x + 2,) if !isnothing(a)",
    # Second binding reads first one: each takes its own clause.
    "for x in xs\n    a = x + 1\n    b = 2a\n    x > 1 || continue\n    push!(out, b)\nend" => "b for x in xs for a in (x + 1,) for b in (2a,) if x > 1",
    # `!` of Base predicate drops; other value can have type with own `!`.
    "for x in xs\n    !isodd(x) && continue\n    push!(out, x)\nend" => "x for x in xs if isodd(x)",
    "for x in xs\n    !Flag() && continue\n    push!(out, x)\nend" => "x for x in xs if !(!Flag())",
    # Known macros give value only: literal `r"a"` is macro call too.
    "for x in xs\n    occursin(r\"[1-3]\", string(x)) && continue\n    push!(out, @view(xs[1:1]))\nend" => "@view(xs[1:1]) for x in xs if !occursin(r\"[1-3]\", string(x))",
    "for x in xs\n    x = x + 1\n    x > 2 || continue\n    push!(out, x)\nend" => "x for x in xs for x in (x + 1,) if x > 2",
    # Loop variable of inner loop is new name, so assignment to it starts from value of that loop.
    "for x in xs\n    for x in 1:x\n        x = x + 1\n        x > 2 || continue\n        push!(out, x)\n    end\nend" => "x for x in xs for x in 1:x for x in (x + 1,) if x > 2",
]

"""Loops that do other work than fill `out`, or whose comprehension would lose element type."""
const OTHER = [
    "for x in xs\n    push!(out, x)\n    x > 2 && break\nend",
    "for x in xs\n    x > 2 && return out\n    push!(out, x)\nend",
    "for x in xs\n    push!(out, @return_item(x))\nend",
    "for x in xs\n    push!(out, length(out))\nend",
    "for x in xs\n    length(out) > 2 && continue\n    push!(out, x)\nend",
    "for x in xs\n    (picked = x) < 0 && continue\n    push!(out, picked)\nend",
    "for x in xs\n    println(x)\n    push!(out, x)\nend",
    "for x in xs\n    push!(out, x, x)\nend",
    "for x in xs\n    push!(other, x)\nend",
    "for x in xs\n    append!(out, x)\nend",
    "for x in xs\n    y::Int = x\n    push!(out, y)\nend",
    "for x in xs\n    other[1] = x\n    push!(out, x)\nend",
    "for x in xs\n    if x > 1\n        push!(out, x)\n    else\n        push!(out, 2x)\n    end\nend",
    "for x in xs\nend",
    "for outer last_seen in xs\n    push!(out, 1)\nend",
    "for x in xs\n    last_seen += x\n    push!(out, x)\nend",
    "for x in xs\n    x > 1 ? push!(out, x) : nothing\nend",
    "for x in xs\n    if x > 1\n    end\nend",
    # Assignment changes local of function around loop.
    "for x in xs\n    last_seen = x\n    push!(out, last_seen)\nend",
    "for x in xs\n    getx = () -> x\n    x = x + 1\n    isodd(x) || continue\n    push!(out, getx())\nend",
    # Inner loop keeps value of outer name between its iterations; comprehension would start each one anew.
    "for x in xs\n    total = 0\n    for y in 1:x\n        total = total + y\n        push!(out, total)\n    end\nend",
    "for x in xs\n    for y in 1:x\n        x = x + y\n        x > 2 || continue\n        push!(out, x)\n    end\nend",
    "for x in xs\n    low, high = 0, x\n    for y in 1:x\n        low = low + y\n        push!(out, (low, high))\n    end\nend",
    # Three nested bindings: inference gives up on element type.
    "for x in xs\n    a = half(x)\n    isnothing(a) && continue\n    b = half(a)\n    isnothing(b) && continue\n    c = half(b)\n    isnothing(c) && continue\n    push!(out, c)\nend",
]

"""Source of function that runs `body` between start and return of `out`."""
wrapped(body::AbstractString)::String = """
function run(xs, other)
    last_seen = 0
    out = Any[]
    $(replace(body, "\n" => "\n    "))
    return out
end
"""

"""Fill of first loop in function around `body`."""
function fill_text(
    body::AbstractString; bound::AbstractSet{String}=Set{String}()
)::Union{Nothing,Corset.Facts.Fills.Fill}
    file = Corset.Syntax.parse_file("fills.jl", wrapped(body), Role.package)
    return fill_of(file, first(forms(file, "for")), "out", bound)
end

"""Value of function around `body` for five numbers."""
function run_loop(body::AbstractString)::Vector
    mod = Module()
    Core.eval(mod, :(half(x) = iseven(x) ? x ÷ 2 : nothing))
    Core.eval(mod, :(struct Flag end))
    Core.eval(mod, :(Base.:!(::Flag) = false))
    f = Core.eval(mod, Meta.parse(wrapped(body)))
    return Base.invokelatest(f, [1, 2, 3, 4, 6, 8], [0])
end

@testset "fill loop as comprehension" begin
    for (loop, text) in FITTING
        fill = fill_text(loop)
        @test !isnothing(fill)
        isnothing(fill) && continue
        @test fill.text == text
        @test fill.stepwise == (count(" for ", " " * text) > 1 || contains(text, " if "))
        @test run_loop("out = [$(fill.text)]") == run_loop(loop)
        @test run_loop("out = Any[$(fill.text)]") == run_loop(loop)
    end
    for loop in OTHER
        @test isnothing(fill_text(loop))
    end
end

@testset "bindings after last guard stay statements, comments stay with their step" begin
    loop = """
for x in xs # each number
    # Odd number has no half.
    y = half(x)
    isnothing(y) && continue
    low = y - 1 # below
    high = y + 1
    # Both ends.
    push!(out, (low, #= inner =# high))
end"""
    fill = fill_text(loop)
    @test fill.text == join(
        [
            "",
            "        # below",
            "        # Both ends.",
            "        let",
            "            low = y - 1",
            "            high = y + 1",
            "            (low, #= inner =# high)",
            "        end",
            "        # each number",
            "        for x in xs",
            "        # Odd number has no half.",
            "        for y in (half(x),)",
            "        if !isnothing(y)",
            "    ",
        ],
        "\n",
    )
    @test fill.bound == Set(["x", "y", "low", "high"])
    @test run_loop("out = [$(fill.text)]") ==
        run_loop("out = Any[$(fill.text)]") ==
        run_loop(loop) ==
        [(0, 2), (1, 3), (2, 4), (3, 5)]
end

@testset "assignment in other loop of function leaves fill alone" begin
    file = Corset.Syntax.parse_file(
        "fills.jl",
        """
function run(xs)
    for x in xs
        y = 2x
        println(y)
    end
    out = Int[]
    for x in xs
        y = 3x
        y > 3 || continue
        push!(out, y)
    end
    return out
end
""",
        Role.package,
    )
    @test fill_of(file, last(forms(file, "for")), "out", Set{String}()).text ==
        "y for x in xs for y in (3x,) if y > 3"
end

@testset "comment inside retained binding appears once" begin
    loop = "for x in xs\n    y = #= keep with assignment =# x\n    push!(out, y)\nend"
    fill = fill_text(loop)
    @test count("#= keep with assignment =#", fill.text) == 1
    @test occursin("y = #= keep with assignment =# x", fill.text)
    @test run_loop("out = [$(fill.text)]") == run_loop(loop)
end

@testset "long guard run keeps its order in one filter" begin
    guards = ["x != $limit || continue" for limit in 1:40]
    loop = "for x in xs\n    " * join([guards; "push!(out, x)"], "\n    ") * "\nend"
    fill = fill_text(loop)
    expected = join(("x != $limit" for limit in 1:40), " && ")
    @test occursin("if $expected", fill.text)
    @test run_loop("out = [$(fill.text)]") == run_loop(loop)
end

@testset "fill inputs accept string views and integer bounds" begin
    body = SubString("for x in xs\n    push!(out, x)\nend")
    file = Corset.Syntax.parse_file("fills.jl", wrapped(body), Role.package)
    fill = fill_of(file, only(forms(file, "for")), SubString("out"), Set{String}())
    @test fill.text == "x for x in xs"
    @test Corset.Facts.Fills.text_at(file, UInt16(1):UInt16(8)) == "function"
end

@testset "value converts to stated element type" begin
    # Prefix operator: `-x::Real` asserts `x` alone.
    for (value, expected) in (
        "x / 3" => "convert(Real, x / 3)::Real",
        "-x" => "convert(Real, -x)::Real",
        "(x, 1)" => "convert(Real, (x, 1))::Real",
    )
        file = Corset.Syntax.parse_file("value.jl", "$value; Real", Role.package)
        block = only(Corset.Facts.children_of(file.tree))
        node, type = Corset.Facts.children_of(block)
        @test Corset.Facts.Fills.converted(file, node, type) == expected
    end
end

@testset "names that package binds take no Base meaning" begin
    file = Corset.Syntax.parse_file(
        "names.jl",
        """
using Printf: @sprintf
using Base: @goto as @views
import Base.@goto as @inbounds
import Base.@show
import Other.@assert
using Tools: @view, @other as @coalesce
macro r_str(text)
    return :(return 0)
end
isodd(x) = Flag()
""",
        Role.package,
    )
    bound = bound_names([file])
    @test filter(startswith('@'), bound) ==
        Set(["@view", "@coalesce", "@views", "@inbounds", "@assert", "@r_str"])
    for value in ("@view(xs[1:1])", "r\"a\"", "@coalesce(x, 1)", "@inbounds(done)")
        loop = "for x in xs\n    push!(out, $value)\nend"
        @test !isnothing(fill_text(loop))
        @test isnothing(fill_text(loop; bound))
    end
    @test !isnothing(
        fill_text("for x in xs\n    push!(out, @sprintf(\"%d\", x))\nend"; bound)
    )
    guarded = "for x in xs\n    !isodd(x) && continue\n    push!(out, x)\nend"
    @test fill_text(guarded; bound).text == "x for x in xs if !(!isodd(x))"
    @test isnothing(fill_text(guarded; bound=Set(["!"])))
    argument = Corset.Syntax.parse_file("not.jl", "f(!, x) = !x\n", Role.package)
    @test "!" in bound_names([argument])
end

@testset "renamed macro import binds its alias" begin
    file = Corset.Syntax.parse_file(
        "macros.jl",
        "import Base.@view as @inspect\nusing Base: @inbounds as @unchecked",
        Role.package,
    )
    bound = bound_names([file])
    @test filter(startswith('@'), bound) == Set(["@inspect", "@unchecked"])
    loop = "for x in xs\n    push!(out, @view(xs[1:1]))\nend"
    @test !isnothing(fill_text(loop; bound))
end

@testset "keyword argument is no assignment" begin
    for value in (
        "g(x; k=1)",
        "g(k=x)",
        "g(#= keyword =# k=x)",
        "(g)(k=x)",
        "factory()(k=x)",
        "g(x, k=1)",
        "A.g(k=x)",
        "T{Int}(k=x)",
        "g.(k=x)",
        "(k=x, l=1)",
        "(#= field =# k=x, l=1)",
        "(; k=x)",
    )
        body = "for x in xs\n    push!(out, $value)\nend"
        @test fill_text(body).text == "$value for x in xs"
    end
    for value in (
        "g((k = x))",
        "g((#= assignment =# k = x))",
        "(k = x)(1)",
        "g(x, (k = 1))",
        "[k = x]",
        "((k = x), 1)",
        "x + (k = 1)",
        "!(k = x)",
        "-(k = x)",
    )
        body = "for x in xs\n    push!(out, $value)\nend"
        @test isnothing(fill_text(body))
    end
end
