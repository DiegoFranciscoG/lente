//! `lente disasm`: shows the code a map marked as instructions.
//!
//! It is the only command that asks where the binary comes from. Reading
//! machine code is reverse engineering in the strict sense, so LENTE wants
//! the analyst to state that the binary is theirs, free software, or studied
//! with permission before it shows a single instruction.

const std = @import("std");
const lente = @import("lente_engine");
const disasm = @import("lente_disasm");
const cli = @import("root.zig");
const mapping = @import("mapping.zig");
const project = @import("project.zig");
const args = cli.args;
const Context = cli.Context;
const CommandError = cli.CommandError;
const Node = lente.tree.Node;

/// Origins under which code may be disassembled.
pub const code_origins = [_][]const u8{ "own", "free_software", "authorized" };
const code_origins_text = "own, free_software, authorized";

pub fn isCodeOrigin(text: []const u8) bool {
    for (code_origins) |origin| {
        if (std.mem.eql(u8, origin, text)) return true;
    }
    return false;
}

/// The code field called `name`: a full path first, then any field with
/// that name, functions before whole sections.
fn findCode(root: *const Node, name: []const u8) ?*const Node {
    if (root.find(name)) |node| {
        if (node.kind == .code) return node;
    }
    for ([_][]const u8{ "functions", "code" }) |group_name| {
        const group = root.child(group_name) orelse continue;
        if (group.child(name)) |node| {
            if (node.kind == .code) return node;
        }
    }
    return searchCode(root, name);
}

fn searchCode(node: *const Node, name: []const u8) ?*const Node {
    if (node.kind == .code and std.mem.eql(u8, node.name, name)) return node;
    var it = node.children();
    while (it.next()) |child| {
        if (searchCode(child, name)) |found| return found;
    }
    return null;
}

fn listCode(ctx: *Context, node: *const Node, count: *u64) CommandError!void {
    if (node.kind == .code) {
        try ctx.out.print("{s:<36} {s:<8} 0x{X:0>8} {d:>8} {s}\n", .{
            node.name, node.detail orelse "", node.address, node.length, ctx.msg.value_bytes,
        });
        count.* += 1;
        return;
    }
    var it = node.children();
    while (it.next()) |child| try listCode(ctx, child, count);
}

fn content(node: *const Node, bytes: []const u8) []const u8 {
    if (node.offset > bytes.len or bytes.len - node.offset < node.length) return &.{};
    return bytes[@intCast(node.offset)..][0..@intCast(node.length)];
}

pub fn command(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &(mapping.map_options ++ [_]args.Option{
        .{ .name = "--origin" },
        .{ .name = "--name" },
        .{ .name = "--limit" },
    }));
    try ctx.expect(parsed, &.{"<file>"}, 0);
    const path = parsed.positionals[0];

    var target = try ctx.openTarget(path);
    defer target.close(ctx.io);
    const registered = try project.lookup(ctx, target.bytes);

    // Protected targets stop here, before anything is interpreted.
    try ctx.gate(target.bytes, if (registered) |record| record.protection else .none);

    const origin = parsed.get("--origin") orelse
        (if (registered) |record| record.origin else return ctx.fail(ctx.msg.origin_required, &.{}));
    if (!isCodeOrigin(origin)) {
        return ctx.fail(ctx.msg.invalid_choice, &.{ origin, "--origin", code_origins_text });
    }
    const limit: ?u64 = if (parsed.get("--limit")) |text| try ctx.number(text) else null;

    var loaded = try mapping.createEngine(ctx, parsed.get("--maps"));
    defer loaded.deinit();
    const map_name = try mapping.selectMap(ctx, &loaded, parsed.get("--map"), target.bytes);
    const result = try loaded.engine.parse(ctx.arena, map_name, target.bytes);
    if (result.status == .protected) return mapping.reportFailure(ctx, result);

    const name = parsed.get("--name") orelse {
        var count: u64 = 0;
        try listCode(ctx, result.root, &count);
        if (count == 0) return ctx.fail(ctx.msg.no_code, &.{});
        return mapping.reportFailure(ctx, result);
    };

    const node = findCode(result.root, name) orelse return ctx.fail(ctx.msg.code_not_found, &.{name});
    const arch = disasm.Arch.parse(node.detail orelse "") orelse return ctx.fail(ctx.msg.no_code, &.{});
    try ctx.out.print("{s}  {s}  0x{X:0>8}  {d} {s}\n", .{ node.name, @tagName(arch), node.address, node.length, ctx.msg.value_bytes });

    const summary = disasm.write(ctx.out, arch, content(node, target.bytes), node.address, .{ .limit = limit }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.WriteFailed => return error.WriteFailed,
        error.DisassemblerUnavailable => return ctx.fail(ctx.msg.no_code, &.{}),
    };
    if (!summary.limited and summary.decoded < node.length) {
        ctx.say(ctx.msg.disasm_incomplete, &.{ node.name, try ctx.fmt("{X}", .{node.address + summary.decoded}) });
        return error.Partial;
    }
    try mapping.reportFailure(ctx, result);
}

test "only origins that allow studying a binary are accepted" {
    try std.testing.expect(isCodeOrigin("own"));
    try std.testing.expect(isCodeOrigin("free_software"));
    try std.testing.expect(isCodeOrigin("authorized"));
    try std.testing.expect(!isCodeOrigin("public_format"));
    try std.testing.expect(!isCodeOrigin("found_it_online"));
    try std.testing.expect(!isCodeOrigin(""));
}
