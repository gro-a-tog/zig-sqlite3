// SPDX-License-Identifier: GPL-3.0-or-later

//! The compiler reads SQL text as SQLite's tokenizer does, so a quote left
//! open does not compile.

const sqlite = @import("sqlite");

export fn findNote(select: *const sqlite.query.Statement("SELECT body FROM note WHERE body = 'it''s")) void {
    select.exec(.{}, null) catch {};
}
