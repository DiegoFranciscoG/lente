//! Tests of the workshop without a terminal: keys go into the model, and the
//! frame it draws is compared as text.

const std = @import("std");
const testing = std.testing;
const lente = @import("lente_engine");
const tui = @import("root.zig");
const Model = tui.model.Model;
const Key = tui.Key;

const demo_map =
    \\lente.map("demo", function(d)
    \\  d:magic("DM")
    \\  d:struct("header", function(d)
    \\    d:enum("kind", "u8", { [2] = "TWO" })
    \\    d:u16le("count")
    \\  end)
    \\  d:array("items", d.header.count, function(d)
    \\    d:u8("id")
    \\    d:cstring("name")
    \\  end)
    \\  d:code("fn", 2, "x86_64", 4096)
    \\  d:bytes("tail", 4)
    \\end)
;
// magic 0-1, kind 2, count 3-4, items[0] 5-8, items[1] 9-11, fn 12-13, tail 14-17
const demo_bytes = "DM" ++ "\x02" ++ "\x02\x00" ++ "\x01ab\x00" ++ "\x02c\x00" ++ "\x90\xc3" ++ "\x00\xff\x41\x7f";

const texts: tui.view.Texts = .{
    .structure = "STRUCTURE",
    .hex = "HEX",
    .code = "CODE",
    .field = "field",
    .entropy = "entropy",
    .keys = "q quit",
    .help = "the long help",
    .note_prompt = "annotation: ",
    .goto_prompt = "go to: ",
    .note_saved = "annotation saved",
    .note_needs_project = "register the file first",
    .bad_offset = "that offset is not in the file",
    .code_needs_origin = "declare the origin first",
    .not_code = "this field is not code",
    .no_map = "no map",
    .too_small = "terminal too small",
    .bytes = "bytes",
    .map = "map",
};

const Demo = struct {
    engine: *lente.Engine,
    arena: std.heap.ArenaAllocator,
    root: *const lente.tree.Node,

    fn init() !Demo {
        const engine = try lente.Engine.init(testing.allocator, lente.default_limits);
        errdefer engine.deinit();
        _ = try engine.loadMap("demo.lua", demo_map);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer arena.deinit();
        const result = try engine.parse(arena.allocator(), "demo", demo_bytes);
        try testing.expectEqual(lente.Status.ok, result.status);
        return .{ .engine = engine, .arena = arena, .root = result.root };
    }

    fn deinit(demo: *Demo) void {
        demo.arena.deinit();
        demo.engine.deinit();
    }

    fn info(_: *const Demo) tui.view.Info {
        return .{ .path = "demo.bin", .type_name = "demo", .map_name = "demo", .texts = &texts, .glyphs = &tui.view.unicode_glyphs };
    }
};

fn press(state: *Model, keys: []const Key) !void {
    for (keys) |key| _ = try state.handleKey(key);
}

fn char(value: u21) Key {
    return .{ .char = value };
}

fn expectSelected(state: *const Model, name: []const u8) !void {
    try testing.expectEqualStrings(name, state.selectedNode().?.name);
}

test "the tree opens and closes as the analyst moves through it" {
    var demo = try Demo.init();
    defer demo.deinit();
    var state = try Model.init(testing.allocator, demo_bytes, demo.root, false);
    defer state.deinit();
    state.setLayout(10, 10, 16);

    // The root starts open: itself and its five fields.
    try testing.expectEqual(@as(usize, 6), state.rows.items.len);
    try expectSelected(&state, "demo");

    try press(&state, &.{ .down, .down });
    try expectSelected(&state, "header");
    try press(&state, &.{.right});
    try testing.expectEqual(@as(usize, 8), state.rows.items.len);
    // Right again on an open field steps into it.
    try press(&state, &.{.right});
    try expectSelected(&state, "kind");
    // Left on a field goes to its parent; left on an open parent closes it.
    try press(&state, &.{.left});
    try expectSelected(&state, "header");
    try press(&state, &.{.left});
    try testing.expectEqual(@as(usize, 6), state.rows.items.len);

    // Enter and space toggle; the vi keys move too.
    try press(&state, &.{ .enter, char('j'), char('j'), char('k') });
    try expectSelected(&state, "kind");
    try press(&state, &.{ char('h'), char(' ') });
    try testing.expectEqual(@as(usize, 6), state.rows.items.len);

    try press(&state, &.{.end});
    try expectSelected(&state, "tail");
    try press(&state, &.{ .down, .page_down });
    try expectSelected(&state, "tail");
    try press(&state, &.{.home});
    try expectSelected(&state, "demo");
    try press(&state, &.{ .up, .page_up });
    try expectSelected(&state, "demo");
    // Leaves have nothing to open.
    try press(&state, &.{ .down, .right, .enter });
    try expectSelected(&state, "magic");
    // The root closes like any other field, leaving a single line.
    try press(&state, &.{ .home, .left });
    try testing.expectEqual(@as(usize, 1), state.rows.items.len);
    try press(&state, &.{ .down, .right });
    try testing.expectEqual(@as(usize, 6), state.rows.items.len);
}

test "going to an offset selects the most specific field that covers it" {
    var demo = try Demo.init();
    defer demo.deinit();
    var state = try Model.init(testing.allocator, demo_bytes, demo.root, false);
    defer state.deinit();
    state.setLayout(10, 10, 16);

    try state.goTo(10);
    try expectSelected(&state, "name");
    var buffer: [64]u8 = undefined;
    var path: std.Io.Writer = .fixed(&buffer);
    try tui.model.writePath(&path, state.selectedNode().?);
    try testing.expectEqualStrings("demo.items[1].name", path.buffered());

    try state.goTo(2);
    try expectSelected(&state, "kind");
    try state.goTo(999);
    try testing.expectEqual(tui.model.Notice.bad_offset, state.notice);
    try expectSelected(&state, "kind");

    // The same through the prompt, in hexadecimal.
    try press(&state, &.{ char('g'), char('0'), char('x'), char('C'), .enter });
    try expectSelected(&state, "fn");
    try testing.expectEqual(@as(?tui.model.Prompt, null), state.prompt);
    try press(&state, &.{ char('g'), char('z'), .enter });
    try testing.expectEqual(tui.model.Notice.bad_offset, state.notice);
    // Escape leaves the prompt without doing anything.
    try press(&state, &.{ char('g'), char('5'), .escape });
    try testing.expectEqual(@as(usize, 0), state.input.items.len);
    try expectSelected(&state, "fn");
}

test "the annotation prompt collects text and hands it over" {
    var demo = try Demo.init();
    defer demo.deinit();
    var state = try Model.init(testing.allocator, demo_bytes, demo.root, false);
    defer state.deinit();
    state.setLayout(10, 10, 16);

    try press(&state, &.{ .down, char('a'), char('h'), char(0xF1), char('q'), .backspace, .backspace });
    try testing.expectEqualStrings("h", state.input.items);
    // In a prompt, q is a letter, not the way out.
    try testing.expectEqual(tui.model.Prompt.note, state.prompt.?);

    try press(&state, &.{char('i')});
    const outcome = try state.handleKey(.enter);
    try testing.expectEqualStrings("hi", outcome.note);
    state.noteStored(true);
    try testing.expectEqual(tui.model.Notice.note_saved, state.notice);
    try testing.expectEqual(@as(usize, 0), state.input.items.len);

    // An empty annotation is not stored.
    try press(&state, &.{char('a')});
    try testing.expectEqual(tui.model.Outcome.none, try state.handleKey(.enter));
    state.noteStored(false);
    try testing.expectEqual(tui.model.Notice.note_needs_project, state.notice);
}

test "leaving: q at the top level, Ctrl-C anywhere" {
    var demo = try Demo.init();
    defer demo.deinit();
    var state = try Model.init(testing.allocator, demo_bytes, demo.root, false);
    defer state.deinit();

    try testing.expectEqual(tui.model.Outcome.quit, try state.handleKey(char('q')));
    try press(&state, &.{char('g')});
    try testing.expectEqual(tui.model.Outcome.none, try state.handleKey(char('q')));
    try testing.expectEqual(tui.model.Outcome.quit, try state.handleKey(.interrupt));
}

test "code is only shown as instructions when the origin allows it" {
    var demo = try Demo.init();
    defer demo.deinit();

    var locked = try Model.init(testing.allocator, demo_bytes, demo.root, false);
    defer locked.deinit();
    try press(&locked, &.{ .down, char('d') });
    try testing.expectEqual(tui.model.Notice.not_code, locked.notice);
    try locked.goTo(12);
    try press(&locked, &.{char('d')});
    try testing.expectEqual(tui.model.Notice.code_needs_origin, locked.notice);
    try testing.expect(!locked.listing);

    var open = try Model.init(testing.allocator, demo_bytes, demo.root, true);
    defer open.deinit();
    try open.goTo(12);
    try press(&open, &.{char('d')});
    try testing.expect(open.listing);
    // Escape goes back to the bytes; so does moving to a field that is not code.
    try press(&open, &.{.escape});
    try testing.expect(!open.listing);
    try press(&open, &.{ char('d'), .down });
    try testing.expect(!open.listing);
}

test "the hex pane scrolls on its own and follows the selection" {
    var data: [4096]u8 = undefined;
    for (&data, 0..) |*byte, index| byte.* = @truncate(index);
    var state = try Model.init(testing.allocator, &data, null, false);
    defer state.deinit();
    state.setLayout(10, 10, 16);

    // Without a map there is no tree: the keys only make sense in the hex pane.
    try press(&state, &.{ .down, .enter, .left, .right, char('a'), char('d') });
    try testing.expectEqual(@as(?*const lente.tree.Node, null), state.selectedNode());
    try press(&state, &.{ .tab, .down, .down });
    try testing.expectEqual(tui.model.Focus.hex, state.focus);
    try testing.expectEqual(@as(u64, 32), state.hex_top);
    try press(&state, &.{.page_down});
    try testing.expectEqual(@as(u64, 32 + 9 * 16), state.hex_top);
    try press(&state, &.{.end});
    // The last page: 256 rows in total, 10 on screen.
    try testing.expectEqual(@as(u64, (256 - 10) * 16), state.hex_top);
    try press(&state, &.{ .home, .up });
    try testing.expectEqual(@as(u64, 0), state.hex_top);

    try state.goTo(0x800);
    try testing.expect(state.hex_top <= 0x800 and 0x800 < state.hex_top + 10 * 16);
    // A narrower pane keeps rows aligned to the new width.
    state.setLayout(10, 10, 8);
    try testing.expectEqual(@as(u64, 0), state.hex_top % 8);
    try testing.expect(state.mean_entropy > 7.9);
    try press(&state, &.{ .tab, char('?') });
    try testing.expect(state.show_help and state.focus == .tree);
}

test "the deepest field wins when several cover an offset" {
    var demo = try Demo.init();
    defer demo.deinit();
    // Offset 6 is inside items, items[0] and items[0].name.
    try testing.expectEqualStrings("name", tui.model.findAt(demo.root, 6).?.name);
    try testing.expectEqualStrings("magic", tui.model.findAt(demo.root, 0).?.name);
    try testing.expectEqual(@as(?*const lente.tree.Node, null), tui.model.findAt(demo.root, 500));
    try testing.expectEqual(@as(?u64, 255), tui.model.parseNumber("0xff"));
    try testing.expectEqual(@as(?u64, null), tui.model.parseNumber("ff"));
}

// ---------------------------------------------------------------------------
// The view
// ---------------------------------------------------------------------------

fn columns(comptime text: []const u8) usize {
    return std.unicode.utf8CountCodepoints(text) catch unreachable;
}

/// A line of the body: the left pane padded to its width, the border and,
/// if there is anything in it, the right pane.
fn body(comptime tree_width: usize, comptime border: []const u8, comptime left: []const u8, comptime right: []const u8) []const u8 {
    const padding: [tree_width - columns(left)]u8 = @splat(' ');
    return left ++ padding ++ border ++ (if (right.len > 0) " " ++ right else "");
}

/// The title bar: one text at the left, another ending one column before
/// the right edge.
fn titleBar(comptime width: usize, comptime left: []const u8, comptime right: []const u8) []const u8 {
    const padding: [width - 1 - columns(left) - columns(right)]u8 = @splat(' ');
    return left ++ padding ++ right;
}

fn frameText(workshop: *tui.Workshop, width: u16, height: u16) ![]u8 {
    const frame = try workshop.draw(width, height);
    return frame.toText(testing.allocator);
}

fn expectLine(text: []const u8, line: usize, expected: []const u8) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var index: usize = 0;
    while (lines.next()) |found| : (index += 1) {
        if (index == line) return testing.expectEqualStrings(expected, found);
    }
    return error.TestMissingLine;
}

/// Draws and checks one line of what was drawn.
fn expectDrawn(workshop: *tui.Workshop, width: u16, height: u16, line: usize, expected: []const u8) !void {
    const text = try frameText(workshop, width, height);
    defer testing.allocator.free(text);
    try expectLine(text, line, expected);
}

// At 100 columns the hex pane shows 8 bytes per line and the tree gets 51.
const wide = 51;

test "the workshop shows the structure, the bytes and the selected field" {
    var demo = try Demo.init();
    defer demo.deinit();
    var workshop: tui.Workshop = try .init(.{
        .gpa = testing.allocator,
        .bytes = demo_bytes,
        .root = demo.root,
        .info = demo.info(),
        .notes = &.{.{ .offset = 3, .length = 2, .text = "how many items follow" }},
    });
    defer workshop.deinit();

    // Draw once so the layout is known, then open the header and pick `count`.
    testing.allocator.free(try frameText(&workshop, 100, 14));
    try testing.expect(try workshop.play("<down><down><right><right><down>"));
    const text = try frameText(&workshop, 100, 14);
    defer testing.allocator.free(text);

    try expectLine(text, 0, titleBar(100, " ◎ LENTE  demo.bin · demo · 18 bytes", "map: demo"));
    try expectLine(text, 1, body(wide, "│", " [STRUCTURE]", "HEX"));
    // The selected field, bytes 3 and 4, is between brackets in the hex pane.
    try expectLine(text, 2, body(wide, "│", " ▾ demo  5 fields", "00000000   44 4D 02[02  00]01 61 62 |DM....ab|"));
    try expectLine(text, 3, body(wide, "│", "     magic  \"DM\"", "00000008   00 02 63 00  90 C3 00 FF |..c.....|"));
    try expectLine(text, 4, body(wide, "│", "   ▾ header  2 fields", "00000010   41 7F                    |A.      |"));
    try expectLine(text, 5, body(wide, "│", "       kind  2  TWO", ""));
    // And marked with a cursor in the tree: colour is never the only cue.
    try expectLine(text, 6, body(wide, "│", "»      count  2", ""));
    try expectLine(text, 7, body(wide, "│", "   ▸ items  2 items", ""));
    try expectLine(text, 8, body(wide, "│", "     fn  x86_64 at 0x1000", ""));
    try expectLine(text, 9, body(wide, "│", "     tail  00 FF 41 7F", ""));
    try expectLine(text, 11, " field  demo.header.count = 2 · u16le · 0x3–0x4 · how many items follow");
    try testing.expect(std.mem.find(u8, text, "\n entropy  ") != null);
    try testing.expect(std.mem.find(u8, text, "3.46 / 8\n") != null);
    try expectLine(text, 13, " q quit");
}

test "the rule between the panes and the fields joins the border" {
    var demo = try Demo.init();
    defer demo.deinit();
    var workshop: tui.Workshop = try .init(.{ .gpa = testing.allocator, .bytes = demo_bytes, .root = demo.root, .info = demo.info() });
    defer workshop.deinit();
    const text = try frameText(&workshop, 100, 14);
    defer testing.allocator.free(text);

    var lines = std.mem.splitScalar(u8, text, '\n');
    var index: usize = 0;
    while (lines.next()) |line| : (index += 1) {
        if (index != 10) continue;
        // 100 characters: 51 of rule, the junction under the border, 48 more.
        try testing.expectEqual(@as(usize, 100), std.unicode.utf8CountCodepoints(line) catch 0);
        try testing.expectEqual(@as(usize, 99), std.mem.count(u8, line, "─"));
        try testing.expectEqual(@as(?usize, wide * 3), std.mem.find(u8, line, "┴"));
    }
}

test "prompts, notices and help take over the bottom line" {
    var demo = try Demo.init();
    defer demo.deinit();
    var workshop: tui.Workshop = try .init(.{ .gpa = testing.allocator, .bytes = demo_bytes, .root = demo.root, .info = demo.info() });
    defer workshop.deinit();
    try expectDrawn(&workshop, 100, 14, 13, " q quit");

    _ = try workshop.play("g0x");
    try expectDrawn(&workshop, 100, 14, 13, " go to: 0x_");
    _ = try workshop.play("fff<enter>");
    try expectDrawn(&workshop, 100, 14, 13, " that offset is not in the file");

    // Without a project there is nowhere to keep an annotation.
    _ = try workshop.play("<down>ahello<enter>");
    try expectDrawn(&workshop, 100, 14, 13, " register the file first");

    _ = try workshop.play("?<tab>");
    try expectDrawn(&workshop, 100, 14, 13, " the long help");
    // The pane with the keyboard is the one between brackets.
    try expectDrawn(&workshop, 100, 14, 1, body(wide, "│", " STRUCTURE", "[HEX]"));

    try testing.expect(!try workshop.play("q"));
}

const Recorder = struct {
    stored: usize = 0,
    last: [32]u8 = undefined,
    last_len: usize = 0,

    fn store(context: *anyopaque, node: *const lente.tree.Node, note: []const u8) bool {
        const recorder: *Recorder = @ptrCast(@alignCast(context));
        recorder.stored += 1;
        recorder.last_len = @min(note.len, recorder.last.len);
        @memcpy(recorder.last[0..recorder.last_len], note[0..recorder.last_len]);
        return std.mem.eql(u8, node.name, "magic");
    }

    fn list(_: *anyopaque, arena: std.mem.Allocator, node: *const lente.tree.Node, max_lines: usize) std.mem.Allocator.Error![]const []const u8 {
        const lines = try arena.alloc([]const u8, @min(max_lines, 2));
        for (lines, 0..) |*line, index| {
            line.* = try std.fmt.allocPrint(arena, "{X:0>8}  instruction {d}", .{ node.address + index, index });
        }
        return lines;
    }
};

test "annotations and listings go through the callbacks of the host" {
    var demo = try Demo.init();
    defer demo.deinit();
    var recorder: Recorder = .{};
    var workshop: tui.Workshop = try .init(.{
        .gpa = testing.allocator,
        .bytes = demo_bytes,
        .root = demo.root,
        .info = demo.info(),
        .code_allowed = true,
        .annotator = .{ .context = &recorder, .store = Recorder.store },
        .lister = .{ .context = &recorder, .list = Recorder.list },
    });
    defer workshop.deinit();
    testing.allocator.free(try frameText(&workshop, 100, 14));

    // A stored annotation shows up next to its field straight away.
    _ = try workshop.play("<down>asignature<enter>");
    try testing.expectEqual(@as(usize, 1), recorder.stored);
    try testing.expectEqualStrings("signature", recorder.last[0..recorder.last_len]);
    try expectDrawn(&workshop, 100, 14, 11, " field  demo.magic = \"DM\" · magic · 0x0–0x1 · signature");
    try expectDrawn(&workshop, 100, 14, 13, " annotation saved");

    // One the host refuses is reported, not shown.
    _ = try workshop.play("<down>arefused<enter>");
    try testing.expectEqual(@as(usize, 2), recorder.stored);
    try expectDrawn(&workshop, 100, 14, 13, " register the file first");
    try expectDrawn(&workshop, 100, 14, 11, " field  demo.header = 2 fields · struct · 0x2–0x4");

    // The code field, shown as instructions in the right pane.
    _ = try workshop.play("<end><up>d");
    try expectDrawn(&workshop, 100, 14, 1, body(wide, "│", " [STRUCTURE]", "CODE"));
    try expectDrawn(&workshop, 100, 14, 2, body(wide, "│", " ▾ demo  5 fields", "00001000  instruction 0"));
    try expectDrawn(&workshop, 100, 14, 3, body(wide, "│", "     magic  \"DM\"", "00001001  instruction 1"));
    try expectDrawn(&workshop, 100, 14, 11, " field  demo.fn = x86_64 at 0x1000 · code · 0xC–0xD");
}

test "without a map the bytes are still there, in plain ASCII if need be" {
    var workshop: tui.Workshop = try .init(.{
        .gpa = testing.allocator,
        .bytes = "plain bytes, no structure",
        .root = null,
        .info = .{ .path = "notes.txt", .type_name = "unknown", .texts = &texts, .glyphs = &tui.view.ascii_glyphs },
    });
    defer workshop.deinit();
    const text = try frameText(&workshop, 80, 12);
    defer testing.allocator.free(text);

    // At 80 columns the tree gets 31.
    try expectLine(text, 0, titleBar(80, " (o) LENTE  notes.txt - unknown - 25 bytes", "map: -"));
    try expectLine(text, 2, body(31, "|", " no map", "00000000   70 6C 61 69  6E 20 62 79 |plain by|"));
    try expectLine(text, 5, body(31, "|", "", "00000018   65                       |e       |"));
    // Nothing outside ASCII in this mode.
    for (text) |byte| try testing.expect(byte < 0x80);
}

test "a terminal that is too small says so instead of drawing garbage" {
    var workshop: tui.Workshop = try .init(.{
        .gpa = testing.allocator,
        .bytes = "x",
        .root = null,
        .info = .{ .path = "x", .type_name = "unknown", .texts = &texts, .glyphs = &tui.view.unicode_glyphs },
    });
    defer workshop.deinit();
    try expectDrawn(&workshop, 40, 8, 0, "terminal too small");
    try testing.expectEqual(@as(?tui.view.Layout, null), tui.view.layout(77, 30));
    try testing.expectEqual(@as(?tui.view.Layout, null), tui.view.layout(120, 11));
    try testing.expectEqual(@as(u16, 8), tui.view.layout(78, 12).?.bytes_per_row);
    // Sixteen bytes per line need room for a tree of at least 40 columns too.
    try testing.expectEqual(@as(u16, 8), tui.view.layout(120, 40).?.bytes_per_row);
    try testing.expectEqual(@as(u16, 16), tui.view.layout(121, 40).?.bytes_per_row);
    try testing.expectEqual(@as(u16, 40), tui.view.layout(121, 40).?.tree_width);
}

