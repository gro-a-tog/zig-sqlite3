// SPDX-License-Identifier: MIT

//! AEGIS-256 of `std.crypto` as C functions. `build.zig` compiles this file
//! as an object of its own, so that it is optimized in every build and can
//! use processor features that the rest of the program may not.

const std = @import("std");
const options = @import("build_options");

const Aegis256 = std.crypto.aead.aegis.Aegis256;

pub const panic = std.debug.no_panic;

comptime {
    @export(&encrypt, .{ .name = "zig_sqlite3_aegis256_encrypt" ++ options.suffix, .visibility = .hidden });
    @export(&decrypt, .{ .name = "zig_sqlite3_aegis256_decrypt" ++ options.suffix, .visibility = .hidden });
}

fn encrypt(
    ciphertext: [*]u8,
    tag: *[Aegis256.tag_length]u8,
    message: [*]const u8,
    message_len: usize,
    associated_data: [*]const u8,
    associated_data_len: usize,
    nonce: *const [Aegis256.nonce_length]u8,
    key: *const [Aegis256.key_length]u8,
) callconv(.c) void {
    Aegis256.encrypt(
        ciphertext[0..message_len],
        tag,
        message[0..message_len],
        associated_data[0..associated_data_len],
        nonce.*,
        key.*,
    );
}

fn decrypt(
    message: [*]u8,
    ciphertext: [*]const u8,
    ciphertext_len: usize,
    tag: *const [Aegis256.tag_length]u8,
    associated_data: [*]const u8,
    associated_data_len: usize,
    nonce: *const [Aegis256.nonce_length]u8,
    key: *const [Aegis256.key_length]u8,
) callconv(.c) bool {
    Aegis256.decrypt(
        message[0..ciphertext_len],
        ciphertext[0..ciphertext_len],
        tag.*,
        associated_data[0..associated_data_len],
        nonce.*,
        key.*,
    ) catch return false;
    return true;
}
