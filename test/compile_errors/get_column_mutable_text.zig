// SPDX-License-Identifier: GPL-3.0-or-later

//! Text read from a column belongs to the statement, so the caller cannot
//! get it as bytes it may change.

const sqlite = @import("sqlite");

export fn readName(statement: *const sqlite.Statement) usize {
    const name = statement.getColumn([]u8, 0) catch return 0;
    return name.len;
}
