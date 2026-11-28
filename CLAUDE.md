# Corset

Rewrite in progress; rewrite lives in src/.
This repo (ParadaCarleton/Corset.jl-next) is public and holds rewrite. Repo ParadaCarleton/Corset.jl holds legacy Corset only; push rewrite work to this repo alone.
Legacy code lives in lib/CorsetLegacy: idea source only; fix legacy bugs only as stopgap. Delete legacy feature once rewrite replaces it.
Design: docs/design/README.md indexes parts. Read only parts task needs before changing architecture or rules.
Edit design parts (*.md, *.toml), then run `uv run docs/design/build.py`. Never hand-edit rules-rewrite.html.
Footgun IDs are stable; never reuse removed ID. Legacy rule names live only in rules-rewrite-history.md.
When unsure, do what Rust and Clippy do.
Workspaces live in .worktrees/<name> inside repo (git-ignored); never in sibling directories.

## Rule contract

Each `Rule` is pure function of `Corset.Facts` and method table at Facts world. Analysis stages compute facts once per run. If more information is needed, add a fact to its stage.
Every finding: primary span, labeled cause spans, one-line reason, fix with tier.
Every rule: UI snapshot test with positive, negative and fix case. Manual fix has no edits: positive snapshot shows its text.

## Pull requests

Give each PR one concern.
Rule PR changes only its rule file, UI tests, registry entry and design rows.
Fix Corset code that new rule flags in own PR; merge it before rule PR.
Change to other module (`Signatures`, `StandIns`, `Inference`, `Widening`) goes in own PR, with its reason.

## Scope

Facts come from source, type annotations, loaded module and inference. Package without tests or precompile workload gets full analysis.
Only support the latest Julia release.

## Confidence

Run-time values decide answer (`y = flag ? a : b; push!(y, 1)` changes `a` or `b`): report `possible` finding, or rule of its own.
Code and types decide answer, but Corset misses it (generator threw): blind spot. Count it on coverage line only.
Details and examples: docs/design/findings.md, "Confidence and blind spots".
