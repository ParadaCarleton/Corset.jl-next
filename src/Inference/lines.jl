# Line tables of compiler debug info, in shape TypedSyntax.jl reads.

# Coverage run is Julia 1.13 only and never reaches this Julia 1.14 code: markers keep it out of line count.
# COV_EXCL_START
"""
Line of statement `index` in `info`, as TypedSyntax.jl reads line of unoptimized code: chain of line tables down to
last one, edges ignored; `0` where statement changes no line. Last table of Julia 1.14 lowering holds byte spans, not
lines (`String`), and compiler gives line of its entry (`jl_cdi_firstxy`).
"""
function statement_line(info::Core.DebugInfo, index::Integer)::Int32
    position = Int(index)
    while true
        entry = CC.getdebugidx(info, position)[1]
        entry <= 0 && return Int32(0)
        next = info.linetable
        isnothing(next) && return entry
        if next isa Core.DebugInfo
            info, position = next, Int(entry)
            continue
        end
        line = @static if isdefined(CC, :source_location)
            ccall(:jl_cdi_firstxy, NTuple{2,Int32}, (Any, Int32), info, position)[1]
        else
            Int32(0)
        end
        return max(line, Int32(0))
    end
end
# COV_EXCL_STOP

"""Whether line table chain of `info` ends in byte table (Julia 1.14 lowering), which TypedSyntax.jl 1.5.5 cannot read."""
byte_table(info::Core.DebugInfo)::Bool =
    info.linetable isa Core.DebugInfo ? byte_table(info.linetable) :
    info.linetable isa String

"""
Debug info of `count` statements for TypedSyntax.jl: `info` itself, unless its chain ends in byte table; then one flat
table with line of each statement (`statement_line`), which is shape Julia 1.13 lowering gave.
"""
function line_table(info::Core.DebugInfo, count::Integer)::Core.DebugInfo
    byte_table(info) || return info
    # COV_EXCL_START
    lines = Int32[part for index in 1:count for part in (statement_line(info, index), 0, 0)]
    packed = ccall(:jl_compress_codelocs, Any, (Int32, Any, Int), 0, lines, count)::String
    return Core.DebugInfo(info.def, nothing, Core.svec(), packed)
    # COV_EXCL_STOP
end
