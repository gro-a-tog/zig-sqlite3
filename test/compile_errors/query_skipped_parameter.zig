// SPDX-License-Identifier: MIT

//! A numbered parameter may not skip a number, because no value would reach
//! the parameter it skips and SQLite would bind NULL to it.

const sqlite = @import("sqlite");

export fn findNote(select: *const sqlite.query.Statement("SELECT body FROM note WHERE id = ?2"), id: i64) void {
    select.exec(.{id}, null) catch {};
}
