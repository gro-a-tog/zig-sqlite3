// SPDX-License-Identifier: MIT

//! Seals a block of bytes with AEGIS-256 under a fresh random nonce. A
//! sealed block is the ciphertext, then the nonce, then the tag.

const Cipher = @This();

const std = @import("std");
const options = @import("encryption_options");
const assert = std.safety.assert;

encryptFn: *const EncryptFn,
decryptFn: *const DecryptFn,

pub const key_length = 32;
pub const nonce_length = 32;
pub const tag_length = 16;

/// How much longer a sealed block is than its message.
pub const overhead = nonce_length + tag_length;

const EncryptFn = fn (
    ciphertext: [*]u8,
    tag: *[tag_length]u8,
    message: [*]const u8,
    message_len: usize,
    associated_data: [*]const u8,
    associated_data_len: usize,
    nonce: *const [nonce_length]u8,
    key: *const [key_length]u8,
) callconv(.c) void;

const DecryptFn = fn (
    message: [*]u8,
    ciphertext: [*]const u8,
    ciphertext_len: usize,
    tag: *const [tag_length]u8,
    associated_data: [*]const u8,
    associated_data_len: usize,
    nonce: *const [nonce_length]u8,
    key: *const [key_length]u8,
) callconv(.c) bool;

/// The fastest implementation that this processor runs.
pub fn detect() Cipher {
    if (options.has_accelerated and isAccelerated()) return load("_aesni");
    return load("");
}

/// The functions of the object that `aegis256.zig` is compiled to with
/// `suffix`.
fn load(comptime suffix: []const u8) Cipher {
    return .{
        .encryptFn = @extern(*const EncryptFn, .{ .name = "zig_sqlite3_aegis256_encrypt" ++ suffix }),
        .decryptFn = @extern(*const DecryptFn, .{ .name = "zig_sqlite3_aegis256_decrypt" ++ suffix }),
    };
}

/// Seals `message` into `sealed`, which is `overhead` bytes longer. They may
/// start at the same address.
pub fn seal(
    cipher: Cipher,
    sealed: []u8,
    message: []const u8,
    associated_data: []const u8,
    random: std.Random,
    key: *const [key_length]u8,
) void {
    assert(sealed.len == message.len + overhead);
    const nonce = sealed[message.len..][0..nonce_length];
    const tag = sealed[message.len + nonce_length ..][0..tag_length];
    random.bytes(nonce);
    cipher.encryptFn(
        sealed.ptr,
        tag,
        message.ptr,
        message.len,
        associated_data.ptr,
        associated_data.len,
        nonce,
        key,
    );
}

/// Opens `sealed` into `message`, which is `overhead` bytes shorter. They
/// may start at the same address. `message` is all zeros after a failure.
pub fn unseal(
    cipher: Cipher,
    message: []u8,
    sealed: []const u8,
    associated_data: []const u8,
    key: *const [key_length]u8,
) std.crypto.errors.AuthenticationError!void {
    assert(sealed.len == message.len + overhead);
    const is_authentic = cipher.decryptFn(
        message.ptr,
        sealed.ptr,
        message.len,
        sealed[message.len + nonce_length ..][0..tag_length],
        associated_data.ptr,
        associated_data.len,
        sealed[message.len..][0..nonce_length],
        key,
    );
    if (!is_authentic) {
        @memset(message, 0);
        return error.AuthenticationFailed;
    }
}

/// Whether the processor has AES-NI and AVX, and the operating system keeps
/// the AVX registers. `std.zig.system.x86` reads the same bits.
fn isAccelerated() bool {
    var features: u32 = undefined;
    asm volatile ("cpuid"
        : [_] "={ecx}" (features),
        : [_] "{eax}" (1),
          [_] "{ecx}" (0),
        : .{ .eax = true, .ebx = true, .edx = true });
    const has_aes = features & (1 << 25) != 0;
    const has_osxsave = features & (1 << 27) != 0;
    const has_avx = features & (1 << 28) != 0;
    if (!has_aes or !has_osxsave or !has_avx) return false;
    // Without OSXSAVE, reading the register is an illegal instruction.
    const enabled = asm volatile (
        \\ xor %%ecx, %%ecx
        \\ xgetbv
        : [_] "={eax}" (-> u32),
        :
        : .{ .edx = true, .ecx = true });
    const sse_and_avx = 0b110;
    return enabled & sse_and_avx == sse_and_avx;
}

const testing = std.testing;
const Aegis256 = std.crypto.aead.aegis.Aegis256;

test seal {
    const key: [key_length]u8 = @splat(7);
    const associated_data = "page 1";
    var prng: std.Random.DefaultCsprng = .init(@splat(1));
    var message: [4048]u8 = undefined;
    prng.fill(&message);

    var ciphers: [2]Cipher = .{ load(""), detect() };
    for (&ciphers) |cipher| {
        var sealed: [message.len + overhead]u8 = undefined;
        cipher.seal(&sealed, &message, associated_data, prng.random(), &key);

        // std opens what the object sealed.
        var opened: [message.len]u8 = undefined;
        try Aegis256.decrypt(
            &opened,
            sealed[0..message.len],
            sealed[message.len + nonce_length ..][0..tag_length].*,
            associated_data,
            sealed[message.len..][0..nonce_length].*,
            key,
        );
        try testing.expectEqualSlices(u8, &message, &opened);

        for (&ciphers) |other| {
            var copy = sealed;
            try other.unseal(copy[0..message.len], &copy, associated_data, &key);
            try testing.expectEqualSlices(u8, &message, copy[0..message.len]);
        }
    }
}

test "seal draws a new nonce for each block" {
    const key: [key_length]u8 = @splat(7);
    var prng: std.Random.DefaultCsprng = .init(@splat(1));
    const cipher: Cipher = .detect();
    var first: [16 + overhead]u8 = undefined;
    var second: [16 + overhead]u8 = undefined;
    cipher.seal(&first, &@as([16]u8, @splat(0)), "", prng.random(), &key);
    cipher.seal(&second, &@as([16]u8, @splat(0)), "", prng.random(), &key);
    try testing.expect(!std.mem.eql(u8, first[16..][0..nonce_length], second[16..][0..nonce_length]));
    try testing.expect(!std.mem.eql(u8, first[0..16], second[0..16]));
}

test unseal {
    const key: [key_length]u8 = @splat(7);
    var prng: std.Random.DefaultCsprng = .init(@splat(1));
    const cipher: Cipher = .detect();
    var sealed: [40 + overhead]u8 = undefined;
    cipher.seal(&sealed, &@as([40]u8, @splat('m')), "place", prng.random(), &key);

    var message: [40]u8 = undefined;
    for (0..sealed.len) |i| {
        var changed = sealed;
        changed[i] ^= 1;
        try testing.expectError(error.AuthenticationFailed, cipher.unseal(&message, &changed, "place", &key));
        try testing.expectEqualSlices(u8, &@as([40]u8, @splat(0)), &message);
    }
    try testing.expectError(error.AuthenticationFailed, cipher.unseal(&message, &sealed, "elsewhere", &key));
    try testing.expectError(error.AuthenticationFailed, cipher.unseal(&message, &sealed, "place", &@splat(8)));
    try cipher.unseal(&message, &sealed, "place", &key);
}
