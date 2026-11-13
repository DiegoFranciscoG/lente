//! Smoke test for the LENTE toolchain (phase F1).
//!
//! Proves three things with the pinned versions: Lua embeds in Zig inside a
//! restricted state, a sample ELF compiled in this repository is read strictly
//! read-only, and Capstone disassembles one of its functions.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;

const disasm = @import("disasm.zig");
const sandbox = @import("sandbox.zig");

const usage_text =
    \\usage:
    \\  lente-smoke versions
    \\  lente-smoke sandbox <check.lua> <runaway.lua>
    \\  lente-smoke disasm <symbol> <elf-file>
    \\
;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer: Io.File.Writer = .init(.stdout(), init.io, &stdout_buffer);
    const out = &stdout_writer.interface;
    defer out.flush() catch {};

    if (args.len == 2 and std.mem.eql(u8, args[1], "versions")) {
        try out.print("zig      {s}\n", .{builtin.zig_version_string});
        try sandbox.printVersion(init.gpa, out);
        try disasm.printVersion(out);
    } else if (args.len == 4 and std.mem.eql(u8, args[1], "sandbox")) {
        try sandbox.run(init.gpa, init.io, out, args[2], args[3]);
    } else if (args.len == 4 and std.mem.eql(u8, args[1], "disasm")) {
        try disasm.run(init.io, out, args[2], args[3]);
    } else {
        std.debug.print("{s}", .{usage_text});
        return error.InvalidArguments;
    }
}
