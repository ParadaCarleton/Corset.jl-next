include("invalidated.jl")
report("Moshi, fresh session", invalidated(() -> Core.eval(Main, :(using Moshi: Moshi))))
report("ErrorTypes after Moshi", invalidated(() -> Core.eval(Main, :(using ErrorTypes: ErrorTypes))))
using ConcreteStructs: @concrete
using ErrorTypes: Option, some, none, @unwrap_or, is_error
using Moshi.Data: @data
using Moshi.Match: @match
@concrete struct Fix
    text <: AbstractString
end
@concrete struct Found
    message <: AbstractString
    fix <: Option{<:Fix}
end
Found(message::AbstractString, fix::Fix) = Found(message, some(fix))
@data Maybe{T} begin
    Given(T)
    Missing()
end
@concrete struct Matched
    message <: AbstractString
    fix <: Maybe.Type{<:Fix}
end
const PLAIN = Fix{String}
list = [Found("a", Fix("x")), Found("b", none(PLAIN))]
println("CASE ErrorTypes list ", typeof(list), " concrete ", isconcretetype(eltype(list)))
matched = [Matched("a", Maybe.Given{PLAIN}(Fix("x"))), Matched("b", Maybe.Missing{PLAIN}())]
println("CASE Moshi list ", typeof(matched), " concrete ", isconcretetype(eltype(matched)))
function size_of(found::Found)::Int
    fix = @unwrap_or found.fix return 0
    return ncodeunits(fix.text)
end
size_of(found::Matched)::Int = @match found.fix begin
    Maybe.Given(fix) => ncodeunits(fix.text)
    Maybe.Missing() => 0
end
total(items) = sum(size_of, items; init=0)
for (name, items) in ("ErrorTypes" => list, "Moshi" => matched)
    total(items); total(items)
    code = only(code_typed(size_of, (eltype(items),)))
    dynamic = count(x -> Meta.isexpr(x, :call) && x.args[1] isa GlobalRef && !(getglobal(x.args[1].mod, x.args[1].name) isa Union{Core.Builtin,Core.IntrinsicFunction}), first(code).code)
    println("CASE ", name, " total ", total(items), " infers ", Base.promote_op(total, typeof(items)), " bytes ", @allocated(total(items)), " dynamic calls ", dynamic, " summary size ", Base.summarysize(items))
end
println("CASE equal ", some(1) == some(1), " ", none(Int) == none(Int))
