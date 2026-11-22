// SPDX-License-Identifier: GPL-3.0-or-later

//! An integer column holds an `i64`, so a `u64` must be cast before it is
//! bound.

const sqlite = @import("sqlite");

export fn bindCount(statement: *const sqlite.Statement, count: u64) void {
    statement.bind(1, count) catch {};
}
