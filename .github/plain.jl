# Concrete types that inference sees for each generic package struct, and types of struct fields that hold them.
using Corset
using Corset: Engine, Facts, Package, Discovery, StandIns
const CC = Core.Compiler

const SEEN = Dict{Core.TypeName,Dict{Type,Vector{String}}}()

function stands(@nospecialize(type))
    type isa Union && return any(stands, Base.uniontypes(type))
    type isa UnionAll && return stands(Base.unwrap_unionall(type))
    type isa DataType || return false
    parentmodule(type) === StandIns && return true
    return any(stands, type.parameters)
end

function collect!(@nospecialize(type), names, label, depth=0)
    depth > 6 && return nothing
    if type isa Union
        foreach(part -> collect!(part, names, label, depth + 1), Base.uniontypes(type))
        return nothing
    end
    type isa UnionAll && (type = Base.unwrap_unionall(type))
    type isa DataType || return nothing
    if type.name in names
        kinds = get!(() -> Dict{Type,Vector{String}}(), SEEN, type.name)
        where_ = get!(() -> String[], kinds, type)
        length(where_) < 200 && push!(where_, label)
    end
    foreach(part -> collect!(part, names, label, depth + 1), type.parameters)
    return nothing
end

short(type) = replace(string(type), "Corset." => "", "JuliaSyntax." => "", "Facts." => "", "StandIns." => "")

function main()
    root = pkgdir(Corset)
    own = Discovery.discover(root; environment=joinpath(root, "Project.toml"))
    package = Package.package_facts(Package.module_tree(Corset), own.files)
    println("package facts done"); flush(stdout)
    facts, spots, units, _ = Corset.Inference.infer_package(package, own.files, nothing, nothing)
    println("inference done: ", length(units.typed), " units"); flush(stdout)
    names = Set{Core.TypeName}(
        Base.unwrap_unionall(site.type).name for site in package.structs if site.type isa UnionAll
    )
    built = Dict{Core.TypeName,Dict{Type,Vector{String}}}()
    for unit in units.typed
        label = string(unit.site.method.name, "@", basename(unit.site.file.path), ":", unit.site.method.line,
            stands(unit.signature) ? " S" : "", isconcretetype(unit.signature) ? "" : " O")
        types = unit.code.ssavaluetypes
        for (index, statement) in enumerate(unit.code.code)
            type = CC.widenconst(types[index])
            collect!(type, names, label)
            Meta.isexpr(statement, :new) || continue
            type isa DataType && type.name in names || continue
            kinds = get!(() -> Dict{Type,Vector{String}}(), built, type.name)
            push!(get!(() -> String[], kinds, type), label)
        end
    end
    for (title, table) in (("SEEN", SEEN), ("NEW", built))
        for name in sort!(collect(names); by=string)
            kinds = get(table, name, Dict{Type,Vector{String}}())
            plain = [type for type in keys(kinds) if isconcretetype(type) && !stands(type)]
            held = [type for type in keys(kinds) if isconcretetype(type) && stands(type)]
            loose = [type for type in keys(kinds) if !isconcretetype(type)]
            println(title, "\t", name.name, "\tplain=", length(plain), "\tstand=", length(held), "\topen=", length(loose))
            for (kind, list) in (("plain", plain), ("open", loose)), type in first(sort!(list; by=type -> -length(kinds[type])), 12)
                println("  ", kind, "\t", length(kinds[type]), "\t", first(short(type), 400), "\t", join(first(unique(kinds[type]), 4), " | "))
            end
        end
    end
    println("PLAIN DONE")
end
Base.invokelatest(main)
