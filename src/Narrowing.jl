"""
`inference` stage scan for type tests whose narrowing `&&` or `||` value drops (`lost-narrowing`).

Lowering stores value of `a && b` in variable before guard `|| return` branches on it. Inference narrows variable on
branch of type test only, so code after guard reads untested type. Scan follows control flow as inference does, and
also carries what each stored condition proves. Read where scan proves narrower type than inference gives is loss.
"""
module Narrowing

using ConcreteStructs: @concrete
using ErrorTypes: Option, none, some
using ..Facts:
    JS,
    SyntaxFile,
    SyntaxNode,
    kind_name,
    children_of,
    parent_of,
    source,
    span,
    discarded,
    owned_lines,
    comments_in,
    line_start,
    negation,
    exits,
    terms
using ..Widening: resolved, statement_call, code_argextype
using Moshi.Data: @data
using Moshi.Match: @match

const CC = Core.Compiler

"""
Control flow graph of typed code, and variable types inference gives at start of each block. Unreached block has
empty table: reached block holds slot of function itself at least.
"""
@concrete struct Flow
    graph::CC.CFG
    tables <: AbstractVector{<:Vector{CC.VarState}}
end

"""
Read of variable `slot` at statement `read` that inference types `found`, though type test at statement `test` proves
`narrowed` there.
"""
@concrete struct Loss
    test <: Integer
    read <: Integer
    slot <: Integer
    narrowed::Type
    found::Type
end

"""`Loss` with concrete type parameters, for container elements."""
const PlainLoss = Loss{Int64,Int64,Int64}

"""Type control flow proves and statement of its type test."""
const Proof = @NamedTuple{type::Type, test::Int}

"""Wide form of `Proof` for argument annotations."""
const AbstractProof = NamedTuple{(:type, :test),<:Tuple{Type,Integer}}

"""Type proofs by slot."""
const Proven = Dict{Int,Proof}

"""Wide form of `Proven` for argument annotations."""
const AbstractProven = AbstractDict{<:Integer,<:AbstractProof}

"""What one value of condition proves: facts it `Proves`, or `Never` when condition never takes that value there."""
@data Outcome begin
    Never()
    Proves(Proven)
end

"""Type proofs for true and false condition values."""
const BranchOutcomes = @NamedTuple{when_true::Outcome.Type, when_false::Outcome.Type}

"""Branch outcomes of stored conditions, keyed by slot."""
const StoredConditions = Dict{Int,BranchOutcomes}

"""Wide form of `StoredConditions` for argument annotations."""
const AbstractStoredConditions = AbstractDict{<:Integer,BranchOutcomes}

"""Scan state: current type proofs and outcomes of stored conditions."""
const State = @NamedTuple{proven::Proven, stored::StoredConditions}

"""Facts both outcomes prove. Outcome that never happens adds nothing."""
function meet(left::Outcome.Type, right::Outcome.Type)::Outcome.Type
    return @match (left, right) begin
        (Outcome.Never(), _) => right
        (_, Outcome.Never()) => left
        (Outcome.Proves(yes), Outcome.Proves(no)) => Outcome.Proves(meet(yes, no))
    end
end

"""Facts both `left` and `right` prove: type joins as union, earlier test stays."""
function meet(left::AbstractProven, right::AbstractProven)::Proven
    met = Proven()
    for (slot, proof) in left
        haskey(right, slot) || continue
        other = right[slot]
        met[slot] = (type=Union{proof.type,other.type}, test=min(proof.test, other.test))
    end
    return met
end

"""State where two paths join; variable that holds condition on one path only proves nothing."""
function meet(left::State, right::State)::State
    stored = StoredConditions()
    for (slot, branch) in left.stored
        haskey(right.stored, slot) || continue
        other = right.stored[slot]
        stored[slot] = (
            when_true=meet(branch.when_true, other.when_true),
            when_false=meet(branch.when_false, other.when_false),
        )
    end
    return (proven=meet(left.proven, right.proven), stored=stored)
end

"""Whether outcomes `left` and `right` prove same facts."""
function same(left::Outcome.Type, right::Outcome.Type)::Bool
    return @match (left, right) begin
        (Outcome.Proves(yes), Outcome.Proves(no)) => same(yes, no)
        (Outcome.Never(), Outcome.Never()) => true
        _ => false
    end
end

"""
Whether `left` and `right` prove same facts. Compare fields directly to avoid invalidation from generic record equality.
"""
function same(left::AbstractProven, right::AbstractProven)::Bool
    length(left) == length(right) || return false
    for (slot, proof) in left
        haskey(right, slot) || return false
        other = right[slot]
        (proof.type == other.type && proof.test == other.test) || return false
    end
    return true
end

"""Whether scan states `left` and `right` prove same facts."""
function same(left::State, right::State)::Bool
    (same(left.proven, right.proven) && length(left.stored) == length(right.stored)) ||
        return false
    for (slot, branch) in left.stored
        haskey(right.stored, slot) || return false
        other = right.stored[slot]
        (
            same(branch.when_true, other.when_true) &&
            same(branch.when_false, other.when_false)
        ) || return false
    end
    return true
end

"""Keep active proof if it implies tested proof. Each proof cites its own type test."""
function keep_narrower(active::Proof, tested::Proof)::Proof
    return active.type <: tested.type ? active : tested
end

"""`proven` with `slot` narrowed by test of `type` at statement `test`."""
function narrowed(proven::Proven, slot::Integer, type::Type, test::Integer)::Proven
    updated = copy(proven)
    tested = Proof((type=type, test=test))
    updated[slot] = keep_narrower(get(proven, slot, tested), tested)
    return updated
end

"""`proven` and facts of `outcome` together; `Never` stays."""
function combined(
    proven::Dict{<:Integer,<:NamedTuple{(:type, :test),<:Tuple{Type,Integer}}},
    outcome::Outcome.Type,
)::Outcome.Type
    return @match outcome begin
        Outcome.Proves(facts) => Outcome.Proves(mergewith(keep_narrower, proven, facts))
        Outcome.Never() => outcome
    end
end

"""`outcome` without facts about `slot`, which assignment replaces."""
function forget(outcome::Outcome.Type, slot::Integer)::Outcome.Type
    return @match outcome begin
        Outcome.Proves(facts) =>
            haskey(facts, slot) ? Outcome.Proves(delete!(copy(facts), slot)) : outcome
        Outcome.Never() => outcome
    end
end

"""State at each successor `next => outcome` of branch, with variable conditions `stored`; successor branch never takes gets none."""
function branch_states(
    branches::Tuple{Vararg{Pair{<:Integer,Outcome.Type}}}, stored::AbstractStoredConditions
)::Vector{Pair{Int,State}}
    found = Pair{Int,State}[]
    for (next, outcome) in branches
        @match outcome begin
            Outcome.Proves(proven) => push!(found, next => (proven=proven, stored=stored))
            Outcome.Never() => nothing
        end
    end
    return found
end

"""Type of variable `slot` before statement: type assignment earlier in block gives, else type at start of block."""
function slot_type(
    table::AbstractVector{CC.VarState},
    assigned::AbstractDict{<:Integer,<:Type},
    slot::Integer,
)::Type
    Base.require_one_based_indexing(table)
    return get(() -> CC.widenconst(table[slot].typ), assigned, slot)
end

"""
Variable, narrowed type and test result that narrows, for type test `call`: `x isa T`, `x !== nothing`,
`x === nothing`, `isnothing(x)`. `nothing` for other call, or test that narrows nothing. Narrowed type `Union{}`
means test never gives that result here: lowering reads `x === nothing` again on its own true branch.
"""
function type_test(
    code::Core.CodeInfo,
    call::Expr,
    parameters::Vector{CC.VarState},
    table::Vector{CC.VarState},
    assigned::AbstractDict{<:Integer,<:Type},
)::Union{Nothing,@NamedTuple{slot::Int,type::Type,holds::Bool}}
    Base.require_one_based_indexing(table)
    callee = code_argextype(call.args[1], code, parameters)
    callee isa Core.Const || return nothing
    arguments = Any[resolved(code, argument) for argument in call.args[2:end]]
    test, slots = callee.val, findall(argument -> argument isa Core.SlotNumber, arguments)
    length(slots) == 1 || return nothing
    slot = arguments[only(slots)].id
    current = slot_type(table, assigned, slot)
    if test === isa && length(arguments) == 2 && only(slots) == 1
        tested = code_argextype(call.args[3], code, parameters)
        tested isa Core.Const || return nothing
        tested.val isa Type || return nothing
        type, holds = typeintersect(current, tested.val), true
    elseif (test === (===) || test === (!==)) && length(arguments) == 2
        code_argextype(call.args[1 + (3 - only(slots))], code, parameters) ==
        Core.Const(nothing) || return nothing
        type, holds = Base.nonnothingtype(current), test === (!==)
    elseif test === isnothing && length(arguments) == 1
        type, holds = Base.nonnothingtype(current), false
    else
        return nothing
    end
    return type == current ? nothing : (slot=slot, type=type, holds=holds)
end

"""
What `condition` proves when true and when false, as of statement `index`: type test, its negation, or variable that
holds condition. Test statement is `condition` itself when it is call expression.
"""
function outcomes(
    code::Core.CodeInfo,
    condition::Any,
    index::Integer,
    state::State,
    parameters::Vector{CC.VarState},
    table::Vector{CC.VarState},
    assigned::AbstractDict{<:Integer,<:Type},
)::BranchOutcomes
    current = Outcome.Proves(state.proven)
    unchanged = (when_true=current, when_false=current)
    if condition isa Core.SSAValue
        index, condition = condition.id, code.code[condition.id]
    end
    if condition isa Core.SlotNumber
        branch = get(state.stored, condition.id, nothing)
        isnothing(branch) && return unchanged
        return (
            when_true=combined(state.proven, branch.when_true),
            when_false=combined(state.proven, branch.when_false),
        )
    end
    condition === true && return (when_true=current, when_false=Outcome.Never())
    condition === false && return (when_true=Outcome.Never(), when_false=current)
    call = statement_call(condition)
    isnothing(call) && return unchanged
    if code_argextype(call.args[1], code, parameters) == Core.Const(!) &&
        length(call.args) == 2
        branch = outcomes(code, call.args[2], index, state, parameters, table, assigned)
        return (when_true=branch.when_false, when_false=branch.when_true)
    end
    tested = type_test(code, call, parameters, table, assigned)
    isnothing(tested) && return unchanged
    proven =
        tested.type === Union{} ? Outcome.Never() :
        Outcome.Proves(narrowed(state.proven, tested.slot, tested.type, index))
    return tested.holds ? (when_true=proven, when_false=current) :
           (when_true=current, when_false=proven)
end

"""Push to `found` slots `statement` reads as values: call arguments, assigned value, condition, returned value."""
function read_slots!(found::AbstractVector{<:Integer}, statement::Any)::Nothing
    if statement isa Core.SlotNumber
        push!(found, statement.id)
    elseif statement isa Expr &&
        statement.head in (:call, :invoke, :new, :foreigncall, :(=))
        foreach(
            argument -> read_slots!(found, argument),
            statement.head === :(=) ? statement.args[2:2] : statement.args,
        )
    elseif statement isa Core.GotoIfNot
        read_slots!(found, statement.cond)
    elseif statement isa Core.ReturnNode && isdefined(statement, :val)
        read_slots!(found, statement.val)
    end
    return nothing
end

"""
Run of block `block` from `state`: state at start of each successor. Pushes reads that lose narrowing to `losses`.
Call that never returns ends block.
"""
function transfer!(
    losses::AbstractVector{<:Loss},
    code::Core.CodeInfo,
    flow::Flow,
    parameters::Vector{CC.VarState},
    block::Integer,
    state::State,
)::Vector{Pair{Int,State}}
    table = flow.tables[block]
    proven, stored, assigned = copy(state.proven), copy(state.stored), Dict{Int,Type}()
    for index in flow.graph.blocks[block].stmts
        statement = code.code[index]
        slots = Int[]
        read_slots!(slots, statement)
        for slot in slots
            haskey(proven, slot) || continue
            proof = proven[slot]
            found = slot_type(table, assigned, slot)
            found <: proof.type ||
                push!(losses, Loss(proof.test, index, slot, proof.type, found))
        end
        current = (proven=proven, stored=stored)
        if statement isa Core.GotoIfNot
            branch = outcomes(
                code, statement.cond, index, current, parameters, table, assigned
            )
            target = CC.block_for_inst(flow.graph, statement.dest)
            return branch_states(
                (block + 1 => branch.when_true, target => branch.when_false), stored
            )
        elseif statement isa Core.GotoNode
            return [CC.block_for_inst(flow.graph, statement.label) => current]
        elseif statement isa Core.ReturnNode
            return Pair{Int,State}[]
        elseif statement isa Core.EnterNode && statement.catch_dest != 0
            # Handler runs after any statement of `try` body, so it proves nothing.
            return [
                block + 1 => current,
                CC.block_for_inst(flow.graph, statement.catch_dest) =>
                    (proven=Proven(), stored=StoredConditions()),
            ]
        elseif statement isa Expr &&
            statement.head === :(=) &&
            statement.args[1] isa Core.SlotNumber
            slot = statement.args[1].id
            branch = outcomes(
                code, statement.args[2], index, current, parameters, table, assigned
            )
            delete!(proven, slot)
            for (other, previous) in stored
                stored[other] = (
                    when_true=forget(previous.when_true, slot),
                    when_false=forget(previous.when_false, slot),
                )
            end
            if CC.widenconst(code.ssavaluetypes[index]) <: Bool
                stored[slot] = (
                    when_true=forget(branch.when_true, slot),
                    when_false=forget(branch.when_false, slot),
                )
            else
                delete!(stored, slot)
            end
            assigned[slot] = CC.widenconst(code.ssavaluetypes[index])
        end
        statement isa Expr &&
            code.ssavaluetypes[index] === Union{} &&
            return Pair{Int,State}[]
    end
    return block < length(flow.graph.blocks) ?
           [block + 1 => (proven=proven, stored=stored)] : Pair{Int,State}[]
end

"""
Reads of typed `code` that lose narrowing type test proves, first read per test. Scan runs to fixed point, then once
more to collect reads.
"""
function losses(
    code::Core.CodeInfo, flow::Flow, parameters::Vector{CC.VarState}
)::Vector{<:Loss}
    blocks = flow.graph.blocks
    (
        length(flow.tables) == length(blocks) &&
        last(blocks[end].stmts) == length(code.code)
    ) || error("control flow graph does not cover typed code")
    states = Union{Nothing,State}[nothing for _ in flow.graph.blocks]
    states[1] = (proven=Proven(), stored=StoredConditions())
    pending, ignored = [1], PlainLoss[]
    while !isempty(pending)
        block = popfirst!(pending)
        isempty(flow.tables[block]) && continue
        for (next, state) in
            transfer!(ignored, code, flow, parameters, block, something(states[block]))
            previous = states[next]
            met = isnothing(previous) ? state : meet(previous, state)
            !isnothing(previous) && same(met, previous) && continue
            states[next] = met
            next in pending || push!(pending, next)
        end
    end
    found = PlainLoss[]
    for (block, state) in enumerate(states)
        isnothing(state) ||
            isempty(flow.tables[block]) ||
            transfer!(found, code, flow, parameters, block, state)
    end
    return unique!(loss -> loss.test, sort!(found; by=loss -> loss.read))
end

"""
Guard around type test: `term` holds test and its negations, `chain` of `&&` or `||` holds term, `statement` branches on
chain value (chain itself when no guard form matches), and `split` is guard text with one guard per term, or `none`.
"""
@concrete struct Guard
    term <: JS.TreeNode{<:JS.AbstractSyntaxData}
    chain <: JS.TreeNode{<:JS.AbstractSyntaxData}
    statement <: JS.TreeNode{<:JS.AbstractSyntaxData}
    split <: Option{<:AbstractString}
end

"""Guard of one chain `term` with `exit` text: `x isa T || exit`; negation drops, `!isnothing(x)` gives `isnothing(x) && exit`."""
guard_text(file::SyntaxFile, term::SyntaxNode, exit::AbstractString)::String =
    negation(term) ? "$(source(file, children_of(term)[2])) && $exit" :
    "$(source(file, term)) || $exit"

"""
Guard around type test `node` (`Guard`); `nothing` when node is outside chain. Guard forms: `(a && b) || exit` and
`if !(a && b) exit end`; lowering branches on `||` chain directly, so it keeps narrowing. Split needs guard as own
statement whose value goes unused, with `exit` that leaves block and no comment inside. Term binds tighter than `||`
unless grouping parentheses wrap it, and `source` keeps those.
"""
function guard(file::SyntaxFile, node::SyntaxNode)::Union{Nothing,Guard}
    term = node
    while negation(parent_of(term))
        term = parent_of(term)
    end
    chain = parent_of(term)
    (isnothing(chain) || !(kind_name(chain) in ("&&", "||"))) && return nothing
    while kind_name(parent_of(chain)) == kind_name(chain)
        chain = parent_of(chain)
    end
    outer = parent_of(chain)
    if kind_name(chain) == "&&" &&
        kind_name(outer) == "||" &&
        children_of(outer)[1] === chain
        statement, exit = outer, children_of(outer)[2]
    elseif kind_name(chain) == "&&" &&
        negation(outer) &&
        kind_name(parent_of(outer)) == "if" &&
        length(children_of(parent_of(outer))) == 2 &&
        length(children_of(children_of(parent_of(outer))[2])) == 1
        statement, exit = parent_of(outer),
        only(children_of(children_of(parent_of(outer))[2]))
    else
        return Guard(term, chain, chain, none(String))
    end
    whole = span(file, statement)
    splits =
        discarded(statement) &&
        exits(exit) &&
        !haskey(file.groups, statement) &&
        !isnothing(owned_lines(file, whole)) &&
        isempty(comments_in(file, whole.first_byte:whole.last_byte))
    splits || return Guard(term, chain, statement, none(String))
    indent = file.text[line_start(file, whole.first_byte):prevind(
        file.text, whole.first_byte
    )]
    exit_text = source(file, exit)
    lines = [guard_text(file, part, exit_text) for part in terms(chain)]
    # Inference gives `join` type `AnnotatedString` too.
    return Guard(term, chain, statement, some(join(lines, "\n" * indent)::String))
end

end
