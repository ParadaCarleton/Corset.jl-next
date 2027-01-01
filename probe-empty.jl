show_case(name, f) = println("CASE ", name, ": ", try repr(f()) catch error "THROWS $(nameof(typeof(error)))" end)

struct Fix{S<:AbstractString}; text::S; end
# Today: type of whole finding depends on fix.
struct Split{S<:AbstractString,F<:Union{Nothing,Fix}}; message::S; fix::F; end
# Optional field: union sits in field.
struct Inside{S<:AbstractString,F<:Fix}; message::S; fix::Union{Nothing,F}; end
# Same with parameter that names union.
Sole(message, fix) = Split{String,Union{Nothing,Fix{String}}}(message, fix)

fixes = Union{Nothing,Fix{String}}[nothing, Fix("x")]
Inside(message::AbstractString, ::Nothing) = Inside{typeof(message),Fix{String}}(message, nothing)
thirds(values)::Vector{<:Real} = [value / 3 for value in values if value > 3]
asserted(values)::Vector{<:Real} = [(value / 3)::Real for value in values if value > 3]
closed(values)::Vector{Real} = [value / 3 for value in values if value > 3]
operator(values)::Vector{<:Real} = (T = Base.promote_op(/, eltype(values), Int); T[value / 3 for value in values if value > 3])
nones(values)::Vector{<:Real} = (found = [value / 3 for value in values if value > 3]; if isempty(found) return Union{}[] end; found)
for f in (thirds, asserted, closed, operator, nones), values in ([1, 2], Real[1, 2], [6], Real[6])
    show_case("$f($(typeof(values)) $(Int.(values)))", () -> typeof(f(values)))
end
wrapped(fixes)::Vector{<:Split} = [Split("a", fix) for fix in fixes]
wrapped_asserted(fixes)::Vector{<:Split} = [Split("a", fix)::Split for fix in fixes]
wrapped_inside(fixes)::Vector{<:Inside} = [Inside("a", fix) for fix in fixes]
wrapped_operator(fixes)::Vector{<:Split} = (T = Base.promote_op(fix -> Split("a", fix), eltype(fixes)); T[Split("a", fix) for fix in fixes])
for f in (wrapped, wrapped_asserted, wrapped_inside, wrapped_operator), values in (Fix{String}[], Fix[], fixes[1:0])
    show_case("$f($(typeof(values)) empty)", () -> typeof(f(values)))
end
