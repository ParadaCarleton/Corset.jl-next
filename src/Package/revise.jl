# Revise sessions. Revise evaluates only definitions an edit changes, so other methods keep lines of older text, and old
# copies of methods it ran anew stay in method table. Revise holds each current definition and code that ran for it.

"""Signature that definition makes, and code that made it each time it ran (Revise record, lines of text then)."""
struct DefinedSignature
    type::Type
    ran::Vector{Expr}
end

"""Definition Revise holds: top-level expression of current text in `file`, module it runs in, and signatures it makes."""
struct Definition
    file::String
    mod::Module
    expression::Expr
    signatures::Vector{DefinedSignature}
end

"""Files Revise parsed, whose methods Revise holds as current definitions, and those definitions in load order."""
struct SessionTable
    parsed::Set{String}
    definitions::Vector{Definition}
end

"""
`SessionTable` of analyzed `paths` in Revise session. Method lives in extension `CorsetReviseExt`: table is Revise state.
"""
function revise_table end

"""
`revise_table` of `paths`; without Revise, empty table: lines of every method are lines of text Julia loaded. Latest
world: Revise can load extension after caller compiled.
"""
session_table(paths::AbstractSet{String})::SessionTable =
    isempty(Base.invokelatest(methods, revise_table)) ? SessionTable(Set{String}(), Definition[]) : Base.invokelatest(revise_table, paths)::SessionTable

"""Type name of `Type{T}`, signature head of constructor."""
const TYPE_NAME = Base.typename(Type)

"""`type` without `UnionAll` wrappers; type variable gives its upper bound."""
function upper_type(type::Any)::Any
    unwrapped = Base.unwrap_unionall(type)
    return unwrapped isa TypeVar ? upper_type(unwrapped.ub) : unwrapped
end

"""
Name of function type in `signature`, or name of `T` for constructor `Type{T}`; `nothing` for union. Equal signatures
share it.
"""
function function_name(signature::Type)::Union{Nothing, Core.TypeName}
    head = upper_type(first(Facts.tuple_parameters(signature)))
    head isa DataType || return nothing
    head.name === TYPE_NAME || return head.name
    inner = upper_type(only(head.parameters))
    return inner isa DataType ? inner.name : nothing
end

"""Part of signature that equal signatures share: parameter count and `function_name`."""
struct Bucket
    arity::Int
    name::Union{Nothing, Core.TypeName}
end

"""`Bucket` of `signature`. Julia writes `Vararg{T, N}` of fixed `N` as `N` parameters."""
signature_bucket(signature::Type)::Bucket = Bucket(length(Facts.tuple_parameters(signature)), function_name(signature))

"""Whether types `a` and `b` are same signature: other type variable names can spell it."""
same_signature(a::Type, b::Type)::Bool = a <: b <: a

"""
`methods` grouped by signature (`same_signature`). Groups split by `signature_bucket` first: hash of signature type would
compile for each type. Groups keep order of `methods`.
"""
function signature_groups(methods::AbstractVector{Method})::Vector{Vector{Method}}
    groups = Vector{Method}[]
    # Indices in `groups` of each bucket.
    buckets = Dict{Bucket, Vector{Int}}()
    for method in methods
        bucket = get!(Vector{Int}, buckets, signature_bucket(method.sig))
        index = findfirst(index -> same_signature(first(groups[index]).sig, method.sig), bucket)
        if isnothing(index)
            push!(groups, [method])
            push!(bucket, length(groups))
        else
            push!(groups[bucket[index]], method)
        end
    end
    return groups
end

"""Definition of one signature: `definition`, its index in load order (`order`), and its `signature`."""
struct Defines
    order::Int
    definition::Definition
    signature::DefinedSignature
end

"""Definitions of each signature that `definitions` make, by `signature_bucket`, in load order."""
function definition_index(definitions::AbstractVector{Definition})::Dict{Bucket, Vector{Defines}}
    index = Dict{Bucket, Vector{Defines}}()
    for (order, definition) in enumerate(definitions), signature in definition.signatures
        push!(get!(Vector{Defines}, index, signature_bucket(signature.type)), Defines(order, definition, signature))
    end
    return index
end

"""Line node in code that ran (`file`, `ran`) and line of same node in current text (`current`)."""
struct LineShift
    file::Union{Nothing, Symbol}
    ran::Int32
    current::Int32
end

"""
Whether expression `current` of current text holds code `ran`: equal apart from line numbers, where interpolation `\$x`
in `current` matches any part of `ran`, and splat `\$(x...)` any run of parts (`@eval` code). Pushes line pairs to
`shifts`.
"""
function pair_lines!(shifts::Vector{LineShift}, current::Any, ran::Any)::Bool
    if current isa LineNumberNode
        ran isa LineNumberNode || return false
        file = ran.file
        push!(shifts, LineShift(file isa Symbol ? file : nothing, ran.line, current.line))
        return true
    end
    Meta.isexpr(current, :$) && return true
    # Same type first: parsed leaf has parser type, so `isequal` compiles for those types alone.
    current isa Expr || return typeof(current) === typeof(ran) && isequal(current, ran)
    (ran isa Expr && ran.head === current.head) || return false
    return pair_arguments!(shifts, current.args, 1, ran.args, 1)
end

"""
`pair_lines!` over argument lists `current` from index `here` and `ran` from index `there`; splat `\$(x...)` in `current`
takes any run of `ran`, shortest first.
"""
function pair_arguments!(shifts::Vector{LineShift}, current::Vector{Any}, here::Int, ran::Vector{Any}, there::Int)::Bool
    here > lastindex(current) && return there > lastindex(ran)
    head = current[here]
    if Meta.isexpr(head, :$) && Meta.isexpr(only(head.args), :...)
        for next in there:(lastindex(ran) + 1)
            kept = length(shifts)
            pair_arguments!(shifts, current, here + 1, ran, next) && return true
            resize!(shifts, kept)
        end
        return false
    end
    return there <= lastindex(ran) && pair_lines!(shifts, head, ran[there]) && pair_arguments!(shifts, current, here + 1, ran, there + 1)
end

"""Expression nodes of `expression`, itself included."""
function expression_nodes(expression::Expr)::Vector{Expr}
    nodes, pending = Expr[], Expr[expression]
    while !isempty(pending)
        node = pop!(pending)
        push!(nodes, node)
        append!(pending, Iterators.filter(argument -> argument isa Expr, node.args))
    end
    return nodes
end

"""Whether line node file `node` names `file`."""
same_file(node::Union{Nothing, Symbol}, file::Symbol)::Bool = node === file || (!isnothing(node) && normpath(String(node)) == normpath(String(file)))

"""
Lines of `method` in its file: its own line and lines of its statements, macro code of same file included. Methods of
`@generated` function without fallback hold no statements.
"""
function own_lines(method::Method)::Set{Int32}
    lines = Set{Int32}([method.line])
    (isdefined(method, :source) && !isnothing(method.source)) || return lines
    code = Base.uncompressed_ast(method)
    for index in eachindex(code.code), node in Base.IRShow.buildLineInfoNode(code.debuginfo, method, index)
        node.file === method.file && push!(lines, node.line)
    end
    return lines
end

"""
Method definition that `expression` is, under macro calls that wrap it (`@inline`, docstring); `nothing` for other code.
"""
function wrapped_definition(expression::Expr)::Union{Nothing, Expr}
    if Meta.isexpr(expression, :macrocall)
        inner = last(expression.args)
        return inner isa Expr ? wrapped_definition(inner) : nothing
    end
    Meta.isexpr(expression, :function) && return expression
    Meta.isexpr(expression, :(=)) || return nothing
    head = first(expression.args)
    while Meta.isexpr(head, :where) || Meta.isexpr(head, :(::))
        head = first(head.args)
    end
    return Meta.isexpr(head, :call) ? expression : nothing
end

"""
Offset from lines of code that ran (`ran`) to lines of code that made method (its line `line`, lines `own`). Revise
runs equal definition anew without new record, so record of plain definition can hold older lines: method then sits at
line `first` of definition, shifted. Offset of reading that puts more of `own` on lines of `ran`, shifted on tie, since
method of plain definition sits at its first line; `nothing` when neither reading puts `line` on line of `ran`.
"""
function ran_offset(ran::AbstractSet{Int32}, line::Int32, own::AbstractSet{Int32}, first::Union{Nothing, Int32})::Union{Nothing, Int32}
    hits(offset::Int32)::Int = count(own_line -> (own_line - offset) in ran, own)
    shifted = isnothing(first) ? nothing : line - first
    line in ran && (isnothing(shifted) || hits(Int32(0)) > hits(shifted)) && return Int32(0)
    return shifted
end

"""
Current lines of `method` of lines `own` (`own_lines`): line pairs of each part of `expression` that holds code of
`ran` record (`pair_lines!`). `shifted` lets record of plain definition hold older lines than code that made method
(`ran_offset`).
"""
function ran_lines(expression::Expr, ran::AbstractVector{Expr}, method::Method, own::AbstractSet{Int32}, shifted::Bool)::Vector{Int32}
    lines = Int32[]
    for record in ran, node in expression_nodes(expression)
        shifts = LineShift[]
        node.head === record.head && pair_lines!(shifts, node, record) || continue
        filter!(shift -> same_file(shift.file, method.file), shifts)
        definition = shifted ? wrapped_definition(record) : nothing
        start = isnothing(definition) ? nothing : firstline(definition)
        first = isnothing(start) || !same_file(start.file isa Symbol ? start.file : nothing, method.file) ? nothing : Int32(start.line)
        offset = ran_offset(Set{Int32}(shift.ran for shift in shifts), method.line, own, first)
        isnothing(offset) || append!(lines, [shift.current for shift in shifts if shift.ran == method.line - offset])
    end
    return unique!(lines)
end

"""Method of session at line of current text."""
struct Placed
    method::Method
    line::Int32
end

"""
Method of session and lines of current text that can hold it: several where `@eval` code repeats shape. `order` is
load order of definition that holds it (`Defines`), 0 for none.
"""
struct Candidate
    method::Method
    order::Int
    lines::Vector{Int32}
end

"""Error for session code that fits no current text: Revise left it so, and restart gives fresh code."""
unplaced(method::Method, reason::String)::Union{} = error("$method: $reason. Revise left session code that fits no current text; restart Julia and check again")

"""
Current line of `method` that code of other definition made (`@eval` in function, macro of other file): line that
`definitions` of its file give to its line in code they ran (`ran_lines`). Method line stays when no code holds it.
Fails when newest method of that definition in `groups` (`newest_world`) follows method: Revise ran edited definition
anew, but not code that made method.
"""
function made_line(method::Method, definitions::AbstractVector{Definition}, groups::AbstractVector{Vector{Method}})::Int32
    own = Set{Int32}([method.line])
    lines = Int32[]
    for definition in definitions, signature in definition.signatures
        same_file(Symbol(definition.file), method.file) || continue
        found = ran_lines(definition.expression, signature.ran, method, own, false)
        isempty(found) && continue
        newest_world(groups, signature.type) > method.primary_world && unplaced(method, "definition at $(firstline(definition.expression)) changed after its code made it")
        append!(lines, found)
    end
    unique!(lines)
    length(lines) > 1 && unplaced(method, "code at lines $(join(lines, ", ")) of current text ran at its line")
    return isempty(lines) ? method.line : only(lines)
end

"""
Current lines of `method` that `define` holds: lines of current text that its line in code that ran pairs with. Method
in file of other definition comes from macro or `@eval` code of that file (`made_line`).
"""
function defined_lines(method::Method, define::Defines, table::SessionTable, groups::AbstractVector{Vector{Method}})::Candidate
    definition = define.definition
    lines = ran_lines(definition.expression, define.signature.ran, method, own_lines(method), true)
    isempty(lines) || return Candidate(method, define.order, lines)
    # Method of definition sits in its own file, unless macro code made it.
    same_file(Symbol(definition.file), method.file) || any(node -> node.head === :macrocall, expression_nodes(definition.expression)) ||
        unplaced(method, "definition at $(firstline(definition.expression)) makes its signature, but method sits in other file")
    return Candidate(method, define.order, [made_line(method, table.definitions, groups)])
end

"""
Narrows lines of `candidates` (methods of one definition, by method line) so lines rise with method lines: definition
keeps order of its parts, so methods of one run of it keep order of their lines.
"""
function keep_order!(candidates::AbstractVector{Candidate})::Nothing
    low = typemin(Int32)
    for (index, candidate) in enumerate(candidates)
        tied = index > firstindex(candidates) && candidates[index - 1].method.line == candidate.method.line
        filter!(line -> tied ? line >= low : line > low, candidate.lines)
        low = isempty(candidate.lines) ? typemax(Int32) : minimum(candidate.lines)
    end
    high = typemax(Int32)
    for index in reverse(eachindex(candidates))
        candidate = candidates[index]
        tied = index < lastindex(candidates) && candidates[index + 1].method.line == candidate.method.line
        filter!(line -> tied ? line <= high : line < high, candidate.lines)
        high = isempty(candidate.lines) ? typemin(Int32) : maximum(candidate.lines)
    end
    return nothing
end

"""
`Placed` of each of `candidates`. Method with several lines takes line that order of its definition leaves
(`keep_order!`); fails when order leaves no line or several.
"""
function ordered_placed(candidates::AbstractVector{Candidate})::Vector{Placed}
    for order in unique!(sort!([candidate.order for candidate in candidates if length(candidate.lines) > 1]))
        keep_order!(sort!(filter(candidate -> candidate.order == order, candidates); by = candidate -> candidate.method.line))
    end
    for candidate in candidates
        length(candidate.lines) == 1 || unplaced(candidate.method, "$(length(candidate.lines)) lines of current text keep order of its definition")
    end
    return [Placed(candidate.method, only(candidate.lines)) for candidate in candidates]
end

"""
Methods of one signature (`group`, deleted methods left out) kept as definitions, with lines of current text that can
hold them. Revise runs edited definition anew, and duplicate definitions of signature again, so each definition it holds
(`defines`, load order) keeps one of newest methods, last definition newest, as in fresh load. Older method in parsed
file of `table` is old copy, unless live and of named function: code made it at run time (`made_line`).

Method of file Revise never parsed stays at its line: that file holds text Julia loaded. When `own_text` (text at its
line defines it), no definition of `defines` holds it. Method whose signature takes type that struct edit replaced
(`stale`) is old copy, but text of unparsed file still defines it: Revise did not run it anew. Kept method at line
where code of other definition of signature ran fails: Revise ran nothing after definitions swapped places.
"""
function kept_definitions(group::AbstractVector{Method}, defines::AbstractVector{Defines}, table::SessionTable, own_text::Function, stale::Function, groups::AbstractVector{Vector{Method}})::Vector{Candidate}
    parsed(method::Method)::Bool = string(method.file) in table.parsed
    loaded = filter(method -> !parsed(method) && (isempty(defines) || own_text(method)), group)
    for method in loaded
        stale(method) && unplaced(method, "it takes type that struct edit replaced, and Revise did not run its definition anew")
    end
    # Live method last among methods of one world.
    pool = sort!(filter(method -> !(method in loaded) && !stale(method), group); by = method -> (method.primary_world, method.dispatch_status != 0))
    length(pool) < length(defines) && unplaced(first(group), "$(length(defines)) definitions of its signature, $(length(pool)) methods")
    kept = length(pool) - length(defines)
    # Revise ran code of local function anew: fresh closure type replaced old one.
    unclaimed = [method for method in pool[1:kept] if method.dispatch_status != 0 && !(parsed(method) && closure_method(method))]
    claimed = pool[(kept + 1):end]
    held = [paired_lines(define) for define in defines]
    for (index, method) in enumerate(claimed)
        place = (Symbol(normpath(String(method.file))), method.line)
        ran_at(lines::Set{Tuple{Symbol, Int32}})::Bool = place in lines
        !ran_at(held[index]) && any(ran_at, held) && unplaced(method, "code of other definition of its signature ran at its line")
    end
    return [
        [Candidate(method, 0, [method.line]) for method in loaded];
        [defined_lines(method, define, table, groups) for (define, method) in zip(defines, claimed)];
        [Candidate(method, 0, [parsed(method) ? made_line(method, table.definitions, groups) : method.line]) for method in unclaimed]
    ]
end

"""
Whether function of `method` is closure (local function of `let` block): no global binds its instance by function
name. Callable struct type keeps its own name as function name.
"""
function closure_method(method::Method)::Bool
    head = upper_type(first(Facts.tuple_parameters(method.sig)))
    (head isa DataType && head <: Function) || return false
    name = head.name
    name.singletonname === name.name && return false
    # Load and Revise bind package names in later world than code of this check.
    bound = Base.invokelatest(isdefinedglobal, name.module, name.singletonname) ? Base.invokelatest(getglobal, name.module, name.singletonname) : nothing
    return !(bound isa head)
end

"""
Methods of `sited` kept as definitions in Revise session of `table`, at lines of current text (`kept_definitions`);
`site_at` gives site of method at line. Method of `deleted` fails when text of file Revise never parsed still defines it
at its line, and no other method sits there: Revise lost that definition.
"""
function session_placed(sited::AbstractVector{Method}, deleted::AbstractVector{Method}, table::SessionTable, site_at::Function)::Vector{Placed}
    own_text(method::Method)::Bool = !isnothing(site_at(method, method.line).node)
    for method in deleted
        string(method.file) in table.parsed && continue
        own_text(method) || continue
        any(other -> other.file === method.file && other.line == method.line && other.name === method.name, sited) && continue
        unplaced(method, "Revise deleted it, but file it never parsed still defines it")
    end
    replaced = IdDict{Core.TypeName, Bool}()
    stale(method::Method)::Bool = stale_type(method.sig, replaced)
    index = definition_index(table.definitions)
    groups = signature_groups(sited)
    candidates = Candidate[]
    for group in groups
        signature = first(group).sig
        defines = filter(define -> same_signature(define.signature.type, signature), get(index, signature_bucket(signature), Defines[]))
        append!(candidates, kept_definitions(group, defines, table, own_text, stale, groups))
    end
    return ordered_placed(candidates)
end

"""
Whether `type` names struct type that its module binds no more: struct edit replaced it. Answer of each type name goes
to `replaced`.
"""
function stale_type(@nospecialize(type::Any), replaced::IdDict{Core.TypeName, Bool})::Bool
    type isa UnionAll && return stale_type(type.var.lb, replaced) || stale_type(type.var.ub, replaced) || stale_type(type.body, replaced)
    type isa Union && return stale_type(type.a, replaced) || stale_type(type.b, replaced)
    type isa Core.TypeofVararg && return isdefined(type, :T) && stale_type(type.T, replaced)
    type isa DataType || return false
    stale = get!(replaced, type.name) do
        # Struct edit binds name in later world than code of this check.
        name = type.name
        bound = Base.invokelatest(isdefinedglobal, name.module, name.name) ? Base.invokelatest(getglobal, name.module, name.name) : nothing
        bound isa Type && Base.unwrap_unionall(bound) isa DataType && Base.unwrap_unionall(bound).name !== name
    end
    return stale || any(parameter -> stale_type(parameter, replaced), type.parameters)
end

"""Newest world of methods of `signature` in `groups` (`signature_groups`); 0 without method."""
function newest_world(groups::AbstractVector{Vector{Method}}, signature::Type)::UInt
    index = findfirst(group -> same_signature(first(group).sig, signature), groups)
    return isnothing(index) ? UInt(0) : maximum(method -> method.primary_world, groups[something(index)])
end

"""
Files and lines of code that ran (`ran` records of `define`) where code of its definition ran: records of one signature
hold code of each definition of it, so line pairs (`pair_lines!`) pick records of this one.
"""
function paired_lines(define::Defines)::Set{Tuple{Symbol, Int32}}
    lines = Set{Tuple{Symbol, Int32}}()
    for record in define.signature.ran, node in expression_nodes(define.definition.expression)
        shifts = LineShift[]
        node.head === record.head && pair_lines!(shifts, node, record) || continue
        for shift in shifts
            isnothing(shift.file) || push!(lines, (Symbol(normpath(String(something(shift.file)))), shift.ran))
        end
    end
    return lines
end

"""First line node of `expression`; `nothing` without line node."""
function firstline(expression::Expr)::Union{Nothing, LineNumberNode}
    for argument in expression.args
        argument isa LineNumberNode && return argument
        found = argument isa Expr ? firstline(argument) : nothing
        isnothing(found) || return found
    end
    return nothing
end
