"""
`push-loop` (F117): loop grows empty array one `push!` per iteration.

## Description
Reports loop whose body only pushes one value onto array that statement before loop assigns empty.
Push may sit under one `if` without `else`, or after `&&`. Loop has no early exit.

## Rationale
Loop states result only through pushes; comprehension states it in one expression.
Comprehension over source of known length allocates result once; `push!` grows and copies storage as loop runs.

## Example
```julia
squares = Float64[]
for x in xs
    push!(squares, x^2)
end
```

## Alternative
```julia
squares = Float64[x^2 for x in xs]
```

## Limitations
Empty array: `T[]`, `[]`, `Vector{T}()` or `Vector{T}(undef, 0)`. `T` is curly type, `where` parameter, type that
analyzed files define, or Base type: `r[]` of other name reads `Ref`.
Type name counts as Base type only when no analyzed file binds its leftmost name (`bound_names`): package can define own
`String` or `Base`. Module that `using` loads can export same name; it clashes with Base export unless package has
`baremodule`.
Loop with several iteration specs passes: comprehension over them gives matrix.
Loop passes when comprehension would capture parameter typed `Type`, `DataType`, `UnionAll` or `Function`: closure
compiles once per captured value.
Filter comprehension iterates source step by step, as loop does: its fix is `safe`. Other comprehension takes length
of source first, so method that loop runs (call, `getindex`, `convert` in `push!`) can resize source and change result.
Fix is `safe` when no code can change length of source: parameter typed `String` or tuple, or range over bits numbers
(`1:n` with `n::Int`, `span::UnitRange{Int}`). Method must never rebind parameter. Range over `BigInt` changes length
when its bound changes in place. Other source gets manual fix; comprehension over matrix also gives matrix.
Fix stays manual when replaced code has comments or comprehension would box a local with several bindings.
Comprehension runs before assigning result. Fix stays manual when closure or generator in same scope names array.
Code can read global array through its name. A handler around loop can see partially filled array after throw.
"""
module PushLoop

using ...Facts

const Fills = Facts.Fills

const NAME = Symbol("push-loop")

"""
Whether `node` names type: curly type, `where` parameter of enclosing method, type `defined` in analyzed files, or Base
type whose name is not in `bound`.
"""
function type_name(
    node::SyntaxNode,
    defined::AbstractSet{<:AbstractString},
    bound::AbstractSet{<:AbstractString},
)::Bool
    kind_name(node) == "curly" && return true
    name = identifier_name(node)
    isnothing(name) && return false
    name in defined && return true
    any(
        ancestor ->
            kind_name(ancestor) == "function" &&
            name in Fills.where_names(children_of(ancestor)[1]),
        ancestors(node),
    ) && return true
    return !(name in bound) && Fills.base_type(name)
end

"""
Element type text of empty array `node`: `T[]` and `Vector{T}()` give `T`; `[]` and `Vector()` give `Any`. `nothing`
for other value.
"""
function element_text(
    file::SyntaxFile,
    node::SyntaxNode,
    defined::AbstractSet{<:AbstractString},
    bound::AbstractSet{<:AbstractString},
)::Union{Nothing,String}
    kind, children = kind_name(node), children_of(node)
    kind == "vect" && isempty(children) && return "Any"
    kind == "ref" &&
        length(children) == 1 &&
        type_name(children[1], defined, bound) &&
        return source(file, children[1])
    kind == "call" || return nothing
    arguments = call_arguments(node)
    (
        isempty(arguments) || (
            length(arguments) == 2 &&
            identifier_name(arguments[1]) == "undef" &&
            source(file, arguments[2]) == "0"
        )
    ) || return nothing
    callee = callee_node(node)
    Fills.trusted_name(callee, bound) == "Vector" && return "Any"
    kind_name(callee) == "curly" &&
    length(children_of(callee)) == 2 &&
    Fills.trusted_name(children_of(callee)[1], bound) == "Vector" || return nothing
    return source(file, children_of(callee)[2])
end

"""Name node that assignment target `node` binds: `out` of `out` and of `out::Vector{Int}`."""
function target_name(node::SyntaxNode)::Union{Nothing,SyntaxNode}
    kind_name(node) == "::" && return target_name(children_of(node)[1])
    return isnothing(identifier_name(node)) ? nothing : node
end

"""Push statement `node` and filter condition: `push!(out, v)`, `if c; push!(out, v); end` or `c && push!(out, v)`."""
function pushed(
    node::SyntaxNode
)::Union{Nothing,Tuple{SyntaxNode,Union{Nothing,SyntaxNode}}}
    kind, children = kind_name(node), children_of(node)
    call_head(node) == "push!" && return (node, nothing)
    kind == "&&" &&
        length(children) == 2 &&
        call_head(children[2]) == "push!" &&
        return (children[2], children[1])
    kind == "if" && length(children) == 2 || return nothing
    body = children_of(children[2])
    return length(body) == 1 && call_head(body[1]) == "push!" ? (body[1], children[1]) :
           nothing
end

"""`ONE_BASED` heads of values whose length no code can change: comprehension over them matches loop."""
const FIXED = ("String", "Tuple", "NTuple")

"""Range heads whose length follows from their bounds."""
const RANGES = ("UnitRange", "StepRange")

"""Annotation of parameter `node` of method around `loop`, when method never rebinds it; else `nothing`."""
function stable_annotation(
    file::SyntaxFile,
    positions::AbstractDict{<:AbstractString,<:AbstractVector{<:Integer}},
    loop::JS.AbstractSyntaxNode,
    node::SyntaxNode,
)::Union{Nothing,SyntaxNode}
    name = identifier_name(node)
    method = findfirst(ancestor -> kind_name(ancestor) == "function", ancestors(loop))
    (isnothing(name) || isnothing(method)) && return nothing
    definition = ancestors(loop)[method]
    parts = signature(definition)
    annotation = isnothing(parts) ? nothing : Fills.parameter_annotation(parts, name)
    return !isnothing(annotation) &&
           Fills.binding_count(file, positions, definition, name) == 1 ? annotation :
           nothing
end

"""Whether `annotation` names `BITS` type without parameters (`trusted_name`): `MutableInteger{Int}` is not."""
bits_type(annotation::SyntaxNode, bound::AbstractSet{<:AbstractString})::Bool =
    kind_name(annotation) != "curly" && Fills.trusted_name(annotation, bound) in Fills.BITS

"""
Whether `node` is number or character literal of bits type, or parameter typed `BITS` that method around `loop` never
rebinds. Integer literal past `Int128` parses as mutable `BigInt`.
"""
function bits_value(
    file::SyntaxFile, index::Fills.FileIndex, loop::JS.AbstractSyntaxNode, node::SyntaxNode
)::Bool
    kind_name(node) == "char" && return true
    kind_name(node) in Facts.LITERAL_LEAVES && return isbits(node.val)
    annotation = stable_annotation(file, index.positions, loop, node)
    return !isnothing(annotation) && bits_type(annotation, index.bound)
end

"""`ONE_BASED` head that tells how loop `source` iterates: `UnitRange` for range literal, or head of `stable_annotation`."""
function source_head(
    file::SyntaxFile,
    index::Fills.FileIndex,
    loop::JS.AbstractSyntaxNode,
    source::SyntaxNode,
)::Union{Nothing,String}
    call_head(source) == ":" && return "UnitRange"
    annotation = stable_annotation(file, index.positions, loop, source)
    head = isnothing(annotation) ? nothing : Fills.annotation_head(annotation, index.bound)
    return head in Fills.ONE_BASED ? head : nothing
end

"""
Whether no code can change length of loop `source`: `FIXED` parameter, range parameter over `BITS` types, or range
literal whose bounds are each `bits_value`. Range over `BigInt` or mutable `Integer` changes length when bound changes.
"""
function fixed_length(
    file::SyntaxFile,
    index::Fills.FileIndex,
    loop::JS.AbstractSyntaxNode,
    source::SyntaxNode,
)::Bool
    call_head(source) == ":" &&
        return all(limit -> bits_value(file, index, loop, limit), call_arguments(source))
    annotation = stable_annotation(file, index.positions, loop, source)
    isnothing(annotation) && return false
    head = Fills.annotation_head(annotation, index.bound)
    return head in FIXED || (
        head in RANGES &&
        kind_name(annotation) == "curly" &&
        all(
            parameter -> bits_type(parameter, index.bound),
            @view(children_of(annotation)[2:end]),
        )
    )
end

"""
Fix replacing `empty` through `loop` with comprehension `text` that fills `target`.
Filter advances source like loop. Other comprehensions read length first, so loop calls can change result by resizing source.
Use `safe` for filters or fixed-length sources. Keep fix manual for comments and other hazards.
"""
function comprehension_fix(
    file::SyntaxFile,
    index::Fills.FileIndex,
    target::AbstractString,
    empty::SyntaxNode,
    loop::SyntaxNode,
    text::AbstractString,
    filtered::Bool,
    source_node::SyntaxNode,
    captured::AbstractSet{<:AbstractString},
)::Fix
    replaced = Span(
        file.path, span(file, empty).first_byte, span(file, loop).last_byte, Precision.exact
    )
    isempty(comments_in(file, replaced.first_byte:replaced.last_byte)) ||
        return manual_fix("replace loop with `$text`; keep its comments by hand")
    danger = Fills.hazard(file, index, target, loop, captured)
    isnothing(danger) || return manual_fix("replace loop with `$text`$danger")
    (filtered || fixed_length(file, index, loop, source_node)) &&
        return Fix("replace loop with comprehension", [Edit(replaced, text)], Tier.safe)
    shape =
        isnothing(source_head(file, index, loop, source_node)) ?
        " and keeps its shape and axes" : ""
    return manual_fix(
        "replace loop with `$(text)` unless loop changes length of `$(source(file, source_node))`; comprehension takes its length first$shape",
    )
end

"""Finding for `loop` when `assignment` before it assigns empty array that loop fills; `index` of `file`."""
function push_finding(
    file::SyntaxFile,
    index::Fills.FileIndex,
    assignment::SyntaxNode,
    loop::SyntaxNode,
    defined::AbstractSet{<:AbstractString},
)::Union{Nothing,Finding}
    kind_name(assignment) == "=" || return nothing
    target, empty = target_name(children_of(assignment)[1]), children_of(assignment)[2]
    isnothing(target) && return nothing
    element = element_text(file, empty, defined, index.bound)
    specs, body = children_of(children_of(loop)[1]), children_of(children_of(loop)[2])
    (isnothing(element) || length(specs) != 1 || length(body) != 1) && return nothing
    found = pushed(body[1])
    isnothing(found) && return nothing
    push, condition = found
    arguments = call_arguments(push)
    length(arguments) == 2 &&
    identifier_name(arguments[1]) == identifier_name(target) &&
    kind_name(arguments[2]) ∉ ("...", "=", "parameters") || return nothing
    value, spec = arguments[2], only(specs)
    identifier_name(target) in
    Fills.names_in(isnothing(condition) ? [value, spec] : [value, spec, condition]) &&
        return nothing
    Fills.jumps(
        file, isnothing(condition) ? [value, spec] : [value, spec, condition], index.bound
    ) && return nothing
    filter_text = isnothing(condition) ? "" : " if $(operand(file, condition, CONDITION))"
    text = "$element[$(operand(file, value, :(=>))) for $(source(file, spec))$filter_text]"
    loop_names = Fills.names_in([children_of(spec)[1]])
    captured = setdiff(
        Fills.names_in(isnothing(condition) ? [value] : [value, condition]), loop_names
    )
    Fills.captures_per_value(loop, captured, index.bound) && return nothing
    name = identifier_name(target)
    return finding(
        NAME,
        file,
        push;
        kind=isnothing(condition) ? :growth : :filtered,
        confidence=Confidence.definite,
        message="loop builds `$name` one `push!` at a time",
        label=isnothing(condition) ? "pushes once per iteration" :
              "pushes when filter holds",
        causes=[Label(span(file, assignment), "starts empty here")],
        why=isnothing(condition) ?
            "`push!` grows storage as loop runs; comprehension sizes result once and states it in one expression" :
            "comprehension states filter and value in one expression; loop spreads result over pushes",
        fix=comprehension_fix(
            file,
            index,
            name,
            empty,
            loop,
            text,
            !isnothing(condition),
            children_of(spec)[2],
            captured,
        ),
    )
end

"""Findings for loops that fill array assigned empty right before them, one `push!` per iteration."""
function findings(facts::FactSet)::Vector{PlainFinding}
    defined = Set{String}(
        something(identifier_name(definition_name(node)), "") for file in facts.files for
        kind in ("struct", "abstract", "primitive") for node in forms(file, kind)
    )
    found, bound = PlainFinding[], Fills.bound_names(facts.files)
    for file in facts.files
        index = Fills.FileIndex(
            Fills.binding_positions(file),
            Fills.deferred_names(file),
            Fills.declared_globals(file),
            bound,
        )
        for block in [file.tree; forms(file, "block")],
            (assignment, loop) in zip(children_of(block), children_of(block)[2:end])

            kind_name(loop) == "for" || continue
            result = push_finding(file, index, assignment, loop, defined)
            isnothing(result) || push!(found, result)
        end
    end
    return found
end

const ENTRY = RuleEntry(NAME, Group.performance, [117], Stage.syntax, findings)

end
