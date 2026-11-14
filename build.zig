const std = @import("std");
const Translator = @import("translate_c").Translator;
const manifest = @import("build.zig.zon");

/// Capstone sources: the engine plus the two architectures LENTE reads.
const capstone_sources = [_][]const u8{
    "cs.c",
    "Mapping.c",
    "MCInst.c",
    "MCInstrDesc.c",
    "MCRegisterInfo.c",
    "SStream.c",
    "utils.c",
    "arch/X86/X86Disassembler.c",
    "arch/X86/X86DisassemblerDecoder.c",
    "arch/X86/X86IntelInstPrinter.c",
    "arch/X86/X86InstPrinterCommon.c",
    "arch/X86/X86Mapping.c",
    "arch/X86/X86Module.c",
    "arch/AArch64/AArch64BaseInfo.c",
    "arch/AArch64/AArch64Disassembler.c",
    "arch/AArch64/AArch64InstPrinter.c",
    "arch/AArch64/AArch64Mapping.c",
    "arch/AArch64/AArch64Module.c",
};
const capstone_flags = [_][]const u8{
    "-std=gnu99",
    "-DCAPSTONE_HAS_X86",
    "-DCAPSTONE_HAS_ARM64",
    "-DCAPSTONE_USE_SYS_DYN_MEM",
    // Intel syntax only: the AT&T printer is left out.
    "-DCAPSTONE_X86_ATT_DISABLE",
};

/// SQLite options, from the ones its documentation recommends
/// (https://www.sqlite.org/compile.html), plus no loadable extensions and
/// foreign keys on by default.
const sqlite_flags = [_][]const u8{
    "-DSQLITE_THREADSAFE=0",
    "-DSQLITE_DQS=0",
    "-DSQLITE_DEFAULT_MEMSTATUS=0",
    "-DSQLITE_LIKE_DOESNT_MATCH_BLOBS",
    "-DSQLITE_OMIT_DEPRECATED",
    "-DSQLITE_OMIT_SHARED_CACHE",
    "-DSQLITE_OMIT_LOAD_EXTENSION",
    "-DSQLITE_DEFAULT_FOREIGN_KEYS=1",
};

/// Example maps, embedded in the tool and available to the tests.
const map_names = [_][]const u8{ "mfmt", "larc", "elf" };

/// Sample targets compiled from samples/checksum.c. Between them they cover
/// both ELF classes, both byte orders, static and dynamic linking, and a
/// relocatable object.
const Sample = struct {
    name: []const u8,
    arch: std.Target.Cpu.Arch,
    abi: std.Target.Abi = .musl,
    object: bool = false,
};
const samples = [_]Sample{
    .{ .name = "sample-x86_64", .arch = .x86_64 },
    .{ .name = "sample-aarch64", .arch = .aarch64 },
    .{ .name = "sample-arm", .arch = .arm, .abi = .musleabihf },
    .{ .name = "sample-s390x", .arch = .s390x },
    .{ .name = "sample-mips", .arch = .mips, .abi = .musleabi },
    .{ .name = "sample-dynamic", .arch = .x86_64, .abi = .gnu },
    .{ .name = "sample-object", .arch = .x86_64, .object = true },
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const options = b.addOptions();
    options.addOption([]const u8, "version", manifest.version);

    var suite: Suite = .{ .b = b, .all = b.step("test", "Run every test") };

    // ---- core: read-only file loading and the basic views -----------------
    const core = b.addModule("lente_core", .{
        .root_source_file = b.path("src/core/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    suite.add("test-core", "Run the file core tests", core);

    // ---- engine: Lua maps in a sandbox, independent of everything else ------
    const zlua = b.dependency("zlua", .{
        .target = target,
        .optimize = optimize,
        .lang = .lua55,
    });
    const engine = engineModule(b, "lente_engine", zlua, target, optimize, options);
    suite.add("test-engine", "Run the map engine tests", engine);

    // ---- disasm: Capstone compiled from the pinned sources, read-only -----------
    const translate_c = b.dependency("translate_c", .{});
    const capstone_dep = b.dependency("capstone", .{});
    const capstone_lib = b.addLibrary(.{
        .name = "capstone",
        .linkage = .static,
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            // Third-party C is not built with our undefined-behaviour traps.
            .sanitize_c = .off,
        }),
    });
    capstone_lib.root_module.addIncludePath(capstone_dep.path("include"));
    capstone_lib.root_module.addCSourceFiles(.{
        .root = capstone_dep.path(""),
        .files = &capstone_sources,
        .flags = &capstone_flags,
    });
    const capstone_header: Translator = .init(translate_c, .{
        .c_source_file = b.path("src/disasm/capstone.h"),
        .target = target,
        .optimize = optimize,
    });
    capstone_header.addIncludePath(capstone_dep.path("include"));
    const disasm = b.addModule("lente_disasm", .{
        .root_source_file = b.path("src/disasm/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "capstone", .module = capstone_header.mod },
        },
    });
    disasm.linkLibrary(capstone_lib);
    suite.add("test-disasm", "Run the disassembler tests", disasm);

    // ---- db: SQLite compiled from the pinned amalgamation -----------------------
    const sqlite_dep = b.dependency("sqlite", .{});
    const sqlite_lib = b.addLibrary(.{
        .name = "sqlite3",
        .linkage = .static,
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .sanitize_c = .off,
        }),
    });
    sqlite_lib.root_module.addCSourceFile(.{ .file = sqlite_dep.path("sqlite3.c"), .flags = &sqlite_flags });
    const sqlite_header: Translator = .init(translate_c, .{
        .c_source_file = b.path("src/db/sqlite.h"),
        .target = target,
        .optimize = optimize,
    });
    sqlite_header.addIncludePath(sqlite_dep.path(""));
    const db = b.addModule("lente_db", .{
        .root_source_file = b.path("src/db/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "sqlite", .module = sqlite_header.mod },
        },
    });
    db.linkLibrary(sqlite_lib);
    db.addAnonymousImport("migration_v1", .{ .root_source_file = b.path("migrations/V1__initial_schema.sql") });
    db.addAnonymousImport("migration_v2", .{ .root_source_file = b.path("migrations/V2__lab.sql") });
    db.addAnonymousImport("seed_demo", .{ .root_source_file = b.path("seeds/demo.sql") });
    suite.add("test-db", "Run the project database tests", db);

    // ---- tui: the workshop; only terminal.zig knows about libvaxis ---------------
    const vaxis = b.dependency("vaxis", .{ .target = target, .optimize = optimize });
    const tui = b.addModule("lente_tui", .{
        .root_source_file = b.path("src/tui/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "lente_engine", .module = engine },
            .{ .name = "vaxis", .module = vaxis.module("vaxis") },
        },
    });
    suite.add("test-tui", "Run the workshop tests", tui);

    // ---- sample targets ------------------------------------------------------
    const sample_paths = b.addOptions();
    const samples_step = b.step("samples", "Build the sample targets into zig-out/samples");
    var sample_artifacts: [samples.len]*std.Build.Step.Compile = undefined;
    for (samples, &sample_artifacts) |sample, *artifact| {
        const module = b.createModule(.{
            .target = b.resolveTargetQuery(.{ .cpu_arch = sample.arch, .os_tag = .linux, .abi = sample.abi }),
            .optimize = .ReleaseSmall,
            .link_libc = !sample.object,
            // The symbol table is what lets the maps find the functions.
            .strip = false,
        });
        module.addCSourceFile(.{ .file = b.path("samples/checksum.c"), .flags = &.{"-std=c11"} });
        artifact.* = if (sample.object)
            b.addObject(.{ .name = sample.name, .root_module = module })
        else
            b.addExecutable(.{ .name = sample.name, .root_module = module });

        const install = b.addInstallFile(artifact.*.getEmittedBin(), b.fmt("samples/{s}", .{sample.name}));
        samples_step.dependOn(&install.step);

        const option_name = b.fmt("{s}", .{sample.name});
        std.mem.replaceScalar(u8, option_name, '-', '_');
        sample_paths.addOptionPath(option_name, artifact.*.getEmittedBin());
    }

    // ---- the command-line tool ----------------------------------------------
    const exe_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "lente_core", .module = core },
            .{ .name = "lente_engine", .module = engine },
            .{ .name = "lente_disasm", .module = disasm },
            .{ .name = "lente_db", .module = db },
            .{ .name = "lente_tui", .module = tui },
        },
    });
    addMaps(b, exe_module);
    const exe = b.addExecutable(.{ .name = "lente", .root_module = exe_module });
    b.installArtifact(exe);
    suite.add("test-cli", "Run the command-line tests", exe_module);

    // ---- integration tests: the numbered project tests -------------------------
    const integration = b.createModule(.{
        .root_source_file = b.path("tests/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "lente_core", .module = core },
            .{ .name = "lente_engine", .module = engine },
            .{ .name = "lente_disasm", .module = disasm },
        },
    });
    integration.addOptions("samples", sample_paths);
    addMaps(b, integration);
    suite.add("test-integration", "Run the integration tests", integration);

    // ---- T-05: the ELF map against readelf --------------------------------------
    const elf_check = b.addSystemCommand(&.{"sh"});
    elf_check.addFileArg(b.path("tests/elf/compare-readelf.sh"));
    elf_check.addArtifactArg(exe);
    for (sample_artifacts) |artifact| elf_check.addArtifactArg(artifact);
    b.step("elf-check", "Compare the ELF map with readelf on the sample targets").dependOn(&elf_check.step);

    // ---- the engine as a library, and the two programs that embed it -----------------
    const library = b.addLibrary(.{
        .name = "lente",
        .linkage = .static,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/capi.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "lente_engine", .module = engine },
            },
        }),
    });
    b.installArtifact(library);
    b.installArtifact(zlua.artifact("lua"));
    b.installFile("lib/include/lente.h", "include/lente.h");

    const example_c = b.addExecutable(.{
        .name = "minimal",
        .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }),
    });
    example_c.root_module.addCSourceFile(.{
        .file = b.path("lib/examples/minimal.c"),
        .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" },
    });
    example_c.root_module.addIncludePath(b.path("lib/include"));
    example_c.root_module.linkLibrary(library);

    const example_zig = b.addExecutable(.{
        .name = "minimal-zig",
        .root_module = b.createModule(.{
            .root_source_file = b.path("lib/examples/minimal.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "lente_engine", .module = engine },
            },
        }),
    });

    // T-10: both examples against the tool, with nothing but the engine linked.
    const lib_check = b.addSystemCommand(&.{"sh"});
    lib_check.addFileArg(b.path("tests/lib/check.sh"));
    lib_check.addArtifactArg(example_c);
    lib_check.addArtifactArg(example_zig);
    lib_check.addArtifactArg(exe);
    lib_check.addFileArg(b.path("maps/mfmt.lua"));
    lib_check.addFileArg(b.path("samples/tiles.mfmt"));
    b.step("lib-check", "Check the engine embedded in the example programs").dependOn(&lib_check.step);

    // ---- T-12: performance, always measured on an optimised build ---------------------
    const fast_zlua = b.dependency("zlua", .{ .target = target, .optimize = .ReleaseSafe, .lang = .lua55 });
    const bench = b.addExecutable(.{
        .name = "bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/perf/bench.zig"),
            .target = target,
            .optimize = .ReleaseSafe,
            .imports = &.{
                .{ .name = "lente_core", .module = b.createModule(.{
                    .root_source_file = b.path("src/core/root.zig"),
                    .target = target,
                    .optimize = .ReleaseSafe,
                }) },
                .{ .name = "lente_engine", .module = engineModule(b, null, fast_zlua, target, .ReleaseSafe, options) },
            },
        }),
    });
    addMaps(b, bench.root_module);
    const run_bench = b.addRunArtifact(bench);
    run_bench.has_side_effects = true;
    b.step("perf", "T-12: parse 50 MB with a typical map in under two seconds").dependOn(&run_bench.step);

    // ---- end-to-end checks of the command line --------------------------------------
    const cli_check = b.addSystemCommand(&.{"sh"});
    cli_check.addFileArg(b.path("tests/cli/check.sh"));
    cli_check.addArtifactArg(exe);
    for (sample_artifacts) |artifact| cli_check.addArtifactArg(artifact);
    cli_check.addDirectoryArg(b.path("lab"));
    b.step("cli-check", "Run the end-to-end checks of the lente command").dependOn(&cli_check.step);

    // ---- coverage: kcov over the tests and the end-to-end checks ------------------------
    // kcov reads the debug information LLVM writes, so these copies use it.
    const coverage = b.addSystemCommand(&.{"sh"});
    coverage.addFileArg(b.path("tests/coverage/run.sh"));
    const report = coverage.addOutputDirectoryArg("coverage");
    coverage.addDirectoryArg(b.path("src"));
    coverage.addArtifactArg(b.addExecutable(.{ .name = "lente", .root_module = exe_module, .use_llvm = true }));
    coverage.addFileArg(b.path("tests/cli/check.sh"));
    coverage.addDirectoryArg(b.path("lab"));
    coverage.addArg("--tests");
    for (suite.modules.items) |entry| {
        coverage.addArtifactArg(b.addTest(.{ .name = entry.name, .root_module = entry.module, .use_llvm = true }));
    }
    coverage.addArg("--samples");
    for (sample_artifacts) |artifact| coverage.addArtifactArg(artifact);
    coverage.has_side_effects = true;
    const install_report = b.addInstallDirectory(.{ .source_dir = report, .install_dir = .prefix, .install_subdir = "coverage" });
    b.step("coverage", "Measure line coverage with kcov (needs ptrace, see tests/coverage/run.sh)").dependOn(&install_report.step);
}

/// The map engine and the Lua it embeds. The performance test builds a
/// second copy with optimisations on, whatever the rest of the build uses.
/// With a name the module is public, so other packages can import it.
fn engineModule(
    b: *std.Build,
    name: ?[]const u8,
    zlua: *std.Build.Dependency,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
    options: *std.Build.Step.Options,
) *std.Build.Module {
    const create_options: std.Build.Module.CreateOptions = .{
        .root_source_file = b.path("src/engine/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "zlua", .module = zlua.module("zlua") },
        },
    };
    const module = if (name) |public| b.addModule(public, create_options) else b.createModule(create_options);
    module.addOptions("build_options", options);
    return module;
}

fn addMaps(b: *std.Build, module: *std.Build.Module) void {
    for (map_names) |name| {
        module.addAnonymousImport(b.fmt("map_{s}", .{name}), .{
            .root_source_file = b.path(b.fmt("maps/{s}.lua", .{name})),
        });
    }
}

/// Every test binary of the build, kept so the coverage step can build its
/// own copies of them.
const Suite = struct {
    b: *std.Build,
    all: *std.Build.Step,
    modules: std.ArrayList(Entry) = .empty,

    const Entry = struct { name: []const u8, module: *std.Build.Module };

    fn add(suite: *Suite, name: []const u8, description: []const u8, module: *std.Build.Module) void {
        const b = suite.b;
        const tests = b.addTest(.{ .name = name, .root_module = module });
        const run = b.addRunArtifact(tests);
        b.step(name, description).dependOn(&run.step);
        suite.all.dependOn(&run.step);
        suite.modules.append(b.allocator, .{ .name = name, .module = module }) catch @panic("out of memory");
    }
};
