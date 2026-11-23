// SPDX-License-Identifier: GPL-3.0-or-later

//! Text that `one` reads belongs to the statement, so the caller cannot get
//! it as bytes it may change. `oneAlloc` gives a copy.

const sqlite = @import("sqlite");

export fn readBody(select: *const sqlite.query.Statement("SELECT body FROM note WHERE id = ?"), id: i64) usize {
    const body = select.one([]u8, .{id}, null) catch return 0;
    return if (body) |text| text.len else 0;
}
