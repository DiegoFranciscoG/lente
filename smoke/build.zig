const std = @import("std");
const Translator = @import("translate_c").Translator;

/// Sample targets we own: compiled here from samples/checksum.c so the smoke
/// test never has to touch a third-party binary.
const sample_targets = [_]struct { name: []const u8, arch: std.Target.Cpu.Arch }{
    .{ .name = "sample-x86_64", .arch = .x86_64 },
    .{ .name = "sample-aarch64", .arch = .aarch64 },
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Lua is compiled from the pinned upstream sources and linked statically.
    const zlua = b.dependency("zlua", .{
        .target = target,
        .optimize = optimize,
        .lang = .lua55,
    });

    // Capstone is built outside this script as a static library; its headers
    // are translated at build time from the same install prefix.
    const capstone_prefix = b.option(
        []const u8,
        "capstone",
        "Install prefix of the static Capstone library (default: /usr/local)",
    ) orelse "/usr/local";
    const translate_c = b.dependency("translate_c", .{});
    const capstone: Translator = .init(translate_c, .{
        .c_source_file = b.path("src/capstone.h"),
        .target = target,
        .optimize = optimize,
        .link_system_libs = &.{
            .{ .name = "capstone", .options = .{ .preferred_link_mode = .static } },
        },
    });
    capstone.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ capstone_prefix, "include" }) });
    capstone.mod.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ capstone_prefix, "lib" }) });

    const exe = b.addExecutable(.{
        .name = "lente-smoke",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "zlua", .module = zlua.module("zlua") },
                .{ .name = "capstone", .module = capstone.mod },
            },
        }),
    });
    b.installArtifact(exe);

    // The ELF lookup has no C dependencies, so its tests build on their own.
    const unit_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/elf_symbol.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);

    for (sample_targets) |sample_target| {
        const sample = b.addExecutable(.{
            .name = sample_target.name,
            .root_module = b.createModule(.{
                .target = b.resolveTargetQuery(.{
                    .cpu_arch = sample_target.arch,
                    .os_tag = .linux,
                    .abi = .musl,
                }),
                .optimize = .ReleaseSmall,
                .link_libc = true,
                // The symbol table is what lets the smoke test find the function.
                .strip = false,
            }),
        });
        sample.root_module.addCSourceFile(.{
            .file = b.path("samples/checksum.c"),
            .flags = &.{"-std=c11"},
        });
        b.installArtifact(sample);
    }
}
