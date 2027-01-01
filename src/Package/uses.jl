using ConcreteStructs: @concrete
using Random: AbstractRNG

"""Argument a value of lowered code comes from: position, or field name of closure object."""
const Origin = Union{Int,Symbol}

"""Wide form of `Origin` for argument annotations."""
const AbstractOrigin = Union{Integer,Symbol}

"""Argument uses of one method during `argument_uses`, by position and by captured field name."""
const Uses = Dict{Union{Int64,Symbol},<:ArgumentUse}

(::Type{Uses})(arguments::Any...; keywords...)::Uses =
    (Dict{Union{Int64,Symbol},ArgumentUse})(arguments...; keywords...)

"""Use without need: start of join (`record!`)."""
const NO_USE = ArgumentUse(Any[], Symbol[], FieldName[], false)

"""Type of each field of one closure type, by name: type of value its capture site holds (`capture_types`)."""
const Captures = Dict{Symbol,Type}

"""Captures of method that is no closure."""
const NO_CAPTURES = Captures()

"""
Locals of one lowered body, by slot: values each gets (`assigned`), origins (`Origin`) each holds, joined over every
value it gets, and value of each constant local (`constants`, see `constant_value`), `#self#` included. `body_locals`
builds index once per body, so slot read scans no statement.
"""
@concrete struct Locals
    assigned <: AbstractDict{<:Integer,<:AbstractVector{Any}}
    origins <: AbstractDict{<:Integer,<:AbstractVector{<:Union{Integer,Symbol}}}
    constants <: AbstractDict{<:Integer,Some{Any}}
end

"""`Locals` with concrete type parameters, for container elements."""
const PlainLocals = Locals{
    Dict{Int64,Vector{Any}},Dict{Int64,Vector{Union{Int64,Symbol}}},Dict{Int64,Some{Any}}
}

"""
Origins (`Origin`) value `operand` of lowered `code` can hold, for method with `nargs` arguments: argument or field of
closure object (`getfield(#self#, :name)`). Join ignores order: local (slot past arguments) holds origins of every
value it gets (`Locals`).
"""
function origins(
    code::AbstractVector{Any}, nargs::Integer, locals::Locals, @nospecialize(operand::Any)
)::Vector{Origin}
    operand isa Core.SSAValue && (operand = code[operand.id])
    # Lowering copies argument into local before body assigns it; slot 1 is callee.
    operand isa Core.SlotNumber && return if operand.id > nargs
        get(locals.origins, operand.id, Origin[])
    elseif operand.id >= 2
        Origin[operand.id - 1]
    else
        Origin[]
    end
    operand isa Expr || return Origin[]
    (
        operand.head === :call &&
        length(operand.args) == 3 &&
        lowered_value(code, operand.args[1]) === getfield
    ) || return Origin[]
    field = operand.args[3]
    return operand.args[2] == Core.SlotNumber(1) &&
           field isa QuoteNode &&
           field.value isa Symbol ? Origin[field.value] : Origin[]
end

"""
`Locals` of lowered `code` of `method`: origins join over assignments until none grows. `#self#` (slot 1) is constant
when function type of `method` is singleton: default-argument method calls own function through it.
"""
function body_locals(code::AbstractVector{Any}, method::Method)::Locals
    locals = Locals(
        Dict{Int,Vector{Any}}(), Dict{Int,Vector{Origin}}(), Dict{Int,Some{Any}}()
    )
    self = first(Facts.tuple_parameters(method.sig))
    Base.issingletontype(self) && (locals.constants[1] = Some{Any}(self.instance))
    nargs = Int(method.nargs)
    for statement in code
        statement isa Expr || continue
        target = statement.head === :(=) ? statement.args[1] : nothing
        target isa Core.SlotNumber &&
            push!(get!(Vector{Any}, locals.assigned, target.id), statement.args[2])
    end
    # Statement order: local read before its one assignment (cycle `T = Vector{T}` too) counts as not constant.
    for statement in code
        statement isa Expr || continue
        target = statement.head === :(=) ? statement.args[1] : nothing
        target isa Core.SlotNumber || continue
        length(locals.assigned[target.id]) == 1 || continue
        found = constant_value(code, locals, statement.args[2])
        isnothing(found) || (locals.constants[target.id] = found)
    end
    grown = true
    while grown
        grown = false
        for (slot, values) in locals.assigned, assigned in values
            known = get!(Vector{Origin}, locals.origins, slot)
            fresh = setdiff(origins(code, nargs, locals, assigned), known)
            isempty(fresh) || (append!(known, fresh); grown=true)
        end
    end
    return locals
end

"""
Declared type of argument `origin` of `method`: tuple for vararg argument. Closure field has type its capture site
gives (`captured`); `nothing` without one.
"""
function declared_type(
    method::Method, origin::AbstractOrigin, captured::AbstractDict{Symbol,<:Type}
)::Union{Nothing,Type}
    origin isa Int || return get(captured, origin, nothing)
    parameters = Facts.tuple_parameters(method.sig)
    length(parameters) > origin || return nothing
    parameter = parameters[origin + 1]
    return Base.rewrap_unionall(
        Base.isvarargtype(parameter) ? Tuple{parameter} : parameter, method.sig
    )
end

"""
Known type of `operand` of lowered `code` of `method` with closure fields `captured`: declared type of its one origin
(`held`), literal, value of constant global, or declared type of other global; else `Any`.
"""
function operand_type(
    code::AbstractVector{Any},
    method::Method,
    @nospecialize(operand::Any),
    held::AbstractVector{<:AbstractOrigin},
    captured::AbstractDict{Symbol,<:Type},
)::Type
    declared = length(held) == 1 ? declared_type(method, only(held), captured) : nothing
    isnothing(declared) || return declared
    operand isa Core.SSAValue && (operand = code[operand.id])
    operand isa QuoteNode && return Core.Typeof(operand.value)
    operand isa Union{Core.SlotNumber,Expr} && return Any
    operand isa GlobalRef || return Core.Typeof(operand)
    isdefined(operand.mod, operand.name) || return Any
    # Body can rebind non-constant global to value of other type.
    return isconst(operand.mod, operand.name) ?
           Core.Typeof(getglobal(operand.mod, operand.name)) :
           Core.get_binding_type(operand.mod, operand.name)
end

"""Call of statement `index` of lowered `code`: right side of assignment, or statement itself."""
function statement_call(code::AbstractVector{Any}, index::Integer)::Any
    statement = code[index]
    return statement isa Expr && statement.head === :(=) ? statement.args[2] : statement
end

"""Whether statement `index` of lowered `code` is splat call (`Core._apply_iterate`): `lowered_calls` keeps leading operands only."""
function splat_call(code::AbstractVector{Any}, index::Integer)::Bool
    call = statement_call(code, index)
    return call isa Expr && lowered_value(code, call.args[1]) === Core._apply_iterate
end

"""Whether argument `position` of call to `method` lands in its vararg parameter."""
vararg_position(method::Method, position::Integer)::Bool = (
    parameters=Facts.tuple_parameters(method.sig);
    Base.isvarargtype(last(parameters)) && position >= length(parameters) - 1
)

"""
Value of `operand` of lowered `code` on every run, when constant: constant global, `Module.name` of constant in constant
module, literal, local assigned once, or type application of constant values. `nothing` for other operand: argument,
closure, call result, static parameter, non-constant global. Local reads `locals.constants`.
"""
function constant_value(
    code::AbstractVector{Any}, locals::Locals, @nospecialize(operand::Any)
)::Union{Nothing,Some{Any}}
    operand isa Core.SSAValue && return constant_value(code, locals, code[operand.id])
    operand isa Core.SlotNumber && return get(locals.constants, operand.id, nothing)
    operand isa QuoteNode && return Some{Any}(operand.value)
    operand isa GlobalRef &&
        return isdefined(operand.mod, operand.name) && isconst(operand.mod, operand.name) ?
               Some{Any}(getglobal(operand.mod, operand.name)) : nothing
    operand isa Expr || return Some{Any}(operand)
    operand.head === :call || return nothing
    known = Union{Nothing,Some{Any}}[
        constant_value(code, locals, part) for part in operand.args
    ]
    any(isnothing, known) && return nothing
    (callee, parts...) = Any[something(part) for part in known]
    callee === Core.apply_type && return try
        Some{Any}(Core.apply_type(parts...))
    catch error
        # Builtin `apply_type` rejects bad parameter count or kind; it runs no package code.
        error isa Union{TypeError,ErrorException} ? nothing : rethrow()
    end
    # Lowering turns `Base.f` into `getproperty(Base, :f)`.
    (
        callee === getproperty &&
        length(parts) == 2 &&
        parts[1] isa Module &&
        parts[2] isa Symbol
    ) || return nothing
    (owner, name) = parts
    return isdefined(owner, name) && isconst(owner, name) ?
           Some{Any}(getglobal(owner, name)) : nothing
end

"""Type `new` operand `operand` of lowered `code` builds: global, or `apply_type` of global, as closure over typed captures."""
function built_type(code::AbstractVector{Any}, @nospecialize(operand::Any))::Any
    operand isa Core.SSAValue && (operand = code[operand.id])
    operand isa Expr &&
        operand.head === :call &&
        lowered_value(code, operand.args[1]) === Core.apply_type &&
        (operand = operand.args[2])
    return lowered_value(code, operand)
end

"""Name of closure type `type` among `closures`; `nothing` for other type."""
function closure_name(
    @nospecialize(type::Any), closures::AbstractDict{Core.TypeName,<:AbstractVector{Method}}
)::Union{Nothing,Core.TypeName}
    wrapper = Base.unwrap_unionall(type)
    return wrapper isa DataType && haskey(closures, wrapper.name) ? wrapper.name : nothing
end

"""`new` statement of closure type: index of lowered body that holds it, and statement."""
const CaptureSite = @NamedTuple{index::Int, built::Expr}

"""`new` statements of closure types in lowered `bodies`, by closure type name."""
function capture_sites(
    bodies::AbstractVector{<:Tuple{Method,AbstractVector{Any},Type}},
    closures::AbstractDict{Core.TypeName,<:AbstractVector{Method}},
)::IdDict{Core.TypeName,Vector{CaptureSite}}
    sites = IdDict{Core.TypeName,Vector{CaptureSite}}()
    for (index, (_, code, _)) in pairs(bodies), statement in code
        built =
            statement isa Expr && statement.head === :(=) ? statement.args[2] : statement
        built isa Expr || continue
        built.head === :new || continue
        name = closure_name(built_type(code, built.args[1]), closures)
        isnothing(name) || push!(get!(Vector{CaptureSite}, sites, name), (; index, built))
    end
    return sites
end

"""
Fields of closure type `name` (`Captures`) into `captured`, from its capture `sites`: known type of each operand of
`new` (`operand_type`). Sites join. Site inside closure reads fields of that closure first.
"""
function capture_types!(
    captured::IdDict{Core.TypeName,Captures},
    name::Core.TypeName,
    sites::IdDict{Core.TypeName,Vector{CaptureSite}},
    bodies::AbstractVector{<:Tuple{Method,AbstractVector{Any},Type}},
    locals::AbstractVector{<:Locals},
    closures::AbstractDict{Core.TypeName,<:AbstractVector{Method}},
)::Captures
    haskey(captured, name) && return captured[name]
    # Entry exists before sites fill it: closure that builds own type reads it unfilled, so recursion ends.
    fields = captured[name] = Captures()
    for (; index, built) in sites[name]
        (method, code, key) = bodies[index]
        around = closure_name(key, closures)
        outer =
            isnothing(around) || !haskey(sites, around) ? NO_CAPTURES :
            capture_types!(captured, around, sites, bodies, locals, closures)
        for (field, operand) in zip(
            fieldnames(Base.unwrap_unionall(built_type(code, built.args[1]))),
            built.args[2:end],
        )
            type = operand_type(
                code,
                method,
                operand,
                origins(code, Int(method.nargs), locals[index], operand),
                outer,
            )
            fields[field] = haskey(fields, field) ? Union{fields[field],type} : type
        end
    end
    return fields
end

"""Join `use` into entry `key` of `uses`; return whether entry grew."""
function record!(uses::Uses, key::AbstractOrigin, use::ArgumentUse)::Bool
    old = get(uses, key, NO_USE)
    stored, properties, fields = union(old.stored, use.stored),
    union(old.properties, use.properties),
    union(old.fields, use.fields)
    written = old.written || use.written
    grown =
        length(stored) > length(old.stored) ||
        length(properties) > length(old.properties) ||
        length(fields) > length(old.fields) ||
        written > old.written
    grown || return false
    uses[key] = ArgumentUse(stored, properties, fields, written)
    return true
end

"""
Record declared field types required by operands of package struct constructor.
Skip closures, foreign types, fields with free type variables and calls without one operand per field.
"""
function push_field_uses!(
    fixed::AbstractVector{<:Tuple{Origin,ArgumentUse}},
    @nospecialize(type::Any),
    held::AbstractVector{<:AbstractVector{<:AbstractOrigin}},
    modules::AbstractSet{Module},
)::Nothing
    wrapper = Base.unwrap_unionall(type)
    wrapper isa DataType || return nothing
    (wrapper.name.module in modules && isstructtype(wrapper) && !(wrapper <: Function)) ||
        return nothing
    fields = fieldtypes(wrapper)
    length(fields) == length(held) || return nothing
    for (field, reached) in zip(fields, held)
        (isempty(reached) || Base.has_free_typevars(field)) && continue
        use = ArgumentUse(Any[field], Symbol[], FieldName[], false)
        for origin in reached
            push!(fixed, (origin, use))
        end
    end
    return nothing
end

"""
Package methods by callee type for `argument_uses`: `exact` by concrete callee type, `inexact_keys` with
`inexact_methods` for other keys, and `reached` by each callee type `targets!` saw. Calls repeat callee types, so
subtype tests run once per type.
"""
@concrete struct Targets
    exact <: AbstractDict{<:Type,<:AbstractVector{Method}}
    inexact_keys <: AbstractVector{<:Type}
    inexact_methods <: AbstractVector{Method}
    reached <: AbstractDict{<:Type,<:AbstractVector{Method}}
end

"""Package methods call of `callee` value can run (`Targets`); first call of each callee type stores them in `reached`."""
function targets!(targets::Targets, @nospecialize(callee::Any))::Vector{Method}
    isnothing(callee) && return Method[]
    type = Core.Typeof(callee)
    haskey(targets.reached, type) && return targets.reached[type]
    # Broadcast: closure over callee type compiles once per type (`perf.jl`).
    return targets.reached[type] = [
        get(targets.exact, type, Method[]);
        targets.inexact_methods[Ref{Type}(type) .<: targets.inexact_keys]
    ]
end

"""
Fields that `getproperty` or `getfield` call `callee` with field `name` reads from operand of `type`: constant name, or
field at constant position of concrete `type`. Position on other type stays position (`Facts.field_read` proves it).
Computed name reads each field of each concrete member; other type gives none.
"""
function read_fields(
    @nospecialize(callee::Any), name::Union{Nothing,Some{Any}}, @nospecialize(type::Type)
)::Vector{FieldName}
    selector = isnothing(name) ? nothing : something(name)
    selector isa Symbol && return FieldName[selector]
    # Tuple field names are positions: wider tuple type keeps them.
    type <: Tuple && return FieldName[]
    members = Base.uniontypes(type)
    concrete = all(member -> member isa DataType && isconcretetype(member), members)
    if callee === getfield && selector isa Int
        (concrete && isone(length(members))) || return FieldName[selector]
        return 1 <= selector <= fieldcount(type) ? FieldName[fieldname(type, selector)] :
               FieldName[]
    end
    concrete || return FieldName[]
    return unique!(FieldName[field for member in members for field in fieldnames(member)])
end

"""
Operand positions that call of `!` function writes, by `types`: callable, stream, RNG and bits operands write nothing
(`rand!(rng, d, xs)`). Run ends at first array, dict or set; other operand can be functor (`map!(f, dest, xs)`).
Effects engine has its own rules (`Effects.written_position`).
"""
function written_operands(types::AbstractVector{<:Type})::Vector{Int}
    found = Int[]
    for (position, type) in pairs(types)
        (type <: Union{Base.Callable,IO,AbstractRNG} || isbitstype(type)) && continue
        push!(found, position)
        type <: Union{AbstractArray,AbstractDict,AbstractSet} && break
    end
    return found
end

"""
Steps of `method` with lowered `code`, `locals` and closure fields `captured` for `argument_uses`: fixed uses of
operand origins, and links from origin to entry `key` of other methods. `targets!` gives package methods callee value
can run.
"""
function use_steps!(
    code::AbstractVector{Any},
    method::Method,
    locals::Locals,
    captured::AbstractDict{Symbol,<:Type},
    targets::Targets,
    closures::AbstractDict{Core.TypeName,<:AbstractVector{Method}},
    modules::AbstractSet{Module},
)::Tuple{
    Vector{Tuple{Origin,Facts.PlainArgumentUse}},Vector{Tuple{Origin,Vector{Method},Int}}
}
    fixed, links = Tuple{Origin,Facts.PlainArgumentUse}[],
    Tuple{Origin,Vector{Method},Int}[]
    nargs = Int(method.nargs)
    for (index, callee, head, operands) in lowered_calls(code)
        held = Vector{Origin}[origins(code, nargs, locals, operand) for operand in operands]
        types = Type[
            operand_type(code, method, operand, origins, captured) for
            (operand, origins) in zip(operands, held)
        ]
        callee === Core.kwcall &&
            length(operands) >= 2 &&
            (
                (callee, head, operands, held, types) = (
                    lowered_value(code, operands[2]),
                    operands[2],
                    operands[3:end],
                    held[3:end],
                    types[3:end],
                )
            )
        push_field_uses!(fixed, callee, held, modules)
        # Property read (`x.name`) needs type that has property: wider type need not.
        if (callee === getproperty || callee === getfield) && length(operands) >= 2
            read = read_fields(callee, constant_value(code, locals, operands[2]), types[1])
            use =
                callee === getfield ? ArgumentUse(Any[], Symbol[], read, false) :
                ArgumentUse(Any[], Symbol[read...], FieldName[], false)
            isempty(read) || foreach(origin -> push!(fixed, (origin, use)), held[1])
        end
        # Result annotation lowers to `convert` to constant type: argument there must fit, as in field store.
        target =
            callee === convert && length(operands) == 2 ?
            constant_value(code, locals, operands[1]) : nothing
        if !isnothing(target) && something(target) isa Type
            for origin in held[2]
                push!(
                    fixed,
                    (
                        origin,
                        ArgumentUse(Any[something(target)], Symbol[], FieldName[], false),
                    ),
                )
            end
        end
        # `!` function writes container operand: its parameters must stay exact (`push!(v, 1.5)`).
        # `nameof(::Function)` infers `Any`: two methods match.
        if callee isa Function && endswith(String(nameof(callee)::Symbol), "!")
            for position in written_operands(types), origin in held[position]
                push!(fixed, (origin, ArgumentUse(Any[], Symbol[], FieldName[], true)))
            end
        end
        constant = constant_value(code, locals, head)
        # Open callee and splat hide callee or its positions (`ArgumentUse` blind spots).
        (isnothing(constant) || splat_call(code, index)) && continue
        candidates = targets!(targets, something(constant))
        # Broadcast over `Ref{Type}`: closure over signature, or `Ref(signature)`, compiles once per signature (`perf.jl`).
        callees = candidates[typeintersect.(Ref{Type}(Tuple{Any,types...}), Type[target.sig for target in candidates]) .!== Union{}]
        for (position, reached) in pairs(held), origin in reached
            exact = filter(target -> !vararg_position(target, position), callees)
            isempty(exact) || push!(links, (origin, exact, position))
        end
    end
    for statement in code
        built =
            statement isa Expr && statement.head === :(=) ? statement.args[2] : statement
        built isa Expr || continue
        built.head === :new || continue
        type, held = built_type(code, built.args[1]),
        Vector{Origin}[
            origins(code, nargs, locals, operand) for operand in built.args[2:end]
        ]
        push_field_uses!(fixed, type, held, modules)
        name = closure_name(type, closures)
        isnothing(name) && continue
        names = fieldnames(Base.unwrap_unionall(type))
        for (index, reached) in pairs(held), origin in reached
            index > length(names) || push!(links, (origin, closures[name], -index))
        end
    end
    return fixed, links
end

"""
Argument uses of lowered `bodies` (`lowered_bodies`) of package `modules` that need declared container type
(`ArgumentUse`), by method and position. Passes repeat until no use grows: each joins stores of package callee
arguments, including keyword bodies (`Core.kwcall`), and of closure fields into operands that reach them.
"""
function argument_uses(
    bodies::AbstractVector{<:Tuple{Method,AbstractVector{Any},Type}},
    modules::AbstractSet{Module},
)::IdDict{Method,Dict{Int,ArgumentUse}}
    exact, inexact_keys, inexact_methods, closures = IdDict{Type,Vector{Method}}(),
    Type[], Method[],
    IdDict{Core.TypeName,Vector{Method}}()
    for (method, _, key) in bodies
        if isconcretetype(key)
            push!(get!(Vector{Method}, exact, key), method)
        else
            push!(inexact_keys, key)
            push!(inexact_methods, method)
        end
        wrapper = Base.unwrap_unionall(key)
        wrapper isa DataType &&
            wrapper <: Function &&
            push!(get!(Vector{Method}, closures, wrapper.name), method)
    end
    targets = Targets(exact, inexact_keys, inexact_methods, IdDict{Type,Vector{Method}}())
    uses = IdDict{Method,Uses}(method => Uses() for (method, _, _) in bodies)
    links = Tuple{Uses,Origin,Vector{Method},Int}[]
    locals = PlainLocals[body_locals(code, method) for (method, code, _) in bodies]
    sites, captured = capture_sites(bodies, closures), IdDict{Core.TypeName,Captures}()
    for (index, (method, code, key)) in pairs(bodies)
        name = closure_name(key, closures)
        fields =
            isnothing(name) || !haskey(sites, name) ? NO_CAPTURES :
            capture_types!(captured, name, sites, bodies, locals, closures)
        fixed, own = use_steps!(
            code, method, locals[index], fields, targets, closures, modules
        )
        foreach(((found, use),) -> record!(uses[method], found, use), fixed)
        append!(
            links, [(uses[method], found, callees, key) for (found, callees, key) in own]
        )
    end
    grown = true
    while grown
        grown = false
        for (into, key, callees, link) in links, callee in callees
            # Negative link names closure field by position. Callee read counts: widened caller passes values callee rejects.
            use = get(
                uses[callee],
                link > 0 ? link :
                fieldnames(Base.unwrap_unionall(callee_type(callee)))[-link],
                nothing,
            )
            isnothing(use) || (grown |= record!(into, key, use))
        end
    end
    return IdDict{Method,Dict{Int,ArgumentUse}}(
        method => Dict{Int,ArgumentUse}(key => use for (key, use) in found if key isa Int)
        for (method, found) in uses if any(key -> key isa Int, keys(found))
    )
end
