//! The workshop: an interactive view of a file with its map applied.
//!
//! The state lives in `model`, the drawing in `view`, and only `terminal`
//! talks to the terminal. A `Workshop` ties them together and can be driven
//! by real keys or by a scripted sequence, which is how the tests and the
//! pictures in the documentation are made.

const std = @import("std");
const Allocator = std.mem.Allocator;
const lente = @import("lente_engine");
const Node = lente.tree.Node;

pub const theme = @import("theme.zig");
pub const svg = @import("svg.zig");
pub const view = @import("view.zig");
pub const model = @import("model.zig");
pub const terminal = @import("terminal.zig");
pub const Frame = @import("frame.zig").Frame;
pub const Key = model.Key;

/// Stores an annotation for a field; returns whether it was stored.
pub const Annotator = struct {
    context: *anyopaque,
    store: *const fn (context: *anyopaque, node: *const Node, text: []const u8) bool,
};

/// Turns a code field into lines of instructions.
pub const Lister = struct {
    context: *anyopaque,
    list: *const fn (context: *anyopaque, arena: Allocator, node: *const Node, max_lines: usize) Allocator.Error![]const []const u8,
};

pub const Options = struct {
    gpa: Allocator,
    bytes: []const u8,
    /// The tree the map produced, or null to show the bytes alone.
    root: ?*const Node,
    info: view.Info,
    /// Annotations the project already has for this file.
    notes: []const view.Note = &.{},
    /// Whether code may be shown as instructions.
    code_allowed: bool = false,
    annotator: ?Annotator = null,
    lister: ?Lister = null,
};

pub const Workshop = struct {
    options: Options,
    state: model.Model,
    frame: Frame,
    notes: std.ArrayList(view.Note) = .empty,
    note_arena: std.heap.ArenaAllocator,
    listing_arena: std.heap.ArenaAllocator,

    pub fn init(options: Options) Allocator.Error!Workshop {
        const gpa = options.gpa;
        var workshop: Workshop = .{
            .options = options,
            .state = try .init(gpa, options.bytes, options.root, options.code_allowed),
            .frame = .init(gpa),
            .note_arena = .init(gpa),
            .listing_arena = .init(gpa),
        };
        errdefer workshop.deinit();
        try workshop.notes.appendSlice(gpa, options.notes);
        return workshop;
    }

    pub fn deinit(workshop: *Workshop) void {
        workshop.notes.deinit(workshop.options.gpa);
        workshop.note_arena.deinit();
        workshop.listing_arena.deinit();
        workshop.frame.deinit();
        workshop.state.deinit();
    }

    /// Applies one key. Returns false when the workshop should close.
    pub fn press(workshop: *Workshop, key: Key) Allocator.Error!bool {
        switch (try workshop.state.handleKey(key)) {
            .none => {},
            .quit => return false,
            .note => |text| {
                const node = workshop.state.selectedNode().?;
                const stored = if (workshop.options.annotator) |annotator|
                    annotator.store(annotator.context, node, text)
                else
                    false;
                if (stored) {
                    const kept = try workshop.note_arena.allocator().dupe(u8, text);
                    try workshop.notes.append(workshop.options.gpa, .{ .offset = node.offset, .length = node.length, .text = kept });
                }
                workshop.state.noteStored(stored);
            },
        }
        return true;
    }

    /// Draws the current state at a size. The frame is valid until the next
    /// call.
    pub fn draw(workshop: *Workshop, width: u16, height: u16) Allocator.Error!*const Frame {
        if (workshop.frame.width != width or workshop.frame.height != height) try workshop.frame.resize(width, height);

        var info = workshop.options.info;
        info.notes = workshop.notes.items;
        info.listing = &.{};
        _ = workshop.listing_arena.reset(.retain_capacity);
        if (workshop.state.listing) {
            if (workshop.state.selectedNode()) |node| {
                if (workshop.options.lister) |lister| {
                    info.listing = try lister.list(lister.context, workshop.listing_arena.allocator(), node, workshop.state.hex_rows);
                }
            }
        }
        view.draw(&workshop.frame, &workshop.state, info);
        return &workshop.frame;
    }

    /// Plays a scripted sequence of keys: plain characters, and names
    /// between angle brackets such as <down>, <enter> or <tab>.
    pub fn play(workshop: *Workshop, script: []const u8) Allocator.Error!bool {
        var rest = script;
        while (rest.len > 0) {
            const key, const used = nextScriptedKey(rest);
            rest = rest[used..];
            if (!try workshop.press(key)) return false;
        }
        return true;
    }

    /// Runs the workshop on the terminal until the analyst leaves.
    pub fn run(
        workshop: *Workshop,
        io: std.Io,
        environ: *std.process.Environ.Map,
        palette: *const theme.Theme,
        no_color: bool,
    ) !void {
        var screen: terminal.Terminal = undefined;
        try screen.init(workshop.options.gpa, io, environ, no_color);
        defer screen.deinit();

        while (true) {
            switch (try screen.nextEvent()) {
                .resize => {},
                .key => |key| if (!try workshop.press(key)) break,
            }
            if (screen.width == 0 or screen.height == 0) continue;
            try screen.present(try workshop.draw(screen.width, screen.height), palette);
        }
    }
};

const named_keys = [_]struct { name: []const u8, key: Key }{
    .{ .name = "up", .key = .up },
    .{ .name = "down", .key = .down },
    .{ .name = "left", .key = .left },
    .{ .name = "right", .key = .right },
    .{ .name = "pgup", .key = .page_up },
    .{ .name = "pgdn", .key = .page_down },
    .{ .name = "home", .key = .home },
    .{ .name = "end", .key = .end },
    .{ .name = "enter", .key = .enter },
    .{ .name = "tab", .key = .tab },
    .{ .name = "esc", .key = .escape },
    .{ .name = "bs", .key = .backspace },
};

/// The first key of a script and how many bytes it took.
fn nextScriptedKey(script: []const u8) struct { Key, usize } {
    if (script[0] == '<') {
        if (std.mem.findScalar(u8, script, '>')) |close| {
            for (named_keys) |entry| {
                if (std.mem.eql(u8, entry.name, script[1..close])) return .{ entry.key, close + 1 };
            }
        }
    }
    const length = std.unicode.utf8ByteSequenceLength(script[0]) catch 1;
    if (length <= script.len) {
        if (std.unicode.utf8Decode(script[0..length])) |char| return .{ .{ .char = char }, length } else |_| {}
    }
    return .{ .{ .char = '?' }, 1 };
}

test {
    _ = theme;
    _ = svg;
    _ = terminal;
    _ = @import("frame.zig");
    _ = @import("tests.zig");
}

test "scripts mix plain characters and named keys" {
    const first = nextScriptedKey("j<down>");
    try std.testing.expectEqual(@as(u21, 'j'), first[0].char);
    try std.testing.expectEqual(@as(usize, 1), first[1]);
    const second = nextScriptedKey("<down>x");
    try std.testing.expectEqual(Key.down, second[0]);
    try std.testing.expectEqual(@as(usize, 6), second[1]);
    // An unknown name is just text that starts with '<'.
    try std.testing.expectEqual(@as(u21, '<'), nextScriptedKey("<nope>")[0].char);
    try std.testing.expectEqual(@as(u21, 0xF1), nextScriptedKey("\xc3\xb1")[0].char);
}
