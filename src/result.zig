// SPDX-License-Identifier: GPL-3.0-or-later

//! Turns what a C function returned into an error, and fills `Diagnostics`
//! with what SQLite said about it. Nothing here is part of the public API.

const std = @import("std");
const c = @import("c");
const sqlite = @import("sqlite.zig");
const Diagnostics = @import("Diagnostics.zig");

/// Fails with the error of the result code `code`.
pub fn check(code: c_int) sqlite.Error!void {
    return codeOf(code).err();
}

/// `code` as a `ResultCode`.
pub fn codeOf(code: c_int) sqlite.ResultCode {
    return @fromBackingInt(code);
}

/// Fails with the error of the result code `code` after filling
/// `diagnostics` from the connection `db`.
pub fn checkWith(db: ?*c.sqlite3, code: c_int, diagnostics: ?*Diagnostics) sqlite.Error!void {
    if (codeOf(code).err()) |_| return else |_| return fail(diagnostics, db, code);
}

/// Fills `diagnostics` with SQLite's account of the failure `code`, which a
/// call on the connection `db` just returned, and returns its error. The
/// code becomes the connection's extended code when they agree, and the
/// message is a copy of the connection's. Without a connection the message
/// is the description of the code.
pub fn fail(diagnostics: ?*Diagnostics, db: ?*c.sqlite3, code: c_int) sqlite.Error {
    @branchHint(.cold);
    const err = errorOf(codeOf(code));
    const target = diagnostics orelse return err;

    var update: Diagnostics = .{ .code = codeOf(code), .message = codeOf(code).describe() };
    if (db) |handle| {
        const latest = codeOf(c.sqlite3_extended_errcode(handle));
        if (latest.primary() == update.code.primary()) update.code = latest;
        const copy = c.sqlite3_mprintf("%s", c.sqlite3_errmsg(handle));
        if (copy != null) {
            const message: [*:0]u8 = @ptrCast(copy);
            update.copy = message;
            update.message = std.mem.span(message);
        }
        const offset = c.sqlite3_error_offset(handle);
        if (offset >= 0) update.offset = @intCast(offset);
    }
    replace(target, update);
    return err;
}

/// Fills `diagnostics` with `code` and a sentence of these bindings, for a
/// failure that SQLite has no message for, and returns the code's error.
pub fn failWith(diagnostics: ?*Diagnostics, code: sqlite.ResultCode, message: [:0]const u8) sqlite.Error {
    @branchHint(.cold);
    if (diagnostics) |target| replace(target, .{ .code = code, .message = message });
    return errorOf(code);
}

/// The error of a code that is known to be a failure.
fn errorOf(code: sqlite.ResultCode) sqlite.Error {
    code.err() catch |err| return err;
    return error.Unexpected;
}

fn replace(target: *Diagnostics, update: Diagnostics) void {
    if (target.copy) |earlier| c.sqlite3_free(earlier);
    target.* = update;
}

const testing = std.testing;

test failWith {
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    try testing.expectEqual(error.Misuse, failWith(&diagnostics, .misuse, "the SQL text holds no statement"));
    try testing.expectEqual(sqlite.ResultCode.misuse, diagnostics.code);
    try testing.expectEqualStrings("the SQL text holds no statement", diagnostics.message);
    try testing.expectEqual(error.TooBig, failWith(null, .too_big, "too long"));
}

test "fail without a connection describes the code" {
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    try testing.expectEqual(error.OutOfMemory, fail(&diagnostics, null, c.SQLITE_NOMEM));
    try testing.expectEqualStrings("out of memory", diagnostics.message);
    try testing.expectEqual(@as(?[*:0]u8, null), diagnostics.copy);
}
