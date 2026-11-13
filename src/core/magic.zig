//! Detection of the file type by signature, from the table in `magic.zon`.

const std = @import("std");

pub const Signature = struct {
    name: []const u8,
    description: []const u8,
    offset: u64,
    signature: []const u8,
    /// Name of the map that parses this format, if LENTE ships one.
    map: ?[]const u8 = null,
};

pub const table: []const Signature = @import("magic.zon");

pub fn matches(bytes: []const u8, offset: u64, signature: []const u8) bool {
    const start = std.math.cast(usize, offset) orelse return false;
    if (start > bytes.len or bytes.len - start < signature.len) return false;
    return std.mem.eql(u8, bytes[start..][0..signature.len], signature);
}

pub fn detect(bytes: []const u8) ?*const Signature {
    for (table) |*entry| {
        if (matches(bytes, entry.offset, entry.signature)) return entry;
    }
    return null;
}

test "known signatures are recognised" {
    try std.testing.expectEqualStrings("elf", detect("\x7fELF\x02\x01\x01").?.name);
    try std.testing.expectEqualStrings("png", detect("\x89PNG\r\n\x1a\n\x00\x00").?.name);
    try std.testing.expectEqualStrings("zip", detect("PK\x03\x04rest").?.name);
    try std.testing.expectEqualStrings("gzip", detect("\x1f\x8b\x08").?.name);
    try std.testing.expectEqualStrings("sqlite", detect("SQLite format 3\x00....").?.name);
    try std.testing.expectEqualStrings("elf", detect("\x7fELF").?.map.?);
}

test "unknown or truncated data is not guessed" {
    try std.testing.expectEqual(@as(?*const Signature, null), detect(""));
    try std.testing.expectEqual(@as(?*const Signature, null), detect("\x7fEL"));
    try std.testing.expectEqual(@as(?*const Signature, null), detect("plain text"));
}

test "the table is well formed" {
    for (table, 0..) |entry, index| {
        try std.testing.expect(entry.name.len > 0);
        try std.testing.expect(entry.signature.len > 0);
        for (table[0..index]) |earlier| {
            try std.testing.expect(!std.mem.eql(u8, earlier.name, entry.name));
        }
    }
}
