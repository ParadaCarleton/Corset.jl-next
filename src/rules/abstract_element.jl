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
`likely` fix drops conversion too: `AbstractFloat[x]` stores `1` as `1.0`, and `[x]` keeps `1`.
Fix stays `manual` if opening would remove conversion from another return or inference can miss a return.
Calls to functions with `!` names or closures can write unseen and keep fix `manual`.
Writes in method whose argument types Corset chose (stand-ins) keep fix `manual`: other callers can write other types.
Loop that fills empty container becomes comprehension (`Facts.Fills`) when every write stores one concrete type.
This fix keeps element type, so it is `safe`. Next fix run drops element type, if values of comprehension give one.
Loop before fix:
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
Comprehension after first fix, and after second:
```julia
out = Real[y for x in xs for y in (f(x),) if !isnothing(y)]
out = [y for x in xs for y in (f(x),) if !isnothing(y)]
```
Returned list converts its values when other callers can pass other element types:
`[convert(Real, x / 3)::Real for x in xs]`. Without assertion, empty list is `Any[]`.
Fix stays `manual` while package code takes old container type only: argument `scores::Vector{Real}`, field, assertion or
`isa` test. Open that type first (`Vector{<:Real}`).
Package method of `collect` for filtered or nested generators keeps fix `manual`. Returned `Dict` and list of generic structs stay `manual` there.
Loop with other work or several writes, literal of mixed value types, constructor that package overloads and other sites stay `manual`.
"""
module AbstractElement

using ...Facts

const Fills = Facts.Fills

const NAME = Symbol("abstract-element")

"""Syntax kinds of typed literal and comprehension: `T[a b]`, `T[a; b]`, `T[x for x in xs]`. `T[a, b]` is `ref`."""
const TYPED_LITERALS = ("typed_hcat", "typed_vcat", "typed_ncat", "typed_comprehension")

"""Module of method, names bound inside it, and its `result` annotation."""
struct Scope
    mod::Module
    variables::Set{Symbol}
    result::Union{Nothing,SyntaxNode}
end

"""Edits of one part of fix. `Refused`: code does not allow that part, so whole fix stays `manual`."""
Facts.@data Rewrite begin
    Edits(Vector{Edit})
    Refused()
end

"""Whether leftmost name of `node` is bound inside method."""
function locally_bound(scope::Scope, file::SyntaxFile, node::SyntaxNode)::Bool
    kind_name(node) in ("Identifier", ".") || return false
    return Symbol(first(split(source(file, node), '.'; limit=2))) in scope.variables
end

"""Type of name `node` when method has no local binding of its leftmost name."""
scoped_type(scope::Scope, file::SyntaxFile, node::SyntaxNode)::Union{Nothing,Type} =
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
    scope::Scope, file::SyntaxFile, members::AbstractVector{SyntaxNode}
)::Union{Nothing,Type}
    types = Type[]
    for member in members
        type = scoped_type(scope, file, member)
        isnothing(type) && return nothing
        push!(types, type)
    end
    return Union{types...}
end

"""Whether `node` is literal zero, as length of `NTuple{0, T}` and `Vararg{T, 0}`: tuple then holds no such member."""
zero_length(node::SyntaxNode)::Bool = kind_name(node) == "Integer" && iszero(node.val)

"""Whether `node` names `Vararg` in `scope`."""
names_vararg(scope::Scope, file::SyntaxFile, node::SyntaxNode)::Bool =
    !locally_bound(scope, file, node) && Facts.named_value(scope.mod, file, node) === Vararg

"""
Whether member `node` makes tuple type abstract in `scope`. `Vararg{T, N}` repeats member type `T`; without `N`, tuple has
any length, so no `T` makes it concrete.
"""
function vague_member(scope::Scope, file::SyntaxFile, node::SyntaxNode)::Bool
    parts = kind_name(node) == "curly" ? children_of(node) : [node]
    if !names_vararg(scope, file, first(parts))
        return vague(scope, file, node)
    end
    return length(parts) < 3 || (!zero_length(parts[3]) && vague(scope, file, parts[2]))
end

"""
Whether `node` names abstract element type in `scope`.
Includes bare and partial parametric types, bounds and unions with abstract members.
`Any`, `Type`, `Function`, `Exception`, type parameters and unresolved syntax pass.
"""
function vague(scope::Scope, file::SyntaxFile, node::SyntaxNode)::Bool
    if kind_name(node) in ("<:", ">:")
        return true
    end
    if kind_name(node) == "curly"
        parts = children_of(node)
        head = scoped_type(scope, file, parts[1])
        if isnothing(head)
            return false
        end
        if head === Union
            members = @view parts[2:end]
            type = resolved_union(scope, file, members)
            return isnothing(type) ? any(part -> vague(scope, file, part), members) :
                   !Facts.settled(type)
        end
        if head <: Type
            return false
        end
        if head === Tuple
            return any(member -> vague_member(scope, file, member), @view parts[2:end])
        end
        if head === NTuple && length(parts) == 3
            return !zero_length(parts[2]) && vague(scope, file, parts[3])
        end
        if any(part -> kind_name(part) in ("<:", ">:"), parts[2:end])
            return true
        end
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
    items::AbstractVector{SyntaxNode},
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
function element_finding(file::SyntaxFile, node::SyntaxNode, fix::Fix)::Finding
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
function facts_by_span(inference::InferenceFacts)::Dict{Span,Vector{ElementValues}}
    found = Dict{Span,Vector{ElementValues}}()
    for fact in inference.element_values
        push!(get!(() -> ElementValues[], found, fact.span), fact)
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
needs_bound(facts::AbstractVector{ElementValues})::Bool =
    any(fact -> fact.chosen, facts) &&
    any(fact -> fact.escapes || !isnothing(fact.result), facts)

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

"""Whether `convert` in method of `scope` is function of Base."""
converts(scope::Scope)::Bool =
    !(:convert in scope.variables) &&
    isdefined(scope.mod, :convert) &&
    getglobal(scope.mod, :convert) === Base.convert

"""
Edits that drop element type of construction `node` (`drop_edit`). With `stated` type, each value converts to it, as
container did (`Fills.converted`). `Refused` for construction whose values syntax does not show: splat, and constructor
call on other container.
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
    values = if kind_name(node) == "ref"
        parts
    elseif kind_name(only(parts)) == "generator"
        [first(children_of(only(parts)))]
    else
        SyntaxNode[]
    end
    splat = any(value -> kind_name(value) == "...", values)
    if isempty(values) || splat || !converts(scope)
        return Rewrite.Refused()
    end
    return Rewrite.Edits(
        [
            dropped
            [
                Edit(span(file, value), Fills.converted(file, value, stated)) for
                value in values
            ]
        ],
    )
end

"""Local that `assignment` binds to empty container, and `loop` that fills it."""
const Filling = @NamedTuple{target::String, assignment::SyntaxNode, loop::SyntaxNode}

"""
Statements that bind local to container `node` and fill it: `for` loop must be first statement after assignment, in same
block, that names local. `nothing` for other use, and when statement between them can jump: fix moves assignment to loop.
"""
function filling(
    file::SyntaxFile, node::SyntaxNode, bound::AbstractSet{String}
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

"""
Whether calls with argument types `leading` (callee first) and then `FILL_ITERATORS` reach methods of Base alone in
`world`.
"""
collects_fill(leading::AbstractVector{<:Type}, world::UInt)::Bool =
    reaches_base(Tuple{leading...,FILL_ITERATORS}, world)

"""
Text of container that `fill` states in place of empty container `node` with `element` type: typed comprehension for
`Vector`, generator call for `Set`. It has type of `node` and stores same converted values.
`nothing` for other container, for constructor with arguments (`Vector{T}(undef, n)` holds `n` elements), and
when package method takes generator (`collects_fill`).
"""
function filled_text(
    scope::Scope,
    file::SyntaxFile,
    node::SyntaxNode,
    element::SyntaxNode,
    declared::DataType,
    fill::Fills.Fill,
    world::UInt,
)::Union{Nothing,String}
    collects = collects_fill([typeof(collect), Type{first(declared.parameters)}], world)
    comprehension = collects ? "$(source(file, element))[$(fill.text)]" : nothing
    if kind_name(node) == "ref"
        return comprehension
    end
    if kind_name(node) != "call" || !isempty(call_arguments(node))
        return nothing
    end
    callee = callee_node(node)
    constructor = scoped_type(scope, file, first(children_of(callee)))
    if constructor === Vector
        return comprehension
    end
    generates =
        constructor === Set && declared <: Set && collects_fill([Type{declared}], world)
    return generates ? "$(source(file, callee))($(fill.text))" : nothing
end

"""Container type that writes in unit of `fact` give; `nothing` for other contents."""
written_type(fact::ElementValues)::Union{Nothing,Type} = @match fact.contents begin
    Contents.Filled(type) => type
    _ => nothing
end

"""
Whether values of fill loop can give its container element type without new conversion. Unit with chosen argument types
takes one write only: other callers can give second write value of other type.
"""
function filled_by_writes(fact::ElementValues)::Bool
    type = written_type(fact)
    return !isnothing(type) &&
           !(fact.chosen && length(fact.written) > 1) &&
           all(target -> type <: target, fact.converted)
end

"""
Edits that state fill loop of empty container `node` with `element` type as comprehension of same type (`filled_text`);
`Refused` when loop does other work (`Fills.fill_of`), or comprehension has hazard (`Fills.hazard`). Loop that takes
source step by step only: other comprehension takes length of source first, and `push-loop` reports such loop.
"""
function fill_edits(
    scope::Scope,
    file::SyntaxFile,
    node::SyntaxNode,
    element::SyntaxNode,
    declared::DataType,
    index::Fills.FileIndex,
    world::UInt,
)::Rewrite.Type
    found = filling(file, node, index.bound)
    if isnothing(found)
        return Rewrite.Refused()
    end
    (; target, assignment, loop) = found
    fill = Fills.fill_of(file, loop, target, index.bound)
    if isnothing(fill) || !fill.stepwise
        return Rewrite.Refused()
    end
    captured = setdiff(Fills.names_in(fill.nodes), fill.bound)
    if Fills.captures_per_value(loop, captured, index.bound) ||
        !isnothing(Fills.hazard(file, index, target, loop, captured))
        return Rewrite.Refused()
    end
    text = filled_text(scope, file, node, element, declared, fill, world)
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

"""
Edits to let result annotation pass changed container in each of `facts`. Empty when it passes already.
`Refused` if an existing return needs conversion or if the opened annotation needs conversion.
Return that chosen argument types skip counts as `Any`, which needs conversion.
"""
function annotation_edits(
    scope::Scope, file::SyntaxFile, facts::AbstractVector{ElementValues}
)::Rewrite.Type
    returned = [fact for fact in facts if !isnothing(fact.result)]
    if all(fact -> given_type(fact) <: fact.result.type, returned)
        return Rewrite.Edits(Edit[])
    end
    annotation, starts = scope.result, Int[]
    if isnothing(annotation)
        return Rewrite.Refused()
    end
    opened = opened_type!(starts, scope, file, annotation, true)
    if isnothing(opened)
        return Rewrite.Refused()
    end
    passes = all(
        fact ->
            given_type(fact) <: opened &&
            !isempty(fact.result.returned) &&
            all(type -> type <: fact.result.type && type <: opened, fact.result.returned),
        returned,
    )
    if !passes
        return Rewrite.Refused()
    end
    place = span(file, annotation)
    text = file.text[place.first_byte:thisind(file.text, place.last_byte)]
    pieces, start = String[], 1
    for position in sort!(starts)
        stop = position - place.first_byte + 1
        push!(pieces, text[start:prevind(text, stop)])
        start = stop
    end
    push!(pieces, text[start:end])
    return Rewrite.Edits([Edit(place, join(pieces, "<:"))])
end

"""Add `types` of definition `owner` to `found`, each with type parameters of `owner` it reads. `seen` holds added types."""
function add_types!(
    found::AbstractVector{<:Type},
    seen::Base.IdSet{<:Type},
    types::Core.SimpleVector,
    @nospecialize(owner::Type),
)::Nothing
    for type in types
        full = Base.rewrap_unionall(Base.unwrapva(type), owner)::Type
        if !(full in seen)
            push!(seen, full)
            push!(found, full)
        end
    end
    return nothing
end

"""
Types that package code needs its values to have: argument types of methods, field types of structs, and types that method
bodies assert or test (`x::T`, `x isa T`).
"""
function needed_types(
    package::PackageFacts,
    scopes::IdDict{SyntaxNode,Scope},
    files::AbstractVector{SyntaxFile},
)::Vector{Type}
    found, seen = Type[], Base.IdSet{Type}()
    for sites in (package.methods, package.keyword_bodies), site in sites
        signature = site.method.sig::Type
        add_types!(found, seen, Facts.tuple_parameters(signature), signature)
    end
    for site in package.structs
        body = Base.unwrap_unionall(site.type)::DataType
        fields = Base.datatype_fieldtypes(body)::Core.SimpleVector
        add_types!(found, seen, fields, site.type)
    end
    for file in files, kind in ("::", "call"), node in forms(file, kind)
        owner = enclosing_definition(scopes, node)
        # Signature gives argument types above. Its result annotation converts container, so value still fits.
        if isnothing(owner) || owner.child === first(children_of(owner.definition))
            continue
        end
        stated = kind == "::" || call_head(node) == "isa"
        if stated && length(children_of(node)) >= 2
            type = last(children_of(node))
            needed = opened_type!(Int[], scopes[owner.definition], file, type, false)
            if !isnothing(needed)
                push!(found, needed)
            end
        end
    end
    return found
end

"""
Container type that fix gives `fact` of `declared` type. Unit with chosen argument types shows one of them: other callers
can give each element type below declared one.
"""
function narrowed_type(fact::ElementValues, declared::DataType)::Union{Nothing,Type}
    if !fact.chosen
        return given_type(fact)
    end
    held = Facts.HELD[declared.name]
    variables = TypeVar[TypeVar(:T, declared.parameters[position]) for position in 1:held]
    return foldr(
        UnionAll,
        variables;
        init=declared.name.wrapper{variables...,declared.parameters[(held + 1):end]...},
    )
end

"""Whether package code takes declared container of `fact` and rejects container that fix gives (`needed_types`)."""
function needs_declared(fact::ElementValues, needed::AbstractVector{<:Type})::Bool
    declared = fact.declared::DataType
    narrowed = narrowed_type(fact, declared)
    return any(type -> declared <: type && !(narrowed <: type), needed)
end

"""
Tier of fix that narrows container of `facts`: `breaking` when container escapes, since callers see it. `likely` when
other callers can give argument types that no unit shows: package method for their narrowed type can take over.
"""
function element_tier(facts::AbstractVector{ElementValues})::Tier.T
    if any(fact -> fact.escapes, facts)
        return Tier.breaking
    end
    return any(fact -> fact.chosen, facts) ? Tier.likely : Tier.safe
end

"""
Fix that applies `container` rewrite together with `annotation` rewrite. Opened annotation makes fix
`breaking`: callers see narrower element type.
"""
function joined_fix(container::Rewrite.Type, annotation::Rewrite.Type, tier::Tier.T)::Fix
    return @match (container, annotation) begin
        (Rewrite.Edits(edits), Rewrite.Edits(opened)) => if isempty(opened)
            Fix("drop element type: values give it", edits, tier)
        else
            Fix(
                "drop element type and open result annotation: values give element type",
                [edits; opened],
                Tier.breaking,
            )
        end
        _ => manual_fix(MANUAL)
    end
end

"""
Fix of construction `node` from element `facts` of its units: drop written element type when values type it in every
unit (`typed_by_values`). Unit with chosen argument types (stand-ins) that writes into container keeps fix `manual`:
other callers can write values that narrowed type rejects. `element_tier` gives tier.
Loop that fills empty container becomes comprehension of same type first (`fill_edits`): `safe`, since it changes no type.
Inference of that comprehension then tells next fix run whether element type can drop. `indexes` holds index of each file
with such loop.
Values convert to written type in `elements` when other callers need it (`needs_bound`).
Fix stays `manual` when package code needs declared type (`needed`).
"""
function construction_fix(
    scope::Scope,
    file::SyntaxFile,
    node::SyntaxNode,
    elements::AbstractVector{SyntaxNode},
    facts::AbstractVector{ElementValues},
    indexes::AbstractDict{String,Fills.FileIndex},
    needed::AbstractVector{<:Type},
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
    fills = all(filled_by_writes, facts) && length(elements) == 1
    drops =
        all(typed_by_values, facts) &&
        !any(fact -> fact.chosen && !isempty(fact.written), facts)
    if !(fills || drops)
        return manual_fix(MANUAL)
    end
    if any(fact -> needs_declared(fact, needed), facts)
        return manual_fix(
            "package code takes `$declared` only: add `<:` before its element type there, then drop it here",
        )
    end
    if fills
        loop = fill_edits(
            scope, file, node, only(elements), declared, indexes[file.path], world
        )
        return @match (loop, annotation_edits(scope, file, facts)) begin
            (Rewrite.Edits(edits), Rewrite.Edits(_)) => Fix(
                "replace fill loop with comprehension; next fix run drops its element type if values give one",
                edits,
                Tier.safe,
            )
            _ => manual_fix(MANUAL)
        end
    end
    return joined_fix(
        drop_edits(scope, file, node, declared, stated),
        annotation_edits(scope, file, facts),
        element_tier(facts),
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
    by_span::AbstractDict{Span,<:AbstractVector{ElementValues}},
    alone::Bool,
)::AbstractVector{ElementValues}
    on_line = get(by_span, line, ElementValues[])
    isempty(on_line) && return get(by_span, exact, ElementValues[])
    (
        alone &&
        !isnothing(head) &&
        all(fact -> fact.declared isa DataType && fact.declared.name === head, on_line)
    ) || return ElementValues[]
    return [get(by_span, exact, ElementValues[]); on_line]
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
function definition_scopes(package::PackageFacts)::IdDict{SyntaxNode,Scope}
    scopes = IdDict{SyntaxNode,Scope}()
    for site in package.methods
        definition = site.node
        isnothing(definition) && continue
        scope = get!(scopes, definition) do
            Scope(site.method.module, Set{Symbol}(), result_annotation(definition))
        end
        parameter_names!(scope.variables, site.method)
    end
    return scopes
end

"""Innermost loaded method definition around `node` and its child on path to `node`."""
function enclosing_definition(
    scopes::IdDict{SyntaxNode,Scope}, node::SyntaxNode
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
    scopes::IdDict{SyntaxNode,Scope}, files::AbstractVector{SyntaxFile}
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
    file::SyntaxFile,
    node::SyntaxNode,
    line::Span,
    scope::Scope,
    elements::Vector{SyntaxNode},
}

"""Count vague constructions at each source line once."""
function line_counts(constructions::AbstractVector{Construction})::Dict{Span,Int}
    counts = Dict{Span,Int}()
    for construction in constructions
        line = construction.line
        counts[line] = get(counts, line, 0) + 1
    end
    return counts
end

"""Index of each file that holds container its writes type (`Contents.Filled`), by path."""
function fill_indexes(facts::FactSet)::Dict{String,Fills.FileIndex}
    paths = Set(
        fact.span.file for
        fact in facts.inference.element_values if !isnothing(written_type(fact))
    )
    if isempty(paths)
        return Dict{String,Fills.FileIndex}()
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
Findings for containers that package methods build with element type that is not concrete. Fix reads element facts
of `inference` stage.
"""
function findings(facts::FactSet)::Vector{Finding}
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
    by_span, indexes, found = facts_by_span(facts.inference), fill_indexes(facts), Finding[]
    needed = isempty(constructions) ? Type[] : needed_types(package, scopes, facts.files)
    for (; file, node, line, scope, elements) in constructions
        matched = construction_facts(
            span(file, node),
            line,
            declared_head(scope, file, node),
            by_span,
            lines[line] == 1,
        )
        fix = construction_fix(
            scope, file, node, elements, matched, indexes, needed, package.world
        )
        append!(found, [element_finding(file, element, fix) for element in elements])
    end
    return found
end

const ENTRY = RuleEntry(
    NAME, Group.performance, [122], Stage.package, Stage.inference, findings
)

end
