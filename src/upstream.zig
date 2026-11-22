// SPDX-License-Identifier: GPL-3.0-or-later

//! An account of every declaration in `sqlite3.h`: each function, variable,
//! type, callback and constant, and what stands for it in Zig.
//!
//! The tests at the bottom read the `sqlite3.h` of the pinned SQLite
//! release and fail when a declaration is not listed here, when an entry
//! here no longer matches the header, or when an entry points at something
//! that does not exist. Each entry holds the C declaration in full, so a
//! declaration that changed is named as changed, with both forms printed.
//! Another test reads the symbols of the compiled library and fails when a
//! function is missing that an entry needs, or present that an entry says
//! the build leaves out.
//!
//! After moving to a new SQLite release, run `zig build test`. Its output
//! is the list of what to do.
//!
//! A Zig name is the one the standard library would give, so it does not
//! have to resemble the C name. The entry here and the "Wraps" in the doc
//! comment are what tie the two together.

const std = @import("std");
const sqlite = @import("sqlite");
const build_options = @import("build_options");
const header = @import("header.zig");

/// One declaration of `sqlite3.h` and what stands for it in Zig.
pub const Entry = struct {
    /// The declaration as `sqlite3.h` writes it, on one line and without the
    /// semicolon. `header.zig` describes the exact form.
    c: []const u8,
    zig: Disposition,
};

/// What stands for a declaration in Zig.
pub const Disposition = union(enum) {
    /// A declaration of the Zig layer wraps it or stands for it. The path
    /// starts at the module root, as in `Statement.bindText`.
    bound: []const u8,
    /// Zig code uses this declaration of the standard library instead.
    std: []const u8,
    /// C keeps it beside a newer form that does the same job, or for
    /// programs written before that form existed. The path names the
    /// declaration of the Zig layer that does its job.
    superseded: []const u8,
    /// The build compiles SQLite without the feature it belongs to, so the
    /// library does not have it.
    not_compiled: Feature,
    /// Not bound yet. A later version of these bindings may bind it.
    unbound,
    /// Nothing in Zig corresponds to it.
    none: Reason,
};

/// A part of SQLite that the build leaves out, and the compile-time option
/// that decides it. README.md says why for each one.
pub const Feature = enum {
    /// `SQLITE_OMIT_LOAD_EXTENSION`: loading shared libraries.
    load_extension,
    /// `SQLITE_OMIT_DEPRECATED`: the deprecated functions.
    deprecated,
    /// `SQLITE_OMIT_SHARED_CACHE`: connections that share a page cache.
    shared_cache,
    /// `SQLITE_ENABLE_COLUMN_METADATA`, which is off: where a column comes
    /// from.
    column_metadata,
    /// `SQLITE_ENABLE_NORMALIZE`, which is off: SQL text with its literals
    /// taken out.
    normalize,
    /// `SQLITE_ENABLE_UNLOCK_NOTIFY`, which is off.
    unlock_notify,
    /// `SQLITE_ENABLE_PREUPDATE_HOOK`, which is off.
    preupdate_hook,
    /// `SQLITE_ENABLE_SNAPSHOT`, which is off.
    snapshot,
    /// `SQLITE_ENABLE_STMT_SCANSTATUS`, which is off.
    scan_status,
    /// `SQLITE_ENABLE_CARRAY`, which is off: binding C arrays.
    carray,
    /// `SQLITE_ENABLE_SESSION`, which is off: the session extension, whose
    /// header `sqlite3.h` includes.
    session,
    /// `SQLITE_ENABLE_RTREE`, which is off: the R*Tree extension, whose
    /// header `sqlite3.h` includes.
    rtree,
    /// `SQLITE_ENABLE_FTS5`, which is off: full-text search version 5,
    /// whose header `sqlite3.h` includes.
    fts5,
    /// `SQLITE_ENABLE_CEROD`, the compressed and encrypted read-only
    /// database that SQLite's authors sell.
    cerod,
    /// `SQLITE_DEBUG`, which is off: the checks that only a debugging build
    /// of SQLite has.
    debug,
    /// The functions that only Windows builds have.
    windows,
};

/// Why nothing in Zig corresponds to a declaration.
pub const Reason = enum {
    /// It shapes how C declares things: an include guard, a linkage or
    /// calling-convention macro, or a macro for a build configuration that
    /// this one is not.
    c_declaration,
    /// It takes or gives UTF-16 text. Zig text is UTF-8, which the bound
    /// form takes, and `std.unicode` converts the other.
    utf16,
    /// Zig spells it with a built-in type, `i64` or `u64`.
    zig_type,
};

pub const entries = [_]Entry{
    .{ .c = "#define SQLITE3_H", .zig = .{ .none = .c_declaration } },
    .{ .c = "#define SQLITE_EXTERN extern", .zig = .{ .none = .c_declaration } },
    .{ .c = "#define SQLITE_API", .zig = .{ .none = .c_declaration } },
    .{ .c = "#define SQLITE_CDECL", .zig = .{ .none = .c_declaration } },
    .{ .c = "#define SQLITE_APICALL", .zig = .{ .none = .c_declaration } },
    .{ .c = "#define SQLITE_STDCALL SQLITE_APICALL", .zig = .{ .none = .c_declaration } },
    .{ .c = "#define SQLITE_CALLBACK", .zig = .{ .none = .c_declaration } },
    .{ .c = "#define SQLITE_SYSAPI", .zig = .{ .none = .c_declaration } },
    .{ .c = "#define SQLITE_DEPRECATED", .zig = .{ .none = .c_declaration } },
    .{ .c = "#define SQLITE_EXPERIMENTAL", .zig = .{ .none = .c_declaration } },
    .{ .c = "#define SQLITE_VERSION \"3.54.1\"", .zig = .{ .bound = "version_string" } },
    .{ .c = "#define SQLITE_VERSION_NUMBER 3054001", .zig = .{ .bound = "version" } },
    .{ .c = "#define SQLITE_SOURCE_ID \"2026-10-16 14:45:20 555e07ef33f69a0957d24d8e555b702464a131d6f1607f4c3c1e4551e8e6ca76\"", .zig = .{ .bound = "source_id" } },
    .{ .c = "#define SQLITE_SCM_BRANCH \"branch-3.54\"", .zig = .unbound },
    .{ .c = "#define SQLITE_SCM_TAGS \"release version-3.54.1\"", .zig = .unbound },
    .{ .c = "#define SQLITE_SCM_DATETIME \"2026-10-16T14:45:20.546Z\"", .zig = .unbound },
    .{ .c = "SQLITE_API SQLITE_EXTERN const char sqlite3_version[]", .zig = .{ .superseded = "getVersionString" } },
    .{ .c = "SQLITE_API const char *sqlite3_libversion(void)", .zig = .{ .bound = "getVersionString" } },
    .{ .c = "SQLITE_API const char *sqlite3_sourceid(void)", .zig = .{ .bound = "getSourceId" } },
    .{ .c = "SQLITE_API int sqlite3_libversion_number(void)", .zig = .{ .bound = "getVersion" } },
    .{ .c = "SQLITE_API int sqlite3_compileoption_used(const char *zOptName)", .zig = .{ .bound = "isCompileOptionUsed" } },
    .{ .c = "SQLITE_API const char *sqlite3_compileoption_get(int N)", .zig = .{ .bound = "getCompileOption" } },
    .{ .c = "#define sqlite3_compileoption_used(X) 0", .zig = .{ .none = .c_declaration } },
    .{ .c = "#define sqlite3_compileoption_get(X) ((void*)0)", .zig = .{ .none = .c_declaration } },
    .{ .c = "SQLITE_API int sqlite3_threadsafe(void)", .zig = .{ .bound = "getThreadingMode" } },
    .{ .c = "typedef struct sqlite3 sqlite3", .zig = .{ .bound = "Database" } },
    .{ .c = "typedef SQLITE_INT64_TYPE sqlite_int64", .zig = .{ .none = .zig_type } },
    .{ .c = "typedef SQLITE_UINT64_TYPE sqlite_uint64", .zig = .{ .none = .zig_type } },
    .{ .c = "typedef unsigned SQLITE_INT64_TYPE sqlite_uint64", .zig = .{ .none = .zig_type } },
    .{ .c = "typedef __int64 sqlite_int64", .zig = .{ .none = .zig_type } },
    .{ .c = "typedef unsigned __int64 sqlite_uint64", .zig = .{ .none = .zig_type } },
    .{ .c = "typedef long long int sqlite_int64", .zig = .{ .none = .zig_type } },
    .{ .c = "typedef unsigned long long int sqlite_uint64", .zig = .{ .none = .zig_type } },
    .{ .c = "typedef sqlite_int64 sqlite3_int64", .zig = .{ .none = .zig_type } },
    .{ .c = "typedef sqlite_uint64 sqlite3_uint64", .zig = .{ .none = .zig_type } },
    .{ .c = "#define double sqlite3_int64", .zig = .{ .none = .c_declaration } },
    .{ .c = "SQLITE_API int sqlite3_close(sqlite3*)", .zig = .{ .superseded = "Database.close" } },
    .{ .c = "SQLITE_API int sqlite3_close_v2(sqlite3*)", .zig = .{ .bound = "Database.close" } },
    .{ .c = "typedef int (*sqlite3_callback)(void*,int,char**, char**)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_exec(sqlite3*, const char *sql, int (*callback)(void*,int,char**,char**), void *, char **errmsg)", .zig = .{ .bound = "Database.exec" } },
    .{ .c = "#define SQLITE_OK 0", .zig = .{ .bound = "ResultCode.ok" } },
    .{ .c = "#define SQLITE_ERROR 1", .zig = .{ .bound = "ResultCode.error" } },
    .{ .c = "#define SQLITE_INTERNAL 2", .zig = .{ .bound = "ResultCode.internal" } },
    .{ .c = "#define SQLITE_PERM 3", .zig = .{ .bound = "ResultCode.permission" } },
    .{ .c = "#define SQLITE_ABORT 4", .zig = .{ .bound = "ResultCode.abort" } },
    .{ .c = "#define SQLITE_BUSY 5", .zig = .{ .bound = "ResultCode.busy" } },
    .{ .c = "#define SQLITE_LOCKED 6", .zig = .{ .bound = "ResultCode.locked" } },
    .{ .c = "#define SQLITE_NOMEM 7", .zig = .{ .bound = "ResultCode.no_memory" } },
    .{ .c = "#define SQLITE_READONLY 8", .zig = .{ .bound = "ResultCode.read_only" } },
    .{ .c = "#define SQLITE_INTERRUPT 9", .zig = .{ .bound = "ResultCode.interrupt" } },
    .{ .c = "#define SQLITE_IOERR 10", .zig = .{ .bound = "ResultCode.io_error" } },
    .{ .c = "#define SQLITE_CORRUPT 11", .zig = .{ .bound = "ResultCode.corrupt" } },
    .{ .c = "#define SQLITE_NOTFOUND 12", .zig = .{ .bound = "ResultCode.not_found" } },
    .{ .c = "#define SQLITE_FULL 13", .zig = .{ .bound = "ResultCode.full" } },
    .{ .c = "#define SQLITE_CANTOPEN 14", .zig = .{ .bound = "ResultCode.cannot_open" } },
    .{ .c = "#define SQLITE_PROTOCOL 15", .zig = .{ .bound = "ResultCode.protocol" } },
    .{ .c = "#define SQLITE_EMPTY 16", .zig = .{ .bound = "ResultCode.empty" } },
    .{ .c = "#define SQLITE_SCHEMA 17", .zig = .{ .bound = "ResultCode.schema" } },
    .{ .c = "#define SQLITE_TOOBIG 18", .zig = .{ .bound = "ResultCode.too_big" } },
    .{ .c = "#define SQLITE_CONSTRAINT 19", .zig = .{ .bound = "ResultCode.constraint" } },
    .{ .c = "#define SQLITE_MISMATCH 20", .zig = .{ .bound = "ResultCode.mismatch" } },
    .{ .c = "#define SQLITE_MISUSE 21", .zig = .{ .bound = "ResultCode.misuse" } },
    .{ .c = "#define SQLITE_NOLFS 22", .zig = .{ .bound = "ResultCode.no_large_file_support" } },
    .{ .c = "#define SQLITE_AUTH 23", .zig = .{ .bound = "ResultCode.authorization" } },
    .{ .c = "#define SQLITE_FORMAT 24", .zig = .{ .bound = "ResultCode.format" } },
    .{ .c = "#define SQLITE_RANGE 25", .zig = .{ .bound = "ResultCode.range" } },
    .{ .c = "#define SQLITE_NOTADB 26", .zig = .{ .bound = "ResultCode.not_a_database" } },
    .{ .c = "#define SQLITE_NOTICE 27", .zig = .{ .bound = "ResultCode.notice" } },
    .{ .c = "#define SQLITE_WARNING 28", .zig = .{ .bound = "ResultCode.warning" } },
    .{ .c = "#define SQLITE_ROW 100", .zig = .{ .bound = "ResultCode.row" } },
    .{ .c = "#define SQLITE_DONE 101", .zig = .{ .bound = "ResultCode.done" } },
    .{ .c = "#define SQLITE_ERROR_MISSING_COLLSEQ (SQLITE_ERROR | (1<<8))", .zig = .{ .bound = "ResultCode.error_missing_collating_sequence" } },
    .{ .c = "#define SQLITE_ERROR_RETRY (SQLITE_ERROR | (2<<8))", .zig = .{ .bound = "ResultCode.error_retry" } },
    .{ .c = "#define SQLITE_ERROR_SNAPSHOT (SQLITE_ERROR | (3<<8))", .zig = .{ .bound = "ResultCode.error_snapshot" } },
    .{ .c = "#define SQLITE_ERROR_RESERVESIZE (SQLITE_ERROR | (4<<8))", .zig = .{ .bound = "ResultCode.error_reserve_size" } },
    .{ .c = "#define SQLITE_ERROR_KEY (SQLITE_ERROR | (5<<8))", .zig = .{ .bound = "ResultCode.error_key" } },
    .{ .c = "#define SQLITE_ERROR_UNABLE (SQLITE_ERROR | (6<<8))", .zig = .{ .bound = "ResultCode.error_unable" } },
    .{ .c = "#define SQLITE_IOERR_READ (SQLITE_IOERR | (1<<8))", .zig = .{ .bound = "ResultCode.io_error_read" } },
    .{ .c = "#define SQLITE_IOERR_SHORT_READ (SQLITE_IOERR | (2<<8))", .zig = .{ .bound = "ResultCode.io_error_short_read" } },
    .{ .c = "#define SQLITE_IOERR_WRITE (SQLITE_IOERR | (3<<8))", .zig = .{ .bound = "ResultCode.io_error_write" } },
    .{ .c = "#define SQLITE_IOERR_FSYNC (SQLITE_IOERR | (4<<8))", .zig = .{ .bound = "ResultCode.io_error_fsync" } },
    .{ .c = "#define SQLITE_IOERR_DIR_FSYNC (SQLITE_IOERR | (5<<8))", .zig = .{ .bound = "ResultCode.io_error_directory_fsync" } },
    .{ .c = "#define SQLITE_IOERR_TRUNCATE (SQLITE_IOERR | (6<<8))", .zig = .{ .bound = "ResultCode.io_error_truncate" } },
    .{ .c = "#define SQLITE_IOERR_FSTAT (SQLITE_IOERR | (7<<8))", .zig = .{ .bound = "ResultCode.io_error_fstat" } },
    .{ .c = "#define SQLITE_IOERR_UNLOCK (SQLITE_IOERR | (8<<8))", .zig = .{ .bound = "ResultCode.io_error_unlock" } },
    .{ .c = "#define SQLITE_IOERR_RDLOCK (SQLITE_IOERR | (9<<8))", .zig = .{ .bound = "ResultCode.io_error_read_lock" } },
    .{ .c = "#define SQLITE_IOERR_DELETE (SQLITE_IOERR | (10<<8))", .zig = .{ .bound = "ResultCode.io_error_delete" } },
    .{ .c = "#define SQLITE_IOERR_BLOCKED (SQLITE_IOERR | (11<<8))", .zig = .{ .bound = "ResultCode.io_error_blocked" } },
    .{ .c = "#define SQLITE_IOERR_NOMEM (SQLITE_IOERR | (12<<8))", .zig = .{ .bound = "ResultCode.io_error_no_memory" } },
    .{ .c = "#define SQLITE_IOERR_ACCESS (SQLITE_IOERR | (13<<8))", .zig = .{ .bound = "ResultCode.io_error_access" } },
    .{ .c = "#define SQLITE_IOERR_CHECKRESERVEDLOCK (SQLITE_IOERR | (14<<8))", .zig = .{ .bound = "ResultCode.io_error_check_reserved_lock" } },
    .{ .c = "#define SQLITE_IOERR_LOCK (SQLITE_IOERR | (15<<8))", .zig = .{ .bound = "ResultCode.io_error_lock" } },
    .{ .c = "#define SQLITE_IOERR_CLOSE (SQLITE_IOERR | (16<<8))", .zig = .{ .bound = "ResultCode.io_error_close" } },
    .{ .c = "#define SQLITE_IOERR_DIR_CLOSE (SQLITE_IOERR | (17<<8))", .zig = .{ .bound = "ResultCode.io_error_directory_close" } },
    .{ .c = "#define SQLITE_IOERR_SHMOPEN (SQLITE_IOERR | (18<<8))", .zig = .{ .bound = "ResultCode.io_error_shared_memory_open" } },
    .{ .c = "#define SQLITE_IOERR_SHMSIZE (SQLITE_IOERR | (19<<8))", .zig = .{ .bound = "ResultCode.io_error_shared_memory_size" } },
    .{ .c = "#define SQLITE_IOERR_SHMLOCK (SQLITE_IOERR | (20<<8))", .zig = .{ .bound = "ResultCode.io_error_shared_memory_lock" } },
    .{ .c = "#define SQLITE_IOERR_SHMMAP (SQLITE_IOERR | (21<<8))", .zig = .{ .bound = "ResultCode.io_error_shared_memory_map" } },
    .{ .c = "#define SQLITE_IOERR_SEEK (SQLITE_IOERR | (22<<8))", .zig = .{ .bound = "ResultCode.io_error_seek" } },
    .{ .c = "#define SQLITE_IOERR_DELETE_NOENT (SQLITE_IOERR | (23<<8))", .zig = .{ .bound = "ResultCode.io_error_delete_not_found" } },
    .{ .c = "#define SQLITE_IOERR_MMAP (SQLITE_IOERR | (24<<8))", .zig = .{ .bound = "ResultCode.io_error_mmap" } },
    .{ .c = "#define SQLITE_IOERR_GETTEMPPATH (SQLITE_IOERR | (25<<8))", .zig = .{ .bound = "ResultCode.io_error_get_temp_path" } },
    .{ .c = "#define SQLITE_IOERR_CONVPATH (SQLITE_IOERR | (26<<8))", .zig = .{ .bound = "ResultCode.io_error_convert_path" } },
    .{ .c = "#define SQLITE_IOERR_VNODE (SQLITE_IOERR | (27<<8))", .zig = .{ .bound = "ResultCode.io_error_vnode" } },
    .{ .c = "#define SQLITE_IOERR_AUTH (SQLITE_IOERR | (28<<8))", .zig = .{ .bound = "ResultCode.io_error_authorization" } },
    .{ .c = "#define SQLITE_IOERR_BEGIN_ATOMIC (SQLITE_IOERR | (29<<8))", .zig = .{ .bound = "ResultCode.io_error_begin_atomic" } },
    .{ .c = "#define SQLITE_IOERR_COMMIT_ATOMIC (SQLITE_IOERR | (30<<8))", .zig = .{ .bound = "ResultCode.io_error_commit_atomic" } },
    .{ .c = "#define SQLITE_IOERR_ROLLBACK_ATOMIC (SQLITE_IOERR | (31<<8))", .zig = .{ .bound = "ResultCode.io_error_rollback_atomic" } },
    .{ .c = "#define SQLITE_IOERR_DATA (SQLITE_IOERR | (32<<8))", .zig = .{ .bound = "ResultCode.io_error_data" } },
    .{ .c = "#define SQLITE_IOERR_CORRUPTFS (SQLITE_IOERR | (33<<8))", .zig = .{ .bound = "ResultCode.io_error_corrupt_file_system" } },
    .{ .c = "#define SQLITE_IOERR_IN_PAGE (SQLITE_IOERR | (34<<8))", .zig = .{ .bound = "ResultCode.io_error_in_page" } },
    .{ .c = "#define SQLITE_IOERR_BADKEY (SQLITE_IOERR | (35<<8))", .zig = .{ .bound = "ResultCode.io_error_bad_key" } },
    .{ .c = "#define SQLITE_IOERR_CODEC (SQLITE_IOERR | (36<<8))", .zig = .{ .bound = "ResultCode.io_error_codec" } },
    .{ .c = "#define SQLITE_LOCKED_SHAREDCACHE (SQLITE_LOCKED | (1<<8))", .zig = .{ .bound = "ResultCode.locked_shared_cache" } },
    .{ .c = "#define SQLITE_LOCKED_VTAB (SQLITE_LOCKED | (2<<8))", .zig = .{ .bound = "ResultCode.locked_virtual_table" } },
    .{ .c = "#define SQLITE_BUSY_RECOVERY (SQLITE_BUSY | (1<<8))", .zig = .{ .bound = "ResultCode.busy_recovery" } },
    .{ .c = "#define SQLITE_BUSY_SNAPSHOT (SQLITE_BUSY | (2<<8))", .zig = .{ .bound = "ResultCode.busy_snapshot" } },
    .{ .c = "#define SQLITE_BUSY_TIMEOUT (SQLITE_BUSY | (3<<8))", .zig = .{ .bound = "ResultCode.busy_timeout" } },
    .{ .c = "#define SQLITE_CANTOPEN_NOTEMPDIR (SQLITE_CANTOPEN | (1<<8))", .zig = .{ .bound = "ResultCode.cannot_open_no_temp_directory" } },
    .{ .c = "#define SQLITE_CANTOPEN_ISDIR (SQLITE_CANTOPEN | (2<<8))", .zig = .{ .bound = "ResultCode.cannot_open_is_directory" } },
    .{ .c = "#define SQLITE_CANTOPEN_FULLPATH (SQLITE_CANTOPEN | (3<<8))", .zig = .{ .bound = "ResultCode.cannot_open_full_path" } },
    .{ .c = "#define SQLITE_CANTOPEN_CONVPATH (SQLITE_CANTOPEN | (4<<8))", .zig = .{ .bound = "ResultCode.cannot_open_convert_path" } },
    .{ .c = "#define SQLITE_CANTOPEN_DIRTYWAL (SQLITE_CANTOPEN | (5<<8))", .zig = .{ .bound = "ResultCode.cannot_open_dirty_wal" } },
    .{ .c = "#define SQLITE_CANTOPEN_SYMLINK (SQLITE_CANTOPEN | (6<<8))", .zig = .{ .bound = "ResultCode.cannot_open_sym_link" } },
    .{ .c = "#define SQLITE_CORRUPT_VTAB (SQLITE_CORRUPT | (1<<8))", .zig = .{ .bound = "ResultCode.corrupt_virtual_table" } },
    .{ .c = "#define SQLITE_CORRUPT_SEQUENCE (SQLITE_CORRUPT | (2<<8))", .zig = .{ .bound = "ResultCode.corrupt_sequence" } },
    .{ .c = "#define SQLITE_CORRUPT_INDEX (SQLITE_CORRUPT | (3<<8))", .zig = .{ .bound = "ResultCode.corrupt_index" } },
    .{ .c = "#define SQLITE_READONLY_RECOVERY (SQLITE_READONLY | (1<<8))", .zig = .{ .bound = "ResultCode.read_only_recovery" } },
    .{ .c = "#define SQLITE_READONLY_CANTLOCK (SQLITE_READONLY | (2<<8))", .zig = .{ .bound = "ResultCode.read_only_cannot_lock" } },
    .{ .c = "#define SQLITE_READONLY_ROLLBACK (SQLITE_READONLY | (3<<8))", .zig = .{ .bound = "ResultCode.read_only_rollback" } },
    .{ .c = "#define SQLITE_READONLY_DBMOVED (SQLITE_READONLY | (4<<8))", .zig = .{ .bound = "ResultCode.read_only_database_moved" } },
    .{ .c = "#define SQLITE_READONLY_CANTINIT (SQLITE_READONLY | (5<<8))", .zig = .{ .bound = "ResultCode.read_only_cannot_initialize" } },
    .{ .c = "#define SQLITE_READONLY_DIRECTORY (SQLITE_READONLY | (6<<8))", .zig = .{ .bound = "ResultCode.read_only_directory" } },
    .{ .c = "#define SQLITE_ABORT_ROLLBACK (SQLITE_ABORT | (2<<8))", .zig = .{ .bound = "ResultCode.abort_rollback" } },
    .{ .c = "#define SQLITE_CONSTRAINT_CHECK (SQLITE_CONSTRAINT | (1<<8))", .zig = .{ .bound = "ResultCode.constraint_check" } },
    .{ .c = "#define SQLITE_CONSTRAINT_COMMITHOOK (SQLITE_CONSTRAINT | (2<<8))", .zig = .{ .bound = "ResultCode.constraint_commit_hook" } },
    .{ .c = "#define SQLITE_CONSTRAINT_FOREIGNKEY (SQLITE_CONSTRAINT | (3<<8))", .zig = .{ .bound = "ResultCode.constraint_foreign_key" } },
    .{ .c = "#define SQLITE_CONSTRAINT_FUNCTION (SQLITE_CONSTRAINT | (4<<8))", .zig = .{ .bound = "ResultCode.constraint_function" } },
    .{ .c = "#define SQLITE_CONSTRAINT_NOTNULL (SQLITE_CONSTRAINT | (5<<8))", .zig = .{ .bound = "ResultCode.constraint_not_null" } },
    .{ .c = "#define SQLITE_CONSTRAINT_PRIMARYKEY (SQLITE_CONSTRAINT | (6<<8))", .zig = .{ .bound = "ResultCode.constraint_primary_key" } },
    .{ .c = "#define SQLITE_CONSTRAINT_TRIGGER (SQLITE_CONSTRAINT | (7<<8))", .zig = .{ .bound = "ResultCode.constraint_trigger" } },
    .{ .c = "#define SQLITE_CONSTRAINT_UNIQUE (SQLITE_CONSTRAINT | (8<<8))", .zig = .{ .bound = "ResultCode.constraint_unique" } },
    .{ .c = "#define SQLITE_CONSTRAINT_VTAB (SQLITE_CONSTRAINT | (9<<8))", .zig = .{ .bound = "ResultCode.constraint_virtual_table" } },
    .{ .c = "#define SQLITE_CONSTRAINT_ROWID (SQLITE_CONSTRAINT |(10<<8))", .zig = .{ .bound = "ResultCode.constraint_rowid" } },
    .{ .c = "#define SQLITE_CONSTRAINT_PINNED (SQLITE_CONSTRAINT |(11<<8))", .zig = .{ .bound = "ResultCode.constraint_pinned" } },
    .{ .c = "#define SQLITE_CONSTRAINT_DATATYPE (SQLITE_CONSTRAINT |(12<<8))", .zig = .{ .bound = "ResultCode.constraint_datatype" } },
    .{ .c = "#define SQLITE_NOTICE_RECOVER_WAL (SQLITE_NOTICE | (1<<8))", .zig = .{ .bound = "ResultCode.notice_recover_wal" } },
    .{ .c = "#define SQLITE_NOTICE_RECOVER_ROLLBACK (SQLITE_NOTICE | (2<<8))", .zig = .{ .bound = "ResultCode.notice_recover_rollback" } },
    .{ .c = "#define SQLITE_NOTICE_RBU (SQLITE_NOTICE | (3<<8))", .zig = .{ .bound = "ResultCode.notice_rbu" } },
    .{ .c = "#define SQLITE_WARNING_AUTOINDEX (SQLITE_WARNING | (1<<8))", .zig = .{ .bound = "ResultCode.warning_automatic_index" } },
    .{ .c = "#define SQLITE_AUTH_USER (SQLITE_AUTH | (1<<8))", .zig = .{ .bound = "ResultCode.authorization_user" } },
    .{ .c = "#define SQLITE_OK_LOAD_PERMANENTLY (SQLITE_OK | (1<<8))", .zig = .{ .bound = "ResultCode.ok_load_permanently" } },
    .{ .c = "#define SQLITE_OK_SYMLINK (SQLITE_OK | (2<<8))", .zig = .{ .bound = "ResultCode.ok_sym_link" } },
    .{ .c = "#define SQLITE_OPEN_READONLY 0x00000001", .zig = .{ .bound = "Database.OpenFlags.Access.read_only" } },
    .{ .c = "#define SQLITE_OPEN_READWRITE 0x00000002", .zig = .{ .bound = "Database.OpenFlags.Access.read_write" } },
    .{ .c = "#define SQLITE_OPEN_CREATE 0x00000004", .zig = .{ .bound = "Database.OpenFlags.create" } },
    .{ .c = "#define SQLITE_OPEN_DELETEONCLOSE 0x00000008", .zig = .unbound },
    .{ .c = "#define SQLITE_OPEN_EXCLUSIVE 0x00000010", .zig = .unbound },
    .{ .c = "#define SQLITE_OPEN_AUTOPROXY 0x00000020", .zig = .unbound },
    .{ .c = "#define SQLITE_OPEN_URI 0x00000040", .zig = .{ .bound = "Database.OpenFlags.uri" } },
    .{ .c = "#define SQLITE_OPEN_MEMORY 0x00000080", .zig = .{ .bound = "Database.OpenFlags.memory" } },
    .{ .c = "#define SQLITE_OPEN_MAIN_DB 0x00000100", .zig = .unbound },
    .{ .c = "#define SQLITE_OPEN_TEMP_DB 0x00000200", .zig = .unbound },
    .{ .c = "#define SQLITE_OPEN_TRANSIENT_DB 0x00000400", .zig = .unbound },
    .{ .c = "#define SQLITE_OPEN_MAIN_JOURNAL 0x00000800", .zig = .unbound },
    .{ .c = "#define SQLITE_OPEN_TEMP_JOURNAL 0x00001000", .zig = .unbound },
    .{ .c = "#define SQLITE_OPEN_SUBJOURNAL 0x00002000", .zig = .unbound },
    .{ .c = "#define SQLITE_OPEN_SUPER_JOURNAL 0x00004000", .zig = .unbound },
    .{ .c = "#define SQLITE_OPEN_NOMUTEX 0x00008000", .zig = .{ .bound = "Database.OpenFlags.Threading.multi_thread" } },
    .{ .c = "#define SQLITE_OPEN_FULLMUTEX 0x00010000", .zig = .{ .bound = "Database.OpenFlags.Threading.serialized" } },
    .{ .c = "#define SQLITE_OPEN_SHAREDCACHE 0x00020000", .zig = .{ .bound = "Database.OpenFlags.Cache.shared" } },
    .{ .c = "#define SQLITE_OPEN_PRIVATECACHE 0x00040000", .zig = .{ .bound = "Database.OpenFlags.Cache.private" } },
    .{ .c = "#define SQLITE_OPEN_WAL 0x00080000", .zig = .unbound },
    .{ .c = "#define SQLITE_OPEN_NOFOLLOW 0x01000000", .zig = .{ .bound = "Database.OpenFlags.no_follow" } },
    .{ .c = "#define SQLITE_OPEN_EXRESCODE 0x02000000", .zig = .{ .bound = "Database.OpenFlags.extended_result_codes" } },
    .{ .c = "#define SQLITE_OPEN_MASTER_JOURNAL 0x00004000", .zig = .unbound },
    .{ .c = "#define SQLITE_IOCAP_ATOMIC 0x00000001", .zig = .unbound },
    .{ .c = "#define SQLITE_IOCAP_ATOMIC512 0x00000002", .zig = .unbound },
    .{ .c = "#define SQLITE_IOCAP_ATOMIC1K 0x00000004", .zig = .unbound },
    .{ .c = "#define SQLITE_IOCAP_ATOMIC2K 0x00000008", .zig = .unbound },
    .{ .c = "#define SQLITE_IOCAP_ATOMIC4K 0x00000010", .zig = .unbound },
    .{ .c = "#define SQLITE_IOCAP_ATOMIC8K 0x00000020", .zig = .unbound },
    .{ .c = "#define SQLITE_IOCAP_ATOMIC16K 0x00000040", .zig = .unbound },
    .{ .c = "#define SQLITE_IOCAP_ATOMIC32K 0x00000080", .zig = .unbound },
    .{ .c = "#define SQLITE_IOCAP_ATOMIC64K 0x00000100", .zig = .unbound },
    .{ .c = "#define SQLITE_IOCAP_SAFE_APPEND 0x00000200", .zig = .unbound },
    .{ .c = "#define SQLITE_IOCAP_SEQUENTIAL 0x00000400", .zig = .unbound },
    .{ .c = "#define SQLITE_IOCAP_UNDELETABLE_WHEN_OPEN 0x00000800", .zig = .unbound },
    .{ .c = "#define SQLITE_IOCAP_POWERSAFE_OVERWRITE 0x00001000", .zig = .unbound },
    .{ .c = "#define SQLITE_IOCAP_IMMUTABLE 0x00002000", .zig = .unbound },
    .{ .c = "#define SQLITE_IOCAP_BATCH_ATOMIC 0x00004000", .zig = .unbound },
    .{ .c = "#define SQLITE_IOCAP_SUBPAGE_READ 0x00008000", .zig = .unbound },
    .{ .c = "#define SQLITE_LOCK_NONE 0", .zig = .unbound },
    .{ .c = "#define SQLITE_LOCK_SHARED 1", .zig = .unbound },
    .{ .c = "#define SQLITE_LOCK_RESERVED 2", .zig = .unbound },
    .{ .c = "#define SQLITE_LOCK_PENDING 3", .zig = .unbound },
    .{ .c = "#define SQLITE_LOCK_EXCLUSIVE 4", .zig = .unbound },
    .{ .c = "#define SQLITE_SYNC_NORMAL 0x00002", .zig = .unbound },
    .{ .c = "#define SQLITE_SYNC_FULL 0x00003", .zig = .unbound },
    .{ .c = "#define SQLITE_SYNC_DATAONLY 0x00010", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_file sqlite3_file", .zig = .unbound },
    .{ .c = "struct sqlite3_file { const struct sqlite3_io_methods *pMethods; }", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_io_methods sqlite3_io_methods", .zig = .unbound },
    .{ .c = "struct sqlite3_io_methods { int iVersion; int (*xClose)(sqlite3_file*); int (*xRead)(sqlite3_file*, void*, int iAmt, sqlite3_int64 iOfst); int (*xWrite)(sqlite3_file*, const void*, int iAmt, sqlite3_int64 iOfst); int (*xTruncate)(sqlite3_file*, sqlite3_int64 size); int (*xSync)(sqlite3_file*, int flags); int (*xFileSize)(sqlite3_file*, sqlite3_int64 *pSize); int (*xLock)(sqlite3_file*, int); int (*xUnlock)(sqlite3_file*, int); int (*xCheckReservedLock)(sqlite3_file*, int *pResOut); int (*xFileControl)(sqlite3_file*, int op, void *pArg); int (*xSectorSize)(sqlite3_file*); int (*xDeviceCharacteristics)(sqlite3_file*); int (*xShmMap)(sqlite3_file*, int iPg, int pgsz, int, void volatile**); int (*xShmLock)(sqlite3_file*, int offset, int n, int flags); void (*xShmBarrier)(sqlite3_file*); int (*xShmUnmap)(sqlite3_file*, int deleteFlag); int (*xFetch)(sqlite3_file*, sqlite3_int64 iOfst, int iAmt, void **pp); int (*xUnfetch)(sqlite3_file*, sqlite3_int64 iOfst, void *p); }", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_LOCKSTATE 1", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_GET_LOCKPROXYFILE 2", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_SET_LOCKPROXYFILE 3", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_LAST_ERRNO 4", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_SIZE_HINT 5", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_CHUNK_SIZE 6", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_FILE_POINTER 7", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_SYNC_OMITTED 8", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_WIN32_AV_RETRY 9", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_PERSIST_WAL 10", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_OVERWRITE 11", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_VFSNAME 12", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_POWERSAFE_OVERWRITE 13", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_PRAGMA 14", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_BUSYHANDLER 15", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_TEMPFILENAME 16", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_MMAP_SIZE 18", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_TRACE 19", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_HAS_MOVED 20", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_SYNC 21", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_COMMIT_PHASETWO 22", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_WIN32_SET_HANDLE 23", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_WAL_BLOCK 24", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_ZIPVFS 25", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_RBU 26", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_VFS_POINTER 27", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_JOURNAL_POINTER 28", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_WIN32_GET_HANDLE 29", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_PDB 30", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_BEGIN_ATOMIC_WRITE 31", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_COMMIT_ATOMIC_WRITE 32", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_ROLLBACK_ATOMIC_WRITE 33", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_LOCK_TIMEOUT 34", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_DATA_VERSION 35", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_SIZE_LIMIT 36", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_CKPT_DONE 37", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_RESERVE_BYTES 38", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_CKPT_START 39", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_EXTERNAL_READER 40", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_CKSM_FILE 41", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_RESET_CACHE 42", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_NULL_IO 43", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_BLOCK_ON_CONNECT 44", .zig = .unbound },
    .{ .c = "#define SQLITE_FCNTL_FILESTAT 45", .zig = .unbound },
    .{ .c = "#define SQLITE_GET_LOCKPROXYFILE SQLITE_FCNTL_GET_LOCKPROXYFILE", .zig = .unbound },
    .{ .c = "#define SQLITE_SET_LOCKPROXYFILE SQLITE_FCNTL_SET_LOCKPROXYFILE", .zig = .unbound },
    .{ .c = "#define SQLITE_LAST_ERRNO SQLITE_FCNTL_LAST_ERRNO", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_mutex sqlite3_mutex", .zig = .{ .std = "std.Io.Mutex" } },
    .{ .c = "typedef struct sqlite3_api_routines sqlite3_api_routines", .zig = .unbound },
    .{ .c = "typedef const char *sqlite3_filename", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_vfs sqlite3_vfs", .zig = .unbound },
    .{ .c = "typedef void (*sqlite3_syscall_ptr)(void)", .zig = .unbound },
    .{ .c = "struct sqlite3_vfs { int iVersion; int szOsFile; int mxPathname; sqlite3_vfs *pNext; const char *zName; void *pAppData; int (*xOpen)(sqlite3_vfs*, sqlite3_filename zName, sqlite3_file*, int flags, int *pOutFlags); int (*xDelete)(sqlite3_vfs*, const char *zName, int syncDir); int (*xAccess)(sqlite3_vfs*, const char *zName, int flags, int *pResOut); int (*xFullPathname)(sqlite3_vfs*, const char *zName, int nOut, char *zOut); void *(*xDlOpen)(sqlite3_vfs*, const char *zFilename); void (*xDlError)(sqlite3_vfs*, int nByte, char *zErrMsg); void (*(*xDlSym)(sqlite3_vfs*,void*, const char *zSymbol))(void); void (*xDlClose)(sqlite3_vfs*, void*); int (*xRandomness)(sqlite3_vfs*, int nByte, char *zOut); int (*xSleep)(sqlite3_vfs*, int microseconds); int (*xCurrentTime)(sqlite3_vfs*, double*); int (*xGetLastError)(sqlite3_vfs*, int, char *); int (*xCurrentTimeInt64)(sqlite3_vfs*, sqlite3_int64*); int (*xSetSystemCall)(sqlite3_vfs*, const char *zName, sqlite3_syscall_ptr); sqlite3_syscall_ptr (*xGetSystemCall)(sqlite3_vfs*, const char *zName); const char *(*xNextSystemCall)(sqlite3_vfs*, const char *zName); }", .zig = .unbound },
    .{ .c = "#define SQLITE_ACCESS_EXISTS 0", .zig = .unbound },
    .{ .c = "#define SQLITE_ACCESS_READWRITE 1", .zig = .unbound },
    .{ .c = "#define SQLITE_ACCESS_READ 2", .zig = .unbound },
    .{ .c = "#define SQLITE_SHM_UNLOCK 1", .zig = .unbound },
    .{ .c = "#define SQLITE_SHM_LOCK 2", .zig = .unbound },
    .{ .c = "#define SQLITE_SHM_SHARED 4", .zig = .unbound },
    .{ .c = "#define SQLITE_SHM_EXCLUSIVE 8", .zig = .unbound },
    .{ .c = "#define SQLITE_SHM_NLOCK 8", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_initialize(void)", .zig = .{ .bound = "initialize" } },
    .{ .c = "SQLITE_API int sqlite3_shutdown(void)", .zig = .{ .bound = "shutdown" } },
    .{ .c = "SQLITE_API int sqlite3_os_init(void)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_os_end(void)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_config(int, ...)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_db_config(sqlite3*, int op, ...)", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_mem_methods sqlite3_mem_methods", .zig = .unbound },
    .{ .c = "struct sqlite3_mem_methods { void *(*xMalloc)(int); void (*xFree)(void*); void *(*xRealloc)(void*,int); int (*xSize)(void*); int (*xRoundup)(int); int (*xInit)(void*); void (*xShutdown)(void*); void *pAppData; }", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_SINGLETHREAD 1", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_MULTITHREAD 2", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_SERIALIZED 3", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_MALLOC 4", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_GETMALLOC 5", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_SCRATCH 6", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_PAGECACHE 7", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_HEAP 8", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_MEMSTATUS 9", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_MUTEX 10", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_GETMUTEX 11", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_LOOKASIDE 13", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_PCACHE 14", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_GETPCACHE 15", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_LOG 16", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_URI 17", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_PCACHE2 18", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_GETPCACHE2 19", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_COVERING_INDEX_SCAN 20", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_SQLLOG 21", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_MMAP_SIZE 22", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_WIN32_HEAPSIZE 23", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_PCACHE_HDRSZ 24", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_PMASZ 25", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_STMTJRNL_SPILL 26", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_SMALL_MALLOC 27", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_SORTERREF_SIZE 28", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_MEMDB_MAXSIZE 29", .zig = .unbound },
    .{ .c = "#define SQLITE_CONFIG_ROWID_IN_VIEW 30", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_MAINDBNAME 1000", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_LOOKASIDE 1001", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_ENABLE_FKEY 1002", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_ENABLE_TRIGGER 1003", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_ENABLE_FTS3_TOKENIZER 1004", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_ENABLE_LOAD_EXTENSION 1005", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE 1006", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_ENABLE_QPSG 1007", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_TRIGGER_EQP 1008", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_RESET_DATABASE 1009", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_DEFENSIVE 1010", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_WRITABLE_SCHEMA 1011", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_LEGACY_ALTER_TABLE 1012", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_DQS_DML 1013", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_DQS_DDL 1014", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_ENABLE_VIEW 1015", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_LEGACY_FILE_FORMAT 1016", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_TRUSTED_SCHEMA 1017", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_STMT_SCANSTATUS 1018", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_REVERSE_SCANORDER 1019", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_ENABLE_ATTACH_CREATE 1020", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_ENABLE_ATTACH_WRITE 1021", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_ENABLE_COMMENTS 1022", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_FP_DIGITS 1023", .zig = .unbound },
    .{ .c = "#define SQLITE_DBCONFIG_MAX 1023", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_extended_result_codes(sqlite3*, int onoff)", .zig = .{ .bound = "Database.setExtendedResultCodes" } },
    .{ .c = "SQLITE_API sqlite3_int64 sqlite3_last_insert_rowid(sqlite3*)", .zig = .{ .bound = "Database.getLastInsertRowId" } },
    .{ .c = "SQLITE_API void sqlite3_set_last_insert_rowid(sqlite3*,sqlite3_int64)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_changes(sqlite3*)", .zig = .{ .superseded = "Database.getChanges" } },
    .{ .c = "SQLITE_API sqlite3_int64 sqlite3_changes64(sqlite3*)", .zig = .{ .bound = "Database.getChanges" } },
    .{ .c = "SQLITE_API int sqlite3_total_changes(sqlite3*)", .zig = .{ .superseded = "Database.getTotalChanges" } },
    .{ .c = "SQLITE_API sqlite3_int64 sqlite3_total_changes64(sqlite3*)", .zig = .{ .bound = "Database.getTotalChanges" } },
    .{ .c = "SQLITE_API void sqlite3_interrupt(sqlite3*)", .zig = .{ .bound = "Database.interrupt" } },
    .{ .c = "SQLITE_API int sqlite3_is_interrupted(sqlite3*)", .zig = .{ .bound = "Database.isInterrupted" } },
    .{ .c = "SQLITE_API int sqlite3_complete(const char *sql)", .zig = .{ .bound = "isComplete" } },
    .{ .c = "SQLITE_API int sqlite3_complete16(const void *sql)", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API sqlite3_int64 sqlite3_incomplete(const char *sql)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_busy_handler(sqlite3*,int(*)(void*,int),void*)", .zig = .{ .bound = "Database.setBusyHandler" } },
    .{ .c = "SQLITE_API int sqlite3_busy_timeout(sqlite3*, int ms)", .zig = .{ .bound = "Database.setBusyTimeout" } },
    .{ .c = "SQLITE_API int sqlite3_setlk_timeout(sqlite3*, int ms, int flags)", .zig = .unbound },
    .{ .c = "#define SQLITE_SETLK_BLOCK_ON_CONNECT 0x01", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_get_table(sqlite3 *db, const char *zSql, char ***pazResult, int *pnRow, int *pnColumn, char **pzErrmsg)", .zig = .{ .superseded = "Statement.step" } },
    .{ .c = "SQLITE_API void sqlite3_free_table(char **result)", .zig = .{ .superseded = "Statement.step" } },
    .{ .c = "SQLITE_API char *sqlite3_mprintf(const char*,...)", .zig = .{ .std = "std.fmt.allocPrint" } },
    .{ .c = "SQLITE_API char *sqlite3_vmprintf(const char*, va_list)", .zig = .{ .std = "std.fmt.allocPrint" } },
    .{ .c = "SQLITE_API char *sqlite3_snprintf(int,char*,const char*, ...)", .zig = .{ .std = "std.mem.print" } },
    .{ .c = "SQLITE_API char *sqlite3_vsnprintf(int,char*,const char*, va_list)", .zig = .{ .std = "std.mem.print" } },
    .{ .c = "SQLITE_API void *sqlite3_malloc(int)", .zig = .{ .std = "std.mem.Allocator" } },
    .{ .c = "SQLITE_API void *sqlite3_malloc64(sqlite3_uint64)", .zig = .{ .std = "std.mem.Allocator" } },
    .{ .c = "SQLITE_API void *sqlite3_realloc(void*, int)", .zig = .{ .std = "std.mem.Allocator" } },
    .{ .c = "SQLITE_API void *sqlite3_realloc64(void*, sqlite3_uint64)", .zig = .{ .std = "std.mem.Allocator" } },
    .{ .c = "SQLITE_API void sqlite3_free(void*)", .zig = .{ .bound = "Diagnostics.deinit" } },
    .{ .c = "SQLITE_API sqlite3_uint64 sqlite3_msize(void*)", .zig = .{ .std = "std.mem.Allocator" } },
    .{ .c = "SQLITE_API sqlite3_int64 sqlite3_memory_used(void)", .zig = .unbound },
    .{ .c = "SQLITE_API sqlite3_int64 sqlite3_memory_highwater(int resetFlag)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_randomness(int N, void *P)", .zig = .{ .std = "std.Io.random" } },
    .{ .c = "SQLITE_API int sqlite3_set_authorizer(sqlite3*, int (*xAuth)(void*,int,const char*,const char*,const char*,const char*), void *pUserData)", .zig = .unbound },
    .{ .c = "#define SQLITE_DENY 1", .zig = .unbound },
    .{ .c = "#define SQLITE_IGNORE 2", .zig = .unbound },
    .{ .c = "#define SQLITE_CREATE_INDEX 1", .zig = .unbound },
    .{ .c = "#define SQLITE_CREATE_TABLE 2", .zig = .unbound },
    .{ .c = "#define SQLITE_CREATE_TEMP_INDEX 3", .zig = .unbound },
    .{ .c = "#define SQLITE_CREATE_TEMP_TABLE 4", .zig = .unbound },
    .{ .c = "#define SQLITE_CREATE_TEMP_TRIGGER 5", .zig = .unbound },
    .{ .c = "#define SQLITE_CREATE_TEMP_VIEW 6", .zig = .unbound },
    .{ .c = "#define SQLITE_CREATE_TRIGGER 7", .zig = .unbound },
    .{ .c = "#define SQLITE_CREATE_VIEW 8", .zig = .unbound },
    .{ .c = "#define SQLITE_DELETE 9", .zig = .unbound },
    .{ .c = "#define SQLITE_DROP_INDEX 10", .zig = .unbound },
    .{ .c = "#define SQLITE_DROP_TABLE 11", .zig = .unbound },
    .{ .c = "#define SQLITE_DROP_TEMP_INDEX 12", .zig = .unbound },
    .{ .c = "#define SQLITE_DROP_TEMP_TABLE 13", .zig = .unbound },
    .{ .c = "#define SQLITE_DROP_TEMP_TRIGGER 14", .zig = .unbound },
    .{ .c = "#define SQLITE_DROP_TEMP_VIEW 15", .zig = .unbound },
    .{ .c = "#define SQLITE_DROP_TRIGGER 16", .zig = .unbound },
    .{ .c = "#define SQLITE_DROP_VIEW 17", .zig = .unbound },
    .{ .c = "#define SQLITE_INSERT 18", .zig = .unbound },
    .{ .c = "#define SQLITE_PRAGMA 19", .zig = .unbound },
    .{ .c = "#define SQLITE_READ 20", .zig = .unbound },
    .{ .c = "#define SQLITE_SELECT 21", .zig = .unbound },
    .{ .c = "#define SQLITE_TRANSACTION 22", .zig = .unbound },
    .{ .c = "#define SQLITE_UPDATE 23", .zig = .unbound },
    .{ .c = "#define SQLITE_ATTACH 24", .zig = .unbound },
    .{ .c = "#define SQLITE_DETACH 25", .zig = .unbound },
    .{ .c = "#define SQLITE_ALTER_TABLE 26", .zig = .unbound },
    .{ .c = "#define SQLITE_REINDEX 27", .zig = .unbound },
    .{ .c = "#define SQLITE_ANALYZE 28", .zig = .unbound },
    .{ .c = "#define SQLITE_CREATE_VTABLE 29", .zig = .unbound },
    .{ .c = "#define SQLITE_DROP_VTABLE 30", .zig = .unbound },
    .{ .c = "#define SQLITE_FUNCTION 31", .zig = .unbound },
    .{ .c = "#define SQLITE_SAVEPOINT 32", .zig = .unbound },
    .{ .c = "#define SQLITE_RECURSIVE 33", .zig = .unbound },
    .{ .c = "SQLITE_API SQLITE_DEPRECATED void *sqlite3_trace(sqlite3*, void(*xTrace)(void*,const char*), void*)", .zig = .{ .not_compiled = .deprecated } },
    .{ .c = "SQLITE_API SQLITE_DEPRECATED void *sqlite3_profile(sqlite3*, void(*xProfile)(void*,const char*,sqlite3_uint64), void*)", .zig = .{ .not_compiled = .deprecated } },
    .{ .c = "#define SQLITE_TRACE_STMT 0x01", .zig = .unbound },
    .{ .c = "#define SQLITE_TRACE_PROFILE 0x02", .zig = .unbound },
    .{ .c = "#define SQLITE_TRACE_ROW 0x04", .zig = .unbound },
    .{ .c = "#define SQLITE_TRACE_CLOSE 0x08", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_trace_v2(sqlite3*, unsigned uMask, int(*xCallback)(unsigned,void*,void*,void*), void *pCtx)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_progress_handler(sqlite3*, int, int(*)(void*), void*)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_open(const char *filename, sqlite3 **ppDb)", .zig = .{ .superseded = "Database.open" } },
    .{ .c = "SQLITE_API int sqlite3_open16(const void *filename, sqlite3 **ppDb)", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API int sqlite3_open_v2(const char *filename, sqlite3 **ppDb, int flags, const char *zVfs)", .zig = .{ .bound = "Database.open" } },
    .{ .c = "SQLITE_API const char *sqlite3_uri_parameter(sqlite3_filename z, const char *zParam)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_uri_boolean(sqlite3_filename z, const char *zParam, int bDefault)", .zig = .unbound },
    .{ .c = "SQLITE_API sqlite3_int64 sqlite3_uri_int64(sqlite3_filename, const char*, sqlite3_int64)", .zig = .unbound },
    .{ .c = "SQLITE_API const char *sqlite3_uri_key(sqlite3_filename z, int N)", .zig = .unbound },
    .{ .c = "SQLITE_API const char *sqlite3_filename_database(sqlite3_filename)", .zig = .unbound },
    .{ .c = "SQLITE_API const char *sqlite3_filename_journal(sqlite3_filename)", .zig = .unbound },
    .{ .c = "SQLITE_API const char *sqlite3_filename_wal(sqlite3_filename)", .zig = .unbound },
    .{ .c = "SQLITE_API sqlite3_file *sqlite3_database_file_object(const char*)", .zig = .unbound },
    .{ .c = "SQLITE_API sqlite3_filename sqlite3_create_filename(const char *zDatabase, const char *zJournal, const char *zWal, int nParam, const char **azParam)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_free_filename(sqlite3_filename)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_errcode(sqlite3 *db)", .zig = .{ .bound = "Database.getErrorCode" } },
    .{ .c = "SQLITE_API int sqlite3_extended_errcode(sqlite3 *db)", .zig = .{ .bound = "Database.getExtendedErrorCode" } },
    .{ .c = "SQLITE_API const char *sqlite3_errmsg(sqlite3*)", .zig = .{ .bound = "Database.getErrorMessage" } },
    .{ .c = "SQLITE_API const void *sqlite3_errmsg16(sqlite3*)", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API const char *sqlite3_errstr(int)", .zig = .{ .bound = "ResultCode.describe" } },
    .{ .c = "SQLITE_API int sqlite3_error_offset(sqlite3 *db)", .zig = .{ .bound = "Database.getErrorOffset" } },
    .{ .c = "SQLITE_API int sqlite3_set_errmsg(sqlite3 *db, int errcode, const char *zErrMsg)", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_stmt sqlite3_stmt", .zig = .{ .bound = "Statement" } },
    .{ .c = "SQLITE_API int sqlite3_limit(sqlite3*, int id, int newVal)", .zig = .unbound },
    .{ .c = "#define SQLITE_LIMIT_LENGTH 0", .zig = .unbound },
    .{ .c = "#define SQLITE_LIMIT_SQL_LENGTH 1", .zig = .unbound },
    .{ .c = "#define SQLITE_LIMIT_COLUMN 2", .zig = .unbound },
    .{ .c = "#define SQLITE_LIMIT_EXPR_DEPTH 3", .zig = .unbound },
    .{ .c = "#define SQLITE_LIMIT_COMPOUND_SELECT 4", .zig = .unbound },
    .{ .c = "#define SQLITE_LIMIT_VDBE_OP 5", .zig = .unbound },
    .{ .c = "#define SQLITE_LIMIT_FUNCTION_ARG 6", .zig = .unbound },
    .{ .c = "#define SQLITE_LIMIT_ATTACHED 7", .zig = .unbound },
    .{ .c = "#define SQLITE_LIMIT_LIKE_PATTERN_LENGTH 8", .zig = .unbound },
    .{ .c = "#define SQLITE_LIMIT_VARIABLE_NUMBER 9", .zig = .unbound },
    .{ .c = "#define SQLITE_LIMIT_TRIGGER_DEPTH 10", .zig = .unbound },
    .{ .c = "#define SQLITE_LIMIT_WORKER_THREADS 11", .zig = .unbound },
    .{ .c = "#define SQLITE_LIMIT_PARSER_DEPTH 12", .zig = .unbound },
    .{ .c = "#define SQLITE_LIMIT_SCHEMA 13", .zig = .unbound },
    .{ .c = "#define SQLITE_LIMIT_TRIGGER_STEPS 14", .zig = .unbound },
    .{ .c = "#define SQLITE_PREPARE_PERSISTENT 0x01", .zig = .{ .bound = "Database.PrepareFlags.persistent" } },
    .{ .c = "#define SQLITE_PREPARE_NORMALIZE 0x02", .zig = .{ .bound = "Database.PrepareFlags.normalize" } },
    .{ .c = "#define SQLITE_PREPARE_NO_VTAB 0x04", .zig = .{ .bound = "Database.PrepareFlags.no_virtual_tables" } },
    .{ .c = "#define SQLITE_PREPARE_DONT_LOG 0x10", .zig = .{ .bound = "Database.PrepareFlags.dont_log" } },
    .{ .c = "#define SQLITE_PREPARE_FROM_DDL 0x20", .zig = .{ .bound = "Database.PrepareFlags.from_ddl" } },
    .{ .c = "SQLITE_API int sqlite3_prepare(sqlite3 *db, const char *zSql, int nByte, sqlite3_stmt **ppStmt, const char **pzTail)", .zig = .{ .superseded = "Database.prepare" } },
    .{ .c = "SQLITE_API int sqlite3_prepare_v2(sqlite3 *db, const char *zSql, int nByte, sqlite3_stmt **ppStmt, const char **pzTail)", .zig = .{ .superseded = "Database.prepare" } },
    .{ .c = "SQLITE_API int sqlite3_prepare_v3(sqlite3 *db, const char *zSql, int nByte, unsigned int prepFlags, sqlite3_stmt **ppStmt, const char **pzTail)", .zig = .{ .bound = "Database.prepare" } },
    .{ .c = "SQLITE_API int sqlite3_prepare16(sqlite3 *db, const void *zSql, int nByte, sqlite3_stmt **ppStmt, const void **pzTail)", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API int sqlite3_prepare16_v2(sqlite3 *db, const void *zSql, int nByte, sqlite3_stmt **ppStmt, const void **pzTail)", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API int sqlite3_prepare16_v3(sqlite3 *db, const void *zSql, int nByte, unsigned int prepFlags, sqlite3_stmt **ppStmt, const void **pzTail)", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API const char *sqlite3_sql(sqlite3_stmt *pStmt)", .zig = .{ .bound = "Statement.getSql" } },
    .{ .c = "SQLITE_API char *sqlite3_expanded_sql(sqlite3_stmt *pStmt)", .zig = .{ .bound = "Statement.expandSqlAlloc" } },
    .{ .c = "SQLITE_API const char *sqlite3_normalized_sql(sqlite3_stmt *pStmt)", .zig = .{ .not_compiled = .normalize } },
    .{ .c = "SQLITE_API int sqlite3_stmt_readonly(sqlite3_stmt *pStmt)", .zig = .{ .bound = "Statement.isReadOnly" } },
    .{ .c = "SQLITE_API int sqlite3_stmt_isexplain(sqlite3_stmt *pStmt)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_stmt_explain(sqlite3_stmt *pStmt, int eMode)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_stmt_busy(sqlite3_stmt*)", .zig = .{ .bound = "Statement.isBusy" } },
    .{ .c = "typedef struct sqlite3_value sqlite3_value", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_context sqlite3_context", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_bind_blob(sqlite3_stmt*, int, const void*, int n, void(*)(void*))", .zig = .{ .superseded = "Statement.bindBlob" } },
    .{ .c = "SQLITE_API int sqlite3_bind_blob64(sqlite3_stmt*, int, const void*, sqlite3_uint64, void(*)(void*))", .zig = .{ .bound = "Statement.bindBlob" } },
    .{ .c = "SQLITE_API int sqlite3_bind_double(sqlite3_stmt*, int, double)", .zig = .{ .bound = "Statement.bindFloat" } },
    .{ .c = "SQLITE_API int sqlite3_bind_int(sqlite3_stmt*, int, int)", .zig = .{ .superseded = "Statement.bindInt" } },
    .{ .c = "SQLITE_API int sqlite3_bind_int64(sqlite3_stmt*, int, sqlite3_int64)", .zig = .{ .bound = "Statement.bindInt" } },
    .{ .c = "SQLITE_API int sqlite3_bind_null(sqlite3_stmt*, int)", .zig = .{ .bound = "Statement.bindNull" } },
    .{ .c = "SQLITE_API int sqlite3_bind_text(sqlite3_stmt*,int,const char*,int,void(*)(void*))", .zig = .{ .superseded = "Statement.bindText" } },
    .{ .c = "SQLITE_API int sqlite3_bind_text16(sqlite3_stmt*, int, const void*, int, void(*)(void*))", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API int sqlite3_bind_text64(sqlite3_stmt*, int, const char*, sqlite3_uint64, void(*)(void*), unsigned char encoding)", .zig = .{ .bound = "Statement.bindText" } },
    .{ .c = "SQLITE_API int sqlite3_bind_value(sqlite3_stmt*, int, const sqlite3_value*)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_bind_pointer(sqlite3_stmt*, int, void*, const char*,void(*)(void*))", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_bind_zeroblob(sqlite3_stmt*, int, int n)", .zig = .{ .superseded = "Statement.bindZeroBlob" } },
    .{ .c = "SQLITE_API int sqlite3_bind_zeroblob64(sqlite3_stmt*, int, sqlite3_uint64)", .zig = .{ .bound = "Statement.bindZeroBlob" } },
    .{ .c = "SQLITE_API int sqlite3_bind_parameter_count(sqlite3_stmt*)", .zig = .{ .bound = "Statement.getParameterCount" } },
    .{ .c = "SQLITE_API const char *sqlite3_bind_parameter_name(sqlite3_stmt*, int)", .zig = .{ .bound = "Statement.getParameterName" } },
    .{ .c = "SQLITE_API int sqlite3_bind_parameter_index(sqlite3_stmt*, const char *zName)", .zig = .{ .bound = "Statement.getParameterIndex" } },
    .{ .c = "SQLITE_API int sqlite3_clear_bindings(sqlite3_stmt*)", .zig = .{ .bound = "Statement.clearBindings" } },
    .{ .c = "SQLITE_API int sqlite3_column_count(sqlite3_stmt *pStmt)", .zig = .{ .bound = "Statement.getColumnCount" } },
    .{ .c = "SQLITE_API const char *sqlite3_column_name(sqlite3_stmt*, int N)", .zig = .{ .bound = "Statement.getColumnName" } },
    .{ .c = "SQLITE_API const void *sqlite3_column_name16(sqlite3_stmt*, int N)", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API const char *sqlite3_column_database_name(sqlite3_stmt*,int)", .zig = .{ .not_compiled = .column_metadata } },
    .{ .c = "SQLITE_API const void *sqlite3_column_database_name16(sqlite3_stmt*,int)", .zig = .{ .not_compiled = .column_metadata } },
    .{ .c = "SQLITE_API const char *sqlite3_column_table_name(sqlite3_stmt*,int)", .zig = .{ .not_compiled = .column_metadata } },
    .{ .c = "SQLITE_API const void *sqlite3_column_table_name16(sqlite3_stmt*,int)", .zig = .{ .not_compiled = .column_metadata } },
    .{ .c = "SQLITE_API const char *sqlite3_column_origin_name(sqlite3_stmt*,int)", .zig = .{ .not_compiled = .column_metadata } },
    .{ .c = "SQLITE_API const void *sqlite3_column_origin_name16(sqlite3_stmt*,int)", .zig = .{ .not_compiled = .column_metadata } },
    .{ .c = "SQLITE_API const char *sqlite3_column_decltype(sqlite3_stmt*,int)", .zig = .{ .bound = "Statement.getColumnDeclaredType" } },
    .{ .c = "SQLITE_API const void *sqlite3_column_decltype16(sqlite3_stmt*,int)", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API int sqlite3_step(sqlite3_stmt*)", .zig = .{ .bound = "Statement.step" } },
    .{ .c = "SQLITE_API int sqlite3_data_count(sqlite3_stmt *pStmt)", .zig = .{ .bound = "Statement.getDataCount" } },
    .{ .c = "#define SQLITE_INTEGER 1", .zig = .{ .bound = "Datatype.integer" } },
    .{ .c = "#define SQLITE_FLOAT 2", .zig = .{ .bound = "Datatype.float" } },
    .{ .c = "#define SQLITE_BLOB 4", .zig = .{ .bound = "Datatype.blob" } },
    .{ .c = "#define SQLITE_NULL 5", .zig = .{ .bound = "Datatype.null" } },
    .{ .c = "#define SQLITE_TEXT 3", .zig = .{ .bound = "Datatype.text" } },
    .{ .c = "#define SQLITE3_TEXT 3", .zig = .{ .bound = "Datatype.text" } },
    .{ .c = "SQLITE_API const void *sqlite3_column_blob(sqlite3_stmt*, int iCol)", .zig = .{ .bound = "Statement.getColumnBlob" } },
    .{ .c = "SQLITE_API double sqlite3_column_double(sqlite3_stmt*, int iCol)", .zig = .{ .bound = "Statement.getColumnFloat" } },
    .{ .c = "SQLITE_API int sqlite3_column_int(sqlite3_stmt*, int iCol)", .zig = .{ .superseded = "Statement.getColumnInt" } },
    .{ .c = "SQLITE_API sqlite3_int64 sqlite3_column_int64(sqlite3_stmt*, int iCol)", .zig = .{ .bound = "Statement.getColumnInt" } },
    .{ .c = "SQLITE_API const unsigned char *sqlite3_column_text(sqlite3_stmt*, int iCol)", .zig = .{ .bound = "Statement.getColumnText" } },
    .{ .c = "SQLITE_API const void *sqlite3_column_text16(sqlite3_stmt*, int iCol)", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API sqlite3_value *sqlite3_column_value(sqlite3_stmt*, int iCol)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_column_bytes(sqlite3_stmt*, int iCol)", .zig = .{ .bound = "Statement.getColumnBlob" } },
    .{ .c = "SQLITE_API int sqlite3_column_bytes16(sqlite3_stmt*, int iCol)", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API int sqlite3_column_type(sqlite3_stmt*, int iCol)", .zig = .{ .bound = "Statement.getColumnType" } },
    .{ .c = "SQLITE_API int sqlite3_finalize(sqlite3_stmt *pStmt)", .zig = .{ .bound = "Statement.finalize" } },
    .{ .c = "SQLITE_API int sqlite3_reset(sqlite3_stmt *pStmt)", .zig = .{ .bound = "Statement.reset" } },
    .{ .c = "SQLITE_API int sqlite3_create_function(sqlite3 *db, const char *zFunctionName, int nArg, int eTextRep, void *pApp, void (*xFunc)(sqlite3_context*,int,sqlite3_value**), void (*xStep)(sqlite3_context*,int,sqlite3_value**), void (*xFinal)(sqlite3_context*))", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_create_function16(sqlite3 *db, const void *zFunctionName, int nArg, int eTextRep, void *pApp, void (*xFunc)(sqlite3_context*,int,sqlite3_value**), void (*xStep)(sqlite3_context*,int,sqlite3_value**), void (*xFinal)(sqlite3_context*))", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API int sqlite3_create_function_v2(sqlite3 *db, const char *zFunctionName, int nArg, int eTextRep, void *pApp, void (*xFunc)(sqlite3_context*,int,sqlite3_value**), void (*xStep)(sqlite3_context*,int,sqlite3_value**), void (*xFinal)(sqlite3_context*), void(*xDestroy)(void*))", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_create_window_function(sqlite3 *db, const char *zFunctionName, int nArg, int eTextRep, void *pApp, void (*xStep)(sqlite3_context*,int,sqlite3_value**), void (*xFinal)(sqlite3_context*), void (*xValue)(sqlite3_context*), void (*xInverse)(sqlite3_context*,int,sqlite3_value**), void(*xDestroy)(void*))", .zig = .unbound },
    .{ .c = "#define SQLITE_UTF8 1", .zig = .{ .bound = "Statement.bindText" } },
    .{ .c = "#define SQLITE_UTF16LE 2", .zig = .{ .none = .utf16 } },
    .{ .c = "#define SQLITE_UTF16BE 3", .zig = .{ .none = .utf16 } },
    .{ .c = "#define SQLITE_UTF16 4", .zig = .{ .none = .utf16 } },
    .{ .c = "#define SQLITE_ANY 5", .zig = .unbound },
    .{ .c = "#define SQLITE_UTF16_ALIGNED 8", .zig = .{ .none = .utf16 } },
    .{ .c = "#define SQLITE_UTF8_ZT 16", .zig = .unbound },
    .{ .c = "#define SQLITE_DETERMINISTIC 0x000000800", .zig = .unbound },
    .{ .c = "#define SQLITE_DIRECTONLY 0x000080000", .zig = .unbound },
    .{ .c = "#define SQLITE_SUBTYPE 0x000100000", .zig = .unbound },
    .{ .c = "#define SQLITE_INNOCUOUS 0x000200000", .zig = .unbound },
    .{ .c = "#define SQLITE_RESULT_SUBTYPE 0x001000000", .zig = .unbound },
    .{ .c = "#define SQLITE_SELFORDER1 0x002000000", .zig = .unbound },
    .{ .c = "SQLITE_API SQLITE_DEPRECATED int sqlite3_aggregate_count(sqlite3_context*)", .zig = .{ .not_compiled = .deprecated } },
    .{ .c = "SQLITE_API SQLITE_DEPRECATED int sqlite3_expired(sqlite3_stmt*)", .zig = .{ .not_compiled = .deprecated } },
    .{ .c = "SQLITE_API SQLITE_DEPRECATED int sqlite3_transfer_bindings(sqlite3_stmt*, sqlite3_stmt*)", .zig = .{ .not_compiled = .deprecated } },
    .{ .c = "SQLITE_API SQLITE_DEPRECATED int sqlite3_global_recover(void)", .zig = .{ .not_compiled = .deprecated } },
    .{ .c = "SQLITE_API SQLITE_DEPRECATED void sqlite3_thread_cleanup(void)", .zig = .{ .not_compiled = .deprecated } },
    .{ .c = "SQLITE_API SQLITE_DEPRECATED int sqlite3_memory_alarm(void(*)(void*,sqlite3_int64,int), void*,sqlite3_int64)", .zig = .{ .not_compiled = .deprecated } },
    .{ .c = "SQLITE_API const void *sqlite3_value_blob(sqlite3_value*)", .zig = .unbound },
    .{ .c = "SQLITE_API double sqlite3_value_double(sqlite3_value*)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_value_int(sqlite3_value*)", .zig = .unbound },
    .{ .c = "SQLITE_API sqlite3_int64 sqlite3_value_int64(sqlite3_value*)", .zig = .unbound },
    .{ .c = "SQLITE_API void *sqlite3_value_pointer(sqlite3_value*, const char*)", .zig = .unbound },
    .{ .c = "SQLITE_API const unsigned char *sqlite3_value_text(sqlite3_value*)", .zig = .unbound },
    .{ .c = "SQLITE_API const void *sqlite3_value_text16(sqlite3_value*)", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API const void *sqlite3_value_text16le(sqlite3_value*)", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API const void *sqlite3_value_text16be(sqlite3_value*)", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API int sqlite3_value_bytes(sqlite3_value*)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_value_bytes16(sqlite3_value*)", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API int sqlite3_value_type(sqlite3_value*)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_value_numeric_type(sqlite3_value*)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_value_nochange(sqlite3_value*)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_value_frombind(sqlite3_value*)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_value_encoding(sqlite3_value*)", .zig = .unbound },
    .{ .c = "SQLITE_API unsigned int sqlite3_value_subtype(sqlite3_value*)", .zig = .unbound },
    .{ .c = "SQLITE_API sqlite3_value *sqlite3_value_dup(const sqlite3_value*)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_value_free(sqlite3_value*)", .zig = .unbound },
    .{ .c = "SQLITE_API void *sqlite3_aggregate_context(sqlite3_context*, int nBytes)", .zig = .unbound },
    .{ .c = "SQLITE_API void *sqlite3_user_data(sqlite3_context*)", .zig = .unbound },
    .{ .c = "SQLITE_API sqlite3 *sqlite3_context_db_handle(sqlite3_context*)", .zig = .unbound },
    .{ .c = "SQLITE_API void *sqlite3_get_auxdata(sqlite3_context*, int N)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_set_auxdata(sqlite3_context*, int N, void*, void (*)(void*))", .zig = .unbound },
    .{ .c = "SQLITE_API void *sqlite3_get_clientdata(sqlite3*,const char*)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_set_clientdata(sqlite3*, const char*, void*, void(*)(void*))", .zig = .unbound },
    .{ .c = "typedef void (*sqlite3_destructor_type)(void*)", .zig = .{ .bound = "Statement.bindText" } },
    .{ .c = "#define SQLITE_STATIC ((sqlite3_destructor_type)0)", .zig = .unbound },
    .{ .c = "#define SQLITE_TRANSIENT ((sqlite3_destructor_type)-1)", .zig = .{ .bound = "Statement.bindText" } },
    .{ .c = "SQLITE_API void sqlite3_result_blob(sqlite3_context*, const void*, int, void(*)(void*))", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_result_blob64(sqlite3_context*,const void*, sqlite3_uint64,void(*)(void*))", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_result_double(sqlite3_context*, double)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_result_error(sqlite3_context*, const char*, int)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_result_error16(sqlite3_context*, const void*, int)", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API void sqlite3_result_error_toobig(sqlite3_context*)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_result_error_nomem(sqlite3_context*)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_result_error_code(sqlite3_context*, int)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_result_int(sqlite3_context*, int)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_result_int64(sqlite3_context*, sqlite3_int64)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_result_null(sqlite3_context*)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_result_text(sqlite3_context*, const char*, int, void(*)(void*))", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_result_text64(sqlite3_context*, const char *z, sqlite3_uint64 n, void(*)(void*), unsigned char encoding)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_result_text16(sqlite3_context*, const void*, int, void(*)(void*))", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API void sqlite3_result_text16le(sqlite3_context*, const void*, int,void(*)(void*))", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API void sqlite3_result_text16be(sqlite3_context*, const void*, int,void(*)(void*))", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API void sqlite3_result_value(sqlite3_context*, sqlite3_value*)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_result_pointer(sqlite3_context*, void*,const char*,void(*)(void*))", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_result_zeroblob(sqlite3_context*, int n)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_result_zeroblob64(sqlite3_context*, sqlite3_uint64 n)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_result_subtype(sqlite3_context*,unsigned int)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_create_collation(sqlite3*, const char *zName, int eTextRep, void *pArg, int(*xCompare)(void*,int,const void*,int,const void*))", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_create_collation_v2(sqlite3*, const char *zName, int eTextRep, void *pArg, int(*xCompare)(void*,int,const void*,int,const void*), void(*xDestroy)(void*))", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_create_collation16(sqlite3*, const void *zName, int eTextRep, void *pArg, int(*xCompare)(void*,int,const void*,int,const void*))", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API int sqlite3_collation_needed(sqlite3*, void*, void(*)(void*,sqlite3*,int eTextRep,const char*))", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_collation_needed16(sqlite3*, void*, void(*)(void*,sqlite3*,int eTextRep,const void*))", .zig = .{ .none = .utf16 } },
    .{ .c = "SQLITE_API void sqlite3_activate_cerod(const char *zPassPhrase)", .zig = .{ .not_compiled = .cerod } },
    .{ .c = "SQLITE_API int sqlite3_sleep(int)", .zig = .{ .std = "std.Io.sleep" } },
    .{ .c = "SQLITE_API SQLITE_EXTERN char *sqlite3_temp_directory", .zig = .unbound },
    .{ .c = "SQLITE_API SQLITE_EXTERN char *sqlite3_data_directory", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_win32_set_directory(unsigned long type, void *zValue)", .zig = .{ .not_compiled = .windows } },
    .{ .c = "SQLITE_API int sqlite3_win32_set_directory8(unsigned long type, const char *zValue)", .zig = .{ .not_compiled = .windows } },
    .{ .c = "SQLITE_API int sqlite3_win32_set_directory16(unsigned long type, const void *zValue)", .zig = .{ .not_compiled = .windows } },
    .{ .c = "#define SQLITE_WIN32_DATA_DIRECTORY_TYPE 1", .zig = .unbound },
    .{ .c = "#define SQLITE_WIN32_TEMP_DIRECTORY_TYPE 2", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_get_autocommit(sqlite3*)", .zig = .{ .bound = "Database.isAutocommit" } },
    .{ .c = "SQLITE_API sqlite3 *sqlite3_db_handle(sqlite3_stmt*)", .zig = .{ .bound = "Statement.getDatabase" } },
    .{ .c = "SQLITE_API const char *sqlite3_db_name(sqlite3 *db, int N)", .zig = .{ .bound = "Database.getSchemaName" } },
    .{ .c = "SQLITE_API sqlite3_filename sqlite3_db_filename(sqlite3 *db, const char *zDbName)", .zig = .{ .bound = "Database.getFilename" } },
    .{ .c = "SQLITE_API int sqlite3_db_readonly(sqlite3 *db, const char *zDbName)", .zig = .{ .bound = "Database.isReadOnly" } },
    .{ .c = "SQLITE_API int sqlite3_txn_state(sqlite3*,const char *zSchema)", .zig = .{ .bound = "Database.getTransactionState" } },
    .{ .c = "#define SQLITE_TXN_NONE 0", .zig = .{ .bound = "Database.TransactionState.none" } },
    .{ .c = "#define SQLITE_TXN_READ 1", .zig = .{ .bound = "Database.TransactionState.read" } },
    .{ .c = "#define SQLITE_TXN_WRITE 2", .zig = .{ .bound = "Database.TransactionState.write" } },
    .{ .c = "SQLITE_API sqlite3_stmt *sqlite3_next_stmt(sqlite3 *pDb, sqlite3_stmt *pStmt)", .zig = .unbound },
    .{ .c = "SQLITE_API void *sqlite3_commit_hook(sqlite3*, int(*)(void*), void*)", .zig = .unbound },
    .{ .c = "SQLITE_API void *sqlite3_rollback_hook(sqlite3*, void(*)(void *), void*)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_autovacuum_pages(sqlite3 *db, unsigned int(*)(void*,const char*,unsigned int,unsigned int,unsigned int), void*, void(*)(void*))", .zig = .unbound },
    .{ .c = "SQLITE_API void *sqlite3_update_hook(sqlite3*, void(*)(void *,int,char const *,char const *,sqlite3_int64), void*)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_enable_shared_cache(int)", .zig = .{ .not_compiled = .shared_cache } },
    .{ .c = "SQLITE_API int sqlite3_release_memory(int)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_db_release_memory(sqlite3*)", .zig = .{ .bound = "Database.releaseMemory" } },
    .{ .c = "SQLITE_API sqlite3_int64 sqlite3_soft_heap_limit64(sqlite3_int64 N)", .zig = .unbound },
    .{ .c = "SQLITE_API sqlite3_int64 sqlite3_hard_heap_limit64(sqlite3_int64 N)", .zig = .unbound },
    .{ .c = "SQLITE_API SQLITE_DEPRECATED void sqlite3_soft_heap_limit(int N)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_table_column_metadata(sqlite3 *db, const char *zDbName, const char *zTableName, const char *zColumnName, char const **pzDataType, char const **pzCollSeq, int *pNotNull, int *pPrimaryKey, int *pAutoinc)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_load_extension(sqlite3 *db, const char *zFile, const char *zProc, char **pzErrMsg)", .zig = .{ .not_compiled = .load_extension } },
    .{ .c = "SQLITE_API int sqlite3_enable_load_extension(sqlite3 *db, int onoff)", .zig = .{ .not_compiled = .load_extension } },
    .{ .c = "SQLITE_API int sqlite3_auto_extension(void(*xEntryPoint)(void))", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_cancel_auto_extension(void(*xEntryPoint)(void))", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_reset_auto_extension(void)", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_vtab sqlite3_vtab", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_index_info sqlite3_index_info", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_vtab_cursor sqlite3_vtab_cursor", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_module sqlite3_module", .zig = .unbound },
    .{ .c = "struct sqlite3_module { int iVersion; int (*xCreate)(sqlite3*, void *pAux, int argc, const char *const*argv, sqlite3_vtab **ppVTab, char**); int (*xConnect)(sqlite3*, void *pAux, int argc, const char *const*argv, sqlite3_vtab **ppVTab, char**); int (*xBestIndex)(sqlite3_vtab *pVTab, sqlite3_index_info*); int (*xDisconnect)(sqlite3_vtab *pVTab); int (*xDestroy)(sqlite3_vtab *pVTab); int (*xOpen)(sqlite3_vtab *pVTab, sqlite3_vtab_cursor **ppCursor); int (*xClose)(sqlite3_vtab_cursor*); int (*xFilter)(sqlite3_vtab_cursor*, int idxNum, const char *idxStr, int argc, sqlite3_value **argv); int (*xNext)(sqlite3_vtab_cursor*); int (*xEof)(sqlite3_vtab_cursor*); int (*xColumn)(sqlite3_vtab_cursor*, sqlite3_context*, int); int (*xRowid)(sqlite3_vtab_cursor*, sqlite3_int64 *pRowid); int (*xUpdate)(sqlite3_vtab *, int, sqlite3_value **, sqlite3_int64 *); int (*xBegin)(sqlite3_vtab *pVTab); int (*xSync)(sqlite3_vtab *pVTab); int (*xCommit)(sqlite3_vtab *pVTab); int (*xRollback)(sqlite3_vtab *pVTab); int (*xFindFunction)(sqlite3_vtab *pVtab, int nArg, const char *zName, void (**pxFunc)(sqlite3_context*,int,sqlite3_value**), void **ppArg); int (*xRename)(sqlite3_vtab *pVtab, const char *zNew); int (*xSavepoint)(sqlite3_vtab *pVTab, int); int (*xRelease)(sqlite3_vtab *pVTab, int); int (*xRollbackTo)(sqlite3_vtab *pVTab, int); int (*xShadowName)(const char*); int (*xIntegrity)(sqlite3_vtab *pVTab, const char *zSchema, const char *zTabName, int mFlags, char **pzErr); }", .zig = .unbound },
    .{ .c = "struct sqlite3_index_info { int nConstraint; struct sqlite3_index_constraint { int iColumn; unsigned char op; unsigned char usable; int iTermOffset; } *aConstraint; int nOrderBy; struct sqlite3_index_orderby { int iColumn; unsigned char desc; } *aOrderBy; struct sqlite3_index_constraint_usage { int argvIndex; unsigned char omit; } *aConstraintUsage; int idxNum; char *idxStr; int needToFreeIdxStr; int orderByConsumed; double estimatedCost; sqlite3_int64 estimatedRows; int idxFlags; sqlite3_uint64 colUsed; }", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_SCAN_UNIQUE 0x00000001", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_SCAN_HEX 0x00000002", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_EQ 2", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_GT 4", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_LE 8", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_LT 16", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_GE 32", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_MATCH 64", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_LIKE 65", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_GLOB 66", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_REGEXP 67", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_NE 68", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_ISNOT 69", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_ISNOTNULL 70", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_ISNULL 71", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_IS 72", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_LIMIT 73", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_OFFSET 74", .zig = .unbound },
    .{ .c = "#define SQLITE_INDEX_CONSTRAINT_FUNCTION 150", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_create_module(sqlite3 *db, const char *zName, const sqlite3_module *p, void *pClientData)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_create_module_v2(sqlite3 *db, const char *zName, const sqlite3_module *p, void *pClientData, void(*xDestroy)(void*))", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_drop_modules(sqlite3 *db, const char **azKeep)", .zig = .unbound },
    .{ .c = "struct sqlite3_vtab { const sqlite3_module *pModule; int nRef; char *zErrMsg; }", .zig = .unbound },
    .{ .c = "struct sqlite3_vtab_cursor { sqlite3_vtab *pVtab; }", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_declare_vtab(sqlite3*, const char *zSQL)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_overload_function(sqlite3*, const char *zFuncName, int nArg)", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_blob sqlite3_blob", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_blob_open(sqlite3*, const char *zDb, const char *zTable, const char *zColumn, sqlite3_int64 iRow, int flags, sqlite3_blob **ppBlob)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_blob_reopen(sqlite3_blob *, sqlite3_int64)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_blob_close(sqlite3_blob *)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_blob_bytes(sqlite3_blob *)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_blob_read(sqlite3_blob *, void *Z, int N, int iOffset)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_blob_write(sqlite3_blob *, const void *z, int n, int iOffset)", .zig = .unbound },
    .{ .c = "SQLITE_API sqlite3_vfs *sqlite3_vfs_find(const char *zVfsName)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_vfs_register(sqlite3_vfs*, int makeDflt)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_vfs_unregister(sqlite3_vfs*)", .zig = .unbound },
    .{ .c = "SQLITE_API sqlite3_mutex *sqlite3_mutex_alloc(int)", .zig = .{ .std = "std.Io.Mutex" } },
    .{ .c = "SQLITE_API void sqlite3_mutex_free(sqlite3_mutex*)", .zig = .{ .std = "std.Io.Mutex" } },
    .{ .c = "SQLITE_API void sqlite3_mutex_enter(sqlite3_mutex*)", .zig = .{ .std = "std.Io.Mutex" } },
    .{ .c = "SQLITE_API int sqlite3_mutex_try(sqlite3_mutex*)", .zig = .{ .std = "std.Io.Mutex" } },
    .{ .c = "SQLITE_API void sqlite3_mutex_leave(sqlite3_mutex*)", .zig = .{ .std = "std.Io.Mutex" } },
    .{ .c = "typedef struct sqlite3_mutex_methods sqlite3_mutex_methods", .zig = .unbound },
    .{ .c = "struct sqlite3_mutex_methods { int (*xMutexInit)(void); int (*xMutexEnd)(void); sqlite3_mutex *(*xMutexAlloc)(int); void (*xMutexFree)(sqlite3_mutex *); void (*xMutexEnter)(sqlite3_mutex *); int (*xMutexTry)(sqlite3_mutex *); void (*xMutexLeave)(sqlite3_mutex *); int (*xMutexHeld)(sqlite3_mutex *); int (*xMutexNotheld)(sqlite3_mutex *); }", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_mutex_held(sqlite3_mutex*)", .zig = .{ .not_compiled = .debug } },
    .{ .c = "SQLITE_API int sqlite3_mutex_notheld(sqlite3_mutex*)", .zig = .{ .not_compiled = .debug } },
    .{ .c = "#define SQLITE_MUTEX_FAST 0", .zig = .unbound },
    .{ .c = "#define SQLITE_MUTEX_RECURSIVE 1", .zig = .unbound },
    .{ .c = "#define SQLITE_MUTEX_STATIC_MAIN 2", .zig = .unbound },
    .{ .c = "#define SQLITE_MUTEX_STATIC_MEM 3", .zig = .unbound },
    .{ .c = "#define SQLITE_MUTEX_STATIC_MEM2 4", .zig = .unbound },
    .{ .c = "#define SQLITE_MUTEX_STATIC_OPEN 4", .zig = .unbound },
    .{ .c = "#define SQLITE_MUTEX_STATIC_PRNG 5", .zig = .unbound },
    .{ .c = "#define SQLITE_MUTEX_STATIC_LRU 6", .zig = .unbound },
    .{ .c = "#define SQLITE_MUTEX_STATIC_LRU2 7", .zig = .unbound },
    .{ .c = "#define SQLITE_MUTEX_STATIC_PMEM 7", .zig = .unbound },
    .{ .c = "#define SQLITE_MUTEX_STATIC_APP1 8", .zig = .unbound },
    .{ .c = "#define SQLITE_MUTEX_STATIC_APP2 9", .zig = .unbound },
    .{ .c = "#define SQLITE_MUTEX_STATIC_APP3 10", .zig = .unbound },
    .{ .c = "#define SQLITE_MUTEX_STATIC_VFS1 11", .zig = .unbound },
    .{ .c = "#define SQLITE_MUTEX_STATIC_VFS2 12", .zig = .unbound },
    .{ .c = "#define SQLITE_MUTEX_STATIC_VFS3 13", .zig = .unbound },
    .{ .c = "#define SQLITE_MUTEX_STATIC_MASTER 2", .zig = .unbound },
    .{ .c = "SQLITE_API sqlite3_mutex *sqlite3_db_mutex(sqlite3*)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_file_control(sqlite3*, const char *zDbName, int op, void*)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_test_control(int op, ...)", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_FIRST 5", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_PRNG_SAVE 5", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_PRNG_RESTORE 6", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_PRNG_RESET 7", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_FK_NO_ACTION 7", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_BITVEC_TEST 8", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_FAULT_INSTALL 9", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_BENIGN_MALLOC_HOOKS 10", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_PENDING_BYTE 11", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_ASSERT 12", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_ALWAYS 13", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_RESERVE 14", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_JSON_SELFCHECK 14", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_OPTIMIZATIONS 15", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_ISKEYWORD 16", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_GETOPT 16", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_SCRATCHMALLOC 17", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_INTERNAL_FUNCTIONS 17", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_LOCALTIME_FAULT 18", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_EXPLAIN_STMT 19", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_ONCE_RESET_THRESHOLD 19", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_NEVER_CORRUPT 20", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_VDBE_COVERAGE 21", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_BYTEORDER 22", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_ISINIT 23", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_SORTER_MMAP 24", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_IMPOSTER 25", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_PARSER_COVERAGE 26", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_RESULT_INTREAL 27", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_PRNG_SEED 28", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_EXTRA_SCHEMA_CHECKS 29", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_SEEK_COUNT 30", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_TRACEFLAGS 31", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_TUNE 32", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_LOGEST 33", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_USELONGDOUBLE 34", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_ATOF 34", .zig = .unbound },
    .{ .c = "#define SQLITE_TESTCTRL_LAST 34", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_keyword_count(void)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_keyword_name(int,const char**,int*)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_keyword_check(const char*,int)", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_str sqlite3_str", .zig = .{ .std = "std.Io.Writer.Allocating" } },
    .{ .c = "SQLITE_API sqlite3_str *sqlite3_str_new(sqlite3*)", .zig = .{ .std = "std.Io.Writer.Allocating" } },
    .{ .c = "SQLITE_API char *sqlite3_str_finish(sqlite3_str*)", .zig = .{ .std = "std.Io.Writer.Allocating" } },
    .{ .c = "SQLITE_API void sqlite3_str_free(sqlite3_str*)", .zig = .{ .std = "std.Io.Writer.Allocating" } },
    .{ .c = "SQLITE_API void sqlite3_result_str(sqlite3_context*, sqlite3_str*, int)", .zig = .unbound },
    .{ .c = "#define SQLITE_COPY 0", .zig = .unbound },
    .{ .c = "#define SQLITE_XFER 1", .zig = .unbound },
    .{ .c = "#define SQLITE_FINISH 2", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_str_appendf(sqlite3_str*, const char *zFormat, ...)", .zig = .{ .std = "std.Io.Writer.Allocating" } },
    .{ .c = "SQLITE_API void sqlite3_str_vappendf(sqlite3_str*, const char *zFormat, va_list)", .zig = .{ .std = "std.Io.Writer.Allocating" } },
    .{ .c = "SQLITE_API void sqlite3_str_append(sqlite3_str*, const char *zIn, int N)", .zig = .{ .std = "std.Io.Writer.Allocating" } },
    .{ .c = "SQLITE_API void sqlite3_str_appendall(sqlite3_str*, const char *zIn)", .zig = .{ .std = "std.Io.Writer.Allocating" } },
    .{ .c = "SQLITE_API void sqlite3_str_appendchar(sqlite3_str*, int N, char C)", .zig = .{ .std = "std.Io.Writer.Allocating" } },
    .{ .c = "SQLITE_API void sqlite3_str_reset(sqlite3_str*)", .zig = .{ .std = "std.Io.Writer.Allocating" } },
    .{ .c = "SQLITE_API void sqlite3_str_truncate(sqlite3_str*,int N)", .zig = .{ .std = "std.Io.Writer.Allocating" } },
    .{ .c = "SQLITE_API int sqlite3_str_errcode(sqlite3_str*)", .zig = .{ .std = "std.Io.Writer.Allocating" } },
    .{ .c = "SQLITE_API int sqlite3_str_length(sqlite3_str*)", .zig = .{ .std = "std.Io.Writer.Allocating" } },
    .{ .c = "SQLITE_API char *sqlite3_str_value(sqlite3_str*)", .zig = .{ .std = "std.Io.Writer.Allocating" } },
    .{ .c = "SQLITE_API int sqlite3_status(int op, int *pCurrent, int *pHighwater, int resetFlag)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_status64(int op, sqlite3_int64 *pCurrent, sqlite3_int64 *pHighwater, int resetFlag)", .zig = .unbound },
    .{ .c = "#define SQLITE_STATUS_MEMORY_USED 0", .zig = .unbound },
    .{ .c = "#define SQLITE_STATUS_PAGECACHE_USED 1", .zig = .unbound },
    .{ .c = "#define SQLITE_STATUS_PAGECACHE_OVERFLOW 2", .zig = .unbound },
    .{ .c = "#define SQLITE_STATUS_SCRATCH_USED 3", .zig = .unbound },
    .{ .c = "#define SQLITE_STATUS_SCRATCH_OVERFLOW 4", .zig = .unbound },
    .{ .c = "#define SQLITE_STATUS_MALLOC_SIZE 5", .zig = .unbound },
    .{ .c = "#define SQLITE_STATUS_PARSER_STACK 6", .zig = .unbound },
    .{ .c = "#define SQLITE_STATUS_PAGECACHE_SIZE 7", .zig = .unbound },
    .{ .c = "#define SQLITE_STATUS_SCRATCH_SIZE 8", .zig = .unbound },
    .{ .c = "#define SQLITE_STATUS_MALLOC_COUNT 9", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_db_status(sqlite3*, int op, int *pCur, int *pHiwtr, int resetFlg)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_db_status64(sqlite3*,int,sqlite3_int64*,sqlite3_int64*,int)", .zig = .unbound },
    .{ .c = "#define SQLITE_DBSTATUS_LOOKASIDE_USED 0", .zig = .unbound },
    .{ .c = "#define SQLITE_DBSTATUS_CACHE_USED 1", .zig = .unbound },
    .{ .c = "#define SQLITE_DBSTATUS_SCHEMA_USED 2", .zig = .unbound },
    .{ .c = "#define SQLITE_DBSTATUS_STMT_USED 3", .zig = .unbound },
    .{ .c = "#define SQLITE_DBSTATUS_LOOKASIDE_HIT 4", .zig = .unbound },
    .{ .c = "#define SQLITE_DBSTATUS_LOOKASIDE_MISS_SIZE 5", .zig = .unbound },
    .{ .c = "#define SQLITE_DBSTATUS_LOOKASIDE_MISS_FULL 6", .zig = .unbound },
    .{ .c = "#define SQLITE_DBSTATUS_CACHE_HIT 7", .zig = .unbound },
    .{ .c = "#define SQLITE_DBSTATUS_CACHE_MISS 8", .zig = .unbound },
    .{ .c = "#define SQLITE_DBSTATUS_CACHE_WRITE 9", .zig = .unbound },
    .{ .c = "#define SQLITE_DBSTATUS_DEFERRED_FKS 10", .zig = .unbound },
    .{ .c = "#define SQLITE_DBSTATUS_CACHE_USED_SHARED 11", .zig = .unbound },
    .{ .c = "#define SQLITE_DBSTATUS_CACHE_SPILL 12", .zig = .unbound },
    .{ .c = "#define SQLITE_DBSTATUS_TEMPBUF_SPILL 13", .zig = .unbound },
    .{ .c = "#define SQLITE_DBSTATUS_MAX 13", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_stmt_status(sqlite3_stmt*, int op,int resetFlg)", .zig = .unbound },
    .{ .c = "#define SQLITE_STMTSTATUS_FULLSCAN_STEP 1", .zig = .unbound },
    .{ .c = "#define SQLITE_STMTSTATUS_SORT 2", .zig = .unbound },
    .{ .c = "#define SQLITE_STMTSTATUS_AUTOINDEX 3", .zig = .unbound },
    .{ .c = "#define SQLITE_STMTSTATUS_VM_STEP 4", .zig = .unbound },
    .{ .c = "#define SQLITE_STMTSTATUS_REPREPARE 5", .zig = .unbound },
    .{ .c = "#define SQLITE_STMTSTATUS_RUN 6", .zig = .unbound },
    .{ .c = "#define SQLITE_STMTSTATUS_FILTER_MISS 7", .zig = .unbound },
    .{ .c = "#define SQLITE_STMTSTATUS_FILTER_HIT 8", .zig = .unbound },
    .{ .c = "#define SQLITE_STMTSTATUS_MEMUSED 99", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_pcache sqlite3_pcache", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_pcache_page sqlite3_pcache_page", .zig = .unbound },
    .{ .c = "struct sqlite3_pcache_page { void *pBuf; void *pExtra; }", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_pcache_methods2 sqlite3_pcache_methods2", .zig = .unbound },
    .{ .c = "struct sqlite3_pcache_methods2 { int iVersion; void *pArg; int (*xInit)(void*); void (*xShutdown)(void*); sqlite3_pcache *(*xCreate)(int szPage, int szExtra, int bPurgeable); void (*xCachesize)(sqlite3_pcache*, int nCachesize); int (*xPagecount)(sqlite3_pcache*); sqlite3_pcache_page *(*xFetch)(sqlite3_pcache*, unsigned key, int createFlag); void (*xUnpin)(sqlite3_pcache*, sqlite3_pcache_page*, int discard); void (*xRekey)(sqlite3_pcache*, sqlite3_pcache_page*, unsigned oldKey, unsigned newKey); void (*xTruncate)(sqlite3_pcache*, unsigned iLimit); void (*xDestroy)(sqlite3_pcache*); void (*xShrink)(sqlite3_pcache*); }", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_pcache_methods sqlite3_pcache_methods", .zig = .unbound },
    .{ .c = "struct sqlite3_pcache_methods { void *pArg; int (*xInit)(void*); void (*xShutdown)(void*); sqlite3_pcache *(*xCreate)(int szPage, int bPurgeable); void (*xCachesize)(sqlite3_pcache*, int nCachesize); int (*xPagecount)(sqlite3_pcache*); void *(*xFetch)(sqlite3_pcache*, unsigned key, int createFlag); void (*xUnpin)(sqlite3_pcache*, void*, int discard); void (*xRekey)(sqlite3_pcache*, void*, unsigned oldKey, unsigned newKey); void (*xTruncate)(sqlite3_pcache*, unsigned iLimit); void (*xDestroy)(sqlite3_pcache*); }", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_backup sqlite3_backup", .zig = .unbound },
    .{ .c = "SQLITE_API sqlite3_backup *sqlite3_backup_init(sqlite3 *pDest, const char *zDestName, sqlite3 *pSource, const char *zSourceName)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_backup_step(sqlite3_backup *p, int nPage)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_backup_finish(sqlite3_backup *p)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_backup_remaining(sqlite3_backup *p)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_backup_pagecount(sqlite3_backup *p)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_unlock_notify(sqlite3 *pBlocked, void (*xNotify)(void **apArg, int nArg), void *pNotifyArg)", .zig = .{ .not_compiled = .unlock_notify } },
    .{ .c = "SQLITE_API int sqlite3_stricmp(const char *, const char *)", .zig = .{ .std = "std.ascii.orderIgnoreCase" } },
    .{ .c = "SQLITE_API int sqlite3_strnicmp(const char *, const char *, int)", .zig = .{ .std = "std.ascii.orderIgnoreCase" } },
    .{ .c = "SQLITE_API int sqlite3_strglob(const char *zGlob, const char *zStr)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_strlike(const char *zGlob, const char *zStr, unsigned int cEsc)", .zig = .unbound },
    .{ .c = "SQLITE_API void sqlite3_log(int iErrCode, const char *zFormat, ...)", .zig = .{ .std = "std.log" } },
    .{ .c = "SQLITE_API void *sqlite3_wal_hook(sqlite3*, int(*)(void *,sqlite3*,const char*,int), void*)", .zig = .{ .bound = "Database.setWalHook" } },
    .{ .c = "SQLITE_API int sqlite3_wal_autocheckpoint(sqlite3 *db, int N)", .zig = .{ .bound = "Database.setWalAutoCheckpoint" } },
    .{ .c = "SQLITE_API int sqlite3_wal_checkpoint(sqlite3 *db, const char *zDb)", .zig = .{ .superseded = "Database.checkpointWal" } },
    .{ .c = "SQLITE_API int sqlite3_wal_checkpoint_v2(sqlite3 *db, const char *zDb, int eMode, int *pnLog, int *pnCkpt)", .zig = .{ .bound = "Database.checkpointWal" } },
    .{ .c = "#define SQLITE_CHECKPOINT_NOOP -1", .zig = .{ .bound = "Database.CheckpointMode.noop" } },
    .{ .c = "#define SQLITE_CHECKPOINT_PASSIVE 0", .zig = .{ .bound = "Database.CheckpointMode.passive" } },
    .{ .c = "#define SQLITE_CHECKPOINT_FULL 1", .zig = .{ .bound = "Database.CheckpointMode.full" } },
    .{ .c = "#define SQLITE_CHECKPOINT_RESTART 2", .zig = .{ .bound = "Database.CheckpointMode.restart" } },
    .{ .c = "#define SQLITE_CHECKPOINT_TRUNCATE 3", .zig = .{ .bound = "Database.CheckpointMode.truncate" } },
    .{ .c = "SQLITE_API int sqlite3_vtab_config(sqlite3*, int op, ...)", .zig = .unbound },
    .{ .c = "#define SQLITE_VTAB_CONSTRAINT_SUPPORT 1", .zig = .unbound },
    .{ .c = "#define SQLITE_VTAB_INNOCUOUS 2", .zig = .unbound },
    .{ .c = "#define SQLITE_VTAB_DIRECTONLY 3", .zig = .unbound },
    .{ .c = "#define SQLITE_VTAB_USES_ALL_SCHEMAS 4", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_vtab_on_conflict(sqlite3 *)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_vtab_nochange(sqlite3_context*)", .zig = .unbound },
    .{ .c = "SQLITE_API const char *sqlite3_vtab_collation(sqlite3_index_info*,int)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_vtab_distinct(sqlite3_index_info*)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_vtab_in(sqlite3_index_info*, int iCons, int bHandle)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_vtab_in_first(sqlite3_value *pVal, sqlite3_value **ppOut)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_vtab_in_next(sqlite3_value *pVal, sqlite3_value **ppOut)", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_vtab_rhs_value(sqlite3_index_info*, int, sqlite3_value **ppVal)", .zig = .unbound },
    .{ .c = "#define SQLITE_ROLLBACK 1", .zig = .unbound },
    .{ .c = "#define SQLITE_FAIL 3", .zig = .unbound },
    .{ .c = "#define SQLITE_REPLACE 5", .zig = .unbound },
    .{ .c = "#define SQLITE_SCANSTAT_NLOOP 0", .zig = .{ .not_compiled = .scan_status } },
    .{ .c = "#define SQLITE_SCANSTAT_NVISIT 1", .zig = .{ .not_compiled = .scan_status } },
    .{ .c = "#define SQLITE_SCANSTAT_EST 2", .zig = .{ .not_compiled = .scan_status } },
    .{ .c = "#define SQLITE_SCANSTAT_NAME 3", .zig = .{ .not_compiled = .scan_status } },
    .{ .c = "#define SQLITE_SCANSTAT_EXPLAIN 4", .zig = .{ .not_compiled = .scan_status } },
    .{ .c = "#define SQLITE_SCANSTAT_SELECTID 5", .zig = .{ .not_compiled = .scan_status } },
    .{ .c = "#define SQLITE_SCANSTAT_PARENTID 6", .zig = .{ .not_compiled = .scan_status } },
    .{ .c = "#define SQLITE_SCANSTAT_NCYCLE 7", .zig = .{ .not_compiled = .scan_status } },
    .{ .c = "SQLITE_API int sqlite3_stmt_scanstatus(sqlite3_stmt *pStmt, int idx, int iScanStatusOp, void *pOut)", .zig = .{ .not_compiled = .scan_status } },
    .{ .c = "SQLITE_API int sqlite3_stmt_scanstatus_v2(sqlite3_stmt *pStmt, int idx, int iScanStatusOp, int flags, void *pOut)", .zig = .{ .not_compiled = .scan_status } },
    .{ .c = "#define SQLITE_SCANSTAT_COMPLEX 0x0001", .zig = .{ .not_compiled = .scan_status } },
    .{ .c = "SQLITE_API void sqlite3_stmt_scanstatus_reset(sqlite3_stmt*)", .zig = .{ .not_compiled = .scan_status } },
    .{ .c = "SQLITE_API int sqlite3_db_cacheflush(sqlite3*)", .zig = .{ .bound = "Database.flushCache" } },
    .{ .c = "SQLITE_API void *sqlite3_preupdate_hook(sqlite3 *db, void(*xPreUpdate)(void *pCtx, sqlite3 *db, int op, char const *zDb, char const *zName, sqlite3_int64 iKey1, sqlite3_int64 iKey2), void*)", .zig = .{ .not_compiled = .preupdate_hook } },
    .{ .c = "SQLITE_API int sqlite3_preupdate_old(sqlite3 *, int, sqlite3_value **)", .zig = .{ .not_compiled = .preupdate_hook } },
    .{ .c = "SQLITE_API int sqlite3_preupdate_count(sqlite3 *)", .zig = .{ .not_compiled = .preupdate_hook } },
    .{ .c = "SQLITE_API int sqlite3_preupdate_depth(sqlite3 *)", .zig = .{ .not_compiled = .preupdate_hook } },
    .{ .c = "SQLITE_API int sqlite3_preupdate_new(sqlite3 *, int, sqlite3_value **)", .zig = .{ .not_compiled = .preupdate_hook } },
    .{ .c = "SQLITE_API int sqlite3_preupdate_blobwrite(sqlite3 *)", .zig = .{ .not_compiled = .preupdate_hook } },
    .{ .c = "SQLITE_API int sqlite3_system_errno(sqlite3*)", .zig = .unbound },
    .{ .c = "typedef struct sqlite3_snapshot { unsigned char hidden[48]; } sqlite3_snapshot", .zig = .{ .not_compiled = .snapshot } },
    .{ .c = "SQLITE_API int sqlite3_snapshot_get(sqlite3 *db, const char *zSchema, sqlite3_snapshot **ppSnapshot)", .zig = .{ .not_compiled = .snapshot } },
    .{ .c = "SQLITE_API int sqlite3_snapshot_open(sqlite3 *db, const char *zSchema, sqlite3_snapshot *pSnapshot)", .zig = .{ .not_compiled = .snapshot } },
    .{ .c = "SQLITE_API void sqlite3_snapshot_free(sqlite3_snapshot*)", .zig = .{ .not_compiled = .snapshot } },
    .{ .c = "SQLITE_API int sqlite3_snapshot_cmp(sqlite3_snapshot *p1, sqlite3_snapshot *p2)", .zig = .{ .not_compiled = .snapshot } },
    .{ .c = "SQLITE_API int sqlite3_snapshot_recover(sqlite3 *db, const char *zDb)", .zig = .{ .not_compiled = .snapshot } },
    .{ .c = "SQLITE_API unsigned char *sqlite3_serialize(sqlite3 *db, const char *zSchema, sqlite3_int64 *piSize, unsigned int mFlags)", .zig = .unbound },
    .{ .c = "#define SQLITE_SERIALIZE_NOCOPY 0x001", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_deserialize(sqlite3 *db, const char *zSchema, unsigned char *pData, sqlite3_int64 szDb, sqlite3_int64 szBuf, unsigned mFlags)", .zig = .unbound },
    .{ .c = "#define SQLITE_DESERIALIZE_FREEONCLOSE 1", .zig = .unbound },
    .{ .c = "#define SQLITE_DESERIALIZE_RESIZEABLE 2", .zig = .unbound },
    .{ .c = "#define SQLITE_DESERIALIZE_READONLY 4", .zig = .unbound },
    .{ .c = "SQLITE_API int sqlite3_carray_bind_v2(sqlite3_stmt *pStmt, int i, void *aData, int nData, int mFlags, void (*xDel)(void*), void *pDel)", .zig = .{ .not_compiled = .carray } },
    .{ .c = "SQLITE_API int sqlite3_carray_bind(sqlite3_stmt *pStmt, int i, void *aData, int nData, int mFlags, void (*xDel)(void*))", .zig = .{ .not_compiled = .carray } },
    .{ .c = "#define SQLITE_CARRAY_INT32 0", .zig = .{ .not_compiled = .carray } },
    .{ .c = "#define SQLITE_CARRAY_INT64 1", .zig = .{ .not_compiled = .carray } },
    .{ .c = "#define SQLITE_CARRAY_DOUBLE 2", .zig = .{ .not_compiled = .carray } },
    .{ .c = "#define SQLITE_CARRAY_TEXT 3", .zig = .{ .not_compiled = .carray } },
    .{ .c = "#define SQLITE_CARRAY_BLOB 4", .zig = .{ .not_compiled = .carray } },
    .{ .c = "#define CARRAY_INT32 0", .zig = .unbound },
    .{ .c = "#define CARRAY_INT64 1", .zig = .unbound },
    .{ .c = "#define CARRAY_DOUBLE 2", .zig = .unbound },
    .{ .c = "#define CARRAY_TEXT 3", .zig = .unbound },
    .{ .c = "#define CARRAY_BLOB 4", .zig = .unbound },
    .{ .c = "#define SQLITE_WASI 1", .zig = .{ .none = .c_declaration } },
    .{ .c = "#define SQLITE_OMIT_LOAD_EXTENSION", .zig = .{ .none = .c_declaration } },
    .{ .c = "#define SQLITE_THREADSAFE 0", .zig = .{ .none = .c_declaration } },
    .{ .c = "#define _SQLITE3RTREE_H_", .zig = .{ .none = .c_declaration } },
    .{ .c = "typedef struct sqlite3_rtree_geometry sqlite3_rtree_geometry", .zig = .{ .not_compiled = .rtree } },
    .{ .c = "typedef struct sqlite3_rtree_query_info sqlite3_rtree_query_info", .zig = .{ .not_compiled = .rtree } },
    .{ .c = "typedef sqlite3_int64 sqlite3_rtree_dbl", .zig = .{ .not_compiled = .rtree } },
    .{ .c = "typedef double sqlite3_rtree_dbl", .zig = .{ .not_compiled = .rtree } },
    .{ .c = "SQLITE_API int sqlite3_rtree_geometry_callback(sqlite3 *db, const char *zGeom, int (*xGeom)(sqlite3_rtree_geometry*, int, sqlite3_rtree_dbl*,int*), void *pContext)", .zig = .{ .not_compiled = .rtree } },
    .{ .c = "struct sqlite3_rtree_geometry { void *pContext; int nParam; sqlite3_rtree_dbl *aParam; void *pUser; void (*xDelUser)(void *); }", .zig = .{ .not_compiled = .rtree } },
    .{ .c = "SQLITE_API int sqlite3_rtree_query_callback(sqlite3 *db, const char *zQueryFunc, int (*xQueryFunc)(sqlite3_rtree_query_info*), void *pContext, void (*xDestructor)(void*))", .zig = .{ .not_compiled = .rtree } },
    .{ .c = "struct sqlite3_rtree_query_info { void *pContext; int nParam; sqlite3_rtree_dbl *aParam; void *pUser; void (*xDelUser)(void*); sqlite3_rtree_dbl *aCoord; unsigned int *anQueue; int nCoord; int iLevel; int mxLevel; sqlite3_int64 iRowid; sqlite3_rtree_dbl rParentScore; int eParentWithin; int eWithin; sqlite3_rtree_dbl rScore; sqlite3_value **apSqlParam; }", .zig = .{ .not_compiled = .rtree } },
    .{ .c = "#define NOT_WITHIN 0", .zig = .{ .not_compiled = .rtree } },
    .{ .c = "#define PARTLY_WITHIN 1", .zig = .{ .not_compiled = .rtree } },
    .{ .c = "#define FULLY_WITHIN 2", .zig = .{ .not_compiled = .rtree } },
    .{ .c = "#define __SQLITESESSION_H_ 1", .zig = .{ .none = .c_declaration } },
    .{ .c = "typedef struct sqlite3_session sqlite3_session", .zig = .{ .not_compiled = .session } },
    .{ .c = "typedef struct sqlite3_changeset_iter sqlite3_changeset_iter", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3session_create(sqlite3 *db, const char *zDb, sqlite3_session **ppSession)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API void sqlite3session_delete(sqlite3_session *pSession)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3session_object_config(sqlite3_session*, int op, void *pArg)", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_SESSION_OBJCONFIG_SIZE 1", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_SESSION_OBJCONFIG_ROWID 2", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3session_enable(sqlite3_session *pSession, int bEnable)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3session_indirect(sqlite3_session *pSession, int bIndirect)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3session_attach(sqlite3_session *pSession, const char *zTab)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API void sqlite3session_table_filter(sqlite3_session *pSession, int(*xFilter)(void *pCtx, const char *zTab), void *pCtx)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3session_changeset(sqlite3_session *pSession, int *pnChangeset, void **ppChangeset)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API sqlite3_int64 sqlite3session_changeset_size(sqlite3_session *pSession)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3session_diff(sqlite3_session *pSession, const char *zFromDb, const char *zTbl, char **pzErrMsg)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3session_patchset(sqlite3_session *pSession, int *pnPatchset, void **ppPatchset)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3session_isempty(sqlite3_session *pSession)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API sqlite3_int64 sqlite3session_memory_used(sqlite3_session *pSession)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_start(sqlite3_changeset_iter **pp, int nChangeset, void *pChangeset)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_start_v2(sqlite3_changeset_iter **pp, int nChangeset, void *pChangeset, int flags)", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_CHANGESETSTART_INVERT 0x0002", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_next(sqlite3_changeset_iter *pIter)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_op(sqlite3_changeset_iter *pIter, const char **pzTab, int *pnCol, int *pOp, int *pbIndirect)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_pk(sqlite3_changeset_iter *pIter, unsigned char **pabPK, int *pnCol)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_old(sqlite3_changeset_iter *pIter, int iVal, sqlite3_value **ppValue)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_new(sqlite3_changeset_iter *pIter, int iVal, sqlite3_value **ppValue)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_conflict(sqlite3_changeset_iter *pIter, int iVal, sqlite3_value **ppValue)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_fk_conflicts(sqlite3_changeset_iter *pIter, int *pnOut)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_finalize(sqlite3_changeset_iter *pIter)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_invert(int nIn, const void *pIn, int *pnOut, void **ppOut)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_concat(int nA, void *pA, int nB, void *pB, int *pnOut, void **ppOut)", .zig = .{ .not_compiled = .session } },
    .{ .c = "typedef struct sqlite3_changegroup sqlite3_changegroup", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changegroup_new(sqlite3_changegroup **pp)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changegroup_schema(sqlite3_changegroup*, sqlite3*, const char *zDb)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changegroup_add(sqlite3_changegroup*, int nData, void *pData)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changegroup_add_change(sqlite3_changegroup*, sqlite3_changeset_iter*)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changegroup_output(sqlite3_changegroup*, int *pnData, void **ppData)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API void sqlite3changegroup_delete(sqlite3_changegroup*)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_apply(sqlite3 *db, int nChangeset, void *pChangeset, int(*xFilter)(void *pCtx, const char *zTab), int(*xConflict)(void *pCtx, int eConflict, sqlite3_changeset_iter *p), void *pCtx)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_apply_v2(sqlite3 *db, int nChangeset, void *pChangeset, int(*xFilter)(void *pCtx, const char *zTab), int(*xConflict)(void *pCtx, int eConflict, sqlite3_changeset_iter *p), void *pCtx, void **ppRebase, int *pnRebase, int flags)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_apply_v3(sqlite3 *db, int nChangeset, void *pChangeset, int(*xFilter)(void *pCtx, sqlite3_changeset_iter *p), int(*xConflict)(void *pCtx, int eConflict, sqlite3_changeset_iter *p), void *pCtx, void **ppRebase, int *pnRebase, int flags)", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_CHANGESETAPPLY_NOSAVEPOINT 0x0001", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_CHANGESETAPPLY_INVERT 0x0002", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_CHANGESETAPPLY_IGNORENOOP 0x0004", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_CHANGESETAPPLY_FKNOACTION 0x0008", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_CHANGESETAPPLY_NOUPDATELOOP 0x0010", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_CHANGESET_DATA 1", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_CHANGESET_NOTFOUND 2", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_CHANGESET_CONFLICT 3", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_CHANGESET_CONSTRAINT 4", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_CHANGESET_FOREIGN_KEY 5", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_CHANGESET_OMIT 0", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_CHANGESET_REPLACE 1", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_CHANGESET_ABORT 2", .zig = .{ .not_compiled = .session } },
    .{ .c = "typedef struct sqlite3_rebaser sqlite3_rebaser", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3rebaser_create(sqlite3_rebaser **ppNew)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3rebaser_configure(sqlite3_rebaser*, int nRebase, const void *pRebase)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3rebaser_rebase(sqlite3_rebaser*, int nIn, const void *pIn, int *pnOut, void **ppOut)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API void sqlite3rebaser_delete(sqlite3_rebaser *p)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_apply_strm(sqlite3 *db, int (*xInput)(void *pIn, void *pData, int *pnData), void *pIn, int(*xFilter)(void *pCtx, const char *zTab), int(*xConflict)(void *pCtx, int eConflict, sqlite3_changeset_iter *p), void *pCtx)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_apply_v2_strm(sqlite3 *db, int (*xInput)(void *pIn, void *pData, int *pnData), void *pIn, int(*xFilter)(void *pCtx, const char *zTab), int(*xConflict)(void *pCtx, int eConflict, sqlite3_changeset_iter *p), void *pCtx, void **ppRebase, int *pnRebase, int flags)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_apply_v3_strm(sqlite3 *db, int (*xInput)(void *pIn, void *pData, int *pnData), void *pIn, int(*xFilter)(void *pCtx, sqlite3_changeset_iter *p), int(*xConflict)(void *pCtx, int eConflict, sqlite3_changeset_iter *p), void *pCtx, void **ppRebase, int *pnRebase, int flags)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_concat_strm(int (*xInputA)(void *pIn, void *pData, int *pnData), void *pInA, int (*xInputB)(void *pIn, void *pData, int *pnData), void *pInB, int (*xOutput)(void *pOut, const void *pData, int nData), void *pOut)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_invert_strm(int (*xInput)(void *pIn, void *pData, int *pnData), void *pIn, int (*xOutput)(void *pOut, const void *pData, int nData), void *pOut)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_start_strm(sqlite3_changeset_iter **pp, int (*xInput)(void *pIn, void *pData, int *pnData), void *pIn)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changeset_start_v2_strm(sqlite3_changeset_iter **pp, int (*xInput)(void *pIn, void *pData, int *pnData), void *pIn, int flags)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3session_changeset_strm(sqlite3_session *pSession, int (*xOutput)(void *pOut, const void *pData, int nData), void *pOut)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3session_patchset_strm(sqlite3_session *pSession, int (*xOutput)(void *pOut, const void *pData, int nData), void *pOut)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changegroup_add_strm(sqlite3_changegroup*, int (*xInput)(void *pIn, void *pData, int *pnData), void *pIn)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changegroup_output_strm(sqlite3_changegroup*, int (*xOutput)(void *pOut, const void *pData, int nData), void *pOut)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3rebaser_rebase_strm(sqlite3_rebaser *pRebaser, int (*xInput)(void *pIn, void *pData, int *pnData), void *pIn, int (*xOutput)(void *pOut, const void *pData, int nData), void *pOut)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3session_config(int op, void *pArg)", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_SESSION_CONFIG_STRMSIZE 1", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changegroup_config(sqlite3_changegroup*, int, void *pArg)", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define SQLITE_CHANGEGROUP_CONFIG_PATCHSET 1", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changegroup_change_begin(sqlite3_changegroup*, int eOp, const char *zTab, int bIndirect, char **pzErr)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changegroup_change_int64(sqlite3_changegroup*, int bNew, int iCol, sqlite3_int64 iVal)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changegroup_change_null(sqlite3_changegroup*, int, int)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changegroup_change_double(sqlite3_changegroup*, int, int, double)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changegroup_change_text(sqlite3_changegroup*, int, int, const char *pVal, int nVal)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changegroup_change_blob(sqlite3_changegroup*, int, int, const void *pVal, int nVal)", .zig = .{ .not_compiled = .session } },
    .{ .c = "SQLITE_API int sqlite3changegroup_change_finish(sqlite3_changegroup*, int bDiscard, char **pzErr)", .zig = .{ .not_compiled = .session } },
    .{ .c = "#define _FTS5_H", .zig = .{ .none = .c_declaration } },
    .{ .c = "typedef struct Fts5ExtensionApi Fts5ExtensionApi", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "typedef struct Fts5Context Fts5Context", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "typedef struct Fts5PhraseIter Fts5PhraseIter", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "typedef void (*fts5_extension_function)(const Fts5ExtensionApi *pApi, Fts5Context *pFts, sqlite3_context *pCtx, int nVal, sqlite3_value **apVal)", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "struct Fts5PhraseIter { const unsigned char *a; const unsigned char *b; }", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "struct Fts5ExtensionApi { int iVersion; void *(*xUserData)(Fts5Context*); int (*xColumnCount)(Fts5Context*); int (*xRowCount)(Fts5Context*, sqlite3_int64 *pnRow); int (*xColumnTotalSize)(Fts5Context*, int iCol, sqlite3_int64 *pnToken); int (*xTokenize)(Fts5Context*, const char *pText, int nText, void *pCtx, int (*xToken)(void*, int, const char*, int, int, int)); int (*xPhraseCount)(Fts5Context*); int (*xPhraseSize)(Fts5Context*, int iPhrase); int (*xInstCount)(Fts5Context*, int *pnInst); int (*xInst)(Fts5Context*, int iIdx, int *piPhrase, int *piCol, int *piOff); sqlite3_int64 (*xRowid)(Fts5Context*); int (*xColumnText)(Fts5Context*, int iCol, const char **pz, int *pn); int (*xColumnSize)(Fts5Context*, int iCol, int *pnToken); int (*xQueryPhrase)(Fts5Context*, int iPhrase, void *pUserData, int(*)(const Fts5ExtensionApi*,Fts5Context*,void*)); int (*xSetAuxdata)(Fts5Context*, void *pAux, void(*xDelete)(void*)); void *(*xGetAuxdata)(Fts5Context*, int bClear); int (*xPhraseFirst)(Fts5Context*, int iPhrase, Fts5PhraseIter*, int*, int*); void (*xPhraseNext)(Fts5Context*, Fts5PhraseIter*, int *piCol, int *piOff); int (*xPhraseFirstColumn)(Fts5Context*, int iPhrase, Fts5PhraseIter*, int*); void (*xPhraseNextColumn)(Fts5Context*, Fts5PhraseIter*, int *piCol); int (*xQueryToken)(Fts5Context*, int iPhrase, int iToken, const char **ppToken, int *pnToken); int (*xInstToken)(Fts5Context*, int iIdx, int iToken, const char**, int*); int (*xColumnLocale)(Fts5Context*, int iCol, const char **pz, int *pn); int (*xTokenize_v2)(Fts5Context*, const char *pText, int nText, const char *pLocale, int nLocale, void *pCtx, int (*xToken)(void*, int, const char*, int, int, int)); }", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "typedef struct Fts5Tokenizer Fts5Tokenizer", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "typedef struct fts5_tokenizer_v2 fts5_tokenizer_v2", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "struct fts5_tokenizer_v2 { int iVersion; int (*xCreate)(void*, const char **azArg, int nArg, Fts5Tokenizer **ppOut); void (*xDelete)(Fts5Tokenizer*); int (*xTokenize)(Fts5Tokenizer*, void *pCtx, int flags, const char *pText, int nText, const char *pLocale, int nLocale, int (*xToken)(void *pCtx, int tflags, const char *pToken, int nToken, int iStart, int iEnd)); }", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "typedef struct fts5_tokenizer fts5_tokenizer", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "struct fts5_tokenizer { int (*xCreate)(void*, const char **azArg, int nArg, Fts5Tokenizer **ppOut); void (*xDelete)(Fts5Tokenizer*); int (*xTokenize)(Fts5Tokenizer*, void *pCtx, int flags, const char *pText, int nText, int (*xToken)(void *pCtx, int tflags, const char *pToken, int nToken, int iStart, int iEnd)); }", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "#define FTS5_TOKENIZE_QUERY 0x0001", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "#define FTS5_TOKENIZE_PREFIX 0x0002", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "#define FTS5_TOKENIZE_DOCUMENT 0x0004", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "#define FTS5_TOKENIZE_AUX 0x0008", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "#define FTS5_TOKEN_COLOCATED 0x0001", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "typedef struct fts5_api fts5_api", .zig = .{ .not_compiled = .fts5 } },
    .{ .c = "struct fts5_api { int iVersion; int (*xCreateTokenizer)(fts5_api *pApi, const char *zName, void *pUserData, fts5_tokenizer *pTokenizer, void (*xDestroy)(void*)); int (*xFindTokenizer)(fts5_api *pApi, const char *zName, void **ppUserData, fts5_tokenizer *pTokenizer); int (*xCreateFunction)(fts5_api *pApi, const char *zName, void *pUserData, fts5_extension_function xFunction, void (*xDestroy)(void*)); int (*xCreateTokenizer_v2)(fts5_api *pApi, const char *zName, void *pUserData, fts5_tokenizer_v2 *pTokenizer, void (*xDestroy)(void*)); int (*xFindTokenizer_v2)(fts5_api *pApi, const char *zName, void **ppUserData, fts5_tokenizer_v2 **ppTokenizer); }", .zig = .{ .not_compiled = .fts5 } },
};

/// Public functions of the Zig layer that wrap no C function, and why each
/// exists. The tests fail for a public function that is neither bound to a
/// C function above nor listed here.
pub const additions = [_]struct { zig: []const u8, why: []const u8 }{
    .{ .zig = "ResultCode.primary", .why = "the primary code of an extended one, which C reads with a mask" },
    .{ .zig = "ResultCode.err", .why = "the one place that turns a result code into an error" },
    .{ .zig = "ResultCode.fromError", .why = "the result code a callback returns for an error" },
    .{ .zig = "Statement.bind", .why = "binds a value with the C function its type calls for" },
    .{ .zig = "Statement.bindAll", .why = "binds a tuple to the parameters in order" },
    .{ .zig = "Statement.getColumn", .why = "reads a column as a Zig type and checks its datatype" },
    .{ .zig = "Statement.getRow", .why = "reads a row into a struct" },
    .{ .zig = "Database.getUserVersion", .why = "reads PRAGMA user_version, which C reads with SQL" },
    .{ .zig = "Database.setUserVersion", .why = "writes PRAGMA user_version, which C writes with SQL" },
    .{ .zig = "Diagnostics.format", .why = "lets a std.Io.Writer print diagnostics with {f}" },
};

/// Enums whose members sit at other bits than their macros, because a
/// bitpack struct places them. Their own tests check them.
const shifted_enums = [_][]const u8{
    "Database.OpenFlags.Threading",
    "Database.OpenFlags.Cache",
};

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const testing = std.testing;

/// `sqlite3.h` of the pinned release, as the build found it.
const header_text = @embedFile("sqlite3.h");

/// The files of the Zig layer, for the checks on doc comments. The first is
/// the module root, whose declarations have no prefix.
const sources = [_]struct { prefix: []const u8, text: []const u8 }{
    .{ .prefix = "", .text = @embedFile("sqlite.zig") },
    .{ .prefix = "Database", .text = @embedFile("Database.zig") },
    .{ .prefix = "Statement", .text = @embedFile("Statement.zig") },
    .{ .prefix = "Diagnostics", .text = @embedFile("Diagnostics.zig") },
};

/// `entries` with each C declaration read the way the header is read, so
/// both sides are named and classified by the same code.
fn readEntries(arena: std.mem.Allocator) ![]const header.Declaration {
    var text: std.ArrayList(u8) = .empty;
    for (entries) |entry| {
        try text.appendSlice(arena, entry.c);
        // A directive ends with its line, anything else with a semicolon.
        try text.appendSlice(arena, if (std.mem.startsWith(u8, entry.c, "#")) "\n" else ";\n");
    }
    const declarations = try header.scan(arena, text.items);
    try testing.expectEqual(entries.len, declarations.len);
    for (entries, declarations) |entry, declaration| try testing.expectEqualStrings(entry.c, declaration.text);
    return declarations;
}

fn contains(declarations: []const header.Declaration, text: []const u8) bool {
    for (declarations) |declaration| {
        if (std.mem.eql(u8, declaration.text, text)) return true;
    }
    return false;
}

fn findByName(declarations: []const header.Declaration, name: []const u8) ?header.Declaration {
    for (declarations) |declaration| {
        if (std.mem.eql(u8, declaration.name, name)) return declaration;
    }
    return null;
}

test "every declaration in sqlite3.h is accounted for, and every entry is still in it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const upstream = try header.scan(arena, header_text);
    const listed = try readEntries(arena);

    var problems: usize = 0;
    for (upstream) |declaration| {
        if (contains(listed, declaration.text)) continue;
        if (problems == 0) std.debug.print("\nsqlite3.h and src/upstream.zig disagree:\n", .{});
        problems += 1;
        // The same name on both sides with different text is one change.
        const old = for (listed) |entry| {
            if (std.mem.eql(u8, entry.name, declaration.name) and !contains(upstream, entry.text)) break entry;
        } else null;
        if (old) |entry| {
            std.debug.print("  changed: {s}\n    was: {s}\n    now: {s}\n", .{ declaration.name, entry.text, declaration.text });
        } else {
            std.debug.print("  added:   {s}\n    {s}\n", .{ declaration.name, declaration.text });
        }
    }
    for (listed) |entry| {
        if (contains(upstream, entry.text)) continue;
        const is_change = for (upstream) |declaration| {
            if (std.mem.eql(u8, entry.name, declaration.name) and !contains(listed, declaration.text)) break true;
        } else false;
        if (is_change) continue;
        if (problems == 0) std.debug.print("\nsqlite3.h and src/upstream.zig disagree:\n", .{});
        problems += 1;
        std.debug.print("  removed: {s}\n    {s}\n", .{ entry.name, entry.text });
    }
    if (problems != 0) return error.HeaderChanged;
}

/// Whether `name`, as the translated header spells it, is one of SQLite's
/// public names rather than one of the C library's or the compiler's.
fn isPublicName(name: []const u8) bool {
    const prefixes = [_][]const u8{ "sqlite3", "sqlite_", "SQLITE", "struct_sqlite3", "Fts5", "fts5", "FTS5", "struct_Fts5", "struct_fts5" };
    for (prefixes) |prefix| {
        if (std.mem.startsWith(u8, name, prefix)) return true;
    }
    const rtree = [_][]const u8{ "NOT_WITHIN", "PARTLY_WITHIN", "FULLY_WITHIN" };
    for (rtree) |constant| {
        if (std.mem.eql(u8, name, constant)) return true;
    }
    return false;
}

/// Whether the scanner found the declaration that the translator names
/// `name`. The translator calls `struct X` `struct_X`. A typedef may name or
/// define the struct, and a struct defined inside another gets a number
/// after its name, as `struct_sqlite3_index_orderby_3` does.
fn isScanned(arena: std.mem.Allocator, upstream: []const header.Declaration, name: []const u8) !bool {
    const struct_name = std.mem.cutPrefix(u8, name, "struct_") orelse return findByName(upstream, name) != null;
    if (findByName(upstream, try std.mem.concat(arena, u8, &.{ "struct ", struct_name })) != null) return true;
    const typedef = try std.mem.concat(arena, u8, &.{ "typedef struct ", struct_name, " " });
    const nested_name = std.mem.trimEnd(u8, struct_name, "0123456789");
    const nested = try std.mem.concat(arena, u8, &.{ "struct ", std.mem.trimEnd(u8, nested_name, "_"), " {" });
    for (upstream) |declaration| {
        if (std.mem.startsWith(u8, declaration.text, typedef)) return true;
        if (nested_name.len != struct_name.len and std.mem.find(u8, declaration.text, nested) != null) return true;
    }
    return false;
}

test "the translated header declares the same names as the header's text" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const upstream = try header.scan(arena, header_text);
    const listed = try readEntries(arena);

    // Everything the translator produced is something the scanner found, so
    // the scanner cannot have skipped a declaration that Zig can see.
    @setEvalBranchQuota(200_000);
    var unknown: usize = 0;
    inline for (comptime std.meta.declarations(sqlite.c)) |name| {
        const is_public_name = comptime isPublicName(name);
        if (is_public_name and !try isScanned(arena, upstream, name)) {
            if (unknown == 0) std.debug.print("\nthe translated sqlite3.h declares names src/header.zig did not find:\n", .{});
            std.debug.print("  {s}\n", .{name});
            unknown += 1;
        }
    }
    if (unknown != 0) return error.ScannerMissedDeclarations;

    // And every function and callback the scanner found is one Zig can call,
    // unless the build leaves out its feature. The header hides several of
    // those behind the macro that enables them, such as
    // SQLITE_ENABLE_SESSION, and two behind NDEBUG.
    for (upstream) |declaration| {
        switch (declaration.kind) {
            .function, .callback, .variable => {},
            .macro, .type => continue,
        }
        // A declaration without an entry is the first test's to report.
        const entry = for (entries, listed) |candidate, read| {
            if (std.mem.eql(u8, read.text, declaration.text)) break candidate;
        } else continue;
        if (entry.zig == .not_compiled) continue;
        const is_translated = inline for (comptime std.meta.declarations(sqlite.c)) |name| {
            if (std.mem.eql(u8, name, declaration.name)) break true;
        } else false;
        if (!is_translated) {
            std.debug.print("\nthe translated sqlite3.h lacks {s}\n", .{declaration.name});
            return error.TranslatorMissedDeclaration;
        }
    }
}

/// True when `path` names a declaration or a field, starting from `Root`.
fn exists(comptime Root: type, comptime path: []const u8) bool {
    comptime {
        @setEvalBranchQuota(20_000);
        var Container: type = Root;
        var parts = std.mem.splitScalar(u8, path, '.');
        while (parts.next()) |part| {
            const is_last = parts.peek() == null;
            if (@hasDecl(Container, part)) {
                if (is_last) return true;
                const next = @field(Container, part);
                if (@TypeOf(next) != type) return false;
                switch (@typeInfo(next)) {
                    .@"struct", .@"enum", .@"union", .@"opaque" => Container = next,
                    else => return false,
                }
            } else {
                return is_last and @hasField(Container, part);
            }
        }
        return false;
    }
}

/// The type that `path` names, starting from the module root.
fn TypeAt(comptime path: []const u8) type {
    comptime {
        var Found: type = sqlite;
        var parts = std.mem.splitScalar(u8, path, '.');
        while (parts.next()) |part| Found = @field(Found, part);
        return Found;
    }
}

test "every entry points at a declaration that exists" {
    @setEvalBranchQuota(100_000);
    inline for (entries) |entry| {
        switch (entry.zig) {
            .bound, .superseded => |path| if (!comptime exists(sqlite, path)) {
                @compileError("src/upstream.zig names " ++ path ++ ", which the Zig layer does not have");
            },
            .std => |path| {
                if (!comptime std.mem.startsWith(u8, path, "std.")) @compileError(path ++ " is not a path into std");
                if (!comptime exists(std, path["std.".len..])) {
                    @compileError("src/upstream.zig names " ++ path ++ ", which std does not have");
                }
            },
            .not_compiled, .unbound, .none => {},
        }
    }
    inline for (additions) |addition| {
        if (!comptime exists(sqlite, addition.zig)) {
            @compileError("src/upstream.zig lists the addition " ++ addition.zig ++ ", which the Zig layer does not have");
        }
    }
}

/// The name a `#define` defines, or null for another declaration.
fn macroName(comptime text: []const u8) ?[]const u8 {
    comptime {
        const rest = std.mem.cutPrefix(u8, text, "#define ") orelse return null;
        const end = std.mem.findAny(u8, rest, " (") orelse rest.len;
        return rest[0..end];
    }
}

test "each enum member and flag that stands for a macro has the macro's value" {
    @setEvalBranchQuota(200_000);
    comptime var checked: usize = 0;
    inline for (entries) |entry| {
        const path = switch (entry.zig) {
            .bound => |path| path,
            else => continue,
        };
        const name = comptime macroName(entry.c) orelse continue;
        const dot = comptime std.mem.findScalarLast(u8, path, '.') orelse continue;
        const parent = path[0..dot];
        const member = path[dot + 1 ..];
        const is_shifted = comptime for (shifted_enums) |shifted| {
            if (std.mem.eql(u8, shifted, parent)) break true;
        } else false;
        if (is_shifted) continue;
        const Parent = TypeAt(parent);
        switch (@typeInfo(Parent)) {
            .@"enum" => if (comptime @hasField(Parent, member)) {
                const value = @backingInt(@field(Parent, member));
                if (value != @field(sqlite.c, name)) {
                    std.debug.print("\n{s} is {d}, and {s} is {d}\n", .{ path, value, name, @field(sqlite.c, name) });
                    return error.ValueMismatch;
                }
                checked += 1;
            },
            .@"struct" => |info| if (comptime info.layout == .@"bitpack" and @hasField(Parent, member)) {
                // zlinter-disable-next-line declaration_naming - a type unwrapped from an optional, which the rule reads as a value
                const Backing = info.backing_integer.?;
                var flags: Parent = @bitCast(@as(Backing, 0));
                @field(flags, member) = true;
                const bits: Backing = @bitCast(flags);
                if (bits != @field(sqlite.c, name)) {
                    std.debug.print("\n{s} is the bit 0x{x}, and {s} is 0x{x}\n", .{ path, bits, name, @field(sqlite.c, name) });
                    return error.ValueMismatch;
                }
                checked += 1;
            },
            else => {},
        }
    }
    // The result codes alone are over a hundred.
    try testing.expect(checked > 130);
}

/// The name of the function or variable that a declaration of the library
/// declares, or null for anything else.
fn librarySymbol(declaration: header.Declaration) ?[]const u8 {
    if (!std.mem.startsWith(u8, declaration.text, "SQLITE_API ")) return null;
    return switch (declaration.kind) {
        .function, .variable => declaration.name,
        .macro, .type, .callback => null,
    };
}

/// The global symbols the static library defines, read from the symbol
/// table of its archive. That table is the GNU member named "/", which
/// holds a count, an offset for each symbol and then the names.
fn definedSymbols(arena: std.mem.Allocator, path: []const u8) ![]const []const u8 {
    const io = testing.io;
    var file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const r = &reader.interface;

    if (!std.mem.eql(u8, try r.take(8), "!<arch>\n")) return error.NotAnArchive;
    const member_header = try r.take(60);
    if (!std.mem.eql(u8, std.mem.trimEnd(u8, member_header[0..16], " "), "/")) return error.NoSymbolTable;
    const size = try std.fmt.parseInt(usize, std.mem.trimEnd(u8, member_header[48..58], " "), 10);
    const table = try r.readAllocAll(arena, size);

    const count = std.mem.readInt(u32, table[0..4], .big);
    var names: std.ArrayList([]const u8) = .empty;
    var rest = table[4 + 4 * @as(usize, count) ..];
    for (0..count) |_| {
        const end = std.mem.findScalar(u8, rest, 0) orelse return error.TruncatedSymbolTable;
        try names.append(arena, rest[0..end]);
        rest = rest[end + 1 ..];
    }
    return names.items;
}

test "the library defines each function the header declares, unless its entry says the build leaves it out" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const listed = try readEntries(arena);
    const symbols = try definedSymbols(arena, build_options.library);

    var problems: usize = 0;
    var checked: usize = 0;
    for (entries, listed) |entry, declaration| {
        const symbol = librarySymbol(declaration) orelse continue;
        checked += 1;
        const is_defined = for (symbols) |defined| {
            if (std.mem.eql(u8, defined, symbol)) break true;
        } else false;
        const is_left_out = entry.zig == .not_compiled;
        if (is_defined == !is_left_out) continue;
        problems += 1;
        if (is_defined) {
            std.debug.print("\nthe library defines {s}, which src/upstream.zig says the build leaves out\n", .{symbol});
        } else {
            std.debug.print("\nthe library lacks {s}: mark it not_compiled in src/upstream.zig, or compile it\n", .{symbol});
        }
    }
    try testing.expect(checked > 300);
    if (problems != 0) return error.LibraryDisagrees;
}

/// One documented declaration of the Zig layer.
const Documented = struct {
    /// From the module root, as in `Statement.bindText`.
    path: []const u8,
    doc: []const u8,
    is_public_function: bool,
    /// For a function: everything from `fn` to the brace that opens its body.
    signature: []const u8 = "",
};

/// Reads the doc comments of the Zig layer. Relies on `zig fmt`: one
/// declaration per line, four spaces per level.
const Docs = struct {
    documented: std.ArrayList(Documented) = .empty,
    /// Public declarations with no doc comment.
    undocumented: std.ArrayList([]const u8) = .empty,

    fn scan(arena: std.mem.Allocator) !Docs {
        var docs: Docs = .{};
        for (sources) |source| try docs.scanFile(arena, source.prefix, source.text);
        return docs;
    }

    fn scanFile(docs: *Docs, arena: std.mem.Allocator, prefix: []const u8, text: []const u8) !void {
        // The names of the containers the current line is inside.
        var containers: std.ArrayList([]const u8) = .empty;
        if (prefix.len != 0) try containers.append(arena, prefix);
        const base = containers.items.len;

        var module_doc: std.ArrayList(u8) = .empty;
        var doc: std.ArrayList(u8) = .empty;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw_line| {
            const line = std.mem.trimStart(u8, raw_line, " ");
            const level = (raw_line.len - line.len) / 4;

            if (std.mem.startsWith(u8, line, "//!")) {
                try module_doc.appendSlice(arena, line[3..]);
                try module_doc.append(arena, '\n');
                continue;
            }
            if (std.mem.startsWith(u8, line, "///")) {
                try doc.appendSlice(arena, line[3..]);
                try doc.append(arena, '\n');
                continue;
            }
            defer doc.clearRetainingCapacity();
            if (line.len == 0 or std.mem.startsWith(u8, line, "//")) continue;

            // A closing brace ends the container opened at its level.
            if (line[0] == '}') {
                containers.shrinkRetainingCapacity(@min(containers.items.len, base + level));
                continue;
            }
            // Only declarations of containers count, not statements in a body.
            if (level != containers.items.len - base) continue;

            const declared = declaredName(line) orelse continue;
            const path = try std.mem.join(arena, ".", try std.mem.concat(arena, []const u8, &.{ containers.items, &.{declared.name} }));

            // A signature that `zig fmt` wrapped runs on to the line that
            // opens the body. Those lines declare nothing.
            var signature: std.ArrayList(u8) = .empty;
            if (declared.is_function) {
                var part = line;
                while (true) {
                    try signature.appendSlice(arena, part);
                    if (std.mem.endsWith(u8, part, "{")) break;
                    part = std.mem.trimStart(u8, lines.next() orelse break, " ");
                }
            }

            if (doc.items.len != 0) {
                try docs.documented.append(arena, .{
                    .path = path,
                    .doc = try arena.dupe(u8, doc.items),
                    .is_public_function = declared.is_public and declared.is_function,
                    .signature = signature.items,
                });
            } else if (declared.is_public and std.mem.find(u8, line, "= @import(") == null) {
                try docs.undocumented.append(arena, path);
            }
            if (std.mem.endsWith(u8, line, "{") and !declared.is_function) try containers.append(arena, declared.name);
        }

        // A file that is a type is documented by its `//!` comment.
        if (module_doc.items.len == 0) {
            try docs.undocumented.append(arena, if (prefix.len != 0) prefix else "sqlite.zig");
        } else if (prefix.len != 0) {
            try docs.documented.append(arena, .{ .path = prefix, .doc = module_doc.items, .is_public_function = false });
        }
    }

    const Declared = struct { name: []const u8, is_public: bool, is_function: bool };

    /// What a line declares: a function, a constant, a field or an enum
    /// member. Null for anything else.
    fn declaredName(line: []const u8) ?Declared {
        var rest = line;
        const is_public = if (std.mem.cutPrefix(u8, rest, "pub ")) |after| blk: {
            rest = after;
            break :blk true;
        } else false;
        if (std.mem.cutPrefix(u8, rest, "inline ")) |after| rest = after;
        for ([_][]const u8{ "fn ", "const ", "var " }) |keyword| {
            if (std.mem.cutPrefix(u8, rest, keyword)) |after| {
                return .{ .name = identifier(after) orelse return null, .is_public = is_public, .is_function = keyword[0] == 'f' };
            }
        }
        if (is_public) return null;
        // A field or an enum member: a name followed by `:`, `=` or `,`.
        const name = identifier(rest) orelse return null;
        const after = std.mem.trimStart(u8, rest[std.mem.find(u8, rest, name).? + name.len ..], "\" ");
        if (after.len == 0 or std.mem.findScalar(u8, ":=,", after[0]) == null) return null;
        return .{ .name = name, .is_public = false, .is_function = false };
    }

    /// The identifier at the start of `text`, which may be written `@"name"`.
    fn identifier(text: []const u8) ?[]const u8 {
        const start: usize = if (std.mem.startsWith(u8, text, "@\"")) 2 else 0;
        var end = start;
        while (end < text.len and (std.ascii.isAlphanumeric(text[end]) or text[end] == '_')) end += 1;
        return if (end == start) null else text[start..end];
    }

    fn find(docs: Docs, path: []const u8) ?Documented {
        for (docs.documented.items) |documented| {
            if (std.mem.eql(u8, documented.path, path)) return documented;
        }
        return null;
    }
};

test "every public declaration has a doc comment" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const docs: Docs = try .scan(arena_state.allocator());

    if (docs.undocumented.items.len != 0) {
        std.debug.print("\npublic declarations without a doc comment:\n", .{});
        for (docs.undocumented.items) |path| std.debug.print("  {s}\n", .{path});
        return error.MissingDocComments;
    }
}

test "the doc comment of each bound declaration names its C declaration" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const docs: Docs = try .scan(arena);
    const listed = try readEntries(arena);

    var problems: usize = 0;
    for (entries, listed) |entry, declaration| {
        const path = switch (entry.zig) {
            .bound => |path| path,
            .std, .superseded, .not_compiled, .unbound, .none => continue,
        };
        const documented = docs.find(path) orelse {
            std.debug.print("\n{s} has no doc comment to name {s} in\n", .{ path, declaration.name });
            problems += 1;
            continue;
        };
        // A function is wrapped by one Zig function, whose comment says so.
        const quoted = try arena.print("{s}`{s}`", .{
            if (declaration.kind == .function) "Wraps " else "",
            declaration.name,
        });
        if (std.mem.find(u8, try unwrap(arena, documented.doc), quoted) == null) {
            std.debug.print("\nthe doc comment of {s} does not say \"{s}\"\n", .{ path, quoted });
            problems += 1;
        }
    }
    if (problems != 0) return error.DocCommentsDoNotNameC;
}

test "every public function wraps one C function or is a listed addition" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const docs: Docs = try .scan(arena);
    const listed = try readEntries(arena);

    var problems: usize = 0;
    for (docs.documented.items) |documented| {
        // Each "Wraps `name`" must be backed by the entry for that function.
        const doc = try unwrap(arena, documented.doc);
        var wraps: usize = 0;
        var rest = doc;
        while (std.mem.find(u8, rest, "Wraps `")) |at| {
            rest = rest[at + "Wraps `".len ..];
            const name = rest[0 .. std.mem.findScalar(u8, rest, '`') orelse rest.len];
            wraps += 1;
            const is_backed = for (entries, listed) |entry, declaration| {
                if (!std.mem.eql(u8, declaration.name, name) or declaration.kind != .function) continue;
                break entry.zig == .bound and std.mem.eql(u8, entry.zig.bound, documented.path);
            } else false;
            if (!is_backed) {
                std.debug.print("\n{s} says it wraps `{s}`, which src/upstream.zig does not bind to it\n", .{ documented.path, name });
                problems += 1;
            }
        }
        if (!documented.is_public_function or wraps != 0) continue;

        // Otherwise it stands for a macro, or it is an addition.
        const is_bound = for (entries) |entry| {
            if (entry.zig == .bound and std.mem.eql(u8, entry.zig.bound, documented.path)) break true;
        } else false;
        const is_addition = for (additions) |addition| {
            if (std.mem.eql(u8, addition.zig, documented.path)) break true;
        } else false;
        if (!is_bound and !is_addition) {
            std.debug.print("\n{s} wraps no C function and is not listed in `additions`\n", .{documented.path});
            problems += 1;
        }
    }
    if (problems != 0) return error.UnaccountedZigFunctions;
}

test "a function takes a std.mem.Allocator exactly when its name ends in Alloc" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const docs: Docs = try .scan(arena_state.allocator());

    var problems: usize = 0;
    for (docs.documented.items) |documented| {
        if (!documented.is_public_function) continue;
        const takes_allocator = std.mem.find(u8, documented.signature, "std.mem.Allocator") != null;
        const is_marked = std.mem.endsWith(u8, documented.path, "Alloc");
        if (takes_allocator == is_marked) continue;
        problems += 1;
        if (takes_allocator) {
            std.debug.print("\n{s} takes an allocator, so its name has to end in Alloc\n", .{documented.path});
        } else {
            std.debug.print("\n{s} ends in Alloc and takes no allocator\n", .{documented.path});
        }
    }
    if (problems != 0) return error.AllocNamesDoNotMatch;
}

/// `doc` with its line breaks as spaces, so a phrase can be found where the
/// comment wraps.
fn unwrap(arena: std.mem.Allocator, doc: []const u8) ![]const u8 {
    const joined = try arena.dupe(u8, doc);
    std.mem.replaceScalar(u8, joined, '\n', ' ');
    return std.mem.collapseRepeats(u8, joined, ' ');
}
