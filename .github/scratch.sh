#!/bin/bash
# cli tests with CI flags.
# Run directory is read-only: work in /tmp copy, write logs and blessed snapshots to out/.
set -u
threads=${OMP_NUM_THREADS:?}
export BOXRUN_PLAIN_JULIA=1 JULIA_LOAD_PATH="@:@stdlib" JULIA_PKG_PRECOMPILE_AUTO=0
out=$PWD/out work=/tmp/work
mkdir -p "$out" && cp -R . "$work" && cd "$work" || { echo "COPY-EXIT 1"; exit 1; }
for project in . test; do timeout 3600 julia --startup-file=no --project=$project -e 'using Pkg; Pkg.instantiate()' >> "$out/instantiate.log" 2>&1; echo "INSTANTIATE-EXIT $project $?"; done
timeout 3600 julia --startup-file=no --check-bounds=yes --project=test -e 'using Corset' > "$out/load.log" 2>&1; echo "LOAD-EXIT $?"
grep -E 'ERROR' "$out/load.log" | head -5
timeout 3600 julia --startup-file=no --threads=$threads --check-bounds=yes --project=test test/runtests.jl cli.jl > "$out/tests.log" 2>&1; echo "TESTS-EXIT $?"
exit 0
