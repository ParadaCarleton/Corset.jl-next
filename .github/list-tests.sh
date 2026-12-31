set -u
OUT="$PWD/out"; mkdir -p "$OUT" && cp -r . /tmp/w && cp .github/chains.jl /tmp/chains.jl
git fetch --quiet --depth 1 origin main && mkdir -p /tmp/base && git archive FETCH_HEAD | tar -x -C /tmp/base; echo "MAIN $(git rev-parse FETCH_HEAD)"
FIX=/tmp/w/test/fixtures/invalidation
arm() {
    name=$1 tree=$2; cd "$tree"
    export JULIA_DEPOT_PATH=/tmp/depot-$name:$HOME/.julia:
    julia --startup-file=no --project=test -e "using Pkg; Pkg.instantiate()" > "$OUT/instantiate-$name.log" 2>&1; echo "INSTANTIATE $name $?"
    for bounds in auto yes; do
        timeout 2400 julia --startup-file=no --check-bounds=$bounds --project=test -e "using Corset" > "$OUT/load-$name-$bounds.log" 2>&1; echo "LOAD $name $bounds $?"
        timeout 900 julia --startup-file=no --code-coverage=none --check-bounds=$bounds --project=test "$FIX/probe.jl" "$FIX/Invalidator.jl" > "$OUT/probe-$name-$bounds.log" 2>&1
        echo "COUNT $name $bounds exit $? corset $(( $(grep -c '^MethodInstance' "$OUT/probe-$name-$bounds.log") )) all $(tail -n 1 "$OUT/probe-$name-$bounds.log" | cut -c1-20)"
        timeout 900 julia --startup-file=no --check-bounds=$bounds --project=test /tmp/chains.jl "$FIX/Invalidator.jl" > "$OUT/chains-$name-$bounds.log" 2>&1; echo "CHAINS $name $bounds $?"
    done
}
(arm main /tmp/base) & (arm stack /tmp/w) & wait
