//! The `lente` command line: parses the arguments, runs one command and maps
//! its outcome to an exit code.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const core = @import("lente_core");
const lente = @import("lente_engine");

const db = @import("lente_db");
const disasm = @import("lente_disasm");

pub const args = @import("args.zig");
pub const messages = @import("messages.zig");
const analysis = @import("analysis.zig");
const mapping = @import("mapping.zig");
const disassembly = @import("disassembly.zig");
const project = @import("project.zig");
const workshop = @import("workshop.zig");
const lab = @import("lab.zig");

pub const Exit = enum(u8) {
    ok = 0,
    /// Wrong usage, or a file that could not be read.
    failed = 1,
    /// A map could not describe the whole target.
    partial = 2,
    /// The analysis stopped because the target is encrypted or protected.
    protected = 3,
};

/// A command prints its own message before returning one of these.
pub const CommandError = error{ Failed, Partial, Protected } || Allocator.Error || Io.Writer.Error;

pub const Context = struct {
    gpa: Allocator,
    arena: Allocator,
    io: Io,
    out: *Io.Writer,
    err: *Io.Writer,
    msg: *const messages.Messages,
    language: messages.Language,
    environ: *std.process.Environ.Map,

    /// Writes a message to stderr.
    pub fn say(ctx: *Context, template: []const u8, values: []const []const u8) void {
        messages.print(ctx.err, template, values) catch {};
    }

    /// Writes a message to stderr and gives back the error to return.
    pub fn fail(ctx: *Context, template: []const u8, values: []const []const u8) CommandError {
        ctx.say(template, values);
        return error.Failed;
    }

    pub fn fmt(ctx: *Context, comptime format: []const u8, values: anytype) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(ctx.arena, format, values);
    }

    pub fn parse(ctx: *Context, argv: []const []const u8, options: []const args.Option) CommandError!args.Parsed {
        var problem: args.Problem = .none;
        return args.parse(ctx.arena, argv, options, &problem) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.Invalid => switch (problem) {
                .unknown_option => |name| ctx.fail(ctx.msg.unknown_option, &.{name}),
                .missing_value => |name| ctx.fail(ctx.msg.missing_value, &.{name}),
                .none => unreachable,
            },
        };
    }

    /// Checks the positionals against their names; the last `optional` ones
    /// may be left out.
    pub fn expect(ctx: *Context, parsed: args.Parsed, names: []const []const u8, optional: usize) CommandError!void {
        const given = parsed.positionals.len;
        if (given < names.len - optional) return ctx.fail(ctx.msg.missing_argument, &.{names[given]});
        if (given > names.len) return ctx.fail(ctx.msg.too_many_arguments, &.{parsed.positionals[names.len]});
    }

    /// The words of the field summaries, in the language of the user.
    pub fn words(ctx: *const Context) lente.render.Words {
        return .{
            .fields = ctx.msg.value_fields,
            .items = ctx.msg.value_items,
            .map = ctx.msg.label_map,
            .at = ctx.msg.value_at,
        };
    }

    pub fn number(ctx: *Context, text: []const u8) CommandError!u64 {
        return args.parseNumber(text) orelse ctx.fail(ctx.msg.invalid_number, &.{text});
    }

    pub fn numberOption(ctx: *Context, parsed: args.Parsed, name: []const u8, default: u64) CommandError!u64 {
        return ctx.number(parsed.get(name) orelse return default);
    }

    pub fn openTarget(ctx: *Context, path: []const u8) CommandError!core.Target {
        return core.Target.open(ctx.io, Io.Dir.cwd(), path) catch |err| {
            return ctx.fail(ctx.msg.cannot_open, &.{ path, @errorName(err) });
        };
    }

    /// Stops the command when the content of the target must not be
    /// analysed: LENTE identifies protected files, it does not open them.
    pub fn gate(ctx: *Context, bytes: []const u8, declared: core.protection.State) CommandError!void {
        const stop = core.protection.check(bytes, declared) orelse return;
        const reason = if (stop.declared) ctx.msg.protected_declared else stop.reason;
        ctx.say(ctx.msg.protected_stop, &.{ @tagName(stop.state), reason });
        return error.Protected;
    }

    /// The gate for a command that reads content: it honours both the
    /// signatures and what the project declares about the file. Returns the
    /// project record of the file, if it has one.
    pub fn guard(ctx: *Context, bytes: []const u8) CommandError!?project.Record {
        const record = try project.lookup(ctx, bytes);
        try ctx.gate(bytes, if (record) |known| known.protection else .none);
        return record;
    }
};

const Command = struct {
    name: []const u8,
    run: *const fn (*Context, []const []const u8) CommandError!void,
};

const commands = [_]Command{
    .{ .name = "info", .run = analysis.info },
    .{ .name = "hex", .run = analysis.hex },
    .{ .name = "entropy", .run = analysis.entropy },
    .{ .name = "strings", .run = analysis.strings },
    .{ .name = "find", .run = analysis.find },
    .{ .name = "map", .run = mapping.map },
    .{ .name = "maps", .run = mapping.maps },
    .{ .name = "disasm", .run = disassembly.command },
    .{ .name = "open", .run = workshop.command },
    .{ .name = "lab", .run = lab.command },
    .{ .name = "scan", .run = project.scan },
    .{ .name = "init", .run = project.init },
    .{ .name = "add", .run = project.add },
    .{ .name = "targets", .run = project.targets },
    .{ .name = "note", .run = project.note },
    .{ .name = "notes", .run = project.notes },
    .{ .name = "version", .run = version },
    .{ .name = "help", .run = help },
};

fn help(ctx: *Context, _: []const []const u8) CommandError!void {
    try messages.print(ctx.out, ctx.msg.help, &.{lente.version});
}

fn version(ctx: *Context, _: []const []const u8) CommandError!void {
    const capstone = disasm.version();
    try ctx.out.print("lente {s}\nzig {s}\ncapstone {d}.{d}.{d}\nsqlite {s}\n", .{
        lente.version,           builtin.zig_version_string,
        capstone.major,          capstone.minor,
        capstone.patch,          db.sqliteVersion(),
    });
}

pub fn dispatch(ctx: *Context, argv: []const []const u8) Exit {
    if (argv.len == 0) {
        ctx.say(ctx.msg.help, &.{lente.version});
        return .failed;
    }
    const name = if (std.mem.eql(u8, argv[0], "--help") or std.mem.eql(u8, argv[0], "-h")) "help" else argv[0];
    for (commands) |command| {
        if (!std.mem.eql(u8, command.name, name)) continue;
        command.run(ctx, argv[1..]) catch |err| return switch (err) {
            error.Failed => .failed,
            error.Partial => .partial,
            error.Protected => .protected,
            error.OutOfMemory => blk: {
                ctx.err.writeAll("lente: out of memory\n") catch {};
                break :blk .failed;
            },
            // The reader of our output went away (for example `| head`).
            error.WriteFailed => .failed,
        };
        return .ok;
    }
    ctx.say(ctx.msg.unknown_command, &.{name});
    return .failed;
}

pub fn run(init: std.process.Init) u8 {
    const arena = init.arena.allocator();
    var out_buffer: [16 * 1024]u8 = undefined;
    var err_buffer: [2048]u8 = undefined;
    var out_writer: Io.File.Writer = .init(.stdout(), init.io, &out_buffer);
    var err_writer: Io.File.Writer = .init(.stderr(), init.io, &err_buffer);

    const environ = init.environ_map;
    const language = messages.detect(environ.get("LENTE_LANG"), environ.get("LC_ALL") orelse environ.get("LANG"));
    var ctx: Context = .{
        .gpa = init.gpa,
        .arena = arena,
        .io = init.io,
        .out = &out_writer.interface,
        .err = &err_writer.interface,
        .msg = messages.get(language),
        .language = language,
        .environ = environ,
    };

    const raw = init.minimal.args.toSlice(arena) catch return @intFromEnum(Exit.failed);
    const argv = arena.alloc([]const u8, raw.len) catch return @intFromEnum(Exit.failed);
    for (argv, raw) |*plain, item| plain.* = item;

    const exit = dispatch(&ctx, argv[@min(1, argv.len)..]);
    out_writer.interface.flush() catch {};
    err_writer.interface.flush() catch {};
    return @intFromEnum(exit);
}

test {
    _ = args;
    _ = messages;
    _ = disassembly;
    _ = project;
    _ = workshop;
    _ = lab;
}
