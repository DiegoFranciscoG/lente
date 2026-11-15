//! `lente open`: the interactive workshop.
//!
//! With --render it draws a single frame without a terminal, as text or as
//! an SVG picture, after an optional scripted sequence of keys. That is how
//! the workshop is tested end to end and how its pictures are made.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const core = @import("lente_core");
const lente = @import("lente_engine");
const disasm = @import("lente_disasm");
const tui = @import("lente_tui");
const cli = @import("root.zig");
const mapping = @import("mapping.zig");
const project = @import("project.zig");
const disassembly = @import("disassembly.zig");
const args = cli.args;
const Context = cli.Context;
const CommandError = cli.CommandError;
const Node = lente.tree.Node;

/// Keeps the annotations made in the workshop in the project.
const NoteStore = struct {
    ctx: *Context,
    target_id: i64,

    fn store(context: *anyopaque, node: *const Node, text: []const u8) bool {
        const self: *NoteStore = @ptrCast(@alignCast(context));
        var database = (project.open(self.ctx) catch return false) orelse return false;
        defer database.close();
        // A field without bytes of its own is annotated at its first byte.
        project.addNote(self.ctx, &database, self.target_id, node.offset, @max(node.length, 1), node.name, text) catch return false;
        return true;
    }
};

/// Turns a code field into the lines the workshop shows.
const CodeLister = struct {
    bytes: []const u8,

    fn list(context: *anyopaque, arena: Allocator, node: *const Node, max_lines: usize) Allocator.Error![]const []const u8 {
        const self: *CodeLister = @ptrCast(@alignCast(context));
        const arch = disasm.Arch.parse(node.detail orelse "") orelse return &.{};
        if (node.offset > self.bytes.len or self.bytes.len - node.offset < node.length) return &.{};
        const code = self.bytes[@intCast(node.offset)..][0..@intCast(node.length)];

        var out: Io.Writer.Allocating = .init(arena);
        _ = disasm.write(&out.writer, arch, code, node.address, .{ .limit = max_lines, .bytes_shown = 6 }) catch |err| switch (err) {
            error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
            error.DisassemblerUnavailable => return &.{},
        };
        var lines: std.ArrayList([]const u8) = .empty;
        var it = std.mem.tokenizeScalar(u8, out.written(), '\n');
        while (it.next()) |line| try lines.append(arena, line);
        return lines.toOwnedSlice(arena);
    }
};

fn texts(ctx: *Context) tui.view.Texts {
    const msg = ctx.msg;
    return .{
        .structure = msg.tui_structure,
        .hex = msg.tui_hex,
        .code = msg.tui_code,
        .field = msg.tui_field,
        .entropy = msg.tui_entropy,
        .keys = msg.tui_keys,
        .help = msg.tui_help,
        .note_prompt = msg.tui_note_prompt,
        .goto_prompt = msg.tui_goto_prompt,
        .note_saved = msg.tui_note_saved,
        .note_needs_project = msg.tui_note_needs_project,
        .bad_offset = msg.tui_bad_offset,
        .code_needs_origin = msg.tui_code_needs_origin,
        .not_code = msg.tui_not_code,
        .no_map = msg.tui_no_map,
        .too_small = msg.tui_too_small,
        .bytes = msg.value_bytes,
        .map = msg.label_map,
        .words = ctx.words(),
    };
}

/// Whether the locale says the terminal understands UTF-8.
fn speaksUtf8(ctx: *Context) bool {
    const locale = ctx.environ.get("LC_ALL") orelse ctx.environ.get("LC_CTYPE") orelse ctx.environ.get("LANG") orelse return false;
    var buffer: [64]u8 = undefined;
    const lower = std.ascii.lowerString(&buffer, locale[0..@min(locale.len, buffer.len)]);
    return std.mem.find(u8, lower, "utf-8") != null or std.mem.find(u8, lower, "utf8") != null;
}

/// "100x30" as columns and rows.
fn parseSize(text: []const u8) ?struct { u16, u16 } {
    const cross = std.mem.findScalar(u8, text, 'x') orelse return null;
    const width = std.fmt.parseInt(u16, text[0..cross], 10) catch return null;
    const height = std.fmt.parseInt(u16, text[cross + 1 ..], 10) catch return null;
    if (width == 0 or height == 0 or width > 400 or height > 200) return null;
    return .{ width, height };
}

pub fn command(ctx: *Context, argv: []const []const u8) CommandError!void {
    const parsed = try ctx.parse(argv, &(mapping.map_options ++ [_]args.Option{
        .{ .name = "--origin" },
        .{ .name = "--render" },
        .{ .name = "--keys" },
        .{ .name = "--svg", .kind = .flag },
    }));
    try ctx.expect(parsed, &.{"<file>"}, 0);
    const path = parsed.positionals[0];

    var target = try ctx.openTarget(path);
    defer target.close(ctx.io);
    const bytes = target.bytes;
    const record = try ctx.guard(bytes);

    if (parsed.get("--origin")) |origin| {
        if (!disassembly.isCodeOrigin(origin)) {
            return ctx.fail(ctx.msg.invalid_choice, &.{ origin, "--origin", "own, free_software, authorized" });
        }
    }
    const origin: ?[]const u8 = parsed.get("--origin") orelse if (record) |known| known.origin else null;

    // A map is applied when one is asked for or the signature points to one;
    // otherwise the workshop shows the bytes alone.
    var loaded = try mapping.createEngine(ctx, parsed.get("--maps"));
    defer loaded.deinit();
    const signature = core.magic.detect(bytes);
    var result: ?lente.Result = null;
    if (parsed.get("--map") != null or (signature != null and signature.?.map != null)) {
        const map_name = try mapping.selectMap(ctx, &loaded, parsed.get("--map"), bytes);
        const parsed_result = try loaded.engine.parse(ctx.arena, map_name, bytes);
        if (parsed_result.status == .protected) return mapping.reportFailure(ctx, parsed_result);
        if (record) |known| try mapping.recordRun(ctx, known, &loaded, parsed_result);
        result = parsed_result;
    }

    // Annotations the project already has for this file.
    var notes: std.ArrayList(tui.view.Note) = .empty;
    if (record) |known| {
        if (try project.open(ctx)) |opened| {
            var database = opened;
            defer database.close();
            const stored = database.listAnnotations(ctx.arena, known.id) catch &.{};
            for (stored) |annotation| {
                const text = if (annotation.comment.len > 0)
                    try ctx.fmt("{s}: {s}", .{ annotation.label, annotation.comment })
                else
                    annotation.label;
                try notes.append(ctx.arena, .{ .offset = annotation.byte_offset, .length = annotation.byte_length, .text = text });
            }
        }
    }

    const all_texts = texts(ctx);
    var note_store: NoteStore = .{ .ctx = ctx, .target_id = if (record) |known| known.id else 0 };
    var lister: CodeLister = .{ .bytes = bytes };
    var workshop: tui.Workshop = try .init(.{
        .gpa = ctx.gpa,
        .bytes = bytes,
        .root = if (result) |found| found.root else null,
        .info = .{
            .path = path,
            .type_name = if (signature) |found| found.name else ctx.msg.value_unknown,
            .map_name = if (result) |found| found.map.name else null,
            .failure = if (result) |found| (if (found.failure) |failure| failure.message else null) else null,
            .texts = &all_texts,
            .glyphs = if (speaksUtf8(ctx)) &tui.view.unicode_glyphs else &tui.view.ascii_glyphs,
        },
        .notes = notes.items,
        .code_allowed = if (origin) |declared| disassembly.isCodeOrigin(declared) else false,
        .annotator = if (record != null) .{ .context = &note_store, .store = NoteStore.store } else null,
        .lister = .{ .context = &lister, .list = CodeLister.list },
    });
    defer workshop.deinit();

    const palette = tui.theme.byName(ctx.environ.get("LENTE_THEME"));

    if (parsed.get("--render")) |size_text| {
        const width, const height = parseSize(size_text) orelse return ctx.fail(ctx.msg.invalid_size, &.{size_text});
        // A first draw fixes the layout, so that paging keys know the size.
        _ = try workshop.draw(width, height);
        if (parsed.get("--keys")) |script| _ = try workshop.play(script);
        const frame = try workshop.draw(width, height);
        if (parsed.has("--svg")) {
            try tui.svg.write(ctx.out, frame, palette, path);
        } else {
            try ctx.out.writeAll(try frame.toText(ctx.arena));
        }
        return;
    }

    if (!(Io.File.stdout().isTty(ctx.io) catch false)) return ctx.fail(ctx.msg.needs_terminal, &.{});
    const no_color = if (ctx.environ.get("NO_COLOR")) |value| value.len > 0 else false;
    workshop.run(ctx.io, ctx.environ, palette, no_color) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return ctx.fail(ctx.msg.cannot_open, &.{ "terminal", @errorName(err) }),
    };
}

test "sizes are columns x rows" {
    try std.testing.expectEqual(@as(u16, 100), parseSize("100x30").?[0]);
    try std.testing.expectEqual(@as(u16, 30), parseSize("100x30").?[1]);
    try std.testing.expect(parseSize("100") == null);
    try std.testing.expect(parseSize("0x30") == null);
    try std.testing.expect(parseSize("100x") == null);
    try std.testing.expect(parseSize("axb") == null);
    try std.testing.expect(parseSize("9999x30") == null);
}
