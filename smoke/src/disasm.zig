//! Read-only disassembly of one function of an ELF file with Capstone.

const std = @import("std");
const Io = std.Io;
const cs = @import("capstone");

const elf_symbol = @import("elf_symbol.zig");

/// `e_machine` values assigned by the System V gABI.
const machine_x86_64 = 62;
const machine_aarch64 = 183;

const Arch = struct {
    name: []const u8,
    cs_arch: cs.cs_arch,
    cs_mode: cs.cs_mode,

    fn fromMachine(machine: u16) ?Arch {
        return switch (machine) {
            machine_x86_64 => .{ .name = "x86_64", .cs_arch = cs.CS_ARCH_X86, .cs_mode = cs.CS_MODE_64 },
            machine_aarch64 => .{ .name = "aarch64", .cs_arch = cs.CS_ARCH_ARM64, .cs_mode = cs.CS_MODE_ARM },
            else => null,
        };
    }
};

pub fn printVersion(out: *Io.Writer) !void {
    var major: c_int = 0;
    var minor: c_int = 0;
    _ = cs.cs_version(&major, &minor);
    try out.print("capstone {d}.{d}.{d}\n", .{ major, minor, cs.CS_VERSION_EXTRA });
}

pub fn run(io: Io, out: *Io.Writer, symbol: []const u8, path: []const u8) !void {
    // Opened read-only and mapped without write permission: no code path in
    // this program can modify the file under analysis.
    const file = try Io.Dir.cwd().openFile(io, path, .{ .mode = .read_only });
    defer file.close(io);
    const length = std.math.cast(usize, try file.length(io)) orelse return error.FileTooBig;
    var map = try Io.File.MemoryMap.create(io, file, .{
        .len = length,
        .protection = .{ .read = true, .write = false },
    });
    defer map.destroy(io);

    const function = try elf_symbol.findFunction(map.memory, symbol);
    const arch = Arch.fromMachine(function.machine) orelse return error.UnsupportedMachine;
    try out.print("# symbol={s} arch={s} value={x:0>16} size={d}\n", .{
        symbol, arch.name, function.address, function.code.len,
    });

    var handle: cs.csh = 0;
    if (cs.cs_open(arch.cs_arch, arch.cs_mode, &handle) != cs.CS_ERR_OK) return error.CapstoneOpenFailed;
    defer _ = cs.cs_close(&handle);

    var instructions: [*c]cs.cs_insn = null;
    const count = cs.cs_disasm(handle, function.code.ptr, function.code.len, function.address, 0, &instructions);
    if (count == 0) return error.NothingDisassembled;
    defer cs.cs_free(instructions, count);

    var decoded: usize = 0;
    for (instructions[0..count]) |*instruction| {
        decoded += instruction.size;
        try out.print("{x} {d} {s} {s}\n", .{
            instruction.address,
            instruction.size,
            std.mem.sliceTo(&instruction.mnemonic, 0),
            std.mem.sliceTo(&instruction.op_str, 0),
        });
    }
    try out.print("# instructions={d} bytes={d}\n", .{ count, decoded });

    // Every byte of the function must have been decoded.
    if (decoded != function.code.len) return error.IncompleteDisassembly;
}
