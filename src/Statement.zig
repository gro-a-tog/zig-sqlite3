// SPDX-License-Identifier: GPL-3.0-or-later

//! A compiled SQL statement. `sqlite3_stmt`. `Database.prepare` makes one.
//!
//! A `Statement` is one pointer wide. Copy it freely: every copy names the
//! same statement, and `finalize` ends it for all of them. A statement
//! belongs to its connection, and the rules for threads are the
//! connection's.
//!
//! Bind values to the parameters, step through the rows, and read the
//! columns of each row:
//!
//!     const select = try db.prepare("SELECT id, body FROM note WHERE id > ?1", .{}, &diagnostics);
//!     defer select.finalize();
//!     try select.bindAll(.{after});
//!     while (try select.step(&diagnostics)) {
//!         const note = try select.getRow(struct { id: i64, body: []const u8 });
//!         std.log.info("{d}: {s}", .{ note.id, note.body });
//!     }
//!
//! Parameters count from 1, as `?1` does in SQL. Columns count from 0.
//! Text and blobs that a getter returns belong to the statement and stay
//! valid until it steps, resets or finalizes.

const Statement = @This();

const std = @import("std");
const c = @import("c");
const sqlite = @import("sqlite.zig");
const convert = @import("convert.zig");
const result = @import("result.zig");

const Database = sqlite.Database;
const Diagnostics = sqlite.Diagnostics;
const Error = sqlite.Error;

/// The C object. Only code that hands the statement to other C code needs
/// it.
handle: *c.sqlite3_stmt,

/// What `getColumn` and `getRow` fail with.
pub const ColumnError = error{
    /// The column holds another datatype than the type asked for, or NULL
    /// where the type is not optional. For `getRow`, the row may instead
    /// have another number of columns than the struct has fields.
    TypeMismatch,
    /// The integer does not fit the integer type asked for.
    Overflow,
    /// The text names no member of the enum asked for.
    InvalidEnumTag,
    /// SQLite ran out of memory while it converted the value.
    OutOfMemory,
};

/// Frees the statement. Wraps `sqlite3_finalize`.
///
/// C's function repeats the error of the latest `step`, which `step` has
/// already returned.
pub fn finalize(statement: Statement) void {
    _ = c.sqlite3_finalize(statement.handle);
}

/// Makes the statement ready to run again from the start. The bindings
/// stay. Wraps `sqlite3_reset`.
///
/// C's function repeats the error of the latest `step`, which `step` has
/// already returned.
pub fn reset(statement: Statement) void {
    _ = c.sqlite3_reset(statement.handle);
}

/// Sets every parameter to NULL. Wraps `sqlite3_clear_bindings`.
pub fn clearBindings(statement: Statement) void {
    _ = c.sqlite3_clear_bindings(statement.handle);
}

/// Runs the statement to its next row. True when a row is ready to read,
/// false when the statement is done. Call `reset` to run it again. Wraps
/// `sqlite3_step`.
pub fn step(statement: Statement, diagnostics: ?*Diagnostics) Error!bool {
    const code = c.sqlite3_step(statement.handle);
    return switch (code) {
        c.SQLITE_ROW => true,
        c.SQLITE_DONE => false,
        else => result.fail(diagnostics, c.sqlite3_db_handle(statement.handle), code),
    };
}

/// Binds NULL to the parameter at `index`. Wraps `sqlite3_bind_null`.
pub fn bindNull(statement: Statement, index: usize) Error!void {
    return result.check(c.sqlite3_bind_null(statement.handle, try parameter(index)));
}

/// Binds an integer to the parameter at `index`. Wraps
/// `sqlite3_bind_int64`.
pub fn bindInt(statement: Statement, index: usize, value: i64) Error!void {
    return result.check(c.sqlite3_bind_int64(statement.handle, try parameter(index), value));
}

/// Binds a floating-point number to the parameter at `index`. Wraps
/// `sqlite3_bind_double`.
pub fn bindFloat(statement: Statement, index: usize, value: f64) Error!void {
    return result.check(c.sqlite3_bind_double(statement.handle, try parameter(index), value));
}

/// Binds UTF-8 text to the parameter at `index`. SQLite copies it. Wraps
/// `sqlite3_bind_text64`, with `SQLITE_UTF8` and the `sqlite3_destructor_type`
/// `SQLITE_TRANSIENT`, which asks SQLite for the copy.
pub fn bindText(statement: Statement, index: usize, text: []const u8) Error!void {
    return result.check(c.sqlite3_bind_text64(statement.handle, try parameter(index), text.ptr, text.len, c.SQLITE_TRANSIENT, c.SQLITE_UTF8));
}

/// Binds bytes as a BLOB to the parameter at `index`. SQLite copies them,
/// as `bindText` asks it to. Wraps `sqlite3_bind_blob64`.
pub fn bindBlob(statement: Statement, index: usize, bytes: []const u8) Error!void {
    return result.check(c.sqlite3_bind_blob64(statement.handle, try parameter(index), bytes.ptr, bytes.len, c.SQLITE_TRANSIENT));
}

/// Binds a BLOB of `len` zero bytes to the parameter at `index`, without
/// allocating them. Wraps `sqlite3_bind_zeroblob64`.
pub fn bindZeroBlob(statement: Statement, index: usize, len: u64) Error!void {
    return result.check(c.sqlite3_bind_zeroblob64(statement.handle, try parameter(index), len));
}

/// Binds `value` to the parameter at `index`, choosing the C function by
/// the type of `value`:
///
/// | Type | Binds |
/// |---|---|
/// | `bool` | the integer 0 or 1 |
/// | an integer type that fits `i64`, `comptime_int` | an integer |
/// | `f32`, `f64`, `comptime_float` | a floating-point number |
/// | `[]const u8`, `[:0]const u8`, a string literal | text |
/// | `sqlite.Blob` | a BLOB |
/// | an exhaustive enum | the name of its tag, as text |
/// | `?T` | NULL, or `T` |
/// | `@TypeOf(null)` | NULL |
///
/// Any other type does not compile. `u64` and `usize` do not either,
/// because an integer column holds an `i64`. Cast such a value first.
pub fn bind(statement: Statement, index: usize, value: anytype) Error!void {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .null => return statement.bindNull(index),
        .optional => return if (value) |present| statement.bind(index, present) else statement.bindNull(index),
        .bool => return statement.bindInt(index, @intFromBool(value)),
        .comptime_int => return statement.bindInt(index, value),
        .int => |info| {
            const fits = switch (info.signedness) {
                .signed => info.bits <= 64,
                .unsigned => info.bits < 64,
            };
            if (!fits) @compileError("Statement.bind cannot bind a " ++ @typeName(T) ++ ", which may not fit an i64; cast it to i64 first");
            return statement.bindInt(index, value);
        },
        .float, .comptime_float => return statement.bindFloat(index, value),
        .@"enum" => |info| {
            if (info.mode != .exhaustive) @compileError("Statement.bind cannot bind the open enum " ++ @typeName(T) ++ ", whose values may have no name");
            return statement.bindText(index, @tagName(value));
        },
        .@"struct" => if (T == sqlite.Blob) return statement.bindBlob(index, value.bytes),
        .pointer => if (comptime isText(T)) return statement.bindText(index, value),
        else => {},
    }
    @compileError("Statement.bind cannot bind a " ++ @typeName(T));
}

/// Binds each value of the tuple `values` to the parameter of its position,
/// starting at 1, the way `bind` binds one. `.{ id, "text" }` binds `id` to
/// `?1` and "text" to `?2`.
pub fn bindAll(statement: Statement, values: anytype) Error!void {
    const info = @typeInfo(@TypeOf(values));
    if (info != .@"struct" or !info.@"struct".is_tuple) {
        @compileError("Statement.bindAll takes a tuple, found " ++ @typeName(@TypeOf(values)));
    }
    inline for (values, 1..) |value, index| try statement.bind(index, value);
}

/// The number of the highest parameter. Wraps
/// `sqlite3_bind_parameter_count`.
pub fn getParameterCount(statement: Statement) usize {
    return convert.count(c.sqlite3_bind_parameter_count(statement.handle));
}

/// The name of the parameter at `index`, with its prefix, such as ":id" or
/// "?2". Null for a nameless `?` and past the last parameter. Wraps
/// `sqlite3_bind_parameter_name`.
pub fn getParameterName(statement: Statement, index: usize) ?[:0]const u8 {
    return convert.span(c.sqlite3_bind_parameter_name(statement.handle, convert.int(index) orelse return null));
}

/// The index of the parameter named `name`, with its prefix, or null when
/// the statement has none of that name. Wraps
/// `sqlite3_bind_parameter_index`.
pub fn getParameterIndex(statement: Statement, name: [:0]const u8) ?usize {
    const index = c.sqlite3_bind_parameter_index(statement.handle, name);
    return if (index == 0) null else convert.count(index);
}

/// The number of columns in a row of the statement's result, 0 for a
/// statement that returns no rows. Wraps `sqlite3_column_count`.
pub fn getColumnCount(statement: Statement) usize {
    return convert.count(c.sqlite3_column_count(statement.handle));
}

/// The number of columns in the current row, 0 when no row is ready. Wraps
/// `sqlite3_data_count`.
pub fn getDataCount(statement: Statement) usize {
    return convert.count(c.sqlite3_data_count(statement.handle));
}

/// The name of the column at `index`: its AS name, or a name SQLite makes
/// up. Wraps `sqlite3_column_name`.
pub fn getColumnName(statement: Statement, index: usize) error{OutOfMemory}![:0]const u8 {
    std.debug.assert(index < statement.getColumnCount());
    return convert.span(c.sqlite3_column_name(statement.handle, @intCast(index))) orelse error.OutOfMemory;
}

/// The type the table declares for the column at `index`, such as
/// "INTEGER", or null when the column is an expression. Wraps
/// `sqlite3_column_decltype`.
pub fn getColumnDeclaredType(statement: Statement, index: usize) ?[:0]const u8 {
    std.debug.assert(index < statement.getColumnCount());
    return convert.span(c.sqlite3_column_decltype(statement.handle, @intCast(index)));
}

/// The datatype of the value in the column at `index` of the current row.
/// Read it before a getter that converts the value, such as
/// `getColumnText` on an integer. Wraps `sqlite3_column_type`.
pub fn getColumnType(statement: Statement, index: usize) sqlite.Datatype {
    std.debug.assert(index < statement.getDataCount());
    return @fromBackingInt(c.sqlite3_column_type(statement.handle, @intCast(index)));
}

/// The value in the column at `index` as an integer. SQLite converts
/// another datatype, and NULL is 0. Wraps `sqlite3_column_int64`.
pub fn getColumnInt(statement: Statement, index: usize) i64 {
    std.debug.assert(index < statement.getDataCount());
    return c.sqlite3_column_int64(statement.handle, @intCast(index));
}

/// The value in the column at `index` as a floating-point number. SQLite
/// converts another datatype, and NULL is 0. Wraps `sqlite3_column_double`.
pub fn getColumnFloat(statement: Statement, index: usize) f64 {
    std.debug.assert(index < statement.getDataCount());
    return c.sqlite3_column_double(statement.handle, @intCast(index));
}

/// The value in the column at `index` as text, or null for NULL. SQLite
/// converts an integer, a number or a blob to text. Wraps
/// `sqlite3_column_text`, and reads the length with `sqlite3_column_bytes`.
pub fn getColumnText(statement: Statement, index: usize) error{OutOfMemory}!?[:0]const u8 {
    std.debug.assert(index < statement.getDataCount());
    const n: c_int = @intCast(index);
    const text = c.sqlite3_column_text(statement.handle, n);
    if (text == null) {
        if (c.sqlite3_errcode(c.sqlite3_db_handle(statement.handle)) == c.SQLITE_NOMEM) return error.OutOfMemory;
        return null;
    }
    const len = convert.count(c.sqlite3_column_bytes(statement.handle, n));
    return text[0..len :0];
}

/// The value in the column at `index` as bytes, or null for NULL. SQLite
/// converts an integer or a number to its text. Wraps
/// `sqlite3_column_blob`. Wraps `sqlite3_column_bytes` for the length.
pub fn getColumnBlob(statement: Statement, index: usize) error{OutOfMemory}!?[]const u8 {
    std.debug.assert(index < statement.getDataCount());
    const n: c_int = @intCast(index);
    if (c.sqlite3_column_type(statement.handle, n) == c.SQLITE_NULL) return null;
    const blob = c.sqlite3_column_blob(statement.handle, n);
    const len = convert.count(c.sqlite3_column_bytes(statement.handle, n));
    const start = blob orelse {
        // SQLite returns a null pointer for a blob of no bytes.
        if (len == 0 and c.sqlite3_errcode(c.sqlite3_db_handle(statement.handle)) != c.SQLITE_NOMEM) return "";
        return error.OutOfMemory;
    };
    const bytes: [*]const u8 = @ptrCast(start);
    return bytes[0..len];
}

/// The value in the column at `index` as a `T`, without converting its
/// datatype. The types are those `bind` takes, read back:
///
/// | Type | Reads |
/// |---|---|
/// | `bool` | an integer, true unless 0 |
/// | an integer type | an integer that fits it, or fails with `error.Overflow` |
/// | `f32`, `f64` | a floating-point number or an integer |
/// | `[]const u8`, `[:0]const u8` | text, which belongs to the statement |
/// | `sqlite.Blob` | a BLOB, which belongs to the statement |
/// | an enum | text that names one of its tags |
/// | `?T` | NULL as null, or `T` |
///
/// Another datatype, and NULL for a type that is not optional, fail with
/// `error.TypeMismatch`.
pub fn getColumn(statement: Statement, comptime T: type, index: usize) ColumnError!T {
    const datatype = statement.getColumnType(index);
    if (@typeInfo(T) == .optional) {
        if (datatype == .null) return null;
        return try statement.getColumn(@typeInfo(T).optional.child, index);
    }
    switch (@typeInfo(T)) {
        .bool => {
            if (datatype != .integer) return error.TypeMismatch;
            return statement.getColumnInt(index) != 0;
        },
        .int => {
            if (datatype != .integer) return error.TypeMismatch;
            return std.math.cast(T, statement.getColumnInt(index)) orelse error.Overflow;
        },
        .float => switch (datatype) {
            .float, .integer => return @floatCast(statement.getColumnFloat(index)),
            else => return error.TypeMismatch,
        },
        .@"enum" => {
            if (datatype != .text) return error.TypeMismatch;
            const text = (try statement.getColumnText(index)).?;
            return std.meta.stringToEnum(T, text) orelse error.InvalidEnumTag;
        },
        .@"struct" => if (T == sqlite.Blob) {
            if (datatype != .blob) return error.TypeMismatch;
            return .{ .bytes = (try statement.getColumnBlob(index)).? };
        },
        .pointer => if (comptime isText(T) and !isMutable(T)) {
            if (datatype != .text) return error.TypeMismatch;
            return (try statement.getColumnText(index)).?;
        },
        else => {},
    }
    @compileError("Statement.getColumn cannot read a " ++ @typeName(T));
}

/// The current row as a `T`, a struct whose fields read the columns in
/// order, each the way `getColumn` reads it. Its text and blobs belong to
/// the statement. A row with another number of columns than `T` has fields
/// fails with `error.TypeMismatch`, in every build mode.
pub fn getRow(statement: Statement, comptime T: type) ColumnError!T {
    const info = switch (@typeInfo(T)) {
        .@"struct" => |info| info,
        else => @compileError("Statement.getRow reads a row into a struct, found " ++ @typeName(T)),
    };
    if (info.field_names.len != statement.getDataCount()) return error.TypeMismatch;
    var row: T = undefined;
    inline for (info.field_names, info.field_types, 0..) |name, Field, index| {
        @field(row, name) = try statement.getColumn(Field, index);
    }
    return row;
}

/// The SQL text the statement was compiled from. Wraps `sqlite3_sql`.
pub fn getSql(statement: Statement) [:0]const u8 {
    return convert.span(c.sqlite3_sql(statement.handle)) orelse "";
}

/// The SQL text with the bound values in place of the parameters, in
/// memory from `allocator` that the caller frees. Wraps
/// `sqlite3_expanded_sql`, and frees what SQLite allocated.
///
/// The text holds the values, which may be secret, so keep it out of logs
/// that others read.
pub fn expandSqlAlloc(statement: Statement, allocator: std.mem.Allocator) error{OutOfMemory}![:0]u8 {
    const expanded = c.sqlite3_expanded_sql(statement.handle);
    if (expanded == null) return error.OutOfMemory;
    defer c.sqlite3_free(expanded);
    return allocator.dupeSentinel(u8, std.mem.span(expanded), 0);
}

/// Whether the statement leaves the database as it is. Wraps
/// `sqlite3_stmt_readonly`.
pub fn isReadOnly(statement: Statement) bool {
    return c.sqlite3_stmt_readonly(statement.handle) != 0;
}

/// Whether the statement has stepped and is not yet done or reset. Wraps
/// `sqlite3_stmt_busy`.
pub fn isBusy(statement: Statement) bool {
    return c.sqlite3_stmt_busy(statement.handle) != 0;
}

/// The connection the statement belongs to. Wraps `sqlite3_db_handle`.
pub fn getDatabase(statement: Statement) Database {
    return .{ .handle = c.sqlite3_db_handle(statement.handle).? };
}

/// `index` as the `int` that SQLite takes for a parameter.
fn parameter(index: usize) Error!c_int {
    return convert.int(index) orelse error.OutOfRange;
}

/// Whether `T` is a pointer to bytes that coerces to `[]const u8`.
fn isText(comptime T: type) bool {
    const pointer = @typeInfo(T).pointer;
    return switch (pointer.size) {
        .slice => pointer.child == u8,
        .one => switch (@typeInfo(pointer.child)) {
            .array => |array| array.child == u8,
            else => false,
        },
        .many, .c => false,
    };
}

/// Whether `T` is a pointer to bytes the caller may change, which a getter
/// that returns the statement's bytes cannot give.
fn isMutable(comptime T: type) bool {
    return !@typeInfo(T).pointer.attrs.@"const";
}

const testing = std.testing;

/// A connection to a new database in memory with the table `t`, for a test.
fn openTable() !Database {
    const db: Database = try .open(":memory:", .{}, null);
    errdefer db.close();
    try db.exec("CREATE TABLE t (i INTEGER, f REAL, s TEXT, b BLOB)", null);
    return db;
}

test "the C wrappers bind and read each datatype" {
    const db = try openTable();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();

    const insert = try db.prepare("INSERT INTO t VALUES (?1, ?2, ?3, ?4)", .{}, &diagnostics);
    defer insert.finalize();
    try testing.expectEqual(@as(usize, 4), insert.getParameterCount());
    try testing.expect(!insert.isReadOnly());
    try insert.bindInt(1, -7);
    try insert.bindFloat(2, 2.5);
    try insert.bindText(3, "zwölf");
    try insert.bindBlob(4, &.{ 0, 1, 2 });
    try testing.expect(!try insert.step(&diagnostics));
    insert.reset();
    insert.clearBindings();
    try insert.bindZeroBlob(4, 3);
    try insert.bindNull(3);
    try testing.expect(!try insert.step(&diagnostics));
    insert.reset();
    try testing.expectError(error.OutOfRange, insert.bindInt(5, 0));
    try testing.expectError(error.OutOfRange, insert.bindInt(std.math.maxInt(usize), 0));

    const select = try db.prepare("SELECT i, f, s, b FROM t ORDER BY rowid", .{}, &diagnostics);
    defer select.finalize();
    try testing.expect(select.isReadOnly());
    try testing.expectEqual(@as(usize, 4), select.getColumnCount());
    try testing.expectEqual(@as(usize, 0), select.getDataCount());
    try testing.expectEqualStrings("s", try select.getColumnName(2));
    try testing.expectEqualStrings("TEXT", select.getColumnDeclaredType(2).?);

    try testing.expect(try select.step(&diagnostics));
    try testing.expect(select.isBusy());
    try testing.expectEqual(@as(usize, 4), select.getDataCount());
    try testing.expectEqual(sqlite.Datatype.integer, select.getColumnType(0));
    try testing.expectEqual(@as(i64, -7), select.getColumnInt(0));
    try testing.expectEqual(sqlite.Datatype.float, select.getColumnType(1));
    try testing.expectEqual(@as(f64, 2.5), select.getColumnFloat(1));
    try testing.expectEqualStrings("zwölf", (try select.getColumnText(2)).?);
    try testing.expectEqualSlices(u8, &.{ 0, 1, 2 }, (try select.getColumnBlob(3)).?);

    try testing.expect(try select.step(&diagnostics));
    try testing.expectEqual(sqlite.Datatype.null, select.getColumnType(0));
    try testing.expectEqual(@as(?[:0]const u8, null), try select.getColumnText(2));
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, (try select.getColumnBlob(3)).?);
    try testing.expect(!try select.step(&diagnostics));
    try testing.expect(!select.isBusy());
}

test "an empty blob is empty, not NULL" {
    const db = try openTable();
    defer db.close();
    try db.exec("INSERT INTO t (b) VALUES (x'')", null);
    const select = try db.prepare("SELECT b FROM t", .{}, null);
    defer select.finalize();
    try testing.expect(try select.step(null));
    try testing.expectEqual(sqlite.Datatype.blob, select.getColumnType(0));
    try testing.expectEqualStrings("", (try select.getColumnBlob(0)).?);
    try testing.expectEqualStrings("", (try select.getColumn(sqlite.Blob, 0)).bytes);
}

const Direction = enum { incoming, outgoing };

test "bind and getColumn by type" {
    const db = try openTable();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();

    const insert = try db.prepare("INSERT INTO t VALUES (?, ?, ?, ?)", .{}, &diagnostics);
    defer insert.finalize();
    const no_text: ?[]const u8 = null;
    try insert.bindAll(.{ @as(u32, 4_000_000_000), @as(f32, 0.5), "text", sqlite.Blob{ .bytes = "\x00\xff" } });
    _ = try insert.step(&diagnostics);
    insert.reset();
    try insert.bindAll(.{ true, 3, Direction.outgoing, null });
    _ = try insert.step(&diagnostics);
    insert.reset();
    try insert.bindAll(.{ @as(?i64, null), 1.25, no_text, @as(?sqlite.Blob, null) });
    _ = try insert.step(&diagnostics);

    const select = try db.prepare("SELECT i, f, s, b FROM t ORDER BY rowid", .{}, &diagnostics);
    defer select.finalize();

    try testing.expect(try select.step(&diagnostics));
    try testing.expectEqual(@as(u32, 4_000_000_000), try select.getColumn(u32, 0));
    try testing.expectError(error.Overflow, select.getColumn(i32, 0));
    try testing.expectEqual(@as(f32, 0.5), try select.getColumn(f32, 1));
    try testing.expectEqualStrings("text", try select.getColumn([]const u8, 2));
    try testing.expectEqualStrings("text", try select.getColumn([:0]const u8, 2));
    try testing.expectEqualSlices(u8, "\x00\xff", (try select.getColumn(sqlite.Blob, 3)).bytes);
    try testing.expectError(error.TypeMismatch, select.getColumn([]const u8, 3));
    try testing.expectError(error.TypeMismatch, select.getColumn(sqlite.Blob, 2));
    try testing.expectError(error.TypeMismatch, select.getColumn(i64, 2));
    try testing.expectError(error.InvalidEnumTag, select.getColumn(Direction, 2));

    try testing.expect(try select.step(&diagnostics));
    try testing.expectEqual(true, try select.getColumn(bool, 0));
    try testing.expectEqual(@as(f64, 3), try select.getColumn(f64, 1));
    try testing.expectEqual(Direction.outgoing, try select.getColumn(Direction, 2));
    try testing.expectEqual(@as(?sqlite.Blob, null), try select.getColumn(?sqlite.Blob, 3));
    try testing.expectError(error.TypeMismatch, select.getColumn(sqlite.Blob, 3));

    try testing.expect(try select.step(&diagnostics));
    try testing.expectEqual(@as(?i64, null), try select.getColumn(?i64, 0));
    try testing.expectError(error.TypeMismatch, select.getColumn(i64, 0));
    try testing.expectEqual(@as(?[]const u8, null), try select.getColumn(?[]const u8, 2));
}

test getRow {
    const db = try openTable();
    defer db.close();
    try db.exec("INSERT INTO t VALUES (1, 0.5, 'incoming', NULL)", null);
    const select = try db.prepare("SELECT i, f, s, b FROM t", .{}, null);
    defer select.finalize();
    try testing.expect(try select.step(null));
    const row = try select.getRow(struct { id: i64, weight: f64, direction: Direction, data: ?sqlite.Blob });
    try testing.expectEqual(@as(i64, 1), row.id);
    try testing.expectEqual(@as(f64, 0.5), row.weight);
    try testing.expectEqual(Direction.incoming, row.direction);
    try testing.expectEqual(@as(?sqlite.Blob, null), row.data);
    // A struct with another number of fields than the row has columns fails.
    try testing.expectError(error.TypeMismatch, select.getRow(struct { id: i64, weight: f64 }));
    try testing.expectError(error.TypeMismatch, select.getRow(struct { id: i64, weight: f64, direction: Direction, data: ?sqlite.Blob, extra: i64 }));
}

test "named parameters" {
    const db = try openTable();
    defer db.close();
    const insert = try db.prepare("INSERT INTO t (i, s) VALUES (:id, ?)", .{}, null);
    defer insert.finalize();
    try testing.expectEqual(@as(usize, 2), insert.getParameterCount());
    try testing.expectEqualStrings(":id", insert.getParameterName(1).?);
    try testing.expectEqual(@as(?[:0]const u8, null), insert.getParameterName(2));
    try testing.expectEqual(@as(?usize, 1), insert.getParameterIndex(":id"));
    try testing.expectEqual(@as(?usize, null), insert.getParameterIndex(":other"));
    try testing.expectEqual(@as(?[:0]const u8, null), insert.getParameterName(std.math.maxInt(usize)));
}

test "getSql, expandSqlAlloc and getDatabase" {
    const db = try openTable();
    defer db.close();
    const select = try db.prepare("SELECT s FROM t WHERE i = ?1 AND s = ?2", .{}, null);
    defer select.finalize();
    try select.bindAll(.{ 5, "it's" });
    try testing.expectEqualStrings("SELECT s FROM t WHERE i = ?1 AND s = ?2", select.getSql());
    const expanded = try select.expandSqlAlloc(testing.allocator);
    defer testing.allocator.free(expanded);
    try testing.expectEqualStrings("SELECT s FROM t WHERE i = 5 AND s = 'it''s'", expanded);
    try testing.expectEqual(db.handle, select.getDatabase().handle);
}

test "step reports a constraint with diagnostics" {
    const db = try openTable();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    try db.exec("CREATE UNIQUE INDEX t_s ON t (s)", &diagnostics);
    const insert = try db.prepare("INSERT INTO t (s) VALUES (?1)", .{}, &diagnostics);
    defer insert.finalize();
    try insert.bindAll(.{"once"});
    _ = try insert.step(&diagnostics);
    insert.reset();
    try testing.expectError(error.ConstraintFailed, insert.step(&diagnostics));
    try testing.expectEqual(sqlite.ResultCode.constraint_unique, diagnostics.code);
    try testing.expectEqualStrings("UNIQUE constraint failed: t.s", diagnostics.message);
    insert.reset();
}
