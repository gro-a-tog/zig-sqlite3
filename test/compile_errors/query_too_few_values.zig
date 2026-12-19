// SPDX-License-Identifier: MIT

//! A checked statement takes one value for each parameter of its SQL text.

const sqlite = @import("sqlite");

export fn addNote(insert: *const sqlite.query.Statement("INSERT INTO note (id, body) VALUES (?, ?)"), id: i64) void {
    insert.exec(.{id}, null) catch {};
}
