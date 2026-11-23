// SPDX-License-Identifier: GPL-3.0-or-later

//! A typed marker names a type that `Statement.bind` binds, and an integer
//! column holds an `i64`.

const sqlite = @import("sqlite");

export fn findNote(select: *const sqlite.query.Statement("SELECT body FROM note WHERE id = ?{u64}"), id: u64) void {
    select.exec(.{id}, null) catch {};
}
