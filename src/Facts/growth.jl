# Struct growth of `package` stage: structs that struct fix gives new type parameters, and code that names them.

"""Rules whose findings carry struct fix: opt-out of either keeps struct as source writes it."""
const FIELD_RULES = [Symbol("concrete-field"), Symbol("vague-field")]

"""
Add names of `grown` structs in `type` to `found`. Skip parameters of `Type{…}` and `Val{…}`.
Each grown struct name stands for `UnionAll` after its fix applies.
"""
function grown_names!(
    found::Vector{Core.TypeName},
    @nospecialize(type::Any),
    grown::AbstractSet{Core.TypeName},
)::Vector{Core.TypeName}
    isempty(grown) && return found
    if type isa UnionAll
        foreach(
            part -> grown_names!(found, part, grown),
            Any[type.var.lb, type.var.ub, type.body],
        )
    elseif type isa Union
        foreach(part -> grown_names!(found, part, grown), Any[type.a, type.b])
    elseif Base.isvarargtype(type)
        isdefined(type, :T) && grown_names!(found, type.T, grown)
    elseif type isa DataType && type.name !== Type.body.name && type.name !== Val.body.name
        type.name in grown &&
            !any(name -> name === type.name, found) &&
            push!(found, type.name)
        foreach(part -> grown_names!(found, part, grown), type.parameters)
    end
    return found
end

"""Whether `type` names struct of `grown` (`grown_names!`)."""
names_grown(@nospecialize(type::Any), grown::AbstractSet{Core.TypeName})::Bool =
    !isempty(grown_names!(Core.TypeName[], type, grown))

"""
Open invariant parameters in `type` that name `grown` structs. For example, `Vector{Span}` becomes `Vector{<:Span}`.
Open nested parameters from inside out. Keep `Tuple` and `Union` members in place. New variables nest inside old ones
of `type`; `ordered_variables` puts them in parameter order, so text reads `Pair{<:Leaf, <:Integer}`.
"""
function opened_grown(@nospecialize(type::Any), grown::AbstractSet{Core.TypeName})::Any
    names_grown(type, grown) || return type
    if type isa UnionAll
        binders, body = TypeVar[], type
        while body isa UnionAll
            original = body.var
            lower, upper = opened_grown(original.lb, grown),
            opened_grown(original.ub, grown)
            variable =
                lower === original.lb && upper === original.ub ? original :
                TypeVar(original.name, lower, upper)
            push!(binders, variable)
            body = variable === original ? body.body : body{variable}
        end
        opened = foldr(UnionAll, binders; init=opened_grown(body, grown))
        return opened isa UnionAll ? ordered_variables(opened) : opened
    end
    type isa Union && return Union{opened_grown(type.a, grown),opened_grown(type.b, grown)}
    Base.isvarargtype(type) &&
        return isdefined(type, :N) ? Vararg{opened_grown(type.T, grown),type.N} :
               Vararg{opened_grown(type.T, grown)}
    type <: Tuple && return Tuple{
        Any[opened_grown(parameter, grown) for parameter in type.parameters]...
    }
    variables = TypeVar[]
    parameters = map(type.parameters) do parameter
        names_grown(parameter, grown) || return parameter
        # Name starting `#` prints as `{<:Bound}`, as Julia prints anonymous parameters.
        push!(
            variables,
            TypeVar(Symbol("#s", length(variables) + 1), opened_grown(parameter, grown)),
        )
        return last(variables)
    end
    isempty(variables) && return type
    return foldr(UnionAll, variables; init=type.name.wrapper{parameters...})
end

"""
`field_problem` after struct fixes give `grown` structs new parameters. Direct references can become abstract, such as
`Union{Nothing, Span}`. Invariant references can lose their values, such as `Some{Span}`.
"""
function grown_problem(
    @nospecialize(type::Any), annotated::Bool, grown::AbstractSet{Core.TypeName}
)::Union{Nothing,FieldProblem.Type}
    problem = field_problem(type, annotated)
    isnothing(problem) || return problem
    return annotated && names_grown(type, grown) ? FieldProblem.Concrete() : nothing
end

"""Field writers with selector in argument two."""
const FIELD_WRITERS = Set{Symbol}([
    :setproperty!,
    :setfield!,
    :modifyproperty!,
    :modifyfield!,
    :swapproperty!,
    :swapfield!,
    :replaceproperty!,
    :replacefield!,
    :setpropertyonce!,
    :setfieldonce!,
])

"""Record property assignments in `target`. Descend into tuple destructuring."""
function written_targets!(found::AbstractSet{<:FieldName}, target::SyntaxNode)::Nothing
    kind = kind_name(target)
    if kind == "tuple"
        for part in children_of(target)
            written_targets!(found, part)
        end
    elseif kind == "."
        name = final_name(target)
        isnothing(name) || push!(found, name)
    end
    return nothing
end

"""
Field writes after construction in `files` (`FieldWrites`). Literal names and positions count as selectors.
Write call with other selector, as variable or `QuoteNode(:name)`, counts as computed.
"""
function written_fields(files::AbstractVector{<:SyntaxFile})::FieldWrites
    found, computed = Set{FieldName}(), false
    for file in files
        for kind in ("=", "op="), assignment in forms(file, kind)
            written_targets!(found, first(children_of(assignment)))
        end
        for call in forms(file, "macrocall")
            name = root_head(call)
            if name === Symbol("@atomicreplace")
                parts = children_of(call)
                length(parts) >= 3 && written_targets!(found, parts[end - 1])
            elseif name === Symbol("@atomic")
                parts = children_of(call)
                if length(parts) in (4, 5)
                    written_targets!(found, parts[end - 2])
                elseif length(parts) in (2, 3)
                    update = last(parts)
                    kind_name(update) == "call" &&
                        length(children_of(update)) == 3 &&
                        written_targets!(found, first(call_arguments(update)))
                end
            end
        end
        for call in forms(file, "call")
            parts = children_of(call)
            (length(parts) >= 3 && final_name(parts[1]) in FIELD_WRITERS) || continue
            selector = parts[3]
            kind = kind_name(selector)
            quoted =
                kind == "quote" && length(children_of(selector)) == 1 ?
                only(children_of(selector)) : nothing
            name =
                !isnothing(quoted) && kind_name(quoted) in ("Identifier", "var") ?
                final_name(quoted) : nothing
            if kind == "Integer" && selector.val isa Int
                push!(found, selector.val)
            elseif !isnothing(name)
                push!(found, something(name))
            else
                computed = true
            end
        end
    end
    return (selectors=found, computed=computed)
end

"""
Manual fix reasons for structs covered by field-rule opt-outs (`SyntaxFile.opt_outs`).
Any overlap keeps struct out of growth. Growth uses directives before registry validation.
Opt-out check reports unknown rule names.
"""
function opted_out(structs::AbstractVector{<:StructSite})::IdDict{Core.TypeName,String}
    found = IdDict{Core.TypeName,String}()
    for site in structs
        bytes = JS.first_byte(site.node):JS.last_byte(site.node)
        for read in site.file.opt_outs
            read isa OptOut || continue
            (!isdisjoint(read.rules, FIELD_RULES) && !isdisjoint(read.scope, bytes)) ||
                continue
            found[Base.unwrap_unionall(site.type).name] = "opt-out covers code fix edits, so apply it by hand"
        end
    end
    return found
end

"""
Compute fixed point of package struct growth. Exclude manual fixes, field-rule opt-outs and alias conflicts.
Growth can expose further field issues in holders. `written` holds field writes after construction (`written_fields`).
"""
function struct_growth(
    structs::AbstractVector{<:StructSite},
    written::AbstractFieldWrites,
    modules::AbstractVector{Module},
)::Growth
    grown, blocked = Base.IdSet{Core.TypeName}(), opted_out(structs)
    # Each round adds struct or blocks one; block starts growth again from fewer structs, so rounds stop by struct count
    # squared.
    for round in Iterators.countfrom(0)
        round <= (length(structs) + 1)^2 ||
            error("struct growth of $(length(structs)) structs reached no fixed point")
        issues = field_issues(structs, grown)
        joined = Base.IdSet{Core.TypeName}()
        for chosen in values(issue_groups(issues))
            site = first(chosen).site
            # Closure over `grown` would box it: loop reassigns it.
            parameters = Bool[needs_parameter(issue, grown) for issue in chosen]
            any(parameters) || continue
            isnothing(manual_reason(chosen, site, grown, written)) &&
                push!(joined, Base.unwrap_unionall(site.type).name)
        end
        # Blocked name stays blocked: conflict that holder brings would else drop and regrow its struct each round.
        for name in keys(blocked)
            delete!(joined, name)
        end
        merge!(blocked, alias_conflicts(modules, joined))
        for name in keys(blocked)
            delete!(joined, name)
        end
        # Closure over `grown` would box it: loop reassigns it.
        issetequal(joined, grown) &&
            return (grown=grown, issues=issues, written=written, blocked=blocked)
        grown = joined
    end
end

"""Names `where` clauses bind in method signature `signature`, outermost first."""
function signature_variables(@nospecialize(signature::Type))::Dict{Symbol,TypeVar}
    variables = Dict{Symbol,TypeVar}()
    while signature isa UnionAll
        variables[signature.var.name] = signature.var
        signature = signature.body
    end
    return variables
end

"""
Insert `<:` before invariant parameters in `node` naming `grown` structs. Resolve types in `mod` with `variables` in scope.
Open nested parameters from inside out. Skip bounds and `where` variables. Add grown names to `names`. `Type{X}` of grown
`X` opens too: trait method takes concrete type (`eltype(::Type{Countdown})` gets `Countdown{Int}`). Other parameters of
`Type` and `Val` hold one value and stay.
"""
function opening_edits!(
    edits::AbstractVector{<:Edit},
    names::AbstractVector{Core.TypeName},
    mod::Module,
    file::SyntaxFile,
    node::SyntaxNode,
    variables::AbstractDict{Symbol,TypeVar},
    grown::AbstractSet{Core.TypeName},
)::Nothing
    parts = children_of(node)
    kind = kind_name(node)
    kind == "<:" &&
        length(parts) == 1 &&
        return opening_edits!(edits, names, mod, file, parts[1], variables, grown)
    if kind == "where"
        resolved = annotation_value(
            mod, Meta.parse(source(file, node); raise=false), variables
        )
        isnothing(resolved) && return nothing
        inner = merge(variables, signature_variables(something(resolved)))
        body = node
        while kind_name(body) == "where"
            body = children_of(body)[1]
        end
        for bound in where_bounds(node)
            opening_edits!(edits, names, mod, file, bound, inner, grown)
        end
        return opening_edits!(edits, names, mod, file, body, inner, grown)
    end
    kind == "curly" || return nothing
    resolved = annotation_value(
        mod, Meta.parse(source(file, parts[1]); raise=false), variables
    )
    isnothing(resolved) && return nothing
    head = something(resolved)
    head === Val && return nothing
    if head === Type
        (length(parts) == 2 && kind_name(parts[2]) != "<:") || return nothing
        value = annotation_value(
            mod, Meta.parse(source(file, parts[2]); raise=false), variables
        )
        isnothing(value) && return nothing
        selected = something(value)
        # An already-parametric family still names the family after growth. Keep its exact type-object method.
        selected isa DataType || return nothing
        selected.name in grown || return nothing
        selected.name in names || push!(names, selected.name)
        start = span(file, parts[2]).first_byte
        push!(edits, Edit(Span(file.path, start, start - 1, Precision.exact), "<:"))
        return nothing
    end
    invariant = head isa Type && invariant_head(head)
    for parameter in parts[2:end]
        opening_edits!(edits, names, mod, file, parameter, variables, grown)
        invariant || continue
        kind_name(parameter) == "<:" && continue
        kind_name(parameter) == "Identifier" &&
            haskey(variables, Symbol(identifier_name(parameter))) &&
            continue
        value = annotation_value(
            mod, Meta.parse(source(file, parameter); raise=false), variables
        )
        isnothing(value) && continue
        found = grown_names!(Core.TypeName[], something(value), grown)
        isempty(found) && continue
        union!(names, found)
        start = span(file, parameter).first_byte
        push!(edits, Edit(Span(file.path, start, start - 1, Precision.exact), "<:"))
    end
    return nothing
end

"""Bound nodes of `where` clauses of definition head `head`: `X` of `T <: X`, outermost clause last."""
function where_bounds(head::SyntaxNode)::Vector{SyntaxNode}
    bounds = SyntaxNode[]
    while kind_name(head) in ("where", "::") && length(children_of(head)) >= 2
        if kind_name(head) == "where"
            for clause in children_of(head)[2:end],
                part in (kind_name(clause) == "braces" ? children_of(clause) : [clause])

                kind_name(part) == "<:" &&
                    length(children_of(part)) == 2 &&
                    push!(bounds, children_of(part)[2])
            end
        end
        head = children_of(head)[1]
    end
    return bounds
end

"""
Whether value at `::` node `node` converts to its type: result annotation, typed local or typed global (`x::T = v`,
`local x::T`). Typeassert, and argument or default argument of nested function, do not convert.
"""
function converting_annotation(node::JuliaSyntax.AbstractSyntaxNode)::Bool
    chain, owner = node, parent_of(node)
    destructured = false
    while !isnothing(owner) && kind_name(owner) in ("tuple", "parameters")
        destructured = true
        chain, owner = owner, parent_of(owner)
    end
    while !isnothing(owner) &&
          kind_name(owner) == "where" &&
          children_of(owner)[1] === chain
        chain, owner = owner, parent_of(owner)
    end
    isnothing(owner) && return false
    kind_name(owner) in ("local", "global") && return true
    kind_name(owner) == "function" &&
        return !destructured && children_of(owner)[1] === chain
    kind_name(owner) == "=" && children_of(owner)[1] === chain || return false
    holder = parent_of(owner)
    return isnothing(holder) || !(kind_name(holder) in ("call", "parameters", "tuple"))
end

"""Whether `convert` method in `world` takes grown form of `type`. Check elements of Base containers too."""
function converts_opened(
    @nospecialize(type::Type),
    grown::AbstractSet{Core.TypeName},
    @nospecialize(declared::Type),
    world::Integer,
)::Bool
    opened = opened_grown(type, grown)
    opened == type && return true
    call = Base.rewrap_unionall(Tuple{typeof(convert),Type{type},opened}, declared)
    Base.has_free_typevars(call) && return true
    match = Base._which(call; world, raise=false)
    isnothing(match) && return false
    match.method.module === Base && type isa DataType || return true
    if type.name === Tuple.name
        return all(type.parameters) do parameter
            member = Base.unwrapva(parameter)
            member isa TypeVar ||
                (member isa Type && converts_opened(member, grown, declared, world))
        end
    end
    if type.name in (
        Base.unwrap_unionall(Array).name,
        Base.unwrap_unionall(AbstractArray).name,
        NAMED_TUPLE,
    )
        element = type.parameters[type.name === NAMED_TUPLE ? 2 : 1]
        return element isa TypeVar || converts_opened(element, grown, declared, world)
    end
    return true
end

"""
Whether converting annotation `node` keeps old type. Unresolved types stay.
Bind static parameters from `declared`. Look up `convert` in `world`, for tuple and array elements too.
"""
function converts_grown(
    mod::Module,
    file::SyntaxFile,
    node::JuliaSyntax.AbstractSyntaxNode,
    variables::AbstractDict{Symbol,TypeVar},
    grown::AbstractSet{Core.TypeName},
    @nospecialize(declared::Type),
    world::Integer,
)::Bool
    value = annotation_value(mod, Meta.parse(source(file, node); raise=false), variables)
    isnothing(value) && return true
    type = something(value)
    type isa Type || return true
    return converts_opened(type, grown, declared, world)
end

"""Visit annotation forms in `node`. Skip macro arguments and quoted code. Visit interpolation evaluated in current scope."""
function visit_annotations(visit::F, node::SyntaxNode, quotes::Integer)::Nothing where {F}
    kind = kind_name(node)
    kind == "macrocall" && return nothing
    parts = children_of(node)
    quotes == 0 && kind == "::" && !isempty(parts) && visit(node)
    inner = if kind == "quote"
        quotes + 1
    elseif kind == "\$"
        max(quotes - 1, 0)
    else
        quotes
    end
    for child in parts
        visit_annotations(visit, child, inner)
    end
    return nothing
end

"""Names bound in each function of `file`. Include local bindings and static parameters of nested definitions."""
function annotation_locals(file::SyntaxFile)::IdDict{SyntaxNode,Set{Symbol}}
    found = IdDict{SyntaxNode,Set{Symbol}}()
    for binding in file.bindings
        binding.kind in (BindingKind.parameter, BindingKind.assignment, BindingKind.loop) ||
            continue
        name = Symbol(something(identifier_name(binding.name)))
        for owner in ancestors(binding.name)
            kind_name(owner) == "function" && push!(get!(Set{Symbol}, found, owner), name)
        end
    end
    for definition in forms(file, "function")
        head = first(children_of(definition))
        names = Symbol[]
        while kind_name(head) in ("where", "::") && length(children_of(head)) >= 2
            if kind_name(head) == "where"
                for clause in children_of(head)[2:end],
                    part in
                    (kind_name(clause) == "braces" ? children_of(clause) : (clause,))

                    target =
                        kind_name(part) in ("<:", ">:") && !isempty(children_of(part)) ?
                        first(children_of(part)) : part
                    name = identifier_name(target)
                    isnothing(name) || push!(names, Symbol(name))
                end
            end
            head = first(children_of(head))
        end
        isempty(names) && continue
        for owner in ancestors(definition)
            kind_name(owner) == "function" && union!(get!(Set{Symbol}, found, owner), names)
        end
    end
    return found
end

"""Whether type syntax at `node` can read local binding in place of module binding."""
function reads_annotation_local(
    file::SyntaxFile, node::JuliaSyntax.AbstractSyntaxNode, locals::AbstractSet{Symbol}
)::Bool
    isempty(locals) && return false
    return any(in(locals), type_identifiers(Meta.parse(source(file, node); raise=false)))
end

"""
Build repair units for invariant parameters naming `grown` structs. Check argument, bound, and body annotations.
Result annotations and typed locals keep old types when `converts_grown` finds conversion support.
Open type assertions with resolvable type names. Skip assertions with locally bound type names.
Each unit holds `<:` insertions and grown names they cover.
"""
function annotation_units(
    package::PackageFacts, grown::AbstractSet{Core.TypeName}
)::Vector{@NamedTuple{edits::Vector{Edit{String}},names::Vector{Core.TypeName}}}
    units = @NamedTuple{edits::Vector{Edit{String}}, names::Vector{Core.TypeName}}[]
    seen = Base.IdSet{SyntaxNode}()
    function add!(
        mod::Module,
        file::SyntaxFile,
        node::SyntaxNode,
        variables::AbstractDict{Symbol,TypeVar},
    )::Nothing
        node in seen && return nothing
        push!(seen, node)
        edits, names = Edit{String}[], Core.TypeName[]
        opening_edits!(edits, names, mod, file, node, variables, grown)
        isempty(edits) || push!(units, (edits=edits, names=names))
        return nothing
    end
    walked = Base.IdSet{SyntaxNode}()
    local_index = Dict{String,IdDict{SyntaxNode,Set{Symbol}}}()
    no_locals = Set{Symbol}()
    for site in [package.methods; package.keyword_bodies]
        parts = isnothing(site.node) ? nothing : signature(site.node)
        isnothing(parts) && continue
        mod, definition = site.method.module, something(site.node)
        variables = signature_variables(site.method.sig)
        for argument in parts.arguments, annotation in argument_annotations(argument)
            add!(mod, site.file, annotation, variables)
        end
        foreach(
            bound -> add!(mod, site.file, bound, variables),
            where_bounds(children_of(definition)[1]),
        )
        definition in walked && continue
        push!(walked, definition)
        locals = get!(local_index, site.file.path) do
            annotation_locals(site.file)
        end
        bindings = get(locals, definition, no_locals)
        visit_annotations(definition, 0) do node
            annotated = children_of(node)
            annotation = last(annotated)
            annotation in seen && return nothing
            reads_annotation_local(site.file, annotation, bindings) && return nothing
            length(annotated) == 2 &&
                converting_annotation(node) &&
                converts_grown(
                    mod,
                    site.file,
                    annotation,
                    variables,
                    grown,
                    site.method.sig,
                    package.world,
                ) &&
                return nothing
            add!(mod, site.file, annotation, variables)
        end
    end
    for site in package.structs
        body = Base.unwrap_unionall(site.type)
        header = children_of(site.node)[1]
        kind_name(header) == "<:" && (header = children_of(header)[1])
        kind_name(header) == "curly" || continue
        variables = Dict{Symbol,TypeVar}(
            variable.name => variable for
            variable in body.parameters if variable isa TypeVar
        )
        for parameter in children_of(header)[2:end]
            kind_name(parameter) == "<:" &&
                length(children_of(parameter)) == 2 &&
                add!(body.name.module, site.file, children_of(parameter)[2], variables)
        end
    end
    return units
end

"""NamedTuple type name: conversion to opened NamedTuple checks its element types (`converts_opened`)."""
const NAMED_TUPLE = Base.unwrap_unionall(NamedTuple).name

"""
Text of method for calls of `alias`: `(::Type{Runs})(arguments::Any...; keywords...)::Runs` calls old type `closed`
(`Vector{Run}`). `type_word` and `any_word` name `Type` and `Any` in alias module. Argument names avoid type names.
"""
function builder_text(
    alias::Symbol,
    closed::AbstractString,
    type_word::AbstractString,
    any_word::AbstractString,
)::String
    used = Set{Symbol}(type_identifiers(Meta.parse(closed; raise=false)))
    push!(used, alias)
    unshadowed(stem::Symbol)::Symbol =
        stem in used ?
        first(
            option for
            option in (Symbol(stem, index) for index in Iterators.countfrom(2)) if
            option ∉ used
        ) : stem
    arguments, keywords, name = unshadowed(:arguments),
    unshadowed(:keywords),
    name_text(alias)
    return "(::$type_word{$name})($arguments::$any_word...; $keywords...)::$name = ($closed)($arguments...; $keywords...)"
end

"""
Whether identifier `node` uses its value outside type syntax: call (`Runs()`), argument (`convert(Runs, x)`) or binding
(`ctor = Runs`). Annotation, type parameter, bound, `where`, `Runs[]`, import, export and own `const` definition name
type alone. Qualified name (`Boxes.Runs`) counts where it stands.
"""
function value_use(node::JuliaSyntax.AbstractSyntaxNode)::Bool
    child, parent = node, parent_of(node)
    while !isnothing(parent) &&
          kind_name(parent) in (".", "importpath") &&
          last(children_of(parent)) === child
        child, parent = parent, parent_of(parent)
    end
    isnothing(parent) && return false
    kind, parts = kind_name(parent), children_of(parent)
    # Renamed import can call alias under other name, outside `value_names`' symbol index.
    kind == "as" && return first(parts) === child
    kind in (
        "curly",
        "<:",
        ">:",
        "where",
        "importpath",
        "import",
        "using",
        "export",
        "public",
        ":",
    ) && return false
    kind == "::" && last(parts) === child && return false
    kind == "ref" && first(parts) === child && return false
    grand = parent_of(parent)
    kind == "=" &&
        first(parts) === child &&
        !isnothing(grand) &&
        kind_name(grand) == "const" &&
        return false
    return true
end

"""Names of `names` that identifier in `files` uses as value (`value_use`): alias that needs method for old type."""
function value_names(
    files::AbstractVector{<:SyntaxFile}, names::AbstractSet{Symbol}
)::Set{Symbol}
    used = Set{Symbol}()
    for file in files, node in leaves(file, "Identifier")
        name = node.val::Symbol
        name in names && value_use(node) && push!(used, name)
    end
    return used
end

"""Package aliases of `modules` that open once `grown` structs grow: old type and opened type (`opened_grown`)."""
function alias_candidates(
    modules::AbstractVector{Module}, grown::AbstractSet{Core.TypeName}
)::Vector{@NamedTuple{mod::Module,name::Symbol,type::Type,opened::Type}}
    candidates = @NamedTuple{mod::Module, name::Symbol, type::Type, opened::Type}[]
    isempty(grown) && return candidates
    for mod in modules, name in names(mod; all=true)
        (
            isdefinedglobal(mod, name) &&
            isconst(mod, name) &&
            !Base.isdeprecated(mod, name)
        ) || continue
        aliased_type = getglobal(mod, name)
        (aliased_type isa DataType || aliased_type isa Union) || continue
        opened = opened_grown(aliased_type, grown)
        opened == aliased_type ||
            push!(candidates, (mod=mod, name=name, type=aliased_type, opened=opened))
    end
    return candidates
end

"""
Grown structs that aliases of package `modules` keep from growing, with reason as clause after fix text. Aliases with
other old types that open to one type would need two methods of one signature: `Vector{Vector{Run}}` and
`Vector{Vector{<:Run}}`. Aliases of one type in several modules leave place of shared method unknown, since
`load_key` orders code of one module.
"""
function alias_conflicts(
    modules::AbstractVector{Module}, grown::AbstractSet{Core.TypeName}
)::IdDict{Core.TypeName,String}
    blocked = IdDict{Core.TypeName,String}()
    candidates = alias_candidates(modules, grown)
    # Broadcast over `Ref{Type}`: closure over type value compiles once per value.
    opened_types, old_types = Type[candidate.opened for candidate in candidates],
    Type[candidate.type for candidate in candidates]
    for (position, candidate) in enumerate(candidates)
        alike = opened_types .== Ref{Type}(candidate.opened)
        # Each group of aliases that open alike counts once, at its first member.
        findfirst(alike) == position || continue
        members = candidates[alike]
        aliases = join(("`$(name_text(member.name))`" for member in members), ", ")
        reason = if !all(old_types[alike] .== Ref{Type}(candidate.type))
            "then repair aliases $aliases by hand: they name other old types but open to one type"
        elseif length(unique(member.mod for member in members)) > 1
            "then repair aliases $aliases by hand: they lie in several modules, so method for old type has no known place"
        else
            nothing
        end
        isnothing(reason) && continue
        for member in members, name in grown_names!(Core.TypeName[], member.type, grown)
            blocked[name] = something(reason)
        end
    end
    return blocked
end

"""Whether type syntax names one of `aliases`. Include quoted member names in qualified paths."""
function reads_alias(@nospecialize(expression::Any), aliases::AbstractSet{Symbol})::Bool
    expression isa Symbol && return expression in aliases
    expression isa Expr || return false
    if expression.head === :. && length(expression.args) == 2
        member = last(expression.args)
        member isa QuoteNode &&
            member.value isa Symbol &&
            member.value in aliases &&
            return true
    end
    return any(argument -> reads_alias(argument, aliases), expression.args)
end

"""Names of type aliases that package `modules` define (`type_alias`). Imported names stay out."""
function package_alias_names(modules::AbstractVector{Module})::Set{Symbol}
    found = Set{Symbol}()
    for mod in modules, name in names(mod; all=true)
        # Deprecation check comes first: `getglobal` of deprecated binding throws under `--depwarn=error`.
        !Base.isdeprecated(mod, name) && type_alias(mod, name) && push!(found, name)
    end
    return found
end

"""
Print `type` in `mod` with `enclosed_text`. Print full names when text reads package alias of `aliases`
(`package_alias_names`). Package alias can open, or load after text that names it. Keep Base aliases.
"""
function unaliased_text(
    @nospecialize(type::Any), mod::Module, aliases::AbstractSet{Symbol}
)::String
    text = enclosed_text(type, mod)
    return reads_alias(Meta.parse(text; raise=false), aliases) ?
           enclosed_text(type, mod; aliases=false) : text
end

"""
Repair units of package aliases with `grown` struct at invariant parameter. Each unit opens its alias:
`const Runs = Vector{Run}` becomes `Vector{<:Run}` (`opened_grown`), so values with grown structs pass its annotations.
Public alias or alias that code uses as value (`value_names`) gains method for old type (`builder_text`): `Runs()`,
`ctor = Runs; ctor()` and `convert(Runs, Any[])` keep old value. Computed lookup can hide construction of private alias.
Other alias gets no method: conversion of value outside opened type throws (`f()::Runs = []`, `Int[]`).
Aliases that open to one type share one method. It follows first of their definitions in load order (`load_key`).
Definition must lie in module of alias.
`blocked`: grown names whose alias repair needs hand work, with reason as clause after fix text: method for old type
has no place after first definition.
"""
function alias_units(
    package::PackageFacts,
    files::AbstractVector{<:SyntaxFile},
    grown::AbstractSet{Core.TypeName},
)::@NamedTuple{
    units::Vector{@NamedTuple{edits::Vector{Edit{String}},names::Vector{Core.TypeName}}},
    blocked::IdDict{Core.TypeName,String},
}
    units, blocked = @NamedTuple{
        edits::Vector{Edit{String}}, names::Vector{Core.TypeName}
    }[],
    IdDict{Core.TypeName,String}()
    candidates = alias_candidates(package.modules, grown)
    isempty(candidates) && return (units=units, blocked=blocked)
    places = wide_aliases(files)
    called = value_names(files, Set{Symbol}(candidate.name for candidate in candidates))
    no_variables = Dict{Symbol,TypeVar}()
    seen, aliases = Base.IdSet{SyntaxNode}(), package_alias_names(package.modules)
    sites = @NamedTuple{
        candidate::Int,
        file::SyntaxFile,
        node::SyntaxNode,
        order::Vector{Int},
        text::String,
        builder::String,
    }[]
    for (index, candidate) in enumerate(candidates)
        mod, name, aliased_type = candidate.mod, candidate.name, candidate.type
        text, closed = unaliased_text(candidate.opened, mod, aliases),
        unaliased_text(aliased_type, mod, aliases)
        type_word = writable("Type", Type, mod, no_variables) ? "Type" : "Core.Type"
        any_word = writable("Any", Any, mod, no_variables) ? "Any" : "Core.Any"
        (
            writable(text, candidate.opened, mod, no_variables) &&
            writable(closed, aliased_type, mod, no_variables) &&
            writable(type_word, Type, mod, no_variables) &&
            writable(any_word, Any, mod, no_variables)
        ) || continue
        for file in files, node in forms(file, "const")
            (node in seen || !defines_alias(mod, file, node, name, aliased_type)) &&
                continue
            key = load_key(places, mod, file, node, false)
            isempty(key) && continue
            push!(seen, node)
            push!(
                sites,
                (
                    candidate=index,
                    file=file,
                    node=node,
                    order=key,
                    text=text,
                    builder=builder_text(name, closed, type_word, any_word),
                ),
            )
        end
    end
    # Growth leaves out structs with conflicting aliases (`alias_conflicts`): aliases that open alike share old type and module.
    sort!(sites; by=site -> site.order)
    opened_types = Type[candidates[site.candidate].opened for site in sites]
    for (position, first_site) in enumerate(sites)
        alike = opened_types .== Ref{Type}(opened_types[position])
        findfirst(alike) == position || continue
        names = grown_names!(Core.TypeName[], candidates[first_site.candidate].type, grown)
        builds = any(sites[alike]) do site
            candidate = candidates[site.candidate]
            candidate.type in package.public || candidate.name in called
        end
        insertion =
            builds ?
            insertion_after(first_site.file, first_site.node, [first_site.builder]) :
            nothing
        if builds && isnothing(insertion)
            for name in names
                blocked[name] = "then add method that builds old type of alias `$(name_text(candidates[first_site.candidate].name))` by hand"
            end
            continue
        end
        for site in sites[alike]
            definition = children_of(only(children_of(site.node)))[2]
            edits = [Edit(span(site.file, definition), site.text)]
            site === first_site && builds && push!(edits, something(insertion))
            push!(units, (edits=edits, names=names))
        end
    end
    return (units=units, blocked=blocked)
end

"""
Fix per struct node with growth issues. Process fields in source order. Each fix carries repairs for transitively
affected structs and annotations (`annotation_units`).
`concrete`: package depends on ConcreteStructs.jl (`concrete_structs`).
"""
function struct_fixes(
    package::PackageFacts, files::AbstractVector{<:SyntaxFile}, concrete::Bool
)::IdDict{SyntaxNode,PlainFix}
    grown = package.growth.grown
    groups = issue_groups(package.growth.issues)
    own = IdDict{SyntaxNode,PlainFix}(
        node =>
            struct_fix(chosen, first(chosen).site, concrete, grown, package.growth.written)
        for (node, chosen) in groups
    )
    # Struct whose aliases block its growth keeps old type: fix is manual (`alias_conflicts`).
    for (node, chosen) in groups
        reason = get(
            package.growth.blocked,
            Base.unwrap_unionall(first(chosen).site.type).name,
            nothing,
        )
        isnothing(reason) ||
            isempty(own[node].edits) ||
            (own[node] = manual_fix("$(own[node].text), $reason"))
    end
    isempty(grown) && return own
    # Struct order of issues: repairs come in same order each run.
    order, listed = SyntaxNode[], Base.IdSet{SyntaxNode}()
    for issue in package.growth.issues
        issue.site.node in listed ||
            (push!(listed, issue.site.node); push!(order, issue.site.node))
    end
    # Struct whose field names grown struct grows with it: holders by grown name.
    holders, names = IdDict{Core.TypeName,Vector{SyntaxNode}}(),
    IdDict{SyntaxNode,Core.TypeName}()
    for node in order
        names[node] = Base.unwrap_unionall(first(groups[node]).site.type).name
        isempty(own[node].edits) && continue
        for issue in groups[node], name in grown_names!(Core.TypeName[], issue.type, grown)
            push!(get!(Vector{SyntaxNode}, holders, name), node)
        end
    end
    aliases = alias_units(package, files, grown)
    annotations = [annotation_units(package, grown); aliases.units]
    users = IdDict{Core.TypeName,Vector{Int}}()
    for (index, unit) in enumerate(annotations), name in unit.names
        push!(get!(Vector{Int}, users, name), index)
    end
    fixes = IdDict{SyntaxNode,PlainFix}()
    for node in order
        fix = own[node]
        if isempty(fix.edits)
            fixes[node] = fix
            continue
        end
        # Breadth first from own struct: each struct that holds reached struct grows too.
        reached, queue, structs = Base.IdSet{Core.TypeName}([names[node]]),
        [names[node]],
        SyntaxNode[]
        while !isempty(queue)
            for holder in get(holders, popfirst!(queue), SyntaxNode[])
                names[holder] in reached && continue
                push!(reached, names[holder])
                push!(queue, names[holder])
                push!(structs, holder)
            end
        end
        # Fix that grows struct with blocked alias repair is manual: half of repair would break alias.
        reasons = unique!(
            String[
                aliases.blocked[name] for name in reached if haskey(aliases.blocked, name)
            ],
        )
        if !isempty(reasons)
            fixes[node] = manual_fix("$(fix.text), $(join(reasons, "; "))")
            continue
        end
        indices = sort!(
            unique!(Int[index for name in reached for index in get(users, name, Int[])])
        )
        repairs = Repair[(edits=own[holder].edits, rules=FIELD_RULES) for holder in structs]
        append!(
            repairs,
            Repair[(edits=annotations[index].edits, rules=Symbol[]) for index in indices],
        )
        owner = source(first(groups[node]).site.file, definition_name(node))
        fixes[node] =
            isempty(repairs) ? fix :
            Fix(
                "$(fix.text); repair package code that names `$owner`",
                fix.edits,
                fix.tier,
                repairs,
            )
    end
    return fixes
end
