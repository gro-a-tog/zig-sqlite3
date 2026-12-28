// SPDX-License-Identifier: MIT

//! One connection to an encrypted database, in a process of its own. It
//! runs each line of its input as SQL and answers with one line: the first
//! column of the first row, "ok", or the name of the error.

const std = @import("std");
const sqlite = @import("sqlite");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const db = try sqlite.encryption.open(io, args[1], args[2], .{}, null);
    defer db.close();
    db.setBusyTimeout(.fromSeconds(60));

    var in_buffer: [4096]u8 = undefined;
    var out_buffer: [4096]u8 = undefined;
    var stdin = std.Io.File.stdin().readerStreaming(io, &in_buffer);
    var stdout = std.Io.File.stdout().writerStreaming(io, &out_buffer);
    const out = &stdout.interface;
    while (try stdin.interface.takeDelimiter('\n')) |line| {
        answer(db, line, out) catch |err| switch (err) {
            error.WriteFailed => return err,
            else => {
                // Leaves no transaction open for the next line.
                db.exec("ROLLBACK", null) catch {};
                try out.print("{t}\n", .{err});
            },
        };
        try out.flush();
    }
}

fn answer(db: sqlite.Database, line: []const u8, out: *std.Io.Writer) !void {
    if (std.mem.startsWith(u8, line, "SELECT") or std.mem.startsWith(u8, line, "PRAGMA integrity_check")) {
        const statement = try db.prepare(line, .{}, null);
        defer statement.finalize();
        const text = if (try statement.step(null)) try statement.getColumnText(0) else null;
        try out.print("{s}\n", .{text orelse "null"});
    } else {
        var buffer: [1024]u8 = undefined;
        try db.exec(try std.mem.printSentinel(&buffer, "{s}", .{line}, 0), null);
        try out.writeAll("ok\n");
    }
}
