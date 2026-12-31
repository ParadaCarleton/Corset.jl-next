set -u
OUT="$PWD/out"; mkdir -p "$OUT"
printf "[Corset]\nprecompile_workload = false\n" | tee LocalPreferences.toml > test/LocalPreferences.toml
git fetch --quiet --depth 1 origin 029691d618027a84124c6de782d17cf8102a5b97; git show FETCH_HEAD:src/Elements.jl > /tmp/Elements.old.jl; wc -l /tmp/Elements.old.jl
julia --startup-file=no --project=test -e "using Pkg; Pkg.instantiate()" > "$OUT/instantiate.log" 2>&1; echo "INSTANTIATE $?"
run() {
    timeout 1500 julia --startup-file=no --check-bounds=yes --threads=4 --project=test -e 'using Test; include("test/elements.jl")' > "$OUT/elements-$1.log" 2>&1; echo "TESTS $1 $?"
    grep -E 'Test Failed|Error During|LoadError' -A3 "$OUT/elements-$1.log" | cut -c1-220 | head -40
}
run new
cat > /tmp/lowered.jl <<'JL'
returned(x)::Vector{Real} = (x isa AbstractFloat ? (1:0) : Real[x])
assigned(x)::Vector{Real} = (out = x isa AbstractFloat ? (1:0) : Real[x]; out)
passed(x) = tuple(Real[x], x isa AbstractFloat ? 1 : error("no float"))
early(x) = (out = Real[x]; x isa AbstractFloat && return out; length(out))
for f in (returned, assigned, passed, early)
    println("LOWERED ", f); show(stdout, MIME"text/plain"(), first(only(code_typed(f, Tuple{Int}; optimize=false)))); println()
end
JL
julia --startup-file=no /tmp/lowered.jl
cp /tmp/Elements.old.jl src/Elements.jl
run old
