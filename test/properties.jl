# Fix properties with Supposition.jl: programs join UI case statements with spliced expressions, then fix at random tier.
# Set CORSET_PROPERTY_EXAMPLES to run more examples per property.

using Corset: Corset
using Corset.Facts:
    FactSet, Finding, Tier, Role, call_head, children_of, kind_name, parent_of
using Corset.Syntax: JS
using Supposition: Supposition, @check, @composed, Data, assume!
using Test: @test, @testset

const PROGRAM = "program.jl"
const EXAMPLES = parse(Int, get(ENV, "CORSET_PROPERTY_EXAMPLES", "1000"))
"""Shrunk failures replay first on next local run; git ignores directory."""
const EXAMPLE_DB = Supposition.DirectoryDB(joinpath(@__DIR__, "SuppositionDB"))
"""Module that statements lower in; lowering expands macros and runs nothing."""
const SANDBOX = Module(:Sandbox)

"""Findings of every rule on `text` as one package file, so rules for package code run too."""
findings_of(text::String)::Vector{Finding} = Corset.Engine.run_rules(
    FactSet(
        [Corset.Syntax.parse_file(PROGRAM, text, Role.package)],
        [PROGRAM],
        Corset.Facts.Ban[],
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
    ),
)

"""Edits one fix run applies to `findings` at `tier`."""
edits_of(findings::Vector{Finding}, tier::Tier.T)::Vector{Corset.Facts.Edit} =
    Corset.Fixes.applicable_edits(findings, tier)

"""`text` after one fix run at `tier`."""
fixed_once(text::String, tier::Tier.T)::String =
    Corset.Fixes.apply_edits(text, edits_of(findings_of(text), tier))

"""Whether `text` parses without errors."""
function parses(text::String)::Bool
    try
        JS.parseall(JS.SyntaxNode, text)
        return true
    catch error
        error isa JS.ParseError || rethrow()
        return false
    end
end

"""
Statements of `expression` that fail to lower, module bodies included. Failed macro expansion counts;
statement with macro defined outside program counts as lowered, since lowering cannot judge it.
"""
function lowering_errors(expression::Any)::Int
    expression isa Expr || return 0
    expression.head === :toplevel && return sum(lowering_errors, expression.args; init=0)
    expression.head === :module &&
        return lowering_errors(Expr(:toplevel, expression.args[end].args...))
    lowered = try
        Meta.lower(SANDBOX, expression)
    catch error
        error isa LoadError || rethrow()
        return error.error isa UndefVarError ? 0 : 1
    end
    return lowered isa Expr && lowered.head in (:error, :incomplete) ? 1 : 0
end

"""Whether Julia accepts `text`: it parses, and every statement lowers."""
accepted(text::String)::Bool = parses(text) && lowering_errors(Meta.parseall(text)) == 0

"""Whether assignment target `target` names method, as in `f(x) = …` or `f(x)::T where {T} = …`."""
names_method(target::Any)::Bool =
    target isa Expr && (
        target.head === :call ||
        target.head in (:where, :(::)) && names_method(target.args[1])
    )

"""
Index of body in `arguments` of `head` whose statements all drop their value; `0` for other heads.
Module and loop bodies come last: Julia 1.14 adds syntax version before module name. `try` holds `finally` fourth.
"""
dropping_body(head::Symbol, arguments::Vector{Any})::Int =
    if head in (:module, :for, :while)
        lastindex(arguments)
    elseif head === :try
        4
    else
        0
    end

"""Whether `argument` is string literal; interpolated string may run code, so it stays."""
is_string(argument::Any)::Bool = argument isa String

"""Whether each of `count` arguments of `head` drops its value, given whether whole expression drops its value."""
function dropped_arguments(head::Symbol, count::Int, dropped::Bool)::Vector{Bool}
    head in (:block, :toplevel) && return [index < count || dropped for index in 1:count]
    head in (:module, :for, :while) && return [index == count for index in 1:count]
    head === :try && return [index == 4 for index in 1:count]
    head in (:if, :elseif, :&&, :||, :let) &&
        return [index > 1 && dropped for index in 1:count]
    return fill(false, count)
end

"""Whether statement `value` is literal whose value Julia drops: number, string, character, symbol, `nothing`."""
dropped_literal(value::Any)::Bool =
    value isa Union{Number,String,Char,QuoteNode} || value === :nothing

"""Sole statement of one-statement block; other values stay."""
unblocked(value::Any)::Any =
    Meta.isexpr(value, :block) && length(value.args) == 1 ? only(value.args) : value

"""Rest of `&&` or `||` chain `value` after first term."""
rest(value::Expr)::Any =
    length(value.args) == 2 ? value.args[2] : Expr(value.head, value.args[2:end]...)

"""`&&` or `||` chain `value` with nested chain of same operator joined in: `a || (b || c)` gives `a || b || c`."""
joined(value::Expr)::Expr = Expr(
    value.head,
    Iterators.flatten(
        Meta.isexpr(term, value.head) ? term.args : (term,) for term in value.args
    )...,
)

"""`!` of condition `value`: double `!` drops, and `!` moves inside `&&` and `||`."""
function negated(value::Any)::Any
    Meta.isexpr(value, :call, 2) && value.args[1] === :! && return value.args[2]
    Meta.isexpr(value, :&&) && return joined(Expr(:||, map(negated, value.args)...))
    Meta.isexpr(value, :||) && return joined(Expr(:&&, map(negated, value.args)...))
    return Expr(:call, :!, value)
end

"""Condition `value` with each `!` moved inward, as `negated` moves it, and each chain joined."""
function condition(value::Any)::Any
    Meta.isexpr(value, :call, 2) &&
        value.args[1] === :! &&
        return negated(condition(value.args[2]))
    Meta.isexpr(value, (:&&, :||)) &&
        return joined(Expr(value.head, map(condition, value.args)...))
    return value
end

"""
Statement `value` whose value Julia drops, in `if` form: `&&` and `||` chains and ternaries become `if`, `&&` test
without `else` nests, literal `else` drops, and literal `then` negates test. Fixes that write `if` compare equal.
"""
function statement(value::Any)::Any
    Meta.isexpr(value, :&&) && return statement(Expr(:if, value.args[1], rest(value)))
    Meta.isexpr(value, :||) &&
        return statement(Expr(:if, negated(value.args[1]), rest(value)))
    Meta.isexpr(value, (:if, :elseif)) || return value
    test = condition(unblocked(value.args[1]))
    branches = Any[statement(unblocked(branch)) for branch in value.args[2:end]]
    length(branches) == 2 && dropped_literal(branches[2]) && pop!(branches)
    length(branches) == 2 &&
        dropped_literal(branches[1]) &&
        return statement(Expr(:if, negated(test), branches[2]))
    length(branches) == 1 &&
        Meta.isexpr(test, :&&) &&
        return statement(Expr(:if, test.args[1], Expr(:if, rest(test), only(branches))))
    return Expr(:if, test, branches...)
end

"""
Definition that `expression` documents, when its docstring is literal; else `expression`. Docstring that interpolates
runs code after definition, so it counts.
"""
function without_literal_docstring(expression::Any)::Any
    if (
        Meta.isexpr(expression, :macrocall, 4) &&
        expression.args[1] == GlobalRef(Core, Symbol("@doc")) &&
        is_string(expression.args[3])
    )
        return expression.args[4]
    end
    return expression
end

"""
`expression` without line numbers, literal docstrings, dropped string statements, and `return` on last statement of
method body.
Julia drops value of string statement unless it is last of block whose value counts; module, loop and `finally` bodies
drop every value.
Statement whose value Julia drops (`dropped`) takes `if` form (`statement`). File value is last top-level statement.
"""
function normalized(expression::Any, dropped::Bool=false)::Any
    if !(expression isa Expr)
        return expression
    end
    kept = Any[argument for argument in expression.args if !(argument isa LineNumberNode)]
    if expression.head in (:block, :toplevel)
        map!(without_literal_docstring, kept, kept)
    end
    arguments = Any[
        normalized(argument, flag) for (argument, flag) in
        zip(kept, dropped_arguments(expression.head, length(kept), dropped))
    ]
    if expression.head in (:block, :toplevel)
        last_index = length(arguments)
        arguments = Any[
            argument for (index, argument) in enumerate(arguments) if
            index == last_index && !dropped || !is_string(argument)
        ]
    end
    body = dropping_body(expression.head, arguments)
    checkbounds(Bool, arguments, body) &&
        Meta.isexpr(arguments[body], :block) &&
        (arguments[body] = Expr(:block, filter(!is_string, arguments[body].args)...))
    if expression.head === :function ||
        expression.head === :(=) && names_method(arguments[1])
        body = arguments[end]
        tail =
            body isa Expr && body.head === :block && !isempty(body.args) ? body.args[end] :
            nothing
        tail isa Expr && tail.head === :return && (body.args[end] = only(tail.args))
    end
    whole = Expr(expression.head, arguments...)
    return dropped ? statement(whole) : whole
end

"""`lines` without common leading spaces; blank lines become empty."""
function dedent(lines::Vector{<:AbstractString})::String
    margin = minimum(
        line -> length(line) - length(lstrip(line, ' ')),
        filter(line -> !isempty(strip(line)), lines),
    )
    return join(
        (isempty(strip(line)) ? "" : line[(margin + 1):end] for line in lines), '\n'
    )
end

"""Nodes of subtree at `node`, parents first."""
subtree(node::JS.SyntaxNode)::Vector{JS.SyntaxNode} =
    [node; reduce(vcat, map(subtree, children_of(node)); init=JS.SyntaxNode[])]

"""Bytes of `node` in `text`."""
node_text(text::String, node::JS.SyntaxNode)::String =
    String(codeunits(text)[JS.first_byte(node):JS.last_byte(node)])

"""`text` with disjoint byte ranges replaced."""
function splice_bytes(text::String, replacements::Dict{UnitRange{Int},String})::String
    bytes, pieces, cursor = codeunits(text), String[], 1
    for (range, replacement) in sort!(collect(replacements); by=pair -> first(pair.first))
        push!(pieces, String(bytes[cursor:(first(range) - 1)]), replacement)
        cursor = last(range) + 1
    end
    return join(push!(pieces, String(bytes[cursor:end])))
end

"""Children of `parent` that stand for values: arguments, operands, elements, conditions, assigned and returned values."""
function value_children(parent::JS.SyntaxNode)::Vector{JS.SyntaxNode}
    children, kind = children_of(parent), kind_name(parent)
    # `ccall` function, return type and argument types are constants; only trailing arguments are values.
    call_head(parent) == "ccall" && return children[5:end]
    kind in ("call", "dotcall") && return [
        child for
        child in children if child !== children[JS.is_infix_op_call(parent) ? 2 : 1]
    ]
    kind in ("vect", "row", "hcat", "vcat", "tuple", "ref", "return", "&&", "||", "?") &&
        return children
    kind == "=" && return children[2:2]
    kind in ("if", "elseif", "while") && return children[1:1]
    return JS.SyntaxNode[]
end

"""Kinds whose subtree holds names, types, or code that runs elsewhere; splices stay out."""
const OPAQUE = (
    "macrocall",
    "quote",
    "::",
    "curly",
    "where",
    "->",
    "do",
    "struct",
    "macro",
    "iteration",
    ".",
)

"""Whether `node` stands for value in code that runs here, outside definition signatures and assignment targets."""
function value_position(node::JS.SyntaxNode)::Bool
    child, parent = node, parent_of(node)
    any(value -> value === node, value_children(parent)) || return false
    while !isnothing(parent)
        kind = kind_name(parent)
        kind in OPAQUE && return false
        kind in ("function", "=") && children_of(parent)[1] === child && return false
        child, parent = parent, parent_of(parent)
    end
    return true
end

"""Byte ranges of identifiers in value positions of `text`; splices go only there, so spliced code stays code people write."""
holes(text::String)::Vector{UnitRange{Int}} = [
    JS.first_byte(node):JS.last_byte(node) for
    node in subtree(JS.parseall(JS.SyntaxNode, text)) if
    kind_name(node) == "Identifier" && value_position(node)
]

"""Source lines of statement `node` in `text`, with comment lines directly above it."""
function statement_text(text::String, node::JS.SyntaxNode)::String
    lines = split(text, '\n')
    line_of(byte::Int) = count(==(UInt8('\n')), view(codeunits(text), 1:(byte - 1))) + 1
    top, bottom = line_of(JS.first_byte(node)), line_of(JS.last_byte(node))
    while top > 1 &&
          occursin(r"^\s*#(?!=)", lines[top - 1]) &&
          lines[top - 1] != "#! format: off"
        top -= 1
    end
    return dedent(lines[top:bottom])
end

"""Text and tree of every UI case."""
const CASES = [
    (text, JS.parseall(JS.SyntaxNode, text; ignore_errors=true)) for text in read.(
        [
            joinpath(root, name) for (root, _, names) in walkdir(joinpath(@__DIR__, "ui"))
            for name in names if endswith(name, ".jl")
        ],
        String,
    )
]

"""`texts` that parse alone, shortest first so shrinking moves to short texts; texts that differ only in digits count once."""
distinct(texts::Vector{String})::Vector{String} = unique(
    text -> replace(text, r"\d+" => "0"),
    sort!(filter(parses, unique(texts)); by=text -> (sizeof(text), text)),
)

"""UI case statements: children of top-level and block nodes."""
const STATEMENTS = distinct([
    statement_text(text, child) for (text, tree) in CASES for
    node in subtree(tree) if kind_name(node) in ("toplevel", "block") for
    child in children_of(node)
])
"""Definition kinds; definition spliced into expression gives code nobody writes."""
const DEFINITIONS = (
    "function",
    "doc",
    "macro",
    "struct",
    "module",
    "abstract",
    "primitive",
    "const",
    "global",
    "local",
    "using",
    "import",
    "export",
)
"""Kind of first statement of `text`; `nothing` for text without code, such as empty `let` binding list."""
function root_kind(text::String)::Union{Nothing,String}
    statements = children_of(JS.parseall(JS.SyntaxNode, text))
    return isempty(statements) ? nothing : kind_name(first(statements))
end
"""One-line inner nodes of UI cases, definitions and code-free text excluded; splices put them in place of identifiers."""
const EXPRESSIONS = filter(
    text -> root_kind(text) ∉ (nothing, DEFINITIONS...),
    distinct(
        filter(
            text -> sizeof(text) <= 40 && !occursin('\n', text),
            [
                node_text(text, node) for (text, tree) in CASES for
                node in subtree(tree) if !JS.is_leaf(node)
            ],
        ),
    ),
)
const HOLES = Dict(statement => holes(statement) for statement in STATEMENTS)
const WRAPPERS = [
    ("function wrapped()", "end"),
    ("begin", "end"),
    ("let", "end"),
    ("module Wrapped", "end"),
    ("if flag", "end"),
]

"""Whether one fix run changes `text`."""
fixable(text::String)::Bool = !isempty(edits_of(findings_of(text), Tier.breaking))

"""Draw from fixable `texts` half of time, else from all `texts`."""
biased(texts::Vector{String})::Data.Possibility{String} =
    Data.OneOf(Data.SampledFrom(filter(fixable, texts)), Data.SampledFrom(texts))

"""`text` with four spaces before every nonblank line."""
indent(text::String)::String =
    join((isempty(line) ? line : "    " * line for line in split(text, '\n')), '\n')

# `@composed` evaluates argument defaults on every draw: build generators once here.
# Small counts use `Data.Integers`; `Data.Vectors` with small `max_size` draws empty vectors early in run.
const STATEMENT, SPLICE, WRAPPER = biased(STATEMENTS),
Data.Pairs(Data.Integers(1, 64), biased(EXPRESSIONS)),
Data.SampledFrom(WRAPPERS)
const COUNT = Data.Integers(0, 2)

"""Statement with up to two identifiers replaced by parenthesized expressions, so fixes nest."""
const SPLICED = @composed function spliced(
    statement=STATEMENT, splices=COUNT, first_splice=SPLICE, second_splice=SPLICE
)
    targets = HOLES[statement]
    isempty(targets) && return statement
    return splice_bytes(
        statement,
        Dict(
            targets[mod1(index, length(targets))] => "($expression)" for
            (index, expression) in [first_splice, second_splice][1:splices]
        ),
    )
end

const PARTS, SEPARATOR = Data.Vectors(SPLICED; min_size=1, max_size=16),
Data.SampledFrom(["\n", "\n\n"])

"""Spliced statements, joined, inside up to two block wrappers."""
const PROGRAMS = @composed function program(
    parts=PARTS, separator=SEPARATOR, depth=COUNT, outer=WRAPPER, inner=WRAPPER
)
    body = join(parts, separator)
    for (head, tail) in [inner, outer][1:depth]
        body = join([head, indent(body), tail], '\n')
    end
    return body * "\n"
end
const TIERS = Data.SampledFrom(collect(instances(Tier.T)))
"""Rules that compare code as text; fix that rewrites code into text of other code reveals real match, such as two equal lock targets."""
const TEXT_MATCH_RULES = [Symbol("duplicate-statement"), :unreachable]
"""Rules whose `safe` fix spells out what parser already reads: proven equivalent."""
const EQUIVALENT = [
    Symbol("and-or-precedence"),
    :docstring,
    :juxtaposition,
    Symbol("mixed-return"),
    Symbol("short-circuit-statement"),
    Symbol("ternary-statement"),
    Symbol("unused-literal"),
]
"""Rules whose `safe` fix changes meaning to fix definite bug inside method."""
const BUG_FIXES = [Symbol("where-binding"), Symbol("world-age")]
"""Rules whose `safe` fix rewrites code into other code with same result; differential run waits for execution harness."""
const REWRITES = [Symbol("push-loop")]

"""Rules with `safe` fix in single-file UI positive cases; package cases are directories and need load."""
function safe_rules()::Vector{Symbol}
    files = [
        joinpath(@__DIR__, "ui", rule, "positive.jl") for
        rule in readdir(joinpath(@__DIR__, "ui"))
    ]
    positives = [read(file, String) for file in files if isfile(file)]
    safe = [
        finding.rule for text in positives for
        finding in findings_of(text) if !isnothing(finding.fix) &&
            finding.fix.tier == Tier.safe &&
            !isempty(finding.fix.edits)
    ]
    return sort!(unique(safe))
end

@testset "operand precedence leaves literal spellings out of symbol table" begin
    spelling = "8517360428106447061"
    file = Corset.Syntax.parse_file(PROGRAM, spelling, Role.package)
    literal = only(Corset.Facts.leaves(file, "Integer"))
    @test Corset.Facts.precedence(file, literal) == Corset.Facts.TIGHTEST
    @test ccall(:jl_symbol_lookup, Ptr{Cvoid}, (Cstring,), spelling) == C_NULL
end

@testset "operator that stands as name keeps parentheses in rewritten condition" begin
    for (guard, condition) in (
        "((*) && x)" => "!(*) || !x",
        "(!(*) && x)" => "(*) || !x",
        "((.+) && x)" => "!(.+) || !x",
        "(!(.+) && x)" => "(.+) || !x",
    )
        fixed = fixed_once(
            "function f(x)\n    $guard || return nothing\n    return x\nend\n", Tier.safe
        )
        @test contains(fixed, "if $condition\n")
        @test parses(fixed)
    end
end

@testset "line break inside parentheses survives rewrite" begin
    # Without parentheses, statement ends at line break: `- b` alone is statement that does nothing.
    for (statement, kept) in (
        "(p && !(a\n        == b)) || return nothing" => "if !p || (a\n        == b)\n        return nothing",
        "(p && (a\n        == b)) || return nothing" => "if !p || !(a\n        == b)\n        return nothing",
        "p && (total[] = a\n        - b)" => "if p\n        (total[] = a\n        - b)\n    end",
        # Trailing operator continues line: no parentheses needed.
        "p && (total[] = a -\n        b)" => "if p\n        total[] = a -\n        b\n    end",
        "(p && f(a,\n        b)) || return nothing" => "if !p || !f(a,\n        b)\n        return nothing",
    )
        fixed = fixed_once(
            "function g(p, a, b, total, f)\n    $statement\n    return total\nend\n",
            Tier.safe,
        )
        @test contains(fixed, kept)
        @test parses(fixed)
    end
end

@testset "fix properties" begin
    @test count(fixable, STATEMENTS) >= 6 && count(fixable, EXPRESSIONS) >= 2
    @test safe_rules() == sort!([EQUIVALENT; BUG_FIXES; REWRITES])
    same(left::String, right::String)::Bool =
        normalized(Meta.parseall(left)) == normalized(Meta.parseall(right))
    @test same("module M\n\"a\"\nend\n", "module M\nend\n") &&
        same("for i in 1:2\n\"a\"\nend\n", "for i in 1:2\nend\n")
    @test same("while f()\n\"a\"\nend\n", "while f()\nend\n") &&
        same("try\nf()\nfinally\n\"a\"\nend\n", "try\nf()\nfinally\nend\n")
    @test !same("f() = \"a\"\n", "f() = nothing\n") && !same("\"a\"\n", "")
    # Attached docstring interpolates after definition, detached one before it, so fix is `likely`.
    detached_doc =
        "history = Int[]\nrevision = 0\n" *
        "\"\$(push!(history, revision))\"\n\nrevision = 1\n"
    attached_doc = replace(detached_doc, "\n\n" => "\n")
    @test !same(detached_doc, attached_doc)
    @test !same("\"\$a\"\nb = c\n", "b = c\n")
    @test fixed_once(detached_doc, Tier.safe) == detached_doc
    @test fixed_once(detached_doc, Tier.likely) == attached_doc
    @test same("\"a\"\nb = c\n", "b = c\n")
    # Block whose value module drops drops its last string too.
    @test same(
        "module M\nbegin\nf()\n\"a\"\nend\nend\n", "module M\nbegin\nf()\nend\nend\n"
    ) && !same("x = begin\nf()\n\"a\"\nend\n", "x = begin\nf()\nend\n")
    @test !same(
        "function f(xs)\n\"\$(push!(xs, 1))\"\nnothing\nend\n",
        "function f(xs)\nnothing\nend\n",
    )
    # Statement chain and ternary equal their `if` form; used value and file value keep their form.
    @test same("for i in 1:2\nx || f()\nend\n", "for i in 1:2\nif !x\nf()\nend\nend\n")
    @test same(
        "for i in 1:2\n(a && b) || return\nend\n",
        "for i in 1:2\nif !a || !b\nreturn\nend\nend\n",
    )
    @test same(
        "for i in 1:2\na || b || f()\nend\n", "for i in 1:2\nif !a && !b\nf()\nend\nend\n"
    )
    @test same(
        "for i in 1:2\n((a && b) && c) || f()\nend\n",
        "for i in 1:2\nif !a || !b || !c\nf()\nend\nend\n",
    )
    @test same(
        "for i in 1:2\nx ? nothing : c ? f() : g()\nend\n",
        "for i in 1:2\nif !x\nif c\nf()\nelse\ng()\nend\nend\nend\n",
    )
    @test !same("g(x) = x || f()\n", "g(x) = if !x\nf()\nend\n") &&
        !same("x || f()\n", "if !x\nf()\nend\n")
    # Fix keeps parentheses that `if` condition and `&&` operand need: assignment, `||` term, generator.
    @test fixed_once("for i in 1:2\n    (y = f()) && return y\nend\n", Tier.safe) ==
        "for i in 1:2\n    if (y = f())\n        return y\n    end\nend\n"
    @test fixed_once("for i in 1:2\n    !(a || b) || c || f()\nend\n", Tier.safe) ==
        "for i in 1:2\n    if (a || b) && !c\n        f()\n    end\nend\n"
    @test accepted(
        fixed_once("for i in 1:2\n    c ? (x for x in y) : f()\nend\n", Tier.safe)
    )
    @test fixed_once("for i in 1:2\n    ==(a, b) || f()\nend\n", Tier.safe) ==
        "for i in 1:2\n    if !(==(a, b))\n        f()\n    end\nend\n"
    wrapped = "module Wrapped\n    \"Shape types.\"\nend\n"
    @test Corset.Fixes.apply_edits(wrapped, edits_of(findings_of(wrapped), Tier.safe)) ==
        "module Wrapped\n    # Shape types.\nend\n"
    # `mixed-return` fix wraps `pinned.sticky = false` in `return`; `pinned-task` opt-out still holds.
    returned = "function wrapped()\n    return missing\n    pinned = Task(work); pinned.sticky = false\nend\n"
    @test occursin("return pinned.sticky", fixed_once(returned, Tier.safe)) &&
        !any(
        finding -> finding.rule == Symbol("pinned-task"),
        findings_of(fixed_once(returned, Tier.safe)),
    )

    # Comment text becomes docstring with same value; quotes, backslashes and dollar signs included.
    @check max_examples = EXAMPLES db = EXAMPLE_DB function docstring_keeps_text(
        line=Data.Text(Data.SampledFrom(collect("a \"\\\$#()")); max_len=12)
    )
        return Meta.parse("\"\"\"" * Corset.Rules.Docstring.escaped(line) * "\"\"\"") ==
               line
    end

    @check max_examples = EXAMPLES db = EXAMPLE_DB function fix_keeps_code_valid(
        text=PROGRAMS, tier=TIERS
    )
        fixed = fixed_once(text, tier)
        return (!parses(text) || parses(fixed)) &&
               lowering_errors(Meta.parseall(fixed)) <= lowering_errors(Meta.parseall(text))
    end

    # On code Julia accepts, fix of rule removes its finding and adds no finding of any rule.
    @check max_examples = EXAMPLES db = EXAMPLE_DB function fix_removes_findings(
        text=PROGRAMS, tier=TIERS
    )
        assume!(accepted(text))
        before = findings_of(text)
        edits = edits_of(before, tier)
        after = findings_of(Corset.Fixes.apply_edits(text, edits))
        applied = filter(
            finding ->
                !isnothing(finding.fix) &&
                !isempty(finding.fix.edits) &&
                all(in(edits), finding.fix.edits),
            before,
        )
        tally(findings::Vector{Finding}, rule::Symbol)::Int =
            count(finding -> finding.rule == rule, findings)
        return all(
            tally(after, rule) <= tally(before, rule) - tally(applied, rule) for rule in
            setdiff([entry.name for entry in Corset.Rules.REGISTRY], TEXT_MATCH_RULES)
        )
    end

    # Equivalent fixes keep meaning; differential run of all `safe` fixes waits for execution harness.
    @check max_examples = EXAMPLES db = EXAMPLE_DB function fix_keeps_meaning(text=PROGRAMS)
        assume!(accepted(text))
        fixed = Corset.Fixes.apply_edits(
            text,
            edits_of(
                filter(finding -> finding.rule in EQUIVALENT, findings_of(text)), Tier.safe
            ),
        )
        return normalized(Meta.parseall(fixed)) == normalized(Meta.parseall(text))
    end

    # Each run removes a finding, so fix runs stop within one run per finding.
    @check max_examples = EXAMPLES db = EXAMPLE_DB function fix_converges(
        text=PROGRAMS, tier=TIERS
    )
        for _ in 0:length(findings_of(text))
            fixed = fixed_once(text, tier)
            fixed == text && return true
            text = fixed
        end
        return false
    end
end
