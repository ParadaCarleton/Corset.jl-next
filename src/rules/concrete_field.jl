"""
`concrete-field` (F119): struct field has concrete type, so struct converts or rejects every other type there.

## Description
Reports field of package struct whose declared type is concrete: `x::Float64`, `count::Int`, `name::String`,
`items::Vector{T}`. Every concrete type counts.
Field passes when its type is type parameter, or concrete type that no wider type of same shape replaces: `Symbol`,
`Nothing`, `Module`, `Some{Symbol}`, `Bool`, enum, and type with one value: `Type{Float64}`, `typeof(sin)`.
`Union` and `Tuple` report when member is concrete and none is abstract: `Union{Nothing, Float64}`.
Abstract or missing field type goes to `vague-field`.
Struct under own-line `# corset: private` comment passes: package code alone builds it.
Comment above `module` covers every struct inside.

## Rationale
Concrete field stores one type. Constructor converts other values to it or throws: `Float32` widens, `Dual` throws.
Type parameter keeps each value as given, and each instance still stores concrete type, so code stays as fast.

## Example
```julia
struct Model
    weights::Vector{Float64}
end
```

## Alternative
```julia
struct Model{W <: AbstractVector{<:Number}}
    weights::W
end
```

## Limitations
Rule reads `struct` forms that package code loads; struct from macro without `struct` form passes.
Fix is `breaking`: one fix per struct adds parameter for each field that `concrete-field` or `vague-field` reports.
Both rules give same fix, so one `corset fix` pass applies it whole. Constructor then keeps argument type (`Model(1)`
stores `Int`), and code that names `Model{...}` breaks.
Package that depends on ConcreteStructs.jl gets `@concrete` fix: `weights <: AbstractVector{<:Number}`, untyped field
as is. Struct with `const` field, struct inside macro call, or parameter that only field bound holds gets explicit
parameters: `@concrete` drops `const` fields from its constructor and makes such parameter required.
Fix is manual for struct with inner constructor, or macro call in body that can write one: `new` calls need new
parameters. Bound that module cannot name makes fix manual too.
Bound in fix is topmost abstract supertype of each concrete type below `Any`: `Vector{Float64}` gives
`AbstractVector{<:Number}`.
Code that needs narrower bound, as `Real` for `<`, must narrow it.
"""
module ConcreteField

using ...Facts

const NAME = Symbol("concrete-field")

"""Findings for package struct fields with concrete declared type."""
function findings(facts::FactSet)::Vector{Finding}
    package = facts.package
    isnothing(package) && return Finding[]
    # One fix per struct covers its fields; each field finding carries it.
    fixes = struct_fixes(package.fields, concrete_structs(facts.project))
    return Finding[
        finding(
            NAME, issue.site.file, issue.node; kind = :concrete, confidence = Confidence.definite,
            message = "field `$(issue.field)` of `$(source(issue.site.file, definition_name(issue.site.node)))` has concrete type `$(written_type(issue))`",
            label = "stores only this type", why = "constructor converts or rejects other values; type parameter keeps each value as given, still concrete",
            fix = fixes[issue.site.node],
        ) for issue in package.fields if isa_variant(issue.problem, FieldProblem.Concrete)
    ]
end

const ENTRY = RuleEntry(NAME, Group.composability, [119], Stage.package, findings)

end
