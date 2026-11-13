//! Minimal, bounds-checked lookup of one function in an ELF64 little-endian
//! file. It covers only what the smoke test needs; the real ELF reader will be
//! a Lua map. Offsets follow the System V gABI.

const std = @import("std");

pub const Error = error{ NotElf, UnsupportedElf, OutOfBounds, SymbolNotFound };

pub const Function = struct {
    machine: u16,
    address: u64,
    code: []const u8,
};

const elf_magic = "\x7fELF";
const class_64 = 2;
const data_little_endian = 1;
const file_header_size = 64;
const section_header_size = 64;
const section_type_symtab = 2;
const symbol_size = 24;

const View = struct {
    bytes: []const u8,

    fn slice(view: View, offset: u64, len: u64) Error![]const u8 {
        const end = std.math.add(u64, offset, len) catch return error.OutOfBounds;
        if (end > view.bytes.len) return error.OutOfBounds;
        return view.bytes[@intCast(offset)..@intCast(end)];
    }
};

const Section = struct {
    kind: u32,
    address: u64,
    offset: u64,
    size: u64,
    link: u32,
};

fn readSection(view: View, table_offset: u64, index: u64) Error!Section {
    const relative = std.math.mul(u64, index, section_header_size) catch return error.OutOfBounds;
    const base = std.math.add(u64, table_offset, relative) catch return error.OutOfBounds;
    const raw = try view.slice(base, section_header_size);
    return .{
        .kind = std.mem.readInt(u32, raw[0x04..][0..4], .little),
        .address = std.mem.readInt(u64, raw[0x10..][0..8], .little),
        .offset = std.mem.readInt(u64, raw[0x18..][0..8], .little),
        .size = std.mem.readInt(u64, raw[0x20..][0..8], .little),
        .link = std.mem.readInt(u32, raw[0x28..][0..4], .little),
    };
}

/// Finds `name` in the static symbol table and returns the bytes it covers.
pub fn findFunction(bytes: []const u8, name: []const u8) Error!Function {
    const view: View = .{ .bytes = bytes };

    const header = view.slice(0, file_header_size) catch return error.NotElf;
    if (!std.mem.eql(u8, header[0..4], elf_magic)) return error.NotElf;
    if (header[4] != class_64 or header[5] != data_little_endian) return error.UnsupportedElf;

    const machine = std.mem.readInt(u16, header[0x12..][0..2], .little);
    const section_table = std.mem.readInt(u64, header[0x28..][0..8], .little);
    const section_entry_size = std.mem.readInt(u16, header[0x3A..][0..2], .little);
    const section_count = std.mem.readInt(u16, header[0x3C..][0..2], .little);
    if (section_entry_size != section_header_size) return error.UnsupportedElf;

    var index: u64 = 0;
    while (index < section_count) : (index += 1) {
        const symtab = try readSection(view, section_table, index);
        if (symtab.kind != section_type_symtab) continue;

        const strtab = try readSection(view, section_table, symtab.link);
        const names = try view.slice(strtab.offset, strtab.size);
        const symbols = try view.slice(symtab.offset, symtab.size);

        var at: usize = 0;
        while (symbols.len - at >= symbol_size) : (at += symbol_size) {
            const raw = symbols[at..][0..symbol_size];

            const name_offset = std.mem.readInt(u32, raw[0..4], .little);
            if (name_offset >= names.len) continue;
            if (!std.mem.eql(u8, std.mem.sliceTo(names[name_offset..], 0), name)) continue;

            const home_index = std.mem.readInt(u16, raw[6..8], .little);
            if (home_index == 0 or home_index >= section_count) continue;
            const value = std.mem.readInt(u64, raw[8..16], .little);
            const size = std.mem.readInt(u64, raw[16..24], .little);

            const home = try readSection(view, section_table, home_index);
            const relative = std.math.sub(u64, value, home.address) catch return error.OutOfBounds;
            const file_offset = std.math.add(u64, home.offset, relative) catch return error.OutOfBounds;
            return .{
                .machine = machine,
                .address = value,
                .code = try view.slice(file_offset, size),
            };
        }
    }
    return error.SymbolNotFound;
}

test "rejects input that is not ELF" {
    try std.testing.expectError(error.NotElf, findFunction("", "f"));
    try std.testing.expectError(error.NotElf, findFunction("\x7fELF", "f"));
    try std.testing.expectError(error.NotElf, findFunction(&@as([file_header_size]u8, @splat(0)), "f"));
}

test "rejects ELF classes it does not implement" {
    var header: [file_header_size]u8 = @splat(0);
    @memcpy(header[0..4], elf_magic);
    header[4] = 1; // ELFCLASS32
    header[5] = data_little_endian;
    try std.testing.expectError(error.UnsupportedElf, findFunction(&header, "f"));
}

test "a section table pointing outside the file is an error, not a crash" {
    var header: [file_header_size]u8 = @splat(0);
    @memcpy(header[0..4], elf_magic);
    header[4] = class_64;
    header[5] = data_little_endian;
    std.mem.writeInt(u64, header[0x28..][0..8], std.math.maxInt(u64) - 8, .little);
    std.mem.writeInt(u16, header[0x3A..][0..2], section_header_size, .little);
    std.mem.writeInt(u16, header[0x3C..][0..2], 3, .little);
    try std.testing.expectError(error.OutOfBounds, findFunction(&header, "f"));
}

test "an ELF without a symbol table reports the symbol as missing" {
    var header: [file_header_size]u8 = @splat(0);
    @memcpy(header[0..4], elf_magic);
    header[4] = class_64;
    header[5] = data_little_endian;
    std.mem.writeInt(u16, header[0x3A..][0..2], section_header_size, .little);
    try std.testing.expectError(error.SymbolNotFound, findFunction(&header, "f"));
}

test "fuzz: arbitrary bytes never crash the lookup" {
    try std.testing.fuzz({}, fuzzLookup, .{});
}

fn fuzzLookup(_: void, smith: *std.testing.Smith) !void {
    var buffer: [512]u8 = undefined;
    const len = smith.slice(&buffer);
    // Half of the inputs get a valid identification so the parser goes deeper.
    if (len >= file_header_size and smith.value(bool)) {
        @memcpy(buffer[0..4], elf_magic);
        buffer[4] = class_64;
        buffer[5] = data_little_endian;
        std.mem.writeInt(u16, buffer[0x3A..][0..2], section_header_size, .little);
    }
    if (findFunction(buffer[0..len], "f")) |function| {
        // Whatever is returned must lie inside the input.
        const start = @intFromPtr(function.code.ptr);
        const base = @intFromPtr(&buffer);
        try std.testing.expect(start >= base and start + function.code.len <= base + len);
    } else |_| {}
}
