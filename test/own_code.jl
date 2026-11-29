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
    return statement.head in (:new, :call) && any(argument -> argument == GlobalRef(Core, :Box) || argument === Core.Box, statement.args)
end

"""`root` and every submodule it defines, depth first."""
function modules_of(root::Module)::Vector{Module}
    found = Module[root]
    for name in names(root; all = true)
        isdefined(root, name) || continue
        child = getfield(root, name)
        child isa Module && child !== root && parentmodule(child) === root && append!(found, modules_of(child))
    end
    return found
end

"""File and line of each Corset method whose lowered code boxes captured variable."""
function boxed_methods()::Vector{String}
    found = String[]
    for holder in modules_of(Corset), name in names(holder; all = true)
        isdefined(holder, name) || continue
        callable = getfield(holder, name)
        callable isa Function || continue
        for method in methods(callable)
            parentmodule(method) === holder || continue
            any(boxes, Base.uncompressed_ast(method).code) && push!(found, "$(method.file):$(method.line)")
        end
    end
    return unique!(found)
end

"""
Name of each constant that Corset defines twice in one module. Julia keeps last value without warning, so code
of first file reads table of second.
"""
function redefined_constants()::Vector{String}
    found = String[]
    for holder in modules_of(Corset), name in names(holder; all = true)
        partition = convert(Core.Binding, GlobalRef(holder, name)).partitions
        count = 0
        while !isnothing(partition)
            count += Base.binding_kind(partition) == Base.PARTITION_KIND_CONST
            partition = isdefined(partition, :next) ? partition.next : nothing
        end
        count > 1 && push!(found, "$holder.$name")
    end
    return found
end

"""Stock serializer functions: they write no intrinsic function, so Corset code calls `Cache.serialized`."""
const STOCK_SERIALIZERS = (Serialization.serialize, Serialization.deserialize)

"""Whether lowered `statement` names stock serializer function, as global or as module property, at any depth."""
function names_stock_serializer(statement::Any)::Bool
    # Identity, since `in` calls `==`: global `missing` (`@auto_hash_equals` output) gives `missing`.
    statement isa GlobalRef && return isdefined(statement.mod, statement.name) && any(serializer -> getglobal(statement.mod, statement.name) === serializer, STOCK_SERIALIZERS)
    statement isa Expr || return false
    statement.head === :call && statement.args[1] == GlobalRef(Base, :getproperty) && last(statement.args) in (QuoteNode(:serialize), QuoteNode(:deserialize)) && return true
    return any(names_stock_serializer, statement.args)
end

"""
File and line of each method of `holders` that names stock serializer, closures included. `@generated` method without
fallback has no source: visit reaches its generator body as method of own. Code that generator returns holds names as
symbols, so it stays unscanned.
"""
function stock_serializer_methods(holders::AbstractVector{Module})::Vector{String}
    found = String[]
    Base.visit(Core.methodtable) do method
        method isa Method && method.module in holders || return
        !isdefined(method, :source) && isdefined(method, :generator) && return
        any(names_stock_serializer, Base.uncompressed_ast(method).code) && push!(found, "$(method.file):$(method.line)")
    end
    return found
end

@testset "constant redefinitions" begin
    @test isempty(redefined_constants())
end

@testset "boxed captures" begin
    @test boxes(Expr(:(=), Core.SlotNumber(2), Expr(:new, GlobalRef(Core, :Box)))) && !boxes(Expr(:call, GlobalRef(Base, :sum)))
    @test isempty(boxed_methods())
end

@testset "stock serializer" begin
    @test names_stock_serializer(Expr(:call, GlobalRef(Serialization, :serialize), :x))
    @test names_stock_serializer(Expr(:call, GlobalRef(Base, :getproperty), GlobalRef(Main, :Serialization), QuoteNode(:deserialize)))
    @test !names_stock_serializer(Expr(:call, GlobalRef(Corset.Cache, :serialized), :x))
    @test !names_stock_serializer(GlobalRef(Base, :missing))
    # `Cache` wraps stock serializer; every other module goes through it.
    @test !isempty(stock_serializer_methods([Corset.Cache]))
    @test isempty(stock_serializer_methods(setdiff(modules_of(Corset), [Corset.Cache])))
end
