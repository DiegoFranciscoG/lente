//! The gate that stops the analysis of encrypted or protected targets.
//!
//! LENTE identifies such a file and says so; it does not decrypt, unpack or
//! work around anything. A target is stopped when the analyst declared it
//! protected or when a signature from `protection.zon` matches.

const std = @import("std");
const magic = @import("magic.zig");

pub const State = enum {
    none,
    encrypted,
    protected,

    pub fn blocksAnalysis(state: State) bool {
        return state != .none;
    }

    pub fn parse(text: []const u8) ?State {
        return std.meta.stringToEnum(State, text);
    }
};

pub const Mark = struct {
    name: []const u8,
    description: []const u8,
    state: State,
    offset: u64,
    signature: []const u8,
};

pub const table: []const Mark = @import("protection.zon");

pub const Stop = struct {
    state: State,
    /// Why the analysis stops, for the message shown to the analyst.
    reason: []const u8,
    /// `true` when the analyst declared it; `false` when a signature matched.
    declared: bool,
};

pub fn detect(bytes: []const u8) ?*const Mark {
    for (table) |*mark| {
        if (magic.matches(bytes, mark.offset, mark.signature)) return mark;
    }
    return null;
}

/// Decides whether the content of a target may be analysed. `declared` is
/// what the analyst said about it and wins over detection.
pub fn check(bytes: []const u8, declared: State) ?Stop {
    if (declared.blocksAnalysis()) {
        return .{ .state = declared, .reason = "declared by the analyst", .declared = true };
    }
    if (detect(bytes)) |mark| {
        return .{ .state = mark.state, .reason = mark.description, .declared = false };
    }
    return null;
}

test "plain data passes the gate" {
    try std.testing.expectEqual(@as(?Stop, null), check("\x7fELF\x02\x01\x01", .none));
    try std.testing.expectEqual(@as(?Stop, null), check("", .none));
}

test "encrypted containers are stopped by signature" {
    const cases = [_][]const u8{
        "Salted__\x01\x02\x03\x04\x05\x06\x07\x08ciphertext",
        "LUKS\xba\xbe\x00\x02",
        "age-encryption.org/v1\n-> X25519 abc\n",
        "-----BEGIN PGP MESSAGE-----\n\nhQEMA",
        "$ANSIBLE_VAULT;1.1;AES256\n6162",
    };
    for (cases) |bytes| {
        const stop = check(bytes, .none).?;
        try std.testing.expectEqual(State.encrypted, stop.state);
        try std.testing.expect(!stop.declared);
    }
}

test "a declaration by the analyst always stops the analysis" {
    const stop = check("perfectly ordinary bytes", .protected).?;
    try std.testing.expectEqual(State.protected, stop.state);
    try std.testing.expect(stop.declared);
}

test "state names round-trip" {
    try std.testing.expectEqual(State.encrypted, State.parse("encrypted").?);
    try std.testing.expectEqual(@as(?State, null), State.parse("unlocked"));
    try std.testing.expect(!State.none.blocksAnalysis());
    try std.testing.expect(State.encrypted.blocksAnalysis() and State.protected.blocksAnalysis());
}
