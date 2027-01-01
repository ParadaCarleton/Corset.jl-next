"""
`concrete-field` (F119): struct field has concrete type, so struct converts or rejects every other type there.

## Description
Reports field of package struct whose declared type is concrete: `x::Float64`, `count::Int`, `name::String`,
`items::Vector{T}`. Every concrete type counts.
Field passes when its type is type parameter, or concrete type that no wider type of same shape replaces: `Symbol`,
`Nothing`, `Module`, `Some{Symbol}`, `Bool`, enum, and type with one value: `Type{Float64}`, `typeof(sin)`.
`Union` and `Tuple` report when member is concrete and none is abstract: `Union{Nothing, Float64}`.
Abstract or missing field type goes to `vague-field`.
Private struct reports too: public function can pass caller value into it (`GPUArray` into internal `Array` field).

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
struct Model{W <: AbstractVector{<:Real}}
    weights::W
end
```

## Limitations
Rule reads `struct` forms that package code loads; struct from macro without `struct` form passes.
Fix is `breaking`: one fix per struct adds parameter for each field that `concrete-field` or `vague-field` reports.
Optional field keeps `Nothing` outside its parameter: `fallback::Union{Nothing, Float64}` becomes
`fallback::Union{Nothing, F}`, so struct has one type with and without value. Fix adds constructor that takes `F` from
value, or `Float64` for `nothing`. Parameter holds `Nothing` too (`F <: Union{Nothing, Real}`) when struct has other
parameters, value type is abstract, union or grown struct, or code shares line where constructor goes.
`DataType` field gets `::Type` instead: parameter would compile constructor once per type value.
Both rules give same fix, so one `corset fix` pass applies it whole. Constructor then keeps argument type (`Model(1)`
stores `Int`), and code that names `Model{...}` breaks. Call that relied on conversion fails: `Model(Any[])` for
`Vector{Float64}` field. Pass declared type: `Float64[x for x in xs]`, since empty comprehension can be `Vector{Any}`.
Fix repairs package code that names struct it grows, since struct name then stands for `UnionAll`. Struct whose
field names grown struct (`leaf::Leaf`) gets parameter for that field too, in turn. Argument annotation, `where` bound
and struct header bound open invariant parameters that name grown struct: `Vector{Leaf}` becomes `Vector{<:Leaf}`.
Overlapping fixes can drop repairs. Result annotations and typed locals keep old types when method lookup finds
`convert` for grown values. That conversion can still throw. Corset opens other annotations and type assertions
with resolvable type names. Locally bound type names in assertions prevent repair. Macro arguments and quoted code
stay. `isa` checks keep old types and can miss grown instances. Alias repair opens `const Runs = Vector{Run}` to `Vector{<:Run}`.
Public alias or alias with visible construction gains method for old type.
Computed lookup of private alias can hide construction and leave it without this method.
Alias without this method cannot convert value outside opened type: `f()::Runs = []` throws.
Fix is manual when aliases would need two such methods of one signature: `Vector{Vector{Run}}` and
`Vector{Vector{<:Run}}`.
Opted-out holders keep declared field types. Their constructors can copy vectors. Later writes to original vectors
then miss those holders.
Package that depends on ConcreteStructs.jl gets `@concrete` fix: `weights <: AbstractVector{<:Real}`, untyped field
as is. Struct inside other macro call (`@kwdef`) gets explicit parameters. ConcreteStructs.jl 0.2.8 drops `const`
fields from its constructor (SciML/ConcreteStructs.jl#14) and requires parameter that only field bound holds (#18).
Fix is manual for struct with inner constructor, or macro call in body that can write one: `new` calls need new
parameters. Unresolvable bounds and writes to mutable fields can also require manual fixes.
Mutable field parameters take their type from first value. For example, `Reaches(nothing)` can make `r.users = Dict()` fail.
Write with run-time field name, as `setfield!(x, name, value)`, counts as write of every field.
Bound in fix is topmost abstract supertype of each concrete type below `Any`, except numbers: integer gives `Integer`,
other real number `Real`. `Vector{Float64}` gives `AbstractVector{<:Real}`.
"""
module ConcreteField

using ...Facts

const NAME = Symbol("concrete-field")

"""Findings for package struct fields with concrete declared type."""
function findings(facts::FactSet)::Vector{PlainFinding}
    package = facts.package
    # One fix per struct covers its fields; each field finding carries it.
    fixes = struct_fixes(package, facts.files, concrete_structs(facts.project))
    return PlainFinding[
        finding(
            NAME,
            issue.site.file,
            issue.node;
            kind=:concrete,
            confidence=Confidence.definite,
            message="field `$(issue.field)` of `$(source(issue.site.file, definition_name(issue.site.node)))` has concrete type `$(written_type(issue))`",
            label="stores only this type",
            why="constructor converts or rejects other values; type parameter keeps each value as given, still concrete",
            fix=fixes[issue.site.node],
        ) for issue in package.fields if isa_variant(issue.problem, FieldProblem.Concrete)
    ]
end

const ENTRY = RuleEntry(NAME, Group.composability, [119], Stage.package, findings)

end
