# Inferred type of constructor calls whose struct shows no concrete type.
using Corset
const CC = Core.Compiler
function show_calls(f, types, names)
    for (code, returned) in code_typed(f, types; optimize=false)
        println("== ", f, " ", first(string(types), 200), " returns ", first(string(returned), 300))
        for (i, s) in enumerate(code.code)
            text = string(s)
            any(n -> occursin(n, text), names) || continue
            println("  ", i, " ", first(text, 160), " :: ", first(string(code.ssavaluetypes[i]), 400))
        end
    end
end
function main()
    H = Corset.HardArrays
    println(methods(H.Construction)); println(methods(H.Change)); println(methods(Corset.Widening.Change))
    vector = Vector{CC.VarState}
    show_calls(H.constructions, Tuple{Core.CodeInfo,vector,Vector{Int}}, ["Construction"])
    for name in names(H; all=true), method in (isdefined(H, name) && getglobal(H, name) isa Function ? methods(getglobal(H, name)) : ())
        parentmodule(method) === H && show_calls(getglobal(H, name), Tuple{Base.unwrap_unionall(method.sig).parameters[2:end]...}, ["Construction(", "Change(", "constructions("])
    end
    println("RETURN ", Base.return_types(H.Construction, Tuple{Int,Any,Int,Type}), Base.return_types(H.Construction, Tuple{Int,Any,Int,Any}), Base.return_types(H.Construction, Tuple{Int,Any,Int,Type{<:Array}}))
    W = Corset.Widening
    O = W.Origin{Int,Int,Int}
    println("RETURN ", Base.return_types(W.Change, Tuple{O,Corset.Facts.Exit.T,Int,Type,Type}), Base.return_types(W.Change, Tuple{W.Origin,Corset.Facts.Exit.T,Int,Any,Any}))
    println("WHY DONE")
end
Base.invokelatest(main)
