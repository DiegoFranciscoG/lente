//! The map engine: runs format descriptions written in Lua against a byte
//! buffer and returns a tree of fields, each tied to the bytes it came from.
//!
//! The engine is self-contained so it can be embedded: it needs an allocator
//! and the bytes to parse, never a file system. Maps run in a restricted Lua
//! state with an instruction budget and a memory cap, so parsing an untrusted
//! file with an untrusted map cannot take over or hang the host.

const std = @import("std");
const zlua = @import("zlua");
const build_options = @import("build_options");

pub const tree = @import("tree.zig");
pub const json = @import("json.zig");
pub const render = @import("render.zig");
pub const Limiter = @import("limiter.zig").Limiter;

const Allocator = std.mem.Allocator;
const Lua = zlua.Lua;
const Node = tree.Node;
const Prim = tree.Prim;

pub const version: []const u8 = build_options.version;

pub const Limits = struct {
    instruction_budget: i32,
    memory_bytes: usize,
    max_nodes: u32,
    max_depth: u16,
    max_string_bytes: u32,
    max_name_bytes: u16,
    max_label_bytes: u16,
    max_map_source_bytes: u32,
    max_maps: u16,
};
pub const default_limits: Limits = @import("limits.zon");

/// Architectures a map may tag code with.
pub const architectures = [_][]const u8{ "x86_64", "aarch64" };

pub const FailureKind = enum {
    /// A read or a seek outside the data.
    out_of_bounds,
    /// A signature did not match.
    bad_magic,
    /// The map called the API with something it does not accept.
    invalid_argument,
    /// The map itself gave up: `error`, `d:fail`, `d:check` or a Lua error.
    map_error,
    budget_exceeded,
    memory_exceeded,
    /// Too many fields, too deep, or a value too large.
    limit_exceeded,
    /// The map declared the target as encrypted or protected.
    protected,
    unknown_map,
};

pub const Failure = struct {
    kind: FailureKind,
    /// Absolute offset in the target where the problem was found.
    offset: u64,
    message: []const u8,
    /// "file.lua:12" when the failure comes from a line of a map.
    where: []const u8 = "",
};

pub const Status = enum {
    /// The map described the whole target.
    ok,
    /// The map stopped early; the fields before the failure are valid.
    partial,
    /// The map failed before producing any field.
    failed,
    /// The analysis stopped because the target is protected.
    protected,
};

pub const MapInfo = struct {
    name: []const u8,
    version: []const u8,
    description: []const u8,
};

/// What a parse produced. The tree lives in the arena given to `parse` and
/// its string values point into the parsed bytes: keep both alive.
pub const Result = struct {
    status: Status,
    map: MapInfo,
    root: *Node,
    /// Fields in the tree, the root not included.
    node_count: u32,
    failure: ?Failure,
};

pub const InitError = error{PreludeFailed} || Allocator.Error;
pub const LoadError = error{ MapTooLarge, MapSyntax, MapFailed } || Allocator.Error;

const prelude_source = @embedFile("prelude.lua");
const context_key = "lente.context";

/// Globals removed from the real environment once the prelude has run. Maps
/// never see that environment; this is a second line of defence.
const hidden_globals = [_][:0]const u8{
    "dofile",       "loadfile",     "load",     "require", "print",
    "warn",         "collectgarbage", "pcall",  "xpcall",  "next",
    "pairs",        "rawget",       "rawset",   "rawequal", "rawlen",
    "getmetatable", "setmetatable",
};

/// The part of the data a map may read. An include with a length narrows it.
const Window = struct {
    base: u64,
    end: u64,
    /// Where the cursor goes when the window closes.
    resume_at: ?u64,
};

pub const Engine = struct {
    gpa: Allocator,
    limits: Limits,
    limiter: Limiter,
    lua: *Lua,
    env_ref: i32 = 0,
    run_ref: i32 = 0,
    map_list: std.ArrayList(MapInfo) = .empty,
    load_error: std.ArrayList(u8) = .empty,
    windows: []Window,

    // State of the run in progress.
    arena: Allocator = undefined,
    bytes: []const u8 = &.{},
    pos: u64 = 0,
    window_top: usize = 0,
    root: *Node = undefined,
    current: *Node = undefined,
    last: ?*Node = null,
    depth: u16 = 0,
    node_count: u32 = 0,
    failure: ?Failure = null,
    budget_exhausted: bool = false,
    pending_map: []const u8 = "",

    pub fn init(gpa: Allocator, limits: Limits) InitError!*Engine {
        const engine = try gpa.create(Engine);
        errdefer gpa.destroy(engine);
        const windows = try gpa.alloc(Window, @as(usize, limits.max_depth) + 1);
        errdefer gpa.free(windows);

        engine.* = .{
            .gpa = gpa,
            .limits = limits,
            .limiter = .init(gpa, limits.memory_bytes),
            .lua = undefined,
            .windows = windows,
        };
        engine.lua = newState(&engine.limiter) orelse return error.OutOfMemory;
        errdefer closeState(engine.lua);

        // Everything that can raise a Lua error runs in protected mode, so a
        // tiny memory limit ends in an error here instead of a Lua panic.
        const lua = engine.lua;
        lua.pushFunction(zlua.wrap(setUp));
        lua.pushLightUserdata(engine);
        lua.protectedCall(.{ .args = 1 }) catch |err| {
            lua.setTop(0);
            return if (err == error.OutOfMemory) error.OutOfMemory else error.PreludeFailed;
        };
        return engine;
    }

    pub fn deinit(engine: *Engine) void {
        const gpa = engine.gpa;
        closeState(engine.lua);
        for (engine.map_list.items) |info| {
            gpa.free(info.name);
            gpa.free(info.version);
            gpa.free(info.description);
        }
        engine.map_list.deinit(gpa);
        engine.load_error.deinit(gpa);
        gpa.free(engine.windows);
        gpa.destroy(engine);
    }

    /// Maps defined so far, in the order they were loaded.
    pub fn maps(engine: *const Engine) []const MapInfo {
        return engine.map_list.items;
    }

    pub fn findMap(engine: *const Engine, name: []const u8) ?MapInfo {
        for (engine.map_list.items) |info| {
            if (std.mem.eql(u8, info.name, name)) return info;
        }
        return null;
    }

    /// Why the last `loadMap` failed.
    pub fn loadError(engine: *const Engine) []const u8 {
        return engine.load_error.items;
    }

    /// Most memory the Lua state has held, in bytes.
    pub fn memoryPeak(engine: *const Engine) usize {
        return engine.limiter.peak;
    }

    /// Runs the source of a map so it can register itself with `lente.map`.
    /// `label` names it in error messages. Returns the maps it defined.
    pub fn loadMap(engine: *Engine, label: []const u8, source: []const u8) LoadError![]const MapInfo {
        const gpa = engine.gpa;
        engine.load_error.clearRetainingCapacity();
        if (source.len > engine.limits.max_map_source_bytes) {
            try engine.load_error.print(gpa, "the map is larger than {d} bytes", .{engine.limits.max_map_source_bytes});
            return error.MapTooLarge;
        }

        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        engine.beginRun(arena, &.{});
        var scratch_root: Node = .{ .name = "", .kind = .structure, .offset = 0 };
        engine.root = &scratch_root;
        engine.current = &scratch_root;

        // "@name" makes Lua report errors as "name:line:".
        const chunk_name = try arena.allocSentinel(u8, label.len + 1, 0);
        chunk_name[0] = '@';
        for (chunk_name[1..], label) |*out, byte| out.* = if (byte >= 0x20 and byte <= 0x7E) byte else '?';

        const lua = engine.lua;
        defer lua.setTop(0);
        const first_new = engine.map_list.items.len;

        // Text only: Lua does not validate precompiled chunks.
        lua.loadBuffer(source, chunk_name, .text) catch |err| {
            try engine.captureLoadError(err);
            return if (err == error.LuaSyntax) error.MapSyntax else error.MapFailed;
        };
        _ = lua.getIndex(zlua.registry_index, engine.env_ref);
        _ = lua.setUpvalue(-2, 1) catch unreachable;

        engine.arm();
        const outcome = lua.protectedCall(.{});
        engine.disarm();
        outcome catch |err| {
            try engine.captureLoadError(err);
            return error.MapFailed;
        };
        return engine.map_list.items[first_new..];
    }

    /// Parses `bytes` with a loaded map. The tree is allocated in `arena`.
    /// Only running out of host memory is an error here: every problem with
    /// the map or the data is reported inside the result.
    pub fn parse(engine: *Engine, arena: Allocator, map_name: []const u8, bytes: []const u8) Allocator.Error!Result {
        engine.beginRun(arena, bytes);
        const root = try arena.create(Node);
        root.* = .{ .name = try arena.dupe(u8, map_name), .kind = .structure, .offset = 0, .length = bytes.len };
        engine.root = root;
        engine.current = root;

        const info = engine.findMap(map_name) orelse {
            const message = try std.fmt.allocPrint(arena, "no map named '{s}' is loaded", .{map_name});
            return .{
                .status = .failed,
                .map = .{ .name = root.name, .version = "", .description = "" },
                .root = root,
                .node_count = 0,
                .failure = .{ .kind = .unknown_map, .offset = 0, .message = message },
            };
        };
        root.name = info.name;
        engine.pending_map = info.name;

        const lua = engine.lua;
        lua.pushFunction(zlua.wrap(runMap));
        lua.pushLightUserdata(engine);
        engine.arm();
        const outcome = lua.protectedCall(.{ .args = 1 });
        engine.disarm();
        outcome catch |err| engine.absorbError(err);
        lua.setTop(0);
        lua.gcCollect();

        const status: Status = if (engine.failure) |failure| blk: {
            // Fields left open by the failure cover what was read so far.
            var unfinished: ?*Node = engine.current;
            while (unfinished) |node| : (unfinished = node.parent) {
                if (node != root and engine.pos > node.offset) node.length = engine.pos - node.offset;
            }
            if (failure.kind == .protected) break :blk .protected;
            break :blk if (engine.node_count > 0) .partial else .failed;
        } else .ok;

        return .{
            .status = status,
            .map = info,
            .root = root,
            .node_count = engine.node_count,
            .failure = engine.failure,
        };
    }

    fn beginRun(engine: *Engine, arena: Allocator, bytes: []const u8) void {
        engine.arena = arena;
        engine.bytes = bytes;
        engine.pos = 0;
        engine.window_top = 0;
        engine.windows[0] = .{ .base = 0, .end = bytes.len, .resume_at = null };
        engine.last = null;
        engine.depth = 0;
        engine.node_count = 0;
        engine.failure = null;
        engine.budget_exhausted = false;
    }

    fn arm(engine: *Engine) void {
        engine.lua.setHook(zlua.wrap(budgetHook), .{ .count = true }, engine.limits.instruction_budget);
    }

    fn disarm(engine: *Engine) void {
        engine.lua.setHook(zlua.wrap(budgetHook), .{}, 0);
    }

    /// Turns a Lua error nobody described yet into a failure.
    fn absorbError(engine: *Engine, err: anyerror) void {
        if (engine.failure != null) return;
        const lua = engine.lua;
        if (err == error.OutOfMemory) {
            engine.failure = .{
                .kind = .memory_exceeded,
                .offset = engine.pos,
                .message = std.fmt.allocPrint(
                    engine.arena,
                    "the map needed more than {d} bytes of memory",
                    .{engine.limits.memory_bytes},
                ) catch "the map ran out of memory",
            };
            return;
        }
        const text: []const u8 = if (lua.typeOf(-1) == .string)
            (lua.toString(-1) catch "")
        else
            "the map raised an error that is not a string";
        engine.failure = .{
            .kind = .map_error,
            .offset = engine.pos,
            .message = engine.arena.dupe(u8, text) catch "the map raised an error",
        };
    }

    fn captureLoadError(engine: *Engine, err: anyerror) Allocator.Error!void {
        engine.absorbError(err);
        const failure = engine.failure.?;
        if (failure.where.len > 0) try engine.load_error.print(engine.gpa, "{s}: ", .{failure.where});
        try engine.load_error.appendSlice(engine.gpa, failure.message);
    }

    // ---- helpers for the primitives ---------------------------------------

    fn window(engine: *const Engine) Window {
        return engine.windows[engine.window_top];
    }

    /// Records the failure and unwinds the Lua stack. The first failure of a
    /// run is the one that is kept.
    fn failAt(
        engine: *Engine,
        lua: *Lua,
        kind: FailureKind,
        offset: u64,
        comptime format: []const u8,
        args: anytype,
    ) noreturn {
        if (engine.failure == null) {
            engine.failure = .{
                .kind = kind,
                .offset = offset,
                .message = std.fmt.allocPrint(engine.arena, format, args) catch "out of memory while describing the failure",
                .where = engine.callSite(lua),
            };
        }
        _ = lua.pushStringZ("parse stopped");
        lua.raiseError();
    }

    fn failHere(engine: *Engine, lua: *Lua, kind: FailureKind, comptime format: []const u8, args: anytype) noreturn {
        engine.failAt(lua, kind, engine.pos, format, args);
    }

    fn failMemory(engine: *Engine, lua: *Lua) noreturn {
        engine.failHere(lua, .memory_exceeded, "the host ran out of memory", .{});
    }

    /// "file.lua:12" for the line of the map that called into the API.
    fn callSite(engine: *Engine, lua: *Lua) []const u8 {
        lua.where(2);
        defer lua.pop(1);
        const text = lua.toString(-1) catch return "";
        const trimmed = std.mem.trimEnd(u8, text, ": ");
        return engine.arena.dupe(u8, trimmed) catch "";
    }

    /// Copies text that may come from the target into the arena, keeping
    /// only printable ASCII so it is safe to show anywhere.
    fn intern(engine: *Engine, lua: *Lua, raw: []const u8, max: usize) []const u8 {
        const kept = raw[0..@min(raw.len, max)];
        if (kept.len == 0) return "?";
        const copy = engine.arena.alloc(u8, kept.len) catch engine.failMemory(lua);
        for (copy, kept) |*out, byte| out.* = if (byte >= 0x20 and byte <= 0x7E) byte else '?';
        return copy;
    }

    fn stringArg(engine: *Engine, lua: *Lua, index: i32, comptime what: []const u8) []const u8 {
        if (lua.typeOf(index) != .string) {
            engine.failHere(lua, .invalid_argument, what ++ " must be a string, not {s}", .{lua.typeNameIndex(index)});
        }
        return lua.toString(index) catch unreachable;
    }

    fn nameArg(engine: *Engine, lua: *Lua, index: i32) []const u8 {
        return engine.intern(lua, engine.stringArg(lua, index, "a field name"), engine.limits.max_name_bytes);
    }

    fn integerArg(engine: *Engine, lua: *Lua, index: i32, comptime what: []const u8) i64 {
        if (lua.typeOf(index) == .number) {
            if (lua.toInteger(index)) |value| return value else |_| {}
        }
        engine.failHere(lua, .invalid_argument, what ++ " must be an integer", .{});
    }

    fn countArg(engine: *Engine, lua: *Lua, index: i32, comptime what: []const u8) u64 {
        const value = engine.integerArg(lua, index, what);
        if (value < 0) engine.failHere(lua, .invalid_argument, what ++ " must not be negative", .{});
        return @intCast(value);
    }

    fn primArg(engine: *Engine, lua: *Lua, index: i32) Prim {
        return Prim.fromCode(engine.integerArg(lua, index, "a type code")) orelse
            engine.failHere(lua, .invalid_argument, "unknown type code", .{});
    }

    /// The next `count` bytes; moves the cursor past them.
    fn take(engine: *Engine, lua: *Lua, count: u64, type_name: []const u8, name: []const u8) []const u8 {
        const remaining = engine.window().end - engine.pos;
        if (count > remaining) {
            engine.failHere(lua, .out_of_bounds, "{s} '{s}' needs {d} bytes but only {d} remain", .{
                type_name, name, count, remaining,
            });
        }
        const start: usize = @intCast(engine.pos);
        engine.pos += count;
        return engine.bytes[start..][0..@intCast(count)];
    }

    fn addNode(engine: *Engine, lua: *Lua, name: []const u8, kind: tree.Kind, offset: u64, length: u64) *Node {
        if (engine.node_count >= engine.limits.max_nodes) {
            engine.failAt(lua, .limit_exceeded, offset, "the map produced more than {d} fields", .{engine.limits.max_nodes});
        }
        const node = engine.arena.create(Node) catch engine.failMemory(lua);
        node.* = .{ .name = name, .kind = kind, .offset = offset, .length = length };
        engine.current.append(node);
        engine.node_count += 1;
        engine.last = node;
        return node;
    }

    fn open(engine: *Engine, lua: *Lua, name: []const u8, kind: tree.Kind) *Node {
        if (engine.depth >= engine.limits.max_depth) {
            engine.failHere(lua, .limit_exceeded, "fields are nested more than {d} levels deep", .{engine.limits.max_depth});
        }
        const node = engine.addNode(lua, name, kind, engine.pos, 0);
        engine.current = node;
        engine.depth += 1;
        return node;
    }
};

const lua_alignment = @alignOf(std.c.max_align_t);

/// The allocation function given to Lua: everything goes through the limiter.
/// The state is created here instead of with the binding's constructor, which
/// leaks its own bookkeeping when Lua cannot allocate the state.
fn luaAlloc(data: ?*anyopaque, pointer: ?*anyopaque, old_size: usize, new_size: usize) callconv(.c) ?*anyopaque {
    const limiter: *Limiter = @ptrCast(@alignCast(data.?));
    const gpa = limiter.allocator();
    if (pointer) |existing| {
        const old = @as([*]align(lua_alignment) u8, @ptrCast(@alignCast(existing)))[0..old_size];
        if (new_size == 0) {
            gpa.free(old);
            return null;
        }
        const grown = gpa.realloc(old, new_size) catch return null;
        return grown.ptr;
    }
    // Without a previous block, `old_size` is a type tag, not a size.
    if (new_size == 0) return null;
    const fresh = gpa.alignedAlloc(u8, .fromByteUnits(lua_alignment), new_size) catch return null;
    return fresh.ptr;
}

fn newState(limiter: *Limiter) ?*Lua {
    // A fixed seed keeps string hashing, and with it every run, reproducible.
    const state = zlua.c.lua_newstate(luaAlloc, limiter, 0) orelse return null;
    return @ptrCast(state);
}

fn closeState(lua: *Lua) void {
    zlua.c.lua_close(@ptrCast(lua));
}

fn self(lua: *Lua) *Engine {
    return lua.toUserdata(Engine, Lua.upvalueIndex(1)) catch unreachable;
}

fn pushValue(lua: *Lua, value: tree.Value) void {
    switch (value) {
        .none => lua.pushNil(),
        // Lua integers are 64-bit and signed: large u64 values wrap, as they
        // do in string.unpack. The tree keeps the unsigned value.
        .unsigned => |unsigned| lua.pushInteger(@bitCast(unsigned)),
        .signed => |signed| lua.pushInteger(signed),
        .float => |float| lua.pushNumber(float),
        .text => |text| _ = lua.pushString(text),
    }
}

/// Up to 16 bytes as "4D 46 4D 54", for failure messages.
fn hexPreview(buffer: *[16 * 3]u8, bytes: []const u8) []const u8 {
    const digits = "0123456789ABCDEF";
    const shown = bytes[0..@min(bytes.len, 16)];
    var length: usize = 0;
    for (shown, 0..) |byte, index| {
        if (index > 0) {
            buffer[length] = ' ';
            length += 1;
        }
        buffer[length] = digits[byte >> 4];
        buffer[length + 1] = digits[byte & 0x0F];
        length += 2;
    }
    return buffer[0..length];
}

// ---- set-up and entry points, run in protected mode -------------------------

fn setUp(lua: *Lua) i32 {
    const engine = lua.toUserdata(Engine, 1) catch unreachable;

    // Only pure libraries. io, os, package, debug, coroutine and utf8 are
    // never opened.
    lua.openBase();
    lua.openString();
    lua.openTable();
    lua.openMath();

    lua.pushLightUserdata(engine);
    lua.setField(zlua.registry_index, context_key);

    lua.loadBuffer(prelude_source, "=lente.prelude", .text) catch lua.raiseError();

    // The table of primitives handed to the prelude.
    lua.newTable();
    inline for (primitives) |primitive| {
        lua.pushLightUserdata(engine);
        lua.pushClosure(zlua.wrap(primitive.function), 1);
        lua.setField(-2, primitive.name);
    }
    lua.newTable();
    inline for (@typeInfo(Prim).@"enum".field_values) |code| {
        const prim: Prim = @enumFromInt(code);
        lua.pushInteger(code);
        lua.setField(-2, prim.name());
    }
    lua.setField(-2, "types");
    _ = lua.pushString(version);
    lua.setField(-2, "version");

    lua.call(.{ .args = 1, .results = 2 });
    engine.run_ref = lua.ref(zlua.registry_index);
    engine.env_ref = lua.ref(zlua.registry_index);

    inline for (hidden_globals) |name| {
        lua.pushNil();
        lua.setGlobal(name);
    }
    return 0;
}

fn runMap(lua: *Lua) i32 {
    const engine = lua.toUserdata(Engine, 1) catch unreachable;
    _ = lua.getIndex(zlua.registry_index, engine.run_ref);
    _ = lua.pushString(engine.pending_map);
    lua.call(.{ .args = 1 });
    return 0;
}

fn budgetHook(lua: *Lua, _: zlua.Event, _: *zlua.DebugInfo) void {
    _ = lua.getField(zlua.registry_index, context_key);
    const engine = lua.toUserdata(Engine, -1) catch unreachable;
    lua.pop(1);

    if (!engine.budget_exhausted) {
        engine.budget_exhausted = true;
        if (engine.failure == null) {
            engine.failure = .{
                .kind = .budget_exceeded,
                .offset = engine.pos,
                .message = std.fmt.allocPrint(
                    engine.arena,
                    "the map executed more than {d} instructions",
                    .{engine.limits.instruction_budget},
                ) catch "the map executed too many instructions",
            };
        }
        // From now on every single instruction raises again, so a map cannot
        // keep going by catching the error.
        lua.setHook(zlua.wrap(budgetHook), .{ .count = true }, 1);
    }
    _ = lua.pushStringZ("instruction budget exceeded");
    lua.raiseError();
}

// ---- primitives exposed to the prelude ---------------------------------------

const Primitive = struct { name: [:0]const u8, function: fn (*Lua) i32 };

const primitives = [_]Primitive{
    .{ .name = "int", .function = primInt },
    .{ .name = "peek", .function = primPeek },
    .{ .name = "bytes", .function = primBytes },
    .{ .name = "str", .function = primStr },
    .{ .name = "cstr", .function = primCstr },
    .{ .name = "magic", .function = primMagic },
    .{ .name = "array", .function = primArray },
    .{ .name = "code", .function = primCode },
    .{ .name = "open_struct", .function = primOpenStruct },
    .{ .name = "open_array", .function = primOpenArray },
    .{ .name = "open_element", .function = primOpenElement },
    .{ .name = "open_include", .function = primOpenInclude },
    .{ .name = "close", .function = primClose },
    .{ .name = "seek", .function = primSeek },
    .{ .name = "tell", .function = primTell },
    .{ .name = "size", .function = primSize },
    .{ .name = "label", .function = primLabel },
    .{ .name = "fail", .function = primFail },
    .{ .name = "protected", .function = primProtected },
    .{ .name = "register", .function = primRegister },
};

/// int(name, type_code) -> value
fn primInt(lua: *Lua) i32 {
    const engine = self(lua);
    const name = engine.nameArg(lua, 1);
    const prim = engine.primArg(lua, 2);
    const offset = engine.pos;
    const raw = engine.take(lua, prim.size(), prim.name(), name);
    const node = engine.addNode(lua, name, .number, offset, prim.size());
    node.prim = prim;
    node.value = prim.decode(raw);
    pushValue(lua, node.value);
    return 1;
}

/// peek(type_code [, offset]) -> value, without creating a field
fn primPeek(lua: *Lua) i32 {
    const engine = self(lua);
    const prim = engine.primArg(lua, 1);
    const view = engine.window();
    var at = engine.pos;
    if (!lua.isNoneOrNil(2)) {
        const relative = engine.countArg(lua, 2, "a peek offset");
        at = std.math.add(u64, view.base, relative) catch std.math.maxInt(u64);
    }
    if (at > view.end or view.end - at < prim.size()) {
        engine.failHere(lua, .out_of_bounds, "cannot peek {s} at 0x{X}: the data ends at 0x{X}", .{
            prim.name(), at -| view.base, view.end - view.base,
        });
    }
    pushValue(lua, prim.decode(engine.bytes[@intCast(at)..]));
    return 1;
}

/// bytes(name, count)
fn primBytes(lua: *Lua) i32 {
    const engine = self(lua);
    const name = engine.nameArg(lua, 1);
    const count = engine.countArg(lua, 2, "a byte count");
    const offset = engine.pos;
    _ = engine.take(lua, count, "bytes", name);
    _ = engine.addNode(lua, name, .bytes, offset, count);
    return 0;
}

/// str(name, length) -> string
fn primStr(lua: *Lua) i32 {
    const engine = self(lua);
    const name = engine.nameArg(lua, 1);
    const count = engine.countArg(lua, 2, "a string length");
    if (count > engine.limits.max_string_bytes) {
        engine.failHere(lua, .limit_exceeded, "string '{s}' is {d} bytes long; the limit is {d}", .{
            name, count, engine.limits.max_string_bytes,
        });
    }
    const offset = engine.pos;
    const raw = engine.take(lua, count, "string", name);
    const node = engine.addNode(lua, name, .string, offset, count);
    node.value = .{ .text = raw };
    _ = lua.pushString(raw);
    return 1;
}

/// cstr(name [, max_bytes]) -> string without its terminator
fn primCstr(lua: *Lua) i32 {
    const engine = self(lua);
    const name = engine.nameArg(lua, 1);
    var scan: u64 = @min(engine.window().end - engine.pos, @as(u64, engine.limits.max_string_bytes) + 1);
    if (!lua.isNoneOrNil(2)) scan = @min(scan, engine.countArg(lua, 2, "a maximum length"));

    const offset = engine.pos;
    const haystack = engine.bytes[@intCast(offset)..][0..@intCast(scan)];
    const length = std.mem.findScalar(u8, haystack, 0) orelse {
        engine.failHere(lua, .out_of_bounds, "cstring '{s}' has no terminator within {d} bytes", .{ name, scan });
    };
    engine.pos += length + 1;
    const node = engine.addNode(lua, name, .cstring, offset, length + 1);
    node.value = .{ .text = haystack[0..length] };
    _ = lua.pushString(haystack[0..length]);
    return 1;
}

/// magic(name, expected)
fn primMagic(lua: *Lua) i32 {
    const engine = self(lua);
    const name = engine.nameArg(lua, 1);
    const expected = engine.stringArg(lua, 2, "a signature");
    if (expected.len == 0) engine.failHere(lua, .invalid_argument, "a signature cannot be empty", .{});

    const offset = engine.pos;
    const remaining = engine.window().end - offset;
    const available = engine.bytes[@intCast(offset)..][0..@intCast(@min(remaining, expected.len))];
    if (!std.mem.eql(u8, available, expected)) {
        var expected_hex: [16 * 3]u8 = undefined;
        var found_hex: [16 * 3]u8 = undefined;
        engine.failHere(lua, .bad_magic, "signature '{s}' should be {s} but the data has {s}", .{
            name,
            hexPreview(&expected_hex, expected),
            if (available.len == 0) "nothing" else hexPreview(&found_hex, available),
        });
    }
    engine.pos += expected.len;
    const node = engine.addNode(lua, name, .magic, offset, expected.len);
    node.value = .{ .text = available };
    return 0;
}

/// array(name, count, type_code): one lazy field for the whole array
fn primArray(lua: *Lua) i32 {
    const engine = self(lua);
    const name = engine.nameArg(lua, 1);
    const count = engine.countArg(lua, 2, "an array count");
    const prim = engine.primArg(lua, 3);
    const total = std.math.mul(u64, count, prim.size()) catch std.math.maxInt(u64);
    const offset = engine.pos;
    _ = engine.take(lua, total, "array", name);
    const node = engine.addNode(lua, name, .primitive_array, offset, total);
    node.prim = prim;
    node.count = count;
    return 0;
}

/// code(name, length, arch [, address])
fn primCode(lua: *Lua) i32 {
    const engine = self(lua);
    const name = engine.nameArg(lua, 1);
    const count = engine.countArg(lua, 2, "a code length");
    const requested = engine.stringArg(lua, 3, "an architecture");
    const arch: []const u8 = for (architectures) |known| {
        if (std.mem.eql(u8, known, requested)) break known;
    } else engine.failHere(lua, .invalid_argument, "unknown architecture; use x86_64 or aarch64", .{});
    const address: u64 = if (lua.isNoneOrNil(4)) 0 else @bitCast(engine.integerArg(lua, 4, "a code address"));

    const offset = engine.pos;
    _ = engine.take(lua, count, "code", name);
    const node = engine.addNode(lua, name, .code, offset, count);
    node.detail = arch;
    node.address = address;
    return 0;
}

fn primOpenStruct(lua: *Lua) i32 {
    const engine = self(lua);
    _ = engine.open(lua, engine.nameArg(lua, 1), .structure);
    return 0;
}

fn primOpenArray(lua: *Lua) i32 {
    const engine = self(lua);
    _ = engine.open(lua, engine.nameArg(lua, 1), .array);
    return 0;
}

/// open_element(index): the fields of one array element
fn primOpenElement(lua: *Lua) i32 {
    const engine = self(lua);
    const index = engine.countArg(lua, 1, "an element index");
    const name = std.fmt.allocPrint(engine.arena, "[{d}]", .{index}) catch engine.failMemory(lua);
    _ = engine.open(lua, name, .element);
    return 0;
}

/// open_include(name, map_name [, length])
fn primOpenInclude(lua: *Lua) i32 {
    const engine = self(lua);
    const name = engine.nameArg(lua, 1);
    const map_name = engine.intern(lua, engine.stringArg(lua, 2, "a map name"), engine.limits.max_name_bytes);
    const outer = engine.window();
    const remaining = outer.end - engine.pos;

    var inner: Window = .{ .base = engine.pos, .end = outer.end, .resume_at = null };
    if (!lua.isNoneOrNil(3)) {
        const length = engine.countArg(lua, 3, "an include length");
        if (length > remaining) {
            engine.failHere(lua, .out_of_bounds, "include '{s}' needs {d} bytes but only {d} remain", .{
                name, length, remaining,
            });
        }
        inner.end = engine.pos + length;
        inner.resume_at = inner.end;
    }
    const node = engine.open(lua, name, .include);
    node.detail = map_name;
    // `open` has checked the depth, and there is one window slot per level.
    engine.window_top += 1;
    engine.windows[engine.window_top] = inner;
    return 0;
}

fn primClose(lua: *Lua) i32 {
    const engine = self(lua);
    const node = engine.current;
    const parent = node.parent orelse engine.failHere(lua, .invalid_argument, "there is nothing to close", .{});
    if (node.kind == .include) {
        if (engine.window().resume_at) |position| engine.pos = position;
        engine.window_top -= 1;
    }
    node.length = if (engine.pos > node.offset) engine.pos - node.offset else 0;
    engine.current = parent;
    engine.depth -= 1;
    engine.last = node;
    return 0;
}

/// seek(offset): offsets are relative to the start of the current window
fn primSeek(lua: *Lua) i32 {
    const engine = self(lua);
    const view = engine.window();
    const relative = engine.countArg(lua, 1, "an offset");
    const absolute = std.math.add(u64, view.base, relative) catch std.math.maxInt(u64);
    if (absolute > view.end) {
        engine.failHere(lua, .out_of_bounds, "cannot seek to 0x{X}: the data ends at 0x{X}", .{
            relative, view.end - view.base,
        });
    }
    engine.pos = absolute;
    return 0;
}

fn primTell(lua: *Lua) i32 {
    const engine = self(lua);
    lua.pushInteger(@intCast(engine.pos - engine.window().base));
    return 1;
}

fn primSize(lua: *Lua) i32 {
    const engine = self(lua);
    const view = engine.window();
    lua.pushInteger(@intCast(view.end - view.base));
    return 1;
}

/// label(text): describes the field that was read last
fn primLabel(lua: *Lua) i32 {
    const engine = self(lua);
    const text = engine.stringArg(lua, 1, "a label");
    if (engine.last) |node| node.label = engine.intern(lua, text, engine.limits.max_label_bytes);
    return 0;
}

fn primFail(lua: *Lua) i32 {
    const engine = self(lua);
    engine.failHere(lua, .map_error, "{s}", .{engine.stringArg(lua, 1, "a failure message")});
}

fn primProtected(lua: *Lua) i32 {
    const engine = self(lua);
    engine.failHere(lua, .protected, "{s}", .{engine.stringArg(lua, 1, "a reason")});
}

/// register(name, version, description): called by lente.map
fn primRegister(lua: *Lua) i32 {
    const engine = self(lua);
    const gpa = engine.gpa;
    if (engine.map_list.items.len >= engine.limits.max_maps) {
        engine.failHere(lua, .limit_exceeded, "more than {d} maps are loaded", .{engine.limits.max_maps});
    }
    const name = gpa.dupe(u8, engine.stringArg(lua, 1, "a map name")) catch engine.failMemory(lua);
    const map_version = gpa.dupe(u8, engine.stringArg(lua, 2, "a map version")) catch {
        gpa.free(name);
        engine.failMemory(lua);
    };
    const description = gpa.dupe(u8, engine.stringArg(lua, 3, "a map description")) catch {
        gpa.free(name);
        gpa.free(map_version);
        engine.failMemory(lua);
    };
    engine.map_list.append(gpa, .{ .name = name, .version = map_version, .description = description }) catch {
        gpa.free(name);
        gpa.free(map_version);
        gpa.free(description);
        engine.failMemory(lua);
    };
    return 0;
}

test {
    _ = @import("tests.zig");
    std.testing.refAllDecls(@This());
}
