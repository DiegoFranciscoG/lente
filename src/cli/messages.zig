//! Every text the tool shows lives in a data file, one per language:
//! `messages.es.zon` and `messages.en.zon`. A message may contain `{}`
//! placeholders, filled in order by `print`.
//!
//! Diagnostics produced by the map engine itself (why a parse stopped) are
//! not translated: they are part of the library and stay in English.

const std = @import("std");
const Writer = std.Io.Writer;

pub const Messages = struct {
    help: []const u8,

    // Usage problems
    unknown_command: []const u8,
    unknown_option: []const u8,
    missing_value: []const u8,
    missing_argument: []const u8,
    too_many_arguments: []const u8,
    invalid_number: []const u8,
    invalid_choice: []const u8,
    invalid_pattern: []const u8,

    // Files and targets
    cannot_open: []const u8,
    cannot_read: []const u8,
    protected_stop: []const u8,
    protected_declared: []const u8,

    // Labels of `lente info`
    label_file: []const u8,
    label_size: []const u8,
    label_type: []const u8,
    label_map: []const u8,
    label_sha256: []const u8,
    label_crc32: []const u8,
    label_entropy: []const u8,
    label_protection: []const u8,
    label_origin: []const u8,
    value_unknown: []const u8,
    value_none: []const u8,
    value_bytes: []const u8,
    value_bits_per_byte: []const u8,
    value_fields: []const u8,
    value_items: []const u8,
    value_at: []const u8,
    not_analysed: []const u8,

    // Maps
    no_map_for_file: []const u8,
    map_not_loaded: []const u8,
    map_defines_nothing: []const u8,
    map_unknown: []const u8,
    parse_stopped: []const u8,
    parse_where: []const u8,
    no_matches: []const u8,
    matches_found: []const u8,

    // Disassembly
    origin_required: []const u8,
    no_code: []const u8,
    code_not_found: []const u8,
    disasm_incomplete: []const u8,

    // Project
    project_missing: []const u8,
    project_exists: []const u8,
    project_created: []const u8,
    target_added: []const u8,
    target_known: []const u8,
    target_not_registered: []const u8,
    note_added: []const u8,
    no_targets: []const u8,
    no_notes: []const u8,
    database_error: []const u8,

    // Workshop
    needs_terminal: []const u8,
    invalid_size: []const u8,
    tui_structure: []const u8,
    tui_hex: []const u8,
    tui_code: []const u8,
    tui_too_small: []const u8,
    tui_bad_offset: []const u8,
    tui_code_needs_origin: []const u8,
    tui_not_code: []const u8,
    tui_field: []const u8,
    tui_entropy: []const u8,
    tui_keys: []const u8,
    tui_note_prompt: []const u8,
    tui_note_saved: []const u8,
    tui_note_needs_project: []const u8,
    tui_goto_prompt: []const u8,
    tui_no_map: []const u8,
    tui_help: []const u8,

    // Practice lab
    lab_none: []const u8,
    lab_unknown: []const u8,
    lab_invalid: []const u8,
    lab_correct: []const u8,
    lab_wrong: []const u8,
    lab_not_recorded: []const u8,
    lab_already: []const u8,
    lab_score: []const u8,
    label_points: []const u8,
    label_question: []const u8,
    label_hint: []const u8,
};

pub const es: Messages = @import("messages.es.zon");
pub const en: Messages = @import("messages.en.zon");

pub const Language = enum { es, en };

/// `LENTE_LANG` wins; otherwise the usual locale variables decide. Anything
/// that is not Spanish gets English.
pub fn detect(lente_lang: ?[]const u8, lang: ?[]const u8) Language {
    const chosen = if (lente_lang) |value| (if (value.len > 0) value else lang) else lang;
    const text = chosen orelse return .en;
    return if (std.mem.startsWith(u8, text, "es")) .es else .en;
}

pub fn get(language: Language) *const Messages {
    return switch (language) {
        .es => &es,
        .en => &en,
    };
}

/// Writes `template`, replacing each `{}` with the next argument.
pub fn print(out: *Writer, template: []const u8, args: []const []const u8) Writer.Error!void {
    var rest = template;
    var next: usize = 0;
    while (std.mem.find(u8, rest, "{}")) |at| {
        try out.writeAll(rest[0..at]);
        if (next < args.len) try out.writeAll(args[next]);
        next += 1;
        rest = rest[at + 2 ..];
    }
    try out.writeAll(rest);
}

fn placeholders(text: []const u8) usize {
    return std.mem.count(u8, text, "{}");
}

test "both languages define the same messages with the same placeholders" {
    inline for (@typeInfo(Messages).@"struct".field_names) |name| {
        const spanish = @field(es, name);
        const english = @field(en, name);
        try std.testing.expect(spanish.len > 0);
        try std.testing.expect(english.len > 0);
        try std.testing.expectEqual(placeholders(spanish), placeholders(english));
    }
}

test "placeholders are filled in order" {
    var buffer: [64]u8 = undefined;
    var out: Writer = .fixed(&buffer);
    try print(&out, "cannot open '{}': {}", &.{ "a.bin", "not found" });
    try std.testing.expectEqualStrings("cannot open 'a.bin': not found", out.buffered());

    out = .fixed(&buffer);
    try print(&out, "nothing to fill", &.{"ignored"});
    try std.testing.expectEqualStrings("nothing to fill", out.buffered());
}

test "the language follows LENTE_LANG, then the locale" {
    try std.testing.expectEqual(Language.es, detect("es", "en_US.UTF-8"));
    try std.testing.expectEqual(Language.en, detect("en", "es_EC.UTF-8"));
    try std.testing.expectEqual(Language.es, detect(null, "es_EC.UTF-8"));
    try std.testing.expectEqual(Language.es, detect("", "es_EC.UTF-8"));
    try std.testing.expectEqual(Language.en, detect(null, "C"));
    try std.testing.expectEqual(Language.en, detect(null, null));
}
