//! Shared helpers of the integration tests: an engine with the shipped maps
//! and builders for synthetic files in the two sample formats.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const lente = @import("lente_engine");

pub const samples = @import("samples");

const shipped_maps = [_]struct { label: []const u8, source: []const u8 }{
    .{ .label = "mfmt.lua", .source = @embedFile("map_mfmt") },
    .{ .label = "larc.lua", .source = @embedFile("map_larc") },
    .{ .label = "elf.lua", .source = @embedFile("map_elf") },
};

/// An engine with the three maps of the repository loaded.
pub fn engineWithMaps(gpa: Allocator) !*lente.Engine {
    const engine = try lente.Engine.init(gpa, lente.default_limits);
    errdefer engine.deinit();
    for (shipped_maps) |map| {
        _ = engine.loadMap(map.label, map.source) catch |err| {
            std.debug.print("{s} did not load: {s}\n", .{ map.label, engine.loadError() });
            return err;
        };
    }
    return engine;
}

pub fn readFile(gpa: Allocator, io: Io, path: []const u8) ![]u8 {
    return Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
}

fn appendInt(list: *std.ArrayList(u8), gpa: Allocator, comptime T: type, value: T) !void {
    var buffer: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &buffer, value, .little);
    try list.appendSlice(gpa, &buffer);
}

/// A well-formed MFMT image whose pixels follow a simple pattern.
pub fn mfmt(gpa: Allocator, version: u16, width: u32, height: u32, channels: u8) ![]u8 {
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(gpa);
    try list.appendSlice(gpa, "MFMT");
    try appendInt(&list, gpa, u16, version);
    try appendInt(&list, gpa, u32, width);
    try appendInt(&list, gpa, u32, height);
    if (version >= 2) try list.append(gpa, channels);
    const per_pixel: usize = if (version >= 2) channels else 1;
    const count = @as(usize, width) * height * per_pixel;
    try list.ensureUnusedCapacity(gpa, count);
    for (0..count) |index| list.appendAssumeCapacity(@truncate(index *% 7));
    return list.toOwnedSlice(gpa);
}

pub const LarcEntry = struct {
    name: []const u8,
    /// 0 raw data, 1 MFMT image.
    kind: u8,
    data: []const u8,
};

/// A well-formed LARC archive: directory first, then the data of each entry.
pub fn larc(gpa: Allocator, flags: u8, entries: []const LarcEntry) ![]u8 {
    var directory_size: usize = 8;
    for (entries) |entry| directory_size += 1 + entry.name.len + 1 + 4 + 4;

    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(gpa);
    try list.appendSlice(gpa, "LARC");
    try list.append(gpa, 1);
    try list.append(gpa, flags);
    try appendInt(&list, gpa, u16, @intCast(entries.len));

    var data_offset = directory_size;
    for (entries) |entry| {
        try list.append(gpa, @intCast(entry.name.len));
        try list.appendSlice(gpa, entry.name);
        try list.append(gpa, entry.kind);
        try appendInt(&list, gpa, u32, @intCast(data_offset));
        try appendInt(&list, gpa, u32, @intCast(entry.data.len));
        data_offset += entry.data.len;
    }
    for (entries) |entry| try list.appendSlice(gpa, entry.data);
    return list.toOwnedSlice(gpa);
}

/// Checks, through /proc/self/maps, that the page holding `bytes` is mapped
/// readable and not writable. This is the operating system's view of the
/// mapping, not ours.
pub fn expectMappedReadOnly(gpa: Allocator, io: Io, bytes: []const u8) !void {
    const address = @intFromPtr(bytes.ptr);
    // Files under /proc report a size of zero: they must be read as a stream.
    const maps = try Io.Dir.cwd().openFile(io, "/proc/self/maps", .{});
    defer maps.close(io);
    var buffer: [4096]u8 = undefined;
    var reader: Io.File.Reader = .initStreaming(maps, io, &buffer);
    const listing = try reader.interface.allocRemaining(gpa, .unlimited);
    defer gpa.free(listing);

    var lines = std.mem.splitScalar(u8, listing, '\n');
    while (lines.next()) |line| {
        // "start-end perms offset dev inode path"
        const dash = std.mem.findScalar(u8, line, '-') orelse continue;
        const space = std.mem.findScalar(u8, line, ' ') orelse continue;
        if (dash > space or line.len < space + 5) continue;
        const start = std.fmt.parseInt(usize, line[0..dash], 16) catch continue;
        const end = std.fmt.parseInt(usize, line[dash + 1 .. space], 16) catch continue;
        if (address < start or address >= end) continue;

        const permissions = line[space + 1 ..][0..4];
        try std.testing.expectEqual(@as(u8, 'r'), permissions[0]);
        try std.testing.expectEqual(@as(u8, '-'), permissions[1]);
        return;
    }
    std.debug.print("no mapping contains address 0x{x} ({d} bytes of /proc/self/maps read)\n", .{ address, listing.len });
    return error.TestMappingNotFound;
}
