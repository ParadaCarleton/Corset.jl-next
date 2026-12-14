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
timeout 7200 julia --startup-file=no --threads=$threads --project=. -m Corset check src --tier breaking > "$out/preview.log" 2>&1; echo "PREVIEW-EXIT $?"
cp -R src src.orig
timeout 7200 julia --startup-file=no --threads=$threads --project=. -m Corset fix src --tier breaking > "$out/fix-1.log" 2>&1
echo "FIX-PASS 1 exit $? $(grep -o 'applied [0-9]* edits' "$out/fix-1.log" | tail -1)"
grep -E '^ERROR|LoadError|error:|internal error' "$out/fix-1.log" | grep -v -E 'setenv|_KEY=' | cut -c1-250 | head -5
echo "MANUAL $(grep -c '\[manual\]' "$out/fix-1.log")"
grep -o -E 'fix: replace with .* after [a-z]+ [a-z]+ [a-z]+' "$out/fix-1.log" | grep -o -E 'after [a-z]+ [a-z]+ [a-z]+' | sort | uniq -c | sort -rn | sed 's/^/BLOCKER /' | head -10
cp -R src src.pass1
diff -ru src.orig src.pass1 > "$out/self-fix.diff"; echo "DIFF-LINES $(wc -l < "$out/self-fix.diff")"
cp -R src.pass1 "$out/src.pass1"
timeout 3600 julia --startup-file=no --check-bounds=yes --project=. -e 'using Corset' > "$out/load.log" 2>&1; echo "LOAD-EXIT $?"
grep -E -A3 'ERROR' "$out/load.log" | grep -v -E 'setenv|_KEY=' | cut -c1-250 | head -8
timeout 7200 julia --startup-file=no --threads=$threads --project=. -m Corset fix src --tier breaking > "$out/fix-2.log" 2>&1
echo "FIX-PASS 2 exit $? $(grep -o 'applied [0-9]* edits' "$out/fix-2.log" | tail -1)"
grep -E '^ERROR|LoadError|error:|internal error' "$out/fix-2.log" | grep -v -E 'setenv|_KEY=' | cut -c1-250 | head -5
diff -ru src.pass1 src > "$out/second-pass.diff" && echo "IDEMPOTENT yes" || echo "IDEMPOTENT no $(wc -l < "$out/second-pass.diff") lines"
timeout 7200 julia --startup-file=no --threads=$threads --project=. -m Corset check src -D warnings > "$out/remaining.log" 2>&1; echo "CHECK-EXIT $?"
grep -o -E '(warning|error)\[[a-z-]+\]' "$out/remaining.log" | sort | uniq -c | sort -rn | sed 's/^/REMAINING /' | head -20
echo DONE
