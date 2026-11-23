// SPDX-License-Identifier: GPL-3.0-or-later

//! Zig bindings for SQLite, the embedded SQL database engine.
//!
//! There are two layers. `c` is `sqlite3.h` exactly as `zig translate-c`
//! reads it. Everything else in this module is the Zig layer on top of it,
//! and it is what callers use: `Database` and `Statement` are small values
//! with methods, one method for each C function, named the way the standard
//! library would name it. `sqlite3_prepare_v3` is `Database.prepare`. Every
//! doc comment names the C function it wraps.
//!
//!     var diagnostics: sqlite.Diagnostics = .{};
//!     defer diagnostics.deinit();
//!
//!     const db: sqlite.Database = try .open("notes.db", .{}, &diagnostics);
//!     defer db.close();
//!     try db.exec("CREATE TABLE IF NOT EXISTS note (body TEXT NOT NULL)", &diagnostics);
//!
//!     const insert = try db.prepare("INSERT INTO note (body) VALUES (?1)", .{}, &diagnostics);
//!     defer insert.finalize();
//!     try insert.bindAll(.{"Buy milk"});
//!     _ = try insert.step(&diagnostics);
//!
//! A failure is an error from `Error`. A function whose failure SQLite
//! explains in words takes a `?*Diagnostics` last and fills it with the
//! extended result code and SQLite's message.
//!
//! `query` holds statements whose SQL text the compiler reads. It calls only
//! the declarations of this layer, checks the values of each call against the
//! text, and reads rows into Zig types in one call.

const std = @import("std");

/// The raw layer: `sqlite3.h` translated to Zig at build time.
pub const c = @import("c");

pub const Database = @import("Database.zig");
pub const Statement = @import("Statement.zig");
pub const Diagnostics = @import("Diagnostics.zig");

/// Statements whose SQL text the compiler checks, and rows read into Zig
/// types. It wraps no C function, so `src/upstream.zig` does not list it.
pub const query = @import("query.zig");

/// The version of SQLite in `sqlite3.h`, which is the version this module
/// compiles. `SQLITE_VERSION_NUMBER`.
pub const version: std.SemanticVersion = versionFromNumber(c.SQLITE_VERSION_NUMBER);

/// The same version as text, such as "3.54.1". `SQLITE_VERSION`.
pub const version_string: [:0]const u8 = c.SQLITE_VERSION;

/// The date, time and hash of the check-in that `sqlite3.h` comes from.
/// `SQLITE_SOURCE_ID`.
pub const source_id: [:0]const u8 = c.SQLITE_SOURCE_ID;

/// Every failure SQLite reports through a primary result code. The extended
/// code and SQLite's message are in `Diagnostics`.
pub const Error = error{
    /// `SQLITE_ERROR`, which SQLite calls an SQL logic error. The SQL does
    /// not parse, names a table or column that does not exist, or failed
    /// while it ran.
    SqlLogic,
    /// `SQLITE_INTERNAL`: SQLite failed internally.
    InternalFailure,
    /// `SQLITE_PERM`: the access mode a new database asked for cannot be
    /// granted.
    AccessDenied,
    /// `SQLITE_ABORT`: an operation stopped before it finished, for example
    /// because a ROLLBACK cancelled a statement that was still reading.
    Aborted,
    /// `SQLITE_BUSY`: another connection holds a lock this one needs, and
    /// the busy timeout or busy handler gave up waiting for it.
    Busy,
    /// `SQLITE_LOCKED`: the same connection, or one sharing its cache, holds
    /// a conflicting lock.
    Locked,
    /// `SQLITE_NOMEM`: an allocation failed.
    OutOfMemory,
    /// `SQLITE_READONLY`: the statement writes to a database it may only
    /// read.
    ReadOnly,
    /// `SQLITE_INTERRUPT`: `Database.interrupt` stopped the operation.
    Interrupted,
    /// `SQLITE_IOERR`: the operating system reported an I/O error.
    InputOutput,
    /// `SQLITE_CORRUPT`: the database file is damaged.
    Corrupt,
    /// `SQLITE_NOTFOUND`: SQLite does not know the operation, such as a file
    /// control.
    UnknownOperation,
    /// `SQLITE_FULL`: the disk is full, or the database reached its size
    /// limit.
    NoSpaceLeft,
    /// `SQLITE_CANTOPEN`: SQLite cannot open the file.
    CannotOpen,
    /// `SQLITE_PROTOCOL`: the file locking protocol failed.
    LockingProtocol,
    /// `SQLITE_EMPTY`, which SQLite does not use.
    Empty,
    /// `SQLITE_SCHEMA`: the schema changed while a statement ran.
    SchemaChanged,
    /// `SQLITE_TOOBIG`: a string or blob is longer than SQLite allows.
    TooBig,
    /// `SQLITE_CONSTRAINT`: a constraint failed, such as UNIQUE or NOT NULL.
    ConstraintFailed,
    /// `SQLITE_MISMATCH`: a value has the wrong datatype, or a column read
    /// does not have the type the caller asked for.
    TypeMismatch,
    /// `SQLITE_MISUSE`: the library was called the wrong way.
    Misuse,
    /// `SQLITE_NOLFS`: the file is larger than the operating system lets
    /// SQLite handle.
    NoLargeFileSupport,
    /// `SQLITE_AUTH`: the authorizer refused the statement.
    AuthorizationDenied,
    /// `SQLITE_FORMAT`, which SQLite does not use.
    Format,
    /// `SQLITE_RANGE`: a parameter or column index is out of range.
    OutOfRange,
    /// `SQLITE_NOTADB`: the file is not an SQLite database.
    NotADatabase,
    /// A code that SQLite does not define as a failure.
    Unexpected,
};

/// A result code, primary or extended, as SQLite reports it. The low eight
/// bits are the primary code. An extended code says more, as
/// `.constraint_unique` does for `.constraint`. SQLite may add codes, so the
/// enum is open.
pub const ResultCode = enum(c_int) {
    /// `SQLITE_OK`
    ok = c.SQLITE_OK,
    /// `SQLITE_ERROR`
    @"error" = c.SQLITE_ERROR,
    /// `SQLITE_INTERNAL`
    internal = c.SQLITE_INTERNAL,
    /// `SQLITE_PERM`
    permission = c.SQLITE_PERM,
    /// `SQLITE_ABORT`
    abort = c.SQLITE_ABORT,
    /// `SQLITE_BUSY`
    busy = c.SQLITE_BUSY,
    /// `SQLITE_LOCKED`
    locked = c.SQLITE_LOCKED,
    /// `SQLITE_NOMEM`
    no_memory = c.SQLITE_NOMEM,
    /// `SQLITE_READONLY`
    read_only = c.SQLITE_READONLY,
    /// `SQLITE_INTERRUPT`
    interrupt = c.SQLITE_INTERRUPT,
    /// `SQLITE_IOERR`
    io_error = c.SQLITE_IOERR,
    /// `SQLITE_CORRUPT`
    corrupt = c.SQLITE_CORRUPT,
    /// `SQLITE_NOTFOUND`
    not_found = c.SQLITE_NOTFOUND,
    /// `SQLITE_FULL`
    full = c.SQLITE_FULL,
    /// `SQLITE_CANTOPEN`
    cannot_open = c.SQLITE_CANTOPEN,
    /// `SQLITE_PROTOCOL`
    protocol = c.SQLITE_PROTOCOL,
    /// `SQLITE_EMPTY`
    empty = c.SQLITE_EMPTY,
    /// `SQLITE_SCHEMA`
    schema = c.SQLITE_SCHEMA,
    /// `SQLITE_TOOBIG`
    too_big = c.SQLITE_TOOBIG,
    /// `SQLITE_CONSTRAINT`
    constraint = c.SQLITE_CONSTRAINT,
    /// `SQLITE_MISMATCH`
    mismatch = c.SQLITE_MISMATCH,
    /// `SQLITE_MISUSE`
    misuse = c.SQLITE_MISUSE,
    /// `SQLITE_NOLFS`
    no_large_file_support = c.SQLITE_NOLFS,
    /// `SQLITE_AUTH`
    authorization = c.SQLITE_AUTH,
    /// `SQLITE_FORMAT`
    format = c.SQLITE_FORMAT,
    /// `SQLITE_RANGE`
    range = c.SQLITE_RANGE,
    /// `SQLITE_NOTADB`
    not_a_database = c.SQLITE_NOTADB,
    /// `SQLITE_NOTICE`
    notice = c.SQLITE_NOTICE,
    /// `SQLITE_WARNING`
    warning = c.SQLITE_WARNING,
    /// `SQLITE_ROW`
    row = c.SQLITE_ROW,
    /// `SQLITE_DONE`
    done = c.SQLITE_DONE,
    /// `SQLITE_ERROR_MISSING_COLLSEQ`
    error_missing_collating_sequence = c.SQLITE_ERROR_MISSING_COLLSEQ,
    /// `SQLITE_ERROR_RETRY`
    error_retry = c.SQLITE_ERROR_RETRY,
    /// `SQLITE_ERROR_SNAPSHOT`
    error_snapshot = c.SQLITE_ERROR_SNAPSHOT,
    /// `SQLITE_ERROR_RESERVESIZE`
    error_reserve_size = c.SQLITE_ERROR_RESERVESIZE,
    /// `SQLITE_ERROR_KEY`
    error_key = c.SQLITE_ERROR_KEY,
    /// `SQLITE_ERROR_UNABLE`
    error_unable = c.SQLITE_ERROR_UNABLE,
    /// `SQLITE_IOERR_READ`
    io_error_read = c.SQLITE_IOERR_READ,
    /// `SQLITE_IOERR_SHORT_READ`
    io_error_short_read = c.SQLITE_IOERR_SHORT_READ,
    /// `SQLITE_IOERR_WRITE`
    io_error_write = c.SQLITE_IOERR_WRITE,
    /// `SQLITE_IOERR_FSYNC`
    io_error_fsync = c.SQLITE_IOERR_FSYNC,
    /// `SQLITE_IOERR_DIR_FSYNC`
    io_error_directory_fsync = c.SQLITE_IOERR_DIR_FSYNC,
    /// `SQLITE_IOERR_TRUNCATE`
    io_error_truncate = c.SQLITE_IOERR_TRUNCATE,
    /// `SQLITE_IOERR_FSTAT`
    io_error_fstat = c.SQLITE_IOERR_FSTAT,
    /// `SQLITE_IOERR_UNLOCK`
    io_error_unlock = c.SQLITE_IOERR_UNLOCK,
    /// `SQLITE_IOERR_RDLOCK`
    io_error_read_lock = c.SQLITE_IOERR_RDLOCK,
    /// `SQLITE_IOERR_DELETE`
    io_error_delete = c.SQLITE_IOERR_DELETE,
    /// `SQLITE_IOERR_BLOCKED`
    io_error_blocked = c.SQLITE_IOERR_BLOCKED,
    /// `SQLITE_IOERR_NOMEM`
    io_error_no_memory = c.SQLITE_IOERR_NOMEM,
    /// `SQLITE_IOERR_ACCESS`
    io_error_access = c.SQLITE_IOERR_ACCESS,
    /// `SQLITE_IOERR_CHECKRESERVEDLOCK`
    io_error_check_reserved_lock = c.SQLITE_IOERR_CHECKRESERVEDLOCK,
    /// `SQLITE_IOERR_LOCK`
    io_error_lock = c.SQLITE_IOERR_LOCK,
    /// `SQLITE_IOERR_CLOSE`
    io_error_close = c.SQLITE_IOERR_CLOSE,
    /// `SQLITE_IOERR_DIR_CLOSE`
    io_error_directory_close = c.SQLITE_IOERR_DIR_CLOSE,
    /// `SQLITE_IOERR_SHMOPEN`
    io_error_shared_memory_open = c.SQLITE_IOERR_SHMOPEN,
    /// `SQLITE_IOERR_SHMSIZE`
    io_error_shared_memory_size = c.SQLITE_IOERR_SHMSIZE,
    /// `SQLITE_IOERR_SHMLOCK`
    io_error_shared_memory_lock = c.SQLITE_IOERR_SHMLOCK,
    /// `SQLITE_IOERR_SHMMAP`
    io_error_shared_memory_map = c.SQLITE_IOERR_SHMMAP,
    /// `SQLITE_IOERR_SEEK`
    io_error_seek = c.SQLITE_IOERR_SEEK,
    /// `SQLITE_IOERR_DELETE_NOENT`
    io_error_delete_not_found = c.SQLITE_IOERR_DELETE_NOENT,
    /// `SQLITE_IOERR_MMAP`
    io_error_mmap = c.SQLITE_IOERR_MMAP,
    /// `SQLITE_IOERR_GETTEMPPATH`
    io_error_get_temp_path = c.SQLITE_IOERR_GETTEMPPATH,
    /// `SQLITE_IOERR_CONVPATH`
    io_error_convert_path = c.SQLITE_IOERR_CONVPATH,
    /// `SQLITE_IOERR_VNODE`
    io_error_vnode = c.SQLITE_IOERR_VNODE,
    /// `SQLITE_IOERR_AUTH`
    io_error_authorization = c.SQLITE_IOERR_AUTH,
    /// `SQLITE_IOERR_BEGIN_ATOMIC`
    io_error_begin_atomic = c.SQLITE_IOERR_BEGIN_ATOMIC,
    /// `SQLITE_IOERR_COMMIT_ATOMIC`
    io_error_commit_atomic = c.SQLITE_IOERR_COMMIT_ATOMIC,
    /// `SQLITE_IOERR_ROLLBACK_ATOMIC`
    io_error_rollback_atomic = c.SQLITE_IOERR_ROLLBACK_ATOMIC,
    /// `SQLITE_IOERR_DATA`
    io_error_data = c.SQLITE_IOERR_DATA,
    /// `SQLITE_IOERR_CORRUPTFS`
    io_error_corrupt_file_system = c.SQLITE_IOERR_CORRUPTFS,
    /// `SQLITE_IOERR_IN_PAGE`
    io_error_in_page = c.SQLITE_IOERR_IN_PAGE,
    /// `SQLITE_IOERR_BADKEY`
    io_error_bad_key = c.SQLITE_IOERR_BADKEY,
    /// `SQLITE_IOERR_CODEC`
    io_error_codec = c.SQLITE_IOERR_CODEC,
    /// `SQLITE_LOCKED_SHAREDCACHE`
    locked_shared_cache = c.SQLITE_LOCKED_SHAREDCACHE,
    /// `SQLITE_LOCKED_VTAB`
    locked_virtual_table = c.SQLITE_LOCKED_VTAB,
    /// `SQLITE_BUSY_RECOVERY`
    busy_recovery = c.SQLITE_BUSY_RECOVERY,
    /// `SQLITE_BUSY_SNAPSHOT`
    busy_snapshot = c.SQLITE_BUSY_SNAPSHOT,
    /// `SQLITE_BUSY_TIMEOUT`
    busy_timeout = c.SQLITE_BUSY_TIMEOUT,
    /// `SQLITE_CANTOPEN_NOTEMPDIR`
    cannot_open_no_temp_directory = c.SQLITE_CANTOPEN_NOTEMPDIR,
    /// `SQLITE_CANTOPEN_ISDIR`
    cannot_open_is_directory = c.SQLITE_CANTOPEN_ISDIR,
    /// `SQLITE_CANTOPEN_FULLPATH`
    cannot_open_full_path = c.SQLITE_CANTOPEN_FULLPATH,
    /// `SQLITE_CANTOPEN_CONVPATH`
    cannot_open_convert_path = c.SQLITE_CANTOPEN_CONVPATH,
    /// `SQLITE_CANTOPEN_DIRTYWAL`
    cannot_open_dirty_wal = c.SQLITE_CANTOPEN_DIRTYWAL,
    /// `SQLITE_CANTOPEN_SYMLINK`
    cannot_open_sym_link = c.SQLITE_CANTOPEN_SYMLINK,
    /// `SQLITE_CORRUPT_VTAB`
    corrupt_virtual_table = c.SQLITE_CORRUPT_VTAB,
    /// `SQLITE_CORRUPT_SEQUENCE`
    corrupt_sequence = c.SQLITE_CORRUPT_SEQUENCE,
    /// `SQLITE_CORRUPT_INDEX`
    corrupt_index = c.SQLITE_CORRUPT_INDEX,
    /// `SQLITE_READONLY_RECOVERY`
    read_only_recovery = c.SQLITE_READONLY_RECOVERY,
    /// `SQLITE_READONLY_CANTLOCK`
    read_only_cannot_lock = c.SQLITE_READONLY_CANTLOCK,
    /// `SQLITE_READONLY_ROLLBACK`
    read_only_rollback = c.SQLITE_READONLY_ROLLBACK,
    /// `SQLITE_READONLY_DBMOVED`
    read_only_database_moved = c.SQLITE_READONLY_DBMOVED,
    /// `SQLITE_READONLY_CANTINIT`
    read_only_cannot_initialize = c.SQLITE_READONLY_CANTINIT,
    /// `SQLITE_READONLY_DIRECTORY`
    read_only_directory = c.SQLITE_READONLY_DIRECTORY,
    /// `SQLITE_ABORT_ROLLBACK`
    abort_rollback = c.SQLITE_ABORT_ROLLBACK,
    /// `SQLITE_CONSTRAINT_CHECK`
    constraint_check = c.SQLITE_CONSTRAINT_CHECK,
    /// `SQLITE_CONSTRAINT_COMMITHOOK`
    constraint_commit_hook = c.SQLITE_CONSTRAINT_COMMITHOOK,
    /// `SQLITE_CONSTRAINT_FOREIGNKEY`
    constraint_foreign_key = c.SQLITE_CONSTRAINT_FOREIGNKEY,
    /// `SQLITE_CONSTRAINT_FUNCTION`
    constraint_function = c.SQLITE_CONSTRAINT_FUNCTION,
    /// `SQLITE_CONSTRAINT_NOTNULL`
    constraint_not_null = c.SQLITE_CONSTRAINT_NOTNULL,
    /// `SQLITE_CONSTRAINT_PRIMARYKEY`
    constraint_primary_key = c.SQLITE_CONSTRAINT_PRIMARYKEY,
    /// `SQLITE_CONSTRAINT_TRIGGER`
    constraint_trigger = c.SQLITE_CONSTRAINT_TRIGGER,
    /// `SQLITE_CONSTRAINT_UNIQUE`
    constraint_unique = c.SQLITE_CONSTRAINT_UNIQUE,
    /// `SQLITE_CONSTRAINT_VTAB`
    constraint_virtual_table = c.SQLITE_CONSTRAINT_VTAB,
    /// `SQLITE_CONSTRAINT_ROWID`
    constraint_rowid = c.SQLITE_CONSTRAINT_ROWID,
    /// `SQLITE_CONSTRAINT_PINNED`
    constraint_pinned = c.SQLITE_CONSTRAINT_PINNED,
    /// `SQLITE_CONSTRAINT_DATATYPE`
    constraint_datatype = c.SQLITE_CONSTRAINT_DATATYPE,
    /// `SQLITE_NOTICE_RECOVER_WAL`
    notice_recover_wal = c.SQLITE_NOTICE_RECOVER_WAL,
    /// `SQLITE_NOTICE_RECOVER_ROLLBACK`
    notice_recover_rollback = c.SQLITE_NOTICE_RECOVER_ROLLBACK,
    /// `SQLITE_NOTICE_RBU`
    notice_rbu = c.SQLITE_NOTICE_RBU,
    /// `SQLITE_WARNING_AUTOINDEX`
    warning_automatic_index = c.SQLITE_WARNING_AUTOINDEX,
    /// `SQLITE_AUTH_USER`
    authorization_user = c.SQLITE_AUTH_USER,
    /// `SQLITE_OK_LOAD_PERMANENTLY`
    ok_load_permanently = c.SQLITE_OK_LOAD_PERMANENTLY,
    /// `SQLITE_OK_SYMLINK`
    ok_sym_link = c.SQLITE_OK_SYMLINK,
    _,

    /// The primary code of `code`, its low eight bits: `.constraint` for
    /// `.constraint_unique`.
    pub fn primary(code: ResultCode) ResultCode {
        return @fromBackingInt(@backingInt(code) & 0xff);
    }

    /// Fails with the error of `code`'s primary code. `.ok`, `.row` and
    /// `.done` and their extended codes are success. `.notice`, `.warning`
    /// and codes SQLite does not define are `error.Unexpected`, because
    /// SQLite only logs the first two and never returns them. This is the
    /// one place that maps codes to errors.
    pub fn err(code: ResultCode) Error!void {
        return switch (code.primary()) {
            .ok, .row, .done => {},
            .@"error" => error.SqlLogic,
            .internal => error.InternalFailure,
            .permission => error.AccessDenied,
            .abort => error.Aborted,
            .busy => error.Busy,
            .locked => error.Locked,
            .no_memory => error.OutOfMemory,
            .read_only => error.ReadOnly,
            .interrupt => error.Interrupted,
            .io_error => error.InputOutput,
            .corrupt => error.Corrupt,
            .not_found => error.UnknownOperation,
            .full => error.NoSpaceLeft,
            .cannot_open => error.CannotOpen,
            .protocol => error.LockingProtocol,
            .empty => error.Empty,
            .schema => error.SchemaChanged,
            .too_big => error.TooBig,
            .constraint => error.ConstraintFailed,
            .mismatch => error.TypeMismatch,
            .misuse => error.Misuse,
            .no_large_file_support => error.NoLargeFileSupport,
            .authorization => error.AuthorizationDenied,
            .format => error.Format,
            .range => error.OutOfRange,
            .not_a_database => error.NotADatabase,
            else => error.Unexpected,
        };
    }

    /// The primary code that stands for `e`, for a callback that tells
    /// SQLite it failed. `error.Unexpected` is `.@"error"`.
    pub fn fromError(e: Error) ResultCode {
        return switch (e) {
            error.SqlLogic, error.Unexpected => .@"error",
            error.InternalFailure => .internal,
            error.AccessDenied => .permission,
            error.Aborted => .abort,
            error.Busy => .busy,
            error.Locked => .locked,
            error.OutOfMemory => .no_memory,
            error.ReadOnly => .read_only,
            error.Interrupted => .interrupt,
            error.InputOutput => .io_error,
            error.Corrupt => .corrupt,
            error.UnknownOperation => .not_found,
            error.NoSpaceLeft => .full,
            error.CannotOpen => .cannot_open,
            error.LockingProtocol => .protocol,
            error.Empty => .empty,
            error.SchemaChanged => .schema,
            error.TooBig => .too_big,
            error.ConstraintFailed => .constraint,
            error.TypeMismatch => .mismatch,
            error.Misuse => .misuse,
            error.NoLargeFileSupport => .no_large_file_support,
            error.AuthorizationDenied => .authorization,
            error.Format => .format,
            error.OutOfRange => .range,
            error.NotADatabase => .not_a_database,
        };
    }

    /// The English description of `code`, such as "constraint failed". The
    /// text is static. Wraps `sqlite3_errstr`.
    pub fn describe(code: ResultCode) [:0]const u8 {
        return std.mem.span(c.sqlite3_errstr(@backingInt(code)));
    }
};

/// The datatype of a value: SQLite's storage classes. `SQLITE_INTEGER`,
/// `SQLITE_FLOAT`, `SQLITE_TEXT`, `SQLITE_BLOB` and `SQLITE_NULL`.
pub const Datatype = enum(c_int) {
    /// `SQLITE_INTEGER`: a signed integer of up to eight bytes.
    integer = c.SQLITE_INTEGER,
    /// `SQLITE_FLOAT`: an IEEE floating-point number of eight bytes.
    float = c.SQLITE_FLOAT,
    /// `SQLITE_TEXT`, also `SQLITE3_TEXT`: text.
    text = c.SQLITE_TEXT,
    /// `SQLITE_BLOB`: bytes, stored as they are.
    blob = c.SQLITE_BLOB,
    /// `SQLITE_NULL`: no value.
    null = c.SQLITE_NULL,
};

/// Bytes that `Statement.bind` binds as a BLOB, and that
/// `Statement.getColumn` reads from one. A plain `[]const u8` is TEXT.
pub const Blob = struct {
    /// The bytes. A blob read from a column stays valid until the statement
    /// steps, resets or finalizes.
    bytes: []const u8,
};

/// How SQLite was compiled to treat threads. `SQLITE_THREADSAFE`.
pub const ThreadingMode = enum(c_int) {
    /// No mutexes: one thread at a time may use SQLite at all.
    single_thread = 0,
    /// Every connection is protected by a mutex, so threads may share one.
    serialized = 1,
    /// Threads may use SQLite at once, each with its own connection.
    multi_thread = 2,
};

/// The version of the SQLite that is linked in, decoded from its number.
/// It equals `version`, because this module compiles SQLite into the
/// program. Wraps `sqlite3_libversion_number`.
pub fn getVersion() std.SemanticVersion {
    return versionFromNumber(c.sqlite3_libversion_number());
}

/// The version of the SQLite that is linked in, as text. Wraps
/// `sqlite3_libversion`.
pub fn getVersionString() [:0]const u8 {
    return std.mem.span(c.sqlite3_libversion());
}

/// The check-in of the SQLite that is linked in, as `source_id` writes it.
/// Wraps `sqlite3_sourceid`.
pub fn getSourceId() [:0]const u8 {
    return std.mem.span(c.sqlite3_sourceid());
}

/// The threading mode SQLite was compiled with. Wraps `sqlite3_threadsafe`.
pub fn getThreadingMode() ThreadingMode {
    return @fromBackingInt(c.sqlite3_threadsafe());
}

/// Whether SQLite was compiled with the option `name`, given with or
/// without its `SQLITE_` prefix, such as "DQS=0" or "THREADSAFE=1". Wraps
/// `sqlite3_compileoption_used`.
pub fn isCompileOptionUsed(name: [:0]const u8) bool {
    return c.sqlite3_compileoption_used(name) != 0;
}

/// The compile-time option at `index`, without its `SQLITE_` prefix, or null
/// past the last one. Wraps `sqlite3_compileoption_get`.
pub fn getCompileOption(index: usize) ?[:0]const u8 {
    const n = std.math.cast(c_int, index) orelse return null;
    const option = c.sqlite3_compileoption_get(n) orelse return null;
    return std.mem.span(option);
}

/// Prepares SQLite for use. SQLite calls it by itself before the first
/// connection opens, so a program needs it only to set SQLite up before
/// then. Wraps `sqlite3_initialize`.
pub fn initialize() Error!void {
    return result.check(c.sqlite3_initialize());
}

/// Releases what `initialize` set up. Close every connection first. Wraps
/// `sqlite3_shutdown`.
pub fn shutdown() Error!void {
    return result.check(c.sqlite3_shutdown());
}

/// Whether `sql` ends with a complete SQL statement: a semicolon outside
/// any string, identifier or comment. It does not check the syntax. Wraps
/// `sqlite3_complete`.
pub fn isComplete(sql: [:0]const u8) error{OutOfMemory}!bool {
    return switch (c.sqlite3_complete(sql)) {
        0 => false,
        c.SQLITE_NOMEM => error.OutOfMemory,
        else => true,
    };
}

/// `X*1000000 + Y*1000 + Z` as the version X.Y.Z.
fn versionFromNumber(number: c_int) std.SemanticVersion {
    const n: u32 = @intCast(number);
    return .{ .major = n / 1_000_000, .minor = (n / 1000) % 1000, .patch = n % 1000 };
}

const result = @import("result.zig");
const testing = std.testing;

test {
    _ = result;
    _ = @import("callback.zig");
    testing.refAllDecls(@This());
    testing.refAllDecls(Database);
    testing.refAllDecls(Statement);
    testing.refAllDecls(Diagnostics);
}

test version {
    try testing.expectEqual(@as(usize, 3), version.major);
    var buffer: [32]u8 = undefined;
    try testing.expectEqualStrings(version_string, try std.mem.print(&buffer, "{f}", .{version}));
}

test getVersion {
    try testing.expectEqual(version, getVersion());
    try testing.expectEqualStrings(version_string, getVersionString());
    try testing.expectEqualStrings(source_id, getSourceId());
}

test getThreadingMode {
    try testing.expectEqual(ThreadingMode.serialized, getThreadingMode());
}

test isCompileOptionUsed {
    try testing.expect(isCompileOptionUsed("THREADSAFE=1"));
    try testing.expect(isCompileOptionUsed("SQLITE_DQS=0"));
    try testing.expect(isCompileOptionUsed("OMIT_LOAD_EXTENSION"));
    try testing.expect(!isCompileOptionUsed("ENABLE_RTREE"));
}

test getCompileOption {
    var count: usize = 0;
    var has_dqs = false;
    while (getCompileOption(count)) |option| : (count += 1) {
        if (std.mem.eql(u8, option, "DQS=0")) has_dqs = true;
    }
    try testing.expect(count > 3);
    try testing.expect(has_dqs);
    try testing.expectEqual(@as(?[:0]const u8, null), getCompileOption(std.math.maxInt(usize)));
}

test initialize {
    try initialize();
}

test isComplete {
    try testing.expect(try isComplete("SELECT 1;"));
    try testing.expect(try isComplete("SELECT 1; -- done\n"));
    try testing.expect(!try isComplete("SELECT 1"));
    try testing.expect(!try isComplete("SELECT ';"));
}

test "ResultCode.err and ResultCode.fromError are inverses on the primary codes" {
    inline for (@typeInfo(Error).error_set.error_names.?) |name| {
        const e = @field(Error, name);
        // `error.Unexpected` stands for no code of its own.
        if (e != error.Unexpected) try testing.expectError(e, ResultCode.fromError(e).err());
    }
    try testing.expectEqual(ResultCode.@"error", ResultCode.fromError(error.Unexpected));
    try ResultCode.ok.err();
    try ResultCode.row.err();
    try ResultCode.done.err();
    try ResultCode.ok_sym_link.err();
    try testing.expectError(error.ConstraintFailed, ResultCode.constraint_foreign_key.err());
    try testing.expectError(error.Unexpected, ResultCode.warning_automatic_index.err());
    try testing.expectError(error.Unexpected, @as(ResultCode, @fromBackingInt(99)).err());
}

test ResultCode {
    try testing.expectEqual(ResultCode.constraint, ResultCode.constraint_unique.primary());
    try testing.expectEqual(ResultCode.io_error, ResultCode.io_error_short_read.primary());
    try testing.expectEqualStrings("constraint failed", ResultCode.constraint_unique.describe());
    try testing.expectEqualStrings("SQL logic error", ResultCode.@"error".describe());
    const unknown: ResultCode = @fromBackingInt(0x7f00 | c.SQLITE_BUSY);
    try testing.expectEqual(ResultCode.busy, unknown.primary());
}
