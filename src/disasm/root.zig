//! Read-only disassembly with Capstone.
//!
//! The code to disassemble is only ever taken as `[]const u8`. This module
//! has no function that writes to it, assembles, patches or executes
//! anything: it turns bytes into text, nothing else.

const std = @import("std");
const Writer = std.Io.Writer;
const c = @import("capstone");

pub const Arch = enum {
    x86_64,
    aarch64,

    pub fn parse(text: []const u8) ?Arch {
        return std.meta.stringToEnum(Arch, text);
    }
};

pub const Error = error{ DisassemblerUnavailable, OutOfMemory };

pub const Version = struct { major: c_int, minor: c_int, patch: c_int };

pub fn version() Version {
    var major: c_int = 0;
    var minor: c_int = 0;
    _ = c.cs_version(&major, &minor);
    return .{ .major = major, .minor = minor, .patch = c.CS_VERSION_EXTRA };
}

pub const Instruction = struct {
    address: u64,
    /// The bytes of the instruction, inside the code that was given.
    bytes: []const u8,
    mnemonic: []const u8,
    operands: []const u8,
};

/// Walks a block of code one instruction at a time.
pub const Disassembler = struct {
    handle: c.csh,
    scratch: [*c]c.cs_insn,
    cursor: [*c]const u8,
    remaining: usize,
    address: u64,

    pub fn init(arch: Arch, code: []const u8, address: u64) Error!Disassembler {
        var handle: c.csh = 0;
        const status = switch (arch) {
            .x86_64 => c.cs_open(c.CS_ARCH_X86, c.CS_MODE_64, &handle),
            .aarch64 => c.cs_open(c.CS_ARCH_ARM64, c.CS_MODE_ARM, &handle),
        };
        if (status == c.CS_ERR_MEM) return error.OutOfMemory;
        if (status != c.CS_ERR_OK) return error.DisassemblerUnavailable;
        errdefer _ = c.cs_close(&handle);

        const scratch = c.cs_malloc(handle);
        if (scratch == null) return error.OutOfMemory;
        return .{
            .handle = handle,
            .scratch = scratch,
            .cursor = code.ptr,
            .remaining = code.len,
            .address = address,
        };
    }

    pub fn deinit(disassembler: *Disassembler) void {
        c.cs_free(disassembler.scratch, 1);
        _ = c.cs_close(&disassembler.handle);
        disassembler.* = undefined;
    }

    /// The next instruction, or null at the end of the code or at the first
    /// bytes that are not a valid instruction. The strings it points to are
    /// only valid until the next call.
    pub fn next(disassembler: *Disassembler) ?Instruction {
        if (disassembler.remaining == 0) return null;
        const start = disassembler.cursor;
        const decoded = c.cs_disasm_iter(
            disassembler.handle,
            &disassembler.cursor,
            &disassembler.remaining,
            &disassembler.address,
            disassembler.scratch,
        );
        if (!decoded) return null;
        const instruction: *const c.cs_insn = disassembler.scratch;
        return .{
            .address = instruction.address,
            .bytes = start[0..instruction.size],
            .mnemonic = std.mem.sliceTo(&instruction.mnemonic, 0),
            .operands = std.mem.sliceTo(&instruction.op_str, 0),
        };
    }

    /// Bytes not decoded yet. Not zero after `next` returned null means the
    /// disassembly stopped at something that is not an instruction.
    pub fn left(disassembler: *const Disassembler) usize {
        return disassembler.remaining;
    }
};

pub const Options = struct {
    /// Stop after this many instructions.
    limit: ?u64 = null,
    /// Bytes shown per instruction before the mnemonic column.
    bytes_shown: u8 = 8,
};

pub const Summary = struct {
    instructions: u64,
    /// Bytes of the code that were turned into instructions.
    decoded: u64,
    /// True when a limit, not the end of the code, ended the listing.
    limited: bool,
};

/// Writes a listing: address, bytes, mnemonic and operands on each line.
pub fn write(out: *Writer, arch: Arch, code: []const u8, address: u64, options: Options) (Error || Writer.Error)!Summary {
    var disassembler: Disassembler = try .init(arch, code, address);
    defer disassembler.deinit();

    var summary: Summary = .{ .instructions = 0, .decoded = 0, .limited = false };
    while (true) {
        if (options.limit) |limit| if (summary.instructions >= limit) {
            summary.limited = disassembler.left() > 0;
            break;
        };
        const instruction = disassembler.next() orelse break;
        try out.print("{X:0>8}  ", .{instruction.address});
        for (0..@max(options.bytes_shown, instruction.bytes.len)) |index| {
            if (index < instruction.bytes.len) {
                try out.print("{X:0>2} ", .{instruction.bytes[index]});
            } else {
                try out.writeAll("   ");
            }
        }
        try out.print(" {s}", .{instruction.mnemonic});
        if (instruction.operands.len > 0) {
            try out.splatByteAll(' ', if (instruction.mnemonic.len >= 7) 1 else 8 - instruction.mnemonic.len);
            try out.writeAll(instruction.operands);
        }
        try out.writeByte('\n');
        summary.instructions += 1;
        summary.decoded += instruction.bytes.len;
    }
    return summary;
}

test "x86-64 code is decoded instruction by instruction" {
    const code = "\x55\x48\x89\xe5\x31\xc0\x5d\xc3";
    var disassembler: Disassembler = try .init(.x86_64, code, 0x401000);
    defer disassembler.deinit();

    const expected = [_]struct { address: u64, size: usize, mnemonic: []const u8, operands: []const u8 }{
        .{ .address = 0x401000, .size = 1, .mnemonic = "push", .operands = "rbp" },
        .{ .address = 0x401001, .size = 3, .mnemonic = "mov", .operands = "rbp, rsp" },
        .{ .address = 0x401004, .size = 2, .mnemonic = "xor", .operands = "eax, eax" },
        .{ .address = 0x401006, .size = 1, .mnemonic = "pop", .operands = "rbp" },
        .{ .address = 0x401007, .size = 1, .mnemonic = "ret", .operands = "" },
    };
    for (expected) |want| {
        const got = disassembler.next().?;
        try std.testing.expectEqual(want.address, got.address);
        try std.testing.expectEqual(want.size, got.bytes.len);
        try std.testing.expectEqualStrings(want.mnemonic, got.mnemonic);
        try std.testing.expectEqualStrings(want.operands, got.operands);
    }
    try std.testing.expectEqual(@as(?Instruction, null), disassembler.next());
    try std.testing.expectEqual(@as(usize, 0), disassembler.left());
}

test "aarch64 code is decoded too" {
    const code = "\x1f\x20\x03\xd5" ++ "\xc0\x03\x5f\xd6";
    var disassembler: Disassembler = try .init(.aarch64, code, 0x1000);
    defer disassembler.deinit();
    try std.testing.expectEqualStrings("nop", disassembler.next().?.mnemonic);
    const ret = disassembler.next().?;
    try std.testing.expectEqualStrings("ret", ret.mnemonic);
    try std.testing.expectEqual(@as(u64, 0x1004), ret.address);
    try std.testing.expectEqual(@as(?Instruction, null), disassembler.next());
}

test "bytes that are not an instruction stop the listing and are reported" {
    // 0x06 (push es) does not exist in 64-bit mode.
    const code = "\x90\x06\x90";
    var disassembler: Disassembler = try .init(.x86_64, code, 0);
    defer disassembler.deinit();
    try std.testing.expectEqualStrings("nop", disassembler.next().?.mnemonic);
    try std.testing.expectEqual(@as(?Instruction, null), disassembler.next());
    try std.testing.expectEqual(@as(usize, 2), disassembler.left());
}

test "the listing shows address, bytes and text" {
    var buffer: [512]u8 = undefined;
    var out: Writer = .fixed(&buffer);
    const summary = try write(&out, .x86_64, "\x55\x48\x89\xe5\xc3", 0x1000, .{ .bytes_shown = 4 });
    try std.testing.expectEqualStrings(
        "00001000  55           push    rbp\n" ++
            "00001001  48 89 E5     mov     rbp, rsp\n" ++
            "00001004  C3           ret\n",
        out.buffered(),
    );
    try std.testing.expectEqual(@as(u64, 3), summary.instructions);
    try std.testing.expectEqual(@as(u64, 5), summary.decoded);
    try std.testing.expect(!summary.limited);
}

test "a limit ends the listing early and says so" {
    var buffer: [512]u8 = undefined;
    var out: Writer = .fixed(&buffer);
    const summary = try write(&out, .x86_64, "\x90\x90\x90\x90", 0, .{ .limit = 2 });
    try std.testing.expectEqual(@as(u64, 2), summary.instructions);
    try std.testing.expect(summary.limited);

    out = .fixed(&buffer);
    const exact = try write(&out, .x86_64, "\x90\x90", 0, .{ .limit = 2 });
    try std.testing.expect(!exact.limited);
}

test "empty code gives an empty listing" {
    var buffer: [16]u8 = undefined;
    var out: Writer = .fixed(&buffer);
    const summary = try write(&out, .aarch64, "", 0, .{});
    try std.testing.expectEqual(@as(u64, 0), summary.instructions);
    try std.testing.expectEqual(@as(usize, 0), out.buffered().len);
}

test "T-08: the code is only ever accepted as read-only bytes" {
    // If someone changed these parameters to a mutable slice, this would
    // stop compiling: the read-only contract is part of the types.
    const init_params = @typeInfo(@TypeOf(Disassembler.init)).@"fn".param_types;
    try std.testing.expect(init_params[1].? == []const u8);
    const write_params = @typeInfo(@TypeOf(write)).@"fn".param_types;
    try std.testing.expect(write_params[2].? == []const u8);
    try std.testing.expect(@FieldType(Instruction, "bytes") == []const u8);
}

test "architecture names and library version" {
    try std.testing.expectEqual(Arch.x86_64, Arch.parse("x86_64").?);
    try std.testing.expectEqual(Arch.aarch64, Arch.parse("aarch64").?);
    try std.testing.expectEqual(@as(?Arch, null), Arch.parse("z80"));
    const found = version();
    try std.testing.expectEqual(@as(c_int, 5), found.major);
}
