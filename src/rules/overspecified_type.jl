"""
`overspecified-type` (F15): argument annotation names concrete type where abstract type of same shape fits.

## Description
Reports argument annotation of package function or constructor of package type, private included, when it holds
concrete type anywhere inside: `Float64`, `Int`, `String`, `Vector`, `Dict{Symbol, Int}`. Every concrete type
counts. Fix widens each one to topmost abstract supertype below `Any`, and each changed parameter of invariant type to
`<:` parameter. Integer widens to `Integer` and other real number to `Real` (`widening_family`): `Vector{Float64}`
becomes `AbstractVector{<:Real}`, `Union{Int32, Int64}` becomes `Integer`.
Concrete type passes when no wider type of same shape replaces it: `Symbol`, `Nothing`, `Some{Symbol}`, and type with
one value: `Type{Float64}`, `Val{3}`, `typeof(sum)`. `Bool` and enums pass.
Parameter with `where` variable alone, in `Union` member or in `Tuple` stays exact: `AbstractVector{Union{Nothing, T}}`
passes. Opened, `T` gets lower bound alone, and Julia finds no method for element of `UnionAll` type.
Private method counts: public `f(x) = _f(x)` with `_f(x::Vector)` rejects every other vector.
Method passes when other method of same function covers its signature: it is fast path beside generic method.
Fix is `likely` when method as fix widens it and each other method of function, before and after own fix, are disjoint
or strictly nested. Inner method must take no call that went to outer method.
Otherwise fix is manual: Julia could find call ambiguous, drop method with same widened signature, or move call.
Body can read property of argument (`node.parent`), directly or through closure or package callee.
Each value of fixed type keeps that read: inference finds that read cannot throw.
`getfield` read needs stored field, so package `getproperty` method does not keep it.
Fix is widest type of same shape that keeps reads, else widened names with same parameters, else same names with
widened parameters (`TreeNode{<:AbstractData}`).
Argument passes when neither keeps reads (`circle.radius` of `circle::Circle`).
Fix is manual for function or callable object package code tests for methods: passes to `applicable`, `hasmethod`,
`which` or `methods`, or calls in `try` whose handler can swallow `MethodError`, directly or through package method.
Widening changes what that code does. Direct call in such `try` counts only when it can lack method or find two.
Argument that `!` function writes (`push!`, `d[k] = v`, `map!` destination) keeps exact parameters: `Vector{Float64}`
becomes `AbstractVector{Float64}`. Argument stored into struct field, or converted (`convert`, result annotation),
passes when its widened type does not fit target type: conversion copies it, and `Union` target converts no member.
Number target converts by value. Uses count through local, `for` loop, closure
capture, keyword call and package callee whose parameter type can take argument (`PackageFacts.uses`).
Fix keeps calls in the body and in reachable package code. `IOBuffer(bytes)` loses its method under `AbstractVector{<:Integer}`.
The fix then tries `AbstractVector{UInt8}`, followed by `Vector{<:Integer}`. The argument passes if all options fail.
Call that finds two methods equally specific (ambiguous) loses its method too.
Another fix can provide a method for the call. Its result must fit the inferred type unless the caller returns it directly.
Check the wider result in any caller that consumes it. Carry the other method's edit in the fix to keep the call.
Manual fixes have no edits. The fix is manual if Corset cannot infer the widened body or if the body calls `invoke`.

## Rationale
Julia compiles method for each concrete argument type, so wider annotation runs as fast.
Narrow annotation only rejects callers: `Float32`, `Rational`, ForwardDiff `Dual`, views, ranges, GPU arrays.

## Example
```julia
scale(values::Vector{Float64}, factor::Float64)::Vector{Float64} = values .* factor
```

## Alternative
```julia
scale(values::AbstractVector{<:Real}, factor::Real)::AbstractVector{<:Real} = values .* factor
```

## Limitations
Rule reads argument annotations; result types and `where` bounds pass.
Methods on other modules' functions and constructors of other modules' types pass: their owner sets signature.
Fix stays `likely` when package code tests for methods in closure, keyword body or generated code, through keyword
or splatted argument, or by `try` around caller: rule follows positional arguments and calls directly inside `try` only.
Rule reads type of keyword annotation from its text: name that is not constant, or call, leaves it unknown and unreported.
Fix widens written container: caller with view, range or static array gets `MethodError` at resize.
Rule follows calls into package code only: package closure that Base code calls (`map(f, xs)`) keeps no call.
Call with more matching methods than inference follows counts as kept.
The rule skips a caller if it consumes a wider result from a widened package callee.
Inference of the caller uses the original result type.
Fix that carries edit of code opt-out covers is manual (`OptOuts.guarded`).
Fix is manual when module cannot name widened type: `baremodule` without `Base`.
Fix text keeps alias name where aliased type stays. Package alias `X` that widens becomes `AbstractX`, which fix
defines after `X`.
Alias of `Vararg` (`const Pair = Vararg{Float64, 2}`) passes: fix has no element type to replace.
Fix is manual when last annotation names global that is not constant: it can hold `Vararg`.
"""
module OverspecifiedType

using ConcreteStructs: @concrete
using ...Facts

const NAME = Symbol("overspecified-type")

"""Type variables of method signature `signature` by name."""
function method_variables(signature::Type)::Dict{Symbol,TypeVar}
    variables = Dict{Symbol,TypeVar}()
    while signature isa UnionAll
        variables[signature.var.name] = signature.var
        signature = signature.body
    end
    return variables
end

"""Whether `inner` is strict subtype of `outer`: Julia picks method of `inner` for calls both match."""
nested(inner::Type, outer::Type)::Bool = inner <: outer && !(outer <: inner)

"""
Fix of positional argument: `positions` it fills and parameter `type` of fixed signature at each. Julia expands
`Vararg{T, N}` into `N` positions; other argument fills one.
"""
@concrete struct ArgumentEdit
    positions <: AbstractVector{<:Integer}
    type::Any
end

"""`ArgumentEdit` with concrete type parameters, for container elements."""
const PlainArgumentEdit = ArgumentEdit{UnitRange{Int}}

"""Signature `signature` with each of `edits` applied."""
function edited(signature::Type, edits::Union{Tuple{},AbstractVector{<:ArgumentEdit}})::Type
    isempty(edits) && return signature
    parameters = Any[tuple_parameters(signature)...]
    for edit in edits, position in edit.positions
        parameters[position + 1] = edit.type
    end
    return Base.rewrap_unionall(Tuple{parameters...}, signature)
end

"""Every subset of `edits`, empty and full included."""
function subsets(edits::AbstractVector{<:ArgumentEdit})::Vector{Vector{PlainArgumentEdit}}
    chosen = [PlainArgumentEdit[]]
    # Each edit doubles subsets: those without it, and same ones with it.
    for edit in edits
        append!(chosen, [PlainArgumentEdit[subset; edit] for subset in chosen])
    end
    return chosen
end

"""Subsets of no edits (`subsets`): only empty one."""
subsets(::Tuple{})::Tuple{Tuple{}} = ((),)

"""
Fixes of package methods: signature edits of each method in `built`, and methods whose widened signature Corset
cannot build in `unbuilt`. Method in neither has no fix.
"""
@concrete struct MethodEdits
    built <: AbstractDict{Method,<:AbstractVector{<:ArgumentEdit}}
    unbuilt <: AbstractSet{Method}
end

"""Most fixes of two methods whose combinations rule checks: 2^10 signature pairs."""
const COMBINATION_LIMIT = 10

"""
Whether calls that declared signature `old_other` took and `inner` now takes went to `old` before: such calls lie in
`old`, which sits strictly inside `old_other`.
"""
function takes_own(inner::Type, old::Type, old_other::Type)::Bool
    taken = typeintersect(old_other, inner)
    return taken === Union{} || (taken <: old && nested(old, old_other))
end

"""
Whether widened signatures `wide` and `other` of two methods, declared as `old` and `old_other`, keep dispatch.
They stay disjoint or strictly nested, so no call becomes ambiguous. Inner signature takes no call of other method.
"""
function keeps_dispatch(wide::Type, other::Type, old::Type, old_other::Type)::Bool
    typeintersect(wide, other) === Union{} && return true
    nested(wide, other) && return takes_own(wide, old, old_other)
    nested(other, wide) && return takes_own(other, old_other, old)
    return false
end

"""
Check whether `edit` of `method` preserves dispatch beside each other method in `world` (`keeps_dispatch`).
Try every combination of other fixes in `edits`. Method absent from `edits` has no fixes; unbuilt method fails.
Return `nothing` past `COMBINATION_LIMIT`.
"""
function dispatch_safe(
    method::Method, edit::ArgumentEdit, edits::MethodEdits, world::UInt
)::Union{Nothing,Bool}
    own = PlainArgumentEdit[
        other for other in edits.built[method] if other.positions != edit.positions
    ]
    callee = tuple_parameters(method.sig)[1]
    for sibling in
        matching_methods(Base.rewrap_unionall(Tuple{callee,Vararg{Any}}, method.sig), world)
        sibling === method && continue
        sibling in edits.unbuilt && return false
        theirs = get(edits.built, sibling, ())
        length(own) + length(theirs) > COMBINATION_LIMIT && return nothing
        their_subsets = subsets(theirs)
        for mine in subsets(own)
            wide = edited(method.sig, PlainArgumentEdit[edit; mine])
            for others in their_subsets
                other = edited(sibling.sig, others)
                keeps_dispatch(wide, other, method.sig, sibling.sig) || return false
            end
        end
    end
    return true
end

"""
Name nodes inside annotation `node` of `file` that resolve in `mod` to type `widened_type` changes; `Type{X}` and `Val{X}`
parameters skipped, and `Union` head, which names no type of argument. With `heads`, parameters of other curly
annotation are skipped too: fix that keeps parameters (`AbstractVector{UInt8}`) changes heads alone.
"""
function specific_parts(
    mod::Module, file::SyntaxFile, node::SyntaxNode; heads::Bool
)::Vector{SyntaxNode}
    type = resolve_type(mod, file, node)
    !isnothing(type) && return widened_type(type) == type ? SyntaxNode[] : [node]
    kind_name(node) == "." && return SyntaxNode[]
    children = children_of(node)
    if kind_name(node) == "curly"
        head = resolve_type(mod, file, children[1])
        head in (Type, Val) && return SyntaxNode[]
        children = if head === Union
            children[2:end]
        elseif heads
            children[1:1]
        else
            children
        end
    end
    # Accumulator keeps `Vector{SyntaxNode}`: package that adds `convert` to array type invalidates `reduce(vcat, …)`.
    found = SyntaxNode[]
    for child in children
        append!(found, specific_parts(mod, file, child; heads))
    end
    return found
end

"""Whether curly annotation `node` of `file` has head that names no `Vararg` in `mod`: annotation cannot hold `Vararg`."""
function fixed_head(
    mod::Module, file::SyntaxFile, node::SyntaxNode, variables::AbstractDict{Symbol,TypeVar}
)::Bool
    kind_name(node) == "curly" || return false
    head = annotation_value(
        mod, Meta.parse(source(file, children_of(node)[1]); raise=false), variables
    )
    return !isnothing(head) && something(head) !== Vararg
end

"""Whether package `modules` own function or callable type `method` belongs to, or type it constructs."""
function owned(method::Method, modules::AbstractSet{Module})::Bool
    callee = Base.unwrap_unionall(tuple_parameters(method.sig)[1])
    Base.isType(callee) && (callee = Base.unwrap_unionall(callee.parameters[1]))
    return callee isa DataType && callee.name.module in modules
end

"""Whether `wide` keeps type name of `declared` (`Labeled{<:Number}` for `Labeled{Float64}`): fix changes parameters alone."""
function same_name(@nospecialize(wide::Any), @nospecialize(declared::Any))::Bool
    wide_body, declared_body = Base.unwrap_unionall(wide), Base.unwrap_unionall(declared)
    return wide_body isa DataType &&
           declared_body isa DataType &&
           wide_body.name === declared_body.name
end

"""
Whether inference of caller of guarded `call` on its declared signature finds one package method for each argument
type of `call`. Then call never throws `MethodError` of its own, and widening other method cannot change that.
"""
function matched_call!(
    cache::Facts.GapCache,
    call::NamedTuple{(:caller, :statement, :callee),<:Tuple{Method,Integer,Any}},
)::Bool
    body = Facts.body_gaps!(cache, Facts.BodyKey(call.caller, call.caller.sig))
    isnothing(body) && return false
    any(gap -> gap.statement == call.statement, body.gaps) && return false
    return any(callee -> callee.statement == call.statement && callee.full, body.callees)
end

"""
Whether `method` belongs to function, type or callable object package code tests for methods (`probed`). Guarded call
counts unless inference through `cache` finds its method (`matched_call!`).
"""
function probed_callee!(cache::Facts.GapCache, method::Method, probed::Facts.Probes)::Bool
    callee = Base.rewrap_unionall(tuple_parameters(method.sig)[1], method.sig)
    # Loops, since closure over type value compiles once per type.
    for tested in probed.values
        tested isa callee && return true
    end
    for call in probed.calls
        call.callee isa callee && !matched_call!(cache, call) && return true
    end
    return false
end

"""
What to do before fix `edit` of `method`; `nothing` when fix is safe. Fix of keyword, or of position method lacks, is
`nothing` edit: signature stays. `edits` holds fixes of each package method (`MethodEdits`); package code tests
functions of `probed` for methods. Dispatch reads package `world`; `cache` infers guarded calls.
"""
function fix_blocker(
    method::Method,
    edit::Union{Nothing,ArgumentEdit},
    edits::MethodEdits,
    probed::Facts.Probes,
    cache::Facts.GapCache,
    world::UInt,
)::Union{Nothing,String}
    method in edits.unbuilt &&
        return "checking other methods of function: Corset cannot build widened signature"
    safe = isnothing(edit) || dispatch_safe(method, edit, edits, world)
    isnothing(safe) &&
        return "checking other methods of function: too many fixes to check each combination"
    safe || return "other methods change: widened method overlaps them"
    probed_callee!(cache, method, probed) &&
        return "checking `applicable` calls and `MethodError` catches: widening changes what they do"
    return nothing
end

"""Uses of argument without need."""
const NO_USES = Dict{Int,ArgumentUse}()

"""Argument of one method: method and position, 1 for first argument after function. Name differs from `Facts.Place`."""
const MethodArgument = @NamedTuple{method::Method, position::Int}

"""Wide form of `MethodArgument` for argument annotations."""
const AbstractMethodArgument = NamedTuple{(:method, :position),<:Tuple{Method,Integer}}

"""
Whether argument at `places` goes into struct field or conversion its widened type does not fit (`PackageFacts.uses`);
number target converts by value, so it fits.
"""
function narrow_store(
    uses::AbstractDict{Method,<:AbstractDict{<:Integer,<:ArgumentUse}},
    places::AbstractVector{<:AbstractMethodArgument},
)::Bool
    for place in places
        use = get(get(uses, place.method, NO_USES), place.position, nothing)
        isnothing(use) && continue
        wide = widened_type(Facts.argument_type(place.method, place.position))
        # Loop: closure over `wide` would compile once per type.
        for field in use.stored
            (wide <: field || field <: Number) || return true
        end
    end
    return false
end

"""
Names body reads from argument: properties (`x.name`) and stored fields (`getfield`). `written`: body passes it to `!`
function as container it writes, which can store values of exact element type.
"""
const Reads = @NamedTuple{
    properties::Vector{Symbol}, fields::Vector{Facts.FieldName}, written::Bool
}

"""Reads of argument at `places` (`Reads`)."""
function argument_reads(
    uses::AbstractDict{Method,<:AbstractDict{<:Integer,<:ArgumentUse}},
    places::AbstractVector{<:AbstractMethodArgument},
)::Reads
    properties, fields, written = Symbol[], Facts.FieldName[], false
    for place in places
        use = get(get(uses, place.method, NO_USES), place.position, nothing)
        isnothing(use) && continue
        union!(properties, use.properties)
        union!(fields, use.fields)
        written |= use.written
    end
    return (properties=properties, fields=fields, written=written)
end

"""Whether each value of `wide` keeps every name of `read` that body reads, in `world` (`Facts.property_kept`)."""
function reads_kept(
    @nospecialize(declared::Type), @nospecialize(wide::Type), read::Reads, world::Integer
)::Bool
    # Loops: closure over type value compiles once per type.
    for name in read.properties
        Facts.property_kept(Facts.property_read, declared, wide, name, world) ||
            return false
    end
    for name in read.fields
        Facts.property_kept(Facts.field_read, declared, wide, name, world) || return false
    end
    return true
end

"""
List widenings of `declared` that keep the names read by the body (`read`, in `world`).
Try the widest type of the same shape, then widen names alone, then widen parameters alone.
Keep parameters exact for written containers. For example, `push!(x, 1.5)` fails on `Vector{Int}`.
"""
function widenings(@nospecialize(declared::Any), read::Reads, world::UInt)::Vector{Any}
    tried =
        read.written ? Any[widened_type(declared; keep_parameters=true)] :
        Any[
            widened_type(declared),
            widened_type(declared; keep_parameters=true),
            widened_type(declared; keep_name=true),
        ]
    found = Any[]
    # Loop: closure over type value compiles once per type.
    for wide in tried
        wide == declared ||
            wide in found ||
            !reads_kept(declared, wide, read, world) ||
            push!(found, wide)
    end
    return found
end

"""
Signature place of annotation in one method: `positions` it fills, and signature `parameter` at first of them (`Vararg`
keeps its count). Wrapper, keyword body (`#f#1`) and keyword sorter (`Core.kwcall`) of one definition hold it apart.
"""
@concrete struct Slot
    method::Method
    annotation <: JS.TreeNode{<:JS.AbstractSyntaxData}
    positions <: AbstractVector{<:Integer}
    parameter::Any
end

"""`Slot` with concrete type parameters, for container elements."""
const PlainSlot = Slot{SyntaxNode,UnitRange{Int64}}

"""Slot of `annotation` in `method` at `positions`."""
Slot(method::Method, annotation::SyntaxNode, positions::UnitRange{Int})::Slot =
    Slot(method, annotation, positions, tuple_parameters(method.sig)[first(positions) + 1])

"""Parameter of fixed signature at `slot` for argument type `type`: `Vararg` keeps count of `slot.parameter`."""
function filled(slot::Slot, @nospecialize(type::Any))::Any
    parameter = slot.parameter
    Base.isvarargtype(parameter) || return type
    return isdefined(parameter, :N) ? Vararg{type,parameter.N} : Vararg{type}
end

"""Keyword sorter (`Core.kwcall` method) of keyword `wrapper`, from same definition, in `world`; `nothing` without one."""
function keyword_sorter(wrapper::Method, world::UInt)::Union{Nothing,Method}
    parameters = tuple_parameters(wrapper.sig)
    signature = Base.rewrap_unionall(
        Tuple{typeof(Core.kwcall),NamedTuple,parameters...}, wrapper.sig
    )
    candidates = filter(matching_methods(signature, world)) do method
        method.file === wrapper.file && method.line == wrapper.line || return false
        return length(tuple_parameters(method.sig)) == length(parameters) + 2
    end
    return isempty(candidates) ? nothing : first(candidates)
end

"""Fixes of `slots` that widen each annotation to option it holds (`choice` into `options`); annotation past last gives none."""
function planned_edits(
    slots::AbstractVector{<:Slot},
    options::AbstractDict{<:JS.AbstractSyntaxNode,<:AbstractVector{Any}},
    choice::AbstractDict{<:JS.AbstractSyntaxNode,<:Integer},
)::Vector{<:ArgumentEdit}
    edits = PlainArgumentEdit[]
    for slot in slots
        index = choice[slot.annotation]
        index <= length(options[slot.annotation]) && push!(
            edits,
            ArgumentEdit(slot.positions, filled(slot, options[slot.annotation][index])),
        )
    end
    return edits
end

"""Fixes of no method."""
const NO_EDITS = PlainArgumentEdit[]

"""
`edits` holds fixes for each package method in one pass of `choose_widenings!`.
`extras` memoizes `widened_extra!` by body. `nothing` means inference could not check a body.
"""
const Planned = NamedTuple{
    (:edits, :extras),
    <:Tuple{IdDict{Method,<:Vector{<:ArgumentEdit}},Dict{Facts.BodyKey,Any}},
}

(::Type{Planned})(arguments::Any...; keywords...)::Planned = (@NamedTuple{
    edits::IdDict{Method,Vector{PlainArgumentEdit}}, extras::Dict{Facts.BodyKey,Any}
})(
    arguments...; keywords...
)

"""Answer of walk over bodies: `type`, and whether walk met no body twice (`whole`)."""
const Walked = @NamedTuple{type::Any, whole::Bool}

"""Walk that meets body Corset cannot infer: answer holds whatever path walk took."""
const UNINFERRED = Walked((nothing, true))

"""
Collect types returned by `key` after `planned` fixes, beyond its inferred result. Follow package calls returned directly.
Return `Union{}` if the fixes add no types. Return `nothing` if Corset cannot infer a body.
A body in `seen` contributes once to the union. Memoize results only if the walk visits each reached body once.
"""
function widened_extra!(
    cache::Facts.GapCache, key::Facts.BodyKey, planned::Planned, seen::Set{Facts.BodyKey}
)::Walked
    haskey(planned.extras, key) && return (type=planned.extras[key], whole=true)
    key in seen && return (type=Union{}, whole=false)
    push!(seen, key)
    walked = body_extra!(cache, key, planned, seen)
    walked.whole && (planned.extras[key] = walked.type)
    return walked
end

"""`widened_extra!` of body `key` that walk `seen` enters first."""
function body_extra!(
    cache::Facts.GapCache, key::Facts.BodyKey, planned::Planned, seen::Set{Facts.BodyKey}
)::Walked
    body = Facts.body_gaps!(cache, key)
    isnothing(body) && return UNINFERRED
    extra, whole = Union{}, true
    for gap in body.gaps, method in gap.matched
        edits = get(planned.edits, method, NO_EDITS)
        (gap.returned && !isempty(edits)) || continue
        signature = edited(method.sig, edits)
        part = typeintersect(gap.call, signature)
        part === Union{} && continue
        inner = widened_result!(cache, method, part, signature, planned, seen)
        isnothing(inner.type) && return UNINFERRED
        extra, whole = Union{extra,inner.type}, whole && inner.whole
    end
    # Callee that lookup covers runs as inferred, past its own extra.
    for call in body.callees
        (call.returned && call.full) || continue
        inner = widened_extra!(cache, call.key, planned, seen)
        isnothing(inner.type) && return UNINFERRED
        extra, whole = Union{extra,inner.type}, whole && inner.whole
    end
    return (type=extra, whole=whole)
end

"""
Type widened `method` returns on argument types `part` of its widened `signature` once `planned` fixes apply
(`widened_extra!`); `nothing` when Corset cannot infer it. Intersection that splits into several tuples has no single body.
"""
function widened_result!(
    cache::Facts.GapCache,
    method::Method,
    @nospecialize(part::Type),
    @nospecialize(signature::Type),
    planned::Planned,
    seen::Set{Facts.BodyKey},
)::Walked
    part isa Union && return UNINFERRED
    key = Facts.BodyKey(method, part, signature)
    body = Facts.body_gaps!(cache, key)
    isnothing(body) && return UNINFERRED
    extra = widened_extra!(cache, key, planned, seen)
    return isnothing(extra.type) ? UNINFERRED :
           (type=Union{body.result,extra.type}, whole=extra.whole)
end

"""
Whether package methods that `planned` widens cover call of `gap`: after fixes, call finds method; ambiguous call
stays. Each widened method returns, on its part of call, type that call had (`gap.result`, `widened_result!`): caller
code after call holds. Caller that returns call value alone passes wider result on to its callers, which check it.
"""
function covered!(cache::Facts.GapCache, gap::Facts.CallGap, planned::Planned)::Bool
    gap.ambiguous && return false
    any(method -> !isempty(get(planned.edits, method, NO_EDITS)), gap.matched) ||
        return false
    widened = Type[
        edited(method.sig, get(planned.edits, method, NO_EDITS)) for method in gap.matched
    ]
    gap.call <: Union{widened...} || return false
    gap.returned && return true
    for (method, signature) in zip(gap.matched, widened)
        part = typeintersect(gap.call, signature)
        part === Union{} && continue
        result =
            widened_result!(cache, method, part, signature, planned, Set{Facts.BodyKey}()).type
        (!isnothing(result) && result <: gap.result) || return false
    end
    return true
end

"""Call in body: method that holds it, and its statement."""
const GapKey = @NamedTuple{method::Method, statement::Int}

"""Wide form of `GapKey` for argument annotations."""
const AbstractGapKey = NamedTuple{(:method, :statement),<:Tuple{Method,Integer}}

"""
Gaps of method on declared signature (`Facts.call_gaps!`): bodies, argument types of each call without method by
`GapKey`, statement counts.
"""
const Baseline = @NamedTuple{
    bodies::Dict{Facts.BodyKey,Facts.BodyGaps},
    gaps::Dict{GapKey,Vector{Type}},
    lengths::IdDict{Method,Int},
}

"""Wide form of `Baseline` for argument annotations."""
const AbstractBaseline = NamedTuple{
    (:bodies, :gaps, :lengths),
    <:Tuple{
        AbstractDict{
            Facts.BodyKey,
            <:NamedTuple{
                (:length, :gaps, :callees, :result, :invokes),
                <:Tuple{
                    Integer,
                    AbstractVector{
                        <:NamedTuple{
                            (
                                :method,
                                :statement,
                                :call,
                                :matched,
                                :result,
                                :returned,
                                :ambiguous,
                            ),
                            <:Tuple{
                                Method,Integer,Type,AbstractVector{Method},Any,Bool,Bool
                            },
                        },
                    },
                    AbstractVector{
                        <:NamedTuple{
                            (:key, :statement, :result, :returned, :full),
                            <:Tuple{Facts.BodyKey,Integer,Any,Bool,Bool},
                        },
                    },
                    Any,
                    Bool,
                },
            },
        },
        AbstractDict{<:AbstractGapKey,<:AbstractVector{<:Type}},
        AbstractDict{Method,<:Integer},
    },
}

"""`Baseline` of `method`, inferred through `cache`; `nothing` when Corset cannot infer it."""
function baseline!(cache::Facts.GapCache, method::Method)::Union{Nothing,Baseline}
    return @match Facts.call_gaps!(cache, method, method.sig, Facts.NO_BODIES) begin
        Facts.GapWalk.Walked(bodies) => baseline(bodies)
        Facts.GapWalk.Unframed() => nothing
    end
end

"""`Baseline` from gaps of each declared body."""
function baseline(
    bodies::AbstractDict{
        Facts.BodyKey,
        <:NamedTuple{
            (:length, :gaps, :callees, :result, :invokes),
            <:Tuple{
                Integer,
                AbstractVector{
                    <:NamedTuple{
                        (
                            :method,
                            :statement,
                            :call,
                            :matched,
                            :result,
                            :returned,
                            :ambiguous,
                        ),
                        <:Tuple{Method,Integer,Type,AbstractVector{Method},Any,Bool,Bool},
                    },
                },
                AbstractVector{
                    <:NamedTuple{
                        (:key, :statement, :result, :returned, :full),
                        <:Tuple{Facts.BodyKey,Integer,Any,Bool,Bool},
                    },
                },
                Any,
                Bool,
            },
        },
    },
)::Baseline
    gaps, lengths = Dict{GapKey,Vector{Type}}(), IdDict{Method,Int}()
    for (key, body) in bodies
        lengths[key.method] = body.length
        for gap in body.gaps
            push!(
                get!(Vector{Type}, gaps, (method=gap.method, statement=gap.statement)),
                gap.call,
            )
        end
    end
    return (bodies=bodies, gaps=gaps, lengths=lengths)
end

"""Whether declared body (`before`) lacks method at same call for each argument type of `gap`: fix adds no gap."""
function old_gap(
    before::AbstractBaseline,
    gap::NamedTuple{
        (:method, :statement, :call, :matched, :result, :returned, :ambiguous),
        <:Tuple{Method,Integer,Type,AbstractVector{Method},Any,Bool,Bool},
    },
)::Bool
    calls = get(before.gaps, (method=gap.method, statement=gap.statement), nothing)
    return !isnothing(calls) && gap.call <: Union{calls...}
end

"""
Check whether `edits` preserve covered calls in `method` and in its reachable package callees.
Use `baselines` to memoize original bodies. Record methods widened by `planned` that cover new calls in `credits`.
Return `nothing` for failed inference, changed generated statements, or `invoke`. Inference cannot check the selector against widened arguments.
"""
function calls_kept!(
    cache::Facts.GapCache,
    baselines::IdDict{Method,Union{Nothing,Baseline}},
    method::Method,
    edits::AbstractVector{<:ArgumentEdit},
    planned::Planned,
    credits::AbstractSet{Method},
)::Union{Nothing,Bool}
    isempty(edits) && return true
    before = get!(() -> baseline!(cache, method), baselines, method)
    isnothing(before) && return nothing
    walk = Facts.call_gaps!(cache, method, edited(method.sig, edits), before.bodies)
    return @match walk begin
        Facts.GapWalk.Walked(after) => gaps_covered!(cache, before, after, planned, credits)
        Facts.GapWalk.Unframed() => nothing
    end
end

"""
Check whether methods that `planned` widens cover each new gap of bodies `after` fix (see `calls_kept!`).
Record these methods in `credits`. Return `nothing` for changed generated statements or `invoke`.
"""
function gaps_covered!(
    cache::Facts.GapCache,
    before::Baseline,
    after::AbstractDict{
        Facts.BodyKey,
        <:NamedTuple{
            (:length, :gaps, :callees, :result, :invokes),
            <:Tuple{
                Integer,
                AbstractVector{
                    <:NamedTuple{
                        (
                            :method,
                            :statement,
                            :call,
                            :matched,
                            :result,
                            :returned,
                            :ambiguous,
                        ),
                        <:Tuple{Method,Integer,Type,AbstractVector{Method},Any,Bool,Bool},
                    },
                },
                AbstractVector{
                    <:NamedTuple{
                        (:key, :statement, :result, :returned, :full),
                        <:Tuple{Facts.BodyKey,Integer,Any,Bool,Bool},
                    },
                },
                Any,
                Bool,
            },
        },
    },
    planned::Planned,
    credits::AbstractSet{Method},
)::Union{Nothing,Bool}
    for (key, body) in after
        (body.invokes || get(before.lengths, key.method, body.length) != body.length) &&
            return nothing
        for gap in body.gaps
            old_gap(before, gap) && continue
            covered!(cache, gap, planned) || return false
            foreach(
                callee ->
                    isempty(get(planned.edits, callee, NO_EDITS)) || push!(credits, callee),
                gap.matched,
            )
        end
        # Package callee that lookup covers can return wider value once fixes apply (`widened_extra!`).
        for call in body.callees
            (call.full && !call.returned) || continue
            extra = widened_extra!(cache, call.key, planned, Set{Facts.BodyKey}()).type
            (!isnothing(extra) && extra <: call.result) || return false
        end
    end
    return true
end

"""
Annotation whose fix this rule does not apply: option it keeps (`index`), and `blocker` of manual fix. Manual fix applies
no edit; `invariant-parameter` fixes abstract parameters alone, with empty `blocker`.
"""
const Frozen = IdDict{SyntaxNode,@NamedTuple{index::Int,blocker::String}}

"""Wide form of `Frozen` for argument annotations."""
const AbstractFrozen = AbstractDict{
    <:JS.AbstractSyntaxNode,<:NamedTuple{(:index, :blocker),<:Tuple{Integer,AbstractString}}
}

"""Result of `choose_widenings!`."""
const Choice = @NamedTuple{
    choice::IdDict{SyntaxNode,Int},
    unverified::Base.IdSet{SyntaxNode},
    credits::IdDict{Method,Base.IdSet{Method}},
}

"""Wide form of `Choice` for argument annotations."""
const AbstractChoice = NamedTuple{
    (:choice, :unverified, :credits),
    <:Tuple{
        AbstractDict{<:JS.AbstractSyntaxNode,<:Integer},
        AbstractSet{<:JS.AbstractSyntaxNode},
        AbstractDict{Method,<:AbstractSet{Method}},
    },
}

"""
`choice` gives the first option that keeps calls in every method it changes (`calls_kept!`). Check with the other fixes in place.
An index past the last option makes the annotation pass. A `frozen` annotation keeps its option and plans no edit.
`unverified` holds annotations of methods Corset cannot check. `credits` holds methods whose fixes preserve calls for each method.
Advance the options for annotations that lose calls alone. Advance all annotations of the method if none loses calls alone.
"""
function choose_widenings!(
    cache::Facts.GapCache,
    slots::AbstractDict{Method,<:AbstractVector{<:Slot}},
    order::AbstractVector{Method},
    options::AbstractDict{<:JS.AbstractSyntaxNode,<:AbstractVector{Any}},
    frozen::AbstractFrozen,
)::Choice
    # Frozen annotation sits past last option while others choose: it plans no edit and never moves.
    choice = IdDict{SyntaxNode,Int}(
        annotation => haskey(frozen, annotation) ? length(tried) + 1 : 1 for
        (annotation, tried) in options
    )
    unverified, baselines, previous = Base.IdSet{SyntaxNode}(),
    IdDict{Method,Union{Nothing,Baseline}}(),
    IdDict{SyntaxNode,Int}()
    credits = IdDict{Method,Base.IdSet{Method}}()
    # Each pass moves some annotation to later option, or ends: options run out. Last pass leaves credits of choice.
    # Each pass binds own `before`: closures of pass capture it unboxed.
    while choice != previous
        before = copy(choice)
        planned = Planned((
            IdDict{Method,Vector{PlainArgumentEdit}}(
                method => planned_edits(slots[method], options, before) for method in order
            ),
            Dict{Facts.BodyKey,Any}(),
        ))
        empty!(unverified)
        empty!(credits)
        for method in order
            kept = calls_kept!(
                cache,
                baselines,
                method,
                planned.edits[method],
                planned,
                get!(Base.IdSet{Method}, credits, method),
            )
            isnothing(kept) &&
                foreach(slot -> push!(unverified, slot.annotation), slots[method])
            kept === false || continue
            live = PlainSlot[
                slot for slot in slots[method] if
                before[slot.annotation] <= length(options[slot.annotation])
            ]
            guilty = PlainSlot[
                slot for slot in live if calls_kept!(
                    cache,
                    baselines,
                    method,
                    planned_edits([slot], options, before),
                    planned,
                    Base.IdSet{Method}(),
                ) === false
            ]
            for slot in (isempty(guilty) ? live : guilty)
                choice[slot.annotation] = before[slot.annotation] + 1
            end
        end
        previous = before
    end
    for (annotation, held) in frozen
        choice[annotation] = held.index
    end
    return (choice=choice, unverified=unverified, credits=credits)
end

"""Whether wider method in `sites` covers `site`: `site` is fast path beside generic method of same function."""
fast_path(site::MethodSite, sites::AbstractVector{<:MethodSite})::Bool = any(
    other ->
        site.method.sig <: other.method.sig && !(other.method.sig <: site.method.sig),
    sites,
)

"""Line that binds root module `root` under own name."""
import_line(root::Module)::String = "using $(nameof(root)): $(nameof(root))"

"""
Fix of overspecified annotation in `file`: widened text, required imports and wide aliases (`Facts.wide_alias!`).
`plain` holds text without new aliases. `reported` holds the labeled nodes, and `sites` holds fixes by method.
"""
@concrete struct Report
    file <: SyntaxFile
    wider <: AbstractString
    imports <: AbstractVector{Module}
    aliases <: AbstractVector{
        <:NamedTuple{
            (:name, :wider, :type, :expression, :edits, :loaded),
            <:Tuple{Symbol,Symbol,Any,Any,AbstractVector{<:Edit},AbstractVector{<:Integer}},
        },
    }
    plain <: AbstractString
    reported <: AbstractVector{<:JS.TreeNode{<:JS.AbstractSyntaxData}}
    # Last annotation Corset cannot resolve: it can hold `Vararg`.
    unknown::Bool
    sites <: AbstractVector{
        <:NamedTuple{(:method, :edit),<:Tuple{Method,Union{Nothing,ArgumentEdit}}}
    }
end

"""`Report` with concrete type parameters, for container elements."""
const PlainReport = Report{
    Facts.PlainSyntaxFile,
    String,
    Vector{Module},
    Vector{Facts.WideAlias},
    String,
    Vector{SyntaxNode},
    Vector{@NamedTuple{method::Method,edit::Union{Nothing,PlainArgumentEdit}}},
}

"""Callee annotation and report carried in a grouped fix."""
const CarriedFix = @NamedTuple{annotation::SyntaxNode, report::PlainReport}

"""Wide form of `CarriedFix` for argument annotations."""
const AbstractCarriedFix = NamedTuple{
    (:annotation, :report),<:Tuple{JS.AbstractSyntaxNode,Report}
}

"""
Edits that widen `annotation` as `report` holds: replacement, line that imports each root at module top, then
definitions of wide aliases.
"""
function widening_edits(report::Report, annotation::SyntaxNode)::Vector{Edit{String}}
    file = report.file
    # Fixes in same module insert same line at same byte: fix run applies it once.
    inserted = Edit{String}[
        something(
            module_top_insertion(file, span(file, annotation).first_byte, import_line(root))
        ) for root in report.imports
    ]
    return [
        Edit(span(file, annotation), report.wider);
        inserted;
        [edit for alias in report.aliases for edit in alias.edits]
    ]
end

"""
Finding for overspecified `annotation` that `report` holds; fix inserts its imports (`import_line`) at module top. Fix
is manual with `blocker`, what to do first; else `likely`. Fix carries edits of callee annotations its calls need
(`carried`, with reports): applied alone, it keeps each call.
"""
function overspecified_finding(
    report::Report,
    annotation::JS.AbstractSyntaxNode,
    blocker::Union{Nothing,AbstractString},
    carried::AbstractVector{<:AbstractCarriedFix},
)::Finding
    (file, wider, imports) = (report.file, report.wider, report.imports)
    text = source(file, annotation)
    causes = [
        [
            Label(span(file, part), "names specific type") for
            part in report.reported if part !== annotation
        ];
        [
            Label(
                span(other.report.file, other.annotation),
                "fix widens this callee annotation too",
            ) for other in carried
        ]
    ]
    added =
        isempty(imports) ? "" :
        " and add " * join(("`$(import_line(root))`" for root in imports), ", ")
    defined = join(
        ", define `$(alias.wider)` after `$(alias.name)`" for alias in report.aliases
    )
    widened = isempty(carried) ? "" : ", and widen callee annotations calls need"
    fix = if isnothing(blocker)
        # Caller and callee in one module add same import: fix holds it once.
        Fix(
            "replace with `$wider`$added$defined$widened",
            unique!(
                [
                    widening_edits(report, annotation);
                    Edit{String}[
                        edit for other in carried for
                        edit in widening_edits(other.report, other.annotation)
                    ]
                ],
            ),
            Tier.likely,
        )
    else
        manual_fix("replace with `$(report.plain)` after $blocker")
    end
    return Finding(
        NAME,
        :overspecified,
        Confidence.definite,
        "`$text` rejects callers `$(report.plain)` accepts",
        Label(span(file, annotation), "narrower than code needs"),
        causes,
        "Julia compiles method for each concrete argument type, so wider annotation runs as fast",
        fix,
    )
end

"""Argument of signature: node, position among positional arguments (0 for keyword), and keyword index (0 for positional)."""
const ArgumentPlace = @NamedTuple{node::SyntaxNode, position::Int, keyword::Int}

"""Places of signature `arguments` (`ArgumentPlace`); keywords of `parameters` count in order."""
function argument_places(
    arguments::AbstractVector{<:JS.AbstractSyntaxNode}
)::Vector{ArgumentPlace}
    found, position = ArgumentPlace[], 0
    for argument in arguments
        if kind_name(argument) == "parameters"
            append!(
                found,
                ArgumentPlace[
                    (node=keyword, position=0, keyword=index) for
                    (index, keyword) in enumerate(children_of(argument))
                ],
            )
        else
            position += 1
            push!(found, (node=argument, position=position, keyword=0))
        end
    end
    return found
end

"""
Annotation under check in `site`. `written` is the original node. `annotation` points to the type to widen, including inside `Vararg`.
`declared` is its type. `slot` is absent for keywords or missing method positions. `unknown` marks unresolved trailing annotations.
"""
@concrete struct Pending
    site <: MethodSite
    written <: JS.TreeNode{<:JS.AbstractSyntaxData}
    annotation <: JS.TreeNode{<:JS.AbstractSyntaxData}
    declared::Any
    slot <: Union{Nothing,Slot}
    unknown::Bool
end

"""Add `slot` to `slots` of its method, once per annotation; `order` keeps methods in order of first slot."""
function add_slot!(
    slots::AbstractDict{Method,<:Vector{<:Slot}}, order::AbstractVector{Method}, slot::Slot
)::Nothing
    held = get!(() -> (push!(order, slot.method); Slot[]), slots, slot.method)
    any(other -> other.annotation === slot.annotation, held) || push!(held, slot)
    return nothing
end

"""
Package fix plan: `pending` holds annotations to check and `options` holds their candidate widenings.
`checked` lists methods. `slots` maps each method to changed signature positions. `order` records methods by first slot.
"""
const Plan = NamedTuple{
    (:pending, :options, :checked, :slots, :order),
    <:Tuple{
        Array{<:Pending,1},
        IdDict{JS.TreeNode{JS.SyntaxData},Array{Any,1}},
        Array{Method,1},
        IdDict{Method,<:Array{<:Slot,1}},
        Array{Method,1},
    },
}

"""`Plan` for argument annotations of `package` methods on package functions; fast paths pass."""
function fix_plan(package::PackageFacts)::Plan
    modules = Set(package.modules)
    # Default arguments give one definition several methods; each annotation reports once, with uses of all.
    definitions, bodies = IdDict{SyntaxNode,Vector{Method}}(),
    IdDict{SyntaxNode,Vector{Method}}()
    for (found, sites) in
        ((definitions, package.methods), (bodies, package.keyword_bodies)),
        site in sites
        # Local narrows `Nothing` away: `get!` with `Nothing` key compiles `convert`, which later packages invalidate.
        node = site.node
        isnothing(node) || push!(get!(Vector{Method}, found, node), site.method)
    end
    pending, options, checked = Pending[], IdDict{SyntaxNode,Vector{Any}}(), Method[]
    slots, order = IdDict{Method,Vector{Slot}}(), Method[]
    for site in package.methods
        parts = isnothing(site.node) ? nothing : signature(site.node)
        (
            isnothing(parts) ||
            !owned(site.method, modules) ||
            fast_path(site, package.methods)
        ) && continue
        push!(checked, site.method)
        node, variables, parameters = something(site.node),
        method_variables(site.method.sig),
        tuple_parameters(site.method.sig)
        places = argument_places(parts.arguments)
        positional = count(place -> place.keyword == 0, places)
        keyword_bodies = get(bodies, node, Method[])
        sorter =
            isempty(keyword_bodies) ? nothing : keyword_sorter(site.method, package.world)
        for place in places
            keyword, position = place.keyword > 0, place.position
            # Keyword body holds keyword `j` at position `j`, then function, then positional arguments.
            used = if keyword
                MethodArgument[(method=body, position=place.keyword) for body in keyword_bodies]
            else
                wrappers = MethodArgument[
                    (method=method, position=position) for
                    method in definitions[node] if
                    position <= method.nargs - 1 <= positional
                ]
                MethodArgument[
                    wrappers;
                    MethodArgument[
                        (method=body, position=position + body.nkw + 1) for
                        body in keyword_bodies
                    ]
                ]
            end
            narrow_store(package.uses, used) && continue
            for written in argument_annotations(place.node)
                # Signature holds exact type; keyword, or position default-argument method lacks, reads annotation text.
                listed = !keyword && position < length(parameters)
                parameter = listed ? parameters[position + 1] : nothing
                splat, open_ended = kind_name(place.node) == "...",
                listed && Base.isvarargtype(parameter)
                whole = annotation_value(
                    site.method.module,
                    Meta.parse(source(site.file, written); raise=false),
                    variables,
                )
                # `nothing` value is unknown annotation: it is no `Vararg`.
                resolved = isnothing(whole) ? nothing : something(whole)
                vararg = Base.isvarargtype(resolved)
                # `Vararg{T, 0}` fills no position of signature: annotation rejects no caller.
                vararg && isdefined(resolved, :N) && resolved.N === 0 && continue
                # `xs::Vararg{T, N}` widens element type `T`; count stays. Alias of `Vararg` has no element span: it passes.
                vararg &&
                    !(kind_name(written) == "curly" && length(children_of(written)) >= 2) &&
                    continue
                annotation = vararg ? children_of(written)[2] : written
                open_ended && !splat && !vararg && continue
                # Unknown annotation that fills several positions (expanded `Vararg`) passes.
                listed &&
                    !vararg &&
                    position == positional &&
                    length(parameters) - 1 > positional &&
                    continue
                # Unknown last annotation can name `Vararg` (`OneFloat = Vararg{Float64, 1}`): fix cannot replace it.
                unknown_last =
                    listed &&
                    position == positional &&
                    isnothing(whole) &&
                    !fixed_head(site.method.module, site.file, written, variables)
                # Signature holds `T...` and `Vararg{T}` as one `Vararg`, and `Vararg{T, N}` as `N` positions.
                positions =
                    listed && vararg && !open_ended ? (position:(length(parameters) - 1)) :
                    (position:position)
                declared =
                    listed ? Some{Any}(Base.unwrapva(parameter)) :
                    annotation_value(
                        site.method.module,
                        Meta.parse(source(site.file, annotation); raise=false),
                        variables,
                    )
                (isnothing(declared) || !bound_value(something(declared))) && continue
                tried = get!(
                    () -> widenings(
                        something(declared),
                        argument_reads(package.uses, used),
                        package.world,
                    ),
                    options,
                    annotation,
                )
                isempty(tried) && continue
                own = listed ? Slot(site.method, annotation, positions) : nothing
                push!(
                    pending,
                    Pending(
                        site, written, annotation, something(declared), own, unknown_last
                    ),
                )
                isnothing(own) || add_slot!(slots, order, own)
                # Fix of annotation changes keyword body and keyword sorter of definition too; slurped keywords stay `Pairs`.
                for body in keyword_bodies
                    keyword &&
                        !splat &&
                        add_slot!(
                            slots,
                            order,
                            Slot(body, annotation, place.keyword:place.keyword),
                        )
                    listed && add_slot!(
                        slots,
                        order,
                        Slot(body, annotation, positions .+ (body.nkw + 1)),
                    )
                end
                listed &&
                    !isnothing(sorter) &&
                    add_slot!(
                        slots, order, Slot(something(sorter), annotation, positions .+ 2)
                    )
            end
        end
    end
    return (pending=pending, options=options, checked=checked, slots=slots, order=order)
end

"""
Memos of fix text: packages each root module binds by name (`loadable_packages`), and wide aliases (`Facts.wide_alias!`).
"""
const TextMemos = NamedTuple{
    (:loadable, :aliases),
    <:Tuple{
        IdDict{Module,Set{Base.PkgId}},
        NamedTuple{
            (:files, :found, :includes, :siblings),
            <:Tuple{
                Array{<:SyntaxFile,1},
                Dict{
                    @NamedTuple{owner::Module,name::Symbol},
                    <:Union{
                        Nothing,
                        NamedTuple{
                            (:name, :wider, :type, :expression, :edits, :loaded),
                            <:Tuple{Symbol,Symbol,Any,Any,Array{<:Edit,1},Array{Int64,1}},
                        },
                    },
                },
                Dict{
                    String,
                    <:Array{
                        <:NamedTuple{
                            (:file, :call),<:Tuple{SyntaxFile,JS.TreeNode{JS.SyntaxData}}
                        },
                        1,
                    },
                },
                Dict{
                    @NamedTuple{owner::Module,name::Symbol},
                    Array{
                        @NamedTuple{
                            name::Symbol,
                            loaded::Union{
                                Nothing,@NamedTuple{root::String,key::Array{Int64,1}}
                            },
                        },
                        1,
                    },
                },
            },
        },
    },
}

(::Type{TextMemos})(arguments::Any...; keywords...)::TextMemos = (@NamedTuple{
    loadable::IdDict{Module,Set{Base.PkgId}},
    aliases::@NamedTuple{
        files::Array{SyntaxFile,1},
        found::Dict{
            @NamedTuple{owner::Module,name::Symbol},
            Union{
                Nothing,
                @NamedTuple{
                    name::Symbol,
                    wider::Symbol,
                    type,
                    expression,
                    edits::Array{Edit,1},
                    loaded::Array{Int64,1},
                },
            },
        },
        includes::Dict{
            String,
            Array{@NamedTuple{file::SyntaxFile,call::JS.TreeNode{JS.SyntaxData}},1},
        },
        siblings::Dict{
            @NamedTuple{owner::Module,name::Symbol},
            Array{
                @NamedTuple{
                    name::Symbol,
                    loaded::Union{Nothing,@NamedTuple{root::String,key::Array{Int64,1}}},
                },
                1,
            },
        },
    },
})(
    arguments...; keywords...
)

"""
Reports for annotations with selected option, in first report `order`. `edits` holds fixes of each checked method
(`MethodEdits`). `invariant-parameter` fixes annotations of `others`.
"""
const Reports = NamedTuple{
    (:reports, :order, :edits, :others),
    <:Tuple{
        IdDict{JS.TreeNode{JS.SyntaxData},<:Report},
        Array{JS.TreeNode{JS.SyntaxData},1},
        MethodEdits,
        IdSet{JS.TreeNode{JS.SyntaxData}},
    },
}

"""
`Reports` of `plan` under `choice` in package of `facts`, with fix text from `memos`.
"""
function fix_reports(
    facts::FactSet,
    plan::Plan,
    choice::AbstractDict{<:JS.AbstractSyntaxNode,<:Integer},
    memos::TextMemos,
)::Reports
    # Fixes of every method come first: blocker of one method needs fixes of others.
    edits = MethodEdits(
        IdDict{Method,Vector{PlainArgumentEdit}}(
            method => PlainArgumentEdit[] for method in plan.checked
        ),
        Base.IdSet{Method}(),
    )
    reports, order, others = IdDict{SyntaxNode,PlainReport}(),
    SyntaxNode[],
    Base.IdSet{SyntaxNode}()
    for item in plan.pending
        (site, annotation, written, declared, slot) = (
            item.site, item.annotation, item.written, item.declared, item.slot
        )
        index = choice[annotation]
        index <= length(plan.options[annotation]) || continue
        wide, variables = plan.options[annotation][index], method_variables(site.method.sig)
        # Abstract parameters alone (`AbstractVector{Real}`) that `invariant-parameter` reports each pass here.
        alone = wide == opened_parameters(declared) && annotation === written
        if alone &&
            length(
            invariant_parameters(site.method.module, site.file, written, keys(variables))
        ) == count(abstract_parameter, declared.parameters)
            push!(others, annotation)
            continue
        end
        mod, home = site.method.module, Base.moduleroot(site.method.module)
        # Text opens parameters that name structs struct fix grows: it replaces repair of this annotation.
        shown = opened_grown(wide, facts.package.growth.grown)
        naming = enclosed_naming(
            shown,
            mod,
            get!(() -> loadable_packages(facts.project, home), memos.loadable, home),
        )
        # Alias names stand for parts of text; manual fix names no wide alias, since it defines none.
        aliases = Facts.alias_names!(memos.aliases, mod, site.file, annotation)
        named = Facts.aliased_naming(naming, shown, mod, aliases, variables)
        plain =
            isempty(named.aliases) ? named.text :
            Facts.aliased_naming(
                naming,
                shown,
                mod,
                filter(alias -> isnothing(alias.wide), aliases),
                variables,
            ).text
        (wider, imports) = (named.text, named.imports)
        # Fix text must name widened type in module (`const Number = 1`, `baremodule` break it) after its imports.
        fits = Facts.names_type(mod, wider, shown, named.aliases, imports, variables)
        # One-line module has no line for import.
        placed = all(
            root ->
                !isnothing(
                    module_top_insertion(
                        site.file, span(site.file, written).first_byte, import_line(root)
                    ),
                ),
            imports,
        )
        type = item.unknown || !placed || !fits ? nothing : wide
        isnothing(type) && push!(edits.unbuilt, site.method)
        edit =
            isnothing(type) || isnothing(slot) ? nothing :
            ArgumentEdit(slot.positions, filled(slot, type))
        isnothing(edit) || push!(edits.built[site.method], edit)
        # Head of fix that keeps type name changes nothing: it names no part to widen.
        kept_head =
            kind_name(annotation) == "curly" && same_name(wide, declared) ?
            children_of(annotation)[1] : nothing
        heads =
            wide != widened_type(declared) &&
            wide == widened_type(declared; keep_parameters=true)
        reported = filter(
            part -> part !== kept_head,
            specific_parts(site.method.module, site.file, annotation; heads),
        )
        report = get!(
            () -> (
                push!(order, annotation);
                Report(
                    site.file,
                    wider,
                    imports,
                    named.aliases,
                    plain,
                    reported,
                    item.unknown,
                    @NamedTuple{method::Method, edit::Union{Nothing,PlainArgumentEdit}}[],
                )
            ),
            reports,
            annotation,
        )
        push!(report.sites, (method=site.method, edit=edit))
    end
    foreach(method -> delete!(edits.built, method), edits.unbuilt)
    return (reports=reports, order=order, edits=edits, others=others)
end

"""
Report blockers for manual fixes in `built`. First use a `frozen` blocker, unresolved `Vararg`, or an `unverified` body.
Otherwise use the first blocker from `fix_blocker` for methods in `package`.
"""
function report_blockers(
    built::Reports,
    unverified::AbstractSet{<:JS.AbstractSyntaxNode},
    frozen::AbstractFrozen,
    package::PackageFacts,
    cache::Facts.GapCache,
)::IdDict{SyntaxNode,String}
    blockers = IdDict{SyntaxNode,String}()
    for annotation in built.order
        report = built.reports[annotation]
        text = source(report.file, annotation)
        blocker = if haskey(frozen, annotation)
            frozen[annotation].blocker
        elseif report.unknown
            "checking that `$text` holds no `Vararg`; inside `Vararg`, widen element type and keep count"
        elseif annotation in unverified
            "checking calls of widened body: Corset cannot check each one"
        else
            nothing
        end
        # Fix applies to every method of definition: first blocker of any decides.
        for site in report.sites
            isnothing(blocker) || break
            blocker = fix_blocker(
                site.method, site.edit, built.edits, package.probed, cache, package.world
            )
        end
        isnothing(blocker) || (blockers[annotation] = blocker)
    end
    return blockers
end

"""
Choice of widenings in `package` with `frozen` fixes (`Choice`), `Reports` built from it, and blocker of each manual
fix.
"""
function fix_round(
    facts::FactSet,
    package::PackageFacts,
    plan::Plan,
    cache::Facts.GapCache,
    frozen::AbstractDict{SyntaxNode,@NamedTuple{index::Int64,blocker::String}},
    memos::TextMemos,
)::@NamedTuple{chosen::Choice, built::Reports, blockers::IdDict{SyntaxNode,String}}
    chosen = choose_widenings!(cache, plan.slots, plan.order, plan.options, frozen)
    built = fix_reports(facts, plan, chosen.choice, memos)
    return (
        chosen=chosen,
        built=built,
        blockers=report_blockers(built, chosen.unverified, frozen, package, cache),
    )
end

"""
Callee annotations whose fixes each annotation of `plan` needs, directly or through other callee (`chosen.credits`):
annotation with slot in credited method that plans edit. `frozen` annotations plan none.
"""
function needed_fixes(
    plan::NamedTuple{
        (:pending, :options, :checked, :slots, :order),
        <:Tuple{
            AbstractVector{<:Pending},
            AbstractDict{<:JS.TreeNode{<:JS.AbstractSyntaxData},<:AbstractVector{Any}},
            AbstractVector{Method},
            AbstractDict{Method,<:AbstractVector{<:Slot}},
            AbstractVector{Method},
        },
    },
    chosen::AbstractChoice,
    frozen::AbstractFrozen,
)::IdDict{SyntaxNode,Vector{SyntaxNode}}
    direct = IdDict{SyntaxNode,Base.IdSet{SyntaxNode}}()
    for method in plan.order,
        slot in plan.slots[method],
        callee in get(chosen.credits, method, Base.IdSet{Method}()),
        other in plan.slots[callee]

        planned =
            !haskey(frozen, other.annotation) &&
            chosen.choice[other.annotation] <= length(plan.options[other.annotation])
        planned &&
            other.annotation !== slot.annotation &&
            push!(get!(Base.IdSet{SyntaxNode}, direct, slot.annotation), other.annotation)
    end
    needed = IdDict{SyntaxNode,Vector{SyntaxNode}}()
    for annotation in keys(direct)
        reached, pending = Base.IdSet{SyntaxNode}(), collect(direct[annotation])
        while !isempty(pending)
            other = pop!(pending)
            (other === annotation || other in reached) && continue
            push!(reached, other)
            append!(pending, get(direct, other, Base.IdSet{SyntaxNode}()))
        end
        needed[annotation] = collect(reached)
    end
    return needed
end

"""
Callees whose fixes fix of `annotation` carries (`needed`), with `reports`, by file and byte. Identity sets hold them in
address order; sort gives same output each run.
"""
function carried_fixes(
    annotation::JS.AbstractSyntaxNode,
    needed::IdDict{SyntaxNode,Vector{SyntaxNode}},
    reports::AbstractDict{<:JS.AbstractSyntaxNode,<:Report},
)::Vector{CarriedFix}
    carried = CarriedFix[
        (annotation=callee, report=reports[callee]) for
        callee in get(needed, annotation, SyntaxNode[])
    ]
    return sort!(
        carried;
        by=item ->
            (item.report.file.path, span(item.report.file, item.annotation).first_byte),
    )
end

"""Findings for overspecified argument annotations of package methods on package functions; fast paths pass."""
function findings(facts::FactSet)::Vector{PlainFinding}
    package = facts.package
    plan = fix_plan(package)
    cache, frozen = Facts.GapCache(package.world, package.modules), Frozen()
    memos = TextMemos((IdDict{Module,Set{Base.PkgId}}(), Facts.wide_aliases(facts.files)))
    outcome = fix_round(facts, package, plan, cache, frozen, memos)
    # Fix this rule does not apply keeps no call: choose again until no new one turns up.
    while !all(
        annotation -> haskey(frozen, annotation),
        [collect(keys(outcome.blockers)); collect(outcome.built.others)],
    )
        for (annotation, blocker) in outcome.blockers
            haskey(frozen, annotation) || (
                frozen[annotation] = (
                    index=outcome.chosen.choice[annotation], blocker=blocker
                )
            )
        end
        for annotation in outcome.built.others
            haskey(frozen, annotation) ||
                (frozen[annotation] = (index=outcome.chosen.choice[annotation], blocker=""))
        end
        outcome = fix_round(facts, package, plan, cache, frozen, memos)
    end
    reports, needed = outcome.built.reports, needed_fixes(plan, outcome.chosen, frozen)
    return PlainFinding[
        overspecified_finding(
            reports[annotation],
            annotation,
            get(outcome.blockers, annotation, nothing),
            carried_fixes(annotation, needed, reports),
        ) for annotation in outcome.built.order
    ]
end

const ENTRY = RuleEntry(NAME, Group.composability, [15], Stage.package, findings)

end
