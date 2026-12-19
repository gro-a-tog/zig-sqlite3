// SPDX-License-Identifier: MIT

//! A busy handler says whether to retry with a `BusyResult`, not a `bool`.

const sqlite = @import("sqlite");

fn onBusy(count: u32) bool {
    return count < 3;
}

export fn wait(db: *const sqlite.Database) void {
    db.setBusyHandler(onBusy, {});
}
