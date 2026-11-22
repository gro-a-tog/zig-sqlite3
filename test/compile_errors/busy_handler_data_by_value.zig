// SPDX-License-Identifier: GPL-3.0-or-later

//! A handler's data is a pointer, so that SQLite can hand it back.

const sqlite = @import("sqlite");

fn onBusy(_: u32, limit: u32) sqlite.Database.BusyResult {
    return if (limit > 0) .retry else .fail;
}

export fn wait(db: *const sqlite.Database) void {
    db.setBusyHandler(onBusy, 3);
}
