// SPDX-License-Identifier: GPL-3.0-or-later

//! Checks that the programs under `examples/` use only the Zig layer.
//!
//! The Zig layer exists so that calling code holds no pointer to a C object
//! and never casts one. The examples are that calling code, so anything
//! below found in one of them is a hole in the layer, not in the example.

const std = @import("std");
const build_options = @import("build_options");

const testing = std.testing;

/// What calling code must never need.
const forbidden = [_][]const u8{
    "@ptrCast",
    "@alignCast",
    "@constCast",
    "@intFromPtr",
    "anyopaque",
    "[*c]",
};

fn isIdentifierByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

/// True when `line` reaches into the raw layer: it uses a declaration called
/// `c`, as in `c.sqlite3_step` or `sqlite.c`.
fn reachesIntoC(line: []const u8) bool {
    for (line, 0..) |byte, i| {
        if (byte != 'c') continue;
        const before: u8 = if (i == 0) ' ' else line[i - 1];
        const after: u8 = if (i + 1 == line.len) ' ' else line[i + 1];
        if (isIdentifierByte(before) or isIdentifierByte(after)) continue;
        if (before == '.' or after == '.') return true;
    }
    return false;
}

test reachesIntoC {
    try testing.expect(reachesIntoC("    _ = c.sqlite3_step(statement.handle);"));
    try testing.expect(reachesIntoC("const raw = sqlite.c;"));
    try testing.expect(reachesIntoC("sqlite.c.sqlite3_close(db.handle);"));
    try testing.expect(reachesIntoC("_ = @import(\"sqlite\").c.SQLITE_OK;"));
    try testing.expect(!reachesIntoC("const db: sqlite.Database = try .open(path, .{}, &diagnostics);"));
    try testing.expect(!reachesIntoC("while (try select.step(&diagnostics)) {"));
    try testing.expect(!reachesIntoC("// and so on, etc."));
    try testing.expect(!reachesIntoC("const count = select.getColumnCount();"));
}

test "the examples use only the Zig layer" {
    try testing.expect(build_options.examples.len != 0);

    var problems: usize = 0;
    inline for (build_options.examples) |name| {
        var line_number: usize = 1;
        var lines = std.mem.splitScalar(u8, @embedFile(name), '\n');
        while (lines.next()) |line| : (line_number += 1) {
            for (forbidden) |text| {
                if (std.mem.find(u8, line, text) == null) continue;
                std.debug.print("\nexamples/{s}:{d} uses {s}:\n  {s}\n", .{ name, line_number, text, line });
                problems += 1;
            }
            if (reachesIntoC(line)) {
                std.debug.print("\nexamples/{s}:{d} reaches into the raw layer `c`:\n  {s}\n", .{ name, line_number, line });
                problems += 1;
            }
        }
    }
    if (problems != 0) return error.ExamplesNeedTheRawLayer;
}
