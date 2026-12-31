set -u
OUT="$PWD/out"; mkdir -p "$OUT" && cp -r . /tmp/w && cd /tmp/w
printf "[Corset]\nprecompile_workload = false\n" | tee LocalPreferences.toml > test/LocalPreferences.toml
export BOXRUN_PLAIN_JULIA=1
export JULIA_DEPOT_PATH=/tmp/depot:$HOME/.julia:
FIX=$PWD/test/fixtures/invalidation
julia --project=test -e "using Pkg; Pkg.instantiate()" > "$OUT/instantiate.log" 2>&1; echo "INSTANTIATE $?"
julia --project=test -e "using Corset" > "$OUT/load.log" 2>&1; echo "LOAD $?"
timeout 1200 julia --startup-file=no --project=test .github/chains.jl "$FIX/Invalidator.jl" > "$OUT/chains.log" 2>&1; echo "CHAINS-EXIT $?"
timeout 1200 julia --code-coverage=none --startup-file=no --project=test "$FIX/probe.jl" "$FIX/Invalidator.jl" > "$OUT/probe.log" 2>&1; echo "PROBE-EXIT $?"
cp -r test/ui /tmp/ui-before
CORSET_BLESS=1 timeout 1800 julia --check-bounds=yes --threads=4 --project=test test/ui.jl > "$OUT/ui.log" 2>&1; echo "UI-EXIT $?"
diff -ruN /tmp/ui-before test/ui > "$OUT/ui.diff"; echo "UI-DIFF $(wc -l < "$OUT/ui.diff")"
