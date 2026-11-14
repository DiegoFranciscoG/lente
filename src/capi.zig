//! C interface of the map engine, declared in lib/include/lente.h.
//!
//! It is the engine and nothing else: no file core, no database, no
//! disassembler, no terminal. Memory comes from the C allocator so the host
//! can release what it receives with one call.

const std = @import("std");
const lente = @import("lente_engine");

const gpa = std.heap.c_allocator;

const Handle = struct {
    engine: *lente.Engine,
    /// NUL-terminated copy of the last load error.
    message: std.ArrayList(u8) = .empty,
};

const Limits = extern struct {
    instruction_budget: i32,
    memory_bytes: usize,
    max_nodes: u32,
    max_depth: u16,
    max_string_bytes: u32,
    max_map_source_bytes: u32,
};

const Status = enum(c_int) {
    ok = 0,
    partial = 1,
    failed = 2,
    protected = 3,
    @"error" = -1,
};

export fn lente_version() [*:0]const u8 {
    return version_text;
}
const version_text: [:0]const u8 = lente.version ++ "";

export fn lente_default_limits(limits: ?*Limits) void {
    const out = limits orelse return;
    const defaults = lente.default_limits;
    out.* = .{
        .instruction_budget = defaults.instruction_budget,
        .memory_bytes = defaults.memory_bytes,
        .max_nodes = defaults.max_nodes,
        .max_depth = defaults.max_depth,
        .max_string_bytes = defaults.max_string_bytes,
        .max_map_source_bytes = defaults.max_map_source_bytes,
    };
}

export fn lente_engine_new(requested: ?*const Limits) ?*Handle {
    var limits = lente.default_limits;
    if (requested) |custom| {
        limits.instruction_budget = custom.instruction_budget;
        limits.memory_bytes = custom.memory_bytes;
        limits.max_nodes = custom.max_nodes;
        limits.max_depth = custom.max_depth;
        limits.max_string_bytes = custom.max_string_bytes;
        limits.max_map_source_bytes = custom.max_map_source_bytes;
    }
    const engine = lente.Engine.init(gpa, limits) catch return null;
    const handle = gpa.create(Handle) catch {
        engine.deinit();
        return null;
    };
    handle.* = .{ .engine = engine };
    return handle;
}

export fn lente_engine_free(handle: ?*Handle) void {
    const live = handle orelse return;
    live.engine.deinit();
    live.message.deinit(gpa);
    gpa.destroy(live);
}

export fn lente_engine_load_map(handle: ?*Handle, name: ?[*:0]const u8, source: ?[*]const u8, source_length: usize) c_int {
    const live = handle orelse return -1;
    live.message.clearRetainingCapacity();
    const label = if (name) |text| std.mem.span(text) else "map";
    const text: []const u8 = if (source) |pointer| pointer[0..source_length] else "";

    const defined = live.engine.loadMap(label, text) catch {
        // Keep the reason where lente_engine_error can find it.
        live.message.appendSlice(gpa, live.engine.loadError()) catch live.message.clearRetainingCapacity();
        return -1;
    };
    return std.math.cast(c_int, defined.len) orelse std.math.maxInt(c_int);
}

export fn lente_engine_error(handle: ?*const Handle) [*:0]const u8 {
    const live = handle orelse return "";
    // The list is not terminated; make room for the terminator on demand.
    const mutable: *Handle = @constCast(live);
    mutable.message.ensureUnusedCapacity(gpa, 1) catch return "";
    mutable.message.items.ptr[mutable.message.items.len] = 0;
    return @ptrCast(mutable.message.items.ptr);
}

export fn lente_engine_parse_json(
    handle: ?*Handle,
    map_name: ?[*:0]const u8,
    data: ?[*]const u8,
    data_length: usize,
    json: ?*?[*:0]u8,
    json_length: ?*usize,
) Status {
    const out = json orelse return .@"error";
    out.* = null;
    if (json_length) |length| length.* = 0;
    const live = handle orelse return .@"error";
    const name = std.mem.span(map_name orelse return .@"error");
    const bytes: []const u8 = if (data) |pointer| pointer[0..data_length] else "";

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const result = live.engine.parse(arena.allocator(), name, bytes) catch return .@"error";

    var document: std.Io.Writer.Allocating = .init(gpa);
    defer document.deinit();
    lente.json.write(&document.writer, result, bytes, .{}) catch return .@"error";
    const text = document.written();

    // Handed over as a plain malloc block, so one free() releases it.
    const block: [*]u8 = @ptrCast(std.c.malloc(text.len + 1) orelse return .@"error");
    @memcpy(block[0..text.len], text);
    block[text.len] = 0;
    out.* = @ptrCast(block);
    if (json_length) |length| length.* = text.len;

    return switch (result.status) {
        .ok => .ok,
        .partial => .partial,
        .failed => .failed,
        .protected => .protected,
    };
}

export fn lente_string_free(text: ?[*:0]u8) void {
    std.c.free(text);
}
