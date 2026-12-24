set -u
mkdir -p out && cp -r . /tmp/w && cd /tmp/w
cat > /tmp/reasons.jl <<"PROBE_END"
using Corset
using Corset: Engine, Facts, Package, Discovery
using Moshi.Match: @match
const AE = Corset.Rules.AbstractElement

short(type) = first(replace(string(type), "Corset." => "", "JuliaSyntax." => "", "Facts." => ""), 150)
kind(contents) = @match contents begin
    Facts.Contents.Untyped(type) => "untyped" => type
    Facts.Contents.Empty() => "empty" => nothing
    Facts.Contents.Filled(type) => "filled" => type
    Facts.Contents.Promoting() => "promoting" => nothing
    Facts.Contents.Overloaded() => "overloaded" => nothing
end

const Fills = Facts.Fills
function refused(scope, file, node, facts, indexes)
    all(AE.filled_by_writes, facts) || return "units"
    found = AE.filling(node)
    isnothing(found) && return "loop is not first use"
    fill = Fills.fill_of(file, found.loop, found.target, indexes[file.path].bound)
    isnothing(fill) && return "loop does other work"
    fill.stepwise || return "push-loop reports it"
    captured = setdiff(Fills.names_in(fill.nodes), fill.bound)
    Fills.captures_per_value(found.loop, captured, indexes[file.path].bound) && return "captures per value"
    danger = Fills.hazard(file, indexes[file.path], found.target, found.loop, captured)
    isnothing(danger) || return "hazard:" * danger
    return "text"
end
function main()
    root = pkgdir(Corset)
    own = Discovery.discover(root; environment=joinpath(root, "Project.toml"))
    package = Package.package_facts(Package.module_tree(Corset), own.files)
    println("package facts done"); flush(stdout)
    inference = first(Engine.stage_facts(root, package, own.files, true, false, false, nothing, nothing, nothing, nothing))
    println("inference done: ", length(inference.element_values), " element facts"); flush(stdout)
    scopes, constructions = AE.definition_scopes(package), AE.Construction[]
    AE.bind_locals!(scopes, own.files)
    for file in own.files, k in ("ref", "call", AE.TYPED_LITERALS...), node in Facts.forms(file, k)
        owner = AE.enclosing_definition(scopes, node)
        isnothing(owner) && continue
        owner.child === first(Facts.children_of(owner.definition)) && continue
        scope = scopes[owner.definition]
        elements = AE.vague_elements(scope, file, node, package.world)
        isempty(elements) && continue
        start = Facts.line_start(file, Facts.span(file, node).first_byte)
        push!(constructions, (file=file, node=node, line=Facts.Span(file.path, start, start, Facts.Precision.line), scope=scope, elements=elements))
    end
    lines, by_span = AE.line_counts(constructions), AE.facts_by_span(inference)
    paths = Set(f.span.file for f in inference.element_values if !isnothing(AE.written_type(f)))
    bound = Fills.bound_names(own.files)
    indexes = Dict(f.path => Fills.FileIndex(Fills.binding_positions(f), Fills.deferred_names(f), Fills.declared_globals(f), bound) for f in own.files if f.path in paths)
    for (; file, node, line, scope, elements) in constructions
        here = Facts.span(file, node)
        matched = AE.construction_facts(here, line, AE.declared_head(scope, file, node), by_span, lines[line] == 1)
        row = count(==('\n'), file.text[1:prevind(file.text, here.first_byte + 1) - 1]) + 1
        text = first(replace(Facts.source(file, node), r"\s+" => " "), 60)
        fix = AE.construction_fix(scope, file, node, matched, indexes, package.world)
        held = !isempty(matched) && all(f -> !isnothing(AE.written_type(f)), matched)
        println("FIX\t", relpath(file.path, root), ":", row, "\t", text, "\t", fix.tier, "\t", first(fix.text, 40), "\t", fix.tier == Facts.Tier.manual && held ? refused(scope, file, node, matched, indexes) : "")
        if isempty(matched)
            println("SITE\t", relpath(file.path, root), ":", row, "\t", text, "\tnofact"); continue
        end
        for fact in matched
            label, type = kind(fact.contents)
            fine = AE.typed_by_values(fact)
            settled = type isa DataType && all(Facts.settled, type.parameters[1:Facts.HELD[type.name]])
            blocked = type isa Type ? count(target -> !(type <: target), fact.converted) : 0
            println("SITE\t", relpath(file.path, root), ":", row, "\t", text, "\t", label, "\tfits=", fine, "\tsettled=", settled, "\tconvert_blocks=", blocked, "\tchosen=", fact.chosen, "\tescapes=", fact.escapes,
                "\twritten=", join(unique!(map(short, fact.written)), " ; "), "\tuntyped=", isnothing(type) ? "" : short(type), "\tconverted=", join(unique!(map(short, fact.converted)), " ; "))
        end
    end
    println("REASONS DONE")
end
Base.invokelatest(main)
PROBE_END
printf "[Corset]\nprecompile_workload = false\n" > LocalPreferences.toml
export BOXRUN_PLAIN_JULIA=1
export JULIA_DEPOT_PATH=/tmp/depot:$HOME/.julia:
julia --project=. -e "using Pkg; Pkg.instantiate(); using Corset" > "$OLDPWD/out/instantiate.log" 2>&1
echo "INSTANTIATE $?"
timeout 2400 julia --threads=${OMP_NUM_THREADS:-8} --project=. /tmp/reasons.jl > "$OLDPWD/out/reasons.log" 2>&1
echo "REASONS-EXIT $?"
tail -3 "$OLDPWD/out/reasons.log" | cut -c1-300
