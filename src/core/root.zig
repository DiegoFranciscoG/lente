//! File core: read-only loading of the target plus the basic views of static
//! analysis. Nothing here interprets a format; that is the map engine's job.

const std = @import("std");

pub const Target = @import("target.zig").Target;
pub const hexdump = @import("hexdump.zig");
pub const entropy = @import("entropy.zig");
pub const strings = @import("strings.zig");
pub const search = @import("search.zig");
pub const hash = @import("hash.zig");
pub const magic = @import("magic.zig");
pub const protection = @import("protection.zig");
pub const findings = @import("findings.zig");

/// Defaults for the views, kept as data in `defaults.zon`.
pub const Defaults = struct {
    hexdump_bytes_per_line: u8,
    entropy_block_bytes: u32,
    strings_min_chars: u32,
    high_entropy_bits: f64,
    max_findings_per_kind: u32,
};
pub const defaults: Defaults = @import("defaults.zon");

test {
    std.testing.refAllDecls(@This());
}
