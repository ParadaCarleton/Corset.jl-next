# Method store on Salsa.jl: lazy inputs digest package code; unit queries keep entries that run made and read inputs they name.

using ConcreteStructs: @concrete
using Salsa: Salsa, @declare_input, @derived
using Printf: @sprintf

"""
Outcome of unit in run with method store: store served it (`stored`), or run inferred it. Store held no summary
(`new`), or summary without effects record that run needs (`record`). Changed input stopped held summary: inference
gave equal summary (`same`) or other one (`changed`). Unit without store entry infers each run (`entryless`).
"""
@enumx Outcome stored new record same changed entryless

"""
Units of one store run by `Outcome`, and seconds their inference took: job on its thread plus merge. Units of `same`
bound what early cutoff can skip (`incremental.md`).
"""
@concrete struct Tally
    units <: AbstractDict{Outcome.T,<:Integer}
    seconds <: AbstractDict{Outcome.T,<:Real}
end

"""Tally with no units."""
Tally()::Tally = Tally(
    Dict(outcome => 0 for outcome in instances(Outcome.T)),
    Dict(outcome => 0.0 for outcome in instances(Outcome.T)),
)

"""Count unit with `outcome` whose inference took `seconds` in `tally`."""
function tally!(tally::Tally, outcome::Outcome.T, seconds::Real)::Nothing
    tally.units[outcome] += 1
    tally.seconds[outcome] += seconds
    return nothing
end

"""`--timings` line of `tally`: units per outcome, inferred ones with seconds to the millisecond."""
function tally_line(tally::Tally)::String
    counted(outcome::Outcome.T)::String =
        outcome == Outcome.stored ? "$(tally.units[outcome]) stored" :
        @sprintf(
            "%d %s (%.3f s)", tally.units[outcome], Symbol(outcome), tally.seconds[outcome]
        )
    return "corset: inference units " * join(map(counted, instances(Outcome.T)), ", ")
end

"""
Context of method store runtime in one run (`Salsa.context`): store `memo`, package methods by `method_id` (`index`),
analyzed files by path with their digests and line tables, method `sites` that inference shares, crash `journal`, and
entries this run made, with method id, by store key: inference entry (`fresh`) and effects entry (`records`). `tally`
counts units of run that request asks for it (`StoreRequest`), else `nothing`. Run reads and writes context from one
task: inputs, `kept_unit!` and `keep_summary!` run outside inference threads.
"""
@concrete struct StoreContext
    memo <: StoreMemo
    index <: AbstractDict{<:AbstractString,Method}
    files <: AbstractDict{<:AbstractString,<:SyntaxFile}
    hashes <: AbstractDict{<:AbstractString,<:AbstractString}
    lines <: AbstractDict{<:AbstractString,<:Package.Lines}
    sites <: AbstractDict{Method,<:MethodSite}
    journal <: Union{Nothing,Journal}
    fresh <: AbstractDict{<:AbstractString,<:Tuple{AbstractString,Entry}}
    records <: AbstractDict{<:AbstractString,<:Tuple{AbstractString,Entry}}
    tally <: Union{Nothing,Tally}
end

"""Salsa runtime of method store: inputs and unit queries below, `StoreContext` of run."""
const StoreRuntime = Salsa.Runtime{<:StoreContext,Salsa._DefaultSalsaStorage.DefaultStorage}

(::Type{StoreRuntime})(arguments::Any...; keywords...)::StoreRuntime =
    (Salsa.Runtime{StoreContext,Salsa._DefaultSalsaStorage.DefaultStorage})(
        arguments...; keywords...
    )

"""
Method store request of inference run: bytes of saved store (`saved_store!`; empty for empty store), whether run
needs effects record of each stored unit, real project `root` that store paths count from (`stored_path`), and whether
run counts units (`Tally`). Unit without record infers again, so `effects` stage has its typed code. Count compares
each saved summary that run infers again, so it costs work in proportion to store.
"""
@concrete struct StoreRequest
    saved <: AbstractVector{<:Integer}
    effects::Bool
    root <: AbstractString
    tally::Bool
end

"""Store request that counts units only when `tally` holds."""
StoreRequest(
    saved::AbstractVector{<:Integer}, effects::Bool, root::AbstractString; tally::Bool=false
)::StoreRequest = StoreRequest(saved, effects, root, tally)

"""Code digest of package method `id` (`code_digest`), `memo` cached; `""` when method is gone."""
function method_code_now!(context::StoreContext, id::AbstractString)::String
    method = get(context.index, id, nothing)
    return isnothing(method) ? "" :
           get!(() -> code_digest(method, context.memo.modules), context.memo.codes, id)
end

"""Meaning of package `name` (`meanings`); `""` when package has none."""
name_meaning_now(context::StoreContext, name::AbstractString)::String =
    get(context.memo.meanings, name, "")

"""
Signature type that `bytes` serialize, package modules from `roots`; `nothing` when this world cannot rebuild it. Edit that deletes or rebinds name in
signature, or changes parameters or fields of its type, makes read throw or lose its place in bytes.
"""
function stored_signature(
    bytes::AbstractVector{UInt8}, roots::AbstractDict{Base.PkgId,Module}
)::Union{Nothing,Type}
    return try
        deserialized(Type, IOBuffer(bytes), nothing, roots)
    catch error
        error isa InterruptException ? rethrow() : nothing
    end
end

"""
Digest of code that generator of package method `id` gives for serialized `signature` (`staged_digest`), under staged
`key` in crash journal; `""` when method is gone, this world cannot rebuild signature or it has no instance, or
generator crashed earlier run.
"""
function generated_code_now!(
    context::StoreContext,
    key::AbstractString,
    id::AbstractString,
    signature::AbstractVector{UInt8},
)::String
    method = get(context.index, id, nothing)
    isnothing(method) && return ""
    type = stored_signature(signature, context.memo.roots)
    isnothing(type) && return ""
    specialized = instance(method, type)
    isnothing(specialized) && return ""
    return something(cached_digest(context.memo, context.journal, specialized, key), "")
end

"""Store path (`stored_path`) of analyzed file that defines package method `id`; `""` when method is gone."""
function method_file_now(context::StoreContext, id::AbstractString)::String
    method = get(context.index, id, nothing)
    return isnothing(method) ? "" : stored_path(string(method.file), context.memo.root)
end

"""Digest of lines of package method `id` (`region`); `""` when method is gone or has no lines."""
function method_text_now!(context::StoreContext, id::AbstractString)::String
    method = get(context.index, id, nothing)
    isnothing(method) && return ""
    file = context.files[string(method.file)]
    file_lines = context.lines[file.path]
    site = get!(
        () -> Package.method_site(valtype(context.sites), method, file, file_lines),
        context.sites,
        method,
    )
    lines = region(site)
    return isnothing(lines) ? "" : text_digest(file.text, lines)
end

"""Digest of analyzed file of store path `path` (`stored_path`); `""` when run analyzes no such file."""
file_digest_now(context::StoreContext, path::String)::String =
    get(context.hashes, run_path(path, context.memo.root), "")

# Lazy inputs: first read in run computes value. Value saved by earlier run holds while it equals that value.
# Typed runtime: `Any` argument would specialize on each value type (`specialize.jl`).
@declare_input method_code(rt::StoreRuntime, id::String)::String method_code_now!
@declare_input name_meaning(rt::StoreRuntime, name::String)::String name_meaning_now
@declare_input generated_code(
    rt::StoreRuntime, key::String, id::String, signature::Vector{UInt8}
)::String generated_code_now!
@declare_input method_file(rt::StoreRuntime, id::String)::String method_file_now
@declare_input method_text(rt::StoreRuntime, id::String)::String method_text_now!
@declare_input file_digest(rt::StoreRuntime, path::String)::String file_digest_now

"""
Read each input that `entry` of unit of method `id` names, so Salsa records it: file and source text of method, meaning
of each name, code of each method, generated code. Generators run last, since check of input stops at first change.
Throw when input differs from entry: this run made both from same code.
"""
function read_inputs!(rt::StoreRuntime, id::String, entry::Entry)::Nothing
    source = entry.source
    method_file(rt, id) == source.path ||
        error("store entry of method $id holds other file than run reads")
    text = source.scope == Scope.file ? file_digest(rt, source.path) : method_text(rt, id)
    text == source.digest ||
        error("store entry of method $id holds other source text than run reads")
    for (name, meaning) in entry.names
        name_meaning(rt, name) == meaning ||
            error("store entry of method $id holds other meaning of $name than run reads")
    end
    for (read, code) in entry.methods
        method_code(rt, read) == code || error(
            "store entry of method $id holds other code of method $read than run reads"
        )
    end
    for staged in entry.staged
        generated_code(rt, staged.key, staged.method, staged.signature) == staged.code ||
            error(
                "store entry of method $id holds other generated code of $(staged.key) than run reads",
            )
    end
    return nothing
end

"""Method id and entry of `entries` under store `key`; throw when run made none, since query reads entry run made."""
made_entry(
    entries::AbstractDict{<:AbstractString,<:Tuple{AbstractString,Entry}},
    key::AbstractString,
    what::AbstractString,
)::Tuple{String,Entry} = get(
    () -> error("run made no $what entry of store key $key before query read it"),
    entries,
    key,
)

"""
Summary that store keeps of unit under store `key`: `Source` and serialized `Inferred` of entry this run made (`fresh`).
Summary holds until input that entry names changes (`read_inputs!`). Run checks summary first (`kept_unit!`); on miss it
infers unit and makes entry, then reads summary.
"""
@derived function unit_summary!(rt::StoreRuntime, key::String)::Tuple{Source,Vector{UInt8}}
    id, entry = made_entry(Salsa.context(rt).fresh, key, "inference")
    read_inputs!(rt, id, entry)
    return entry.source, entry.inferred
end

"""
Effects record that store keeps of unit under store `key`: record of effects entry this run made (`records`). Record
holds while unit summary and each input of entry hold.
"""
@derived function effects_record!(rt::StoreRuntime, key::String)::Vector{UInt8}
    unit_summary!(rt, key)
    id, entry = made_entry(Salsa.context(rt).records, key, "effects")
    read_inputs!(rt, id, entry)
    return entry.effects
end

"""
Context of store run on `package` with analyzed `files` by path, file `hashes` and `lines` by path, method `sites` that
inference shares, crash `journal`, and real project `root` (`StoreMemo`); empty `Tally` when run counts units (`tally`).
Store reads package methods of `method_index` only.
"""
function store_context(
    package::PackageFacts,
    files::AbstractDict{<:AbstractString,<:SyntaxFile},
    hashes::AbstractDict{<:AbstractString,<:AbstractString},
    lines::AbstractDict{<:AbstractString,<:Package.Lines},
    sites::AbstractDict{Method,<:MethodSite},
    journal::Union{Nothing,Journal},
    root::String,
    tally::Bool,
)::StoreContext
    index = method_index(files, Set(package.modules))
    return StoreContext(
        StoreMemo(package, index, root),
        index,
        files,
        hashes,
        lines,
        sites,
        journal,
        Dict{String,Tuple{String,PlainEntry}}(),
        Dict{String,Tuple{String,PlainEntry}}(),
        tally ? Tally() : nothing,
    )
end

"""Context of store `runtime`."""
store_context(runtime::StoreRuntime)::StoreContext = Salsa.context(runtime)

"""Salsa version of saved store. Cache key of store (`Cache.method_key`) covers Corset and Salsa code."""
const STORE_VERSION = "Corset method store"

"""Store runtime of run with `context`: `saved` store loaded (`saved_store!`), else empty. Saved store is never empty."""
store_runtime(context::StoreContext, saved::AbstractVector{UInt8})::StoreRuntime =
    isempty(saved) ? StoreRuntime(context) :
    Salsa.load(IOBuffer(saved); version=STORE_VERSION, context)

"""Bytes of store `runtime` for next run: values this run did not check drop first (`Salsa.sweep!`)."""
function saved_store!(runtime::StoreRuntime)::Vector{UInt8}
    Salsa.sweep!(runtime)
    io = IOBuffer()
    Salsa.save(io, runtime; version=STORE_VERSION)
    return take!(io)
end

"""
Store keys of units whose value of unit `query` (`unit_summary!`, `effects_record!`) `saved` store keeps; empty store
keeps none.
"""
function stored_keys(
    saved::AbstractVector{UInt8},
    query::Union{typeof(unit_summary!),typeof(effects_record!)},
)::Set{String}
    isempty(saved) && return Set{String}()
    _, derived = Salsa.Inspect.all_inputs_and_derived_vals(
        Salsa.storage(Salsa.load(IOBuffer(saved); version=STORE_VERSION))
    )
    # Barrier: caller infers no `derived_keys` instance for abstract map.
    return Base.inferencebarrier(derived_keys)(derived, query)::Set{String}
end

"""
Store keys of `query` units in `derived` map of `Salsa.Inspect`. Callee of barrier: method compiles for concrete map
only, since key iteration of abstract map takes `iterate` methods packages add (`test/invalidation.jl`).
"""
derived_keys(
    derived::AbstractDict, query::Union{typeof(unit_summary!),typeof(effects_record!)}
)::Set{String} = Set{String}(
    only(key.args) for key in keys(derived) if key isa Salsa.DerivedKey{typeof(query)}
)

"""
Summary of each unit that saved store in `runtime` holds, valid or not, by store key (`unit_summary!`). Run compares
summaries it infers again with them (`inferred_outcome`); query that infers again replaces value, so read first.
"""
function saved_summaries(
    runtime::StoreRuntime
)::Dict{String,Tuple{PlainSource,Vector{UInt8}}}
    _, derived = Salsa.Inspect.all_inputs_and_derived_vals(Salsa.storage(runtime))
    # Barrier: caller infers no `derived_summaries` instance for abstract map (`derived_keys`).
    return Base.inferencebarrier(derived_summaries)(
        derived
    )::Dict{String,Tuple{PlainSource,Vector{UInt8}}}
end

"""Summaries of `unit_summary!` units in `derived` map of `Salsa.Inspect` by store key; callee of barrier (`derived_keys`)."""
derived_summaries(derived::AbstractDict)::Dict{String,Tuple{PlainSource,Vector{UInt8}}} =
    Dict{String,Tuple{PlainSource,Vector{UInt8}}}(
        only(key.args) => first(value) for
        (key, value) in derived if key isa Salsa.DerivedKey{typeof(unit_summary!)}
    )

"""
Outcome of unit under store `key` that run inferred, from store `entry` it made (`nothing`: unit gives none) and
`saved` summaries (`saved_summaries`); `record` when store held summary and run needs record alone (`unrecorded`).
Equal summary is `isequal`, as Salsa backdates value.
"""
function inferred_outcome(
    saved::AbstractDict{<:AbstractString,<:Tuple{Source,AbstractVector{<:Integer}}},
    key::AbstractString,
    entry::Union{Nothing,Entry},
    unrecorded::Bool,
)::Outcome.T
    isnothing(entry) && return Outcome.entryless
    unrecorded && return Outcome.record
    old = get(saved, key, nothing)
    isnothing(old) && return Outcome.new
    return isequal(old, (entry.source, entry.inferred)) ? Outcome.same : Outcome.changed
end

"""Unit that method store keeps (`kept_unit!`): source, serialized `Inferred` result and `effects` stage record."""
const Kept = Tuple{PlainSource,Vector{UInt8},Vector{UInt8}}

"""
Summary and effects record (empty without one) that store `runtime` keeps of unit under store `key` (`Kept`);
`nothing` when summary does not hold. Check of record keeps it for later effects run (`Salsa.sweep!`).
"""
function kept_unit!(
    runtime::Salsa.Runtime{<:StoreContext}, key::AbstractString
)::Union{Nothing,Kept}
    # Barriers: Salsa hashes abstract keys, so later `hash` methods invalidate `valid_value`, not this function.
    summary = Base.inferencebarrier(Salsa.valid_value)(unit_summary!, runtime, key)
    isnothing(summary) && return nothing
    record = Base.inferencebarrier(Salsa.valid_value)(effects_record!, runtime, key)
    # `valid_value` returns untyped `Some`: asserts keep later `convert` methods from invalidating this function.
    source, inferred = something(summary)::Tuple{Source,Vector{UInt8}}
    return source, inferred, isnothing(record) ? UInt8[] : something(record)::Vector{UInt8}
end

"""Keep inference `entry` of unit of method `id` under store `key` in `runtime` (`unit_summary!`)."""
function keep_summary!(
    runtime::StoreRuntime, key::String, id::AbstractString, entry::Entry
)::Nothing
    store_context(runtime).fresh[key] = (id, entry)
    unit_summary!(runtime, key)
    return nothing
end

"""Keep effects `entry` of unit of method `id` under store `key` in `runtime` (`effects_record!`); summary must hold."""
function keep_record!(
    runtime::StoreRuntime, key::String, id::AbstractString, entry::Entry
)::Nothing
    isempty(entry.effects) &&
        throw(ArgumentError("effects entry of store key $key holds no record"))
    store_context(runtime).records[key] = (id, entry)
    effects_record!(runtime, key)
    return nothing
end
