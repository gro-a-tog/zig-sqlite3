// SPDX-License-Identifier: GPL-3.0-or-later

//! Text that `Iterator.next` reads belongs to the statement, so a row cannot
//! hold it as bytes the caller may change. `nextAlloc` gives a copy.

const sqlite = @import("sqlite");

const Note = struct { body: []u8 };

export fn countNotes(select: *const sqlite.query.Statement("SELECT body FROM note")) usize {
    var notes = select.iterate(Note, .{}) catch return 0;
    var count: usize = 0;
    while (notes.next(null) catch null) |_| count += 1;
    return count;
}
