//! T-08: disassembly is read-only. The code comes from a file mapped without
//! write permission, so a write anywhere on this path would not merely fail a
//! check: the process would be killed.

const std = @import("std");
const testing = std.testing;
const Io = std.Io;
const core = @import("lente_core");
const lente = @import("lente_engine");
const disasm = @import("lente_disasm");
const support = @import("support.zig");
const samples = support.samples;

test "T-08: disassembling a function leaves the file and its mapping untouched" {
    const gpa = testing.allocator;
    const io = testing.io;
    const cases = [_]struct { path: []const u8, arch: disasm.Arch }{
        .{ .path = samples.sample_x86_64, .arch = .x86_64 },
        .{ .path = samples.sample_aarch64, .arch = .aarch64 },
    };

    for (cases) |case| {
        const before = try support.readFile(gpa, io, case.path);
        defer gpa.free(before);

        var target = try core.Target.open(io, Io.Dir.cwd(), case.path);
        defer target.close(io);
        const engine = try support.engineWithMaps(gpa);
        defer engine.deinit();
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const result = try engine.parse(arena.allocator(), "elf", target.bytes);
        try testing.expectEqual(lente.Status.ok, result.status);

        const function = result.root.find("functions.lente_sample_checksum") orelse return error.TestExpectedField;
        try testing.expectEqualStrings(@tagName(case.arch), function.detail.?);
        const code = target.bytes[@intCast(function.offset)..][0..@intCast(function.length)];

        // The operating system itself says these pages cannot be written.
        try support.expectMappedReadOnly(gpa, io, code);

        var disassembler: disasm.Disassembler = try .init(case.arch, code, function.address);
        defer disassembler.deinit();
        var instructions: usize = 0;
        var decoded: usize = 0;
        var returns = false;
        while (disassembler.next()) |instruction| {
            // Every instruction is a view into the mapped file, not a copy.
            const start = @intFromPtr(instruction.bytes.ptr);
            try testing.expect(start >= @intFromPtr(code.ptr) and start + instruction.bytes.len <= @intFromPtr(code.ptr) + code.len);
            try testing.expectEqual(function.address + decoded, instruction.address);
            if (std.mem.eql(u8, instruction.mnemonic, "ret")) returns = true;
            instructions += 1;
            decoded += instruction.bytes.len;
        }
        try testing.expect(instructions > 0);
        try testing.expectEqual(code.len, decoded);
        try testing.expect(returns);

        // Same bytes in memory and on disk as before.
        try testing.expectEqualSlices(u8, before, target.bytes);
        const after = try support.readFile(gpa, io, case.path);
        defer gpa.free(after);
        try testing.expectEqualSlices(u8, before, after);
    }
}

test "code the map marks for an architecture is what the disassembler gets" {
    const gpa = testing.allocator;
    const io = testing.io;
    var target = try core.Target.open(io, Io.Dir.cwd(), samples.sample_object);
    defer target.close(io);
    const engine = try support.engineWithMaps(gpa);
    defer engine.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const result = try engine.parse(arena.allocator(), "elf", target.bytes);

    // The whole .text section of the object decodes without leftovers.
    const text = result.root.find("code.text") orelse return error.TestExpectedField;
    const code = target.bytes[@intCast(text.offset)..][0..@intCast(text.length)];
    var sink_buffer: [1024]u8 = undefined;
    var sink: Io.Writer.Discarding = .init(&sink_buffer);
    const summary = try disasm.write(&sink.writer, disasm.Arch.parse(text.detail.?).?, code, text.address, .{});
    try testing.expectEqual(@as(u64, code.len), summary.decoded);
    try testing.expect(summary.instructions > 0);
}
