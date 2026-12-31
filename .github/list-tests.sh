set -u
OUT="$PWD/out"; mkdir -p "$OUT" && cp -r . /tmp/w && cp .github/chains.jl .github/warm.jl /tmp/ && cd /tmp/w
export JULIA_DEPOT_PATH=/tmp/depot:$HOME/.julia:
FIX=$PWD/test/fixtures/invalidation
julia --startup-file=no --project=test -e "using Pkg; Pkg.instantiate()" > "$OUT/instantiate.log" 2>&1; echo "INSTANTIATE $?"
timeout 2400 julia --startup-file=no --project=test -e 'using Corset; println("LOADED ", Base.promote_op(Corset.Discovery.load, String))' > "$OUT/load.log" 2>&1; echo "LOAD $?"; grep '^LOADED' "$OUT/load.log" | cut -c1-600
timeout 900 julia --startup-file=no --code-coverage=none --project=test "$FIX/probe.jl" "$FIX/Invalidator.jl" > "$OUT/probe.log" 2>&1; echo "COUNT exit $? corset $(grep -c '^MethodInstance' "$OUT/probe.log") all $(tail -n 1 "$OUT/probe.log" | cut -c1-20)"
(timeout 900 julia --startup-file=no --project=test /tmp/chains.jl "$FIX/Invalidator.jl" > "$OUT/chains.log" 2>&1; echo "CHAINS $?") &
(timeout 900 julia --startup-file=no --threads=2 --trace-compile="$OUT/trace-plain.jl" --trace-compile-timing --project=test /tmp/warm.jl files plain > "$OUT/warm-plain.log" 2>&1; echo "WARM-EXIT $?"; grep '^WARM' "$OUT/warm-plain.log") &
wait
timeout 1500 julia --startup-file=no --threads=4 --project=test test/units.jl > "$OUT/units.log" 2>&1; echo "UNITS $?"
