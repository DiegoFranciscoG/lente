//! The canvas of the workshop: a grid of cells, each with one character and
//! a style. Everything is drawn here first, so what the workshop shows can be
//! checked in tests without a terminal.

const std = @import("std");
const Allocator = std.mem.Allocator;
const theme = @import("theme.zig");

pub const Style = struct {
    role: theme.Role = .text,
    surface: theme.Surface = .base,
    bold: bool = false,
    reverse: bool = false,
};

pub const Cell = struct {
    /// One character, as UTF-8.
    glyph: [4]u8 = .{ ' ', 0, 0, 0 },
    len: u3 = 1,
    style: Style = .{},

    pub fn text(cell: *const Cell) []const u8 {
        return cell.glyph[0..cell.len];
    }
};

pub const Frame = struct {
    gpa: Allocator,
    width: u16 = 0,
    height: u16 = 0,
    cells: []Cell = &.{},

    pub fn init(gpa: Allocator) Frame {
        return .{ .gpa = gpa };
    }

    pub fn deinit(frame: *Frame) void {
        frame.gpa.free(frame.cells);
        frame.* = undefined;
    }

    pub fn resize(frame: *Frame, width: u16, height: u16) Allocator.Error!void {
        const count = @as(usize, width) * height;
        if (count != frame.cells.len) frame.cells = try frame.gpa.realloc(frame.cells, count);
        frame.width = width;
        frame.height = height;
        frame.clear(.{});
    }

    pub fn clear(frame: *Frame, style: Style) void {
        @memset(frame.cells, .{ .style = style });
    }

    pub fn at(frame: *const Frame, col: u16, row: u16) ?*Cell {
        if (col >= frame.width or row >= frame.height) return null;
        return &frame.cells[@as(usize, row) * frame.width + col];
    }

    /// Puts one character at a position; positions outside the frame are ignored.
    pub fn put(frame: *Frame, col: u16, row: u16, glyph: []const u8, style: Style) void {
        const cell = frame.at(col, row) orelse return;
        const length = @min(glyph.len, 4);
        cell.* = .{ .len = @intCast(@max(length, 1)), .style = style };
        if (length == 0) return;
        @memcpy(cell.glyph[0..length], glyph[0..length]);
    }

    /// Repeats one character along a row.
    pub fn fill(frame: *Frame, col: u16, row: u16, count: u16, glyph: []const u8, style: Style) void {
        var index: u16 = 0;
        while (index < count) : (index += 1) frame.put(col +| index, row, glyph, style);
    }

    /// Writes text from a position, using at most `max_cols` columns, and
    /// returns how many it used. Control characters and bytes that are not
    /// UTF-8 become '?': nothing read from a file reaches the terminal raw.
    pub fn write(frame: *Frame, col: u16, row: u16, string: []const u8, style: Style, max_cols: u16) u16 {
        var used: u16 = 0;
        var index: usize = 0;
        while (index < string.len and used < max_cols) {
            const first = string[index];
            const length: usize = std.unicode.utf8ByteSequenceLength(first) catch 0;
            const valid = length > 0 and index + length <= string.len and
                std.unicode.utf8ValidateSlice(string[index .. index + length]);
            if (!valid or first < 0x20 or first == 0x7F) {
                frame.put(col +| used, row, "?", style);
                index += 1;
            } else {
                frame.put(col +| used, row, string[index .. index + length], style);
                index += length;
            }
            used += 1;
        }
        return used;
    }

    /// The frame as plain text, one line per row with trailing spaces
    /// removed. For tests and for saving what the workshop shows.
    pub fn toText(frame: *const Frame, gpa: Allocator) Allocator.Error![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        var row: u16 = 0;
        while (row < frame.height) : (row += 1) {
            const line_start = out.items.len;
            var col: u16 = 0;
            while (col < frame.width) : (col += 1) try out.appendSlice(gpa, frame.at(col, row).?.text());
            const trimmed = std.mem.trimEnd(u8, out.items[line_start..], " ");
            out.shrinkRetainingCapacity(line_start + trimmed.len);
            try out.append(gpa, '\n');
        }
        return out.toOwnedSlice(gpa);
    }
};

test "text is written cell by cell and clipped to its room" {
    var frame: Frame = .init(std.testing.allocator);
    defer frame.deinit();
    try frame.resize(10, 3);

    try std.testing.expectEqual(@as(u16, 5), frame.write(0, 0, "LENTE", .{}, 10));
    try std.testing.expectEqual(@as(u16, 4), frame.write(2, 1, "clipped", .{ .role = .accent }, 4));
    // Multi-byte characters take one cell each.
    try std.testing.expectEqual(@as(u16, 3), frame.write(0, 2, "añ│", .{}, 10));
    // Writing past the right edge is ignored, not wrapped.
    _ = frame.write(8, 2, "xyz", .{}, 10);

    const text = try frame.toText(std.testing.allocator);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings("LENTE\n  clip\nañ│     xy\n", text);
    try std.testing.expectEqual(theme.Role.accent, frame.at(2, 1).?.style.role);
    try std.testing.expectEqual(@as(?*Cell, null), frame.at(10, 0));
}

test "nothing raw from a file reaches the terminal" {
    var frame: Frame = .init(std.testing.allocator);
    defer frame.deinit();
    try frame.resize(12, 1);
    // An escape sequence, a stray continuation byte and a truncated character.
    _ = frame.write(0, 0, "a\x1b[2Jb\x80c\xc3", .{}, 12);
    const text = try frame.toText(std.testing.allocator);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings("a?[2Jb?c?\n", text);
}

test "fill and resize" {
    var frame: Frame = .init(std.testing.allocator);
    defer frame.deinit();
    try frame.resize(4, 2);
    frame.fill(0, 1, 9, "─", .{ .role = .border });
    try frame.resize(4, 2);
    frame.fill(1, 0, 2, "─", .{ .role = .border });
    const text = try frame.toText(std.testing.allocator);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings(" ──\n\n", text);
}
