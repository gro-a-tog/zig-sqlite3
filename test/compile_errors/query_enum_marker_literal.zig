// SPDX-License-Identifier: GPL-3.0-or-later

//! An enum literal carries no enum type, so a typed marker that names an
//! enum cannot check it, and it does not compile there.

const sqlite = @import("sqlite");

export fn setDirection(update: *const sqlite.query.Statement("UPDATE note SET direction = ?{Direction}")) void {
    update.exec(.{.incoming}, null) catch {};
}
