// SPDX-License-Identifier: GPL-3.0-or-later

//! What SQLite said about a failure. A function that SQLite explains its
//! failures for takes a pointer to diagnostics last and fills them when it
//! returns an error. Start them as `.{}`, read them after a failure, and
//! free what they hold with `deinit`. One diagnostics may serve many calls,
//! and each failure replaces what they held. Null diagnostics drop the
//! explanation and keep the error.
//!
//!     var diagnostics: sqlite.Diagnostics = .{};
//!     defer diagnostics.deinit();
//!     db.exec("INSERT INTO note VALUES (NULL)", &diagnostics) catch |err| {
//!         std.log.err("cannot add the note: {f}", .{diagnostics});
//!         return err;
//!     };
//!
//! Modelled on `std.zon.parse.Diagnostics`, which `std.zon.parse.fromSlice`
//! fills when it fails, and on the diagnostics of a `GError` in our
//! zig-gobject.

const Diagnostics = @This();

const std = @import("std");
const c = @import("c");
const sqlite = @import("sqlite.zig");

/// The extended result code of the failure, such as `.constraint_unique`.
code: sqlite.ResultCode = .ok,
/// What went wrong, for a person to read, such as "UNIQUE constraint
/// failed: note.body". It is SQLite's message for the connection, the
/// description of the code when there was no connection, or a sentence of
/// these bindings when SQLite has no message.
message: [:0]const u8 = "",
/// Where the failure is in the SQL text, as a byte offset, when SQLite
/// knows it. `sqlite3_error_offset` gives it.
offset: ?usize = null,
/// The copy of `message` that SQLite allocated, which `deinit` frees with
/// `sqlite3_free`. Null when `message` is static text.
copy: ?[*:0]u8 = null,

/// Frees what the diagnostics hold. Wraps `sqlite3_free` for the message.
pub fn deinit(diagnostics: *Diagnostics) void {
    if (diagnostics.copy) |copy| c.sqlite3_free(copy);
    diagnostics.* = undefined;
}

/// Writes the message, the name of the code and its number, such as
/// "UNIQUE constraint failed: note.body (constraint_unique, code 2067)".
pub fn format(diagnostics: *const Diagnostics, w: *std.Io.Writer) std.Io.Writer.Error!void {
    const name = std.enums.tagName(sqlite.ResultCode, diagnostics.code) orelse "unknown code";
    try w.print("{s} ({s}, code {d})", .{ diagnostics.message, name, @backingInt(diagnostics.code) });
}

const testing = std.testing;

test format {
    var diagnostics: Diagnostics = .{
        .code = .constraint_unique,
        .message = "UNIQUE constraint failed: note.body",
    };
    var buffer: [128]u8 = undefined;
    try testing.expectEqualStrings(
        "UNIQUE constraint failed: note.body (constraint_unique, code 2067)",
        try std.mem.print(&buffer, "{f}", .{diagnostics}),
    );
    diagnostics.code = @fromBackingInt(0x7f00 | c.SQLITE_BUSY);
    try testing.expectEqualStrings(
        "UNIQUE constraint failed: note.body (unknown code, code 32517)",
        try std.mem.print(&buffer, "{f}", .{diagnostics}),
    );
    diagnostics.deinit();
}
