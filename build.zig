const std = @import("std");
const manifest = @import("build.zig.zon");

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
