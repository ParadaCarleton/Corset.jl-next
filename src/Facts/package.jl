# Facts of `package` stage (`architecture.md`): sites of package methods and structs, and argument uses.

using ConcreteStructs: @concrete
"""
Method package code defines, in analyzed `file`. `node` is its definition node, when exactly one definition of that
name starts on method line; `nothing` otherwise (`@eval` loops, macro output), and `span` then has line precision.
Parameters are explicit, so builder can give sites with and without node one type (`Package.method_site`).
"""
struct MethodSite{
    F<:SyntaxFile,N<:Union{Nothing,JuliaSyntax.TreeNode{<:JuliaSyntax.AbstractSyntaxData}}
}
    method::Method
    file::F
    node::N
    span::Span
end

"""`MethodSite` with concrete type parameters, for container elements."""
const PlainMethodSite = MethodSite{PlainSyntaxFile,Union{Nothing,SyntaxNode}}

"""
Struct package code defines, as written (`UnionAll` for parametric struct), and its `struct` form in analyzed `file`.
"""
@concrete struct StructSite
    type::Type
    file <: SyntaxFile
    node <: JuliaSyntax.TreeNode{<:JuliaSyntax.AbstractSyntaxData}
end

"""`StructSite` with concrete type parameters, for container elements."""
const PlainStructSite = StructSite{PlainSyntaxFile,SyntaxNode}

"""Problem with declared type of struct field: `Concrete` type, or `Vague` type (abstract or missing)."""
@data FieldProblem begin
    Concrete()
    Vague()
end

"""
Field of package struct whose declared type is not type parameter: `concrete-field` and `vague-field` read it.
`parameter` names new type parameter for fix, free in struct and its module.
"""
@concrete struct FieldIssue
    site <: StructSite
    field::Symbol
    node <: JuliaSyntax.TreeNode{<:JuliaSyntax.AbstractSyntaxData}
    # Declared type: `Type`, `TypeVar` or `Union`; `Any` written out, as rule allows.
    type::Any
    annotated::Bool
    problem::FieldProblem.Type
    parameter::Symbol
end

"""`FieldIssue` with concrete type parameters, for container elements."""
const PlainFieldIssue = FieldIssue{PlainStructSite,SyntaxNode}

"""Field selector by name or position."""
const FieldName = Union{Symbol,Int}

"""Wide form of `FieldName` for argument annotations."""
const AbstractFieldName = Union{Integer,Symbol}

"""
Field writes after construction (`written_fields`). `selectors`: field names and positions of writes
(`x.users = value`, `setfield!(x, 2, value)`); each stands for field of every struct. `computed`: some write call takes
selector from run-time value (`setfield!(x, name, value)`), so it can write every field.
"""
const FieldWrites = @NamedTuple{selectors::Set{FieldName}, computed::Bool}

"""Wide form of `FieldWrites` for argument annotations."""
const AbstractFieldWrites = NamedTuple{
    (:selectors, :computed),<:Tuple{AbstractSet{<:Union{Integer,Symbol}},Bool}
}

"""
Structs that struct fix gives new type parameters, and their field issues once it does (`package` stage fact).
`grown`: struct names. `issues`: field issues with grown structs (`field_issues`), source of every struct fix.
`written` holds field writes after construction (`written_fields`). `blocked` holds manual fix reasons for structs
excluded by opt-outs or alias conflicts (`opted_out`, `alias_conflicts`).
"""
const Growth = NamedTuple{
    (:grown, :issues, :written, :blocked),
    <:Tuple{
        IdSet{Core.TypeName},
        Vector{<:FieldIssue},
        @NamedTuple{selectors::Set{Union{Int64,Symbol}},computed::Bool},
        IdDict{Core.TypeName,String},
    },
}

"""
Use of package method argument that needs declared type (`package` stage fact): body stores argument into struct
field, or converts it (`convert`, result annotation), to type in `stored`; or reads property of argument named in
`properties` (`x.name`), or reads field of `fields` (`getfield(x, :name)`). Concrete type names field at position
(`getfield(x, 1)`); other type keeps position. Computed name names every field of each concrete member. `written`:
body passes argument to `!` function as container it writes (`push!`, `setindex!`, `map!` destination), so its
container parameters must stay exact.
Use is direct, through closure that captures argument, or through argument of package callee.
Closure field has type of value its capture site holds.
Blind spot: open callee, splat, vararg and keyword value; element of argument; argument that value holds (tuple,
named tuple, array, `Pair`, `Ref`); function argument that other call runs.
"""
@concrete struct ArgumentUse
    stored <: AbstractVector{Any}
    properties <: AbstractVector{Symbol}
    fields <: AbstractVector{<:Union{Integer,Symbol}}
    written::Bool
end

"""`ArgumentUse` with concrete type parameters, for container elements."""
const PlainArgumentUse = ArgumentUse{Vector{Any},Vector{Symbol},Vector{Union{Int64,Symbol}}}

"""`!` functions that change size or key set of collection (Base docstrings): loop over it can skip or repeat elements (F48)."""
const RESIZE_FUNCTIONS = Base.IdSet{Any}(
    Any[
        push!,
        pushfirst!,
        pop!,
        popfirst!,
        popat!,
        insert!,
        deleteat!,
        delete!,
        empty!,
        append!,
        prepend!,
        resize!,
        splice!,
        filter!,
        keepat!,
        unique!,
        merge!,
        mergewith!,
        union!,
        intersect!,
        setdiff!,
        symdiff!,
    ],
)

"""Call in `try` whose handler can swallow `MethodError`: method that holds it, its lowered `statement`, its callee."""
const GuardedCall = @NamedTuple{caller::Method, statement::Int, callee::Any}

"""
Package code that tests functions, types and callable objects for methods: new method changes what code does.
`values`: values reflection (`applicable`) tests, or guarded call gets through argument of package method.
`calls`: guarded calls of known callee. Such call changes only where it can lack method.
"""
const Probes = @NamedTuple{values::Base.IdSet{Any}, calls::Vector{GuardedCall}}

"""
Loaded package (`package` stage facts): package modules (root, submodules, loaded extensions; root first), values
public names reach, and sites of methods and structs package modules define in analyzed files.
`methods` keeps methods later definitions replaced; `overwrites` pairs each (earlier, later) by same signature.
`probed`: functions, types and callable objects package methods test for methods (`Probes`).
`uses`: arguments of package methods, by position, whose uses need declared container type (`ArgumentUse`).
`fields`: fields of `structs` whose declared type is not type parameter (`FieldIssue`).
`growth`: structs that struct fix gives new type parameters, and field issues once it does (`Growth`).
`keyword_bodies`: keyword body (`#f#1`) of each method in `methods` with keywords, at site of its definition. Code of
method with keywords runs there; `methods` keeps wrapper that fills defaults.
`world`: world age after package load. Rules look up dispatch and infer there (`matching_methods`, `invoked_method`,
`trait_type`), so methods that later stages define stay out.
"""
@concrete struct PackageFacts
    world <: Integer
    modules <: AbstractVector{Module}
    public <: AbstractSet{Any}
    methods <: AbstractVector{<:MethodSite}
    keyword_bodies <: AbstractVector{<:MethodSite}
    overwrites <: AbstractVector{<:Tuple{MethodSite,MethodSite}}
    structs <: AbstractVector{<:StructSite}
    fields <: AbstractVector{<:FieldIssue}
    growth <: NamedTuple{
        (:grown, :issues, :written, :blocked),
        <:Tuple{
            AbstractSet{Core.TypeName},
            AbstractVector{<:FieldIssue},
            NamedTuple{
                (:selectors, :computed),<:Tuple{AbstractSet{<:Union{Integer,Symbol}},Bool}
            },
            AbstractDict{Core.TypeName,<:AbstractString},
        },
    }
    probed <: NamedTuple{
        (:values, :calls),
        <:Tuple{
            AbstractSet{Any},
            AbstractVector{
                <:NamedTuple{(:caller, :statement, :callee),<:Tuple{Method,Integer,Any}}
            },
        },
    }
    uses <: AbstractDict{Method,<:AbstractDict{<:Integer,<:ArgumentUse}}
end

"""
Package facts of run without loaded package: no modules, methods or structs. World is current world, so rules that look
up Base methods before they walk package code still find them.
"""
PackageFacts()::PackageFacts = PackageFacts(
    Base.get_world_counter(),
    Module[],
    Base.IdSet{Any}(),
    PlainMethodSite[],
    PlainMethodSite[],
    Tuple{PlainMethodSite,PlainMethodSite}[],
    PlainStructSite[],
    PlainFieldIssue[],
    (
        grown=Base.IdSet{Core.TypeName}(),
        issues=PlainFieldIssue[],
        written=(selectors=Set{FieldName}(), computed=false),
        blocked=IdDict{Core.TypeName,String}(),
    ),
    (values=Base.IdSet{Any}(), calls=GuardedCall[]),
    IdDict{Method,Dict{Int,PlainArgumentUse}}(),
)

"""Methods that call of tuple type `signature` (callee type first) can reach in `world`, as `methods` orders them."""
function matching_methods(@nospecialize(signature::Type), world::UInt)::Vector{Method}
    matches = Base._methods_by_ftype(signature, -1, world)
    matches isa Vector || error("method lookup of $signature in world $world failed")
    return Method[(match::Core.MethodMatch).method for match in matches]
end

"""Method that `invoke` with tuple type `signature` (callee type first) runs in `world`, as `which` gives."""
invoked_method(@nospecialize(signature::Type), world::Integer)::Method =
    Base._which(signature; world).method

"""Property `name` of `object`, as `x.name` reads it: `property_kept` infers it with constant name."""
function property_read(object::Any, ::Val{name})::Any where {name}
    return getproperty(object, name)
end

"""Stored field `name` (or position) of `object`, as `getfield` reads it: package `getproperty` methods do not run."""
function field_read(object::Any, ::Val{name})::Any where {name}
    return getfield(object, name)
end

"""
Whether `read` (`property_read` or `field_read`) of `name` cannot throw for values of type `wide` outside `declared`, in
`world`. Inference answers for each `Union` member outside `declared`. Code reads values of `declared` already.
"""
function property_kept(
    read::Union{typeof(property_read),typeof(field_read)},
    @nospecialize(declared::Type),
    @nospecialize(wide::Type),
    name::AbstractFieldName,
    world::Integer,
)::Bool
    interp = Interpreter(world)
    for member in Base.uniontypes(wide)
        member <: declared ||
            Base.infer_exception_type(read, Tuple{member,Val{name}}; world, interp) ===
            Union{} ||
            return false
    end
    return true
end

"""
Module that creates binding `name` of `mod`, as `which(mod, name)` gives; `nothing` when `name` is undefined. Reads latest
world: Julia backdates constants, so package world shows later constants too.
"""
binding_owner(mod::Module, name::Symbol)::Union{Nothing,Module} =
    isdefined(mod, name) ? Base.binding_module(mod, name) : nothing
