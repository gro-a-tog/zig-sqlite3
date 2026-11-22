// SPDX-License-Identifier: GPL-3.0-or-later

//! Conversions between the types of the raw layer and the types the Zig
//! layer shows its callers. Nothing here is part of the public API.

const std = @import("std");

/// A C string as a slice, or null for NULL.
pub fn span(ptr: [*c]const u8) ?[:0]const u8 {
    if (ptr == null) return null;
    return std.mem.span(ptr);
}

/// An optional slice as the C string or NULL that C expects.
pub fn cString(text: ?[:0]const u8) [*c]const u8 {
    return if (text) |present| present.ptr else null;
}

/// A duration as the whole milliseconds SQLite counts time in. A negative
/// duration is zero, and one too long for an `int` is the longest an `int`
/// can express.
pub fn milliseconds(duration: std.Io.Duration) c_int {
    const ms = @divTrunc(duration.nanoseconds, std.time.ns_per_ms);
    return std.math.cast(c_int, @max(ms, 0)) orelse std.math.maxInt(c_int);
}

/// An index or a count as the `int` SQLite takes, or null when an `int`
/// cannot hold it.
pub fn int(n: usize) ?c_int {
    return std.math.cast(c_int, n);
}

/// A count SQLite returns as a signed integer that is never negative.
pub fn count(n: anytype) usize {
    return std.math.cast(usize, n) orelse 0;
}

const testing = std.testing;

test span {
    try testing.expectEqual(@as(?[:0]const u8, null), span(null));
    try testing.expectEqualStrings("main", span("main").?);
}

test cString {
    try testing.expect(cString(null) == null);
    try testing.expectEqualStrings("main", std.mem.span(cString("main")));
}

test milliseconds {
    try testing.expectEqual(@as(c_int, 1500), milliseconds(.fromMilliseconds(1500)));
    try testing.expectEqual(@as(c_int, 2000), milliseconds(.fromSeconds(2)));
    try testing.expectEqual(@as(c_int, 0), milliseconds(.fromNanoseconds(999_999)));
    try testing.expectEqual(@as(c_int, 0), milliseconds(.fromSeconds(-3)));
    try testing.expectEqual(@as(c_int, std.math.maxInt(c_int)), milliseconds(.max));
}

test int {
    try testing.expectEqual(@as(?c_int, 7), int(7));
    try testing.expectEqual(@as(?c_int, null), int(std.math.maxInt(usize)));
}

test count {
    try testing.expectEqual(@as(usize, 7), count(@as(c_int, 7)));
    try testing.expectEqual(@as(usize, 0), count(@as(c_int, -1)));
}
