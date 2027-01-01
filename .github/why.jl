# Typed code of units whose constructor calls show no concrete type, as Corset infers it.
using Corset
using Corset: Engine, Facts, Package, Discovery
const CC = Core.Compiler
short(x, n) = first(replace(string(x), "Corset." => "", "JuliaSyntax." => "", "Facts." => "", "StandIns." => ""), n)
function main()
    root = pkgdir(Corset)
    own = Discovery.discover(root; environment=joinpath(root, "Project.toml"))
    package = Package.package_facts(Package.module_tree(Corset), own.files)
    _, _, units, _ = Corset.Inference.infer_package(package, own.files, nothing, nothing)
    wanted = (("HardArrays.jl", :constructions), ("HardArrays.jl", :changes!), ("Widening.jl", :changes!), ("overspecified_type.jl", :planned_edits), ("overspecified_type.jl", :add_slot!), ("Inference.jl", :disruptions), ("waves.jl", :journaled_infer!))
    for unit in units.typed
        (basename(unit.site.file.path), unit.site.method.name) in wanted || continue
        println("== ", unit.site.method.name, " ", short(unit.signature, 900))
        types = unit.code.ssavaluetypes
        for (index, statement) in enumerate(unit.code.code)
            println("  ", index, " ", short(statement, 140), " :: ", short(CC.widenconst(types[index]), 260))
        end
    end
    println("WHY DONE")
end
Base.invokelatest(main)
