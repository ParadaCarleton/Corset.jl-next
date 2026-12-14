# corset: private
"""
Fact types and query API. Only module rule code may import.

Analyses build facts once per run; rules read them through this module and return `Finding`s.
`SyntaxNode` `==` and `hash` walk whole subtree: compare nodes with `===`, key collections by `objectid`.
"""
module Facts

using Argus: Argus, @pattern, Pattern, BindingSet, syntax_match
using EnumX: @enumx
using Moshi.Data: @data, isa_variant
using JuliaSyntax: JuliaSyntax, SyntaxNode, Kind
using ReadOnlyArrays: ReadOnlyVector
using ..Interpreters: Interpreter
const JS = JuliaSyntax # constant alias: ExplicitImports throws on re-export of renamed import

export Precision, Tier, Confidence, Group, Stage, Role, BindingKind, TestDeps, Weak, Exit, EffectKind, Span, Label, Edit, Fix, Finding, BlindSpot, RuleEntry
export JS, SyntaxFile, SyntaxNode, FactSet, IndexedPattern, Match, BindingSite, Ban, MethodSite, StructSite, ArgumentUse, FieldName, RESIZE_FUNCTIONS, PackageFacts, matching_methods, invoked_method, binding_owner, FailingCall, EndlessCycle, Disruption, HardArray, NarrowingLoss, AnnotationGuess, StatefulIterate, InferenceFacts, Step, Root, Place, Access, DrawSite, UnguardedHold, LoopWrite, SelfAlias, StatefulReuse, UnprovenIndex, IndexContract, IndexSource, OperandIndex, ArrayOperand, IndexCall, IndexFacts, AllocationKind, ArrayEventKind, Coverage, ArrayPath, ArrayEvent, Rebind, ArrayLife, FieldKey, OpenLoad, type_key, MethodArrays, LifecycleFacts, Callee, callee_name, callee_methods, place_text, place_root, place_steps, step_child, current_objects, takes_rng, rng_positions, rng_keyword, reads_argument, takes_every_rng, default_rng_type, root_global, CallFact, no_effect, MethodEffects, EffectsFacts, InternalAccess, BareUsing, ExplicitImport, ExternalFacts, Extension, ProjectFacts
export @pattern, matches, binding, span, source, all_nodes, forms, leaves, children_of, kind_name
export name_span, tuple_parameters, source_arguments, lowered_value, argument_type, subject_position, trait_type, call_text, finding, replace_fix, manual_fix, weak_words, weak_label, weak_fix, weak_causes, identifier_name, base_name, base_macro, infix_operator, parent_of, ancestors, descendants, call_head, leaf_value
export definition_name, signature, callee_node, call_arguments, argument_annotations, resolve_type, struct_fields, include_calls, include_target, normalized_source, macro_name, macro_span
# Rules read variant of `FieldProblem` through Facts (`isa_variant`): rule files import Facts only.
export FieldIssue, FieldProblem, isa_variant, field_issues, struct_fixes, written_type, annotation_value, imported_names, bound_value, widened_type, abstract_parameter, opened_parameters, invariant_parameters, type_text, enclosed_text, enclosed_naming, loadable_packages
export takes_docstring, comment_lines_above, comments_in, discarded, literal, line_start, owned_lines, line_deletion, module_top_insertion
export negation, exits, terms, exit_guard, later_term, returning_function, CONDITION, operand, body_text, negated, none_text, Branch, if_text, statement_indent

"""Span precision: `exact` bytes, or `line` when only line is known."""
@enumx Precision exact line
"""Fix risk to callers; one setting picks highest tier applied automatically."""
@enumx Tier safe likely breaking manual
"""`definite`: problem exists. `possible`: compiler cannot resolve doubt either."""
@enumx Confidence definite possible
"""User-facing rule group."""
@enumx Group correctness safety performance composability readability restriction
"""Analysis stage that computes facts rule reads, in pipeline order."""
@enumx Stage syntax package scope inference effects lifecycle external
"""File role: `package` module code precompiles; `script` code (tests, docs, scripts) runs each time it loads."""
@enumx Role package script
"""Name binding site: function `parameter`, `assignment` target, `loop` variable, `definition` name, struct `field`."""
@enumx BindingKind parameter assignment loop definition field
"""Where package lists test dependencies: `[targets].test` of Project.toml, test/Project.toml, or nowhere."""
@enumx TestDeps target project none
"""Weak value: number `literal` (tuple of them included), `constant` or call of weak values, type `name`, `variable` assigned one."""
@enumx Weak literal constant name variable
"""
Where weak value changes type: value method `returned`, value it `stored` in argument, global or returned local
container, or `intermediate` only.
"""
@enumx Exit returned stored intermediate
"""
Kind of access (`effects.md`, Effect kinds): plain `memory`, `io`, `default_rng`, `rng_argument`, `task_local` state,
`scoped_read` of `ScopedValue`, `synchronization`, `lazy_init` or `audited` internal state. Read of kind `iteration`
starts iteration (`effects.md`, Facts). `default_rng` on argument: caller passed default RNG there. Rules apply exemptions.
"""
@enumx EffectKind memory io default_rng rng_argument task_local scoped_read synchronization lazy_init audited iteration

"""Byte range `first_byte:last_byte` of `file`, 1-based and inclusive."""
struct Span
    file::String
    first_byte::Int
    last_byte::Int
    precision::Precision.T
end

"""Span with text rendered under it."""
struct Label
    span::Span
    text::String
end

"""Replace bytes of `span` with `replacement`."""
struct Edit
    span::Span
    replacement::String
end

"""Fix shown under finding. `manual` fix carries no edits."""
struct Fix
    text::String
    edits::Vector{Edit}
    tier::Tier.T
end

"""One problem at one place. `message` is headline; `why` explains harm."""
struct Finding
    rule::Symbol
    kind::Symbol
    confidence::Confidence.T
    message::String
    primary::Label
    causes::Vector{Label}
    why::String
    fix::Union{Fix, Nothing}
end

"""Site Corset skipped though compiler resolves it; coverage line counts it by `cause`."""
struct BlindSpot
    cause::String
    span::Span
end

"""
Registry entry: rule metadata plus pure function `run(facts::FactSet)::Vector{Finding}`. Findings need facts of
`stage`; fixes improve with facts of `fix_stage`, so run computes them when rule is on. Fix stays `manual` without them.
"""
struct RuleEntry
    name::Symbol
    group::Group.T
    footguns::Vector{Int}
    stage::Stage.T
    fix_stage::Stage.T
    run::Function  # corset: allow vague-field -- registry holds functions of every rule
    function RuleEntry(name::Symbol, group::Group.T, footguns::AbstractVector{<:Integer}, stage::Stage.T, fix_stage::Stage.T, run::Function)::RuleEntry
        fix_stage >= stage || throw(ArgumentError("fix stage $fix_stage of `$name` comes before its stage $stage"))
        return new(name, group, footguns, stage, fix_stage, run)
    end
end

"""Entry whose fixes need no facts beyond its findings' `stage`."""
RuleEntry(name::Symbol, group::Group.T, footguns::AbstractVector{<:Integer}, stage::Stage.T, run::Function)::RuleEntry = RuleEntry(name, group, footguns, stage, stage, run)

"""Identifier node that binding site binds, and site kind."""
struct BindingSite
    name::SyntaxNode
    kind::BindingKind.T
end

"""
Parsed source file (`syntax` stage facts): role, lossless tree, comment byte ranges, and code nodes indexed by kind.
`starts` holds byte where each line starts (`line_starts`), computed once at parse, so line lookups scan no text.
Index keeps forms (inner nodes) apart from leaves, since quoted operators like `:(=)` are leaves of form kinds.
Index skips quoted code outside interpolation and macro arguments with `{}` (`Syntax.walk`); tree walks see both.
`groups` maps node to bytes of grouping parentheses that wrap only it (`Syntax.groups`).
`parse_errors` label each JuliaSyntax parse error; tree holds recovered code there.
`bindings` lists names code binds, in kind order (`Syntax.binding_sites`).
"""
struct SyntaxFile
    path::String
    text::String
    starts::Vector{Int}
    role::Role.T
    tree::SyntaxNode
    forms::Dict{Kind, Vector{SyntaxNode}}
    leaves::Dict{Kind, Vector{SyntaxNode}}
    comments::Vector{UnitRange{Int}}
    groups::IdDict{SyntaxNode, UnitRange{Int}}
    parse_errors::Vector{Label}
    bindings::Vector{BindingSite}
end

"""
Argus pattern plus filter on root nodes it can match: kind, then `root_head` (last name of callee, macro, indexed value
or field). `nothing` filter means pattern variable sits at root; head set `nothing` means any head.
"""
struct IndexedPattern
    pattern::Pattern
    roots::Union{Nothing, Dict{Kind, Union{Nothing, Set{Symbol}}}}
end

"""`pattern` indexed by root alternatives, so matcher tries only candidate nodes."""
function IndexedPattern(pattern::Pattern)::IndexedPattern
    alternatives = root_alternatives(pattern.src)
    any(node -> startswith(kind_name(node), "~"), alternatives) && return IndexedPattern(pattern, nothing)
    roots = Dict{Kind, Union{Nothing, Set{Symbol}}}()
    for node in alternatives
        kind, head = JS.kind(node), root_head(node)
        previous = get(roots, kind, Set{Symbol}())
        roots[kind] = isnothing(head) || isnothing(previous) ? nothing : push!(previous, head)
    end
    return IndexedPattern(pattern, roots)
end

"""Indexed pattern from Argus pattern `text`, as config writes it; bad pattern throws `ArgumentError`."""
function parse_pattern(text::AbstractString)::IndexedPattern
    expression = try
        Meta.parse(text; raise = true)
    catch error
        error isa Meta.ParseError || rethrow()
        throw(ArgumentError(sprint(showerror, error)))
    end
    isnothing(expression) && throw(ArgumentError("pattern is empty"))
    Meta.isexpr(expression, :incomplete) && throw(ArgumentError("pattern ends early: $(repr(text))"))
    try
        # Barriers here and in `try_match!`: package that loads later can invalidate Argus.jl internals and their callers.
        return IndexedPattern(Pattern(Base.inferencebarrier(Argus.SyntaxPatternNode)(expression)::Argus.SyntaxPatternNode))
    catch error
        error isa Argus.SyntaxError || rethrow()
        throw(ArgumentError(sprint(showerror, error)))
    end
end

"""Project ban from config: Argus pattern, or name regex that must match whole name; text as written, and reason."""
struct Ban
    text::String
    target::Union{IndexedPattern, Regex}
    reason::String
end

include("Facts/order.jl")
include("Facts/type_names.jl")
include("Facts/package.jl")
include("Facts/call_gaps.jl")

"""Package extension: name, file Julia loads (`ext/<name>.jl` or `ext/<name>/<name>.jl`), and trigger packages."""
struct Extension
    name::String
    file::String
    triggers::Vector{Base.PkgId}
end

"""
Project.toml facts of package (`syntax` stage, read before load): name, uuid (`nothing` when absent or invalid), root
directory, module file, direct dependencies, extensions by name, where tests list dependencies, and test dependencies
other than direct ones, by name. `test_loads`: packages that load with package and its test dependencies, by name, from
Manifest of environment that loads package; `nothing` when that environment does not resolve package.
"""
struct ProjectFacts
    name::String
    uuid::Union{Nothing, Base.UUID}
    root::String
    entry::String
    deps::Vector{Base.PkgId}
    extensions::Vector{Extension}
    test_deps::TestDeps.T
    tests::Vector{Base.PkgId}
    test_loads::Union{Nothing, Vector{Base.PkgId}}
end

"""
Call that never returns (`inference` stage fact): span of call statement, name span of method that holds it, name of
called function, and confidence. `definite`: inference of method on its declared signature finds no argument type that
lets call return; `possible`: it finds one. Fact holds plain data, so method store can keep it (`architecture.md`).
"""
struct FailingCall
    span::Span
    declared::Span
    callee::String
    confidence::Confidence.T
end

"""
Package methods that never return and never throw (`inference` stage fact): loop without exit, or cycle of package calls
without base case. `span` and `name`: name of first method of cycle; `calls`: package calls that close cycle, labeled.
`definite` when every method of cycle runs without end on its declared signature; `possible` when only stand-in
signature does.
"""
struct EndlessCycle
    span::Span
    name::String
    calls::Vector{Label}
    confidence::Confidence.T
end

"""
Weak value that changes input type (`inference` stage fact). `span`: weak value, or statement that holds it when
mapping cannot narrow; `meeting`: call where it meets input; `exit_span`: statement where type changes, and `exit` how.
`value`: source text of weak value; `float`: its value when it is float number; `weak_type`: its type, or type it names;
`variable`: name variable starts with it, else empty. Types print stand-ins as models: `input` type, `found` type at
exit, `expected` type with weak value converted. `possible` when method branches on type or span cannot narrow.
`converted`: text that replaces weak value with it converted to input type (`oftype(x, 0.5)`), else `nothing`.
"""
struct Disruption
    span::Span
    meeting::Span
    exit_span::Span
    kind::Weak.T
    value::String
    float::Union{Nothing, Float64}
    weak_type::String
    variable::String
    input::String
    found::String
    expected::String
    exit::Exit.T
    confidence::Confidence.T
    converted::Union{Nothing, String}
end

"""
Call `iterate(s)` or `iterate(s, state)` in source, where inference types `s` as `Iterators.Stateful` (`inference` stage
fact). `span`: call; `iterator`: text of `s`.
"""
struct StatefulIterate
    span::Span
    iterator::String
end

"""
Type test whose narrowing `&&` or `||` chain drops (`inference` stage fact). `test`: type test term; `guard`: statement
that branches on chain value, or chain itself; `read`: first read after guard that inference types wider. `narrowed`:
type test proves; `found`: type inference gives read. `chain`: `&&` or `||`. `split`: guard text with one guard per
term, `nothing` when split is unsafe.
"""
struct NarrowingLoss
    test::Span
    guard::Span
    read::Span
    variable::String
    narrowed::String
    found::String
    chain::String
    split::Union{Nothing, String}
end

"""
Hard-coded `Array` construction that drops caller's array type (`inference` stage fact). `span`: construction call, or
statement that holds it when mapping cannot narrow; `exit_span`: statement where array returns, is stored or meets
input array, and `exit` how. `value`: source text of call, empty without node; `array`: container it builds (`Vector`,
`Matrix`, `Array`); `template`: input array argument fix builds from; `rebuilt`: text that builds same array with
`similar(template, …)`, else `nothing`. `possible` for meeting, and when method branches on type or span cannot narrow.
"""
struct HardArray
    span::Span
    exit_span::Span
    exit::Exit.T
    value::String
    array::String
    template::String
    rebuilt::Union{Nothing, String}
    confidence::Confidence.T
end

"""
Type guess for untyped argument or missing result type (`inference` stage fact, `annotation` fix). `cause`: argument
name, or signature call for result; `edit` writes annotation; `type`: guessed type text; `evidence`: observed types, at
most three, stand-ins as models. `tier`: `breaking` for argument (narrower type can reject callers) and for result of
method with untyped argument (callers outside package can pass other types); else `likely`.
"""
struct AnnotationGuess
    cause::Span
    edit::Edit
    type::String
    evidence::Vector{String}
    tier::Tier.T
end

"""
`inference` stage facts: calls that never return, one per statement, without explicit throws and calls of package
methods (their own frame reports); package methods that never return nor throw, one per cycle; weak values that change input type, one per span; hard-coded arrays, one per span;
type tests whose narrowing guard drops, one per test; annotation guesses, one per cause; `iterate` calls on
`Iterators.Stateful`, one per span. Typed code stays inside stage.
"""
struct InferenceFacts
    failing::Vector{FailingCall}
    endless::Vector{EndlessCycle}
    disruptions::Vector{Disruption}
    hard_arrays::Vector{HardArray}
    narrowings::Vector{NarrowingLoss}
    guesses::Vector{AnnotationGuess}
    stateful_iterates::Vector{StatefulIterate}
end

include("Facts/effects.jl")
include("Facts/lifecycle.jl")

"""
Use of name other module neither exports nor declares `public` (`external` stage fact): module code reaches into, name
or name chain (`Precompilation.PkgPrecompileError`), its span, and whether import statement names it.
"""
struct InternalAccess
    owner::Module
    name::String
    span::Span
    imported::Bool
end

"""
Names one bare `using` brings into package module (`external` stage fact): exporter module, span of its name in
`using` statement, every used name it brings, and first use of each name in analyzed files.
"""
struct BareUsing
    exporter::Module
    statement::Span
    names::Vector{Symbol}
    uses::Vector{Tuple{Symbol, Span}}
end

"""
Explicit import statement of package module (`external` stage fact): `using X: a`, `import X: a` or `import X`. Holds
span of whole statement, names it binds, and every global use of them in its module, in source order.
"""
struct ExplicitImport
    statement::Span
    names::Vector{Symbol}
    uses::Vector{Tuple{Symbol, Span}}
end

"""
External tool output on loaded package (`external` stage facts): pairs of package method sites `Test.detect_ambiguities`
reports, earlier definition first; package method sites Aqua.jl calls type piracy; internal accesses, implicit imports
and explicit imports ExplicitImports.jl finds in analyzed files, in source order; blind spots where it skips code.
"""
struct ExternalFacts
    ambiguities::Vector{Tuple{MethodSite, MethodSite}}
    piracies::Vector{MethodSite}
    internal_accesses::Vector{InternalAccess}
    bare_usings::Vector{BareUsing}
    explicit_imports::Vector{ExplicitImport}
    blind_spots::Vector{BlindSpot}
end

"""
Facts of one run: parsed files, entry files Julia loads directly (empty for directory walk, where any file may be included),
project bans from config, enclosing package project (`nothing` outside project with `name`), loaded package
(`nothing` for scripts, nameless projects, failed load, or run without package rules), inference facts, effects facts
and external tool output (each `nothing` without loaded package, or run without rules of its stage).
"""
struct FactSet
    files::Vector{SyntaxFile}
    entries::Vector{String}
    bans::Vector{Ban}
    project::Union{Nothing, ProjectFacts}
    package::Union{Nothing, PackageFacts}
    inference::Union{Nothing, InferenceFacts}
    effects::Union{Nothing, EffectsFacts}
    lifecycle::Union{Nothing, LifecycleFacts}
    external::Union{Nothing, ExternalFacts}
end

"""
Whether `facts` hold facts that rules of `stage` read. Stages after `scope` run only on loaded package; each fills field
of its name.
"""
built(facts::FactSet, stage::Stage.T)::Bool = stage in (Stage.syntax, Stage.scope) || !isnothing(getfield(facts, Symbol(stage)))

include("Facts/pattern_roots.jl")

"""
Base function name call `node` calls, read as written (operator for infix call): `"error"` for `error(…)` and `Base.error(…)`.
`nothing` for other nodes, computed callee, and function of module outside `BASE_MODULES`.
"""
function call_head(node::JS.TreeNode)::Union{Nothing, String}
    kind_name(node) == "call" || return nothing
    return base_name(JS.children(node)[JS.is_infix_op_call(node) ? 2 : 1])
end

"""Functions that load file into calling module: Base `include`, Revise `includet`."""
const INCLUDES = ("include", "includet")

"""Calls of `file` that load another file, without calls in branch no supported Julia runs."""
include_calls(file::SyntaxFile)::Vector{SyntaxNode} = filter(call -> call_head(call) in INCLUDES && !dead_branch(call), forms(file, "call"))

"""Version comparisons `settled` reads, by operator."""
const COMPARISONS = Dict{String, Function}("<" => <, "<=" => <=, ">" => >, ">=" => >=)

"""Comparison operators with operands swapped: `v"1.9" <= VERSION` reads as `VERSION >= v"1.9"`."""
const MIRRORED = Dict("<" => ">", "<=" => ">=", ">" => "<", ">=" => "<=")

"""Version `v"…"` literal `node` gives; `nothing` for other nodes."""
function version_literal(node::JS.TreeNode{<:JS.AbstractSyntaxData})::Union{Nothing, VersionNumber}
    kind_name(node) == "macrocall" && length(children_of(node)) == 2 && leaf_value(children_of(node)[1]) == "@v_str" || return nothing
    pieces = children_of(children_of(node)[2])
    return length(pieces) == 1 ? tryparse(VersionNumber, something(leaf_value(pieces[1]), "")) : nothing
end

"""
Truth of version test `node` on running Julia and every later release; `nothing` when truth can change or form is unknown.
Reads `isdefined(Base, :name)`, `VERSION` compared with `v"…"`, `!`, `&&` and `||`. Platform tests stay `nothing`: other hosts differ.
"""
function settled(node::JS.TreeNode{<:JS.AbstractSyntaxData})::Union{Nothing, Bool}
    pieces = children_of(node)
    if kind_name(node) in ("&&", "||")
        short = kind_name(node) == "||"
        values = map(settled, pieces)
        short in values && return short
        return all(==(!short), values) ? !short : nothing
    end
    if call_head(node) == "!"
        value = settled(pieces[2])
        return isnothing(value) ? nothing : !value
    end
    if call_head(node) == "isdefined" && length(pieces) == 3 && module_path(pieces[2]) in ("Base", "Core") && kind_name(pieces[3]) == "quote"
        name = leaf_value(children_of(pieces[3])[1])
        owner = module_path(pieces[2]) == "Base" ? Base : Core
        # Release keeps Base names, so name defined now stays; missing name may come later.
        return !isnothing(name) && isdefined(owner, Symbol(name)) ? true : nothing
    end
    operator = infix_operator(node)
    haskey(COMPARISONS, something(operator, "")) || return nothing
    left, right = pieces[1], pieces[3]
    base_name(right) == "VERSION" && ((left, right, operator) = (right, left, MIRRORED[operator]))
    version = version_literal(right)
    (base_name(left) == "VERSION" && !isnothing(version)) || return nothing
    holds = COMPARISONS[operator](VERSION, version)::Bool
    # Later releases only raise VERSION: lower bound that holds stays true, upper bound that fails stays false.
    return operator in (">", ">=") ? (holds ? true : nothing) : (holds ? nothing : false)
end

"""Whether `node` sits in branch of `if` or `elseif` that settled version test rules out."""
function dead_branch(node::JS.TreeNode{<:JS.AbstractSyntaxData})::Bool
    child = node
    for owner in ancestors(node)
        if kind_name(owner) in ("if", "elseif")
            value = settled(children_of(owner)[1])
            index = findfirst(Base.Fix2(===, child), children_of(owner))
            (value === false && index == 2 || (value === true && index == 3)) && return true
        end
        child = owner
    end
    return false
end

"""Absolute path include `call` in `file` loads; `nothing` when path is computed."""
function include_target(file::SyntaxFile, call::JS.TreeNode{<:JS.AbstractSyntaxData})::Union{Nothing, String}
    parts = path_parts(file, children_of(call)[end])
    return isnothing(parts) ? nothing : normpath(joinpath(dirname(file.path), parts...))
end

"""Path pieces of `node`: string literal, `raw` string, `@__DIR__`, or `joinpath` of those; `nothing` for anything else."""
function path_parts(file::SyntaxFile, node::JS.TreeNode{<:JS.AbstractSyntaxData})::Union{Nothing, Vector{String}}
    pieces = children_of(node)
    kind_name(node) == "string" && length(pieces) == 1 && kind_name(pieces[1]) == "String" && return [leaf_value(pieces[1])]
    kind_name(node) == "macrocall" && leaf_value(pieces[1]) == "@raw_str" && return path_parts(file, pieces[2])
    kind_name(node) == "macrocall" && leaf_value(pieces[1]) == "@__DIR__" && return [dirname(file.path)]
    call_head(node) == "joinpath" || return nothing
    parts = String[]
    # Loop: recursive call infers `Any` inside comprehension, and `reduce` result then converts at run time.
    for piece in pieces[2:end]
        found = path_parts(file, piece)
        isnothing(found) && return nothing
        append!(parts, found)
    end
    return parts
end

"""Name of node kind as string; Argus pattern forms start with `~`."""
kind_name(node::JS.TreeNode)::String = string(JS.kind(node))::String

"""Successful match of pattern at `node` with its pattern variable bindings."""
struct Match
    node::SyntaxNode
    bindings::BindingSet
end

"""Forms (inner nodes) of `file` whose kind is named `name` (`"="`, `"catch"`), in source order."""
forms(file::SyntaxFile, name::AbstractString)::Vector{SyntaxNode} = get(file.forms, Kind(name), SyntaxNode[])

"""Leaves of `file` whose kind is named `name` (`"Identifier"`, `"Integer"`), in source order."""
leaves(file::SyntaxFile, name::AbstractString)::Vector{SyntaxNode} = get(file.leaves, Kind(name), SyntaxNode[])

"""Every node of `file`: forms, then leaves."""
all_nodes(file::SyntaxFile)::Vector{SyntaxNode} = [node for index in (file.forms, file.leaves) for nodes in values(index) for node in nodes]

"""Every match of `indexed` in `file`, in source order. Tries only nodes whose kind and `root_head` pattern root can take."""
function matches(file::SyntaxFile, indexed::IndexedPattern)::Vector{Match}
    found = Match[]
    if isnothing(indexed.roots)
        foreach(node -> try_match!(found, indexed, node), all_nodes(file))
    else
        for (kind, heads) in indexed.roots, index in (file.forms, file.leaves), node in get(index, kind, SyntaxNode[])
            isnothing(heads) || root_head(node) in heads || continue
            try_match!(found, indexed, node)
        end
    end
    return sort!(found; by = match -> JS.first_byte(match.node))
end

"""Push match of `indexed` at `node` to `found` when pattern matches."""
function try_match!(found::AbstractVector{Match}, indexed::IndexedPattern, node::SyntaxNode)::Nothing
    result = Base.inferencebarrier(syntax_match)(indexed.pattern, node)
    result isa BindingSet && push!(found, Match(node, result))
    return nothing
end

"""Syntax node bound to pattern variable `name` in `match`."""
binding(match::Match, name::Symbol)::SyntaxNode = match.bindings[name].src

"""`range` of bytes in `text` without surrounding whitespace."""
function trimmed(text::AbstractString, range::UnitRange{<:Integer})::UnitRange{Int}
    bytes = codeunits(text)
    first, last = range.start, range.stop
    while first < last && bytes[first] in (UInt8(' '), UInt8('\t'), UInt8('\n'), UInt8('\r'))
        first += 1
    end
    while last > first && bytes[last] in (UInt8(' '), UInt8('\t'), UInt8('\n'), UInt8('\r'))
        last -= 1
    end
    return first:last
end

"""
Byte where each line of `text` starts. Loop, since SparseArrays.jl `_cat` method invalidates `vcat` of number and
vector, and with it every stage that indexes lines.
"""
function line_starts(text::AbstractString)::Vector{Int}
    starts = [1]
    for (index, byte) in enumerate(codeunits(text))
        byte == UInt8('\n') && push!(starts, index + 1)
    end
    return starts
end

"""Byte range of `node` in `text` without surrounding whitespace; infix nodes start at leading trivia."""
trimmed_bytes(text::AbstractString, node::JS.TreeNode{<:JS.AbstractSyntaxData})::UnitRange{Int} = trimmed(text, JS.first_byte(node):JS.last_byte(node))

"""Exact span of `node` in `file`."""
function span(file::SyntaxFile, node::JS.TreeNode{<:JS.AbstractSyntaxData})::Span
    bytes = trimmed_bytes(file.text, node)
    return Span(file.path, first(bytes), last(bytes), Precision.exact)
end

"""
Source text of `node` in `file` with grouping parentheses that wrap only it; safe to paste as operand.
Assignment pasted as call argument reads as keyword: `f((x = 1))` means `f(; x = 1)`.
"""
function source(file::SyntaxFile, node::JS.TreeNode{<:JS.AbstractSyntaxData})::String
    bytes = get(() -> trimmed_bytes(file.text, node), file.groups, node)
    return file.text[first(bytes):thisind(file.text, last(bytes))]
end

"""Span of name of macro call `node` as written; `MacroName` leaf starts after its `@`, string macro name (`raw`) has none."""
function macro_span(file::SyntaxFile, node::JS.TreeNode{<:JS.AbstractSyntaxData})::Span
    name = span(file, children_of(node)[1])
    return kind_name(children_of(node)[1]) == "MacroName" ? Span(name.file, name.first_byte - 1, name.last_byte, name.precision) : name
end

"""Name of macro call `node` as written: `"@async"`, `"Threads.@async"`, `"raw"` for `raw"…"`."""
macro_name(file::SyntaxFile, node::JS.TreeNode{<:JS.AbstractSyntaxData})::String = (name = macro_span(file, node); file.text[name.first_byte:thisind(file.text, name.last_byte)])

"""Name of identifier `node`; `nothing` for other kinds."""
identifier_name(node::JS.TreeNode)::Union{Nothing, String} = kind_name(node) == "Identifier" ? string(node.val)::String : nothing

"""Module paths whose names count as Base names, as written before `.`: `Base.error`, `Core.Task`, `Threads.@spawn`."""
const BASE_MODULES = ("Base", "Core", "Threads", "Base.Threads")

"""Dotted module path `node` writes: `"Base.Threads"` for `Base.Threads`; `nothing` for other forms."""
function module_path(node::JS.TreeNode)::Union{Nothing, String}
    kind_name(node) == "." || return identifier_name(node)
    outer, inner = module_path(JS.children(node)[1]), identifier_name(JS.children(node)[end])
    return isnothing(outer) || isnothing(inner) ? nothing : "$outer.$inner"
end

"""Name `node` gives Base binding, read as written: `"NaN"` for `NaN` and `Base.NaN`; `nothing` for name of other module."""
function base_name(node::JS.TreeNode)::Union{Nothing, String}
    kind_name(node) == "." || return identifier_name(node)
    return module_path(JS.children(node)[1]) in BASE_MODULES ? identifier_name(JS.children(node)[end]) : nothing
end

"""
Base macro that macro call `node` names, read as written: `"@spawn"` for `@spawn`, `Threads.@spawn` and `Base.Threads.@spawn`.
`nothing` for macro of other module, such as `Mine.@spawn`, and for nodes other than macro calls.
"""
function base_macro(node::JS.TreeNode{<:JS.AbstractSyntaxData})::Union{Nothing, String}
    kind_name(node) == "macrocall" || return nothing
    name = children_of(node)[1]
    kind_name(name) == "." || return leaf_value(name)
    return module_path(children_of(name)[1]) in BASE_MODULES ? leaf_value(children_of(name)[end]) : nothing
end

"""Operator of infix call `node`, dot included: `"=="` for `a == b`, `".=="` for `a .== b`; `nothing` for other nodes."""
function infix_operator(node::JS.TreeNode{<:JS.AbstractSyntaxData})::Union{Nothing, String}
    kind_name(node) in ("call", "dotcall") && JS.is_infix_op_call(node) || return nothing
    name = identifier_name(children_of(node)[2])
    return kind_name(node) == "dotcall" && !isnothing(name) ? "." * name : name
end

"""Parent of `node`; `nothing` at root."""
parent_of(node::JS.TreeNode{<:JS.AbstractSyntaxData})::Union{Nothing, SyntaxNode} = node.parent

"""Strict ancestors of `node`, nearest first."""
function ancestors(node::JS.TreeNode{<:JS.AbstractSyntaxData})::Vector{SyntaxNode}
    found = SyntaxNode[]
    current = node.parent
    while !isnothing(current)
        push!(found, current)
        current = current.parent
    end
    return found
end

"""`node` and every descendant, parents first."""
function descendants(node::JS.TreeNode{<:JS.AbstractSyntaxData})::Vector{SyntaxNode}
    found = SyntaxNode[node]
    for child in children_of(node)
        append!(found, descendants(child))
    end
    return found
end

"""Value of leaf `node` as string (`"@ccall"` for macro name); `nothing` for inner node."""
leaf_value(node::SyntaxNode)::Union{Nothing, String} = JS.is_leaf(node) ? string(node.val)::String : nothing

"""Children of leaf."""
const NO_CHILDREN = ReadOnlyVector(SyntaxNode[])

"""Children of `node`, read-only and without copy; empty for leaf."""
children_of(node::JS.TreeNode{<:JS.AbstractSyntaxData})::ReadOnlyVector{SyntaxNode, Vector{SyntaxNode}} =
    JS.is_leaf(node) ? NO_CHILDREN : ReadOnlyVector(JS.children(node))

"""
Name node of definition `node` (function, macro, struct, module): strips `where`, result type, arguments, type parameters,
supertype. Infix definition `a ⊕ b = …` names operator; callable object method `(s::S)(x) = …` names type `S`.
"""
function definition_name(node::JS.TreeNode{<:JS.AbstractSyntaxData})::SyntaxNode
    head = children_of(node)[1]
    while kind_name(head) in ("where", "::", "call", "curly", "<:") && !isempty(children_of(head))
        if kind_name(head) == "call"
            head = callee_node(head)
            kind_name(head) == "::" && (head = last(children_of(head)))
        else
            head = children_of(head)[1]
        end
    end
    return head
end

"""
Signature of function definition `node` under `where` and result type: call node, argument nodes in source order with
keyword group last, and whether result has type; `nothing` for anonymous function. Infix callee is no argument.
"""
function signature(definition::JS.TreeNode{<:JS.AbstractSyntaxData})::Union{Nothing, @NamedTuple{call::SyntaxNode, arguments::Vector{SyntaxNode}, typed::Bool}}
    head, typed = children_of(definition)[1], false
    while kind_name(head) in ("where", "::") && length(children_of(head)) == 2
        typed |= kind_name(head) == "::"
        head = children_of(head)[1]
    end
    return kind_name(head) == "call" ? (call = head, arguments = call_arguments(head), typed) : nothing
end

"""Callee node of call `node`: operator of infix call `a ⊕ b`, first child otherwise."""
callee_node(node::JS.TreeNode{<:JS.AbstractSyntaxData})::SyntaxNode = children_of(node)[JS.is_infix_op_call(node) ? 2 : 1]

"""Argument nodes of call `node` in source order, keyword group included: `a`, `b` of `f(a, b)` and of `a ⊕ b`."""
call_arguments(node::JS.TreeNode{<:JS.AbstractSyntaxData})::Vector{SyntaxNode} = (callee = callee_node(node); [part for part in children_of(node) if part !== callee])

"""Type annotation nodes of argument `node` of signature call, through default value, splat and keyword group."""
function argument_annotations(node::JS.TreeNode{<:JS.AbstractSyntaxData})::Vector{SyntaxNode}
    kind = kind_name(node)
    kind == "parameters" && return reduce(vcat, map(argument_annotations, children_of(node)); init = SyntaxNode[])
    kind in ("=", "kw", "...") && return argument_annotations(children_of(node)[1])
    return kind == "::" ? [children_of(node)[end]] : SyntaxNode[]
end

"""Type name `node` (identifier or dotted name) of `file` refers to from `mod`; `nothing` for other syntax or value."""
function resolve_type(mod::Module, file::SyntaxFile, node::JS.TreeNode{<:JS.AbstractSyntaxData})::Union{Nothing, Type}
    kind_name(node) in ("Identifier", ".") || return nothing
    value = mod
    for part in split(source(file, node), '.')
        value isa Module || return nothing
        isdefined(value, Symbol(part)) || return nothing
        value = getglobal(value, Symbol(part))
    end
    return value isa Type ? value : nothing
end

"""Span of function name at method `site`; whole line when site has no definition node."""
name_span(site::MethodSite)::Span = isnothing(site.node) ? site.span : span(site.file, definition_name(site.node))

"""
Parameters of tuple type `type` under its `where`: callee type, then argument types. Declared result type lets callers
infer `SimpleVector`; with `Any`, they dispatch at run time, and package that loads later can invalidate them.
"""
tuple_parameters(type::Type)::Core.SimpleVector = Base.unwrap_unionall(type).parameters

"""Positional arguments of `method` as source declares them: signature expands `Vararg{T, N}` into `N` parameters, `nargs` does not."""
source_arguments(method::Method)::Int = Int(method.nargs) - 1

"""Value local `slot` gets in lowered `code` when one statement assigns it; else `nothing`."""
function assigned_once(code::AbstractVector{Any}, slot::Core.SlotNumber)::Any
    found = nothing
    for statement in code
        statement isa Expr || continue
        (statement.head === :(=) && statement.args[1] == slot) || continue
        isnothing(found) || return nothing
        found = Some(statement.args[2])
    end
    return isnothing(found) ? nothing : something(found)
end

"""
Value of `operand` in lowered `code`: global it names, directly, through statement, through local assigned once or
as `Module.name`; else `nothing`.
"""
function lowered_value(code::AbstractVector{Any}, operand::Any)::Any
    Base.require_one_based_indexing(code)
    # Lowering reads local into statement of its own: `%4 = _3`.
    operand isa Core.SSAValue && (operand = code[operand.id])
    operand isa Core.SlotNumber && (operand = assigned_once(code, operand))
    operand isa Core.SSAValue && (operand = code[operand.id])
    operand isa GlobalRef && return isdefined(operand.mod, operand.name) ? getglobal(operand.mod, operand.name) : nothing
    # Lowering turns `Base.f` into `getproperty(Base, :f)`.
    operand isa Expr || return nothing
    (operand.head === :call && length(operand.args) == 3 && lowered_value(code, operand.args[1]) isa typeof(getproperty)) || return nothing
    owner, name = lowered_value(code, operand.args[2]), operand.args[3]
    owner isa Module || return nothing
    name isa QuoteNode || return nothing
    symbol = name.value
    symbol isa Symbol || return nothing
    return isdefined(owner, symbol) ? getglobal(owner, symbol) : nothing
end

"""
Type of argument `position` of `method`, wrapped in signature `where`: element type for `Vararg`, bound for type variable.
`nothing` when method has no such argument. Julia reduces `T where T <: Walk` to `Walk`, and drops type variables
argument does not use. One line: inlined calls leave `function` line of longer form uncovered.
"""
argument_type(method::Method, position::Integer)::Union{Nothing, Type} = (parameters = tuple_parameters(method.sig); length(parameters) > position ? Base.rewrap_unionall(Base.unwrapva(parameters[position + 1]), method.sig) : nothing)

"""
Argument of `method` that name trust can let call write (`effects.md`, Writes, source 3): first argument not declared
callable (stream, lock, RNG, iterator), by position (1 is first after callee). `nothing` when each is callable.
"""
function subject_position(method::Method)::Union{Nothing, Int}
    for position in 1:(length(tuple_parameters(method.sig)) - 1)
        something(argument_type(method, position)) <: Base.Callable || return position
    end
    return nothing
end

"""
Return type inference finds in `world` for `trait(x)` over values `x` of struct `type`: `Base.HasLength` for
`Base.IteratorSize`.
"""
function trait_type(trait::Type, type::Type, world::Number)::Type
    arguments = Base.rewrap_unionall(Tuple{Base.unwrap_unionall(type)}, type)
    return Base.infer_return_type(trait, arguments; world, interp = Interpreter(world))  # corset: allow inference-dependent -- rules read inference; wide trait passes
end

"""Call of `name` with argument types of tuple type `signature` after callee, as call writes it: `area(::Int64, ::T) where T<:Real`."""
function call_text(name::Symbol, signature::Type)::String
    variables, body = TypeVar[], signature
    while body isa UnionAll
        push!(variables, body.var)
        body = body.body
    end
    # Assert: `string` of `Any` infers no type, and `*` on it reads methods that packages add.
    arguments = ("::" * (Base.isvarargtype(argument) ? "$(argument.T)..." : string(argument)::String) for argument in tuple_parameters(signature)[2:end])
    call = "$name($(join(arguments, ", ")))"
    return isempty(variables) ? call : "$call where {$(join(variables, ", "))}"
end

"""Whether docstring above `definition` attaches: statement at top level, in module body or in `begin` block."""
function takes_docstring(file::SyntaxFile, definition::JS.TreeNode{<:JS.AbstractSyntaxData})::Bool
    statement = definition
    while !isnothing(parent_of(statement)) && kind_name(parent_of(statement)) == "macrocall"
        statement = parent_of(statement)
    end
    container = parent_of(statement)
    kind_name(container) == "toplevel" && return true
    kind_name(container) == "block" || return false
    kind_name(parent_of(container)) == "module" && return true
    # `begin` block: keyword comes before first statement; body blocks start at first statement.
    start = span(file, container).first_byte
    return startswith(SubString(file.text, start), "begin") && start < span(file, children_of(container)[1]).first_byte
end

"""Byte ranges of comment lines directly above byte `first` in `text`, top first; blank line ends block."""
function comment_lines_above(text::AbstractString, first::Integer)::Vector{UnitRange{Int}}
    lines = UnitRange{Int}[]
    stop = something(findprev(==('\n'), text, prevind(text, first)), 0)
    while stop > 0
        start = something(findprev(==('\n'), text, prevind(text, stop)), 0) + 1
        content = strip(text[start:prevind(text, stop)])
        startswith(content, "#") && !startswith(content, "#=") && !startswith(content, "# corset:") || break
        pushfirst!(lines, start:(stop - 1))
        stop = start - 1
    end
    return lines
end

"""Comment byte ranges of `file` that start inside `bytes`, in source order."""
function comments_in(file::SyntaxFile, bytes::AbstractVector{<:Integer})::Vector{UnitRange{Int}}
    start = searchsortedfirst(file.comments, bytes; by = first)
    stop = searchsortedlast(file.comments, last(bytes):last(bytes); by = first)
    return file.comments[start:stop]
end

"""Kinds whose body block drops value of every statement."""
const DISCARDING = ("for", "while", "module", "finally")

"""Kinds whose value is value of a later child; first child is condition or binding block."""
const PASSING = ("if", "elseif", "?", "&&", "||", "let")

"""
Whether value of `node` goes unused: top-level statement, any statement of loop, module or `finally` body, or non-last
statement of other block. Value of branch, chain tail, `let` or `begin` body goes unused with its construct.
Last top-level statement, through `;` lines, is file value: `include` returns it. Struct body and `let` bindings
hold no statements. Condition, function result and macro argument count as used.
"""
function discarded(node::JS.TreeNode{<:JS.AbstractSyntaxData})::Bool
    parent = parent_of(node)
    isnothing(parent) && return false
    kind = kind_name(parent)
    kind == "toplevel" && return children_of(parent)[end] !== node || discarded(parent)
    kind in PASSING && return children_of(parent)[1] !== node && discarded(parent)
    kind == "block" || return false
    owner = parent_of(parent)
    kind_name(owner) == "struct" && return false
    kind_name(owner) == "let" && children_of(owner)[1] === parent && return false
    children_of(parent)[end] === node || return true
    kind_name(owner) in DISCARDING && children_of(owner)[end] === parent && return true
    return kind_name(owner) in (PASSING..., "block", "toplevel") && discarded(parent)
end

"""Leaf kinds of number and boolean literals."""
const LITERAL_LEAVES = ("Integer", "Float", "Float32", "HexInt", "BinInt", "OctInt", "Bool")

"""Whether `node` is literal: string without interpolation, number, character, symbol, `nothing`, `true` or `false`."""
function literal(node::SyntaxNode)::Bool
    kind, children = kind_name(node), children_of(node)
    (kind in LITERAL_LEAVES || kind == "char") && return true
    kind == "string" && return all(child -> kind_name(child) == "String", children)
    kind == "quote" && return length(children) == 1 && kind_name(children[1]) == "Identifier"
    return identifier_name(node) == "nothing"
end

"""Tokens of layout: whitespace and comments."""
const LAYOUT_TOKENS = (JS.K"Whitespace", JS.K"NewlineWs", JS.K"Comment")

"""
Source of `node` for comparison: each layout run between tokens becomes one space, docstring drops, string contents stay exact.
Space stays significant: `[1 -2]` and `[1 - 2]` differ.
"""
function normalized_source(file::SyntaxFile, node::JS.TreeNode{<:JS.AbstractSyntaxData})::String
    kind_name(node) == "doc" && return normalized_source(file, children_of(node)[end])
    text, pieces, gap = source(file, node), SubString{String}[], false
    for token in JS.tokenize(text)
        if JS.kind(token) in LAYOUT_TOKENS
            gap = !isempty(pieces)
        else
            gap && push!(pieces, SubString(" "))
            push!(pieces, SubString(text, Int(first(token.range)), thisind(text, Int(last(token.range)))))
            gap = false
        end
    end
    return join(pieces)
end

"""Finding of `rule` with primary label at `node` of `file`."""
function finding(
        rule::Symbol, file::SyntaxFile, node::JS.TreeNode{<:JS.AbstractSyntaxData}; kind::Symbol, confidence::Confidence.T, message::AbstractString,
        label::AbstractString, why::AbstractString, fix::Union{Fix, Nothing}, causes::AbstractVector{Label} = Label[],
    )::Finding
    return Finding(rule, kind, confidence, message, Label(span(file, node), label), causes, why, fix)
end

"""Fix replacing `node` of `file` with `replacement`."""
replace_fix(file::SyntaxFile, node::JS.TreeNode{<:JS.AbstractSyntaxData}, replacement::String, tier::Tier.T)::Fix =
    Fix("replace with `$replacement`", [Edit(span(file, node), replacement)], tier)

"""First byte of line of `file` that holds `byte`."""
line_start(file::SyntaxFile, byte::Integer)::Int = something(findprev(==(UInt8('\n')), codeunits(file.text), byte - 1), 0) + 1

"""Innermost module form covering `byte` of `file`, or `nothing` for file top level."""
function enclosing_module(file::SyntaxFile, byte::Integer)::Union{Nothing, SyntaxNode}
    for node in Iterators.reverse(forms(file, "module"))
        whole = span(file, node)
        whole.first_byte <= byte <= whole.last_byte && return node
    end
    return nothing
end

"""
Insertion of `line` on new line above first statement of module code in `file` that holds `byte`, with its indent;
top-level statement when no `module` form holds `byte`. Line goes above own-line Corset comments that cover that
statement (`# corset: private`), below `allow-file`. `nothing` when statement does not start its line, or `allow-file`
follows other Corset comment.
"""
function module_top_insertion(file::SyntaxFile, byte::Integer, line::AbstractString)::Union{Nothing, Edit}
    holder = enclosing_module(file, byte)
    body = isnothing(holder) ? file.tree : last(children_of(holder))
    anchor = span(file, first(children_of(body)))
    start = line_start(file, anchor.first_byte)
    indent = file.text[start:prevind(file.text, anchor.first_byte)]
    # One-line `module M; …; end` has no line to insert above inside module.
    isempty(strip(indent)) || return nothing
    text(comment::UnitRange{Int})::String = String(codeunits(file.text)[comment])
    covering = [
        comment for comment in comments_in(file, 1:(anchor.first_byte - 1))
            if occursin(ADDRESSED, text(comment)) && own_line(file, comment) && next_code(file, last(comment) + 1, anchor.first_byte) == anchor.first_byte
    ]
    first_statement = findfirst(comment -> !occursin(FILE_WIDE, text(comment)), covering)
    isnothing(first_statement) && return Edit(Span(file.path, start, start - 1, Precision.exact), "$indent$line\n")
    any(comment -> occursin(FILE_WIDE, text(comment)), covering[first_statement:end]) && return nothing
    above = line_start(file, first(covering[first_statement]))
    # Block comment that ends on comment line (`=# # corset: private`) holds line start: no line for import.
    inside = comment_at(file, above)
    (isnothing(inside) || first(inside) == above) || return nothing
    return Edit(Span(file.path, above, above - 1, Precision.exact), "$indent$line\n")
end

"""
Bytes of lines of `file` that `span` covers, newline excluded; `nothing` when other code shares them. Trailing line
comment belongs to lines; block comment `#= =#` may hide code after it.
"""
function owned_lines(file::SyntaxFile, span::Span)::Union{Nothing, UnitRange{Int}}
    start = line_start(file, span.first_byte)
    stop = something(findnext(==(UInt8('\n')), codeunits(file.text), span.last_byte), ncodeunits(file.text) + 1) - 1
    before = SubString(file.text, start, prevind(file.text, span.first_byte))
    after = lstrip(SubString(file.text, nextind(file.text, span.last_byte), prevind(file.text, stop + 1)))
    owned = isempty(strip(before)) && (isempty(after) || (startswith(after, '#') && !startswith(after, "#=")))
    return owned ? (start:stop) : nothing
end

"""Edit deleting `lines` of `file` and newline after them; last line of file has none."""
line_deletion(file::SyntaxFile, lines::AbstractVector{<:Integer})::Edit =
    Edit(Span(file.path, first(lines), min(last(lines) + 1, ncodeunits(file.text)), Precision.exact), "")

"""Fix with no edits; shown, never applied."""
manual_fix(text::String)::Fix = Fix(text, Edit[], Tier.manual)

include("Facts/weak.jl")
include("Facts/annotations.jl")
include("Facts/fields.jl")
include("Facts/private.jl")
include("Statements.jl")

end
