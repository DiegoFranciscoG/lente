const std = @import("std");
const cli = @import("cli/root.zig");

pub fn main(init: std.process.Init) u8 {
    return cli.run(init);
}

test {
    _ = cli;
}
