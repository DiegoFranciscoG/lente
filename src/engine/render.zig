//! Plain-text views of a field tree: an indented tree for people and a flat
//! list of paths for grep, diff and scripts.

const std = @import("std");
const Writer = std.Io.Writer;
const tree = @import("tree.zig");
const Node = tree.Node;

/// Longest string or byte preview shown inline.
const preview_bytes = 48;
const hex_preview_bytes = 16;

/// Writes text between quotes, with everything that is not printable ASCII
/// escaped: content read from a target must never reach a terminal raw.
pub fn writeQuoted(out: *Writer, text: []const u8) Writer.Error!void {
    try writeQuotedUpTo(out, text, preview_bytes);
}

fn writeQuotedUpTo(out: *Writer, text: []const u8, limit: usize) Writer.Error!void {
    const shown = text[0..@min(text.len, limit)];
    try out.writeByte('"');
    for (shown) |byte| switch (byte) {
        '"' => try out.writeAll("\\\""),
        '\\' => try out.writeAll("\\\\"),
        0x20, 0x21, 0x23...0x5B, 0x5D...0x7E => try out.writeByte(byte),
        else => try out.print("\\x{X:0>2}", .{byte}),
    };
    try out.writeByte('"');
    if (shown.len < text.len) try out.writeAll("...");
}

fn content(node: *const Node, bytes: []const u8) []const u8 {
    if (node.offset > bytes.len or bytes.len - node.offset < node.length) return &.{};
    return bytes[@intCast(node.offset)..][0..@intCast(node.length)];
}

/// The value of a field as shown to a person. Labels are not included.
/// The few words of the summaries, so a program can show them in its own
/// language. Machine formats (JSON, the path view) always use the defaults.
pub const Words = struct {
    fields: []const u8 = "fields",
    items: []const u8 = "items",
    map: []const u8 = "map",
    at: []const u8 = "at",
};

pub fn writeValue(out: *Writer, node: *const Node, bytes: []const u8, words: Words) Writer.Error!void {
    switch (node.kind) {
        .number => switch (node.value) {
            .unsigned => |value| {
                try out.print("{d}", .{value});
                if (value > 9) try out.print(" (0x{X})", .{value});
            },
            .signed => |value| try out.print("{d}", .{value}),
            .float => |value| try out.print("{d}", .{value}),
            .text, .none => {},
        },
        .string, .cstring, .magic => try writeQuoted(out, node.value.text),
        .bytes => {
            const raw = content(node, bytes);
            const shown = raw[0..@min(raw.len, hex_preview_bytes)];
            for (shown, 0..) |byte, index| {
                if (index > 0) try out.writeByte(' ');
                try out.print("{X:0>2}", .{byte});
            }
            if (shown.len < raw.len) try out.writeAll(" ...");
        },
        .primitive_array => try out.print("{d} x {s}", .{ node.count, node.prim.?.name() }),
        .code => try out.print("{s} {s} 0x{X}", .{ node.detail orelse "", words.at, node.address }),
        .include => try out.print("{s} {s}, {d} {s}", .{ words.map, node.detail orelse "", node.child_count, words.fields }),
        .structure, .element => try out.print("{d} {s}", .{ node.child_count, words.fields }),
        .array => try out.print("{d} {s}", .{ node.child_count, words.items }),
    }
}

pub const TreeOptions = struct {
    /// Children shown per container before the rest is summarised.
    max_children: u32 = 32,
    /// Levels shown below the root; deeper ones are summarised.
    max_depth: u16 = 64,
    words: Words = .{},
};

const name_column = 34;
const type_column = 9;

fn writeTreeNode(out: *Writer, node: *const Node, bytes: []const u8, depth: u16, options: TreeOptions) Writer.Error!void {
    const indent = @as(usize, depth) * 2;
    try out.splatByteAll(' ', indent);
    try out.writeAll(node.name);
    const used = indent + node.name.len;
    try out.splatByteAll(' ', if (used + 2 > name_column) 2 else name_column - used);

    const type_name = node.typeName();
    try out.writeAll(type_name);
    try out.splatByteAll(' ', if (type_name.len + 1 > type_column) 1 else type_column - type_name.len);
    try out.print("0x{X:0>8} +{d:<8} ", .{ node.offset, node.length });
    try writeValue(out, node, bytes, options.words);
    if (node.label) |label| try out.print("  {s}", .{label});
    try out.writeByte('\n');

    if (!node.kind.isContainer() or depth >= options.max_depth) return;
    var shown: u32 = 0;
    var it = node.children();
    while (it.next()) |child| {
        if (shown == options.max_children) {
            try out.splatByteAll(' ', indent + 2);
            try out.print("... {d} more\n", .{node.child_count - shown});
            return;
        }
        try writeTreeNode(out, child, bytes, depth + 1, options);
        shown += 1;
    }
}

/// An indented tree: name, type, offset, length and value on each line.
pub fn writeTree(out: *Writer, root: *const Node, bytes: []const u8, options: TreeOptions) Writer.Error!void {
    try writeTreeNode(out, root, bytes, 0, options);
}

const max_path = 8192;

fn writePathNode(out: *Writer, node: *const Node, bytes: []const u8, path: *[max_path]u8, path_len: usize) Writer.Error!void {
    // Elements are written as name[3], everything else as parent.name.
    var length = path_len;
    const is_index = node.name.len > 0 and node.name[0] == '[';
    if (length > 0 and !is_index and length < max_path) {
        path[length] = '.';
        length += 1;
    }
    const room = max_path - length;
    const copied = @min(room, node.name.len);
    @memcpy(path[length..][0..copied], node.name[0..copied]);
    length += copied;

    if (node.kind.isContainer()) {
        var it = node.children();
        while (it.next()) |child| try writePathNode(out, child, bytes, path, length);
        return;
    }
    try out.print("{s}\t{d}\t{d}\t{s}\t", .{ path[0..length], node.offset, node.length, node.typeName() });
    switch (node.value) {
        .unsigned => |value| try out.print("{d}", .{value}),
        .signed => |value| try out.print("{d}", .{value}),
        // Scripts get the whole string, never a preview.
        .text => |text| try writeQuotedUpTo(out, text, text.len),
        .float, .none => try writeValue(out, node, bytes, .{}),
    }
    try out.print("\t{s}\n", .{node.label orelse ""});
}

/// One line per value, tab separated: path, offset, length, type, value and
/// label. Numbers are plain decimals so scripts can compare them.
pub fn writePaths(out: *Writer, root: *const Node, bytes: []const u8) Writer.Error!void {
    var path: [max_path]u8 = undefined;
    try writePathNode(out, root, bytes, &path, 0);
}
