//! Colours of the workshop. A theme is a data file that gives every role its
//! colour; the code only ever asks for roles.

const std = @import("std");

/// What a piece of text is, which decides its colour.
pub const Role = enum {
    /// Ordinary text.
    text,
    /// Secondary text: labels, hints.
    muted,
    /// Things meant to recede, such as zero bytes.
    dim,
    /// Lines that separate panes.
    border,
    /// The field being looked at.
    accent,
    /// Offsets and addresses.
    position,
    /// Printable bytes and their text.
    printable,
    /// Bytes from 0x80 to 0xFF.
    high,
    /// Errors and very high entropy.
    danger,
};

/// What a cell is painted on.
pub const Surface = enum { base, panel };

pub const Color = struct {
    rgb: [3]u8,
    /// Index among the 16 ANSI colours, for terminals without true colour.
    ansi: u8,
};

pub const Theme = struct {
    name: []const u8,
    background: Color,
    panel: Color,
    border: Color,
    text: Color,
    muted: Color,
    dim: Color,
    amber: Color,
    cyan: Color,
    green: Color,
    violet: Color,
    red: Color,

    pub fn of(theme: *const Theme, role: Role) Color {
        return switch (role) {
            .text => theme.text,
            .muted => theme.muted,
            .dim => theme.dim,
            .border => theme.border,
            .accent => theme.amber,
            .position => theme.cyan,
            .printable => theme.green,
            .high => theme.violet,
            .danger => theme.red,
        };
    }

    pub fn surface(theme: *const Theme, which: Surface) Color {
        return switch (which) {
            .base => theme.background,
            .panel => theme.panel,
        };
    }
};

pub const dark: Theme = @import("theme.dark.zon");
pub const light: Theme = @import("theme.light.zon");

/// The theme called `name`; the dark one for anything else.
pub fn byName(name: ?[]const u8) *const Theme {
    if (name) |text| {
        if (std.mem.eql(u8, text, "light")) return &light;
    }
    return &dark;
}

fn channel(value: u8) f64 {
    const scaled = @as(f64, @floatFromInt(value)) / 255.0;
    return if (scaled <= 0.04045) scaled / 12.92 else std.math.pow(f64, (scaled + 0.055) / 1.055, 2.4);
}

fn luminance(rgb: [3]u8) f64 {
    return 0.2126 * channel(rgb[0]) + 0.7152 * channel(rgb[1]) + 0.0722 * channel(rgb[2]);
}

/// Contrast ratio between two colours as WCAG 2 defines it: 1 to 21.
pub fn contrast(a: [3]u8, b: [3]u8) f64 {
    const first = luminance(a);
    const second = luminance(b);
    return (@max(first, second) + 0.05) / (@min(first, second) + 0.05);
}

/// Smallest ratio WCAG 2.2 accepts for text (criterion 1.4.3).
pub const minimum_contrast = 4.5;

test "contrast follows the WCAG formula" {
    try std.testing.expectApproxEqAbs(@as(f64, 21), contrast(.{ 0, 0, 0 }, .{ 255, 255, 255 }), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 1), contrast(.{ 18, 52, 86 }, .{ 18, 52, 86 }), 1e-9);
    // Order does not matter.
    try std.testing.expectEqual(contrast(.{ 10, 20, 30 }, .{ 200, 210, 220 }), contrast(.{ 200, 210, 220 }, .{ 10, 20, 30 }));
}

test "every text colour of every theme is readable on both surfaces" {
    const text_roles = [_]Role{ .text, .muted, .dim, .accent, .position, .printable, .high, .danger };
    for ([_]*const Theme{ &dark, &light }) |theme| {
        for ([_]Surface{ .base, .panel }) |which| {
            for (text_roles) |role| {
                const ratio = contrast(theme.of(role).rgb, theme.surface(which).rgb);
                if (ratio < minimum_contrast) {
                    std.debug.print("theme {s}: {s} on {s} has contrast {d:.2}\n", .{
                        theme.name, @tagName(role), @tagName(which), ratio,
                    });
                    return error.TestContrastTooLow;
                }
            }
        }
        // The fallback palette has 16 entries.
        for (text_roles) |role| try std.testing.expect(theme.of(role).ansi < 16);
    }
}

test "themes are chosen by name" {
    try std.testing.expectEqualStrings("light", byName("light").name);
    try std.testing.expectEqualStrings("dark", byName("dark").name);
    try std.testing.expectEqualStrings("dark", byName("solarized").name);
    try std.testing.expectEqualStrings("dark", byName(null).name);
}
