// SPDX-License-Identifier: MIT

//! Databases whose files are encrypted. `open` opens one with a key, and
//! `encryptFile` encrypts one that is plain. docs/encryption.md describes
//! the files and the limits of the protection.

const std = @import("std");
const c = @import("c");
const sqlite = @import("sqlite.zig");
const result = @import("result.zig");
const vfs = @import("encryption/vfs.zig");
const builtin = @import("builtin");
const mem = std.mem;

const Database = sqlite.Database;
const Diagnostics = sqlite.Diagnostics;

/// Why `open` failed.
pub const OpenError = error{
    /// The database is encrypted with another key.
    WrongKey,
    /// The database is not encrypted. `encryptFile` encrypts it.
    NotEncrypted,
} || sqlite.Error || std.Io.RandomSecureError;

/// Opens the encrypted database in the file `filename`, or a new one. `key`
/// is random bytes, not a password. Fails with `error.Misuse` when
/// `filename` leads past `options.vfs`. Temporary data stays in memory.
pub fn open(
    io: std.Io,
    filename: [:0]const u8,
    key: []const u8,
    options: Database.OpenOptions,
    diagnostics: ?*Diagnostics,
) OpenError!Database {
    if (key.len == 0) return result.failWith(diagnostics, .misuse, "the key is empty");
    if (filename.len == 0) return result.failWith(diagnostics, .misuse, "a temporary database on disk cannot be encrypted");

    var request: vfs.Request = .{ .key = key, .seed = undefined };
    defer std.crypto.secureZero(u8, &request.seed);
    try io.randomSecure(&request.seed);

    const name = try vfs.find(options.vfs);
    vfs.pending = &request;
    defer vfs.pending = null;
    const db = Database.open(filename, .{ .flags = options.flags, .vfs = name }, diagnostics) catch |err|
        return switch (request.failure orelse return err) {
            .wrong_key => explain(diagnostics, error.WrongKey, "the database is encrypted with another key"),
            .not_encrypted => explain(diagnostics, error.NotEncrypted, "the database is not encrypted"),
        };
    errdefer db.close();
    // The VFS takes the request when it opens the file. A URI may name
    // another VFS, and a database in memory has no file.
    if (vfs.pending != null) return result.failWith(diagnostics, .misuse, "the filename names no file of the encrypting VFS");

    var reserved_bytes: c_int = vfs.reserved_bytes;
    try result.checkWith(
        db.handle,
        c.sqlite3_file_control(db.handle, "main", c.SQLITE_FCNTL_RESERVE_BYTES, &reserved_bytes),
        diagnostics,
    );
    try db.exec("PRAGMA temp_store = MEMORY", diagnostics);
    return db;
}

/// Fills `diagnostics` for a failure that SQLite has no code for.
fn explain(diagnostics: ?*Diagnostics, err: OpenError, message: [:0]const u8) OpenError {
    @as(sqlite.Error!void, result.failWith(diagnostics, .not_a_database, message)) catch {};
    return err;
}

/// Whether the main file of a connection that `Database.open` opened is an
/// encrypted database. Its statements fail with `error.NotADatabase` then.
pub fn isEncrypted(db: Database) sqlite.Error!bool {
    const file = try getFile(db, c.SQLITE_FCNTL_FILE_POINTER) orelse return false;
    var magic: [vfs.Header.expected_magic.len]u8 = undefined;
    const code = file.pMethods.*.xRead.?(file, &magic, magic.len, 0);
    if (code != c.SQLITE_IOERR_SHORT_READ) try result.check(code);
    return mem.eql(u8, &magic, &vfs.Header.expected_magic);
}

/// SQLite's own file for the one of the main database that `op` asks for, or
/// null when it is not open. A second descriptor would drop the locks of this
/// process when it closes.
fn getFile(db: Database, op: c_int) sqlite.Error!?*c.sqlite3_file {
    var file: ?*c.sqlite3_file = null;
    try result.check(c.sqlite3_file_control(db.handle, "main", op, @ptrCast(&file)));
    // A database in memory has no methods.
    return if ((file orelse return null).pMethods == null) null else file;
}

/// Opens the plain database in the file `filename` and locks it against every
/// other connection, or returns null when it is encrypted. A caller that only
/// reads leaves its files as they are, unless a crash left a rollback journal.
pub fn openPlain(gpa: mem.Allocator, filename: [:0]const u8, diagnostics: ?*Diagnostics) sqlite.Error!?Database {
    const uri = try fileUriAlloc(gpa, filename, "");
    defer gpa.free(uri);
    const db: Database = try .open(uri, .{ .flags = .{ .create = false, .uri = true } }, diagnostics);
    errdefer db.close();
    if (try isEncrypted(db)) {
        db.close();
        return null;
    }
    // SQLite reports the lock that it cannot take as a disk that failed.
    if (db.isReadOnly("main") orelse false) return result.failWith(diagnostics, .read_only, "the file may not be written");

    // The log of a crash holds transactions that are not in the file yet,
    // and a close would move them there.
    try setCheckpointOnClose(db, false);
    try db.exec("PRAGMA temp_store = MEMORY; PRAGMA locking_mode = EXCLUSIVE", diagnostics);
    const locked = db.exec("BEGIN EXCLUSIVE; COMMIT", diagnostics);
    // SQLite makes an empty log when there is none, and the checkpoint
    // deletes it.
    if (try isLogEmpty(db)) try setCheckpointOnClose(db, true);
    try locked;

    // Another process may have renamed its own copy over the file while this
    // one waited for the lock.
    var has_moved: c_int = 0;
    try result.check(c.sqlite3_file_control(db.handle, "main", c.SQLITE_FCNTL_HAS_MOVED, &has_moved));
    if (has_moved != 0) return result.failWith(diagnostics, .busy, "another connection replaced the file");
    return db;
}

/// Whether a close moves the write-ahead log into the database and deletes it.
fn setCheckpointOnClose(db: Database, is_enabled: bool) sqlite.Error!void {
    const is_disabled: c_int = @intFromBool(!is_enabled);
    try result.check(c.sqlite3_db_config(db.handle, c.SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE, is_disabled, @as(?*c_int, null)));
}

fn isLogEmpty(db: Database) sqlite.Error!bool {
    const file = try getFile(db, c.SQLITE_FCNTL_JOURNAL_POINTER) orelse return true;
    var size: c.sqlite3_int64 = 0;
    try result.check(file.pMethods.*.xFileSize.?(file, &size));
    return size == 0;
}

/// Why `encryptFile` failed.
pub const EncryptFileError = OpenError || std.Io.File.OpenError || std.Io.File.SyncError ||
    std.Io.Dir.DeleteFileError || std.Io.Dir.RenameError;

/// Encrypts the plain database in the file `filename`, and leaves one that
/// is encrypted as it is. A failure or a crash leaves one or the other whole.
/// Close every other connection first: not each makes this fail with `error.Busy`.
pub fn encryptFile(
    gpa: mem.Allocator,
    io: std.Io,
    filename: [:0]const u8,
    key: []const u8,
    diagnostics: ?*Diagnostics,
) EncryptFileError!void {
    // The new file is written beside the old one, checked, and then renamed
    // over it. Until the new one is on the disk, nothing writes to the old.
    const source = try openPlain(gpa, filename, diagnostics) orelse return;
    // Closed last, so that no other connection writes to the old file.
    defer source.close();
    readInOrder(gpa, source);
    try checkSource(gpa, source, diagnostics);

    // The name without symbolic links, since a rename replaces a link.
    const path = source.getFilename("main") orelse
        return result.failWith(diagnostics, .misuse, "the database is not in a file");
    const copy_path = try mem.concatWithSentinel(gpa, u8, &.{ path, "-encrypting" }, 0);
    defer gpa.free(copy_path);
    const copy_journal_path = try mem.concat(gpa, u8, &.{ copy_path, "-journal" });
    defer gpa.free(copy_journal_path);

    const cwd: std.Io.Dir = .cwd();
    // What an earlier call left when it was stopped.
    try deleteFileIfPresent(cwd, io, copy_path);
    try deleteFileIfPresent(cwd, io, copy_journal_path);
    (try cwd.createFile(io, copy_path, .{ .exclusive = true, .permissions = private_file })).close(io);
    errdefer {
        cwd.deleteFile(io, copy_path) catch {};
        cwd.deleteFile(io, copy_journal_path) catch {};
    }

    try writeCopy(gpa, io, source, copy_path, key, diagnostics);
    {
        const copy = try open(io, copy_path, key, .{ .flags = .{ .create = false } }, diagnostics);
        defer copy.close();
        try checkCopy(source, copy, diagnostics);
    }
    {
        const file = try cwd.openFile(io, copy_path, .{ .mode = .read_write });
        defer file.close(io);
        try file.sync(io);
    }
    try deleteFileIfPresent(cwd, io, copy_journal_path);

    // Nothing that belongs to the old file may stand beside the new one.
    try closeLog(source, diagnostics);
    for ([_][]const u8{ "-wal", "-shm", "-journal" }) |suffix| {
        const name = try mem.concat(gpa, u8, &.{ path, suffix });
        defer gpa.free(name);
        try deleteFileIfPresent(cwd, io, name);
    }
    try cwd.rename(copy_path, cwd, path, io);
    try syncDirectoryOf(cwd, io, path);
}

/// Mode 0600, where files have a mode.
const private_file: std.Io.File.Permissions = if (std.Io.File.Permissions.has_executable_bit)
    .fromMode(0o600)
else
    .default_file;

/// `filename` as a URI that `sqlite3_open_v2` reads, with `query` after it.
fn fileUriAlloc(gpa: mem.Allocator, filename: []const u8, query: []const u8) error{OutOfMemory}![:0]u8 {
    var uri: std.Io.Writer.Allocating = .init(gpa);
    defer uri.deinit();
    const w = &uri.writer;
    // An absolute path follows an empty authority.
    w.writeAll(if (std.Io.Dir.path.isAbsolute(filename)) "file://" else "file:") catch return error.OutOfMemory;
    if (builtin.os.tag == .windows and std.Io.Dir.path.isAbsolute(filename)) w.writeByte('/') catch return error.OutOfMemory;
    std.Uri.Component.percentEncode(w, filename, isPathChar) catch return error.OutOfMemory;
    w.writeAll(query) catch return error.OutOfMemory;
    return uri.toOwnedSliceSentinel(0);
}

fn isPathChar(char: u8) bool {
    return switch (char) {
        'A'...'Z', 'a'...'z', '0'...'9', '-', '.', '_', '~', '/' => true,
        else => false,
    };
}

/// Moves the write-ahead log of `source` into its file and ends its WAL mode.
/// Another connection to the file would else make a log of the same name,
/// which the encrypted database would take for its own.
fn closeLog(source: Database, diagnostics: ?*Diagnostics) sqlite.Error!void {
    const statement = try source.prepare("PRAGMA journal_mode = DELETE", .{}, diagnostics);
    defer statement.finalize();
    _ = try statement.step(diagnostics);
    // SQLite answers with the mode it has.
    const mode = try statement.getColumnText(0) orelse "";
    if (!mem.eql(u8, mode, "delete")) return result.failWith(diagnostics, .busy, "another connection has the database open");
    _ = try statement.step(diagnostics);
    // With a journal on disk, the connection would delete the file of that
    // name when it closes, which may be another connection's by then.
    try source.exec("PRAGMA journal_mode = MEMORY", diagnostics);
}

/// Reads the file of `source` from start to end into the memory of the
/// system. The checks take its pages in the order of the indexes, which a disk
/// delivers many times slower.
fn readInOrder(gpa: mem.Allocator, source: Database) void {
    const file = (getFile(source, c.SQLITE_FCNTL_FILE_POINTER) catch return) orelse return;
    const buffer = gpa.alloc(u8, 1 << 20) catch return;
    defer gpa.free(buffer);
    var offset: i64 = 0;
    // The end of the file is a short read. What cannot be read is for
    // `checkSource` to report.
    while (file.pMethods.*.xRead.?(file, buffer.ptr, @intCast(buffer.len), offset) == c.SQLITE_OK) {
        offset += @intCast(buffer.len);
    }
}

/// Fails with `error.Corrupt` unless `source` is whole, or all that is wrong
/// with it is that an index lacks rows that its table has.
fn checkSource(gpa: mem.Allocator, source: Database, diagnostics: ?*Diagnostics) sqlite.Error!void {
    const damaged = "the database is damaged in more than its indexes";
    // The number of rows that each index lacks.
    var missing: std.array_hash_map.String(i64) = .empty;
    defer {
        for (missing.keys()) |name| gpa.free(name);
        missing.deinit(gpa);
    }

    const complaints = try source.prepare("PRAGMA integrity_check", .{}, diagnostics);
    defer complaints.finalize();
    var count: usize = 0;
    while (try complaints.step(diagnostics)) {
        const complaint = try complaints.getColumnText(0) orelse "";
        if (mem.eql(u8, complaint, "ok")) return;
        count += 1;
        // SQLite stops at 100, and the next one could be of any kind.
        if (count == 100) return result.failWith(diagnostics, .corrupt, damaged);

        const name, const lacks_row = if (mem.cutPrefix(u8, complaint, "wrong # of entries in index ")) |name|
            .{ name, false }
        else if (cutMissingRow(complaint)) |name|
            .{ name, true }
        else
            return result.failWith(diagnostics, .corrupt, damaged);
        const gop = try missing.getOrPut(gpa, name);
        if (!gop.found_existing) {
            errdefer missing.swapRemoveAt(gop.index);
            gop.key_ptr.* = try gpa.dupe(u8, name);
            gop.value_ptr.* = 0;
        }
        if (lacks_row) gop.value_ptr.* += 1;
    }

    // An index that has an entry of its own shows that the table lost a row.
    // The sum makes SQLite read the index that the statement names.
    const comparison = try source.prepare(
        \\SELECT format(
        \\    'SELECT ?1 + (SELECT total(1) FROM "%w" INDEXED BY "%w") = (SELECT count(*) FROM "%w" NOT INDEXED)',
        \\    tbl_name, name, tbl_name
        \\) FROM sqlite_schema WHERE type = 'index' AND name = ?1
    , .{}, diagnostics);
    defer comparison.finalize();
    for (missing.keys(), missing.values()) |name, missing_count| {
        try comparison.bindText(1, name);
        if (!try comparison.step(diagnostics)) return result.failWith(diagnostics, .corrupt, damaged);
        const is_subset = source.prepare(try comparison.getColumnText(0) orelse "", .{}, null) catch |err| switch (err) {
            // No statement reads all of a partial index.
            error.SqlLogic => return result.failWith(diagnostics, .corrupt, damaged),
            else => |e| return e,
        };
        defer is_subset.finalize();
        try is_subset.bindInt(1, missing_count);
        _ = try is_subset.step(diagnostics);
        if (is_subset.getColumnInt(0) == 0) return result.failWith(diagnostics, .corrupt, damaged);
        comparison.reset();
    }
}

/// The name of the index in SQLite's complaint that it lacks a row.
fn cutMissingRow(complaint: []const u8) ?[]const u8 {
    const rest = mem.cutPrefix(u8, complaint, "row ") orelse return null;
    const row, const name = mem.cut(u8, rest, " missing from index ") orelse return null;
    _ = std.fmt.parseInt(i64, row, 10) catch return null;
    return name;
}

/// Copies `source` into the empty file `copy_path`, encrypted.
fn writeCopy(
    gpa: mem.Allocator,
    io: std.Io,
    source: Database,
    copy_path: []const u8,
    key: []const u8,
    diagnostics: ?*Diagnostics,
) OpenError!void {
    if (key.len == 0) return result.failWith(diagnostics, .misuse, "the key is empty");
    const query = try gpa.print("?vfs={s}&reserve={d}", .{ try vfs.find(null), vfs.reserved_bytes });
    defer gpa.free(query);
    const uri = try fileUriAlloc(gpa, copy_path, query);
    defer gpa.free(uri);

    const statement = try source.prepare("VACUUM INTO ?", .{}, diagnostics);
    defer statement.finalize();
    try statement.bindText(1, uri);

    var request: vfs.Request = .{ .key = key, .seed = undefined };
    defer std.crypto.secureZero(u8, &request.seed);
    try io.randomSecure(&request.seed);
    vfs.pending = &request;
    defer vfs.pending = null;
    _ = try statement.step(diagnostics);
}

/// Fails with `error.Corrupt` unless `copy` is as whole as `source` and has
/// its schema and its number of rows.
fn checkCopy(source: Database, copy: Database, diagnostics: ?*Diagnostics) sqlite.Error!void {
    if (!try isWhole(copy, diagnostics)) {
        // VACUUM takes each index as it is. One that was damaged before is
        // no reason to leave the database plain, so it is made again.
        copy.exec("REINDEX", diagnostics) catch |err| switch (err) {
            // Rows that a UNIQUE index forbids, or a collation of the program.
            error.ConstraintFailed, error.SqlLogic => {},
            else => |e| return e,
        };
        if (!try isWhole(copy, diagnostics)) try compareRows(source, copy, "PRAGMA integrity_check", diagnostics);
    }

    // Each row compares as a whole, since both databases quote it alike.
    try compareRows(source, copy, "PRAGMA user_version", diagnostics);
    try compareRows(source, copy, "PRAGMA application_id", diagnostics);
    try compareRows(source, copy,
        \\SELECT format('%Q %Q %Q %Q', type, name, tbl_name, sql) FROM sqlite_schema ORDER BY type, name
    , diagnostics);

    // An index of the source may not have all of the rows.
    const tables = try source.prepare(
        \\SELECT format('SELECT count(*) FROM "%w" NOT INDEXED', name) FROM sqlite_schema WHERE type = 'table' AND rootpage > 0
    , .{}, diagnostics);
    defer tables.finalize();
    while (try tables.step(diagnostics)) {
        try compareRows(source, copy, try tables.getColumnText(0) orelse "", diagnostics);
    }
}

/// Whether SQLite finds nothing wrong with `db`.
fn isWhole(db: Database, diagnostics: ?*Diagnostics) sqlite.Error!bool {
    const check = try db.prepare("PRAGMA integrity_check(1)", .{}, diagnostics);
    defer check.finalize();
    const has_row = try check.step(diagnostics);
    return has_row and mem.eql(u8, try check.getColumnText(0) orelse "", "ok");
}

/// Fails with `error.Corrupt` unless `sql` gives the same first column in
/// both databases.
fn compareRows(source: Database, copy: Database, sql: []const u8, diagnostics: ?*Diagnostics) sqlite.Error!void {
    const expected = try source.prepare(sql, .{}, diagnostics);
    defer expected.finalize();
    const actual = try copy.prepare(sql, .{}, diagnostics);
    defer actual.finalize();
    while (true) {
        const has_row = try expected.step(diagnostics);
        if (has_row != try actual.step(diagnostics)) break;
        if (!has_row) return;
        const expected_text = try expected.getColumnText(0) orelse "";
        const actual_text = try actual.getColumnText(0) orelse "";
        if (!mem.eql(u8, expected_text, actual_text)) break;
    }
    return result.failWith(diagnostics, .corrupt, "the encrypted copy differs from the database");
}

fn deleteFileIfPresent(dir: std.Io.Dir, io: std.Io, path: []const u8) std.Io.Dir.DeleteFileError!void {
    dir.deleteFile(io, path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => |e| return e,
    };
}

/// Makes a rename in the directory of `path` survive a power failure.
fn syncDirectoryOf(dir: std.Io.Dir, io: std.Io, path: []const u8) (std.Io.File.OpenError || std.Io.File.SyncError)!void {
    // Windows has no way to sync a directory.
    if (builtin.os.tag == .windows) return;
    const parent = try dir.openFile(io, std.Io.Dir.path.dirname(path) orelse ".", .{});
    defer parent.close(io);
    try parent.sync(io);
}

const testing = std.testing;

test {
    _ = vfs;
    _ = @import("encryption/Cipher.zig");
}

/// A database in a temporary directory, and what its files hold.
const TestFiles = struct {
    tmp: testing.TmpDir,
    buffer: [128]u8 = undefined,

    fn init() TestFiles {
        return .{ .tmp = testing.tmpDir(.{ .iterate = true }) };
    }

    fn cleanup(files: *TestFiles) void {
        files.tmp.cleanup();
    }

    fn path(files: *TestFiles) [:0]const u8 {
        return mem.printSentinel(&files.buffer, ".zig-cache/tmp/{s}/test.db", .{&files.tmp.sub_path}, 0) catch unreachable;
    }

    /// Whether any file of the directory holds `text`.
    fn contain(files: *TestFiles, text: []const u8) !bool {
        var entries = files.tmp.dir.iterate();
        while (try entries.next(testing.io)) |entry| {
            const bytes = try files.tmp.dir.readFileAlloc(testing.io, entry.name, testing.allocator, .unlimited);
            defer testing.allocator.free(bytes);
            if (mem.find(u8, bytes, text) != null) return true;
        }
        return false;
    }

    /// The caller owns the bytes.
    fn read(files: *TestFiles, name: []const u8) ![]u8 {
        return files.tmp.dir.readFileAlloc(testing.io, name, testing.allocator, .unlimited);
    }

    /// Writes the files of a database that was in use when a crash came.
    fn write(files: *TestFiles, database: []const u8, log: ?[]const u8) !void {
        try files.tmp.dir.writeFile(testing.io, .{ .sub_path = "test.db", .data = database });
        if (log) |bytes| try files.tmp.dir.writeFile(testing.io, .{ .sub_path = "test.db-wal", .data = bytes });
    }

    fn count(files: *TestFiles) !usize {
        var n: usize = 0;
        var entries = files.tmp.dir.iterate();
        while (try entries.next(testing.io)) |_| n += 1;
        return n;
    }

    /// Replaces the database by a plain one that `sql` makes. Returns its
    /// path.
    fn makePlain(files: *TestFiles, sql: [:0]const u8) ![:0]const u8 {
        try deleteFileIfPresent(files.tmp.dir, testing.io, "test.db");
        const db: Database = try .open(files.path(), .{}, null);
        defer db.close();
        try db.exec(sql, null);
        return files.path();
    }

    /// Expects `encryptFile` to call `damaged` corrupt and to leave it alone.
    fn expectRefused(files: *TestFiles, damaged: []const u8) !void {
        try files.tmp.dir.writeFile(testing.io, .{ .sub_path = "test.db", .data = damaged });
        try files.expectUntouched(error.Corrupt);
    }

    /// Expects `encryptFile` to fail with `expected` and to leave the files
    /// of the database as they were, with none beside them.
    fn expectUntouched(files: *TestFiles, expected: anyerror) !void {
        const before = try files.hash();
        try testing.expectError(expected, encryptFile(testing.allocator, testing.io, files.path(), &test_key, null));
        try testing.expectEqual(before, try files.hash());
    }

    /// A number that stands for the names and the bytes of all files.
    fn hash(files: *TestFiles) !u64 {
        var sum: u64 = 0;
        var entries = files.tmp.dir.iterate();
        while (try entries.next(testing.io)) |entry| {
            const bytes = try files.read(entry.name);
            defer testing.allocator.free(bytes);
            // The directory lists its files in any order.
            sum +%= std.hash.Wyhash.hash(std.hash.Wyhash.hash(0, entry.name), bytes);
        }
        return sum;
    }

    fn hasFile(files: *TestFiles, name: []const u8) !bool {
        _ = files.tmp.dir.statFile(testing.io, name, .{}) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => |e| return e,
        };
        return true;
    }
};

const test_key: [32]u8 = "0123456789abcdef0123456789abcdef".*;

fn testScalar(db: Database, sql: []const u8) !i64 {
    const statement = try db.prepare(sql, .{}, null);
    defer statement.finalize();
    try testing.expect(try statement.step(null));
    return statement.getColumnInt(0);
}

test open {
    var files: TestFiles = .init();
    defer files.cleanup();
    for ([_][:0]const u8{ "DELETE", "TRUNCATE", "PERSIST", "WAL" }) |mode| {
        try deleteFileIfPresent(files.tmp.dir, testing.io, "test.db");
        {
            const db = try open(testing.io, files.path(), &test_key, .{}, null);
            defer db.close();
            var pragma: [64]u8 = undefined;
            try db.exec(try mem.printSentinel(&pragma, "PRAGMA journal_mode = {s}", .{mode}, 0), null);
            try db.exec(
                \\CREATE TABLE secretname (id INTEGER PRIMARY KEY, body TEXT);
                \\INSERT INTO secretname (body) VALUES ('xylophone');
                \\INSERT INTO secretname (body) VALUES (hex(zeroblob(20000)));
            , null);
            try testing.expect(!try files.contain("xylophone"));
            try testing.expect(!try files.contain("secretname"));
            try testing.expect(!try files.contain("SQLite format 3"));
        }
        const db = try open(testing.io, files.path(), &test_key, .{}, null);
        defer db.close();
        try testing.expectEqual(1, try testScalar(db, "SELECT count(*) FROM secretname WHERE body = 'xylophone'"));
        try testing.expectEqual(40000, try testScalar(db, "SELECT length(body) FROM secretname WHERE id = 2"));
    }
}

test "open tells a wrong key and a plain database apart" {
    var files: TestFiles = .init();
    defer files.cleanup();
    {
        const db = try open(testing.io, files.path(), &test_key, .{}, null);
        defer db.close();
        try db.exec("CREATE TABLE note (body TEXT); INSERT INTO note VALUES ('kept')", null);
    }
    const before = try files.read("test.db");
    defer testing.allocator.free(before);

    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit();
    var wrong_key = test_key;
    wrong_key[31] ^= 1;
    try testing.expectError(error.WrongKey, open(testing.io, files.path(), &wrong_key, .{}, &diagnostics));
    try testing.expectEqualStrings("the database is encrypted with another key", diagnostics.message);
    try testing.expectError(error.Misuse, open(testing.io, files.path(), "", .{}, &diagnostics));
    try testing.expectError(error.Misuse, open(testing.io, "", &test_key, .{}, &diagnostics));
    // These would open a database that is not encrypted.
    var uri: [160]u8 = undefined;
    const with_uri: Database.OpenOptions = .{ .flags = .{ .uri = true } };
    for ([_][]const u8{ "?vfs=unix", "?mode=memory", "?vfs=memdb" }) |query| {
        const name = try mem.printSentinel(&uri, "file:{s}{s}", .{ files.path(), query }, 0);
        // The VFS "unix" is there on POSIX systems only.
        const err = if (builtin.os.tag == .windows and mem.eql(u8, query, "?vfs=unix")) error.SqlLogic else error.Misuse;
        try testing.expectError(err, open(testing.io, name, &test_key, with_uri, &diagnostics));
    }
    try testing.expectError(error.Misuse, open(testing.io, ":memory:", &test_key, .{}, &diagnostics));
    {
        const name = try mem.printSentinel(&uri, "file:{s}?mode=ro", .{files.path()}, 0);
        const db = try open(testing.io, name, &test_key, with_uri, null);
        defer db.close();
        try testing.expectEqual(1, try testScalar(db, "SELECT count(*) FROM note"));
        try testing.expectError(error.ReadOnly, db.exec("DELETE FROM note", null));
    }
    {
        // Without a key nothing reads and nothing writes.
        const db: Database = try .open(files.path(), .{}, null);
        defer db.close();
        try testing.expect(try isEncrypted(db));
        try testing.expectError(error.NotADatabase, db.exec("SELECT * FROM note", null));
        try testing.expectError(error.NotADatabase, db.exec("PRAGMA journal_mode = WAL", null));
        try testing.expectError(error.NotADatabase, db.exec("CREATE TABLE other (body TEXT)", null));
        try testing.expectError(error.NotADatabase, db.exec("VACUUM", null));
    }
    const after = try files.read("test.db");
    defer testing.allocator.free(after);
    try testing.expectEqualSlices(u8, before, after);

    _ = try files.makePlain("CREATE TABLE note (body TEXT)");
    try testing.expectError(error.NotEncrypted, open(testing.io, files.path(), &test_key, .{}, &diagnostics));
    try testing.expectEqualStrings("the database is not encrypted", diagnostics.message);
    try files.tmp.dir.writeFile(testing.io, .{ .sub_path = "test.db", .data = "neither of the two, but a text" });
    try testing.expectError(error.NotADatabase, open(testing.io, files.path(), &test_key, .{}, null));
}

test isEncrypted {
    const memory: Database = try .open(":memory:", .{}, null);
    defer memory.close();
    try testing.expect(!try isEncrypted(memory));

    var files: TestFiles = .init();
    defer files.cleanup();
    const plain: Database = try .open(files.path(), .{}, null);
    defer plain.close();
    try testing.expect(!try isEncrypted(plain));
    try plain.exec("CREATE TABLE note (body TEXT)", null);
    try testing.expect(!try isEncrypted(plain));
}

test "an encrypted connection writes nothing that is plain" {
    var files: TestFiles = .init();
    defer files.cleanup();
    const db = try open(testing.io, files.path(), &test_key, .{}, null);
    defer db.close();
    try db.exec("CREATE TABLE note (body TEXT); INSERT INTO note VALUES ('kept')", null);

    try testing.expectError(error.CannotOpen, db.exec("ATTACH '.zig-cache/tmp/other.db' AS other", null));
    try testing.expectError(error.CannotOpen, db.exec("VACUUM INTO '.zig-cache/tmp/other.db'", null));
    try testing.expectError(error.SqlLogic, db.exec("PRAGMA journal_mode = MEMORY", null));
    try testing.expectError(error.SqlLogic, db.exec("PRAGMA main.journal_mode = off", null));
    try db.exec("ATTACH ':memory:' AS other; CREATE TABLE other.note AS SELECT * FROM note; DETACH other", null);

    // A page of another size would have no room that is left to the cipher.
    try testing.expect(if (db.exec("PRAGMA page_size = 1024; VACUUM", null)) |_| false else |_| true);
    try testing.expectEqual(4096, try testScalar(db, "PRAGMA page_size"));
    try testing.expectEqual(1, try testScalar(db, "SELECT count(*) FROM note WHERE body = 'kept'"));
    try db.exec("PRAGMA page_size = 4096; VACUUM", null);
    try testing.expectEqual(1, try testScalar(db, "SELECT count(*) FROM note WHERE body = 'kept'"));

    // A sort and a transaction that do not fit in the cache.
    try db.exec(
        \\PRAGMA cache_size = 5;
        \\BEGIN;
        \\WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 3000)
        \\INSERT INTO note SELECT 'xylophone' || hex(randomblob(200)) FROM n;
        \\SAVEPOINT part;
        \\UPDATE note SET body = body || 'x';
        \\CREATE INDEX note_body ON note (body);
        \\ROLLBACK TO part;
        \\CREATE TABLE sorted AS SELECT body FROM note ORDER BY body DESC;
    , null);
    try testing.expect(!try files.contain("xylophone"));
    try db.exec("COMMIT; PRAGMA journal_mode = WAL; UPDATE note SET body = body || 'x'", null);
    try testing.expect(!try files.contain("xylophone"));
    try testing.expectEqual(3001, try testScalar(db, "SELECT count(*) FROM sorted"));
}

fn testCount(io: std.Io, path: [:0]const u8, transactions: usize) !void {
    const db = try open(io, path, &test_key, .{}, null);
    defer db.close();
    db.setBusyTimeout(.fromSeconds(20));
    for (0..transactions) |_| {
        try db.exec("BEGIN IMMEDIATE; UPDATE counter SET n = n + 1; UPDATE pad SET body = randomblob(3000); COMMIT", null);
        // Both rows are of one transaction, whoever made it.
        try testing.expectEqual(0, try testScalar(db, "SELECT max(n) - min(n) FROM counter"));
    }
}

fn testCheckpoints(db: Database, n: usize) !void {
    for (0..n) |_| db.exec("PRAGMA wal_checkpoint(PASSIVE)", null) catch |err| switch (err) {
        error.Busy, error.Locked => {},
        else => return err,
    };
}

test "threads share an encrypted database" {
    var files: TestFiles = .init();
    defer files.cleanup();
    for ([_][:0]const u8{ "DELETE", "WAL" }) |mode| {
        const db = try open(testing.io, files.path(), &test_key, .{}, null);
        defer db.close();
        var pragma: [64]u8 = undefined;
        try db.exec(try mem.printSentinel(&pragma, "PRAGMA journal_mode = {s}", .{mode}, 0), null);
        try db.exec(
            \\DROP TABLE IF EXISTS counter;
            \\DROP TABLE IF EXISTS pad;
            \\CREATE TABLE counter (id INTEGER PRIMARY KEY, n INTEGER);
            \\CREATE TABLE pad (id INTEGER PRIMARY KEY, body BLOB);
            \\INSERT INTO counter VALUES (1, 0), (100, 0);
            \\INSERT INTO pad VALUES (1, NULL), (2, NULL), (3, NULL);
        , null);
        var threads: [4]std.Thread = undefined;
        var failures: [threads.len]?anyerror = @splat(null);
        for (&threads, &failures) |*thread, *failure| thread.* = try .spawn(.{}, struct {
            fn run(path: [:0]const u8, out: *?anyerror) void {
                testCount(testing.io, path, 40) catch |err| {
                    out.* = err;
                };
            }
        }.run, .{ files.path(), failure });
        // The checkpoints of this connection run beside the writers.
        const checkpoints = testCheckpoints(db, 40);
        for (threads) |thread| thread.join();
        try checkpoints;
        for (failures) |failure| if (failure) |err| return err;
        try testing.expectEqual(4 * 40, try testScalar(db, "SELECT n FROM counter WHERE id = 100"));
        try testing.expectEqual(1, try testScalar(db, "SELECT count(*) FROM pragma_integrity_check WHERE integrity_check = 'ok'"));
    }
}

test encryptFile {
    var files: TestFiles = .init();
    defer files.cleanup();
    for ([_][:0]const u8{ "DELETE", "WAL" }) |mode| {
        {
            const db: Database = try .open(try files.makePlain(""), .{}, null);
            defer db.close();
            var sql: [64]u8 = undefined;
            try db.exec(try mem.printSentinel(&sql, "PRAGMA journal_mode = {s}", .{mode}, 0), null);
            try db.exec(
                \\PRAGMA user_version = 7;
                \\PRAGMA application_id = 99;
                \\CREATE TABLE "the ""secretname""" (id INTEGER PRIMARY KEY, body TEXT);
                \\CREATE INDEX body_index ON "the ""secretname""" (body);
                \\CREATE TABLE empty (a, b, PRIMARY KEY (a, b)) WITHOUT ROWID;
                \\CREATE VIEW all_bodies AS SELECT body FROM "the ""secretname""";
                \\INSERT INTO "the ""secretname""" VALUES (5, 'xylophone'), (900, hex(zeroblob(20000)));
            , null);
        }
        // The search finds the words in a database that is plain.
        try testing.expect(try files.contain("xylophone"));
        try testing.expect(try files.contain("secretname"));
        // What an earlier call left.
        try files.tmp.dir.writeFile(testing.io, .{ .sub_path = "test.db-encrypting", .data = "a part of a copy" });
        try files.tmp.dir.writeFile(testing.io, .{ .sub_path = "test.db-encrypting-journal", .data = "and its journal" });

        try encryptFile(testing.allocator, testing.io, files.path(), &test_key, null);
        try testing.expect(!try files.contain("xylophone"));
        try testing.expect(!try files.contain("secretname"));
        try testing.expectEqual(1, try files.count());
        const stat = try files.tmp.dir.statFile(testing.io, "test.db", .{});
        if (std.Io.File.Permissions.has_executable_bit) try testing.expectEqual(0o600, stat.permissions.toMode() & 0o777);

        const db = try open(testing.io, files.path(), &test_key, .{}, null);
        defer db.close();
        try testing.expectEqual(7, try testScalar(db, "PRAGMA user_version"));
        try testing.expectEqual(99, try testScalar(db, "PRAGMA application_id"));
        try testing.expectEqual(5, try testScalar(db, "SELECT id FROM \"the \"\"secretname\"\"\" WHERE body = 'xylophone'"));
        try testing.expectEqual(40000, try testScalar(db, "SELECT max(length(body)) FROM all_bodies"));
        try testing.expectEqual(4, try testScalar(db, "SELECT count(*) FROM sqlite_schema"));

        // The second call finds nothing to do.
        const before = try files.read("test.db");
        defer testing.allocator.free(before);
        try encryptFile(testing.allocator, testing.io, files.path(), &test_key, null);
        const after = try files.read("test.db");
        defer testing.allocator.free(after);
        try testing.expectEqualSlices(u8, before, after);
    }
}

test openPlain {
    const gpa = testing.allocator;
    var files: TestFiles = .init();
    defer files.cleanup();
    _ = try files.makePlain("PRAGMA journal_mode = WAL; CREATE TABLE note (body TEXT); INSERT INTO note VALUES ('kept')");
    const before = try files.hash();
    {
        const db = (try openPlain(gpa, files.path(), null)).?;
        defer db.close();
        try testing.expectEqual(1, try testScalar(db, "SELECT count(*) FROM note WHERE body = 'kept'"));
        const other: Database = try .open(files.path(), .{}, null);
        defer other.close();
        try testing.expectError(error.Busy, other.exec("SELECT * FROM note", null));
    }
    try testing.expectEqual(before, try files.hash());

    try encryptFile(gpa, testing.io, files.path(), &test_key, null);
    try testing.expectEqual(null, try openPlain(gpa, files.path(), null));
}

test "encryptFile takes a database whose index is damaged" {
    var files: TestFiles = .init();
    defer files.cleanup();
    for ([_]struct { create: []const u8, second: u8 }{
        .{ .create = "CREATE INDEX i ON note (a)", .second = 2 },
        // An index that cannot be made again.
        .{ .create = "CREATE UNIQUE INDEX i ON note (a)", .second = 1 },
    }) |case| {
        var sql: [600]u8 = undefined;
        // SQLite does not see the index while the second row goes in.
        const path = try files.makePlain(try mem.printSentinel(&sql,
            \\CREATE TABLE note (id INTEGER PRIMARY KEY, a INTEGER, body TEXT);
            \\{s};
            \\INSERT INTO note VALUES (1, 1, 'first');
            \\CREATE TABLE kept AS SELECT * FROM sqlite_schema WHERE name = 'i';
            \\PRAGMA writable_schema = ON;
            \\DELETE FROM sqlite_schema WHERE name = 'i';
            \\PRAGMA writable_schema = RESET;
            \\INSERT INTO note VALUES (2, {d}, 'second');
            \\PRAGMA writable_schema = ON;
            \\INSERT INTO sqlite_schema SELECT * FROM kept;
            \\DROP TABLE kept;
        , .{ case.create, case.second }, 0));
        const is_unique = case.second == 1;
        {
            const db: Database = try .open(path, .{}, null);
            defer db.close();
            try testing.expect(!try isWhole(db, null));
        }
        try encryptFile(testing.allocator, testing.io, path, &test_key, null);
        const db = try open(testing.io, path, &test_key, .{}, null);
        defer db.close();
        try testing.expectEqual(!is_unique, try isWhole(db, null));
        try testing.expectEqual(2, try testScalar(db, "SELECT count(*) FROM note NOT INDEXED"));
        try testing.expectEqual(1, try testScalar(db, "SELECT count(*) FROM note WHERE id = 2 AND body = 'second'"));
    }
}

test "encryptFile refuses a database that lost rows" {
    var files: TestFiles = .init();
    defer files.cleanup();
    // A write that did not reach the disk leaves one page as it was before.
    for ([_]struct { create: [:0]const u8, first: [:0]const u8, second: [:0]const u8, page_type: u8 }{
        // A leaf of the table, so an index knows rows that the table lacks.
        .{
            .create = "CREATE TABLE note (id INTEGER PRIMARY KEY, a TEXT, body TEXT); CREATE INDEX i ON note (a)",
            .first =
            \\WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 400)
            \\INSERT INTO note SELECT i, 'name ' || i, hex(zeroblob(100)) FROM n
            ,
            .second =
            \\WITH RECURSIVE n(i) AS (SELECT 401 UNION ALL SELECT i + 1 FROM n WHERE i < 410)
            \\INSERT INTO note SELECT i, 'name ' || i, hex(zeroblob(100)) FROM n
            ,
            .page_type = 13,
        },
        // The root of the table, so nothing leads to the newest leaves.
        .{
            .create = "CREATE TABLE note (a TEXT, id INTEGER, body TEXT, PRIMARY KEY (a, id)) WITHOUT ROWID",
            .first =
            \\WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 600)
            \\INSERT INTO note SELECT 'a', i, hex(zeroblob(150)) FROM n
            ,
            .second =
            \\WITH RECURSIVE n(i) AS (SELECT 601 UNION ALL SELECT i + 1 FROM n WHERE i < 700)
            \\INSERT INTO note SELECT 'a', i, hex(zeroblob(150)) FROM n
            ,
            .page_type = 2,
        },
    }) |case| {
        const path = try files.makePlain(case.create);
        {
            const db: Database = try .open(path, .{}, null);
            defer db.close();
            try db.exec(case.first, null);
        }
        const old = try files.read("test.db");
        defer testing.allocator.free(old);
        {
            const db: Database = try .open(path, .{}, null);
            defer db.close();
            try db.exec(case.second, null);
        }
        const damaged = try files.read("test.db");
        defer testing.allocator.free(damaged);
        // The first page holds the header of the file, not only a node.
        var offset: usize = 4096;
        while (damaged[offset] != case.page_type or
            mem.eql(u8, damaged[offset..][0..4096], old[offset..][0..4096])) offset += 4096;
        @memcpy(damaged[offset..][0..4096], old[offset..][0..4096]);
        try files.expectRefused(damaged);
    }

    // What happens to the table while SQLite does not see its index.
    for ([_]struct { create: []const u8, change: []const u8 }{
        // One entry too few, and one of a row that is not there.
        .{ .create = "CREATE INDEX i ON note (a)", .change = "UPDATE note SET a = 5 WHERE id = 2" },
        .{ .create = "CREATE INDEX i ON note (a)", .change = "DELETE FROM note WHERE id = 2" },
        // No statement counts the entries of a partial index.
        .{ .create = "CREATE INDEX i ON note (a) WHERE a > 0", .change = "INSERT INTO note VALUES (3, 3, 3)" },
        // SQLite stops before it comes to row 500.
        .{
            .create = "CREATE INDEX i ON note (a); INSERT INTO note VALUES (500, 500, 1)",
            .change =
            \\WITH RECURSIVE n(i) AS (SELECT 3 UNION ALL SELECT i + 1 FROM n WHERE i < 101)
            \\INSERT INTO note SELECT i, i, i FROM n;
            \\UPDATE note SET a = 501 WHERE id = 500;
            ,
        },
        // The index is whole, and the table is not.
        .{
            .create = "CREATE INDEX i ON note (a)",
            .change = "PRAGMA ignore_check_constraints = ON; UPDATE note SET b = -1 WHERE id = 2",
        },
    }) |case| {
        var sql: [800]u8 = undefined;
        _ = try files.makePlain(try mem.printSentinel(&sql,
            \\CREATE TABLE note (id INTEGER PRIMARY KEY, a INTEGER, b INTEGER CHECK (b > 0));
            \\{s};
            \\INSERT INTO note VALUES (1, 1, 1), (2, 2, 2);
            \\CREATE TABLE kept AS SELECT * FROM sqlite_schema WHERE name = 'i';
            \\PRAGMA writable_schema = ON;
            \\DELETE FROM sqlite_schema WHERE name = 'i';
            \\PRAGMA writable_schema = RESET;
            \\{s};
            \\PRAGMA writable_schema = ON;
            \\INSERT INTO sqlite_schema SELECT * FROM kept;
            \\DROP TABLE kept;
        , .{ case.create, case.change }, 0));
        const damaged = try files.read("test.db");
        defer testing.allocator.free(damaged);
        try files.expectRefused(damaged);
    }
}

test "encryptFile takes in a transaction that a crash cut off" {
    const gpa = testing.allocator;
    for ([_][:0]const u8{ "DELETE", "WAL" }) |mode| {
        var files: TestFiles = .init();
        defer files.cleanup();
        // Copies of the files of a connection that is still open are what a
        // crash leaves.
        var database: []u8 = &.{};
        defer gpa.free(database);
        var log: []u8 = &.{};
        defer gpa.free(log);
        const is_wal = mem.eql(u8, mode, "WAL");
        const log_name = if (is_wal) "test.db-wal" else "test.db-journal";
        {
            const db: Database = try .open(try files.makePlain(""), .{}, null);
            defer db.close();
            var sql: [64]u8 = undefined;
            try db.exec(try mem.printSentinel(&sql, "PRAGMA journal_mode = {s}", .{mode}, 0), null);
            try db.exec(
                \\CREATE TABLE note (id INTEGER PRIMARY KEY, body TEXT);
                \\WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 200)
                \\INSERT INTO note (body) SELECT hex(zeroblob(400)) FROM n;
                \\PRAGMA cache_size = 5;
                \\BEGIN;
                \\UPDATE note SET body = 'never committed' || body;
            , null);
            database = try files.read("test.db");
            log = try files.read(log_name);
            try testing.expect(log.len > 4096);
            try testing.expect(try files.contain("never committed"));
        }
        try files.tmp.dir.writeFile(testing.io, .{ .sub_path = "test.db", .data = database });
        try files.tmp.dir.writeFile(testing.io, .{ .sub_path = log_name, .data = log });

        try encryptFile(gpa, testing.io, files.path(), &test_key, null);
        try testing.expectEqual(1, try files.count());
        const db = try open(testing.io, files.path(), &test_key, .{}, null);
        defer db.close();
        try testing.expectEqual(200, try testScalar(db, "SELECT count(*) FROM note WHERE body = hex(zeroblob(400))"));
    }
}

test "encryptFile waits for no other connection" {
    var files: TestFiles = .init();
    defer files.cleanup();
    const other: Database = try .open(try files.makePlain("PRAGMA journal_mode = WAL; CREATE TABLE note (body TEXT)"), .{}, null);
    defer other.close();
    try testing.expectEqual(0, try testScalar(other, "SELECT count(*) FROM note"));
    try testing.expectError(error.Busy, encryptFile(testing.allocator, testing.io, files.path(), &test_key, null));
    try testing.expect(!try files.hasFile("test.db-encrypting"));
    try other.exec("INSERT INTO note VALUES ('kept')", null);

    try other.exec("PRAGMA journal_mode = DELETE; BEGIN; SELECT * FROM note", null);
    try testing.expectError(error.Busy, encryptFile(testing.allocator, testing.io, files.path(), &test_key, null));
    try other.exec("COMMIT", null);
    try testing.expectEqual(1, try testScalar(other, "SELECT count(*) FROM note WHERE body = 'kept'"));
    try testing.expect(!try isEncrypted(other));
}

test "encryptFile leaves an idle connection the old file, which it cannot write" {
    // SQLite sees that the file moved, unless the journal is not on disk.
    for ([_][:0]const u8{ "DELETE", "TRUNCATE", "PERSIST", "WAL" }) |mode| {
        var files: TestFiles = .init();
        defer files.cleanup();
        var sql: [200]u8 = undefined;
        const path = try files.makePlain(try mem.printSentinel(
            &sql,
            "PRAGMA journal_mode = {s}; CREATE TABLE note (body TEXT); INSERT INTO note VALUES ('kept')",
            .{mode},
            0,
        ));
        const other: Database = try .open(path, .{}, null);
        defer other.close();
        // In WAL mode a connection is idle only until its first statement.
        if (!mem.eql(u8, mode, "WAL")) {
            try other.exec(try mem.printSentinel(&sql, "PRAGMA journal_mode = {s}", .{mode}, 0), null);
            try testing.expectEqual(1, try testScalar(other, "SELECT count(*) FROM note"));
        }
        encryptFile(testing.allocator, testing.io, files.path(), &test_key, null) catch |err| {
            // Windows does not rename over a file that is open.
            if (builtin.os.tag == .windows) continue;
            return err;
        };
        try testing.expectError(error.ReadOnly, other.exec("INSERT INTO note VALUES ('late')", null));

        const db = try open(testing.io, files.path(), &test_key, .{}, null);
        defer db.close();
        try testing.expectEqual(1, try testScalar(db, "SELECT count(*) FROM note"));
    }
}

/// A disk that has room for `remaining` more writes of SQLite.
const full_disk = struct {
    var remaining: usize = std.math.maxInt(usize);

    /// SQLite writes with one of them, which depends on the system.
    const names = [_][:0]const u8{ "pwrite", "pwrite64" };

    fn start() !void {
        const system = c.sqlite3_vfs_find(null);
        const set_system_call = system.*.xSetSystemCall orelse return error.SkipZigTest;
        for (names) |name| _ = set_system_call(system, name, @ptrCast(&pwrite));
    }

    fn stop() void {
        const system = c.sqlite3_vfs_find(null);
        for (names) |name| _ = system.*.xSetSystemCall.?(system, name, null);
    }

    fn pwrite(file: c_int, bytes: [*]const u8, len: usize, offset: i64) callconv(.c) isize {
        if (remaining == 0) {
            std.c._errno().* = @backingInt(std.c.E.NOSPC);
            return -1;
        }
        remaining -= 1;
        return std.c.pwrite(file, bytes, len, offset);
    }
};

test "encryptFile leaves the files as they were when it fails" {
    const gpa = testing.allocator;
    for ([_]struct { mode: [:0]const u8, has_log: bool = false }{
        .{ .mode = "DELETE" },
        .{ .mode = "WAL" },
        // The log of a crash holds what the file does not.
        .{ .mode = "WAL", .has_log = true },
    }) |case| {
        var files: TestFiles = .init();
        defer files.cleanup();
        // Copies of the files of a connection that is still open are what a
        // crash leaves.
        var database: []u8 = &.{};
        defer gpa.free(database);
        var log: ?[]u8 = null;
        defer if (log) |bytes| gpa.free(bytes);
        {
            const db: Database = try .open(try files.makePlain(""), .{}, null);
            defer db.close();
            var sql: [200]u8 = undefined;
            try db.exec(try mem.printSentinel(
                &sql,
                "PRAGMA journal_mode = {s}; CREATE TABLE note (body TEXT); INSERT INTO note VALUES (hex(zeroblob(9000)))",
                .{case.mode},
                0,
            ), null);
            _ = try db.checkpointWal(null, .truncate, null);
            if (case.has_log) {
                try db.exec("INSERT INTO note VALUES ('in the log')", null);
                log = try files.read("test.db-wal");
            }
            database = try files.read("test.db");
        }

        // Page 3 belongs to the long text, and starts with the number of the
        // page after it.
        const damaged = try gpa.dupe(u8, database);
        defer gpa.free(damaged);
        @memset(damaged[2 * 4096 ..][0..4], 0xff);
        try files.write(damaged, log);
        try files.expectUntouched(error.Corrupt);

        try files.write(database, log);
        const before = try files.hash();
        try full_disk.start();
        defer full_disk.stop();
        var failures: usize = 0;
        var late_failures: usize = 0;
        for (0..1000) |n| {
            full_disk.remaining = n;
            const err = if (encryptFile(gpa, testing.io, files.path(), &test_key, null)) |_| break else |err| err;
            full_disk.remaining = std.math.maxInt(usize);
            try testing.expectEqual(error.NoSpaceLeft, err);
            failures += 1;
            if (late_failures == 0 and try files.hash() == before) continue;
            // The copy was whole on the disk, so the log moved into the file.
            late_failures += 1;
            try testing.expect(!try files.hasFile("test.db-encrypting"));
            {
                const db: Database = try .open(files.path(), .{ .flags = .{ .create = false } }, null);
                defer db.close();
                try testing.expect(try isWhole(db, null));
                try testing.expectEqual(@as(i64, if (case.has_log) 2 else 1), try testScalar(db, "SELECT count(*) FROM note"));
            }
            try files.write(database, log);
        } else return error.TestUnexpectedResult;
        try testing.expect(failures - late_failures > 8);
        try testing.expect(late_failures < 8);
        if (!mem.eql(u8, case.mode, "WAL")) try testing.expectEqual(0, late_failures);
        try testing.expectEqual(1, try files.count());
    }
}

test "encryptFile leaves a file that it may not write" {
    if (!std.Io.File.Permissions.has_executable_bit) return error.SkipZigTest;
    const io = testing.io;
    for ([_][:0]const u8{ "DELETE", "WAL" }) |mode| {
        var files: TestFiles = .init();
        defer files.cleanup();
        var sql: [100]u8 = undefined;
        _ = try files.makePlain(try mem.printSentinel(&sql, "PRAGMA journal_mode = {s}; CREATE TABLE note (body TEXT)", .{mode}, 0));

        try files.tmp.dir.setFilePermissions(io, "test.db", .fromMode(0o400), .{});
        // Nothing stops the superuser.
        if (files.tmp.dir.openFile(io, "test.db", .{ .mode = .read_write })) |file| {
            file.close(io);
            return error.SkipZigTest;
        } else |_| {}
        try files.expectUntouched(error.ReadOnly);

        try files.tmp.dir.setFilePermissions(io, "test.db", .fromMode(0o600), .{});
        try files.tmp.dir.setPermissions(io, .fromMode(0o500));
        defer files.tmp.dir.setPermissions(io, .fromMode(0o700)) catch {};
        // SQLite makes a log, and otherwise the copy is the first new file.
        try files.expectUntouched(if (mem.eql(u8, mode, "WAL")) error.ReadOnly else error.AccessDenied);
    }
}

test "encryptFile follows a link and takes any name" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var files: TestFiles = .init();
    defer files.cleanup();
    _ = try files.makePlain("CREATE TABLE note (body TEXT); INSERT INTO note VALUES ('kept')");
    const name = "a ?mode=memory&#%41 ü.db";
    try files.tmp.dir.rename("test.db", files.tmp.dir, name, testing.io);
    try files.tmp.dir.symLink(testing.io, name, "test.db", .{});

    try encryptFile(testing.allocator, testing.io, files.path(), &test_key, null);
    try testing.expectEqual(2, try files.count());
    var target: [64]u8 = undefined;
    try testing.expectEqualStrings(name, target[0..try files.tmp.dir.readLink(testing.io, "test.db", &target)]);
    const db = try open(testing.io, files.path(), &test_key, .{}, null);
    defer db.close();
    try testing.expectEqual(1, try testScalar(db, "SELECT count(*) FROM note WHERE body = 'kept'"));
}

test "encryptFile refuses what it cannot encrypt" {
    var files: TestFiles = .init();
    defer files.cleanup();
    try testing.expectError(error.CannotOpen, encryptFile(testing.allocator, testing.io, files.path(), &test_key, null));
    try files.tmp.dir.writeFile(testing.io, .{ .sub_path = "test.db", .data = &@as([5000]u8, @splat('x')) });
    try testing.expectError(error.NotADatabase, encryptFile(testing.allocator, testing.io, files.path(), &test_key, null));
    _ = try files.makePlain("CREATE TABLE note (body TEXT)");
    try testing.expectError(error.Misuse, encryptFile(testing.allocator, testing.io, files.path(), "", null));
    try testing.expectEqual(1, try files.count());

    // The first byte of page 2 tells what kind of page it is.
    const damaged = try files.read("test.db");
    defer testing.allocator.free(damaged);
    damaged[4096] = 0xff;
    try files.expectRefused(damaged);
}
