// SPDX-License-Identifier: GPL-3.0-or-later

//! A checked statement takes no value that no parameter of its SQL text
//! stands for.

const sqlite = @import("sqlite");

export fn addNote(insert: *const sqlite.query.Statement("INSERT INTO note (id, body) VALUES (?, ?)"), id: i64) void {
    insert.exec(.{ id, "Buy milk", 0.5 }, null) catch {};
}
