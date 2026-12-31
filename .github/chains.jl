# Chain from inserted method to each native Corset instance it invalidates, first Corset instance of chain marked.
using Corset: Corset
using SnoopCompileCore: @snoop_invalidations
invalidations = @snoop_invalidations include(ARGS[1])
corset(entry)::Bool = entry isa Core.MethodInstance && entry.def isa Method && Base.moduleroot(entry.def.module) === Corset
native(entry)::Bool = entry isa Core.MethodInstance && isdefined(entry, :cache)
text(entry)::String = first(replace(string(entry), "MethodInstance for " => ""), 260)
function report(log::Vector{Any})::Nothing
    seen, path = Base.IdSet{Any}(), Dict{Int,Any}()
    waiting = Any[]
    index = 1
    while index <= length(log)
        entry = log[index]
        following = index < length(log) ? log[index + 1] : nothing
        if entry isa Core.MethodInstance && following isa Integer
            depth = Int(following)
            path[depth] = entry
            foreach(level -> delete!(path, level), filter(>(depth), collect(keys(path))))
            if corset(entry) && native(entry) && !(entry in seen)
                push!(seen, entry)
                push!(waiting, (chain=[path[level] for level in sort!(collect(keys(path)))], root=Ref{Any}(nothing)))
            end
            index += 2
        elseif entry isa Core.MethodInstance
            for item in waiting
                isnothing(item.root[]) && (item.root[] = entry)
            end
            corset(entry) && native(entry) && !(entry in seen) && (push!(seen, entry); push!(waiting, (chain=Any[], root=Ref{Any}(entry))))
            empty!(path)
            index += 1
        elseif entry isa Method
            for item in waiting
                println("INSERTED ", first(string(entry), 200))
                println("  root ", text(item.root[]))
                first_corset = findfirst(corset, item.chain)
                for (position, link) in enumerate(item.chain)
                    println("  ", position == first_corset ? "* " : "  ", native(link) ? "N " : "- ", text(link))
                end
            end
            empty!(waiting)
            index += 1
        else
            index += 1
        end
    end
    isempty(waiting) || println("NO METHOD for ", length(waiting), " chains")
    println("CHAINS ", length(seen))
    return nothing
end
println("== logmeths"); report(invalidations.logmeths)
println("== logedges: ", length(invalidations.logedges), " entries")
println("kinds after last method: ", unique(typeof.(invalidations.logmeths)))
for entry in invalidations.logedges
    corset(entry) && native(entry) && println("EDGE ", text(entry))
end
println("TRACE DONE")
