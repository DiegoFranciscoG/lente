//! Tests of the project database. They exercise the schema through the same
//! API the tool uses, so a rule that stops being enforced shows up here.

const std = @import("std");
const testing = std.testing;
const db_module = @import("root.zig");
const Database = db_module.Database;

const sample_sha = "3081719234dd2cab29e54d8004e9cc831a08e1105bf693c9c0be9246a6823b7c";
const other_sha = "5f08c095a1e4646caa8e182fcc8c694363d2cb6aefe02e644461d9a164e5d2be";
const map_sha = "88a755a366c5ccfee820c32d2d71ecad63b710d93b02067ddec65d2d88796f52";

fn expectContains(haystack: []const u8, needle: []const u8) !void {
    if (std.mem.find(u8, haystack, needle) == null) {
        std.debug.print("expected \"{s}\" in \"{s}\"\n", .{ needle, haystack });
        return error.TestExpectedContains;
    }
}

fn addSample(db: *const Database) !i64 {
    return db.addTarget(.{
        .path = "samples/checksum-x86_64",
        .sha256 = sample_sha,
        .size_bytes = 1000,
        .detected_type = "elf",
        .origin = "own",
    });
}

test "a new database gets the current schema and its catalogs" {
    var db = try Database.openMemory();
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    try testing.expectEqual(db_module.schema_version, try db.userVersion());
    try testing.expect(std.mem.startsWith(u8, db_module.sqliteVersion(), "3."));

    const origins = try db.catalog(arena.allocator(), .origin_kind);
    try testing.expectEqual(@as(usize, 4), origins.len);
    try testing.expectEqualStrings("authorized", origins[0]);
    try testing.expectEqualStrings("free_software", origins[1]);
    try testing.expectEqualStrings("own", origins[2]);
    try testing.expectEqualStrings("public_format", origins[3]);
    try testing.expectEqual(@as(usize, 3), (try db.catalog(arena.allocator(), .protection_state)).len);
    try testing.expectEqual(@as(usize, 4), (try db.catalog(arena.allocator(), .finding_kind)).len);
    try testing.expectEqual(@as(usize, 3), (try db.catalog(arena.allocator(), .run_status)).len);
}

test "targets are identified by their hash" {
    var db = try Database.openMemory();
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    const id = try addSample(&db);
    const found = (try db.findTarget(arena.allocator(), sample_sha)).?;
    try testing.expectEqual(id, found.id);
    try testing.expectEqualStrings("samples/checksum-x86_64", found.path);
    try testing.expectEqual(@as(u64, 1000), found.size_bytes);
    try testing.expectEqualStrings("elf", found.detected_type.?);
    try testing.expectEqualStrings("own", found.origin);
    try testing.expectEqualStrings("none", found.protection);
    try testing.expectEqual(@as(?[]const u8, null), found.last_analyzed_at);
    // Timestamps come from SQLite, always in the one format the schema accepts.
    try testing.expectEqual(@as(usize, 20), found.first_seen_at.len);
    try testing.expect(found.first_seen_at[10] == 'T' and found.first_seen_at[19] == 'Z');

    try testing.expectEqual(@as(?db_module.Target, null), try db.findTarget(arena.allocator(), other_sha));

    try db.markAnalyzed(id);
    try testing.expect((try db.findTarget(arena.allocator(), sample_sha)).?.last_analyzed_at != null);

    _ = try db.addTarget(.{ .path = "b", .sha256 = other_sha, .size_bytes = 0, .origin = "public_format", .protection = "encrypted" });
    const all = try db.listTargets(arena.allocator());
    try testing.expectEqual(@as(usize, 2), all.len);
    try testing.expectEqual(@as(?[]const u8, null), all[1].detected_type);
    try testing.expectEqualStrings("encrypted", all[1].protection);
}

test "a target must declare a known origin and a well-formed hash" {
    var db = try Database.openMemory();
    defer db.close();
    _ = try addSample(&db);

    // The same file again: its hash is already there.
    try testing.expectError(error.Constraint, addSample(&db));
    try expectContains(db.message(), "target.sha256");

    const bad = [_]db_module.NewTarget{
        .{ .path = "x", .sha256 = other_sha, .size_bytes = 1, .origin = "found_online" },
        .{ .path = "x", .sha256 = other_sha, .size_bytes = 1, .origin = "" },
        .{ .path = "x", .sha256 = other_sha, .size_bytes = 1, .origin = "own", .protection = "unlocked" },
        .{ .path = "x", .sha256 = "ABCDEF", .size_bytes = 1, .origin = "own" },
        .{ .path = "x", .sha256 = other_sha[0..63], .size_bytes = 1, .origin = "own" },
        .{ .path = "", .sha256 = other_sha, .size_bytes = 1, .origin = "own" },
    };
    for (bad) |new| try testing.expectError(error.Constraint, db.addTarget(new));
}

test "annotations must lie inside their target" {
    var db = try Database.openMemory();
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const id = try addSample(&db);

    _ = try db.addAnnotation(.{ .target_id = id, .byte_offset = 18, .byte_length = 2, .label = "e_machine", .comment = "EM_X86_64" });
    _ = try db.addAnnotation(.{ .target_id = id, .byte_offset = 0, .byte_length = 4, .label = "magic", .author = "analyst-01" });
    _ = try db.addAnnotation(.{ .target_id = id, .byte_offset = 996, .byte_length = 4, .label = "last four bytes" });

    try testing.expectError(error.Constraint, db.addAnnotation(.{ .target_id = id, .byte_offset = 998, .byte_length = 4, .label = "tail" }));
    try expectContains(db.message(), "annotation range exceeds the target size");
    try testing.expectError(error.Constraint, db.addAnnotation(.{ .target_id = id, .byte_offset = 0, .byte_length = 0, .label = "empty" }));
    try testing.expectError(error.Constraint, db.addAnnotation(.{ .target_id = id, .byte_offset = 0, .byte_length = 1, .label = "" }));
    try testing.expectError(error.Constraint, db.addAnnotation(.{ .target_id = 99, .byte_offset = 0, .byte_length = 1, .label = "ghost" }));
    try testing.expectError(error.Constraint, db.addAnnotation(.{
        .target_id = id,
        .byte_offset = std.math.maxInt(u64),
        .byte_length = 1,
        .label = "beyond any file",
    }));

    // Listed by position, not by the order they were written in.
    const notes = try db.listAnnotations(arena.allocator(), id);
    try testing.expectEqual(@as(usize, 3), notes.len);
    try testing.expectEqualStrings("magic", notes[0].label);
    try testing.expectEqualStrings("analyst-01", notes[0].author);
    try testing.expectEqualStrings("e_machine", notes[1].label);
    try testing.expectEqualStrings("EM_X86_64", notes[1].comment);
    try testing.expectEqual(@as(u64, 996), notes[2].byte_offset);
}

test "findings are replaced as a whole" {
    var db = try Database.openMemory();
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const id = try addSample(&db);

    try db.replaceFindings(id, &.{
        .{ .kind = "string", .byte_offset = 100, .byte_length = 5, .detail = "LENTE" },
        .{ .kind = "high_entropy", .severity = "review", .byte_offset = 0, .byte_length = 64, .detail = "7.91 bits per byte" },
    });
    var findings = try db.listFindings(arena.allocator(), id);
    try testing.expectEqual(@as(usize, 2), findings.len);
    try testing.expectEqualStrings("high_entropy", findings[0].kind);
    try testing.expectEqualStrings("review", findings[0].severity);

    // A set with one invalid finding changes nothing.
    try testing.expectError(error.Constraint, db.replaceFindings(id, &.{
        .{ .kind = "url", .byte_offset = 1, .byte_length = 1, .detail = "http://example.test" },
        .{ .kind = "exploit", .byte_offset = 2, .byte_length = 1, .detail = "not a kind of finding" },
    }));
    findings = try db.listFindings(arena.allocator(), id);
    try testing.expectEqual(@as(usize, 2), findings.len);

    try testing.expectError(error.Constraint, db.replaceFindings(id, &.{
        .{ .kind = "string", .byte_offset = 999, .byte_length = 5, .detail = "past the end" },
    }));

    try db.replaceFindings(id, &.{});
    try testing.expectEqual(@as(usize, 0), (try db.listFindings(arena.allocator(), id)).len);
}

test "map runs record how a parse ended" {
    var db = try Database.openMemory();
    defer db.close();
    const id = try addSample(&db);
    const base: db_module.NewMapRun = .{
        .target_id = id,
        .map_name = "elf",
        .map_version = "1.0.0",
        .map_sha256 = map_sha,
        .engine_version = "0.1.0",
        .status = "ok",
    };

    _ = try db.recordMapRun(base);
    var partial = base;
    partial.status = "partial";
    partial.error_offset = 36;
    partial.error_message = "array 'pixels' needs 4160 bytes but only 4096 remain";
    _ = try db.recordMapRun(partial);
    try testing.expectEqual(@as(i64, 2), try db.countMapRuns(id));

    // A run that failed must say why; one that succeeded must not carry an error.
    var silent = base;
    silent.status = "error";
    try testing.expectError(error.Constraint, db.recordMapRun(silent));
    var contradictory = base;
    contradictory.error_message = "boom";
    try testing.expectError(error.Constraint, db.recordMapRun(contradictory));
    var unknown = base;
    unknown.status = "exploded";
    try testing.expectError(error.Constraint, db.recordMapRun(unknown));
    var bad_hash = base;
    bad_hash.map_sha256 = "short";
    try testing.expectError(error.Constraint, db.recordMapRun(bad_hash));
    try testing.expectEqual(@as(i64, 2), try db.countMapRuns(id));
}

test "T-09: the schema refuses a map run on a protected target" {
    var db = try Database.openMemory();
    defer db.close();
    const id = try db.addTarget(.{ .path = "vault.bin", .sha256 = other_sha, .size_bytes = 2048, .origin = "own", .protection = "encrypted" });

    try testing.expectError(error.Constraint, db.recordMapRun(.{
        .target_id = id,
        .map_name = "elf",
        .map_version = "1.0.0",
        .map_sha256 = map_sha,
        .engine_version = "0.1.0",
        .status = "ok",
    }));
    try expectContains(db.message(), "the target is protected: analysis stops here");
    try testing.expectEqual(@as(i64, 0), try db.countMapRuns(id));
}

test "the demo seed fits the schema" {
    var db = try Database.openMemory();
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    try db.runScript(@embedFile("seed_demo"));
    const targets = try db.listTargets(arena.allocator());
    try testing.expectEqual(@as(usize, 3), targets.len);
    try testing.expectEqualStrings("encrypted", targets[2].protection);
    try testing.expectEqual(@as(usize, 2), (try db.listAnnotations(arena.allocator(), targets[0].id)).len);
    try testing.expectEqual(@as(usize, 2), (try db.listFindings(arena.allocator(), targets[1].id)).len);
    try testing.expectEqual(@as(i64, 0), try db.countMapRuns(targets[2].id));

    // Loading it twice is refused as a whole: nothing is half inserted.
    try testing.expectError(error.Constraint, db.runScript(@embedFile("seed_demo")));
    try testing.expectEqual(@as(usize, 3), (try db.listTargets(arena.allocator())).len);
}

test "the lab keeps the first correct answer of each challenge" {
    var db = try Database.openMemory();
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    try testing.expect(try db.recordSolved("02-pixels", 20));
    try testing.expect(try db.recordSolved("01-signature", 10));
    // Solving it again changes nothing, not even the points.
    try testing.expect(!try db.recordSolved("02-pixels", 999));

    const solved = try db.listSolved(arena.allocator());
    try testing.expectEqual(@as(usize, 2), solved.len);
    try testing.expectEqualStrings("01-signature", solved[0].challenge_id);
    try testing.expectEqual(@as(u32, 20), solved[1].points);
    try testing.expectEqual(@as(usize, 20), solved[1].solved_at.len);

    // Identifiers are file names of the lab, and points have a range.
    try testing.expectError(error.Constraint, db.recordSolved("Bad Id", 10));
    try testing.expectError(error.Constraint, db.recordSolved("", 10));
    try testing.expectError(error.Constraint, db.recordSolved("03-zero", 0));
    try testing.expectError(error.Constraint, db.recordSolved("03-huge", 1001));
}

test "a version 1 database is upgraded to the current schema in place" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const folder = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(folder);
    const path = try std.fmt.allocPrintSentinel(gpa, "{s}/old.db", .{folder}, 0);
    defer gpa.free(path);

    // A file as version 1 of LENTE left it: the first migration only.
    {
        var db = try Database.open(path, .create);
        defer db.close();
        _ = try addSample(&db);
        try db.runScript("DROP TABLE lab_result; PRAGMA user_version = 1;");
        try testing.expectEqual(@as(i64, 1), try db.userVersion());
    }
    var db = try Database.open(path, .existing);
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    try testing.expectEqual(db_module.schema_version, try db.userVersion());
    // The data of version 1 is still there and the new table works.
    try testing.expect((try db.findTarget(arena.allocator(), sample_sha)) != null);
    try testing.expect(try db.recordSolved("01-signature", 10));
}

test "a database file keeps its data and its schema version between runs" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const folder = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(folder);
    const path = try std.fmt.allocPrintSentinel(gpa, "{s}/lente.db", .{folder}, 0);
    defer gpa.free(path);

    // It has to exist to be opened as an existing project.
    try testing.expectError(error.Database, Database.open(path, .existing));

    {
        var db = try Database.open(path, .create);
        defer db.close();
        _ = try addSample(&db);
    }
    {
        var db = try Database.open(path, .existing);
        defer db.close();
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        try testing.expectEqual(db_module.schema_version, try db.userVersion());
        try testing.expect((try db.findTarget(arena.allocator(), sample_sha)) != null);
        // Pretend a newer LENTE upgraded the file.
        try db.runScript("PRAGMA user_version = 99;");
    }
    try testing.expectError(error.SchemaTooNew, Database.open(path, .existing));
}
