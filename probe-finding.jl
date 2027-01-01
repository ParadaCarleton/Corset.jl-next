show_case(name, f) = println("CASE ", name, ": ", try repr(f()) catch error "THROWS $(nameof(typeof(error)))" end)

struct Fix{S<:AbstractString}; text::S; end
# Today: type of whole finding depends on fix.
struct Split{S<:AbstractString,F<:Union{Nothing,Fix}}; message::S; fix::F; end
# Optional field: union sits in field.
struct Inside{S<:AbstractString,F<:Fix}; message::S; fix::Union{Nothing,F}; end
# Same with parameter that names union.
Sole(message, fix) = Split{String,Union{Nothing,Fix{String}}}(message, fix)

fixes = Union{Nothing,Fix{String}}[nothing, Fix("x")]
show_case("split mixed comprehension", () -> typeof([Split("a", fix) for fix in fixes]))
show_case("inside with fix", () -> typeof(Inside("a", Fix("x"))))
show_case("inside without fix", () -> typeof(Inside("a", nothing)))
Inside(message::AbstractString, ::Nothing) = Inside{typeof(message),Fix{String}}(message, nothing)
show_case("inside without fix, default", () -> typeof(Inside("a", nothing)))
show_case("inside mixed comprehension", () -> typeof([Inside("a", fix) for fix in fixes]))
show_case("inside empty comprehension", () -> typeof([Inside("a", fix) for fix in empty(fixes)]))
show_case("sole mixed comprehension", () -> typeof([Sole("a", fix) for fix in fixes]))
const Either = Union{Split{String,Nothing},Split{String,Fix{String}}}
show_case("union list concrete eltype", () -> isconcretetype(Either))
fix_text(finding) = (fix = finding.fix; isnothing(fix) ? 0 : ncodeunits(fix.text))
total(list) = sum(fix_text, list; init=0)
for (name, list) in (
    "abstract list" => Split[Split("a", nothing), Split("a", Fix("x"))],
    "union list" => Either[Split("a", nothing), Split("a", Fix("x"))],
    "optional field list" => [Inside("a", nothing), Inside("a", Fix("x"))],
)
    total(list); total(list)
    println("CASE read ", name, ": ", Base.promote_op(first, typeof(list)), " | result ", Base.promote_op(total, typeof(list)), " | bytes ", @allocated(total(list)))
end

