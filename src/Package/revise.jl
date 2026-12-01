# Revise records (`CodeTracking.method_info`) and methods of Revise sessions. Revise evaluates only definitions an edit
# changes, so other methods keep lines of older text, and replaced methods stay in method table.

"""
Definitions Revise records for signature of `method`, as (line, expression). Expression is code that ran, with lines of
text then. Empty when Revise holds none: file it never parsed, method it could not place (`missing`), signature it
deleted. Reads table directly: `CodeTracking.whereis` makes Revise parse file and define closures.
"""
function records(method::Method)::Vector{Tuple{LineNumberNode, Expr}}
    found = get(CodeTracking.method_info, CodeTracking.MethodInfoKey(method), nothing)
    return found isa Vector{Tuple{LineNumberNode, Expr}} ? found : Tuple{LineNumberNode, Expr}[]
end

"""Line map entry (`line_map`) for code line whose statements now lie on several lines."""
const SPLIT_LINE = Int32(-1)

"""Type name of `Type{T}`, signature head of constructor."""
const TYPE_NAME = Base.typename(Type)

"""
Name of function type in signature of `method`, or name of `T` for constructor `Type{T}`; `nothing` for type variable or
union. Equal signatures share it.
"""
function function_name(method::Method)::Union{Nothing, Core.TypeName}
    head = Base.unwrap_unionall(first((Base.unwrap_unionall(method.sig)::DataType).parameters))
    head isa DataType || return nothing
    head.name === TYPE_NAME || return head.name
    inner = Base.unwrap_unionall(only(head.parameters))
    return inner isa DataType ? inner.name : nothing
end

"""
`methods` grouped by signature as types compare: same signature text with other type variable names is same signature.
Groups split by argument count and `function_name` first: hash of signature type would compile for each type. Groups
keep order of `methods`.
"""
function signature_groups(methods::AbstractVector{Method})::Vector{Vector{Method}}
    groups = Vector{Method}[]
    # Indices in `groups` of each argument count and function name.
    buckets = Dict{Tuple{Int32, Union{Nothing, Core.TypeName}}, Vector{Int}}()
    for method in methods
        bucket = get!(Vector{Int}, buckets, (method.nargs, function_name(method)))
        index = findfirst(index -> first(groups[index]).sig <: method.sig <: first(groups[index]).sig, bucket)
        if isnothing(index)
            push!(groups, [method])
            push!(bucket, length(groups))
        else
            push!(groups[bucket[index]], method)
        end
    end
    return groups
end

"""Files Revise parsed: it records every definition of file it parses."""
revised_files()::Set{String} =
    Set{String}(string(line.file) for found in values(CodeTracking.method_info) if found isa Vector for (line, _) in found)

"""
Whether expression `current` of current text holds code `ran`: equal apart from line numbers, where interpolation `\$x`
in `current` matches any part of `ran` (`@eval` code). Pushes line pairs (line in `ran` => line in `current`) to `pairs`.
"""
function pair_lines!(pairs::Vector{Pair{Int32, Int32}}, current::Any, ran::Any)::Bool
    if current isa LineNumberNode
        ran isa LineNumberNode || return false
        push!(pairs, Int32(ran.line) => Int32(current.line))
        return true
    end
    Meta.isexpr(current, :$) && return true
    # Same type first: parsed leaf has parser type, so `isequal` compiles for those types alone.
    current isa Expr || return typeof(current) === typeof(ran) && isequal(current, ran)
    (ran isa Expr && ran.head === current.head && length(ran.args) == length(current.args)) || return false
    return all(index -> pair_lines!(pairs, current.args[index], ran.args[index]), eachindex(current.args))
end

"""Expressions of current text of `file` as Julia parses it, by head and argument count: places of recorded code."""
function expressions(file::SyntaxFile)::Dict{Tuple{Symbol, Int}, Vector{Expr}}
    found = Dict{Tuple{Symbol, Int}, Vector{Expr}}()
    pending = Any[Meta.parseall(file.text; filename = file.path)]
    while !isempty(pending)
        node = pop!(pending)
        node isa Expr || continue
        push!(get!(Vector{Expr}, found, (node.head, length(node.args))), node)
        append!(pending, node.args)
    end
    return found
end

"""
Line pairs that place recorded code `ran` in current text (`pair_lines!`); `places` come from `expressions`. Of several
matches (`@eval` template, repeated code), one nearest to record `line` wins. `nothing` when text holds no match.
"""
function placed(places::Dict{Tuple{Symbol, Int}, Vector{Expr}}, ran::Expr, line::Integer)::Union{Nothing, Vector{Pair{Int32, Int32}}}
    best, distance = nothing, typemax(Int)
    for current in get(places, (ran.head, length(ran.args)), Expr[])
        pairs = Pair{Int32, Int32}[]
        pair_lines!(pairs, current, ran) || continue
        gap = isempty(pairs) ? 0 : abs(Int(last(first(pairs))) - line)
        gap < distance && ((best, distance) = (pairs, gap))
    end
    return best
end

"""Line of each statement of `method` in its file, by statement; 0 for statement without line in that file."""
function statement_lines(method::Method)::Vector{Int32}
    code = Base.uncompressed_ast(method)
    return map(eachindex(code.code)) do index
        scopes = Base.IRShow.buildLineInfoNode(code.debuginfo, method, index)
        return isempty(scopes) || first(scopes).file !== method.file ? Int32(0) : Int32(max(0, first(scopes).line))
    end
end

"""Lines of `method` in its file: definition line first, then line of each statement Julia keeps."""
method_lines(method::Method)::Vector{Int32} = unique!(Int32[method.line; filter(!iszero, statement_lines(method))])

"""Whether lowered code parts `a` and `b` agree apart from closure names, which each lowering makes anew."""
function same_lowered(a::Any, b::Any)::Bool
    a isa Expr && return b isa Expr && a.head === b.head && length(a.args) == length(b.args) && all(index -> same_lowered(a.args[index], b.args[index]), eachindex(a.args))
    a isa QuoteNode && return b isa QuoteNode && same_lowered(a.value, b.value)
    a isa GlobalRef || return a === b
    return b isa GlobalRef && a.mod === b.mod && (a.name === b.name || (startswith(string(a.name), '#') && startswith(string(b.name), '#')))
end

"""
Line map of `live` method through replaced method `dead` with same lowered code, whose lines `moves` maps: statements
pair in order. `nothing` when code differs, for instance line literal of `@__LINE__` or logging macro.
"""
function copied_map(live::Method, dead::Method, moves::Dict{Int32, Int32})::Union{Nothing, Dict{Int32, Int32}}
    live_code, dead_code = Base.uncompressed_ast(live).code, Base.uncompressed_ast(dead).code
    (length(live_code) == length(dead_code) && all(index -> same_lowered(live_code[index], dead_code[index]), eachindex(live_code))) || return nothing
    found = Dict{Int32, Int32}(Int32(live.line) => moves[Int32(dead.line)])
    for (line, old) in zip(statement_lines(live), statement_lines(dead))
        current = get(moves, old, Int32(0))
        (iszero(line) || iszero(current)) && continue
        get(found, line, current) == current || unplaced(live, "code of line $line now spans several lines")
        found[line] = current
    end
    return found
end

"""Error for session code Corset cannot match to current text. Revise left it so; restart gives fresh code."""
unplaced(method::Method, reason::String)::Union{} = error("$method: $reason. Revise left session code Corset cannot match to current text; restart Julia and check again")

"""
Line map of definition with line `pairs`, for method with `lines` (`method_lines`) that ran from text whose lines are
`side` of pairs: `first` for text then, `last` for current text. Map sends each code line of definition to current
line (`SPLIT_LINE` when that line now spans several); closures and keyword bodies of definition read it too.
`nothing` when method code does not fit: definition line missing, or line inside definition range without code.
"""
function line_map(method::Method, lines::Vector{Int32}, pairs::Vector{Pair{Int32, Int32}}, side::Union{typeof(first), typeof(last)})::Union{Nothing, Dict{Int32, Int32}}
    isempty(pairs) && return nothing
    code = Set{Int32}(side(pair) for pair in pairs)
    low, high = extrema(code)
    (first(lines) in code && all(line -> line in code || !(low <= line <= high), lines)) || return nothing
    moves = Dict{Int32, Int32}()
    for pair in pairs
        moves[side(pair)] = get(moves, side(pair), last(pair)) == last(pair) ? last(pair) : SPLIT_LINE
    end
    split = filter(line -> get(moves, line, 0) == SPLIT_LINE, lines)
    isempty(split) || unplaced(method, "code of lines $split now spans several lines")
    return moves
end

"""
Line map of `live` method among options (entry index => map): records its code fits (`then`), current text it fits
(`now`), and `copies` (`copied_map`). Revise re-evaluates surviving duplicate from text of that moment but keeps record of
older text (`handle_method_deletion!`). Replaced method that ran from record and maps onto live lines shows that copy.
"""
function live_map(live::Method, then::Vector{Pair{Int, Dict{Int32, Int32}}}, now::Vector{Pair{Int, Dict{Int32, Int32}}}, copies::Vector{Pair{Int, Dict{Int32, Int32}}}, copied::Bool)::Pair{Int, Dict{Int32, Int32}}
    answers(options) = unique(last, options)
    for options in (copied ? (now,) : (then, now, copies))
        found = answers(options)
        length(found) == 1 && return only(found)
        length(found) > 1 && unplaced(live, "code fits $(length(found)) recorded definitions")
    end
    return unplaced(live, "code fits no recorded definition")
end

"""Method kept as definition, with line map (`line_map`) when its lines differ from current text."""
const Kept = Pair{Method, Union{Nothing, Dict{Int32, Int32}}}

"""
Methods of one signature (`group`) kept as definitions, in definition order, each with line map (`line_map`) when its
lines differ from current text. Without Revise records, all methods stay: Julia replaced them while loading package.
With records, live method and replaced method of each other recorded definition stay; methods of older code go.
"""
function kept_definitions(group::AbstractVector{Method}, by_path::AbstractDict{String, SyntaxFile}, places::Dict{String, Dict{Tuple{Symbol, Int}, Vector{Expr}}}, revised::Set{String})::Vector{Kept}
    ordered = sort(group; by = method -> method.primary_world)
    live = filter(method -> method.dispatch_status != 0, ordered)
    # Revise deleted signature: no definition holds it.
    isempty(live) && return Kept[]
    length(live) == 1 || error("signature $(only(live).sig) has $(length(live)) live methods")
    found = unique(entry for method in ordered for entry in records(method) if haskey(by_path, string(entry[1].file)))
    isempty(found) && return Kept[method => nothing for method in ordered]
    pairs = map(found) do (line, ran)
        path = string(line.file)
        placement = placed(get!(() -> expressions(by_path[path]), places, path), ran, line.line)
        isnothing(placement) && unplaced(only(live), "Revise records code at $path:$(line.line) that current text lacks")
        return placement
    end
    lines = IdDict{Method, Vector{Int32}}(method => method_lines(method) for method in ordered)
    options(method, side) = Pair{Int, Dict{Int32, Int32}}[index => moves for index in eachindex(found) for moves in (line_map(method, lines[method], pairs[index], side),) if !isnothing(moves)]
    method = only(live)
    copied = any(ordered) do dead
        dead.primary_world < method.primary_world && any(options(dead, first)) do (_, moves)
            mapped = [get(moves, line, Int32(0)) for line in lines[dead]]
            mapped == lines[method] && mapped != lines[dead]
        end
    end
    then, now = options(method, first), options(method, last)
    # Survivor of deleted duplicate that moved later fits no text: replaced method with same code ran from record.
    copies = isempty(then) && isempty(now) ? Pair{Int, Dict{Int32, Int32}}[entry => through for dead in ordered if dead.primary_world < method.primary_world for (entry, moves) in options(dead, first) for through in (copied_map(method, dead, moves),) if !isnothing(through)] : Pair{Int, Dict{Int32, Int32}}[]
    index, moves = live_map(method, then, now, copies, copied)
    kept = Kept[method => moves]
    for other in eachindex(found)
        other == index && continue
        candidates = [dead => moves for dead in ordered if dead !== method for (option, moves) in options(dead, first) if option == other]
        isempty(candidates) && unplaced(method, "no method holds code of definition at $(found[other][1].file):$(found[other][1].line)")
        push!(kept, argmax(pair -> first(pair).primary_world, candidates))
    end
    # Revise records every definition of file it parses; replaced method in file it never parsed stays.
    append!(kept, Kept[dead => nothing for dead in ordered if dead !== method && !(string(dead.file) in revised)])
    return Kept[first(pair) => identity_map(last(pair)) for pair in sort!(kept; by = pair -> first(pair).primary_world)]
end

"""`moves` when it moves some line inside definition; `nothing` when each such line stays."""
identity_map(moves::Union{Nothing, Dict{Int32, Int32}})::Union{Nothing, Dict{Int32, Int32}} =
    isnothing(moves) || all(((line, current),) -> current == 0 || line == current, moves) ? nothing : moves
