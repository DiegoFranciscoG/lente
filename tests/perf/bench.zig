//! T-12: a 50 MB file with a typical map is parsed in under two seconds.
//!
//! The files are generated in memory, so the measure does not depend on the
//! disk. Two shapes are timed, because they stress opposite things:
//!
//!   archive  a LARC archive with 20 000 entries, half of them MFMT images
//!            read through an include: about 200 000 fields, so it measures
//!            the cost of each field crossing from Lua into the engine.
//!   image    one MFMT image of 50 MB: a single array of 50 million bytes,
//!            which must stay one lazy field and cost almost nothing.
//!
//! Each parse runs three times and the median counts. Built with
//! optimisations on whatever the rest of the build uses.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const core = @import("lente_core");
const lente = @import("lente_engine");

const target_bytes = 50_000_000;
const limit_ns: i96 = 2 * std.time.ns_per_s;
const runs = 3;

const shipped_maps = [_]struct { label: []const u8, source: []const u8 }{
    .{ .label = "mfmt.lua", .source = @embedFile("map_mfmt") },
    .{ .label = "larc.lua", .source = @embedFile("map_larc") },
    .{ .label = "elf.lua", .source = @embedFile("map_elf") },
};

/// Deterministic filler, so every run sees the same bytes.
const Noise = struct {
    state: u64,

    fn byte(noise: *Noise) u8 {
        noise.state ^= noise.state << 13;
        noise.state ^= noise.state >> 7;
        noise.state ^= noise.state << 17;
        return @truncate(noise.state);
    }
};

fn put(comptime T: type, list: *std.ArrayList(u8), value: T) void {
    var buffer: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &buffer, value, .little);
    list.appendSliceAssumeCapacity(&buffer);
}

fn mfmtHeader(list: *std.ArrayList(u8), width: u32, height: u32, channels: u8) void {
    list.appendSliceAssumeCapacity("MFMT");
    put(u16, list, 2);
    put(u32, list, width);
    put(u32, list, height);
    list.appendAssumeCapacity(channels);
}

/// A LARC archive of 20 000 entries: even ones raw data, odd ones MFMT images.
fn archive(gpa: Allocator) ![]u8 {
    const entries = 20_000;
    const raw_size = 2_500;
    const width = 25;
    const height = 33;
    const channels = 3;
    const image_size = 15 + width * height * channels;
    const name_length = 11;
    const directory = 8 + entries * (1 + name_length + 1 + 4 + 4);
    const total = directory + (entries / 2) * (raw_size + image_size);

    var list: std.ArrayList(u8) = try .initCapacity(gpa, total);
    errdefer list.deinit(gpa);
    list.appendSliceAssumeCapacity("LARC");
    list.appendAssumeCapacity(1);
    list.appendAssumeCapacity(0);
    put(u16, &list, entries);

    var offset: u32 = directory;
    for (0..entries) |index| {
        const is_image = index % 2 == 1;
        const size: u32 = if (is_image) image_size else raw_size;
        list.appendAssumeCapacity(name_length);
        var name: [name_length]u8 = undefined;
        _ = std.fmt.bufPrint(&name, "entry-{d:0>5}", .{index}) catch unreachable;
        list.appendSliceAssumeCapacity(&name);
        list.appendAssumeCapacity(if (is_image) 1 else 0);
        put(u32, &list, offset);
        put(u32, &list, size);
        offset += size;
    }
    var noise: Noise = .{ .state = 0x9E3779B97F4A7C15 };
    for (0..entries) |index| {
        if (index % 2 == 1) {
            mfmtHeader(&list, width, height, channels);
            for (0..width * height * channels) |_| list.appendAssumeCapacity(noise.byte());
        } else {
            for (0..raw_size) |_| list.appendAssumeCapacity(noise.byte());
        }
    }
    std.debug.assert(list.items.len == total);
    return list.toOwnedSlice(gpa);
}

/// One MFMT image of a little over 50 MB.
fn image(gpa: Allocator) ![]u8 {
    const width = 5_000;
    const height = 3_334;
    const channels = 3;
    const total = 15 + width * height * channels;
    var list: std.ArrayList(u8) = try .initCapacity(gpa, total);
    errdefer list.deinit(gpa);
    mfmtHeader(&list, width, height, channels);
    var noise: Noise = .{ .state = 0xD1B54A32D192ED03 };
    for (0..width * height * channels) |_| list.appendAssumeCapacity(noise.byte());
    return list.toOwnedSlice(gpa);
}

fn elapsedNs(io: Io, start: Io.Clock.Timestamp) i96 {
    return start.untilNow(io).raw.nanoseconds;
}

fn ms(nanoseconds: i96) f64 {
    return @as(f64, @floatFromInt(nanoseconds)) / std.time.ns_per_ms;
}

const Measure = struct {
    median_ns: i96,
    best_ns: i96,
    fields: u32,
    status: lente.Status,
    json_bytes: u64,
    json_ns: i96,
};

fn measure(gpa: Allocator, io: Io, engine: *lente.Engine, map: []const u8, bytes: []const u8) !Measure {
    var times: [runs]i96 = undefined;
    var result: lente.Result = undefined;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();

    for (&times) |*time| {
        _ = arena.reset(.retain_capacity);
        const start: Io.Clock.Timestamp = .now(io, .awake);
        result = try engine.parse(arena.allocator(), map, bytes);
        time.* = elapsedNs(io, start);
    }
    std.mem.sort(i96, &times, {}, std.sort.asc(i96));

    // Writing the whole tree as JSON, timed once: it is not part of T-12.
    var sink_buffer: [64 * 1024]u8 = undefined;
    var sink: Io.Writer.Discarding = .init(&sink_buffer);
    const json_start: Io.Clock.Timestamp = .now(io, .awake);
    try lente.json.write(&sink.writer, result, bytes, .{});
    try sink.writer.flush();
    const json_ns = elapsedNs(io, json_start);

    return .{
        .median_ns = times[runs / 2],
        .best_ns = times[0],
        .fields = result.node_count,
        .status = result.status,
        .json_bytes = sink.count,
        .json_ns = json_ns,
    };
}

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const io = init.io;

    var buffer: [4096]u8 = undefined;
    var stdout: Io.File.Writer = .init(.stdout(), io, &buffer);
    const out = &stdout.interface;
    defer out.flush() catch {};

    const engine = try lente.Engine.init(gpa, lente.default_limits);
    defer engine.deinit();
    for (shipped_maps) |map| _ = try engine.loadMap(map.label, map.source);

    const cases = [_]struct { name: []const u8, map: []const u8, make: *const fn (Allocator) anyerror![]u8 }{
        .{ .name = "archive", .map = "larc", .make = archive },
        .{ .name = "image", .map = "mfmt", .make = image },
    };

    try out.print("T-12: parse a 50 MB file with a typical map in under {d} ms (median of {d} runs)\n\n", .{ ms(limit_ns), runs });
    try out.print("{s:<8} {s:>12} {s:>9} {s:>11} {s:>11} {s:>12} {s:>10}  {s}\n", .{
        "file", "bytes", "fields", "parse (ms)", "best (ms)", "json (MB)", "json (ms)", "result",
    });

    var passed = true;
    for (cases) |case| {
        const bytes = try case.make(gpa);
        defer gpa.free(bytes);
        std.debug.assert(bytes.len >= target_bytes);

        const found = try measure(gpa, io, engine, case.map, bytes);
        const ok = found.status == .ok and found.median_ns < limit_ns;
        passed = passed and ok;
        try out.print("{s:<8} {d:>12} {d:>9} {d:>11.1} {d:>11.1} {d:>12.1} {d:>10.1}  {s}\n", .{
            case.name,
            bytes.len,
            found.fields,
            ms(found.median_ns),
            ms(found.best_ns),
            @as(f64, @floatFromInt(found.json_bytes)) / 1_000_000,
            ms(found.json_ns),
            if (ok) "ok" else if (found.status != .ok) @tagName(found.status) else "too slow",
        });
    }
    try out.print("\nLua memory peak: {d:.1} MB of {d:.1} MB allowed\n", .{
        @as(f64, @floatFromInt(engine.memoryPeak())) / 1_000_000,
        @as(f64, @floatFromInt(lente.default_limits.memory_bytes)) / 1_000_000,
    });

    // The views of the file core over the same amount of data, for reference.
    const bytes = try image(gpa);
    defer gpa.free(bytes);
    const views_start: Io.Clock.Timestamp = .now(io, .awake);
    const digest = core.hash.sha256Hex(bytes);
    const bits = core.entropy.shannon(bytes);
    const views_ns = elapsedNs(io, views_start);
    try out.print("core views (SHA-256 and entropy) over the image: {d:.1} ms ({s}..., {d:.2} bits per byte)\n", .{
        ms(views_ns), digest[0..12], bits,
    });

    try out.print("\nT-12 {s}\n", .{if (passed) "PASS" else "FAIL"});
    return if (passed) 0 else 1;
}
