//! Byte pattern search. A pattern is a list of bytes where any position may
//! be a wildcard, written as hexadecimal text: "7F 45 ?? 46".

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const ParseError = error{ EmptyPattern, InvalidPattern } || Allocator.Error;

pub const Pattern = struct {
    values: []u8,
    /// `true` where the byte must match; `false` is a wildcard.
    fixed: []bool,

    pub fn deinit(pattern: *Pattern, gpa: Allocator) void {
        gpa.free(pattern.values);
        gpa.free(pattern.fixed);
        pattern.* = undefined;
    }

    /// The pattern that matches `text` byte for byte.
    pub fn fromLiteral(gpa: Allocator, text: []const u8) ParseError!Pattern {
        if (text.len == 0) return error.EmptyPattern;
        const values = try gpa.dupe(u8, text);
        errdefer gpa.free(values);
        const fixed = try gpa.alloc(bool, text.len);
        @memset(fixed, true);
        return .{ .values = values, .fixed = fixed };
    }

    /// Parses "7F 45 ?? 46". Spaces are optional; "??" matches any byte.
    pub fn fromHex(gpa: Allocator, text: []const u8) ParseError!Pattern {
        var values: std.ArrayList(u8) = .empty;
        errdefer values.deinit(gpa);
        var fixed: std.ArrayList(bool) = .empty;
        errdefer fixed.deinit(gpa);

        var index: usize = 0;
        while (index < text.len) {
            const char = text[index];
            if (char == ' ' or char == '\t') {
                index += 1;
                continue;
            }
            if (index + 1 >= text.len) return error.InvalidPattern;
            const pair = text[index..][0..2];
            index += 2;
            if (std.mem.eql(u8, pair, "??")) {
                try values.append(gpa, 0);
                try fixed.append(gpa, false);
            } else {
                const byte = std.fmt.parseInt(u8, pair, 16) catch return error.InvalidPattern;
                try values.append(gpa, byte);
                try fixed.append(gpa, true);
            }
        }
        if (values.items.len == 0) return error.EmptyPattern;

        const owned_values = try values.toOwnedSlice(gpa);
        errdefer gpa.free(owned_values);
        return .{ .values = owned_values, .fixed = try fixed.toOwnedSlice(gpa) };
    }

    pub fn matchesAt(pattern: Pattern, bytes: []const u8, offset: usize) bool {
        if (offset > bytes.len or bytes.len - offset < pattern.values.len) return false;
        for (pattern.values, pattern.fixed, bytes[offset..][0..pattern.values.len]) |value, must_match, byte| {
            if (must_match and value != byte) return false;
        }
        return true;
    }
};

/// Yields the offset of every match, overlapping ones included.
pub const Iterator = struct {
    bytes: []const u8,
    pattern: Pattern,
    offset: usize = 0,

    pub fn next(it: *Iterator) ?u64 {
        const needed = it.pattern.values.len;
        while (it.offset <= it.bytes.len and it.bytes.len - it.offset >= needed) {
            const at = it.offset;
            it.offset += 1;
            if (it.pattern.matchesAt(it.bytes, at)) return at;
        }
        return null;
    }
};

test "literal patterns find every occurrence" {
    const gpa = std.testing.allocator;
    var pattern = try Pattern.fromLiteral(gpa, "ab");
    defer pattern.deinit(gpa);
    var it: Iterator = .{ .bytes = "abcabxab", .pattern = pattern };
    try std.testing.expectEqual(@as(?u64, 0), it.next());
    try std.testing.expectEqual(@as(?u64, 3), it.next());
    try std.testing.expectEqual(@as(?u64, 6), it.next());
    try std.testing.expectEqual(@as(?u64, null), it.next());
}

test "hex patterns accept wildcards" {
    const gpa = std.testing.allocator;
    var pattern = try Pattern.fromHex(gpa, "7F 45 ?? 46");
    defer pattern.deinit(gpa);
    var it: Iterator = .{ .bytes = "\x00\x7fELF\x7fEXF\x7fE", .pattern = pattern };
    try std.testing.expectEqual(@as(?u64, 1), it.next());
    try std.testing.expectEqual(@as(?u64, 5), it.next());
    try std.testing.expectEqual(@as(?u64, null), it.next());
}

test "overlapping matches are all reported" {
    const gpa = std.testing.allocator;
    var pattern = try Pattern.fromHex(gpa, "4141");
    defer pattern.deinit(gpa);
    var it: Iterator = .{ .bytes = "AAAA", .pattern = pattern };
    var count: usize = 0;
    while (it.next()) |_| count += 1;
    try std.testing.expectEqual(@as(usize, 3), count);
}

test "malformed patterns are rejected" {
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.EmptyPattern, Pattern.fromHex(gpa, "   "));
    try std.testing.expectError(error.EmptyPattern, Pattern.fromLiteral(gpa, ""));
    try std.testing.expectError(error.InvalidPattern, Pattern.fromHex(gpa, "7F 4"));
    try std.testing.expectError(error.InvalidPattern, Pattern.fromHex(gpa, "ZZ"));
    try std.testing.expectError(error.InvalidPattern, Pattern.fromHex(gpa, "?F"));
}

test "a pattern longer than the input never matches" {
    const gpa = std.testing.allocator;
    var pattern = try Pattern.fromLiteral(gpa, "longer");
    defer pattern.deinit(gpa);
    var it: Iterator = .{ .bytes = "long", .pattern = pattern };
    try std.testing.expectEqual(@as(?u64, null), it.next());
}
