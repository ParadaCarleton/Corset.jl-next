"""
Run settings: project kind, levels, confidence, fix tier and project bans.

Sources, later wins: kind preset, `[preferences.Corset]` in Project.toml, `[Corset]` in LocalPreferences.toml,
command-line flags. Rule level beats group level.
"""
module Config

using Configurations: Configurations, @option, from_dict, FieldTypeConversionError, OptionField
using EnumX: @enumx
using TOML: TOML
using ..Facts: Facts, Group, Confidence, Tier, RuleEntry, Ban, Stage

"""Lint level, as in Clippy: `deny` findings fail run; `allow` findings are not reported."""
@enumx Level allow warn deny

"""Project kind: who uses code. Kind picks enabled groups and fix tier."""
@enumx Kind library application script

"""Bad config file or flag. Command line exits with code 2."""
struct ConfigError <: Exception
    message::String
end

Base.showerror(io::IO, error::ConfigError)::Nothing = print(io, "config error: ", error.message)

"""One `banned` entry as written: Argus `pattern` or binding `name` regex, and `reason`."""
@option struct BanTable
    pattern::Union{Nothing, String} = nothing
    name::Union{Nothing, String} = nothing
    reason::String
    # Typed constructor alone: default converting one compiles `convert(T, ::Any)` that later packages invalidate.
    BanTable(pattern::Union{Nothing, String}, name::Union{Nothing, String}, reason::String)::BanTable = new(pattern, name, reason)
end

"""
One preferences table as written. `nothing` marks key left out: setting takes its default.
Table holds preferences of package Corset, so PrecompileTools reads `precompile_workload` there; config ignores it.
"""
@option struct Table
    kind::Union{Nothing, String} = nothing
    confidence::Union{Nothing, String} = nothing
    fix_tier::Union{Nothing, String} = nothing
    levels::Dict{String, String} = Dict{String, String}()
    banned::Vector{BanTable} = BanTable[]
    precompile_workload::Union{Nothing, Bool} = nothing
    effects::Union{Nothing, Bool} = nothing
    # Typed constructor alone: default converting one compiles `convert(T, ::Any)` that later packages invalidate.
    function Table(
            kind::Union{Nothing, String}, confidence::Union{Nothing, String}, fix_tier::Union{Nothing, String}, levels::Dict{String, String},
            banned::Vector{BanTable}, precompile_workload::Union{Nothing, Bool}, effects::Union{Nothing, Bool},
        )::Table
        return new(kind, confidence, fix_tier, levels, banned, precompile_workload, effects)
    end
end

# Typed field reads: Configurations default ends in `convert(T, ::Any)`, which later packages invalidate.
"""Text or switch field `name` of option type `O`; other TOML value is conversion error."""
function Configurations.from_dict(::Type{O}, ::OptionField{name}, ::Type{T}, setting::Any)::T where {O <: Union{Table, BanTable}, name, T <: Union{String, Bool}}
    return setting isa T ? setting : throw(FieldTypeConversionError(typeof(setting), name, T, O))
end

"""Table `levels` as TOML parses it: each level is text field."""
function Configurations.from_dict(::Type{Table}, field::OptionField{:levels}, ::Type{Dict{String, String}}, levels::Any)::Dict{String, String}
    levels isa Dict{String, Any} || throw(FieldTypeConversionError(typeof(levels), :levels, Dict{String, String}, Table))
    read = Dict{String, String}()
    for (key, level) in levels
        read[key] = from_dict(Table, field, String, level)
    end
    return read
end

"""
Command-line settings; each beats config file value. `syntax_only` sets each rule whose findings read later stage to
`allow`. `effects` turns effects engine on or off (`nothing`: config decides).
"""
@kwdef struct Flags
    levels::Vector{Pair{String, Level.T}} = Pair{String, Level.T}[]
    kind::Union{Nothing, Kind.T} = nothing
    confidence::Union{Nothing, Confidence.T} = nothing
    tier::Union{Nothing, Tier.T} = nothing
    deny_warnings::Bool = false
    syntax_only::Bool = false
    effects::Union{Nothing, Bool} = nothing
end

"""Level that config or flags give one group or rule, and where it was set."""
struct LevelSetting
    level::Level.T
    source::String
end

"""
Resolved settings for one run. `levels` maps group or rule name to its setting. `syntax_only` run loads no package:
rules that read syntax report findings, and fixes of later stages stay out. `effects` runs effects engine
(`EFFECTS_STAGES`).
"""
@kwdef struct Settings
    kind::Kind.T
    confidence::Confidence.T
    tier::Tier.T
    levels::Dict{String, LevelSetting}
    deny_warnings::Bool
    syntax_only::Bool
    effects::Bool
    bans::Vector{Ban}
end

"""Groups each kind enables, and highest fix tier it applies. No kind enables `restriction`: its rules are opt-in."""
const PRESETS = Dict(
    Kind.library => (Set([Group.correctness, Group.safety, Group.performance, Group.composability, Group.readability]), Tier.likely),
    Kind.application => (Set([Group.correctness, Group.safety, Group.performance, Group.readability]), Tier.breaking),
    Kind.script => (Set([Group.correctness, Group.safety, Group.readability]), Tier.breaking),
)

"""Level `kind` preset gives `group`: correctness `deny`, other enabled groups `warn`, rest `allow`."""
function preset_level(kind::Kind.T, group::Group.T)::Level.T
    group in first(PRESETS[kind]) || return Level.allow
    return group == Group.correctness ? Level.deny : Level.warn
end

"""Parsed TOML `file`; syntax error becomes config error."""
function parse_toml(file::String)::Dict{String, Any}
    try
        return TOML.parsefile(file)
    catch error
        error isa TOML.ParserError || rethrow()
        throw(ConfigError("$file: $(sprint(showerror, error))"))
    end
end

"""TOML data under `keys` in `file`; empty when file or key is missing. Key holding other value is config error."""
function table_data(file::String, keys::Tuple{Vararg{String}})::Dict{String, Any}
    isfile(file) || return Dict{String, Any}()
    return table_data(parse_toml(file), file, keys)
end

"""TOML table under `keys` in parsed `data` from `file`."""
function table_data(data::AbstractDict{String}, file::String, keys::Tuple{Vararg{String}})::Dict{String, Any}
    for (depth, key) in enumerate(keys)
        haskey(data, key) || return Dict{String, Any}()
        data = data[key]
        data isa Dict{String, Any} || throw(ConfigError("$file: `$(join(keys[1:depth], "."))` must be table, not $(typeof(data))"))
    end
    return data
end

"""Table under `keys` in TOML `file`; empty table when file or key is missing."""
read_table(file::String, keys::Tuple{Vararg{String}})::Table = parse_table(table_data(file, keys), file)

"""
Config fields of preference table `data` from `source`. Validate and omit Preferences.jl clear directives.
Keep original table intact for merge.
"""
function preference_fields(data::AbstractDict{String}, source::String)::AbstractDict{String}
    fields = data
    if haskey(data, "__clear__")
        data["__clear__"] isa AbstractVector{<:AbstractString} || throw(ConfigError("$source: `__clear__` must list preference names"))
        fields = copy(data)
        delete!(fields, "__clear__")
    end
    for (name, section) in data
        section isa AbstractDict{String} || continue
        nested = preference_fields(section, source)
        nested === section && continue
        fields === data && (fields = copy(data))
        fields[name] = nested
    end
    return fields
end

"""Table of TOML `data`; error names `source`."""
function parse_table(data::AbstractDict{String}, source::String)::Table
    fields = preference_fields(data, source)
    isempty(fields) && return Table()
    # Configurations embeds mutable field defaults in its generated method.
    if !haskey(fields, "levels") || !haskey(fields, "banned")
        fields = Dict{String, Any}(fields)
        get!(Dict{String, Any}, fields, "levels")
        get!(Vector{BanTable}, fields, "banned")
    end
    try
        # Barrier: package that later adds `convert` to array type invalidates Configurations internals, not callers here.
        return Base.inferencebarrier(from_dict)(Table, fields)::Table
    catch error
        throw(ConfigError("$source: $(sprint(showerror, error))"))
    end
end

"""
Config error with `text` and exception message `detail`. Barrier: `print` of abstract string compiles against all
string types, so package that adds one would invalidate callers.
"""
config_error(text::String, detail::AbstractString)::ConfigError = ConfigError(Base.inferencebarrier(string)(text, detail)::String)

"""Ban from `entry`: exactly one of `pattern` and `name`, and reason with text. Bad entry is config error."""
function ban(entry::BanTable)::Ban
    xor(isnothing(entry.pattern), isnothing(entry.name)) || throw(ConfigError("banned entry needs exactly one of `pattern` and `name`"))
    isempty(strip(entry.reason)) && throw(ConfigError("banned entry needs reason"))
    isnothing(entry.name) || return Ban(entry.name, name_regex(entry.name), entry.reason)
    try
        return Ban(entry.pattern, Facts.parse_pattern(entry.pattern), entry.reason)
    catch error
        error isa ArgumentError || rethrow()
        throw(config_error("banned pattern $(repr(entry.pattern)): ", error.msg))
    end
end

"""Regex that matches whole binding name `text`; bad regex is config error, unbalanced one included."""
function name_regex(text::String)::Regex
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
bans(table::Table)::Vector{Ban} = map(ban, table.banned)

"""Value of enum `T` named `name`; error names config `key` and valid choices."""
function parse_enum(::Type{T}, name::String, key::String)::T where {T <: Enum}
    index = findfirst(value -> string(value) == name, instances(T))
    isnothing(index) && throw(ConfigError("$key is $(repr(name)); choose one of $(join(string.(instances(T)), ", "))"))
    return instances(T)[index]
end

"""Kind from `setting` or `default_kind`. Require explicit kind when default is absent."""
function project_kind(setting::Union{Nothing, String}, default_kind::Union{Nothing, Kind.T})::Kind.T
    isnothing(setting) || return parse_enum(Kind.T, setting, "kind")
    isnothing(default_kind) || return default_kind
    throw(ConfigError("package needs kind in [preferences.Corset] or --kind: \"library\" or \"application\""))
end

"""Directory of nearest Project.toml at or above `path`; `nothing` when no project encloses it."""
function project_root(path::String)::Union{Nothing, String}
    directory = abspath(isdir(path) ? path : dirname(abspath(path)))
    while !isfile(joinpath(directory, "Project.toml"))
        parent = dirname(directory)
        parent == directory && return nothing
        directory = parent
    end
    return directory
end

"""
Config table from parsed `project` in `project_file`. LocalPreferences.toml overrides it as in Preferences.jl.
Nested table (`levels`) merges key by key; list (`banned`) replaces whole list. Each file parses alone first: error names it.
"""
function project_table(project_file::String, project::AbstractDict{String})::Table
    root = dirname(project_file)
    preferences_file = joinpath(root, "LocalPreferences.toml")
    exported = table_data(project, project_file, ("preferences", "Corset"))
    preferences = table_data(preferences_file, ("Corset",))
    parse_table(exported, project_file)
    parse_table(preferences, preferences_file)
    return parse_table(Base.recursive_prefs_merge(exported, Dict{String, Any}[preferences]), root)
end

"""Config table and default kind from one read of Project.toml. Outside project, use script defaults."""
function project_config(root::Union{Nothing, String})::@NamedTuple{table::Table, default_kind::Union{Nothing, Kind.T}}
    isnothing(root) && return (table = Table(), default_kind = Kind.script)
    file = joinpath(root, "Project.toml")
    project = parse_toml(file)
    return (table = project_table(file, project), default_kind = haskey(project, "name") ? nothing : Kind.application)
end

"""Stages of effects engine: lifecycle stage reads effects. Run with engine off sets their rules to `allow` (`level_of`)."""
const EFFECTS_STAGES = (Stage.effects, Stage.lifecycle)

"""Effects engine starts off: it runs for hours on large packages, half in GC. Config `effects` or `--effects` turns it on."""
const EFFECTS_DEFAULT = false

"""Settings for project at `root` (`nothing` outside any project) and command-line `flags`; level names must name group or rule in `rules`."""
function settings(root::Union{Nothing, String}, flags::Flags, rules::AbstractVector{RuleEntry})::Settings
    project = project_config(root)
    table = project.table
    kind = isnothing(flags.kind) ? project_kind(table.kind, project.default_kind) : something(flags.kind)
    names = Set([map(string, collect(instances(Group.T))); [string(entry.name) for entry in rules]])
    levels = Dict{String, LevelSetting}()
    written = [name => parse_enum(Level.T, level, "levels.$name") for (name, level) in table.levels]
    for (source, pairs) in ("config" => written, "command line" => flags.levels), (name, level) in pairs
        name in names || throw(ConfigError("$source level names no rule or group: $(repr(name))"))
        levels[name] = LevelSetting(level, source)
    end
    # Rule whose findings read later stage needs loaded package.
    later = flags.syntax_only ? filter(entry -> entry.stage != Stage.syntax, rules) : RuleEntry[]
    foreach(entry -> levels[string(entry.name)] = LevelSetting(Level.allow, "--syntax-only"), later)
    confidence = something(flags.confidence, isnothing(table.confidence) ? Confidence.definite : parse_enum(Confidence.T, table.confidence, "confidence"))
    tier = something(flags.tier, isnothing(table.fix_tier) ? last(PRESETS[kind]) : parse_enum(Tier.T, table.fix_tier, "fix_tier"))
    effects = something(flags.effects, table.effects, EFFECTS_DEFAULT)
    return Settings(; kind, confidence, tier, levels, flags.deny_warnings, flags.syntax_only, effects, bans = bans(table))
end

"""
Level of `entry` under `settings`, and where it was set. Effects engine off sets rules of `EFFECTS_STAGES` to `allow`.
Rule setting beats group setting; group setting beats preset.
"""
function level_of(settings::Settings, entry::RuleEntry)::Tuple{Level.T, String}
    !settings.effects && entry.stage in EFFECTS_STAGES && return Level.allow, "effects engine off"
    rule, group = string(entry.name), string(entry.group)
    haskey(settings.levels, rule) && return settings.levels[rule].level, "`$rule` set in $(settings.levels[rule].source)"
    haskey(settings.levels, group) && return settings.levels[group].level, "$group group set in $(settings.levels[group].source)"
    return preset_level(settings.kind, entry.group), "$group group, $(settings.kind) preset"
end

"""Rules among `rules` that config or flags of `settings` set by name to `warn` or `deny`, though effects engine is off."""
function unrun_rules(settings::Settings, rules::AbstractVector{RuleEntry})::Vector{Symbol}
    settings.effects && return Symbol[]
    named(entry::RuleEntry)::Bool = haskey(settings.levels, string(entry.name)) && settings.levels[string(entry.name)].level != Level.allow
    return [entry.name for entry in rules if entry.stage in EFFECTS_STAGES && named(entry)]
end

end
