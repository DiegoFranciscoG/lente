//! Things worth a look that static analysis can notice without knowing the
//! format: addresses stored as text, other formats embedded in the file and
//! regions that look compressed or encrypted. They are observations, not
//! verdicts.

const std = @import("std");
const Allocator = std.mem.Allocator;
const entropy = @import("entropy.zig");
const magic = @import("magic.zig");
const strings = @import("strings.zig");

pub const Kind = enum { url, embedded_format, high_entropy };

pub const Finding = struct {
    kind: Kind,
    offset: u64,
    length: u64,
    /// Short description, allocated with the allocator given to `scan`.
    detail: []const u8,
};

pub const Options = struct {
    entropy_block_bytes: usize,
    high_entropy_bits: f64,
    /// Findings kept per kind; a file full of matches is summarised by the first ones.
    max_per_kind: usize,
    /// Signatures shorter than this match by chance too often to be reported.
    min_signature_bytes: usize = 4,
    /// Longest URL text kept as detail.
    max_detail_bytes: usize = 200,
};

const url_prefixes = [_][]const u8{ "http://", "https://", "ftp://" };

/// Returns the findings ordered by offset. The caller owns the slice and
/// every `detail`; an arena makes that trivial.
pub fn scan(gpa: Allocator, bytes: []const u8, options: Options) Allocator.Error![]Finding {
    var found: std.ArrayList(Finding) = .empty;
    errdefer {
        for (found.items) |finding| gpa.free(finding.detail);
        found.deinit(gpa);
    }

    try scanUrls(gpa, &found, bytes, options);
    try scanEmbedded(gpa, &found, bytes, options);
    try scanEntropy(gpa, &found, bytes, options);

    std.mem.sort(Finding, found.items, {}, lessThan);
    return found.toOwnedSlice(gpa);
}

fn lessThan(_: void, a: Finding, b: Finding) bool {
    if (a.offset != b.offset) return a.offset < b.offset;
    return @intFromEnum(a.kind) < @intFromEnum(b.kind);
}

fn add(gpa: Allocator, found: *std.ArrayList(Finding), kind: Kind, offset: u64, length: u64, detail: []const u8) Allocator.Error!void {
    const owned = try gpa.dupe(u8, detail);
    errdefer gpa.free(owned);
    try found.append(gpa, .{ .kind = kind, .offset = offset, .length = length, .detail = owned });
}

fn scanUrls(gpa: Allocator, found: *std.ArrayList(Finding), bytes: []const u8, options: Options) Allocator.Error!void {
    var count: usize = 0;
    var it: strings.Iterator = .init(bytes, .{ .min_chars = 8, .utf16le = false });
    while (it.next()) |string| {
        const text = bytes[@intCast(string.offset)..][0..@intCast(string.length)];
        for (url_prefixes) |prefix| {
            var from: usize = 0;
            while (std.mem.findPos(u8, text, from, prefix)) |at| {
                if (count == options.max_per_kind) return;
                // The address runs until the first character that cannot be part of one.
                var end = at + prefix.len;
                while (end < text.len and isUrlChar(text[end])) end += 1;
                from = end;
                if (end == at + prefix.len) continue;
                const shown = text[at..@min(end, at + options.max_detail_bytes)];
                try add(gpa, found, .url, string.offset + at, end - at, shown);
                count += 1;
            }
        }
    }
}

fn isUrlChar(byte: u8) bool {
    return switch (byte) {
        'a'...'z', 'A'...'Z', '0'...'9' => true,
        '-', '.', '_', '~', ':', '/', '?', '#', '[', ']', '@', '!', '$', '&', '\'', '(', ')', '*', '+', ',', ';', '=', '%' => true,
        else => false,
    };
}

fn scanEmbedded(gpa: Allocator, found: *std.ArrayList(Finding), bytes: []const u8, options: Options) Allocator.Error!void {
    var count: usize = 0;
    for (magic.table) |signature| {
        if (signature.offset != 0 or signature.signature.len < options.min_signature_bytes) continue;
        // Offset zero is the type of the file itself, not something embedded.
        var from: usize = 1;
        while (std.mem.findPos(u8, bytes, from, signature.signature)) |at| {
            if (count == options.max_per_kind) return;
            try add(gpa, found, .embedded_format, at, signature.signature.len, signature.name);
            count += 1;
            from = at + 1;
        }
    }
}

fn scanEntropy(gpa: Allocator, found: *std.ArrayList(Finding), bytes: []const u8, options: Options) Allocator.Error!void {
    var count: usize = 0;
    var region_start: ?u64 = null;
    var region_end: u64 = 0;
    var region_peak: f64 = 0;

    var it: entropy.BlockIterator = .init(bytes, options.entropy_block_bytes);
    while (true) {
        const block = it.next();
        // A short last block cannot reach a high entropy and is not judged.
        const high = if (block) |b| b.length == it.block_size and b.bits >= options.high_entropy_bits else false;
        if (high) {
            if (region_start == null) {
                region_start = block.?.offset;
                region_peak = 0;
            }
            region_end = block.?.offset + block.?.length;
            region_peak = @max(region_peak, block.?.bits);
        } else if (region_start) |start| {
            // Neighbouring high blocks are reported as one region.
            if (count == options.max_per_kind) return;
            var detail: [48]u8 = undefined;
            const text = std.fmt.bufPrint(&detail, "up to {d:.2} bits per byte", .{region_peak}) catch unreachable;
            try add(gpa, found, .high_entropy, start, region_end - start, text);
            count += 1;
            region_start = null;
        }
        if (block == null) break;
    }
}

const test_options: Options = .{ .entropy_block_bytes = 256, .high_entropy_bits = 7.0, .max_per_kind = 8 };

fn freeFindings(gpa: Allocator, findings: []Finding) void {
    for (findings) |finding| gpa.free(finding.detail);
    gpa.free(findings);
}

test "addresses stored as text are found with their extent" {
    const gpa = std.testing.allocator;
    const data = "\x00\x01see https://example.test/path?x=1 and\x00ftp://files.example.test\x00http://\x00";
    const findings = try scan(gpa, data, test_options);
    defer freeFindings(gpa, findings);

    try std.testing.expectEqual(@as(usize, 2), findings.len);
    try std.testing.expectEqual(Kind.url, findings[0].kind);
    try std.testing.expectEqual(@as(u64, 6), findings[0].offset);
    try std.testing.expectEqualStrings("https://example.test/path?x=1", findings[0].detail);
    try std.testing.expectEqual(@as(u64, findings[0].detail.len), findings[0].length);
    try std.testing.expectEqualStrings("ftp://files.example.test", findings[1].detail);
}

test "other formats inside the file are reported, the file's own type is not" {
    const gpa = std.testing.allocator;
    const data = "\x7fELF" ++ "padding....." ++ "\x89PNG\r\n\x1a\n" ++ "more" ++ "PK\x03\x04" ++ "\x1f\x8b";
    const findings = try scan(gpa, data, test_options);
    defer freeFindings(gpa, findings);

    try std.testing.expectEqual(@as(usize, 2), findings.len);
    try std.testing.expectEqualStrings("png", findings[0].detail);
    try std.testing.expectEqual(@as(u64, 16), findings[0].offset);
    try std.testing.expectEqualStrings("zip", findings[1].detail);
    // The two-byte gzip signature is too short to be reported.
}

test "blocks of high entropy are merged into regions" {
    const gpa = std.testing.allocator;
    var data: [256 * 5]u8 = @splat(0);
    // Blocks 1 and 2 hold every byte value once: 8 bits per byte.
    for (data[256..768], 0..) |*byte, index| byte.* = @truncate(index);
    // Block 4 too, separated from the others by a block of zeros.
    for (data[1024..1280], 0..) |*byte, index| byte.* = @truncate(index *% 7);

    const findings = try scan(gpa, &data, test_options);
    defer freeFindings(gpa, findings);
    try std.testing.expectEqual(@as(usize, 2), findings.len);
    try std.testing.expectEqual(Kind.high_entropy, findings[0].kind);
    try std.testing.expectEqual(@as(u64, 256), findings[0].offset);
    try std.testing.expectEqual(@as(u64, 512), findings[0].length);
    try std.testing.expectEqualStrings("up to 8.00 bits per byte", findings[0].detail);
    try std.testing.expectEqual(@as(u64, 1024), findings[1].offset);
    try std.testing.expectEqual(@as(u64, 256), findings[1].length);
}

test "the number of findings per kind is capped" {
    const gpa = std.testing.allocator;
    var options = test_options;
    options.max_per_kind = 3;
    const data = "http://a.test http://b.test http://c.test http://d.test http://e.test";
    const findings = try scan(gpa, data, options);
    defer freeFindings(gpa, findings);
    try std.testing.expectEqual(@as(usize, 3), findings.len);
}

test "plain data has no findings" {
    const gpa = std.testing.allocator;
    const findings = try scan(gpa, "just some ordinary text without anything special", test_options);
    defer freeFindings(gpa, findings);
    try std.testing.expectEqual(@as(usize, 0), findings.len);
}
