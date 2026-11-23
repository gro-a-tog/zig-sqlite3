// SPDX-License-Identifier: GPL-3.0-or-later

//! A row reads each column into a value that a column can hold, and no
//! column holds a pointer to an integer.

const sqlite = @import("sqlite");

export fn readId(select: *const sqlite.query.Statement("SELECT id FROM note")) i64 {
    const note = select.readOne(struct { id: *const i64 }, .{}, null) catch return 0;
    return if (note) |found| found.id.* else 0;
}
