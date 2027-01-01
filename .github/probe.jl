const CC = Core.Compiler
module Cases
take(x, v::Vector{UInt8}) = v
gen(v::Vector{UInt8}, xs) = Tuple(take(x, v) for x in xs)
arrow(v::Vector{UInt8}, xs) = map(x -> take(x, v), xs)
static(v::Vector{T}, xs) where {T} = map(x -> convert(T, take(x, v)[1]), xs)
number(n::Int, xs) = map(x -> x + n, xs)
typed(::Type{T}, xs) where {T} = map(x -> T(x), xs)
held(t::DataType, xs) = map(x -> t(x), xs)
function boxed(v::Vector{UInt8}, xs)
    v = copy(v)
    v = v
    map(x -> take(x, v), xs)
end
named(v::Vector{UInt8}, xs) = (inner(x; k = 1) = take(x, v); map(inner, xs))
end
function show_frame(f, types)
    method = only(methods(f))
    world = Base.get_world_counter()
    mi = CC.specialize_method(method, method.sig isa UnionAll ? method.sig : method.sig, Core.svec((v = []; b = method.sig; while b isa UnionAll; push!(v, b.var); b = b.body; end; v)...))
    sig = Tuple{typeof(f), types...}
    result = CC.InferenceResult(mi, CC.most_general_argtypes(method, sig), nothing)
    interp = CC.NativeInterpreter(world)
    frame = CC.InferenceState(result, :no, interp)
    CC.typeinf(interp, frame)
    println("== ", f, " ", types)
    for (i, s) in enumerate(frame.src.code)
        t = frame.ssavaluetypes[i]
        mark = s isa Expr && s.head === :new ? "NEW " : "    "
        println(mark, i, " ", s, "  ::  ", typeof(t), " ", t isa Core.PartialStruct ? (t.typ, t.fields) : t)
        if s isa Expr && s.head === :new
            w = CC.widenconst(t)
            println("      widened ", w)
            ms = Base._methods_by_ftype(Tuple{w, Vararg{Any}}, -1, world)
            for m in ms
                println("      method ", m.method.sig, " spec ", m.spec_types)
                println("      fields ", fieldtypes(Base.unwrap_unionall(w)))
            end
        end
    end
end
show_frame(Cases.gen, (Vector{UInt8}, Any))
show_frame(Cases.gen, (AbstractVector{UInt8}, Any))
show_frame(Cases.arrow, (AbstractVector{<:Integer}, Any))
show_frame(Cases.static, (AbstractVector{<:Integer}, Any))
show_frame(Cases.number, (Integer, Any))
show_frame(Cases.typed, (Type{<:Integer}, Any))
show_frame(Cases.held, (DataType, Any))
show_frame(Cases.boxed, (AbstractVector{<:Integer}, Any))
show_frame(Cases.named, (AbstractVector{<:Integer}, Any))
