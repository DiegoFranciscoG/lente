//! Shannon entropy of byte sequences, in bits per byte (0 to 8).
//! H = -sum(p_i * log2(p_i)) over the 256 possible byte values.

const std = @import("std");

pub fn histogram(bytes: []const u8) [256]u64 {
    var counts: [256]u64 = @splat(0);
    for (bytes) |byte| counts[byte] += 1;
    return counts;
}

pub fn ofHistogram(counts: *const [256]u64, total: u64) f64 {
    if (total == 0) return 0;
    const total_f: f64 = @floatFromInt(total);
    var bits: f64 = 0;
    for (counts) |count| {
        if (count == 0) continue;
        const p = @as(f64, @floatFromInt(count)) / total_f;
        bits -= p * @log2(p);
    }
    return bits;
}

pub fn shannon(bytes: []const u8) f64 {
    const counts = histogram(bytes);
    return ofHistogram(&counts, bytes.len);
}

pub const Block = struct {
    offset: u64,
    length: u64,
    bits: f64,
};

/// Walks the input in fixed-size blocks; the last one may be shorter.
pub const BlockIterator = struct {
    bytes: []const u8,
    block_size: usize,
    offset: usize = 0,

    pub fn init(bytes: []const u8, block_size: usize) BlockIterator {
        return .{ .bytes = bytes, .block_size = @max(block_size, 1) };
    }

    pub fn next(it: *BlockIterator) ?Block {
        if (it.offset >= it.bytes.len) return null;
        const end = @min(it.offset + it.block_size, it.bytes.len);
        const block: Block = .{
            .offset = it.offset,
            .length = end - it.offset,
            .bits = shannon(it.bytes[it.offset..end]),
        };
        it.offset = end;
        return block;
    }
};

test "constant data has no entropy" {
    const zeros: [512]u8 = @splat(0);
    try std.testing.expectEqual(@as(f64, 0), shannon(&zeros));
    try std.testing.expectEqual(@as(f64, 0), shannon(""));
}

test "every byte value once is the maximum, 8 bits" {
    var all: [256]u8 = undefined;
    for (&all, 0..) |*byte, index| byte.* = @intCast(index);
    try std.testing.expectApproxEqAbs(@as(f64, 8), shannon(&all), 1e-12);
}

test "two equally likely values are one bit" {
    try std.testing.expectApproxEqAbs(@as(f64, 1), shannon("ABABABAB"), 1e-12);
}

test "blocks cover the input exactly once" {
    var data: [1000]u8 = undefined;
    for (&data, 0..) |*byte, index| byte.* = @truncate(index);
    var it: BlockIterator = .init(&data, 256);
    var covered: u64 = 0;
    var blocks: usize = 0;
    while (it.next()) |block| {
        try std.testing.expectEqual(covered, block.offset);
        try std.testing.expect(block.bits >= 0 and block.bits <= 8);
        covered += block.length;
        blocks += 1;
    }
    try std.testing.expectEqual(@as(u64, 1000), covered);
    try std.testing.expectEqual(@as(usize, 4), blocks);
}
