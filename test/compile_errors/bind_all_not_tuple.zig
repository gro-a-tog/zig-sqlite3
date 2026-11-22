// SPDX-License-Identifier: GPL-3.0-or-later

//! `Statement.bindAll` takes the values as a tuple, even when there is one.

const sqlite = @import("sqlite");

export fn bindOne(statement: *const sqlite.Statement) void {
    statement.bindAll(5) catch {};
}
