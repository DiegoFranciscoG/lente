//! The field tree a map produces: every node knows which bytes of the target
//! it came from.

const std = @import("std");

/// Primitive types a map can read. The numeric values are the codes shared
/// with the Lua side.
pub const Prim = enum(u8) {
    uint8 = 1,
    int8,
    u16le,
    u16be,
    i16le,
    i16be,
    u32le,
    u32be,
    i32le,
    i32be,
    u64le,
    u64be,
    i64le,
    i64be,
    f32le,
    f32be,
    f64le,
    f64be,

    /// The name maps use: "u8", "u16le", "f64be"...
    pub fn name(prim: Prim) [:0]const u8 {
        return switch (prim) {
            .uint8 => "u8",
            .int8 => "i8",
            inline else => |tag| @tagName(tag),
        };
    }

    pub fn size(prim: Prim) u8 {
        return switch (prim) {
            .uint8, .int8 => 1,
            .u16le, .u16be, .i16le, .i16be => 2,
            .u32le, .u32be, .i32le, .i32be, .f32le, .f32be => 4,
            .u64le, .u64be, .i64le, .i64be, .f64le, .f64be => 8,
        };
    }

    pub fn fromCode(code: i64) ?Prim {
        const narrow = std.math.cast(u8, code) orelse return null;
        return std.enums.fromInt(Prim, narrow);
    }

    /// Decodes one value. `bytes` must hold at least `size()` bytes.
    pub fn decode(prim: Prim, bytes: []const u8) Value {
        return switch (prim) {
            .uint8 => .{ .unsigned = bytes[0] },
            .int8 => .{ .signed = @as(i8, @bitCast(bytes[0])) },
            .u16le => .{ .unsigned = std.mem.readInt(u16, bytes[0..2], .little) },
            .u16be => .{ .unsigned = std.mem.readInt(u16, bytes[0..2], .big) },
            .i16le => .{ .signed = std.mem.readInt(i16, bytes[0..2], .little) },
            .i16be => .{ .signed = std.mem.readInt(i16, bytes[0..2], .big) },
            .u32le => .{ .unsigned = std.mem.readInt(u32, bytes[0..4], .little) },
            .u32be => .{ .unsigned = std.mem.readInt(u32, bytes[0..4], .big) },
            .i32le => .{ .signed = std.mem.readInt(i32, bytes[0..4], .little) },
            .i32be => .{ .signed = std.mem.readInt(i32, bytes[0..4], .big) },
            .u64le => .{ .unsigned = std.mem.readInt(u64, bytes[0..8], .little) },
            .u64be => .{ .unsigned = std.mem.readInt(u64, bytes[0..8], .big) },
            .i64le => .{ .signed = std.mem.readInt(i64, bytes[0..8], .little) },
            .i64be => .{ .signed = std.mem.readInt(i64, bytes[0..8], .big) },
            .f32le => .{ .float = @as(f32, @bitCast(std.mem.readInt(u32, bytes[0..4], .little))) },
            .f32be => .{ .float = @as(f32, @bitCast(std.mem.readInt(u32, bytes[0..4], .big))) },
            .f64le => .{ .float = @bitCast(std.mem.readInt(u64, bytes[0..8], .little)) },
            .f64be => .{ .float = @bitCast(std.mem.readInt(u64, bytes[0..8], .big)) },
        };
    }
};

pub const Value = union(enum) {
    none,
    unsigned: u64,
    signed: i64,
    float: f64,
    /// Content of a string or magic field, exactly as found in the target.
    text: []const u8,
};

pub const Kind = enum {
    structure,
    array,
    element,
    include,
    number,
    bytes,
    string,
    cstring,
    magic,
    primitive_array,
    code,

    /// Kinds that hold other fields instead of a value.
    pub fn isContainer(kind: Kind) bool {
        return switch (kind) {
            .structure, .array, .element, .include => true,
            else => false,
        };
    }
};

pub const Node = struct {
    name: []const u8,
    kind: Kind,
    /// Absolute position in the target.
    offset: u64,
    length: u64 = 0,
    value: Value = .none,
    /// Type of a number, or element type of a primitive array.
    prim: ?Prim = null,
    /// Element count of a primitive array.
    count: u64 = 0,
    /// What the value means: an enum label or the names of the set flags.
    label: ?[]const u8 = null,
    /// For an include, the map that parsed it; for code, the architecture.
    detail: ?[]const u8 = null,
    /// For code, the virtual address of its first byte.
    address: u64 = 0,
    parent: ?*Node = null,
    first_child: ?*Node = null,
    last_child: ?*Node = null,
    next: ?*Node = null,
    child_count: u32 = 0,

    pub fn append(parent: *Node, new_child: *Node) void {
        new_child.parent = parent;
        if (parent.last_child) |last| last.next = new_child else parent.first_child = new_child;
        parent.last_child = new_child;
        parent.child_count += 1;
    }

    pub fn typeName(node: *const Node) []const u8 {
        return switch (node.kind) {
            .structure, .element => "struct",
            .array, .primitive_array => "array",
            .include => "include",
            .number => node.prim.?.name(),
            .bytes => "bytes",
            .string => "string",
            .cstring => "cstring",
            .magic => "magic",
            .code => "code",
        };
    }

    pub fn children(node: *const Node) ChildIterator {
        return .{ .next_child = node.first_child };
    }

    pub fn child(node: *const Node, name: []const u8) ?*const Node {
        var it = node.children();
        while (it.next()) |candidate| {
            if (std.mem.eql(u8, candidate.name, name)) return candidate;
        }
        return null;
    }

    /// Follows a path such as "header.e_machine" or "sections[3].sh_name".
    /// A name may contain dots itself (".text"): at each step the longest
    /// child name that fits the rest of the path is the one followed.
    pub fn find(node: *const Node, path: []const u8) ?*const Node {
        var current = node;
        var rest = path;
        while (rest.len > 0) {
            if (rest[0] == '.') rest = rest[1..];
            if (rest.len == 0) break;

            var best: ?*const Node = null;
            var it = current.children();
            while (it.next()) |candidate| {
                const name = candidate.name;
                if (name.len == 0 or !std.mem.startsWith(u8, rest, name)) continue;
                const at_boundary = rest.len == name.len or rest[name.len] == '.' or rest[name.len] == '[';
                if (!at_boundary) continue;
                if (best == null or name.len > best.?.name.len) best = candidate;
            }
            current = best orelse return null;
            rest = rest[current.name.len..];
        }
        return current;
    }

    /// One past the last byte the field covers.
    pub fn end(node: *const Node) u64 {
        return node.offset +| node.length;
    }
};

pub const ChildIterator = struct {
    next_child: ?*const Node,

    pub fn next(it: *ChildIterator) ?*const Node {
        const current = it.next_child orelse return null;
        it.next_child = current.next;
        return current;
    }
};

test "every primitive has a size that matches what it decodes" {
    const bytes = [_]u8{ 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08 };
    inline for (@typeInfo(Prim).@"enum".field_values) |code| {
        const prim: Prim = @enumFromInt(code);
        try std.testing.expect(prim.size() >= 1 and prim.size() <= 8);
        _ = prim.decode(&bytes);
        try std.testing.expectEqual(prim, Prim.fromCode(code).?);
    }
    try std.testing.expectEqual(@as(?Prim, null), Prim.fromCode(0));
    try std.testing.expectEqual(@as(?Prim, null), Prim.fromCode(999));
    try std.testing.expectEqual(@as(?Prim, null), Prim.fromCode(-1));
}

test "endianness and sign are honoured" {
    const bytes = [_]u8{ 0xFE, 0xFF, 0x00, 0x01 };
    try std.testing.expectEqual(@as(u64, 0xFFFE), Prim.u16le.decode(&bytes).unsigned);
    try std.testing.expectEqual(@as(u64, 0xFEFF), Prim.u16be.decode(&bytes).unsigned);
    try std.testing.expectEqual(@as(i64, -2), Prim.i16le.decode(&bytes).signed);
    try std.testing.expectEqual(@as(i64, -2), Prim.int8.decode(&bytes).signed);
    try std.testing.expectEqual(@as(u64, 0x0100FFFE), Prim.u32le.decode(&bytes).unsigned);
    try std.testing.expectEqual(@as(u64, 0xFEFF0001), Prim.u32be.decode(&bytes).unsigned);
}

test "floats decode in both byte orders" {
    const one_le = [_]u8{ 0x00, 0x00, 0x80, 0x3F };
    const one_be = [_]u8{ 0x3F, 0x80, 0x00, 0x00 };
    try std.testing.expectEqual(@as(f64, 1.0), Prim.f32le.decode(&one_le).float);
    try std.testing.expectEqual(@as(f64, 1.0), Prim.f32be.decode(&one_be).float);
    const half_le = [_]u8{ 0, 0, 0, 0, 0, 0, 0xE0, 0x3F };
    try std.testing.expectEqual(@as(f64, 0.5), Prim.f64le.decode(&half_le).float);
}

test "paths walk structures and array elements" {
    var root: Node = .{ .name = "root", .kind = .structure, .offset = 0 };
    var header: Node = .{ .name = "header", .kind = .structure, .offset = 0 };
    var machine: Node = .{ .name = "e_machine", .kind = .number, .offset = 18, .prim = .u16le };
    var sections: Node = .{ .name = "sections", .kind = .array, .offset = 64 };
    var first: Node = .{ .name = "[0]", .kind = .element, .offset = 64 };
    var name: Node = .{ .name = "sh_name", .kind = .number, .offset = 64, .prim = .u32le };
    root.append(&header);
    header.append(&machine);
    root.append(&sections);
    sections.append(&first);
    first.append(&name);

    try std.testing.expectEqual(@as(?*const Node, &machine), root.find("header.e_machine"));
    try std.testing.expectEqual(@as(?*const Node, &name), root.find("sections[0].sh_name"));
    try std.testing.expectEqual(@as(?*const Node, &root), root.find(""));
    try std.testing.expectEqual(@as(?*const Node, null), root.find("header.missing"));
    try std.testing.expectEqual(@as(?*const Node, null), root.find("sections[1]"));
    try std.testing.expectEqual(@as(u32, 2), root.child_count);
    try std.testing.expectEqualStrings("u16le", machine.typeName());
}
