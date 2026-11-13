const std = @import("std");
const Writer = std.Io.Writer;

pub const Options = struct {
    bytes_per_line: u8 = 16,
    /// Offset of `bytes[0]` inside the file, for the address column.
    base_offset: u64 = 0,
};

pub fn isPrintable(byte: u8) bool {
    return byte >= 0x20 and byte <= 0x7E;
}

/// Writes the classic three-column dump: offset, hexadecimal bytes and text.
pub fn write(out: *Writer, bytes: []const u8, options: Options) Writer.Error!void {
    const width: usize = @max(options.bytes_per_line, 1);
    var offset: usize = 0;
    while (offset < bytes.len) : (offset += width) {
        const end = @min(offset + width, bytes.len);
        try writeLine(out, options.base_offset + offset, bytes[offset..end], width);
    }
}

pub fn writeLine(out: *Writer, address: u64, line: []const u8, width: usize) Writer.Error!void {
    try out.print("{X:0>8}  ", .{address});
    for (0..width) |index| {
        if (index < line.len) {
            try out.print("{X:0>2} ", .{line[index]});
        } else {
            try out.writeAll("   ");
        }
        // A wider gap in the middle makes long lines easier to scan.
        if (index + 1 == width / 2) try out.writeByte(' ');
    }
    try out.writeAll(" |");
    for (line) |byte| try out.writeByte(if (isPrintable(byte)) byte else '.');
    try out.writeAll("|\n");
}

test "a full line shows offset, bytes and text" {
    var buffer: [256]u8 = undefined;
    var out: Writer = .fixed(&buffer);
    try write(&out, "LENTE\x00\x7f\xff", .{ .bytes_per_line = 8 });
    try std.testing.expectEqualStrings(
        "00000000  4C 45 4E 54  45 00 7F FF  |LENTE...|\n",
        out.buffered(),
    );
}

test "a short last line stays aligned" {
    var buffer: [256]u8 = undefined;
    var out: Writer = .fixed(&buffer);
    try write(&out, "ABCDEFGHIJ", .{ .bytes_per_line = 8, .base_offset = 0x1000 });
    try std.testing.expectEqualStrings(
        "00001000  41 42 43 44  45 46 47 48  |ABCDEFGH|\n" ++
            "00001008  49 4A                     |IJ|\n",
        out.buffered(),
    );
}

test "no input, no output" {
    var buffer: [16]u8 = undefined;
    var out: Writer = .fixed(&buffer);
    try write(&out, "", .{});
    try std.testing.expectEqual(@as(usize, 0), out.buffered().len);
}
