"""
`operator-consistency` (F22, F104): equality, `hash` and `isless` break Base contract; method on derived operator.

## Description
Reports package type whose equality, `hash` and `isless` methods break contract Base documents for `isequal`:
- `==` or `isequal` method, and `hash` does not cover type beyond Base default.
- `hash` method reads field that equality does not compare.
- `==` without `isequal` on type whose compared fields hold floats; `possible` when field type only admits floats.
- `hash` method over fields without equality, on type `===` compares by identity (`possible`: identity can be intended).
- 1-argument `hash` method, often from default for `h`.
- `isless` method compares other fields than equality (`possible`: sort key can be intended).
Also reports method on `!=`, `>` or `>=`, operators Base derives from `==`, `<` and `<=`.

## Rationale
`Dict` and `Set` find keys by `hash`, then `isequal`, so `isequal(x, y)` must imply `hash(x) == hash(y)`.
`isequal` falls back to `==`, and Base default `hash` follows `===`, so own `==` needs own `hash`.
`isequal` differs from `==` on floats: `0.0 == -0.0` holds, `isequal(0.0, -0.0)` does not, and their hashes differ.
Base `hash(x)` calls `hash(x, HASH_SEED)`; 1-argument method uses another seed.
Exactly one of `isequal(x, y)`, `isless(x, y)` and `isless(y, x)` must hold.
Own method on derived operator can drift from operator it derives from: `a != b` and `!(a == b)` then differ.

## Example
```julia
struct Span
    start::Float64
    stop::Float64
end
Base.:(==)(a::Span, b::Span) = a.start == b.start && a.stop == b.stop
Base.:(!=)(a::Span, b::Span) = !(a == b)
```

## Alternative
```julia
struct Span
    start::Float64
    stop::Float64
end
Base.:(==)(a::Span, b::Span) = a.start == b.start && a.stop == b.stop
Base.isequal(a::Span, b::Span) = isequal(a.start, b.start) && isequal(a.stop, b.stop)
Base.hash(span::Span, h::UInt) = hash(span.stop, hash(span.start, hash(Span, h)))
```

## Limitations
Field checks read `x.field` and `getfield(x, :field)` only; method that passes whole argument to call skips them.
Float check requires known equality fields. It reads declared field types and their parameters and skips nested struct fields.
`isless` check needs own equality whose fields are known.
Method counts when its first package type argument is struct or abstract type; unions are skipped.
"""
module OperatorConsistency

using ...Facts

const NAME = Symbol("operator-consistency")

"""Operators Base derives from other operator: derived operator, its source, and Base definition."""
const DERIVED = [
    (operator=!=, source="==", definition="!(a == b)"),
    (operator=(>), source="<", definition="b < a"),
    (operator=(>=), source="<=", definition="b <= a"),
]

"""Functions whose package methods this rule reads per compared type."""
const CONTRACT = (==, isequal, hash, isless)

"""Package method sites on `CONTRACT` functions for one type, by function name."""
const Sites = Dict{Symbol,<:Vector{<:MethodSite}}

"""Methods in `sites` on function named `name`; empty list of same type when there are none."""
function named_sites(
    sites::AbstractDict{Symbol,V}, name::Symbol
)::V where {V<:AbstractVector{<:MethodSite}}
    get(V, sites, name)
end

"""Base fallbacks in `world`: `x == y` as `x === y`, `isequal(x, y)` as `x == y`, `hash(x, h)` from `objectid`."""
fallbacks(world::Integer)::NTuple{3,Method} = (
    invoked_method(Tuple{typeof(==),Any,Any}, world),
    invoked_method(Tuple{typeof(isequal),Any,Any}, world),
    invoked_method(Tuple{typeof(hash),Any,UInt}, world),
)

"""Function type of `method`: `typeof(==)` for method of `==`."""
function_type(method::Method)::Any = tuple_parameters(method.sig)[1]

"""First argument type of `method` that names type package `modules` define, with signature type variables; else `nothing`."""
function compared_type(method::Method, modules::AbstractSet{Module})::Union{Nothing,Type}
    for position in 1:(method.nargs - 1)
        type = argument_type(method, position)
        body = isnothing(type) ? nothing : Base.unwrap_unionall(type)
        body isa DataType && parentmodule(body) in modules && return type
    end
    return nothing
end

"""Method of `callee` in `world` other than Base `fallbacks` that covers every call with `arguments`; `nothing` when none does."""
function covering(
    callee::Function, arguments::Tuple, skipped::NTuple{3,Method}, world::UInt
)::Union{Nothing,Method}
    signature = Tuple{typeof(callee),arguments...}
    candidates = matching_methods(signature, world)
    index = findfirst(method -> !(method in skipped) && signature <: method.sig, candidates)
    return isnothing(index) ? nothing : candidates[index]
end

"""Whether argument `position` of `method` has type named `name`."""
names_type(method::Method, position::Integer, name::Core.TypeName)::Bool = (
    argument=argument_type(method, position);
    !isnothing(argument) &&
        (body=Base.unwrap_unionall(argument); body isa DataType && body.name === name)
)

"""
Method `isequal` reaches for two values of `type`: `isequal`, else `==`, other than Base fallbacks; `nothing` when values
compare by `===`. Diagonal package method (`a::Point{T}, b::Point{T}`) covers no mixed pair, so it counts from `sites`.
"""
function equality(
    type::Type,
    sites::AbstractDict{Symbol,<:AbstractVector{<:MethodSite}},
    skipped::NTuple{3,Method},
    world::UInt,
)::Union{Nothing,Method}
    name = Base.unwrap_unionall(type).name
    for compare in (isequal, ==)
        own = covering(compare, (type, type), skipped, world)
        isnothing(own) || return own
        candidates = named_sites(sites, nameof(compare))
        index = findfirst(
            site -> names_type(site.method, 1, name) && names_type(site.method, 2, name),
            candidates,
        )
        isnothing(index) || return candidates[index].method
    end
    return nothing
end

"""Fields of struct `type`; empty for abstract type."""
function struct_fields(type::Type)::Set{Symbol}
    body = Base.unwrap_unionall(type)
    fields = Set{Symbol}()
    isstructtype(body) || return fields
    # Typed loop: `Set(fieldnames(body))` calls `Set(::Any)`, which packages that target loads invalidate.
    for name in fieldnames(body)
        push!(fields, name::Symbol)
    end
    return fields
end

"""Whether `slot` appears anywhere in `expression`."""
mentions(expression::Any, slot::Core.SlotNumber)::Bool =
    expression == slot ||
    (expression isa Expr && any(argument -> mentions(argument, slot), expression.args))

"""
Value side of lowered `statement`: right side of assignment, else statement itself. Lowering copies reassigned
argument to new slot, so assignment never targets argument slot, and reads after rebind make fields unknown.
"""
value_side(statement::Any)::Any =
    statement isa Expr && statement.head === :(=) ? statement.args[2] : statement

"""
Field that lowered `statement` of `code` reads from argument `slot` by `x.field` or `getfield(x, :field)`; `nothing` for
other use.
"""
function field_read(
    code::AbstractVector{Any}, @nospecialize(statement::Any), slot::Core.SlotNumber
)::Union{Nothing,Symbol}
    call = value_side(statement)
    call isa Expr || return nothing
    call.head === :call || return nothing
    (length(call.args) == 3 && call.args[2] == slot) || return nothing
    field = call.args[3]
    field isa QuoteNode || return nothing
    name = field.value
    name isa Symbol || return nothing
    return lowered_value(code, call.args[1]) isa
           Union{typeof(getproperty),typeof(getfield)} ? name : nothing
end

"""Slots of `method` arguments of `type`."""
function type_slots(method::Method, type::Type)::Vector{Core.SlotNumber}
    name = Base.unwrap_unionall(type).name
    return [
        Core.SlotNumber(position + 1) for
        position in 1:(method.nargs - 1) if names_type(method, position, name)
    ]
end

"""
Fields method reads from argument (`read_fields`): `Known` set, or `Unknown` when method uses argument whole (passes
or returns it), so fields it reads stay unknown.
"""
Facts.@data FieldReads begin
    struct Known
        fields::Set{Symbol}
    end
    Unknown()
end

"""
Fields `method` reads from arguments of `type` (`FieldReads`), by `x.field` or `getfield(x, :field)`. Other use of
such argument leaves fields unknown.
"""
function read_fields(method::Method, type::Type)::FieldReads.Type
    code, slots = Base.uncompressed_ast(method).code, type_slots(method, type)
    fields = Set{Symbol}()
    for statement in code, slot in slots
        mentions(statement, slot) || continue
        field = field_read(code, statement, slot)
        isnothing(field) && return FieldReads.Unknown()
        push!(fields, field)
    end
    return FieldReads.Known(fields)
end

"""
Whether values of declared field `type` can hold floats: `definite` when type or one of its parameters is float type,
`possible` when they only admit floats (`Any`, `Real`, type variable), else `nothing`.
"""
function float_confidence(type::Any)::Union{Nothing,Confidence.T}
    type isa TypeVar &&
        return isnothing(float_confidence(type.ub)) ? nothing : Confidence.possible
    (type isa Type && type !== Union{}) || return nothing
    type <: AbstractFloat && return Confidence.definite
    typeintersect(type, AbstractFloat) === Union{} || return Confidence.possible
    body = Base.unwrap_unionall(type)
    body isa DataType || return nothing
    found = [float_confidence(parameter) for parameter in body.parameters]
    Confidence.definite in found && return Confidence.definite
    return Confidence.possible in found ? Confidence.possible : nothing
end

"""Float confidence over `fields` of struct `type`: `definite` when one field holds floats, `possible` when one may."""
function fields_float(type::Type, fields::AbstractSet{Symbol})::Union{Nothing,Confidence.T}
    body = Base.unwrap_unionall(type)
    found = [
        float_confidence(fieldtype(body, field)) for
        field in intersect(fields, struct_fields(type))
    ]
    Confidence.definite in found && return Confidence.definite
    return Confidence.possible in found ? Confidence.possible : nothing
end

"""Whether `===` compares values of `type` by identity: mutable struct, or struct with mutable field other than `String`."""
function identity_compared(type::Type)::Bool
    body = Base.unwrap_unionall(type)
    isstructtype(body) || return false
    ismutabletype(body) && return true
    return any(
        field -> field isa DataType && ismutabletype(field) && field !== String,
        fieldtypes(body),
    )
end

"""Fields `method` compares as text: `` `a`, `b` ``."""
field_list(fields::AbstractSet{Symbol})::String =
    join(("`$field`" for field in sort!(collect(fields))), ", ")

"""Site of `method` among package `sites`; `nothing` for method package code does not define."""
site_of(method::Method, sites::AbstractVector{<:MethodSite})::Union{Nothing,MethodSite} = (
    index=findfirst(site -> site.method === method, sites);
    isnothing(index) ? nothing : sites[index]
)

"""Finding for method `site` on derived operator `derived`."""
function derived_finding(site::MethodSite, derived::NamedTuple)::Finding
    operator = nameof(derived.operator)
    return Finding(
        NAME,
        :derived_operator,
        Confidence.definite,
        "method on `$operator`, which Base derives from `$(derived.source)`",
        Label(name_span(site), "can disagree with `$(derived.source)`"),
        Label{String}[],
        "Base defines `a $operator b` as `$(derived.definition)`; own method can drift from it",
        manual_fix("delete method; define `$(derived.source)` only"),
    )
end

"""Finding for equality `sites` on package `type` that `hash` does not cover; fix adds `isequal` when compared fields hold floats."""
function unhashed_finding(
    type::Type, sites::AbstractVector{<:MethodSite}, floats::Bool
)::Finding
    name = nameof(Base.unwrap_unionall(type))
    fix =
        floats ?
        "define `Base.isequal` and `Base.hash(x::$name, h::UInt)` that apply `isequal` and `hash` to fields `==` compares" :
        "define `Base.hash(x::$name, h::UInt)` over fields equality compares"
    return Finding(
        NAME,
        :eq_without_hash,
        Confidence.definite,
        "`$(first(sites).method.name)` defined for `$name` without `hash`",
        Label(name_span(first(sites)), "equality without matching `hash`"),
        [
            Label(name_span(site), "also defines equality") for
            site in Iterators.drop(sites, 1)
        ],
        "`Dict` and `Set` need `isequal(x, y)` to imply equal hashes; Base default `hash` follows `===`, so equal values miss",
        manual_fix(fix),
    )
end

"""Finding for `==` at `site` on package `type` whose compared fields hold floats, with `hash` and without `isequal`."""
function float_finding(type::Type, site::MethodSite, confidence::Confidence.T)::Finding
    name = nameof(Base.unwrap_unionall(type))
    return Finding(
        NAME,
        :float_without_isequal,
        confidence,
        "`==` defined for `$name` without `isequal`; compared fields hold floats",
        Label(name_span(site), "`isequal` falls back to this `==`"),
        Label{String}[],
        "`0.0 == -0.0` holds, but their hashes differ; `isequal` must tell them apart, as it does for `Float64`",
        manual_fix(
            "define `Base.isequal(a::$name, b::$name)` that applies `isequal` to fields `==` compares",
        ),
    )
end

"""Finding for `hash` at `site` that reads `extra` fields equality at `compared` ignores."""
function extra_field_finding(
    type::Type, site::MethodSite, extra::AbstractSet{Symbol}, compared::MethodSite
)::Finding
    name = nameof(Base.unwrap_unionall(type))
    return Finding(
        NAME,
        :hash_extra_field,
        Confidence.definite,
        "`hash` for `$name` reads $(field_list(extra)), which equality ignores",
        Label(name_span(site), "hashes more than equality compares"),
        [Label(name_span(compared), "equality")],
        "values `isequal` calls equal can differ in $(field_list(extra)), so their hashes differ and `Dict` keys miss",
        manual_fix("hash only fields equality compares"),
    )
end

"""Finding for `hash` at `site` on package `type` that `===` compares by identity, without own equality."""
function identity_finding(type::Type, site::MethodSite)::Finding
    name = nameof(Base.unwrap_unionall(type))
    return Finding(
        NAME,
        :hash_without_eq,
        Confidence.possible,
        "`hash` defined for `$name` without `==`",
        Label(name_span(site), "`isequal` still compares by `===`"),
        Label{String}[],
        "`Dict` and `Set` compare `$name` keys by identity; values with equal fields stay separate keys",
        manual_fix(
            "define `==` over fields `hash` reads; delete `hash` when identity is intended"
        ),
    )
end

"""Finding for 1-argument `hash` method at `site` on package `type`."""
function seed_finding(type::Type, site::MethodSite)::Finding
    name = nameof(Base.unwrap_unionall(type))
    return Finding(
        NAME,
        :hash_one_argument,
        Confidence.definite,
        "1-argument `hash` method for `$name`",
        Label(name_span(site), "replaces Base seed"),
        Label{String}[],
        "Base `hash(x)` calls `hash(x, HASH_SEED)`; this method uses other seed, so `isequal` values of other types can hash differently",
        manual_fix("define 2-argument form only; delete default of `h`"),
    )
end

"""Finding for `isless` at `site` that compares `ordered` fields where equality at `compared` compares `equal` fields."""
function order_finding(
    type::Type,
    site::MethodSite,
    ordered::AbstractSet{Symbol},
    compared::MethodSite,
    equal::AbstractSet{Symbol},
)::Finding
    name = nameof(Base.unwrap_unionall(type))
    return Finding(
        NAME,
        :isless_mismatch,
        Confidence.possible,
        "`isless` for `$name` compares $(field_list(ordered)); equality compares $(field_list(equal))",
        Label(name_span(site), "orders by other fields than equality"),
        [Label(name_span(compared), "equality")],
        "exactly one of `isequal(x, y)`, `isless(x, y)` and `isless(y, x)` must hold for every `x` and `y`",
        manual_fix(
            "compare fields equality compares; for sort key, sort with `by` instead"
        ),
    )
end

"""Findings for package type `type` from its methods `sites` on `CONTRACT` functions, by function."""
function contract_findings(
    type::Type,
    sites::Sites,
    all_sites::AbstractVector{<:MethodSite},
    skipped::NTuple{3,Method},
    world::UInt,
)::Vector{PlainFinding}
    found = PlainFinding[]
    for site in named_sites(sites, :hash)
        site.method.nargs == 2 && push!(found, seed_finding(type, site))
    end
    equals = [named_sites(sites, :(==)); named_sites(sites, :isequal)]
    compared = equality(type, sites, skipped, world)
    compared_site = isnothing(compared) ? nothing : site_of(compared, all_sites)
    equal = isnothing(compared_site) ? FieldReads.Unknown() : read_fields(compared, type)
    # `==` without own `isequal` is what `isequal` reaches; fields it compares decide float check.
    by_eq = !isnothing(compared_site) && compared.name === :(==)
    floats = if by_eq
        Facts.@match equal begin
            FieldReads.Known(fields) => fields_float(type, fields)
            FieldReads.Unknown() => nothing
        end
    else
        nothing
    end
    hashed = covering(hash, (type, UInt), skipped, world)
    hash_site = isnothing(hashed) ? nothing : site_of(hashed, all_sites)
    hashed_fields = isnothing(hash_site) ? FieldReads.Unknown() : read_fields(hashed, type)
    if isnothing(hashed)
        isempty(equals) || push!(found, unhashed_finding(type, equals, !isnothing(floats)))
    elseif isnothing(compared)
        # `hash` over fields asks for value equality; `hash(objectid(x), h)` keeps identity on purpose.
        valued = Facts.@match hashed_fields begin
            FieldReads.Known(fields) => !isempty(fields)
            FieldReads.Unknown() => false
        end
        valued && identity_compared(type) && push!(found, identity_finding(type, hash_site))
    elseif !isnothing(compared_site)
        isnothing(floats) || push!(found, float_finding(type, compared_site, floats))
        Facts.@match (hashed_fields, equal) begin
            (FieldReads.Known(hash_fields), FieldReads.Known(equality_fields)) => begin
                extra = setdiff(hash_fields, equality_fields)
                isempty(extra) || push!(
                    found,
                    extra_field_finding(type, hash_site, extra, compared_site),
                )
            end
            _ => nothing
        end
    end
    compared_fields = Facts.@match equal begin
        FieldReads.Known(fields) => fields
        FieldReads.Unknown() => return found
    end
    for site in named_sites(sites, :isless)
        Facts.@match read_fields(site.method, type) begin
            FieldReads.Known(fields) =>
                fields == compared_fields || push!(
                    found, order_finding(type, site, fields, compared_site, compared_fields)
                )
            FieldReads.Unknown() => nothing
        end
    end
    return found
end

"""Findings for package methods on derived operators, and for package types whose equality, `hash` and `isless` disagree."""
function findings(facts::FactSet)::Vector{PlainFinding}
    package = facts.package
    modules = Set(package.modules)
    skipped = fallbacks(package.world)
    found = PlainFinding[]
    SiteList = Vector{eltype(package.methods)}
    types = Dict{Core.TypeName,Tuple{Type,Dict{Symbol,SiteList}}}()
    for site in package.methods
        type = function_type(site.method)
        derived = findfirst(entry -> type === typeof(entry.operator), DERIVED)
        isnothing(derived) || push!(found, derived_finding(site, DERIVED[derived]))
        contract = findfirst(callee -> type === typeof(callee), CONTRACT)
        isnothing(contract) && continue
        compared = compared_type(site.method, modules)
        isnothing(compared) && continue
        entry = get!(
            types, Base.unwrap_unionall(compared).name, (compared, Dict{Symbol,SiteList}())
        )
        push!(get!(SiteList, last(entry), nameof(CONTRACT[contract])), site)
    end
    for (type, sites) in values(types)
        append!(
            found, contract_findings(type, sites, package.methods, skipped, package.world)
        )
    end
    return found
end

const ENTRY = RuleEntry(NAME, Group.correctness, [22, 104], Stage.package, findings)

end
