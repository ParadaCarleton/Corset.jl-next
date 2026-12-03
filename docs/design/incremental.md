## Incremental analysis

Goal: warm `corset check` after edit of few functions costs work that edit reaches, plus package load.
Package load and inference of edited code are outside this goal.
Facts are heavy; rules are quick checks on facts. So queries cover facts; rules run on all facts each run (about 1 s on Distributions).
Compile of Corset code in new process is separate work: precompile coverage and invalidation by target package.

### Engine on Salsa.jl

- Engine runs on fork of Salsa.jl (julia-vscode, MIT): ParadaCarleton/Salsa.jl.
- Each stage result is Salsa query. Salsa records each query that another query reads, so no stage writes dependency keys by hand.
- Early cutoff: query that recomputes equal value (`isequal`) leaves its readers valid.
- Fork stores tables on disk (Disk storage), so new process starts warm.
- Hand-written caches go when their stage moves to Salsa: `Inference/store.jl` validation, Engine store read and write, effects record bytes, library cache validation.
- Key texts stay: code digest, binding reads, type layout text, closure keys of library summaries. They make values that mean same thing in next process.

### Inputs

Run sets input that every run reads at start (`set_input!`): `file_text`, `environment`, `package_shape`.
Equal value keeps its revision (Salsa early exit).
Method store inputs are lazy (`@declare_input` with callback): run reads only inputs that saved values name.
So check of saved summary runs no generator and digests no method that summary did not read.

| Input | Value |
|---|---|
| `file_text(path)` | Text of analyzed file |
| `environment()` | Digest of load path files, Manifest, preferences |
| `package_shape()` | Pirate method files and foreign callee method ids (`architecture.md`, Cache) |
| `method_code(id)` | Code digest of package method: lowered code without line table, package bindings it reads |
| `name_meaning(name)` | Callee name: ids of its package methods. Type name: layout |
| `generated_code(key, id, signature)` | Digest of code that generator of method gives for signature |
| `method_file(id)` | Path of file that defines package method |
| `method_text(id)` | Digest of method lines (`region`) |
| `file_digest(path)` | Digest of analyzed file, for summary with spans outside method lines |

Method input of method outside package index reads `""`. Entry that reads such method is not kept.

Corset producer digest is storage key, not input: other producer drops whole storage.
Candidate: ExpressionExplorer.jl (Pluto dependency analysis) lists globals each top-level expression defines and reads, from syntax only.
Check whether it maps edit to changed definitions before package load. Lowered code reads (`package_reads`) also see macro output.

### Queries

| Query | Reads | Saved |
|---|---|---|
| `syntax_tree!(path)` | `file_text` | no (transparent) |
| `syntax_findings!(path)` | `syntax_tree!` | yes |
| `typed_code!(id, signature)` | compiler | no (transparent) |
| `unit_summary!(key)` | `method_file`, `method_text` or `file_digest`, `unit_answer!` of each answer read, `method_code` and `name_meaning` of other compiler edges, `generated_code` | yes |
| `unit_answer!(id, signature)` | compiler, `method_code`, `name_meaning` and `generated_code` of callee and its callees | yes |
| `effects_record!(key)` | `unit_summary!`, `unit_answer!` of each answer read, inputs of entry that effects stage edges extend | yes |
| `call_components!()` | `unit_summary!` of all units | yes |
| `component_verdicts!(component)` | `effects_record!` of members, `component_verdicts!` of callee components, `library_summary!` | yes |
| `library_summary!(closure_key)` | `environment` | yes |
| `method_facts!(id)` | `unit_summary!`, `component_verdicts!` of its units | yes |
| `report!()` | `method_facts!` of all methods, `syntax_findings!`, settings | no |

- Unit queries take store key (`entry_key`: method id and signature).
- Each query call writes runtime (memo, trace of reads), so derived query names end in `!` (`bang-convention`).
- Summary keeps spans relative to method start. Edit outside method lines keeps `method_text`, so `unit_summary!` holds.
- `typed_code!` reads compiler. Compiler edges of inference enter as reads of `method_code` and `name_meaning` inside `unit_summary!`.
- Run checks saved summary with `Salsa.valid_value`. On miss it infers unit and puts entry in runtime context (`StoreContext`).
- Unit query reads entry this run made, and reads each input that entry names. Input that differs from entry throws.
- Solve iterates over recursive calls, and Salsa rejects query cycles. So one `component_verdicts!` query per strongly connected component of call graph.
- Edit seldom changes components. Then `call_components!` recomputes to equal value, and only components that edit reaches solve again.

### Early cutoff of units

Callee edit that keeps callee answer infers no caller again.
Rust compiler does same: check of saved result runs changed dependency query, and equal result keeps reader valid.

- Answer: return type, exception type, effect bits and constant result of code instance in Corset cache.
- `unit_answer!(id, signature)` gives digest of answer of package method `id` on serialized `signature`.
- It infers instance when Corset cache holds no code instance. It reads inputs of callee and its callees (`dependency_methods!`).
- Method that is gone, or signature that this world cannot rebuild, gives `""`.
- Answer read: call in typed code of unit to package method without generator, with code instance in Corset cache.
- `unit_summary!` and `effects_record!` read `unit_answer!` of each answer read in place of callee code and its callees.
- These edges keep transitive reads:
  - Call with constant argument (`Const`, `PartialStruct`): constant propagation and concrete evaluation read callee code.
  - Callee in call cycle of unit (strongly connected component of edges): cycle members infer one joint result.
  - Library instance and edges behind it, generated code, limited frame (no code instance).
  - Edges that stages add (call verdicts, widening, hard arrays): these stages read callee code.
- Check of saved summary reads answers last. Changed answer inputs make check infer callee on one task.
- Changed callee unit infers again in its wave; its callees come from Corset cache.
- With answer reads, effects record no longer reads callee code. Engine verdict reads callee effects: it moves to `component_verdicts!` first (Migration, step 3).
- Cached callee frame skips recursion limit, so unit result can depend on inference order (`types.md`).
- Checking mode (tests): unit that cutoff keeps infers again; different summary throws.
- Equal-answer test (Tests) compares cutoff runs with cold runs.
- With `--timings`, run prints units by outcome after inference stage (`Tally`). `same`: inferred again, equal summary.

### Fork changes

- Disk storage: `Salsa.save` and `Salsa.load` (julia-vscode/Salsa.jl#72, branch `storage-save-load`). Load bumps revision.
- Transparent query: plain function of runtime. Trace lives in runtime, so its reads count as reads of caller. Saved query never reads value that cannot be saved.
- Lazy input check (in #72): save lazy inputs; first read after load compares callback value with saved one. Equal value keeps revision.
- Sweep: `Salsa.sweep!` drops saved values that run did not verify (fork branch `storage-sweep`). Run sweeps before save.
- Context: save, load and sweep runtime with any context (branch `storage-context`). `Salsa.load` takes context of new run.
- Derived throw: derived function that throws leaves no cached value (branch `derived-throw`).
- Valid value: `Salsa.valid_value` gives saved value when it holds, else `nothing`; it never runs function (branch `storage-valid-value`).
- Corset `[sources]` pins fork commit until upstream merges these changes (julia-vscode/Salsa.jl#73).
- Values and keys hold plain data: strings, digests, spans, numbers. `Method`, `MethodInstance` and types stay out.
- Each change gets tests in fork. Upstream PR only after owner approval.

### Fast path

- Whole-run key (`Cache.jl`) stays: hit on unchanged inputs loads no package.
- Miss loads package and runs `report!()` on Salsa storage.

### Tests

- Rerun count test: two-function edit fixture; count user function runs per query. Bound counts by edited units and their readers.
- Equal-answer test: incremental run and cold run give same findings, over corpus and Supposition edit sequences.
- Work and allocation tests per stage stay (`architecture.md`, Tests).

### Migration

One stage per PR; each PR deletes hand-written cache code it replaces.
1. Fork: lazy input check and sweep. Done; sweep waits for owner before upstream PR.
2. Inference: `unit_summary!` replaces method store. Done.
3. Effects: `effects_record!`, `component_verdicts!`, `library_summary!`.
4. Early cutoff of units: `unit_answer!`.
5. External checks per module, when bench shows their work grows with package.
