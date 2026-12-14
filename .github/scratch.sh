#!/bin/bash
# overspecified-type: bless UI snapshots, then UI, registry, units, perf and invalidation tests with CI flags.
# Run directory is read-only: work in /tmp copy, write logs and blessed snapshots to out/.
set -u
threads=${OMP_NUM_THREADS:?}
export BOXRUN_PLAIN_JULIA=1 JULIA_LOAD_PATH="@:@stdlib" JULIA_PKG_PRECOMPILE_AUTO=0
out=$PWD/out work=/tmp/work
mkdir -p "$out" && cp -R . "$work" && cd "$work" || { echo "COPY-EXIT 1"; exit 1; }
for project in . test; do timeout 3600 julia --startup-file=no --project=$project -e 'using Pkg; Pkg.instantiate()' >> "$out/instantiate.log" 2>&1; echo "INSTANTIATE-EXIT $project $?"; done
timeout 3600 julia --startup-file=no --check-bounds=yes --project=test -e 'using Corset' > "$out/load.log" 2>&1; echo "LOAD-EXIT $?"
grep -E 'ERROR' "$out/load.log" | head -5
timeout 1800 julia --startup-file=no --project=test test/fixtures/invalidation/probe.jl "$PWD/test/fixtures/invalidation/Invalidator.jl" > "$out/probe.txt" 2>&1; echo "PROBE-EXIT $? $(wc -l < "$out/probe.txt")"
CORSET_BLESS=1 timeout 3600 julia --startup-file=no --threads=$threads --check-bounds=yes --project=test test/runtests.jl ui.jl > "$out/bless.log" 2>&1; echo "BLESS-EXIT $?"
mkdir -p "$out/blessed" && cp -R test/ui/overspecified-type "$out/blessed/"
git status --porcelain test/ui > "$out/blessed.txt" 2>&1; echo "BLESSED-FILES $(wc -l < "$out/blessed.txt")"
timeout 3600 julia --startup-file=no --threads=$threads --check-bounds=yes --project=test test/runtests.jl ui.jl registry.jl units.jl perf.jl invalidation.jl > "$out/tests.log" 2>&1; echo "TESTS-EXIT $?"
grep -E -A1 'Overall' "$out/tests.log" | head -3
grep -E -A12 'Test Failed|Error During' "$out/tests.log" | grep -v -E 'setenv|_KEY=' | cut -c1-250 | head -60
echo DONE
