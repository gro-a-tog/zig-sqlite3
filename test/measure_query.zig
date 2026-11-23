// SPDX-License-Identifier: GPL-3.0-or-later

//! Times the statements of `sqlite.query` against the calls of the bindings
//! that do the same work, per row:
//!
//!     zig build measure-query -Doptimize=ReleaseFast
//!
//! Each case runs the same rows both ways, taking turns, in several rounds,
//! and the program prints the median time per row of each way. The database
//! is in memory, so the times are those of the calls and of SQLite, and no
//! disk takes part. The numbers hold steadier when the program stays on one
//! processor, which `taskset -c 6` in front of the command gives on Linux.

const std = @import("std");
const sqlite = @import("sqlite");

const Io = std.Io;
const query = sqlite.query;

/// How many rows each case writes or reads in a round.
const row_count = 100_000;
/// How many times each case runs each way.
const round_count = 31;

const Row = struct { id: i64, body: []const u8, weight: f64 };

const body = "But soft, what light through yonder window breaks?";

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var diagnostics: sqlite.Diagnostics = .{};
    defer diagnostics.deinit();
    errdefer std.log.err("{f}", .{diagnostics});

    const db: sqlite.Database = try .open(":memory:", .{ .flags = .{ .threading = .multi_thread } }, &diagnostics);
    defer db.close();
    try db.exec("CREATE TABLE note (id INTEGER PRIMARY KEY, body TEXT NOT NULL, weight REAL NOT NULL)", &diagnostics);

    var cases: Cases = .{ .db = db, .diagnostics = &diagnostics };
    try cases.prepare();
    defer cases.finalize();

    std.debug.print("{d} rows a round, median of {d} rounds, nanoseconds per row\n\n", .{ row_count, round_count });
    std.debug.print("{s:<24} {s:>14} {s:>14} {s:>11}\n", .{ "case", "bind and step", "sqlite.query", "difference" });
    inline for (.{ "insert", "scan", "lookup", "lookup without text", "lookup, reset after" }) |name| {
        var written: [round_count]u64 = undefined;
        var checked: [round_count]u64 = undefined;
        for (0..round_count) |round| {
            // Take turns at going first, so that neither way always runs
            // on a warmer cache.
            if (round % 2 == 0) {
                written[round] = try time(io, &cases, name, false);
                checked[round] = try time(io, &cases, name, true);
            } else {
                checked[round] = try time(io, &cases, name, true);
                written[round] = try time(io, &cases, name, false);
            }
        }
        const by_hand = median(&written);
        const by_query = median(&checked);
        const difference = (by_query - by_hand) / by_hand * 100;
        std.debug.print("{s:<24} {d:>14.1} {d:>14.1} {d:>10.1}%\n", .{ name, by_hand, by_query, difference });
    }
    std.debug.print("\nchecksum {d}\n", .{cases.checksum});
}

/// The nanoseconds that one round of the case `name` takes, by hand or with
/// `sqlite.query`.
fn time(io: Io, cases: *Cases, comptime name: []const u8, is_checked: bool) !u64 {
    // Every round of an insert starts from an empty table.
    if (comptime std.mem.eql(u8, name, "insert")) try cases.db.exec("DELETE FROM note", cases.diagnostics);
    const start: Io.Timestamp = .now(io, .awake);
    if (comptime std.mem.eql(u8, name, "insert")) {
        if (is_checked) try cases.insertChecked() else try cases.insertByHand();
    } else if (comptime std.mem.eql(u8, name, "scan")) {
        if (is_checked) try cases.scanChecked() else try cases.scanByHand();
    } else if (comptime std.mem.eql(u8, name, "lookup")) {
        if (is_checked) try cases.lookupChecked() else try cases.lookupByHand();
    } else if (comptime std.mem.eql(u8, name, "lookup without text")) {
        if (is_checked) try cases.lookupWeightChecked() else try cases.lookupWeightByHand(false);
    } else {
        // `readOne` resets a statement whose row holds no text right after
        // the read, so the calls by hand do that too.
        if (is_checked) try cases.lookupWeightChecked() else try cases.lookupWeightByHand(true);
    }
    const elapsed = start.durationTo(.now(io, .awake));
    return @intCast(elapsed.nanoseconds);
}

fn median(times: *[round_count]u64) f64 {
    std.mem.sort(u64, times, {}, std.sort.asc(u64));
    const middle: f64 = @floatFromInt(times[round_count / 2]);
    return middle / row_count;
}

/// The statements of each case, both ways.
const Cases = struct {
    db: sqlite.Database,
    diagnostics: *sqlite.Diagnostics,
    /// What the reads add up, so that no read can be left out.
    checksum: i64 = 0,

    insert: sqlite.Statement = undefined,
    select: sqlite.Statement = undefined,
    lookup: sqlite.Statement = undefined,
    lookup_weight: sqlite.Statement = undefined,

    insert_checked: query.Statement("INSERT INTO note (id, body, weight) VALUES (?{i64}, ?{text}, ?{f64})") = undefined,
    select_checked: query.Statement("SELECT id, body, weight FROM note") = undefined,
    lookup_checked: query.Statement("SELECT id, body, weight FROM note WHERE id = ?{i64}") = undefined,
    lookup_weight_checked: query.Statement("SELECT weight FROM note WHERE id = ?{i64}") = undefined,

    fn prepare(cases: *Cases) sqlite.Error!void {
        const db = cases.db;
        const flags: sqlite.Database.PrepareFlags = .{ .persistent = true };
        cases.insert = try db.prepare("INSERT INTO note (id, body, weight) VALUES (?, ?, ?)", flags, cases.diagnostics);
        cases.select = try db.prepare("SELECT id, body, weight FROM note", flags, cases.diagnostics);
        cases.lookup = try db.prepare("SELECT id, body, weight FROM note WHERE id = ?", flags, cases.diagnostics);
        cases.lookup_weight = try db.prepare("SELECT weight FROM note WHERE id = ?", flags, cases.diagnostics);
        cases.insert_checked = try .prepare(db, flags, cases.diagnostics);
        cases.select_checked = try .prepare(db, flags, cases.diagnostics);
        cases.lookup_checked = try .prepare(db, flags, cases.diagnostics);
        cases.lookup_weight_checked = try .prepare(db, flags, cases.diagnostics);
    }

    fn finalize(cases: *Cases) void {
        cases.insert.finalize();
        cases.select.finalize();
        cases.lookup.finalize();
        cases.lookup_weight.finalize();
        cases.insert_checked.finalize();
        cases.select_checked.finalize();
        cases.lookup_checked.finalize();
        cases.lookup_weight_checked.finalize();
    }

    fn insertByHand(cases: *Cases) sqlite.Error!void {
        try cases.db.exec("BEGIN", cases.diagnostics);
        for (0..row_count) |n| {
            const id: i64 = @intCast(n);
            cases.insert.reset();
            try cases.insert.bindAll(.{ id, @as([]const u8, body), @as(f64, @floatFromInt(n)) });
            _ = try cases.insert.step(cases.diagnostics);
        }
        try cases.db.exec("COMMIT", cases.diagnostics);
    }

    fn insertChecked(cases: *Cases) sqlite.Error!void {
        try cases.db.exec("BEGIN", cases.diagnostics);
        for (0..row_count) |n| {
            const id: i64 = @intCast(n);
            try cases.insert_checked.exec(.{ id, @as([]const u8, body), @as(f64, @floatFromInt(n)) }, cases.diagnostics);
        }
        try cases.db.exec("COMMIT", cases.diagnostics);
    }

    fn scanByHand(cases: *Cases) !void {
        cases.select.reset();
        while (try cases.select.step(cases.diagnostics)) {
            const row = try cases.select.getRow(Row);
            cases.add(row);
        }
    }

    fn scanChecked(cases: *Cases) !void {
        var rows = try cases.select_checked.iterate(Row, .{});
        while (try rows.next(cases.diagnostics)) |row| cases.add(row);
    }

    fn lookupByHand(cases: *Cases) !void {
        for (0..row_count) |n| {
            cases.lookup.reset();
            try cases.lookup.bindAll(.{@as(i64, @intCast(n))});
            if (try cases.lookup.step(cases.diagnostics)) cases.add(try cases.lookup.getRow(Row));
        }
        cases.lookup.reset();
    }

    fn lookupChecked(cases: *Cases) !void {
        for (0..row_count) |n| {
            if (try cases.lookup_checked.readOne(Row, .{@as(i64, @intCast(n))}, cases.diagnostics)) |row| cases.add(row);
        }
        cases.lookup_checked.reset();
    }

    fn lookupWeightByHand(cases: *Cases, is_reset_after: bool) !void {
        for (0..row_count) |n| {
            cases.lookup_weight.reset();
            try cases.lookup_weight.bindAll(.{@as(i64, @intCast(n))});
            if (try cases.lookup_weight.step(cases.diagnostics)) {
                cases.checksum +%= @intFromFloat(try cases.lookup_weight.getColumn(f64, 0));
            }
            if (is_reset_after) cases.lookup_weight.reset();
        }
        cases.lookup_weight.reset();
    }

    fn lookupWeightChecked(cases: *Cases) !void {
        for (0..row_count) |n| {
            if (try cases.lookup_weight_checked.readOne(f64, .{@as(i64, @intCast(n))}, cases.diagnostics)) |weight| {
                cases.checksum +%= @intFromFloat(weight);
            }
        }
    }

    fn add(cases: *Cases, row: Row) void {
        cases.checksum +%= row.id +% @as(i64, @intCast(row.body.len)) +% @as(i64, @intFromFloat(row.weight));
    }
};
