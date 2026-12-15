#!/bin/bash
# Verify committed tree as is: load with workload, self-check with `-D warnings`, test suite. No fix pass.
# Run directory is read-only: work in /tmp copy, write logs to out/.
set -u
threads=${OMP_NUM_THREADS:?}
export BOXRUN_PLAIN_JULIA=1 JULIA_LOAD_PATH="@:@stdlib" JULIA_PKG_PRECOMPILE_AUTO=0
out=$PWD/out work=/tmp/work
mkdir -p "$out" && cp -R . "$work" && cd "$work" || { echo "COPY-EXIT 1"; exit 1; }
for project in . test; do timeout 3600 julia --startup-file=no --project=$project -e 'using Pkg; Pkg.instantiate()' >> "$out/instantiate.log" 2>&1; echo "INSTANTIATE-EXIT $project $?"; done
timeout 3600 julia --startup-file=no --check-bounds=yes --project=. -e 'using Corset' > "$out/load.log" 2>&1; loaded=$?; echo "LOAD-EXIT $loaded"
grep -E -A3 'ERROR' "$out/load.log" | grep -v -E 'setenv|_KEY=' | cut -c1-250 | head -8
if [ "$loaded" != 0 ]; then
    # Workload stops at first error: skip it, then let test suite show every break.
    for project in . test; do printf '[Corset]\nprecompile_workload = false\n' > "$project/LocalPreferences.toml"; done
fi
timeout 7200 julia --startup-file=no --threads=$threads --project=. -m Corset check src -D warnings > "$out/remaining.log" 2>&1; echo "CHECK-EXIT $?"
grep -o -E '(warning|error)\[[a-z-]+\]' "$out/remaining.log" | sort | uniq -c | sort -rn | sed 's/^/REMAINING /' | head -20
timeout 5400 julia --startup-file=no --threads=$threads --check-bounds=yes --project=test test/runtests.jl > "$out/tests.log" 2>&1; echo "TESTS-EXIT $?"
grep -v -E 'setenv|_KEY=' "$out/tests.log" | grep -o -E 'no method matching [^(]*\([^)]{0,160}' | sort | uniq -c | sort -rn | sed 's/^/METHOD-ERROR /' | head -20
grep -v -E 'setenv|_KEY=' "$out/tests.log" | grep -A1 -E '^\s+Overall' | head -2
grep -v -E 'setenv|_KEY=' "$out/tests.log" | grep -o -E '(Test Failed|Error During Test) at [^ ]+' | sort | uniq -c | sed 's/^/FAILED-AT /' | head -60
echo DONE
