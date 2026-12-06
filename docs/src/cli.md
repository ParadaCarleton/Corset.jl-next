# CLI

```bash
corset <command> [path] [options]
```

`path` is a file or a directory. The default is `.`. Corset finds the project at or above `path`.

Some rules read the loaded package. For these rules, `corset` builds a temporary environment and runs again inside it.
The guide section "Load errors" describes this environment.

## Commands

| Command | Action |
| --- | --- |
| `check` | Report findings. |
| `fix` | Apply fixes up to the fix tier, then report the findings that remain. |
| `baseline` | Write the current findings to `corset-baseline.toml`. |
| `explain <rule>` | Print the documentation of a rule. |
| `skill` | Install or update the Claude Code skill of Corset. |

`explain` also knows the checks that are always on: `opt-out`, `parse-error`, `load-error` and `baseline`.

## Options

`check`, `fix` and `baseline` take these options:

| Option | Values | Default |
| --- | --- | --- |
| `--format` | `text`, `json`, `sarif` | `text` |
| `--confidence` | `definite`, `possible` | from the configuration |
| `--kind` | `library`, `application`, `script` | from the configuration |
| `--no-cache` | (flag) | cache on |
| `--timings` | (flag) | off |
| `--effects`, `--no-effects` | (flag) | from the configuration, else off |

`fix` also takes `--tier` with `safe`, `likely` or `breaking`. The default comes from the configuration.

`check` also takes `--output FILE`. It writes the report to `FILE` in place of standard output.
Text that the package prints as it loads stays on standard output.
A `FILE` that is an analyzed source file, also through a link, stops the run with exit code `2`.

`check` also takes `--syntax-only`. It runs only the rules that read syntax, so the package does not load. Fixes that need a loaded package stay out. Use it for a quick check before a push.
A baseline entry of a rule that the run leaves at `allow` is not stale, and `corset baseline` keeps it.

`--timings` prints the seconds of each stage to standard error when the stage ends: wall time, task time, compile time and garbage collection time. Task time is how long the Corset tasks of the stage held a thread, blocking calls included and garbage collection threads excluded. Task time over wall time gives the threads the stage held. `Corset.check(path; timings = true)` prints task time only on a task created while task metrics were on: start Julia with `--task-metrics=yes`, or call `Base.Experimental.task_metrics(true)` and run the check on a new task.
The `effects` stage also prints its steps before its own line: name tier, bodies, reach, solve and verdicts.
The first process prints the environment build and the cache lookup.
The second Julia process then prints the time to load Corset and its stages.
The last line is the whole second process.
A cache hit prints the cache lookup only. Use `--no-cache` to time every stage.

## Cache

Corset stores each analysis in its scratch space in the Julia depot.
A later run with the same inputs prints the stored findings. It loads no package and starts no second Julia process.
A copy of the project in another directory has the same inputs, so it uses the stored analysis too.
The inputs are:

- the Julia version and its cache flags, such as `--check-bounds`
- the Corset source
- the options and level flags
- the environment, with its Manifest and preferences
- every file of the project and of its path dependencies

Hidden files and directories do not count.
The first run on a path prints a note. `--no-cache` analyzes again and reads or writes no cache.
CI that saves the Julia depot between runs keeps the cache.
The cache keeps the newest entries up to 512 MiB.

## Level flags

Level flags work as in rustc. Each flag takes a group or a rule name:

| Flag | Level |
| --- | --- |
| `-A`, `--allow` | `allow` |
| `-W`, `--warn` | `warn` |
| `-D`, `--deny` | `deny` |

Corset applies the flags in order, after the configuration. `-D warnings` makes warnings fail the run.

```bash
corset check src -A readability -W nan-compare -D warnings
```

## Output formats

- `text`: one block per finding, then a summary line and the [coverage line](guide.md#Coverage-line).
- `json`: Corset JSON, with a `version` key.
- `sarif`: SARIF 2.1.0, for code-scanning tools.

Columns count code points. Byte offsets are exact.

## Exit codes

Exit codes follow Cargo:

| Code | Meaning |
| --- | --- |
| `0` | No finding fails the run. |
| `1` | At least one finding fails the run. |
| `2` | The command line or the configuration has an error. |
| `101` | Corset has an internal error. |
