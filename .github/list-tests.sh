set -u
OUT="$PWD/out"; mkdir -p "$OUT" && cp -r . /tmp/w && cd /tmp/w
export BOXRUN_PLAIN_JULIA=1
export JULIA_DEPOT_PATH=/tmp/depot:$HOME/.julia:
FIX=$PWD/test/fixtures/invalidation
julia --project=test -e "using Pkg; Pkg.instantiate()" > "$OUT/instantiate.log" 2>&1; echo "INSTANTIATE $?"
# Workload stays on: it compiles native Corset instances that fixture can invalidate.
timeout 1800 julia --project=test -e "using Corset" > "$OUT/load.log" 2>&1; echo "LOAD $?"
timeout 900 julia --code-coverage=none --startup-file=no --project=test "$FIX/probe.jl" "$FIX/Invalidator.jl" > "$OUT/probe.log" 2>&1; echo "PROBE-EXIT $?"
timeout 900 julia --startup-file=no --project=test .github/chains.jl "$FIX/Invalidator.jl" > "$OUT/chains.log" 2>&1; echo "CHAINS-EXIT $?"
