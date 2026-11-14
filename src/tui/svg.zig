//! Saves a frame as an SVG image with the colours of a theme: a picture of
//! exactly what the workshop shows, made without a terminal or a screenshot.

const std = @import("std");
const Writer = std.Io.Writer;
const Frame = @import("frame.zig").Frame;
const Cell = @import("frame.zig").Cell;
const theme = @import("theme.zig");

const cell_width = 9;
const cell_height = 19;
const baseline = 14;
const margin = 12;
const font = "ui-monospace, 'SF Mono', 'Cascadia Mono', 'JetBrains Mono', Menlo, Consolas, 'DejaVu Sans Mono', monospace";

fn hex(out: *Writer, rgb: [3]u8) Writer.Error!void {
    try out.print("#{X:0>2}{X:0>2}{X:0>2}", .{ rgb[0], rgb[1], rgb[2] });
}

fn escape(out: *Writer, text: []const u8) Writer.Error!void {
    for (text) |byte| switch (byte) {
        '<' => try out.writeAll("&lt;"),
        '>' => try out.writeAll("&gt;"),
        '&' => try out.writeAll("&amp;"),
        else => try out.writeByte(byte),
    };
}

/// Foreground and background of a cell, with reverse already applied.
fn colors(cell: *const Cell, palette: *const theme.Theme) struct { fg: [3]u8, bg: [3]u8 } {
    const fg = palette.of(cell.style.role).rgb;
    const bg = palette.surface(cell.style.surface).rgb;
    return if (cell.style.reverse) .{ .fg = bg, .bg = fg } else .{ .fg = fg, .bg = bg };
}

pub fn write(out: *Writer, frame: *const Frame, palette: *const theme.Theme, title: []const u8) Writer.Error!void {
    const width = @as(u32, frame.width) * cell_width + 2 * margin;
    const height = @as(u32, frame.height) * cell_height + 2 * margin;
    try out.print(
        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 {d} {d}\" role=\"img\" aria-label=\"",
        .{ width, height },
    );
    try escape(out, title);
    try out.writeAll("\">\n  <rect width=\"100%\" height=\"100%\" rx=\"10\" fill=\"");
    try hex(out, palette.background.rgb);
    try out.print("\"/>\n  <g font-family=\"{s}\" font-size=\"15\" xml:space=\"preserve\">\n", .{font});

    var row: u16 = 0;
    while (row < frame.height) : (row += 1) {
        const y = margin + @as(u32, row) * cell_height;

        // Backgrounds that differ from the page, merged into runs.
        var col: u16 = 0;
        while (col < frame.width) {
            const bg = colors(frame.at(col, row).?, palette).bg;
            var end = col + 1;
            while (end < frame.width and std.mem.eql(u8, &colors(frame.at(end, row).?, palette).bg, &bg)) end += 1;
            if (!std.mem.eql(u8, &bg, &palette.background.rgb)) {
                try out.print("    <rect x=\"{d}\" y=\"{d}\" width=\"{d}\" height=\"{d}\" fill=\"", .{
                    margin + @as(u32, col) * cell_width, y, @as(u32, end - col) * cell_width, cell_height,
                });
                try hex(out, bg);
                try out.writeAll("\"/>\n");
            }
            col = end;
        }

        // Text, one element per run of cells with the same look.
        col = 0;
        while (col < frame.width) {
            const first = frame.at(col, row).?;
            if (std.mem.eql(u8, first.text(), " ")) {
                col += 1;
                continue;
            }
            const fg = colors(first, palette).fg;
            var end = col + 1;
            while (end < frame.width) : (end += 1) {
                const next = frame.at(end, row).?;
                if (!std.mem.eql(u8, &colors(next, palette).fg, &fg) or next.style.bold != first.style.bold) break;
            }
            // Each character gets its own x so columns line up with any font.
            try out.writeAll("    <text y=\"");
            try out.print("{d}\" fill=\"", .{y + baseline});
            try hex(out, fg);
            if (first.style.bold) try out.writeAll("\" font-weight=\"bold");
            try out.writeAll("\" x=\"");
            var index = col;
            while (index < end) : (index += 1) {
                if (index > col) try out.writeByte(' ');
                try out.print("{d}", .{margin + @as(u32, index) * cell_width});
            }
            try out.writeAll("\">");
            index = col;
            while (index < end) : (index += 1) try escape(out, frame.at(index, row).?.text());
            try out.writeAll("</text>\n");
            col = end;
        }
    }
    try out.writeAll("  </g>\n</svg>\n");
}

test "a frame becomes a self-contained picture" {
    const gpa = std.testing.allocator;
    var frame: Frame = .init(gpa);
    defer frame.deinit();
    try frame.resize(6, 2);
    _ = frame.write(0, 0, "a<b", .{ .role = .accent, .bold = true }, 6);
    _ = frame.write(0, 1, "  ok", .{ .surface = .panel }, 6);

    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    try write(&out.writer, &frame, &theme.dark, "sample & more");
    const text = out.written();

    try std.testing.expect(std.mem.startsWith(u8, text, "<svg xmlns=\"http://www.w3.org/2000/svg\""));
    try std.testing.expect(std.mem.find(u8, text, "aria-label=\"sample &amp; more\"") != null);
    // Markup characters are escaped, bold and the theme colour are kept.
    try std.testing.expect(std.mem.find(u8, text, "fill=\"#F5A524\" font-weight=\"bold\" x=\"12 21 30\">a&lt;b</text>") != null);
    // The panel surface is drawn only where it differs from the page.
    try std.testing.expect(std.mem.find(u8, text, "fill=\"#121923\"/>") != null);
    try std.testing.expect(std.mem.endsWith(u8, text, "</svg>\n"));
}
