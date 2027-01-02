# Constants that name plain types of generic package structs (`InferenceFacts.plain_types`): `abstract-element` fix
# writes them next to structs.

"""Definition in package file: form that holds it, and its load key in body of its module (`load_key`)."""
const DefinitionPlace = @NamedTuple{
    file::PlainSyntaxFile, node::SyntaxNode, loaded::Vector{Int}
}

"""Constant that names plain type, and place of its definition; `place` is `nothing` when package has constant already."""
const PlainName = @NamedTuple{alias::WideAlias, place::Union{Nothing,DefinitionPlace}}

"""
Plain types of generic package structs by struct name (`types`), their `sites`, constants for them (`found`, memo of
`plain_name!`), package definitions by name (`defined`), and alias memo of package files.
"""
const PlainNames = @NamedTuple{
    types::IdDict{Core.TypeName,Type},
    sites::IdDict{Core.TypeName,PlainStructSite},
    found::IdDict{Core.TypeName,Union{Nothing,PlainName}},
    defined::Dict{String,Vector{Tuple{PlainSyntaxFile,SyntaxNode}}},
    aliases::WideAliases,
}

"""Kinds of forms that define type or module."""
const DEFINING = ("struct", "abstract", "primitive", "module", "const", "macrocall")

"""
Name that form `node` of `file` defines: struct, `const Items = Vector{Item}`, or first argument of macro (`@enum Color
red`). `nothing` for other form.
"""
function defined_name(file::SyntaxFile, node::SyntaxNode)::Union{Nothing,String}
    kind, parts = kind_name(node), children_of(node)
    if kind == "const"
        assignment = first(parts)
        return kind_name(assignment) == "=" ?
               identifier_name(first(children_of(assignment))) : nothing
    elseif kind == "macrocall"
        named = length(parts) > 1 ? parts[2] : return nothing
        return identifier_name(kind_name(named) == "::" ? first(children_of(named)) : named)
    end
    return source(file, definition_name(node))
end

"""Statement that holds definition `node`: macro call (`@concrete struct`) and docstring belong to it."""
function defining_statement(node::SyntaxNode)::SyntaxNode
    while !isnothing(parent_of(node)) && kind_name(parent_of(node)) in ("macrocall", "doc")
        node = parent_of(node)
    end
    return node
end

"""Name of struct that plain `type` holds: union holds types of one struct."""
plain_struct(type::Type)::Core.TypeName = (first(Base.uniontypes(type))::DataType).name

"""
`PlainNames` of `package` in `files` for its plain `types`; no constant is searched yet. Type that names struct which
struct fix gives new parameters (`Growth`) drops: constant would lack them. Next fix round sees parameters.
"""
function plain_names(
    package::PackageFacts,
    files::AbstractVector{<:SyntaxFile},
    types::AbstractVector{<:Type},
)::PlainNames
    defined = Dict{String,Vector{Tuple{PlainSyntaxFile,SyntaxNode}}}()
    for file in files, kind in (isempty(types) ? () : DEFINING), node in forms(file, kind)
        name = defined_name(file, node)
        if !isnothing(name)
            push!(
                get!(Vector{Tuple{PlainSyntaxFile,SyntaxNode}}, defined, name), (file, node)
            )
        end
    end
    return (
        types=IdDict{Core.TypeName,Type}(
            plain_struct(type) => type for type in types if
            isdisjoint(type_names!(Core.TypeName[], type), package.growth.grown)
        ),
        sites=IdDict{Core.TypeName,PlainStructSite}(
            Base.unwrap_unionall(site.type).name => site for site in package.structs
        ),
        found=IdDict{Core.TypeName,Union{Nothing,PlainName}}(),
        defined=defined,
        aliases=wide_aliases(files),
    )
end

"""Constant of `owner` that holds `type`: `preferred` name first, then first name in order."""
function constant_name(owner::Module, type::Type, preferred::Symbol)::Union{Nothing,Symbol}
    for name in [preferred; sort!(names(owner; all=true))]
        if Base.isidentifier(name) &&
            isdefinedglobal(owner, name) &&
            !Base.isdeprecated(owner, name) &&
            type_alias(owner, name) &&
            getglobal(owner, name) === type
            return name
        end
    end
    return nothing
end

"""Names that type text `expression` reads from module around it: `Item` of `Vector{Item}`, `Kinds` of `Kinds.Name`."""
function read_names!(found::AbstractVector{Symbol}, expression::Any)::Vector{Symbol}
    if expression isa Symbol
        push!(found, expression)
    elseif Meta.isexpr(expression, :.)
        read_names!(found, first(expression.args))
    elseif Meta.isexpr(expression, :(::))
        read_names!(found, last(expression.args))
    elseif expression isa Expr
        foreach(argument -> read_names!(found, argument), expression.args)
    end
    return found
end

"""
Place after which constant with type `text` can follow struct of `site` in module `owner`: last definition in load order
of struct, names that `text` reads from `owner`, and constants that same fix defines (`parts`). `nothing` when Corset
cannot place one of them, or condition, loop or function around it can skip it.
"""
function constant_place(
    plains::PlainNames,
    owner::Module,
    site::StructSite,
    text::AbstractString,
    parts::AbstractVector{<:PlainName},
)::Union{Nothing,DefinitionPlace}
    placed(file::SyntaxFile, node::SyntaxNode)::DefinitionPlace =
        (file=file, node=node, loaded=load_key(plains.aliases, owner, file, node, true))
    places = DefinitionPlace[placed(site.file, defining_statement(site.node))]
    for name in unique!(read_names!(Symbol[], Meta.parse(text)))
        part = findfirst(part -> part.alias.wider === name, parts)
        if !isnothing(part) && !isnothing(parts[part].place)
            push!(places, something(parts[part].place))
        elseif isdefined(owner, name) && binding_owner(owner, name) === owner
            found = DefinitionPlace[
                placed(file, defining_statement(node)) for (file, node) in
                get(plains.defined, String(name), Tuple{PlainSyntaxFile,SyntaxNode}[])
            ]
            filter!(place -> !isempty(place.loaded), found)
            if length(unique!(place -> place.loaded, found)) != 1
                return nothing
            end
            push!(places, only(found))
        end
    end
    return any(place -> isempty(place.loaded), places) ? nothing :
           argmax(place -> place.loaded, places)
end

"""
Constant for plain type of generic struct `name`: one that module of struct has already (`constant_name`), else new
`Plain` constant that fix defines after struct (`constant_place`). Its text names plain types inside by their constants.
`nothing` when struct has no plain type, name is taken, or Corset cannot write or place type text.
"""
function plain_name!(plains::PlainNames, name::Core.TypeName)::Union{Nothing,PlainName}
    if haskey(plains.found, name)
        return plains.found[name]
    end
    plains.found[name] = nothing
    if !haskey(plains.types, name) || !haskey(plains.sites, name)
        return nothing
    end
    type, owner, constant = plains.types[name], name.module, Symbol("Plain", name.name)
    known = constant_name(owner, type, constant)
    if !isnothing(known)
        alias = (
            name=name.name,
            wider=something(known),
            type=type,
            expression=something(known),
            edits=Edit{String}[],
            loaded=Int[],
        )
        plains.found[name] = (alias=alias, place=nothing)
        return plains.found[name]
    elseif isdefinedglobal(owner, constant)
        return nothing
    end
    parts = PlainName[]
    for inner in type_names!(Core.TypeName[], type)
        part = inner.module === owner ? plain_name!(plains, inner) : nothing
        if !isnothing(part)
            push!(parts, something(part))
        end
    end
    no_variables = Dict{Symbol,TypeVar}()
    (; text, aliases) = aliased_naming(
        type_naming(type, owner, NO_IMPORTS),
        type,
        owner,
        AliasName[
            (
                text=String(part.alias.wider),
                type=part.alias.type,
                wide=isnothing(part.place) ? nothing : part.alias,
            ) for part in parts
        ],
        no_variables,
    )
    if !names_type(owner, text, type, aliases, Module[], no_variables)
        return nothing
    end
    place = constant_place(plains, owner, plains.sites[name], text, parts)
    held =
        type isa Union ? "of each type that package builds" :
        "with concrete type parameters"
    insertion =
        isnothing(place) ? nothing :
        insertion_after(
            place.file,
            place.node,
            [
                "\"\"\"`$(name.name)` $held, for container elements.\"\"\"",
                "const $constant = $text",
            ],
        )
    if isnothing(insertion)
        return nothing
    end
    alias = (
        name=name.name,
        wider=constant,
        type=type,
        expression=inlined_aliases(Meta.parse(text), aliases),
        # Constants that text names come first: edits at one place apply in this order.
        edits=unique!(
            Edit{String}[[edit for part in aliases for edit in part.edits]; insertion]
        ),
        loaded=something(place).loaded,
    )
    plains.found[name] = (alias=alias, place=place)
    return plains.found[name]
end

"""
Module that `path` of import statement that ran in `mod` names: each dot after first steps out of module, and names step
in. `nothing` for path without dots: it starts at other package.
"""
function import_source(
    mod::Module, file::SyntaxFile, path::SyntaxNode
)::Union{Nothing,Module}
    steps = children_of(path)
    dots = count(step -> kind_name(step) == ".", steps)
    if dots == 0
        return nothing
    end
    current = mod
    for _ in 2:dots
        current = parentmodule(current)
    end
    for step in steps[(dots + 1):end]
        current = getglobal(current, Symbol(source(file, step)))::Module
    end
    return current
end

"""Load place of constant of `plain` in struct module `owner`; `nothing` when Corset finds no sole definition."""
function constant_key(
    plains::PlainNames, plain::PlainName, owner::Module
)::Union{Nothing,PackageKey}
    if !isnothing(plain.place)
        (; file, node) = something(plain.place)
        return package_key(plains.aliases, file, node)
    end
    found = filter(
        ((file, node),) -> !isempty(load_key(plains.aliases, owner, file, node, true)),
        get(plains.defined, String(plain.alias.wider), Tuple{PlainSyntaxFile,SyntaxNode}[]),
    )
    return length(found) == 1 ? package_key(plains.aliases, only(found)...) : nothing
end

"""
Edit that adds constant of `plain` to import of its struct `name` in `mod`: `using ..Facts: Edit` becomes `using ..Facts:
Edit, PlainEdit`. `nothing` when `mod` has that name for other binding, imports struct by no such statement, or runs
import before constant exists.
"""
function constant_import(
    plains::PlainNames, plain::PlainName, name::Core.TypeName, mod::Module
)::Union{Nothing,Edit{String}}
    constant, defined = plain.alias.wider, constant_key(plains, plain, name.module)
    if isnothing(defined) || isdefined(mod, constant)
        return nothing
    end
    for file in plains.aliases.files,
        kind in ("using", "import"),
        statement in forms(file, kind)

        colon = first(children_of(statement))
        if kind_name(colon) != ":" ||
            isempty(load_key(plains.aliases, mod, file, statement, true)) ||
            import_source(mod, file, first(children_of(colon))) !== name.module
            continue
        end
        for entry in children_of(colon)[2:end]
            used = package_key(plains.aliases, file, statement)
            if source(file, entry) == string(name.name) &&
                !isnothing(used) &&
                used.root == defined.root &&
                defined.key < used.key
                stop = span(file, entry).last_byte
                return Edit(Span(file.path, stop + 1, stop, Precision.exact), ", $constant")
            end
        end
    end
    return nothing
end

"""
Text that names constant of `plain` of struct `name` in `mod`, with edit of import it needs (`constant_import`).
`nothing` when `mod` has no path to constant.
"""
function plain_use(
    plains::PlainNames, plain::PlainName, name::Core.TypeName, mod::Module
)::Union{Nothing,@NamedTuple{text::String,edits::Vector{Edit{String}}}}
    constant, owner = plain.alias.wider, name.module
    if mod === owner || (isdefined(mod, constant) && binding_owner(mod, constant) === owner)
        return (text=String(constant), edits=Edit{String}[])
    end
    path = module_path(owner, mod, module_handles(mod), NO_IMPORTS)
    if !isnothing(path)
        return (text="$(path.text).$constant", edits=Edit{String}[])
    end
    added = constant_import(plains, plain, name, mod)
    return isnothing(added) ? nothing : (text=String(constant), edits=[added])
end
