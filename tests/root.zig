//! Integration tests: the numbered tests of the project, run against real
//! sample binaries and the maps shipped in the repository.
//!
//!   T-01 the original is never modified          this file
//!   T-02 the sandbox holds                       src/engine/tests.zig
//!   T-03 fuzzing without crashes or leaks        `zig build test --fuzz`
//!   T-04 offsets are correct                     this file and the engine tests
//!   T-05 the ELF map agrees with readelf         `zig build elf-check`
//!   T-06 conditions and computed arrays          this file and the engine tests
//!   T-07 maps can include maps                   this file and the engine tests
//!   T-08 disassembly never writes                disasm.zig and src/disasm/root.zig
//!   T-09 protected targets stop the analysis     this file, the engine and the database tests
//!   T-10 the engine works alone as a library     `zig build lib-check`
//!   T-11 JSON is reproducible                    this file and the engine tests
//!   T-12 50 MB in under two seconds              performance.zig

const std = @import("std");
const testing = std.testing;
const Io = std.Io;
const core = @import("lente_core");
const lente = @import("lente_engine");
const support = @import("support.zig");
const samples = support.samples;

test {
    _ = @import("elf.zig");
    _ = @import("disasm.zig");
}

fn expectClean(result: lente.Result) !void {
    if (result.failure) |failure| {
        std.debug.print("unexpected failure at 0x{X}: {s} ({s})\n", .{ failure.offset, failure.message, failure.where });
        return error.TestUnexpectedFailure;
    }
    try testing.expectEqual(lente.Status.ok, result.status);
}

fn expectField(root: *const lente.tree.Node, path: []const u8, offset: u64, length: u64) !*const lente.tree.Node {
    const node = root.find(path) orelse {
        std.debug.print("no field at '{s}'\n", .{path});
        return error.TestExpectedField;
    };
    try testing.expectEqual(offset, node.offset);
    try testing.expectEqual(length, node.length);
    return node;
}

fn toJson(gpa: std.mem.Allocator, result: lente.Result, bytes: []const u8) ![]u8 {
    var out: Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try lente.json.write(&out.writer, result, bytes, .{});
    return out.toOwnedSlice();
}

test "T-01: no operation modifies the file under analysis" {
    const gpa = testing.allocator;
    const io = testing.io;

    // Work on a copy of a real sample so the check owns the file it watches.
    const original = try support.readFile(gpa, io, samples.sample_x86_64);
    defer gpa.free(original);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "target.bin", .data = original });
    const before = try tmp.dir.statFile(io, "target.bin", .{});

    {
        var target = try core.Target.open(io, tmp.dir, "target.bin");
        defer target.close(io);
        const bytes = target.bytes;
        try support.expectMappedReadOnly(gpa, io, bytes);

        // Every view of the file core.
        var sink_buffer: [4096]u8 = undefined;
        var sink: Io.Writer.Discarding = .init(&sink_buffer);
        try core.hexdump.write(&sink.writer, bytes, .{});
        try testing.expect(core.entropy.shannon(bytes) > 0);
        var blocks: core.entropy.BlockIterator = .init(bytes, core.defaults.entropy_block_bytes);
        while (blocks.next()) |_| {}
        var strings: core.strings.Iterator = .init(bytes, .{});
        var string_count: usize = 0;
        while (strings.next()) |_| string_count += 1;
        try testing.expect(string_count > 0);
        var pattern = try core.search.Pattern.fromHex(gpa, "7F 45 4C 46");
        defer pattern.deinit(gpa);
        var matches: core.search.Iterator = .{ .bytes = bytes, .pattern = pattern };
        try testing.expectEqual(@as(?u64, 0), matches.next());
        _ = core.hash.sha256(bytes);
        _ = core.hash.crc32(bytes);
        try testing.expectEqualStrings("elf", core.magic.detect(bytes).?.name);
        try testing.expectEqual(@as(?core.protection.Stop, null), core.protection.check(bytes, .none));

        // The map engine and both of its outputs.
        const engine = try support.engineWithMaps(gpa);
        defer engine.deinit();
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const result = try engine.parse(arena.allocator(), "elf", bytes);
        try expectClean(result);
        try lente.json.write(&sink.writer, result, bytes, .{});
        try lente.render.writeTree(&sink.writer, result.root, bytes, .{});
        try lente.render.writePaths(&sink.writer, result.root, bytes);
    }

    const after_bytes = try tmp.dir.readFileAlloc(io, "target.bin", gpa, .unlimited);
    defer gpa.free(after_bytes);
    const after = try tmp.dir.statFile(io, "target.bin", .{});
    try testing.expectEqualSlices(u8, original, after_bytes);
    try testing.expectEqual(before.size, after.size);
    try testing.expect(std.meta.eql(before.mtime, after.mtime));
}

test "T-04: the MFMT map ties every field to its offset" {
    const gpa = testing.allocator;
    const engine = try support.engineWithMaps(gpa);
    defer engine.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();

    const image = try support.mfmt(gpa, 2, 3, 2, 3);
    defer gpa.free(image);
    const result = try engine.parse(arena.allocator(), "mfmt", image);
    try expectClean(result);

    try testing.expectEqualStrings("MFMT", (try expectField(result.root, "magic", 0, 4)).value.text);
    try testing.expectEqual(@as(u64, 2), (try expectField(result.root, "version", 4, 2)).value.unsigned);
    try testing.expectEqual(@as(u64, 3), (try expectField(result.root, "width", 6, 4)).value.unsigned);
    try testing.expectEqual(@as(u64, 2), (try expectField(result.root, "height", 10, 4)).value.unsigned);
    try testing.expectEqual(@as(u64, 3), (try expectField(result.root, "channels", 14, 1)).value.unsigned);
    const pixels = try expectField(result.root, "pixels", 15, 18);
    try testing.expectEqual(@as(u64, 18), pixels.count);
    try testing.expectEqual(@as(u64, image.len), pixels.end());
}

test "T-06: the same map follows the version of the file" {
    const gpa = testing.allocator;
    const engine = try support.engineWithMaps(gpa);
    defer engine.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();

    // Version 1 has no channels field: the pixels start one byte earlier.
    const v1 = try support.mfmt(gpa, 1, 4, 5, 0);
    defer gpa.free(v1);
    const first = try engine.parse(arena.allocator(), "mfmt", v1);
    try expectClean(first);
    try testing.expect(first.root.find("channels") == null);
    try testing.expectEqual(@as(u64, 20), (try expectField(first.root, "pixels", 14, 20)).count);

    const v2 = try support.mfmt(gpa, 2, 4, 5, 4);
    defer gpa.free(v2);
    const second = try engine.parse(arena.allocator(), "mfmt", v2);
    try expectClean(second);
    try testing.expectEqual(@as(u64, 80), (try expectField(second.root, "pixels", 15, 80)).count);
}

test "the MFMT map explains what is wrong with a bad file" {
    const gpa = testing.allocator;
    const engine = try support.engineWithMaps(gpa);
    defer engine.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();

    const image = try support.mfmt(gpa, 2, 8, 8, 1);
    defer gpa.free(image);

    // Cut short: the failure names the field, its offset and the map line.
    const truncated = try engine.parse(arena.allocator(), "mfmt", image[0 .. image.len - 10]);
    try testing.expectEqual(lente.Status.partial, truncated.status);
    try testing.expectEqual(lente.FailureKind.out_of_bounds, truncated.failure.?.kind);
    try testing.expectEqual(@as(u64, 15), truncated.failure.?.offset);
    try testing.expect(std.mem.find(u8, truncated.failure.?.message, "array 'pixels' needs 64 bytes but only 54 remain") != null);
    try testing.expect(std.mem.startsWith(u8, truncated.failure.?.where, "mfmt.lua:"));

    var broken: [32]u8 = undefined;
    @memcpy(&broken, image[0..32]);
    broken[4] = 9; // version
    const version = try engine.parse(arena.allocator(), "mfmt", &broken);
    try testing.expect(std.mem.find(u8, version.failure.?.message, "unsupported MFMT version 9") != null);

    @memcpy(&broken, image[0..32]);
    std.mem.writeInt(u32, broken[6..10], 70_000, .little); // width
    const huge = try engine.parse(arena.allocator(), "mfmt", &broken);
    try testing.expect(std.mem.find(u8, huge.failure.?.message, "at most 65535 pixels per side") != null);

    @memcpy(&broken, image[0..32]);
    broken[14] = 9; // channels
    const channels = try engine.parse(arena.allocator(), "mfmt", &broken);
    try testing.expect(std.mem.find(u8, channels.failure.?.message, "channels must be between 1 and 4") != null);
}

test "T-07: the LARC map hands its images to the MFMT map" {
    const gpa = testing.allocator;
    const engine = try support.engineWithMaps(gpa);
    defer engine.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();

    const image = try support.mfmt(gpa, 2, 2, 2, 1);
    defer gpa.free(image);
    const archive = try support.larc(gpa, 0, &.{
        .{ .name = "readme", .kind = 0, .data = "hello" },
        .{ .name = "tiles", .kind = 1, .data = image },
        .{ .name = "tail", .kind = 0, .data = "\x01\x02\x03" },
    });
    defer gpa.free(archive);

    const result = try engine.parse(arena.allocator(), "larc", archive);
    try expectClean(result);
    const root = result.root;

    try testing.expectEqual(@as(u64, 3), (try expectField(root, "entry_count", 6, 2)).value.unsigned);
    try testing.expectEqualStrings("readme", root.find("entries[0].name").?.value.text);
    try testing.expectEqualStrings("RAW", root.find("entries[0].kind").?.label.?);
    try testing.expectEqualStrings("MFMT", root.find("entries[1].kind").?.label.?);

    // Directory: 8 + (1+6+9) + (1+5+9) + (1+4+9) = 53 bytes, then the data.
    const data_start = 53;
    _ = try expectField(root, "entries[0].data", data_start, 5);
    const included = try expectField(root, "entries[1].image", data_start + 5, image.len);
    try testing.expectEqual(lente.tree.Kind.include, included.kind);
    try testing.expectEqualStrings("mfmt", included.detail.?);
    // Fields of the included map keep absolute offsets in the archive.
    _ = try expectField(root, "entries[1].image.magic", data_start + 5, 4);
    try testing.expectEqual(@as(u64, 2), (try expectField(root, "entries[1].image.width", data_start + 5 + 6, 4)).value.unsigned);
    try testing.expectEqual(@as(u64, 4), (try expectField(root, "entries[1].image.pixels", data_start + 5 + 15, 4)).count);
    _ = try expectField(root, "entries[2].data", data_start + 5 + image.len, 3);
}

test "an entry that points outside the archive is caught at its offset" {
    const gpa = testing.allocator;
    const engine = try support.engineWithMaps(gpa);
    defer engine.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();

    const archive = try support.larc(gpa, 0, &.{.{ .name = "a", .kind = 0, .data = "data" }});
    defer gpa.free(archive);
    // Corrupt the size of the only entry (the last four bytes of the directory).
    std.mem.writeInt(u32, archive[15..19], 4096, .little);

    const result = try engine.parse(arena.allocator(), "larc", archive);
    try testing.expectEqual(lente.Status.partial, result.status);
    try testing.expectEqual(lente.FailureKind.out_of_bounds, result.failure.?.kind);
    try testing.expectEqual(@as(u64, 19), result.failure.?.offset);
    try testing.expect(std.mem.find(u8, result.failure.?.message, "bytes 'data' needs 4096 bytes but only 4 remain") != null);
}

test "T-09: an archive that declares itself encrypted is not analysed" {
    const gpa = testing.allocator;
    const engine = try support.engineWithMaps(gpa);
    defer engine.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();

    const archive = try support.larc(gpa, 0x01, &.{.{ .name = "secret", .kind = 0, .data = "\x8a\x11\x5c\xf0" }});
    defer gpa.free(archive);

    const result = try engine.parse(arena.allocator(), "larc", archive);
    try testing.expectEqual(lente.Status.protected, result.status);
    try testing.expectEqual(lente.FailureKind.protected, result.failure.?.kind);
    try testing.expectEqualStrings("the archive declares its entries as encrypted", result.failure.?.message);
    // The analysis stopped at the flags: no entry was read.
    try testing.expectEqualStrings("ENCRYPTED", result.root.find("flags").?.label.?);
    try testing.expect(result.root.find("entry_count") == null);
    try testing.expect(result.root.find("entries") == null);
}

test "T-09: encrypted containers are stopped before any map runs" {
    const containers = [_][]const u8{
        "Salted__\x10\x32\x54\x76\x98\xba\xdc\xfe" ++ "\x8a\x11\x5c\xf0\x03\x99",
        "LUKS\xba\xbe\x00\x02" ++ "\x00\x00\x00\x00",
        "age-encryption.org/v1\n-> X25519 c2FtcGxl\n",
        "-----BEGIN PGP MESSAGE-----\n\nhQEMA7sample\n",
        "$ANSIBLE_VAULT;1.1;AES256\n61626364\n",
    };
    for (containers) |bytes| {
        const stop = core.protection.check(bytes, .none) orelse return error.TestExpectedStop;
        try testing.expectEqual(core.protection.State.encrypted, stop.state);
    }
    // And the analyst can stop any file by declaring it.
    const declared = core.protection.check("\x7fELF plain", .protected).?;
    try testing.expect(declared.declared);
}

test "T-11: two engines give byte-identical JSON for the same file" {
    const gpa = testing.allocator;
    const io = testing.io;
    const bytes = try support.readFile(gpa, io, samples.sample_dynamic);
    defer gpa.free(bytes);

    var outputs: [2][]u8 = undefined;
    for (&outputs) |*output| {
        const engine = try support.engineWithMaps(gpa);
        defer engine.deinit();
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const result = try engine.parse(arena.allocator(), "elf", bytes);
        try expectClean(result);
        output.* = try toJson(gpa, result, bytes);
    }
    defer for (outputs) |output| gpa.free(output);

    try testing.expectEqualStrings(outputs[0], outputs[1]);
    // Nothing of the host leaks into the output: no path, no time.
    try testing.expect(std.mem.find(u8, outputs[0], "sample-dynamic") == null);
    try testing.expect(std.mem.find(u8, outputs[0], "\"format\":\"lente-tree\"") != null);
}
