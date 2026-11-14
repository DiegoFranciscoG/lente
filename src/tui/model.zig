//! State of the workshop and what each key does to it. There is no terminal
//! here: the model can be driven and inspected from tests.

const std = @import("std");
const Allocator = std.mem.Allocator;
const lente = @import("lente_engine");
const Node = lente.tree.Node;

pub const Key = union(enum) {
    up,
    down,
    left,
    right,
    page_up,
    page_down,
    home,
    end,
    enter,
    tab,
    escape,
    backspace,
    /// Ctrl-C: always leaves, even in the middle of a prompt.
    interrupt,
    char: u21,
};

pub const Focus = enum { tree, hex };
pub const Prompt = enum { goto, note };

/// Something to tell the analyst on the bottom line.
pub const Notice = enum {
    none,
    note_saved,
    note_needs_project,
    bad_offset,
    code_needs_origin,
    not_code,
};

/// A visible line of the structure pane.
pub const Row = struct {
    node: *const Node,
    depth: u16,
};

/// What the caller has to do after a key.
pub const Outcome = union(enum) {
    none,
    quit,
    /// Store this text as an annotation of the selected field. The text is
    /// only valid until the next key.
    note: []const u8,
};

/// Buckets the entropy of the whole file is summarised into.
pub const entropy_buckets = 256;
const max_input_bytes = 200;

pub const Model = struct {
    gpa: Allocator,
    bytes: []const u8,
    root: ?*const Node,
    /// Whether code may be shown as instructions (the origin was declared).
    code_allowed: bool,

    rows: std.ArrayList(Row) = .empty,
    expanded: std.AutoHashMapUnmanaged(*const Node, void) = .empty,
    selected: usize = 0,
    tree_top: usize = 0,
    /// Offset of the first byte shown in the hex pane.
    hex_top: u64 = 0,
    focus: Focus = .tree,
    /// The right pane shows the selected code as instructions.
    listing: bool = false,
    show_help: bool = false,
    prompt: ?Prompt = null,
    input: std.ArrayList(u8) = .empty,
    notice: Notice = .none,
    entropy: [entropy_buckets]f32 = @splat(0),
    mean_entropy: f64 = 0,

    // Set by the view from the size of the terminal.
    tree_rows: usize = 1,
    hex_rows: usize = 1,
    bytes_per_row: u64 = 16,

    pub fn init(gpa: Allocator, bytes: []const u8, root: ?*const Node, code_allowed: bool) Allocator.Error!Model {
        var model: Model = .{ .gpa = gpa, .bytes = bytes, .root = root, .code_allowed = code_allowed };
        errdefer model.deinit();
        if (root) |node| try model.expanded.put(gpa, node, {});
        try model.rebuild();
        model.measureEntropy();
        return model;
    }

    pub fn deinit(model: *Model) void {
        model.rows.deinit(model.gpa);
        model.expanded.deinit(model.gpa);
        model.input.deinit(model.gpa);
        model.* = undefined;
    }

    pub fn selectedNode(model: *const Model) ?*const Node {
        if (model.selected >= model.rows.items.len) return null;
        return model.rows.items[model.selected].node;
    }

    pub fn isExpanded(model: *const Model, node: *const Node) bool {
        return model.expanded.contains(node);
    }

    /// Tells the model how much room the panes have.
    pub fn setLayout(model: *Model, tree_rows: usize, hex_rows: usize, bytes_per_row: u64) void {
        model.tree_rows = @max(tree_rows, 1);
        model.hex_rows = @max(hex_rows, 1);
        if (bytes_per_row != model.bytes_per_row) {
            model.bytes_per_row = @max(bytes_per_row, 1);
            model.hex_top -= model.hex_top % model.bytes_per_row;
        }
        model.keepSelectionVisible();
        model.clampHex();
    }

    pub fn handleKey(model: *Model, key: Key) Allocator.Error!Outcome {
        model.notice = .none;
        if (key == .interrupt) return .quit;
        if (model.prompt) |prompt| return model.promptKey(prompt, key);

        const page: i64 = @intCast(@max(if (model.focus == .tree) model.tree_rows else model.hex_rows, 2) - 1);
        switch (key) {
            .char => |char| switch (char) {
                'q' => return .quit,
                'j' => model.move(1),
                'k' => model.move(-1),
                'h' => try model.collapseOrParent(),
                'l' => try model.expandOrEnter(),
                ' ' => try model.toggle(),
                'g' => model.prompt = .goto,
                'a' => if (model.selectedNode() != null) {
                    model.prompt = .note;
                },
                'd' => model.toggleListing(),
                '?' => model.show_help = !model.show_help,
                else => {},
            },
            .up => model.move(-1),
            .down => model.move(1),
            .page_up => model.move(-page),
            .page_down => model.move(page),
            .home => model.move(std.math.minInt(i64) / 2),
            .end => model.move(std.math.maxInt(i64) / 2),
            .left => try model.collapseOrParent(),
            .right => try model.expandOrEnter(),
            .enter => try model.toggle(),
            .tab => model.focus = if (model.focus == .tree) .hex else .tree,
            .escape => model.listing = false,
            .backspace, .interrupt => {},
        }
        return .none;
    }

    /// The caller reports whether the annotation asked for was stored.
    pub fn noteStored(model: *Model, stored: bool) void {
        model.notice = if (stored) .note_saved else .note_needs_project;
        model.input.clearRetainingCapacity();
    }

    /// Selects the most specific field that covers an offset and brings it
    /// into view in both panes.
    pub fn goTo(model: *Model, offset: u64) Allocator.Error!void {
        if (offset >= model.bytes.len) {
            model.notice = .bad_offset;
            return;
        }
        model.revealOffset(offset);
        const root = model.root orelse return;
        const found = findAt(root, offset) orelse return;
        var ancestor = found.parent;
        while (ancestor) |node| : (ancestor = node.parent) try model.expanded.put(model.gpa, node, {});
        try model.rebuild();
        model.selectNode(found);
        // Keep the offset that was asked for on screen, not just the field start.
        model.revealOffset(offset);
    }

    // ---- keys ---------------------------------------------------------------

    fn promptKey(model: *Model, prompt: Prompt, key: Key) Allocator.Error!Outcome {
        switch (key) {
            .escape => {
                model.prompt = null;
                model.input.clearRetainingCapacity();
            },
            .backspace => {
                // Remove one whole character, not one byte.
                var length = model.input.items.len;
                while (length > 0) {
                    length -= 1;
                    if (model.input.items[length] & 0xC0 != 0x80) break;
                }
                model.input.shrinkRetainingCapacity(length);
            },
            .char => |char| {
                var encoded: [4]u8 = undefined;
                const length = std.unicode.utf8Encode(char, &encoded) catch return .none;
                if (char >= 0x20 and char != 0x7F and model.input.items.len + length <= max_input_bytes) {
                    try model.input.appendSlice(model.gpa, encoded[0..length]);
                }
            },
            .enter => {
                model.prompt = null;
                switch (prompt) {
                    .goto => {
                        const text = std.mem.trim(u8, model.input.items, " ");
                        const offset = parseNumber(text);
                        model.input.clearRetainingCapacity();
                        if (offset) |value| try model.goTo(value) else model.notice = .bad_offset;
                    },
                    .note => if (model.input.items.len > 0) return .{ .note = model.input.items },
                }
            },
            else => {},
        }
        return .none;
    }

    fn move(model: *Model, delta: i64) void {
        switch (model.focus) {
            .tree => {
                if (model.rows.items.len == 0) return;
                const last: i64 = @intCast(model.rows.items.len - 1);
                const current: i64 = @intCast(model.selected);
                model.select(@intCast(std.math.clamp(current +| delta, 0, last)));
            },
            .hex => {
                const step: i64 = @intCast(model.bytes_per_row);
                const current: i64 = @intCast(model.hex_top);
                const wanted = current +| (delta *| step);
                model.hex_top = @intCast(@max(wanted, 0));
                model.clampHex();
            },
        }
    }

    fn toggle(model: *Model) Allocator.Error!void {
        const node = model.selectedNode() orelse return;
        if (!node.kind.isContainer()) return;
        if (model.expanded.contains(node)) _ = model.expanded.remove(node) else try model.expanded.put(model.gpa, node, {});
        try model.rebuild();
        model.selectNode(node);
    }

    fn expandOrEnter(model: *Model) Allocator.Error!void {
        const node = model.selectedNode() orelse return;
        if (!node.kind.isContainer() or node.first_child == null) return;
        if (!model.expanded.contains(node)) return model.toggle();
        // Already open: step onto its first field.
        model.select(model.selected + 1);
    }

    fn collapseOrParent(model: *Model) Allocator.Error!void {
        const node = model.selectedNode() orelse return;
        if (node.kind.isContainer() and model.expanded.contains(node)) return model.toggle();
        if (node.parent) |parent| model.selectNode(parent);
    }

    fn toggleListing(model: *Model) void {
        const node = model.selectedNode() orelse return;
        if (node.kind != .code) {
            model.notice = .not_code;
        } else if (!model.code_allowed) {
            model.notice = .code_needs_origin;
        } else {
            model.listing = !model.listing;
        }
    }

    // ---- selection and scrolling ----------------------------------------------

    fn select(model: *Model, index: usize) void {
        model.selected = index;
        model.keepSelectionVisible();
        if (model.selectedNode()) |node| {
            if (node.kind != .code) model.listing = false;
            if (node.offset < model.bytes.len) model.revealOffset(node.offset);
        }
    }

    fn selectNode(model: *Model, node: *const Node) void {
        for (model.rows.items, 0..) |row, index| {
            if (row.node == node) return model.select(index);
        }
    }

    fn keepSelectionVisible(model: *Model) void {
        if (model.selected < model.tree_top) model.tree_top = model.selected;
        if (model.selected >= model.tree_top + model.tree_rows) model.tree_top = model.selected + 1 - model.tree_rows;
    }

    /// Scrolls the hex pane, if needed, so that `offset` is on screen.
    fn revealOffset(model: *Model, offset: u64) void {
        const row_start = offset - offset % model.bytes_per_row;
        const visible = model.hex_rows * model.bytes_per_row;
        if (row_start < model.hex_top or row_start >= model.hex_top + visible) {
            // A third of the way down, so some context above stays visible.
            model.hex_top = row_start -| (model.hex_rows / 3) * model.bytes_per_row;
        }
        model.clampHex();
    }

    fn clampHex(model: *Model) void {
        const total_rows = (model.bytes.len + model.bytes_per_row - 1) / model.bytes_per_row;
        const last_top = (total_rows -| model.hex_rows) * model.bytes_per_row;
        model.hex_top = @min(model.hex_top, last_top);
    }

    fn rebuild(model: *Model) Allocator.Error!void {
        model.rows.clearRetainingCapacity();
        if (model.root) |root| try model.appendRows(root, 0);
        if (model.selected >= model.rows.items.len) model.selected = model.rows.items.len -| 1;
    }

    fn appendRows(model: *Model, node: *const Node, depth: u16) Allocator.Error!void {
        try model.rows.append(model.gpa, .{ .node = node, .depth = depth });
        if (!node.kind.isContainer() or !model.expanded.contains(node)) return;
        var it = node.children();
        while (it.next()) |child| try model.appendRows(child, depth + 1);
    }

    fn measureEntropy(model: *Model) void {
        if (model.bytes.len == 0) return;
        const bucket = (model.bytes.len + entropy_buckets - 1) / entropy_buckets;
        var total: [256]u64 = @splat(0);
        for (&model.entropy, 0..) |*bits, index| {
            const start = @min(index * bucket, model.bytes.len);
            const end = @min(start + bucket, model.bytes.len);
            var counts: [256]u64 = @splat(0);
            for (model.bytes[start..end]) |byte| counts[byte] += 1;
            for (&total, counts) |*sum, count| sum.* += count;
            bits.* = @floatCast(shannon(&counts, end - start));
        }
        model.mean_entropy = shannon(&total, model.bytes.len);
    }
};

fn shannon(counts: *const [256]u64, total: usize) f64 {
    if (total == 0) return 0;
    const total_f: f64 = @floatFromInt(total);
    var bits: f64 = 0;
    for (counts) |count| {
        if (count == 0) continue;
        const p = @as(f64, @floatFromInt(count)) / total_f;
        bits -= p * @log2(p);
    }
    return bits;
}

/// Decimal, or hexadecimal with a 0x prefix.
pub fn parseNumber(text: []const u8) ?u64 {
    if (text.len > 2 and text[0] == '0' and (text[1] == 'x' or text[1] == 'X')) {
        return std.fmt.parseInt(u64, text[2..], 16) catch null;
    }
    return std.fmt.parseInt(u64, text, 10) catch null;
}

/// The smallest field that covers `offset`; among equals, the deepest.
pub fn findAt(root: *const Node, offset: u64) ?*const Node {
    var best: ?*const Node = null;
    var cursor: ?*const Node = root;
    while (cursor) |node| {
        if (node != root and node.length > 0 and offset >= node.offset and offset < node.end()) {
            if (best == null or node.length <= best.?.length) best = node;
        }
        // Next node in document order, without recursion.
        if (node.first_child) |child| {
            cursor = child;
            continue;
        }
        var up: ?*const Node = node;
        cursor = null;
        while (up) |candidate| : (up = candidate.parent) {
            if (candidate == root) break;
            if (candidate.next) |sibling| {
                cursor = sibling;
                break;
            }
        }
    }
    return best;
}

/// "elf.header.e_machine": the names from the root down to a field.
pub fn writePath(out: *std.Io.Writer, node: *const Node) std.Io.Writer.Error!void {
    if (node.parent) |parent| {
        try writePath(out, parent);
        if (node.name.len == 0 or node.name[0] != '[') try out.writeByte('.');
    }
    try out.writeAll(node.name);
}
