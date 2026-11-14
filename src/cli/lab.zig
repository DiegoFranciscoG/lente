//! `lente lab`: a practice lab of challenges kept as data files.
//!
//! Each challenge is a `.zon` file of a lab folder (`lab/` by default) and
//! points to a file made for the lab: nothing is aimed at anyone else's
//! system. The answer is stored only as the SHA-256 of its normalised text,
//! so reading a challenge does not give it away. Solved challenges are kept
//! in the project database.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const core = @import("lente_core");
const db = @import("lente_db");
const cli = @import("root.zig");
const project = @import("project.zig");
const analysis = @import("analysis.zig");
const messages = cli.messages;
const Context = cli.Context;
const CommandError = cli.CommandError;

pub const Text = struct { es: []const u8, en: []const u8 };

pub const Challenge = struct {
    title: Text,
    points: u16,
    /// The file to study, relative to the lab folder. Empty when the
    /// question itself says where to find it.
    file: []const u8 = "",
    question: Text,
    hint: Text = .{ .es = "", .en = "" },
    /// SHA-256 of the normalised answer, in lowercase hexadecimal.
    answer_sha256: []const u8,
};

pub const Entry = struct {
    /// The name of the file without `.zon`.
    id: []const u8,
    challenge: Challenge,
};

const default_folder = "lab";
const max_challenge_bytes = 64 * 1024;
const max_points = 1000;
const max_answer_bytes = 256;

/// Without surrounding spaces and in lowercase: "  MFMT\n" and "mfmt" are
/// the same answer.
pub fn normalise(buffer: *[max_answer_bytes]u8, answer: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, answer, " \t\r\n");
    const kept = trimmed[0..@min(trimmed.len, buffer.len)];
    return std.ascii.lowerString(buffer[0..kept.len], kept);
}

pub fn isCorrect(challenge: Challenge, answer: []const u8) bool {
    var buffer: [max_answer_bytes]u8 = undefined;
    const digest = core.hash.sha256Hex(normalise(&buffer, answer));
    return std.mem.eql(u8, &digest, challenge.answer_sha256);
}

/// The same rule the database enforces on identifiers.
pub fn isValidId(id: []const u8) bool {
    if (id.len == 0 or id.len > 64) return false;
    for (id) |byte| switch (byte) {
        'a'...'z', '0'...'9', '-', '_' => {},
        else => return false,
    };
    return true;
}

/// What is wrong with a challenge, or null if nothing is.
fn validate(challenge: Challenge) ?[]const u8 {
    if (challenge.points == 0 or challenge.points > max_points) return "points must be between 1 and 1000";
    if (challenge.answer_sha256.len != core.hash.sha256_hex_length) return "answer_sha256 must have 64 characters";
    for (challenge.answer_sha256) |byte| switch (byte) {
        '0'...'9', 'a'...'f' => {},
        else => return "answer_sha256 must be lowercase hexadecimal",
    };
    if (challenge.title.es.len == 0 or challenge.title.en.len == 0) return "the title needs both languages";
    if (challenge.question.es.len == 0 or challenge.question.en.len == 0) return "the question needs both languages";
    // The file must stay inside the lab folder.
    if (std.fs.path.isAbsolute(challenge.file) or std.mem.find(u8, challenge.file, "..") != null) {
        return "file must be a path inside the lab folder";
    }
    return null;
}

pub const ParseError = error{ Invalid, OutOfMemory };

/// Reads one challenge. On `error.Invalid`, `problem` says what is wrong.
pub fn parse(gpa: Allocator, arena: Allocator, source: [:0]const u8, problem: *[]const u8) ParseError!Challenge {
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    const challenge = std.zon.parse.fromSlice(Challenge, .{
        .gpa = gpa,
        .arena = arena,
        .source = source,
        .diagnostics = &diagnostics,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseZon => {
            problem.* = std.fmt.allocPrint(arena, "{f}", .{diagnostics.fmt("")}) catch "it is not valid ZON";
            return error.Invalid;
        },
    };
    if (validate(challenge)) |reason| {
        problem.* = reason;
        return error.Invalid;
    }
    return challenge;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// Every challenge of a folder, in name order.
fn load(ctx: *Context, folder: []const u8) CommandError![]const Entry {
    var dir = Io.Dir.cwd().openDir(ctx.io, folder, .{ .iterate = true }) catch |err| {
        return ctx.fail(ctx.msg.cannot_open, &.{ folder, @errorName(err) });
    };
    defer dir.close(ctx.io);

    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(ctx.io) catch |err| return ctx.fail(ctx.msg.cannot_read, &.{ folder, @errorName(err) })) |item| {
        if (item.kind != .file or !std.mem.endsWith(u8, item.name, ".zon")) continue;
        try names.append(ctx.arena, try ctx.arena.dupe(u8, item.name));
    }
    std.mem.sort([]const u8, names.items, {}, lessThan);

    var entries: std.ArrayList(Entry) = .empty;
    for (names.items) |name| {
        const id = name[0 .. name.len - ".zon".len];
        if (!isValidId(id)) return ctx.fail(ctx.msg.lab_invalid, &.{ name, "the name may only use a-z, 0-9, - and _" });
        const source = dir.readFileAllocOptions(ctx.io, name, ctx.arena, .limited(max_challenge_bytes), .of(u8), 0) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return ctx.fail(ctx.msg.cannot_read, &.{ name, @errorName(err) }),
        };
        var problem: []const u8 = "";
        const challenge = parse(ctx.gpa, ctx.arena, source, &problem) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Invalid => return ctx.fail(ctx.msg.lab_invalid, &.{ id, problem }),
        };
        try entries.append(ctx.arena, .{ .id = id, .challenge = challenge });
    }
    if (entries.items.len == 0) return ctx.fail(ctx.msg.lab_none, &.{folder});
    return entries.items;
}

fn find(entries: []const Entry, id: []const u8) ?Entry {
    for (entries) |entry| {
        if (std.mem.eql(u8, entry.id, id)) return entry;
    }
    return null;
}

fn pick(ctx: *const Context, text: Text) []const u8 {
    return switch (ctx.language) {
        .es => text.es,
        .en => text.en,
    };
}

/// The challenges already solved in this project; none without a project.
fn solvedHere(ctx: *Context) CommandError![]const db.Solved {
    var database = (try project.open(ctx)) orelse return &.{};
    defer database.close();
    return database.listSolved(ctx.arena) catch |err| project.failDatabase(ctx, &database, err);
}

fn isSolved(solved: []const db.Solved, id: []const u8) ?db.Solved {
    for (solved) |entry| {
        if (std.mem.eql(u8, entry.challenge_id, id)) return entry;
    }
    return null;
}

pub fn command(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &.{.{ .name = "--lab" }});
    const folder = parsed.get("--lab") orelse default_folder;
    if (parsed.positionals.len == 0) return ctx.fail(ctx.msg.missing_argument, &.{"list | show | check | score"});

    const action = parsed.positionals[0];
    var rest = parsed;
    rest.positionals = parsed.positionals[1..];
    if (std.mem.eql(u8, action, "list")) {
        try ctx.expect(rest, &.{}, 0);
        return list(ctx, folder);
    }
    if (std.mem.eql(u8, action, "show")) {
        try ctx.expect(rest, &.{"<id>"}, 0);
        return show(ctx, folder, rest.positionals[0]);
    }
    if (std.mem.eql(u8, action, "check")) {
        try ctx.expect(rest, &.{ "<id>", "<answer>" }, 0);
        return check(ctx, folder, rest.positionals[0], rest.positionals[1]);
    }
    if (std.mem.eql(u8, action, "score")) {
        try ctx.expect(rest, &.{}, 0);
        return score(ctx, folder);
    }
    return ctx.fail(ctx.msg.unknown_command, &.{try ctx.fmt("lab {s}", .{action})});
}

fn list(ctx: *Context, folder: []const u8) CommandError!void {
    const entries = try load(ctx, folder);
    const solved = try solvedHere(ctx);
    for (entries) |entry| {
        // The mark is text, not only colour, so it survives NO_COLOR and pipes.
        const mark = if (isSolved(solved, entry.id) != null) "[x]" else "[ ]";
        try ctx.out.print("{s} {s:<16} {d:>4} {s}  {s}\n", .{
            mark, entry.id, entry.challenge.points, ctx.msg.label_points, pick(ctx, entry.challenge.title),
        });
    }
}

fn show(ctx: *Context, folder: []const u8, id: []const u8) CommandError!void {
    const entries = try load(ctx, folder);
    const entry = find(entries, id) orelse return ctx.fail(ctx.msg.lab_unknown, &.{id});
    const challenge = entry.challenge;

    try ctx.out.print("{s}  {s}\n", .{ entry.id, pick(ctx, challenge.title) });
    try analysis.label(ctx, ctx.msg.label_points);
    try ctx.out.print("{d}\n", .{challenge.points});
    if (challenge.file.len > 0) {
        try analysis.label(ctx, ctx.msg.label_file);
        try ctx.out.print("{s}\n", .{try std.fs.path.join(ctx.arena, &.{ folder, challenge.file })});
    }
    try analysis.label(ctx, ctx.msg.label_question);
    try ctx.out.print("{s}\n", .{pick(ctx, challenge.question)});
    const hint = pick(ctx, challenge.hint);
    if (hint.len > 0) {
        try analysis.label(ctx, ctx.msg.label_hint);
        try ctx.out.print("{s}\n", .{hint});
    }
}

fn check(ctx: *Context, folder: []const u8, id: []const u8, answer: []const u8) CommandError!void {
    const entries = try load(ctx, folder);
    const entry = find(entries, id) orelse return ctx.fail(ctx.msg.lab_unknown, &.{id});
    if (!isCorrect(entry.challenge, answer)) {
        try messages.print(ctx.out, ctx.msg.lab_wrong, &.{});
        return error.Failed;
    }
    try messages.print(ctx.out, ctx.msg.lab_correct, &.{try ctx.fmt("{d}", .{entry.challenge.points})});

    var database = (try project.open(ctx)) orelse {
        try messages.print(ctx.out, ctx.msg.lab_not_recorded, &.{});
        return;
    };
    defer database.close();
    const first = database.recordSolved(entry.id, entry.challenge.points) catch |err| return project.failDatabase(ctx, &database, err);
    if (!first) try messages.print(ctx.out, ctx.msg.lab_already, &.{});
}

fn score(ctx: *Context, folder: []const u8) CommandError!void {
    const entries = try load(ctx, folder);
    var database = (try project.open(ctx)) orelse return ctx.fail(ctx.msg.project_missing, &.{});
    defer database.close();
    const solved = database.listSolved(ctx.arena) catch |err| return project.failDatabase(ctx, &database, err);

    var earned: u64 = 0;
    var available: u64 = 0;
    var count: u64 = 0;
    for (entries) |entry| {
        available += entry.challenge.points;
        if (isSolved(solved, entry.id)) |done| {
            earned += done.points;
            count += 1;
        }
    }
    try messages.print(ctx.out, ctx.msg.lab_score, &.{
        try ctx.fmt("{d}", .{earned}),
        try ctx.fmt("{d}", .{available}),
        try ctx.fmt("{d}", .{count}),
        try ctx.fmt("{d}", .{entries.len}),
    });
}

const sample =
    \\.{
    \\    .title = .{ .es = "Prueba", .en = "Test" },
    \\    .points = 10,
    \\    .file = "files/x.bin",
    \\    .question = .{ .es = "¿Qué formato?", .en = "Which format?" },
    \\    .answer_sha256 = "245e97dd433f776c4fcdf39e5ac0c55aeb804ebcd56b5ce56808432991d6976e",
    \\}
;

test "answers are compared by the hash of their normalised text" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var problem: []const u8 = "";
    const challenge = try parse(std.testing.allocator, arena.allocator(), sample, &problem);
    try std.testing.expectEqual(@as(u16, 10), challenge.points);
    try std.testing.expectEqualStrings("", challenge.hint.es);

    // The stored hash is the one of "mfmt".
    try std.testing.expect(isCorrect(challenge, "mfmt"));
    try std.testing.expect(isCorrect(challenge, "  MFMT\n"));
    try std.testing.expect(!isCorrect(challenge, "png"));
    try std.testing.expect(!isCorrect(challenge, "m f m t"));
    try std.testing.expect(!isCorrect(challenge, ""));
}

test "a broken challenge says what is wrong" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = std.testing.allocator;
    var problem: []const u8 = "";

    try std.testing.expectError(error.Invalid, parse(gpa, arena.allocator(), ".{ .title = 3 }", &problem));
    try std.testing.expect(problem.len > 0);

    const cases = [_]struct { find: []const u8, replace: []const u8, reason: []const u8 }{
        .{ .find = ".points = 10", .replace = ".points = 0", .reason = "points must be between 1 and 1000" },
        .{ .find = "245e97dd", .replace = "245E97DD", .reason = "answer_sha256 must be lowercase hexadecimal" },
        .{ .find = "6976e\"", .replace = "6976\"", .reason = "answer_sha256 must have 64 characters" },
        .{ .find = "files/x.bin", .replace = "../outside.bin", .reason = "file must be a path inside the lab folder" },
        .{ .find = "files/x.bin", .replace = "/etc/hostname", .reason = "file must be a path inside the lab folder" },
        .{ .find = ".en = \"Test\"", .replace = ".en = \"\"", .reason = "the title needs both languages" },
    };
    for (cases) |case| {
        const source = try std.mem.replaceOwned(u8, arena.allocator(), sample, case.find, case.replace);
        const terminated = try std.fmt.allocPrintSentinel(arena.allocator(), "{s}", .{source}, 0);
        try std.testing.expectError(error.Invalid, parse(gpa, arena.allocator(), terminated, &problem));
        try std.testing.expectEqualStrings(case.reason, problem);
    }
}

test "identifiers follow the rule of the database" {
    try std.testing.expect(isValidId("01-firma"));
    try std.testing.expect(isValidId("intro_2"));
    try std.testing.expect(!isValidId(""));
    try std.testing.expect(!isValidId("Reto"));
    try std.testing.expect(!isValidId("two words"));
    const too_long: [65]u8 = @splat('a');
    try std.testing.expect(!isValidId(&too_long));
}
