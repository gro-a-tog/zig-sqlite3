// SPDX-License-Identifier: GPL-3.0-or-later

//! A struct of values binds by name, so a field whose name is misspelled
//! leaves its parameter without a value.

const sqlite = @import("sqlite");

export fn addNote(insert: *const sqlite.query.Statement("INSERT INTO note (id, body) VALUES (:id, :body)"), id: i64) void {
    insert.exec(.{ .id = id, .bdy = "Buy milk" }, null) catch {};
}
