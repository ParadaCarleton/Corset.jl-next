using Test: @test, @testset, @test_throws
using Corset: Corset
using Corset.Narrowing: Narrowing, Flow, losses, meet, Outcome, Proven, same

"""Methods whose narrowing `Narrowing.losses` scans; `Main` callers see them through this module."""
module NarrowingCases
guarded(x) = ((x isa Expr && x.head === :call) || return nothing; x.args)
split_guard(x) = (x isa Expr || return nothing; x.head === :call || return nothing; x.args)
function block_guard(x)
    if !(x isa Expr) || !(x.head === :call)
        return nothing
    end
    return x.args
end
function looped(items::Vector{Any})
    total = 0
    for item in items
        (item isa Vector && !isempty(item)) || continue
        total += length(item)
    end
    return total
end
function retried(x, y)
    (x isa Expr && x.head === :call) || return nothing
    try
        x = y
        error("retry")
    catch
        return x.args
    end
end
function stored(entries::Union{Nothing,Vector{Int}})
    (
        missing_entries=entries === nothing || isempty(entries);
        missing_entries && return 0;
        first(entries)
    )
end
function paired(entries::Union{Nothing,Vector{Int}}, count)
    missing_entries = entries === nothing || !(count isa Int)
    missing_entries && return 0
    return first(entries) + count
end
reassigned(x, y) = ((x isa Expr && x.head === :call) || return nothing; x=y; x)
function restored(x, y)
    called = x isa Expr && x.head === :call
    x = y
    called || return nothing
    return x
end
dynamic(x, type::Type) = ((x isa type && x !== 1) || return nothing; x)
rejected(x) = ((x isa Expr && x.head === :call) || throw(ArgumentError("call")); x.args)
function fixed_branch(::Val{Enabled}, x) where {Enabled}
    Enabled && return x
    return nothing
end
end

"""Losses in `f` on argument types `arguments`, as (variable, narrowed type, found type)."""
function scanned(f::Function, arguments::Type...)::Vector{Tuple{Symbol,Type,Type}}
    (; instance, code, frame) = something(
        Corset.Inference.infer(only(methods(f)), Tuple{typeof(f),arguments...})
    )
    flow = Corset.Inference.block_flow(frame)
    return [
        (code.slotnames[loss.slot], loss.narrowed, loss.found) for
        loss in losses(code, flow, Core.Compiler.sptypes_from_meth_instance(instance))
    ]
end

@testset "guard lookup outside a chain" begin
    file = Corset.Syntax.parse_file(
        "guard.jl",
        "function standalone(x)\n    return x isa Expr\nend\n",
        Corset.Facts.Role.package,
    )
    test_node = only(
        filter(
            node -> Corset.Facts.infix_operator(node) == "isa",
            Corset.Facts.forms(file, "call"),
        ),
    )
    @test isnothing(Narrowing.guard(file, test_node))
end

@testset "split guard keeps parentheses around line break" begin
    file = Corset.Syntax.parse_file(
        "guard.jl",
        "function broken(x, a, b)\n    (x isa Expr && !(a\n        == b)) || return nothing\n    return x\nend\n",
        Corset.Facts.Role.package,
    )
    test_node = only(
        filter(
            node -> Corset.Facts.infix_operator(node) == "isa",
            Corset.Facts.forms(file, "call"),
        ),
    )
    @test startswith(
        Narrowing.guard(file, test_node).split,
        "if !(x isa Expr) || (a\n        == b)\n        return nothing\n",
    )
end

@testset "narrowing" begin
    cases = NarrowingCases
    @testset "guard value loses type test" begin
        @test scanned(cases.guarded, Any) == [(:x, Expr, Any)]
        @test scanned(cases.looped, Vector{Any}) == [(:item, Vector, Any)]
        @test scanned(cases.stored, Union{Nothing,Vector{Int}}) ==
            [(:entries, Vector{Int}, Union{Nothing,Vector{Int}})]
        @test scanned(cases.rejected, Any) == [(:x, Expr, Any)]
        # `entries === nothing` read again on its own true branch never gives `false`, so other path keeps `count` fact.
        @test scanned(cases.paired, Union{Nothing,Vector{Int}}, Any) ==
            [(:entries, Vector{Int}, Union{Nothing,Vector{Int}}), (:count, Int, Any)]
    end
    @testset "narrowing inference keeps" begin
        @test isempty(scanned(cases.split_guard, Any))
        # Form that fix writes.
        @test isempty(scanned(cases.block_guard, Any))
        @test isempty(scanned(cases.guarded, Expr))
        # Handler runs after assignment in `try` body, so test before `try` proves nothing there.
        @test isempty(scanned(cases.retried, Any, Any))
        @test isempty(scanned(cases.reassigned, Any, Any))
        # Assignment after stored condition ends what condition proves about variable.
        @test isempty(scanned(cases.restored, Any, Any))
        # Type in variable is no constant type test.
        @test isempty(scanned(cases.dynamic, Any, Type))
    end
    @testset "join" begin
        left = Proven(1 => (type=Int, test=3), 2 => (type=Expr, test=4))
        right = Proven(1 => (type=Float64, test=2))
        joined = only(values(meet(left, right)))
        @test joined.type == Union{Int,Float64}
        @test joined.test == 2
        left_outcome, right_outcome = Outcome.Proves(left), Outcome.Proves(right)
        @test meet(Outcome.Never(), right_outcome) === right_outcome
        @test meet(left_outcome, Outcome.Never()) === left_outcome
        @test same(meet(left_outcome, right_outcome), Outcome.Proves(meet(left, right)))
        # Outcomes come from vector: constant arguments let compiler fold `same`, so its lines never run.
        outcomes = Outcome.Type[Outcome.Never(), Outcome.Proves(Proven())]
        @test [same(one, other) for one in outcomes, other in outcomes] == [true false; false true]
    end
    @testset "branch uses named condition outcomes" begin
        code = only(code_lowered(cases.guarded, (Any,)))
        state = (proven=Proven(), stored=Narrowing.StoredConditions())
        parameters, table = Core.Compiler.VarState[], Core.Compiler.VarState[]
        assigned = Dict{Int,Type}()
        for (condition, next_block) in ((true, 2), (false, 3))
            branch = Narrowing.outcomes(
                code, condition, 1, state, parameters, table, assigned
            )
            edges = Narrowing.branch_states(
                (UInt(2) => branch.when_true, 3 => branch.when_false), state.stored
            )
            @test first(only(edges)) === next_block
        end
    end
    @testset "weaker tests preserve stronger type proof" begin
        narrow = Proven(2 => (type=Int, test=3))
        broader = Proven(2 => (type=Real, test=1))
        @test same(
            Narrowing.combined(narrow, Outcome.Proves(broader)), Outcome.Proves(narrow)
        )
        @test same(
            Narrowing.combined(broader, Outcome.Proves(narrow)), Outcome.Proves(narrow)
        )
        @test same(Narrowing.narrowed(narrow, 2, Real, 4), narrow)
        @test same(Narrowing.narrowed(broader, 2, Int, 3), narrow)
    end
    @testset "forget copies only proofs of assigned slot" begin
        facts = Proven(2 => (type=Int, test=3))
        outcome = Outcome.Proves(facts)
        @test Narrowing.forget(outcome, 4) === outcome
        @test same(Narrowing.forget(outcome, 2), Outcome.Proves(Proven()))
        @test haskey(facts, 2)
    end
    @testset "block tables are prepared for narrowing only" begin
        branch = cases.fixed_branch
        output = something(
            Corset.Inference.infer(
                only(methods(branch)), Tuple{typeof(branch),Val{true},Any}
            ),
        )
        compiler_tables = output.frame.bb_vartables
        @test any(isnothing, compiler_tables)
        flow = Corset.Inference.block_flow(output.frame)
        @test length(flow.tables) == length(compiler_tables)
        for (table, compiler_table) in zip(flow.tables, compiler_tables)
            @test isnothing(compiler_table) ? isempty(table) : table === compiler_table
        end
        @test isempty(
            losses(
                output.code, flow, Core.Compiler.sptypes_from_meth_instance(output.instance)
            ),
        )
    end
    @testset "graph must cover code" begin
        (; instance, code, frame) = something(
            Corset.Inference.infer(
                only(methods(cases.guarded)), Tuple{typeof(cases.guarded),Any}
            ),
        )
        flow = Corset.Inference.block_flow(frame)
        short = Flow(flow.graph, flow.tables[1:(end - 1)])
        @test_throws "control flow graph does not cover typed code" losses(
            code, short, Core.Compiler.sptypes_from_meth_instance(instance)
        )
    end
end
