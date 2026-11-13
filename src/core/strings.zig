//! Extraction of printable strings, as ASCII and as UTF-16LE.

const std = @import("std");

pub const Encoding = enum { ascii, utf16le };

pub const Found = struct {
    offset: u64,
    /// Length in bytes (twice the character count for UTF-16).
    length: u64,
    encoding: Encoding,

    pub fn chars(found: Found) u64 {
        return switch (found.encoding) {
            .ascii => found.length,
            .utf16le => found.length / 2,
        };
    }
};

/// Printable ASCII plus tab, the same set `strings(1)` accepts.
pub fn isText(byte: u8) bool {
    return (byte >= 0x20 and byte <= 0x7E) or byte == '\t';
}

pub const Options = struct {
    min_chars: u32 = 4,
    ascii: bool = true,
    utf16le: bool = true,
};

/// Yields the strings of both encodings in ascending offset order.
pub const Iterator = struct {
    bytes: []const u8,
    options: Options,
    ascii_pos: usize = 0,
    wide_pos: usize = 0,
    pending_ascii: ?Found = null,
    pending_wide: ?Found = null,

    pub fn init(bytes: []const u8, options: Options) Iterator {
        var copy = options;
        copy.min_chars = @max(copy.min_chars, 1);
        return .{ .bytes = bytes, .options = copy };
    }

    pub fn next(it: *Iterator) ?Found {
        if (it.pending_ascii == null and it.options.ascii) it.pending_ascii = it.nextAscii();
        if (it.pending_wide == null and it.options.utf16le) it.pending_wide = it.nextWide();

        const ascii = it.pending_ascii orelse {
            defer it.pending_wide = null;
            return it.pending_wide;
        };
        const wide = it.pending_wide orelse {
            it.pending_ascii = null;
            return ascii;
        };
        if (wide.offset < ascii.offset) {
            it.pending_wide = null;
            return wide;
        }
        it.pending_ascii = null;
        return ascii;
    }

    fn nextAscii(it: *Iterator) ?Found {
        const bytes = it.bytes;
        var pos = it.ascii_pos;
        while (pos < bytes.len) {
            if (!isText(bytes[pos])) {
                pos += 1;
                continue;
            }
            var end = pos;
            while (end < bytes.len and isText(bytes[end])) end += 1;
            const start = pos;
            pos = end;
            if (end - start >= it.options.min_chars) {
                it.ascii_pos = pos;
                return .{ .offset = start, .length = end - start, .encoding = .ascii };
            }
        }
        it.ascii_pos = pos;
        return null;
    }

    fn nextWide(it: *Iterator) ?Found {
        const bytes = it.bytes;
        var pos = it.wide_pos;
        while (pos + 1 < bytes.len) {
            if (!(isText(bytes[pos]) and bytes[pos + 1] == 0)) {
                pos += 1;
                continue;
            }
            var end = pos;
            while (end + 1 < bytes.len and isText(bytes[end]) and bytes[end + 1] == 0) end += 2;
            const start = pos;
            pos = end;
            if ((end - start) / 2 >= it.options.min_chars) {
                it.wide_pos = pos;
                return .{ .offset = start, .length = end - start, .encoding = .utf16le };
            }
        }
        it.wide_pos = bytes.len;
        return null;
    }
};

test "finds ASCII runs of the minimum length" {
    var it: Iterator = .init("\x00\x01abc\x00LENTE\xff\xfehello world\x00", .{ .utf16le = false });
    const first = it.next().?;
    try std.testing.expectEqual(@as(u64, 6), first.offset);
    try std.testing.expectEqual(@as(u64, 5), first.length);
    const second = it.next().?;
    try std.testing.expectEqual(@as(u64, 13), second.offset);
    try std.testing.expectEqual(@as(u64, 11), second.length);
    try std.testing.expectEqual(@as(?Found, null), it.next());
}

test "finds UTF-16LE strings" {
    const data = "\xff\xffL\x00E\x00N\x00T\x00E\x00\x00\x00";
    var it: Iterator = .init(data, .{ .ascii = false });
    const found = it.next().?;
    try std.testing.expectEqual(Encoding.utf16le, found.encoding);
    try std.testing.expectEqual(@as(u64, 2), found.offset);
    try std.testing.expectEqual(@as(u64, 10), found.length);
    try std.testing.expectEqual(@as(u64, 5), found.chars());
    try std.testing.expectEqual(@as(?Found, null), it.next());
}

test "both encodings come out in offset order" {
    const data = "W\x00I\x00D\x00E\x00\x00\x00plain text\x00";
    var it: Iterator = .init(data, .{});
    try std.testing.expectEqual(Encoding.utf16le, it.next().?.encoding);
    const ascii = it.next().?;
    try std.testing.expectEqual(Encoding.ascii, ascii.encoding);
    try std.testing.expectEqual(@as(u64, 10), ascii.offset);
    try std.testing.expectEqual(@as(?Found, null), it.next());
}

test "a run at the very end of the input is reported" {
    var it: Iterator = .init("\x00tail", .{ .utf16le = false });
    try std.testing.expectEqual(@as(u64, 1), it.next().?.offset);
    try std.testing.expectEqual(@as(?Found, null), it.next());
}

test "fuzz: every string reported lies inside the input" {
    try std.testing.fuzz({}, fuzzStrings, .{});
}

fn fuzzStrings(_: void, smith: *std.testing.Smith) !void {
    var buffer: [256]u8 = undefined;
    const len = smith.slice(&buffer);
    var it: Iterator = .init(buffer[0..len], .{ .min_chars = smith.valueRangeAtMost(u32, 1, 8) });
    var last: u64 = 0;
    while (it.next()) |found| {
        try std.testing.expect(found.offset >= last);
        try std.testing.expect(found.offset + found.length <= len);
        last = found.offset;
    }
}
