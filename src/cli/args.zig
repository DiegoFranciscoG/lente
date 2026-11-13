//! Command-line arguments: positionals plus `--name value` and `--flag`.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Kind = enum { flag, value };

pub const Option = struct {
    name: []const u8,
    kind: Kind = .value,
};

pub const Problem = union(enum) {
    none,
    unknown_option: []const u8,
    missing_value: []const u8,
};

pub const Parsed = struct {
    positionals: []const []const u8,
    options: []const Option,
    values: []const ?[]const u8,

    /// Value of an option, or null when it was not given.
    pub fn get(parsed: Parsed, name: []const u8) ?[]const u8 {
        for (parsed.options, parsed.values) |option, value| {
            if (std.mem.eql(u8, option.name, name)) return value;
        }
        return null;
    }

    pub fn has(parsed: Parsed, name: []const u8) bool {
        return parsed.get(name) != null;
    }
};

/// Splits `argv` according to `options`. Options may appear anywhere; "--"
/// ends them, so a file whose name starts with dashes can still be named.
pub fn parse(
    arena: Allocator,
    argv: []const []const u8,
    options: []const Option,
    problem: *Problem,
) error{ Invalid, OutOfMemory }!Parsed {
    problem.* = .none;
    var positionals: std.ArrayList([]const u8) = .empty;
    const values = try arena.alloc(?[]const u8, options.len);
    @memset(values, null);

    var index: usize = 0;
    var only_positionals = false;
    while (index < argv.len) : (index += 1) {
        const arg = argv[index];
        if (only_positionals or !std.mem.startsWith(u8, arg, "--")) {
            try positionals.append(arena, arg);
            continue;
        }
        if (arg.len == 2) {
            only_positionals = true;
            continue;
        }
        const slot = for (options, 0..) |option, position| {
            if (std.mem.eql(u8, option.name, arg)) break position;
        } else {
            problem.* = .{ .unknown_option = arg };
            return error.Invalid;
        };
        switch (options[slot].kind) {
            .flag => values[slot] = "",
            .value => {
                if (index + 1 >= argv.len) {
                    problem.* = .{ .missing_value = arg };
                    return error.Invalid;
                }
                index += 1;
                values[slot] = argv[index];
            },
        }
    }
    return .{ .positionals = try positionals.toOwnedSlice(arena), .options = options, .values = values };
}

/// Decimal, or hexadecimal with a 0x prefix.
pub fn parseNumber(text: []const u8) ?u64 {
    if (text.len > 2 and text[0] == '0' and (text[1] == 'x' or text[1] == 'X')) {
        return std.fmt.parseInt(u64, text[2..], 16) catch null;
    }
    return std.fmt.parseInt(u64, text, 10) catch null;
}

const test_options = [_]Option{
    .{ .name = "--offset" },
    .{ .name = "--text", .kind = .flag },
};

test "positionals, values and flags are told apart" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var problem: Problem = .none;
    const parsed = try parse(arena_state.allocator(), &.{ "file.bin", "--offset", "0x10", "--text", "needle" }, &test_options, &problem);
    try std.testing.expectEqual(@as(usize, 2), parsed.positionals.len);
    try std.testing.expectEqualStrings("file.bin", parsed.positionals[0]);
    try std.testing.expectEqualStrings("needle", parsed.positionals[1]);
    try std.testing.expectEqualStrings("0x10", parsed.get("--offset").?);
    try std.testing.expect(parsed.has("--text"));
    try std.testing.expect(!parsed.has("--missing"));
}

test "a double dash ends the options" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var problem: Problem = .none;
    const parsed = try parse(arena_state.allocator(), &.{ "--", "--text" }, &test_options, &problem);
    try std.testing.expectEqualStrings("--text", parsed.positionals[0]);
    try std.testing.expect(!parsed.has("--text"));
}

test "unknown options and missing values are reported" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var problem: Problem = .none;
    try std.testing.expectError(error.Invalid, parse(arena_state.allocator(), &.{"--nope"}, &test_options, &problem));
    try std.testing.expectEqualStrings("--nope", problem.unknown_option);
    try std.testing.expectError(error.Invalid, parse(arena_state.allocator(), &.{"--offset"}, &test_options, &problem));
    try std.testing.expectEqualStrings("--offset", problem.missing_value);
}

test "numbers are decimal or hexadecimal" {
    try std.testing.expectEqual(@as(?u64, 64), parseNumber("64"));
    try std.testing.expectEqual(@as(?u64, 64), parseNumber("0x40"));
    try std.testing.expectEqual(@as(?u64, 255), parseNumber("0XfF"));
    try std.testing.expectEqual(@as(?u64, null), parseNumber("0x"));
    try std.testing.expectEqual(@as(?u64, null), parseNumber("12ab"));
    try std.testing.expectEqual(@as(?u64, null), parseNumber("-1"));
    try std.testing.expectEqual(@as(?u64, null), parseNumber(""));
}
