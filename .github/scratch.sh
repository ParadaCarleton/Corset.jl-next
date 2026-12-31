#!/bin/bash
# One job of scratch run. `tests`, `lint`, `fix` read merged tree; `fixed-*` jobs read `fix` output in `fixed/src`.
set -u
job=$1 out=$PWD/out
mkdir -p "$out"
export JULIA_PKG_PRECOMPILE_AUTO=0
clean() { grep -v -E 'setenv|_KEY='; }
julia_run() { timeout 6600 julia --startup-file=no --threads=4 "$@"; }
for project in . test; do julia_run --project=$project -e 'using Pkg; Pkg.instantiate()' >> "$out/instantiate.log" 2>&1; echo "INSTANTIATE-EXIT $project $?"; done
[[ $job == fixed-* ]] && { [[ -d fixed/src ]] || { echo "NO FIXED TREE"; exit 1; }; rm -rf src && cp -R fixed/src src; }
suite() {
    julia_run --check-bounds=yes --project=. -e 'using Corset' > "$out/load.log" 2>&1; echo "LOAD-EXIT $?"
    grep -A3 ERROR "$out/load.log" | clean | cut -c1-250 | head -8
    julia_run --check-bounds=yes --project=test test/runtests.jl > "$out/tests.log" 2>&1; echo "TESTS-EXIT $?"
    clean < "$out/tests.log" | grep -A1 -E '^\s+Overall' | head -2
    clean < "$out/tests.log" | grep -o -E '(Test Failed|Error During Test) at [^ ]+' | sort | uniq -c | sed 's/^/FAILED-AT /' | head -60
    clean < "$out/tests.log" | grep -o -E 'no method matching [^(]*\([^)]{0,160}' | sort | uniq -c | sort -rn | sed 's/^/METHOD-ERROR /' | head -30
}
lint() {
    julia_run --project=. -m Corset check src -D warnings > "$out/check.log" 2>&1; echo "CHECK-EXIT $?"
    grep -o -E '^(warning|error)\[[a-z-]+\]' "$out/check.log" | sort | uniq -c | sort -rn | sed 's/^/FINDINGS /' | head -30
    echo "MANUAL $(grep -c '\[manual\]' "$out/check.log")"
}
fix() {
    cp -R src "$out/src.before"
    julia_run --project=. -m Corset fix src --tier breaking > "$out/fix.log" 2>&1
    echo "FIX exit $? $(grep -o 'applied [0-9]* edits' "$out/fix.log" | tail -1)"
    grep -E '^ERROR|LoadError|internal error' "$out/fix.log" | clean | cut -c1-250 | head -5
    diff -ru "$out/src.before" src > "$out/fix.diff"; echo "DIFF-LINES $(wc -l < "$out/fix.diff")"
}
snapshots() {
    cp -r test/ui /tmp/ui-before
    CORSET_BLESS=1 julia_run --check-bounds=yes --project=test test/ui.jl > "$out/ui.log" 2>&1; echo "UI-EXIT $?"
    diff -ruN /tmp/ui-before test/ui > "$out/ui.diff"; echo "UI-DIFF $(wc -l < "$out/ui.diff")"
}
invalidation() {
    cat > /tmp/trace.jl <<"TRACE_END"
using Corset: Corset
using SnoopCompileCore: @snoop_invalidations
invalidations = @snoop_invalidations include(ARGS[1])
corset(entry)::Bool = entry isa Core.MethodInstance && entry.def isa Method && Base.moduleroot(entry.def.module) === Corset
log = invalidations.logedges
# Path from invalidated root down to each first Corset instance, by depth marks.
path = Dict{Int32,Any}()
seen = Base.IdSet{Any}()
for (index, entry) in enumerate(log)
    entry isa Core.MethodInstance || continue
    depth = index < length(log) && log[index + 1] isa Int32 ? log[index + 1]::Int32 : Int32(0)
    path[depth] = entry
    corset(entry) && isdefined(entry, :cache) && !(entry in seen) && !corset(get(path, depth - Int32(1), nothing)) || continue
    push!(seen, entry)
    println("ROOT ", first(string(entry), 200))
    for level in (depth - Int32(1)):Int32(-1):Int32(0)
        haskey(path, level) && println("   ", level, " ", first(string(path[level]), 200))
    end
    println("   raw ", [first(string(item), 110) for item in log[max(1, index - 4):min(end, index + 3)]])
end
for (index, entry) in enumerate(invalidations.logmeths)
    corset(entry) && println("METH ", first(string(entry), 200), " raw ", [first(string(item), 110) for item in invalidations.logmeths[max(1, index - 2):min(end, index + 3)]])
end
println("TRACE DONE")
TRACE_END
    julia_run --project=test -e 'using Corset' > "$out/load.log" 2>&1; echo "LOAD-EXIT $?"
    julia_run --project=test /tmp/trace.jl "$PWD/test/fixtures/invalidation/Invalidator.jl" > "$out/trace.log" 2>&1; echo "TRACE-EXIT $?"
}
case $job in
    snapshots) snapshots ;;
    invalidation) invalidation ;;
    tests | fixed-tests) suite ;;
    lint | fixed-lint) lint ;;
    fix) fix; cp -R src "$out/src" ;;
    fixed-again)
        fix
        # Crash applies no edit, so empty diff alone proves nothing.
        if grep -q 'internal error' "$out/fix.log"; then echo "IDEMPOTENT unknown: pass crashed"
        elif [[ -s $out/fix.diff ]]; then echo "IDEMPOTENT no"; else echo "IDEMPOTENT yes"; fi ;;
    *) echo "unknown job $job"; exit 2 ;;
esac
echo DONE
