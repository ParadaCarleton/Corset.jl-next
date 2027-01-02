"""
Comprehension that states what fill loop builds (`push-loop` and `abstract-element` fixes): loop body as clauses, and
hazards that keep fix manual.
"""
module Fills

using ConcreteStructs: @concrete
using ..Facts
using ..Facts: negated, operand, terms
using Moshi.Data: @data, isa_variant

"""Kinds whose nodes leave loop early."""
const EXITS = ("return", "break", "continue")

"""Kinds that open scope whose captured locals closure can box."""
const SCOPES = ("function", "->", "do", "let", "macro")

"""Names that `where` clauses of signature `node` bind: `T` of `where T`, `where {T <: Real, S}`."""
function where_names(node::SyntaxNode)::Vector{String}
    kind_name(node) in ("where", "::") || return String[]
    found = where_names(children_of(node)[1])
    kind_name(node) == "where" || return found
    for clause in children_of(node)[2:end],
        parameter in (kind_name(clause) == "braces" ? children_of(clause) : [clause])

        name = kind_name(parameter) in ("<:", ">:") ? children_of(parameter)[1] : parameter
        isnothing(identifier_name(name)) || push!(found, identifier_name(name))
    end
    return found
end

"""Whether Base binds `name` to type."""
base_type(name::AbstractString)::Bool = (
    symbol=Symbol(name);
    isdefined(Base, symbol) &&
        !Base.isdeprecated(Base, symbol) &&
        getglobal(Base, symbol) isa Type
)

"""Modules whose macros `VALUE_MACROS` lists."""
const MACRO_MODULES = ("Base", "Printf")

"""
Macro names bound in `file`, with leading `@`.
Trust unrenamed macros from `MACRO_MODULES`. Renamed imports bind their alias.
"""
function bound_macros(file::SyntaxFile)::Set{String}
    found = Set("@" * source(file, definition_name(node)) for node in forms(file, "macro"))
    for statement in [forms(file, "using"); forms(file, "import")],
        entry in children_of(statement)

        kind, parts = kind_name(entry), children_of(entry)
        known = if kind == ":"
            source(file, first(parts)) in MACRO_MODULES
        else
            kind == "importpath" &&
                length(parts) == 2 &&
                identifier_name(first(parts)) in MACRO_MODULES
        end
        imports = kind == ":" ? Iterators.drop(parts, 1) : (entry,)
        for imported in imports
            if kind_name(imported) == "as"
                local_name = last(children_of(imported))
            else
                known && continue
                local_name = imported
            end
            union!(
                found,
                (
                    "@" * source(file, leaf) for
                    leaf in descendants(local_name) if kind_name(leaf) == "MacroName"
                ),
            )
        end
    end
    return found
end

"""
Names that any file of package binds: binding sites other than struct fields, `where` parameters, names in `using` and
`import` statements, and macros (`bound_macros`). With `baremodule`, also each `TYPE_NAMES` name Core does not export: no implicit `using Base`
clashes with name that `using` supplies.
"""
function bound_names(files::AbstractVector{<:SyntaxFile})::Set{String}
    found = Set{String}()
    for file in files
        union!(
            found,
            (
                identifier_name(site.name) for site in file.bindings if
                site.kind != BindingKind.field && !isnothing(identifier_name(site.name))
            ),
        )
        union!(found, names_in([forms(file, "using"); forms(file, "import")]))
        union!(found, bound_macros(file))
        foreach(
            definition -> union!(found, where_names(children_of(definition)[1])),
            forms(file, "function"),
        )
    end
    bare = any(
        node -> Facts.JS.has_flags(node, Facts.JS.BARE_MODULE_FLAG),
        (node for file in files for node in forms(file, "module")),
    )
    bare &&
        union!(found, (name for name in TYPE_NAMES if !Base.isexported(Core, Symbol(name))))
    return found
end

"""Leftmost name of dotted path `node`: `Base` of `Base.Iterators.Stateful`, `Int` of `Int`."""
root_name(node::SyntaxNode)::Union{Nothing,String} =
    kind_name(node) == "." ? root_name(children_of(node)[1]) : identifier_name(node)

"""Base name that `node` names (`base_name`) when `bound` lacks its leftmost name: package can define own `Base`."""
trusted_name(
    node::SyntaxNode, bound::AbstractSet{<:AbstractString}
)::Union{Nothing,String} = root_name(node) in bound ? nothing : base_name(node)

"""Identifier names in `nodes` and their descendants."""
names_in(nodes::AbstractVector{<:JS.AbstractSyntaxNode})::Set{String} = Set(
    identifier_name(leaf) for node in nodes for
    leaf in descendants(node) if !isnothing(identifier_name(leaf))
)

"""
First byte of each binding of each name in `file`, sorted: parameters and assignments once, updates (`x += 1`) twice,
since update rebinds name it reads.
"""
function binding_positions(file::SyntaxFile)::Dict{String,Vector{Int}}
    positions = Dict{String,Vector{Int}}()
    for site in file.bindings
        site.kind in (BindingKind.parameter, BindingKind.assignment) || continue
        push!(
            get!(Vector{Int}, positions, identifier_name(site.name)),
            span(file, site.name).first_byte,
        )
    end
    for update in forms(file, "op=")
        name, first_byte = identifier_name(children_of(update)[1]),
        span(file, update).first_byte
        isnothing(name) ||
            append!(get!(Vector{Int}, positions, name), (first_byte, first_byte))
    end
    foreach(sort!, values(positions))
    return positions
end

"""Bindings of `name` inside `root`, from `binding_positions`."""
function binding_count(
    file::SyntaxFile,
    positions::AbstractDict{<:AbstractString,<:AbstractVector{<:Integer}},
    root::SyntaxNode,
    name::AbstractString,
)::Int
    found, whole = get(positions, name, Int[]), span(file, root)
    return max(
        0,
        searchsortedlast(found, whole.last_byte) -
        searchsortedfirst(found, whole.first_byte) + 1,
    )
end

"""Outermost scope around `node` whose locals closure can capture; `nothing` at top level, where names are globals."""
scope_root(node::JS.AbstractSyntaxNode)::Union{Nothing,SyntaxNode} = (
    scopes=filter(ancestor -> kind_name(ancestor) in SCOPES, ancestors(node));
    isempty(scopes) ? nothing : last(scopes)
)

"""Captured `names` that scope `root` binds twice: comprehension closure boxes them. Closure never boxes global."""
boxed(
    file::SyntaxFile,
    positions::AbstractDict{<:AbstractString,<:AbstractVector{<:Integer}},
    root::Union{Nothing,JS.AbstractSyntaxNode},
    names::AbstractSet{<:AbstractString},
)::Vector{String} =
    isnothing(root) ? String[] :
    sort!([name for name in names if binding_count(file, positions, root, name) > 1])

"""Kinds of code that can run after it is defined: closure and generator bodies."""
const DEFERRED = ("function", "->", "do", "generator")

"""Deferred code nodes (`DEFERRED`) inside function by scope root (`scope_root`), then by name they read."""
const Deferred = IdDict{SyntaxNode,Dict{String,Vector{SyntaxNode}}}

"""Wide form of `Deferred` for argument annotations."""
const AbstractDeferred = AbstractDict{
    <:JS.AbstractSyntaxNode,
    <:AbstractDict{<:AbstractString,<:AbstractVector{<:JS.AbstractSyntaxNode}},
}

"""Deferred code of `file` by scope root and name it reads."""
function deferred_names(file::SyntaxFile)::Deferred
    found = Deferred()
    for kind in DEFERRED, node in forms(file, kind)
        root = scope_root(node)
        # Global target always gets manual fix (`comprehension_fix`): top-level code needs no index.
        isnothing(root) && continue
        readers = get!(Dict{String,Vector{SyntaxNode}}, found, root)
        foreach(
            name -> push!(get!(Vector{SyntaxNode}, readers, name), node), names_in([node])
        )
    end
    return found
end

"""Whether deferred code in scope `root` outside `loop` names `target`; code around loop runs loop and is no reader."""
function read_elsewhere(
    index::AbstractDeferred,
    root::JS.AbstractSyntaxNode,
    loop::JS.AbstractSyntaxNode,
    target::AbstractString,
)::Bool
    around = ancestors(loop)
    return any(
        reader -> !any(ancestor -> ancestor === reader, around),
        get(get(index, root, Dict{String,Vector{SyntaxNode}}()), target, SyntaxNode[]),
    )
end

"""Names that `global` declarations of `file` name, by scope root (`scope_root`) of declaration."""
function declared_globals(file::SyntaxFile)::IdDict{SyntaxNode,Set{String}}
    found = IdDict{SyntaxNode,Set{String}}()
    for node in forms(file, "global")
        root = scope_root(node)
        isnothing(root) || union!(get!(Set{String}, found, root), names_in([node]))
    end
    return found
end

"""Whether `target` names global in scope `root` of loop: loop at top level, or `global` declaration in scope names it."""
global_target(
    globals::AbstractDict{<:JS.AbstractSyntaxNode,<:AbstractSet{<:AbstractString}},
    root::Union{Nothing,JS.AbstractSyntaxNode},
    target::AbstractString,
)::Bool = isnothing(root) || target in get(globals, root, Set{String}())

"""Whether `try` between `loop` and its scope `root` can catch throw inside loop."""
function guarded(loop::JS.AbstractSyntaxNode, root::JS.AbstractSyntaxNode)::Bool
    around = ancestors(loop)
    inside = something(findfirst(ancestor -> ancestor === root, around)) - 1
    return any(ancestor -> kind_name(ancestor) == "try", @view(around[1:inside]))
end

"""
File indexes for bindings, deferred reads, and global declarations.
`bound` records names in use across package files.
"""
@concrete struct FileIndex
    positions <: AbstractDict{<:AbstractString,<:AbstractVector{<:Integer}}
    deferred <: AbstractDict{
        <:JS.TreeNode{<:JS.AbstractSyntaxData},
        <:AbstractDict{
            <:AbstractString,<:AbstractVector{<:JS.TreeNode{<:JS.AbstractSyntaxData}}
        },
    }
    globals <:
    AbstractDict{<:JS.TreeNode{<:JS.AbstractSyntaxData},<:AbstractSet{<:AbstractString}}
    bound <: AbstractSet{<:AbstractString}
end

"""`FileIndex` with concrete type parameters, for container elements."""
const PlainFileIndex = FileIndex{
    Dict{String,Vector{Int}},Deferred,IdDict{SyntaxNode,Set{String}},Set{String}
}

"""Annotation heads whose values iterate as 1-based vector or without shape: comprehension over them gives `Vector`."""
const ONE_BASED = (
    "Vector",
    "String",
    "AbstractString",
    "Set",
    "Dict",
    "UnitRange",
    "StepRange",
    "Tuple",
    "NTuple",
)

"""Names of bits number types: no code changes their values in place."""
const BITS = (
    "Bool",
    "Char",
    "Int",
    "Int8",
    "Int16",
    "Int32",
    "Int64",
    "Int128",
    "UInt",
    "UInt8",
    "UInt16",
    "UInt32",
    "UInt64",
    "UInt128",
    "Float16",
    "Float32",
    "Float64",
)

"""Annotation of parameter `name` in signature `parts` of method; `nothing` when none binds `name` with type."""
function parameter_annotation(
    parts::NamedTuple, name::AbstractString
)::Union{Nothing,SyntaxNode}
    for argument in parts.arguments,
        parameter in
        (kind_name(argument) == "parameters" ? children_of(argument) : [argument])

        node = kind_name(parameter) in ("=", "kw") ? children_of(parameter)[1] : parameter
        kind_name(node) == "::" &&
            length(children_of(node)) == 2 &&
            identifier_name(children_of(node)[1]) == name &&
            return children_of(node)[2]
    end
    return nothing
end

"""Annotation heads of values closure type records exactly (`Type{Int}`, `typeof(sin)`)."""
const PER_VALUE = ("Type", "DataType", "UnionAll", "Function")

"""Names `trusted_name` resolves to Base or Core: type names this rule reads, and `Base` itself."""
const TYPE_NAMES = (ONE_BASED..., BITS..., PER_VALUE..., "Base")

"""
Whether one of `names` is parameter of method around `loop` with `PER_VALUE` annotation. Method compiles once for all
such values; comprehension closure capturing one compiles once per value.
"""
function captures_per_value(
    loop::JS.AbstractSyntaxNode,
    names::AbstractSet{<:AbstractString},
    bound::AbstractSet{<:AbstractString},
)::Bool
    for ancestor in ancestors(loop)
        parts = kind_name(ancestor) == "function" ? signature(ancestor) : nothing
        isnothing(parts) && continue
        for name in names
            annotation = parameter_annotation(parts, name)
            isnothing(annotation) && continue
            annotation_head(annotation, bound) in PER_VALUE && return true
        end
    end
    return false
end

"""Head name of `annotation` (`trusted_name`): `Vector` for `Vector{Int}`."""
annotation_head(
    annotation::SyntaxNode, bound::AbstractSet{<:AbstractString}
)::Union{Nothing,String} = trusted_name(
    kind_name(annotation) == "curly" ? children_of(annotation)[1] : annotation, bound
)

"""
Hazard of comprehension in place of `loop` that fills `target`, as end of manual fix text; `nothing` when it has none.
Closure names `target` (comprehension runs before assignment, so closure would see old value), `try` can see partial
`target`, or closure boxes one of `captured` locals. Global `target` (`global_target`) is hazard: code can read global by
computed name, as `getglobal(@__MODULE__, Symbol("out"))` does, which no name index sees.
"""
function hazard(
    file::SyntaxFile,
    index::FileIndex,
    target::AbstractString,
    loop::JS.AbstractSyntaxNode,
    captured::AbstractSet{<:AbstractString},
)::Union{Nothing,String}
    root = scope_root(loop)
    global_target(index.globals, root, target) &&
        return " unless code that runs in loop reads global `$target`; it would see old `$target`"
    read_elsewhere(index.deferred, root, loop, target) &&
        return " unless function that names `$target` runs in loop; it would see old `$target`"
    guarded(loop, root) &&
        return " unless `try` around loop reads `$target`; it would see old `$target` after throw"
    names = boxed(file, index.positions, root, captured)
    isempty(names) && return nothing
    return " once $(join(("`$name`" for name in names), ", ")) gets one binding; closure boxes local bound twice"
end

"""
Step of fill loop in source order, with bytes it takes in source (`extent`). `Loop`: iteration specs of `for`.
`Binding`: `target = given`. `Guard`: iteration goes on when `condition` holds; `tests` are nodes it reads.
"""
@data Step begin
    struct Loop
        extent::UnitRange{Int}
        specs::Vector{SyntaxNode}
    end
    struct Binding
        extent::UnitRange{Int}
        target::SyntaxNode
        given::SyntaxNode
    end
    struct Guard
        extent::UnitRange{Int}
        condition::String
        tests::Vector{SyntaxNode}
    end
end

"""Bytes from start of `head` to end of `tail` in `file`."""
extent(file::SyntaxFile, head::SyntaxNode, tail::SyntaxNode=head)::UnitRange{Int} =
    span(file, head).first_byte:span(file, tail).last_byte

"""Condition text that holds when each of `nodes` holds, as operand of `&&`."""
all_hold(file::SyntaxFile, nodes::AbstractVector{<:JS.AbstractSyntaxNode})::String =
    join((operand(file, node, :&&) for node in nodes), " && ")

"""Base functions whose result is `Bool`."""
const PREDICATES = (
    "isnothing",
    "ismissing",
    "isempty",
    "haskey",
    "isa",
    "in",
    "===",
    "!==",
    "iseven",
    "isodd",
    "isfinite",
    "isinf",
    "isnan",
    "iszero",
    "isone",
    "issubset",
    "isassigned",
    "isdefined",
    "startswith",
    "endswith",
    "contains",
    "occursin",
    "isfile",
    "isdir",
    "ispath",
)

"""
Condition text that holds when `node` does not, as operand of `&&`. `!x` drops its `!` where Base predicate gives `x`:
`!isempty(y)` gives `isempty(y)`. Other `x` can have type with own `!`, so its test stays: `!(!x)`.
"""
function fails(
    file::SyntaxFile, node::SyntaxNode, bound::AbstractSet{<:AbstractString}
)::String
    negation(node) || return negated(file, node, :&&)
    predicate = call_head(children_of(node)[2])
    return predicate in PREDICATES && !(predicate in bound) ? negated(file, node, :&&) :
           "!($(source(file, node)))"
end

"""Condition text that holds when none of `nodes` holds, as operand of `&&`: `a || b` gives `!a && !b`."""
none_hold(
    file::SyntaxFile,
    nodes::AbstractVector{<:JS.AbstractSyntaxNode},
    bound::AbstractSet{<:AbstractString},
)::String = join(
    (
        fails(file, term, bound) for node in nodes for
        term in (kind_name(node) == "||" ? terms(node) : [node])
    ),
    " && ",
)

"""Whether `node` is `continue`, alone or as only statement of block."""
continues(node::SyntaxNode)::Bool =
    kind_name(node) == "continue" || (
        kind_name(node) == "block" &&
        length(children_of(node)) == 1 &&
        continues(only(children_of(node)))
    )

"""Whether assignment target `node` binds names only: `x`, `a, b`, `(; a, b)`; no field, index or annotation."""
binds_names(node::SyntaxNode)::Bool =
    kind_name(node) in ("Identifier", "Placeholder") || (
        kind_name(node) in ("tuple", "parameters", "...") &&
        all(binds_names, children_of(node))
    )

"""Step that `statement` before push gives: binding or `continue` guard; `nothing` for other work."""
function plain_step(
    file::SyntaxFile, statement::SyntaxNode, bound::AbstractSet{<:AbstractString}
)::Union{Nothing,Step.Type}
    kind, children = kind_name(statement), children_of(statement)
    whole = extent(file, statement)
    if kind == "="
        return binds_names(children[1]) ? Step.Binding(whole, children[1], children[2]) :
               nothing
    end
    if kind == "if"
        length(children) == 2 && continues(children[2]) || return nothing
        return Step.Guard(whole, none_hold(file, [children[1]], bound), [children[1]])
    end
    kind in ("&&", "||") || return nothing
    tests..., exit = terms(statement)
    continues(exit) || return nothing
    single = length(tests) == 1
    condition = if kind == "||"
        single ? operand(file, only(tests), :&&) :
        "(" * join((operand(file, test, :||) for test in tests), " || ") * ")"
    else
        single ? none_hold(file, tests, bound) : "!(" * all_hold(file, tests) * ")"
    end
    return Step.Guard(whole, condition, tests)
end

"""Value node of `push!(target, value)`; `nothing` for other call."""
function pushed_value(call::SyntaxNode, target::AbstractString)::Union{Nothing,SyntaxNode}
    call_head(call) == "push!" || return nothing
    arguments = call_arguments(call)
    return length(arguments) == 2 &&
           identifier_name(arguments[1]) == target &&
           kind_name(arguments[2]) ∉ ("...", "=", "parameters") ? arguments[2] : nothing
end

"""Pushed value of fill loop, and bytes of its push statement."""
const Pushed = @NamedTuple{node::SyntaxNode, extent::UnitRange{Int}}

"""
Add steps of loop body `statements` to `steps`; result is value that last statement pushes onto `target`. Push can sit
under `if` without `else`, after `&&` or `||`, or in inner `for`. `nothing` when body does other work.
"""
function fill_steps!(
    steps::AbstractVector{Step.Type},
    file::SyntaxFile,
    statements::AbstractVector{<:JS.AbstractSyntaxNode},
    target::AbstractString,
    bound::AbstractSet{String},
)::Union{Nothing,Pushed}
    isempty(statements) && return nothing
    for statement in @view(statements[1:(end - 1)])
        step = plain_step(file, statement, bound)
        isnothing(step) && return nothing
        push!(steps, step)
    end
    final = last(statements)
    kind, children, call = kind_name(final), children_of(final), final
    if kind == "for"
        return loop_steps!(steps, file, final, target, bound)
    elseif kind == "if"
        length(children) == 2 || return nothing
        push!(
            steps,
            Step.Guard(
                extent(file, final, children[1]),
                all_hold(file, [children[1]]),
                [children[1]],
            ),
        )
        return fill_steps!(steps, file, children_of(children[2]), target, bound)
    elseif kind in ("&&", "||")
        tests..., call = terms(final)
        condition = kind == "&&" ? all_hold(file, tests) : none_hold(file, tests, bound)
        push!(steps, Step.Guard(extent(file, final, last(tests)), condition, tests))
    end
    node = pushed_value(call, target)
    return isnothing(node) ? nothing : (node=node, extent=extent(file, call))
end

"""Add steps of `for` statement `loop` to `steps`, as `fill_steps!` does for its body."""
function loop_steps!(
    steps::AbstractVector{Step.Type},
    file::SyntaxFile,
    loop::SyntaxNode,
    target::AbstractString,
    bound::AbstractSet{String},
)::Union{Nothing,Pushed}
    iteration, body = children_of(loop)
    push!(steps, Step.Loop(extent(file, loop, iteration), collect(children_of(iteration))))
    return fill_steps!(steps, file, children_of(body), target, bound)
end

"""Nodes that `step` reads, in source order."""
read_nodes(step::Step.Type)::Vector{SyntaxNode} = @match step begin
    Step.Loop(; specs) => specs
    Step.Binding(; given) => [given]
    Step.Guard(; tests) => tests
end

"""Names that `step` binds."""
bound_by(step::Step.Type)::Set{String} = @match step begin
    Step.Loop(; specs) => names_in([children_of(spec)[1] for spec in specs])
    Step.Binding(; target) => names_in([target])
    Step.Guard(; tests) => Set{String}()
end

"""
Macros of Base and standard library that give value and leave code around them alone. String macros go by name before
quote (`r"a"`).
"""
const VALUE_MACROS = (
    "@view",
    "@views",
    "@inbounds",
    "@sprintf",
    "@something",
    "@coalesce",
    "@NamedTuple",
    "r",
    "b",
    "s",
    "v",
    "raw",
    "lazy",
    "big",
)

"""Whether macro call `node` only gives value: `VALUE_MACROS` holds its name, and package binds no macro of that name."""
function gives_value(
    file::SyntaxFile, node::SyntaxNode, bound::AbstractSet{<:AbstractString}
)::Bool
    name = macro_name(file, node)
    return name in VALUE_MACROS &&
           !((startswith(name, '@') ? name : "@$(name)_str") in bound)
end

"""
Whether code in `nodes` can leave loop: `return`, `break`, `continue`, or macro whose expansion can hold one
(`gives_value`).
"""
jumps(
    file::SyntaxFile,
    nodes::AbstractVector{<:JS.AbstractSyntaxNode},
    bound::AbstractSet{<:AbstractString},
)::Bool = any(
    node ->
        kind_name(node) in EXITS ||
        (kind_name(node) == "macrocall" && !gives_value(file, node, bound)),
    (inner for node in nodes for inner in descendants(node)),
)

"""Kinds that open scope of local names."""
const LOCAL_SCOPES = ("for", "while", "let", "try", "generator", SCOPES...)

"""
Whether scope around `loop` binds one of `names` too. Assignment in loop then changes that local; clause of
comprehension would bind new one.
"""
function bound_around(
    file::SyntaxFile, loop::SyntaxNode, names::AbstractSet{<:AbstractString}
)::Bool
    around, inside = ancestors(loop), extent(file, loop)
    return any(file.bindings) do site
        (site.kind == BindingKind.field || !(identifier_name(site.name) in names)) &&
            return false
        span(file, site.name).first_byte in inside && return false
        outer = ancestors(site.name)
        home = findfirst(ancestor -> kind_name(ancestor) in LOCAL_SCOPES, outer)
        return !isnothing(home) && any(ancestor -> ancestor === outer[home], around)
    end
end

"""Clause of comprehension: `for` or `if` part, and steps it states."""
const Clause = @NamedTuple{text::String, steps::Vector{Step.Type}}

"""Wide form of `Clause` for argument annotations."""
const AbstractClause = NamedTuple{
    (:text, :steps),<:Tuple{AbstractString,AbstractVector{Step.Type}}
}

"""
Count of nested generators that inference follows: `[v for x in xs for y in (f(x),) for z in (g(y),)]` nests two.
With three, inferred element type is lost.
"""
const NESTED = 2

"""Text of tuple `node` with parentheses: `a, b` of assignment has none."""
tuple_text(file::SyntaxFile, node::JS.AbstractSyntaxNode)::String =
    (text=source(file, node); startswith(text, '(') ? text : "($text)")

"""Text of assignment target `node` as loop variable."""
variable(file::SyntaxFile, node::JS.AbstractSyntaxNode)::String =
    kind_name(node) == "tuple" ? tuple_text(file, node) : source(file, node)

"""Text of value `node` as element of array or tuple."""
function element(file::SyntaxFile, node::SyntaxNode)::String
    kind_name(node) == "tuple" && return tuple_text(file, node)
    return kind_name(node) == "juxtapose" ? source(file, node) : operand(file, node, :(=>))
end

"""Text of value `node` with assertion of `type`: `(x / 3)::Real`."""
function asserted(file::SyntaxFile, node::SyntaxNode, type::SyntaxNode)::String
    text = kind_name(node) == "tuple" ? tuple_text(file, node) : operand(file, node, :(::))
    return "$text::$(operand(file, type, :(::)))"
end

"""
`for` clauses of consecutive `bindings`: `y = f(x)` gives `for y in (f(x),)`.
Merge independent bindings unless guard at or beyond `position` tests them. `tested` indexes each name's last test.
"""
function binding_clauses(
    file::SyntaxFile,
    bindings::AbstractVector{Step.Type},
    tested::AbstractDict{<:AbstractString,<:Integer},
    position::Integer,
)::Vector{Clause}
    groups, open = Vector{Step.Type}[], Set{String}()
    for binding in bindings
        names = bound_by(binding)
        # Destructuring can run iteration or property access before next assignment evaluates.
        alone =
            kind_name(binding.target) == "tuple" ||
            any(name -> get(tested, name, 0) >= position, names)
        if alone ||
            isempty(open) ||
            !isdisjoint(union(names, names_in(read_nodes(binding))), open)
            push!(groups, [binding])
            open = alone ? Set{String}() : names
        else
            push!(last(groups), binding)
            union!(open, names)
        end
    end
    return Clause[
        (
            text=if length(group) == 1
                "for $(variable(file, only(group).target)) in ($(element(file, only(group).given)),)"
            else
                "for ($(join((variable(file, step.target) for step in group), ", "))) in (($(join((element(file, step.given) for step in group), ", "))),)"
            end,
            steps=group,
        ) for group in groups
    ]
end

"""Clauses of comprehension that `steps` give, first `for` first. Guards in row share one `if`."""
function clauses(file::SyntaxFile, steps::AbstractVector{Step.Type})::Vector{Clause}
    found, bindings, guards = Clause[], Step.Type[], Step.Type[]
    tested = Dict{String,Int}()
    if any(step -> isa_variant(step, Step.Binding), steps)
        for (position, step) in enumerate(steps)
            isa_variant(step, Step.Guard) || continue
            for name in names_in(step.tests)
                tested[name] = position
            end
        end
    end
    for (position, step) in enumerate(steps)
        if isa_variant(step, Step.Binding)
            push!(bindings, step)
            continue
        end
        if !isempty(bindings)
            append!(found, binding_clauses(file, bindings, tested, position))
            empty!(bindings)
        end
        if isa_variant(step, Step.Loop)
            append!(
                found,
                (text="for " * source(file, spec), steps=[step]) for spec in step.specs
            )
        else
            push!(guards, step)
            if position == lastindex(steps) || !isa_variant(steps[position + 1], Step.Guard)
                text = "if " * join((guard.condition for guard in guards), " && ")
                push!(found, (text=text, steps=copy(guards)))
                empty!(guards)
            end
        end
    end
    return found
end

"""
Fill loop as comprehension. `text` goes between brackets. `nodes` records reads, and `bound` records local names.
`stepwise` means comprehension advances source like loop. Comprehension with one clause takes source length first.
"""
@concrete struct Fill
    text <: AbstractString
    nodes <: AbstractVector{<:JS.TreeNode{<:JS.AbstractSyntaxData}}
    bound <: AbstractSet{<:AbstractString}
    stepwise::Bool
end

"""Longest comprehension that takes one line."""
const ONE_LINE = 80

"""
Text of comprehension with `value` and `parts` (`clauses`), with `comments` above part they belong to: part 0 is value.
Text without comment and line break takes one line when it fits.
"""
function layout(
    value::AbstractString,
    parts::AbstractVector{<:AbstractClause},
    comments::AbstractDict{<:Integer,<:AbstractVector{<:AbstractString}},
    indent::AbstractString,
)::String
    texts = [value; [part.text for part in parts]]
    line = join(texts, " ")
    isempty(comments) && !contains(line, '\n') && length(line) <= ONE_LINE && return line
    inner = indent * "    "
    lines = String[
        inner * text for (part, own) in enumerate(texts) for
        text in [get(comments, part - 1, String[]); own]
    ]
    return "\n" * join(lines, "\n") * "\n" * indent
end

"""Source text of `bytes` in `file`."""
text_at(file::SyntaxFile, bytes::AbstractVector{<:Integer})::String =
    file.text[first(bytes):thisind(file.text, last(bytes))]

"""
Comments inside `loop` by comprehension part. Use 0 for value made by `rest` and `pushed`.
Attach comment to step on its line, or next step. Attach trailing comment to value.
Comments already in preserved node or binding text stay there.
"""
function part_comments(
    file::SyntaxFile,
    loop::SyntaxNode,
    nodes::AbstractVector{<:JS.AbstractSyntaxNode},
    parts::AbstractVector{<:AbstractClause},
    rest::AbstractVector{Step.Type},
    pushed::AbstractVector{<:Integer},
)::Dict{Int,Vector{String}}
    owners = @NamedTuple{bytes::UnitRange{Int}, part::Int}[
        (bytes=step.extent, part=part) for (part, clause) in enumerate(parts) for
        step in clause.steps
    ]
    append!(owners, ((bytes=step.extent, part=0) for step in rest))
    push!(owners, (bytes=pushed, part=0))
    kept, found = [extent(file, node) for node in nodes], Dict{Int,Vector{String}}()
    append!(kept, (step.extent for step in rest))
    for comment in comments_in(file, extent(file, loop))
        start = first(comment)
        any(bytes -> start in bytes, kept) && continue
        line = line_start(file, start)
        holder = findlast(
            owner ->
                start in owner.bytes ||
                (last(owner.bytes) < start && line_start(file, last(owner.bytes)) == line),
            owners,
        )
        isnothing(holder) &&
            (holder = findfirst(owner -> first(owner.bytes) > start, owners))
        part = isnothing(holder) ? 0 : owners[holder].part
        push!(get!(Vector{String}, found, part), text_at(file, comment))
    end
    return found
end

"""
Whether assignment syntax of `node` gives keyword argument or named tuple field.
Ignore grouped expressions, which can represent assignments.
"""
function passes_keyword(file::SyntaxFile, node::JS.AbstractSyntaxNode)::Bool
    kind_name(node) == "=" || return false
    haskey(file.groups, node) && return false
    around = parent_of(node)
    isnothing(around) && return false
    kind = kind_name(around)
    if kind == "parameters"
        owner = parent_of(around)
        return !isnothing(owner) && kind_name(owner) in ("call", "dotcall", "tuple")
    end
    kind == "tuple" && return true
    return kind in ("call", "dotcall") &&
           Facts.JS.is_prefix_call(around) &&
           node !== first(children_of(around))
end

"""
Fill that `for` statement `loop` of `file` states, when it only builds values for `target`; else `nothing`. Bindings and
`continue` guards of body become clauses. Bindings after last guard stay statements, in `begin` block that gives value.
`nothing` too when clauses nest past `NESTED`, or loop assigns local of code around it (`bound_around`).
`bound` holds names that package binds (`bound_names`). `stated` is element type that value asserts, if any.
"""
function fill_of(
    file::SyntaxFile,
    loop::SyntaxNode,
    target::AbstractString,
    bound::AbstractSet{String},
    stated::Union{Nothing,SyntaxNode},
)::Union{Nothing,Fill}
    steps = Step.Type[]
    pushed = loop_steps!(steps, file, loop, target, bound)
    if isnothing(pushed)
        return nothing
    end
    nodes = SyntaxNode[reduce(vcat, map(read_nodes, steps)); pushed.node]
    if jumps(file, nodes, bound) || target in names_in(nodes)
        return nothing
    end
    # Guards state their tests with `!` of Base.
    if "!" in bound
        return nothing
    end
    # A filter and its value can run in different scopes. Extra bindings can change which local they see.
    expressions = SyntaxNode[pushed.node]
    for step in steps
        if isa_variant(step, Step.Loop)
            append!(expressions, (children_of(spec)[2] for spec in step.specs))
        else
            append!(expressions, read_nodes(step))
        end
    end
    assigns = any(
        node ->
            kind_name(node) in ("=", "op=", "local", "global", "const") &&
            !passes_keyword(file, node),
        (inner for expression in expressions for inner in descendants(expression)),
    )
    if assigns
        return nothing
    end
    # `for outer i in xs` assigns local of code around loop.
    if any(node -> kind_name(node) == "outer", reduce(vcat, map(descendants, nodes)))
        return nothing
    end
    assigned, introduced = Set{String}(), Set{String}()
    for step in steps
        names = bound_by(step)
        union!(introduced, names)
        isa_variant(step, Step.Binding) && union!(assigned, names)
    end
    if target in introduced || bound_around(file, loop, assigned)
        return nothing
    end
    # Moving assignment to a later generator can rebind a name instead of updating its captured local.
    if !isempty(assigned)
        deferred = SyntaxNode[
            inner for node in nodes for
            inner in descendants(node) if kind_name(inner) in DEFERRED
        ]
        if !isdisjoint(assigned, names_in(deferred))
            return nothing
        end
    end
    settled = something(findlast(step -> !isa_variant(step, Step.Binding), steps))
    parts, rest = clauses(file, @view(steps[1:settled])), @view(steps[(settled + 1):end])
    if count(part -> startswith(part.text, "for "), parts) - 1 > NESTED
        return nothing
    end
    start = span(file, loop).first_byte
    indent =
        match(r"^\s*", file.text[line_start(file, start):prevind(file.text, start)]).match
    comments = part_comments(file, loop, nodes, parts, rest, pushed.extent)
    value = if isnothing(stated)
        element(file, pushed.node)
    else
        asserted(file, pushed.node, stated)
    end
    if !isempty(rest)
        deeper = "\n" * indent * "        "
        lines = [[text_at(file, step.extent) for step in rest]; value]
        value = "begin" * deeper * join(lines, deeper) * "\n" * indent * "    end"
    end
    return Fill(
        layout(value, parts, comments, String(indent)), nodes, introduced, length(parts) > 1
    )
end

end
