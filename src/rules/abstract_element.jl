"""
`abstract-element` (F122): container built with abstract element type.

## Description
Reports containers with abstract element, key or value types in package methods.
Checks typed literals, comprehensions, container constructors and `similar`.
Bare and partial parametric types count, as do bounds and unions with abstract members.

## Rationale
Abstract element types can require boxed storage and leave concrete types unknown on read.
Concrete element types can help compiler specialize code that reads elements.

## Example
```julia
scores(results) = Real[result.score for result in results]
```

## Alternative
```julia
scores(results, ::Type{T}) where {T} = T[result.score for result in results]
```

## Limitations
`Any`, `Type`, `Function` and `Exception` pass, alone or in unions: their values each have own type. Write `Any[]`
where elements share no type. Type parameter of method passes. Union of concrete types (`Union{Nothing, Int}[]`) and
tuple of such types pass. Code outside method bodies passes.

## Fix
Drops element type where values give concrete one in every inferred unit (`types.md`, Element types from values).
`Real[result for result in results]` becomes `[result for result in results]`. `Dict{Int, Real}(pairs)` becomes
`Dict(pairs)`. Later writes must store that element type. Fix is `safe` for container that stays in method, `likely`
when Corset chose argument types, and `breaking` for returned container: callers see narrowed element type. A breaking fix can also open result annotation.
Fix stays `manual` if opening would remove conversion from another return or inference can miss a return.
Calls to functions with `!` names or closures can write unseen and keep fix `manual`.
Writes in method whose argument types Corset chose (stand-ins) keep fix `manual`: other callers can write other types.
Fill loop is exception: comprehension takes types that each caller gives.
Loop that fills empty container becomes comprehension, whose values give element type (`Facts.Fills`). Every write
must store one concrete type. Loop before fix:
```julia
out = Real[]
for x in xs
    y = f(x)
    if isnothing(y)
        continue
    end
    push!(out, y)
end
```
Comprehension after fix:
```julia
out = [y for x in xs for y in (f(x),) if !isnothing(y)]
```
Returned list asserts its element type when other callers can pass abstract element types: `[(x / 3)::Real for x in xs]`.
Without assertion, empty list is `Any[]`. Value of other caller that needs `convert` to reach element type fails assertion.
Package method of `collect` for filtered or nested generators keeps fix `manual`. Returned `Dict` and list of generic
structs stay `manual` there.
Container of generic structs that no value types (`Item[]` as argument, early return or default) names concrete type that
package builds: fix adds `const PlainItem = Item{String, Int}` after struct and writes `PlainItem[]`. It uses constant
that package has already. Constant is union when package builds two or three types. Fix is `breaking`: list rejects `Item`
with other parameters, which callers can build. It stays `manual` when package builds more types, or when only callers
pick type.
Fix keeps package itself working: it updates type of local that holds container, and opens type assertions
(`notes(words)::Vector{Note}`) in package methods. Fix stays `manual` while package method or field takes exactly old
container type, or `isa` tests for it. Fix of `overspecified-type` opens such argument first; next round then fixes list.
Loop with other work or several writes, literal of mixed value types, constructor that package overloads and other sites stay `manual`.
"""
module AbstractElement

using ConcreteStructs: @concrete
using ...Facts

const Fills = Facts.Fills

const NAME = Symbol("abstract-element")

"""Syntax kinds of typed literal and comprehension: `T[a b]`, `T[a; b]`, `T[x for x in xs]`. `T[a, b]` is `ref`."""
const TYPED_LITERALS = ("typed_hcat", "typed_vcat", "typed_ncat", "typed_comprehension")

"""Module of method, names bound inside it, and its `result` annotation."""
@concrete struct Scope
    mod::Module
    variables <: AbstractSet{Symbol}
    result <: Option{<:JS.TreeNode{<:JS.AbstractSyntaxData}}
end

"""`Scope` with concrete type parameters, for container elements."""
const PlainScope = Scope{Set{Symbol},Option{SyntaxNode}}

"""Edits of one part of fix. `Refused`: code does not allow that part, so whole fix stays `manual`."""
Facts.@data Rewrite begin
    Edits(Vector{Edit{String}})
    Refused()
end

"""Whether leftmost name of `node` is bound inside method."""
function locally_bound(scope::Scope, file::SyntaxFile, node::JS.AbstractSyntaxNode)::Bool
    kind_name(node) in ("Identifier", ".") || return false
    return Symbol(first(split(source(file, node), '.'; limit=2))) in scope.variables
end

"""Type of name `node` when method has no local binding of its leftmost name."""
scoped_type(
    scope::Scope, file::SyntaxFile, node::JS.AbstractSyntaxNode
)::Union{Nothing,Type} =
    locally_bound(scope, file, node) ? nothing : resolve_type(scope.mod, file, node)

"""Add type parameter names of `method` to `names`."""
function parameter_names!(names::AbstractSet{Symbol}, method::Method)::Nothing
    signature = method.sig
    while signature isa UnionAll
        push!(names, signature.var.name)
        signature = signature.body
    end
    return nothing
end

"""Count of type parameters that `type` leaves free: 1 for `Vector`, 2 for `Array`, 0 for `Int`."""
function free_parameters(type::Type)::Int
    count = 0
    while type isa UnionAll
        count, type = count + 1, type.body
    end
    return count
end

"""Union of resolved member types, or `nothing` when any member is unresolved."""
function resolved_union(
    scope::Scope, file::SyntaxFile, members::AbstractVector{<:JS.AbstractSyntaxNode}
)::Union{Nothing,Type}
    types = Type[]
    for member in members
        type = scoped_type(scope, file, member)
        isnothing(type) && return nothing
        push!(types, type)
    end
    return Union{types...}
end

"""
Whether `node` names abstract element type in `scope`.
Includes bare and partial parametric types, bounds and unions with abstract members.
`Any`, `Type`, `Function`, `Exception`, type parameters and unresolved syntax pass.
"""
function vague(scope::Scope, file::SyntaxFile, node::SyntaxNode)::Bool
    kind_name(node) in ("<:", ">:") && return true
    if kind_name(node) == "curly"
        parts = children_of(node)
        head = scoped_type(scope, file, parts[1])
        isnothing(head) && return false
        if head === Union
            members = @view parts[2:end]
            type = resolved_union(scope, file, members)
            return isnothing(type) ? any(part -> vague(scope, file, part), members) :
                   !Facts.settled(type)
        end
        head <: Type && return false
        head === Tuple && return any(part -> vague(scope, file, part), parts[2:end])
        any(part -> kind_name(part) in ("<:", ">:"), parts[2:end]) && return true
        return isabstracttype(Base.unwrap_unionall(head)) ||
               free_parameters(head) > length(parts) - 1
    end
    type = scoped_type(scope, file, node)
    return !isnothing(type) && !Facts.settled(type)
end

"""Whether call with `signature` reaches method in `world`, and each one it can reach belongs to Base."""
function reaches_base(@nospecialize(signature::Type), world::UInt)::Bool
    methods = matching_methods(signature, world)
    return !isempty(methods) && all(method -> method.module === Base, methods)
end

"""Whether `node` names literal element type and applicable indexing methods belong to Base."""
function literal_type(
    scope::Scope,
    file::SyntaxFile,
    node::SyntaxNode,
    items::AbstractVector{<:JS.AbstractSyntaxNode},
    world::UInt,
)::Bool
    head = kind_name(node) == "curly" ? children_of(node)[1] : node
    type = scoped_type(scope, file, head)
    isnothing(type) && return false
    selector = Type{type}
    if head !== node
        if type === Union
            parameters = children_of(node)
            element = resolved_union(scope, file, @view(parameters[2:end]))
            isnothing(element) && return false
            selector = Type{element}
        else
            selector = Type{<:type}
        end
    end
    indices =
        any(item -> kind_name(item) == "...", items) ? Vararg{Any} :
        Vararg{Any,length(items)}
    return reaches_base(Tuple{typeof(getindex),selector,indices}, world)
end

"""Whether call head resolves to Base `similar` in method scope."""
function calls_similar(scope::Scope, file::SyntaxFile, node::SyntaxNode)::Bool
    call_head(node) == "similar" || return false
    callee = callee_node(node)
    locally_bound(scope, file, callee) && return false
    owner = scope.mod
    if kind_name(callee) == "."
        qualifier = first(children_of(callee))
        identifier_name(qualifier) == "Base" || return false
        isdefined(owner, :Base) && getglobal(owner, :Base) === Base || return false
        owner = Base
    end
    return isdefined(owner, :similar) && getglobal(owner, :similar) === Base.similar
end

"""Element type nodes of construction `node` that are not concrete in `scope`."""
function vague_elements(
    scope::Scope, file::SyntaxFile, node::SyntaxNode, world::UInt
)::Vector{SyntaxNode}
    kind, parts = kind_name(node), children_of(node)
    if kind == "ref"
        return vague(scope, file, parts[1]) &&
               literal_type(scope, file, parts[1], @view(parts[2:end]), world) ?
               [parts[1]] : SyntaxNode[]
    end
    if kind in TYPED_LITERALS
        return vague(scope, file, parts[1]) ? [parts[1]] : SyntaxNode[]
    end
    kind == "call" || return SyntaxNode[]
    if calls_similar(scope, file, node)
        arguments = filter(part -> kind_name(part) != "parameters", parts[2:end])
        return length(arguments) >= 2 && vague(scope, file, arguments[2]) ? [arguments[2]] :
               SyntaxNode[]
    end
    callee = parts[1]
    kind_name(callee) == "curly" || return SyntaxNode[]
    head = scoped_type(scope, file, children_of(callee)[1])
    held = isnothing(head) ? 0 : get(Facts.HELD, Base.unwrap_unionall(head).name, 0)
    return SyntaxNode[
        part for
        part in children_of(callee)[2:min(end, 1 + held)] if vague(scope, file, part)
    ]
end

"""Manual fix text of construction that values cannot type."""
const MANUAL = "name concrete element type, or type parameter of method; write `Any` where elements share no type"

"""Finding for element type `node` of construction in `file`, with `fix` of construction."""
function element_finding(file::SyntaxFile, node::JS.AbstractSyntaxNode, fix::Fix)::Finding
    text = source(file, node)
    return finding(
        NAME,
        file,
        node;
        kind=:abstract_element,
        confidence=Confidence.definite,
        message="container holds `$text`, which is not concrete",
        label="abstract element type",
        why="abstract storage can box elements and leave concrete types unknown on read",
        fix,
    )
end

"""
Element facts of each construction span (`ElementValues`): exact span of construction node, or line span of
construction alone on its line. Units of one method each add fact.
"""
function facts_by_span(
    inference::InferenceFacts
)::Dict{Span,Vector{Facts.PlainElementValues}}
    found = Dict{Span,Vector{Facts.PlainElementValues}}()
    for fact in inference.element_values
        push!(get!(() -> Facts.PlainElementValues[], found, fact.span), fact)
    end
    return found
end

"""Whether `fact` lets construction drop element type: values give type that `fits`; other contents do not."""
typed_by_values(fact::ElementValues)::Bool = @match fact.contents begin
    Contents.Untyped(untyped) => fits(untyped, fact)
    Contents.Empty() => false
    Contents.Filled(_) => false
    Contents.Promoting() => false
    Contents.Overloaded() => false
end

"""
Whether `untyped` type of values can replace declared container type of `fact`.
Container name and parameters outside held types must match. Each held type must be `settled` and subtype its declared type.
Each later write must store its element type. Each `convert` of container must keep it: conversion to declared type
would copy it back.
"""
function fits(untyped::Type, fact::ElementValues)::Bool
    declared = fact.declared
    untyped isa DataType || return false
    declared isa DataType || return false
    untyped.name === declared.name || return false
    held = Facts.HELD[declared.name]
    all(
        position ->
            Facts.settled(untyped.parameters[position]) &&
            untyped.parameters[position] <: declared.parameters[position],
        1:held,
    ) || return false
    untyped.parameters[(held + 1):end] == declared.parameters[(held + 1):end] ||
        return false
    element =
        held == 1 ? untyped.parameters[1] :
        Pair{untyped.parameters[1],untyped.parameters[2]}
    all(written -> written <: element, fact.written) || return false
    return all(target -> untyped <: target, fact.converted)
end

"""
Edit that drops written element type of construction `node` in `scope`.
Constructor head must name same untyped constructor inference used, with parameters for held types only.
Return `nothing` for other syntax.
"""
function drop_edit(
    scope::Scope, file::SyntaxFile, node::SyntaxNode, declared::DataType
)::Union{Nothing,Edit}
    kind, parts = kind_name(node), children_of(node)
    kind in ("ref", "typed_comprehension") && return Edit(span(file, parts[1]), "")
    kind == "call" || return nothing
    callee = callee_node(node)
    kind_name(callee) == "curly" || return nothing
    pieces = children_of(callee)
    length(pieces) - 1 == Facts.HELD[declared.name] || return nothing
    head = first(pieces)
    constructor = scoped_type(scope, file, head)
    (
        constructor === declared.name.wrapper ||
        (constructor === Vector && declared <: Vector) ||
        (constructor === Matrix && declared <: Matrix)
    ) || return nothing
    return Edit(span(file, callee), source(file, head))
end

"""
Whether callers receive container of `facts`, through result annotation or other escape, and can give argument types that
hide its element type from inference. Empty comprehension then gives `Any[]`, which `Vector{<:Real}` rejects.
"""
needs_bound(facts::AbstractVector{<:ElementValues})::Bool =
    any(fact -> fact.chosen, facts) &&
    any(fact -> fact.escapes || !is_error(fact.result), facts)

"""
Whether assertion of `declared` element type on each value types empty container. Base widens generic struct without
its parameters to `Any`, and gives `Dict{Any, Any}` for pairs without concrete type.
"""
function bound_holds(declared::DataType)::Bool
    if Facts.HELD[declared.name] != 1
        return false
    end
    element = first(declared.parameters)
    return Base.promote_typejoin_union(element) <: element
end

"""
Edits that drop element type of construction `node` (`drop_edit`). With `stated` type, value of comprehension or generator
asserts it. `Refused` for other construction that can come out empty: splat, and constructor call on other container.
"""
function drop_edits(
    scope::Scope,
    file::SyntaxFile,
    node::SyntaxNode,
    declared::DataType,
    stated::Union{Nothing,SyntaxNode},
)::Rewrite.Type
    dropped = drop_edit(scope, file, node, declared)
    if isnothing(dropped)
        return Rewrite.Refused()
    end
    if isnothing(stated)
        return Rewrite.Edits([dropped])
    end
    parts = kind_name(node) == "call" ? call_arguments(node) : children_of(node)[2:end]
    if kind_name(node) == "ref"
        splat = any(part -> kind_name(part) == "...", parts)
        return splat ? Rewrite.Refused() : Rewrite.Edits([dropped])
    end
    source_node = only(parts)
    if kind_name(source_node) != "generator"
        return Rewrite.Refused()
    end
    element = first(children_of(source_node))
    return Rewrite.Edits([
        dropped, Edit(span(file, element), Fills.asserted(file, element, stated))
    ])
end

"""Local that `assignment` binds to empty container, and `loop` that fills it."""
const Filling = @NamedTuple{target::String, assignment::SyntaxNode, loop::SyntaxNode}

"""
Statements that bind local to container `node` and fill it: `for` loop must be first statement after assignment, in same
block, that names local. `nothing` for other use, and when statement between them can jump: fix moves assignment to loop.
"""
function filling(
    file::SyntaxFile, node::JS.AbstractSyntaxNode, bound::AbstractSet{<:AbstractString}
)::Union{Nothing,Filling}
    assignment = parent_of(node)
    if kind_name(assignment) != "="
        return nothing
    end
    target, block = identifier_name(first(children_of(assignment))), parent_of(assignment)
    if isnothing(target) || kind_name(block) != "block"
        return nothing
    end
    statements = children_of(block)
    start = something(findfirst(statement -> statement === assignment, statements))
    reader = findnext(
        statement -> target in Fills.names_in([statement]), statements, start + 1
    )
    if isnothing(reader) || kind_name(statements[reader]) != "for"
        return nothing
    end
    between = @view statements[(start + 1):(reader - 1)]
    if Fills.jumps(file, between, bound)
        return nothing
    end
    return (target=target, assignment=assignment, loop=statements[reader])
end

"""
Edits that replace `loop` with `statement` and delete lines of `assignment`. Comments on those lines move above statement.
`Refused` when other code shares lines of either, or when code uses value of loop.
"""
function moved_assignment(
    file::SyntaxFile, assignment::SyntaxNode, loop::SyntaxNode, statement::AbstractString
)::Rewrite.Type
    if !discarded(loop)
        return Rewrite.Refused()
    end
    whole, place = span(file, assignment), span(file, loop)
    lines = owned_lines(file, whole)
    if isnothing(lines) || isnothing(owned_lines(file, place))
        return Rewrite.Refused()
    end
    start = line_start(file, place.first_byte)
    indent = file.text[start:prevind(file.text, place.first_byte)]
    notes = [
        Fills.text_at(file, comment) * "\n" * indent for comment in comments_in(file, lines)
    ]
    return Rewrite.Edits([line_deletion(file, lines), Edit(place, join(notes) * statement)])
end

"""Iterators that comprehension of fill loop collects: filtered generator, or nested `for` clauses."""
const FILL_ITERATORS = Union{Base.Generator{<:Iterators.Filter},Iterators.Flatten}

"""Whether calls of `callee` type on `FILL_ITERATORS` reach methods of Base alone in `world`."""
collects_fill(@nospecialize(callee::Type), world::UInt)::Bool =
    reaches_base(Tuple{callee,FILL_ITERATORS}, world)

"""
Text of container that `fill` states in place of empty container `node`: comprehension for `Vector`, generator call for
`Set`. `nothing` for other container, for constructor with arguments (`Vector{T}(undef, n)` holds `n` elements), and
when package method takes generator (`collects_fill`).
"""
function filled_text(
    scope::Scope,
    file::SyntaxFile,
    node::SyntaxNode,
    declared::Type,
    fill::Fills.Fill,
    world::UInt,
)::Union{Nothing,String}
    comprehension = collects_fill(typeof(collect), world) ? "[$(fill.text)]" : nothing
    if kind_name(node) == "ref"
        return comprehension
    end
    if kind_name(node) != "call" || !isempty(call_arguments(node))
        return nothing
    end
    head = first(children_of(callee_node(node)))
    constructor = scoped_type(scope, file, head)
    if constructor === Vector
        return comprehension
    end
    generates = constructor === Set && declared <: Set && collects_fill(Type{Set}, world)
    return generates ? "$(source(file, head))($(fill.text))" : nothing
end

"""Container type that writes in unit of `fact` give; `nothing` for other contents."""
written_type(fact::ElementValues)::Union{Nothing,Type} = @match fact.contents begin
    Contents.Filled(type) => type
    _ => nothing
end

"""
Whether fill loop can narrow its container without new conversion. Unit with chosen argument types takes one write only:
other callers can give second write value of other type.
"""
function filled_by_writes(fact::ElementValues)::Bool
    type = written_type(fact)
    return !isnothing(type) &&
           !(fact.chosen && length(fact.written) > 1) &&
           all(target -> type <: target, fact.converted)
end

"""
Edits that state fill loop of empty container `node` as comprehension; `Refused` when loop does other work
(`Fills.fill_of`), or comprehension has hazard (`Fills.hazard`). Loop that takes source step by step only: other
comprehension takes length of source first, and `push-loop` reports such loop. Values assert `stated` type, if any.
"""
function fill_edits(
    scope::Scope,
    file::SyntaxFile,
    node::JS.AbstractSyntaxNode,
    declared::Type,
    index::Fills.FileIndex,
    stated::Union{Nothing,SyntaxNode},
    world::UInt,
)::Rewrite.Type
    found = filling(file, node, index.bound)
    if isnothing(found)
        return Rewrite.Refused()
    end
    (; target, assignment, loop) = found
    fill = Fills.fill_of(file, loop, target, index.bound, stated)
    if isnothing(fill) || !fill.stepwise
        return Rewrite.Refused()
    end
    captured = setdiff(Fills.names_in(fill.nodes), fill.bound)
    if Fills.captures_per_value(loop, captured, index.bound) ||
        !isnothing(Fills.hazard(file, index, target, loop, captured))
        return Rewrite.Refused()
    end
    text = filled_text(scope, file, node, declared, fill, world)
    if isnothing(text)
        return Rewrite.Refused()
    end
    return moved_assignment(file, assignment, loop, "$target = $text")
end

"""Type that fix gives container of `fact`: its values, or what writes store."""
given_type(fact::ElementValues)::Union{Nothing,Type} = @match fact.contents begin
    Contents.Untyped(type) => type
    _ => written_type(fact)
end

"""
Type that annotation `node` names. When `opens`, element type of container that is not settled takes `<:`: `Vector{<:Real}`
for `Vector{Real}`. Adds first byte of each such element type to `starts`. Types inside tuple stay as written.
`nothing` when part of annotation has no known type.
"""
function opened_type!(
    starts::AbstractVector{<:Integer},
    scope::Scope,
    file::SyntaxFile,
    node::SyntaxNode,
    opens::Bool,
)::Union{Nothing,Type}
    if kind_name(node) != "curly"
        return scoped_type(scope, file, node)
    end
    head, parts... = children_of(node)
    constructor = scoped_type(scope, file, head)
    if isnothing(constructor)
        return nothing
    end
    if constructor === Union
        members = [opened_type!(starts, scope, file, part, opens) for part in parts]
        return any(isnothing, members) ? nothing : Union{members...}
    end
    container = opens && constructor <: Union{AbstractArray,AbstractDict,AbstractSet}
    variables, arguments = TypeVar[], Any[]
    for part in parts
        if kind_name(part) in Facts.LITERAL_LEAVES
            push!(arguments, part.val)
            continue
        end
        bounded = kind_name(part) == "<:"
        named = bounded ? only(children_of(part)) : part
        held = opened_type!(starts, scope, file, named, container)
        if isnothing(held)
            return nothing
        end
        if bounded || (container && !Facts.settled(held))
            bounded || push!(starts, span(file, part).first_byte)
            held = TypeVar(:T, held)
            push!(variables, held)
        end
        push!(arguments, held)
    end
    return foldr(UnionAll, variables; init=constructor{arguments...})
end

"""Edit that writes `<:` in annotation `node` before type at each byte of `starts` (`opened_type!`)."""
function opened_edit(
    file::SyntaxFile, node::SyntaxNode, starts::AbstractVector{<:Integer}
)::Edit{String}
    place = span(file, node)
    text = file.text[place.first_byte:thisind(file.text, place.last_byte)]
    pieces, start = String[], 1
    for position in sort(starts)
        stop = position - place.first_byte + 1
        push!(pieces, text[start:prevind(text, stop)])
        start = stop
    end
    push!(pieces, text[start:end])
    return Edit(place, join(pieces, "<:"))
end

"""Kinds of expressions that can give container of other method: `notes(words)`, `cache[key]`, `page.notes`."""
const READ_KINDS = ("call", "ref", ".")

"""
Edits that open type assertions in methods of `files`, by container type they name: `notes(words)::Vector{Note}` becomes
`notes(words)::Vector{<:Note}`. Assertion throws for container with other element type; annotation of signature or local
converts it.
"""
function assertion_edits(
    scopes::IdDict{SyntaxNode,<:Scope}, files::AbstractVector{<:SyntaxFile}
)::IdDict{Type,Vector{Edit{String}}}
    found = IdDict{Type,Vector{Edit{String}}}()
    for file in files, node in forms(file, "::")
        parts, around = children_of(node), parent_of(node)
        owner = enclosing_definition(scopes, node)
        # Signature has same form: `g(x)::T = x`.
        signature =
            kind_name(around) in ("=", "function", "where") &&
            first(children_of(around)) === node
        if isnothing(owner) ||
            length(parts) != 2 ||
            !(kind_name(first(parts)) in READ_KINDS) ||
            signature
            continue
        end
        scope, starts = scopes[owner.definition], Int[]
        declared = opened_type!(Int[], scope, file, last(parts), false)
        opened_type!(starts, scope, file, last(parts), true)
        if !isnothing(declared) && !isempty(starts)
            opened = opened_edit(file, last(parts), starts)
            for member in Base.uniontypes(declared)
                push!(get!(Vector{Edit{String}}, found, member), opened)
            end
        end
    end
    return found
end

"""
Types that `isa` tests in methods of `files` name: `found isa Vector{Note}` is false for container with other element type.
Opened test can send list of other caller to branch that writes it, so test takes no edit.
"""
function tested_types(
    scopes::IdDict{SyntaxNode,<:Scope}, files::AbstractVector{<:SyntaxFile}
)::Vector{Type}
    found = Type[]
    for file in files, node in forms(file, "call")
        owner = enclosing_definition(scopes, node)
        if isnothing(owner) || call_head(node) != "isa" || length(children_of(node)) != 3
            continue
        end
        scope = scopes[owner.definition]
        tested = opened_type!(Int[], scope, file, last(children_of(node)), false)
        if !isnothing(tested)
            push!(found, tested)
        end
    end
    return found
end

"""
Edits to let result annotation pass changed container in each of `facts`; `given` lists its new type in each. Empty
when annotation passes it already. With `built`, return that has new type already may lose its conversion.
`Refused` if an existing return needs conversion or if the opened annotation needs conversion.
Return that chosen argument types skip counts as `Any`, which needs conversion.
"""
function annotation_edits(
    scope::Scope,
    file::SyntaxFile,
    facts::AbstractVector{<:ElementValues},
    given::AbstractVector{<:Type},
    built::Bool,
)::Rewrite.Type
    returned = [
        (type=type, result=unwrap(fact.result)) for
        (type, fact) in zip(given, facts) if !is_error(fact.result)
    ]
    if all(passed -> passed.type <: passed.result.type, returned)
        return Rewrite.Edits(Edit{String}[])
    end
    if is_error(scope.result)
        return Rewrite.Refused()
    end
    annotation, starts = unwrap(scope.result), Int[]
    opened = opened_type!(starts, scope, file, annotation, true)
    if isnothing(opened)
        return Rewrite.Refused()
    end
    passes = all(
        passed ->
            passed.type <: opened &&
            !isempty(passed.result.returned) &&
            all(
                type ->
                    type <: opened &&
                    (type <: passed.result.type || (built && type <: passed.type)),
                passed.result.returned,
            ),
        returned,
    )
    if !passes
        return Rewrite.Refused()
    end
    return Rewrite.Edits([opened_edit(file, annotation, starts)])
end

"""
Tier of fix that narrows container of `facts`: `breaking` when container escapes, since callers see it. `likely` when
other callers can give argument types that no unit shows: package method for their narrowed type can take over.
"""
function element_tier(facts::AbstractVector{<:ElementValues})::Tier.T
    if any(fact -> fact.escapes, facts)
        return Tier.breaking
    end
    return any(fact -> fact.chosen, facts) ? Tier.likely : Tier.safe
end

"""
Fix that applies `container` rewrite, named `text`, together with `annotation` rewrite; `reason` says where element type
comes from. Opened annotation makes fix `breaking`: callers see narrower element type.
"""
function joined_fix(
    text::AbstractString,
    reason::AbstractString,
    container::Rewrite.Type,
    annotation::Rewrite.Type,
    tier::Tier.T,
)::Fix
    return @match (container, annotation) begin
        (Rewrite.Edits(edits), Rewrite.Edits(opened)) => if isempty(opened)
            Fix("$text: $reason", edits, tier)
        else
            Fix("$text and open result annotation: $reason", [edits; opened], Tier.breaking)
        end
        _ => manual_fix(MANUAL)
    end
end

"""
Fix of construction `node` from element `facts` of its units: drop written element type when values type it in every
unit (`typed_by_values`). Unit with chosen argument types (stand-ins) that writes into container keeps fix `manual`:
other callers can write values that narrowed type rejects. `element_tier` gives tier.
Container that starts empty takes values of its fill loop (`fill_edits`); `indexes` holds index of each file with one.
Values assert written type in `elements` when inference of other callers needs it (`needs_bound`).
"""
function construction_fix(
    scope::Scope,
    file::SyntaxFile,
    node::SyntaxNode,
    elements::AbstractVector{<:JS.AbstractSyntaxNode},
    facts::AbstractVector{<:ElementValues},
    indexes::AbstractDict{<:AbstractString,<:Fills.FileIndex},
    world::UInt,
)::Fix
    if isempty(facts) || !allequal(fact.declared for fact in facts)
        return manual_fix(MANUAL)
    end
    declared = first(facts).declared::DataType
    bounded = needs_bound(facts)
    if bounded && !bound_holds(declared)
        return manual_fix(MANUAL)
    end
    stated = bounded ? only(elements) : nothing
    if all(filled_by_writes, facts)
        text = "replace fill loop with comprehension"
        container = fill_edits(
            scope, file, node, declared, indexes[file.path], stated, world
        )
    elseif all(typed_by_values, facts) &&
        !any(fact -> fact.chosen && !isempty(fact.written), facts)
        text = "drop element type"
        container = drop_edits(scope, file, node, declared, stated)
    else
        return manual_fix(MANUAL)
    end
    given = Type[something(given_type(fact)) for fact in facts]
    return joined_fix(
        text,
        "values give element type",
        container,
        annotation_edits(scope, file, facts, given, false),
        element_tier(facts),
    )
end

"""
Type that element type `node` names once each generic package struct in it takes its plain type: `Union{Nothing, Item}`
becomes `Union{Nothing, PlainItem}`. Adds edit of each struct name to `edits`, and edits that define its constant.
`nothing` when part of `node` has no known type, or struct has no plain type that `scope` can name.
"""
function plain_element!(
    edits::AbstractVector{<:Edit},
    scope::Scope,
    file::SyntaxFile,
    node::SyntaxNode,
    plains::PlainNames,
)::Union{Nothing,Type}
    if kind_name(node) == "curly"
        values = Any[]
        for part in children_of(node)
            literal = kind_name(part) in Facts.LITERAL_LEAVES
            named = isempty(values) && !literal
            value = if literal
                part.val
            elseif named
                scoped_type(scope, file, part)
            else
                plain_element!(edits, scope, file, part, plains)
            end
            if isnothing(value)
                return nothing
            end
            push!(values, value)
        end
        return Core.apply_type(values...)
    end
    type = scoped_type(scope, file, node)
    if isnothing(type) || Facts.settled(type)
        return type
    end
    body = Base.unwrap_unionall(type)
    # Alias of union or of struct with some parameters names no struct alone.
    if !(body isa DataType)
        return nothing
    elseif body.name.wrapper !== type
        return nothing
    end
    plain = plain_name!(plains, body.name)
    if isnothing(plain)
        return nothing
    end
    used = plain_use(plains, plain, body.name, scope.mod)
    if isnothing(used) || Symbol(first(split(used.text, '.'))) in scope.variables
        return nothing
    end
    append!(edits, plain.alias.edits, used.edits)
    push!(edits, Edit(span(file, node), used.text))
    return plain.alias.type
end

"""
`declared` container type with plain `types` in place of its element types that are not settled, in order.
"""
function plain_container(
    declared::DataType, types::AbstractVector{<:Type}
)::Union{Nothing,DataType}
    parameters = Any[declared.parameters...]
    open = filter(
        position -> !Facts.settled(parameters[position]), 1:Facts.HELD[declared.name]
    )
    if length(open) != length(types)
        return nothing
    end
    parameters[open] .= types
    return declared.name.wrapper{parameters...}
end

"""Element type of values that container of `fact` holds when built; `element` when it starts empty or iterator gives them."""
filled_type(fact::ElementValues, element::Type)::Type = @match fact.contents begin
    Contents.Untyped(untyped) => eltype(untyped)
    Contents.Filled(filled) => eltype(filled)
    _ => element
end

"""
Whether unit of `fact` lets its container become `container`: each write can store its element type, and values fit it.
Stand-in value has other type: other callers can write it too.
"""
function holds_plain(fact::ElementValues, container::Type)::Bool
    element = eltype(container)
    return all(
        written -> typeintersect(written, element) !== Union{},
        [filled_type(fact, element); fact.written],
    )
end

"""
Parts of result annotation `Tuple{Vector{Note},Int}` that name type `declared`; none for other annotation. Return
converts container inside tuple to them.
"""
function tuple_parts(scope::Scope, file::SyntaxFile, declared::Type)::Vector{SyntaxNode}
    if !is_ok_and(annotation -> kind_name(annotation) == "curly", scope.result)
        return SyntaxNode[]
    end
    head, parts... = children_of(unwrap(scope.result))
    return SyntaxNode[
        part for part in parts if scoped_type(scope, file, head) === Tuple &&
            opened_type!(Int[], scope, file, part, false) == declared
    ]
end

"""Type of local that `node` initializes, when it names type `declared`: `found::Vector{Note} = Note[]`."""
function local_type(
    scope::Scope, file::SyntaxFile, node::SyntaxNode, declared::Type
)::Union{Nothing,SyntaxNode}
    assignment = parent_of(node)
    if kind_name(assignment) != "="
        return nothing
    end
    target = first(children_of(assignment))
    if kind_name(target) != "::"
        return nothing
    end
    named = last(children_of(target))
    return opened_type!(Int[], scope, file, named, false) == declared ? named : nothing
end

"""
Whether each `convert` of `facts` keeps `container` of construction `node`, which has type `declared` before fix. Result
annotation that converts container inside returned tuple (`tuple_parts`) takes its type, and so does type of local that
construction initializes (`local_type`): `edits` get plain types (`plain_element!`).
"""
function keeps_plain!(
    edits::AbstractVector{<:Edit},
    scope::Scope,
    file::SyntaxFile,
    node::SyntaxNode,
    facts::AbstractVector{<:ElementValues},
    declared::Type,
    container::DataType,
    plains::PlainNames,
)::Bool
    parts = SyntaxNode[]
    if any(fact -> fact.escapes, facts)
        append!(parts, tuple_parts(scope, file, declared))
    end
    initialized = local_type(scope, file, node, declared)
    if !isnothing(initialized)
        push!(parts, initialized)
    end
    own = isnothing(initialized) ? 0 : 1
    for fact in facts, target in fact.converted
        annotated =
            !is_error(scope.result) &&
            length(parts) > own &&
            target == opened_type!(Int[], scope, file, unwrap(scope.result), false)
        # Local converts once; second conversion to same type is other code.
        typed = own == 1 && target == declared && count(==(declared), fact.converted) == 1
        if !(container <: target || annotated || typed)
            return false
        end
    end
    return all(part -> plain_element!(edits, scope, file, part, plains) == container, parts)
end

"""
Argument and field types of `package` that name struct of `types` (plain types by struct name): value of plain container
type must pass where value of declared type passes.
"""
function struct_places(
    package::PackageFacts, types::AbstractDict{Core.TypeName,<:Type}
)::Vector{Type}
    found, seen = Type[], Base.IdSet{Type}()
    signatures = [
        [site.method.sig for site in package.methods]
        [site.method.sig for site in package.keyword_bodies]
        [
            Base.rewrap_unionall(
                Tuple{fieldtypes(Base.unwrap_unionall(site.type))...}, site.type
            ) for site in package.structs
        ]
    ]
    for signature in signatures, place in Facts.tuple_parameters(signature)
        type = Base.rewrap_unionall(Base.unwrapva(place), signature)
        if !(type in seen)
            push!(seen, type)
            if any(name -> haskey(types, name), Facts.type_names!(Core.TypeName[], type))
                push!(found, type)
            end
        end
    end
    return found
end

"""Whether each of `places` that takes `declared` container takes `given` too: method or field of package keeps working."""
fits_places(declared::Type, given::Type, places::AbstractVector{<:Type})::Bool =
    all(place -> !(declared <: place) || given <: place, places)

"""
Fix of construction `node` whose element types `elements` name generic package structs: constant for plain type of each
(`plain_element!`), since package code builds struct with these types only. Fix is `breaking`: container rejects struct
with other types. `manual` when write of unit, `convert`, result annotation, or
argument type, field type or `isa` test of package (`places`) needs declared container type.
"""
function plain_fix(
    scope::Scope,
    file::SyntaxFile,
    node::SyntaxNode,
    elements::AbstractVector{<:JS.AbstractSyntaxNode},
    facts::AbstractVector{<:ElementValues},
    plains::PlainNames,
    places::AbstractVector{<:Type},
)::Fix
    edits, types = Edit{String}[], Type[]
    for element in elements
        type = plain_element!(edits, scope, file, element, plains)
        if isnothing(type) || !Facts.settled(type)
            return manual_fix(MANUAL)
        end
        push!(types, type)
    end
    if isempty(facts) || !allequal(fact.declared for fact in facts)
        return manual_fix(MANUAL)
    end
    declared = first(facts).declared::DataType
    container = plain_container(declared, types)
    # Edit of struct name covers bytes; insertion of constant covers none.
    names = [
        edit.replacement for edit in edits if edit.span.first_byte <= edit.span.last_byte
    ]
    if isnothing(container) ||
        !all(fact -> holds_plain(fact, container), facts) ||
        !fits_places(declared, container, places) ||
        !keeps_plain!(edits, scope, file, node, facts, declared, container, plains)
        return manual_fix(MANUAL)
    end
    return joined_fix(
        "name `$(join(unique(names), "` and `"))`",
        "package builds no other types of these structs",
        Rewrite.Edits(unique!(edits)),
        annotation_edits(scope, file, facts, fill(container, length(facts)), true),
        Tier.breaking,
    )
end

"""
Element facts at exact and line spans of construction. Units of one method can place one construction both ways.
Line facts require one vague construction on that line (`alone`) and matching container type name (`head`).
Return no facts for ambiguous or mismatched line facts, so fix stays `manual`.
"""
function construction_facts(
    exact::Span,
    line::Span,
    head::Union{Nothing,Core.TypeName},
    by_span::AbstractDict{Span,<:AbstractVector{<:ElementValues}},
    alone::Bool,
)::AbstractVector{<:ElementValues}
    on_line = get(by_span, line, Facts.PlainElementValues[])
    isempty(on_line) && return get(by_span, exact, Facts.PlainElementValues[])
    (
        alone &&
        !isnothing(head) &&
        all(fact -> fact.declared isa DataType && fact.declared.name === head, on_line)
    ) || return Facts.PlainElementValues[]
    return [get(by_span, exact, Facts.PlainElementValues[]); on_line]
end

"""Container type name that construction `node` declares in `scope`: `Array` for literal and comprehension, callee head for constructor."""
function declared_head(
    scope::Scope, file::SyntaxFile, node::SyntaxNode
)::Union{Nothing,Core.TypeName}
    kind_name(node) in ("ref", "typed_comprehension") &&
        return Base.unwrap_unionall(Array).name
    kind_name(node) == "call" && kind_name(callee_node(node)) == "curly" || return nothing
    head = scoped_type(scope, file, children_of(callee_node(node))[1])
    return isnothing(head) ? nothing : Base.unwrap_unionall(head).name
end

"""Scope of each method definition node of `package`: module of method and its type parameter names."""
function definition_scopes(package::PackageFacts)::IdDict{SyntaxNode,PlainScope}
    scopes = IdDict{SyntaxNode,PlainScope}()
    for site in package.methods
        definition = site.node
        isnothing(definition) && continue
        scope = get!(scopes, definition) do
            Scope(
                site.method.module,
                Set{Symbol}(),
                Facts.optional(SyntaxNode, result_annotation(definition)),
            )
        end
        parameter_names!(scope.variables, site.method)
    end
    return scopes
end

"""Innermost loaded method definition around `node` and its child on path to `node`."""
function enclosing_definition(
    scopes::AbstractDict{<:JS.AbstractSyntaxNode,<:Scope}, node::JS.AbstractSyntaxNode
)::Union{Nothing,@NamedTuple{definition::SyntaxNode,child::SyntaxNode}}
    child, around = node, parent_of(node)
    while !isnothing(around)
        haskey(scopes, around) && return (definition=around, child=child)
        child, around = around, parent_of(around)
    end
    return nothing
end

"""Add names of local bindings to method scopes."""
function bind_locals!(
    scopes::IdDict{SyntaxNode,<:Scope}, files::AbstractVector{<:SyntaxFile}
)::Nothing
    for file in files, binding in file.bindings
        binding.kind == BindingKind.field && continue
        owner = enclosing_definition(scopes, binding.name)
        isnothing(owner) && continue
        name = identifier_name(binding.name)
        isnothing(name) || push!(scopes[owner.definition].variables, Symbol(name))
    end
    return nothing
end

"""Construction node in method body, its source line, scope, and unsettled element type nodes."""
const Construction = @NamedTuple{
    file::Facts.PlainSyntaxFile,
    node::SyntaxNode,
    line::Span,
    scope::PlainScope,
    elements::Vector{SyntaxNode},
}

"""Wide form of `Construction` for argument annotations."""
const AbstractConstruction = NamedTuple{
    (:file, :node, :line, :scope, :elements),
    <:Tuple{
        SyntaxFile,JS.AbstractSyntaxNode,Span,Scope,AbstractVector{<:JS.AbstractSyntaxNode}
    },
}

"""Count vague constructions at each source line once."""
function line_counts(constructions::AbstractVector{<:AbstractConstruction})::Dict{Span,Int}
    counts = Dict{Span,Int}()
    for construction in constructions
        line = construction.line
        counts[line] = get(counts, line, 0) + 1
    end
    return counts
end

"""Index of each file that holds container its writes type (`Contents.Filled`), by path."""
function fill_indexes(facts::FactSet)::Dict{String,Fills.PlainFileIndex}
    paths = Set(
        fact.span.file for
        fact in facts.inference.element_values if !isnothing(written_type(fact))
    )
    if isempty(paths)
        return Dict{String,Fills.PlainFileIndex}()
    end
    bound = Fills.bound_names(facts.files)
    return Dict(
        file.path => Fills.FileIndex(
            Fills.binding_positions(file),
            Fills.deferred_names(file),
            Fills.declared_globals(file),
            bound,
        ) for file in facts.files if file.path in paths
    )
end

"""
`fix` with edits of `asserted` (`assertion_edits`) for container of `facts`, when container escapes: other package
methods can assert its old type.
"""
function asserting_fix(
    fix::Fix,
    facts::AbstractVector{<:ElementValues},
    asserted::AbstractDict{<:Type,<:AbstractVector{<:Edit}},
)::Fix
    if isempty(fix.edits) || !any(fact -> fact.escapes, facts)
        return fix
    end
    opened = get(asserted, first(facts).declared, Edit{String}[])
    return Fix(fix.text, unique!([fix.edits; opened]), fix.tier)
end

"""
Findings for containers that package methods build with element type that is not concrete. Fix reads element facts
of `inference` stage.
"""
function findings(facts::FactSet)::Vector{PlainFinding}
    package = facts.package
    scopes, constructions = definition_scopes(package), Construction[]
    bind_locals!(scopes, facts.files)
    for file in facts.files,
        kind in ("ref", "call", TYPED_LITERALS...),
        node in forms(file, kind)

        owner = enclosing_definition(scopes, node)
        isnothing(owner) && continue
        owner.child === first(children_of(owner.definition)) && continue
        scope = scopes[owner.definition]
        elements = vague_elements(scope, file, node, package.world)
        isempty(elements) && continue
        start = line_start(file, span(file, node).first_byte)
        line = Span(file.path, start, start, Precision.line)
        push!(
            constructions, (file=file, node=node, line=line, scope=scope, elements=elements)
        )
    end
    lines = line_counts(constructions)
    by_span, indexes, found = facts_by_span(facts.inference),
    fill_indexes(facts),
    PlainFinding[]
    plains = plain_names(package, facts.files, facts.inference.plain_types)
    places = [struct_places(package, plains.types); tested_types(scopes, facts.files)]
    asserted = assertion_edits(scopes, facts.files)
    for (; file, node, line, scope, elements) in constructions
        matched = construction_facts(
            span(file, node),
            line,
            declared_head(scope, file, node),
            by_span,
            lines[line] == 1,
        )
        typed = construction_fix(
            scope, file, node, elements, matched, indexes, package.world
        )
        named =
            isempty(typed.edits) ?
            plain_fix(scope, file, node, elements, matched, plains, places) : typed
        fix = asserting_fix(named, matched, asserted)
        append!(found, [element_finding(file, element, fix) for element in elements])
    end
    return found
end

const ENTRY = RuleEntry(
    NAME, Group.performance, [122], Stage.package, Stage.inference, findings
)

end
