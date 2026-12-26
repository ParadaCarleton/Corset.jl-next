# Phase 5 plan

PR plan for `effects` and `lifecycle` stages and their rules. Design: `effects.md`, `lifecycle.md`, `stages.toml`. Phase exit: `plan.md`, phase 5 row.

### Order

| # | PR | Holds | Needs | Status |
|---|---|---|---|---|
| 1 | Engine core | Units, IR, origins, points-to, builtins, static calls, solve, soundness property | — | #232; revived |
| 2 | Call resolution | Foreign calls, callback records, join, Base contracts, open calls | 1 | 2a #234; 2b #235; 2c #237; 2d #238; 2e #239; revived |
| 3 | Engine limits | Compiler-effects shortcut, stand-in cuts, effect kinds, iteration starts, throw paths, call facts, release balance | 2 | 3a #240, 3b #241, throw paths #246, 3c #247, 3e #248, call facts #249 (fix #252), iteration starts #250, frame copy #253; revived |
| 4 | Summary cache | Library summary disk cache; package summaries in method store | 3 | #251 (per-environment key), #254 (per-entry key); revived |
| 5 | Name tier | `effects` stage on name trust and compiler effects replaces engine; engine and library summary cache leave | — | #298; done |
| 6 | `stateful-iterate` | F109 | — | #297; done |
| 7 | Alias rules | F48, F50, F51 | 5 | #300, #301, #304; done |
| 8 | Effect rules | F54, F55, F56, F58, F98 | 5 | F54 #315, F58 #316, F98 #318, F56 #319, F55 #320; done |
| 9 | `bang-convention` | F53, F86 | 5 | #321 (manual fix); done |
| 10 | Lifecycle facts | `lifecycle` stage | 5 | #324; done |
| 11 | Lifecycle rules | F32, F33, F34, F39, F40, F41 | 10 | F33, F34, F39, F40 #325; F32 #326; F41 #327; done |
| 12 | Engine connection | Engine verdicts feed method writes, reads and result aliases; name tier stays where engine gives no verdict | 4, 5 | #388; left at row 13 |
| 13 | Package calls | Engine and library summary cache leave again; call that reaches package methods only takes their writes and reads; name tier draws read RNG | 5 | this PR |

- One PR per row; split a rule row by rule when it grows large. Status gets PR number at merge.
- Rule rows merge in any order after row 5. Bug rules go first: F48, F50, F98, F58, F54.
- Rows 1 to 4 built the whole-program engine (`engine.md`). It left main at row 5; row 12 brought it back: its verdicts gave method writes, reads and result aliases. Row 13 removes it: package calls give those facts for calls inside package.

### Every PR

- Work in jj workspace `.worktrees/<name>` from `main`; one bookmark per PR.
- Cover every new line; add regression test per bug found. Mutation check on copy is optional.
- Pass JuliaFormatter check, self-lint, `test/invalidation.jl` and full local suite before merge.
- Rule PR: UI case per footgun with positive, negative and fix case (`architecture.md`, Tests).
- Rule PR passes quality gate on corpus (`plan.md`). It waits for no other gate.

### 5 Name tier

Facts for every effects rule from each package method alone (`effects.md`, Name trust).

- `Engine` runs `effects` after `inference` when enabled rule reads `effects`. Name tier replaces engine call in `effects_facts`.
- Facts keep `MethodEffects`, `Access`, `CallFact` and `UnguardedHold`, so rules of local effect-rules stack port.
- Facts drop fields name tier never fills: `blind_writes`, `blind_reads`, `closed_world`. Method facts add compiler `effect_free`.
- Delete engine files, library summary cache, crash relaunch for library instances, engine diagnostics and their tests. Keep crash journal that `inference` stage reads.
- Tables: written operand position, alias, exception, consuming. Each entry cites Base docstring or style guide.
- Method store keeps unit record (`records.jl`); record drops engine fields.

Tests:

- Fixture package `test/names/NameCases`: method per write source, table entry and kind; closure capture.
- Soundness property on fixtures that follow convention: observed write needs fact.

### 13 Package calls

Engine leaves; facts for calls inside package come from facts of package callees (`effects.md`, Package calls).

- Why: engine ran for hours on large packages and was off by default (#540); it had no port to Julia 1.14. On five packages (Distributions, DataStructures, Distances, StatsFuns, SpecialFunctions) engine and name tier shared 15,729 findings; engine added 18 and name tier 9, nearly all on calls to package methods.
- Delete what row 5 deleted: engine files, library summary cache and shipped summaries, work limit warning, engine benchmarks and diagnostics, BLAS table generator, engine tests.
- Facts drop engine fields: draw sites in dependency code (`DrawSite`), callback writes, audited kind.
- Unit record adds operands of each package call; `package_pass` gives method writes and reads.
- Lost with engine: draw inside dependency code, closure, task body and splatted call; write through accessor of dependency. `hidden-input` library case goes.
- Open: `effects` stages stay off by default (`Config.EFFECTS_DEFAULT`); user text still says "effects engine".

Tests:

- `test/names/NameCases/src/package_calls.jl`: chain, operand order, `!` callee that writes other operand, field path, dispatch, recursion, vararg, fresh operand, global, compiler proof, RNG shapes.
- Soundness property covers package call fixtures.

Done: every fixture gives expected facts; property passes; every-PR bar met.
Measure on corpus: `effects` stage time against `inference` stage; methods with write fact; `possible` share.

### 6 `stateful-iterate`

- F109: `iterate` on `Iterators.Stateful`; suggest `popfirst!`. Reads inference facts only.

### 7 Alias rules

Rules read per-unit statement events and must-alias pairs.

- `iteration-mutation` (F48): collection written inside loop that iterates it. View result counts: `keys(d)` iterates `d`.
  - Loop: IR blocks on cycle through `iterate(x, state)`. Collection: operand `x`.
  - Write: `!` call or field store whose written operand is collection, or holds place at or above collection place.
  - Same object: written operand and `x` share IR value after view calls, or both are one place without fresh path.
  - Size change on same object (`push!`, `delete!`, `empty!`, …: `RESIZE_FUNCTIONS`) gives `definite`; other write `possible`.
  - Element write below collection never counts: `for b in boxes; b.n = 0; end`.
  - Overlap through `Deep` place: blind spot `loop write place unknown`. Name tier cannot tell objects below one root apart.
  - `setindex!` on array replaces element: no finding. On dictionary, key can be new: `possible`.
  - Deletion from `Dict`, `IdDict`, `WeakKeyDict`, `Set`, `IdSet`, `BitSet`: no finding. Base deletes from each while iterating it.
  - Base `filter!(f, ::AbstractDict)` warns: "dictionary types may not support mutation during iteration". Other types count.
  - Consuming call with closure (`foreach(x -> push!(v, x), v)`) stays unseen: its loop is in library code.
  - Fix `manual`: iterate copy (`collect(keys(d))`), or collect changes and apply after loop.
- `self-alias` (F50): `!` call writes operand while it reads same memory through other operand.
  - Same object: written operand and other operand are one IR value after `π` nodes, or one place (F48 same object).
  - Shared memory: operands share IR value only after view calls (`view`, `reshape`, …): overlap depends on index values.
  - `ALIAS_BREAKS`: functions that give wrong result, or throw, on one object as output and input.
  - Docstring forbids it (`mul!`, `transpose!`, `adjoint!`); output starts from init value (`sum!`, `prod!`, `any!`, `all!`, `count!`).
  - Base throws (`circshift!`, `circcopy!`); `splice!` reads slots its resize freed.
  - Entry names input operand that breaks: `splice!` breaks on replacement only, never on index operand.
  - Warned function: matched method docstring carries Base aliasing warning (`Base._DOCS_ALIASING_WARNING`), or `ALIAS_BREAKS` function.
  - Same object to `ALIAS_BREAKS` function gives `definite`. Shared memory to warned function gives `possible`.
  - Same object to other warned function: no finding. Base docstring calls `map!(f, A, A)` equivalent of `map!(f, A)`.
  - Exempt: functions that unalias operands with `Base.unalias` (`copyto!`, `copy!`, `setindex!`, `prepend!`, `broadcast!`, `materialize!`).
  - Fix `manual`: pass copy of read operand, or write into other container.
- `stateful-reuse` (F51): method restarts iterator whose type admits stateful iterator, or lets it escape after start.
  - Start: `iterate` without state, contract start (`first`, generic `isempty`) or consuming-table call.
  - Restart: second start of same object on one path. Loop re-entry counts; `zip(itr, itr)` starts `itr` twice where code consumes or returns it.
  - Value that loop body defines is new object on each pass: path through its definition makes no pair.
  - Load of unchanged container and key (`groups[1]` in loop) can give same iterator again: `possible`.
  - Dot call result: `possible`. Broadcast gives container, or one function result when every operand is scalar.
  - Escape after start, or start after escape: return, store into object or global, operand of package call.
  - Escape counts for tuple, `new` or constructor result that holds iterator: `(head, itr)` lets `itr` escape.
  - Generic `isempty` starts only when `isdone` gives `missing`. `EachLine` and `Stateful` define `isdone`.
  - Other `isempty` methods that can match argument type give `possible` start.
  - Inferred result of `isdone` decides, package method included: `Missing` gives `definite` start, union with it `possible`.
  - Parameter started once without escape: no finding.
  - Multi-pass types: `AbstractArray`, `AbstractDict`, `AbstractSet`, `AbstractString`, `Tuple`, `NamedTuple`, `Pair`, `Number`, `AbstractChar`.
  - Type counts when it can hold both kinds: abstract type outside multi-pass types, or union of both kinds.
  - Concrete type and exception-table stateful type are one kind. Restart there is deliberate: `first(eachline(io))`.
  - Struct family (`Bag{T} where T`) is one kind, unless field has open parameter type (`inner::T`): iteration can pass to field.
  - Parameter inside field type (`items::Vector{T}`), or parameter bounded by such family: `iterate` body decides kind. Pair with its start is blind spot.
  - Consuming call that only specialized method serves (`minimum` of distribution): method body decides start. Pair with it is blind spot.
  - Generic method and package method for other type both serve call: start is `possible`. Base methods keep iteration contract; multi-pass types restart harmlessly.
  - Argument that admits `Iterators.Stateful` reaches generic method with it: package method that cannot take it keeps `definite`.
  - Definite when starts and escape are in method code and objects must-alias; on in default preset. May-alias gives `possible`.
  - Fix `manual`: `Iterators.peel`, thread `iterate` state, or narrow argument to multi-pass type.

### 8 Effect rules

Port rules of local effect-rules stack onto name-tier facts.

- `unused-call` (F54): discarded call that compiler proves `effect_free`, `nothrow` and terminating.
- `hidden-input` (F55): reads default RNG, or package global other package method writes.
- `impure-lambda` (F56): anonymous function passed to Base query function writes state.
- `false-effects` (F58): write and read events contradict package `@assume_effects` claim.
- `unguarded-release` (F98): effects version reads hold counts; delete syntax version in same PR.
- Release balance (`effects.md`) lands with F98: release primitive table, hold counts, `UnguardedHold` facts, fixture per primitive.

### 9 `bang-convention`

- F53 `missing`: method writes argument or global; name has no `!`. Decision flow: `effects.md`.
- F53 also reports library-function methods that write an argument without `!`: name trust depends on them.
- F86 `spurious`: `!` method writes nothing on any path; callers drop its result.
- F86 is definite only when compiler proves `effect_free` for every unit. Else name-trust none gives `possible`.
- Method added to other module's `!` function: no rename fix. Writes nothing on any path: F86 finding, fix `manual`.
- F86 exempts `sizehint!` (hint) and `!!` functions (mutate when possible, else return new value).
- F53 exempts macros (own expression they rewrite) and `iterate` writes to its state argument (loop owns state).
- F53 exempts writes into array of scratch field (`lifecycle.md`, Field arrays): rule runs at `lifecycle` stage.
- Definite write gives `definite` finding. `possible` findings stay off until quality gate passes.
- F86 passes method whose result is `nothing`, argument, or value that holds or lies below argument (`new_result` fact).
- Method added to Base IO, synchronization, RNG function or `iterate` may write (`name_writes` fact).
- Fix: rename definition and package call sites. First PR gives manual fix; rename fixer follows owner decision on tier.

### 10 Lifecycle facts

Design: `lifecycle.md`.

- `effects` gives array events per unit (`src/Effects/arrays.jl`); unit record stores them.
- `lifecycle` stage merges units into `ArrayLife` per allocation (`src/Lifecycle.jl`).
- Fixture package `test/lifecycle/LifecycleCases` covers each allocation kind, event kind, path and fill-loop form.

### 11 Lifecycle rules

`temporary-array` (F32), `unwritten-element` (F33, F34), `constant-array` (F39), `slice-copy` (F40), `broadcast-rebind` (F41). Split by rule if PR grows large. Verdicts: `lifecycle.md`, Rules.

### Phase end

- Codex adversarial review of whole phase diff. Brief holds design parts and `src/` only. Log findings in history.
- Run all phase 5 rules on corpus. Owner approves each upstream issue.
- Update `plan.md` phase 5 row and speed budget.

### Open decisions

Owner decides before PR that names decision:

- Row 9 rename fixer: fix tier. Proposal: `breaking` for public or exported name; `likely` for other names.
