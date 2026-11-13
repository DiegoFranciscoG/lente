//! The ELF map against the sample targets. The field-by-field comparison
//! with readelf is `zig build elf-check` (T-05); these tests pin what does
//! not need an external tool.

const std = @import("std");
const testing = std.testing;
const lente = @import("lente_engine");
const support = @import("support.zig");
const samples = support.samples;
const Node = lente.tree.Node;

const Expected = struct {
    path: []const u8,
    class: u64,
    data: u64,
    machine: u64,
    /// Label of e_type, when the toolchain leaves no choice.
    kind: ?[]const u8,
};

const expected = [_]Expected{
    .{ .path = samples.sample_x86_64, .class = 2, .data = 1, .machine = 62, .kind = "EXEC" },
    .{ .path = samples.sample_aarch64, .class = 2, .data = 1, .machine = 183, .kind = "EXEC" },
    .{ .path = samples.sample_arm, .class = 1, .data = 1, .machine = 40, .kind = "EXEC" },
    .{ .path = samples.sample_s390x, .class = 2, .data = 2, .machine = 22, .kind = "EXEC" },
    .{ .path = samples.sample_mips, .class = 1, .data = 2, .machine = 8, .kind = "EXEC" },
    .{ .path = samples.sample_dynamic, .class = 2, .data = 1, .machine = 62, .kind = null },
    .{ .path = samples.sample_object, .class = 2, .data = 1, .machine = 62, .kind = "REL" },
};

const Parsed = struct {
    engine: *lente.Engine,
    arena: std.heap.ArenaAllocator,
    bytes: []u8,
    result: lente.Result,

    fn init(path: []const u8) !Parsed {
        const gpa = testing.allocator;
        const bytes = try support.readFile(gpa, testing.io, path);
        errdefer gpa.free(bytes);
        const engine = try support.engineWithMaps(gpa);
        errdefer engine.deinit();
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const result = try engine.parse(arena.allocator(), "elf", bytes);
        return .{ .engine = engine, .arena = arena, .bytes = bytes, .result = result };
    }

    fn deinit(parsed: *Parsed) void {
        parsed.arena.deinit();
        parsed.engine.deinit();
        testing.allocator.free(parsed.bytes);
    }
};

fn expectInside(node: *const Node, size: u64) !void {
    try testing.expect(node.offset <= size);
    try testing.expect(node.length <= size - node.offset);
    var it = node.children();
    while (it.next()) |child| try expectInside(child, size);
}

/// The symbol with this name in `.symtab`, as the tree element that holds it.
fn findSymbol(root: *const Node, name: []const u8) ?*const Node {
    const table = root.find("symbols.symtab") orelse return null;
    var it = table.children();
    while (it.next()) |symbol| {
        const symbol_name = symbol.child("name") orelse continue;
        if (std.mem.eql(u8, symbol_name.value.text, name)) return symbol;
    }
    return null;
}

test "every sample is described completely: 32 and 64 bit, both byte orders" {
    for (expected) |sample| {
        var parsed = try Parsed.init(sample.path);
        defer parsed.deinit();
        const root = parsed.result.root;
        if (parsed.result.failure) |failure| {
            std.debug.print("{s}: {s} at 0x{X}\n", .{ sample.path, failure.message, failure.offset });
            return error.TestUnexpectedFailure;
        }

        try testing.expectEqual(sample.class, root.find("header.e_ident.class").?.value.unsigned);
        try testing.expectEqual(sample.data, root.find("header.e_ident.data").?.value.unsigned);
        try testing.expectEqual(sample.machine, root.find("header.e_machine").?.value.unsigned);
        if (sample.kind) |kind| try testing.expectEqualStrings(kind, root.find("header.e_type").?.label.?);

        // The section names resolve, whatever the class and the byte order.
        try testing.expect(root.find("section_headers[1].name") != null);
        try testing.expect(findSymbol(root, "lente_sample_checksum") != null);
        try expectInside(root, parsed.bytes.len);
    }
}

test "functions are offered as code where LENTE can disassemble" {
    const cases = [_]struct { path: []const u8, arch: []const u8 }{
        .{ .path = samples.sample_x86_64, .arch = "x86_64" },
        .{ .path = samples.sample_aarch64, .arch = "aarch64" },
        .{ .path = samples.sample_object, .arch = "x86_64" },
    };
    for (cases) |case| {
        var parsed = try Parsed.init(case.path);
        defer parsed.deinit();
        const root = parsed.result.root;

        const function = root.find("functions.lente_sample_checksum") orelse return error.TestExpectedField;
        try testing.expectEqual(lente.tree.Kind.code, function.kind);
        try testing.expectEqualStrings(case.arch, function.detail.?);
        try testing.expect(function.length > 0);

        // The code field starts at the address the symbol table gives.
        const symbol = findSymbol(root, "lente_sample_checksum").?;
        try testing.expectEqual(symbol.child("st_value").?.value.unsigned, function.address);
        try testing.expectEqual(symbol.child("st_size").?.value.unsigned, function.length);
        try testing.expectEqualStrings("GLOBAL FUNC", symbol.child("st_info").?.label.?);

        // And it lies inside the executable section that holds it.
        const text = root.find("code.text").?;
        try testing.expect(function.offset >= text.offset and function.end() <= text.end());
    }
}

test "architectures without a disassembler get no code fields" {
    var parsed = try Parsed.init(samples.sample_s390x);
    defer parsed.deinit();
    try testing.expect(parsed.result.root.find("code") == null);
    try testing.expect(parsed.result.root.find("functions") == null);
}

test "a dynamic executable shows its interpreter and the libraries it needs" {
    var parsed = try Parsed.init(samples.sample_dynamic);
    defer parsed.deinit();
    const root = parsed.result.root;

    const interpreter = root.find("interpreter") orelse return error.TestExpectedField;
    try testing.expect(std.mem.startsWith(u8, interpreter.value.text, "/lib"));

    const dynamic = root.find("dynamic") orelse return error.TestExpectedField;
    var needs_libc = false;
    var it = dynamic.children();
    while (it.next()) |entry| {
        const tag = entry.child("d_tag").?;
        if (tag.label == null or !std.mem.eql(u8, tag.label.?, "NEEDED")) continue;
        if (std.mem.startsWith(u8, entry.child("string").?.value.text, "libc.so")) needs_libc = true;
    }
    try testing.expect(needs_libc);
    try testing.expect(root.find("symbols.dynsym") != null);
}

test "a relocatable object has sections and symbols but no segments" {
    var parsed = try Parsed.init(samples.sample_object);
    defer parsed.deinit();
    const root = parsed.result.root;
    try testing.expect(root.find("program_headers") == null);
    try testing.expect(root.find("interpreter") == null);
    try testing.expectEqual(@as(u64, 0), root.find("header.e_phnum").?.value.unsigned);
    // In an object the address of a function is its offset in the section.
    try testing.expectEqual(@as(u64, 0), root.find("functions.lente_sample_checksum").?.address);
}

test "a truncated ELF gives a partial tree, not a crash" {
    const gpa = testing.allocator;
    const bytes = try support.readFile(gpa, testing.io, samples.sample_x86_64);
    defer gpa.free(bytes);
    const engine = try support.engineWithMaps(gpa);
    defer engine.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();

    const lengths = [_]usize{ 0, 3, 4, 17, 63, 64, 200, 4096 };
    for (lengths) |length| {
        const result = try engine.parse(arena.allocator(), "elf", bytes[0..length]);
        try testing.expect(result.status != .ok);
        try testing.expect(result.failure.?.offset <= length);
        try expectInside(result.root, length);
    }
}

test "fuzz T-03: a damaged ELF never makes the map read out of bounds" {
    try testing.fuzz({}, fuzzElf, .{});
}

fn fuzzElf(_: void, smith: *testing.Smith) !void {
    const gpa = testing.allocator;
    // The object file is small and has every table the map follows.
    const original = try support.readFile(gpa, testing.io, samples.sample_object);
    defer gpa.free(original);

    // Damage a handful of bytes, most of them in the headers.
    var damage = smith.valueRangeAtMost(u8, 1, 12);
    while (damage > 0) : (damage -= 1) {
        const in_header = smith.value(bool);
        const limit: u32 = @intCast(if (in_header) @min(original.len, 64) else original.len);
        const at = smith.valueRangeLessThan(u32, 0, limit);
        original[at] = smith.value(u8);
    }
    const whole: u32 = @intCast(original.len);
    const length = if (smith.value(bool)) whole else smith.valueRangeAtMost(u32, 0, whole);

    const engine = try support.engineWithMaps(gpa);
    defer engine.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const result = try engine.parse(arena.allocator(), "elf", original[0..length]);
    try expectInside(result.root, length);
}
