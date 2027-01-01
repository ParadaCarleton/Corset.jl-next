# Disk cache: key inputs, entry storage, cached analysis, and command line with cache.

include("helpers.jl")

using Corset: Corset
using Corset.Cache: Cache
using Corset.Config: Flags
using Moshi.Data: isa_variant
using Pkg: Pkg
using Test: @test, @testset, @test_throws
using TOML: TOML
using Random: RandomDevice
using Serialization: serialize

"""Write `files` (path => text) under `root`."""
function write_files(root::String, files::Pair{String,String}...)::Nothing
    for (path, text) in files
        mkpath(dirname(joinpath(root, path)))
        write(joinpath(root, path), text)
    end
    return nothing
end

"""Exit code, standard output and standard error of `corset args...` with cache directory `cache`."""
function cached_corset(cache::String, args::String...)::Tuple{Int,String,String}
    out, err = IOBuffer(), IOBuffer()
    code = Corset.CLI.execute(String[args...], out, err; launch=false, cache)
    return code, String(take!(out)), String(take!(err))
end

"""Stand-in for copy of `Pkg` (`Package.copy_load!`): own module, own `Types.PackageSpec`."""
const PKG_COPY = Module(:Pkg)
Core.eval(PKG_COPY, :(module Types
struct PackageSpec end
end))

@testset "cache" begin
    @testset "tree files" begin
        mktempdir(@__DIR__; prefix=".jl_") do root
            write_files(
                root,
                "b.jl" => "",
                "a/c.jl" => "",
                ".hidden.jl" => "",
                ".git/config" => "",
                "a/.d/e.jl" => "",
            )
            write_files(root, "cache/entry" => "", "cached/entry" => "")
            # Coverage and allocation output beside its source stays out; other file with such suffix stays in.
            write_files(
                root,
                "a/c.jl.4242.cov" => "",
                "b.jl.17.mem" => "",
                "d.2024.cov" => "",
                "e.jl.5.cov" => "",
                "f.jl.8.mem" => "",
            )
            symlink(joinpath(root, "a"), joinpath(root, "directory link"))
            symlink(joinpath(root, "b.jl"), joinpath(root, "file link"))
            symlink(joinpath(root, "a"), joinpath(root, "e.jl"))
            listed = [
                "a/c.jl",
                "b.jl",
                "cached/entry",
                "d.2024.cov",
                "e.jl.5.cov",
                "f.jl.8.mem",
                "file link",
            ]
            @test Cache.tree_files(root, joinpath(root, "cache")) == joinpath.(root, listed)
            @test Cache.tree_files(SubString(root), SubString(joinpath(root, "cache"))) ==
                joinpath.(root, listed)
            @test Cache.tool_output(SubString(root), SubString("b.jl.17.mem"))
            @test !Cache.tool_output(root, "b.jl.17.mem\n")
            @test !Cache.tool_output(root, "b.jl.١٧.mem")
            # Cache named through link to root (macOS `/var` is `/private/var`) stays out of real tree too.
            mktempdir(@__DIR__; prefix=".jl_") do links
                symlink(root, joinpath(links, "root"))
                @test Cache.tree_files(root, joinpath(links, "root", "cache")) ==
                    joinpath.(root, listed)
            end
        end
    end

    @testset "key inputs" begin
        mktempdir(@__DIR__; prefix=".jl_") do scratch
            root, dependency, environment = joinpath.(
                scratch, ["root", "dependency", "environment"]
            )
            write_files(
                root, "Project.toml" => "", "src/a.jl" => "a = 1\n", ".hidden" => ""
            )
            write_files(dependency, "src/D.jl" => "module D end\n", "out.json" => "{}")
            gone = "\n[[deps.Gone]]\npath = \"../gone\"\nuuid = \"$(Base.UUID(rand(UInt128)))\"\n"
            corset = realpath(pkgdir(Corset))
            developed = "\n[[deps.Corset]]\npath = $(repr(corset))\nuuid = \"$(Base.PkgId(Corset).uuid)\"\n"
            manifest = "manifest_format = \"2.0\"\n\n[[deps.D]]\npath = \"../dependency\"\nuuid = \"$(Base.UUID(rand(UInt128)))\"\n$gone$developed"
            write_files(environment, "Project.toml" => "", "Manifest.toml" => manifest)
            script, link = joinpath(scratch, "script.jl"), joinpath(scratch, "link.jl")
            write(script, "x = 1\n")
            symlink(script, link)
            project = joinpath(environment, "Project.toml")
            parts, files, naming = Cache.inputs(
                root,
                "flags",
                root,
                [joinpath(root, "src", "a.jl"), link],
                [project, Sys.STDLIB],
                joinpath(root, "cache"),
            )
            @test parts == [
                string(VERSION),
                repr(Base.CacheFlags()),
                "@root",
                "flags",
                "@environment1/Project.toml",
                Sys.STDLIB,
            ]
            names = [
                "Project.toml",
                "Manifest.toml",
                "LocalPreferences.toml",
                "JuliaLocalPreferences.toml",
            ]
            @test naming.anchors == [
                realpath(root) => "@root";
                [
                    Cache.real_path(joinpath(environment, name)) => "@environment1/$name"
                    for name in names
                ]
            ]
            # Entry relocates root alone: file near environment keeps real path in key.
            @test Cache.anchored(
                joinpath(realpath(environment), "deps", "D.jl"), naming.anchors
            ) == joinpath(realpath(environment), "deps", "D.jl")
            @test naming.manifests ==
                Set([realpath(joinpath(environment, "Manifest.toml"))])
            listed = [
                joinpath(root, "Project.toml"),
                joinpath(root, "src", "a.jl"),
                script,
                joinpath(dependency, "src", "D.jl"),
                joinpath(dependency, "out.json"),
                project,
                joinpath(environment, "Manifest.toml"),
                joinpath(environment, "LocalPreferences.toml"),
                joinpath(environment, "JuliaLocalPreferences.toml"),
                joinpath(corset, "Project.toml"),
                joinpath(corset, "src", "Cache.jl"),
            ]
            @test issubset(listed, files) && issorted(files) && allunique(files)
            @test !any(
                file ->
                    file in (joinpath(root, ".hidden"), link) ||
                    startswith(file, joinpath(scratch, "gone")),
                files,
            )
            # Developed Corset counts by project file and source: depot and outputs in its root change no Corset code.
            @test !(joinpath(corset, "test", "cache.jl") in files)
            # Test process with coverage writes `.cov` beside Corset source as it exits; key counts Julia files of Corset only.
            coverage = joinpath(corset, "src", "Cache.jl.$(rand(UInt32)).cov")
            try
                write(coverage, "")
                @test Cache.inputs(
                    root,
                    "flags",
                    root,
                    [joinpath(root, "src", "a.jl"), link],
                    [project, Sys.STDLIB],
                    joinpath(root, "cache"),
                )[2] == files
            finally
                rm(coverage; force=true)
            end
            # Manifest format 1 keeps entries at top level.
            write_files(
                environment,
                "Manifest.toml" => "[[D]]\npath = \"../dependency\"\nuuid = \"$(Base.UUID(rand(UInt128)))\"\n",
            )
            @test Cache.path_entries(project) == [dependency]
            # Script outside project counts only its own files.
            @test !any(
                startswith(root),
                Cache.inputs(
                    script, "flags", nothing, [script], String[], joinpath(scratch, "cache")
                )[2],
            )
        end
    end

    @testset "relocated key" begin
        # Copy of project and environment in other directory gives same key; Manifest develops root by real path.
        mktempdir() do scratch
            uuid = Base.UUID(rand(RandomDevice(), UInt128))
            function copy_key(
                name::String, text::String, own::Bool=false
            )::Tuple{String,Union{Nothing,String}}
                root, environment = joinpath.(scratch, name, ["root", "environment"])
                real = (mkpath(root); realpath(root))
                # Malformed fixture named `Manifest.toml` counts by bytes: only environment Manifest parses.
                write_files(
                    root,
                    "Project.toml" => "",
                    "src/a.jl" => text,
                    "test/fixtures/Manifest.toml" => "[[",
                )
                write_files(
                    environment,
                    "Project.toml" => "",
                    "Manifest.toml" => "manifest_format = \"2.0\"\n\n[[deps.A]]\npath = \"$real\"\nuuid = \"$uuid\"\n",
                )
                # Environment of `own` copy is project itself.
                project = joinpath(own ? real : environment, "Project.toml")
                return Cache.key(
                    joinpath(real, "src"),
                    "flags",
                    real,
                    [joinpath(real, "src", "a.jl")],
                    [project, Sys.STDLIB],
                    joinpath(scratch, "cache"),
                )
            end
            original, relocated = copy_key("first", "a = 1\n")
            @test relocated == realpath(joinpath(scratch, "first", "root"))
            @test original ==
                first(copy_key("second", "a = 1\n")) !=
                first(copy_key("third", "a = 2\n"))
            # Code that names own root can act on it: key names root and entry relocates nothing. Unchanged copy elsewhere
            # names other root, so it keys apart.
            text = "a = (@__DIR__) == \"$(realpath(mkpath(joinpath(scratch, "fourth", "root"))))/src\"\n"
            named, copied = copy_key("fourth", text), copy_key("fifth", text)
            @test isnothing(last(named)) &&
                first(named) != first(copied) &&
                !isnothing(last(copied))
            # Files hash in order of anchored name: copies on either side of shared environment key alike.
            shared = joinpath(scratch, "m", "Project.toml")
            write_files(dirname(shared), "Project.toml" => "")
            sides = map(["a", "z"]) do name
                real = realpath(mkpath(joinpath(scratch, name, "root")))
                write_files(real, "Project.toml" => "", "src/a.jl" => "a = 1\n")
                return Cache.key(
                    joinpath(real, "src"),
                    "flags",
                    real,
                    [joinpath(real, "src", "a.jl")],
                    [shared, Sys.STDLIB],
                    joinpath(scratch, "cache"),
                )
            end
            @test first(sides[1]) == first(sides[2])
            # Project environment around unanchored root keeps root in key: copies that name both roots key apart.
            both =
                text *
                "b = (@__DIR__) == \"$(realpath(mkpath(joinpath(scratch, "fifth", "root"))))/src\"\n"
            @test first(copy_key("fourth", both, true)) !=
                first(copy_key("fifth", both, true))
            # Anchor names whole directory: sibling that shares prefix stays absolute.
            anchors = ["/p/root" => "@root"]
            @test [
                Cache.anchored(path, anchors) for
                path in ["/p/root", "/p/root/a.jl", "/p/root2/a.jl"]
            ] == ["@root", "@root/a.jl", "/p/root2/a.jl"]
        end
    end

    @testset "method store key" begin
        mktempdir(@__DIR__; prefix=".jl_") do scratch
            root, environment = joinpath.(scratch, ["root", "environment"])
            write_files(
                root,
                "Project.toml" => "",
                "src/A.jl" => "a = 1\n",
                "src/b.jl" => "",
                "test/runtests.jl" => "",
            )
            # Environment develops root by path; entries count analyzed files, so root tree stays out.
            manifest = "manifest_format = \"2.0\"\n\n[[deps.A]]\npath = \"../root\"\nuuid = \"$(Base.UUID(rand(UInt128)))\"\n"
            write_files(environment, "Project.toml" => "", "Manifest.toml" => manifest)
            analyzed = [joinpath(root, "src", "A.jl")]
            key(
                shape::Vector{String},
                files::Vector{String},
                project::String=joinpath(environment, "Project.toml"),
            )::String = Cache.method_key(
                root, root, files, shape, [project], joinpath(root, "cache")
            )
            original = key(["shape"], analyzed)
            # Copy of project, with environment that develops copy, keys alike: paths below root count from it.
            moved, moved_environment = joinpath.(scratch, ["moved", "moved environment"])
            cp(root, moved)
            write_files(
                moved_environment,
                "Project.toml" => "",
                "Manifest.toml" => replace(manifest, "../root" => "../moved"),
            )
            moved_key = Cache.method_key(
                moved,
                moved,
                [joinpath(moved, "src", "A.jl")],
                ["shape"],
                [joinpath(moved_environment, "Project.toml")],
                joinpath(moved, "cache"),
            )
            @test moved_key == original
            # Store entry name holds package identity and path below root, so copy shares it.
            named = joinpath(scratch, "named")
            write_files(
                named,
                "Project.toml" => "name = \"N\"\nuuid = \"$(Base.UUID(1))\"\n",
                "src/N.jl" => "",
            )
            twin = cp(named, joinpath(scratch, "twin"))
            store_entry(path::String)::String = Corset.Engine.method_entry(realpath(path))
            @test store_entry(named) ==
                store_entry(twin) ==
                "N $(Base.UUID(1))\n@root\nmethod store"
            @test store_entry(joinpath(twin, "src", "N.jl")) ==
                "N $(Base.UUID(1))\n@root/src/N.jl\nmethod store" !=
                store_entry(root)
            mktempdir() do outside
                @test store_entry(outside) == "$(realpath(outside))\nmethod store"
            end
            # Relaunch runs in new temporary copy of environment each time: copy keys alike.
            copied = cp(environment, joinpath(scratch, "copied"))
            @test key(["shape"], analyzed, joinpath(copied, "Project.toml")) == original
            write_files(root, "src/A.jl" => "a = 2\n", "test/runtests.jl" => "b = 1\n")
            @test key(["shape"], analyzed) == original
            # Stage reads which files hold package code, so analyzed file list counts.
            @test key(["other shape"], analyzed) != original &&
                key(["shape"], [analyzed; joinpath(root, "test", "runtests.jl")]) !=
                  original
            # Producer digest covers Corset code: upgrade of Corset entry keeps key, other dependency changes it.
            installed(tree::String)::String = "\n[[deps.Corset]]\ngit-tree-sha1 = \"$tree\"\nuuid = \"$(Base.PkgId(Corset).uuid)\"\n"
            write_files(environment, "Manifest.toml" => manifest * installed("a1"))
            @test key(["shape"], analyzed) == original
            write_files(environment, "Manifest.toml" => manifest * installed("b2"))
            @test key(["shape"], analyzed) == original
            write_files(
                environment,
                "Manifest.toml" =>
                    manifest * replace(
                        installed("b2"),
                        "Corset" => "Other",
                        "$(Base.PkgId(Corset).uuid)" => "$(Base.UUID(rand(UInt128)))",
                    ),
            )
            @test key(["shape"], analyzed) != original
            write_files(environment, "Manifest.toml" => manifest)
            # File of `src` that run does not analyze can change package code.
            write_files(root, "src/b.jl" => "b = 1\n")
            @test key(["shape"], analyzed) != original
        end
    end

    @testset "digest" begin
        mktempdir(@__DIR__; prefix=".jl_") do root
            file, missing_file = joinpath(root, "a.jl"), joinpath(root, "b.jl")
            write(file, "a = 1\n")
            digest() = Cache.digest(["part"], [file, missing_file])
            seen = [digest()]
            @test digest() == only(seen)
            for change in (() -> write(file, "a = 2\n"), () -> write(missing_file, ""))
                change()
                push!(seen, digest())
            end
            push!(seen, Cache.digest(["other part"], [file, missing_file]))
            # Length prefix keeps part boundaries: two parts never digest as one.
            push!(
                seen,
                Cache.digest(["ab", "c"], String[]),
                Cache.digest(["a", "bc"], String[]),
            )
            @test allunique(seen)
        end
    end

    @testset "producer source" begin
        # Store and library keys read producer files only, so module that producer imports must be producer too.
        source = joinpath(Cache.corset_root(), "src")
        files = Cache.producer_files(source, Cache.PRODUCERS)
        producers = Set(
            first(splitext(first(splitpath(relpath(file, source))))) for file in files
        )
        @test Set(
            found[1] for file in files for
            found in eachmatch(r"\.\.+([A-Z]\w*)", read(file, String))
        ) ⊆ producers
        @test "Inference" in producers &&
            "Effects" in producers &&
            isdisjoint(producers, ("Rules", "Engine", "CLI", "Launch"))
        @test joinpath(source, "Elements.jl") in files
        @test joinpath(source, "Inference", "failures.jl") in files &&
            Cache.producer_digest() == Cache.producer_digest()
        # Warm call parses no file: it allocates 2.6 MiB; parse of every file allocates 30 MiB.
        @test (@allocated Cache.producer_digest()) < 10 * 2^20
        @test all(
            occursin(string(call), read(joinpath(source, name), String)) for
            (name, call) in Cache.CHECKED_LOADS
        )
        mktempdir(@__DIR__; prefix=".jl_") do scratch
            # Literal include counts in block and function body; docstring and quote hold text. Self-include ends walk.
            nested = "begin include(\"A/b.jl\") end\n\"\"\"\ninclude(\"none.jl\")\n\"\"\"\nquote include(name) end\nk() = include(\"A/c.jl\")\nif false\n    include(\"./A.jl\")\nend\n"
            write_files(
                scratch,
                "A.jl" => nested,
                "A/b.jl" => "b = 1\n",
                "A/c.jl" => "",
                "C.jl" => "",
            )
            @test Cache.producer_files(scratch, ("A.jl",)) ==
                joinpath.(scratch, ["A.jl", "A/b.jl", "A/c.jl"])
            # Computed include throws in function body too, but listed checked package load.
            write_files(
                scratch,
                "Package.jl" => "load(container, entry) = Base.include(container, entry)\n",
            )
            @test Cache.producer_files(scratch, ("Package.jl",)) ==
                [joinpath(scratch, "Package.jl")]
            write_files(
                scratch,
                "Package.jl" => "load() = include(joinpath(@__DIR__, \"A/b.jl\"))\n",
            )
            @test_throws ArgumentError Cache.producer_files(scratch, ("Package.jl",))
            original = Cache.producer_digest(scratch, ("A.jl",))
            # File no entry includes stays out; included file counts by content.
            write_files(scratch, "C.jl" => "c = 1\n")
            @test Cache.producer_digest(scratch, ("A.jl",)) == original
            write_files(scratch, "A/b.jl" => "b = 2\n")
            @test Cache.producer_digest(scratch, ("A.jl",)) != original
            write_files(scratch, "A.jl" => "include(name)\n")
            @test_throws ArgumentError Cache.producer_files(scratch, ("A.jl",))
        end
    end

    @testset "library key" begin
        julia = string(VERSION)
        partitions = [
            Cache.partition_key(version, machine) for (version, machine) in (
                (julia, Sys.MACHINE),
                (julia, Sys.MACHINE),
                ("$julia+other", Sys.MACHINE),
                (julia, "aarch64-apple-darwin"),
            )
        ]
        @test partitions[1] == partitions[2] && allunique(partitions[2:4])
        mktempdir(@__DIR__; prefix=".jl_") do scratch
            depot, developed, environment = joinpath.(
                scratch, ["depot", "developed", "environment"]
            )
            registered = joinpath(depot, "packages", "Registered", "slug")
            write_files(
                registered,
                "Project.toml" => "",
                "src/Registered.jl" => "module Registered end\n",
            )
            write_files(
                developed,
                "Project.toml" => "",
                "src/Developed.jl" => "module Developed end\n",
                "test/runtests.jl" => "",
            )
            ids = Base.PkgId(Base.UUID(rand(RandomDevice(), UInt128)), "Registered"),
            Base.PkgId(Base.UUID(rand(RandomDevice(), UInt128)), "Developed")
            contents()::Vector{String} = [
                Cache.package_content(id, root, [depot]) for
                (id, root) in zip(ids, (registered, developed))
            ]
            original = contents()
            # Depot slug derives from tree hash, so depot package counts by path; tests of path package never load.
            write_files(
                registered, "src/Registered.jl" => "module Registered f() = 1 end\n"
            )
            write_files(developed, "test/runtests.jl" => "x = 1\n")
            @test contents() == original &&
                first(original) == "Registered $(ids[1].uuid) packages/Registered/slug"
            # Depot and standard library packages count by relative path, so key matches on other machine.
            elsewhere = joinpath(scratch, "elsewhere")
            write_files(
                joinpath(elsewhere, "packages", "Registered", "slug"), "Project.toml" => ""
            )
            @test Cache.package_content(
                ids[1],
                joinpath(elsewhere, "packages", "Registered", "slug"),
                [depot, elsewhere],
            ) == first(original)
            dates = Base.PkgId(Base.UUID("ade2ca70-3891-5945-98fb-dc099432e06a"), "Dates")
            @test Cache.package_content(dates, joinpath(Sys.STDLIB, "Dates"), [depot]) ==
                "Dates $(dates.uuid) stdlib/Dates"
            write_files(developed, "src/Developed.jl" => "module Developed f() = 1 end\n")
            edited = contents()
            @test edited[1] == original[1] && edited[2] != original[2]
            write_files(developed, "JuliaProject.toml" => "version = \"1.0.0\"\n")
            julia_project = Cache.package_content(ids[2], SubString(developed), [depot])
            @test julia_project == contents()[2]
            write_files(developed, "JuliaProject.toml" => "version = \"2.0.0\"\n")
            @test contents()[2] != julia_project
            # Preferences of package count too.
            write_files(
                environment,
                "Project.toml" => "[deps]\nDeveloped = \"$(ids[2].uuid)\"\n\n[preferences.Developed]\nmode = \"fast\"\n",
            )
            push!(LOAD_PATH, environment)
            try
                @test endswith(contents()[2], "\nmode = \"fast\"\n")
            finally
                pop!(LOAD_PATH)
            end
        end
    end

    @testset "portable file" begin
        mktempdir(@__DIR__; prefix=".jl_") do scratch
            builder, user, other = joinpath.(scratch, ["builder", "user", "other"])
            write_files(
                joinpath(user, "packages", "Lib", "slug"),
                "src/Lib.jl" => "module Lib end\n",
            )
            marked = Cache.portable_file(
                joinpath(builder, "packages", "Lib", "slug", "src", "Lib.jl"),
                [other, builder],
            )
            @test marked == "$(Cache.DEPOT_MARK)/packages/Lib/slug/src/Lib.jl"
            # Read takes file from depot that holds it, past depot that lacks it.
            @test Cache.local_file(marked, [other, user]) ==
                joinpath(user, "packages", "Lib", "slug", "src", "Lib.jl")
            @test_throws "which no depot of" Cache.local_file(marked, [other])
            # File outside depot packages stays as it is.
            outside = joinpath(scratch, "Developed", "src", "Developed.jl")
            @test Cache.portable_file(outside, [user]) ==
                outside ==
                Cache.local_file(outside, [user])
        end
    end

    @testset "owner texts" begin
        texts(mod::Module)::Cache.OwnerTexts.Type =
            Cache.owner_texts!(IdDict{Module,Cache.OwnerTexts.Type}(), mod, DEPOT_PATH)
        # Julia version covers Base, Core and compiler of system image; `Main` has no package root.
        for mod in (Base, Core, Base.Iterators, Base.Compiler, Base.Compiler.EscapeAnalysis)
            outcome = texts(mod)
            @test isa_variant(outcome, Cache.OwnerTexts.Known)
            @test isempty(outcome.texts)
        end
        @test isa_variant(texts(Main), Cache.OwnerTexts.Untracked)
        memo = Dict{Module,Cache.OwnerTexts.Type}()
        @test isa_variant(
            Cache.owner_texts!(memo, Main, DEPOT_PATH), Cache.OwnerTexts.Untracked
        )
        @test isa_variant(memo[Main], Cache.OwnerTexts.Untracked)
        # Partition key holds content of Corset, so it gives texts of its dependencies only.
        own = texts(Corset).texts
        @test !any(startswith("Corset "), own) && any(startswith("Moshi "), own)
        mktempdir(@__DIR__; prefix=".jl_") do scratch
            uuids = Dict(
                name => Base.UUID(rand(RandomDevice(), UInt128)) for
                name in ["Lib", "User", "Host", "Trigger", "Absent", "Fresh"]
            )
            project(name::String, sections::String="")::String = "name = \"$name\"\nuuid = \"$(uuids[name])\"\n$sections"
            roots = Dict(name => joinpath(scratch, name) for name in keys(uuids))
            write_files(
                roots["Lib"],
                "Project.toml" => project("Lib"),
                "src/Lib.jl" => "module Lib\nf(x) = x\nend\n",
            )
            # Dependency that never loads adds no text.
            deps = "\n[deps]\nLib = \"$(uuids["Lib"])\"\nAbsent = \"$(uuids["Absent"])\"\n"
            write_files(
                roots["User"],
                "JuliaProject.toml" => project("User", deps),
                "Project.toml" => project("User"),
                "src/User.jl" => "module User\nusing Lib: Lib\nend\n",
            )
            @test Set(
                Cache.dependency_ids(
                    SubString(joinpath(roots["User"], "JuliaProject.toml"))
                ),
            ) == Set([
                Base.PkgId(uuids["Lib"], "Lib"), Base.PkgId(uuids["Absent"], "Absent")
            ])
            extension = "\n[weakdeps]\nTrigger = \"$(uuids["Trigger"])\"\n\n[extensions]\nHostTriggerExt = \"Trigger\"\n"
            write_files(
                roots["Host"],
                "Project.toml" => project("Host", extension),
                "src/Host.jl" => "module Host\nf(x) = 1\nend\n",
            )
            write_files(
                roots["Host"],
                "ext/HostTriggerExt.jl" => "module HostTriggerExt\nusing Host, Trigger\nHost.f(::Trigger.T) = 2\nend\n",
            )
            write_files(
                roots["Trigger"],
                "Project.toml" => project("Trigger"),
                "src/Trigger.jl" => "module Trigger\nstruct T end\nend\n",
            )
            # Package without precompile cache computes constant from host at each load.
            write_files(
                roots["Fresh"],
                "Project.toml" => project("Fresh"),
                "src/Fresh.jl" => "__precompile__(false)\nmodule Fresh\nconst WIDE = Sys.CPU_THREADS > 8\nend\n",
            )
            names = ["Lib", "User", "Host", "Trigger", "Fresh"]
            append!(LOAD_PATH, [roots[name] for name in names])
            loaded = try
                Dict(name => Base.require(Base.PkgId(uuids[name], name)) for name in names)
            finally
                filter!(path -> !startswith(path, scratch), LOAD_PATH)
            end
            lib, user = texts(loaded["Lib"]).texts, texts(loaded["User"]).texts
            @test length(lib) == 1 &&
                startswith(only(lib), "Lib ") &&
                sort!([lib; filter(startswith("User "), user)]) == user
            # Failed dependency read leaves both roots available for retry.
            retry = IdDict{Module,Cache.OwnerTexts.Type}()
            write_files(roots["Lib"], "Project.toml" => "[deps\n")
            @test_throws TOML.ParserError Cache.owner_texts!(
                retry, loaded["User"], DEPOT_PATH
            )
            @test !haskey(retry, loaded["User"])
            @test !haskey(retry, loaded["Lib"])
            write_files(roots["Lib"], "Project.toml" => project("Lib"))
            @test Cache.owner_texts!(retry, loaded["User"], DEPOT_PATH).texts == user
            # Extension depends on its parent and trigger, and has no own text.
            hosted = something(Base.get_extension(loaded["Host"], :HostTriggerExt))
            @test texts(hosted).texts ==
                sort!([texts(loaded["Host"]).texts; texts(loaded["Trigger"]).texts])
            # Package without precompile cache has no texts. Julia precompiles no package that depends on it.
            @test isnothing(Base.pkgorigins[Base.PkgId(uuids["Fresh"], "Fresh")].cachepath)
            @test isa_variant(texts(loaded["Fresh"]), Cache.OwnerTexts.Untracked)
            # Root without project file or gone from disk has no texts, nor has package that depends on it.
            rm(joinpath(roots["Lib"], "Project.toml"))
            @test isa_variant(texts(loaded["Lib"]), Cache.OwnerTexts.Untracked)
            @test isa_variant(texts(loaded["User"]), Cache.OwnerTexts.Untracked)
            rm(roots["Lib"]; recursive=true)
            @test isa_variant(texts(loaded["Lib"]), Cache.OwnerTexts.Untracked)
        end
    end

    @testset "library file" begin
        mktempdir(@__DIR__; prefix=".jl_") do scratch
            directory, partition = joinpath(scratch, "library"), "partition"
            stamped(size::Int)::Cache.Stamped =
                Cache.Stamped("instance", fill(0x01, size), 0.0)
            keep!(
                found::AbstractDict{String,<:Cache.Stamped},
                hits::AbstractSet{String},
                limit::Integer,
            )::Nothing = Cache.keep_library!(directory, partition, found, hits, limit)
            # Run without entries writes nothing.
            keep!(Dict{String,Cache.Stamped}(), Set{String}(), UInt8(100))
            @test !isdir(directory) && isempty(Cache.read_library(directory, partition))
            before = time()
            keep!(Dict("a" => stamped(10)), Set{String}(), 100)
            first_read = Cache.read_library(directory, partition)
            @test only(keys(first_read)) == "a" &&
                first_read["a"].used >= before &&
                first_read["a"].instance == "instance"
            # Entries go newest first within byte limit; hit makes entry new.
            sleep(0.05)
            keep!(Dict("b" => stamped(10)), Set{String}(), 100)
            sleep(0.05)
            keep!(Dict("c" => stamped(10)), Base.IdSet{String}(["a", "absent"]), 25)
            @test Set(keys(Cache.read_library(directory, partition))) == Set(["a", "c"])
            # Key breaks ties of time.
            keep!(Dict("e" => stamped(10), "d" => stamped(10)), Set{String}(), 15)
            @test collect(keys(Cache.read_library(directory, partition))) == ["d"]
            # Run without new entries marks file as used; other partition reads none.
            file = Cache.entry(directory, partition)
            mtime_before = mtime(file)
            sleep(0.05)
            keep!(Dict{String,Cache.Stamped}(), Set(["d"]), 100)
            @test mtime(file) > mtime_before &&
                isempty(Cache.read_library(directory, "other"))
            # Directory keeps newest library files; staging file of other process stays.
            staging, io = mktemp(directory)
            close(io)
            for position in 1:Cache.LIBRARY_FILES
                sleep(0.05)
                Cache.keep_library!(
                    directory,
                    "partition $position",
                    Dict("x" => stamped(1)),
                    Set{String}(),
                    100,
                )
            end
            @test !isfile(file) &&
                isfile(staging) &&
                all(
                    position -> isfile(Cache.entry(directory, "partition $position")),
                    1:Cache.LIBRARY_FILES,
                )
        end
    end

    @testset "shipped library" begin
        mktempdir(@__DIR__; prefix=".jl_") do scratch
            artifacts, partition = joinpath(scratch, "Artifacts.toml"), "partition"
            entries = Dict{String,Cache.Stamped}(
                "a" => Cache.Stamped("instance", UInt8[1, 2], 1.0)
            )
            @test isempty(Cache.shipped_library(artifacts, partition))
            pushfirst!(DEPOT_PATH, joinpath(scratch, "depot"))
            try
                hash = Pkg.Artifacts.create_artifact(
                    directory -> Cache.store!(
                        directory, partition, partition, entries; root=nothing
                    ),
                )
                file = Cache.entry(Pkg.Artifacts.artifact_path(hash), partition)
                before = mtime(file)
                Pkg.Artifacts.bind_artifact!(artifacts, Cache.SHIPPED, hash)
                found = Cache.shipped_library(artifacts, partition)
                # Read leaves artifact file untouched; other Corset code reads none.
                @test only(keys(found)) == "a" &&
                    found["a"].bytes == UInt8[1, 2] &&
                    mtime(file) == before
                @test isempty(Cache.shipped_library(artifacts, "other"))
                other = joinpath(scratch, "Other.toml")
                Pkg.Artifacts.bind_artifact!(
                    other,
                    Cache.SHIPPED,
                    hash;
                    platform=Base.BinaryPlatforms.Platform(
                        Sys.ARCH === :x86_64 ? "aarch64" : "x86_64", "linux"
                    ),
                )
                @test isempty(Cache.shipped_library(other, partition))
                Pkg.Artifacts.remove_artifact(hash)
                @test_throws "are not installed" Cache.shipped_library(artifacts, partition)
            finally
                popfirst!(DEPOT_PATH)
            end
        end
    end

    @testset "entries" begin
        mktempdir(@__DIR__; prefix=".jl_") do directory
            cache = joinpath(directory, "cache")
            @test Cache.cold(cache, "/checked") &&
                isnothing(Cache.lookup(String, cache, "/checked", "key"; root=nothing))
            Cache.store!(cache, "/checked", "key", "first"; root=nothing)
            Cache.store!(cache, "/checked", "key", "stored"; root=nothing)
            @test !Cache.cold(cache, "/checked") && Cache.cold(cache, "/other")
            @test Cache.lookup(String, cache, "/checked", "key"; root=nothing) == "stored"
            @test isnothing(
                Cache.lookup(String, cache, "/checked", "other key"; root=nothing)
            )
            # Entry is file per name; no staging file stays behind.
            @test readdir(cache) == [basename(Cache.entry(cache, "/checked"))]
            @test_throws TypeError Cache.lookup(Int, cache, "/checked", "key"; root=nothing)
            # Hit makes entry new for `prune!`; miss leaves it old.
            file = Cache.entry(cache, "/checked")
            handle = Base.Filesystem.open(file, Base.Filesystem.JL_O_RDONLY)
            Base.Filesystem.futime(handle, 0.0, 0.0)
            close(handle)
            @test isnothing(
                Cache.lookup(String, cache, "/checked", "other key"; root=nothing)
            ) && mtime(file) == 0
            @test Cache.lookup(String, cache, "/checked", "key"; root=nothing) ==
                  "stored" && mtime(file) > 0
            # Only missing entry is miss: cache path that names file fails loud.
            @test_throws Base.IOError Cache.lookup(
                String, file, "/checked", "key"; root=nothing
            )
        end
    end

    @testset "relocating entries" begin
        mktempdir() do directory
            shared = "/a/b/shared path"
            paths = [
                "/a/b",
                "/a/b/c.jl",
                "cannot load /a/b/d.jl here",
                "/a/bc/e.jl",
                "/x/a/b",
                shared,
                shared,
            ]
            Cache.store!(directory, "name", "key", paths; root="/a/b")
            moved = Cache.lookup(Vector{String}, directory, "name", "key"; root="/q")
            @test moved == [
                "/q",
                "/q/c.jl",
                "cannot load /q/d.jl here",
                "/a/bc/e.jl",
                "/x/a/b",
                "/q/shared path",
                "/q/shared path",
            ]
            # Entry holds mark in place of root: read without root keeps it.
            @test Cache.lookup(Vector{String}, directory, "name", "key"; root=nothing)[2] ==
                Cache.ROOT_MARK * "/c.jl"
            # Root that relocation cannot reach fails loud and stores nothing.
            @test_throws ErrorException Cache.store!(
                directory, "symbol", "key", [Symbol("/a/b/c.jl")]; root="/a/b"
            )
            @test_throws ErrorException Cache.store!(
                directory, "substring", "key", [SubString("/a/b/c.jl", 1)]; root="/a/b"
            )
            # Root with pattern syntax and other script matches literally.
            odd = "/a/\\E(é) [b]*"
            Cache.store!(
                directory, "odd", "key", [odd * "/c.jl", "/a/xE(é) [b]*/c.jl"]; root=odd
            )
            @test Cache.lookup(Vector{String}, directory, "odd", "key"; root="/q") ==
                ["/q/c.jl", "/a/xE(é) [b]*/c.jl"]
            @test Cache.cold(directory, "symbol") && Cache.cold(directory, "substring")
        end
    end

    @testset "framed spans" begin
        exact = Corset.Facts.Precision.exact
        Span(file::String, first_byte::Int, last_byte::Int) =
            Corset.Facts.Span(file, first_byte, last_byte, exact)
        frame, inside, owned = Cache.Frame("/x/a.jl", 11:30),
        Span("/x/a.jl", 12, 15),
        Cache.Owned(Set(["/x/a.jl", "/elsewhere/b.jl"]), "/x")
        bytes = Cache.framed(Any[inside, inside => 1], frame, owned).bytes
        # Read at later frame moves span with frame start; path comes from frame, so moved project reads it too.
        @test Cache.deserialized(
            Vector{Any}, IOBuffer(bytes), Cache.Frame("/y/a.jl", 21:40), Cache.Roots()
        ) == Any[Span("/y/a.jl", 22, 25), Span("/y/a.jl", 22, 25) => 1]
        @test Cache.deserialized(Vector{Any}, IOBuffer(bytes), frame, Cache.Roots()) ==
            Any[inside, inside => 1]
        # Span before frame, past frame end, in other analyzed file or in other file below root cannot move with frame.
        outside = [
            Span("/x/a.jl", 5, 12),
            Span("/x/a.jl", 30, 31),
            Span("/elsewhere/b.jl", 12, 15),
            Span("/x/test/c.jl", 12, 15),
        ]
        @test all(
            span -> isa_variant(
                Cache.framed([inside, span], frame, owned), Cache.Framed.Outside
            ),
            outside,
        )
        @test isa_variant(
            Cache.framed([inside, Span("/x2/c.jl", 12, 15)], frame, owned),
            Cache.Framed.Kept,
        )
        # Span in file outside run (dependency line) keeps its bytes at any frame: store key counts that file by content.
        dependency = Span("/dependency/c.jl", 5, 8)
        kept = Cache.framed(Any[inside, dependency], frame, owned).bytes
        @test Cache.deserialized(
            Vector{Any}, IOBuffer(kept), Cache.Frame("/y/a.jl", 21:40), Cache.Roots()
        ) == Any[Span("/y/a.jl", 22, 25), dependency]
        # Dependency file in depot names depot of read: same Manifest can load package from other depot.
        mktempdir(@__DIR__; prefix=".jl_") do scratch
            written, other = joinpath(scratch, "written"), joinpath(scratch, "other")
            relative = joinpath("packages", "Dep", "slug", "src", "Dep.jl")
            foreach(
                depot -> (
                    mkpath(dirname(joinpath(depot, relative)));
                    write(joinpath(depot, relative), "x\n")
                ),
                (written, other),
            )
            saved = copy(DEPOT_PATH)
            try
                pushfirst!(DEPOT_PATH, written)
                portable =
                    Cache.framed(Any[Span(joinpath(written, relative), 1, 1)], frame, owned).bytes
                @test !occursin(written, String(copy(portable)))
                DEPOT_PATH[1] = other
                @test Cache.deserialized(
                    Vector{Any}, IOBuffer(portable), frame, Cache.Roots()
                ) == Any[Span(joinpath(other, relative), 1, 1)]
            finally
                copy!(DEPOT_PATH, saved)
            end
        end
        # Bytes without frame keep absolute spans.
        @test Cache.deserialized(
            Vector{Any},
            IOBuffer(Cache.serialized(Any[Span("/x/a.jl", 5, 8)])),
            nothing,
            Cache.Roots(),
        ) == Any[Span("/x/a.jl", 5, 8)]
    end

    @testset "package roots" begin
        # Copy shares package id with loaded package: read takes it from roots, other packages from loaded modules.
        bytes = Cache.serialized(Any[Pkg.PackageSpec, Cache.Frame])
        @test Cache.deserialized(
            Vector{Any}, IOBuffer(bytes), nothing, Cache.Roots(Base.PkgId(Pkg) => PKG_COPY)
        ) == Any[PKG_COPY.Types.PackageSpec, Cache.Frame]
        @test Cache.deserialized(Vector{Any}, IOBuffer(bytes), nothing, Cache.Roots()) ==
            Any[Pkg.PackageSpec, Cache.Frame]
        @test Cache.package_roots([Pkg, Pkg.Types, Cache]) ==
            Cache.Roots(Base.PkgId(Pkg) => Pkg)
    end

    @testset "intrinsic functions" begin
        # Stock serializer writes no intrinsic function; Julia that learns to fails this test, and `IntrinsicName` can go.
        @test_throws MethodError serialize(IOBuffer(), Core.Intrinsics.add_int)
        intrinsics = Any[
            getglobal(Core.Intrinsics, name) for
            name in names(Core.Intrinsics; all=true) if isdefined(Core.Intrinsics, name) &&
                getglobal(Core.Intrinsics, name) isa Core.IntrinsicFunction
        ]
        reread(data::Any)::Any = Cache.deserialized(
            Any, IOBuffer(Cache.serialized(data)), nothing, Cache.Roots()
        )
        @test length(intrinsics) > 80 &&
            all(intrinsic -> reread(intrinsic) === intrinsic, intrinsics)
        # Mooncake signature holds intrinsic as type parameter; relocating entry keeps it too.
        signature = Tuple{typeof(identity),Val{Core.Intrinsics.add_int}}
        @test reread(signature) === signature &&
            reread(Any[signature, Core.Intrinsics.mul_int]) ==
              Any[signature, Core.Intrinsics.mul_int]
        @test_throws TypeError Cache.deserialized(
            Int, IOBuffer(Cache.serialized("text")), nothing, Cache.Roots()
        )
        mktempdir() do directory
            Cache.store!(
                directory, "intrinsic", "key", Any["/a/b/c.jl", signature]; root="/a/b"
            )
            @test Cache.lookup(Vector{Any}, directory, "intrinsic", "key"; root="/q") ==
                Any["/q/c.jl", signature]
        end
    end

    @testset "renumbered names" begin
        # Edit above keyword function renumbers its body (`##kw#1` to `##kw#2`); digests keep entry, so read must follow.
        renumbered(added::Expr)::Module = redirect_stderr(
            () -> Core.eval(
                Main,
                Expr(
                    :module,
                    true,
                    :RenumberedNames,
                    Expr(:block, added, :(kw(x::Int; by::Int=1) = x + by)),
                ),
            ),
            devnull,
        )
        body_name(mod::Module)::Symbol =
            only(name for name in names(mod; all=true) if startswith(String(name), "#kw#"))
        entry_data(mod::Module)::Vector{Any} = Any[
            Tuple{Type,Type}[(Tuple{typeof(getglobal(mod, body_name(mod))),Int}, Int)],
            GlobalRef(mod, body_name(mod)),
        ]
        before = renumbered(Expr(:block))
        kept = invokelatest(Cache.serialized, invokelatest(entry_data, before))
        after = renumbered(:(first_kw(x::Int; step::Int=2) = x * step))
        @test invokelatest(body_name, before) == Symbol("#kw#1")
        @test invokelatest(body_name, after) == Symbol("#kw#2")
        @test invokelatest(
            Cache.deserialized, Vector{Any}, IOBuffer(kept), nothing, Cache.Roots()
        ) == invokelatest(entry_data, after)
        # Rank that load lacks fails loud: digests should have dropped entry.
        redirect_stderr(() -> Core.eval(Main, :(module RenumberedNames end)), devnull)
        @test_throws ErrorException invokelatest(
            Cache.deserialized, Vector{Any}, IOBuffer(kept), nothing, Cache.Roots()
        )
    end

    @testset "prune" begin
        mktempdir() do directory
            names = [bytes2hex(rand(RandomDevice(), UInt8, 16)) for _ in 1:3]
            for name in names
                write(joinpath(directory, name), fill(0x01, 10))
                sleep(0.05)
            end
            mkpath(joinpath(directory, "library"))
            write(joinpath(directory, "staging"), fill(0x01, 100))
            # Hit makes entry new: oldest entry goes first.
            touch(joinpath(directory, names[1]))
            Cache.prune!(directory, 25)
            @test sort!(readdir(directory)) ==
                sort!([names[1], names[3], "library", "staging"])
            # Newest entry stays past limit.
            Cache.prune!(directory, 0)
            @test sort!(readdir(directory)) == sort!([names[1], "library", "staging"])
        end
    end

    @testset "cached analysis" begin
        mktempdir(@__DIR__; prefix=".jl_") do scratch
            cache, directory = joinpath(scratch, "cache"), joinpath(scratch, "scripts")
            # Own Project.toml keeps test directory, which holds `cache`, out of key.
            write_files(
                directory,
                "Project.toml" => "[deps]\n",
                "a.jl" => "total = 1.0\ntotal ≈ 0\n",
            )
            checked = realpath(directory)
            @test isnothing(
                Corset.Engine.cached(directory, Flags(), cache, Base.load_path())
            )
            @test length(Corset.Engine.check(directory; cache).diagnostics) == 1
            settings, stored = Corset.Engine.cached(
                directory, Flags(), cache, Base.load_path()
            )
            @test settings.confidence == Corset.Facts.Confidence.definite &&
                stored.files == [joinpath(checked, "a.jl")]
            @test isnothing(
                Corset.Engine.cached(
                    directory, Flags(; deny_warnings=true), cache, Base.load_path()
                ),
            )
            # Stored analysis serves check: entry with no diagnostics hides finding. Entry is named by key.
            entry = only(readdir(cache; join=true))
            key = readline(entry)
            @test entry == Cache.entry(cache, key)
            Cache.store!(
                cache,
                key,
                key,
                Corset.Engine.Analysis(
                    checked,
                    stored.files,
                    Corset.Engine.PlainDiagnostic[],
                    Corset.Baseline.PlainKey[],
                    Corset.Engine.PlainDiagnostic[],
                    Corset.Facts.BlindSpot{String}[],
                );
                root=checked,
            )
            @test isempty(Corset.Engine.check(directory; cache).diagnostics)
            @test Corset.Engine.baseline(directory; cache) == 0
            write(joinpath(directory, "a.jl"), "total = 1.0\ntotal ≈ 0\n\n")
            @test length(Corset.Engine.check(directory; cache).diagnostics) == 1
            @test length(readdir(cache)) == 2
        end
        # Copy of project in other directory takes entry of original, with paths below copy.
        mktempdir() do scratch
            cache, original, copied = joinpath.(scratch, ["cache", "original", "copied"])
            write_files(
                original, "Project.toml" => "[deps]\n", "a.jl" => "total = 1.0\ntotal ≈ 0\n"
            )
            found = Corset.Engine.check(original; cache).diagnostics
            cp(original, copied)
            moved = realpath(copied)
            _, stored = something(
                Corset.Engine.cached(copied, Flags(), cache, Base.load_path())
            )
            @test stored.root == moved && stored.files == [joinpath(moved, "a.jl")]
            @test only(stored.leveled).finding.primary.span.file == joinpath(moved, "a.jl")
            relocated = Corset.Engine.check(copied; cache).diagnostics
            @test [diagnostic.finding.message for diagnostic in relocated] == [diagnostic.finding.message for diagnostic in found]
            @test length(readdir(cache)) == 1
        end
    end

    @testset "command line" begin
        mktempdir(@__DIR__; prefix=".jl_") do scratch
            cache, directory = joinpath(scratch, "cache"), joinpath(scratch, "scripts")
            write_files(
                directory,
                "Project.toml" => "[deps]\n",
                "a.jl" => "total = 1.0\ntotal ≈ 0\n",
            )
            code, out, err = cached_corset(cache, "check", directory)
            @test code == 1 &&
                occursin("approx-zero", out) &&
                startswith(
                    err,
                    "corset: no cached analysis of $directory; first run can be slow, later runs reuse it\ncorset: stage ",
                )
            @test cached_corset(cache, "check", directory) == (code, out, "")
            @test cached_corset(cache, "check", directory, "--format", "json")[2] ==
                corset("check", directory, "--format", "json")[2]
            # `--no-cache` reads and writes nothing.
            other = joinpath(scratch, "other")
            write_files(
                other, "Project.toml" => "[deps]\n", "a.jl" => "total = 1.0\ntotal ≈ 0\n"
            )
            entries = readdir(cache)
            uncached_code, uncached_out, uncached_err = cached_corset(
                cache, "check", other, "--no-cache"
            )
            @test (uncached_code, uncached_out) == (code, out) &&
                only_stage_starts(uncached_err)
            @test readdir(cache) == entries
            # Fix through cache matches fix without it.
            fixed, plain = cached_corset(cache, "fix", directory), corset("fix", other)
            @test fixed[1:2] == plain[1:2] &&
                read(joinpath(directory, "a.jl"), String) ==
                  read(joinpath(other, "a.jl"), String)
        end
        # Rerun after edit takes facts of unchanged files from method store. New method drops only summaries that call its function.
        entry = "\"\"\"Package with two files.\"\"\"\nmodule Stored\ninclude(\"a.jl\")\ninclude(\"b.jl\")\nend\n"
        first_part, second_part = "first_part(x::Real) = x + 1\n",
        "second_part(x::Real) = x * 2\nthird_part(x::Real) = first_part(x)\n"
        with_package(
            @__DIR__,
            "Stored",
            "src/Stored.jl" => entry,
            "src/a.jl" => first_part,
            "src/b.jl" => second_part,
        ) do package
            mktempdir(@__DIR__; prefix=".jl_") do cache
                @test first(cached_corset(cache, "check", package)) == 0
                checked, store_entry = realpath(package),
                Corset.Engine.method_entry(realpath(package))
                key, b = readline(Cache.entry(cache, store_entry)),
                joinpath(realpath(package), "src", "b.jl")
                salsa, inference = Corset.Inference.Salsa, Corset.Inference
                store = salsa.load(
                    IOBuffer(
                        something(
                            Cache.lookup(
                                Vector{UInt8}, cache, store_entry, key; root=nothing
                            ),
                        ),
                    );
                    version=inference.STORE_VERSION,
                )
                # Summaries of `b.jl` that claim failing call show store serves facts: `fake` for `second_part`, `faker` for `third_part`.
                span = Corset.Facts.Span(b, 1, 11, Corset.Facts.Precision.exact)
                # Fakes keep inputs of their method, so edit in lines of `second_part` drops its fake. File scope keeps span in place.
                reads_first = salsa.InputKey{typeof(inference.name_meaning)}((
                    "call Stored.first_part",
                ))
                for held in values(
                    salsa.storage(store).derived_function_maps[salsa.DerivedKey{
                        typeof(inference.unit_summary!),Tuple{String}
                    }],
                )
                    source = first(held.value)
                    source.path == "@root/src/b.jl" || continue
                    fake = Corset.Facts.FailingCall(
                        span,
                        span,
                        reads_first in held.dependencies ? "faker" : "fake",
                        Corset.Facts.Confidence.definite,
                    )
                    bytes = Cache.serialized(
                        Corset.Inference.Inferred(
                            Union{},
                            Tuple{Type,Type}[],
                            Type[],
                            [1 => fake],
                            nothing,
                            Pair{Corset.Facts.Span,Type}[],
                            true,
                            false,
                            Corset.Facts.Disruption[],
                            Corset.Facts.HardArray[],
                            Corset.Facts.NarrowingLoss[],
                            Corset.Facts.StatefulIterate[],
                            Corset.Facts.ElementValues[],
                            Type[],
                        ),
                    )
                    held.value = (
                        inference.Source(source.path, inference.Scope.file, source.digest),
                        bytes,
                    )
                end
                forged = IOBuffer()
                salsa.save(forged, store; version=inference.STORE_VERSION)
                Cache.store!(cache, store_entry, key, take!(forged); root=nothing)
                # New method of `first_part` and new function: `third_part` infers again, `second_part` keeps its summary.
                # Rerun in process keeps loaded module (`Base.require`), so new lines run in it at their file lines.
                # Rerun of old line would overwrite its method (`method-overwrite`).
                added, a = "first_part(x::Int) = x - 1\nunrelated(x::Int) = x\n",
                joinpath(checked, "src", "a.jl")
                write(a, first_part * added)
                include_string(
                    Base.root_module(Base.identify_package("Stored")), "\n" * added, a
                )
                rerun = cached_corset(cache, "check", package)[2]
                @test occursin("call to `fake` never succeeds", rerun) &&
                    !occursin("call to `faker` never succeeds", rerun)
                write(b, replace(second_part, "x * 2" => "x * 3"))
                @test first(cached_corset(cache, "check", package)) == 0
                rm(Cache.entry(cache, store_entry))
                write(b, second_part)
                @test first(cached_corset(cache, "check", package, "--no-cache")) == 0 &&
                    Cache.cold(cache, store_entry)
            end
        end
        # Package run: blind spots and load problems come back from cache.
        # Load skips include in branch, so it stays blind spot; import rules skip module at that include.
        skipped = "skipped 2 (import rules skip module: 1, include with computed path: 1)"
        computed = "\"\"\"Package with computed include.\"\"\"\nmodule Cached\nif get(ENV, \"CORSET_PART\", \"\") == \"1\"\n    include(string(\"part\", \".jl\"))\nend\nend\n"
        with_package(
            @__DIR__,
            "Cached",
            "src/Cached.jl" => computed,
            "src/part.jl" => "part_value = 1\n",
        ) do package
            mktempdir(@__DIR__; prefix=".jl_") do cache
                first = cached_corset(cache, "check", package)
                @test occursin(skipped, first[2]) &&
                    cached_corset(cache, "check", package) == (first[1], first[2], "")
            end
            # `--timings` on cold cache times store reads and writes too; hit times lookup only.
            mktempdir(@__DIR__; prefix=".jl_") do cache
                cold = cached_corset(cache, "check", package, "--timings")
                # Effects engine is off by default: no library summaries read or written.
                stages = [
                    "cache lookup",
                    "discovery",
                    "cache lookup",
                    "package load",
                    "method store read",
                    "inference",
                    "method store write",
                    "external",
                    "rules",
                    "cache write",
                ]
                @test occursin(skipped, cold[2])
                @test timing_rows(cold[3]) == stages
                # Store run counts units after inference stage; cold store infers each unit.
                @test occursin(
                    r"^corset: inference units 0 stored, \d+ new \([\d.]+ s\), 0 record \(0\.000 s\), 0 same \(0\.000 s\), 0 changed \(0\.000 s\), \d+ entryless \([\d.]+ s\)$"m,
                    cold[3],
                )
                @test timing_rows(cached_corset(cache, "check", package, "--timings")[3]) ==
                    ["cache lookup"]
                # `--effects` misses entry of default run: it reads stored and shipped library summaries and writes library
                # file. Repeat hits own entry.
                effects_stages = [
                    "cache lookup",
                    "discovery",
                    "cache lookup",
                    "package load",
                    "method store read",
                    "library read",
                    "shipped library read",
                    "inference",
                    EFFECTS_ROWS...,
                    "method store update",
                    "lifecycle",
                    "method store write",
                    "library write",
                    "external",
                    "rules",
                    "cache write",
                ]
                @test timing_rows(
                    cached_corset(cache, "check", package, "--timings", "--effects")[3]
                ) == effects_stages
                @test timing_rows(
                    cached_corset(cache, "check", package, "--timings", "--effects")[3]
                ) == ["cache lookup"]
            end
        end
    end
end

# Workload stores sample check, then reads it back under key of Corset `src`. Parallel workers write coverage files
# into `src` when they stop, so key holds only in serial phase.
@testset "package workload" begin
    @test isnothing(Corset.package_workload())
    # Sample code must run: inference stops at call that always throws, so package image keeps less.
    sample = Corset.PackageSample
    @test sample.area(sample.Disk(2)) ≈ 4π
    @test sample.arithmetic(1.5, 2) isa Real
    @test sample.integers(7, 2) isa Integer
    @test sample.reductions([1, 2, 3]) == 39
    @test length(sample.transforms([3.0, -1.0], 2)) == 10
    @test sample.matrices([1 2; 3 4]) == 20
    @test sample.apply(abs, -1) == 3
    @test sample.describe(1.234) == "value: 1.23 of Float64"
    @test collect(sample.Countdown(3)) == [3, 2, 1]
    @test sample.Ones(2) == [1.0, 1.0]
    @test length(sample.literals()) == 13
    # Every literal value type JuliaSyntax produces appears in sample, so workload compiles each literal lookup.
    path = joinpath(pkgdir(Corset), "src", "PackageSample.jl")
    tree =
        Corset.Syntax.parse_file(path, read(path, String), Corset.Facts.Role.package).tree
    spelled = Set(
        typeof(node.val) for
        node in Corset.Facts.descendants(tree) if Corset.Syntax.JS.is_literal(node)
    )
    @test [
        Int64,
        Int128,
        BigInt,
        UInt8,
        UInt16,
        UInt32,
        UInt64,
        UInt128,
        Float32,
        Float64,
        Bool,
        Char,
        String,
    ] ⊆ spelled
end
