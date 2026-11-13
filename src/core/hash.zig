const std = @import("std");

pub const sha256_hex_length = 64;

pub fn sha256(bytes: []const u8) [32]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return digest;
}

/// SHA-256 as 64 lowercase hexadecimal characters.
pub fn sha256Hex(bytes: []const u8) [sha256_hex_length]u8 {
    return std.fmt.bytesToHex(sha256(bytes), .lower);
}

/// CRC-32 as used by zip, gzip and PNG (ISO-HDLC polynomial).
pub fn crc32(bytes: []const u8) u32 {
    return std.hash.Crc32.hash(bytes);
}

test "sha256 matches the published test vectors" {
    try std.testing.expectEqualStrings(
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        &sha256Hex(""),
    );
    try std.testing.expectEqualStrings(
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        &sha256Hex("abc"),
    );
}

test "crc32 matches the standard check value" {
    try std.testing.expectEqual(@as(u32, 0xCBF43926), crc32("123456789"));
    try std.testing.expectEqual(@as(u32, 0), crc32(""));
}
