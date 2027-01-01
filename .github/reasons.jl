# Reason for each `abstract-element` finding of Corset that stays manual.
using Corset
using Corset: Engine, Facts, Package, Discovery
const AE = Corset.Rules.AbstractElement
short(type) = first(replace(string(type), "Corset." => "", "JuliaSyntax." => "", "Facts." => ""), 260)
function reason(scope, file, elements, facts, plains, places)
    edits, types = Facts.Edit{String}[], Type[]
    for element in elements
        type = AE.plain_element!(edits, scope, file, element, plains)
        if isnothing(type) || !Facts.settled(type)
            raw = AE.scoped_type(scope, file, element)
            name = raw isa Type ? Base.unwrap_unionall(raw) : nothing
            name isa DataType || return "element is not one name"
            haskey(plains.types, name.name) || return "no plain type"
            plain = Facts.plain_name!(plains, name.name)
            isnothing(plain) && return "no constant"
            return "no path to constant"
        end
        push!(types, type)
    end
    isempty(facts) && return "no facts"
    allequal(fact.declared for fact in facts) || return "facts differ"
    declared = first(facts).declared
    container = AE.plain_container(declared, types)
    isnothing(container) && return "container"
    for fact in facts
        AE.holds_plain(fact, container) || return "values: written " * join(unique!(map(short, fact.written)), " ; ") * " contents " * first(string(fact.contents), 200) * " converted " * join(unique!(map(short, fact.converted)), " ; ")
    end
    AE.keeps_plain!(Facts.Edit{String}[], scope, file, facts, declared, container, plains) || return "converted " * join(unique!([short(target) for fact in facts for target in fact.converted]), " ; ")
    taken = [place for place in places if declared <: place && !(container <: place)]
    isempty(taken) || return "place " * short(first(taken))
    annotation = AE.annotation_edits(scope, file, facts, fill(container, length(facts)), true)
    return annotation isa AE.Rewrite.Type && Corset.Facts.isa_variant(annotation, AE.Rewrite.Refused) ?
        "annotation " * join((isnothing(f.result) ? "-" : short(something(f.result).type) * " returned " * join(map(short, something(f.result).returned), " ; ") for f in facts), " | ") : "fixed"
end
function main()
    root = pkgdir(Corset)
    own = Discovery.discover(root; environment=joinpath(root, "Project.toml"))
    package = Package.package_facts(Package.module_tree(Corset), own.files)
    inference = first(Engine.stage_facts(root, package, own.files, true, false, false, nothing, nothing, nothing, nothing))
    println("inference done"); flush(stdout)
    for type in inference.plain_types
        println("PLAIN\t", Base.unwrap_unionall(type).name.name, "\t", short(type))
    end
    solved = Set(Base.unwrap_unionall(type).name for type in inference.plain_types)
    for site in package.structs
        if site.type isa UnionAll && !(Base.unwrap_unionall(site.type).name in solved)
            println("UNSOLVED\t", short(site.type))
        end
    end
    plains = Facts.plain_names(package, own.files, inference.plain_types)
    places = AE.struct_places(package, plains)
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
    for (; file, node, line, scope, elements) in constructions
        here = Facts.span(file, node)
        matched = AE.construction_facts(here, line, AE.declared_head(scope, file, node), by_span, lines[line] == 1)
        row = count(==('\n'), file.text[1:prevind(file.text, here.first_byte)]) + 1
        println("SITE\t", relpath(file.path, root), ":", row, "\t", first(replace(Facts.source(file, node), r"\s+" => " "), 70), "\t", reason(scope, file, elements, matched, plains, places))
    end
    println("REASONS DONE")
end
Base.invokelatest(main)
