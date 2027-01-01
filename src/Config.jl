"""
Run settings: project kind, levels, confidence, fix tier and project bans.

Sources, later wins: kind preset, `[preferences.Corset]` in Project.toml, `[Corset]` in LocalPreferences.toml,
command-line flags. Rule level beats group level.
"""
module Config

using ConcreteStructs: @concrete
using Configurations:
    Configurations, @option, from_dict, FieldTypeConversionError, OptionField
using EnumX: @enumx
using TOML: TOML
using ..Facts: Facts, Group, Confidence, Tier, RuleEntry, Ban, PlainBan, Stage

"""Lint level, as in Clippy: `deny` findings fail run; `allow` findings are not reported."""
@enumx Level allow warn deny

"""Project kind: who uses code. Kind picks enabled groups and fix tier."""
@enumx Kind library application script

"""Bad config file or flag. Command line exits with code 2."""
@concrete struct ConfigError <: Exception
    message <: AbstractString
end

Base.showerror(io::IO, error::ConfigError)::Nothing =
    print(io, "config error: ", error.message)

"""One `banned` entry as written: Argus `pattern` or binding `name` regex, and `reason`."""
@option struct BanTable{
    P<:Union{Nothing,AbstractString},N<:Union{Nothing,AbstractString},R<:AbstractString
}
    pattern::P = nothing
    name::N = nothing
    reason::R
    # Typed constructor alone: default converting one compiles `convert(T, ::Any)` that later packages invalidate.
    BanTable{P,N,R}(pattern::P, name::N, reason::R) where {P,N,R} =
        new{P,N,R}(pattern, name, reason)
end

function BanTable(
    pattern::P, name::N, reason::R
)::BanTable{
    P,N,R
} where {
    P<:Union{Nothing,AbstractString},N<:Union{Nothing,AbstractString},R<:AbstractString
}
    return BanTable{P,N,R}(pattern, name, reason)
end

"""`BanTable` as TOML file gives it."""
const WrittenBan = BanTable{Union{Nothing,String},Union{Nothing,String},String}

"""
One preferences table as written. `nothing` marks key left out: setting takes its default.
Table holds preferences of package Corset, so PrecompileTools reads `precompile_workload` there; config ignores it.
"""
@option struct Table{
    K<:Union{Nothing,AbstractString},
    C<:Union{Nothing,AbstractString},
    F<:Union{Nothing,AbstractString},
    L<:AbstractDict{<:AbstractString,<:AbstractString},
    B<:AbstractVector{<:BanTable},
}
    kind::K = nothing
    confidence::C = nothing
    fix_tier::F = nothing
    levels::L = Dict{String,String}()
    banned::B = WrittenBan[]
    precompile_workload::Union{Nothing,Bool} = nothing
    effects::Union{Nothing,Bool} = nothing
    # Typed constructor alone: default converting one compiles `convert(T, ::Any)` that later packages invalidate.
    Table{K,C,F,L,B}(
        kind::K,
        confidence::C,
        fix_tier::F,
        levels::L,
        banned::B,
        precompile_workload::Union{Nothing,Bool},
        effects::Union{Nothing,Bool},
    ) where {K,C,F,L,B} = new{K,C,F,L,B}(
        kind, confidence, fix_tier, levels, banned, precompile_workload, effects
    )
end

"""`Table` as TOML file gives it."""
const WrittenTable = Table{
    Union{Nothing,String},
    Union{Nothing,String},
    Union{Nothing,String},
    Dict{String,String},
    Vector{WrittenBan},
}

# Typed field reads: Configurations default ends in `convert(T, ::Any)`, which later packages invalidate.
"""Text or switch field `name` of option type `O`; other TOML value is conversion error."""
function Configurations.from_dict(
    ::Type{O}, ::OptionField{name}, ::Type{T}, setting::Any
)::T where {O<:Union{Table,BanTable},name,T<:Union{String,Bool}}
    return setting isa T ? setting :
           throw(FieldTypeConversionError(typeof(setting), name, T, O))
end

"""Table `levels` as TOML parses it: each level is text field."""
function Configurations.from_dict(
    ::Type{O}, field::OptionField{:levels}, ::Type{Dict{String,String}}, levels::Any
)::Dict{String,String} where {O<:Table}
    levels isa Dict{String,Any} ||
        throw(FieldTypeConversionError(typeof(levels), :levels, Dict{String,String}, O))
    read = Dict{String,String}()
    for (key, level) in levels
        read[key] = from_dict(O, field, String, level)
    end
    return read
end

"""
Command-line settings; each beats config file value. `syntax_only` sets each rule whose findings read later stage to
`allow`. `effects` turns effects engine on or off (`nothing`: config decides).
"""
@kwdef struct Flags{L<:AbstractVector{<:Pair{<:AbstractString,Level.T}}}
    levels::L = Pair{String,Level.T}[]
    kind::Union{Nothing,Kind.T} = nothing
    confidence::Union{Nothing,Confidence.T} = nothing
    tier::Union{Nothing,Tier.T} = nothing
    deny_warnings::Bool = false
    syntax_only::Bool = false
    effects::Union{Nothing,Bool} = nothing
end

"""Level that config or flags give one group or rule, and where it was set."""
@concrete struct LevelSetting
    level::Level.T
    source <: AbstractString
end

"""
Resolved settings for one run. `levels` maps group or rule name to its setting. `syntax_only` run loads no package:
rules that read syntax report findings, and fixes of later stages stay out. `effects` runs effects engine
(`EFFECTS_STAGES`).
"""
@kwdef struct Settings{
    L<:AbstractDict{<:AbstractString,<:LevelSetting},B<:AbstractVector{<:Ban}
}
    kind::Kind.T
    confidence::Confidence.T
    tier::Tier.T
    levels::L
    deny_warnings::Bool
    syntax_only::Bool
    effects::Bool
    bans::B
end

"""`Settings` that `settings` resolves."""
const PlainSettings = Settings{Dict{String,LevelSetting{String}},Vector{PlainBan}}

"""Groups each kind enables, and highest fix tier it applies. No kind enables `restriction`: its rules are opt-in."""
const PRESETS = Dict(
    Kind.library => (
        Set([
            Group.correctness,
            Group.safety,
            Group.performance,
            Group.composability,
            Group.readability,
        ]),
        Tier.likely,
    ),
    Kind.application => (
        Set([Group.correctness, Group.safety, Group.performance, Group.readability]),
        Tier.breaking,
    ),
    Kind.script =>
        (Set([Group.correctness, Group.safety, Group.readability]), Tier.breaking),
)

"""Level `kind` preset gives `group`: correctness `deny`, other enabled groups `warn`, rest `allow`."""
function preset_level(kind::Kind.T, group::Group.T)::Level.T
    group in first(PRESETS[kind]) || return Level.allow
    return group == Group.correctness ? Level.deny : Level.warn
end

"""Parsed TOML `file`; syntax error becomes config error."""
function parse_toml(file::AbstractString)::Dict{String,Any}
    try
        return TOML.parsefile(file)
    catch error
        error isa TOML.ParserError || rethrow()
        throw(ConfigError("$file: $(sprint(showerror, error))"))
    end
end

"""TOML data under `keys` in `file`; empty when file or key is missing. Key holding other value is config error."""
function table_data(
    file::AbstractString, keys::Tuple{Vararg{AbstractString}}
)::Dict{String,Any}
    isfile(file) || return Dict{String,Any}()
    data = parse_toml(file)
    for (depth, key) in enumerate(keys)
        haskey(data, key) || return Dict{String,Any}()
        data = data[key]
        data isa Dict{String,Any} || throw(
            ConfigError(
                "$file: `$(join(keys[1:depth], "."))` must be table, not $(typeof(data))",
            ),
        )
    end
    return data
end

"""Table under `keys` in TOML `file`; empty table when file or key is missing."""
read_table(file::AbstractString, keys::Tuple{Vararg{AbstractString}})::WrittenTable =
    parse_table(table_data(file, keys), file)

"""Table of TOML `data`; error names `source`."""
function parse_table(
    data::AbstractDict{<:AbstractString,Any}, source::AbstractString
)::WrittenTable
    # `from_dict` embeds one default object per field in generated code: tables would share collection that key omits.
    # Typed stores: `Dict` of mixed pairs converts keys by `convert(String, ::Any)`, which loaded packages extend.
    fields = Dict{String,Any}()
    fields["levels"] = Dict{String,Any}()
    fields["banned"] = Any[]
    # Read by key: ImmutableDict iteration includes shadowed entries.
    for key in keys(data)
        fields[key] = data[key]
    end
    try
        # Barrier: package that later adds `convert` to array type invalidates Configurations internals, not callers here.
        return Base.inferencebarrier(from_dict)(WrittenTable, fields)::WrittenTable
    catch error
        # Exception prints whole option type.
        error isa FieldTypeConversionError && throw(
            ConfigError(
                "$source: `$(error.fieldname)` holds $(error.type), needs $(error.fieldtype)",
            ),
        )
        throw(ConfigError("$source: $(sprint(showerror, error))"))
    end
end

"""
Config error with `text` and exception message `detail`. Barrier: `print` of abstract string compiles against all
string types, so package that adds one would invalidate callers.
"""
config_error(text::AbstractString, detail::AbstractString)::ConfigError =
    ConfigError(Base.inferencebarrier(string)(text, detail)::String)

"""Ban from `entry`: exactly one of `pattern` and `name`, and reason with text. Bad entry is config error."""
function ban(entry::BanTable)::PlainBan
    xor(isnothing(entry.pattern), isnothing(entry.name)) ||
        throw(ConfigError("banned entry needs exactly one of `pattern` and `name`"))
    isempty(strip(entry.reason)) && throw(ConfigError("banned entry needs reason"))
    isnothing(entry.name) ||
        return PlainBan(entry.name, name_regex(entry.name), entry.reason)
    try
        return PlainBan(entry.pattern, Facts.parse_pattern(entry.pattern), entry.reason)
    catch error
        error isa ArgumentError || rethrow()
        throw(config_error("banned pattern $(repr(entry.pattern)): ", error.msg))
    end
end

"""Regex that matches whole binding name `text`; bad regex is config error, unbalanced one included."""
function name_regex(text::AbstractString)::Regex
    try
        # Compile alone first: `a)|(b` would close anchoring group and match any name starting with `a`.
        Regex(text)
        return Regex("^(?:$text)\$")
    catch error
        error isa ErrorException || rethrow()
        throw(config_error("banned name $(repr(text)): ", error.msg))
    end
end

"""Bans of `table`."""
bans(table::Table)::Vector{PlainBan} = map(ban, table.banned)

"""Value of enum `T` named `name`; error names config `key` and valid choices."""
function parse_enum(::Type{T}, name::AbstractString, key::AbstractString)::T where {T<:Enum}
    index = findfirst(value -> string(value) == name, instances(T))
    isnothing(index) && throw(
        ConfigError(
            "$key is $(repr(name)); choose one of $(join(string.(instances(T)), ", "))"
        ),
    )
    return instances(T)[index]
end

"""Kind from `setting`; without setting, `script` outside any project (`root` is `nothing`) and `application` for nameless project."""
function project_kind(
    setting::Union{Nothing,AbstractString}, root::Union{Nothing,AbstractString}
)::Kind.T
    isnothing(setting) || return parse_enum(Kind.T, setting, "kind")
    isnothing(root) && return Kind.script
    haskey(parse_toml(joinpath(root, "Project.toml")), "name") || return Kind.application
    throw(
        ConfigError(
            "package needs kind in [preferences.Corset] or --kind: \"library\" or \"application\"",
        ),
    )
end

"""Directory of nearest Project.toml at or above `path`; `nothing` when no project encloses it."""
function project_root(path::AbstractString)::Union{Nothing,String}
    directory = abspath(isdir(path) ? path : dirname(abspath(path)))
    while !isfile(joinpath(directory, "Project.toml"))
        parent = dirname(directory)
        parent == directory && return nothing
        directory = parent
    end
    return directory
end

"""
Config table of project at `root`: LocalPreferences.toml table merges over Project.toml table, as in Preferences.jl.
Nested table (`levels`) merges key by key; list (`banned`) replaces whole list. Each file parses alone first: error names it.
"""
function project_table(root::AbstractString)::WrittenTable
    project_file, preferences_file = joinpath(root, "Project.toml"),
    joinpath(root, "LocalPreferences.toml")
    project, preferences = table_data(project_file, ("preferences", "Corset")),
    table_data(preferences_file, ("Corset",))
    parse_table(project, project_file)
    parse_table(preferences, preferences_file)
    return parse_table(
        Base.recursive_prefs_merge(project, Dict{String,Any}[preferences]), root
    )
end

"""Stages of effects engine: lifecycle stage reads effects. Run with engine off sets their rules to `allow` (`level_of`)."""
const EFFECTS_STAGES = (Stage.effects, Stage.lifecycle)

"""Effects engine starts off: it runs for hours on large packages, half in GC. Config `effects` or `--effects` turns it on."""
const EFFECTS_DEFAULT = false

"""Settings for project at `root` (`nothing` outside any project) and command-line `flags`; level names must name group or rule in `rules`."""
function settings(
    root::Union{Nothing,AbstractString}, flags::Flags, rules::AbstractVector{<:RuleEntry}
)::PlainSettings
    table = isnothing(root) ? WrittenTable() : project_table(root)
    kind = isnothing(flags.kind) ? project_kind(table.kind, root) : something(flags.kind)
    names = Set(
        [map(string, collect(instances(Group.T))); [string(entry.name) for entry in rules]]
    )
    levels = Dict{String,LevelSetting{String}}()
    written = [
        name => parse_enum(Level.T, level, "levels.$name") for (name, level) in table.levels
    ]
    for (source, pairs) in ("config" => written, "command line" => flags.levels),
        (name, level) in pairs

        name in names ||
            throw(ConfigError("$source level names no rule or group: $(repr(name))"))
        levels[name] = LevelSetting(level, source)
    end
    # Rule whose findings read later stage needs loaded package.
    later = filter(entry -> flags.syntax_only && entry.stage != Stage.syntax, rules)
    foreach(
        entry -> levels[string(entry.name)] = LevelSetting(Level.allow, "--syntax-only"),
        later,
    )
    confidence = something(
        flags.confidence,
        isnothing(table.confidence) ? Confidence.definite :
        parse_enum(Confidence.T, table.confidence, "confidence"),
    )
    tier = something(
        flags.tier,
        isnothing(table.fix_tier) ? last(PRESETS[kind]) :
        parse_enum(Tier.T, table.fix_tier, "fix_tier"),
    )
    effects = something(flags.effects, table.effects, EFFECTS_DEFAULT)
    return Settings(;
        kind,
        confidence,
        tier,
        levels,
        flags.deny_warnings,
        flags.syntax_only,
        effects,
        bans=bans(table),
    )
end

"""
Level of `entry` under `settings`, and where it was set. Effects engine off sets rules of `EFFECTS_STAGES` to `allow`.
Rule setting beats group setting; group setting beats preset.
"""
function level_of(settings::Settings, entry::RuleEntry)::Tuple{Level.T,String}
    !settings.effects &&
        entry.stage in EFFECTS_STAGES &&
        return Level.allow, "effects engine off"
    rule, group = string(entry.name), string(entry.group)
    haskey(settings.levels, rule) &&
        return settings.levels[rule].level, "`$rule` set in $(settings.levels[rule].source)"
    haskey(settings.levels, group) && return settings.levels[group].level,
    "$group group set in $(settings.levels[group].source)"
    return preset_level(settings.kind, entry.group), "$group group, $(settings.kind) preset"
end

"""Rules among `rules` that config or flags of `settings` set by name to `warn` or `deny`, though effects engine is off."""
function unrun_rules(settings::Settings, rules::AbstractVector{<:RuleEntry})::Vector{Symbol}
    settings.effects && return Symbol[]
    named(entry::RuleEntry)::Bool =
        haskey(settings.levels, string(entry.name)) &&
        settings.levels[string(entry.name)].level != Level.allow
    return [entry.name for entry in rules if entry.stage in EFFECTS_STAGES && named(entry)]
end

end
