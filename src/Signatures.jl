"""
Stand-in signatures: argument types `inference` stage infers package methods with.
Generic argument gets stand-ins that fit its bound; package abstract type gets each package struct below it.
"""
module Signatures

using EnumX: @enumx
using ..StandIns: StandIns, ArrayStandIn, DenseStandIn, FunctionStandIn
using ..Facts: tuple_parameters

"""Most signatures per method; inference skips further combinations."""
const LIMIT = 8

"""
Stand-in signatures of package `method`, at most `LIMIT`; `over_limit` when more combinations exist. `bare` lists
argument positions (1 is first argument after callee) that keep declared type, since no stand-in fits it.
"""
struct MethodSignatures
    method::Method
    signatures::Vector{Type}
    bare::Vector{Int}
    over_limit::Bool
end

"""
Members of `candidates` below `bound`. Loop instead of closure: closure capturing type value has type parameter
`Type{value}`, so it compiles once per bound.
"""
function fitting(candidates::Any, bound::Type)::Vector{Type}
    found = Type[]
    for candidate in candidates
        candidate <: bound && push!(found, candidate)
    end
    return found
end

"""
Array stand-ins for `bound` (`types.md`, Arguments without stand-in): first stand-in kind that fits, shaped as bound
shapes it (`ArrayStandIn{<:AbstractString, 1}`); union bound gives one per member. Element and dimensions that bound
leaves open stay open, except element bound below `Any` that number stand-ins fit (`numbered`).
"""
function arrays(bound::Type)::Vector{Type}
    for kind in (ArrayStandIn, DenseStandIn)
        found, families = Type[], typeintersect(kind, bound)
        for family in (families isa Union ? Base.uniontypes(families) : Any[families])
            # Intersection can be wider than exact one: stand-in must fit bound.
            family !== Union{} && family <: bound && append!(found, numbered(family))
        end
        isempty(found) || return found
    end
    return Type[]
end

"""
Array stand-in `family` with each number stand-in for element whose bound lies below `Any` (`AbstractVector{<:Real}`),
as number argument takes them; `family` alone when none fits.
"""
function numbered(family::Type)::Vector{Type}
    body = Base.unwrap_unionall(family)::DataType
    element, found = first(body.parameters), Type[]
    element isa TypeVar || return Type[family]
    element.ub === Any && return Type[family]
    for number in fitting(StandIns.NUMBERS, element.ub)
        element.lb <: number && push!(found, Base.rewrap_unionall(body.name.wrapper{number, last(body.parameters)}, family))
    end
    return isempty(found) ? Type[family] : found
end

"""
Base collection that stands for string, dictionary or set argument: `String` for `AbstractString`, `Dict` and `Set`
with parameters of bound (`AbstractDict{Symbol, <:Real}` gives `Dict{Symbol, <:Real}`). Callers pass them most, and
code declared them before widening, so inference keeps what it saw. Union with other types gets none.
"""
function collection_stand_ins(bound::Type)::Vector{Type}
    bound <: AbstractString && String <: bound && return Type[String]
    for (abstract, kind) in ((AbstractDict, Dict), (AbstractSet, Set))
        bound <: abstract || continue
        family = typeintersect(kind, bound)
        family !== Union{} && family <: bound && return Type[family]
    end
    return Type[]
end

"""Types that stand for argument of declared type `bound`; `structs` are package struct stand-ins. Empty when none fits."""
function stand_ins(bound::Type, structs::AbstractVector{<:Type})::Vector{Type}
    bound === Any && return Type[]
    isconcretetype(bound) && return Type[bound]
    numbers = fitting(StandIns.NUMBERS, bound)
    isempty(numbers) || return numbers
    found = bound <: AbstractArray ? arrays(bound) : Type[]
    isempty(found) || return found
    range = UnitRange{StandIns.IntStandIn}
    bound <: AbstractUnitRange && range <: bound && return Type[range]
    FunctionStandIn <: bound && return Type[FunctionStandIn]
    collections = collection_stand_ins(bound)
    isempty(collections) || return collections
    return fitting(structs, bound)
end

"""`type` with `value` for its outer type variable; `nothing` when struct parameter bound inside `type` rejects `value`."""
function applied(type::UnionAll, @nospecialize(value::Any))::Union{Nothing, Type}
    return try
        type{value}
    catch error
        # `Bounded{E, V} where V <: AbstractVector` takes `V` only below `AbstractVector{E}`, as struct declares.
        error isa TypeError || rethrow()
        nothing
    end
end

"""
Stand-in for type variable that counts tuple length (`counts_length!`): 2 runs both cases of tuple recursion
(`first` and `Base.tail`). Free length makes inference give `Any` for `map` over `NTuple{N}`.
"""
const TUPLE_LENGTH = 2

"""
Whether `type` uses `variable` as tuple length: `Vararg` count (`NTuple{N, T}`), or struct parameter that field type
of struct uses so (`Sized{N}` with `values::NTuple{N, Float64}`). `seen` holds struct parameters checked, so recursion ends.
"""
function counts_length!(@nospecialize(type::Any), variable::TypeVar, seen::AbstractSet{<:Tuple{Core.TypeName, Integer}})::Bool
    type isa Union && return counts_length!(type.a, variable, seen) || counts_length!(type.b, variable, seen)
    type isa UnionAll && return counts_length!(type.var.ub, variable, seen) || counts_length!(type.body, variable, seen)
    # Bare `Vararg` (`Tuple{Vararg}`) defines neither count nor element type.
    Base.isvarargtype(type) && return (isdefined(type, :N) && type.N === variable) || (isdefined(type, :T) && counts_length!(type.T, variable, seen))
    type isa DataType || return false
    for (position, parameter) in enumerate(type.parameters)
        parameter === variable && length_parameter!(type.name, position, seen) && return true
        counts_length!(parameter, variable, seen) && return true
    end
    return false
end

"""Whether struct `name` uses its parameter at `position` as tuple length in field type (`counts_length!`)."""
function length_parameter!(name::Core.TypeName, position::Integer, seen::AbstractSet{<:Tuple{Core.TypeName, Integer}})::Bool
    (name, position) in seen && return false
    push!(seen, (name, position))
    generic = Base.unwrap_unionall(name.wrapper)
    generic isa DataType || return false
    # Tuple and `NamedTuple` have no fixed field count; their element types reach `counts_length!` as parameters.
    count = Base.datatype_fieldcount(generic)
    isnothing(count) && return false
    parameter = generic.parameters[position]
    parameter isa TypeVar || return false
    for index in 1:count
        counts_length!(fieldtype(generic, index), parameter, seen) && return true
    end
    return false
end

"""
Whether unit argument type `unit` holds tuple length stand-in that `declared` argument type leaves open: struct
parameter `TUPLE_LENGTH` at length position (`length_parameter!`), and type with length 3 there still fits declared
type (`Sized{2}` for `Sized`). Nested parameter compares with declared parameter it fills (`declared_parameter`).
`declared` wraps its type variables.
"""
function chosen_length(@nospecialize(unit::Any), @nospecialize(declared::Any))::Bool
    unit isa DataType || return false
    declared isa TypeVar && (declared = declared.ub)
    declared isa Type || (declared = Any)
    bare = Base.unwrap_unionall(declared)
    for (position, parameter) in enumerate(unit.parameters)
        if parameter === TUPLE_LENGTH && length_parameter!(unit.name, position, Set{Tuple{Core.TypeName, Int}}())
            other = other_length(unit, position)
            # Type that takes no other length counts too: Corset cannot tell where length came from.
            (isnothing(other) || other <: declared) && return true
        end
        filled = declared_parameter(bare, unit, position)
        # Value parameter (`1` of `Vector{T}`) is no type: `UnionAll` cannot wrap it.
        chosen_length(parameter, filled isa Union{Type, TypeVar} ? Base.rewrap_unionall(filled, declared) : filled) && return true
    end
    return false
end

"""
Parameter of declared type `bare` that parameter of `unit` at `position` fills: same position of same type name, or
element of trailing `Vararg` past it; `Any` when `bare` has other type name.
"""
function declared_parameter(@nospecialize(bare::Any), unit::DataType, position::Integer)::Any
    bare isa DataType || return Any
    bare.name === unit.name || return Any
    parameters = bare.parameters
    isempty(parameters) && return Any
    position < length(parameters) && return Base.unwrapva(parameters[position])
    Base.isvarargtype(last(parameters)) && return Base.unwrapva(last(parameters))
    position == length(parameters) || throw(ArgumentError("$unit has parameter $position, declared $bare has $(length(parameters))"))
    return last(parameters)
end

"""Type `unit` with other length `TUPLE_LENGTH + 1` at `position`; `nothing` when bounds reject it."""
function other_length(unit::DataType, position::Integer)::Union{Nothing, Type}
    parameters = Any[unit.parameters...]
    parameters[position] = TUPLE_LENGTH + 1
    return try
        Core.apply_type(unit.name.wrapper, parameters...)
    catch error
        error isa TypeError || rethrow()
        nothing
    end
end

"""
Stand-ins for type `variable` of `body`: those its bound fits (`stand_ins`), or `TUPLE_LENGTH` for unbounded variable
that counts tuple length. Bound that names other variable (`T <: S`) takes no stand-in, so variable stays free.
"""
function variable_stand_ins(variable::TypeVar, @nospecialize(body::Any), structs::AbstractVector{<:Type})::Vector{Any}
    variable.ub isa Type || return Any[]
    found = Any[value for value in stand_ins(variable.ub, structs) if variable.lb <: value]
    isempty(found) || return found
    variable.ub === Any || return found
    variable.lb === Union{} || return found
    return counts_length!(body, variable, Set{Tuple{Core.TypeName, Int}}()) ? Any[TUPLE_LENGTH] : found
end

"""
Types with stand-ins for type variables of `type`, outermost first; variable that no stand-in fits stays free.
Stops after more than `LIMIT` types, so caller sees overflow.
"""
function instantiate(type::Type, structs::AbstractVector{<:Type})::Vector{Type}
    type isa UnionAll || return Type[type]
    variable, applications = type.var, Type[]
    for value in variable_stand_ins(variable, type.body, structs)
        application = applied(type, value)
        isnothing(application) || push!(applications, application)
    end
    isempty(applications) && return Type[UnionAll(variable, inner) for inner in instantiate(type.body, structs)]
    found = Type[]
    for application in applications
        append!(found, instantiate(application, structs))
        length(found) > LIMIT && break
    end
    return found
end

"""Most rounds of `struct_stand_ins`: depth of struct parameter bounded by package struct."""
const ROUNDS = 4

"""`type` with each free variable set to its upper bound; stays `UnionAll` when struct rejects bound."""
function bounded(type::Type)::Type
    type isa UnionAll || return type
    application = applied(type, type.var.ub)
    return isnothing(application) ? type : bounded(application)
end

"""Whether struct `type` has values: concrete, and no field type `Union{}` (bound `Any` as tuple length)."""
inhabited(type::Type)::Bool = isconcretetype(type) && !any(field -> field === Union{}, fieldtypes(type))

"""First member of each of `groups`, then second of each, and so on."""
function interleaved(groups::AbstractVector{<:AbstractVector{<:Type}})::Vector{Type}
    foreach(Base.require_one_based_indexing, groups)
    found = Type[]
    for index in 1:maximum(length, groups; init = 0), group in groups
        index <= length(group) && push!(found, group[index])
    end
    return found
end

"""
Concrete stand-ins for package `structs` as written (`UnionAll` for parametric struct). Each round gives parameters
struct stand-ins of round before, so `Outer{S <: Inner}` gets one once `Inner` has one. Parameter no stand-in fits
takes its bound: field of type `Any` holds data that gives no findings, as `::Any` argument does. Union argument cut
at `LIMIT` reaches most structs and most data: stand-ins without bound come first, and first stand-in of each struct
comes before second of any.
"""
function struct_stand_ins(structs::AbstractVector{<:Type})::Vector{Type}
    found = Type[]
    for _ in 1:ROUNDS
        exact, filled = Vector{Type}[], Vector{Type}[]
        for type in structs
            push!(exact, Type[]), push!(filled, Type[])
            for instance in instantiate(type, found)
                stand_in = bounded(instance)
                inhabited(stand_in) && push!(stand_in === instance ? last(exact) : last(filled), stand_in)
            end
        end
        # No `unique!`: target methods invalidate it on `Vector{Type}`, and distinct structs give distinct stand-ins.
        next = [interleaved(exact); interleaved(filled)]
        next == found && break
        found = next
    end
    return found
end

"""Choices for argument `parameter` of `signature`; records position in `bare` when no stand-in fits."""
function choices!(parameter::Any, position::Integer, signature::Type, structs::AbstractVector{<:Type}, bare::AbstractVector{<:Integer})::Vector{Any}
    element = Base.unwrapva(parameter)
    # Free type variable keeps whole signature generic, so its arguments keep declared types.
    found = signature isa UnionAll ? Type[] : stand_ins(element, structs)
    isempty(found) && !Base.isdispatchelem(element) && push!(bare, position)
    isempty(found) && return Any[parameter]
    # Method signature spells fixed-length `Vararg` as separate arguments, so `Vararg` here has open length.
    return Any[Base.isvarargtype(parameter) ? Vararg{value} : value for value in found]
end

"""
First `limit` combinations of one entry per position of `options`, first position fastest as `Iterators.product`
orders them, and whether more exist. `Iterators.product` over splatted options compiles once per argument count.
"""
function combinations(options::AbstractVector{<:AbstractVector}, limit::Integer)::Tuple{Vector{Vector{Any}}, Bool}
    Base.require_one_based_indexing(options)
    foreach(Base.require_one_based_indexing, options)
    found, indices = Vector{Any}[], ones(Int, length(options))
    more = !any(isempty, options)
    while more
        length(found) < limit || return found, true
        push!(found, Any[options[position][indices[position]] for position in eachindex(options)])
        position = findfirst(position -> indices[position] < length(options[position]), eachindex(options))
        more = !isnothing(position)
        more && (indices[1:(position - 1)] .= 1; indices[position] += 1)
    end
    return found, false
end

"""Stand-in signatures of `method`; `structs` come from `struct_stand_ins`."""
function method_signatures(method::Method, structs::AbstractVector{<:Type})::MethodSignatures
    instantiated = instantiate(method.sig, structs)
    signatures, bare = Type[], Int[]
    over_limit = length(instantiated) > LIMIT
    for signature in first(instantiated, LIMIT)
        parameters = tuple_parameters(signature)
        options = Vector{Any}[Any[first(parameters)]]
        # Loop instead of generator: closure capturing `signature` compiles once per method (`fitting`).
        for position in 2:length(parameters)
            push!(options, choices!(parameters[position], position - 1, signature, structs, bare))
        end
        found, more = combinations(options, LIMIT - length(signatures))
        over_limit |= more
        for combination in found
            push!(signatures, Base.rewrap_unionall(Tuple{combination...}, signature))
        end
    end
    return MethodSignatures(method, signatures, sort!(unique!(bare)), over_limit)
end

"""
Provenance of argument data (`effects.md`, Provenance): `code` when compiler sees same open type; `opaque` when Corset
chose its type; `opt_out` for type code declares `Any`.
"""
@enumx Provenance code opaque opt_out

"""
Whether `type` holds open type: function stand-in, type variable (`ArrayStandIn{<:Any, 1}`), or type parameter that is
not concrete, at any depth.
"""
function holds_open(type::Any)::Bool
    type === FunctionStandIn && return true
    type isa UnionAll && return true
    type isa DataType || return false
    return any(parameter -> parameter isa Type && (!isconcretetype(parameter) || holds_open(parameter)), type.parameters)
end

"""Whether `type` names `Any` as type parameter at any depth (`Vector{Any}`, `Dict{Symbol, Any}`)."""
function names_any(type::Any)::Bool
    type isa DataType || return false
    return any(parameter -> parameter === Any || names_any(parameter), type.parameters)
end

"""
Declared type of argument `position` (1 is first argument after callee) of `method`. `Vararg` tail covers later
positions: stand-in length expands `Vararg{T, N}` (`TUPLE_LENGTH`).
"""
function declared_argument(method::Method, position::Integer)::Any
    parameters = tuple_parameters(method.sig)
    position < length(parameters) && return Base.unwrapva(parameters[position + 1])
    Base.isvarargtype(last(parameters)) || throw(ArgumentError("method $method has no argument $position"))
    return Base.unwrapva(last(parameters))
end

"""
Provenance of argument `position` (1 is first argument after callee) of `method` with unit argument type `type`.
`stand_in`: stand-in signatures gave unit, so type that differs from declared type is stand-in Corset chose.
`explicit_any`: source declares argument `::Any`.
"""
function provenance(method::Method, type::Any, position::Integer, stand_in::Bool, explicit_any::Bool)::Provenance.T
    # Function and array stand-ins come from Corset only, also in signatures calls reach.
    stand_in_type = type === FunctionStandIn || StandIns.array_stand_in(type)
    stand_in_type && holds_open(type) && return Provenance.opaque
    stand_in || return Provenance.code
    # Type variable that no stand-in fits: unbounded one hides nothing, as untyped argument; bounded one is Corset choice.
    type isa TypeVar && return type.ub === Any ? Provenance.code : Provenance.opaque
    type === Any && return explicit_any ? Provenance.opt_out : Provenance.code
    Base.isdispatchelem(type) || return Provenance.opaque
    type == declared_argument(method, position) && return names_any(type) ? Provenance.opt_out : Provenance.code
    return holds_open(type) ? Provenance.opaque : Provenance.code
end

"""
Provenance of each argument of unit `signature` of `method`, callee first (`provenance`): callee is `code`. `opted`
lists argument positions source declares `::Any`.
"""
function argument_provenance(method::Method, signature::Type, stand_in::Bool, opted::AbstractVector{<:Integer})::Vector{Provenance.T}
    arguments = tuple_parameters(signature)
    found = Provenance.T[Provenance.code]
    for position in 1:(length(arguments) - 1)
        push!(found, provenance(method, Base.unwrapva(arguments[position + 1]), position, stand_in, position in opted))
    end
    return found
end

end
