# Field analysis of `package` stage: `FieldIssue` of each package struct field, built once per run.

"""Whether struct body `statement` is `@atomic` field declaration: macro writes no constructor."""
atomic_field(statement::SyntaxNode)::Bool =
    kind_name(statement) == "macrocall" &&
    leaf_value(children_of(statement)[1]) == "@atomic"

"""Whether macro wrappers of `definition` include `@concrete`, as written."""
function concrete_field_syntax(definition::JuliaSyntax.AbstractSyntaxNode)::Bool
    wrapper = parent_of(definition)
    while !isnothing(wrapper) && kind_name(wrapper) == "macrocall"
        final_name(first(children_of(wrapper))) === Symbol("@concrete") && return true
        wrapper = parent_of(wrapper)
    end
    return false
end

"""
Field name nodes of struct definition `definition`, `const`, `@atomic` and `@concrete` (`x <: T`) fields included; inner
constructors skipped.
`named` gives name of node, `nothing` for node that names no field: identifier name by default, so `var"name"` field
drops.
"""
function struct_fields(
    definition::JS.TreeNode{<:JS.AbstractSyntaxData}, named::Function=identifier_name
)::Vector{SyntaxNode}
    names = SyntaxNode[]
    for field in children_of(children_of(definition)[end])
        # `const` and `@atomic` field of mutable struct wrap its declaration.
        field = kind_name(field) == "const" ? children_of(field)[1] : field
        field = atomic_field(field) ? children_of(field)[end] : field
        node = kind_name(field) == "=" ? children_of(field)[1] : field
        kind = kind_name(node)
        if kind == "::" || (
            kind == "<:" &&
            length(children_of(node)) == 2 &&
            concrete_field_syntax(definition)
        )
            node = first(children_of(node))
        end
        isnothing(named(node)) || push!(names, node)
    end
    return names
end

"""
`type` with `where` variables in order of their parameters, so Julia prints `{<:Bound}` for each: widening nests new
variables inside old ones. Variable bound that names other variable keeps order; so does body other than `DataType`.
"""
function ordered_variables(type::Type)::Any
    variables, body = TypeVar[], type
    while body isa UnionAll
        push!(variables, body.var)
        body = body.body
    end
    body isa DataType || return type
    any(
        variable -> any(
            other ->
                Base.has_typevar(variable.lb, other) ||
                Base.has_typevar(variable.ub, other),
            variables,
        ),
        variables,
    ) && return type
    parameters = collect(body.parameters)
    position(variable::TypeVar)::Int = something(
        findfirst(parameter -> parameter === variable, parameters),
        length(parameters) + 1,
    )
    return foldr(UnionAll, sort(variables; by=position); init=body)
end

"""
Abstract type that concrete `type` widens to: topmost supertype below `Any`, except numbers. Integer widens to
`Integer`, which indexes and counts. Other real number widens to `Real`, which orders and holds autodiff numbers
(ForwardDiff `Dual <: Real`). `Number` would let float reach index and count.
"""
function widening_family(@nospecialize(type::Type))::Type
    type <: Integer && return Integer
    type <: Real && return Real
    top = type
    while supertype(top) !== Any
        top = supertype(top)
    end
    return top
end

"""
Most generic type of same shape as `type`. Each concrete type becomes its family (`widening_family`).
Changed or abstract parameter of invariant type becomes `<:` parameter (`abstract_parameter`). Parameter with type
variable at covariant place stays exact (`covariant_variable`).
Leaf type (concrete, supertype `Any` alone) stays, and so does type with one value (`Type{X}`, `Val{3}`, `typeof(sum)`).
`Bool`, `Enum` and type variable stay. `Tuple` parameters widen in place.
With `keep_name`, each type keeps its name and only parameters widen: `Vector{Float64}` becomes `Vector{<:Real}`.
With `keep_parameters`, only names widen and parameters stay exact, as written container needs:
`Vector{UInt8}` becomes `AbstractVector{UInt8}`. Parameter stays inside bound its type declares (`declared_bounds`).
"""
function widened_type(
    @nospecialize(type::Any); keep_name::Bool=false, keep_parameters::Bool=false
)::Any
    if Base.isvarargtype(type)
        isdefined(type, :T) || return type
        element = widened_type(type.T; keep_parameters)
        return isdefined(type, :N) ? Vararg{element,type.N} : Vararg{element}
    end
    if type isa UnionAll
        upper = keep_parameters ? type.var.ub : widened_type(type.var.ub)
        variable = TypeVar(type.var.name, type.var.lb, upper)
        wider = declared_bounds(
            UnionAll(variable, widened_type(type{variable}; keep_name, keep_parameters))
        )
        return if wider == type
            type
        elseif wider isa UnionAll
            ordered_variables(wider)
        else
            wider
        end
    end
    type isa Union && return Union{
        widened_type(type.a;keep_name,keep_parameters),
        widened_type(type.b;keep_name,keep_parameters),
    }
    # Type with one value (`Type{Float64}`, `Val{3}`, `typeof(sum)`) is value: no wider type holds it.
    (type isa DataType && type.name !== Type.body.name && !Base.issingletontype(type)) ||
        return type
    # `Bool` marks flag and enum names fixed set of values: neither needs generic type.
    (type === Bool || type <: Enum) && return type
    type <: Tuple &&
        return Tuple{Any[widened_type(parameter) for parameter in type.parameters]...}
    top = keep_name || isabstracttype(type) ? type : widening_family(type)
    # Supertype with variable of its own (`DataType <: Type{T}`): only its name stays.
    !Base.has_free_typevars(type) && Base.has_free_typevars(top) && return top.name.wrapper
    keep_parameters && return top
    variables = TypeVar[]
    parameters = map(top.parameters) do parameter
        covariant_variable(parameter) && return parameter
        bound = widened_type(parameter)
        # Value parameter stays as is (`NaN` differs from itself under `==`); type parameter compares as type.
        (bound === parameter || (parameter isa Type && bound == parameter)) &&
            !abstract_parameter_type(parameter) &&
            return parameter
        # Name starting `#` prints as `{<:Bound}`, as Julia prints anonymous parameters.
        push!(variables, TypeVar(Symbol("#s", length(variables) + 1), bound))
        return last(variables)
    end
    top === type && isempty(variables) && return type
    return declared_bounds(
        foldr(
            UnionAll,
            variables;
            init=isempty(parameters) ? top : top.name.wrapper{parameters...},
        ),
    )
end

"""
Whether `parameter` is abstract type other than `Any` and `Union{}`: invariant parameter rejects its subtypes
(`Vector{Real}` holds no `Vector{Float64}`).
"""
abstract_parameter(@nospecialize(parameter::Any))::Bool =
    abstract_parameter_type(parameter) && !covariant_variable(parameter)

"""Abstract type parameter eligible for opening before checking free variables."""
abstract_parameter_type(@nospecialize(parameter::Any))::Bool =
    parameter isa Type &&
    parameter !== Any &&
    parameter !== Union{} &&
    !isconcretetype(parameter)

"""
Whether `type` names free type variable at covariant place: alone, in `Union` member, or in `Tuple` parameter.
Opened parameter (`<:Union{Nothing, T}`) gives such variable lower bound alone. Julia then finds no method for element
of `UnionAll` type, or leaves variable unbound (`AbstractVector{<:T}`). Invariant type pins variable (`Vector{T}`).
Variables bound inside `type` stay local to their `UnionAll`.
"""
function covariant_variable(@nospecialize(type::Any))::Bool
    type isa TypeVar && return true
    return Base.has_free_typevars(type) && covariant_variable(type, TypeVar[])
end

"""Look for free covariant variables outside current `bound` stack."""
function covariant_variable(@nospecialize(type::Any), bound::AbstractVector{TypeVar})::Bool
    type isa TypeVar && return !any(variable -> variable === type, bound)
    Base.isvarargtype(type) &&
        return isdefined(type, :T) && covariant_variable(type.T, bound)
    type isa Union &&
        return covariant_variable(type.a, bound) || covariant_variable(type.b, bound)
    if type isa UnionAll
        push!(bound, type.var)
        found = covariant_variable(type.body, bound)
        pop!(bound)
        return found
    end
    return type isa DataType &&
           type <: Tuple &&
           any(parameter -> covariant_variable(parameter, bound), type.parameters)
end

"""
`type` with each abstract parameter of invariant type opened (`AbstractVector{<:Real}`), as `invariant-parameter` fix
writes it. `Tuple`, `Type` and `Val` stay.
"""
function opened_parameters(@nospecialize(type::Any))::Any
    type isa DataType || return type
    (type <: Tuple || type.name === Type.body.name || type.name === Val.body.name) &&
        return type
    any(abstract_parameter, type.parameters) || return type
    variables = TypeVar[]
    parameters = map(type.parameters) do parameter
        abstract_parameter(parameter) || return parameter
        push!(variables, TypeVar(Symbol("#s", length(variables) + 1), parameter))
        return last(variables)
    end
    return foldr(UnionAll, variables; init=type.name.wrapper{parameters...})
end

"""Whether parametric type `head` matches its parameters exactly: not `Tuple`, `Type` or `Val`."""
function invariant_head(@nospecialize(head::Type))::Bool
    head isa UnionAll && head !== Type && head !== Val || return false
    body = Base.unwrap_unionall(head)
    return body isa DataType && !(body <: Tuple)
end

"""
Parameter nodes of argument `annotation` of `file` that name abstract type (`abstract_parameter`) of invariant type in
`mod`: `Real` of `Vector{Real}`. Rule `invariant-parameter` reports each. Parameter written as name alone counts, and
`where` variables of `bound` pass.
"""
function invariant_parameters(
    mod::Module, file::SyntaxFile, annotation::SyntaxNode, bound::AbstractSet{Symbol}
)::Vector{SyntaxNode}
    kind_name(annotation) == "curly" || return SyntaxNode[]
    head = resolve_type(mod, file, children_of(annotation)[1])
    (isnothing(head) || !invariant_head(head)) && return SyntaxNode[]
    found = SyntaxNode[]
    for parameter in children_of(annotation)[2:end]
        kind_name(parameter) == "Identifier" &&
            Symbol(identifier_name(parameter)) in bound &&
            continue
        resolved = resolve_type(mod, file, parameter)
        isnothing(resolved) || !abstract_parameter(resolved) || push!(found, parameter)
    end
    return found
end

"""
`type` inside bounds its type name declares for parameters. Julia accepts `Owned{<:AbstractSet}` for
`struct Owned{S <: AbstractSet{String}}`, but only `Owned{<:AbstractSet{String}}` has values.
"""
function declared_bounds(@nospecialize(type::Any))::Any
    body = Base.unwrap_unionall(type)
    return body isa DataType ? typeintersect(type, body.name.wrapper) : type
end

"""Type names (`Core.TypeName`) inside `type` into `found`: parameters, `Union` members and bounds too."""
function type_names!(
    found::Vector{Core.TypeName}, @nospecialize(type::Any)
)::Vector{Core.TypeName}
    if type isa UnionAll
        foreach(part -> type_names!(found, part), Any[type.var.lb, type.var.ub, type.body])
    elseif type isa Union
        foreach(part -> type_names!(found, part), Any[type.a, type.b])
    elseif Base.isvarargtype(type)
        type_names!(found, type.T)
    elseif type isa DataType
        any(name -> name === type.name, found) || push!(found, type.name)
        foreach(part -> type_names!(found, part), type.parameters)
    end
    return found
end

"""Text of `name` as code writes it: `var"…"` for name that is no identifier."""
name_text(name::Symbol)::String = Base.isidentifier(name) ? string(name) : "var\"$name\""

"""Binding of `mod` that holds module `target` (`handles`, by value); own name of `target` first."""
function module_handle(
    target::Module, mod::Module, handles::AbstractVector{Pair{Symbol,Module}}
)::Union{Nothing,String}
    name = nameof(target)
    isdefined(mod, name) && getglobal(mod, name) === target && return name_text(name)
    index = findfirst(handle -> last(handle) === target, handles)
    return isnothing(index) ? nothing : name_text(first(handles[index]))
end

"""Text that names type or module in module, and root modules (`imports`) fix binds first with `using Root: Root`."""
const Naming = @NamedTuple{text::String, imports::Vector{Module}}

"""
Packages that code under root module `root` binds by name (`using Name: Name`), from `project`: direct dependencies.
Extension root also binds its triggers and its package. None without project.
"""
function loadable_packages(
    project::Union{Nothing,ProjectFacts}, root::Module
)::Set{Base.PkgId}
    isnothing(project) && return Set{Base.PkgId}()
    found = Set{Base.PkgId}(project.deps)
    for extension in project.extensions
        extension.name == string(nameof(root)) || continue
        union!(found, extension.triggers)
        push!(found, Base.PkgId(project.uuid, project.name))
    end
    return found
end

"""
Whether `mod` can bind root module `root` with `using Root: Root`: package of `mod` loads it (`loadable`, from
`loadable_packages`), and name is free.
"""
importable(root::Module, mod::Module, loadable::AbstractSet{Base.PkgId})::Bool =
    Base.PkgId(root) in loadable && !isdefined(mod, nameof(root))

"""Packages that fix can import nowhere: text names type through bindings module sees."""
const NO_IMPORTS = Set{Base.PkgId}()

"""Names that `mod` binds to modules, imports included."""
function module_handles(mod::Module)::Vector{Pair{Symbol,Module}}
    handles = Pair{Symbol,Module}[]
    for binding in names(mod; all=true, imported=true, usings=true)
        # Deprecated binding warns, or throws under `--depwarn=error`, when read.
        (isdefined(mod, binding) && !Base.isdeprecated(mod, binding)) || continue
        value = getglobal(mod, binding)
        value isa Module && push!(handles, binding => value)
    end
    return handles
end

"""
Shortest text that names module `target` in `mod`: binding of `mod` (`module_handle`) for `target` or module around
it, then submodule names down to `target`. Root module without binding gets import when `mod` can load it
(`importable` with `loadable`). `nothing` when neither reaches `target`.
"""
function module_path(
    target::Module,
    mod::Module,
    handles::AbstractVector{Pair{Symbol,Module}},
    loadable::AbstractSet{Base.PkgId},
)::Union{Nothing,Naming}
    steps, current = String[], target
    handle = module_handle(current, mod, handles)
    while isnothing(handle)
        parent = parentmodule(current)
        parent === current && return importable(current, mod, loadable) ?
               (
            text=join([name_text(nameof(current)); reverse(steps)], "."),
            imports=[current],
        ) : nothing
        (
            isdefined(parent, nameof(current)) &&
            getglobal(parent, nameof(current)) === current
        ) || return nothing
        push!(steps, name_text(nameof(current)))
        current = parent
        handle = module_handle(current, mod, handles)
    end
    return (text=join([handle; reverse(steps)], "."), imports=Module[])
end

"""
Text that names type `name` in `mod`, or `nothing`: identifier binding of its module that holds type (Moshi
`Place.Type` for `var"typeof(Place)"`), reached through binding `mod` sees (`JS.TreeNode` for `JuliaSyntax.TreeNode`)
or through root module fix imports from `loadable` (`module_path`).
"""
function visible_name(
    name::Core.TypeName,
    mod::Module,
    handles::AbstractVector{Pair{Symbol,Module}},
    loadable::AbstractSet{Base.PkgId},
)::Union{Nothing,Naming}
    holds(owner::Module, alias::Symbol)::Bool =
        isdefined(owner, alias) && getglobal(owner, alias) === name.wrapper
    aliases =
        Base.isidentifier(name.name) && holds(name.module, name.name) ? [name.name] :
        [
            alias for alias in names(name.module; all=true) if
            Base.isidentifier(alias) && holds(name.module, alias)
        ]
    isempty(aliases) && return nothing
    index = findfirst(alias -> holds(mod, alias), aliases)
    isnothing(index) || return (text=name_text(aliases[index]), imports=Module[])
    path = module_path(name.module, mod, handles, loadable)
    return isnothing(path) ? nothing :
           (text="$(path.text).$(name_text(first(aliases)))", imports=path.imports)
end

"""
Text of `type` as code of `mod` writes it (`Naming`): names `mod` sees stay unqualified. Julia prints other type by
module path from `Main`. Text names it through binding of `mod` instead (`visible_name`). Fix can import root modules
among `loadable` packages; text resolves once `mod` binds each module of `imports`.
Use `aliases = false` to render underlying type for alias repairs.
"""
function type_naming(
    @nospecialize(type::Any),
    mod::Module,
    loadable::AbstractSet{Base.PkgId};
    aliases::Bool=true,
)::Naming
    context = aliases ? (:module => mod) : (:module => mod, :compact => false)
    text = sprint(show, type; context)
    hidden = [
        name for name in type_names!(Core.TypeName[], type) if
        !(isdefined(mod, name.name) && getglobal(mod, name.name) === name.wrapper)
    ]
    isempty(hidden) && return (; text, imports=Module[])
    handles = module_handles(mod)
    replacements, imports = Pair{String,String}[], Module[]
    for name in hidden
        printed, visible = sprint(Base.show_type_name, name; context=:module => mod),
        visible_name(name, mod, handles, loadable)
        isnothing(visible) && continue
        union!(imports, visible.imports)
        visible.text == printed || push!(replacements, printed => visible.text)
    end
    # Longest first: printed name can start other printed name. Name boundary on each side keeps other names whole.
    for (printed, visible) in
        sort(replacements; by=replacement -> -length(first(replacement)))
        text = replace(text, Regex("(?<![\\w!.\"])\\Q$printed\\E(?![\\w!])") => visible)
    end
    return (; text, imports)
end

"""Text of `type` as code of `mod` writes it (`type_naming`) with no import."""
type_text(@nospecialize(type::Any), mod::Module)::String =
    type_naming(type, mod, NO_IMPORTS).text

"""
`type_naming` of `type` in `mod`, with imports from `loadable`, that stays one type inside annotation or bound. Text
with outer `where` gets parentheses, since `x::T where S...` splats `S`; `where` inside braces stays bare.
"""
function enclosed_naming(
    @nospecialize(type::Any),
    mod::Module,
    loadable::AbstractSet{Base.PkgId};
    aliases::Bool=true,
)::Naming
    naming = type_naming(type, mod, loadable; aliases)
    return Meta.isexpr(Meta.parse(naming.text; raise=false), :where) ?
           (text="($(naming.text))", imports=naming.imports) : naming
end

"""Text of `enclosed_naming` with no import."""
enclosed_text(@nospecialize(type::Any), mod::Module; aliases::Bool=true)::String =
    enclosed_naming(type, mod, NO_IMPORTS; aliases).text

"""Problem of `Union` or `Tuple` from problems of `members`: `Vague` beats `Concrete`, which beats none."""
function worst_problem(
    members::AbstractVector{<:Union{Nothing,FieldProblem.Type}}
)::Union{Nothing,FieldProblem.Type}
    found = [member for member in members if !isnothing(member)]
    isempty(found) && return nothing
    return any(problem -> isa_variant(problem, FieldProblem.Vague), found) ?
           FieldProblem.Vague() : FieldProblem.Concrete()
end

"""
Problem with declared field `type`: `nothing` when it passes. Missing annotation
(`annotated` false) is vague, though Julia reflects it as `Any`; `Any` written out passes. Concrete type passes when
nothing wider keeps its shape: `Symbol`, `Type{Float64}`, `Some{Symbol}`.
"""
function field_problem(type::Any, annotated::Bool)::Union{Nothing,FieldProblem.Type}
    type isa TypeVar && return nothing
    annotated || return FieldProblem.Vague()
    type === Any && return nothing
    type isa Union && return worst_problem(
        Union{Nothing,FieldProblem.Type}[
            field_problem(member, true) for member in Base.uniontypes(type)
        ],
    )
    # `Type`, `Type{<:X}` and `Type{C}` hold type value: parameter for it makes one struct type per value it holds.
    (body=Base.unwrap_unionall(type); body isa DataType && body.name === Type.body.name) &&
        return nothing
    type isa DataType || return FieldProblem.Vague()
    type <: Tuple &&
        !isabstracttype(type) &&
        return worst_problem(
            Union{Nothing,FieldProblem.Type}[
                field_problem(Base.unwrapva(member), true) for member in type.parameters
            ],
        )
    isabstracttype(type) && return FieldProblem.Vague()
    return widened_type(type) == type ? nothing : FieldProblem.Concrete()
end

"""
Name for new type parameter of field `field`: first letter upper case, numbered past `taken` and globals of `mod`. First
character that starts no identifier (`var"1rate"`) gives `F`.
"""
function parameter_name(field::Symbol, taken::AbstractSet{Symbol}, mod::Module)::Symbol
    letter = string(uppercase(first(string(field))))
    base = Symbol(Base.isidentifier(letter) ? letter : "F")
    free(name::Symbol)::Bool = !(name in taken) && !isdefinedglobal(mod, name)
    free(base) && return base
    return first(
        name for
        name in (Symbol(base, number) for number in Iterators.countfrom(2)) if free(name)
    )
end

"""Name of field declaration node `node`: identifier, or name inside `var"name"`; `nothing` for other node."""
field_name(node::SyntaxNode)::Union{Nothing,String} =
    kind_name(node) == "var" ? identifier_name(only(children_of(node))) :
    identifier_name(node)

"""
Fields of package `structs` whose declared type is not type parameter, in struct and field order. With `grown`
structs (`struct_growth`), field that names one gets issue too (`grown_problem`): fix of grown struct makes it abstract.
"""
function field_issues(
    structs::AbstractVector{<:StructSite}, grown::AbstractSet{Core.TypeName}
)::Vector{FieldIssue}
    found = FieldIssue[]
    for site in structs
        body = Base.unwrap_unionall(site.type)
        body isa DataType || continue
        nodes = Dict(
            Symbol(something(field_name(node))) => node for
            node in struct_fields(site.node, field_name)
        )
        taken = Set{Symbol}(
            variable.name for variable in body.parameters if variable isa TypeVar
        )
        for (field, type) in zip(fieldnames(body), fieldtypes(body))
            node = get(nodes, field, nothing)
            isnothing(node) && continue
            annotated = kind_name(parent_of(node)) == "::"
            problem = grown_problem(type, annotated, grown)
            isnothing(problem) && continue
            parameter = parameter_name(field, taken, body.name.module)
            push!(taken, parameter)
            push!(found, FieldIssue(site, field, node, type, annotated, problem, parameter))
        end
    end
    return found
end

"""
Whether struct `definition` has inner constructor, or macro call that can write one (`@inline Model(x) = new(x)`): new
type parameter breaks its `new` call.
"""
function inner_constructor(definition::JS.TreeNode{<:JS.AbstractSyntaxData})::Bool
    for documented in children_of(children_of(definition)[end])
        # Docstring wraps documented inner constructor.
        statement =
            kind_name(documented) == "doc" ? children_of(documented)[end] : documented
        kind_name(statement) in ("function", "macrocall") &&
            !atomic_field(statement) &&
            return true
        kind_name(statement) == "=" || continue
        head = children_of(statement)[1]
        while kind_name(head) in ("where", "::") && !isempty(children_of(head))
            head = children_of(head)[1]
        end
        kind_name(head) == "call" && return true
    end
    return false
end

"""Type annotation node of field `issue`: `Vector{T}` of `items::Vector{T}`. Error for field without type."""
function annotation(issue::FieldIssue)::SyntaxNode
    issue.annotated || error("field `$(issue.field)` has no type annotation")
    return children_of(parent_of(issue.node))[2]
end

"""Declared type of field `issue` as source writes it: `Vector{T}`, `Int`; Julia prints `Array{T, 1}`, `Int64`."""
written_type(issue::FieldIssue)::String = source(issue.site.file, annotation(issue))

"""
Bound of new parameter for `issue`: widened declared type, with parameters that name `grown` structs open
(`opened_grown`); `nothing` when field has no type.
"""
function bound_type(issue::FieldIssue, grown::AbstractSet{Core.TypeName})::Any
    issue.annotated || return nothing
    return opened_grown(widened_type(issue.type), grown)
end

"""
Whether fix of `issue` gives struct new type parameter. Bound that passes field rules itself (`Type` for `DataType` field)
becomes field type: parameter would compile constructor once per type value.
"""
function needs_parameter(issue::FieldIssue, grown::AbstractSet{Core.TypeName})::Bool
    bound = bound_type(issue, grown)
    return isnothing(bound) || !isnothing(grown_problem(bound, true, grown))
end

"""Whether `text` names type `type` in `mod`, where struct parameters `variables` are in scope: fix can write it."""
function writable(
    text::AbstractString,
    @nospecialize(type::Any),
    mod::Module,
    variables::AbstractDict{Symbol,TypeVar},
)::Bool
    parsed = annotation_value(mod, Meta.parse(text; raise=false), variables)
    return !isnothing(parsed) && something(parsed) == type
end

"""UUID of ConcreteStructs.jl, whose `@concrete` macro gives each untyped or `field <: bound` field its own parameter."""
const CONCRETE_STRUCTS = Base.UUID("2569d6c7-a4a2-43d3-a901-331e8e4be471")

"""Whether package of `project` depends on ConcreteStructs.jl: struct fix can write `@concrete`."""
concrete_structs(project::Union{Nothing,ProjectFacts})::Bool =
    !isnothing(project) && any(dep -> dep.uuid == CONCRETE_STRUCTS, project.deps)

"""Whether plain ConcreteStructs import in `file` precedes `byte` in same module body."""
function earlier_concrete_import(file::SyntaxFile, byte::Integer)::Bool
    home = enclosing_module(file, byte)
    for kind in ("using", "import"), statement in forms(file, kind)
        start = span(file, statement).first_byte
        start < byte && enclosing_module(file, start) === home || continue
        source(file, statement) in (
            "using ConcreteStructs",
            "using ConcreteStructs: @concrete",
            "import ConcreteStructs: @concrete",
        ) || continue
        owners = Iterators.takewhile(owner -> owner !== home, ancestors(statement))
        all(owner -> kind_name(owner) in STRAIGHT_FORMS, owners) && return true
    end
    return false
end

"""
Field of struct fix. `bound` is text of parameter bound; `direct` makes it field type, without parameter.
`spare` names type of value that optional field misses: field `Union{Nothing, F}` gives one struct type with and without
value, and constructor takes `spare` for `F` when field holds `nothing`.
"""
@concrete struct PlannedField
    issue <: FieldIssue
    bound <: Option{<:AbstractString}
    direct::Bool
    spare <: Option{<:AbstractString}
end

"""Parameter declaration of `field`: `F <: Real`."""
declaration(field::PlannedField)::String =
    "$(field.issue.parameter)" * map_or(bound -> " <: $bound", field.bound, "")

"""Field type that fix declares: parameter, its optional form, or bound itself."""
function planned_type(field::PlannedField)::String
    if field.direct
        return unwrap(field.bound)
    end
    return is_error(field.spare) ? string(field.issue.parameter) :
           "Union{Nothing, $(field.issue.parameter)}"
end

"""Field text of `@concrete` struct: `rate <: Real`, `label`, `fallback::Union{Nothing, F}`."""
function concrete_text(field::PlannedField)::String
    name = source(field.issue.site.file, field.issue.node)
    if field.direct || !is_error(field.spare)
        return "$name::$(planned_type(field))"
    end
    return name * map_or(bound -> " <: $bound", field.bound, "")
end

"""
Type of value in optional field `issue` (`Float64` for `Union{Nothing, Float64}`). `nothing` for other field, for type that
is not concrete, and for type that names `grown` struct: constructor could not name parameter of empty field.
"""
function optional_type(
    issue::FieldIssue, grown::AbstractSet{Core.TypeName}
)::Union{Nothing,Type}
    if !(issue.annotated && Nothing <: issue.type)
        return nothing
    end
    present = Base.typesplit(issue.type, Nothing)
    return isconcretetype(present) && !names_grown(present, grown) ? present : nothing
end

"""
Text of type `present` of value in optional field `issue`: as source writes it (`Int`, which Julia prints as `Int64`) when
annotation is `Union{Nothing, Int}`; printed type for alias and other forms.
"""
function present_text(issue::FieldIssue, @nospecialize(present::Type), mod::Module)::String
    # Loop: closure over type value compiles once per value.
    for part in children_of(annotation(issue))
        text = source(issue.site.file, part)
        if writable(text, present, mod, Dict{Symbol,TypeVar}())
            return text
        end
    end
    return enclosed_text(present, mod)
end

"""
Plan of each field in `chosen`. With `splits`, optional field keeps `Nothing` outside its parameter (`optional_type`).
"""
function planned_fields(
    chosen::AbstractVector{<:FieldIssue},
    grown::AbstractSet{Core.TypeName},
    mod::Module,
    splits::Bool,
)::AbstractVector{<:PlannedField}
    return map(chosen) do issue
        direct = !needs_parameter(issue, grown)
        present = splits && !direct ? optional_type(issue, grown) : nothing
        if isnothing(present)
            bound = bound_type(issue, grown)
            text = isnothing(bound) ? none(String) : some(enclosed_text(bound, mod))
            return PlannedField(issue, text, direct, none(String))
        end
        bound = enclosed_text(widened_type(present), mod)
        return PlannedField(
            issue, some(bound), false, some(present_text(issue, present, mod))
        )
    end
end

"""Lines of constructor body that name parameter of each optional field in `plan`, for value or `nothing`."""
spare_lines(plan::AbstractVector{<:PlannedField})::Vector{String} = [
    (
        name=name_text(field.issue.field);
        "    $(field.issue.parameter) = isnothing($name) ? $(unwrap(field.spare)) : typeof($name)"
    ) for field in plan if !is_error(field.spare)
]

"""
Constructor that struct with optional fields in `plan` needs: `nothing` alone names no type parameter. `@concrete` struct
(`outer`) takes those parameters first, and macro finds rest. Other struct takes inner constructor with all parameters.
"""
function spare_constructor(
    plan::AbstractVector{<:PlannedField}, site::StructSite, outer::Bool
)::Vector{String}
    owner = source(site.file, definition_name(site.node))
    names = [name_text(name) for name in fieldnames(Base.unwrap_unionall(site.type))]
    values = join(names, ", ")
    if outer
        spared = join(
            (field.issue.parameter for field in plan if !is_error(field.spare)), ", "
        )
        return [
            "function $owner($values)"
            spare_lines(plan)
            "    return $owner{$spared}($values)"
            "end"
        ]
    end
    typed = Dict(
        name_text(field.issue.field) =>
            is_error(field.spare) ? planned_type(field) :
            "Union{Nothing, $(unwrap(field.bound))}" for field in plan if !field.direct
    )
    arguments = join(
        (haskey(typed, name) ? "$name::$(typed[name])" : name for name in names), ", "
    )
    bounds = join(
        (declaration(field) for field in plan if !field.direct && is_error(field.spare)),
        ", ",
    )
    parameters = join((field.issue.parameter for field in plan if !field.direct), ", ")
    return [
        "function $owner($arguments)" * (isempty(bounds) ? "" : " where {$bounds}")
        spare_lines(plan)
        "    return new{$parameters}($values)"
        "end"
    ]
end

"""
Insertion of `spare_constructor` for `plan`: after `@concrete` struct (`outer`), else after last field. `nothing` when no
field needs it.
"""
function spare_insertion(
    plan::AbstractVector{<:PlannedField}, site::StructSite, outer::Bool
)::Union{Nothing,Edit{String}}
    if all(field -> is_error(field.spare), plan)
        return nothing
    end
    place = outer ? site.node : last(children_of(children_of(site.node)[end]))
    # `splits_optional` checked that lines are free.
    inserted = something(
        insertion_after(site.file, place, spare_constructor(plan, site, outer))
    )
    # `end` of struct follows inner constructor directly.
    return outer ? inserted :
           Edit(inserted.span, String(chopsuffix(inserted.replacement, "\n")))
end

"""
Whether fix can write constructor for optional fields of `site`: struct has no parameter of its own, no field takes name
of new parameter, and lines after struct and after last field are free.
"""
function splits_optional(chosen::AbstractVector{<:FieldIssue}, site::StructSite)::Bool
    body = Base.unwrap_unionall(site.type)
    # No closure over `body`: it would compile once per struct.
    if !isempty(body.parameters) ||
        !isdisjoint([issue.parameter for issue in chosen], fieldnames(body))
        return false
    end
    fields = last(children_of(children_of(site.node)[end]))
    return all(
        place -> !isnothing(insertion_after(site.file, place, [""])), (site.node, fields)
    )
end

"""
`@concrete` edits of struct fix. Macro gives each untyped field its parameter.
Import macro above module code when needed. Return no edit for wrapped structs, `@atomic` fields, or foreign
`@concrete` bindings.
"""
function concrete_edits(
    plan::AbstractVector{<:PlannedField}, site::StructSite
)::Vector{Edit{String}}
    holder = parent_of(site.node)
    (isnothing(holder) || kind_name(holder) != "macrocall") || return Edit{String}[]
    body_fields = children_of(children_of(site.node)[end])
    # Macro leaves `@atomic` declaration as is, so its new bound would not parse.
    any(atomic_field, body_fields) && return Edit{String}[]
    body = Base.unwrap_unionall(site.type)
    whole = span(site.file, site.node)
    edits = Edit{String}[]
    owner = binding_owner(body.name.module, Symbol("@concrete"))
    if !isnothing(owner) &&
        (nameof(owner) !== :ConcreteStructs || Base.PkgId(owner).uuid != CONCRETE_STRUCTS)
        return Edit{String}[]
    end
    if isnothing(owner) || !earlier_concrete_import(site.file, whole.first_byte)
        imported = module_top_insertion(
            site.file, whole.first_byte, "using ConcreteStructs: @concrete"
        )
        isnothing(imported) && return Edit{String}[]
        # An opt-out on the import's anchor can cover code outside the struct.
        anchor = imported.span.first_byte
        any(
            read ->
                read isa OptOut &&
                anchor in read.scope &&
                !isdisjoint(read.rules, FIELD_RULES),
            site.file.opt_outs,
        ) && return Edit{String}[]
        push!(edits, imported)
    end
    push!(
        edits,
        Edit(
            Span(whole.file, whole.first_byte, whole.first_byte - 1, Precision.exact),
            "@concrete ",
        ),
    )
    for field in plan
        if field.issue.annotated
            push!(
                edits,
                Edit(span(site.file, parent_of(field.issue.node)), concrete_text(field)),
            )
        end
    end
    constructor = spare_insertion(plan, site, true)
    if !isnothing(constructor)
        name = span(site.file, definition_name(site.node))
        spared = join(
            (declaration(field) for field in plan if !is_error(field.spare)), ", "
        )
        push!(
            edits,
            Edit(
                Span(name.file, name.last_byte + 1, name.last_byte, Precision.exact),
                "{$spared}",
            ),
            constructor,
        )
    end
    return edits
end

"""Symbol names in parsed type `expression`, dotted paths and their parts included."""
function type_identifiers(expression::Any)::Vector{Symbol}
    expression isa Symbol && return [expression]
    expression isa Expr || return Symbol[]
    found = Symbol[]
    for argument in expression.args
        append!(found, type_identifiers(argument))
    end
    return found
end

"""
Fix of field `issues` of struct `site`, concrete and vague alike: each gets new type parameter, bounded by its widened
type. Both field rules give this one fix, so their edits never overlap and one pass applies it. Package that depends
on ConcreteStructs.jl (`concrete`) gets `@concrete` form where macro can take struct (`concrete_edits`).
Tier `breaking`: constructor keeps argument type (`Model(1)` stores `Int`), and code that names `Model{...}` breaks.
Call that relied on conversion (`Model(Any[])` for `Vector{Leaf}` field) fails: caller must pass declared type.
Bound may name struct parameter (`D <: AbstractVector{T}`): default constructor still infers it.
Bound that needs no parameter becomes field type (`needs_parameter`).
Optional field keeps `Nothing` outside its parameter, and new constructor names parameter of empty field (`PlannedField`).
Inner constructors, unresolvable bounds, and writes to mutable fields can require manual fixes.
"""
function struct_fix(
    chosen::AbstractVector{<:FieldIssue},
    site::StructSite,
    concrete::Bool,
    grown::Base.IdSet{Core.TypeName},
    written::FieldWrites,
)::Fix
    mod = Base.unwrap_unionall(site.type).name.module
    owner = source(site.file, definition_name(site.node))
    reason = manual_reason(chosen, site, grown, written)
    plan = planned_fields(
        chosen, grown, mod, isnothing(reason) && splits_optional(chosen, site)
    )
    declarations = [declaration(field) for field in plan if !field.direct]
    declared = join(
        (
            "`$(source(site.file, field.issue.node))::$(planned_type(field))`" for
            field in plan
        ),
        ", ",
    )
    text = if isempty(declarations)
        "declare $declared in `$owner`"
    else
        "add type parameter$(length(declarations) > 1 ? "s" : "") $(join(("`$declaration`" for declaration in declarations), ", ")) to `$owner` and declare $declared"
    end
    isnothing(reason) || return manual_fix("$text, $reason")
    macro_edits =
        concrete && !isempty(declarations) ? concrete_edits(plan, site) : Edit{String}[]
    if !isempty(macro_edits)
        fields = join(("`$(concrete_text(field))`" for field in plan), ", ")
        return Fix(
            "mark `$owner` `@concrete` (ConcreteStructs.jl) and declare $fields",
            macro_edits,
            Tier.breaking,
        )
    end
    header = children_of(site.node)[1]
    kind_name(header) == "<:" && (header = children_of(header)[1])
    list = join(declarations, ", ")
    edits = Edit{String}[]
    if !isempty(declarations)
        # Parametric header gains parameters after its last one, since comma can follow it; plain name gains whole list.
        last_part = kind_name(header) == "curly" ? children_of(header)[end] : header
        bytes = get(site.file.groups, last_part) do
            return trimmed_bytes(site.file.text, last_part)
        end
        stop = last(bytes)
        push!(
            edits,
            Edit(
                Span(site.file.path, stop + 1, stop, Precision.exact),
                last_part === header ? "{$list}" : ", $list",
            ),
        )
    end
    constructor = spare_insertion(plan, site, false)
    if !isnothing(constructor)
        push!(edits, constructor)
    end
    for field in plan
        issue = field.issue
        if issue.annotated
            push!(edits, Edit(span(site.file, annotation(issue)), planned_type(field)))
        else
            name = span(site.file, issue.node)
            push!(
                edits,
                Edit(
                    Span(name.file, name.last_byte + 1, name.last_byte, Precision.exact),
                    "::$(issue.parameter)",
                ),
            )
        end
    end
    return Fix(text, edits, Tier.breaking)
end

"""
Manual fix reason for `issues` of `site`. Return `nothing` for automatic fixes.
Inner constructor `new` calls need parameters. Opened bounds need names in their module.
Mutable field parameters take their type from first value. Later writes of other types can then fail.
Field whose bound becomes its type has neither problem (`needs_parameter`).
"""
function manual_reason(
    issues::AbstractVector{<:FieldIssue},
    site::StructSite,
    grown::Base.IdSet{Core.TypeName},
    written::FieldWrites,
)::Union{Nothing,String}
    parametric = [issue for issue in issues if needs_parameter(issue, grown)]
    !isempty(parametric) &&
        inner_constructor(site.node) &&
        return "then add parameters to `new` calls of inner constructors"
    body = Base.unwrap_unionall(site.type)
    if ismutabletype(body) && (written.computed || !isempty(written.selectors))
        selectors = written.selectors
        writable_field(field::Symbol)::Bool =
            !isconst(body, field) && (
                written.computed ||
                field in selectors ||
                Base.fieldindex(body, field) in selectors
            )
        rewritten = [issue.field for issue in parametric if writable_field(issue.field)]
        if isempty(rewritten)
            # Check self-references before growth adds them to `issues` on the next round.
            own = Base.IdSet{Core.TypeName}([body.name])
            for (field, declared) in zip(fieldnames(body), fieldtypes(body))
                writable_field(field) &&
                    names_grown(declared, own) &&
                    push!(rewritten, field)
            end
        end
        if !isempty(rewritten)
            fields = join(("`$(name_text(field))`" for field in rewritten), ", ")
            return "then build it with explicit parameters: later writes of $fields must fit type of first value"
        end
    end
    mod = body.name.module
    variables = Dict{Symbol,TypeVar}(
        variable.name => variable for variable in body.parameters if variable isa TypeVar
    )
    for issue in issues
        type = bound_type(issue, grown)
        isnothing(type) ||
            writable(enclosed_text(type, mod), type, mod, variables) ||
            return "after naming bound in module: Corset cannot write it"
    end
    return nothing
end

"""Field `issues` by struct node, in field order."""
function issue_groups(
    issues::AbstractVector{<:FieldIssue}
)::IdDict{SyntaxNode,Vector{FieldIssue}}
    groups = IdDict{SyntaxNode,Vector{FieldIssue}}()
    for issue in issues
        push!(get!(Vector{FieldIssue}, groups, issue.site.node), issue)
    end
    return groups
end

"""
Wide alias `wider` for the widened `type` of package alias `name`.
`expression` represents the widened type before the definition loads. `edits` define the alias and its dependencies.
`loaded` is load key of alias definition (`load_key`): code with greater key loads after wide alias.
"""
const WideAlias = NamedTuple{
    (:name, :wider, :type, :expression, :edits, :loaded),
    <:Tuple{Symbol,Symbol,Any,Any,Vector{<:Edit},Vector{Int64}},
}

"""
Place of code in package load order: path of file that no plain include loads (`root`), then start byte of each
include call from there down, then of code. Keys of one root sort in load order.
"""
const PackageKey = @NamedTuple{root::String, key::Vector{Int}}

"""Alias `name` of other module for wider type; `loaded` places its definition in package, `nothing` for other package."""
const Sibling = @NamedTuple{name::Symbol, loaded::Union{Nothing,PackageKey}}

"""Module and name of alias binding: key of `WideAliases` memos."""
const AliasKey = @NamedTuple{owner::Module, name::Symbol}

"""
Memo of `wide_alias!` over package `files`: answer by module and alias name (`found`; `nothing`: no wide alias).
`includes` lists include sites of each file path. `siblings` memoizes `sibling_aliases` of aliases of other modules.
"""
const WideAliases = NamedTuple{
    (:files, :found, :includes, :siblings),
    <:Tuple{
        Array{<:SyntaxFile,1},
        Dict{
            @NamedTuple{owner::Module,name::Symbol},
            <:Union{
                Nothing,
                NamedTuple{
                    (:name, :wider, :type, :expression, :edits, :loaded),
                    <:Tuple{Symbol,Symbol,Any,Any,Array{<:Edit,1},Array{Int64,1}},
                },
            },
        },
        Dict{
            String,
            <:Array{
                <:NamedTuple{
                    (:file, :call),
                    <:Tuple{SyntaxFile,JuliaSyntax.TreeNode{JuliaSyntax.SyntaxData}},
                },
                1,
            },
        },
        Dict{
            @NamedTuple{owner::Module,name::Symbol},
            Array{
                @NamedTuple{
                    name::Symbol,
                    loaded::Union{Nothing,@NamedTuple{root::String,key::Array{Int64,1}}},
                },
                1,
            },
        },
    },
}

"""Empty `WideAliases` of `files`, with their include index (`include_sites`)."""
function wide_aliases(files::AbstractVector{<:SyntaxFile})::WideAliases
    return (
        files=collect(files),
        found=Dict{AliasKey,Union{Nothing,WideAlias}}(),
        includes=include_sites(files),
        siblings=Dict{AliasKey,Vector{Sibling}}(),
    )
end

"""Name that can stand for part of type text: alias `text`, type it names, and wide alias fix must define (`wide`)."""
const AliasName = NamedTuple{
    (:text, :type, :wide),
    <:Tuple{
        String,
        Any,
        Union{
            Nothing,
            NamedTuple{
                (:name, :wider, :type, :expression, :edits, :loaded),
                <:Tuple{Symbol,Symbol,Any,Any,Vector{<:Edit},Vector{Int64}},
            },
        },
    },
}

"""Whether constant binding `name` of `mod` holds type under other name: alias (`const Counts = Dict{Symbol, Int}`)."""
function type_alias(mod::Module, name::Symbol)::Bool
    (isdefinedglobal(mod, name) && isconst(mod, name)) || return false
    type = getglobal(mod, name)
    type isa Type || return false
    body = Base.unwrap_unionall(type)
    return !(body isa DataType && body.name.wrapper === type && body.name.name === name)
end

"""Identifier nodes inside `node` outside dotted names, in source order."""
function bare_names(node::JS.TreeNode{<:JS.AbstractSyntaxData})::Vector{SyntaxNode}
    kind_name(node) == "." && return SyntaxNode[]
    kind_name(node) == "Identifier" && return SyntaxNode[node]
    # Accumulator keeps `Vector{SyntaxNode}`: package that adds `convert` to array type invalidates `reduce(vcat, …)`.
    found = SyntaxNode[]
    for child in children_of(node)
        append!(found, bare_names(child))
    end
    return found
end

"""`expression` with name of each of `aliases` replaced by its `expression`: text holds before fix defines them."""
function inlined_aliases(expression::Any, aliases::AbstractVector{<:WideAlias})::Any
    if expression isa Symbol
        index = findfirst(alias -> alias.wider === expression, aliases)
        return isnothing(index) ? expression : aliases[index].expression
    end
    expression isa Expr || return expression
    return Expr(
        expression.head,
        Any[inlined_aliases(argument, aliases) for argument in expression.args]...,
    )
end

"""Whether type `text` names `type` in `mod` with method `variables`, once fix defines `aliases` and imports `roots`."""
function names_type(
    mod::Module,
    text::AbstractString,
    type::Any,
    aliases::AbstractVector{<:WideAlias},
    roots::AbstractVector{Module},
    variables::AbstractDict{Symbol,TypeVar},
)::Bool
    named = Dict{Symbol,Module}(nameof(root) => root for root in roots)
    value = annotation_value(
        mod,
        imported_names(inlined_aliases(Meta.parse(text; raise=false), aliases), named),
        variables,
    )
    return !isnothing(value) && something(value) == type
end

"""Whether `module` form `form` of `file` made `mod`: file, line and name match `Base.moduleloc`."""
function makes_module(
    mod::Module, file::SyntaxFile, form::JS.TreeNode{<:JS.AbstractSyntaxData}
)::Bool
    location = Base.moduleloc(mod)
    string(location.file) == file.path || return false
    line = searchsortedlast(file.starts, first(trimmed_bytes(file.text, form)))
    return line == location.line &&
           source(file, children_of(form)[1]) == string(nameof(mod))
end

"""Whether bare `include` in `mod` is one Julia binds there: it runs file in `mod`. `baremodule` can bind other one."""
function includes_into(mod::Module)::Bool
    (isdefinedglobal(mod, :include) && isconst(mod, :include)) || return false
    bound = getglobal(mod, :include)
    bound isa Base.IncludeInto && bound.m === mod || return false
    matched = Base._which(Tuple{Base.IncludeInto,String}; raise=false)
    isnothing(matched) && return false
    method = matched.method
    return method.module === Base && method.sig == Tuple{Base.IncludeInto,AbstractString}
end

"""Forms whose body runs once, in order, each time code around them runs."""
const STRAIGHT_FORMS = ("block", "toplevel", "doc")

"""
Load key of `node` in `file` within body of `mod`: start byte of each include call from `module` form of `mod`
down, then of `node`. Keys of code in one module body sort in load order. Empty when Corset cannot place `node`
in `mod`: other module form, file with no plain include or several, include cycle, `include` of own (`includes_into`).
With `unconditional`, also when `if`, loop, function or macro around `node` or its includes can skip it.
"""
function load_key(
    aliases::WideAliases,
    mod::Module,
    file::SyntaxFile,
    node::JS.TreeNode{<:JS.AbstractSyntaxData},
    unconditional::Bool,
)::Vector{Int}
    key, holder, at = Int[], file, node
    # Include path longer than file count repeats file: cycle.
    for _ in 0:length(aliases.files)
        pushfirst!(key, span(holder, at).first_byte)
        for owner in ancestors(at)
            kind = kind_name(owner)
            kind == "module" && return makes_module(mod, holder, owner) &&
                   (length(key) == 1 || includes_into(mod)) ? key : Int[]
            unconditional && !(kind in STRAIGHT_FORMS) && return Int[]
        end
        sites = get(aliases.includes, holder.path, IncludeSite[])
        length(sites) == 1 || return Int[]
        holder, at = only(sites).file, only(sites).call
    end
    return Int[]
end

"""
Names of aliases that module `owner` defines for wider types of same type family as `type`: `AbstractSyntaxNode` for
JuliaSyntax `SyntaxNode`. Public names come first, then by name.
"""
function sibling_aliases(owner::Module, type::Type)::Vector{Symbol}
    body = Base.unwrap_unionall(type)
    body isa DataType || return Symbol[]
    found = Symbol[]
    for name in names(owner; all=true)
        # Deprecated binding warns, or throws under `--depwarn=error`, when read.
        (
            Base.isidentifier(name) &&
            !Base.isdeprecated(owner, name) &&
            type_alias(owner, name)
        ) || continue
        value = getglobal(owner, name)::Type
        inner = Base.unwrap_unionall(value)
        inner isa DataType &&
            inner.name === body.name &&
            type <: value &&
            value != type &&
            push!(found, name)
    end
    return sort!(found; by=name -> (!Base.ispublic(owner, name), name))
end

"""
Text that names alias `name` of `owner` in `mod` through qualifier of type `type` of `owner` (`JS.` of `JS.TreeNode`).
Bare name can come from import below code, so text is always qualified. `nothing` when qualifier starts at `Main`.
"""
function sibling_text(
    mod::Module, owner::Module, name::Symbol, type::Type
)::Union{Nothing,String}
    wrapper = Base.unwrap_unionall(type)::DataType
    printed, last_name = type_text(wrapper.name.wrapper, mod), name_text(wrapper.name.name)
    (
        wrapper.name.module === owner &&
        endswith(printed, ".$last_name") &&
        !startswith(printed, "Main.")
    ) || return nothing
    return printed[1:(end - length(last_name))] * name_text(name)
end

"""`PackageKey` of `node` in `file`; `nothing` when file on path has no plain include or several, or path cycles."""
function package_key(
    aliases::WideAliases, file::SyntaxFile, node::JS.TreeNode{<:JS.AbstractSyntaxData}
)::Union{Nothing,PackageKey}
    key, holder, at = Int[], file, node
    # Include path longer than file count repeats file: cycle.
    for _ in 0:length(aliases.files)
        pushfirst!(key, span(holder, at).first_byte)
        sites = get(aliases.includes, holder.path, IncludeSite[])
        isempty(sites) && return (root=holder.path, key=key)
        length(sites) == 1 || return nothing
        holder, at = only(sites).file, only(sites).call
    end
    return nothing
end

"""
`sibling_aliases` of alias `type` of `owner` for code of `mod`, with load place of each. Alias of other package loads
before package. Alias of package needs one definition that always runs in `owner` (`load_key`); else it drops.
"""
function sibling_places(
    aliases::WideAliases, owner::Module, mod::Module, type::Type
)::Vector{Sibling}
    candidates = sibling_aliases(owner, type)
    Base.moduleroot(owner) === Base.moduleroot(mod) ||
        return Sibling[(name=name, loaded=nothing) for name in candidates]
    found = Sibling[]
    for name in candidates
        wider = getglobal(owner, name)::Type
        places = PackageKey[]
        for file in aliases.files, node in forms(file, "const")
            (
                defines_alias(owner, file, node, name, wider) &&
                !isempty(load_key(aliases, owner, file, node, true))
            ) || continue
            place = package_key(aliases, file, node)
            isnothing(place) || push!(places, place)
        end
        length(places) == 1 && push!(found, (name=name, loaded=only(places)))
    end
    return found
end

"""
Aliases that bare names of `node` in `file` hold in `mod`. Package alias that `mod` defines adds its wide alias
(`wide_alias!`) when `node` loads after alias definition (`load_key`). Alias of other module adds aliases that module
defines for wider types of same family (`sibling_aliases`).
"""
function alias_names!(
    aliases::WideAliases,
    mod::Module,
    file::SyntaxFile,
    node::JS.TreeNode{<:JS.AbstractSyntaxData},
)::Vector{AliasName}
    # Code that ran keeps its place in load order, so `if` around it does not matter.
    found, used = AliasName[], load_key(aliases, mod, file, node, false)
    for leaf in bare_names(node)
        name = Symbol(source(file, leaf))
        type_alias(mod, name) || continue
        type = getglobal(mod, name)::Type
        push!(found, (text=String(name), type=type, wide=nothing))
        owner = something(binding_owner(mod, name))
        if owner !== mod
            for sibling in get!(
                () -> sibling_places(aliases, owner, mod, type),
                aliases.siblings,
                (owner=owner, name=name),
            )
                # Package alias must load before code that names it.
                place =
                    isnothing(sibling.loaded) ? nothing : package_key(aliases, file, node)
                isnothing(sibling.loaded) ||
                    (
                        !isnothing(place) &&
                        place.root == sibling.loaded.root &&
                        sibling.loaded.key < place.key
                    ) ||
                    continue
                wider = getglobal(owner, sibling.name)::Type
                text = sibling_text(mod, owner, sibling.name, wider)
                isnothing(text) || push!(found, (text=text, type=wider, wide=nothing))
            end
            continue
        end
        wide = wide_alias!(aliases, mod, name)
        !isnothing(wide) &&
            !isempty(used) &&
            wide.loaded < used &&
            push!(found, (text=String(wide.wider), type=wide.type, wide=wide))
    end
    return found
end

"""
`naming` of `type` in `mod` with alias `names` in place of type text they stand for, longest text first. Each name
stays only when text still names `type` (`names_type`). Imports keep roots that text names; `aliases` lists wide aliases.
"""
function aliased_naming(
    naming::Naming,
    type::Any,
    mod::Module,
    names::AbstractVector{
        <:NamedTuple{
            (:text, :type, :wide),
            <:Tuple{
                AbstractString,
                Any,
                Union{
                    Nothing,
                    NamedTuple{
                        (:name, :wider, :type, :expression, :edits, :loaded),
                        <:Tuple{
                            Symbol,
                            Symbol,
                            Any,
                            Any,
                            AbstractVector{<:Edit},
                            AbstractVector{<:Integer},
                        },
                    },
                },
            },
        },
    },
    variables::AbstractDict{Symbol,TypeVar},
)::@NamedTuple{text::String, imports::Vector{Module}, aliases::Vector{WideAlias}}
    # Declared type keeps `replace` result `String`: inference gives up on it, and conversion of `Any` invalidates.
    text::String, used = naming.text, WideAlias[]
    shown = [(alias=name, text=type_text(name.type, mod)) for name in names]
    for item in sort!(shown; by=item -> -length(item.text))
        name, printed = item.alias, item.text
        haskey(variables, Symbol(name.text)) && continue
        printed == name.text && continue
        # Name boundary on each side; following `{` would make text head of other type.
        replaced = replace(
            text, Regex("(?<![\\w!.\"])\\Q$printed\\E(?![\\w!{])") => name.text
        )
        replaced == text && continue
        # Same wide alias stands for one text, so `used` lists each once.
        candidate = isnothing(name.wide) ? used : WideAlias[used; something(name.wide)]
        names_type(mod, replaced, type, candidate, naming.imports, variables) || continue
        text, used = replaced, candidate
    end
    imports = let text = text
        Module[
            root for root in naming.imports if
            occursin(Regex("(?<![\\w.])\\Q$(nameof(root))\\E\\."), text)
        ]
    end
    return (text=text, imports=imports, aliases=used)
end

"""Whether `const` form `node` of `file` binds `name` to `type` as `mod` reads its text."""
function defines_alias(
    mod::Module,
    file::SyntaxFile,
    node::JS.TreeNode{<:JS.AbstractSyntaxData},
    name::Symbol,
    type::Any,
)::Bool
    parts = children_of(node)
    (length(parts) == 1 && kind_name(only(parts)) == "=") || return false
    assignment = only(parts)
    target, definition = children_of(assignment)
    (kind_name(target) == "Identifier" && source(file, target) == String(name)) ||
        return false
    value = annotation_value(
        mod, Meta.parse(source(file, definition); raise=false), Dict{Symbol,TypeVar}()
    )
    return !isnothing(value) && something(value) == type
end

"""
Insertion of `lines` on new lines after statement `node` of `file`, with its indent and blank line first; blank line
follows when code follows. `nothing` when other code or a trailing block comment shares the statement line.
"""
function insertion_after(
    file::SyntaxFile,
    node::JS.TreeNode{<:JS.AbstractSyntaxData},
    lines::AbstractVector{<:AbstractString},
)::Union{Nothing,Edit}
    whole, bytes = span(file, node), codeunits(file.text)
    owned = owned_lines(file, whole)
    isnothing(owned) && return nothing
    start = line_start(file, whole.first_byte)
    indent = String(bytes[start:(whole.first_byte - 1)])
    stop = last(owned) + 1
    after = stop < length(bytes) && bytes[stop + 1] != UInt8('\n') ? "\n" : ""
    return Edit(
        Span(file.path, stop, stop - 1, Precision.exact),
        "\n" * join(("\n$indent$line" for line in lines)) * after,
    )
end

"""
Wide alias of package alias `name` that `mod` defines: `Abstract` name for `widened_type` of its type. Fix defines it
after sole `const` definition in package files that surely runs in `mod` (`load_key`). `nothing` when type stays,
name is taken, Corset finds no such definition, or text needs import.
"""
function wide_alias!(
    aliases::WideAliases, mod::Module, name::Symbol
)::Union{Nothing,WideAlias}
    key = (owner=mod, name=name)
    haskey(aliases.found, key) && return aliases.found[key]
    aliases.found[key] = nothing
    type = getglobal(mod, name)
    wide, wider = widened_type(type), Symbol("Abstract", name)
    (wide == type || isdefinedglobal(mod, wider)) && return nothing
    sites = @NamedTuple{file::SyntaxFile, definition::SyntaxNode, loaded::Vector{Int}}[]
    for file in aliases.files, node in forms(file, "const")
        defines_alias(mod, file, node, name, type) || continue
        loaded = load_key(aliases, mod, file, node, true)
        isempty(loaded) || push!(sites, (file=file, definition=node, loaded=loaded))
    end
    length(sites) == 1 || return nothing
    site = only(sites)
    file, node = site.file, site.definition
    naming = type_naming(wide, mod, NO_IMPORTS)
    # Definition names only aliases that load before it.
    definition = children_of(only(children_of(node)))[2]
    named = aliased_naming(
        naming,
        wide,
        mod,
        alias_names!(aliases, mod, file, definition),
        Dict{Symbol,TypeVar}(),
    )
    names_type(mod, named.text, wide, named.aliases, Module[], Dict{Symbol,TypeVar}()) ||
        return nothing
    insertion = insertion_after(
        file,
        node,
        [
            "\"\"\"Wide form of `$name` for argument annotations.\"\"\"",
            "const $wider = $(named.text)",
        ],
    )
    isnothing(insertion) && return nothing
    edits = unique!(
        Edit{String}[insertion; [edit for alias in named.aliases for edit in alias.edits]]
    )
    expression = inlined_aliases(Meta.parse(named.text; raise=false), named.aliases)
    found = (
        name=name,
        wider=wider,
        type=wide,
        expression=expression,
        edits=edits,
        loaded=site.loaded,
    )
    aliases.found[key] = found
    return found
end
