// SPDX-License-Identifier: GPL-3.0-or-later

//! A numbered parameter may not skip a number, because no value would reach
//! the parameter it skips and SQLite would bind NULL to it.

const sqlite = @import("sqlite");

export fn findNote(select: *const sqlite.query.Statement("SELECT body FROM note WHERE id = ?2"), id: i64) void {
    select.exec(.{id}, null) catch {};
}
