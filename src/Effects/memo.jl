# State of known memo caches (`effects.md`): accesses to it are lazy init.

"""Package of GPUToolbox: `lazy_holder` keys its types without loading it."""
const GPUTOOLBOX = Base.PkgId(
    Base.UUID("096a3bc2-3ced-46d0-87f4-dd12716f4bfc"), "GPUToolbox"
)

"""
GPUToolbox lazy state holders: `LazyInitialized` value, `FixedMemo` and `DictMemo` caches. `@memoize` keeps its cache
in constant global of caller module (`CUDACore.##global_cache#166`) that holds one of them.
"""
const LAZY_HOLDERS = (:LazyInitialized, :FixedMemo, :DictMemo)

"""Whether `type` is GPUToolbox lazy state holder (`LAZY_HOLDERS`) of package root module, by package and type name."""
function lazy_holder(@nospecialize(type::Type))::Bool
    body = Base.unwrap_unionall(type)
    body isa DataType || return false
    body.name.name in LAZY_HOLDERS || return false
    owner = body.name.module
    return Base.moduleroot(owner) === owner && Base.PkgId(owner) == GPUTOOLBOX
end

"""Prefix of name that `@gensym global_cache` in GPUToolbox `@memoize` gives its cache global."""
const MEMO_PREFIX = "##global_cache#"

"""
Whether global `binding` is cache of GPUToolbox `@memoize`: lazy state holder (`lazy_holder`) under gensym name
(`MEMO_PREFIX`). Only macro expansion names it, so each access is memo lookup or fill.
"""
memo_global(binding::GlobalRef)::Bool =
    lazy_holder(binding_type(binding)) && startswith(String(binding.name), MEMO_PREFIX)

"""
Whether `place` is state of `@memoize` cache (`memo_global`): holder or its field, which lookup and fill write. Cached
value sits deeper, so write to it, as `push!` on cached vector, is memory.
"""
function memo_state(place::Place.Type)::Bool
    return @match place begin
        Place.At(Root.Global(binding), steps) => length(steps) <= 1 && memo_global(binding)
        _ => false
    end
end
