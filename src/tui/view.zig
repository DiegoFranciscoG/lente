//! Draws the workshop on a frame: structure on the left, bytes on the right,
//! the selected field and the entropy of the file below.
//!
//! Colour is never the only cue: the selected field is also marked with a
//! cursor in the tree and with brackets in the hex pane, and the pane that
//! has the keyboard shows its title between brackets.

const std = @import("std");
const Writer = std.Io.Writer;
const lente = @import("lente_engine");
const Node = lente.tree.Node;
const Frame = @import("frame.zig").Frame;
const Style = @import("frame.zig").Style;
const model_file = @import("model.zig");
const Model = model_file.Model;

/// Every text the workshop shows, so the caller chooses the language.
pub const Texts = struct {
    structure: []const u8,
    hex: []const u8,
    code: []const u8,
    field: []const u8,
    entropy: []const u8,
    keys: []const u8,
    help: []const u8,
    note_prompt: []const u8,
    goto_prompt: []const u8,
    note_saved: []const u8,
    note_needs_project: []const u8,
    bad_offset: []const u8,
    code_needs_origin: []const u8,
    not_code: []const u8,
    no_map: []const u8,
    too_small: []const u8,
    bytes: []const u8,
    map: []const u8,
    /// Words of the field summaries ("3 fields", "2 items").
    words: lente.render.Words = .{},
};

/// Characters used to draw. The ASCII set is for terminals without UTF-8.
pub const Glyphs = struct {
    vertical: []const u8,
    horizontal: []const u8,
    junction: []const u8,
    open: []const u8,
    closed: []const u8,
    cursor: []const u8,
    brand: []const u8,
    range: []const u8,
    separator: []const u8,
    levels: [8][]const u8,
};

pub const unicode_glyphs: Glyphs = .{
    .vertical = "│",
    .horizontal = "─",
    .junction = "┴",
    .open = "▾",
    .closed = "▸",
    .cursor = "»",
    .brand = "◎",
    .range = "–",
    .separator = "·",
    .levels = .{ "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" },
};

pub const ascii_glyphs: Glyphs = .{
    .vertical = "|",
    .horizontal = "-",
    .junction = "+",
    .open = "v",
    .closed = ">",
    .cursor = ">",
    .brand = "(o)",
    .range = "-",
    .separator = "-",
    .levels = .{ "_", "_", ".", ".", ":", ":", "#", "#" },
};

/// An annotation shown next to the field it belongs to.
pub const Note = struct {
    offset: u64,
    length: u64,
    text: []const u8,
};

pub const Info = struct {
    path: []const u8,
    type_name: []const u8,
    map_name: ?[]const u8 = null,
    /// Why the map stopped early, if it did.
    failure: ?[]const u8 = null,
    texts: *const Texts,
    glyphs: *const Glyphs,
    notes: []const Note = &.{},
    /// The selected code as instructions, one line each, when it is shown.
    listing: []const []const u8 = &.{},
};

pub const min_width = 78;
pub const min_height = 12;
const min_tree_for_wide_hex = 40;

/// Columns a hex line needs: offset, bytes with their separators and text.
fn hexColumns(bytes_per_row: u16) u16 {
    return 10 + bytes_per_row * 3 + 2 + 1 + bytes_per_row + 2;
}

pub const Layout = struct {
    tree_width: u16,
    hex_col: u16,
    body_top: u16,
    body_rows: u16,
    bytes_per_row: u16,
};

pub fn layout(width: u16, height: u16) ?Layout {
    if (width < min_width or height < min_height) return null;
    // Sixteen bytes per line only when the tree still keeps a useful width.
    const bytes_per_row: u16 = if (width >= min_tree_for_wide_hex + hexColumns(16) + 2) 16 else 8;
    const tree_width = @min(width - hexColumns(bytes_per_row) - 2, 60);
    return .{
        .tree_width = tree_width,
        .hex_col = tree_width + 2,
        .body_top = 2,
        .body_rows = height - 6,
        .bytes_per_row = bytes_per_row,
    };
}

fn columns(text: []const u8) u16 {
    return @intCast(std.unicode.utf8CountCodepoints(text) catch text.len);
}

/// Formats into a fixed buffer; what does not fit is simply cut.
fn format(buffer: []u8, comptime template: []const u8, args: anytype) []const u8 {
    var out: Writer = .fixed(buffer);
    out.print(template, args) catch {};
    return out.buffered();
}

fn valueText(buffer: []u8, node: *const Node, bytes: []const u8, words: lente.render.Words) []const u8 {
    var out: Writer = .fixed(buffer);
    lente.render.writeValue(&out, node, bytes, words) catch {};
    return out.buffered();
}

pub fn draw(frame: *Frame, model: *Model, info: Info) void {
    frame.clear(.{});
    const view = layout(frame.width, frame.height) orelse {
        _ = frame.write(0, 0, info.texts.too_small, .{ .role = .danger }, frame.width);
        return;
    };
    model.setLayout(view.body_rows, view.body_rows, view.bytes_per_row);

    drawTitle(frame, model, info);
    drawPaneTitles(frame, model, info, view);
    drawTree(frame, model, info, view);
    if (model.listing) drawListing(frame, info, view) else drawHex(frame, model, view);
    drawRule(frame, info, view);
    drawField(frame, model, info);
    drawEntropy(frame, model, info);
    drawBottom(frame, model, info);
}

fn drawTitle(frame: *Frame, model: *const Model, info: Info) void {
    const bar: Style = .{ .role = .muted, .surface = .panel };
    frame.fill(0, 0, frame.width, " ", bar);
    var col: u16 = 1;
    const brand: Style = .{ .role = .accent, .surface = .panel, .bold = true };
    col += frame.write(col, 0, info.glyphs.brand, brand, 4);
    col += frame.write(col, 0, " LENTE  ", brand, 8);
    col += frame.write(col, 0, info.path, .{ .role = .text, .surface = .panel, .bold = true }, frame.width / 3);

    var buffer: [96]u8 = undefined;
    const details = format(&buffer, " {s} {s} {s} {d} {s}", .{
        info.glyphs.separator, info.type_name, info.glyphs.separator, model.bytes.len, info.texts.bytes,
    });
    col += frame.write(col, 0, details, bar, frame.width -| col);

    // The map and how it ended, right-aligned.
    var map_buffer: [160]u8 = undefined;
    const map_text = if (info.failure) |failure|
        format(&map_buffer, "{s}: {s} {s} {s}", .{ info.texts.map, info.map_name orelse "-", info.glyphs.separator, failure })
    else
        format(&map_buffer, "{s}: {s}", .{ info.texts.map, info.map_name orelse "-" });
    const room = frame.width -| col -| 3;
    const shown = @min(columns(map_text), room);
    const style: Style = .{ .role = if (info.failure == null) .muted else .danger, .surface = .panel };
    _ = frame.write(frame.width - shown - 1, 0, map_text, style, shown);
}

/// The title of a pane; the one with the keyboard goes between brackets.
fn paneTitle(frame: *Frame, col: u16, text: []const u8, focused: bool) void {
    const style: Style = if (focused) .{ .role = .accent, .bold = true } else .{ .role = .muted };
    var at = col;
    if (focused) at += frame.write(at, 1, "[", style, 1);
    at += frame.write(at, 1, text, style, 24);
    if (focused) _ = frame.write(at, 1, "]", style, 1);
}

fn drawPaneTitles(frame: *Frame, model: *const Model, info: Info, view: Layout) void {
    paneTitle(frame, 1, info.texts.structure, model.focus == .tree);
    frame.put(view.tree_width, 1, info.glyphs.vertical, .{ .role = .border });
    paneTitle(frame, view.hex_col, if (model.listing) info.texts.code else info.texts.hex, model.focus == .hex);
}

fn drawTree(frame: *Frame, model: *const Model, info: Info, view: Layout) void {
    const edge = view.tree_width - 1;
    var line: u16 = 0;
    while (line < view.body_rows) : (line += 1) {
        const row = view.body_top + line;
        frame.put(view.tree_width, row, info.glyphs.vertical, .{ .role = .border });

        if (model.root == null) {
            if (line == 0) _ = frame.write(1, row, info.texts.no_map, .{ .role = .muted }, edge - 1);
            continue;
        }
        const index = model.tree_top + line;
        if (index >= model.rows.items.len) continue;
        const entry = model.rows.items[index];
        const node = entry.node;
        const selected = index == model.selected;
        const name_style: Style = if (selected) .{ .role = .accent, .bold = true } else .{};
        if (selected) frame.put(0, row, info.glyphs.cursor, name_style);

        var col: u16 = 1 + @min(entry.depth, 12) * 2;
        if (col >= edge) continue;
        if (node.kind.isContainer()) {
            const marker = if (model.isExpanded(node)) info.glyphs.open else info.glyphs.closed;
            frame.put(col, row, marker, if (selected) name_style else .{ .role = .muted });
        }
        col += 2;
        col += frame.write(col, row, node.name, name_style, edge -| col);

        var buffer: [96]u8 = undefined;
        const value = valueText(&buffer, node, model.bytes, info.texts.words);
        if (value.len > 0 and col + 2 < edge) {
            col += 2;
            col += frame.write(col, row, value, .{ .role = if (node.kind.isContainer()) .dim else .muted }, edge -| col);
        }
        if (node.label) |label| {
            if (col + 2 < edge) _ = frame.write(col + 2, row, label, .{ .role = .position }, edge -| (col + 2));
        }
    }
}

const hex_digits = "0123456789ABCDEF";

fn byteStyle(byte: u8, selected: bool) Style {
    if (selected) return .{ .role = .accent, .bold = true };
    return .{ .role = switch (byte) {
        0 => .dim,
        0x20...0x7E => .printable,
        0x80...0xFF => .high,
        else => .text,
    } };
}

fn drawHex(frame: *Frame, model: *const Model, view: Layout) void {
    const per_row = view.bytes_per_row;
    // The bytes of the selected field. The root covers everything, so
    // marking it would say nothing.
    var marked_start: u64 = 0;
    var marked_end: u64 = 0;
    if (model.selectedNode()) |node| {
        if (node != model.root.? and node.length > 0) {
            marked_start = node.offset;
            marked_end = node.end();
        }
    }

    var line: u16 = 0;
    while (line < view.body_rows) : (line += 1) {
        const row = view.body_top + line;
        const row_offset = model.hex_top + @as(u64, line) * per_row;
        if (row_offset >= model.bytes.len) break;

        var buffer: [16]u8 = undefined;
        _ = frame.write(view.hex_col, row, format(&buffer, "{X:0>8}", .{row_offset}), .{ .role = .position }, 8);

        const first_byte_col = view.hex_col + 10;
        const text_col = first_byte_col + per_row * 3 + 3;
        frame.put(text_col - 1, row, "|", .{ .role = .border });
        var index: u16 = 0;
        while (index < per_row) : (index += 1) {
            const offset = row_offset + index;
            if (offset >= model.bytes.len) break;
            const byte = model.bytes[@intCast(offset)];
            const marked = offset >= marked_start and offset < marked_end;
            const style = byteStyle(byte, marked);

            // One column before each byte, plus one more in the middle.
            const col = first_byte_col + index * 3 + @as(u16, if (index >= per_row / 2) 1 else 0);
            const bracket: Style = .{ .role = .accent, .bold = true };
            if (marked and (offset == marked_start or index == 0)) frame.put(col, row, "[", bracket);
            frame.put(col + 1, row, hex_digits[byte >> 4 ..][0..1], style);
            frame.put(col + 2, row, hex_digits[byte & 0x0F ..][0..1], style);
            if (marked and (offset + 1 == marked_end or index + 1 == per_row)) frame.put(col + 3, row, "]", bracket);

            const shown: []const u8 = if (byte >= 0x20 and byte <= 0x7E) model.bytes[@intCast(offset)..][0..1] else ".";
            frame.put(text_col + index, row, shown, style);
        }
        frame.put(text_col + per_row, row, "|", .{ .role = .border });
    }
}

fn drawListing(frame: *Frame, info: Info, view: Layout) void {
    const room = frame.width -| view.hex_col;
    var line: u16 = 0;
    while (line < view.body_rows and line < info.listing.len) : (line += 1) {
        const text = info.listing[line];
        const row = view.body_top + line;
        // "ADDRESS  bytes  mnemonic operands": the address has its own colour.
        const address = @min(text.len, 8);
        _ = frame.write(view.hex_col, row, text[0..address], .{ .role = .position }, room);
        _ = frame.write(view.hex_col + address, row, text[address..], .{}, room -| address);
    }
}

fn drawRule(frame: *Frame, info: Info, view: Layout) void {
    const row = frame.height - 4;
    frame.fill(0, row, frame.width, info.glyphs.horizontal, .{ .role = .border });
    frame.put(view.tree_width, row, info.glyphs.junction, .{ .role = .border });
}

fn drawField(frame: *Frame, model: *const Model, info: Info) void {
    const row = frame.height - 3;
    var col: u16 = 1;
    col += frame.write(col, row, info.texts.field, .{ .role = .muted }, 16) + 2;
    const node = model.selectedNode() orelse return;

    var path_buffer: [256]u8 = undefined;
    var path: Writer = .fixed(&path_buffer);
    model_file.writePath(&path, node) catch {};
    col += frame.write(col, row, path.buffered(), .{ .role = .accent, .bold = true }, frame.width / 2);

    var value_buffer: [96]u8 = undefined;
    const value = valueText(&value_buffer, node, model.bytes, info.texts.words);
    if (value.len > 0) {
        col += frame.write(col, row, " = ", .{ .role = .muted }, frame.width -| col);
        col += frame.write(col, row, value, .{}, frame.width -| col);
    }
    if (node.label) |label| {
        col += 1;
        col += frame.write(col, row, label, .{ .role = .position }, frame.width -| col);
    }

    var buffer: [160]u8 = undefined;
    const last = if (node.length > 0) node.end() - 1 else node.offset;
    const where = format(&buffer, " {s} {s} {s} 0x{X}{s}0x{X}", .{
        info.glyphs.separator, node.typeName(), info.glyphs.separator, node.offset, info.glyphs.range, last,
    });
    col += frame.write(col, row, where, .{ .role = .muted }, frame.width -| col);

    // An annotation on exactly this range is shown with the field.
    for (info.notes) |note| {
        if (note.offset != node.offset or note.length != node.length) continue;
        col += frame.write(col, row, format(&buffer, " {s} ", .{info.glyphs.separator}), .{ .role = .muted }, frame.width -| col);
        _ = frame.write(col, row, note.text, .{ .role = .printable }, frame.width -| col);
        break;
    }
}

fn drawEntropy(frame: *Frame, model: *const Model, info: Info) void {
    const row = frame.height - 2;
    var col: u16 = 1;
    col += frame.write(col, row, info.texts.entropy, .{ .role = .muted }, 16) + 2;

    const width: u16 = std.math.clamp(frame.width -| col -| 26, 8, 96);
    const buckets = model_file.entropy_buckets;
    // The chart column that holds the selected field.
    const selected_bucket: ?usize = if (model.selectedNode()) |node|
        (if (model.bytes.len > 0 and node.offset < model.bytes.len) @intCast(node.offset * buckets / model.bytes.len) else null)
    else
        null;

    var index: u16 = 0;
    while (index < width) : (index += 1) {
        const first = @as(usize, index) * buckets / width;
        const last = @max(first + 1, (@as(usize, index) + 1) * buckets / width);
        var sum: f32 = 0;
        for (model.entropy[first..last]) |bits| sum += bits;
        const bits = sum / @as(f32, @floatFromInt(last - first));
        const level: usize = @min(@as(usize, @intFromFloat(bits)), 7);
        var style: Style = .{ .role = if (bits < 2) .dim else if (bits < 6) .position else if (bits < 7.2) .accent else .danger };
        if (selected_bucket) |bucket| {
            if (bucket >= first and bucket < last) style.reverse = true;
        }
        frame.put(col + index, row, info.glyphs.levels[level], style);
    }
    col += width + 2;
    var buffer: [48]u8 = undefined;
    _ = frame.write(col, row, format(&buffer, "{d:.2} / 8", .{model.mean_entropy}), .{ .role = .muted }, frame.width -| col);
}

fn drawBottom(frame: *Frame, model: *const Model, info: Info) void {
    const row = frame.height - 1;
    const bar: Style = .{ .role = .muted, .surface = .panel };
    frame.fill(0, row, frame.width, " ", bar);
    const texts = info.texts;

    if (model.prompt) |prompt| {
        const style: Style = .{ .role = .accent, .surface = .panel, .bold = true };
        var col: u16 = 1;
        col += frame.write(col, row, if (prompt == .goto) texts.goto_prompt else texts.note_prompt, style, frame.width / 2);
        col += frame.write(col, row, model.input.items, .{ .role = .text, .surface = .panel }, frame.width -| col -| 2);
        frame.put(col, row, "_", style);
        return;
    }
    const notice: ?[]const u8 = switch (model.notice) {
        .none => null,
        .note_saved => texts.note_saved,
        .note_needs_project => texts.note_needs_project,
        .bad_offset => texts.bad_offset,
        .code_needs_origin => texts.code_needs_origin,
        .not_code => texts.not_code,
    };
    if (notice) |text| {
        _ = frame.write(1, row, text, .{ .role = .accent, .surface = .panel, .bold = true }, frame.width - 2);
        return;
    }
    _ = frame.write(1, row, if (model.show_help) texts.help else texts.keys, bar, frame.width - 2);
}
