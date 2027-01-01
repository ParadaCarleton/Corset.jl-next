# Types of `ElementValues` that units give after struct fix, with statement and unit of each.
using Corset
using Corset: Engine, Facts, Package, Discovery
short(x, n) = first(replace(string(x), "Corset." => "", "JuliaSyntax." => "", "Facts." => "", "StandIns." => ""), n)
module Small
struct Answer{V<:AbstractVector}
    values::V
end
struct Reply{A<:Union{Nothing,Answer},V}
    answer::A
    rest::V
end
reply(answer::Union{Nothing,Answer}, rest::Vector{Int}) = Reply(answer, rest)
end
function main()
    code = first(only(code_typed(Small.reply, (Union{Nothing,Small.Answer}, Vector{Int}); optimize=false)))
    println("SMALL ", code.ssavaluetypes)
    root = pkgdir(Corset)
    own = Discovery.discover(root; environment=joinpath(root, "Project.toml"))
    package = Package.package_facts(Package.module_tree(Corset), own.files)
    inference, _, units, _ = Corset.Inference.infer_package(package, own.files, nothing, nothing)
    for unit in units.typed, (index, statement) in enumerate(unit.code.code)
        type = Core.Compiler.widenconst(unit.code.ssavaluetypes[index])
        text = string(type)
        (occursin("ElementValues", text) || occursin("ResultAnnotation", text)) && Meta.isexpr(statement, (:call, :(=), :new)) || continue
        println("USE ", basename(unit.site.file.path), ":", unit.site.method.name, " ", index, " ", short(statement, 90), " :: ", short(type, 330))
    end
    for type in inference.plain_types
        nameof(type) in (:ElementValues, :ResultAnnotation) && println("PLAIN ", type)
    end
    println("WHY DONE")
end
Base.invokelatest(main)
