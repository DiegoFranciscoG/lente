//! Commands that look at the bytes of a file without interpreting a format.

const std = @import("std");
const core = @import("lente_core");
const cli = @import("root.zig");
const project = @import("project.zig");
const args = cli.args;
const Context = cli.Context;
const CommandError = cli.CommandError;

const label_width = 12;
const bar_width = 32;

/// "label       value": labels are padded by characters, not by bytes, so
/// accented ones line up too.
pub fn label(ctx: *Context, text: []const u8) CommandError!void {
    const shown = std.unicode.utf8CountCodepoints(text) catch text.len;
    try ctx.out.writeAll(text);
    try ctx.out.splatByteAll(' ', if (shown >= label_width) 1 else label_width - shown);
}

pub fn info(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &.{});
    try ctx.expect(parsed, &.{"<file>"}, 0);
    const path = parsed.positionals[0];
    var target = try ctx.openTarget(path);
    defer target.close(ctx.io);
    const bytes = target.bytes;
    const msg = ctx.msg;
    const out = ctx.out;

    try label(ctx, msg.label_file);
    try out.print("{s}\n", .{path});
    try label(ctx, msg.label_size);
    try out.print("{d} {s}\n", .{ bytes.len, msg.value_bytes });

    try label(ctx, msg.label_type);
    const signature = core.magic.detect(bytes);
    if (signature) |found| {
        try out.print("{s} ({s})\n", .{ found.name, found.description });
    } else {
        try out.print("{s}\n", .{msg.value_unknown});
    }
    if (signature) |found| if (found.map) |map_name| {
        try label(ctx, msg.label_map);
        try out.print("{s}\n", .{map_name});
    };

    try label(ctx, msg.label_sha256);
    try out.print("{s}\n", .{core.hash.sha256Hex(bytes)});
    try label(ctx, msg.label_crc32);
    try out.print("{X:0>8}\n", .{core.hash.crc32(bytes)});

    // Identifying a protected file is fine; measuring its content is not.
    const record = try project.lookup(ctx, bytes);
    const stop = core.protection.check(bytes, if (record) |known| known.protection else .none);
    try label(ctx, msg.label_entropy);
    if (stop == null) {
        try out.print("{d:.2} {s}\n", .{ core.entropy.shannon(bytes), msg.value_bits_per_byte });
    } else {
        try out.print("{s}\n", .{msg.not_analysed});
    }
    try label(ctx, msg.label_protection);
    if (stop) |found| {
        const reason = if (found.declared) msg.protected_declared else found.reason;
        try out.print("{s} ({s})\n", .{ @tagName(found.state), reason });
    } else {
        try out.print("{s}\n", .{msg.value_none});
    }
    if (record) |known| {
        try label(ctx, msg.label_origin);
        try out.print("{s}\n", .{known.origin});
    }
}

pub fn hex(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &.{
        .{ .name = "--offset" },
        .{ .name = "--length" },
        .{ .name = "--width" },
    });
    try ctx.expect(parsed, &.{"<file>"}, 0);
    var target = try ctx.openTarget(parsed.positionals[0]);
    defer target.close(ctx.io);
    _ = try ctx.guard(target.bytes);

    const size: u64 = target.bytes.len;
    const offset = @min(try ctx.numberOption(parsed, "--offset", 0), size);
    const length = @min(try ctx.numberOption(parsed, "--length", size - offset), size - offset);
    const width = try ctx.numberOption(parsed, "--width", core.defaults.hexdump_bytes_per_line);
    if (width == 0 or width > 64) return ctx.fail(ctx.msg.invalid_number, &.{parsed.get("--width").?});

    try core.hexdump.write(ctx.out, target.bytes[@intCast(offset)..][0..@intCast(length)], .{
        .bytes_per_line = @intCast(width),
        .base_offset = offset,
    });
}

pub fn entropy(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &.{.{ .name = "--block" }});
    try ctx.expect(parsed, &.{"<file>"}, 0);
    var target = try ctx.openTarget(parsed.positionals[0]);
    defer target.close(ctx.io);
    _ = try ctx.guard(target.bytes);

    const block = try ctx.numberOption(parsed, "--block", core.defaults.entropy_block_bytes);
    if (block == 0) return ctx.fail(ctx.msg.invalid_number, &.{parsed.get("--block").?});

    var it: core.entropy.BlockIterator = .init(target.bytes, std.math.cast(usize, block) orelse std.math.maxInt(usize));
    while (it.next()) |found| {
        const filled: usize = @intFromFloat(@round(found.bits / 8.0 * bar_width));
        try ctx.out.print("{X:0>8}  {d:>8}  {d:.2}  ", .{ found.offset, found.length, found.bits });
        try ctx.out.splatByteAll('#', filled);
        try ctx.out.splatByteAll('.', bar_width - filled);
        try ctx.out.writeByte('\n');
    }
    try ctx.out.print("{s}: {d:.2} {s}\n", .{
        ctx.msg.label_entropy, core.entropy.shannon(target.bytes), ctx.msg.value_bits_per_byte,
    });
}

pub fn strings(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &.{
        .{ .name = "--min" },
        .{ .name = "--ascii", .kind = .flag },
        .{ .name = "--utf16", .kind = .flag },
    });
    try ctx.expect(parsed, &.{"<file>"}, 0);
    var target = try ctx.openTarget(parsed.positionals[0]);
    defer target.close(ctx.io);
    _ = try ctx.guard(target.bytes);

    const min = try ctx.numberOption(parsed, "--min", core.defaults.strings_min_chars);
    // Naming an encoding selects it; naming none selects both.
    const any = parsed.has("--ascii") or parsed.has("--utf16");
    var it: core.strings.Iterator = .init(target.bytes, .{
        .min_chars = std.math.cast(u32, min) orelse std.math.maxInt(u32),
        .ascii = !any or parsed.has("--ascii"),
        .utf16le = !any or parsed.has("--utf16"),
    });
    while (it.next()) |found| {
        const raw = target.bytes[@intCast(found.offset)..][0..@intCast(found.length)];
        try ctx.out.print("{X:0>8}  {s:<7}  ", .{ found.offset, @tagName(found.encoding) });
        switch (found.encoding) {
            .ascii => try ctx.out.writeAll(raw),
            .utf16le => {
                var index: usize = 0;
                while (index < raw.len) : (index += 2) try ctx.out.writeByte(raw[index]);
            },
        }
        try ctx.out.writeByte('\n');
    }
}

pub fn find(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &.{.{ .name = "--text", .kind = .flag }});
    try ctx.expect(parsed, &.{ "<file>", "<pattern>" }, 0);
    var target = try ctx.openTarget(parsed.positionals[0]);
    defer target.close(ctx.io);
    _ = try ctx.guard(target.bytes);

    const text = parsed.positionals[1];
    var pattern = (if (parsed.has("--text"))
        core.search.Pattern.fromLiteral(ctx.gpa, text)
    else
        core.search.Pattern.fromHex(ctx.gpa, text)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.EmptyPattern, error.InvalidPattern => return ctx.fail(ctx.msg.invalid_pattern, &.{text}),
    };
    defer pattern.deinit(ctx.gpa);

    var count: u64 = 0;
    var it: core.search.Iterator = .{ .bytes = target.bytes, .pattern = pattern };
    while (it.next()) |offset| {
        try ctx.out.print("0x{X:0>8}\n", .{offset});
        count += 1;
    }
    if (count == 0) {
        ctx.say(ctx.msg.no_matches, &.{});
    } else {
        ctx.say(ctx.msg.matches_found, &.{try ctx.fmt("{d}", .{count})});
    }
}
