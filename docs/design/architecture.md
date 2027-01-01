# Architecture

Code layout, process model, cache, tests, command line.

### Code layout

Each stage is one module that produces facts. Rules read facts through one API. Engine is only module that knows order.

| Module | Job |
|---|---|
| `Discovery` | Files to analyze: package entry files and their include closure, or Julia files under directory. |
| `Syntax` | `syntax` stage: parse files with JuliaSyntax package (tree type Argus.jl and TypedSyntax.jl take); index nodes by kind. |
| `Scope` | `scope` stage: lowering and scope facts. JuliaLowering vendored at pinned julia commit on 1.13; `Base.JuliaLowering` from 1.14. Own replacement expansions for common Base macros keep byte positions. Soft scope: before lowering each form, declare earlier top-level assigned globals as `global x::Any`, in include order; order-sensitive fixtures. |
| `Package` | `package` stage: load package; module facts; Project.toml facts. |
| `StandIns` | Stand-in types: float, integer, array, dense array and function. |
| `Signatures` | Stand-in signatures per package method: stand-ins for generic arguments and type variables; at most 8 per method. |
| `Inference` | `inference` stage: native inference of unoptimized code on stand-in signatures; worklist follows calls into untyped package methods. TypedSyntax.jl maps statements onto `syntax` stage tree; callee check demotes doubtful spans to line. |
| `Effects` | `effects` stage: effect facts per method from name trust. |
| `Lifecycle` | `lifecycle` stage: local def-use per array; callee writes from `effects`. |
| `External` | `external` stage: Aqua.jl, `Test.detect_ambiguities` and ExplicitImports.jl output as facts; jscpd later. |
| `Facts` | Fact types and query API. Only module rule code may import. |
| `Rules` | One pure function per rule; registry as data. |
| `Engine` | Pick stages that enabled rules need; run them; apply levels, confidence, opt-outs, baseline. Moves to Salsa.jl queries (`incremental.md`). |
| `Fix` | Apply edits to lossless tree; filter by tier. Fix that edits several files applies whole or not at all. |
| `Report` | Render text, JSON, SARIF; `explain`. |
| `Cache` | Disk cache keys and storage. |
| `Config` | Project.toml and LocalPreferences.toml tables, presets, command-line flags; level per rule. |
| `CLI` | Julia app entry point. |

### Core types

```
struct Span     file::String; first_byte::Int; last_byte::Int; precision::Precision end  # exact or line
struct Label    span::Span; text::String end
struct Edit     span::Span; replacement::String end
struct Fix      edits::Vector{Edit}; tier::Tier end           # Tier: safe likely breaking manual
struct Finding
    rule::Symbol; kind::Symbol; confidence::Confidence      # definite possible
    primary::Label; causes::Vector{Label}; why::String
    fix::Union{Fix, Nothing}
end
struct Diagnostic finding::Finding; level::Level; source::String end   # source: where level was set
struct RuleEntry
    name::Symbol; group::Group; footguns::Vector{Int}; stage::Stage
    run::Function                                            # (facts::Facts) -> Vector{PlainFinding}
end
```

### Process model

- One process per run. Corset loads target into its own process, as Aqua.jl and JET do, so later stages read compiler state directly.
- Fresh process only: no `Corset.check()` inside `runtests.jl`. Test code would change method table, and `--code-coverage` changes optimized IR, so findings would depend on what ran before.
- REPL entry `Corset.check(path)` runs in calling process: no relaunch, no package images. Session keeps Corset code compiled and target loaded.
- REPL check takes package that session loaded while files of package and loaded extensions match their images. After edit, load without image, method defined at REPL, or extension Julia did not activate, check loads copy instead, as Pluto loads notebook into fresh workspace module.
- Copy: current package text evaluated into fresh root module with package name and UUID. Table of loaded packages keeps loaded module, so session code keeps running old code.
- Table holds copies only while extension copies load and while ExplicitImports.jl reads modules (`with_copies`). Extension copy then binds copy of its parent, and `Base.get_extension` finds extension copies. Package import of own name binds copy without table: Julia resolves it by module root.
- ExplicitImports.jl read holds `require_lock`, so load in other task never binds copy. Extension load runs without it, as Julia runs package code: other task that loads dependent without image meanwhile can bind copy.
- Retire deletes methods that copy files define in other modules (`@eval Base`) between start and end of copy load. Method other task defines from same file in that window goes too. Revise defines methods from REPL hook only, which waits for check.
- Copy load hides copy files from include callbacks: Revise would track them as package files.
- After rules run, copy methods on functions outside copy go: those that can replace loaded method before check returns, rest in background task. Deletion restores loaded method that copy method replaced. Next load waits for background task. Load of other check waits while copies of earlier check are live. Check that copy code or task it starts begins fails: it would wait for own copies. Such task keeps mark after retire.
- Copy top-level code and `__init__` run in session: effects outside package module (`ENV`, registries) stay. `__init__` that takes process resource loaded package holds (port, lock file) fails in copy: check reports `load-error` that fresh process does not.
- Copy limits: loaded methods outside package module stay visible to copy analysis. Error only precompilation raises (method overwrite) passes copy. Inner module `__init__` runs as module closes. `Base.get_extension` in copy code returns loaded extension. Trigger load activates loaded extension too.
- REPL check describes package files. Method defined at REPL prompt makes package stale, so copy leaves it out.
- Other `Core.eval` or `include_string` into unedited package changes loaded module, and check reads it.
- REPL check keeps own cache: session definitions can shape its entries, so `corset check` never reads them. REPL sessions share it: delete `Corset.Session.session_cache()` to drop entries that `Core.eval` methods shaped.
- REPL check fails when coverage or allocation tracking covers checked path: tracking changes optimized code.
- REPL check keeps crash journal of checked path across sessions. After Julia abort, next check prints note and skips crashed inference. Edit to any file that discovery finds starts new journal. Computed `include` resolves at load, so its edit alone keeps journal.
- Checks of one path in several sessions take turns under kernel file lock (`flock`), as Cargo builds do. Inference in flight of other session reads as crash in shared journal.
- REPL check loads extension triggers into session. Other packages of session can add methods, so findings can differ from `corset check`.
- Command line always builds temporary environment: nameless project that develops target by path, starts from target Manifest, and adds test dependencies and Corset by path. Every target version stays when Corset accepts it. Otherwise packages Corset shares with target move, fewest first: Corset direct dependencies, then its dependency closure. Build prints each move; coverage line counts each loaded package at other version than Manifest pins as blind spot. Target compat that blocks every move fails loud (exit 2). Cache environment by hash of Manifest, Project.toml, Julia version and Project.toml of each path package. Path packages: Manifest entries, Corset, test sources, and `[sources]` of each path package in turn. Key names no directory.
  Each run copies cached environment into new temporary directory. Copy points Manifest `path` entries at directories of this run, by uuid.
  Copy drops `[sources]`: Base loading reads Manifest only, and `[sources]` names root, which keys analysis apart. Copy of project elsewhere reuses environment and analysis.
  Build holds file lock. Next run removes lock of dead process at once when lock is older than 30 s. Crashed build blocks no later run.
- Relaunch Julia with `JULIA_LOAD_PATH` set to that environment and `@stdlib` only, so default environment (`@v#.#`) adds no package, trigger or method.
- Relaunched process runs with coverage and allocation tracking off, whatever flags relaunching process has.
- Relaunched process keeps heap size hint of relaunching process (`--heap-size-hint`): `Base.julia_cmd()` drops it.
- Relaunched process caps glibc malloc arenas at 2 (`MALLOC_ARENA_MAX`) unless user sets cap. Arena per thread keeps freed memory.
- Target loads after Corset, so its methods must invalidate no Corset code. Keep inferred types concrete; put inference barrier on dependency callee that infers abstract types. `test/invalidation.jl` checks.
- Package stage loads in place only there and in Corset tests: `Base.locate_package` must give target entry file by real path. Other path is internal error: findings would describe other code.
- Load each extension's trigger packages: extension activates only when all triggers are loaded.
- Cache check runs before package load: unchanged rerun loads nothing.
- Native abort kills relaunched process, and Julia `try` cannot catch it: LLVM `UNREACHABLE` in Enzyme generator that inference runs on stand-in types.
- Relaunched process runs on thread counts user set (`-t`, `JULIA_NUM_THREADS`); without them, on all cores (`--threads=auto`), as Cargo does. `inference` stage infers each worklist wave on all threads, then merges results in queue order: output order matches one-thread run. Wave threads also infer model and declared signatures that calls which never return need (`call_verdicts!`), once per unit. Effects engine solves call graph components on all threads (`engine.md`, Solve and cache). Wave is queue head of `WAVE` signatures per thread, since wave keeps each compiler frame until its merge.
- Relaunched process keeps crash journal: store key of each method and signature before its inference, store entry after it. Inference writes stderr to crash log.
- Start record tells whether inference ran alone. Crash beside other inferences makes next run infer each inference in flight alone, so next crash names one method.
- Journal open cuts torn last record: abort on one thread can stop write of other thread.
- Offset inference of index proof (`types.md`) writes records too, with own key prefix and no entry.
- Relaunching process supervises: relaunched process that dies by signal, with key in journal that has no entry, runs again. It prints one note per crash with log path.
- Next run reads journal: entries serve as method store, so finished work stays done; crashed key gets no inference and becomes blind spot `inference crashed process`.
- Run ends with internal error after 32 crashes. Julia exception never reruns: it stays internal error.

### Tests

- UI tests, as in Clippy: `test/ui/<rule>/<case>.jl` with snapshot of full rendered output and fixed source. Bless command updates snapshots; CI fails on diff.
- Each footgun: positive case, negative case, fix case. Manual fix has no edits: positive snapshot shows its text.
- Property tests (Supposition.jl) on programs built from UI case statements, with expressions spliced into value positions so fixes nest. Fixed code parses and lowers when original did. On code Julia accepts, fix removes its finding and adds none; `duplicate-statement` compares neighbors and is exempt. Fix runs converge. Equivalent `safe` fix keeps parsed meaning.
- Differential run: `safe` fix behaves same before and after on executed fixture. Not built yet.
- Reference comparison: JET, fatou, LintApp.jl, ReLint.jl on fixtures, with allowlist.
- 100% line coverage; mutation testing on rule code.

### Command line

| Command | Does |
|---|---|
| `corset check [path]` | Report findings. |
| `corset fix [path] [--tier T]` | Apply fixes up to tier (default from preset), then check again. |
| `corset explain <rule>` | Print rule docs offline. |
| `corset baseline [path]` | Write current findings to baseline. |

Flags:
- `-A`, `-W`, `-D <rule or group>` set levels and apply in order, as in rustc. `-D warnings` fails run on warnings.
- `--confidence definite|possible`; `--format text|json|sarif`; `--no-cache`; `--timings`.
- `--kind library|application|script` beats config and checks package without config.
- `--output <file>` for `check` writes report file. Analyzed source as report file fails, also through link.
- Effects engine is off by default (`Config.EFFECTS_DEFAULT`): its stages run only under config `effects = true` or `--effects`. Off, rules of `effects` and `lifecycle` stages read `allow`.
- `--syntax-only` for `check` sets rules whose findings read later stage to `allow`. Package does not load, and fixes of later stages stay out.
- `--tier safe|likely|breaking` for `fix`.

Analysis prints `corset: stage <name> started` to stderr as each top-level stage starts: package load, inference, effects, external, rules. Cold run of large package takes hours; start lines show stage it is in. Cache hit prints none.

`--timings` prints wall, task, compile and garbage collection seconds and allocated bytes of each stage to stderr as stage ends: stderr write, so stage functions write no argument. Task seconds are running time of stage tasks (Julia task metrics): time current task and every task it starts held thread, blocking calls included. Corset starts each task with `Timings.spawn`, so stage counts it; `own_code.jl` test guards. Relaunched process starts with task metrics on. Stage stays on caller task: new task would drop locks caller holds and deadlock. Task created while task metrics were off (REPL task of Julia started without `--task-metrics=yes`) has no running time, so its stages print `-` task seconds and check prints note. Effects stage prints its steps too (name tier, records, start, bodies, reach, solve, verdicts, library, facts), so step rows add up to stage row. Relaunching process prints environment and cache lookup, relaunched process its Corset load and stages, then relaunching process analysis process. Flag stays out of cache key: hit times lookup only.

Install: `pkg> app add Corset` puts `corset` on PATH (Julia app); `julia -m Corset` runs same entry point. App starts Julia on all cores (`--threads=auto`); `corset --threads=N --` sets other count. Text output ends with count line (errors, warnings, baselined), then coverage line. JSON report has version field; SARIF 2.1.0 log counts columns in code points and carries byte offsets, related locations and fixes.

Files, as Cargo picks targets:

- Package or app root (Project.toml with `name`): entry files and every file they include. Entries: `src/<name>.jl`, extension files, `test/runtests.jl`, `docs/make.jl`, `benchmark/benchmarks.jl`.
- File: file and every file it includes.
- Other directory: Julia files under it, without hidden directories, symbolic links and nested projects.
- Include path: string literal, `@__DIR__` or `joinpath` of those. Computed path or missing file goes to coverage line.
- Run of module or extension file adds files its load included: precompile cache header lists them, as Revise reads them. Copy load records them as it includes them.
- Computed include outside branch, loop, `try`, macro call and function body then leaves coverage line: it ran on load.
- Included file outside project root goes to coverage line: cache key leaves it out.
- Missing module or extension file is config error.

Exit codes: `0` no `deny` finding; `1` `deny` finding; `2` config or usage error; `101` internal error (Cargo convention).
Relaunched `fix` that edits loaded package exits `3`: loaded methods keep old code. Relaunching process then runs `fix` again in fresh process, as `cargo fix` does. Fix of one rule can expose finding of another. Round that applies no edit reports. When fourth round edits files, relaunching process warns and runs `check`. User never sees `3`.

### Rule contract

Main goal of rewrite: clean structure. Legacy implemented each rule on its own, so analyses repeated and code grew.

- Each stage computes facts once per run: syntax index, array def-use, scopes, module facts, typed IR, effect facts.
- Rule is one pure function: facts in, findings out. Rule code imports only facts API; test enforces it.
- Rule reads dispatch only at package world (`PackageFacts.world`), through Facts lookups; test enforces it. Later definitions stay out.
- Rule that needs new information adds fact to its analysis. Long rule signals missing fact.
- Registry is data: name, group, footguns, stage, fix tier. Docs page per rule comes from footgun table.

### Package load

Loading runs code. Stages after package load (`package`, `inference`, `effects`, `lifecycle`, `external`) run only on package with `name`; Julia apps qualify. Scripts and nameless environments get `syntax` and `scope`. Extensions are analyzed with test dependencies installed and their triggers loaded; `untested-extension` reports trigger missing from them. Later: definitions-only load for scripts.

Engine loads package only when enabled rule needs stage after `syntax`. Load that throws becomes `load-error` finding (`findings.md`).

`package` facts hold live objects (`Module`, `Method`, `DataType`); findings stay plain data. Package code: methods and types whose module is package module (root, submodules, extensions) and whose file lies under package root. Code that other packages' macros write elsewhere is not package code.

Method span: `package` stage pairs each method with definition node at its file and line. Exact span when one definition node of that name starts there; line precision otherwise (`@eval` loops, macro output).

UI cases for rules after `syntax`: case directory holds package (Project.toml with `name` and `uuid`, `src/`). Harness loads it in test process under unique name. Fixture that extends function it does not own (`piracy`) adds only methods no other case calls, so later cases see same dispatch.

### Incremental runs and disk cache

- Disk cache (`Cache`) holds one entry per analysis key: key line, then serialized analysis. Analysis holds leveled diagnostics, baseline keys, check problems, blind spots and analyzed files. Settings and baseline apply each run.
- Key: SHA-256 of Julia version, `Base.CacheFlags`, checked path, serialized flags, each load path environment with Manifest and preferences, Corset project file and source, analyzed files, and every file of project root and Manifest `path` entries but Corset root. Corset root can hold depot and outputs beside its code.
- Key reads file content, so fresh CI checkout hits. Names that start with dot and cache directory stay out of key. Corset source counts by its Julia files.
- Key names paths relative to anchors: project root, and project, Manifest and preference files of each load path environment. Other files keep real path: entry relocates root alone. Load path Manifests count by entries, `path` entries as anchored real paths; Corset entry stays out, as Corset source covers it. Other files count by bytes. Copy of project in other directory gives same key.
- Root anchors only when no key file but Manifest holds root path text. Code that names own root can act on it, so key then names root.
- Cache bytes, digests, store and library entries go through one serializer (`Cache.CacheSerializer`). It writes intrinsic function by name: stock Serialization writes none, and Mooncake signatures hold them.
- Entry of anchored root stores root as mark in every string; read puts root of checked copy in its place. Root left outside strings, such as in `Symbol`, fails store. `SubString` fails too: its offsets would go stale.
- Blind spot: code can derive behavior from own location by other means, such as path length, read files outside root by relative path, or read Corset entry of Manifest. Key holds none.
- Cache keeps newest entries within byte budget (`Cache.ENTRY_BYTES`); hit makes entry new.
- Location: Corset scratch space `analyses` in Julia depot. CI that saves depot keeps cache. `--no-cache` turns cache off.
- Relaunching process computes key of relaunched process (temporary environment, load path `@:@stdlib`) and asks cache first. Hit loads no package and starts no process. `fix` always relaunches.
- Run that analyzes without method store of checked path prints one note: first analysis can be slow; later runs reuse cache.
- Later: `syntax` stage findings per file, keyed by file content hash.
- `inference` stage keeps method store per checked path beside analysis entry. Store holds one entry per inferred method and signature: reached signatures, stage facts and blind spots.
- Store entry name holds package name, UUID and checked path below project root. Store key, package shape and store paths count from root too.
- So copy of project in other directory reads store of original. Edited copy infers again only edited methods.
- Entry with span outside its scope in file below root, analyzed or not, stays out of store: copy would name file of original.
- `effects` run adds effects record of unit to each entry (`effects.md`, Units and IR).
- Entry holds plain data: spans, names, call signatures. Typed code stays inside stage, so no rule reads data that store leaves out.
- Entry depends on text of lines of its method definition. Store writes spans as offsets from first byte of these lines.
- So comment or blank line outside method moves its spans and keeps entry. Edit inside its lines invalidates it.
- Entry with span outside its method lines (macro output from other lines) depends on text of whole file.
- Code digest drops line table: line numbers move with edits outside method; spans come from source.
- Entry also depends on lowered code of each package method that inference read through compiler edges, transitively. Lowered code holds macro output and `@eval` code.
- Code digest also holds each package binding that lowered code reads: global reference, `Sub.C`, `getglobal(Sub, :C)`. Inference folds their values.
- Package module that flows elsewhere (slot, argument, constant container) counts whole: every binding of it and its submodules.
- Log macro (`@info`, `@warn`) module counts by name: its log calls fold no binding (`@constprop :none`, `invokelatest`). Test checks these premises.
- Binding counts by value when plain constant (number, string, symbol, immutable struct of those), by name when function or module, else by type.
- Closure that edit renumbers has other code, so lowered code also checks what closure and keyword body names mean.
- Lowering numbers gensyms (`#12`, `#12#x`, `#f#12`) in one count, so new gensym renumbers later ones.
- Digests and name labels replace counter of global and type name with its rank among same-shaped names of its module.
- Counter only grows, so new name never moves rank of older one; distinct names keep distinct ranks.
- Slot names drop counter: code reads slots by number. Symbol literals and type parameters keep counter.
- Closure name (`#f##0#f##1`) counts per function and keeps its number.
- Edge walk passes through dependency method whose specialization names package type or function: `map(f, xs)` with package `f` depends on `f`.
- Entry also depends on meaning of each package name it read. Callee name (`call M.f`, `new M.T`) means ids of its package methods. Type name (`type M.T`) means layout.
- Entry reads callee of each call its code makes and of each walked instance; reads package types of signatures and their field types.
- So new method of package function drops only entries that call it. Edge of call without match names no method; callee name covers it.
- Entry records generated code of each `@generated` instance it read. Run calls generator again and compares.
- Store keeps no entry whose generated instance names closure or keyword body type: edit can remove that name, and then store cannot read type back.
- Store key line hashes environment, Corset producer source (engine.md, Solve and cache), analyzed file list and package shape. Other key drops whole store.
- Producer source counts by content even when Corset checks itself: analyzed file list counts files by path only.
- Environment counts by load path position and content. Relaunch copies environment to new directory each run, so copy keeps key.
- Package shape: text of files that hold pirate methods, and id of each method on callee of other module (`Base.show(::IO, ::T)`). Non-analyzed files in `src`, `ext` and `deps` count too.
- Base code reaches pirate and foreign methods with no edge to package code, so their change drops whole store.
- Type counts by layout: field names and types. Struct that edit redefines serializes as before.
- Limit: callee code call that matches too many methods leaves no edge. New package method under such call can leave entry result wider than fresh one.
- Limit: module that code computes (`parentmodule(f)`) counts by name only.
- Run checks each entry against its source text, names, lowered code and generated code; infers only invalid ones; writes store with entries this run used.
- Result stays serialized until entry proves valid: it can name closure type that edit removed.
- Edit of one method invalidates its entries and entries that read its code.
- Method store, effects records and library cache are hand-written caches. Salsa.jl queries replace them, one stage per PR (`incremental.md`).
- Effects verdicts, facts, external and rules have no cache yet: warm run recomputes them for whole package.

### Reference linters

JET, fatou, LintApp.jl (`julialint`, julia-vscode linter; its rules live in JuliaWorkspaces, vendored StaticLint) and ReLint.jl run only in Corset tests, never at lint time. All four are MIT: copy their rule code where it already implements our footgun, keeping license notice.

- Tests run each reference on fixture corpus and compare findings with Corset. `julialint` emits JSON and SARIF.
- Reference finding Corset misses: fix Corset, or record reason in allowlist (reference bug, different design).
- Corset finding reference misses: expected. Corset is stricter by design.
- Conflict is triage signal only; it never proves Corset wrong.
