"""Revise session table for Corset: current definitions of files Revise parsed (`Corset.Package.revise_table`)."""
module CorsetReviseExt

using CodeTracking: CodeTracking, MethodInfoKey
using Corset.Package: Package, Definition, DefinedSignature, SessionTable
using Revise: Revise

"""
Files of analyzed `paths` that Revise parsed, and their definitions in load order: package by load, file by include
order, expression by line. Edit that waits in Revise queue, or edit Revise failed to apply, fails.
"""
function Package.revise_table(paths::AbstractSet{String})::SessionTable
    parsed, records = @lock Revise.revise_lock begin
        for ((data, file), (failure, _)) in Revise.queue_errors
            path = normpath(joinpath(data.info.basedir, file))
            path in paths && error("Revise failed to apply edit of $path, so session code differs from text: $(sprint(showerror, failure))")
        end
        for (data, file) in Revise.revision_queue
            path = normpath(joinpath(data.info.basedir, file))
            path in paths && error("edit of $path waits for Revise, so session code differs from text; call `Revise.revise()` and check again")
        end
        # Load order: extension shares directory of its package and loads after it.
        loaded = Dict(Base.PkgId(mod) => position for (position, mod) in enumerate(copy(Base.loaded_modules_order)))
        packages = sort!(collect(values(Revise.pkgdatas)); by = data -> (get(loaded, data.info.id, typemax(Int)), data.info.basedir))
        files = [
            (path = path, order = (package, order), info = info) for (package, data) in enumerate(packages)
                for (order, (file, info)) in enumerate(zip(data.info.files, data.fileinfos)) for path in (normpath(joinpath(data.info.basedir, file)),)
                if path in paths && holds_definitions(info)
        ]
        Set{String}(file.path for file in files), [
                (file = file.path, order = (file.order, something(Package.firstline(expression.ex), LineNumberNode(0)).line), mod = mod, expression = expression.ex, signatures = defined_signatures(infos))
                for file in files for (mod, expressions) in file.info.mod_exs_infos for (expression, infos) in expressions
            ]
    end
    sort!(records; by = record -> record.order)
    return SessionTable(parsed, [Definition(record.file, record.mod, record.expression, record.signatures) for record in records])
end

"""
Whether Revise holds signatures of current definitions in file of `info`. Revise extracts them when it revises file;
file it only parsed (struct edit, load without precompile cache) holds text Julia loaded.
"""
holds_definitions(info::Revise.FileInfo)::Bool = info.extracted[]

"""Signatures of Revise `infos` of one expression, each with code that made it (`CodeTracking.method_info`)."""
defined_signatures(infos::Union{Nothing, AbstractVector})::Vector{DefinedSignature} = isnothing(infos) ? DefinedSignature[] : [
        DefinedSignature(info.sig, ran_code(MethodInfoKey(info.mt, info.sig))) for info in infos if info isa Revise.SigInfo
    ]

"""Code Revise recorded for signature `key`; empty when it holds none."""
function ran_code(key::MethodInfoKey)::Vector{Expr}
    records = get(CodeTracking.method_info, key, nothing)
    return records isa AbstractVector ? Expr[record[2] for record in records] : Expr[]
end

end
