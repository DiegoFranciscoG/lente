//! Commands built on the map engine.

const std = @import("std");
const Io = std.Io;
const core = @import("lente_core");
const lente = @import("lente_engine");
const cli = @import("root.zig");
const args = cli.args;
const Context = cli.Context;
const CommandError = cli.CommandError;

/// Maps shipped inside the binary, so `lente map` works anywhere.
const builtin_maps = [_]struct { label: []const u8, source: []const u8 }{
    .{ .label = "mfmt.lua", .source = @embedFile("map_mfmt") },
    .{ .label = "larc.lua", .source = @embedFile("map_larc") },
    .{ .label = "elf.lua", .source = @embedFile("map_elf") },
};

pub const map_options = [_]args.Option{
    .{ .name = "--map" },
    .{ .name = "--maps" },
};

/// An engine with the built-in maps and, if asked, the ones of a directory.
pub fn createEngine(ctx: *Context, maps_dir: ?[]const u8) CommandError!*lente.Engine {
    const engine = lente.Engine.init(ctx.gpa, lente.default_limits) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.PreludeFailed => return ctx.fail(ctx.msg.map_not_loaded, &.{ "prelude", @errorName(err) }),
    };
    errdefer engine.deinit();

    for (builtin_maps) |builtin| {
        _ = engine.loadMap(builtin.label, builtin.source) catch |err| return loadFailed(ctx, engine, builtin.label, err);
    }
    if (maps_dir) |path| try loadDirectory(ctx, engine, path);
    return engine;
}

fn loadFailed(ctx: *Context, engine: *lente.Engine, name: []const u8, err: lente.LoadError) CommandError {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    return ctx.fail(ctx.msg.map_not_loaded, &.{ name, engine.loadError() });
}

fn readMap(ctx: *Context, dir: Io.Dir, path: []const u8) CommandError![]const u8 {
    const limit = lente.default_limits.max_map_source_bytes;
    return dir.readFileAlloc(ctx.io, path, ctx.arena, .limited(limit + 1)) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => ctx.fail(ctx.msg.cannot_read, &.{ path, @errorName(err) }),
    };
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// Loads every `*.lua` of a directory, in name order so the result does not
/// depend on how the file system lists them.
fn loadDirectory(ctx: *Context, engine: *lente.Engine, path: []const u8) CommandError!void {
    var dir = Io.Dir.cwd().openDir(ctx.io, path, .{ .iterate = true }) catch |err| {
        return ctx.fail(ctx.msg.cannot_open, &.{ path, @errorName(err) });
    };
    defer dir.close(ctx.io);

    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(ctx.io) catch |err| return ctx.fail(ctx.msg.cannot_read, &.{ path, @errorName(err) })) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".lua")) continue;
        try names.append(ctx.arena, try ctx.arena.dupe(u8, entry.name));
    }
    std.mem.sort([]const u8, names.items, {}, lessThan);

    for (names.items) |name| {
        const source = try readMap(ctx, dir, name);
        _ = engine.loadMap(name, source) catch |err| return loadFailed(ctx, engine, name, err);
    }
}

/// Decides which map to apply: the one named with --map (a name or a .lua
/// file), or else the one the signature of the file points to.
pub fn selectMap(ctx: *Context, engine: *lente.Engine, requested: ?[]const u8, bytes: []const u8) CommandError![]const u8 {
    const request = requested orelse {
        const signature = core.magic.detect(bytes) orelse return ctx.fail(ctx.msg.no_map_for_file, &.{});
        return signature.map orelse ctx.fail(ctx.msg.no_map_for_file, &.{});
    };
    if (std.mem.endsWith(u8, request, ".lua")) {
        const source = try readMap(ctx, Io.Dir.cwd(), request);
        const label = std.fs.path.basename(request);
        const defined = engine.loadMap(label, source) catch |err| return loadFailed(ctx, engine, request, err);
        if (defined.len == 0) return ctx.fail(ctx.msg.map_defines_nothing, &.{request});
        return defined[0].name;
    }
    if (engine.findMap(request) == null) return ctx.fail(ctx.msg.map_unknown, &.{request});
    return request;
}

/// Reports why a parse stopped and returns the error that sets the exit code.
pub fn reportFailure(ctx: *Context, result: lente.Result) CommandError!void {
    const failure = result.failure orelse return;
    if (result.status == .protected) {
        ctx.say(ctx.msg.protected_stop, &.{ "protected", failure.message });
        return error.Protected;
    }
    ctx.say(ctx.msg.parse_stopped, &.{ result.map.name, try ctx.fmt("{X}", .{failure.offset}), failure.message });
    if (failure.where.len > 0) ctx.say(ctx.msg.parse_where, &.{failure.where});
    return error.Partial;
}

const Format = enum { tree, paths, json, @"json-pretty" };

pub fn map(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &(map_options ++ [_]args.Option{.{ .name = "--format" }}));
    try ctx.expect(parsed, &.{"<file>"}, 0);
    const format: Format = if (parsed.get("--format")) |text|
        std.meta.stringToEnum(Format, text) orelse
            return ctx.fail(ctx.msg.invalid_choice, &.{ text, "--format", "tree, paths, json, json-pretty" })
    else
        .tree;

    var target = try ctx.openTarget(parsed.positionals[0]);
    defer target.close(ctx.io);
    try ctx.gate(target.bytes, .none);

    const engine = try createEngine(ctx, parsed.get("--maps"));
    defer engine.deinit();
    const map_name = try selectMap(ctx, engine, parsed.get("--map"), target.bytes);
    const result = try engine.parse(ctx.arena, map_name, target.bytes);

    switch (format) {
        .tree => try lente.render.writeTree(ctx.out, result.root, target.bytes, .{}),
        .paths => try lente.render.writePaths(ctx.out, result.root, target.bytes),
        .json => try lente.json.write(ctx.out, result, target.bytes, .{}),
        .@"json-pretty" => try lente.json.write(ctx.out, result, target.bytes, .{ .pretty = true }),
    }
    try reportFailure(ctx, result);
}

pub fn maps(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &.{.{ .name = "--maps" }});
    try ctx.expect(parsed, &.{}, 0);
    const engine = try createEngine(ctx, parsed.get("--maps"));
    defer engine.deinit();
    for (engine.maps()) |info| {
        try ctx.out.print("{s:<12} {s:<8} {s}\n", .{ info.name, info.version, info.description });
    }
}
