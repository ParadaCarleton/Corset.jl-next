#!/bin/bash
# Corset self-fix in place: pass 1 runs original Corset; pass 2 runs fixed Corset and must change nothing.
# Fixer cannot analyze copy: copy has same UUID, so analysis environment rejects it.
# Run directory is read-only: work in /tmp copy, write logs and diffs to out/.
set -u
threads=${OMP_NUM_THREADS:?}
export BOXRUN_PLAIN_JULIA=1 JULIA_LOAD_PATH="@:@stdlib" JULIA_PKG_PRECOMPILE_AUTO=0
out=$PWD/out work=/tmp/work
mkdir -p "$out" && cp -R . "$work" && cd "$work" || { echo "COPY-EXIT 1"; exit 1; }
for project in . test; do timeout 3600 julia --startup-file=no --project=$project -e 'using Pkg; Pkg.instantiate()' >> "$out/instantiate.log" 2>&1; echo "INSTANTIATE-EXIT $project $?"; done
timeout 7200 julia --startup-file=no --threads=$threads --project=. -m Corset check src > "$out/preview.log" 2>&1; echo "PREVIEW-EXIT $?"
timeout 7200 julia --startup-file=no --threads=$threads --project=. -m Corset check src --format json --output "$out/preview.json" > "$out/preview-json.log" 2>&1; echo "PREVIEW-JSON-EXIT $?"
cp -R src src.orig
timeout 7200 julia --startup-file=no --threads=$threads --project=. -m Corset fix src --tier breaking > "$out/fix-1.log" 2>&1
echo "FIX-PASS 1 exit $? $(grep -o 'applied [0-9]* edits' "$out/fix-1.log" | tail -1)"
grep -E '^ERROR|LoadError|error:|internal error' "$out/fix-1.log" | grep -v -E 'setenv|_KEY=' | cut -c1-250 | head -5
echo "MANUAL $(grep -c '\[manual\]' "$out/fix-1.log")"
grep -o -E 'fix: replace with .* after [a-z]+ [a-z]+ [a-z]+' "$out/fix-1.log" | grep -o -E 'after [a-z]+ [a-z]+ [a-z]+' | sort | uniq -c | sort -rn | sed 's/^/BLOCKER /' | head -10
cp -R src src.pass1
diff -ru src.orig src.pass1 > "$out/self-fix.diff"; echo "DIFF-LINES $(wc -l < "$out/self-fix.diff")"
cp -R src.pass1 "$out/src.pass1"
cp -R src.orig "$out/src.orig"
timeout 7200 julia --startup-file=no --threads=$threads --project=. -m Corset check src --format json --output "$out/fixed.json" > "$out/fixed-json.log" 2>&1; echo "FIXED-JSON-EXIT $?"
python3 .github/coverage_diff.py "$out/preview.json" src.orig "$out/fixed.json" src.pass1 > "$out/coverage-diff.txt"; head -40 "$out/coverage-diff.txt" | sed "s/^/COVERAGE /"
python3 .github/log_converters.py src
export CONVERTER_LOG=$out/converters.log
timeout 3600 julia --startup-file=no --check-bounds=yes --project=. -e 'using Corset' > "$out/load.log" 2>&1; loaded=$?; echo "LOAD-EXIT $loaded"
grep -E -A3 'ERROR' "$out/load.log" | grep -v -E 'setenv|_KEY=' | cut -c1-250 | head -8
if [ "$loaded" != 0 ]; then
    # Workload stops at first error: skip it, then let test suite show every break of fixed code.
    for project in . test; do printf '[Corset]\nprecompile_workload = false\n' > "$project/LocalPreferences.toml"; done
    timeout 3600 julia --startup-file=no --check-bounds=yes --project=. -e 'using Corset' > "$out/load-bare.log" 2>&1; echo "LOAD-BARE-EXIT $?"
    grep -E -A3 'ERROR' "$out/load-bare.log" | grep -v -E 'setenv|_KEY=' | cut -c1-250 | head -8
fi
# Fixed code runs test suite whether or not workload loads.
timeout 5400 julia --startup-file=no --threads=$threads --check-bounds=yes --project=test test/runtests.jl > "$out/fixed-tests.log" 2>&1; echo "FIXED-TESTS-EXIT $?"
grep -v -E 'setenv|_KEY=' "$out/fixed-tests.log" | grep -o -E 'no method matching [^(]*\([^)]{0,160}' | sort | uniq -c | sort -rn | sed 's/^/METHOD-ERROR /' | head -40
grep -v -E 'setenv|_KEY=' "$out/fixed-tests.log" | grep -A1 -E '^\s+Overall' | head -2
grep -v -E 'setenv|_KEY=' "$out/fixed-tests.log" | grep -o -E '(Test Failed|Error During Test) at [^ ]+' | sort | uniq -c | sed 's/^/FAILED-AT /' | head -60
rm -f LocalPreferences.toml test/LocalPreferences.toml
unset CONVERTER_LOG
touch "$out/converters.log"
echo "CONVERTER-CALLS $(wc -l < "$out/converters.log")"
sed -E 's/ AT .*//' "$out/converters.log" | sort | uniq -c | sort -rn | cut -c1-300 | sed 's/^/CONVERTED /' | head -60
# Pass 2 runs on probe converters; restore plain fixed tree first.
rm -rf src && cp -R src.pass1 src
timeout 7200 julia --startup-file=no --threads=$threads --project=. -m Corset fix src --tier breaking > "$out/fix-2.log" 2>&1
echo "FIX-PASS 2 exit $? $(grep -o 'applied [0-9]* edits' "$out/fix-2.log" | tail -1)"
grep -E '^ERROR|LoadError|error:|internal error' "$out/fix-2.log" | grep -v -E 'setenv|_KEY=' | cut -c1-250 | head -5
diff -ru src.pass1 src > "$out/second-pass.diff" && echo "IDEMPOTENT yes" || echo "IDEMPOTENT no $(wc -l < "$out/second-pass.diff") lines"
# Crash in pass 2 applies no edit, so empty diff proves nothing.
grep -q 'internal error' "$out/fix-2.log" && echo "IDEMPOTENT unknown: pass 2 crashed"
timeout 7200 julia --startup-file=no --threads=$threads --project=. -m Corset check src -D warnings > "$out/remaining.log" 2>&1; echo "CHECK-EXIT $?"
grep -o -E '(warning|error)\[[a-z-]+\]' "$out/remaining.log" | sort | uniq -c | sort -rn | sed 's/^/REMAINING /' | head -20
echo DONE
