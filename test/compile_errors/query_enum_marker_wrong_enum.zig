// SPDX-License-Identifier: GPL-3.0-or-later

//! A typed marker that names an enum takes a value of an enum of that name,
//! and of no other enum.

const sqlite = @import("sqlite");

const Color = enum { red, green };

export fn setDirection(update: *const sqlite.query.Statement("UPDATE note SET direction = ?{Direction}")) void {
    update.exec(.{Color.red}, null) catch {};
}
