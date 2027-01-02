# Facts of `package` stage (`architecture.md`): sites of package methods and structs, and argument uses.

"""
Method package code defines, in analyzed `file`. `node` is its definition node, when exactly one definition of that
name starts on method line; `nothing` otherwise (`@eval` loops, macro output), and `span` then has line precision.
"""
struct MethodSite
    method::Method
    file::SyntaxFile
    node::Union{Nothing,SyntaxNode}
    span::Span
end

"""
Struct package code defines, as written (`UnionAll` for parametric struct), and its `struct` form in analyzed `file`.
`private` holds when `# corset: private` marks struct, or block or module around it (`private_starts`).
"""
struct StructSite
    type::Type
    file::SyntaxFile
    node::SyntaxNode
    private::Bool
end

"""
Use of package method argument that needs declared container type (`package` stage fact): body stores argument into
struct field, or converts it (`convert`, result annotation), to type in `stored`. Use is direct, through closure that
captures argument, or through argument of package callee. Blind spot: open callee, splat, vararg and keyword value; element of argument; argument that value holds (tuple,
named tuple, array, `Pair`, `Ref`); function argument that other call runs.
"""
struct ArgumentUse
    stored::Vector{Any}
end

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

"""
Loaded package (`package` stage facts): package modules (root, submodules, loaded extensions; root first), values
public names reach, and sites of methods and structs package modules define in analyzed files.
`methods` keeps methods later definitions replaced; `overwrites` pairs each (earlier, later) by same signature.
`probed`: functions, types and callable objects package methods test for methods; new method changes what code does.
`uses`: arguments of package methods, by position, whose uses need declared container type (`ArgumentUse`).
`keyword_bodies`: keyword body (`#f#1`) of each method in `methods` with keywords, at site of its definition. Code of
method with keywords runs there; `methods` keeps wrapper that fills defaults.
`world`: world age after package load. Rules look up dispatch and infer there (`matching_methods`, `invoked_method`,
`trait_type`), so methods that later stages define stay out.
"""
struct PackageFacts
    world::UInt
    modules::Vector{Module}
    public::Base.IdSet{Any}
    methods::Vector{MethodSite}
    keyword_bodies::Vector{MethodSite}
    overwrites::Vector{Tuple{MethodSite,MethodSite}}
    structs::Vector{StructSite}
    probed::Base.IdSet{Any}
    uses::IdDict{Method,Dict{Int,ArgumentUse}}
end

"""
Package facts of run without loaded package: no modules, methods or structs. World is current world, so rules that look
up Base methods before they walk package code still find them.
"""
PackageFacts()::PackageFacts = PackageFacts(
    Base.get_world_counter(),
    Module[],
    Base.IdSet{Any}(),
    MethodSite[],
    MethodSite[],
    Tuple{MethodSite,MethodSite}[],
    StructSite[],
    Base.IdSet{Any}(),
    IdDict{Method,Dict{Int,ArgumentUse}}(),
)

"""Methods that call of tuple type `signature` (callee type first) can reach in `world`, as `methods` orders them."""
function matching_methods(@nospecialize(signature::Type), world::UInt)::Vector{Method}
    matches = Base._methods_by_ftype(signature, -1, world)
    matches isa Vector || error("method lookup of $signature in world $world failed")
    return Method[(match::Core.MethodMatch).method for match in matches]
end

"""Whether call with `signature` reaches method in `world`, and each one it can reach belongs to Base."""
function reaches_base(@nospecialize(signature::Type), world::UInt)::Bool
    methods = matching_methods(signature, world)
    return !isempty(methods) &&
           all(method -> Base.moduleroot(method.module) === Base, methods)
end

"""Method that `invoke` with tuple type `signature` (callee type first) runs in `world`, as `which` gives."""
invoked_method(@nospecialize(signature::Type), world::UInt)::Method =
    Base._which(signature; world).method

"""
Module that creates binding `name` of `mod`, as `which(mod, name)` gives; `nothing` when `name` is undefined. Reads latest
world: Julia backdates constants, so package world shows later constants too.
"""
binding_owner(mod::Module, name::Symbol)::Union{Nothing,Module} =
    isdefined(mod, name) ? Base.binding_module(mod, name) : nothing
