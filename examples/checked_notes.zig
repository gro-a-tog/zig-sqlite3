// SPDX-License-Identifier: GPL-3.0-or-later

//! Keeps notes in an SQLite database, as `notes.zig` does, with statements
//! whose SQL text the compiler checks:
//!
//!     zig build example-checked_notes -- notes.db "Buy milk" "Call the plumber"
//!
//! The program adds each note after the file name to the database in that
//! file, creating the file when it does not exist, and then prints every
//! note in it with its number. The name ":memory:" keeps the notes in memory
//! for one run.

const std = @import("std");
const sqlite = @import("sqlite");

const log = std.log.scoped(.notes);

const Insert = sqlite.query.Statement("INSERT INTO note (body) VALUES (?{text})");
const Select = sqlite.query.Statement("SELECT id, body FROM note ORDER BY id");

/// A row of `Select`. Its fields read the columns in order.
const Note = struct { id: i64, body: []const u8 };

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) {
        log.err("usage: {s} <database file> [<note>...]", .{args[0]});
        return 2;
    }

    var diagnostics: sqlite.Diagnostics = .{};
    defer diagnostics.deinit();
    keepNotes(init.io, args[1], args[2..], &diagnostics) catch |err| switch (err) {
        error.WriteFailed => return err,
        else => {
            log.err("{t}: {f}", .{ err, diagnostics });
            return 1;
        },
    };
    return 0;
}

fn keepNotes(io: std.Io, path: [:0]const u8, notes: []const [:0]const u8, diagnostics: *sqlite.Diagnostics) !void {
    const db: sqlite.Database = try .open(path, .{}, diagnostics);
    defer db.close();
    // Another run of the program may hold the file for a moment.
    db.setBusyTimeout(.fromSeconds(2));
    try db.exec(
        \\CREATE TABLE IF NOT EXISTS note (
        \\    id INTEGER PRIMARY KEY,
        \\    body TEXT NOT NULL,
        \\    added INTEGER NOT NULL DEFAULT (unixepoch())
        \\)
    , diagnostics);

    try addNotes(db, notes, diagnostics);

    var buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &buffer);
    const select: Select = try .prepare(db, .{}, diagnostics);
    defer select.finalize();
    var rows = try select.iterator(Note, .{});
    while (try rows.next(diagnostics)) |note| {
        try stdout.interface.print("{d}. {s}\n", .{ note.id, note.body });
    }
    try stdout.interface.flush();
}

/// Adds the notes in one transaction, so that they arrive together or not
/// at all.
fn addNotes(db: sqlite.Database, notes: []const [:0]const u8, diagnostics: *sqlite.Diagnostics) sqlite.Error!void {
    try db.exec("BEGIN IMMEDIATE", diagnostics);
    errdefer db.exec("ROLLBACK", null) catch {};
    const insert: Insert = try .prepare(db, .{}, diagnostics);
    defer insert.finalize();
    for (notes) |note| try insert.exec(.{note}, diagnostics);
    try db.exec("COMMIT", diagnostics);
}
