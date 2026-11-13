const std = @import("std");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

/// An allocator that refuses to hold more than `limit` bytes at once.
///
/// The Lua state allocates through it, so a map that tries to build a huge
/// string or table gets Lua's ordinary "not enough memory" error instead of
/// exhausting the host.
pub const Limiter = struct {
    child: Allocator,
    limit: usize,
    used: usize = 0,
    peak: usize = 0,

    pub fn init(child: Allocator, limit: usize) Limiter {
        return .{ .child = child, .limit = limit };
    }

    pub fn allocator(limiter: *Limiter) Allocator {
        return .{ .ptr = limiter, .vtable = &vtable };
    }

    const vtable: Allocator.VTable = .{
        .alloc = alloc,
        .resize = resize,
        .remap = remap,
        .free = free,
    };

    fn fits(limiter: *const Limiter, old_len: usize, new_len: usize) bool {
        return new_len <= old_len or new_len - old_len <= limiter.limit - limiter.used;
    }

    fn account(limiter: *Limiter, old_len: usize, new_len: usize) void {
        limiter.used = limiter.used - old_len + new_len;
        limiter.peak = @max(limiter.peak, limiter.used);
    }

    fn alloc(context: *anyopaque, len: usize, alignment: Alignment, ret_addr: usize) ?[*]u8 {
        const limiter: *Limiter = @ptrCast(@alignCast(context));
        if (!limiter.fits(0, len)) return null;
        const pointer = limiter.child.rawAlloc(len, alignment, ret_addr) orelse return null;
        limiter.account(0, len);
        return pointer;
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ret_addr: usize) bool {
        const limiter: *Limiter = @ptrCast(@alignCast(context));
        if (!limiter.fits(memory.len, new_len)) return false;
        if (!limiter.child.rawResize(memory, alignment, new_len, ret_addr)) return false;
        limiter.account(memory.len, new_len);
        return true;
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const limiter: *Limiter = @ptrCast(@alignCast(context));
        if (!limiter.fits(memory.len, new_len)) return null;
        const pointer = limiter.child.rawRemap(memory, alignment, new_len, ret_addr) orelse return null;
        limiter.account(memory.len, new_len);
        return pointer;
    }

    fn free(context: *anyopaque, memory: []u8, alignment: Alignment, ret_addr: usize) void {
        const limiter: *Limiter = @ptrCast(@alignCast(context));
        limiter.child.rawFree(memory, alignment, ret_addr);
        limiter.account(memory.len, 0);
    }
};

test "allocations inside the limit succeed and are accounted for" {
    var limiter: Limiter = .init(std.testing.allocator, 1024);
    const gpa = limiter.allocator();

    const a = try gpa.alloc(u8, 400);
    const b = try gpa.alloc(u8, 600);
    try std.testing.expectEqual(@as(usize, 1000), limiter.used);
    gpa.free(a);
    try std.testing.expectEqual(@as(usize, 600), limiter.used);
    gpa.free(b);
    try std.testing.expectEqual(@as(usize, 0), limiter.used);
    try std.testing.expectEqual(@as(usize, 1000), limiter.peak);
}

test "an allocation past the limit fails without touching the child" {
    var limiter: Limiter = .init(std.testing.allocator, 1024);
    const gpa = limiter.allocator();

    const a = try gpa.alloc(u8, 1000);
    defer gpa.free(a);
    try std.testing.expectError(error.OutOfMemory, gpa.alloc(u8, 100));
    try std.testing.expectEqual(@as(usize, 1000), limiter.used);
}

test "growing an allocation counts only the difference" {
    var limiter: Limiter = .init(std.testing.allocator, 1024);
    const gpa = limiter.allocator();

    var memory = try gpa.alloc(u8, 500);
    memory = try gpa.realloc(memory, 900);
    try std.testing.expectEqual(@as(usize, 900), limiter.used);
    try std.testing.expectError(error.OutOfMemory, gpa.realloc(memory, 2000));
    try std.testing.expectEqual(@as(usize, 900), limiter.used);
    gpa.free(memory);
    try std.testing.expectEqual(@as(usize, 0), limiter.used);
}
