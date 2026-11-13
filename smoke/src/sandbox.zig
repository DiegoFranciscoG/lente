//! A restricted Lua state: only pure libraries are opened and every way of
//! loading code or reaching the host is removed before a script runs.

const std = @import("std");
const Io = std.Io;
const zlua = @import("zlua");

const Lua = zlua.Lua;

const Limits = struct {
    instruction_budget: i32,
    max_script_bytes: usize,
};
const limits: Limits = @import("limits.zon");

/// Globals a format map must never see. `io`, `os`, `package` and `debug` are
/// never opened; the rest are removed from the base library.
const forbidden_globals = [_][:0]const u8{
    "io",      "os",     "package",  "debug",
    "require", "dofile", "loadfile", "load",
    "print",   "warn",   "collectgarbage",
};

fn newRestrictedState(gpa: std.mem.Allocator) !*Lua {
    const lua = try Lua.init(gpa);
    errdefer lua.deinit();

    lua.openBase();
    lua.openString();
    lua.openTable();
    lua.openMath();
    lua.openUtf8();

    for (forbidden_globals) |name| {
        lua.pushNil();
        lua.setGlobal(name);
    }

    // string.dump produces bytecode; nothing in a map needs it.
    _ = lua.getGlobal("string");
    lua.pushNil();
    lua.setField(-2, "dump");
    lua.pop(1);

    return lua;
}

fn abortOnBudget(state: ?*zlua.LuaState, _: ?*zlua.c.lua_Debug) callconv(.c) void {
    const lua: *Lua = @ptrCast(state.?);
    lua.raiseErrorStr("instruction budget exceeded", .{});
}

/// Loads `source` as text, never as bytecode, and runs it under the
/// instruction budget.
fn runChunk(lua: *Lua, source: []const u8, name: [:0]const u8, results: i32) !void {
    try lua.loadBuffer(source, name, .text);
    lua.setHook(abortOnBudget, .{ .count = true }, limits.instruction_budget);
    try lua.protectedCall(.{ .results = results });
}

fn errorMessage(lua: *Lua) []const u8 {
    return lua.toString(-1) catch "(error object is not a string)";
}

pub fn printVersion(gpa: std.mem.Allocator, out: *Io.Writer) !void {
    const lua = try newRestrictedState(gpa);
    defer lua.deinit();
    _ = lua.getGlobal("_VERSION");
    try out.print("lua      {s} (release {d}.{d}.{d})\n", .{
        try lua.toString(-1),
        zlua.c.LUA_VERSION_MAJOR_N,
        zlua.c.LUA_VERSION_MINOR_N,
        zlua.c.LUA_VERSION_RELEASE_N,
    });
    lua.pop(1);
}

pub fn run(
    gpa: std.mem.Allocator,
    io: Io,
    out: *Io.Writer,
    check_path: []const u8,
    runaway_path: []const u8,
) !void {
    const cwd = Io.Dir.cwd();
    const check_source = try cwd.readFileAlloc(io, check_path, gpa, .limited(limits.max_script_bytes));
    defer gpa.free(check_source);
    const runaway_source = try cwd.readFileAlloc(io, runaway_path, gpa, .limited(limits.max_script_bytes));
    defer gpa.free(runaway_source);

    const lua = try newRestrictedState(gpa);
    defer lua.deinit();

    // 1. Seen from the host: none of the forbidden globals exists.
    for (forbidden_globals) |name| {
        const kind = lua.getGlobal(name);
        lua.pop(1);
        if (kind != .nil) {
            try out.print("FAIL global '{s}' is reachable ({s})\n", .{ name, @tagName(kind) });
            return error.SandboxLeak;
        }
    }
    try out.print("ok   forbidden globals are absent ({d} checked)\n", .{forbidden_globals.len});

    // 2. Seen from inside: a script cannot reach them either, and still computes.
    const input = "LENTE";
    _ = lua.pushString(input);
    lua.setGlobal("input");
    runChunk(lua, check_source, "=sandbox_check", 2) catch |err| {
        try out.print("FAIL sandbox_check: {s}\n", .{errorMessage(lua)});
        return err;
    };
    const sum = try lua.toInteger(-2);
    const reachable = try lua.toInteger(-1);
    lua.pop(2);

    var expected_sum: zlua.Integer = 0;
    for (input) |byte| expected_sum += byte;
    if (sum != expected_sum or reachable != 0) {
        try out.print(
            "FAIL script returned sum={d} (expected {d}), reachable={d} (expected 0)\n",
            .{ sum, expected_sum, reachable },
        );
        return error.WrongScriptResult;
    }
    try out.print("ok   script ran: sum={d}, forbidden capabilities reachable={d}\n", .{ sum, reachable });

    // 3. A script that never ends is aborted by the instruction budget.
    if (runChunk(lua, runaway_source, "=runaway", 0)) |_| {
        try out.print("FAIL runaway script ran to completion\n", .{});
        return error.RunawayNotStopped;
    } else |err| switch (err) {
        error.LuaRuntime => {
            try out.print("ok   runaway script aborted: {s}\n", .{errorMessage(lua)});
            lua.pop(1);
        },
        else => return err,
    }
}
