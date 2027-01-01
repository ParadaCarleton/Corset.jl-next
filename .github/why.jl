# Evidence of each generic struct without plain type: types that units build, per parameter.
using Corset
using Corset: Engine, Facts, Package, Discovery, Inference
short(x, n) = first(replace(string(x), "Corset." => "", "JuliaSyntax." => "", "Facts." => "", "StandIns." => ""), n)
function main()
    root = pkgdir(Corset)
    own = Discovery.discover(root; environment=joinpath(root, "Project.toml"))
    package = Package.package_facts(Package.module_tree(Corset), own.files)
    inference, _, units, _ = Inference.infer_package(package, own.files, nothing, nothing)
    structs = Inference.generic_structs(package)
    search = Inference.PlainSearch(
        IdDict{Core.TypeName,Vector{Type}}(name => Type[] for name in structs),
        IdDict{Core.TypeName,Union{Nothing,DataType}}(),
    )
    places = Dict{Type,Vector{String}}()
    for unit in units.typed, type in Inference.built_types(unit.code, structs)
        if !haskey(places, type)
            places[type] = String[]
            push!(search.built[Base.unwrap_unionall(type).name], type)
        end
        push!(places[type], string(basename(unit.site.file.path), ":", unit.site.method.name))
    end
    for site in package.structs
        site.type isa UnionAll || continue
        name = Base.unwrap_unionall(site.type).name
        plain = Inference.plain_type!(search, name)
        given = any(type -> Base.unwrap_unionall(type).name === name, inference.plain_types)
        println(isnothing(plain) ? "NONE " : "PLAIN ", name.name, " given=", given, " ", short(plain, 200))
        isnothing(plain) || continue
        for position in eachindex(Base.unwrap_unionall(name.wrapper).parameters)
            values = Inference.shown_values!(search, name, position)
            println("  parameter ", position, " values ", short(values, 200))
            length(values) == 1 && continue
            for type in search.built[name]
                parameter = Base.unwrap_unionall(type).parameters[position]
                (; evidence, value) = Inference.shown_value!(search, parameter)
                println("    ", evidence, " ", short(parameter isa TypeVar ? string("<:", parameter.ub) : parameter, 160), " value ", short(value, 90), " in ", first(places[type]), " +", length(places[type]) - 1)
            end
        end
    end
    println("WHY DONE")
end
Base.invokelatest(main)
