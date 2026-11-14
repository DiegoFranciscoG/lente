//! The project of the current folder: a `lente.db` file with the targets the
//! analyst registered and what was learned about them.
//!
//! Nothing here copies a target. A target is its hash; the database keeps the
//! path it was seen at, its declared origin and the notes about it.

const std = @import("std");
const Io = std.Io;
const core = @import("lente_core");
const db = @import("lente_db");
const cli = @import("root.zig");
const messages = cli.messages;
const args = cli.args;
const Context = cli.Context;
const CommandError = cli.CommandError;

pub const database_name = "lente.db";

/// What the project knows about a file.
pub const Record = struct {
    id: i64,
    path: []const u8,
    origin: []const u8,
    protection: core.protection.State,
};

fn exists(ctx: *Context) bool {
    Io.Dir.cwd().access(ctx.io, database_name, .{}) catch return false;
    return true;
}

pub fn failDatabase(ctx: *Context, database: ?*const db.Database, err: db.Error) CommandError {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    const detail = if (database) |open_database| open_database.message() else @errorName(err);
    return ctx.fail(ctx.msg.database_error, &.{detail});
}

/// The project database, or null when this folder has none.
pub fn open(ctx: *Context) CommandError!?db.Database {
    if (!exists(ctx)) return null;
    return db.Database.open(database_name, .existing) catch |err| return failDatabase(ctx, null, err);
}

fn require(ctx: *Context) CommandError!db.Database {
    return (try open(ctx)) orelse ctx.fail(ctx.msg.project_missing, &.{});
}

fn toRecord(target: db.Target) Record {
    return .{
        .id = target.id,
        .path = target.path,
        .origin = target.origin,
        // The catalog only holds states this build knows; anything else is
        // treated as protected rather than analysed by mistake.
        .protection = core.protection.State.parse(target.protection) orelse .protected,
    };
}

/// What the project says about these bytes, if the file is registered.
pub fn lookup(ctx: *Context, bytes: []const u8) CommandError!?Record {
    var database = (try open(ctx)) orelse return null;
    defer database.close();
    return lookupIn(ctx, &database, bytes);
}

pub fn lookupIn(ctx: *Context, database: *const db.Database, bytes: []const u8) CommandError!?Record {
    const sha = core.hash.sha256Hex(bytes);
    const target = (database.findTarget(ctx.arena, &sha) catch |err| return failDatabase(ctx, database, err)) orelse return null;
    return toRecord(target);
}

/// An absolute path would store the name of the user's folders; only the
/// file name is kept in that case.
fn storedPath(path: []const u8) []const u8 {
    return if (std.fs.path.isAbsolute(path)) std.fs.path.basename(path) else path;
}

fn joined(ctx: *Context, items: []const []const u8) CommandError![]const u8 {
    return std.mem.join(ctx.arena, ", ", items);
}

pub fn init(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &.{.{ .name = "--demo", .kind = .flag }});
    try ctx.expect(parsed, &.{}, 0);
    if (exists(ctx)) return ctx.fail(ctx.msg.project_exists, &.{database_name});

    var database = db.Database.open(database_name, .create) catch |err| return failDatabase(ctx, null, err);
    defer database.close();
    if (parsed.has("--demo")) database.loadDemo() catch |err| return failDatabase(ctx, &database, err);
    try messages.print(ctx.out, ctx.msg.project_created, &.{database_name});
}

pub fn add(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &.{ .{ .name = "--origin" }, .{ .name = "--protection" } });
    try ctx.expect(parsed, &.{"<file>"}, 0);
    const path = parsed.positionals[0];

    var database = try require(ctx);
    defer database.close();
    var target = try ctx.openTarget(path);
    defer target.close(ctx.io);
    const bytes = target.bytes;

    if (try lookupIn(ctx, &database, bytes)) |known| {
        try messages.print(ctx.out, ctx.msg.target_known, &.{known.path});
        return;
    }
    const origin = parsed.get("--origin") orelse return ctx.fail(ctx.msg.missing_argument, &.{"--origin"});
    // Without a declaration, what the signatures say about the file stands.
    const protection = parsed.get("--protection") orelse
        (if (core.protection.detect(bytes)) |mark| @tagName(mark.state) else "none");

    const sha = core.hash.sha256Hex(bytes);
    _ = database.addTarget(.{
        .path = storedPath(path),
        .sha256 = &sha,
        .size_bytes = bytes.len,
        .detected_type = if (core.magic.detect(bytes)) |signature| signature.name else null,
        .origin = origin,
        .protection = protection,
    }) catch |err| {
        if (err != error.Constraint) return failDatabase(ctx, &database, err);
        // Say which value was wrong, with the values the catalog accepts.
        const origins = database.catalog(ctx.arena, .origin_kind) catch |inner| return failDatabase(ctx, &database, inner);
        if (!contains(origins, origin)) {
            return ctx.fail(ctx.msg.invalid_choice, &.{ origin, "--origin", try joined(ctx, origins) });
        }
        const states = database.catalog(ctx.arena, .protection_state) catch |inner| return failDatabase(ctx, &database, inner);
        if (!contains(states, protection)) {
            return ctx.fail(ctx.msg.invalid_choice, &.{ protection, "--protection", try joined(ctx, states) });
        }
        return failDatabase(ctx, &database, err);
    };
    try messages.print(ctx.out, ctx.msg.target_added, &.{ storedPath(path), origin });
}

fn contains(items: []const []const u8, wanted: []const u8) bool {
    for (items) |item| {
        if (std.mem.eql(u8, item, wanted)) return true;
    }
    return false;
}

pub fn targets(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &.{});
    try ctx.expect(parsed, &.{}, 0);
    var database = try require(ctx);
    defer database.close();

    const all = database.listTargets(ctx.arena) catch |err| return failDatabase(ctx, &database, err);
    if (all.len == 0) {
        try messages.print(ctx.out, ctx.msg.no_targets, &.{});
        return;
    }
    for (all) |target| {
        // Row ids are never negative; as unsigned they print without a sign.
        const id: u64 = @intCast(@max(target.id, 0));
        try ctx.out.print("{d:>3}  {s:<14} {s:<10} {d:>10}  {s:<8} {s}\n", .{
            id, target.origin, target.protection, target.size_bytes, target.detected_type orelse "-", target.path,
        });
    }
}

/// The record of a file that must already be registered.
fn registered(ctx: *Context, database: *const db.Database, path: []const u8) CommandError!Record {
    var target = try ctx.openTarget(path);
    defer target.close(ctx.io);
    return (try lookupIn(ctx, database, target.bytes)) orelse ctx.fail(ctx.msg.target_not_registered, &.{path});
}

pub fn note(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &.{});
    try ctx.expect(parsed, &.{ "<file>", "<offset>", "<length>", "<label>", "[comment]" }, 1);
    var database = try require(ctx);
    defer database.close();

    const record = try registered(ctx, &database, parsed.positionals[0]);
    const offset = try ctx.number(parsed.positionals[1]);
    const length = try ctx.number(parsed.positionals[2]);
    try addNote(ctx, &database, record.id, offset, length, parsed.positionals[3], if (parsed.positionals.len > 4) parsed.positionals[4] else "");
    try messages.print(ctx.out, ctx.msg.note_added, &.{ try ctx.fmt("{X}", .{offset}), try ctx.fmt("{d}", .{length}) });
}

/// Stores an annotation. The author is an optional alias from LENTE_AUTHOR:
/// a real name is never asked for.
pub fn addNote(
    ctx: *Context,
    database: *const db.Database,
    target_id: i64,
    offset: u64,
    length: u64,
    label: []const u8,
    comment: []const u8,
) CommandError!void {
    _ = database.addAnnotation(.{
        .target_id = target_id,
        .byte_offset = offset,
        .byte_length = length,
        .label = label,
        .comment = comment,
        .author = ctx.environ.get("LENTE_AUTHOR") orelse "",
    }) catch |err| return failDatabase(ctx, database, err);
}

pub fn notes(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &.{});
    try ctx.expect(parsed, &.{"<file>"}, 0);
    var database = try require(ctx);
    defer database.close();

    const record = try registered(ctx, &database, parsed.positionals[0]);
    const all = database.listAnnotations(ctx.arena, record.id) catch |err| return failDatabase(ctx, &database, err);
    if (all.len == 0) {
        try messages.print(ctx.out, ctx.msg.no_notes, &.{});
        return;
    }
    for (all) |annotation| {
        try ctx.out.print("0x{X:0>8} +{d:<6} {s}", .{ annotation.byte_offset, annotation.byte_length, annotation.label });
        if (annotation.comment.len > 0) try ctx.out.print("  {s}", .{annotation.comment});
        if (annotation.author.len > 0) try ctx.out.print("  [{s}]", .{annotation.author});
        try ctx.out.writeByte('\n');
    }
}

/// `lente scan`: findings that need no map. They are printed, and stored
/// when the file belongs to the project.
pub fn scan(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &.{});
    try ctx.expect(parsed, &.{"<file>"}, 0);
    var target = try ctx.openTarget(parsed.positionals[0]);
    defer target.close(ctx.io);
    const bytes = target.bytes;

    var database = try open(ctx);
    defer if (database) |*open_database| open_database.close();
    const record = if (database) |*open_database| try lookupIn(ctx, open_database, bytes) else null;
    try ctx.gate(bytes, if (record) |known| known.protection else .none);

    const found = try core.findings.scan(ctx.arena, bytes, .{
        .entropy_block_bytes = core.defaults.entropy_block_bytes,
        .high_entropy_bits = core.defaults.high_entropy_bits,
        .max_per_kind = core.defaults.max_findings_per_kind,
    });
    for (found) |finding| {
        try ctx.out.print("0x{X:0>8} +{d:<8} {s:<16} {s}\n", .{ finding.offset, finding.length, @tagName(finding.kind), finding.detail });
    }
    ctx.say(if (found.len == 0) ctx.msg.no_matches else ctx.msg.matches_found, &.{try ctx.fmt("{d}", .{found.len})});

    if (record) |known| {
        const rows = try ctx.arena.alloc(db.NewFinding, found.len);
        for (rows, found) |*row, finding| {
            row.* = .{
                .kind = @tagName(finding.kind),
                // Compressed or encrypted regions deserve a manual look.
                .severity = if (finding.kind == .high_entropy) "review" else "info",
                .byte_offset = finding.offset,
                .byte_length = finding.length,
                .detail = finding.detail,
            };
        }
        database.?.replaceFindings(known.id, rows) catch |err| return failDatabase(ctx, &database.?, err);
    }
}

test "absolute paths are reduced to the file name before being stored" {
    try std.testing.expectEqualStrings("target.bin", storedPath("/home/someone/work/target.bin"));
    try std.testing.expectEqualStrings("samples/target.bin", storedPath("samples/target.bin"));
    try std.testing.expectEqualStrings("target.bin", storedPath("target.bin"));
}
