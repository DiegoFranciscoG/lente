//! The terminal, through libvaxis: raw mode and the alternate screen, keys
//! and size changes coming in, a frame of cells going out.
//!
//! This is the only file that knows about the terminal library. The rest of
//! the workshop draws on a `Frame` and reads `Key`s, so it can be tested
//! without a terminal and the library could be replaced here alone.

const std = @import("std");
const Allocator = std.mem.Allocator;
const vaxis = @import("vaxis");
const Frame = @import("frame.zig").Frame;
const Style = @import("frame.zig").Style;
const theme = @import("theme.zig");
const Key = @import("model.zig").Key;

pub const ColorMode = enum {
    /// No colour at all (NO_COLOR is set).
    none,
    /// The 16 ANSI colours.
    ansi16,
    /// True colour, with the background of the theme.
    rgb,
};

pub const Event = union(enum) {
    key: Key,
    resize,
};

const RawEvent = union(enum) {
    key_press: vaxis.Key,
    winsize: vaxis.Winsize,
};

pub const Terminal = struct {
    gpa: Allocator,
    tty_buffer: [8192]u8,
    tty: vaxis.Tty,
    vx: vaxis.Vaxis,
    loop: vaxis.Loop(RawEvent),
    color: ColorMode,
    width: u16 = 0,
    height: u16 = 0,

    /// Initialised in place: the event loop keeps pointers into this value.
    pub fn init(
        terminal: *Terminal,
        gpa: Allocator,
        io: std.Io,
        environ: *std.process.Environ.Map,
        no_color: bool,
    ) !void {
        terminal.gpa = gpa;
        terminal.width = 0;
        terminal.height = 0;
        terminal.tty = try vaxis.Tty.init(io, &terminal.tty_buffer);
        errdefer terminal.tty.deinit();
        terminal.vx = try vaxis.Vaxis.init(io, gpa, environ, .{});
        errdefer terminal.vx.deinit(gpa, terminal.tty.writer());

        terminal.loop = .init(io, &terminal.tty, &terminal.vx);
        try terminal.loop.installResizeHandler();
        try terminal.loop.start();
        errdefer terminal.loop.stop();

        const out = terminal.tty.writer();
        try terminal.vx.enterAltScreen(out);
        try terminal.vx.queryTerminal(out, .fromSeconds(1));

        const truecolor = if (environ.get("COLORTERM")) |value|
            std.mem.eql(u8, value, "truecolor") or std.mem.eql(u8, value, "24bit")
        else
            false;
        terminal.color = if (no_color) .none else if (truecolor or terminal.vx.caps.rgb) .rgb else .ansi16;
    }

    pub fn deinit(terminal: *Terminal) void {
        terminal.loop.stop();
        const out = terminal.tty.writer();
        terminal.vx.exitAltScreen(out) catch {};
        terminal.vx.deinit(terminal.gpa, out);
        terminal.tty.deinit();
    }

    /// Waits for the next key or size change.
    pub fn nextEvent(terminal: *Terminal) !Event {
        while (true) {
            switch (try terminal.loop.nextEvent()) {
                .winsize => |size| {
                    try terminal.vx.resize(terminal.gpa, terminal.tty.writer(), size);
                    terminal.width = size.cols;
                    terminal.height = size.rows;
                    return .resize;
                },
                .key_press => |key| if (translate(key)) |known| return .{ .key = known },
            }
        }
    }

    /// Shows a frame. The frame must stay alive until the next call.
    pub fn present(terminal: *Terminal, frame: *const Frame, colors: *const theme.Theme) !void {
        const window = terminal.vx.window();
        window.clear();
        var row: u16 = 0;
        while (row < frame.height) : (row += 1) {
            var col: u16 = 0;
            while (col < frame.width) : (col += 1) {
                const cell = frame.at(col, row).?;
                window.writeCell(col, row, .{
                    .char = .{ .grapheme = cell.text(), .width = 1 },
                    .style = terminal.style(cell.style, colors),
                });
            }
        }
        const out = terminal.tty.writer();
        try terminal.vx.render(out);
        try out.flush();
    }

    fn style(terminal: *const Terminal, wanted: Style, colors: *const theme.Theme) vaxis.Style {
        var out: vaxis.Style = .{ .bold = wanted.bold, .reverse = wanted.reverse };
        switch (terminal.color) {
            .none => {},
            .ansi16 => out.fg = .{ .index = colors.of(wanted.role).ansi },
            .rgb => {
                out.fg = .{ .rgb = colors.of(wanted.role).rgb };
                out.bg = .{ .rgb = colors.surface(wanted.surface).rgb };
            },
        }
        return out;
    }
};

fn translate(key: vaxis.Key) ?Key {
    if (key.matches('c', .{ .ctrl = true })) return .interrupt;
    const named = [_]struct { code: u21, key: Key }{
        .{ .code = vaxis.Key.up, .key = .up },
        .{ .code = vaxis.Key.down, .key = .down },
        .{ .code = vaxis.Key.left, .key = .left },
        .{ .code = vaxis.Key.right, .key = .right },
        .{ .code = vaxis.Key.page_up, .key = .page_up },
        .{ .code = vaxis.Key.page_down, .key = .page_down },
        .{ .code = vaxis.Key.home, .key = .home },
        .{ .code = vaxis.Key.end, .key = .end },
        .{ .code = vaxis.Key.enter, .key = .enter },
        .{ .code = vaxis.Key.tab, .key = .tab },
        .{ .code = vaxis.Key.escape, .key = .escape },
        .{ .code = vaxis.Key.backspace, .key = .backspace },
    };
    for (named) |entry| {
        if (key.matches(entry.code, .{})) return entry.key;
    }
    if (key.mods.ctrl or key.mods.alt or key.mods.super) return null;
    // The text a key produces already accounts for shift and the layout.
    if (key.text) |text| {
        if (text.len == 0) return null;
        const length = std.unicode.utf8ByteSequenceLength(text[0]) catch return null;
        if (length > text.len) return null;
        return .{ .char = std.unicode.utf8Decode(text[0..length]) catch return null };
    }
    if (key.codepoint >= 0x20 and key.codepoint < 0x7F) return .{ .char = key.codepoint };
    return null;
}

test "keys are translated to what the model understands" {
    try std.testing.expectEqual(Key.up, translate(.{ .codepoint = vaxis.Key.up }).?);
    try std.testing.expectEqual(Key.enter, translate(.{ .codepoint = vaxis.Key.enter }).?);
    try std.testing.expectEqual(Key.interrupt, translate(.{ .codepoint = 'c', .mods = .{ .ctrl = true } }).?);
    try std.testing.expectEqual(@as(u21, 'q'), translate(.{ .codepoint = 'q' }).?.char);
    // Shifted keys arrive as the text they type.
    try std.testing.expectEqual(@as(u21, '?'), translate(.{ .codepoint = '/', .text = "?", .mods = .{ .shift = true } }).?.char);
    try std.testing.expectEqual(@as(u21, 0xF1), translate(.{ .codepoint = 0xF1, .text = "\xc3\xb1" }).?.char);
    // Shortcuts of the terminal or the window manager are not for us.
    try std.testing.expectEqual(@as(?Key, null), translate(.{ .codepoint = 'x', .mods = .{ .alt = true } }));
    try std.testing.expectEqual(@as(?Key, null), translate(.{ .codepoint = vaxis.Key.left_shift }));
}
