"""
`vague-field` (F18): struct field has abstract or no declared type, so each read of it has unknown type.

## Description
Reports field of package struct whose declared type is abstract or missing: `x`, `x::Real`,
`values::AbstractVector{Float64}`, `f::Function`, `Union{Nothing, Real}`.
Field passes when its type is type parameter, `Any` written out (author opted out), or `Type`, `Type{<:X}` or
`Type{X}`: parameter for type value makes one struct type per value, and containers of struct abstract.
Concrete field type goes to `concrete-field`.

## Rationale
Julia compiles code for concrete types. Read of abstract field returns value whose type code learns only at run time,
so each use dispatches dynamically and allocates. Type parameter keeps field concrete in each instance.

## Example
```julia
struct Model
    rate::Real
    callback
end
```

## Alternative
```julia
struct Model{R <: Real, C}
    rate::R
    callback::C
end
```

## Limitations
Rule reads `struct` forms that package code loads; struct from macro without `struct` form passes.
Fix is `breaking`: one fix per struct adds parameter for each field that `concrete-field` or `vague-field` reports.
Both rules give same fix, so one `corset fix` pass applies it whole. Constructor then keeps argument type (`Model(1)`
stores `Int`), and code that names `Model{...}` breaks. Call that relied on conversion fails: `Model(Any[])` for
`Vector{Float64}` field. Pass declared type: `Float64[x for x in xs]`, since empty comprehension can be `Vector{Any}`.
Fix is manual for struct with inner constructor, or macro call in body that can write one: `new` calls need new
parameters. Unresolvable bounds and writes to mutable fields can also require manual fixes.
Mutable field parameters take their type from first value. For example, `Reaches(nothing)` can make `r.users = Dict()` fail.
Write with run-time field name, as `setfield!(x, name, value)`, counts as write of every field.
Fix repairs package code that names struct it grows, since struct name then stands for `UnionAll`. Struct whose
field names grown struct (`leaf::Leaf`) gets parameter for that field too, in turn. Argument annotation, `where` bound
and struct header bound open invariant parameters that name grown struct: `Vector{Leaf}` becomes `Vector{<:Leaf}`.
Overlapping fixes can drop repairs. Result annotations and typed locals keep old types when method lookup finds
`convert` for grown values. That conversion can still throw. Corset opens other annotations and type assertions
with resolvable type names. Locally bound type names in assertions prevent repair. Macro arguments and quoted code
stay. `isa` checks keep old types and can miss grown instances. Alias repair opens `const Runs = Vector{Run}` to `Vector{<:Run}`.
Opened alias gains method for old type: `Runs()` and `convert(Runs, Any[])` keep their values.
Fix is manual when aliases would need two such methods of one signature: `Vector{Vector{Run}}` and
`Vector{Vector{<:Run}}`.
Opted-out holders keep declared field types. Their constructors can copy vectors. Later writes to original vectors
then miss those holders.
"""
module VagueField

using ...Facts

const NAME = Symbol("vague-field")

"""Findings for package struct fields with abstract or missing declared type."""
function findings(facts::FactSet)::Vector{PlainFinding}
    package = facts.package
    # One fix per struct covers its fields; each field finding carries it.
    fixes = struct_fixes(package, facts.files, concrete_structs(facts.project))
    return PlainFinding[
        finding(
            NAME,
            issue.site.file,
            issue.node;
            kind=:vague,
            confidence=Confidence.definite,
            message="field `$(issue.field)` of `$(source(issue.site.file, definition_name(issue.site.node)))` has " *
                    (
                issue.annotated ? "abstract type `$(written_type(issue))`" : "no type"
            ),
            label="reads of field have unknown type",
            why="each read dispatches at run time; type parameter keeps field concrete per instance",
            fix=fixes[issue.site.node],
        ) for issue in package.fields if isa_variant(issue.problem, FieldProblem.Vague)
    ]
end

const ENTRY = RuleEntry(NAME, Group.performance, [18], Stage.package, findings)

end
