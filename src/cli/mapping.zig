//! Commands built on the map engine.

const std = @import("std");
const Io = std.Io;
const core = @import("lente_core");
const lente = @import("lente_engine");
const db = @import("lente_db");
const cli = @import("root.zig");
const project = @import("project.zig");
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

/// An engine together with the hash of the source of each map it holds, so
/// a parse can be traced back to the exact map that produced it.
pub const Loaded = struct {
    engine: *lente.Engine,
    sources: std.ArrayList(Source) = .empty,

    const Source = struct { map: []const u8, sha256: [core.hash.sha256_hex_length]u8 };

    pub fn deinit(loaded: *Loaded) void {
        loaded.engine.deinit();
    }

    fn load(loaded: *Loaded, ctx: *Context, label: []const u8, source: []const u8) CommandError![]const lente.MapInfo {
        const defined = loaded.engine.loadMap(label, source) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            return ctx.fail(ctx.msg.map_not_loaded, &.{ label, loaded.engine.loadError() });
        };
        const sha = core.hash.sha256Hex(source);
        for (defined) |info| try loaded.sources.append(ctx.arena, .{ .map = info.name, .sha256 = sha });
        return defined;
    }

    /// SHA-256 of the file that defined a map.
    pub fn sourceHash(loaded: *const Loaded, map_name: []const u8) ?[]const u8 {
        for (loaded.sources.items) |*source| {
            if (std.mem.eql(u8, source.map, map_name)) return &source.sha256;
        }
        return null;
    }
};

/// An engine with the built-in maps and, if asked, the ones of a directory.
pub fn createEngine(ctx: *Context, maps_dir: ?[]const u8) CommandError!Loaded {
    const engine = lente.Engine.init(ctx.gpa, lente.default_limits) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.PreludeFailed => return ctx.fail(ctx.msg.map_not_loaded, &.{ "prelude", @errorName(err) }),
    };
    var loaded: Loaded = .{ .engine = engine };
    errdefer loaded.deinit();

    for (builtin_maps) |builtin| _ = try loaded.load(ctx, builtin.label, builtin.source);
    if (maps_dir) |path| try loadDirectory(ctx, &loaded, path);
    return loaded;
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
fn loadDirectory(ctx: *Context, loaded: *Loaded, path: []const u8) CommandError!void {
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

    for (names.items) |name| _ = try loaded.load(ctx, name, try readMap(ctx, dir, name));
}

/// Decides which map to apply: the one named with --map (a name or a .lua
/// file), or else the one the signature of the file points to.
pub fn selectMap(ctx: *Context, loaded: *Loaded, requested: ?[]const u8, bytes: []const u8) CommandError![]const u8 {
    const request = requested orelse {
        const signature = core.magic.detect(bytes) orelse return ctx.fail(ctx.msg.no_map_for_file, &.{});
        return signature.map orelse ctx.fail(ctx.msg.no_map_for_file, &.{});
    };
    if (std.mem.endsWith(u8, request, ".lua")) {
        const source = try readMap(ctx, Io.Dir.cwd(), request);
        const defined = try loaded.load(ctx, std.fs.path.basename(request), source);
        if (defined.len == 0) return ctx.fail(ctx.msg.map_defines_nothing, &.{request});
        return defined[0].name;
    }
    if (loaded.engine.findMap(request) == null) return ctx.fail(ctx.msg.map_unknown, &.{request});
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

/// Keeps a trace of the parse in the project, when the file belongs to one.
/// A failure to write the trace does not hide the result of the parse.
pub fn recordRun(ctx: *Context, record: project.Record, loaded: *const Loaded, result: lente.Result) CommandError!void {
    var database = (try project.open(ctx)) orelse return;
    defer database.close();
    const failure = result.failure;
    _ = database.recordMapRun(.{
        .target_id = record.id,
        .map_name = result.map.name,
        .map_version = result.map.version,
        .map_sha256 = loaded.sourceHash(result.map.name) orelse return,
        .engine_version = lente.version,
        .status = switch (result.status) {
            .ok => "ok",
            .partial => "partial",
            .failed => "error",
            // The schema refuses runs on protected targets; nothing to record.
            .protected => return,
        },
        .error_offset = if (failure) |found| found.offset else null,
        .error_message = if (failure) |found| found.message else null,
    }) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        ctx.say(ctx.msg.database_error, &.{database.message()});
        return;
    };
    database.markAnalyzed(record.id) catch {};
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
    const record = try ctx.guard(target.bytes);

    var loaded = try createEngine(ctx, parsed.get("--maps"));
    defer loaded.deinit();
    const map_name = try selectMap(ctx, &loaded, parsed.get("--map"), target.bytes);
    const result = try loaded.engine.parse(ctx.arena, map_name, target.bytes);

    switch (format) {
        .tree => try lente.render.writeTree(ctx.out, result.root, target.bytes, .{ .words = ctx.words() }),
        .paths => try lente.render.writePaths(ctx.out, result.root, target.bytes),
        .json => try lente.json.write(ctx.out, result, target.bytes, .{}),
        .@"json-pretty" => try lente.json.write(ctx.out, result, target.bytes, .{ .pretty = true }),
    }
    if (record) |known| try recordRun(ctx, known, &loaded, result);
    try reportFailure(ctx, result);
}

pub fn maps(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &.{.{ .name = "--maps" }});
    try ctx.expect(parsed, &.{}, 0);
    var loaded = try createEngine(ctx, parsed.get("--maps"));
    defer loaded.deinit();
    for (loaded.engine.maps()) |info| {
        try ctx.out.print("{s:<12} {s:<8} {s}\n", .{ info.name, info.version, info.description });
    }
}
