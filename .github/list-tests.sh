set -u
OUT="$PWD/out"; mkdir -p "$OUT" && cp -r . /tmp/w && cd /tmp/w
printf "[Corset]\nprecompile_workload = false\n" | tee LocalPreferences.toml > test/LocalPreferences.toml
export BOXRUN_PLAIN_JULIA=1
export JULIA_DEPOT_PATH=/tmp/depot:$HOME/.julia:
julia --project=test -e "using Pkg; Pkg.instantiate()" > "$OUT/instantiate.log" 2>&1
echo "INSTANTIATE $?"
julia --check-bounds=yes --project=test -e "using Corset" > "$OUT/load.log" 2>&1; echo "LOAD $?"
threads=$(( (${OMP_NUM_THREADS:-8} + 1) / 2 ))
cp -r test/ui /tmp/ui-before
run() { name=$1; shift; timeout 1500 env "$@" julia --check-bounds=yes --threads=$threads --project=test test/$name.jl > "$OUT/$name.log" 2>&1; echo "TESTS-EXIT $name $?"; }
run ui CORSET_BLESS=1 & run elements X=1 & run fills X=1 & run registry X=1 & run own_code X=1 &
wait
diff -ruN /tmp/ui-before test/ui > "$OUT/ui.diff"; echo "UI-DIFF $(wc -l < "$OUT/ui.diff")"
mkdir -p "$OUT/bless"; (cd test/ui && cp abstract-element/positive.out abstract-element/positive.fixed.jl "$OUT/bless/")
for name in ui elements fills registry own_code; do
    grep -A8 -E "Test Failed|Error During" "$OUT/$name.log" | cut -c1-500 | head -40
    grep -E "Test Summary|\|" "$OUT/$name.log" | tail -4 | cut -c1-200
done
