// SPDX-License-Identifier: GPL-3.0-or-later

//! `Statement.getRow` reads a row into a struct. `getColumn` reads one value.

const sqlite = @import("sqlite");

export fn readId(statement: *const sqlite.Statement) i64 {
    return statement.getRow(i64) catch 0;
}
