# Changelog

## Unreleased

- `file-length` reports a file longer than 1500 lines. The limit was 1000.
- New comment `# corset: private` on its own line marks the next struct, function or module as private: only package code uses it. A comment above `module` covers everything inside. A `private` comment after code is an opt-out error.
- New switch for the effects engine: config key `effects = true` or flag `--effects` turns it on, and `--no-effects` turns it off. The engine is off by default for now: it runs for hours on large packages, about half of it in garbage collection. With the engine off, rules of the `effects` and `lifecycle` stages report nothing, and Corset warns when your config sets one of them by name.
- `corset baseline` keeps the entries of rules that the run does not check.
- New rule `concrete-field`: a struct field has a concrete type, such as `Float64`, `String` or `Vector{Float64}`. The struct then converts or rejects every other type there. The `breaking` fix adds a type parameter for each field that `concrete-field` or `vague-field` reports. A struct under a `# corset: private` comment passes, because only package code builds it.
- New rule `vague-field`: a struct field has an abstract type or no type, so each read of it has an unknown type. A field of type `Type` passes, because it holds a type value. The `breaking` fix adds a type parameter for each field that `concrete-field` or `vague-field` reports.
- The analysis process caps glibc malloc arenas at 2 (`MALLOC_ARENA_MAX`), unless you set the cap. This lowers peak memory on large packages.
- New flag `--timings`: prints the seconds of each stage to standard error, the load of Corset in the second process included.
- New group `restriction`: rules against idiomatic forms, off in every project kind. Turn each rule on by its level.
- New rule `ternary-statement`: a ternary whose value goes unused runs code as a statement. The fix writes an `if` statement.
- New rule `guard-result`: a guard such as `x > 0 || throw(...)` is the last value of a function, so the function returns `true`.
- New rule `push-loop`: a loop fills an empty array with one `push!` per iteration. The fix writes a comprehension.
- New rule `short-circuit-statement` (restriction): an `&&` or `||` chain runs code as a statement. The fix writes an `if` statement.
- `orphan-task`, `unused-literal` and the `lost-narrowing` fix see unused values in `if` branches, ternary branches, chain tails and `let` bodies.
- Corset loads a package to check it. The `corset` command builds a temporary environment and runs again inside it.
- The temporary environment starts from the package Manifest and adds the test dependencies. A version change is a configuration error.
- A package that throws while loading gets a `load-error` finding. Rules that read the loaded package do not run.
- Corset loads the trigger packages of each extension, so rules see the extension. An extension that throws gets a `load-error` finding.
- New rule `shadowed-base`: a method named like an exported Base function defines a new function.
- New rule `method-overwrite`: a later method definition replaces an earlier one with the same positional signature.
- New rule `untested-extension`: the test dependencies leave out a trigger package of an extension.
- New rule `operator-consistency`: `==` or `isequal` without a matching `hash`, and a method on `!=`, `>` or `>=`.
- Method sites of operators written in parentheses, as in `Base.:(==)`, get exact spans.
- New rule `invariant-parameter`: an abstract type parameter in an argument type, as in `Vector{Real}`, rejects `Vector{Float64}`. The fix writes `Vector{<:Real}`.
- New rule `closed-struct`: a public struct has no abstract supertype, so users cannot add a sibling type.
- New rule `iterator-traits`: a type with `iterate` and no `eltype` makes `collect` build `Vector{Any}`.
- New rule `missing-interface`: a struct misses a method that the `AbstractArray`, `AbstractString` or iteration interface requires.
- New rule `overspecified-type`: an argument annotation holds a concrete type, such as `Float64`, `String` or `Vector{Float64}`. `Bool` and enums pass. The fix writes the widest abstract type of the same shape, as in `AbstractVector{<:Number}`.
- New rule `method-ambiguity`: two package methods match the same call, and neither is more specific. `Test.detect_ambiguities` finds the pairs. The message names a call that matches both.
- `method-overwrite` messages show the `where` type variables of the signature.
- Corset keeps a disk cache of analyses in the Julia depot. A rerun with no change reads the cache and loads no package. `--no-cache` turns the cache off.
- New rule `never-succeeds`: inference proves that a call never returns. No method matches, a field is missing, or the callee always throws.
- The `inference` stage keeps its results per method in the disk cache. A rerun after an edit infers only the changed methods and the methods that read their code.
- A package that defines a number type, such as ChainRulesCore.jl, no longer makes Corset compile its own code again.
- New rule `piracy`: a package method extends a function of another module, and another module owns every argument type. Aqua.jl decides piracy. Extensions own the package types.
- New rule `internal-access`: code reaches a name that another module neither exports nor declares `public`, as in `Base._sub2ind`. ExplicitImports.jl finds the accesses and imports.
- New rule `implicit-import`: a bare `using X` brings names the module uses without naming them. The fix writes `using X: X, name, …`.
- New rule `misplaced-import`: an explicit import sits in a file that uses none of its names, and one other file uses them all. The fix moves the import to the top of that file.
- `corset fix` applies a fix that edits several files to all of them or to none.
- New rule `unused-import`: an explicit import binds a name that its module never uses. The fix removes the name, or the whole statement.
- New rule `type-disruption`: a literal, constant or float type conversion changes the type that a generic method returns or stores for float input. `x * 0.5` turns `Float32` input into `Float64`. A float literal close to an irrational constant gets that constant as fix. Integer input is exempt, since Julia promotes small integers to `Int` on purpose.
- New rule `intermediate-widening`: a literal makes an intermediate value use a wider type, though the result keeps the input type, as in `Float32(x * 0.5)`.
- Import rules skip a statement when a use of its names sits in a file outside the checked files, as in `corset check src/one.jl`.
- `implicit-import` labels the first use of each name in source order, and labels a string macro use such as `md"…"`; before, an import of a string macro stopped the check.
- A cause label in another file than the primary label gets its own snippet in text output.
- A `[sources]` entry in `test/Project.toml` can give `rev` alone or `subdir`.
- Text output shows paths relative to the project root.
- A precompile workload compiles the command line, so a first `corset check` starts in seconds.

## 0.5.0

Corset 0.5 is a rewrite. The rule names, opt-out comments, baseline file and Julia API of 0.4 are gone.

- Breaking: rules read the syntax tree of each file. Rules that read the loaded module or inferred types are not in this release.
- Breaking: the `corset` app has the commands `check`, `fix`, `baseline` and `explain`. Exit codes follow Cargo.
- Breaking: configuration lives in `[preferences.Corset]` with the keys `kind`, `confidence`, `fix_tier`, `levels` and `banned`. `LocalPreferences.toml` overrides it.
- Breaking: opt-out comments are `# corset: allow <rule> -- <reason>` and `# corset: allow-file <rule> -- <reason>`. Each needs a reason.
- Breaking: the baseline file is `corset-baseline.toml`. Its entries have no line numbers.
- Breaking: the license is PolyForm Noncommercial 1.0.0.
- 31 rules in four groups: `correctness`, `performance`, `composability` and `readability`. The project kind sets the level of each group.
- Fixes have tiers: `safe`, `likely`, `breaking` and `manual`. `corset fix` applies fixes up to the tier of the project.
- Output formats: text, JSON and SARIF 2.1.0.
- Corset checks scripts outside a project.
- Parse errors are findings. Rules still run on the rest of the file.
- The coverage line counts the places Corset could not analyze.

## 0.4.0

- Breaking: the rule `unwritten-undef` replaces `nan-initializer`. Rename `nan-initializer` in `[preferences.Corset.levels]`, `--allow`, `--warn`, `--deny` and `# lint:` comments. It also reports `similar(…)` and `T(undef, …)` arrays not provably written in full before any read.
