// SPDX-License-Identifier: GPL-3.0-or-later

//! A value coerces to the type that its parameter's typed marker names.

const sqlite = @import("sqlite");

export fn addNote(insert: *const sqlite.query.Statement("INSERT INTO note (id, body) VALUES (?{i64}, ?{text})")) void {
    insert.exec(.{ "seven", "Buy milk" }, null) catch {};
}
