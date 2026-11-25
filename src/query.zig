// SPDX-License-Identifier: GPL-3.0-or-later AND MIT
//
// Parts of this file are ported from zig-sqlite by Vincent Rischmann,
// https://github.com/vrischmann/zig-sqlite: the syntax of typed markers and
// the names of their types, the check of the values against the parameters,
// and the reading of rows into Zig types, which zig-sqlite does in `one`,
// `oneAlloc`, `all` and `iterator` and this file in `readOne`,
// `readOneAlloc`, `readAllAlloc` and `iterate`. Those parts are under the MIT
// license, whose notice follows.
//
// Copyright (c) 2020 Vincent Rischmann <vincent@rischmann.fr>
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

//! Statements whose SQL text the compiler reads, and rows read into Zig types
//! in one call.
//!
//! `Statement` takes SQL text that is known at compile time. The compiler
//! finds the parameters in it, as SQLite would, and checks every call against
//! them. A tuple of values has one value for each parameter, and a struct has
//! one field for each named parameter. A marker may name the type of its
//! value in braces, as `?{i64}` or `:body{text}` do, and the compiler checks
//! the value against that type. SQLite never sees the braces.
//!
//!     const Insert = sqlite.query.Statement("INSERT INTO note (body) VALUES (?{text})");
//!     const insert: Insert = try .prepare(db, .{}, &diagnostics);
//!     defer insert.finalize();
//!     try insert.exec(.{"Buy milk"}, &diagnostics);
//!
//!     const Select = sqlite.query.Statement("SELECT id, body FROM note WHERE id > ?{i64}");
//!     const select: Select = try .prepare(db, .{}, &diagnostics);
//!     defer select.finalize();
//!     var notes = try select.iterate(struct { id: i64, body: []const u8 }, .{after});
//!     while (try notes.next(&diagnostics)) |note| {
//!         std.log.info("{d}: {s}", .{ note.id, note.body });
//!     }
//!
//! This layer calls only the public declarations of the bindings, and no C
//! function. SQL text that is only known at run time goes through
//! `Database.prepare`.

const std = @import("std");
const sqlite = @import("sqlite.zig");

const Allocator = std.mem.Allocator;
const Database = sqlite.Database;
const Diagnostics = sqlite.Diagnostics;
const Error = sqlite.Error;
const ColumnError = sqlite.Statement.ColumnError;

/// The errors that reading a row fails with, those of `Statement.step` and
/// of `Statement.getColumn`. A row with another number of columns than its
/// type reads fails with `error.TypeMismatch`, in every build mode.
pub const ReadError = Error || ColumnError;

/// A parameter of a statement, as SQLite numbers and names it.
pub const Parameter = struct {
    /// The name SQLite gives the parameter, with its prefix, such as ":id",
    /// "@id", "$id", or "?2" for the parameter that `?2` stands for. Null
    /// when only a bare `?` stands for it.
    name: ?[]const u8 = null,
    /// The type that a typed marker of the parameter names, such as `i64`
    /// for `?{i64}`, or null when no marker names one. A marker that names
    /// an enum, such as `?{Direction}`, gives `NamedEnum("Direction")`.
    value_type: ?type = null,
};

/// The type of a parameter whose typed marker names an enum, such as
/// `?{Direction}`. The compiler cannot reach the enum from the SQL text, so
/// the marker keeps its name, and a value binds when its type is an
/// exhaustive enum whose name is `name` or ends in `.` and `name`. The value
/// binds as the name of its tag, as `Statement.bind` binds an enum and
/// `Statement.getColumn` reads one back.
pub fn NamedEnum(comptime name: []const u8) type {
    return EnumName(name.len, name[0..name.len].*);
}

/// The type that `NamedEnum` returns, made from the bytes of the name
/// instead of a slice of them. The compiler tells the calls of a function
/// apart by their slices, so two markers of one name in the SQL text would
/// otherwise give two types.
fn EnumName(comptime len: usize, comptime name: [len]u8) type {
    return struct {
        /// The name in the braces, such as "Direction" or "Store.Trust".
        pub const enum_name: []const u8 = &name;
    };
}

/// A statement compiled from the SQL text `source`, which the compiler has
/// read. Make one with `prepare`, and end it with `finalize`.
///
/// Each run binds values to all the parameters, so a call passes one value
/// for each. A tuple binds by position, its first value to the parameter
/// SQLite numbers 1, whatever the markers are called. A struct binds by
/// name, so every parameter needs a name. A field binds every parameter
/// that has its name after the prefix, so `.id` binds `:id`, `@id` and
/// `$id`. A value whose parameter has a typed marker coerces to that type,
/// as an argument coerces to the type of a parameter of a function, and
/// binds as that type. Any other value binds the way `Statement.bind` binds
/// it.
///
/// A typed marker is a type in braces right after the marker, as in
/// `?{i64}`, `?3{text}` and `:name{?text}`. It names `bool`, an integer
/// type, `usize`, `isize`, `f16`, `f32` or `f64`, text as `text`,
/// `[]const u8` or `[]u8`, `sqlite.Blob` as `blob`, or one of them after `?`
/// for a value that may be NULL. An integer type must fit `i64` and a float
/// type must fit `f64`, because SQLite's integers are 64-bit signed integers
/// and its real numbers are doubles. So `?{u64}` and `?{f128}` do not
/// compile, and neither does `?{usize}` on a 64-bit target, where `usize`
/// is `u64`. Name `?{i64}` instead and cast the value to `i64` first, or
/// name `?{f64}` for a float.
///
/// A typed marker may also name an enum by a name that is none of those
/// above, as `?{Direction}` or `?{Store.Trust}` do. The value's type must
/// then be an exhaustive enum whose name is `Direction`, or ends in
/// `.Direction`, and it binds as the name of its tag. An enum literal such
/// as `.incoming` carries no enum type, so it does not compile there.
///
/// The compiler reads the text as SQLite's tokenizer does, so it passes over
/// strings, quoted names and comments. `prepare` checks that SQLite found the
/// same parameters. Text with more than one statement does not compile.
pub fn Statement(comptime source: []const u8) type {
    return struct {
        const Self = @This();
        const parsed = parse(source);

        /// The statement of the bindings, for what this layer does not do,
        /// such as `getColumnName`.
        statement: sqlite.Statement,

        /// The SQL text that SQLite compiles, which is `source` without the
        /// braces of its typed markers.
        pub const sql: [:0]const u8 = parsed.sql;

        /// The parameters of `sql`, the first being the one SQLite numbers 1.
        pub const parameters: []const Parameter = parsed.parameters;

        /// How compile errors name a row of the statement.
        const row_of_source = "a row of '" ++ source ++ "'";

        /// Compiles `sql` on the connection `db`, as `Database.prepare` does.
        /// It then checks that SQLite numbers and names the parameters as the
        /// compiler did, and fails with `error.Misuse` when it does not.
        pub fn prepare(db: Database, flags: Database.PrepareFlags, diagnostics: ?*Diagnostics) Error!Self {
            const statement = try db.prepare(sql, flags, diagnostics);
            errdefer statement.finalize();
            if (!isAgreed(statement)) {
                describeFailure(diagnostics, .misuse, "SQLite finds other parameters than the compiler found in '" ++ sql ++ "'");
                return error.Misuse;
            }
            return .{ .statement = statement };
        }

        /// Whether SQLite numbers and names the parameters of `statement` as
        /// `parameters` does.
        fn isAgreed(statement: sqlite.Statement) bool {
            if (statement.getParameterCount() != parameters.len) return false;
            inline for (parameters, 1..) |parameter, number| {
                const name = statement.getParameterName(number);
                if (parameter.name) |expected| {
                    if (name == null or !std.mem.eql(u8, expected, name.?)) return false;
                } else if (name != null) return false;
            }
            return true;
        }

        /// Frees the statement, as `Statement.finalize` of the bindings does.
        pub fn finalize(self: Self) void {
            self.statement.finalize();
        }

        /// Ends the current run and drops the values bound to the statement,
        /// so that SQLite frees its copies of them. Text and blobs that
        /// `readOne` or `Iterator.next` returned become invalid.
        pub fn reset(self: Self) void {
            self.statement.reset();
            self.statement.clearBindings();
        }

        /// Runs the statement to its end with `values` bound to its
        /// parameters, and passes over any rows it returns.
        pub fn exec(self: Self, values: anytype, diagnostics: ?*Diagnostics) Error!void {
            try self.bindValues(values);
            while (try self.statement.step(diagnostics)) {}
        }

        /// Runs the statement with `values` bound to its parameters and
        /// returns whether it returns a row. It steps once, reads no column,
        /// and resets the statement before it returns, so the statement holds
        /// no read transaction afterwards.
        pub fn hasRow(self: Self, values: anytype, diagnostics: ?*Diagnostics) Error!bool {
            try self.bindValues(values);
            defer self.statement.reset();
            return self.statement.step(diagnostics);
        }

        /// Runs the statement with `values` bound to its parameters and reads
        /// its first row as a `T`, or returns null when it returns no row.
        ///
        /// `T` is a struct whose fields read the columns in order, or a
        /// single value that reads the only column. Each value is read the
        /// way `Statement.getColumn` reads it, without converting its
        /// datatype. Text and blobs belong to the statement and stay valid
        /// until it runs again, resets or finalizes. Until then the statement
        /// keeps the row, and with it a read transaction. When `T` holds no
        /// text or blob, `readOne` resets the statement before it returns.
        pub fn readOne(self: Self, comptime T: type, values: anytype, diagnostics: ?*Diagnostics) ReadError!?T {
            comptime checkRow(T, .view, "readOne", row_of_source);
            try self.bindValues(values);
            if (!try self.statement.step(diagnostics)) return null;
            const row = readRow(T, self.statement, diagnostics) catch |err| {
                self.statement.reset();
                return err;
            };
            if (comptime !holdsView(T)) self.statement.reset();
            return row;
        }

        /// Like `readOne`, but copies the text and blobs of the row into
        /// memory from `allocator`, and resets the statement before it
        /// returns. The caller frees the copies.
        ///
        /// A `[]u8` field takes a copy of text or of a blob that the caller
        /// may change. Read a secret, such as a private key, into one, and
        /// wipe it with `std.crypto.secureZero` before freeing it. When the
        /// read fails partway through the row, it wipes the copies it made
        /// in `[]u8` fields that way before it frees them.
        pub fn readOneAlloc(
            self: Self,
            comptime T: type,
            allocator: Allocator,
            values: anytype,
            diagnostics: ?*Diagnostics,
        ) ReadError!?T {
            comptime checkRow(T, .copy, "readOneAlloc", row_of_source);
            try self.bindValues(values);
            defer self.statement.reset();
            if (!try self.statement.step(diagnostics)) return null;
            return try readRowAlloc(T, self.statement, allocator, diagnostics);
        }

        /// Runs the statement with `values` bound to its parameters and reads
        /// every row it returns as a `T`, as `readOne` reads the first. The
        /// slice of rows and the text and blobs in them are copies in memory
        /// from `allocator`, which the caller frees. An arena frees them
        /// together. A `[]u8` field is a copy the caller may wipe, as in
        /// `readOneAlloc`, and a failure wipes such copies in every row read
        /// so far before it frees them.
        pub fn readAllAlloc(
            self: Self,
            comptime T: type,
            allocator: Allocator,
            values: anytype,
            diagnostics: ?*Diagnostics,
        ) ReadError![]T {
            comptime checkRow(T, .copy, "readAllAlloc", row_of_source);
            try self.bindValues(values);
            var rows: std.ArrayList(T) = .empty;
            errdefer {
                for (rows.items) |row| freeRow(T, allocator, row);
                rows.deinit(allocator);
                self.statement.reset();
            }
            while (try self.statement.step(diagnostics)) {
                const row = try readRowAlloc(T, self.statement, allocator, diagnostics);
                errdefer freeRow(T, allocator, row);
                try rows.append(allocator, row);
            }
            return rows.toOwnedSlice(allocator);
        }

        /// Binds `values` to the parameters and returns an iterator over the
        /// rows of the statement, each read as a `T` as `readOne` reads the
        /// first. The iterator belongs to the statement, and the next run of
        /// the statement ends it.
        pub fn iterate(self: Self, comptime T: type, values: anytype) Error!Iterator(T) {
            comptime checkRow(T, .copy, "iterate", row_of_source);
            try self.bindValues(values);
            return .{ .statement = self.statement };
        }

        /// Resets the statement, so that it runs from the start, and binds
        /// `values` to its parameters.
        fn bindValues(self: Self, values: anytype) Error!void {
            const Values = @TypeOf(values);
            const info = switch (@typeInfo(Values)) {
                .@"struct" => |info| info,
                else => @compileError("expected a tuple or a struct of values for '" ++ source ++ "', found " ++ @typeName(Values)),
            };
            self.statement.reset();
            if (info.is_tuple) {
                if (info.field_names.len != parameters.len) {
                    @compileError(std.fmt.comptimePrint("expected {d} value{s} for '{s}', found {d}", .{
                        parameters.len, if (parameters.len == 1) "" else "s", source, info.field_names.len,
                    }));
                }
                inline for (parameters, 0..) |parameter, index| {
                    try bindParameter(self.statement, parameter, index + 1, values[index]);
                }
            } else {
                comptime checkFields(info.field_names);
                inline for (parameters, 1..) |parameter, number| {
                    const field = comptime parameter.name.?[1..];
                    try bindParameter(self.statement, parameter, number, @field(values, field));
                }
            }
        }

        /// Fails to compile unless every parameter has a name, every name
        /// has a field in `field_names`, and every field names a parameter.
        fn checkFields(comptime field_names: []const [:0]const u8) void {
            // Each loop compares every name with every other, and a
            // comparison takes as many branches as the shorter name has
            // bytes, which `source` holds all of.
            @setEvalBranchQuota(1000 + 2 * (parameters.len + field_names.len + 1) * source.len);
            for (parameters, 1..) |parameter, number| {
                const name = parameter.name orelse "?";
                if (name[0] == '?') {
                    @compileError(std.fmt.comptimePrint("expected a tuple of values for '{s}', because parameter {d} has no name", .{ source, number }));
                }
                if (!isOneOf(name[1..], field_names)) {
                    @compileError("expected a field '" ++ name[1..] ++ "' for the parameter " ++ name ++ " of '" ++ source ++ "'");
                }
            }
            for (field_names) |field| {
                const is_named = for (parameters) |parameter| {
                    const name = parameter.name orelse continue;
                    if (name[0] != '?' and std.mem.eql(u8, name[1..], field)) break true;
                } else false;
                if (!is_named) @compileError("the field '" ++ field ++ "' names no parameter of '" ++ source ++ "'");
            }
        }

        /// Binds `value` to the parameter numbered `number`, checking it
        /// against the type of the parameter's typed marker.
        fn bindParameter(statement: sqlite.Statement, comptime parameter: Parameter, comptime number: usize, value: anytype) Error!void {
            if (parameter.value_type) |Expected| {
                const Value = @TypeOf(value);
                if (comptime !coerces(Value, Expected)) {
                    @compileError("expected " ++ describeType(Expected) ++ " for parameter " ++ describeParameter(parameter, number) ++
                        " of '" ++ source ++ "', found " ++ @typeName(Value));
                }
                // An enum binds as the name of its tag, as `Statement.bind`
                // binds it.
                if (comptime namesEnum(Expected)) return statement.bind(number, value);
                return statement.bind(number, convert(Expected, value));
            }
            return statement.bind(number, value);
        }
    };
}

/// Reads the rows of a statement as `T` values, one for each call of `next`
/// or `nextAlloc`. `Statement.iterate` makes one.
pub fn Iterator(comptime T: type) type {
    return struct {
        const Self = @This();

        /// The statement whose rows it reads.
        statement: sqlite.Statement,
        /// Whether the statement has returned its last row. Stepping it again
        /// would run it again from the start, so the iterator stops.
        is_done: bool = false,

        /// The next row, or null after the last. Its text and blobs belong to
        /// the statement and stay valid until the next call.
        pub fn next(it: *Self, diagnostics: ?*Diagnostics) ReadError!?T {
            comptime checkRow(T, .view, "Iterator.next", row);
            if (!try it.step(diagnostics)) return null;
            return try readRow(T, it.statement, diagnostics);
        }

        /// The next row, or null after the last, with its text and blobs
        /// copied into memory from `allocator`. The caller frees the copies.
        /// A `[]u8` field is a copy the caller may wipe, as in
        /// `Statement.readOneAlloc`.
        pub fn nextAlloc(it: *Self, allocator: Allocator, diagnostics: ?*Diagnostics) ReadError!?T {
            comptime checkRow(T, .copy, "Iterator.nextAlloc", row);
            if (!try it.step(diagnostics)) return null;
            return try readRowAlloc(T, it.statement, allocator, diagnostics);
        }

        /// How compile errors name a row. An iterator does not know the SQL
        /// text of its statement, so they name the type of a row of fields.
        const row = if (isRow(T)) "a row of " ++ @typeName(T) else "a row";

        fn step(it: *Self, diagnostics: ?*Diagnostics) Error!bool {
            if (it.is_done) return false;
            if (try it.statement.step(diagnostics)) return true;
            it.is_done = true;
            return false;
        }
    };
}

/// Whether a read hands out text and blobs that belong to the statement, or
/// copies of them.
const Ownership = enum { view, copy };

/// Whether `T` is read as a row of several columns rather than as one value.
fn isRow(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and T != sqlite.Blob;
}

/// Fails to compile unless the function `call` can read every column of
/// `row` as a `T`. The errors name the function, the row and the field, as
/// in "a row of 'SELECT id FROM note'", because Zig reports them here and
/// only the reference trace leads to the caller.
fn checkRow(comptime T: type, comptime ownership: Ownership, comptime call: []const u8, comptime row: []const u8) void {
    if (!isRow(T)) return checkValue(T, ownership, call, row, null);
    const info = @typeInfo(T).@"struct";
    for (info.field_names, info.field_types) |name, Field| checkValue(Field, ownership, call, row, name);
}

fn checkValue(comptime T: type, comptime ownership: Ownership, comptime call: []const u8, comptime row: []const u8, comptime field: ?[]const u8) void {
    switch (@typeInfo(T)) {
        .optional => |optional| return checkValue(optional.child, ownership, call, row, field),
        .bool, .int, .float, .@"enum" => return,
        .@"struct" => if (T == sqlite.Blob) return,
        .pointer => |pointer| if (pointer.size == .slice and pointer.child == u8 and (pointer.sentinel() orelse 0) == 0) {
            if (ownership == .copy or pointer.attrs.@"const") return;
            const because = ", because the bytes of a column belong to the statement; readOneAlloc, readAllAlloc and nextAlloc copy them";
            if (field) |name| {
                @compileError("the field '" ++ name ++ "' of " ++ row ++ " is a " ++ @typeName(T) ++ ", which " ++ call ++ " cannot fill" ++ because);
            }
            @compileError(call ++ " cannot read " ++ row ++ " into a " ++ @typeName(T) ++ because);
        },
        else => {},
    }
    if (field) |name| {
        @compileError("the field '" ++ name ++ "' of " ++ row ++ " is a " ++ @typeName(T) ++ ", which no column can be read into");
    }
    @compileError(row ++ " cannot be read into a " ++ @typeName(T));
}

/// Whether a `T` read without an allocator holds text or a blob that belongs
/// to the statement.
fn holdsView(comptime T: type) bool {
    if (isRow(T)) {
        for (@typeInfo(T).@"struct".field_types) |Field| {
            if (holdsView(Field)) return true;
        }
        return false;
    }
    return switch (@typeInfo(T)) {
        .optional => |optional| holdsView(optional.child),
        .pointer => true,
        .@"struct" => T == sqlite.Blob,
        else => false,
    };
}

/// The current row of `statement` as a `T`, with text and blobs that belong
/// to the statement.
fn readRow(comptime T: type, statement: sqlite.Statement, diagnostics: ?*Diagnostics) ReadError!T {
    try checkColumnCount(T, statement, diagnostics);
    if (comptime !isRow(T)) {
        return statement.getColumn(T, 0) catch |err| return failColumn(err, 0, null, T, diagnostics);
    }
    const info = @typeInfo(T).@"struct";
    var row: T = undefined;
    inline for (info.field_names, info.field_types, 0..) |name, Field, index| {
        @field(row, name) = statement.getColumn(Field, index) catch |err| return failColumn(err, index, name, Field, diagnostics);
    }
    return row;
}

/// The current row of `statement` as a `T`, with its text and blobs copied
/// into memory from `allocator`. A failure frees the copies made so far.
fn readRowAlloc(comptime T: type, statement: sqlite.Statement, allocator: Allocator, diagnostics: ?*Diagnostics) ReadError!T {
    try checkColumnCount(T, statement, diagnostics);
    if (comptime !isRow(T)) {
        return readColumnAlloc(T, statement, 0, allocator) catch |err| return failColumn(err, 0, null, T, diagnostics);
    }
    const info = @typeInfo(T).@"struct";
    var row: T = undefined;
    inline for (info.field_names, info.field_types, 0..) |name, Field, index| {
        @field(row, name) = readColumnAlloc(Field, statement, index, allocator) catch |err| {
            freeFields(T, allocator, row, index);
            return failColumn(err, index, name, Field, diagnostics);
        };
    }
    return row;
}

/// Fails with `error.TypeMismatch` unless the current row of `statement` has
/// as many columns as a `T` reads: one for each field of a struct, or one
/// for any other type. A row of another shape would leave columns unread or
/// read columns that are not there, so the check runs in every build mode.
fn checkColumnCount(comptime T: type, statement: sqlite.Statement, diagnostics: ?*Diagnostics) ColumnError!void {
    if (statement.getDataCount() != columnCount(T)) return failColumnCount(T, diagnostics);
}

/// How many columns a row read as a `T` has.
fn columnCount(comptime T: type) usize {
    return if (comptime isRow(T)) @typeInfo(T).@"struct".field_names.len else 1;
}

/// Fills `diagnostics` with what went wrong when the current row had another
/// number of columns than a `T` reads, and returns `error.TypeMismatch`.
fn failColumnCount(comptime T: type, diagnostics: ?*Diagnostics) ColumnError {
    @branchHint(.cold);
    const count = comptime columnCount(T);
    const message: [:0]const u8 = if (comptime isRow(T))
        std.fmt.comptimePrint("a row of {s} reads {d} column{s}, and the statement returns another number", .{
            @typeName(T), count, if (count == 1) "" else "s",
        })
    else
        std.fmt.comptimePrint("a {s} reads one column, and the statement returns more than one", .{@typeName(T)});
    describeFailure(diagnostics, .mismatch, message);
    return error.TypeMismatch;
}

/// The column at `index` as a `T`, as `Statement.getColumn` reads it, with
/// text and blobs copied into memory from `allocator`. A `[]u8` takes the
/// bytes of a blob too, so that a secret stored as a blob comes back as a
/// copy the caller may wipe.
fn readColumnAlloc(comptime T: type, statement: sqlite.Statement, index: usize, allocator: Allocator) ColumnError!T {
    switch (@typeInfo(T)) {
        .optional => |optional| {
            if (statement.getColumnType(index) == .null) return null;
            return try readColumnAlloc(optional.child, statement, index, allocator);
        },
        .pointer => |pointer| {
            if (pointer.sentinel() != null) return allocator.dupeSentinel(u8, try statement.getColumn([:0]const u8, index), 0);
            if (!pointer.attrs.@"const" and statement.getColumnType(index) == .blob) {
                return allocator.dupe(u8, (try statement.getColumn(sqlite.Blob, index)).bytes);
            }
            return allocator.dupe(u8, try statement.getColumn([]const u8, index));
        },
        .@"struct" => if (T == sqlite.Blob) {
            const blob = try statement.getColumn(sqlite.Blob, index);
            return .{ .bytes = try allocator.dupe(u8, blob.bytes) };
        },
        else => {},
    }
    return statement.getColumn(T, index);
}

/// Frees the text and blobs of `row`, which a read with an allocator made
/// and has not handed over because it failed. It wipes a `[]u8` copy first.
fn freeRow(comptime T: type, allocator: Allocator, row: T) void {
    if (comptime !isRow(T)) return freeValue(T, allocator, row);
    freeFields(T, allocator, row, @typeInfo(T).@"struct".field_names.len);
}

/// Frees the text and blobs of the first `count` fields of `row`.
fn freeFields(comptime T: type, allocator: Allocator, row: T, comptime count: usize) void {
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names[0..count], info.field_types[0..count]) |name, Field| {
        freeValue(Field, allocator, @field(row, name));
    }
}

/// Frees `value`, a copy that a failed read made. A copy the caller could
/// have changed may hold a secret, so it is wiped with
/// `std.crypto.secureZero` first. `Allocator.free` does not wipe, because
/// the bytes it fills with in safe builds may be left out in ReleaseFast.
fn freeValue(comptime T: type, allocator: Allocator, value: T) void {
    switch (@typeInfo(T)) {
        .optional => |optional| if (value) |present| freeValue(optional.child, allocator, present),
        .pointer => |pointer| {
            if (!pointer.attrs.@"const") std.crypto.secureZero(u8, value);
            allocator.free(value);
        },
        .@"struct" => if (T == sqlite.Blob) allocator.free(value.bytes),
        else => {},
    }
}

/// Fills `diagnostics` with what went wrong when the column at `index` was
/// read into a `T`, for the field `field` of a row, and returns `err`.
fn failColumn(
    err: ColumnError,
    comptime index: usize,
    comptime field: ?[]const u8,
    comptime T: type,
    diagnostics: ?*Diagnostics,
) ColumnError {
    @branchHint(.cold);
    const target = if (field) |name| "the field " ++ name ++ ", a " else "a ";
    const into = std.fmt.comptimePrint("column {d} cannot be read into {s}{s}", .{ index, target, @typeName(T) });
    switch (err) {
        error.TypeMismatch => describeFailure(diagnostics, .mismatch, into ++ ", because it holds NULL or another datatype"),
        error.Overflow => describeFailure(diagnostics, .mismatch, into ++ ", because its integer does not fit"),
        error.InvalidEnumTag => describeFailure(diagnostics, .mismatch, into ++ ", because its text names no tag"),
        error.OutOfMemory => describeFailure(diagnostics, .no_memory, "out of memory"),
    }
    return err;
}

/// Replaces what `diagnostics` held with `code` and `message`, a sentence of
/// these bindings, for a failure that SQLite has no message for.
fn describeFailure(diagnostics: ?*Diagnostics, code: sqlite.ResultCode, message: [:0]const u8) void {
    const target = diagnostics orelse return;
    target.deinit();
    target.* = .{ .code = code, .message = message };
}

/// Whether a value of the type `Value` coerces to `Expected`, the type of a
/// typed marker, as `convert` converts it. An optional coerces to an
/// optional whose child its child coerces to.
fn coerces(comptime Value: type, comptime Expected: type) bool {
    if (Value == Expected) return true;
    if (isNamedEnum(Expected)) return isEnumNamed(Value, Expected.enum_name);
    return switch (@typeInfo(Expected)) {
        .optional => |optional| switch (@typeInfo(Value)) {
            .null => true,
            .optional => |value| coerces(value.child, optional.child),
            else => coerces(Value, optional.child),
        },
        .int => |expected| switch (@typeInfo(Value)) {
            .comptime_int => true,
            .int => |value| if (value.signedness == expected.signedness)
                value.bits <= expected.bits
            else
                value.signedness == .unsigned and value.bits < expected.bits,
            else => false,
        },
        .float => |expected| switch (@typeInfo(Value)) {
            .comptime_int, .comptime_float => true,
            .float => |value| value.bits <= expected.bits,
            else => false,
        },
        .pointer => isText(Value),
        else => false,
    };
}

/// `value` as the type `Expected` of a typed marker, after `coerces` allowed
/// it.
fn convert(comptime Expected: type, value: anytype) Expected {
    if (@typeInfo(Expected) == .optional and @typeInfo(@TypeOf(value)) == .optional) {
        return if (value) |present| convert(@typeInfo(Expected).optional.child, present) else null;
    }
    return value;
}

/// Whether `T` is a pointer to bytes that coerces to `[]const u8`.
fn isText(comptime T: type) bool {
    const pointer = switch (@typeInfo(T)) {
        .pointer => |pointer| pointer,
        else => return false,
    };
    return switch (pointer.size) {
        .slice => pointer.child == u8,
        .one => switch (@typeInfo(pointer.child)) {
            .array => |array| array.child == u8,
            else => false,
        },
        .many, .c => false,
    };
}

/// Whether `T` is the type of a marker that names an enum.
fn isNamedEnum(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "enum_name") and T == NamedEnum(T.enum_name);
}

/// Whether `T`, the type of a typed marker, names an enum, which may be
/// NULL.
fn namesEnum(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .optional => |optional| isNamedEnum(optional.child),
        else => isNamedEnum(T),
    };
}

/// Whether `T` is an exhaustive enum whose name is `name`, or ends in `.` and
/// `name`, so that `Direction` names `storage.Direction` and `Store.Trust`
/// names `storage.Store.Trust`.
fn isEnumNamed(comptime T: type, comptime name: []const u8) bool {
    switch (@typeInfo(T)) {
        .@"enum" => |info| if (info.mode != .exhaustive) return false,
        else => return false,
    }
    const full = @typeName(T);
    if (std.mem.eql(u8, full, name)) return true;
    return std.mem.endsWith(u8, full, name) and full[full.len - name.len - 1] == '.';
}

/// How compile errors name `T`, the type of a typed marker: an enum by the
/// name in the marker, and any other type by its name in Zig.
fn describeType(comptime T: type) []const u8 {
    if (@typeInfo(T) == .optional and isNamedEnum(@typeInfo(T).optional.child)) {
        return "an exhaustive enum named " ++ @typeInfo(T).optional.child.enum_name ++ ", or null,";
    }
    if (isNamedEnum(T)) return "an exhaustive enum named " ++ T.enum_name;
    return @typeName(T);
}

fn isOneOf(comptime name: []const u8, comptime names: []const [:0]const u8) bool {
    for (names) |candidate| {
        if (std.mem.eql(u8, name, candidate)) return true;
    }
    return false;
}

/// How compile errors name `parameter`: by its name, or by its number when
/// it has none.
fn describeParameter(comptime parameter: Parameter, comptime number: usize) []const u8 {
    return parameter.name orelse std.fmt.comptimePrint("{d}", .{number});
}

// ---------------------------------------------------------------------------
// Reading the SQL text
// ---------------------------------------------------------------------------

/// What `parse` finds in the SQL text of a `Statement`.
const Parsed = struct {
    sql: [:0]const u8,
    parameters: []const Parameter,
};

/// The highest number SQLite gives a parameter, its
/// `SQLITE_MAX_VARIABLE_NUMBER`. `sqlite3.h` does not declare it.
const max_parameter_number = 32766;

/// Reads `source` the way SQLite's tokenizer does, finds its parameters, and
/// takes the braces of the typed markers out of it. SQLite's tokenizer is
/// `sqlite3GetToken` in `tokenize.c`, and the numbering of parameters is
/// `sqlite3ExprAssignVarNumber` in `expr.c`. The text that is left must
/// hold one statement.
fn parse(comptime source: []const u8) Parsed {
    comptime {
        @setEvalBranchQuota(2000 + 400 * source.len);
        var sql: []const u8 = "";
        // `source[copied..]` has not been added to `sql` yet.
        var copied = 0;
        var parameters: [source.len]Parameter = undefined;
        var is_taken: [source.len]bool = undefined;
        var count = 0;

        var i = 0;
        while (i < source.len) {
            const byte = source[i];
            switch (byte) {
                '\'', '"', '`' => i = skipQuoted(source, i, byte),
                '[' => i = skipQuoted(source, i, ']'),
                '-' => i = if (std.mem.startsWith(u8, source[i..], "--")) skipLine(source, i) else i + 1,
                '/' => i = if (std.mem.startsWith(u8, source[i..], "/*")) skipComment(source, i) else i + 1,
                '?', ':', '@', '$' => {
                    // A `$` inside a name belongs to the name.
                    if (byte == '$' and i > 0 and isNameByte(source[i - 1])) {
                        i += 1;
                        continue;
                    }
                    const marker = readMarker(source, i);
                    const index = switch (marker.kind) {
                        .next => next: {
                            parameters[count] = .{};
                            is_taken[count] = true;
                            count += 1;
                            break :next count - 1;
                        },
                        .numbered => |number| numbered: {
                            while (count < number) : (count += 1) {
                                parameters[count] = .{};
                                is_taken[count] = false;
                            }
                            is_taken[number - 1] = true;
                            if (parameters[number - 1].name == null) parameters[number - 1].name = marker.token;
                            break :numbered number - 1;
                        },
                        .named => named: {
                            for (parameters[0..count], 0..) |earlier, earlier_index| {
                                const name = earlier.name orelse continue;
                                if (std.mem.eql(u8, name, marker.token)) break :named earlier_index;
                            }
                            parameters[count] = .{ .name = marker.token };
                            is_taken[count] = true;
                            count += 1;
                            break :named count - 1;
                        },
                    };
                    if (marker.value_type) |T| {
                        if (parameters[index].value_type) |Earlier| {
                            if (Earlier != T) {
                                @compileError("'" ++ source ++ "' names two types for the parameter " ++
                                    describeParameter(parameters[index], index + 1) ++ ", " ++ describeType(Earlier) ++ " and " ++ describeType(T));
                            }
                        }
                        parameters[index].value_type = T;
                        sql = sql ++ source[copied .. i + marker.token.len];
                        copied = marker.end;
                    }
                    i = marker.end;
                },
                else => i += 1,
            }
        }
        sql = sql ++ source[copied..];
        checkOneStatement(sql, source);

        for (is_taken[0..count], 1..) |is_number_taken, number| {
            if (!is_number_taken) {
                @compileError(std.fmt.comptimePrint("'{s}' has no marker for parameter {d}, which a higher number skips", .{ source, number }));
            }
        }
        const final_sql: [sql.len:0]u8 = (sql ++ "\x00")[0..sql.len :0].*;
        const final_parameters: [count]Parameter = parameters[0..count].*;
        return .{ .sql = &final_sql, .parameters = &final_parameters };
    }
}

/// A parameter marker that `readMarker` read.
const Marker = struct {
    /// The marker as SQLite reads it, such as "?", "?2" or ":id".
    token: []const u8,
    kind: Kind,
    /// The type its braces name, or null without braces.
    value_type: ?type,
    /// Where the marker ends in the text, after its braces.
    end: usize,

    const Kind = union(enum) {
        /// `?`, which takes the number after the highest so far.
        next,
        /// `?NNN`, which takes the number NNN.
        numbered: usize,
        /// `:AAAA`, `@AAAA` or `$AAAA`, which takes the number of the earlier
        /// marker of that name, or the number after the highest so far.
        named,
    };
};

/// Reads the marker that starts at `start` in `source`, and the typed
/// marker's braces after it.
fn readMarker(comptime source: []const u8, comptime start: usize) Marker {
    comptime {
        var end = start + 1;
        var kind: Marker.Kind = .next;
        if (source[start] == '?') {
            while (end < source.len and std.ascii.isDigit(source[end])) end += 1;
            if (end > start + 1) {
                const number = std.fmt.parseInt(usize, source[start + 1 .. end], 10) catch (max_parameter_number + 1);
                if (number == 0 or number > max_parameter_number) {
                    @compileError("'" ++ source ++ "' numbers a parameter " ++ source[start..end] ++ ", and SQLite numbers them from ?1 to ?32766");
                }
                // Without gaps no number exceeds the count of markers, and
                // each marker takes a byte at least.
                if (number > source.len) {
                    @compileError("'" ++ source ++ "' has no marker for each parameter up to " ++ source[start..end]);
                }
                kind = .{ .numbered = number };
            }
        } else {
            while (end < source.len and isNameByte(source[end])) end += 1;
            // SQLite takes `(` after a name only, and `::` anywhere.
            if (std.mem.startsWith(u8, source[end..], "::") or (end > start + 1 and std.mem.startsWith(u8, source[end..], "("))) {
                @compileError("'" ++ source ++ "' continues the parameter " ++ source[start..end] ++
                    " the way Tcl names a variable, which these bindings do not read");
            }
            if (end == start + 1) {
                @compileError("'" ++ source ++ "' has a '" ++ source[start..end] ++ "' without a name after it");
            }
            kind = .named;
        }
        const token = source[start..end];
        if (end == source.len or source[end] != '{') {
            return .{ .token = token, .kind = kind, .value_type = null, .end = end };
        }
        const close = std.mem.findScalarPos(u8, source, end, '}') orelse
            @compileError("'" ++ source ++ "' opens the typed marker " ++ token ++ "{ without closing it");
        const type_name = source[end + 1 .. close];
        // SQLite would read on into the next byte once the braces are gone.
        if (close + 1 < source.len and (isNameByte(source[close + 1]) or source[close + 1] == '(' or source[close + 1] == ':')) {
            @compileError("'" ++ source ++ "' continues after the typed marker " ++ token ++ "{" ++ type_name ++
                "}, so SQLite would read one name in place of the marker and what follows");
        }
        return .{ .token = token, .kind = kind, .value_type = MarkerType(type_name, source), .end = close + 1 };
    }
}

/// The type that the braces `{name}` of a typed marker in `source` name.
fn MarkerType(comptime name: []const u8, comptime source: []const u8) type {
    comptime {
        const is_optional = std.mem.startsWith(u8, name, "?");
        const T = NamedType(if (is_optional) name[1..] else name, name, source);
        switch (@typeInfo(T)) {
            .int => |int| if (int.bits > 64 or (int.bits == 64 and int.signedness == .unsigned)) {
                @compileError("the typed marker {" ++ name ++ "} in '" ++ source ++ "' names a " ++ @typeName(T) ++ ", which may not fit an i64");
            },
            .float => |float| if (float.bits > 64) {
                @compileError("the typed marker {" ++ name ++ "} in '" ++ source ++ "' names a " ++ @typeName(T) ++ ", which does not fit an f64");
            },
            else => {},
        }
        return if (is_optional) ?T else T;
    }
}

/// The type of `type_name`, a name that zig-sqlite gives a type in the
/// braces `{marker}` of a typed marker in `source`, or `NamedEnum` for a
/// name that is none of those and names an enum.
fn NamedType(comptime type_name: []const u8, comptime marker: []const u8, comptime source: []const u8) type {
    const named = [_]struct { []const u8, type }{
        .{ "bool", bool },
        .{ "usize", usize },
        .{ "isize", isize },
        .{ "f16", f16 },
        .{ "f32", f32 },
        .{ "f64", f64 },
        .{ "f80", f80 },
        .{ "f128", f128 },
        .{ "text", []const u8 },
        .{ "[]const u8", []const u8 },
        .{ "[]u8", []const u8 },
        .{ "blob", sqlite.Blob },
    };
    for (named) |entry| {
        if (std.mem.eql(u8, type_name, entry[0])) return entry[1];
    }
    if (type_name.len >= 2 and (type_name[0] == 'i' or type_name[0] == 'u')) {
        if (std.fmt.parseInt(u16, type_name[1..], 10)) |bits| {
            return @Int(if (type_name[0] == 'i') .signed else .unsigned, bits);
        } else |_| {}
    }
    if (isNamePath(type_name)) return NamedEnum(type_name);
    @compileError("the typed marker {" ++ marker ++ "} in '" ++ source ++
        "' names no type that a parameter takes: bool, an integer type, f16, f32, f64, text, []const u8, []u8, blob, " ++
        "the name of an enum, or one of them after ?");
}

/// Whether `name` is a name in Zig, or names joined by `.`, such as
/// `Direction` or `Store.Trust`.
fn isNamePath(comptime name: []const u8) bool {
    var it = std.mem.splitScalar(u8, name, '.');
    while (it.next()) |part| {
        if (part.len == 0 or std.ascii.isDigit(part[0])) return false;
        for (part) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and byte != '_') return false;
        }
    }
    return true;
}

/// Fails to compile unless `sql` holds one statement. Whitespace, comments
/// and semicolons may follow it, as `Database.prepare` allows. It finds the
/// ends of statements the way `sqlite3_incomplete` in SQLite's `complete.c`
/// does, so a `;` inside the body of a trigger, between `CREATE TRIGGER` and
/// its `END`, ends no statement.
fn checkOneStatement(comptime sql: []const u8, comptime source: []const u8) void {
    comptime {
        var place: Place = .nothing;
        var has_statement = false;
        var i = 0;
        while (i < sql.len) {
            const token, const end = readToken(sql, i);
            if ((place == .nothing or place == .start) and token != .semicolon and token != .space) {
                if (has_statement) {
                    @compileError("'" ++ source ++ "' holds more than one statement, and a query.Statement compiles one; make one for each");
                }
                has_statement = true;
            }
            place = transitions[@backingInt(place)][@backingInt(token)];
            i = end;
        }
    }
}

/// What `checkOneStatement` reads a token as. These are the tokens of
/// `sqlite3_incomplete`, in its order.
const Token = enum { semicolon, space, other, explain, create, temp, trigger, end };

/// Where `checkOneStatement` is in the SQL text. These are the states of
/// `sqlite3_incomplete`, in its order.
const Place = enum {
    /// Before anything but whitespace.
    nothing,
    /// At the start of a statement, after the `;` of the one before.
    start,
    /// In a statement that ends at the next `;`.
    normal,
    /// After `EXPLAIN` at the start of a statement.
    explain,
    /// After `CREATE`, and after `TEMP` or `TEMPORARY` following it.
    create,
    /// In the body of a trigger, which ends at `;`, `END` and `;`.
    trigger,
    /// After a `;` in the body of a trigger.
    semicolon,
    /// After `;` and `END` in the body of a trigger.
    end,
};

/// The place that follows each place on each token, the table of
/// `sqlite3_incomplete`, one row for each place.
const transitions = [_][8]Place{
    .{ .start, .nothing, .normal, .explain, .create, .normal, .normal, .normal },
    .{ .start, .start, .normal, .explain, .create, .normal, .normal, .normal },
    .{ .start, .normal, .normal, .normal, .normal, .normal, .normal, .normal },
    .{ .start, .explain, .explain, .normal, .create, .normal, .normal, .normal },
    .{ .start, .create, .normal, .normal, .normal, .create, .trigger, .normal },
    .{ .semicolon, .trigger, .trigger, .trigger, .trigger, .trigger, .trigger, .trigger },
    .{ .semicolon, .semicolon, .trigger, .trigger, .trigger, .trigger, .trigger, .end },
    .{ .start, .end, .trigger, .trigger, .trigger, .trigger, .trigger, .trigger },
};

/// The token that starts at `start` in `sql`, and where it ends.
fn readToken(comptime sql: []const u8, comptime start: usize) struct { Token, usize } {
    comptime {
        const byte = sql[start];
        switch (byte) {
            ';' => return .{ .semicolon, start + 1 },
            ' ', '\t', '\n', '\r', 0x0c => return .{ .space, start + 1 },
            '\'', '"', '`' => return .{ .other, skipQuoted(sql, start, byte) },
            '[' => return .{ .other, skipQuoted(sql, start, ']') },
            '-' => if (std.mem.startsWith(u8, sql[start..], "--")) return .{ .space, skipLine(sql, start) },
            '/' => if (std.mem.startsWith(u8, sql[start..], "/*")) return .{ .space, skipComment(sql, start) },
            else => if (isNameByte(byte)) {
                var end = start + 1;
                while (end < sql.len and isNameByte(sql[end])) end += 1;
                return .{ keywordOf(sql[start..end]), end };
            },
        }
        return .{ .other, start + 1 };
    }
}

/// The token that the name `word` is: a keyword that matters for the end of
/// a trigger, or any other name.
fn keywordOf(comptime word: []const u8) Token {
    const keywords = [_]struct { []const u8, Token }{
        .{ "explain", .explain },
        .{ "create", .create },
        .{ "temp", .temp },
        .{ "temporary", .temp },
        .{ "trigger", .trigger },
        .{ "end", .end },
    };
    for (keywords) |keyword| {
        if (std.ascii.eqlIgnoreCase(word, keyword[0])) return keyword[1];
    }
    return .other;
}

/// Where the quoted string, name or blob that starts at `start` ends. Two
/// quotes in a row stand for one, except in brackets.
fn skipQuoted(comptime source: []const u8, comptime start: usize, comptime close: u8) usize {
    comptime {
        var i = start + 1;
        while (i < source.len) : (i += 1) {
            if (source[i] != close) continue;
            if (close != ']' and i + 1 < source.len and source[i + 1] == close) {
                i += 1;
                continue;
            }
            return i + 1;
        }
        @compileError("'" ++ source ++ "' opens a " ++ source[start .. start + 1] ++ " without closing it");
    }
}

/// Where the comment that starts with `--` at `start` ends: after its line.
fn skipLine(comptime source: []const u8, comptime start: usize) usize {
    const end = std.mem.findScalarPos(u8, source, start, '\n') orelse return source.len;
    return end + 1;
}

/// Where the comment that starts with `/*` at `start` ends. SQLite lets one
/// run to the end of the text.
fn skipComment(comptime source: []const u8, comptime start: usize) usize {
    const end = std.mem.findPos(u8, source, start + 2, "*/") orelse return source.len;
    return end + 2;
}

/// Whether SQLite reads `byte` as part of a name: a letter, a digit, `_`,
/// `$`, or a byte of a character outside ASCII.
fn isNameByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_' or byte == '$' or byte >= 0x80;
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const testing = std.testing;

const Direction = enum { incoming, outgoing };

/// A connection to a new database in memory with the tables `note` and `t`,
/// for a test. The names of the columns of `t` hold the bytes that start
/// markers.
fn openNotes() !Database {
    const db: Database = try .open(":memory:", .{}, null);
    errdefer db.close();
    try db.exec(
        \\CREATE TABLE note (
        \\    id INTEGER PRIMARY KEY,
        \\    body TEXT,
        \\    weight REAL,
        \\    data BLOB,
        \\    direction TEXT
        \\);
        \\CREATE TABLE t ("a?b", "c:d", "e@f", "g$h", x);
        \\INSERT INTO note VALUES (1, 'Buy milk', 0.5, x'00ff', 'outgoing');
        \\INSERT INTO note VALUES (2, 'Call the plumber', NULL, NULL, 'incoming');
        \\INSERT INTO note VALUES (300, 'sideways', 2, x'', 'sideways');
    , null);
    return db;
}

/// Checks what `parse` finds in `source`, and that SQLite finds the same
/// parameters when `prepare` compiles it.
fn expectParse(db: Database, comptime source: []const u8, expected_sql: []const u8, comptime expected: []const Parameter) !void {
    const S = Statement(source);
    try testing.expectEqualStrings(expected_sql, S.sql);
    if (comptime S.parameters.len != expected.len) {
        std.debug.print("\n'{s}' has {d} parameters, and {d} were expected\n", .{ source, S.parameters.len, expected.len });
        return error.TestUnexpectedResult;
    }
    inline for (expected, S.parameters) |want, found| {
        try testing.expectEqualStrings(want.name orelse "(no name)", found.name orelse "(no name)");
        try testing.expectEqualStrings(typeName(want.value_type), typeName(found.value_type));
    }
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    const statement = S.prepare(db, .{}, &diagnostics) catch |err| {
        std.debug.print("\n'{s}': {f}\n", .{ source, diagnostics });
        return err;
    };
    statement.finalize();
}

fn typeName(comptime T: ?type) []const u8 {
    return if (T) |Present| @typeName(Present) else "(no type)";
}

test parse {
    const db = try openNotes();
    defer db.close();

    // Typed markers lose their braces.
    try expectParse(db, "INSERT INTO note (id, body, weight) VALUES (?{i64}, ?{[]const u8}, ?{f64})", "INSERT INTO note (id, body, weight) VALUES (?, ?, ?)", &.{
        .{ .value_type = i64 }, .{ .value_type = []const u8 }, .{ .value_type = f64 },
    });
    try expectParse(db, "SELECT id FROM note WHERE weight > ?{f32} AND weight < ?{f32}", "SELECT id FROM note WHERE weight > ? AND weight < ?", &.{
        .{ .value_type = f32 }, .{ .value_type = f32 },
    });
    try expectParse(db, "SELECT id FROM note WHERE weight > ? AND weight < ?", "SELECT id FROM note WHERE weight > ? AND weight < ?", &.{ .{}, .{} });
    try expectParse(db, "INSERT INTO note (id, body, weight) VALUES (@id{i64}, :body{text}, $weight{?f64})", "INSERT INTO note (id, body, weight) VALUES (@id, :body, $weight)", &.{
        .{ .name = "@id", .value_type = i64 }, .{ .name = ":body", .value_type = []const u8 }, .{ .name = "$weight", .value_type = ?f64 },
    });
    try expectParse(db, "SELECT ?{?i64}, ?{blob}, ?{[]u8}, ?{bool}, ?{u63}, ?{isize}, ?{f16}", "SELECT ?, ?, ?, ?, ?, ?, ?", &.{
        .{ .value_type = ?i64 }, .{ .value_type = sqlite.Blob }, .{ .value_type = []const u8 }, .{ .value_type = bool },
        .{ .value_type = u63 },  .{ .value_type = isize },       .{ .value_type = f16 },
    });
    try expectParse(db, "SELECT ?{text}||'!'", "SELECT ?||'!'", &.{.{ .value_type = []const u8 }});

    // Strings, quoted names and comments hold no parameters.
    try expectParse(db, "SELECT json_extract(body, '$.name') AS name FROM note WHERE body = $name{text}", "SELECT json_extract(body, '$.name') AS name FROM note WHERE body = $name", &.{
        .{ .name = "$name", .value_type = []const u8 },
    });
    try expectParse(db, "SELECT json_extract(body, '$[0]') FROM note", "SELECT json_extract(body, '$[0]') FROM note", &.{});
    try expectParse(db, "SELECT \"a?b\", [c:d], `e@f`, g$h, 'it''s ?' FROM t WHERE x = ?", "SELECT \"a?b\", [c:d], `e@f`, g$h, 'it''s ?' FROM t WHERE x = ?", &.{.{}});
    try expectParse(db, "SELECT ?1 -- what's this? :x\n", "SELECT ?1 -- what's this? :x\n", &.{.{ .name = "?1" }});
    try expectParse(db, "SELECT /* :y ? */ ? /* to the end", "SELECT /* :y ? */ ? /* to the end", &.{.{}});
    try expectParse(db, "SELECT x'00', X'ff', 1", "SELECT x'00', X'ff', 1", &.{});

    // SQLite's numbers and names.
    try expectParse(db, "SELECT ?2, ?1", "SELECT ?2, ?1", &.{ .{ .name = "?1" }, .{ .name = "?2" } });
    try expectParse(db, "SELECT ?3{i64}, ?1, ?2", "SELECT ?3, ?1, ?2", &.{ .{ .name = "?1" }, .{ .name = "?2" }, .{ .name = "?3", .value_type = i64 } });
    try expectParse(db, "SELECT ?, :a, ?", "SELECT ?, :a, ?", &.{ .{}, .{ .name = ":a" }, .{} });
    try expectParse(db, "SELECT :a, @a, $a, :a", "SELECT :a, @a, $a, :a", &.{ .{ .name = ":a" }, .{ .name = "@a" }, .{ .name = "$a" } });
    try expectParse(db, "SELECT :a, ?1", "SELECT :a, ?1", &.{.{ .name = ":a" }});
    try expectParse(db, "SELECT ?, ?1", "SELECT ?, ?1", &.{.{ .name = "?1" }});
    try expectParse(db, "SELECT :a, :a{i64}", "SELECT :a, :a", &.{.{ .name = ":a", .value_type = i64 }});
    try expectParse(db, "SELECT :a$b, @é", "SELECT :a$b, @é", &.{ .{ .name = ":a$b" }, .{ .name = "@é" } });

    // A name that is no type names an enum, also through a path, and one
    // parameter may name it twice.
    try expectParse(db, "UPDATE note SET direction = ?{Direction} WHERE id = ?{i64}", "UPDATE note SET direction = ? WHERE id = ?", &.{
        .{ .value_type = NamedEnum("Direction") }, .{ .value_type = i64 },
    });
    try expectParse(db, "SELECT :d{?Store.Trust}, :d{?Store.Trust}", "SELECT :d, :d", &.{.{ .name = ":d", .value_type = ?NamedEnum("Store.Trust") }});

    // One statement may end in a semicolon, whitespace and comments, and a
    // semicolon in a string, a comment or the body of a trigger ends none.
    try expectParse(db, "SELECT ?{i64};", "SELECT ?;", &.{.{ .value_type = i64 }});
    try expectParse(db, "SELECT 1; -- done\n", "SELECT 1; -- done\n", &.{});
    try expectParse(db, "SELECT 1;;", "SELECT 1;;", &.{});
    try expectParse(db, "SELECT ';', \"a?b\" /* ; */ FROM t", "SELECT ';', \"a?b\" /* ; */ FROM t", &.{});
    try expectParse(db,
        \\CREATE TEMP TRIGGER mark AFTER INSERT ON note BEGIN
        \\    UPDATE note SET weight = 1 WHERE id = new.id;
        \\    DELETE FROM t WHERE x = new.id;
        \\END;
    ,
        \\CREATE TEMP TRIGGER mark AFTER INSERT ON note BEGIN
        \\    UPDATE note SET weight = 1 WHERE id = new.id;
        \\    DELETE FROM t WHERE x = new.id;
        \\END;
    , &.{});
}

test "prepare fails when SQLite finds other parameters than the compiler" {
    const db = try openNotes();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    // SQLite reads `#abc` as a parameter, which its documentation leaves out.
    try testing.expectError(error.Misuse, Statement("SELECT #abc").prepare(db, .{}, &diagnostics));
    try testing.expectEqual(sqlite.ResultCode.misuse, diagnostics.code);
    try testing.expectEqualStrings("SQLite finds other parameters than the compiler found in 'SELECT #abc'", diagnostics.message);
}

test "exec binds a tuple by position and a struct by name" {
    const db = try openNotes();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();

    const by_position: Statement("INSERT INTO note (id, body, weight) VALUES (?{i64}, ?{text}, ?)") = try .prepare(db, .{}, &diagnostics);
    defer by_position.finalize();
    try by_position.exec(.{ 10, "ten", 10.5 }, &diagnostics);
    // The next run binds again from the start.
    try by_position.exec(.{ @as(u32, 11), @as([]const u8, "eleven"), null }, &diagnostics);

    const by_name: Statement("INSERT INTO note (id, body, weight) VALUES ($id{i64}, :body, @weight)") = try .prepare(db, .{}, &diagnostics);
    defer by_name.finalize();
    try by_name.exec(.{ .weight = 12.5, .body = "twelve", .id = 12 }, &diagnostics);

    // One field binds every parameter of its name, whatever the prefix.
    const twice: Statement("UPDATE note SET body = :body || @body WHERE id = $id") = try .prepare(db, .{}, &diagnostics);
    defer twice.finalize();
    try twice.exec(.{ .id = 12, .body = "!" }, &diagnostics);

    // A tuple binds named parameters by their numbers.
    const numbered: Statement("UPDATE note SET weight = :weight WHERE id = :id") = try .prepare(db, .{}, &diagnostics);
    defer numbered.finalize();
    try numbered.exec(.{ 0.25, 11 }, &diagnostics);

    const select: Statement("SELECT body, weight FROM note WHERE id = ?") = try .prepare(db, .{}, &diagnostics);
    defer select.finalize();
    const Row = struct { body: []const u8, weight: ?f64 };
    const ten = (try select.readOne(Row, .{10}, &diagnostics)).?;
    try testing.expectEqualStrings("ten", ten.body);
    try testing.expectEqual(@as(?f64, 10.5), ten.weight);
    const eleven = (try select.readOne(Row, .{11}, &diagnostics)).?;
    try testing.expectEqualStrings("eleven", eleven.body);
    try testing.expectEqual(@as(?f64, 0.25), eleven.weight);
    const twelve = (try select.readOne(Row, .{12}, &diagnostics)).?;
    try testing.expectEqualStrings("!!", twelve.body);
    try testing.expectEqual(@as(?f64, 12.5), twelve.weight);
}

test "exec binds a struct with many fields by name" {
    const db = try openNotes();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();

    // Twenty named parameters, as many as an insert into a wide table has.
    const wide: Statement(
        \\SELECT :first_value + :second_value + :third_value + :fourth_value + :fifth_value
        \\    + :sixth_value + :seventh_value + :eighth_value + :ninth_value + :tenth_value
        \\    + :eleventh_value + :twelfth_value + :thirteenth_value + :fourteenth_value + :fifteenth_value
        \\    + :sixteenth_value + :seventeenth_value + :eighteenth_value + :nineteenth_value + :twentieth_value
    ) = try .prepare(db, .{}, &diagnostics);
    defer wide.finalize();
    const sum = try wide.readOne(i64, .{
        .first_value = 1,
        .second_value = 2,
        .third_value = 3,
        .fourth_value = 4,
        .fifth_value = 5,
        .sixth_value = 6,
        .seventh_value = 7,
        .eighth_value = 8,
        .ninth_value = 9,
        .tenth_value = 10,
        .eleventh_value = 11,
        .twelfth_value = 12,
        .thirteenth_value = 13,
        .fourteenth_value = 14,
        .fifteenth_value = 15,
        .sixteenth_value = 16,
        .seventeenth_value = 17,
        .eighteenth_value = 18,
        .nineteenth_value = 19,
        .twentieth_value = 20,
    }, &diagnostics);
    try testing.expectEqual(@as(?i64, 210), sum);
}

test "exec runs a statement that returns rows to its end" {
    const db = try openNotes();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    const insert: Statement("INSERT INTO note (body) VALUES (?), (?) RETURNING id") = try .prepare(db, .{}, &diagnostics);
    defer insert.finalize();
    try insert.exec(.{ "first", "second" }, &diagnostics);
    try testing.expect(!insert.statement.isBusy());
    const count: Statement("SELECT count(*) FROM note") = try .prepare(db, .{}, &diagnostics);
    defer count.finalize();
    try testing.expectEqual(@as(?i64, 5), try count.readOne(i64, .{}, &diagnostics));
}

test "Statement.hasRow" {
    const db = try openNotes();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();

    const exists: Statement("SELECT 1 FROM note WHERE id = ?{i64}") = try .prepare(db, .{}, &diagnostics);
    defer exists.finalize();
    try testing.expect(try exists.hasRow(.{1}, &diagnostics));
    try testing.expect(!exists.statement.isBusy());
    try testing.expect(!try exists.hasRow(.{4}, &diagnostics));

    // It reads no column, so the row may have any number of columns of any
    // datatype.
    const any: Statement("SELECT body, data, weight FROM note WHERE direction = :direction") = try .prepare(db, .{}, &diagnostics);
    defer any.finalize();
    try testing.expect(try any.hasRow(.{ .direction = "incoming" }, &diagnostics));
    try testing.expect(!any.statement.isBusy());
    try testing.expect(!try any.hasRow(.{ .direction = "upward" }, &diagnostics));
}

test "Statement.readOne" {
    const db = try openNotes();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();

    const select: Statement("SELECT id, body, weight, data, direction FROM note WHERE id = ?{i64}") = try .prepare(db, .{}, &diagnostics);
    defer select.finalize();
    const Note = struct { id: i64, body: []const u8, weight: ?f64, data: ?sqlite.Blob, direction: Direction };

    const first = (try select.readOne(Note, .{1}, &diagnostics)).?;
    try testing.expectEqual(@as(i64, 1), first.id);
    try testing.expectEqualStrings("Buy milk", first.body);
    try testing.expectEqual(@as(?f64, 0.5), first.weight);
    try testing.expectEqualSlices(u8, "\x00\xff", first.data.?.bytes);
    try testing.expectEqual(Direction.outgoing, first.direction);
    // The row holds text of the statement, so the statement keeps it.
    try testing.expect(select.statement.isBusy());

    // NULL reads as null, and the next run resets the statement first.
    const second = (try select.readOne(Note, .{2}, &diagnostics)).?;
    try testing.expectEqualStrings("Call the plumber", second.body);
    try testing.expectEqual(@as(?f64, null), second.weight);
    try testing.expectEqual(@as(?sqlite.Blob, null), second.data);
    select.reset();
    try testing.expect(!select.statement.isBusy());

    try testing.expectEqual(@as(?Note, null), try select.readOne(Note, .{4}, &diagnostics));

    // A single value reads the only column. Without text the statement
    // resets at once.
    const body: Statement("SELECT body FROM note WHERE id = ?") = try .prepare(db, .{}, &diagnostics);
    defer body.finalize();
    try testing.expectEqualStrings("Buy milk", (try body.readOne([]const u8, .{1}, &diagnostics)).?);
    try testing.expectEqualStrings("Buy milk", (try body.readOne([:0]const u8, .{1}, &diagnostics)).?);
    const weight: Statement("SELECT weight FROM note WHERE id = ?") = try .prepare(db, .{}, &diagnostics);
    defer weight.finalize();
    try testing.expectEqual(@as(??f64, @as(?f64, null)), try weight.readOne(?f64, .{2}, &diagnostics));
    try testing.expectEqual(@as(??f64, 0.5), try weight.readOne(?f64, .{1}, &diagnostics));
    try testing.expect(!weight.statement.isBusy());
}

test "Statement.readOneAlloc" {
    const db = try openNotes();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    const gpa = testing.allocator;

    const select: Statement("SELECT body, data FROM note WHERE id = ?{i64}") = try .prepare(db, .{}, &diagnostics);
    const Row = struct { body: [:0]u8, data: ?sqlite.Blob };
    const row = (try select.readOneAlloc(Row, gpa, .{1}, &diagnostics)).?;
    defer gpa.free(row.body);
    defer gpa.free(row.data.?.bytes);
    try testing.expect(!select.statement.isBusy());
    const body = (try select.readOneAlloc(struct { body: []u8, data: ?sqlite.Blob }, gpa, .{2}, &diagnostics)).?;
    defer gpa.free(body.body);
    try testing.expectEqual(@as(?Row, null), try select.readOneAlloc(Row, gpa, .{4}, &diagnostics));
    // The copies outlive the statement.
    select.finalize();
    try testing.expectEqualStrings("Buy milk", row.body);
    try testing.expectEqualSlices(u8, "\x00\xff", row.data.?.bytes);
    try testing.expectEqualStrings("Call the plumber", body.body);
    try testing.expectEqual(@as(?sqlite.Blob, null), body.data);
}

test "Statement.readAllAlloc" {
    const db = try openNotes();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();

    const select: Statement("SELECT id, body, data FROM note WHERE id < ?{i64} ORDER BY id") = try .prepare(db, .{}, &diagnostics);
    defer select.finalize();
    const Note = struct { id: i64, body: []const u8, data: ?sqlite.Blob };

    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const notes = try select.readAllAlloc(Note, arena_state.allocator(), .{1000}, &diagnostics);
    try testing.expectEqual(@as(usize, 3), notes.len);
    try testing.expectEqualStrings("Buy milk", notes[0].body);
    try testing.expectEqualSlices(u8, "\x00\xff", notes[0].data.?.bytes);
    try testing.expectEqualStrings("Call the plumber", notes[1].body);
    try testing.expectEqual(@as(?sqlite.Blob, null), notes[1].data);
    try testing.expectEqual(@as(i64, 300), notes[2].id);
    try testing.expectEqualStrings("", notes[2].data.?.bytes);

    // Without an arena the caller frees each copy.
    const gpa = testing.allocator;
    const texts: Statement("SELECT body FROM note WHERE id < ?{i64} ORDER BY id") = try .prepare(db, .{}, &diagnostics);
    defer texts.finalize();
    const bodies = try texts.readAllAlloc([]const u8, gpa, .{3}, &diagnostics);
    defer {
        for (bodies) |text| gpa.free(text);
        gpa.free(bodies);
    }
    try testing.expectEqual(@as(usize, 2), bodies.len);
    try testing.expectEqualStrings("Call the plumber", bodies[1]);
    const none = try select.readAllAlloc(Note, gpa, .{0}, &diagnostics);
    try testing.expectEqual(@as(usize, 0), none.len);

    // A row that does not fit frees the rows before it.
    const ids: Statement("SELECT body, id FROM note ORDER BY id") = try .prepare(db, .{}, &diagnostics);
    defer ids.finalize();
    try testing.expectError(error.Overflow, ids.readAllAlloc(struct { body: []const u8, id: u8 }, gpa, .{}, &diagnostics));
    try testing.expectEqualStrings("column 1 cannot be read into the field id, a u8, because its integer does not fit", diagnostics.message);
    try testing.expect(!ids.statement.isBusy());
}

test "a []u8 field copies text or a blob for the caller to wipe" {
    const db = try openNotes();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    const gpa = testing.allocator;

    const select: Statement("SELECT data, body FROM note WHERE id = ?{i64}") = try .prepare(db, .{}, &diagnostics);
    defer select.finalize();
    const row = (try select.readOneAlloc(struct { data: []u8, body: []u8 }, gpa, .{1}, &diagnostics)).?;
    defer gpa.free(row.body);
    defer gpa.free(row.data);
    try testing.expectEqualSlices(u8, "\x00\xff", row.data);
    try testing.expectEqualStrings("Buy milk", row.body);
    std.crypto.secureZero(u8, row.data);
    try testing.expectEqualSlices(u8, "\x00\x00", row.data);

    // readAllAlloc and nextAlloc copy a blob the same way, and an empty blob
    // is an empty copy.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const data: Statement("SELECT data FROM note ORDER BY id") = try .prepare(db, .{}, &diagnostics);
    defer data.finalize();
    const all = try data.readAllAlloc(?[]u8, arena, .{}, &diagnostics);
    try testing.expectEqual(@as(usize, 3), all.len);
    try testing.expectEqualSlices(u8, "\x00\xff", all[0].?);
    try testing.expectEqual(@as(?[]u8, null), all[1]);
    try testing.expectEqualSlices(u8, "", all[2].?);
    var rows = try data.iterate(?[]u8, .{});
    try testing.expectEqualSlices(u8, "\x00\xff", (try rows.nextAlloc(arena, &diagnostics)).?.?);

    // A []u8 takes no other datatype.
    const id: Statement("SELECT id FROM note WHERE id = 1") = try .prepare(db, .{}, &diagnostics);
    defer id.finalize();
    try testing.expectError(error.TypeMismatch, id.readOneAlloc([]u8, gpa, .{}, &diagnostics));
}

test "a read that fails wipes the copies it made in []u8 fields" {
    // The copies come from a fixed buffer, which the test searches for the
    // keys after each failed read. In Debug and ReleaseSafe, Allocator.free
    // fills a freed block with 0xaa itself, so only a ReleaseFast run shows
    // that the read wiped its copies.
    const db: Database = try .open(":memory:", .{}, null);
    defer db.close();
    try db.exec(
        \\CREATE TABLE secret (key BLOB NOT NULL, n INTEGER NOT NULL);
        \\INSERT INTO secret VALUES (CAST('first secret key' AS BLOB), 1), (CAST('other secret key' AS BLOB), 300);
    , null);
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    const Key = struct { key: []u8, n: u8 };
    var buffer: [1024]u8 = @splat(0);
    var fixed: std.heap.FixedBufferAllocator = .init(&buffer);

    // A copy that a read hands over stays in the buffer until the caller
    // wipes it, so the search finds a key that is there.
    const one: Statement("SELECT key, n FROM secret WHERE n = ?{i64}") = try .prepare(db, .{}, &diagnostics);
    defer one.finalize();
    const first = (try one.readOneAlloc(Key, fixed.allocator(), .{1}, &diagnostics)).?;
    try testing.expect(std.mem.find(u8, &buffer, "first secret key") != null);
    std.crypto.secureZero(u8, first.key);
    try testing.expect(std.mem.find(u8, &buffer, "first secret key") == null);

    // The key of the row whose n does not fit a u8 is copied, then wiped.
    fixed.reset();
    try testing.expectError(error.Overflow, one.readOneAlloc(Key, fixed.allocator(), .{300}, &diagnostics));
    try testing.expect(std.mem.find(u8, &buffer, "other secret key") == null);

    // readAllAlloc wipes the rows it read before the one that failed.
    fixed.reset();
    const all: Statement("SELECT key, n FROM secret ORDER BY n") = try .prepare(db, .{}, &diagnostics);
    defer all.finalize();
    try testing.expectError(error.Overflow, all.readAllAlloc(Key, fixed.allocator(), .{}, &diagnostics));
    try testing.expect(std.mem.find(u8, &buffer, "first secret key") == null);
    try testing.expect(std.mem.find(u8, &buffer, "other secret key") == null);

    // nextAlloc wipes the copies of the row that failed.
    fixed.reset();
    var rows = try all.iterate(Key, .{});
    const kept = (try rows.nextAlloc(fixed.allocator(), &diagnostics)).?;
    std.crypto.secureZero(u8, kept.key);
    try testing.expectError(error.Overflow, rows.nextAlloc(fixed.allocator(), &diagnostics));
    try testing.expect(std.mem.find(u8, &buffer, "other secret key") == null);
}

test Iterator {
    const db = try openNotes();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();

    const select: Statement("SELECT id, body FROM note ORDER BY id") = try .prepare(db, .{}, &diagnostics);
    defer select.finalize();
    const Note = struct { id: i64, body: []const u8 };

    var notes = try select.iterate(Note, .{});
    var count: usize = 0;
    while (try notes.next(&diagnostics)) |note| : (count += 1) {
        try testing.expect(note.body.len > 0);
    }
    try testing.expectEqual(@as(usize, 3), count);
    // After the last row it stays done, and does not run the statement again.
    try testing.expectEqual(@as(?Note, null), try notes.next(&diagnostics));

    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var copies = try select.iterate(Note, .{});
    const first = (try copies.nextAlloc(arena, &diagnostics)).?;
    const second = (try copies.nextAlloc(arena, &diagnostics)).?;
    try testing.expectEqualStrings("Buy milk", first.body);
    try testing.expectEqualStrings("Call the plumber", second.body);
    // A new run ends the iterator that was reading.
    var again = try select.iterate(Note, .{});
    try testing.expectEqual(@as(i64, 1), (try again.next(&diagnostics)).?.id);
}

test "a row of another shape fails with error.TypeMismatch" {
    // The check is not an assertion, so this holds in every build mode.
    const db = try openNotes();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    const gpa = testing.allocator;

    const select: Statement("SELECT id, body, weight FROM note WHERE id = 1") = try .prepare(db, .{}, &diagnostics);
    defer select.finalize();
    const Pair = struct { id: i64, body: []const u8 };
    try testing.expectError(error.TypeMismatch, select.readOne(Pair, .{}, &diagnostics));
    try testing.expectEqual(sqlite.ResultCode.mismatch, diagnostics.code);
    try testing.expect(std.mem.endsWith(u8, diagnostics.message, "Pair reads 2 columns, and the statement returns another number"));
    try testing.expect(!select.statement.isBusy());
    try testing.expectError(error.TypeMismatch, select.readOne(i64, .{}, &diagnostics));
    try testing.expectEqualStrings("a i64 reads one column, and the statement returns more than one", diagnostics.message);

    try testing.expectError(error.TypeMismatch, select.readOneAlloc(Pair, gpa, .{}, &diagnostics));
    try testing.expectError(error.TypeMismatch, select.readAllAlloc(Pair, gpa, .{}, &diagnostics));
    var rows = try select.iterate(Pair, .{});
    try testing.expectError(error.TypeMismatch, rows.next(&diagnostics));
    var copies = try select.iterate(Pair, .{});
    try testing.expectError(error.TypeMismatch, copies.nextAlloc(gpa, &diagnostics));

    // A struct with more fields than the row has columns fails too.
    const Quad = struct { id: i64, body: []const u8, weight: ?f64, extra: i64 };
    try testing.expectError(error.TypeMismatch, select.readOne(Quad, .{}, &diagnostics));
    try testing.expect(std.mem.endsWith(u8, diagnostics.message, "Quad reads 4 columns, and the statement returns another number"));
}

test "a typed marker converts its value to its type" {
    const db = try openNotes();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    const types: Statement("SELECT typeof(?{f64}), typeof(?), typeof(?{?i64}), typeof(?{?i64}), typeof(?{text}), typeof(?{blob})") = try .prepare(db, .{}, &diagnostics);
    defer types.finalize();
    var buffer = "mutable".*;
    const Types = struct { []const u8, []const u8, []const u8, []const u8, []const u8, []const u8 };
    const row = (try types.readOne(Types, .{ 3, 3, @as(?i32, null), @as(?u32, 7), @as([]u8, &buffer), sqlite.Blob{ .bytes = "" } }, &diagnostics)).?;
    try testing.expectEqualStrings("real", row[0]);
    try testing.expectEqualStrings("integer", row[1]);
    try testing.expectEqualStrings("null", row[2]);
    try testing.expectEqualStrings("integer", row[3]);
    try testing.expectEqualStrings("text", row[4]);
    try testing.expectEqualStrings("blob", row[5]);
}

test "a typed marker that names an enum binds the name of its tag" {
    const db = try openNotes();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    // A struct with an enum inside, as an OMEMO store keeps its trust.
    const Store = struct {
        account: i64,

        const Trust = enum { untrusted, verified };
    };

    const update: Statement("UPDATE note SET direction = :direction{Direction}, body = :trust{?Store.Trust} WHERE id = :id{i64}") = try .prepare(db, .{}, &diagnostics);
    defer update.finalize();
    try update.exec(.{ .direction = Direction.incoming, .trust = Store.Trust.verified, .id = 1 }, &diagnostics);
    const select: Statement("SELECT direction, body FROM note WHERE id = ?{i64}") = try .prepare(db, .{}, &diagnostics);
    defer select.finalize();
    const row = (try select.readOne(struct { direction: Direction, body: ?Store.Trust }, .{1}, &diagnostics)).?;
    try testing.expectEqual(Direction.incoming, row.direction);
    try testing.expectEqual(@as(?Store.Trust, .verified), row.body);

    // The tag goes in as its name, and null as NULL.
    try update.exec(.{ .direction = Direction.outgoing, .trust = null, .id = 1 }, &diagnostics);
    const text = (try select.readOne(struct { direction: []const u8, body: ?[]const u8 }, .{1}, &diagnostics)).?;
    try testing.expectEqualStrings("outgoing", text.direction);
    try testing.expectEqual(@as(?[]const u8, null), text.body);
}

test "a column that does not fit fills the diagnostics" {
    const db = try openNotes();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();

    const select: Statement("SELECT id, body, direction FROM note WHERE id = ?") = try .prepare(db, .{}, &diagnostics);
    defer select.finalize();
    try testing.expectError(error.TypeMismatch, select.readOne(struct { id: i64, body: i64, direction: Direction }, .{1}, &diagnostics));
    try testing.expectEqual(sqlite.ResultCode.mismatch, diagnostics.code);
    try testing.expectEqualStrings("column 1 cannot be read into the field body, a i64, because it holds NULL or another datatype", diagnostics.message);
    try testing.expect(!select.statement.isBusy());
    try testing.expectError(error.InvalidEnumTag, select.readOne(struct { id: i64, body: []const u8, direction: Direction }, .{300}, &diagnostics));
    try testing.expectEqualStrings("column 2 cannot be read into the field direction, a query.Direction, because its text names no tag", diagnostics.message);

    const body: Statement("SELECT body FROM note WHERE id = ?") = try .prepare(db, .{}, &diagnostics);
    defer body.finalize();
    try testing.expectError(error.TypeMismatch, body.readOneAlloc(f64, testing.allocator, .{1}, &diagnostics));
    try testing.expectEqualStrings("column 0 cannot be read into a f64, because it holds NULL or another datatype", diagnostics.message);
}

test "a statement type names its SQL text and parameters" {
    const Insert = Statement("INSERT INTO note (id, body) VALUES (:id{i64}, :body{text})");
    try testing.expectEqualStrings("INSERT INTO note (id, body) VALUES (:id, :body)", Insert.sql);
    try testing.expectEqual(@as(usize, 2), Insert.parameters.len);
    try testing.expectEqualStrings(":body", Insert.parameters[1].name.?);

    // A program keeps its statements in fields of these types.
    const Statements = struct { insert: Insert };
    const db = try openNotes();
    defer db.close();
    const statements: Statements = .{ .insert = try .prepare(db, .{ .persistent = true }, null) };
    defer statements.insert.finalize();
    try statements.insert.exec(.{ .id = 7, .body = "seven" }, null);
}
