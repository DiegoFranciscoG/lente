const std = @import("std");
const manifest = @import("build.zig.zon");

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

    const test_step = b.step("test", "Run every test");

    // ---- core: read-only file loading and the basic views -----------------
    const core = b.addModule("lente_core", .{
        .root_source_file = b.path("src/core/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    addTests(b, test_step, "test-core", "Run the file core tests", core);

    // ---- engine: Lua maps in a sandbox, independent of everything else ------
    const zlua = b.dependency("zlua", .{
        .target = target,
        .optimize = optimize,
        .lang = .lua55,
    });
    const engine = b.addModule("lente_engine", .{
        .root_source_file = b.path("src/engine/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "zlua", .module = zlua.module("zlua") },
        },
    });
    engine.addOptions("build_options", options);
    addTests(b, test_step, "test-engine", "Run the map engine tests", engine);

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
        },
    });
    addMaps(b, exe_module);
    const exe = b.addExecutable(.{ .name = "lente", .root_module = exe_module });
    b.installArtifact(exe);
    addTests(b, test_step, "test-cli", "Run the command-line tests", exe_module);

    // ---- integration tests: the numbered project tests -------------------------
    const integration = b.createModule(.{
        .root_source_file = b.path("tests/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "lente_core", .module = core },
            .{ .name = "lente_engine", .module = engine },
        },
    });
    integration.addOptions("samples", sample_paths);
    addMaps(b, integration);
    addTests(b, test_step, "test-integration", "Run the integration tests", integration);

    // ---- T-05: the ELF map against readelf --------------------------------------
    const elf_check = b.addSystemCommand(&.{"sh"});
    elf_check.addFileArg(b.path("tests/elf/compare-readelf.sh"));
    elf_check.addArtifactArg(exe);
    for (sample_artifacts) |artifact| elf_check.addArtifactArg(artifact);
    b.step("elf-check", "Compare the ELF map with readelf on the sample targets").dependOn(&elf_check.step);
}

fn addMaps(b: *std.Build, module: *std.Build.Module) void {
    for (map_names) |name| {
        module.addAnonymousImport(b.fmt("map_{s}", .{name}), .{
            .root_source_file = b.path(b.fmt("maps/{s}.lua", .{name})),
        });
    }
}

fn addTests(
    b: *std.Build,
    all: *std.Build.Step,
    name: []const u8,
    description: []const u8,
    module: *std.Build.Module,
) void {
    const tests = b.addTest(.{ .name = name, .root_module = module });
    const run = b.addRunArtifact(tests);
    b.step(name, description).dependOn(&run.step);
    all.dependOn(&run.step);
}
