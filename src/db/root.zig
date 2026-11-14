//! The project database: targets, annotations, findings and map runs, kept
//! in SQLite.
//!
//! Every statement is prepared once with fixed text and takes its values as
//! bound parameters; no SQL is ever assembled from input. The schema lives in
//! `migrations/` and is applied here in order, each file inside a transaction.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("sqlite");

pub const Error = error{
    /// SQLite refused the operation; `Database.message` says why.
    Database,
    /// A rule of the schema was violated: an unknown origin, a range outside
    /// the file, a duplicate hash, a map run on a protected target...
    Constraint,
    /// The file was written by a newer version of LENTE.
    SchemaTooNew,
} || Allocator.Error;

const Migration = struct { version: i64, sql: [:0]const u8 };

const migrations = [_]Migration{
    .{ .version = 1, .sql = @embedFile("migration_v1") },
    .{ .version = 2, .sql = @embedFile("migration_v2") },
};

/// Version of the schema this build understands.
pub const schema_version: i64 = migrations[migrations.len - 1].version;

const now = "strftime('%Y-%m-%dT%H:%M:%SZ', 'now')";

pub const NewTarget = struct {
    path: []const u8,
    sha256: []const u8,
    size_bytes: u64,
    detected_type: ?[]const u8 = null,
    origin: []const u8,
    protection: []const u8 = "none",
};

pub const Target = struct {
    id: i64,
    path: []const u8,
    sha256: []const u8,
    size_bytes: u64,
    detected_type: ?[]const u8,
    origin: []const u8,
    protection: []const u8,
    first_seen_at: []const u8,
    last_analyzed_at: ?[]const u8,
};

pub const NewAnnotation = struct {
    target_id: i64,
    byte_offset: u64,
    byte_length: u64,
    label: []const u8,
    comment: []const u8 = "",
    author: []const u8 = "",
};

pub const Annotation = struct {
    id: i64,
    byte_offset: u64,
    byte_length: u64,
    label: []const u8,
    comment: []const u8,
    author: []const u8,
    created_at: []const u8,
};

pub const NewFinding = struct {
    kind: []const u8,
    severity: []const u8 = "info",
    byte_offset: u64,
    byte_length: u64,
    detail: []const u8,
};

pub const Finding = struct {
    kind: []const u8,
    severity: []const u8,
    byte_offset: u64,
    byte_length: u64,
    detail: []const u8,
};

pub const NewMapRun = struct {
    target_id: i64,
    map_name: []const u8,
    map_version: []const u8,
    map_sha256: []const u8,
    engine_version: []const u8,
    status: []const u8,
    error_offset: ?u64 = null,
    error_message: ?[]const u8 = null,
};

pub const Catalog = enum { origin_kind, protection_state, finding_kind, run_status };

pub const Solved = struct {
    challenge_id: []const u8,
    points: u32,
    solved_at: []const u8,
};

fn check(status: c_int) Error!void {
    return switch (status & 0xFF) {
        c.SQLITE_OK, c.SQLITE_ROW, c.SQLITE_DONE => {},
        c.SQLITE_CONSTRAINT => error.Constraint,
        c.SQLITE_NOMEM => error.OutOfMemory,
        else => error.Database,
    };
}

const Statement = struct {
    raw: *c.sqlite3_stmt,

    fn init(db: *const Database, sql: [:0]const u8) Error!Statement {
        var raw: ?*c.sqlite3_stmt = null;
        try check(c.sqlite3_prepare_v2(db.handle, sql.ptr, @intCast(sql.len), &raw, null));
        return .{ .raw = raw orelse return error.Database };
    }

    fn deinit(statement: Statement) void {
        _ = c.sqlite3_finalize(statement.raw);
    }

    /// The text must stay alive until the statement has been stepped.
    fn text(statement: Statement, index: c_int, value: []const u8) Error!void {
        // A null pointer would bind NULL, so an empty text still needs one.
        const pointer: [*]const u8 = if (value.len == 0) "" else value.ptr;
        try check(c.sqlite3_bind_text(statement.raw, index, pointer, @intCast(value.len), null));
    }

    fn optionalText(statement: Statement, index: c_int, value: ?[]const u8) Error!void {
        if (value) |present| return statement.text(index, present);
        try check(c.sqlite3_bind_null(statement.raw, index));
    }

    fn int(statement: Statement, index: c_int, value: i64) Error!void {
        try check(c.sqlite3_bind_int64(statement.raw, index, value));
    }

    fn unsigned(statement: Statement, index: c_int, value: u64) Error!void {
        // SQLite integers are signed 64-bit; offsets beyond that cannot exist.
        try statement.int(index, std.math.cast(i64, value) orelse return error.Constraint);
    }

    fn optionalUnsigned(statement: Statement, index: c_int, value: ?u64) Error!void {
        if (value) |present| return statement.unsigned(index, present);
        try check(c.sqlite3_bind_null(statement.raw, index));
    }

    /// True while there is a row to read.
    fn step(statement: Statement) Error!bool {
        const status = c.sqlite3_step(statement.raw);
        try check(status);
        return status == c.SQLITE_ROW;
    }

    fn run(statement: Statement) Error!void {
        _ = try statement.step();
    }

    fn columnInt(statement: Statement, index: c_int) i64 {
        return c.sqlite3_column_int64(statement.raw, index);
    }

    fn columnUnsigned(statement: Statement, index: c_int) u64 {
        return @intCast(@max(statement.columnInt(index), 0));
    }

    fn columnText(statement: Statement, arena: Allocator, index: c_int) Allocator.Error![]const u8 {
        const pointer = c.sqlite3_column_text(statement.raw, index);
        if (pointer == null) return "";
        const length: usize = @intCast(c.sqlite3_column_bytes(statement.raw, index));
        return arena.dupe(u8, pointer[0..length]);
    }

    fn columnOptionalText(statement: Statement, arena: Allocator, index: c_int) Allocator.Error!?[]const u8 {
        if (c.sqlite3_column_type(statement.raw, index) == c.SQLITE_NULL) return null;
        return try statement.columnText(arena, index);
    }
};

pub const Database = struct {
    handle: *c.sqlite3,

    pub const Mode = enum { create, existing };

    /// Opens the database, turns foreign keys on and applies the migrations
    /// it is missing.
    pub fn open(path: [:0]const u8, mode: Mode) Error!Database {
        var handle: ?*c.sqlite3 = null;
        const flags: c_int = c.SQLITE_OPEN_READWRITE | (if (mode == .create) c.SQLITE_OPEN_CREATE else 0);
        const status = c.sqlite3_open_v2(path.ptr, &handle, flags, null);
        if (status != c.SQLITE_OK) {
            _ = c.sqlite3_close(handle);
            return if ((status & 0xFF) == c.SQLITE_NOMEM) error.OutOfMemory else error.Database;
        }
        var db: Database = .{ .handle = handle.? };
        errdefer db.close();

        // Foreign keys are off by default in SQLite and are a per-connection
        // setting: without this the schema would not enforce its references.
        try db.exec("PRAGMA foreign_keys = ON");
        if (try db.scalar("PRAGMA foreign_keys") != 1) return error.Database;
        try db.migrate();
        return db;
    }

    pub fn openMemory() Error!Database {
        return open(":memory:", .create);
    }

    pub fn close(db: *Database) void {
        _ = c.sqlite3_close(db.handle);
        db.* = undefined;
    }

    /// Why the last operation failed, in SQLite's words.
    pub fn message(db: *const Database) []const u8 {
        return std.mem.span(c.sqlite3_errmsg(db.handle));
    }

    pub fn userVersion(db: *const Database) Error!i64 {
        return db.scalar("PRAGMA user_version");
    }

    fn exec(db: *const Database, sql: [:0]const u8) Error!void {
        try check(c.sqlite3_exec(db.handle, sql.ptr, null, null, null));
    }

    /// Runs a fixed script, such as the demo seed, all or nothing. The text
    /// must be a constant of the program: never build it from input.
    pub fn runScript(db: *const Database, comptime sql: [:0]const u8) Error!void {
        try db.exec("BEGIN IMMEDIATE");
        db.exec(sql) catch |err| {
            db.exec("ROLLBACK") catch {};
            return err;
        };
        try db.exec("COMMIT");
    }

    fn scalar(db: *const Database, sql: [:0]const u8) Error!i64 {
        const statement: Statement = try .init(db, sql);
        defer statement.deinit();
        if (!try statement.step()) return error.Database;
        return statement.columnInt(0);
    }

    fn migrate(db: *const Database) Error!void {
        const current = try db.userVersion();
        if (current > schema_version) return error.SchemaTooNew;
        for (migrations) |migration| {
            if (migration.version <= current) continue;
            try db.exec("BEGIN IMMEDIATE");
            db.exec(migration.sql) catch |err| {
                db.exec("ROLLBACK") catch {};
                return err;
            };
            try db.exec("COMMIT");
        }
    }

    /// Fills an empty project with the fictitious demo data of `seeds/`.
    pub fn loadDemo(db: *const Database) Error!void {
        try db.runScript(@embedFile("seed_demo"));
    }

    /// The codes of one of the catalogs, in alphabetical order.
    pub fn catalog(db: *const Database, arena: Allocator, which: Catalog) Error![]const []const u8 {
        const statement: Statement = try .init(db, switch (which) {
            .origin_kind => "SELECT code FROM origin_kind ORDER BY code",
            .protection_state => "SELECT code FROM protection_state ORDER BY code",
            .finding_kind => "SELECT code FROM finding_kind ORDER BY code",
            .run_status => "SELECT code FROM run_status ORDER BY code",
        });
        defer statement.deinit();
        var codes: std.ArrayList([]const u8) = .empty;
        while (try statement.step()) try codes.append(arena, try statement.columnText(arena, 0));
        return codes.toOwnedSlice(arena);
    }

    // ---- targets ----------------------------------------------------------

    pub fn addTarget(db: *const Database, new: NewTarget) Error!i64 {
        const statement: Statement = try .init(db,
            "INSERT INTO target (path, sha256, size_bytes, detected_type, origin, protection, first_seen_at) " ++
            "VALUES (?1, ?2, ?3, ?4, ?5, ?6, " ++ now ++ ")");
        defer statement.deinit();
        try statement.text(1, new.path);
        try statement.text(2, new.sha256);
        try statement.unsigned(3, new.size_bytes);
        try statement.optionalText(4, new.detected_type);
        try statement.text(5, new.origin);
        try statement.text(6, new.protection);
        try statement.run();
        return c.sqlite3_last_insert_rowid(db.handle);
    }

    const target_columns = "id, path, sha256, size_bytes, detected_type, origin, protection, first_seen_at, last_analyzed_at";

    fn readTarget(statement: Statement, arena: Allocator) Allocator.Error!Target {
        return .{
            .id = statement.columnInt(0),
            .path = try statement.columnText(arena, 1),
            .sha256 = try statement.columnText(arena, 2),
            .size_bytes = statement.columnUnsigned(3),
            .detected_type = try statement.columnOptionalText(arena, 4),
            .origin = try statement.columnText(arena, 5),
            .protection = try statement.columnText(arena, 6),
            .first_seen_at = try statement.columnText(arena, 7),
            .last_analyzed_at = try statement.columnOptionalText(arena, 8),
        };
    }

    /// The target with this SHA-256, which is what identifies a file.
    pub fn findTarget(db: *const Database, arena: Allocator, sha256: []const u8) Error!?Target {
        const statement: Statement = try .init(db, "SELECT " ++ target_columns ++ " FROM target WHERE sha256 = ?1");
        defer statement.deinit();
        try statement.text(1, sha256);
        if (!try statement.step()) return null;
        return try readTarget(statement, arena);
    }

    pub fn listTargets(db: *const Database, arena: Allocator) Error![]const Target {
        const statement: Statement = try .init(db, "SELECT " ++ target_columns ++ " FROM target ORDER BY id");
        defer statement.deinit();
        var targets: std.ArrayList(Target) = .empty;
        while (try statement.step()) try targets.append(arena, try readTarget(statement, arena));
        return targets.toOwnedSlice(arena);
    }

    pub fn markAnalyzed(db: *const Database, target_id: i64) Error!void {
        const statement: Statement = try .init(db, "UPDATE target SET last_analyzed_at = " ++ now ++ " WHERE id = ?1");
        defer statement.deinit();
        try statement.int(1, target_id);
        try statement.run();
    }

    // ---- annotations ------------------------------------------------------

    pub fn addAnnotation(db: *const Database, new: NewAnnotation) Error!i64 {
        const statement: Statement = try .init(db,
            "INSERT INTO annotation (target_id, byte_offset, byte_length, label, comment, author, created_at, updated_at) " ++
            "VALUES (?1, ?2, ?3, ?4, ?5, ?6, " ++ now ++ ", " ++ now ++ ")");
        defer statement.deinit();
        try statement.int(1, new.target_id);
        try statement.unsigned(2, new.byte_offset);
        try statement.unsigned(3, new.byte_length);
        try statement.text(4, new.label);
        try statement.text(5, new.comment);
        try statement.text(6, new.author);
        try statement.run();
        return c.sqlite3_last_insert_rowid(db.handle);
    }

    pub fn listAnnotations(db: *const Database, arena: Allocator, target_id: i64) Error![]const Annotation {
        const statement: Statement = try .init(db,
            "SELECT id, byte_offset, byte_length, label, comment, author, created_at " ++
            "FROM annotation WHERE target_id = ?1 ORDER BY byte_offset, id");
        defer statement.deinit();
        try statement.int(1, target_id);
        var annotations: std.ArrayList(Annotation) = .empty;
        while (try statement.step()) {
            try annotations.append(arena, .{
                .id = statement.columnInt(0),
                .byte_offset = statement.columnUnsigned(1),
                .byte_length = statement.columnUnsigned(2),
                .label = try statement.columnText(arena, 3),
                .comment = try statement.columnText(arena, 4),
                .author = try statement.columnText(arena, 5),
                .created_at = try statement.columnText(arena, 6),
            });
        }
        return annotations.toOwnedSlice(arena);
    }

    // ---- findings ---------------------------------------------------------

    /// Replaces the findings of a target with a new set, all or nothing.
    pub fn replaceFindings(db: *const Database, target_id: i64, findings: []const NewFinding) Error!void {
        try db.exec("BEGIN IMMEDIATE");
        db.storeFindings(target_id, findings) catch |err| {
            db.exec("ROLLBACK") catch {};
            return err;
        };
        try db.exec("COMMIT");
    }

    fn storeFindings(db: *const Database, target_id: i64, findings: []const NewFinding) Error!void {
        {
            const clear: Statement = try .init(db, "DELETE FROM finding WHERE target_id = ?1");
            defer clear.deinit();
            try clear.int(1, target_id);
            try clear.run();
        }
        for (findings) |finding| {
            const insert: Statement = try .init(db,
                "INSERT INTO finding (target_id, kind, severity, byte_offset, byte_length, detail, found_at) " ++
                "VALUES (?1, ?2, ?3, ?4, ?5, ?6, " ++ now ++ ")");
            defer insert.deinit();
            try insert.int(1, target_id);
            try insert.text(2, finding.kind);
            try insert.text(3, finding.severity);
            try insert.unsigned(4, finding.byte_offset);
            try insert.unsigned(5, finding.byte_length);
            try insert.text(6, finding.detail);
            try insert.run();
        }
    }

    pub fn listFindings(db: *const Database, arena: Allocator, target_id: i64) Error![]const Finding {
        const statement: Statement = try .init(db,
            "SELECT kind, severity, byte_offset, byte_length, detail FROM finding WHERE target_id = ?1 ORDER BY byte_offset, id");
        defer statement.deinit();
        try statement.int(1, target_id);
        var findings: std.ArrayList(Finding) = .empty;
        while (try statement.step()) {
            try findings.append(arena, .{
                .kind = try statement.columnText(arena, 0),
                .severity = try statement.columnText(arena, 1),
                .byte_offset = statement.columnUnsigned(2),
                .byte_length = statement.columnUnsigned(3),
                .detail = try statement.columnText(arena, 4),
            });
        }
        return findings.toOwnedSlice(arena);
    }

    // ---- map runs ---------------------------------------------------------

    /// Records that a map was applied. The schema refuses it for a target
    /// whose protection blocks analysis.
    pub fn recordMapRun(db: *const Database, new: NewMapRun) Error!i64 {
        const statement: Statement = try .init(db,
            "INSERT INTO map_run (target_id, map_name, map_version, map_sha256, engine_version, status, error_offset, error_message, ran_at) " ++
            "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, " ++ now ++ ")");
        defer statement.deinit();
        try statement.int(1, new.target_id);
        try statement.text(2, new.map_name);
        try statement.text(3, new.map_version);
        try statement.text(4, new.map_sha256);
        try statement.text(5, new.engine_version);
        try statement.text(6, new.status);
        try statement.optionalUnsigned(7, new.error_offset);
        try statement.optionalText(8, new.error_message);
        try statement.run();
        return c.sqlite3_last_insert_rowid(db.handle);
    }

    // ---- practice lab -------------------------------------------------------

    /// Records a solved challenge. Returns false when it was already solved:
    /// the first correct answer is the one that counts.
    pub fn recordSolved(db: *const Database, challenge_id: []const u8, points: u32) Error!bool {
        const statement: Statement = try .init(db,
            "INSERT INTO lab_result (challenge_id, points, solved_at) VALUES (?1, ?2, " ++ now ++ ") " ++
            "ON CONFLICT (challenge_id) DO NOTHING");
        defer statement.deinit();
        try statement.text(1, challenge_id);
        try statement.int(2, points);
        try statement.run();
        return c.sqlite3_changes(db.handle) == 1;
    }

    pub fn listSolved(db: *const Database, arena: Allocator) Error![]const Solved {
        const statement: Statement = try .init(db, "SELECT challenge_id, points, solved_at FROM lab_result ORDER BY challenge_id");
        defer statement.deinit();
        var solved: std.ArrayList(Solved) = .empty;
        while (try statement.step()) {
            try solved.append(arena, .{
                .challenge_id = try statement.columnText(arena, 0),
                .points = @intCast(statement.columnUnsigned(1)),
                .solved_at = try statement.columnText(arena, 2),
            });
        }
        return solved.toOwnedSlice(arena);
    }

    pub fn countMapRuns(db: *const Database, target_id: i64) Error!i64 {
        const statement: Statement = try .init(db, "SELECT count(*) FROM map_run WHERE target_id = ?1");
        defer statement.deinit();
        try statement.int(1, target_id);
        if (!try statement.step()) return error.Database;
        return statement.columnInt(0);
    }
};

/// Version of the SQLite library that was compiled in.
pub fn sqliteVersion() []const u8 {
    return std.mem.span(c.sqlite3_libversion());
}

test {
    _ = @import("tests.zig");
}
