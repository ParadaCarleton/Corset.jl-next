# Checks of loaded Corset code that self-lint cannot run yet.
# Boxed captures: closure over variable lowering cannot prove single assignment gets `Core.Box` and type `Any`.
# `@match` expands to `@goto`, so closure in function with `@match` boxes what it captures (F57 not in self-lint).

using Test: @test, @testset
using Corset: Corset
using Serialization: Serialization

"""Whether lowered `statement` makes `Core.Box`, directly or as right side of assignment."""
function boxes(statement::Any)::Bool
    statement isa Expr || return false
    statement.head === :(=) && return boxes(statement.args[2])
    return statement.head in (:new, :call) && any(
        argument -> argument == GlobalRef(Core, :Box) || argument === Core.Box,
        statement.args,
    )
end

"""`root` and every submodule it defines, depth first."""
function modules_of(root::Module)::Vector{Module}
    found = Module[root]
    for name in names(root; all=true)
        isdefined(root, name) || continue
        child = getfield(root, name)
        child isa Module &&
            child !== root &&
            parentmodule(child) === root &&
            append!(found, modules_of(child))
    end
    return found
end

"""File and line of each Corset method whose lowered code boxes captured variable."""
function boxed_methods()::Vector{String}
    found = String[]
    for holder in modules_of(Corset), name in names(holder; all=true)
        isdefined(holder, name) || continue
        callable = getfield(holder, name)
        callable isa Function || continue
        for method in methods(callable)
            parentmodule(method) === holder || continue
            any(boxes, Base.uncompressed_ast(method).code) &&
                push!(found, "$(method.file):$(method.line)")
        end
    end
    return unique!(found)
end

"""
Name of each constant of `holders` that code defines twice with other value. Julia keeps last value without warning,
so code of first file reads table of second. `export` after `const` adds partition with same value: it counts no
redefinition.
"""
function redefined_constants(holders::AbstractVector{Module})::Vector{String}
    found = String[]
    for holder in holders, name in names(holder; all=true)
        partition = convert(Core.Binding, GlobalRef(holder, name)).partitions
        first_value, changed = nothing, false
        while !isnothing(partition)
            if Base.binding_kind(partition) == Base.PARTITION_KIND_CONST
                changed |=
                    !isnothing(first_value) &&
                    something(first_value) !== partition.restriction
                isnothing(first_value) && (first_value = Some{Any}(partition.restriction))
            end
            partition = isdefined(partition, :next) ? partition.next : nothing
        end
        changed && push!(found, "$holder.$name")
    end
    return found
end

"""Constant that code exports after it binds it: binding gets second partition with same value."""
module ExportAfterConst
using Base: Base
const Alias = Base
export Alias
end

"""Constant that code binds twice with other value."""
module RedefinedConst
const Limit = 1
const Limit = 2
end

"""Stock serializer functions: they write no intrinsic function, so Corset code calls `Cache.serialized`."""
const STOCK_SERIALIZERS = (Serialization.serialize, Serialization.deserialize)

"""Task starts: `@spawn`, `@async` and `Task` start by `schedule`; `@threads` runs `threading_run`."""
const TASK_STARTS = (Base.schedule, Threads.threading_run)

"""Native interpreter infers over native code cache, which package images and session calls fill (`Interpreters`)."""
const NATIVE_INFERENCE = (Core.Compiler.NativeInterpreter,)

"""Whether lowered `statement` names one of `targets`, as global or as module property, at any depth."""
function names_target(statement::Any, targets::Tuple)::Bool
    # Identity, since `in` calls `==`: global `missing` (`@auto_hash_equals` output) gives `missing`.
    statement isa GlobalRef && return isdefined(statement.mod, statement.name) &&
           any(target -> getglobal(statement.mod, statement.name) === target, targets)
    statement isa Expr || return false
    statement.head === :call &&
        statement.args[1] == GlobalRef(Base, :getproperty) &&
        last(statement.args) in map(QuoteNode ∘ nameof, targets) &&
        return true
    return any(argument -> names_target(argument, targets), statement.args)
end

"""
File and line of each method of `holders` that names one of `targets`, closures included. `@generated` method without
fallback has no source: visit reaches its generator body as method of own. Code that generator returns holds names as
symbols, so it stays unscanned.
"""
function target_methods(holders::AbstractVector{Module}, targets::Tuple)::Vector{String}
    found = String[]
    Base.visit(Core.methodtable) do method
        method isa Method && method.module in holders || return nothing
        !isdefined(method, :source) && isdefined(method, :generator) && return nothing
        any(
            statement -> names_target(statement, targets),
            Base.uncompressed_ast(method).code,
        ) && push!(found, "$(method.file):$(method.line)")
    end
    return found
end

@testset "constant redefinitions" begin
    @test isempty(redefined_constants([ExportAfterConst]))
    @test redefined_constants([RedefinedConst]) == ["$RedefinedConst.Limit"]
    @test isempty(redefined_constants(modules_of(Corset)))
end

@testset "boxed captures" begin
    @test boxes(Expr(:(=), Core.SlotNumber(2), Expr(:new, GlobalRef(Core, :Box)))) &&
        !boxes(Expr(:call, GlobalRef(Base, :sum)))
    @test isempty(boxed_methods())
end

@testset "stock serializer" begin
    @test names_target(
        Expr(:call, GlobalRef(Serialization, :serialize), :x), STOCK_SERIALIZERS
    )
    @test names_target(
        Expr(
            :call,
            GlobalRef(Base, :getproperty),
            GlobalRef(Main, :Serialization),
            QuoteNode(:deserialize),
        ),
        STOCK_SERIALIZERS,
    )
    @test !names_target(
        Expr(:call, GlobalRef(Corset.Cache, :serialized), :x), STOCK_SERIALIZERS
    )
    @test !names_target(GlobalRef(Base, :missing), STOCK_SERIALIZERS)
    # `Cache` wraps stock serializer; every other module goes through it.
    @test !isempty(target_methods([Corset.Cache], STOCK_SERIALIZERS))
    @test isempty(
        target_methods(setdiff(modules_of(Corset), [Corset.Cache]), STOCK_SERIALIZERS)
    )
end

@testset "native inference" begin
    @test names_target(
        Expr(
            :call,
            GlobalRef(Base, :getproperty),
            GlobalRef(Corset.Inference, :CC),
            QuoteNode(:NativeInterpreter),
        ),
        NATIVE_INFERENCE,
    )
    @test isempty(target_methods(modules_of(Corset), NATIVE_INFERENCE))
end

@testset "task starts" begin
    # `Timings.spawn` starts every Corset task, so timed stage counts running time of each one.
    @test !isempty(target_methods([Corset.Timings], TASK_STARTS))
    # Effects engine compares callee with `threading_run` to model `@threads`; it starts no task.
    modeled = [
        "$(method.file):$(method.line)" for
        method in methods(Corset.Effects.Summaries.resolve)
    ]
    @test isempty(
        setdiff(
            target_methods(setdiff(modules_of(Corset), [Corset.Timings]), TASK_STARTS),
            modeled,
        ),
    )
end
