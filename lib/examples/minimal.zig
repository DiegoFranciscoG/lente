//! The same as minimal.c, for a Zig program: the engine as a module.
//!
//!   minimal-zig <map.lua> <map-name> <data-file>

const std = @import("std");
const lente = @import("lente_engine");

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 4) {
        std.debug.print("usage: {s} <map.lua> <map-name> <data-file>\n", .{args[0]});
        return 1;
    }

    // The engine never opens a file: reading them is the host's job.
    const cwd = std.Io.Dir.cwd();
    const source = try cwd.readFileAlloc(io, args[1], arena, .limited(lente.default_limits.max_map_source_bytes));
    const data = try cwd.readFileAlloc(io, args[3], arena, .unlimited);

    const engine = try lente.Engine.init(init.gpa, lente.default_limits);
    defer engine.deinit();
    _ = engine.loadMap(args[1], source) catch {
        std.debug.print("the map did not load: {s}\n", .{engine.loadError()});
        return 1;
    };

    const result = try engine.parse(arena, args[2], data);

    var buffer: [4096]u8 = undefined;
    var stdout: std.Io.File.Writer = .init(.stdout(), io, &buffer);
    try lente.json.write(&stdout.interface, result, data, .{});
    try stdout.interface.flush();

    return switch (result.status) {
        .ok => 0,
        .partial, .failed => 2,
        .protected => 3,
    };
}
