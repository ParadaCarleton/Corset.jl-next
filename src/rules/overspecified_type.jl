"""
`overspecified-type` (F15): argument annotation names concrete type where abstract type of same shape fits.

## Description
Reports argument annotation of package function or constructor of package type, private included, when it holds
concrete type anywhere inside: `Float64`, `Int`, `String`, `Vector`, `Dict{Symbol, Int}`. Every concrete type
counts. Fix widens each one to topmost abstract supertype below `Any`, and each changed parameter of invariant type to
`<:` parameter: `Vector{Float64}` becomes `AbstractVector{<:Number}`, `Union{Int32, Int64}` becomes `Number`.
Concrete type passes when no wider type of same shape replaces it: `Symbol`, `Nothing`, `Some{Symbol}`, and type with
one value: `Type{Float64}`, `Val{3}`, `typeof(sum)`. `Bool` and enums pass.
Private method counts: public `f(x) = _f(x)` with `_f(x::Vector)` rejects every other vector.
Method passes when other method of same function covers its signature: it is fast path beside generic method.
Fix is `likely` when method as fix widens it and each other method of function, before and after own fix, are disjoint
or nested.
Otherwise fix is manual: Julia could find call ambiguous, or drop method with same widened signature.
Body can read property of argument (`node.parent`), directly or through closure or package callee.
Each value of fixed type keeps that read: inference finds that read cannot throw.
`getfield` read needs stored field, so package `getproperty` method does not keep it.
Fix is widest type of same shape that keeps reads, else same type names with widened parameters (`TreeNode{<:AbstractData}`).
Argument passes when neither keeps reads (`circle.radius` of `circle::Circle`).
Fix is manual for function or callable object package code tests for methods: passes to `applicable`, `hasmethod`,
`which` or `methods`, or calls in `try` whose handler can swallow `MethodError`, directly or through package method.
Widening changes what that code does.
Argument that body resizes (`push!`, `d[k] = v`) widens too: view or range there throws `MethodError`, as in Base
`append!(a::AbstractVector, items)`. Argument stored into struct field, or converted (`convert`, result annotation),
passes when its widened type does not fit target type: conversion copies it, and `Union` target converts no member.
Number target converts by value. Uses count through local, `for` loop, closure
capture, keyword call and package callee whose parameter type can take argument (`PackageFacts.uses`).

## Rationale
Julia compiles method for each concrete argument type, so wider annotation runs as fast.
Narrow annotation only rejects callers: `Float32`, `Rational`, ForwardDiff `Dual`, views, ranges, GPU arrays.

## Example
```julia
scale(values::Vector{Float64}, factor::Float64)::Vector{Float64} = values .* factor
```

## Alternative
```julia
scale(values::AbstractVector{<:Number}, factor::Number)::AbstractVector{<:Number} = values .* factor
```

## Limitations
Rule reads argument annotations; result types and `where` bounds pass.
Methods on other modules' functions and constructors of other modules' types pass: their owner sets signature.
Fix stays `likely` when package code tests for methods in closure, keyword body or generated code, through keyword
or splatted argument, or by `try` around caller: rule follows positional arguments and calls directly inside `try` only.
Bound of fix is widest abstract type of same shape: code that needs `Real` for `<` must narrow it.
Rule reads type of keyword annotation from its text: name that is not constant, or call, leaves it unknown and unreported.
Rule sees uses of positional arguments only: store of keyword argument into struct field gets fix.
Fix widens written container and its element type: caller with view, range, static array or narrower element type
gets run-time error at write.
Fix is manual when module cannot name widened type: `baremodule` without `Base`.
Alias of `Vararg` (`const Pair = Vararg{Float64, 2}`) passes: fix has no element type to replace.
Fix is manual when last annotation names global that is not constant: it can hold `Vararg`.
"""
module OverspecifiedType

using JuliaSyntax: JuliaSyntax
using ...Facts

const NAME = Symbol("overspecified-type")

"""Type variables of method signature `signature` by name."""
function method_variables(signature::Type)::Dict{Symbol, TypeVar}
    variables = Dict{Symbol, TypeVar}()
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
struct ArgumentEdit
    positions::UnitRange{Int}
    type::Any
end

"""Signature `signature` with each of `edits` applied."""
function edited(signature::Type, edits::AbstractVector{ArgumentEdit})::Type
    parameters = Any[tuple_parameters(signature)...]
    for edit in edits, position in edit.positions
        parameters[position + 1] = edit.type
    end
    return Base.rewrap_unionall(Tuple{parameters...}, signature)
end

"""Every subset of `edits`, empty and full included."""
function subsets(edits::AbstractVector{ArgumentEdit})::Vector{Vector{ArgumentEdit}}
    chosen = [ArgumentEdit[]]
    # Each edit doubles subsets: those without it, and same ones with it.
    for edit in edits
        append!(chosen, [ArgumentEdit[subset; edit] for subset in chosen])
    end
    return chosen
end

"""Most fixes of two methods whose combinations rule checks: 2^10 signature pairs."""
const COMBINATION_LIMIT = 10

"""
Whether `edit` of `method` keeps dispatch beside each other method of its function, under every combination of other
fixes of both (`edits`; method without entry has none): signatures stay disjoint or nested, so no call becomes ambiguous
and no method replaces other. Other method whose fixes are unknown (`nothing`) fails; `nothing` past `COMBINATION_LIMIT`.
Other methods come from package `world`.
"""
function dispatch_safe(method::Method, edit::ArgumentEdit, edits::IdDict{Method, <:Union{Nothing, AbstractVector{ArgumentEdit}}}, world::UInt)::Union{Nothing, Bool}
    own = ArgumentEdit[other for other in something(edits[method]) if other.positions != edit.positions]
    callee = tuple_parameters(method.sig)[1]
    for sibling in matching_methods(Base.rewrap_unionall(Tuple{callee, Vararg{Any}}, method.sig), world)
        sibling === method && continue
        theirs = get(edits, sibling, ArgumentEdit[])
        isnothing(theirs) && return false
        length(own) + length(theirs) > COMBINATION_LIMIT && return nothing
        for mine in subsets(own), others in subsets(theirs)
            wide, other = edited(method.sig, ArgumentEdit[edit; mine]), edited(sibling.sig, others)
            typeintersect(wide, other) === Union{} || nested(wide, other) || nested(other, wide) || return false
        end
    end
    return true
end

"""
Name nodes inside annotation `node` of `file` that resolve in `mod` to type `widened_type` changes; `Type{X}` and `Val{X}`
parameters skipped, and `Union` head, which names no type of argument.
"""
function specific_parts(mod::Module, file::SyntaxFile, node::SyntaxNode)::Vector{SyntaxNode}
    type = resolve_type(mod, file, node)
    !isnothing(type) && return widened_type(type) == type ? SyntaxNode[] : [node]
    kind_name(node) == "." && return SyntaxNode[]
    children = children_of(node)
    if kind_name(node) == "curly"
        head = resolve_type(mod, file, children[1])
        head in (Type, Val) && return SyntaxNode[]
        head === Union && (children = children[2:end])
    end
    return reduce(vcat, (specific_parts(mod, file, child) for child in children); init = SyntaxNode[])
end

"""Whether curly annotation `node` of `file` has head that names no `Vararg` in `mod`: annotation cannot hold `Vararg`."""
function fixed_head(mod::Module, file::SyntaxFile, node::SyntaxNode, variables::AbstractDict{Symbol, TypeVar})::Bool
    kind_name(node) == "curly" || return false
    head = annotation_value(mod, Meta.parse(source(file, children_of(node)[1]); raise = false), variables)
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
    return wide_body isa DataType && declared_body isa DataType && wide_body.name === declared_body.name
end

"""Whether `method` belongs to function, type or callable object package code tests for methods (`probed`)."""
function probed_callee(method::Method, probed::Facts.Probes)::Bool
    callee = Base.rewrap_unionall(tuple_parameters(method.sig)[1], method.sig)
    # Loops, since closure over type value compiles once per type.
    for tested in probed.values
        tested isa callee && return true
    end
    for call in probed.calls
        call.callee isa callee && return true
    end
    return false
end

"""
What to do before fix `edit` of `method`; `nothing` when fix is safe. Fix of keyword, or of position method lacks, is
`nothing` edit: signature stays. `edits` holds fixes of each package method, `nothing` when rule cannot build them;
package code tests functions of `probed` for methods. Dispatch reads package `world`.
"""
function fix_blocker(method::Method, edit::Union{Nothing, ArgumentEdit}, edits::IdDict{Method, <:Union{Nothing, AbstractVector{ArgumentEdit}}}, probed::Facts.Probes, world::UInt)::Union{Nothing, String}
    isnothing(edits[method]) && return "checking other methods of function: Corset cannot build widened signature"
    safe = isnothing(edit) || dispatch_safe(method, edit, edits, world)
    isnothing(safe) && return "checking other methods of function: too many fixes to check each combination"
    safe || return "other methods change: widened method overlaps them"
    probed_callee(method, probed) && return "checking `applicable` calls and `MethodError` catches: widening changes what they do"
    return nothing
end

"""Uses of argument without need."""
const NO_USES = Dict{Int, ArgumentUse}()

"""
Whether argument at `position` over `methods` of one definition with `count` positional arguments goes into struct field
or conversion its widened type does not fit (`PackageFacts.uses`); number target converts by value, so it fits. Keyword body has more
arguments than source, at other positions: it passes.
"""
function narrow_store(uses::AbstractDict{Method, <:AbstractDict{<:Integer, ArgumentUse}}, methods::AbstractVector{Method}, position::Integer, count::Integer)::Bool
    for method in methods
        position <= method.nargs - 1 <= count || continue
        use = get(get(uses, method, NO_USES), position, nothing)
        isnothing(use) && continue
        wide = widened_type(Facts.argument_type(method, position))
        any(field -> !(wide <: field || field <: Number), use.stored) && return true
    end
    return false
end

"""Names body reads from argument: properties (`x.name`) and stored fields (`getfield`)."""
const Reads = @NamedTuple{properties::Vector{Symbol}, fields::Vector{Facts.FieldName}}

"""Reads of argument at `position` over `methods` of one definition with `count` positional arguments."""
function argument_reads(uses::IdDict{Method, <:AbstractDict{<:Integer, ArgumentUse}}, methods::AbstractVector{Method}, position::Integer, count::Integer)::Reads
    found = (properties = Symbol[], fields = Facts.FieldName[])
    for method in methods
        position <= method.nargs - 1 <= count || continue
        use = get(get(uses, method, NO_USES), position, nothing)
        isnothing(use) && continue
        union!(found.properties, use.properties)
        union!(found.fields, use.fields)
    end
    return found
end

"""Whether each value of `wide` keeps every name of `read` that body reads, in `world` (`Facts.property_kept`)."""
function reads_kept(@nospecialize(declared::Type), @nospecialize(wide::Type), read::Reads, world::UInt)::Bool
    # Loops: closure over type value compiles once per type.
    for name in read.properties
        Facts.property_kept(Facts.property_read, declared, wide, name, world) || return false
    end
    for name in read.fields
        Facts.property_kept(Facts.field_read, declared, wide, name, world) || return false
    end
    return true
end

"""
Widened `declared` that keeps each name body reads (`read`, in `world`): widest type of same shape, else same type
names with widened parameters, else `declared` itself.
"""
function kept_widening(@nospecialize(declared::Any), read::Reads, world::UInt)::Any
    wide = widened_type(declared)
    (wide == declared || reads_kept(declared, wide, read, world)) && return wide
    named = widened_type(declared; keep_name = true)
    return reads_kept(declared, named, read, world) ? named : declared
end

"""Whether wider method in `sites` covers `site`: `site` is fast path beside generic method of same function."""
fast_path(site::MethodSite, sites::AbstractVector{MethodSite})::Bool =
    any(other -> site.method.sig <: other.method.sig && !(other.method.sig <: site.method.sig), sites)

"""Line that binds root module `root` under own name."""
import_line(root::Module)::String = "using $(nameof(root)): $(nameof(root))"

"""
Finding for overspecified `annotation` of `file`, widened to `wider`, with reported parts `found`; fix inserts
`imports` (`import_line`) at module top. Fix is manual with `blocker`, what to do first; else `likely`.
"""
function overspecified_finding(file::SyntaxFile, annotation::SyntaxNode, wider::String, imports::AbstractVector{Module}, found::AbstractVector{SyntaxNode}, blocker::Union{Nothing, String})::Finding
    text = source(file, annotation)
    causes = [Label(span(file, part), "names specific type") for part in found if part !== annotation]
    fix = if !isnothing(blocker)
        manual_fix("replace with `$wider` after $blocker")
    elseif isempty(imports)
        replace_fix(file, annotation, wider, Tier.likely)
    else
        # Fixes in same module insert same line at same byte: fix run applies it once.
        inserted = Edit[something(module_top_insertion(file, span(file, annotation).first_byte, import_line(root))) for root in imports]
        added = join(("`$(import_line(root))`" for root in imports), ", ")
        Fix("replace with `$wider` and add $added", [Edit(span(file, annotation), wider); inserted], Tier.likely)
    end
    return Finding(
        NAME, :overspecified, Confidence.definite, "`$text` rejects callers `$wider` accepts", Label(span(file, annotation), "narrower than code needs"),
        causes, "Julia compiles method for each concrete argument type, so wider annotation runs as fast", fix,
    )
end

"""Overspecified annotation of `file`: widened text, its imports, reported parts, and each method of definition with fix."""
struct Report
    file::SyntaxFile
    wider::String
    imports::Vector{Module}
    reported::Vector{SyntaxNode}
    # Last annotation Corset cannot resolve: it can hold `Vararg`.
    unknown::Bool
    sites::Vector{Tuple{Method, Union{Nothing, ArgumentEdit}}}
end

"""Findings for overspecified argument annotations of package methods on package functions; fast paths pass."""
function findings(facts::FactSet)::Vector{Finding}
    package = facts.package
    isnothing(package) && return Finding[]
    modules = Set(package.modules)
    # Default arguments give one definition several methods; each annotation reports once, with uses of all.
    definitions = IdDict{SyntaxNode, Vector{Method}}()
    for site in package.methods
        # Local narrows `Nothing` away: `get!` with `Nothing` key compiles `convert`, which later packages invalidate.
        node = site.node
        isnothing(node) || push!(get!(Vector{Method}, definitions, node), site.method)
    end
    # Fixes of every method come first: blocker of one method needs fixes of others.
    edits, reports, order = IdDict{Method, Union{Nothing, Vector{ArgumentEdit}}}(), IdDict{SyntaxNode, Report}(), SyntaxNode[]
    # Packages each root module binds by name, built once per root.
    loadable = IdDict{Module, Set{Base.PkgId}}()
    for site in package.methods
        parts = isnothing(site.node) ? nothing : signature(site.node)
        (isnothing(parts) || !owned(site.method, modules) || fast_path(site, package.methods)) && continue
        own, variables, typed = ArgumentEdit[], method_variables(site.method.sig), true
        parameters = tuple_parameters(site.method.sig)
        positional = count(argument -> kind_name(argument) != "parameters", parts.arguments)
        position = 0
        for argument in parts.arguments
            keyword = kind_name(argument) == "parameters"
            keyword || (position += 1)
            (keyword || !narrow_store(package.uses, definitions[site.node], position, positional)) || continue
            for written in argument_annotations(argument)
                # Signature holds exact type; keyword, or position default-argument method lacks, reads annotation text.
                listed = !keyword && position < length(parameters)
                parameter = listed ? parameters[position + 1] : nothing
                splat, open_ended = kind_name(argument) == "...", listed && Base.isvarargtype(parameter)
                whole = annotation_value(site.method.module, Meta.parse(source(site.file, written); raise = false), variables)
                # `nothing` value is unknown annotation: it is no `Vararg`.
                resolved = isnothing(whole) ? nothing : something(whole)
                vararg = Base.isvarargtype(resolved)
                # `Vararg{T, 0}` fills no position of signature: annotation rejects no caller.
                vararg && isdefined(resolved, :N) && resolved.N === 0 && continue
                # `xs::Vararg{T, N}` widens element type `T`; count stays. Alias of `Vararg` has no element span: it passes.
                vararg && !(kind_name(written) == "curly" && length(children_of(written)) >= 2) && continue
                annotation = vararg ? children_of(written)[2] : written
                open_ended && !splat && !vararg && continue
                # Unknown annotation that fills several positions (expanded `Vararg`) passes.
                listed && !vararg && position == positional && length(parameters) - 1 > positional && continue
                # Unknown last annotation can name `Vararg` (`OneFloat = Vararg{Float64, 1}`): fix cannot replace it.
                unknown_last = listed && position == positional && isnothing(whole) && !fixed_head(site.method.module, site.file, written, variables)
                # Signature holds `T...` and `Vararg{T}` as one `Vararg`, and `Vararg{T, N}` as `N` positions.
                positions = listed && vararg && !open_ended ? (position:(length(parameters) - 1)) : (position:position)
                declared = listed ? Some{Any}(Base.unwrapva(parameter)) : annotation_value(site.method.module, Meta.parse(source(site.file, annotation); raise = false), variables)
                (isnothing(declared) || !bound_value(something(declared))) && continue
                read = keyword ? (properties = Symbol[], fields = Facts.FieldName[]) : argument_reads(package.uses, definitions[site.node], position, positional)
                wide = kept_widening(something(declared), read, package.world)
                wide == something(declared) && continue
                # Abstract parameters alone (`AbstractVector{Real}`) that `invariant-parameter` reports each pass here.
                alone = wide == opened_parameters(something(declared)) && annotation === written
                alone && length(invariant_parameters(site.method.module, site.file, written, keys(variables))) == count(abstract_parameter, something(declared).parameters) && continue
                home = Base.moduleroot(site.method.module)
                (wider, imports) = enclosed_naming(wide, site.method.module, get!(() -> loadable_packages(facts.project, home), loadable, home))
                # Fix text must name widened type in module (`const Number = 1`, `baremodule` break it) after its imports.
                roots = Dict{Symbol, Module}(nameof(root) => root for root in imports)
                parsed = annotation_value(site.method.module, imported_names(Meta.parse(wider; raise = false), roots), variables)
                # One-line module has no line for import.
                placed = all(root -> !isnothing(module_top_insertion(site.file, span(site.file, written).first_byte, import_line(root))), imports)
                type = unknown_last || !placed || isnothing(parsed) || something(parsed) != wide ? nothing : something(parsed)
                typed &= !isnothing(type)
                count_kept = open_ended && isdefined(parameter, :N)
                edit = !isnothing(type) && listed ? ArgumentEdit(positions, open_ended ? (count_kept ? Vararg{type, parameter.N} : Vararg{type}) : type) : nothing
                isnothing(edit) || push!(own, edit)
                # Head of fix that keeps type name changes nothing: it names no part to widen.
                kept_head = kind_name(annotation) == "curly" && same_name(wide, something(declared)) ? children_of(annotation)[1] : nothing
                reported = filter(part -> part !== kept_head, specific_parts(site.method.module, site.file, annotation))
                report = get!(() -> (push!(order, annotation); Report(site.file, wider, imports, reported, unknown_last, Tuple{Method, Union{Nothing, ArgumentEdit}}[])), reports, annotation)
                push!(report.sites, (site.method, edit))
            end
        end
        edits[site.method] = typed ? own : nothing
    end
    found = Finding[]
    for annotation in order
        report = reports[annotation]
        text = source(report.file, annotation)
        blocker = report.unknown ? "checking that `$text` holds no `Vararg`; inside `Vararg`, widen element type and keep count" : nothing
        # Fix applies to every method of definition: first blocker of any decides.
        for (method, edit) in report.sites
            isnothing(blocker) || break
            blocker = fix_blocker(method, edit, edits, package.probed, package.world)
        end
        push!(found, overspecified_finding(report.file, annotation, report.wider, report.imports, report.reported, blocker))
    end
    return found
end

const ENTRY = RuleEntry(NAME, Group.composability, [15], Stage.package, findings)

end
