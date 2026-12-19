// SPDX-License-Identifier: MIT

//! `Statement.bind` binds values, not pointers to them, unless the pointer
//! is text.

const sqlite = @import("sqlite");

export fn bindId(statement: *const sqlite.Statement, id: *const i64) void {
    statement.bind(1, id) catch {};
}
