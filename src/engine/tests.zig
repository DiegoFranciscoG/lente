//! Tests of the map engine. The ones tied to a numbered project test say so
//! in their name (T-02, T-04, T-06, T-07, T-09, T-11).

const std = @import("std");
const testing = std.testing;
const lente = @import("root.zig");
const Engine = lente.Engine;
const Node = lente.tree.Node;

/// Small limits keep the failure tests fast.
const small: lente.Limits = blk: {
    var limits = lente.default_limits;
    limits.instruction_budget = 200_000;
    limits.memory_bytes = 8 * 1024 * 1024;
    limits.max_nodes = 500;
    limits.max_depth = 12;
    limits.max_string_bytes = 64;
    break :blk limits;
};

const Fixture = struct {
    engine: *Engine,
    arena: std.heap.ArenaAllocator,

    fn init(limits: lente.Limits, sources: []const []const u8) !Fixture {
        const engine = try Engine.init(testing.allocator, limits);
        errdefer engine.deinit();
        for (sources) |source| {
            _ = engine.loadMap("test.lua", source) catch |err| {
                std.debug.print("the test map did not load: {s}\n", .{engine.loadError()});
                return err;
            };
        }
        return .{ .engine = engine, .arena = .init(testing.allocator) };
    }

    fn deinit(fixture: *Fixture) void {
        fixture.arena.deinit();
        fixture.engine.deinit();
    }

    fn parse(fixture: *Fixture, map: []const u8, bytes: []const u8) !lente.Result {
        return fixture.engine.parse(fixture.arena.allocator(), map, bytes);
    }

    /// Parses and requires a clean result.
    fn parseOk(fixture: *Fixture, map: []const u8, bytes: []const u8) !lente.Result {
        const result = try fixture.parse(map, bytes);
        if (result.failure) |failure| {
            std.debug.print("unexpected failure at 0x{X}: {s} ({s})\n", .{ failure.offset, failure.message, failure.where });
            return error.TestUnexpectedResult;
        }
        try testing.expectEqual(lente.Status.ok, result.status);
        return result;
    }

    /// Parses and requires a failure of the given kind.
    fn parseFailure(fixture: *Fixture, map: []const u8, bytes: []const u8, kind: lente.FailureKind) !lente.Failure {
        const result = try fixture.parse(map, bytes);
        const failure = result.failure orelse return error.TestExpectedFailure;
        if (failure.kind != kind) {
            std.debug.print("got {s}: {s}\n", .{ @tagName(failure.kind), failure.message });
            return error.TestUnexpectedResult;
        }
        return failure;
    }
};

fn expectField(root: *const Node, path: []const u8, offset: u64, length: u64) !*const Node {
    const node = root.find(path) orelse {
        std.debug.print("no field at '{s}'\n", .{path});
        return error.TestExpectedField;
    };
    try testing.expectEqual(offset, node.offset);
    try testing.expectEqual(length, node.length);
    return node;
}

fn expectContains(haystack: []const u8, needle: []const u8) !void {
    if (std.mem.find(u8, haystack, needle) == null) {
        std.debug.print("expected to find \"{s}\" in \"{s}\"\n", .{ needle, haystack });
        return error.TestExpectedContains;
    }
}

/// Runs one map body against some bytes and expects a failure of `kind`.
fn expectBodyFails(body: []const u8, bytes: []const u8, kind: lente.FailureKind) !void {
    var source: std.Io.Writer.Allocating = .init(testing.allocator);
    defer source.deinit();
    try source.writer.print("lente.map(\"probe\", function(d)\n{s}\nend)\n", .{body});
    var fixture: Fixture = try .init(small, &.{source.written()});
    defer fixture.deinit();
    _ = try fixture.parseFailure("probe", bytes, kind);
}

// ---------------------------------------------------------------------------
// Fields and offsets
// ---------------------------------------------------------------------------

const fields_map =
    \\lente.map("fields", { version = "1.2.3", description = "every kind of field" }, function(d)
    \\  d:magic("LNT")
    \\  d:u8("a")
    \\  d:i8("b")
    \\  d:u16le("c")
    \\  d:u16be("e")
    \\  d:i32le("f")
    \\  d:u64be("g")
    \\  d:f32le("h")
    \\  d:string("name", 5)
    \\  d:cstring("title")
    \\  d:bytes("blob", 3)
    \\  d:array("samples", 4, "u16le")
    \\end)
;
const fields_bytes = "LNT" ++ "\x07" ++ "\xfe" ++ "\x34\x12" ++ "\x12\x34" ++ "\xfe\xff\xff\xff" ++
    "\x00\x00\x00\x00\x00\x00\x01\x00" ++ "\x00\x00\x80\x3f" ++ "LENTE" ++ "hi\x00" ++ "\xaa\xbb\xcc" ++
    "\x01\x00\x02\x00\x03\x00\x04\x00";

test "T-04: every field points at the bytes it was read from" {
    var fixture: Fixture = try .init(small, &.{fields_map});
    defer fixture.deinit();
    const result = try fixture.parseOk("fields", fields_bytes);
    const root = result.root;

    try testing.expectEqual(@as(u64, fields_bytes.len), root.length);
    try testing.expectEqual(@as(u32, 12), result.node_count);
    try testing.expectEqualStrings("LNT", (try expectField(root, "magic", 0, 3)).value.text);
    try testing.expectEqual(@as(u64, 7), (try expectField(root, "a", 3, 1)).value.unsigned);
    try testing.expectEqual(@as(i64, -2), (try expectField(root, "b", 4, 1)).value.signed);
    try testing.expectEqual(@as(u64, 0x1234), (try expectField(root, "c", 5, 2)).value.unsigned);
    try testing.expectEqual(@as(u64, 0x1234), (try expectField(root, "e", 7, 2)).value.unsigned);
    try testing.expectEqual(@as(i64, -2), (try expectField(root, "f", 9, 4)).value.signed);
    try testing.expectEqual(@as(u64, 256), (try expectField(root, "g", 13, 8)).value.unsigned);
    try testing.expectEqual(@as(f64, 1.0), (try expectField(root, "h", 21, 4)).value.float);
    try testing.expectEqualStrings("LENTE", (try expectField(root, "name", 25, 5)).value.text);
    // A cstring covers its terminator but its value does not include it.
    try testing.expectEqualStrings("hi", (try expectField(root, "title", 30, 3)).value.text);
    try testing.expectEqual(lente.tree.Kind.bytes, (try expectField(root, "blob", 33, 3)).kind);
    const samples = try expectField(root, "samples", 36, 8);
    try testing.expectEqual(@as(u64, 4), samples.count);
    try testing.expectEqual(lente.tree.Prim.u16le, samples.prim.?);
}

test "map metadata is kept" {
    var fixture: Fixture = try .init(small, &.{fields_map});
    defer fixture.deinit();
    const info = fixture.engine.findMap("fields").?;
    try testing.expectEqualStrings("1.2.3", info.version);
    try testing.expectEqualStrings("every kind of field", info.description);
    try testing.expectEqual(@as(usize, 1), fixture.engine.maps().len);
    try testing.expectEqual(@as(?lente.MapInfo, null), fixture.engine.findMap("other"));
    try testing.expect(fixture.engine.memoryPeak() > 0);
}

test "values are available by name, with the scoping of nested blocks" {
    var fixture: Fixture = try .init(small, &.{
        \\lente.map("scopes", function(d)
        \\  d:u8("count")
        \\  d:struct("header", function(d)
        \\    d:u8("width")
        \\    d:check(d.count == 2, "an outer field is not visible from inside")
        \\  end)
        \\  d:check(d.header.width == 9, "struct values are not readable through the parent")
        \\  d:array("items", d.count, function(d, index)
        \\    d:u8("id")
        \\    d:check(d.id == index * 16, "an element does not see its own field")
        \\    d:check(d.header.width == 9, "an element does not see the outer struct")
        \\  end)
        \\  d:check(d.items[2].id == 32, "array values are not indexable")
        \\  d:check(d:get("count") == 2, "explicit lookup failed")
        \\  d:check(d.missing == nil and d:get("missing") == nil, "unknown names must be nil")
        \\end)
    });
    defer fixture.deinit();
    const result = try fixture.parseOk("scopes", "\x02\x09\x10\x20");
    _ = try expectField(result.root, "header", 1, 1);
    _ = try expectField(result.root, "header.width", 1, 1);
    _ = try expectField(result.root, "items", 2, 2);
    _ = try expectField(result.root, "items[1]", 3, 1);
    _ = try expectField(result.root, "items[1].id", 3, 1);
    try testing.expectEqual(@as(u32, 2), result.root.find("items").?.child_count);
}

test "T-06: conditions and arrays sized by earlier fields" {
    var fixture: Fixture = try .init(small, &.{
        \\lente.map("image", function(d)
        \\  d:magic("IMG")
        \\  local version = d:u8("version")
        \\  d:u8("width")
        \\  d:u8("height")
        \\  local channels = 1
        \\  d:when(version >= 2, function()
        \\    channels = d:u8("channels")
        \\  end)
        \\  d:array("pixels", d.width * d.height * channels, "u8")
        \\end)
    });
    defer fixture.deinit();

    // Version 1: no channels field, one byte per pixel.
    const v1 = try fixture.parseOk("image", "IMG\x01\x02\x03" ++ "abcdef");
    try testing.expectEqual(@as(?*const Node, null), v1.root.find("channels"));
    const pixels1 = try expectField(v1.root, "pixels", 6, 6);
    try testing.expectEqual(@as(u64, 6), pixels1.count);

    // Version 2: the same map reads one more field and a larger array.
    const v2 = try fixture.parseOk("image", "IMG\x02\x02\x01\x03" ++ "abcdef");
    try testing.expectEqual(@as(u64, 3), (try expectField(v2.root, "channels", 6, 1)).value.unsigned);
    try testing.expectEqual(@as(u64, 6), (try expectField(v2.root, "pixels", 7, 6)).count);

    // Not enough pixel data: the failure names the field and its offset.
    const short = try fixture.parse("image", "IMG\x02\x02\x02\x03" ++ "abcdef");
    try testing.expectEqual(lente.Status.partial, short.status);
    try testing.expectEqual(lente.FailureKind.out_of_bounds, short.failure.?.kind);
    try testing.expectEqual(@as(u64, 7), short.failure.?.offset);
    try expectContains(short.failure.?.message, "array 'pixels' needs 12 bytes but only 6 remain");
    try expectContains(short.failure.?.where, "test.lua:");
}

test "position: seek, skip, tell, peek and at" {
    var fixture: Fixture = try .init(small, &.{
        \\lente.map("position", function(d)
        \\  d:check(d:size() == 8 and d:tell() == 0, "wrong size or start")
        \\  d:skip(2)
        \\  d:u8("third")
        \\  d:check(d:tell() == 3 and d:remaining() == 5, "wrong position after a read")
        \\  d:check(d:peek("u16le", 6) == 0x0807, "peek at an offset")
        \\  d:check(d:peek("u8") == 4, "peek at the cursor")
        \\  d:check(d:tell() == 3, "peek moved the cursor")
        \\  local value = d:at(6, function() return d:u16be("tail") end)
        \\  d:check(value == 0x0708, "at does not return the result of its body")
        \\  d:check(d:tell() == 3, "at did not restore the cursor")
        \\  d:seek(5)
        \\  d:u8("sixth")
        \\  d:seek(8)
        \\  d:check(d:remaining() == 0, "seeking to the end is allowed")
        \\end)
    });
    defer fixture.deinit();
    const result = try fixture.parseOk("position", "\x01\x02\x03\x04\x05\x06\x07\x08");
    try testing.expectEqual(@as(u64, 3), (try expectField(result.root, "third", 2, 1)).value.unsigned);
    try testing.expectEqual(@as(u64, 0x0708), (try expectField(result.root, "tail", 6, 2)).value.unsigned);
    try testing.expectEqual(@as(u64, 6), (try expectField(result.root, "sixth", 5, 1)).value.unsigned);
}

test "enums, flags and labels describe what a value means" {
    var fixture: Fixture = try .init(small, &.{
        \\local KIND = { [1] = "ONE", [2] = "TWO" }
        \\local BITS = { [1] = "X", [2] = "W", [4] = "R" }
        \\lente.map("labels", function(d)
        \\  local value, label = d:enum("kind", "u8", KIND)
        \\  d:check(value == 2 and label == "TWO", "enum must return the value and its label")
        \\  d:enum("other", "u8", KIND)
        \\  d:check(d:flags("perm", "u8", BITS) == 5, "flags must return the value")
        \\  d:u8("raw")
        \\  d:label("custom text")
        \\end)
    });
    defer fixture.deinit();
    const result = try fixture.parseOk("labels", "\x02\x09\x05\x00");
    try testing.expectEqualStrings("TWO", result.root.find("kind").?.label.?);
    try testing.expectEqual(@as(?[]const u8, null), result.root.find("other").?.label);
    // Flags are listed in ascending bit order, whatever the table order.
    try testing.expectEqualStrings("X R", result.root.find("perm").?.label.?);
    try testing.expectEqualStrings("custom text", result.root.find("raw").?.label.?);
}

test "T-07: a map can hand part of the data to another map" {
    var fixture: Fixture = try .init(small, &.{
        \\lente.map("inner", function(d)
        \\  d:magic("IN")
        \\  d:u8("value")
        \\  d:check(d:tell() == 3 and d:size() == 4, "an include must see only its own bytes")
        \\  d:seek(3)
        \\  d:u8("last")
        \\end)
        ,
        \\lente.map("outer", function(d)
        \\  d:magic("OUT")
        \\  local inner = d:include("inner", "payload", 4)
        \\  d:check(inner.value == 7 and d.payload.last == 9, "values of the included map are lost")
        \\  d:u8("after")
        \\  d:include("inner")
        \\end)
    });
    defer fixture.deinit();
    const result = try fixture.parseOk("outer", "OUT" ++ "IN\x07\x09" ++ "\x55" ++ "IN\x01\x02");
    const root = result.root;

    const payload = try expectField(root, "payload", 3, 4);
    try testing.expectEqual(lente.tree.Kind.include, payload.kind);
    try testing.expectEqualStrings("inner", payload.detail.?);
    // Offsets in the tree stay absolute even though the inner map counts from zero.
    try testing.expectEqual(@as(u64, 7), (try expectField(root, "payload.value", 5, 1)).value.unsigned);
    try testing.expectEqual(@as(u64, 9), (try expectField(root, "payload.last", 6, 1)).value.unsigned);
    // After an include with a length the cursor is right behind it.
    try testing.expectEqual(@as(u64, 0x55), (try expectField(root, "after", 7, 1)).value.unsigned);
    // Without a name or a length: named after the map, up to the end.
    _ = try expectField(root, "inner", 8, 4);
    try testing.expectEqual(@as(u64, 2), (try expectField(root, "inner.last", 11, 1)).value.unsigned);
}

test "code fields carry architecture and address" {
    var fixture: Fixture = try .init(small, &.{
        \\lente.map("code", function(d)
        \\  d:code("text", 4, "x86_64", 0x401000)
        \\  d:code("more", 2, "aarch64")
        \\end)
    });
    defer fixture.deinit();
    const result = try fixture.parseOk("code", "\x90\x90\x90\xc3\x00\x00");
    const text = try expectField(result.root, "text", 0, 4);
    try testing.expectEqualStrings("x86_64", text.detail.?);
    try testing.expectEqual(@as(u64, 0x401000), text.address);
    try testing.expectEqual(@as(u64, 0), (try expectField(result.root, "more", 4, 2)).address);
}

test "64-bit unsigned values keep their value in the tree" {
    var fixture: Fixture = try .init(small, &.{
        \\lente.map("wide", function(d)
        \\  local value = d:u64le("big")
        \\  d:check(value == -1, "Lua sees the two's complement value")
        \\  d:check(math.ult(1, value), "which still compares as unsigned with math.ult")
        \\end)
    });
    defer fixture.deinit();
    const result = try fixture.parseOk("wide", "\xff\xff\xff\xff\xff\xff\xff\xff");
    try testing.expectEqual(@as(u64, std.math.maxInt(u64)), result.root.find("big").?.value.unsigned);
}

test "names and labels taken from the data are made printable" {
    var fixture: Fixture = try .init(small, &.{
        \\lente.map("names", function(d)
        \\  local name = d:string("raw", 4)
        \\  d:u8(name)
        \\  d:label(name)
        \\  d:u8("")
        \\end)
    });
    defer fixture.deinit();
    const result = try fixture.parseOk("names", "a\x01\x1bz" ++ "\x05\x06");
    const named = result.root.find("a??z").?;
    try testing.expectEqualStrings("a??z", named.label.?);
    try testing.expectEqual(@as(u64, 6), result.root.find("?").?.value.unsigned);
}

// ---------------------------------------------------------------------------
// Failures
// ---------------------------------------------------------------------------

test "a signature that does not match stops before any field" {
    var fixture: Fixture = try .init(small, &.{fields_map});
    defer fixture.deinit();
    const result = try fixture.parse("fields", "XYZ plus more");
    try testing.expectEqual(lente.Status.failed, result.status);
    try testing.expectEqual(lente.FailureKind.bad_magic, result.failure.?.kind);
    try testing.expectEqual(@as(u64, 0), result.failure.?.offset);
    try expectContains(result.failure.?.message, "should be 4C 4E 54 but the data has 58 59 5A");

    const empty = try fixture.parse("fields", "");
    try expectContains(empty.failure.?.message, "the data has nothing");
}

test "truncated data gives a partial tree and the offset of the problem" {
    var fixture: Fixture = try .init(small, &.{fields_map});
    defer fixture.deinit();
    const result = try fixture.parse("fields", fields_bytes[0..11]);
    try testing.expectEqual(lente.Status.partial, result.status);
    const failure = result.failure.?;
    try testing.expectEqual(lente.FailureKind.out_of_bounds, failure.kind);
    try testing.expectEqual(@as(u64, 9), failure.offset);
    try expectContains(failure.message, "i32le 'f' needs 4 bytes but only 2 remain");
    try expectContains(failure.where, "test.lua:7");
    // What was read before the failure is still there.
    try testing.expectEqual(@as(u32, 5), result.node_count);
    try testing.expect(result.root.find("e") != null);
    try testing.expect(result.root.find("f") == null);
}

test "an unknown map is reported, not assumed" {
    var fixture: Fixture = try .init(small, &.{});
    defer fixture.deinit();
    const result = try fixture.parse("nope", "data");
    try testing.expectEqual(lente.Status.failed, result.status);
    try testing.expectEqual(lente.FailureKind.unknown_map, result.failure.?.kind);
}

test "maps can fail on purpose" {
    try expectBodyFails("d:fail('custom reason')", "", .map_error);
    try expectBodyFails("d:check(1 == 2, 'numbers disagree')", "", .map_error);
    try expectBodyFails("d:check(false)", "", .map_error);
    try expectBodyFails("error('raised by the map')", "", .map_error);
    try expectBodyFails("error({})", "", .map_error);
    try expectBodyFails("local missing = nil; return missing + 1", "", .map_error);
}

test "a Lua error keeps the line it came from" {
    var fixture: Fixture = try .init(small, &.{
        \\lente.map("broken", function(d)
        \\  d:u8("first")
        \\  local nothing = nil
        \\  return nothing.field
        \\end)
    });
    defer fixture.deinit();
    const failure = try fixture.parseFailure("broken", "\x01\x02", .map_error);
    try expectContains(failure.message, "test.lua:4:");
    try testing.expectEqual(@as(u64, 1), failure.offset);
}

test "reads and seeks outside the data are refused" {
    try expectBodyFails("d:u16le('x')", "\x01", .out_of_bounds);
    try expectBodyFails("d:seek(5)", "\x01\x02", .out_of_bounds);
    try expectBodyFails("d:skip(3)", "\x01\x02", .out_of_bounds);
    try expectBodyFails("d:at(9, function() end)", "\x01\x02", .out_of_bounds);
    try expectBodyFails("d:peek('u32le', 1)", "\x01\x02", .out_of_bounds);
    try expectBodyFails("d:seek(2); d:peek('u8')", "\x01\x02", .out_of_bounds);
    try expectBodyFails("d:bytes('b', 3)", "\x01\x02", .out_of_bounds);
    try expectBodyFails("d:string('s', 3)", "\x01\x02", .out_of_bounds);
    try expectBodyFails("d:cstring('s')", "no terminator", .out_of_bounds);
    try expectBodyFails("d:cstring('s', 2)", "abc\x00", .out_of_bounds);
    try expectBodyFails("d:code('c', 9, 'x86_64')", "\x90", .out_of_bounds);
    try expectBodyFails("d:include('probe', 'again', 99)", "\x01", .out_of_bounds);
    // A count so large that count * size overflows is still just out of bounds.
    try expectBodyFails("d:array('big', math.maxinteger, 'u64le')", "\x01\x02", .out_of_bounds);
}

test "wrong uses of the API are explained" {
    try expectBodyFails("d:u8(5)", "\x01", .invalid_argument);
    try expectBodyFails("d:u8()", "\x01", .invalid_argument);
    try expectBodyFails("d:magic('')", "\x01", .invalid_argument);
    try expectBodyFails("d:magic({})", "\x01", .invalid_argument);
    try expectBodyFails("d:code('c', 1, 'z80')", "\x01", .invalid_argument);
    try expectBodyFails("d:code('c', 1, 'x86_64', 'here')", "\x01", .invalid_argument);
    try expectBodyFails("d:seek(-1)", "\x01", .invalid_argument);
    try expectBodyFails("d:seek('start')", "\x01", .invalid_argument);
    try expectBodyFails("d:array('a', -1, 'u8')", "\x01", .map_error);
    try expectBodyFails("d:array('a', 1.5, 'u8')", "\x01", .map_error);
    try expectBodyFails("d:array('a', 1, 'u7')", "\x01", .map_error);
    try expectBodyFails("d:array('a', 1, 42)", "\x01", .map_error);
    try expectBodyFails("d:enum('e', 'nope', {})", "\x01", .map_error);
    try expectBodyFails("d:peek('nope')", "\x01", .map_error);
    try expectBodyFails("d:bytes('b', 'many')", "\x01", .map_error);
    try expectBodyFails("d:include('missing')", "\x01", .map_error);
    try expectBodyFails("d.field = 1", "\x01", .map_error);
}

test "a float that holds a whole number is accepted as a count" {
    var fixture: Fixture = try .init(small, &.{
        \\lente.map("counts", function(d)
        \\  d:array("pair", 4 / 2, "u8")
        \\  d:bytes("none", 0)
        \\  d:check(d:string("empty", 0) == "", "an empty string is still a string")
        \\end)
    });
    defer fixture.deinit();
    const result = try fixture.parseOk("counts", "\x01\x02");
    try testing.expectEqual(@as(u64, 2), result.root.find("pair").?.count);
}

// ---------------------------------------------------------------------------
// Sandbox and limits
// ---------------------------------------------------------------------------

test "T-02: nothing that reaches the host exists inside a map" {
    var fixture: Fixture = try .init(small, &.{
        \\lente.map("sandbox", function(d)
        \\  local forbidden = {
        \\    "io", "os", "package", "debug", "coroutine", "utf8",
        \\    "require", "dofile", "loadfile", "load", "loadstring",
        \\    "print", "warn", "collectgarbage",
        \\    "pcall", "xpcall", "next", "pairs",
        \\    "rawget", "rawset", "rawequal", "rawlen", "getmetatable", "setmetatable",
        \\    "_G",
        \\  }
        \\  for _, name in ipairs(forbidden) do
        \\    d:check(_ENV[name] == nil, name .. " is reachable")
        \\  end
        \\  local text = "x"
        \\  d:check(text.rep == nil and text.find == nil and text.match == nil and text.gmatch == nil
        \\    and text.gsub == nil and text.dump == nil and text.pack == nil and text.unpack == nil,
        \\    "a pattern or bulk string function is reachable through a string")
        \\  d:check(string.rep == nil and math.random == nil and math.randomseed == nil and table.sort == nil,
        \\    "a function removed from the libraries is reachable")
        \\  d:check(tostring({}) == "table" and tostring(d) == "table" and tostring(tostring) == "function",
        \\    "tostring leaks an address")
        \\  d:check(text:upper() == "X" and ("%d-%s"):format(7, "ok") == "7-ok" and table.concat({ "a", "b" }) == "ab",
        \\    "the safe functions must keep working")
        \\  d:check(lente.version ~= nil and math.type(1) == "integer", "the API itself is available")
        \\end)
    });
    defer fixture.deinit();
    _ = try fixture.parseOk("sandbox", "");
}

test "T-02: attempts to leave the sandbox end in an ordinary error" {
    const attempts = [_][]const u8{
        "io.open('/etc/hostname', 'r')",
        "os.execute('true')",
        "os.getenv('HOME')",
        "require('io')",
        "dofile('/etc/hostname')",
        "loadfile('/etc/hostname')",
        "load('return 1')()",
        "package.loadlib('libc.so.6', 'system')",
        "debug.getregistry()",
        "collectgarbage('count')",
        "getmetatable('').__index.rep = nil",
        "setmetatable({}, { __gc = function() end })",
        "return ('x'):rep(1000000000)",
        "return ('x'):gsub('.', 'y')",
        "return string.format('%p', 'x')",
        "return string.format('%s', {})",
        "return string.format({})",
    };
    for (attempts) |attempt| try expectBodyFails(attempt, "", .map_error);
}

test "T-02: precompiled chunks are refused" {
    const engine = try Engine.init(testing.allocator, small);
    defer engine.deinit();
    try testing.expectError(error.MapSyntax, engine.loadMap("chunk.luac", "\x1bLua\x55\x00\x19\x93\r\n\x1a\n"));
    try expectContains(engine.loadError(), "binary");
}

test "T-02: a map that never ends is stopped by the instruction budget" {
    var fixture: Fixture = try .init(small, &.{
        \\lente.map("endless", function(d)
        \\  d:u8("before")
        \\  local n = 0
        \\  while true do n = n + 1 end
        \\end)
        ,
        \\lente.map("fine", function(d) d:u8("value") end)
    });
    defer fixture.deinit();
    const failure = try fixture.parseFailure("endless", "\x01\x02", .budget_exceeded);
    try expectContains(failure.message, "200000 instructions");
    try testing.expectEqual(@as(u64, 1), failure.offset);

    // The engine is still usable, with a fresh budget.
    _ = try fixture.parseOk("fine", "\x07");
}

test "T-02: an endless loop while loading a map is stopped too" {
    const engine = try Engine.init(testing.allocator, small);
    defer engine.deinit();
    try testing.expectError(error.MapFailed, engine.loadMap("loop.lua", "while true do end"));
    try expectContains(engine.loadError(), "instructions");
    try testing.expectEqual(@as(usize, 0), engine.maps().len);
}

test "T-02: a map cannot take more memory than its cap" {
    var limits = small;
    limits.memory_bytes = 2 * 1024 * 1024;
    limits.instruction_budget = 50_000_000;
    var fixture: Fixture = try .init(limits, &.{
        \\lente.map("hungry", function(d)
        \\  local text = "0123456789abcdef"
        \\  while true do text = text .. text end
        \\end)
        ,
        \\lente.map("fine", function(d) d:u8("value") end)
    });
    defer fixture.deinit();
    const failure = try fixture.parseFailure("hungry", "", .memory_exceeded);
    try expectContains(failure.message, "2097152 bytes");
    try testing.expect(fixture.engine.memoryPeak() <= limits.memory_bytes);
    _ = try fixture.parseOk("fine", "\x07");
}

test "an engine that cannot even hold its own set-up fails cleanly" {
    var limits = small;
    limits.memory_bytes = 2048;
    if (Engine.init(testing.allocator, limits)) |engine| {
        engine.deinit();
        return error.TestExpectedError;
    } else |err| {
        try testing.expect(err == error.OutOfMemory or err == error.PreludeFailed);
    }
}

test "limits on fields, depth and string size" {
    var fixture: Fixture = try .init(small, &.{
        \\lente.map("many", function(d)
        \\  d:array("items", 100000, function(d) d:u8("x") end)
        \\end)
        ,
        \\lente.map("hollow", function(d)
        \\  d:array("items", 1000000000000, function() end)
        \\end)
        ,
        \\lente.map("deep", function(d) d:include("deep") end)
        ,
        \\lente.map("long", function(d) d:string("text", 65) end)
    });
    defer fixture.deinit();
    const data: [2000]u8 = @splat(0);

    const many = try fixture.parseFailure("many", &data, .limit_exceeded);
    try expectContains(many.message, "more than 500 fields");
    // Elements that read nothing cannot be used to spin forever either.
    _ = try fixture.parseFailure("hollow", &data, .limit_exceeded);
    const deep = try fixture.parseFailure("deep", &data, .limit_exceeded);
    try expectContains(deep.message, "nested more than 12 levels");
    const long = try fixture.parseFailure("long", &data, .limit_exceeded);
    try expectContains(long.message, "the limit is 64");
}

test "T-09: a map can declare the target protected and the analysis stops" {
    var fixture: Fixture = try .init(small, &.{
        \\lente.map("vault", function(d)
        \\  d:magic("VLT")
        \\  local flags = d:u8("flags")
        \\  if flags & 1 ~= 0 then
        \\    d:protected("the payload is encrypted")
        \\  end
        \\  d:u8("payload")
        \\end)
    });
    defer fixture.deinit();

    const open = try fixture.parseOk("vault", "VLT\x00\x2a");
    try testing.expect(open.root.find("payload") != null);

    const locked = try fixture.parse("vault", "VLT\x01\x2a");
    try testing.expectEqual(lente.Status.protected, locked.status);
    try testing.expectEqual(lente.FailureKind.protected, locked.failure.?.kind);
    try testing.expectEqualStrings("the payload is encrypted", locked.failure.?.message);
    // Nothing behind the declaration was read.
    try testing.expect(locked.root.find("payload") == null);
}

// ---------------------------------------------------------------------------
// Loading maps
// ---------------------------------------------------------------------------

test "loading reports which maps a source defined" {
    const engine = try Engine.init(testing.allocator, small);
    defer engine.deinit();

    const defined = try engine.loadMap("two.lua",
        \\lente.map("first", function(d) end)
        \\lente.map("second", { version = 3 }, function(d) end)
    );
    try testing.expectEqual(@as(usize, 2), defined.len);
    try testing.expectEqualStrings("first", defined[0].name);
    try testing.expectEqualStrings("0", defined[0].version);
    try testing.expectEqualStrings("3", defined[1].version);

    const nothing = try engine.loadMap("empty.lua", "local unused = 1");
    try testing.expectEqual(@as(usize, 0), nothing.len);
    try testing.expectEqual(@as(usize, 2), engine.maps().len);
}

test "broken maps say what is wrong and where" {
    const engine = try Engine.init(testing.allocator, small);
    defer engine.deinit();

    try testing.expectError(error.MapSyntax, engine.loadMap("syntax.lua", "lente.map('x', function(d)\n  d:u8(\nend)"));
    try expectContains(engine.loadError(), "syntax.lua:3:");

    const invalid = [_][]const u8{
        "lente.map('Upper', function(d) end)",
        "lente.map('1digit', function(d) end)",
        "lente.map('', function(d) end)",
        "lente.map('name_that_is_far_too_long_for_a_map_x', function(d) end)",
        "lente.map(42, function(d) end)",
        "lente.map('no_function')",
        "lente.map('bad_meta', 7, function(d) end)",
        "lente.map('twice', function(d) end) lente.map('twice', function(d) end)",
        "error('refuses to load')",
    };
    for (invalid) |source| {
        try testing.expectError(error.MapFailed, engine.loadMap("invalid.lua", source));
        try expectContains(engine.loadError(), "invalid.lua:1:");
    }
}

test "limits on map size and count" {
    var limits = small;
    limits.max_map_source_bytes = 64;
    limits.max_maps = 2;
    const engine = try Engine.init(testing.allocator, limits);
    defer engine.deinit();

    const padding: [65]u8 = @splat(' ');
    try testing.expectError(error.MapTooLarge, engine.loadMap("big.lua", &padding));
    try expectContains(engine.loadError(), "64 bytes");

    _ = try engine.loadMap("a.lua", "lente.map('a', function(d) end)");
    _ = try engine.loadMap("b.lua", "lente.map('b', function(d) end)");
    try testing.expectError(error.MapFailed, engine.loadMap("c.lua", "lente.map('c', function(d) end)"));
    try expectContains(engine.loadError(), "more than 2 maps");
}

// ---------------------------------------------------------------------------
// Output
// ---------------------------------------------------------------------------

fn toJson(result: lente.Result, bytes: []const u8, options: lente.json.Options) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    errdefer out.deinit();
    try lente.json.write(&out.writer, result, bytes, options);
    return out.toOwnedSlice();
}

test "T-11: the same input and map always give the same JSON" {
    var first: Fixture = try .init(small, &.{fields_map});
    defer first.deinit();
    var second: Fixture = try .init(small, &.{fields_map});
    defer second.deinit();

    const a = try toJson(try first.parseOk("fields", fields_bytes), fields_bytes, .{});
    defer testing.allocator.free(a);
    // Again on the same engine, and on a different one.
    const b = try toJson(try first.parseOk("fields", fields_bytes), fields_bytes, .{});
    defer testing.allocator.free(b);
    const c = try toJson(try second.parseOk("fields", fields_bytes), fields_bytes, .{});
    defer testing.allocator.free(c);

    try testing.expectEqualStrings(a, b);
    try testing.expectEqualStrings(a, c);
}

test "the JSON says where every value came from" {
    var fixture: Fixture = try .init(small, &.{fields_map});
    defer fixture.deinit();
    const text = try toJson(try fixture.parseOk("fields", fields_bytes), fields_bytes, .{});
    defer testing.allocator.free(text);

    try expectContains(text, "{\"format\":\"lente-tree\",\"format_version\":1,\"engine\":\"");
    try expectContains(text, "\"map\":{\"name\":\"fields\",\"version\":\"1.2.3\"}");
    try expectContains(text, "\"target\":{\"size\":44,\"sha256\":\"");
    try expectContains(text, "\"status\":\"ok\",\"fields\":12,\"error\":null");
    try expectContains(text, "{\"name\":\"magic\",\"type\":\"magic\",\"offset\":0,\"length\":3,\"value\":\"LNT\"}");
    try expectContains(text, "{\"name\":\"b\",\"type\":\"i8\",\"offset\":4,\"length\":1,\"value\":-2}");
    try expectContains(text, "{\"name\":\"c\",\"type\":\"u16le\",\"offset\":5,\"length\":2,\"value\":4660}");
    try expectContains(text, "{\"name\":\"h\",\"type\":\"f32le\",\"offset\":21,\"length\":4,\"value\":1}");
    try expectContains(text, "{\"name\":\"title\",\"type\":\"cstring\",\"offset\":30,\"length\":3,\"value\":\"hi\"}");
    try expectContains(text, "{\"name\":\"blob\",\"type\":\"bytes\",\"offset\":33,\"length\":3,\"hex\":\"aabbcc\"}");
    try expectContains(text, "\"element\":\"u16le\",\"count\":4,\"values\":[1,2,3,4]}");
    try testing.expect(text[text.len - 1] == '\n');
}

test "JSON stays valid for failures, labels, raw bytes and non-finite numbers" {
    var fixture: Fixture = try .init(small, &.{
        \\lente.map("odd", function(d)
        \\  d:struct("header", function(d)
        \\    d:enum("kind", "u8", { [1] = "A \"quoted\" label" })
        \\    d:string("raw", 2)
        \\    d:f32le("nan")
        \\  end)
        \\  d:array("items", 1, function(d) d:code("fn", 1, "aarch64", 64) end)
        \\  d:array("long", 3, "u8")
        \\  d:bytes("blob", 3)
        \\  d:fail("line one\nline two\ttab")
        \\end)
    });
    defer fixture.deinit();
    const bytes = "\x01\xff\xfe\x00\x00\xc0\x7f" ++ "\xc3" ++ "abc" ++ "xyz";
    const result = try fixture.parse("odd", bytes);
    try testing.expectEqual(lente.Status.partial, result.status);

    const compact = try toJson(result, bytes, .{ .inline_array_max = 2, .inline_bytes_max = 2 });
    defer testing.allocator.free(compact);
    try expectContains(compact, "\"label\":\"A \\\"quoted\\\" label\"");
    // Bytes that are not UTF-8 are given as hexadecimal instead of a string.
    try expectContains(compact, "{\"name\":\"raw\",\"type\":\"string\",\"offset\":1,\"length\":2,\"hex\":\"fffe\"}");
    try expectContains(compact, "\"type\":\"f32le\",\"offset\":3,\"length\":4,\"value\":null}");
    try expectContains(compact, "\"type\":\"code\",\"offset\":7,\"length\":1,\"arch\":\"aarch64\",\"address\":64}");
    // Arrays and blobs over the inline limits are described, not dumped.
    try expectContains(compact, "{\"name\":\"long\",\"type\":\"array\",\"offset\":8,\"length\":3,\"element\":\"u8\",\"count\":3}");
    try expectContains(compact, "{\"name\":\"blob\",\"type\":\"bytes\",\"offset\":11,\"length\":3}");
    try expectContains(compact, "\"error\":{\"kind\":\"map_error\",\"offset\":14,\"message\":\"line one\\nline two\\ttab\",\"where\":\"test.lua:");

    const pretty = try toJson(result, bytes, .{ .pretty = true });
    defer testing.allocator.free(pretty);
    try expectContains(pretty, "{\n  \"format\": \"lente-tree\",\n  \"format_version\": 1,");
    try expectContains(pretty, "\n    \"children\": [\n      {\n        \"name\": \"header\",");
}

test "JSON strings escape what JSON requires" {
    var buffer: [128]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buffer);
    try lente.json.writeString(&out, "a\"b\\c\nd\re\tf\x01\x7f");
    try testing.expectEqualStrings("\"a\\\"b\\\\c\\nd\\re\\tf\\u0001\\u007f\"", out.buffered());

    out = .fixed(&buffer);
    try lente.json.writeString(&out, "ma\xc3\xb1ana");
    try testing.expectEqualStrings("\"ma\xc3\xb1ana\"", out.buffered());

    out = .fixed(&buffer);
    try lente.json.writeString(&out, "bad\xff");
    try testing.expectEqualStrings("\"bad\\u00ff\"", out.buffered());
}

test "the text views show the same tree" {
    var fixture: Fixture = try .init(small, &.{
        \\lente.map("small", function(d)
        \\  d:magic("SM")
        \\  d:struct("header", function(d)
        \\    d:enum("kind", "u8", { [2] = "TWO" })
        \\    d:i8("delta")
        \\    d:f32le("ratio")
        \\  end)
        \\  d:array("items", 2, function(d)
        \\    d:cstring("name")
        \\  end)
        \\  d:array("data", 3, "u16be")
        \\  d:bytes("blob", 20)
        \\  d:code("fn", 1, "x86_64", 4096)
        \\  d:include("small_inner", "inner", 1)
        \\end)
        \\lente.map("small_inner", function(d) d:u8("x") end)
    });
    defer fixture.deinit();
    const filler: [20]u8 = @splat(0xAB);
    const bytes = "SM" ++ "\x02\xff\x00\x00\x00\x3f" ++ "a\x00" ++ "b\"\x01\x00" ++
        "\x00\x01\x00\x02\x00\x03" ++ filler ++ "\xc3" ++ "\x2a";
    const result = try fixture.parseOk("small", bytes);

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try lente.render.writePaths(&out.writer, result.root, bytes);
    try testing.expectEqualStrings(
        "small.magic\t0\t2\tmagic\t\"SM\"\t\n" ++
            "small.header.kind\t2\t1\tu8\t2\tTWO\n" ++
            "small.header.delta\t3\t1\ti8\t-1\t\n" ++
            "small.header.ratio\t4\t4\tf32le\t0.5\t\n" ++
            "small.items[0].name\t8\t2\tcstring\t\"a\"\t\n" ++
            "small.items[1].name\t10\t4\tcstring\t\"b\\\"\\x01\"\t\n" ++
            "small.data\t14\t6\tarray\t3 x u16be\t\n" ++
            "small.blob\t20\t20\tbytes\tAB AB AB AB AB AB AB AB AB AB AB AB AB AB AB AB ...\t\n" ++
            "small.fn\t40\t1\tcode\tx86_64 at 0x1000\t\n" ++
            "small.inner.x\t41\t1\tu8\t42\t\n",
        out.written(),
    );

    out.clearRetainingCapacity();
    try lente.render.writeTree(&out.writer, result.root, bytes, .{ .max_children = 1 });
    const text = out.written();
    try expectContains(text, "small                             struct   0x00000000 +42       7 fields\n");
    try expectContains(text, "  magic                           magic    0x00000000 +2        \"SM\"\n");
    // Only the first child of each container, then a summary of the rest.
    try expectContains(text, "  ... 6 more\n");
    try testing.expect(std.mem.find(u8, text, "header") == null);

    out.clearRetainingCapacity();
    try lente.render.writeTree(&out.writer, result.root, bytes, .{});
    const full = out.written();
    try expectContains(full, "    kind                          u8       0x00000002 +1        2  TWO\n");
    try expectContains(full, "  items                           array    0x00000008 +6        2 items\n");
    try expectContains(full, "    [1]                           struct   0x0000000A +4        1 fields\n");
    try expectContains(full, "  inner                           include  0x00000029 +1        map small_inner, 1 fields\n");

    out.clearRetainingCapacity();
    try lente.render.writeTree(&out.writer, result.root, bytes, .{ .max_depth = 0 });
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, out.written(), "\n"));
}

test "long text is cut in previews" {
    var buffer: [256]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buffer);
    const long: [60]u8 = @splat('x');
    const kept: [48]u8 = @splat('x');
    try lente.render.writeQuoted(&out, &long);
    try testing.expectEqualStrings("\"" ++ kept ++ "\"...", out.buffered());
}

// ---------------------------------------------------------------------------
// Fuzzing
// ---------------------------------------------------------------------------

test "fuzz T-03: no input makes a parse crash, leak or read out of bounds" {
    try testing.fuzz({}, fuzzParse, .{});
}

fn fuzzParse(_: void, smith: *testing.Smith) !void {
    var fixture: Fixture = try .init(small, &.{
        \\lente.map("fuzzed", function(d)
        \\  d:magic("FZ")
        \\  local count = d:u8("count")
        \\  d:array("entries", count, function(d)
        \\    local kind = d:enum("kind", "u8", { [0] = "RAW", [1] = "TEXT", [2] = "NESTED" })
        \\    local offset = d:u16le("offset")
        \\    local size = d:u16le("size")
        \\    d:at(offset, function()
        \\      if kind == 1 then
        \\        d:cstring("text", size)
        \\      elseif kind == 2 then
        \\        d:include("fuzzed", "nested", size)
        \\      else
        \\        d:bytes("data", size)
        \\      end
        \\    end)
        \\  end)
        \\  d:array("tail", d:remaining() // 4, "u32be")
        \\end)
    });
    defer fixture.deinit();

    var buffer: [512]u8 = undefined;
    var len = smith.slice(&buffer);
    // Most inputs start with the signature so the parser goes deeper.
    if (len >= 3 and smith.valueRangeAtMost(u8, 0, 3) != 0) {
        buffer[0] = 'F';
        buffer[1] = 'Z';
        buffer[2] &= 0x07;
    }
    if (len > 0 and smith.value(bool)) len -= 1;
    const bytes = buffer[0..len];

    const result = try fixture.parse("fuzzed", bytes);
    try checkTree(result.root, bytes.len);
    // Whatever came out must also survive being written.
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try lente.json.write(&out.writer, result, bytes, .{});
    try lente.render.writePaths(&out.writer, result.root, bytes);
}

/// Every field must lie inside the data.
fn checkTree(node: *const Node, size: u64) !void {
    try testing.expect(node.offset <= size);
    try testing.expect(node.length <= size - node.offset);
    var it = node.children();
    while (it.next()) |child| try checkTree(child, size);
}
