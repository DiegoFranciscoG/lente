const std = @import("std");
const Io = std.Io;

/// A file under analysis.
///
/// It is opened read-only and mapped without write permission, and the bytes
/// are only ever handed out as `[]const u8`: there is no code path through
/// this type that can modify the original.
pub const Target = struct {
    file: Io.File,
    map: ?Io.File.MemoryMap,
    bytes: []const u8,

    pub fn open(io: Io, dir: Io.Dir, sub_path: []const u8) !Target {
        const file = try dir.openFile(io, sub_path, .{ .mode = .read_only, .allow_directory = false });
        errdefer file.close(io);

        const length = std.math.cast(usize, try file.length(io)) orelse return error.FileTooBig;
        // An empty file cannot be mapped; it is still a valid target.
        if (length == 0) return .{ .file = file, .map = null, .bytes = &.{} };

        const map = try Io.File.MemoryMap.create(io, file, .{
            .len = length,
            .protection = .{ .read = true, .write = false },
            .populate = false,
        });
        return .{ .file = file, .map = map, .bytes = map.memory };
    }

    pub fn close(target: *Target, io: Io) void {
        if (target.map) |*map| map.destroy(io);
        target.file.close(io);
        target.* = undefined;
    }
};

test "opens a file and exposes its bytes" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "sample.bin", .data = "LENTE\x00\x01\x02" });

    var target = try Target.open(io, tmp.dir, "sample.bin");
    defer target.close(io);
    try std.testing.expectEqualSlices(u8, "LENTE\x00\x01\x02", target.bytes);
}

test "an empty file is a valid target" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "empty.bin", .data = "" });

    var target = try Target.open(io, tmp.dir, "empty.bin");
    defer target.close(io);
    try std.testing.expectEqual(@as(usize, 0), target.bytes.len);
}

test "a directory is refused" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "folder");

    try std.testing.expectError(error.IsDir, Target.open(io, tmp.dir, "folder"));
}

test "a missing file is reported" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.testing.expectError(error.FileNotFound, Target.open(io, tmp.dir, "nope.bin"));
}
