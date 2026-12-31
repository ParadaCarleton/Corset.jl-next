#!/bin/bash
# Time of one test file with flags of CI test job, on main and on this branch, one after other on same machine.
set -u
file=$1 out=$PWD/out here=$PWD
mkdir -p "$out" arms
git fetch --quiet --depth 1 origin ce406fd6a1db5644c10a2e97aefb0ab6f333fdb3
git worktree add --quiet --detach "$here/arms/main" FETCH_HEAD
git worktree add --quiet --detach "$here/arms/types" HEAD
clean() { grep -v -E 'setenv|_KEY=' | sed -E 's/\x1b\[[0-9;]*m//g'; }
cat > "$here/arms/time.jl" <<'JL'
using Test
const FILE = ARGS[1]
const OUTCOME = @timed try
    include(FILE); "pass"
catch problem
    showerror(stderr, problem); "fail"
end
println("TIME ", OUTCOME.value, " total ", round(OUTCOME.time; digits=1), " compile ", round(OUTCOME.compile_time; digits=1),
    " recompile ", round(OUTCOME.recompile_time; digits=1), " bytes ", OUTCOME.bytes)
JL
for arm in main types; do
    cd "$here/arms/$arm"
    julia --startup-file=no --project=test -e 'using Pkg; Pkg.instantiate()' > "$out/instantiate-$arm.log" 2>&1; echo "INSTANTIATE $arm $?"
    flags=(--startup-file=no --threads=2 --check-bounds=yes "--code-coverage=@$PWD/src" --project=test)
    julia "${flags[@]}" -e 'using Corset' > "$out/load-$arm.log" 2>&1; echo "LOAD $arm $?"
done
for arm in main types; do
    cd "$here/arms/$arm"
    timeout 2700 julia "${flags[@]/$here\/arms\/types/$here/arms/$arm}" --trace-compile="$out/trace-$arm.jl" --trace-compile-timing \
        "$here/arms/time.jl" "$PWD/test/$file.jl" > "$out/$file-$arm.log" 2>&1
    echo "EXIT $arm $?"
    clean < "$out/$file-$arm.log" | grep '^TIME' | sed "s/^/$arm /"
    echo "METHODS $arm $(grep -c precompile "$out/trace-$arm.jl")"
    clean < "$out/$file-$arm.log" | grep -A14 -E 'Test Failed at|Error During Test at' | cut -c1-260 | head -60
done
echo DONE
