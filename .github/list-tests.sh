set -u
OUT="$PWD/out"; mkdir -p "$OUT" && cp -r . /tmp/w && cp .github/warm.jl /tmp/warm.jl
git fetch --quiet --depth 1 origin main && mkdir -p /tmp/base && git archive FETCH_HEAD | tar -x -C /tmp/base; echo "MAIN $(git rev-parse FETCH_HEAD)"
arm() {
    name=$1 tree=$2; cd "$tree"
    export JULIA_DEPOT_PATH=/tmp/depot-$name:$HOME/.julia:
    julia --startup-file=no --project=test -e "using Pkg; Pkg.instantiate()" > "$OUT/instantiate-$name.log" 2>&1; echo "INSTANTIATE $name $?"
    timeout 1800 julia --startup-file=no --project=test -e "using Corset" > "$OUT/load-$name.log" 2>&1; echo "LOAD $name $?"
    for mode in plain invalidated; do
        timeout 900 julia --startup-file=no --threads=2 --trace-compile="$OUT/trace-$name-$mode.jl" --trace-compile-timing --project=test /tmp/warm.jl $name $mode > "$OUT/warm-$name-$mode.log" 2>&1; echo "EXIT $name $mode $?"
    done
}
(arm main /tmp/base) & (arm stack /tmp/w) & wait
wc -l "$OUT"/trace-*.jl
