// SPDX-License-Identifier: GPL-3.0-or-later

//! A checked statement compiles one statement, so SQL text that holds two
//! does not compile. Database.exec runs a script of several.

const sqlite = @import("sqlite");

export fn clear(clear_note: *const sqlite.query.Statement("UPDATE note SET body = ?{text}; DELETE FROM note")) void {
    clear_note.exec(.{"gone"}, null) catch {};
}
