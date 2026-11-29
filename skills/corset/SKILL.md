---
name: corset
description: Run Corset, the Julia code-quality checker, on a project; read its findings, apply its fixes and fix the code. Use when a Julia project has a Corset config or baseline, when CI fails on `corset check`, or when asked to lint or clean up Julia code.
---

<!-- Corset install writes this file and replaces it on update. Edit skills/corset/SKILL.md in the Corset repository. -->

# Corset

Corset checks Julia code with the compiler's answers (inferred types, closures, globals, effects) and with syntax rules.

## Run

- Run `corset check` in the project root. Run `corset --help` and `corset check --help` for commands and options.
- Run `corset explain RULE` for the documentation and fix of a rule.
- Without the `corset` app, run `julia -m Corset check` in an environment that has Corset.
- The first run of a path is slow. Later runs with the same inputs print the cached analysis.
- Read `docs/src/guide.md` of the Corset repository for kinds, levels, opt-outs, baseline, tiers and confidence. Do not copy it into notes.

## Read a finding

- A finding names a rule, a level, the code and a reason. Its fix line gives the fix and its tier.
- Fix the code so the rule holds. Do not change the code to dodge the rule's check.
- The coverage line counts blind spots: places Corset could not analyze. Corset can miss findings there.

## Fix

- `corset fix` applies fixes up to the fix tier of the project, then reports the findings that remain.
- Review every diff. Run the project tests after each fix.
- A `likely` or `breaking` fix can change what callers see. Pass `--tier safe` when the project tier is higher than you can review.
- A `manual` fix needs a human choice. Corset shows its text and never applies it.

## Opt-outs and baseline

- Syntax: `# corset: allow RULE, RULE -- reason`. After code it covers that line; on its own line it covers the next statement.
- Wrap several statements in one statement (a `begin` block or one expression) to cover them with one opt-out.
- `# corset: allow-file RULE -- reason` before the first code covers the file.
- An own-line opt-out between a docstring and its definition detaches the docstring. Put it above the docstring.
- Corset reads no old `# lint: RULE` opt-out: its findings still report. Corset reports each one as opt-out problem `legacy`, with the new form as fix.
- An opt-out, a baseline entry, a lowered level and a converted `# lint:` comment each need human approval. Ask the user first.
- `corset baseline` rewrites `corset-baseline.toml` from the current findings. Run it only to remove stale entries.
- If a rule seems wrong, stop and ask the user. Give the rule name, the site and your reason.

## Do not

- Never game a rule. Example: `similar(Vector{T}, n)` replaces `Vector{T}(undef, n)` and keeps its defect. Use `similar(x, T, n)` with an array `x` whose storage the result must follow.
- Never run `corset baseline` after new findings: it adds them to the baseline.
- Never delete a test or loosen a type annotation to silence a finding.
- Never rewrite findings in files you did not touch, unless asked.
