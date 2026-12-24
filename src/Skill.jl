"""
Claude Code skill of Corset (`skills/corset/SKILL.md`), which install of Corset and `corset skill` copy to Claude Code
skill directory. `deps/build.jl` includes this file alone, before Corset loads, so module uses Base only.
"""
module Skill

"""Skill file of Corset repository."""
const SOURCE = joinpath(dirname(@__DIR__), "skills", "corset", "SKILL.md")

"""Line of skill file that Corset wrote: install replaces only file that holds it."""
const MARK = "<!-- Corset install writes this file and replaces it on update. Edit skills/corset/SKILL.md in the Corset repository. -->"

"""
Outcome of `install_skill`: file written, file already same as source, file of user kept, no Claude Code
configuration directory, or target that refuses write (read-only home of sandbox).
"""
@enum Outcome installed current kept no_claude unwritable

"""Claude Code configuration directory of environment `env`: `CLAUDE_CONFIG_DIR`, else `.claude` in home directory."""
config_directory(env::AbstractDict{<:AbstractString,<:AbstractString})::String =
    get(() -> joinpath(homedir(), ".claude"), env, "CLAUDE_CONFIG_DIR")

"""Path of Corset skill below Claude Code configuration directory `config`."""
skill_target(config::AbstractString)::String =
    joinpath(config, "skills", "corset", "SKILL.md")

"""
Whether `failure` is file system refusing write: operation not permitted, permission denied or read-only file system.
"""
refused(failure::Any)::Bool =
    failure isa Base.IOError &&
    failure.code in (Base.UV_EPERM, Base.UV_EACCES, Base.UV_EROFS)

"""
Copy skill `source` to `skill_target` of `config`. Missing `config` installs nothing. File there without `MARK`
stays, since user wrote it; file with same text stays unwritten. Source without `MARK` fails: next install could not
replace it. File system that refuses write gives `unwritable`; other write failure throws.
"""
function install_skill(source::AbstractString, config::AbstractString)::Outcome
    isdir(config) || return no_claude
    target = skill_target(config)
    old = isfile(target) ? read(target, String) : nothing
    isnothing(old) || occursin(MARK, old) || return kept
    text = read(source, String)
    occursin(MARK, text) || error("skill file $source holds no install mark")
    old == text && return current
    try
        mkpath(dirname(target))
        replace_file(target, text)
    catch failure
        refused(failure) || rethrow()
        return unwritable
    end
    return installed
end

"""File that `path` names: end of its chain of symbolic links, which need not exist yet."""
function link_target(path::String)::String
    for _ in 1:40  # SYMLOOP_MAX of Linux
        islink(path) || return path
        # Kernel resolves `..` after directory link; lexical `normpath` would name file beside link.
        path = joinpath(dirname(path), readlink(path))
    end
    return error("symbolic link loop at $path")
end

"""
Write `text` to temporary file beside file that `path` names, then rename it to that file. Failed write leaves old file
whole; symbolic link at `path` stays and its target gets `text`, also when target is missing. Replaced file keeps its
mode; new file gets mode that process umask gives, as `write` would.
"""
function replace_file(path::String, text::AbstractString)::Nothing
    file = link_target(path)
    temporary = tempname(dirname(file); cleanup=false)
    io = Base.Filesystem.open(
        temporary,
        Base.Filesystem.JL_O_RDWR | Base.Filesystem.JL_O_CREAT | Base.Filesystem.JL_O_EXCL,
        0o666,
    )
    try
        write(io, text)
        # libuv reports partial count when later write fails (full disk). Same handle reads back under any umask.
        seekstart(io)
        read(io, String) == text || error("incomplete write of $temporary")
        close(io)
        isfile(file) && chmod(temporary, filemode(file) & 0o7777)
        Base.rename(temporary, file)
    catch
        close(io)  # no-op after `close` above
        rm(temporary; force=true)
        rethrow()
    end
    return nothing
end

"""Build log line of install `outcome` into configuration directory `config`."""
function message(outcome::Outcome, config::AbstractString)::String
    outcome == installed && return "installed Claude Code skill at $(skill_target(config))"
    outcome == current && return "Claude Code skill at $(skill_target(config)) is current"
    outcome == kept &&
        return "kept $(skill_target(config)): it holds no Corset install mark. Delete it to install Corset skill"
    outcome == unwritable &&
        return "could not write $(skill_target(config)); Corset skill not installed"
    return "no Claude Code configuration at $config; Corset skill not installed"
end

end
