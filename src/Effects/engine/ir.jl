"""
IR of inference `frame` before inlining, source statement index of each IR statement (0: compiler inserted it), and
whether value of each source statement has use (`engine.md`, IR). Passes run on copies, so frame stays as `inference`
stage left it. Line of each statement carries its index through passes. Compaction keeps statements `kept` marks,
though compiler effects let it delete them.
"""
function frame_ir(
    frame::CC.InferenceState, interpreter::Interpreter, kept::AbstractVector{Bool}
)::Tuple{CC.IRCode,Vector{Int},Vector{Bool}}
    Base.require_one_based_indexing(kept)
    source = copy(frame.src)
    count = length(source.code)
    for index in findall(kept)
        source.ssaflags[index] &= ~CC.IR_FLAG_EFFECT_FREE
    end
    stream = CC.DebugInfoStream(Int32[part for index in 1:count for part in (index, 0, 0)])
    stream.def = frame.linfo
    source.debuginfo = Core.DebugInfo(stream, count)
    # Conversion edits control flow and statement info in place and empties unreachable set; `slot2reg` truncates slot types.
    optimization = CC.OptimizationState(
        frame.linfo,
        source,
        nothing,
        copy(frame.stmt_info),
        frame.mod,
        frame.sptypes,
        copy(frame.slottypes),
        CC.InliningState(frame, interpreter),
        deepcopy(frame.cfg),
        copy(frame.unreachable),
        (@static hasfield(CC.InferenceState, :bb_states) ? frame.bb_states :
                 frame.bb_vartables),
        frame.insert_coverage,
    )
    renamed = CC.run_passes_ipo_safe(source, optimization, "CC: SLOT2REG")
    # Compaction turns each use of constant result into literal (`Compiler` `ssair/ir.jl`), so uses come first.
    used = source_used(renamed, count)
    ir = CC.compact!(renamed)
    return ir, [statement_line(ir, index) for index in 1:length(ir.stmts)], used
end

"""Source statement index of statement `index` of `ir` (`frame_ir`)."""
statement_line(ir::CC.IRCode, index::Integer)::Int = Int(ir.stmts[index][:line][1])

"""
File line of source statement `index` in inference code of `instance` with `debuginfo`: outermost scope, as
`Inference.spans` reads it. `nothing` when debuginfo gives statement no line.
"""
function statement_site(
    debuginfo::Core.DebugInfo, instance::Core.MethodInstance, index::Integer
)::Union{Nothing,LineNumberNode}
    scopes = Base.IRShow.buildLineInfoNode(debuginfo, instance, index)
    return isempty(scopes) ? nothing :
           LineNumberNode(Int(first(scopes).line), first(scopes).file)
end

"""Whether value of each of `count` source statements has use in `ir` before compaction: in statement or in new node."""
function source_used(ir::CC.IRCode, count::Integer)::Vector{Bool}
    used = fill(false, count)
    for statement in Iterators.flatten((ir.stmts.stmt, ir.new_nodes.stmts.stmt)),
        reference in CC.userefs(statement)

        value = reference[]
        value isa Core.SSAValue || continue
        value.id <= length(ir.stmts) || continue
        line = statement_line(ir, value.id)
        iszero(line) || (used[line] = true)
    end
    return used
end

"""
IR `ir` with argument types of `constants` (position and value) set to constant. Statements stay shared, unless
constant fixes branch (`branch_flag`, `drop_unreached`).
"""
function specialize(
    ir::CC.IRCode, constants::AbstractVector{<:Pair{<:Integer,Any}}
)::CC.IRCode
    isempty(constants) && return ir
    argtypes = copy(ir.argtypes)
    foreach(((position, value),) -> argtypes[position] = Core.Const(value), constants)
    specialized = CC.IRCode(
        ir.stmts, ir.cfg, ir.debuginfo, argtypes, ir.meta, ir.sptypes, ir.valid_worlds
    )
    return CC.IRCode(
        drop_unreached(specialized),
        ir.cfg,
        ir.debuginfo,
        argtypes,
        ir.meta,
        ir.sptypes,
        ir.valid_worlds,
    )
end

"""
Value that branch condition `condition` of `ir` takes on every run: constant `Bool`, or `===` of two constant operands
(`getproperty(x, :a)` variant skips `name === :b` branch). `nothing` when condition can take both values.
"""
function branch_flag(ir::CC.IRCode, @nospecialize(condition::Any))::Union{Nothing,Bool}
    found = constant(ir, condition)
    isnothing(found) || return something(found) isa Bool ? something(found)::Bool : nothing
    condition isa Core.SSAValue || return nothing
    statement = ir.stmts[condition.id][:stmt]
    statement isa Expr || return nothing
    statement.head === :call && length(statement.args) == 3 || return nothing
    callee, left, right = (constant(ir, operand) for operand in statement.args)
    any(isnothing, (callee, left, right)) && return nothing
    return something(callee) === (===) ? something(left) === something(right) : nothing
end

"""Statements that move no value: flow skips them, and release balance walks blocks through them."""
const CONTROL = Union{Core.GotoNode,Core.GotoIfNot,Core.EnterNode,Core.UpsilonNode}

"""Whether `statement` is control statement, or `leave` or `pop_exception`: try region needs each to meet its `enter`."""
structural(@nospecialize(statement::Any))::Bool =
    statement isa CONTROL ||
    (statement isa Expr && statement.head in (:leave, :pop_exception))

"""
Statements of `ir` where each branch with known condition (`branch_flag`) takes that value. Each statement of block no
path from entry reaches becomes `nothing`, structural statement excepted (`structural`). No known branch: statements
of `ir` itself.
"""
function drop_unreached(ir::CC.IRCode)::CC.InstructionStream
    stmts, blocks = ir.stmts, ir.cfg.blocks
    reached, pending = falses(length(blocks)), [1]
    while !isempty(pending)
        block = pop!(pending)
        reached[block] && continue
        reached[block] = true
        index = last(blocks[block].stmts)
        terminator = stmts[index][:stmt]
        flag = terminator isa Core.GotoIfNot ? branch_flag(ir, terminator.cond) : nothing
        isnothing(flag) && (append!(pending, blocks[block].succs); continue)
        stmts === ir.stmts && (stmts = copy(ir.stmts))
        stmts[index][:stmt] = Core.GotoIfNot(flag, terminator.dest)
        push!(pending, flag ? block + 1 : terminator.dest)
    end
    stmts === ir.stmts && return stmts
    for block in findall(!, reached), index in blocks[block].stmts
        structural(stmts[index][:stmt]) || (stmts[index][:stmt] = nothing)
    end
    return stmts
end

"""Types whose values point to no object Corset tracks: type objects, modules, symbols and strings."""
const PLAIN = Union{Type,Core.TypeName,Module,Symbol,String,Core.MethodInstance,Method}

"""Whether value of `type` can point to object (`referent!`), with fresh answer cache."""
referent(@nospecialize(type::Any))::Bool = referent!(IdDict{Any,Bool}(), type)

"""Whether value of any of `types` can point to object (`referent!`); stops at first that can."""
function any_referent!(cache::IdDict{Any,Bool}, types::Core.SimpleVector)::Bool
    for type in types
        referent!(cache, Base.unwrapva(type)) && return true
    end
    return false
end

"""
Whether value of `type` can point to object effects can reach: mutable, abstract, `Ptr`, or holds such field. Tuple
type of unknown length points when its element type does (`Tuple{Vararg{Int}}` does not). `cache` keeps answers;
recursive struct counts as pointing.
"""
function referent!(cache::IdDict{Any,Bool}, @nospecialize(type::Any))::Bool
    haskey(cache, type) && return cache[type]
    cache[type] = true
    answer = if type === Union{}
        false
    elseif type isa Union
        referent!(cache, type.a) || referent!(cache, type.b)
    elseif type isa DataType && type <: Tuple && !isconcretetype(type)
        any_referent!(cache, type.parameters)
    elseif type isa UnionAll || !(type isa DataType) || !isconcretetype(type)
        !(type <: PLAIN)
    elseif type <: PLAIN
        false
    elseif type <: Ptr || ismutabletype(type)
        true
    else
        fields_refer!(cache, type)
    end
    cache[type] = answer
    return answer
end

"""Whether some field of concrete `type` can point to object (`referent!`); fields after first such field stay unchecked."""
function fields_refer!(cache::IdDict{Any,Bool}, type::DataType)::Bool
    for index in 1:fieldcount(type)
        referent!(cache, fieldtype(type, index)) && return true
    end
    return false
end

"""
Type of IR value `value` in `ir`, widened to plain type. Library tuple of `cglobal` stays nested `Core.tuple` call,
which `argextype` rejects: it gives tuple of its element types.
"""
function value_type(ir::CC.IRCode, @nospecialize(value::Any))::Any
    nested_tuple(ir, value) &&
        return Tuple{(value_type(ir, element) for element in value.args[2:end])...}
    return CC.widenconst(value_lattice(ir, value))
end

"""
Lattice type of IR `value` in `ir` (`argextype`). Constant binding takes its value in analysis world: `argextype` gives
`Any` when IR world range starts before binding exists (`@invokelatest` reads binding in latest world).
"""
function value_lattice(ir::CC.IRCode, @nospecialize(value::Any))::Any
    value isa GlobalRef &&
        isconst(value) &&
        return Core.Const(getglobal(value.mod, value.name))
    return CC.argextype(value, ir)
end

"""Whether `value` is nested `Core.tuple` call expression inside statement of `ir`."""
function nested_tuple(ir::CC.IRCode, @nospecialize(value::Any))::Bool
    value isa Expr || return false
    value.head === :call || return false
    callee = constant(ir, value.args[1])
    return !isnothing(callee) && something(callee) === Core.tuple
end

"""Constant `value` holds in `ir`: literal, constant global or singleton type instance; `nothing` when not constant."""
function constant(ir::CC.IRCode, @nospecialize(value::Any))::Union{Nothing,Some{Any}}
    type = value_lattice(ir, value)
    type isa Core.Const && return Some{Any}(type.val)
    widened = CC.widenconst(type)
    widened isa DataType &&
        isdefined(widened, :instance) &&
        return Some{Any}(widened.instance)
    return nothing
end

"""Statements that use value of each statement of `ir`."""
function statement_users(ir::CC.IRCode)::Vector{Vector{Int}}
    users = [Int[] for _ in 1:length(ir.stmts)]
    for index in 1:length(ir.stmts), reference in CC.userefs(ir.stmts[index][:stmt])
        used = reference[]
        used isa Core.SSAValue && push!(users[used.id], index)
    end
    return users
end

"""Whether lowered `statement` calls function, directly or as value of slot assignment (`_4 = f(x)`)."""
function call_statement(@nospecialize(statement::Any))::Bool
    statement isa Expr && statement.head === :(=) && (statement = statement.args[2])
    return statement isa Expr && statement.head in (:call, :invoke, :foreigncall)
end

"""
Whether each statement of `ir` with `users` (`statement_users`) builds thrown value only (`engine.md`, Effect kinds):
it has use, and each use is `sinks` statement (throw) or other such statement. Use cycle never counts: least fixpoint.
"""
function message_statements(
    users::AbstractVector{<:AbstractVector{<:Integer}}, sinks::AbstractVector{Bool}
)::Vector{Bool}
    Base.require_one_based_indexing(users, sinks)
    message, changed = fill(false, length(users)), true
    while changed
        changed = false
        for index in reverse(eachindex(message))
            (message[index] || isempty(users[index])) && continue
            all(user -> sinks[user] || message[user], users[index]) || continue
            message[index] = changed = true
        end
    end
    return message
end

"""Whether `type` is tuple type with definite field count: no `Vararg` parameter."""
definite_tuple(@nospecialize(type::Any))::Bool =
    type isa DataType &&
    type <: Tuple &&
    (isempty(type.parameters) || !Base.isvarargtype(type.parameters[end]))
