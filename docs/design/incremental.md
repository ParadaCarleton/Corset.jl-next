## Incremental analysis

Goal: warm `corset check` after edit of few functions costs work that edit reaches, plus package load.
Package load and inference of edited code are outside this goal.

### Engine on Salsa.jl

- Engine runs on fork of Salsa.jl (julia-vscode, MIT): ParadaCarleton/Salsa.jl.
- Each stage result is Salsa query. Salsa records each query that another query reads, so no stage writes dependency keys by hand.
- Early cutoff: query that recomputes equal value (`isequal`) leaves its readers valid.
- Fork stores tables on disk (Disk storage), so new process starts warm.
- Hand-written caches go when their stage moves to Salsa: `Inference/store.jl` validation, Engine store read and write, effects record bytes, library cache validation.
- Key texts stay: code digest, binding reads, type layout text, closure keys of library summaries. They make values that mean same thing in next process.

### Inputs

Run sets every input at start (`set_input!`) from source or loaded package. Equal value keeps its revision (Salsa early exit).
Corset declares no lazy input: save drops lazy inputs, so after load each one invalidates every reader.

| Input | Value |
|---|---|
| `file_text(path)` | Text of analyzed file |
| `environment()` | Digest of load path files, Manifest, preferences |
| `package_shape()` | Pirate method files and foreign callee method ids (`architecture.md`, Cache) |
| `method_code(id)` | Code digest of package method: lowered code without line table, package bindings it reads |
| `name_meaning(name)` | Callee name: ids of its package methods. Type name: layout |
| `generated_code(instance)` | Generated code of `@generated` instance |

Corset producer digest is storage key, not input: other producer drops whole storage.

### Queries

| Query | Reads | Saved |
|---|---|---|
| `syntax_tree(path)` | `file_text` | no (transparent) |
| `syntax_findings(path)` | `syntax_tree` | yes |
| `method_lines(id)` | `file_text` of method file | yes |
| `typed_code(id, signature)` | compiler | no (transparent) |
| `unit_summary(id, signature)` | `method_lines`, `method_code` and `name_meaning` of each compiler edge, `generated_code` | yes |
| `unit_record(id, signature)` | `unit_summary`, `typed_code` | yes |
| `call_components()` | `unit_summary` of all units | yes |
| `component_verdicts(component)` | `unit_record` of members, `component_verdicts` of callee components, `library_summary` | yes |
| `library_summary(closure_key)` | `environment` | yes |
| `method_facts(id)` | `unit_summary`, `component_verdicts` of its units | yes |
| `scope_findings(rule, scope)` | facts of scope | yes |
| `report()` | `scope_findings` of enabled rules, settings | no |

- `method_lines` keeps spans relative to method start. Edit outside method lines recomputes it to equal value, so cutoff keeps `unit_summary`.
- `typed_code` reads compiler. Compiler edges of inference enter as reads of `method_code` and `name_meaning` inside `unit_summary`.
- Solve iterates over recursive calls, and Salsa rejects query cycles. So one `component_verdicts` query per strongly connected component of call graph.
- Edit seldom changes components. Then `call_components` recomputes to equal value, and only components that edit reaches solve again.

### Rule scope

Rule names scope its findings read: `method`, `file` or `package`.
- `method` rule reads facts of one method. `file` rule reads facts of one file. `package` rule reads package facts.
- Edit of two functions reruns `method` rules on them, `file` rules on their files, and `package` rules whose facts changed.
- Rule contract changes: rule is pure function of facts of its scope (`architecture.md`, Rule contract).

### Fork changes

- Disk storage: `Salsa.save` and `Salsa.load` (julia-vscode/Salsa.jl#72, branch `storage-save-load`). Lazy inputs stay unsaved; load bumps revision.
- Transparent query: plain function of runtime. Trace lives in runtime, so its reads count as reads of caller. Saved query never reads value that cannot be saved.
- Sweep: drop saved values that run did not verify. Build on `evict_derived!` (upstream branch `sp/evict-derived`).
- Lazy input check: save lazy inputs; first read after load compares callback value with saved one. Equal value keeps revision.
- Values and keys hold plain data: strings, digests, spans, numbers. `Method`, `MethodInstance` and types stay out.
- Each change gets tests in fork. Upstream PR only after owner approval.

### Fast path

- Whole-run key (`Cache.jl`) stays: hit on unchanged inputs loads no package.
- Miss loads package and runs `report()` on Salsa storage.

### Tests

- Rerun count test: two-function edit fixture; count user function runs per query. Bound counts by edited units and their readers.
- Equal-answer test: incremental run and cold run give same findings, over corpus and Supposition edit sequences.
- Work and allocation tests per stage stay (`architecture.md`, Tests).

### Migration

One stage per PR; each PR deletes hand-written cache code it replaces.
1. Fork on `storage-save-load`: sweep, lazy input check.
2. Inference: `unit_summary` replaces method store.
3. Effects: `unit_record`, `component_verdicts`, `library_summary`.
4. Rule scope and `scope_findings`; external checks per module.
