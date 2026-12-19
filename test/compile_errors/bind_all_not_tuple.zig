// SPDX-License-Identifier: MIT

//! `Statement.bindAll` takes the values as a tuple, even when there is one.

const sqlite = @import("sqlite");

export fn bindOne(statement: *const sqlite.Statement) void {
    statement.bindAll(5) catch {};
}
