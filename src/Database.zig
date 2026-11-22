// SPDX-License-Identifier: GPL-3.0-or-later

//! A connection to a database. `sqlite3`.
//!
//! A `Database` is one pointer wide. Copy it freely: every copy names the
//! same connection, and `close` ends it for all of them.
//!
//! These bindings compile SQLite in serialized mode, so threads may share a
//! connection, and SQLite holds the connection's mutex during each call.
//! The connection keeps one error message, the latest, so a thread that
//! shares a connection can read another thread's message in its
//! diagnostics. A connection opened with `.threading = .multi_thread` has
//! no mutex, so one thread at a time may use it and its statements.
//! Several threads that each open their own connection to one file need
//! neither.

const Database = @This();

const std = @import("std");
const c = @import("c");
const sqlite = @import("sqlite.zig");
const callback = @import("callback.zig");
const convert = @import("convert.zig");
const result = @import("result.zig");

const Statement = sqlite.Statement;
const Diagnostics = sqlite.Diagnostics;
const Error = sqlite.Error;

/// The C object. Only code that hands the connection to other C code needs
/// it.
handle: *c.sqlite3,

/// How `open` opens the file, as the bits of `SQLITE_OPEN_*`. The default
/// opens it for reading and writing and creates it when it does not exist,
/// as `sqlite3_open` does. The bits that only a VFS sees are left out.
pub const OpenFlags = bitpack struct(u32) {
    /// `SQLITE_OPEN_READONLY` or `SQLITE_OPEN_READWRITE`.
    access: Access = .read_write,
    /// `SQLITE_OPEN_CREATE`: create the file when it does not exist. Only
    /// with `.access = .read_write`.
    create: bool = true,
    /// `SQLITE_OPEN_DELETEONCLOSE`, `SQLITE_OPEN_EXCLUSIVE` and
    /// `SQLITE_OPEN_AUTOPROXY`, which only a VFS sees.
    _3: u3 = 0,
    /// `SQLITE_OPEN_URI`: read the file name as a URI.
    uri: bool = false,
    /// `SQLITE_OPEN_MEMORY`: keep the database in memory, under the name a
    /// URI gives it.
    memory: bool = false,
    /// `SQLITE_OPEN_MAIN_DB` to `SQLITE_OPEN_SUPER_JOURNAL`, which only a
    /// VFS sees.
    _8: u7 = 0,
    /// `SQLITE_OPEN_NOMUTEX` or `SQLITE_OPEN_FULLMUTEX`.
    threading: Threading = .default,
    /// `SQLITE_OPEN_SHAREDCACHE` or `SQLITE_OPEN_PRIVATECACHE`. These
    /// bindings compile SQLite without shared caches, so every cache is
    /// private.
    cache: Cache = .default,
    /// `SQLITE_OPEN_WAL`, which only a VFS sees.
    _19: u1 = 0,
    _20: u4 = 0,
    /// `SQLITE_OPEN_NOFOLLOW`: fail when the file name is a symbolic link.
    no_follow: bool = false,
    /// `SQLITE_OPEN_EXRESCODE`: calls return extended result codes.
    /// `Diagnostics` hold the extended code either way.
    extended_result_codes: bool = false,
    _26: u6 = 0,

    /// Whether the connection may write. `SQLITE_OPEN_READONLY` and
    /// `SQLITE_OPEN_READWRITE`.
    pub const Access = enum(u2) {
        /// `SQLITE_OPEN_READONLY`: read, and fail when the file does not
        /// exist.
        read_only = c.SQLITE_OPEN_READONLY,
        /// `SQLITE_OPEN_READWRITE`: read and write, when the file system
        /// allows it.
        read_write = c.SQLITE_OPEN_READWRITE,
    };

    /// Whether the connection has a mutex. `SQLITE_OPEN_NOMUTEX` and
    /// `SQLITE_OPEN_FULLMUTEX`, shifted to bit 0.
    pub const Threading = enum(u2) {
        /// The threading mode SQLite was compiled with, which is serialized
        /// here.
        default = 0,
        /// `SQLITE_OPEN_NOMUTEX`: no mutex. One thread at a time may use
        /// the connection.
        multi_thread = 1,
        /// `SQLITE_OPEN_FULLMUTEX`: a mutex around each call.
        serialized = 2,
    };

    /// Whether the connection shares its page cache. `SQLITE_OPEN_SHAREDCACHE`
    /// and `SQLITE_OPEN_PRIVATECACHE`, shifted to bit 0.
    pub const Cache = enum(u2) {
        /// What `sqlite3_enable_shared_cache` chose, which is private here.
        default = 0,
        /// `SQLITE_OPEN_SHAREDCACHE`, which these bindings compile out.
        shared = 1,
        /// `SQLITE_OPEN_PRIVATECACHE`
        private = 2,
    };
};

/// What `open` can be told.
pub const OpenOptions = struct {
    /// How to open the file.
    flags: OpenFlags = .{},
    /// The name of the VFS to use, or null for the default one.
    vfs: ?[:0]const u8 = null,
};

/// Opens the database in the file `filename`, or a new one. ":memory:"
/// opens a database in memory, and "" a temporary one on disk that SQLite
/// deletes when the connection closes. Wraps `sqlite3_open_v2`.
///
/// SQLite creates a new file with mode 0644, less the umask. A program that
/// keeps secrets in it creates the file itself first.
pub fn open(filename: [:0]const u8, options: OpenOptions, diagnostics: ?*Diagnostics) Error!Database {
    var handle: ?*c.sqlite3 = null;
    const code = c.sqlite3_open_v2(filename, &handle, @bitCast(options.flags), convert.cString(options.vfs));
    if (code == c.SQLITE_OK) return .{ .handle = handle.? };
    const err = result.fail(diagnostics, handle, code);
    // SQLite returns a connection even when it fails, unless memory ran out.
    _ = c.sqlite3_close_v2(handle);
    return err;
}

/// Closes the connection. A statement that is not finalized keeps the
/// connection open until it is, so finalize every statement first. Wraps
/// `sqlite3_close_v2`.
pub fn close(db: Database) void {
    _ = c.sqlite3_close_v2(db.handle);
}

/// Runs the SQL statements in `sql`, one after the other, and stops at the
/// first that fails. It returns no rows: `prepare` a statement to read
/// them. Wraps `sqlite3_exec`, without its callback.
pub fn exec(db: Database, sql: [:0]const u8, diagnostics: ?*Diagnostics) Error!void {
    const code = c.sqlite3_exec(db.handle, sql, null, null, null);
    try result.checkWith(db.handle, code, diagnostics);
}

/// How `prepare` compiles a statement. `SQLITE_PREPARE_*`.
pub const PrepareFlags = bitpack struct(u32) {
    /// `SQLITE_PREPARE_PERSISTENT`: the statement will live long and run
    /// often, so SQLite keeps it out of its lookaside memory.
    persistent: bool = false,
    /// `SQLITE_PREPARE_NORMALIZE`, which SQLite ignores.
    normalize: bool = false,
    /// `SQLITE_PREPARE_NO_VTAB`: fail when the statement uses a virtual
    /// table.
    no_virtual_tables: bool = false,
    _3: u1 = 0,
    /// `SQLITE_PREPARE_DONT_LOG`: errors in compiling the statement do not
    /// go to SQLite's error log.
    dont_log: bool = false,
    /// `SQLITE_PREPARE_FROM_DDL`: the SQL comes from a database schema and
    /// is held to the rules for it.
    from_ddl: bool = false,
    _6: u26 = 0,
};

/// Compiles the SQL statement in `sql`. Wraps `sqlite3_prepare_v3`.
///
/// `sql` holds one statement, and whitespace or comments may follow it.
/// When it holds no statement, or more than one, this fails with
/// `error.Misuse`, and the diagnostics say which. `exec` runs a script of
/// several statements.
pub fn prepare(db: Database, sql: []const u8, flags: PrepareFlags, diagnostics: ?*Diagnostics) Error!Statement {
    const len = convert.int(sql.len) orelse return result.failWith(diagnostics, .too_big, "the SQL text is longer than SQLite takes");
    var handle: ?*c.sqlite3_stmt = null;
    var tail: [*c]const u8 = null;
    const code = c.sqlite3_prepare_v3(db.handle, sql.ptr, len, @bitCast(flags), &handle, &tail);
    if (code != c.SQLITE_OK) return result.fail(diagnostics, db.handle, code);
    const statement: Statement = .{
        .handle = handle orelse return result.failWith(diagnostics, .misuse, "the SQL text holds no statement"),
    };
    errdefer statement.finalize();

    const rest = sql[@intFromPtr(tail) - @intFromPtr(sql.ptr) ..];
    if (std.mem.trim(u8, rest, " \t\r\n").len == 0) return statement;
    // What follows may be a comment, which compiles to no statement.
    var next: ?*c.sqlite3_stmt = null;
    const next_code = c.sqlite3_prepare_v3(db.handle, rest.ptr, @intCast(rest.len), 0, &next, null);
    if (next) |extra| {
        _ = c.sqlite3_finalize(extra);
        return result.failWith(diagnostics, .misuse, "the SQL text holds more than one statement, and Database.exec runs several");
    }
    try result.checkWith(db.handle, next_code, diagnostics);
    return statement;
}

/// Makes a call that finds the database locked by another connection wait
/// and retry for up to `timeout` before it fails with `error.Busy`. Zero
/// turns waiting off. It replaces a busy handler. Wraps
/// `sqlite3_busy_timeout`.
pub fn setBusyTimeout(db: Database, timeout: std.Io.Duration) void {
    _ = c.sqlite3_busy_timeout(db.handle, convert.milliseconds(timeout));
}

/// What a busy handler tells SQLite. C spells these 0 and 1.
pub const BusyResult = enum(c_int) {
    /// Stop retrying. The call fails with `error.Busy`.
    fail = 0,
    /// Try to get the lock again.
    retry = 1,
};

const busy_handler: callback.Shape = .{
    .name = "a busy handler",
    .params = &.{u32},
    .returns = .{ .exactly = BusyResult },
    .is_nullable = true,
};

/// Calls `handler` when a call finds the database locked by another
/// connection, with the number of times it has been called for that lock.
/// `null` removes the handler. It replaces a busy timeout. Wraps
/// `sqlite3_busy_handler`.
///
/// `handler` is `fn (count: u32, data: *T) BusyResult`, and `userdata` is
/// the `*T` it receives. The pointer must stay valid while the handler is
/// set. A handler without the data parameter takes `{}`.
pub fn setBusyHandler(
    db: Database,
    comptime handler: anytype,
    userdata: callback.UserData(@TypeOf(handler), busy_handler),
) void {
    const Data = @TypeOf(userdata);
    const trampoline = if (@TypeOf(handler) == @TypeOf(null)) null else struct {
        fn busy(data: ?*anyopaque, count: c_int) callconv(.c) c_int {
            const answer: BusyResult = callback.call(handler, Data, .{@as(u32, @intCast(count))}, data);
            return @backingInt(answer);
        }
    }.busy;
    _ = c.sqlite3_busy_handler(db.handle, trampoline, callback.toUserData(userdata));
}

/// The rowid of the row the latest successful INSERT on this connection
/// added, or 0 before the first. Wraps `sqlite3_last_insert_rowid`.
pub fn getLastInsertRowId(db: Database) i64 {
    return c.sqlite3_last_insert_rowid(db.handle);
}

/// How many rows the latest INSERT, UPDATE or DELETE changed. Wraps
/// `sqlite3_changes64`.
pub fn getChanges(db: Database) u64 {
    return @intCast(c.sqlite3_changes64(db.handle));
}

/// How many rows every INSERT, UPDATE and DELETE since the connection
/// opened changed. Wraps `sqlite3_total_changes64`.
pub fn getTotalChanges(db: Database) u64 {
    return @intCast(c.sqlite3_total_changes64(db.handle));
}

/// Makes the statements that are running on the connection stop as soon
/// as they can and fail with `error.Interrupted`. Another thread may call
/// it. Wraps `sqlite3_interrupt`.
pub fn interrupt(db: Database) void {
    c.sqlite3_interrupt(db.handle);
}

/// Whether `interrupt` is in effect for a statement that is running. Wraps
/// `sqlite3_is_interrupted`.
pub fn isInterrupted(db: Database) bool {
    return c.sqlite3_is_interrupted(db.handle) != 0;
}

/// Whether the connection is outside a transaction that BEGIN started.
/// Wraps `sqlite3_get_autocommit`.
pub fn isAutocommit(db: Database) bool {
    return c.sqlite3_get_autocommit(db.handle) != 0;
}

/// The transaction a connection has open on one schema. `SQLITE_TXN_*`.
pub const TransactionState = enum(c_int) {
    /// `SQLITE_TXN_NONE`
    none = c.SQLITE_TXN_NONE,
    /// `SQLITE_TXN_READ`: the transaction has read and not written.
    read = c.SQLITE_TXN_READ,
    /// `SQLITE_TXN_WRITE`: the transaction has written.
    write = c.SQLITE_TXN_WRITE,
};

/// The transaction the connection has open on the schema `schema`, such
/// as "main", or the most advanced one over all schemas when `schema` is
/// null. Null when no schema has that name. Wraps `sqlite3_txn_state`.
pub fn getTransactionState(db: Database, schema: ?[:0]const u8) ?TransactionState {
    const state = c.sqlite3_txn_state(db.handle, convert.cString(schema));
    if (state < 0) return null;
    return @fromBackingInt(state);
}

/// The path of the file of the schema `schema`, such as "main". "" for a
/// database in memory or a temporary one, and null when no schema has that
/// name. Wraps `sqlite3_db_filename`.
pub fn getFilename(db: Database, schema: [:0]const u8) ?[:0]const u8 {
    return convert.span(c.sqlite3_db_filename(db.handle, schema));
}

/// Whether the schema `schema` is read-only, or null when no schema has
/// that name. Wraps `sqlite3_db_readonly`.
pub fn isReadOnly(db: Database, schema: [:0]const u8) ?bool {
    return switch (c.sqlite3_db_readonly(db.handle, schema)) {
        0 => false,
        1 => true,
        else => null,
    };
}

/// The name of the schema at `index`: "main" at 0, "temp" at 1, and the
/// attached databases after them. Null past the last one. Wraps
/// `sqlite3_db_name`.
pub fn getSchemaName(db: Database, index: usize) ?[:0]const u8 {
    return convert.span(c.sqlite3_db_name(db.handle, convert.int(index) orelse return null));
}

/// The primary result code of the latest call on the connection that set
/// one. Wraps `sqlite3_errcode`.
pub fn getErrorCode(db: Database) sqlite.ResultCode {
    return @fromBackingInt(c.sqlite3_errcode(db.handle));
}

/// The extended result code of the latest call on the connection that set
/// one. Wraps `sqlite3_extended_errcode`.
pub fn getExtendedErrorCode(db: Database) sqlite.ResultCode {
    return @fromBackingInt(c.sqlite3_extended_errcode(db.handle));
}

/// SQLite's message for the latest call on the connection that set one.
/// The text belongs to the connection and changes with its next call.
/// `Diagnostics` hold a copy. Wraps `sqlite3_errmsg`.
pub fn getErrorMessage(db: Database) [:0]const u8 {
    return std.mem.span(c.sqlite3_errmsg(db.handle));
}

/// Where in the SQL text the latest error on the connection is, as a byte
/// offset, or null when SQLite cannot say. Wraps `sqlite3_error_offset`.
pub fn getErrorOffset(db: Database) ?usize {
    const offset = c.sqlite3_error_offset(db.handle);
    return if (offset < 0) null else @intCast(offset);
}

/// Makes calls on the connection return extended result codes, or primary
/// ones. `OpenFlags.extended_result_codes` sets it when the connection
/// opens. Wraps `sqlite3_extended_result_codes`.
pub fn setExtendedResultCodes(db: Database, is_enabled: bool) void {
    _ = c.sqlite3_extended_result_codes(db.handle, @intFromBool(is_enabled));
}

/// How `checkpointWal` copies the write-ahead log into the database.
/// `SQLITE_CHECKPOINT_*`.
pub const CheckpointMode = enum(c_int) {
    /// `SQLITE_CHECKPOINT_NOOP`: copy nothing, and report how the log
    /// stands.
    noop = c.SQLITE_CHECKPOINT_NOOP,
    /// `SQLITE_CHECKPOINT_PASSIVE`: copy what can be copied without waiting
    /// for readers or writers.
    passive = c.SQLITE_CHECKPOINT_PASSIVE,
    /// `SQLITE_CHECKPOINT_FULL`: wait for writers, then copy all of it.
    full = c.SQLITE_CHECKPOINT_FULL,
    /// `SQLITE_CHECKPOINT_RESTART`: like `full`, then wait for readers so
    /// that the next writer starts the log again from the beginning.
    restart = c.SQLITE_CHECKPOINT_RESTART,
    /// `SQLITE_CHECKPOINT_TRUNCATE`: like `restart`, then cut the log file
    /// to zero bytes.
    truncate = c.SQLITE_CHECKPOINT_TRUNCATE,
};

/// How a write-ahead log stands after a checkpoint.
pub const Checkpoint = struct {
    /// The frames in the log, or null when the schema is not in WAL mode.
    log_frames: ?u32,
    /// The frames of the log now in the database, or null when the schema
    /// is not in WAL mode.
    checkpointed_frames: ?u32,
};

/// Copies the write-ahead log of the schema `schema` into the database, or
/// of every schema when `schema` is null. Wraps `sqlite3_wal_checkpoint_v2`.
///
/// When the busy handler gives up while `full`, `restart` or `truncate`
/// waits, the checkpoint does what it can, as `passive` would, and fails
/// with `error.Busy`.
pub fn checkpointWal(
    db: Database,
    schema: ?[:0]const u8,
    mode: CheckpointMode,
    diagnostics: ?*Diagnostics,
) Error!Checkpoint {
    var log_frames: c_int = -1;
    var checkpointed_frames: c_int = -1;
    const code = c.sqlite3_wal_checkpoint_v2(db.handle, convert.cString(schema), @backingInt(mode), &log_frames, &checkpointed_frames);
    try result.checkWith(db.handle, code, diagnostics);
    return .{
        .log_frames = std.math.cast(u32, log_frames),
        .checkpointed_frames = std.math.cast(u32, checkpointed_frames),
    };
}

/// Makes a commit checkpoint the write-ahead log once it holds `frames`
/// pages or more. Null turns that off. A new connection has 1000. Wraps
/// `sqlite3_wal_autocheckpoint`.
pub fn setWalAutoCheckpoint(db: Database, frames: ?u31) void {
    _ = c.sqlite3_wal_autocheckpoint(db.handle, if (frames) |n| n else 0);
}

const wal_hook: callback.Shape = .{
    .name = "a WAL hook",
    .params = &.{ Database, [:0]const u8, u32 },
    .returns = .{ .exactly = Error!void },
    .is_nullable = true,
};

/// Calls `hook` after each commit that writes to a write-ahead log, with
/// the schema's name and the number of frames in its log. `null` removes
/// the hook. Setting a hook turns off the automatic checkpoints of
/// `setWalAutoCheckpoint`. Wraps `sqlite3_wal_hook`.
///
/// `hook` is `fn (db: Database, schema: [:0]const u8, frames: u32, data: *T)
/// Error!void`, and `userdata` is the `*T` it receives. An error it returns
/// makes the statement that committed fail with it, after the commit. The
/// pointer must stay valid while the hook is set. A hook without the data
/// parameter takes `{}`.
pub fn setWalHook(
    db: Database,
    comptime hook: anytype,
    userdata: callback.UserData(@TypeOf(hook), wal_hook),
) void {
    const Data = @TypeOf(userdata);
    const trampoline = if (@TypeOf(hook) == @TypeOf(null)) null else struct {
        fn committed(data: ?*anyopaque, handle: ?*c.sqlite3, schema: [*c]const u8, frames: c_int) callconv(.c) c_int {
            const args = .{ Database{ .handle = handle.? }, std.mem.span(schema), @as(u32, @intCast(frames)) };
            callback.call(hook, Data, args, data) catch |err| return @backingInt(sqlite.ResultCode.fromError(err));
            return c.SQLITE_OK;
        }
    }.committed;
    _ = c.sqlite3_wal_hook(db.handle, trampoline, callback.toUserData(userdata));
}

/// Writes the pages that the connection changed in a write transaction and
/// holds in its cache to the database file, without committing. Fails with
/// `error.Busy` when a lock kept some pages back. Wraps
/// `sqlite3_db_cacheflush`.
pub fn flushCache(db: Database) Error!void {
    return result.check(c.sqlite3_db_cacheflush(db.handle));
}

/// Frees as much memory of the connection's caches as it can. Wraps
/// `sqlite3_db_release_memory`.
pub fn releaseMemory(db: Database) void {
    _ = c.sqlite3_db_release_memory(db.handle);
}

/// The integer the application stores in the header of the main
/// database, for its schema version. 0 in a new database. It runs
/// `PRAGMA user_version`.
pub fn getUserVersion(db: Database, diagnostics: ?*Diagnostics) Error!i32 {
    const statement = try db.prepare("PRAGMA user_version", .{}, diagnostics);
    defer statement.finalize();
    _ = try statement.step(diagnostics);
    return std.math.cast(i32, statement.getColumnInt(0)) orelse error.Corrupt;
}

/// Stores `user_version` in the header of the main database. It runs
/// `PRAGMA user_version`, which commits with the transaction it runs in.
pub fn setUserVersion(db: Database, user_version: i32, diagnostics: ?*Diagnostics) Error!void {
    var buffer: [64]u8 = undefined;
    const sql = std.mem.printSentinel(&buffer, "PRAGMA user_version = {d}", .{user_version}, 0) catch unreachable;
    return db.exec(sql, diagnostics);
}

const testing = std.testing;

/// A connection to a database in memory, for a test.
fn openMemory() !Database {
    return open(":memory:", .{}, null);
}

test open {
    const db = try openMemory();
    defer db.close();
    try testing.expectEqualStrings("", db.getFilename("main").?);
    try testing.expectEqual(@as(?[:0]const u8, null), db.getFilename("nowhere"));
}

test "open fails with diagnostics when the directory does not exist" {
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    try testing.expectError(error.CannotOpen, open("/nonexistent/zig-sqlite/test.db", .{}, &diagnostics));
    try testing.expectEqual(sqlite.ResultCode.cannot_open, diagnostics.code.primary());
    try testing.expectEqualStrings("unable to open database file", diagnostics.message);
}

test "open read-only does not create the file" {
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try tmpPath(&buffer, &tmp, "absent.db");
    try testing.expectError(error.CannotOpen, open(path, .{ .flags = .{ .access = .read_only, .create = false } }, &diagnostics));
}

test OpenFlags {
    const cases = [_]struct { flags: OpenFlags, bits: c_int }{
        .{ .flags = .{ .access = .read_only, .create = false }, .bits = c.SQLITE_OPEN_READONLY },
        .{ .flags = .{ .create = false }, .bits = c.SQLITE_OPEN_READWRITE },
        .{ .flags = .{}, .bits = c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_CREATE },
        .{ .flags = .{ .create = false, .uri = true }, .bits = c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_URI },
        .{ .flags = .{ .create = false, .memory = true }, .bits = c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_MEMORY },
        .{ .flags = .{ .create = false, .threading = .multi_thread }, .bits = c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_NOMUTEX },
        .{ .flags = .{ .create = false, .threading = .serialized }, .bits = c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_FULLMUTEX },
        .{ .flags = .{ .create = false, .cache = .shared }, .bits = c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_SHAREDCACHE },
        .{ .flags = .{ .create = false, .cache = .private }, .bits = c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_PRIVATECACHE },
        .{ .flags = .{ .create = false, .no_follow = true }, .bits = c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_NOFOLLOW },
        .{ .flags = .{ .create = false, .extended_result_codes = true }, .bits = c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_EXRESCODE },
    };
    for (cases) |case| try testing.expectEqual(case.bits, @as(c_int, @bitCast(case.flags)));
}

test PrepareFlags {
    try testing.expectEqual(@as(c_uint, c.SQLITE_PREPARE_PERSISTENT), @as(c_uint, @bitCast(PrepareFlags{ .persistent = true })));
    try testing.expectEqual(@as(c_uint, c.SQLITE_PREPARE_NORMALIZE), @as(c_uint, @bitCast(PrepareFlags{ .normalize = true })));
    try testing.expectEqual(@as(c_uint, c.SQLITE_PREPARE_NO_VTAB), @as(c_uint, @bitCast(PrepareFlags{ .no_virtual_tables = true })));
    try testing.expectEqual(@as(c_uint, c.SQLITE_PREPARE_DONT_LOG), @as(c_uint, @bitCast(PrepareFlags{ .dont_log = true })));
    try testing.expectEqual(@as(c_uint, c.SQLITE_PREPARE_FROM_DDL), @as(c_uint, @bitCast(PrepareFlags{ .from_ddl = true })));
}

test exec {
    const db = try openMemory();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    try db.exec("CREATE TABLE t (x INTEGER); INSERT INTO t VALUES (1); INSERT INTO t VALUES (2);", &diagnostics);
    try testing.expectEqual(@as(u64, 1), db.getChanges());
    try testing.expectEqual(@as(u64, 2), db.getTotalChanges());
    try testing.expectEqual(@as(i64, 2), db.getLastInsertRowId());

    try testing.expectError(error.SqlLogic, db.exec("SELECT * FROM missing", &diagnostics));
    try testing.expectEqual(sqlite.ResultCode.@"error", diagnostics.code);
    try testing.expectEqualStrings("no such table: missing", diagnostics.message);
    try testing.expectEqualStrings("no such table: missing", db.getErrorMessage());
    try testing.expectEqual(sqlite.ResultCode.@"error", db.getErrorCode());
}

test "exec reports the extended code of a constraint" {
    const db = try openMemory();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    try db.exec("CREATE TABLE t (x INTEGER UNIQUE); INSERT INTO t VALUES (1)", &diagnostics);
    try testing.expectError(error.ConstraintFailed, db.exec("INSERT INTO t VALUES (1)", &diagnostics));
    try testing.expectEqual(sqlite.ResultCode.constraint_unique, diagnostics.code);
    try testing.expectEqualStrings("UNIQUE constraint failed: t.x", diagnostics.message);
    try testing.expectEqual(sqlite.ResultCode.constraint, db.getErrorCode());
    try testing.expectEqual(sqlite.ResultCode.constraint_unique, db.getExtendedErrorCode());
    // The same diagnostics take the next failure and free the first message.
    try testing.expectError(error.SqlLogic, db.exec("SELEC 1", &diagnostics));
    try testing.expectEqualStrings("near \"SELEC\": syntax error", diagnostics.message);
}

test "foreign keys are enforced by default" {
    const db = try openMemory();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    try db.exec(
        \\CREATE TABLE parent (id INTEGER PRIMARY KEY);
        \\CREATE TABLE child (parent INTEGER REFERENCES parent (id));
    , &diagnostics);
    try testing.expectError(error.ConstraintFailed, db.exec("INSERT INTO child VALUES (7)", &diagnostics));
    try testing.expectEqual(sqlite.ResultCode.constraint_foreign_key, diagnostics.code);
}

test "double-quoted strings are identifiers only" {
    const db = try openMemory();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    try db.exec("CREATE TABLE t (x TEXT)", &diagnostics);
    try testing.expectError(error.SqlLogic, db.exec("INSERT INTO t VALUES (\"text\")", &diagnostics));
    try testing.expectEqualStrings("no such column: \"text\" - should this be a string literal in single-quotes?", diagnostics.message);
}

test prepare {
    const db = try openMemory();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();

    const statement = try db.prepare("SELECT 42 -- the answer\n", .{ .persistent = true }, &diagnostics);
    defer statement.finalize();
    try testing.expect(try statement.step(&diagnostics));
    try testing.expectEqual(@as(i64, 42), statement.getColumnInt(0));

    try testing.expectError(error.Misuse, db.prepare("  -- nothing", .{}, &diagnostics));
    try testing.expectEqualStrings("the SQL text holds no statement", diagnostics.message);
    try testing.expectError(error.Misuse, db.prepare("SELECT 1; SELECT 2", .{}, &diagnostics));
    try testing.expectEqualStrings("the SQL text holds more than one statement, and Database.exec runs several", diagnostics.message);
    try testing.expectError(error.SqlLogic, db.prepare("SELECT 1; SELEC 2", .{}, &diagnostics));
    try testing.expectError(error.SqlLogic, db.prepare("SELECT x FROM nowhere", .{}, &diagnostics));
    try testing.expectEqualStrings("no such table: nowhere", diagnostics.message);
    try testing.expectError(error.SqlLogic, db.prepare("SELECT 1 AS FROM", .{}, &diagnostics));
    try testing.expectEqualStrings("near \"FROM\": syntax error", diagnostics.message);
    try testing.expectEqual(@as(?usize, 12), diagnostics.offset);
    try testing.expectEqual(@as(?usize, 12), db.getErrorOffset());
    const flagged = try db.prepare("SELECT 1", .{ .no_virtual_tables = true, .dont_log = true }, &diagnostics);
    flagged.finalize();
}

test "a busy timeout makes a second writer wait for the first" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try tmpPath(&buffer, &tmp, "busy.db");
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();

    const first = try open(path, .{}, &diagnostics);
    defer first.close();
    const second = try open(path, .{}, &diagnostics);
    defer second.close();
    try first.exec("CREATE TABLE t (x INTEGER)", &diagnostics);

    try first.exec("BEGIN IMMEDIATE", &diagnostics);
    second.setBusyTimeout(.zero);
    try testing.expectError(error.Busy, second.exec("BEGIN IMMEDIATE", &diagnostics));
    try testing.expectEqual(sqlite.ResultCode.busy, diagnostics.code);
    try testing.expectEqualStrings("database is locked", diagnostics.message);

    const counter = struct {
        fn onBusy(count: u32, calls: *u32) BusyResult {
            calls.* = count + 1;
            return if (count < 2) .retry else .fail;
        }
    };
    var calls: u32 = 0;
    second.setBusyHandler(counter.onBusy, &calls);
    try testing.expectError(error.Busy, second.exec("BEGIN IMMEDIATE", &diagnostics));
    try testing.expectEqual(@as(u32, 3), calls);
    second.setBusyHandler(null, {});
    try first.exec("COMMIT", &diagnostics);
    try second.exec("BEGIN IMMEDIATE; COMMIT", &diagnostics);
}

test "transactions" {
    const db = try openMemory();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    try db.exec("CREATE TABLE t (x INTEGER)", &diagnostics);
    try testing.expect(db.isAutocommit());
    try testing.expectEqual(TransactionState.none, db.getTransactionState(null).?);
    try db.exec("BEGIN", &diagnostics);
    try testing.expect(!db.isAutocommit());
    try db.exec("INSERT INTO t VALUES (1)", &diagnostics);
    try testing.expectEqual(TransactionState.write, db.getTransactionState("main").?);
    try testing.expectEqual(@as(?TransactionState, null), db.getTransactionState("nowhere"));
    try db.exec("ROLLBACK", &diagnostics);
    try testing.expect(db.isAutocommit());
}

test "schema names and read-only schemas" {
    const db = try openMemory();
    defer db.close();
    try testing.expectEqualStrings("main", db.getSchemaName(0).?);
    try testing.expectEqualStrings("temp", db.getSchemaName(1).?);
    try testing.expectEqual(@as(?[:0]const u8, null), db.getSchemaName(2));
    try testing.expectEqual(@as(?bool, false), db.isReadOnly("main"));
    try testing.expectEqual(@as(?bool, null), db.isReadOnly("nowhere"));
}

test "user_version" {
    const db = try openMemory();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    try testing.expectEqual(@as(i32, 0), try db.getUserVersion(&diagnostics));
    try db.setUserVersion(7, &diagnostics);
    try testing.expectEqual(@as(i32, 7), try db.getUserVersion(&diagnostics));
    try db.setUserVersion(-2, &diagnostics);
    try testing.expectEqual(@as(i32, -2), try db.getUserVersion(&diagnostics));
}

test "WAL: checkpoints, the automatic checkpoint and the hook" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try tmpPath(&buffer, &tmp, "wal.db");
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    const db = try open(path, .{}, &diagnostics);
    defer db.close();

    const before = try db.checkpointWal(null, .passive, &diagnostics);
    try testing.expectEqual(@as(?u32, null), before.log_frames);

    try db.exec("PRAGMA journal_mode = WAL", &diagnostics);
    db.setWalAutoCheckpoint(null);
    try db.exec("CREATE TABLE t (x INTEGER); INSERT INTO t VALUES (1)", &diagnostics);
    const noop = try db.checkpointWal("main", .noop, &diagnostics);
    try testing.expect(noop.log_frames.? > 0);
    const truncated = try db.checkpointWal("main", .truncate, &diagnostics);
    try testing.expectEqual(@as(?u32, 0), truncated.log_frames);
    try testing.expectError(error.SqlLogic, db.checkpointWal("nowhere", .passive, &diagnostics));
    try testing.expectEqualStrings("unknown database: nowhere", diagnostics.message);

    const Recorder = struct {
        commits: u32 = 0,
        frames: u32 = 0,
        is_failing: bool = false,

        fn onCommit(_: Database, schema: [:0]const u8, frames: u32, recorder: *@This()) Error!void {
            std.debug.assert(std.mem.eql(u8, schema, "main"));
            recorder.commits += 1;
            recorder.frames = frames;
            if (recorder.is_failing) return error.ReadOnly;
        }
    };
    var recorder: Recorder = .{};
    db.setWalHook(Recorder.onCommit, &recorder);
    try db.exec("INSERT INTO t VALUES (2)", &diagnostics);
    try testing.expectEqual(@as(u32, 1), recorder.commits);
    try testing.expect(recorder.frames > 0);
    recorder.is_failing = true;
    try testing.expectError(error.ReadOnly, db.exec("INSERT INTO t VALUES (3)", &diagnostics));
    db.setWalHook(null, {});
    try db.exec("INSERT INTO t VALUES (4)", &diagnostics);
    try testing.expectEqual(@as(u32, 2), recorder.commits);
    db.setWalAutoCheckpoint(1000);
    try db.flushCache();
    db.releaseMemory();
}

test interrupt {
    const db = try openMemory();
    defer db.close();
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    // A query that counts without end, stopped after its first row.
    const counting = try db.prepare("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) SELECT i FROM n", .{}, &diagnostics);
    defer counting.finalize();
    try testing.expect(try counting.step(&diagnostics));
    try testing.expect(!db.isInterrupted());
    db.interrupt();
    try testing.expect(db.isInterrupted());
    try testing.expectError(error.Interrupted, counting.step(&diagnostics));
    try testing.expectEqual(sqlite.ResultCode.interrupt, diagnostics.code);
}

test setExtendedResultCodes {
    const db = try openMemory();
    defer db.close();
    db.setExtendedResultCodes(true);
    db.setExtendedResultCodes(false);
}

/// The absolute path of `name` in the temporary directory `tmp`.
fn tmpPath(buffer: []u8, tmp: *testing.TmpDir, name: []const u8) ![:0]const u8 {
    const io = testing.io;
    var dir_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(io, &dir_buffer);
    return std.mem.printSentinel(buffer, "{s}/{s}", .{ dir_buffer[0..len], name }, 0);
}
