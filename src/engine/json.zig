//! Deterministic JSON export of a parse result.
//!
//! The same target parsed with the same map and the same engine version gives
//! the same bytes: keys are written in a fixed order and nothing depends on
//! the clock, the host or the path of the file.

const std = @import("std");
const Writer = std.Io.Writer;
const engine = @import("root.zig");
const tree = @import("tree.zig");
const Node = tree.Node;

pub const format_name = "lente-tree";
pub const format_version = 1;

pub const Options = struct {
    /// Primitive arrays up to this many elements list their values.
    inline_array_max: u32 = 64,
    /// Byte fields up to this many bytes include their content.
    inline_bytes_max: u32 = 64,
    /// Indent with two spaces instead of writing a single line.
    pretty: bool = false,
};

const Emitter = struct {
    out: *Writer,
    pretty: bool,
    depth: usize = 0,
    /// Whether the next item is the first one of its container.
    first: bool = true,

    fn open(e: *Emitter, bracket: u8) Writer.Error!void {
        try e.out.writeByte(bracket);
        e.depth += 1;
        e.first = true;
    }

    fn close(e: *Emitter, bracket: u8) Writer.Error!void {
        e.depth -= 1;
        if (!e.first) try e.newline();
        try e.out.writeByte(bracket);
        e.first = false;
    }

    fn newline(e: *Emitter) Writer.Error!void {
        if (!e.pretty) return;
        try e.out.writeByte('\n');
        try e.out.splatByteAll(' ', e.depth * 2);
    }

    fn item(e: *Emitter) Writer.Error!void {
        if (!e.first) try e.out.writeByte(',');
        e.first = false;
        try e.newline();
    }

    fn key(e: *Emitter, name: []const u8) Writer.Error!void {
        try e.item();
        try writeString(e.out, name);
        try e.out.writeAll(if (e.pretty) ": " else ":");
    }

    fn string(e: *Emitter, name: []const u8, value: []const u8) Writer.Error!void {
        try e.key(name);
        try writeString(e.out, value);
    }

    fn number(e: *Emitter, name: []const u8, value: u64) Writer.Error!void {
        try e.key(name);
        try e.out.print("{d}", .{value});
    }
};

/// Writes `text` as a JSON string. Bytes that are not valid UTF-8 are
/// written as \u00XX escapes so the output is always valid JSON.
pub fn writeString(out: *Writer, text: []const u8) Writer.Error!void {
    const valid = std.unicode.utf8ValidateSlice(text);
    try out.writeByte('"');
    for (text) |byte| switch (byte) {
        '"' => try out.writeAll("\\\""),
        '\\' => try out.writeAll("\\\\"),
        '\n' => try out.writeAll("\\n"),
        '\r' => try out.writeAll("\\r"),
        '\t' => try out.writeAll("\\t"),
        0...8, 11, 12, 14...0x1F, 0x7F => try out.print("\\u{x:0>4}", .{byte}),
        else => if (byte >= 0x80 and !valid) try out.print("\\u{x:0>4}", .{byte}) else try out.writeByte(byte),
    };
    try out.writeByte('"');
}

fn writeHex(out: *Writer, bytes: []const u8) Writer.Error!void {
    try out.writeByte('"');
    for (bytes) |byte| try out.print("{x:0>2}", .{byte});
    try out.writeByte('"');
}

fn writeValue(out: *Writer, value: tree.Value) Writer.Error!void {
    switch (value) {
        .unsigned => |unsigned| try out.print("{d}", .{unsigned}),
        .signed => |signed| try out.print("{d}", .{signed}),
        // JSON has no NaN or infinity.
        .float => |float| if (std.math.isFinite(float)) try out.print("{d}", .{float}) else try out.writeAll("null"),
        .text => |text| try writeString(out, text),
        .none => try out.writeAll("null"),
    }
}

/// The bytes a field covers, or nothing if it does not lie inside `bytes`.
fn content(node: *const Node, bytes: []const u8) []const u8 {
    if (node.offset > bytes.len or bytes.len - node.offset < node.length) return &.{};
    return bytes[@intCast(node.offset)..][0..@intCast(node.length)];
}

fn writeNode(e: *Emitter, node: *const Node, bytes: []const u8, options: Options) Writer.Error!void {
    try e.open('{');
    try e.string("name", node.name);
    try e.string("type", node.typeName());
    try e.number("offset", node.offset);
    try e.number("length", node.length);

    switch (node.kind) {
        .number => {
            try e.key("value");
            try writeValue(e.out, node.value);
        },
        .string, .cstring, .magic => {
            const text = node.value.text;
            if (std.unicode.utf8ValidateSlice(text)) {
                try e.string("value", text);
            } else {
                try e.key("hex");
                try writeHex(e.out, text);
            }
        },
        .bytes => if (node.length <= options.inline_bytes_max) {
            try e.key("hex");
            try writeHex(e.out, content(node, bytes));
        },
        .primitive_array => {
            const prim = node.prim.?;
            try e.string("element", prim.name());
            try e.number("count", node.count);
            const raw = content(node, bytes);
            if (node.count <= options.inline_array_max and raw.len == node.length) {
                try e.key("values");
                try e.open('[');
                var index: usize = 0;
                while (index < raw.len) : (index += prim.size()) {
                    try e.item();
                    try writeValue(e.out, prim.decode(raw[index..]));
                }
                try e.close(']');
            }
        },
        .code => {
            try e.string("arch", node.detail orelse "");
            try e.number("address", node.address);
        },
        .include => try e.string("map", node.detail orelse ""),
        .structure, .array, .element => {},
    }

    if (node.label) |label| try e.string("label", label);

    if (node.kind.isContainer()) {
        try e.key("children");
        try e.open('[');
        var it = node.children();
        while (it.next()) |child| {
            try e.item();
            try writeNode(e, child, bytes, options);
        }
        try e.close(']');
    }
    try e.close('}');
}

/// Writes the whole result. `bytes` must be the buffer that was parsed.
pub fn write(out: *Writer, result: engine.Result, bytes: []const u8, options: Options) Writer.Error!void {
    var e: Emitter = .{ .out = out, .pretty = options.pretty };
    try e.open('{');
    try e.string("format", format_name);
    try e.number("format_version", format_version);
    try e.string("engine", engine.version);

    try e.key("map");
    try e.open('{');
    try e.string("name", result.map.name);
    try e.string("version", result.map.version);
    try e.close('}');

    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    try e.key("target");
    try e.open('{');
    try e.number("size", bytes.len);
    try e.string("sha256", &std.fmt.bytesToHex(digest, .lower));
    try e.close('}');

    try e.string("status", @tagName(result.status));
    try e.number("fields", result.node_count);

    try e.key("error");
    if (result.failure) |failure| {
        try e.open('{');
        try e.string("kind", @tagName(failure.kind));
        try e.number("offset", failure.offset);
        try e.string("message", failure.message);
        if (failure.where.len > 0) try e.string("where", failure.where);
        try e.close('}');
    } else {
        try e.out.writeAll("null");
    }

    try e.key("root");
    try writeNode(&e, result.root, bytes, options);
    try e.close('}');
    try out.writeByte('\n');
}
