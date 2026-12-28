// SPDX-License-Identifier: MIT

//! Processes that share one encrypted database, whose files are on the
//! disk of the system. Each is a `test/connection.zig`.

const std = @import("std");
const options = @import("build_options");
const testing = std.testing;
const mem = std.mem;
const io = testing.io;

const Connection = struct {
    child: std.process.Child,
    in: std.Io.File.Writer,
    out: std.Io.File.Reader,
    in_buffer: [4096]u8,
    out_buffer: [4096]u8,

    fn open(connection: *Connection, path: []const u8) !void {
        connection.child = try std.process.spawn(io, .{
            .argv = &.{ options.connection, path, "0123456789abcdef0123456789abcdef" },
            .stdin = .pipe,
            .stdout = .pipe,
        });
        connection.in = connection.child.stdin.?.writerStreaming(io, &connection.in_buffer);
        connection.out = connection.child.stdout.?.readerStreaming(io, &connection.out_buffer);
    }

    /// Closes the database and waits for the process.
    fn close(connection: *Connection) !void {
        connection.child.stdin.?.close(io);
        connection.child.stdin = null;
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try connection.child.wait(io));
    }

    /// Hands the process SQL to run, and does not wait for it.
    fn send(connection: *Connection, comptime sql: []const u8, args: anytype) !void {
        try connection.in.interface.print(sql ++ "\n", args);
        try connection.in.interface.flush();
    }

    fn expect(connection: *Connection, expected: []const u8) !void {
        try testing.expectEqualStrings(expected, (try connection.out.interface.takeDelimiter('\n')).?);
    }

    fn run(connection: *Connection, comptime sql: []const u8, args: anytype, expected: []const u8) !void {
        try connection.send(sql, args);
        try connection.expect(expected);
    }
};

const Directory = struct {
    tmp: testing.TmpDir,
    buffer: [128]u8,

    fn path(directory: *Directory) ![]const u8 {
        return mem.print(&directory.buffer, ".zig-cache/tmp/{s}/shared.db", .{&directory.tmp.sub_path});
    }
};

test "a process sees what another wrote to a log that it started again" {
    var directory: Directory = .{ .tmp = testing.tmpDir(.{}), .buffer = undefined };
    defer directory.tmp.cleanup();
    const path = try directory.path();
    var writer: Connection = undefined;
    try writer.open(path);
    defer writer.child.kill(io);
    try writer.run("PRAGMA journal_mode = WAL; CREATE TABLE a (n); INSERT INTO a VALUES (0); CREATE TABLE b (n); INSERT INTO b VALUES (0)", .{}, "ok");
    var reader: Connection = undefined;
    try reader.open(path);
    defer reader.child.kill(io);
    try writer.run("PRAGMA wal_checkpoint(TRUNCATE); UPDATE a SET n = 1", .{}, "ok");
    try reader.run("SELECT n FROM a", .{}, "1");
    try writer.run("PRAGMA wal_checkpoint(RESTART); UPDATE a SET n = 2", .{}, "ok");
    try reader.run("SELECT n FROM a", .{}, "2");
    try reader.run("UPDATE a SET n = n + 10", .{}, "ok");
    try writer.run("SELECT n FROM a", .{}, "12");

    // The process that closes last copies the log into the database.
    try writer.run("PRAGMA wal_checkpoint(TRUNCATE); UPDATE a SET n = 3", .{}, "ok");
    try reader.run("SELECT n FROM a", .{}, "3");
    try writer.run("PRAGMA wal_checkpoint(RESTART); UPDATE b SET n = 4", .{}, "ok");
    try writer.close();
    try reader.close();
    var after: Connection = undefined;
    try after.open(path);
    defer after.child.kill(io);
    try after.run("SELECT n FROM a", .{}, "3");
    try after.run("SELECT n FROM b", .{}, "4");
    try after.run("PRAGMA integrity_check", .{}, "ok");
    try after.close();
}
