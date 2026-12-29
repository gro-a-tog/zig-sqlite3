// SPDX-License-Identifier: MIT

//! The VFS under an encrypted connection. It stands on another VFS and
//! seals what SQLite writes to the database, to its write-ahead log and to
//! its rollback journal. docs/encryption.md describes the three files.

const std = @import("std");
const c = @import("c");
const Cipher = @import("Cipher.zig");
const mem = std.mem;
const HkdfSha256 = std.crypto.kdf.hkdf.HkdfSha256;

/// The bytes at the end of each page that SQLite leaves to the VFS.
pub const reserved_bytes = Cipher.overhead;

/// What the VFS needs to open the main file of a connection, and what it
/// found there.
pub const Request = struct {
    key: []const u8,
    seed: [std.Random.DefaultCsprng.secret_seed_length]u8,
    failure: ?Failure = null,

    pub const Failure = enum {
        /// The file is encrypted with another key.
        wrong_key,
        /// The file is a database that is not encrypted.
        not_encrypted,
    };
};

/// The request of the call into SQLite that this thread is making. SQLite
/// has no other way to hand a secret to `open`. A main file that is opened
/// without one is refused.
pub threadlocal var pending: ?*Request = null;

const name_prefix = "encrypted-";

/// Returns the name of the encrypting VFS on top of the VFS `base_name`, or
/// of the default one. The first call for a base registers it.
pub fn find(base_name: ?[:0]const u8) error{ OutOfMemory, CannotOpen }![:0]const u8 {
    const base: *c.sqlite3_vfs = c.sqlite3_vfs_find(if (base_name) |name| name.ptr else null) orelse
        return error.CannotOpen;

    const mutex = c.sqlite3_mutex_alloc(c.SQLITE_MUTEX_STATIC_APP1);
    c.sqlite3_mutex_enter(mutex);
    defer c.sqlite3_mutex_leave(mutex);

    const name = mem.span(@as([*:0]u8, c.sqlite3_mprintf(name_prefix ++ "%s", base.zName) orelse
        return error.OutOfMemory));
    if (@as(?*c.sqlite3_vfs, c.sqlite3_vfs_find(name.ptr))) |registered| {
        c.sqlite3_free(name.ptr);
        return mem.span(registered.zName);
    }
    errdefer c.sqlite3_free(name.ptr);
    const vfs = try create(c.sqlite3_vfs);
    errdefer c.sqlite3_free(vfs);
    vfs.* = .{
        .iVersion = 2,
        .szOsFile = @as(c_int, @sizeOf(File)) + base.szOsFile,
        .mxPathname = base.mxPathname,
        .pNext = null,
        .zName = name.ptr,
        .pAppData = base,
        .xOpen = open,
        .xDelete = forward.delete,
        .xAccess = forward.access,
        .xFullPathname = forward.fullPathname,
        // The build leaves out what loads a shared library.
        .xDlOpen = null,
        .xDlError = null,
        .xDlSym = null,
        .xDlClose = null,
        .xRandomness = forward.randomness,
        .xSleep = forward.sleep,
        .xCurrentTime = forward.currentTime,
        .xGetLastError = forward.getLastError,
        .xCurrentTimeInt64 = forward.currentTimeInt64,
        // Version 3 of the VFS replaces system calls, for tests of SQLite.
        .xSetSystemCall = null,
        .xGetSystemCall = null,
        .xNextSystemCall = null,
    };
    if (c.sqlite3_vfs_register(vfs, 0) != c.SQLITE_OK) return error.OutOfMemory;
    return name;
}

/// The VFS that `vfs` stands on.
fn baseOf(vfs: [*c]c.sqlite3_vfs) *c.sqlite3_vfs {
    return @ptrCast(@alignCast(vfs.*.pAppData.?));
}

/// The methods of the VFS that concern no open file.
const forward = struct {
    fn delete(vfs: [*c]c.sqlite3_vfs, name: [*c]const u8, sync_dir: c_int) callconv(.c) c_int {
        const base = baseOf(vfs);
        return base.xDelete.?(base, name, sync_dir);
    }

    fn access(vfs: [*c]c.sqlite3_vfs, name: [*c]const u8, flags: c_int, out: [*c]c_int) callconv(.c) c_int {
        const base = baseOf(vfs);
        return base.xAccess.?(base, name, flags, out);
    }

    fn fullPathname(vfs: [*c]c.sqlite3_vfs, name: [*c]const u8, len: c_int, out: [*c]u8) callconv(.c) c_int {
        const base = baseOf(vfs);
        return base.xFullPathname.?(base, name, len, out);
    }

    fn randomness(vfs: [*c]c.sqlite3_vfs, len: c_int, out: [*c]u8) callconv(.c) c_int {
        const base = baseOf(vfs);
        return base.xRandomness.?(base, len, out);
    }

    fn sleep(vfs: [*c]c.sqlite3_vfs, microseconds: c_int) callconv(.c) c_int {
        const base = baseOf(vfs);
        return base.xSleep.?(base, microseconds);
    }

    fn currentTime(vfs: [*c]c.sqlite3_vfs, out: [*c]f64) callconv(.c) c_int {
        const base = baseOf(vfs);
        return base.xCurrentTime.?(base, out);
    }

    fn getLastError(vfs: [*c]c.sqlite3_vfs, len: c_int, out: [*c]u8) callconv(.c) c_int {
        const base = baseOf(vfs);
        if (base.xGetLastError == null) return 0;
        return base.xGetLastError.?(base, len, out);
    }

    fn currentTimeInt64(vfs: [*c]c.sqlite3_vfs, out: [*c]c.sqlite3_int64) callconv(.c) c_int {
        const base = baseOf(vfs);
        if (base.iVersion >= 2) if (base.xCurrentTimeInt64) |currentTimeInt64Fn| return currentTimeInt64Fn(base, out);
        var days: f64 = undefined;
        const code = base.xCurrentTime.?(base, &days);
        out.* = @intFromFloat(days * std.time.ms_per_day);
        return code;
    }
};

/// `sqlite3_vfs.xOpen`. A file that is neither a database, nor its log, nor
/// its journal is temporary, and stays in memory instead.
fn open(
    vfs: [*c]c.sqlite3_vfs,
    name: c.sqlite3_filename,
    file: [*c]c.sqlite3_file,
    flags: c_int,
    out_flags: [*c]c_int,
) callconv(.c) c_int {
    // SQLite closes a file whose methods are set, even after a failure.
    file.*.pMethods = null;
    const kinds = c.SQLITE_OPEN_MAIN_DB | c.SQLITE_OPEN_TEMP_DB | c.SQLITE_OPEN_TRANSIENT_DB |
        c.SQLITE_OPEN_MAIN_JOURNAL | c.SQLITE_OPEN_TEMP_JOURNAL | c.SQLITE_OPEN_SUBJOURNAL |
        c.SQLITE_OPEN_SUPER_JOURNAL | c.SQLITE_OPEN_WAL;
    return switch (flags & kinds) {
        c.SQLITE_OPEN_MAIN_DB => openAs(Main, vfs, name, file, flags, out_flags),
        c.SQLITE_OPEN_WAL => openAs(Log, vfs, name, file, flags, out_flags),
        c.SQLITE_OPEN_MAIN_JOURNAL => openAs(Journal, vfs, name, file, flags, out_flags),
        else => refuse("an encrypted connection writes no temporary file and no super-journal"),
    };
}

fn refuse(reason: [*:0]const u8) c_int {
    c.sqlite3_log(c.SQLITE_CANTOPEN, "%s", reason);
    return c.SQLITE_CANTOPEN;
}

fn openAs(
    comptime Contents: type,
    vfs: [*c]c.sqlite3_vfs,
    name: c.sqlite3_filename,
    file: [*c]c.sqlite3_file,
    flags: c_int,
    out_flags: [*c]c_int,
) c_int {
    const base_vfs = baseOf(vfs);
    const wrapper: *File = @ptrCast(@alignCast(file));
    const base: Base = .{ .file = wrapper.basePtr() };
    base.file.pMethods = null;

    const contents = create(Contents) catch return c.SQLITE_NOMEM;
    var code = base_vfs.xOpen.?(base_vfs, name, base.file, flags, out_flags);
    if (code == c.SQLITE_OK) code = contents.init(base, name);
    if (code != c.SQLITE_OK) {
        std.crypto.secureZero(u8, mem.asBytes(contents));
        c.sqlite3_free(contents);
        if (base.file.pMethods != null) _ = base.methods().xClose.?(base.file);
        return code;
    }
    wrapper.contents = contents;
    const has_shared_memory = base.methods().iVersion >= 2 and base.methods().xShmMap != null;
    wrapper.file.pMethods = if (has_shared_memory) &Methods(Contents).shared else &Methods(Contents).exclusive;
    return c.SQLITE_OK;
}

/// Allocates what belongs to SQLite's objects from SQLite's own allocator,
/// since no caller of theirs has another to give.
fn create(comptime T: type) error{OutOfMemory}!*T {
    const memory = c.sqlite3_malloc64(@sizeOf(T)) orelse return error.OutOfMemory;
    return @ptrCast(@alignCast(memory));
}

/// What SQLite allocates for an open file: this, then the file of the base.
const File = extern struct {
    file: c.sqlite3_file,
    contents: *anyopaque,

    fn basePtr(wrapper: *File) *c.sqlite3_file {
        return @ptrCast(@as([*]File, @ptrCast(wrapper)) + 1);
    }

    fn fromC(file: [*c]c.sqlite3_file) *File {
        return @ptrCast(@alignCast(file));
    }
};

/// The file below, in the VFS that the encrypting one stands on.
const Base = struct {
    file: *c.sqlite3_file,

    fn methods(base: Base) *const c.sqlite3_io_methods {
        return base.file.pMethods;
    }

    fn read(base: Base, buffer: []u8, offset: u64) c_int {
        return base.methods().xRead.?(base.file, buffer.ptr, @intCast(buffer.len), @intCast(offset));
    }

    fn write(base: Base, bytes: []const u8, offset: u64) c_int {
        return base.methods().xWrite.?(base.file, bytes.ptr, @intCast(bytes.len), @intCast(offset));
    }

    fn truncate(base: Base, size: u64) c_int {
        return base.methods().xTruncate.?(base.file, @intCast(size));
    }

    fn getSize(base: Base, size: *u64) c_int {
        var n: c.sqlite3_int64 = 0;
        const code = base.methods().xFileSize.?(base.file, &n);
        size.* = @intCast(n);
        return code;
    }
};

/// The methods SQLite calls on an open file with `Contents`.
fn Methods(comptime Contents: type) type {
    return struct {
        /// For a base that lets connections share a write-ahead log.
        const shared = table(true);
        /// For a base without shared memory. SQLite then keeps a log only for
        /// a connection that locks the database for itself.
        const exclusive = table(false);

        fn table(has_shared_memory: bool) c.sqlite3_io_methods {
            return .{
                // Version 3 adds memory maps, which would show SQLite the
                // sealed pages.
                .iVersion = 2,
                .xClose = close,
                .xRead = read,
                .xWrite = write,
                .xTruncate = truncate,
                .xSync = sync,
                .xFileSize = getSize,
                .xLock = lock,
                .xUnlock = unlock,
                .xCheckReservedLock = checkReservedLock,
                .xFileControl = control,
                .xSectorSize = getSectorSize,
                .xDeviceCharacteristics = getDeviceCharacteristics,
                .xShmMap = if (has_shared_memory) mapSharedMemory else null,
                .xShmLock = if (has_shared_memory) lockSharedMemory else null,
                .xShmBarrier = if (has_shared_memory) orderSharedMemory else null,
                .xShmUnmap = if (has_shared_memory) unmapSharedMemory else null,
                .xFetch = null,
                .xUnfetch = null,
            };
        }

        fn contentsOf(file: [*c]c.sqlite3_file) *Contents {
            return @ptrCast(@alignCast(File.fromC(file).contents));
        }

        fn close(file: [*c]c.sqlite3_file) callconv(.c) c_int {
            const contents = contentsOf(file);
            const base = contents.base;
            contents.deinit();
            std.crypto.secureZero(u8, mem.asBytes(contents));
            c.sqlite3_free(contents);
            return base.methods().xClose.?(base.file);
        }

        fn read(file: [*c]c.sqlite3_file, buffer: ?*anyopaque, len: c_int, offset: c.sqlite3_int64) callconv(.c) c_int {
            const bytes: [*]u8 = @ptrCast(buffer.?);
            return contentsOf(file).read(bytes[0..@intCast(len)], @intCast(offset));
        }

        fn write(file: [*c]c.sqlite3_file, buffer: ?*const anyopaque, len: c_int, offset: c.sqlite3_int64) callconv(.c) c_int {
            const bytes: [*]const u8 = @ptrCast(buffer.?);
            return contentsOf(file).write(bytes[0..@intCast(len)], @intCast(offset));
        }

        fn truncate(file: [*c]c.sqlite3_file, size: c.sqlite3_int64) callconv(.c) c_int {
            return contentsOf(file).truncate(@intCast(size));
        }

        fn sync(file: [*c]c.sqlite3_file, flags: c_int) callconv(.c) c_int {
            const contents = contentsOf(file);
            const base = contents.base;
            const code = base.methods().xSync.?(base.file, flags);
            if (Contents == Journal and code == c.SQLITE_OK) contents.has_unsynced_records = false;
            return code;
        }

        fn getSize(file: [*c]c.sqlite3_file, size: [*c]c.sqlite3_int64) callconv(.c) c_int {
            const base = contentsOf(file).base;
            return base.methods().xFileSize.?(base.file, size);
        }

        fn lock(file: [*c]c.sqlite3_file, level: c_int) callconv(.c) c_int {
            const base = contentsOf(file).base;
            return base.methods().xLock.?(base.file, level);
        }

        fn unlock(file: [*c]c.sqlite3_file, level: c_int) callconv(.c) c_int {
            const base = contentsOf(file).base;
            return base.methods().xUnlock.?(base.file, level);
        }

        fn checkReservedLock(file: [*c]c.sqlite3_file, out: [*c]c_int) callconv(.c) c_int {
            const base = contentsOf(file).base;
            return base.methods().xCheckReservedLock.?(base.file, out);
        }

        fn control(file: [*c]c.sqlite3_file, op: c_int, argument: ?*anyopaque) callconv(.c) c_int {
            switch (op) {
                // The base would map a file that SQLite reads through no map.
                c.SQLITE_FCNTL_MMAP_SIZE => return c.SQLITE_NOTFOUND,
                c.SQLITE_FCNTL_PRAGMA => if (refusePragma(@ptrCast(@alignCast(argument.?)))) return c.SQLITE_ERROR,
                else => {},
            }
            const base = contentsOf(file).base;
            const code = base.methods().xFileControl.?(base.file, op, argument);
            if (op == c.SQLITE_FCNTL_VFSNAME and code == c.SQLITE_OK) {
                const name: *[*c]u8 = @ptrCast(@alignCast(argument.?));
                name.* = c.sqlite3_mprintf(name_prefix ++ "%z", name.*);
            }
            return code;
        }

        /// Refuses a rollback journal in memory. `Main.isUnused` needs one
        /// on disk. `arguments` are the message to return, the name of the
        /// pragma and its value.
        fn refusePragma(arguments: *[3][*c]u8) bool {
            if (arguments[2] == null) return false;
            const value = mem.span(arguments[2]);
            if (!std.ascii.eqlIgnoreCase(mem.span(arguments[1]), "journal_mode")) return false;
            if (!std.ascii.eqlIgnoreCase(value, "memory") and !std.ascii.eqlIgnoreCase(value, "off")) return false;
            arguments[0] = c.sqlite3_mprintf("%s", journal_needed);
            return true;
        }

        fn getSectorSize(file: [*c]c.sqlite3_file) callconv(.c) c_int {
            const base = contentsOf(file).base;
            if (base.methods().xSectorSize == null) return default_sector_size;
            return base.methods().xSectorSize.?(base.file);
        }

        fn getDeviceCharacteristics(file: [*c]c.sqlite3_file) callconv(.c) c_int {
            const base = contentsOf(file).base;
            // With POWERSAFE_OVERWRITE a journal's header takes 512 bytes and
            // a frame of the log is written whole. The flags left out speak of
            // SQLite's own writes, which are not the ones the base sees.
            const kept = c.SQLITE_IOCAP_SEQUENTIAL | c.SQLITE_IOCAP_UNDELETABLE_WHEN_OPEN |
                c.SQLITE_IOCAP_IMMUTABLE | c.SQLITE_IOCAP_SUBPAGE_READ;
            return (base.methods().xDeviceCharacteristics.?(base.file) & kept) | c.SQLITE_IOCAP_POWERSAFE_OVERWRITE;
        }

        fn mapSharedMemory(file: [*c]c.sqlite3_file, region: c_int, size: c_int, extend: c_int, out: [*c]?*volatile anyopaque) callconv(.c) c_int {
            const base = contentsOf(file).base;
            return base.methods().xShmMap.?(base.file, region, size, extend, out);
        }

        fn lockSharedMemory(file: [*c]c.sqlite3_file, offset: c_int, n: c_int, flags: c_int) callconv(.c) c_int {
            const contents = contentsOf(file);
            if (Contents == Main) if (contents.log) |log| {
                log.salts = null;
            };
            const base = contents.base;
            return base.methods().xShmLock.?(base.file, offset, n, flags);
        }

        fn orderSharedMemory(file: [*c]c.sqlite3_file) callconv(.c) void {
            const base = contentsOf(file).base;
            base.methods().xShmBarrier.?(base.file);
        }

        fn unmapSharedMemory(file: [*c]c.sqlite3_file, delete: c_int) callconv(.c) c_int {
            const base = contentsOf(file).base;
            return base.methods().xShmUnmap.?(base.file, delete);
        }
    };
}

const journal_needed = "an encrypted database needs its rollback journal on disk";

/// `SQLITE_DEFAULT_SECTOR_SIZE`, for a base that has no `xSectorSize`.
const default_sector_size = 4096;

/// What a sealed block is. The tag of the block covers it, so that a block
/// opens only in its own place.
const Kind = enum(u8) {
    /// A page of the database, at its page number.
    page = 1,
    /// A frame of the write-ahead log, at its offset.
    frame = 2,
    /// A record of the rollback journal, at its offset.
    record = 3,
    /// A header of the rollback journal, at its offset.
    journal_header = 4,
};

/// The bytes a tag covers besides the block: its kind, its place, and what
/// stands beside it in the clear.
fn associate(kind: Kind, place: u64, clear: []const u8) [48]u8 {
    var data: [48]u8 = @splat(0);
    data[0] = @backingInt(kind);
    mem.writeInt(u64, data[8..16], place, .little);
    @memcpy(data[16..][0..clear.len], clear);
    return data;
}

/// A buffer that grows, from SQLite's allocator.
const Buffer = struct {
    bytes: []u8,

    const empty: Buffer = .{ .bytes = &.{} };

    fn deinit(buffer: *Buffer) void {
        std.crypto.secureZero(u8, buffer.bytes);
        if (buffer.bytes.len != 0) c.sqlite3_free(buffer.bytes.ptr);
        buffer.* = undefined;
    }

    /// Returns the first `len` bytes. They are undefined after they grew.
    fn get(buffer: *Buffer, len: usize) error{OutOfMemory}![]u8 {
        if (buffer.bytes.len < len) {
            const memory: [*]u8 = @ptrCast(c.sqlite3_malloc64(len) orelse return error.OutOfMemory);
            buffer.deinit();
            buffer.bytes = memory[0..len];
        }
        return buffer.bytes[0..len];
    }
};

/// The first bytes of a database that is not encrypted.
const plain_magic: [16]u8 = "SQLite format 3\x00".*;

/// The first bytes of an encrypted database, which stand in the place of
/// `plain_magic`.
pub const Header = extern struct {
    magic: [4]u8 = expected_magic,
    /// Sets the keys of this file apart from those of another file with the
    /// same key.
    salt: [salt_length]u8,
    /// Tells a wrong key from a damaged page.
    key_check: [4]u8,

    pub const expected_magic: [4]u8 = "\xb5ZS1".*;
    const salt_length = 8;
};

/// How much of page 1 stays in the clear: the header, then the sizes and
/// format versions that SQLite reads before it holds a lock.
const clear_len = 24;

/// How much of page 1 SQLite reads before it holds a lock.
const unlocked_len = 100;

fn isPageSize(n: usize) bool {
    return n >= 512 and n <= 65536 and std.math.isPowerOfTwo(n);
}

/// The size of the pages from the header of page 1, or null when that is no
/// size of a page.
fn pageSizeOf(page: []const u8) ?usize {
    const n: usize = mem.readInt(u16, page[16..18], .big);
    // A page of 65536 bytes is stored as 1.
    const size = if (n == 1) 65536 else n;
    return if (isPageSize(size)) size else null;
}

/// Whether page 1 describes a database that this VFS can store.
fn isStorable(page: []const u8) bool {
    return mem.eql(u8, page[0..16], &plain_magic) and
        pageSizeOf(page) == page.len and
        page[20] == reserved_bytes;
}

fn reportDamage(comptime message: [:0]const u8, place: u64) c_int {
    @branchHint(.cold);
    c.sqlite3_log(c.SQLITE_IOERR_DATA, message, @as(c_ulonglong, place));
    return c.SQLITE_IOERR_DATA;
}

/// Fails a write that no version of SQLite known here makes, rather than
/// store what may not read back.
fn rejectWrite(comptime file: []const u8, len: usize, offset: u64) c_int {
    @branchHint(.cold);
    c.sqlite3_log(
        c.SQLITE_IOERR_WRITE,
        "unexpected write of %llu bytes at %llu to " ++ file,
        @as(c_ulonglong, len),
        @as(c_ulonglong, offset),
    );
    return c.SQLITE_IOERR_WRITE;
}

/// The main file of a connection. Its log and journal use its keys.
const Main = struct {
    base: Base,
    cipher: Cipher,
    random: std.Random.DefaultCsprng,
    /// What HKDF extracts from the caller's key.
    root_key: [HkdfSha256.prk_length]u8,
    /// Null until the file has a page or this connection wrote a journal.
    header: ?Header,
    /// Belong to `header`.
    keys: Keys,
    page_size: usize,
    /// The write-ahead log and the rollback journal, while they are open.
    log: ?*Log,
    journal: ?*Journal,
    buffer: Buffer,

    fn init(main: *Main, base: Base, _: c.sqlite3_filename) c_int {
        const request = pending orelse return refuse("an encrypted database opens only through encryption.open");
        pending = null;

        main.* = .{
            .base = base,
            .cipher = .detect(),
            .random = .init(request.seed),
            .root_key = HkdfSha256.extract("", request.key),
            .header = null,
            .keys = undefined,
            .page_size = 4096,
            .log = null,
            .journal = null,
            .buffer = .empty,
        };

        var clear: [clear_len]u8 = undefined;
        const code = base.read(&clear, 0);
        if (code != c.SQLITE_OK and code != c.SQLITE_IOERR_SHORT_READ) return code;
        // A crash may leave a new database whose first page was never
        // written. Its journal takes it back.
        if (mem.allEqual(u8, clear[0..16], 0)) return c.SQLITE_OK;
        if (mem.eql(u8, clear[0..16], &plain_magic)) {
            request.failure = .not_encrypted;
            return c.SQLITE_NOTADB;
        }
        main.adopt(clear[0..16]) catch |err| {
            if (err == error.WrongKey) request.failure = .wrong_key;
            return c.SQLITE_NOTADB;
        };
        if (pageSizeOf(&clear)) |size| main.page_size = size;
        return c.SQLITE_OK;
    }

    fn deinit(main: *Main) void {
        main.buffer.deinit();
    }

    /// Takes the header the file has. Another connection may have created
    /// the database after this one opened the file.
    fn adopt(main: *Main, bytes: *const [@sizeOf(Header)]u8) error{ NotEncrypted, WrongKey }!void {
        if (main.header) |*header| if (mem.eql(u8, mem.asBytes(header), bytes)) return;
        const header = mem.bytesToValue(Header, bytes);
        if (!mem.eql(u8, &header.magic, &Header.expected_magic)) return error.NotEncrypted;
        const keys: Keys = .init(&main.root_key, &header.salt);
        if (!std.crypto.timing_safe.eql([4]u8, keys.check, header.key_check)) return error.WrongKey;
        main.header = header;
        main.keys = keys;
    }

    /// Draws the header of a new database.
    fn createHeader(main: *Main) void {
        if (main.header != null) return;
        var header: Header = .{ .salt = undefined, .key_check = undefined };
        main.random.fill(&header.salt);
        main.keys = .init(&main.root_key, &header.salt);
        header.key_check = main.keys.check;
        main.header = header;
    }

    /// Reads the header and the size of the pages again, for a log or
    /// journal that belongs to them. Another connection may have made the
    /// database, and SQLite may find page 1 in the log alone.
    fn refresh(main: *Main) c_int {
        var clear: [clear_len]u8 = undefined;
        const code = main.base.read(&clear, 0);
        if (code != c.SQLITE_OK and code != c.SQLITE_IOERR_SHORT_READ) return code;
        if (mem.allEqual(u8, clear[0..16], 0)) {
            main.header = null;
            return c.SQLITE_OK;
        }
        main.adopt(clear[0..16]) catch return reportDamage("page %llu of the database is damaged", 1);
        if (pageSizeOf(&clear)) |size| main.page_size = size;
        return c.SQLITE_OK;
    }

    /// The keys of one file.
    const Keys = struct {
        page: [Cipher.key_length]u8,
        check: [4]u8,
        /// Seals the headers of the journal.
        journal: [Cipher.key_length]u8,

        fn init(root_key: *const [HkdfSha256.prk_length]u8, salt: *const [Header.salt_length]u8) Keys {
            var bytes: [Cipher.key_length + 4]u8 = undefined;
            HkdfSha256.expand(&bytes, "zig-sqlite3 page" ++ salt.*, root_key.*);
            var keys: Keys = .{
                .page = bytes[0..Cipher.key_length].*,
                .check = bytes[Cipher.key_length..].*,
                .journal = undefined,
            };
            HkdfSha256.expand(&keys.journal, "zig-sqlite3 journal header" ++ salt.*, root_key.*);
            return keys;
        }
    };

    fn read(main: *Main, buffer: []u8, offset: u64) c_int {
        if (offset == 0 and buffer.len == unlocked_len) return main.readUnlocked(buffer);
        const start: usize = @intCast(offset % main.page_size);
        const number = offset / main.page_size + 1;
        if (number > 1 and buffer.len == main.page_size and start == 0) return main.readPage(buffer, number);

        // SQLite reads the change counter of page 1 by itself, page 1 with
        // the size its pages had before, and the first bytes of a page of
        // overflow.
        const page = switch (number) {
            1 => blk: {
                const known_size = main.page_size;
                const code = main.loadFirstPage();
                if (code != c.SQLITE_OK) {
                    @memset(buffer, 0);
                    return code;
                }
                // With pages of another size, `offset` is in another place.
                if (main.page_size != known_size) return main.read(buffer, offset);
                break :blk main.buffer.bytes[0..main.page_size];
            },
            else => blk: {
                const page = main.buffer.get(main.page_size) catch return c.SQLITE_NOMEM;
                const code = main.readPage(page, number);
                if (code != c.SQLITE_OK) {
                    @memset(buffer, 0);
                    return code;
                }
                break :blk page;
            },
        };
        const len = @min(buffer.len, page.len - start);
        @memcpy(buffer[0..len], page[start..][0..len]);
        @memset(buffer[len..], 0);
        return c.SQLITE_OK;
    }

    /// The start of page 1 before the connection holds a lock. SQLite takes
    /// a first guess at the sizes from it and reads the page again later. A
    /// connection that writes the page may be halfway, so no tag is checked.
    fn readUnlocked(main: *Main, buffer: []u8) c_int {
        const code = main.base.read(buffer[0..clear_len], 0);
        @memset(buffer[clear_len..], 0);
        if (code != c.SQLITE_OK) return code;
        if (!mem.allEqual(u8, buffer[0..16], 0)) buffer[0..16].* = plain_magic;
        return c.SQLITE_OK;
    }

    /// How often a page is read before it counts as damaged. A connection
    /// that reads page 1 before it finds the write-ahead log may meet a
    /// checkpoint halfway through a page. The header of a rollback journal
    /// is read as often.
    const max_attempts = 3;

    fn readPage(main: *Main, page: []u8, number: u64) c_int {
        const offset = (number - 1) * page.len;
        for (0..max_attempts) |attempt| {
            if (attempt > 1) _ = c.sqlite3_sleep(1);
            const code = main.base.read(page, offset);
            if (code == c.SQLITE_IOERR_SHORT_READ) return main.explainShortRead(page, number);
            if (code != c.SQLITE_OK) return code;
            if (main.unsealPage(page, number)) return c.SQLITE_OK;
            if (main.isUnused(page, number)) {
                @memset(page, 0);
                return c.SQLITE_OK;
            }
        }
        return reportDamage("page %llu of the database is damaged", number);
    }

    /// Whether page `number` was free before the transaction under way. A
    /// crash may leave anything in such a page, and SQLite may still read it.
    /// Uses `page` to read other pages.
    fn isUnused(main: *Main, page: []u8, number: u64) bool {
        // A new database has no page 1 that tells how many pages there are.
        if (main.journal) |journal| if (journal.loadPageCount()) |count| if (number > count) return true;
        if (!main.loadCommitted(page, 1)) return false;
        // https://sqlite.org/fileformat.html#the_freelist
        const page_count = mem.readInt(u32, page[28..32], .big);
        if (number > page_count) return true;
        var trunk = mem.readInt(u32, page[32..36], .big);
        // A damaged list may go in a circle.
        for (0..page_count) |_| {
            if (trunk == 0 or trunk > page_count or trunk == number) return false;
            if (!main.loadCommitted(page, trunk)) return false;
            const leaves = mem.readInt(u32, page[4..8], .big);
            if (leaves > page.len / 4 - 2) return false;
            for (0..leaves) |i| {
                if (mem.readInt(u32, page[8 + i * 4 ..][0..4], .big) == number) return true;
            }
            trunk = mem.readInt(u32, page[0..4], .big);
        }
        return false;
    }

    /// Reads page `number` as it was before the transaction under way.
    fn loadCommitted(main: *Main, page: []u8, number: u32) bool {
        if (main.log) |log| if (log.loadCommitted(page, number)) return true;
        if (main.journal) |journal| if (journal.loadCommitted(page, number)) return true;
        const code = main.base.read(page, (number - 1) * page.len);
        return code == c.SQLITE_OK and main.unsealPage(page, number);
    }

    /// Reads page 1 into `buffer`, whatever size it has now.
    fn loadFirstPage(main: *Main) c_int {
        for (0..max_attempts) |attempt| {
            if (attempt > 1) _ = c.sqlite3_sleep(1);
            const page = main.buffer.get(main.page_size) catch return c.SQLITE_NOMEM;
            const code = main.base.read(page, 0);
            if (code == c.SQLITE_IOERR_SHORT_READ) {
                // An empty file is a new database.
                if (mem.allEqual(u8, page[0..16], 0)) return main.explainShortRead(page, 1);
            } else if (code != c.SQLITE_OK) return code;

            main.adopt(page[0..16]) catch return reportDamage("page %llu of the database is damaged", 1);
            const size = pageSizeOf(page) orelse continue;
            if (size != main.page_size) {
                main.page_size = size;
                continue;
            }
            if (code == c.SQLITE_OK and main.unsealPage(page, 1)) return c.SQLITE_OK;
        }
        return reportDamage("page %llu of the database is damaged", 1);
    }

    /// The code for page `number`, which the file does not hold whole. SQLite
    /// takes one past the end of the file for zeros, which is right only for
    /// a page that it never wrote. Uses `page` as `isUnused` does.
    fn explainShortRead(main: *Main, page: []u8, number: u64) c_int {
        var size: u64 = 0;
        const code = main.base.getSize(&size);
        if (code != c.SQLITE_OK) return code;
        if (size <= (number - 1) * page.len and (number == 1 or main.isUnused(page, number))) {
            @memset(page, 0);
            return c.SQLITE_IOERR_SHORT_READ;
        }
        return reportDamage("the database ends before the end of page %llu", number);
    }

    fn write(main: *Main, page: []const u8, offset: u64) c_int {
        if (!isPageSize(page.len) or offset % page.len != 0) return rejectWrite("the database", page.len, offset);
        if (main.journal == null and main.log == null) {
            c.sqlite3_log(c.SQLITE_IOERR_WRITE, "%s", journal_needed);
            return c.SQLITE_IOERR_WRITE;
        }
        const number = offset / page.len + 1;
        if (number == 1 and !isStorable(page)) return rejectWrite("the database", page.len, offset);

        main.createHeader();
        main.page_size = page.len;

        const sealed = main.buffer.get(page.len) catch return c.SQLITE_NOMEM;
        const clear = sealed[0..if (number == 1) clear_len else 0];
        if (number == 1) {
            clear[0..16].* = mem.toBytes(main.header.?);
            clear[16..24].* = page[16..24].*;
        }
        main.cipher.seal(
            sealed[clear.len..],
            page[clear.len .. page.len - reserved_bytes],
            &associate(.page, number, clear),
            main.random.random(),
            &main.keys.page,
        );
        return main.base.write(sealed, offset);
    }

    fn unsealPage(main: *const Main, page: []u8, number: u64) bool {
        if (main.header == null) return false;
        const clear = page[0..if (number == 1) clear_len else 0];
        const message_end = page.len - reserved_bytes;
        main.cipher.unseal(
            page[clear.len..message_end],
            page[clear.len..],
            &associate(.page, number, clear),
            &main.keys.page,
        ) catch return false;
        if (number == 1) page[0..16].* = plain_magic;
        @memset(page[message_end..], 0);
        return true;
    }

    fn truncate(main: *Main, size: u64) c_int {
        return main.base.truncate(size);
    }
};

/// The main file that a log or a journal with the file name `name` belongs
/// to.
fn mainOf(name: c.sqlite3_filename) *Main {
    const file = c.sqlite3_database_file_object(name);
    return @ptrCast(@alignCast(File.fromC(file).contents));
}

/// The write-ahead log. SQLite writes the header of a frame, then its page.
/// The file gets both in one write.
const Log = struct {
    base: Base,
    main: *Main,
    /// Null until the header of the log was read or written.
    page_size: ?usize,
    /// The salts in the header of the log, which each of its frames repeats.
    /// Null after SQLite took or dropped a lock. Another connection starts
    /// the log again only while this one holds none.
    salts: ?[8]u8,
    /// Whether SQLite is reading the log from its start, to find where it
    /// ends. A frame that does not open is then the end, as a frame with a
    /// wrong checksum is to SQLite.
    is_recovering: bool,
    buffer: Buffer,
    /// What `buffer` holds.
    held: Held,

    const Held = union(enum) {
        nothing,
        /// The header of the frame at this offset, whose page SQLite writes
        /// next.
        header: u64,
        /// The opened frame at this offset, whose header SQLite writes again
        /// next. SQLite holds the lock for writing then. At any other time
        /// another connection may start the log again and put another frame
        /// there, so no read takes a frame from here.
        frame: u64,
    };

    const header_len = 32;
    const frame_header_len = 24;
    /// Where the checksum begins in the header of a frame. It would tell of
    /// the page, so it is sealed with it.
    const sealed_start = 16;

    /// The version of the format that SQLite writes.
    const plain_version = 3007000;
    /// The version of an encrypted log. SQLite refuses a version it does not
    /// know and leaves the log alone.
    const sealed_version = 0x5a53_3101;

    fn init(log: *Log, base: Base, name: c.sqlite3_filename) c_int {
        log.* = .{
            .base = base,
            .main = mainOf(name),
            .page_size = null,
            .salts = null,
            .is_recovering = false,
            .buffer = .empty,
            .held = .nothing,
        };
        const code = log.main.refresh();
        if (code == c.SQLITE_OK) log.main.log = log;
        return code;
    }

    fn deinit(log: *Log) void {
        log.main.log = null;
        log.buffer.deinit();
    }

    /// Where a frame begins, and where in it an offset of the log points.
    const Position = struct { frame: u64, start: usize };

    fn locate(page_size: usize, offset: u64) ?Position {
        if (offset < header_len) return null;
        const frame_len = frame_header_len + page_size;
        const start: usize = @intCast((offset - header_len) % frame_len);
        return .{ .frame = offset - start, .start = start };
    }

    fn read(log: *Log, buffer: []u8, offset: u64) c_int {
        if (log.held == .header) return log.abandonHeader(c.SQLITE_IOERR_READ);
        if (offset == 0 and buffer.len == header_len) {
            log.is_recovering = true;
            return log.readHeader(buffer[0..header_len]);
        }
        if (offset == 24 and buffer.len == 8) {
            log.is_recovering = false;
            var header: [header_len]u8 = undefined;
            const code = log.readHeader(&header);
            @memcpy(buffer, header[24..]);
            return code;
        }

        const header_code = log.loadHeader();
        if (header_code != c.SQLITE_OK) return header_code;
        const page_size = log.page_size orelse return c.SQLITE_IOERR_READ;
        const position = locate(page_size, offset) orelse return c.SQLITE_IOERR_READ;
        const is_whole = buffer.len == frame_header_len + page_size;
        if (position.start + buffer.len > frame_header_len + page_size) return c.SQLITE_IOERR_READ;

        if (log.is_recovering and is_whole) {
            const code = log.base.read(buffer, offset);
            if (code != c.SQLITE_OK) return code;
            if (!log.unsealFrame(buffer, offset)) @memset(buffer, 0);
            return c.SQLITE_OK;
        }
        const code = log.loadFrame(page_size, position.frame);
        if (code != c.SQLITE_OK) return code;
        @memcpy(buffer, log.buffer.bytes[position.start..][0..buffer.len]);
        // After a transaction wrote over one of its own frames, SQLite reads
        // each later frame whole and writes its header again.
        if (is_whole) log.held = .{ .frame = position.frame };
        return c.SQLITE_OK;
    }

    fn write(log: *Log, bytes: []const u8, offset: u64) c_int {
        log.is_recovering = false;
        if (offset == 0 and bytes.len == header_len) {
            log.held = .nothing;
            return log.writeHeader(bytes[0..header_len]);
        }
        const header_code = log.loadHeader();
        if (header_code != c.SQLITE_OK) return header_code;
        const page_size = log.page_size orelse return rejectWrite("the write-ahead log", bytes.len, offset);
        const position = locate(page_size, offset) orelse return rejectWrite("the write-ahead log", bytes.len, offset);

        if (position.start == 0 and bytes.len == frame_header_len) {
            if (log.held == .header) return log.abandonHeader(c.SQLITE_IOERR_WRITE);
            const frame = log.buffer.get(frame_header_len + page_size) catch return c.SQLITE_NOMEM;
            const is_held = log.held == .frame and log.held.frame == offset;
            @memcpy(frame[0..frame_header_len], bytes);
            // SQLite leaves the salts out until it has all of the checksums.
            if (mem.allEqual(u8, frame[8..16], 0)) frame[8..16].* = log.salts orelse frame[8..16].*;
            if (is_held) return log.writeFrame(frame, offset);
            log.held = .{ .header = offset };
            return c.SQLITE_OK;
        }
        if (position.start == frame_header_len and bytes.len == page_size) {
            switch (log.held) {
                .header => |held| if (held != position.frame) return log.abandonHeader(c.SQLITE_IOERR_WRITE),
                // The page of a frame that this transaction wrote before.
                else => {
                    const code = log.loadFrame(page_size, position.frame);
                    if (code != c.SQLITE_OK) return code;
                },
            }
            const frame = log.buffer.bytes[0 .. frame_header_len + page_size];
            @memcpy(frame[frame_header_len..], bytes);
            return log.writeFrame(frame, position.frame);
        }
        log.held = .nothing;
        return rejectWrite("the write-ahead log", bytes.len, offset);
    }

    /// Fails for a header whose page did not follow. SQLite always writes
    /// the page next, so this is a version of SQLite that works otherwise.
    fn abandonHeader(log: *Log, code: c_int) c_int {
        c.sqlite3_log(code, "the write-ahead log lost the header at %llu", @as(c_ulonglong, log.held.header));
        log.held = .nothing;
        return code;
    }

    fn truncate(log: *Log, size: u64) c_int {
        log.held = .nothing;
        return log.base.truncate(size);
    }

    /// Seals `frame`, which is the start of `buffer`, and writes it.
    fn writeFrame(log: *Log, frame: []u8, offset: u64) c_int {
        log.held = .nothing;
        const main = log.main;
        const page = frame[frame_header_len..];
        const page_number = mem.readInt(u32, frame[0..4], .big);
        if (main.header == null or (page_number == 1 and !isStorable(page))) {
            return rejectWrite("the write-ahead log", page.len, offset);
        }
        main.cipher.seal(
            frame[sealed_start..],
            frame[sealed_start .. frame.len - reserved_bytes],
            &associate(.frame, offset, frame[0..sealed_start]),
            main.random.random(),
            &main.keys.page,
        );
        return log.base.write(frame, offset);
    }

    /// Reads page `number` from its last frame in a transaction that was
    /// committed. Returns false when there is none.
    fn loadCommitted(log: *Log, page: []u8, number: u32) bool {
        const frame_len = frame_header_len + page.len;
        const end = log.findCommittedEnd(page.len);
        var last: ?u64 = null;
        var offset: u64 = header_len;
        while (offset < end) : (offset += frame_len) {
            var page_number: [4]u8 = undefined;
            if (log.base.read(&page_number, offset) != c.SQLITE_OK) return false;
            if (mem.readInt(u32, &page_number, .big) == number) last = offset;
        }
        if (log.loadFrame(page.len, last orelse return false) != c.SQLITE_OK) return false;
        @memcpy(page, log.buffer.bytes[frame_header_len..][0..page.len]);
        return true;
    }

    /// Where the last committed transaction ends, found as SQLite finds it
    /// after a crash: https://sqlite.org/fileformat.html#recovery
    fn findCommittedEnd(log: *Log, page_size: usize) u64 {
        const frame_len = frame_header_len + page_size;
        var end: u64 = 0;
        var header: [header_len]u8 = undefined;
        if (log.readHeader(&header) != c.SQLITE_OK or log.page_size != page_size) return end;
        const endian = endianOf(&header);
        var sums = checksum(.{ 0, 0 }, header[0..24], endian);

        var offset: u64 = header_len;
        while (true) : (offset += frame_len) {
            log.held = .nothing;
            const frame = log.buffer.get(frame_len) catch return end;
            if (log.base.read(frame, offset) != c.SQLITE_OK or !log.unsealFrame(frame, offset)) return end;
            // The salts tell the frames of this log from older ones.
            if (!mem.eql(u8, frame[8..16], header[16..24])) return end;
            sums = checksum(sums, frame[0..8], endian);
            sums = checksum(sums, frame[frame_header_len..], endian);
            if (!mem.eql(u8, frame[16..24], &checksumBytes(sums))) return end;
            const is_commit = !mem.allEqual(u8, frame[4..8], 0);
            if (is_commit) end = offset + frame_len;
        }
    }

    fn unsealFrame(log: *Log, frame: []u8, offset: u64) bool {
        const main = log.main;
        const message_end = frame.len - reserved_bytes;
        if (main.header == null) return false;
        main.cipher.unseal(
            frame[sealed_start..message_end],
            frame[sealed_start..],
            &associate(.frame, offset, frame[0..sealed_start]),
            &main.keys.page,
        ) catch return false;
        @memset(frame[message_end..], 0);
        return true;
    }

    /// Reads and opens the frame at `offset` into `buffer`.
    fn loadFrame(log: *Log, page_size: usize, offset: u64) c_int {
        log.held = .nothing;
        const frame = log.buffer.get(frame_header_len + page_size) catch return c.SQLITE_NOMEM;
        const code = log.base.read(frame, offset);
        if (code != c.SQLITE_OK) return code;
        // A frame of an earlier log opens too, in its old place.
        const is_current = if (log.salts) |salts| mem.eql(u8, frame[8..16], &salts) else false;
        if (!is_current or !log.unsealFrame(frame, offset)) return reportDamage("the write-ahead log is damaged at %llu", offset);
        return c.SQLITE_OK;
    }

    /// Reads the header as SQLite would have written it. A header that is
    /// not whole is all zeros, which SQLite takes for an empty log.
    fn readHeader(log: *Log, header: *[header_len]u8) c_int {
        const code = log.base.read(header, 0);
        if (code != c.SQLITE_OK) return code;
        if (!mem.eql(u8, &checksumHeader(header), header[24..32])) {
            header.* = @splat(0);
            return c.SQLITE_OK;
        }
        const version = header[4..8];
        if (mem.readInt(u32, version, .big) != sealed_version) return refuse("the write-ahead log is not encrypted");
        mem.writeInt(u32, version, plain_version, .big);
        header[24..32].* = checksumHeader(header);
        log.adopt(header);
        return c.SQLITE_OK;
    }

    fn writeHeader(log: *Log, header: *const [header_len]u8) c_int {
        var sealed = header.*;
        mem.writeInt(u32, sealed[4..8], sealed_version, .big);
        sealed[24..32].* = checksumHeader(&sealed);
        log.adopt(header);
        return log.base.write(&sealed, 0);
    }

    /// Fills `page_size` and `salts` from the header, unless they are known.
    /// SQLite finds the frames that another connection wrote without it.
    fn loadHeader(log: *Log) c_int {
        if (log.page_size != null and log.salts != null) return c.SQLITE_OK;
        var header: [header_len]u8 = undefined;
        return log.readHeader(&header);
    }

    /// Takes from a header what the frames after it have in common.
    fn adopt(log: *Log, header: *const [header_len]u8) void {
        const n: usize = mem.readInt(u32, header[8..12], .big);
        log.page_size = if (isPageSize(n)) n else null;
        log.salts = header[16..24].*;
    }

    fn checksumHeader(header: *const [header_len]u8) [8]u8 {
        return checksumBytes(checksum(.{ 0, 0 }, header[0..24], endianOf(header)));
    }

    /// The low bit of the magic number gives the order of the bytes.
    fn endianOf(header: *const [header_len]u8) std.lang.Endian {
        return if (header[3] & 1 == 0) .little else .big;
    }

    /// Continues a checksum over `bytes`.
    /// https://sqlite.org/fileformat.html#checksum_algorithm
    fn checksum(start: [2]u32, bytes: []const u8, endian: std.lang.Endian) [2]u32 {
        var sums = start;
        var i: usize = 0;
        while (i < bytes.len) : (i += 8) {
            sums[0] +%= mem.readInt(u32, bytes[i..][0..4], endian) +% sums[1];
            sums[1] +%= mem.readInt(u32, bytes[i + 4 ..][0..4], endian) +% sums[0];
        }
        return sums;
    }

    fn checksumBytes(sums: [2]u32) [8]u8 {
        var bytes: [8]u8 = undefined;
        mem.writeInt(u32, bytes[0..4], sums[0], .big);
        mem.writeInt(u32, bytes[4..8], sums[1], .big);
        return bytes;
    }
};

/// The rollback journal. SQLite writes the number of a page, the page and a
/// checksum. The file gets the three in one write.
const Journal = struct {
    base: Base,
    main: *Main,
    /// Whether the records of the last header that was read were synced. If
    /// not, one that does not open is where a power failure cut the journal
    /// short, before SQLite changed the database.
    is_synced: bool,
    has_unsynced_records: bool,
    /// Where the records of this connection's transaction end, or zero when
    /// it has none.
    end: u64,
    /// The last header of this connection's transaction. SQLite reads its
    /// fields without a look at the magic number.
    written_header: ?u64,
    /// The last header whose magic number SQLite read.
    read_header: ?u64,
    buffer: Buffer,
    /// What `buffer` holds.
    held: Held,

    const Held = union(enum) {
        nothing,
        /// The number of the page of the record at `offset`.
        number: struct { offset: u64 },
        /// That and the page.
        page: struct { offset: u64, page_size: usize },
        /// An opened record, whose checksum SQLite reads next.
        record: struct { offset: u64, page_size: usize },
    };

    /// SQLite puts a header at a multiple of this.
    const header_len = 512;
    /// The fields of a header: the magic number, the count of the records,
    /// the seed of the checksums, and three sizes.
    const fields_len = 28;
    /// The fields, and one byte that is 1 when the records were synced
    /// before they were counted.
    const clear_header_len = fields_len + 1;
    /// Where the salt of the database is. It gives the key of the tag, so a
    /// header of another database does not open.
    const salt_end = clear_header_len + Header.salt_length;
    /// The nonce and the tag follow the salt.
    const sealed_len = salt_end + Cipher.overhead;

    const plain_magic_number: [8]u8 = "\xd9\xd5\x05\xf9\x20\xa1\x63\xd7".*;
    /// Begins with a zero, which tells SQLite that there is nothing to roll
    /// back. It then leaves the journal alone.
    const sealed_magic_number: [8]u8 = "\x00ZS1jrnl".*;

    fn init(journal: *Journal, base: Base, name: c.sqlite3_filename) c_int {
        journal.* = .{
            .base = base,
            .main = mainOf(name),
            .is_synced = false,
            .has_unsynced_records = false,
            .end = 0,
            .written_header = null,
            .read_header = null,
            .buffer = .empty,
            .held = .nothing,
        };
        journal.main.journal = journal;
        return c.SQLITE_OK;
    }

    fn deinit(journal: *Journal) void {
        journal.main.journal = null;
        journal.buffer.deinit();
    }

    fn read(journal: *Journal, buffer: []u8, offset: u64) c_int {
        const start = offset % header_len;
        // SQLite looks at the first byte to see whether a transaction that is
        // not its own has to be rolled back.
        if (offset == 0 and buffer.len == 1) {
            journal.forgetTransaction();
            const refresh_code = journal.main.refresh();
            if (refresh_code != c.SQLITE_OK) return refresh_code;
            var magic: [8]u8 = undefined;
            const code = journal.readMagic(&magic, 0);
            buffer[0] = magic[0];
            return code;
        }
        if (start == 0 and buffer.len == 8) return journal.readMagic(buffer[0..8], offset);
        if (buffer.len == 4 and start >= 8 and start < fields_len) {
            const header_offset = offset - start;
            if (journal.written_header == header_offset or journal.read_header == header_offset) {
                var header: [sealed_len]u8 = undefined;
                const code = journal.readHeader(&header, header_offset);
                buffer[0..4].* = header[@intCast(start)..][0..4].*;
                return code;
            }
        }
        if (offset % 8 == 4 and isPageSize(buffer.len)) return journal.readRecord(buffer, offset - 4);
        if (buffer.len == 4) switch (journal.held) {
            .record => |record| if (offset == record.offset + 4 + record.page_size) {
                buffer[0..4].* = journal.buffer.bytes[checksumStart(record.page_size)..][0..4].*;
                return c.SQLITE_OK;
            },
            else => {},
        };
        // The number of a page, or the end of the file, where the name of a
        // super-journal would be.
        const code = journal.base.read(buffer, offset);
        return if (code == c.SQLITE_IOERR_SHORT_READ) journal.explainRecord(offset) else code;
    }

    /// The code for a record at `offset` that is cut short or does not open.
    fn explainRecord(journal: *const Journal, offset: u64) c_int {
        // SQLite reads on to the end of the file, past the records of its own
        // transaction, where those of an earlier one may be.
        const is_needed = if (journal.end != 0) offset < journal.end else journal.is_synced;
        // SQLite takes the end of the file for the place where a crash cut the
        // journal short, and ends the rollback there without an error.
        if (!is_needed) return c.SQLITE_IOERR_SHORT_READ;
        return reportDamage("the rollback journal is damaged at %llu", offset);
    }

    fn forgetTransaction(journal: *Journal) void {
        journal.end = 0;
        journal.written_header = null;
        journal.read_header = null;
    }

    /// Where the checksum is in a sealed record. It follows the bytes of the
    /// page that SQLite uses.
    fn checksumStart(page_size: usize) usize {
        return 4 + page_size - reserved_bytes;
    }

    fn readRecord(journal: *Journal, page: []u8, offset: u64) c_int {
        journal.held = .nothing;
        const main = journal.main;
        const record = journal.buffer.get(page.len + 8) catch return c.SQLITE_NOMEM;
        const code = journal.base.read(record, offset);
        if (code == c.SQLITE_IOERR_SHORT_READ) return journal.explainRecord(offset);
        if (code != c.SQLITE_OK) return code;
        const message_end = record.len - Cipher.overhead;
        const is_open = main.header != null and
            if (main.cipher.unseal(
                record[4..message_end],
                record[4..],
                &associate(.record, offset, record[0..4]),
                &main.keys.page,
            )) |_| true else |_| false;
        if (!is_open) return journal.explainRecord(offset);
        const used = page.len - reserved_bytes;
        @memcpy(page[0..used], record[4..][0..used]);
        @memset(page[used..], 0);
        journal.held = .{ .record = .{ .offset = offset, .page_size = page.len } };
        return c.SQLITE_OK;
    }

    /// Reads the magic number of the header at `offset` as SQLite would have
    /// written it, and checks the header.
    fn readMagic(journal: *Journal, magic: *[8]u8, offset: u64) c_int {
        for (0..Main.max_attempts) |attempt| {
            if (attempt > 1) _ = c.sqlite3_sleep(1);
            // SQLite looks for a journal to roll back while another connection
            // may write one, so all of the header comes from one read.
            var header: [sealed_len]u8 = undefined;
            const code = journal.base.read(&header, offset);
            if (code != c.SQLITE_OK and code != c.SQLITE_IOERR_SHORT_READ) return code;
            magic.* = header[0..8].*;
            if (mem.eql(u8, magic, &plain_magic_number)) return refuse("the rollback journal is not encrypted");
            const is_sealed = mem.eql(u8, magic, &sealed_magic_number);
            if (journal.written_header) |last| if (offset > last) {
                // Left by an earlier transaction in a file that SQLite keeps,
                // and perhaps by an earlier database. SQLite clears it.
                if (!is_sealed) return code;
                magic.* = plain_magic_number;
                return c.SQLITE_OK;
            };
            if (code != c.SQLITE_OK) return code;

            // SQLite would take a damaged magic number for the end of the
            // journal, and leave a transaction half undone.
            header[0..8].* = sealed_magic_number;
            if (is_sealed != journal.isAuthentic(&header, offset)) continue;
            if (is_sealed) {
                journal.is_synced = header[fields_len] == 1;
                journal.read_header = offset;
                magic.* = plain_magic_number;
            }
            return c.SQLITE_OK;
        }
        return reportDamage("the rollback journal is damaged at %llu", offset);
    }

    /// Reads the header at `offset` as it is in the file.
    fn readHeader(journal: *Journal, header: *[sealed_len]u8, offset: u64) c_int {
        const code = journal.base.read(header, offset);
        if (code != c.SQLITE_OK) return code;
        if (!journal.isAuthentic(header, offset)) return reportDamage("the rollback journal is damaged at %llu", offset);
        return c.SQLITE_OK;
    }

    /// Whether the header was written for this database, or for any with the
    /// same key while the database has no page.
    fn isAuthentic(journal: *Journal, header: *const [sealed_len]u8, offset: u64) bool {
        const main = journal.main;
        const salt = header[clear_header_len..salt_end];
        var keys: Main.Keys = undefined;
        defer std.crypto.secureZero(u8, mem.asBytes(&keys));
        if (main.header) |*own| {
            if (!mem.eql(u8, salt, &own.salt)) return false;
            keys = main.keys;
        } else keys = .init(&main.root_key, salt);
        main.cipher.unseal(
            &.{},
            header[salt_end..],
            &associate(.journal_header, offset, header[0..clear_header_len]),
            &keys.journal,
        ) catch return false;
        return true;
    }

    /// The number of pages before the transaction under way, or null when
    /// this connection has none.
    fn loadPageCount(journal: *Journal) ?u32 {
        if (journal.written_header == null) return null;
        var header: [sealed_len]u8 = undefined;
        if (journal.readHeader(&header, 0) != c.SQLITE_OK) return null;
        return mem.readInt(u32, header[16..20], .big);
    }

    /// Reads page `number` from its record in the transaction under way.
    /// Returns false when there is none.
    fn loadCommitted(journal: *Journal, page: []u8, number: u32) bool {
        var header_offset: u64 = 0;
        while (header_offset < journal.end) {
            var header: [sealed_len]u8 = undefined;
            if (journal.readHeader(&header, header_offset) != c.SQLITE_OK) return false;
            // The records after the last header are not counted yet.
            const is_counted = !mem.allEqual(u8, header[0..8], 0);
            const count = if (is_counted) mem.readInt(u32, header[8..12], .big) else std.math.maxInt(u32);
            var offset = header_offset + header_len;
            var i: u32 = 0;
            while (offset < journal.end and i < count) : (i += 1) {
                var page_number: [4]u8 = undefined;
                if (journal.base.read(&page_number, offset) != c.SQLITE_OK) return false;
                if (mem.readInt(u32, &page_number, .big) == number) return journal.readRecord(page, offset) == c.SQLITE_OK;
                offset += page.len + 8;
            }
            header_offset = mem.alignForward(u64, offset, header_len);
        }
        return false;
    }

    fn write(journal: *Journal, bytes: []const u8, offset: u64) c_int {
        const held = journal.held;
        journal.held = .nothing;
        if (offset % header_len == 0) switch (bytes.len) {
            header_len => {
                journal.end = offset;
                return journal.writeHeader(bytes[0..fields_len], false, offset);
            },
            // The magic number and the count of the records, which make a
            // journal one to roll back.
            12 => {
                var header: [sealed_len]u8 = undefined;
                const code = journal.readHeader(&header, offset);
                if (code != c.SQLITE_OK) return code;
                header[0..12].* = bytes[0..12].*;
                return journal.writeHeader(header[0..fields_len], !journal.has_unsynced_records, offset);
            },
            // SQLite ends a journal it keeps with a header of zeros, and
            // clears the first byte of an old header.
            1, fields_len => {
                if (!mem.allEqual(u8, bytes, 0)) return rejectWrite("the rollback journal", bytes.len, offset);
                if (offset == 0) journal.forgetTransaction();
                return journal.base.write(&@as([fields_len]u8, @splat(0)), offset);
            },
            else => {},
        };

        if (bytes.len == 4) switch (held) {
            .page => |page| if (offset == page.offset + 4 + page.page_size) {
                return journal.writeRecord(bytes[0..4], page.offset, page.page_size);
            },
            .nothing, .record => {
                const record = journal.buffer.get(4) catch return c.SQLITE_NOMEM;
                @memcpy(record, bytes);
                journal.held = .{ .number = .{ .offset = offset } };
                return c.SQLITE_OK;
            },
            .number => {},
        };
        if (isPageSize(bytes.len) and held == .number and offset == held.number.offset + 4) {
            const number = journal.buffer.bytes[0..4].*;
            const record = journal.buffer.get(bytes.len + 8) catch return c.SQLITE_NOMEM;
            record[0..4].* = number;
            const used = bytes.len - reserved_bytes;
            @memcpy(record[4..][0..used], bytes[0..used]);
            journal.held = .{ .page = .{ .offset = held.number.offset, .page_size = bytes.len } };
            return c.SQLITE_OK;
        }
        // SQLite writes nothing else, except the name of a super-journal.
        return rejectWrite("the rollback journal", bytes.len, offset);
    }

    fn writeRecord(journal: *Journal, checksum: *const [4]u8, offset: u64, page_size: usize) c_int {
        const main = journal.main;
        if (main.header == null) return rejectWrite("the rollback journal", page_size, offset);
        const record = journal.buffer.bytes[0 .. page_size + 8];
        record[checksumStart(page_size)..][0..4].* = checksum.*;
        main.cipher.seal(
            record[4..],
            record[4 .. record.len - Cipher.overhead],
            &associate(.record, offset, record[0..4]),
            main.random.random(),
            &main.keys.page,
        );
        journal.has_unsynced_records = true;
        const code = journal.base.write(record, offset);
        if (code == c.SQLITE_OK) journal.end = offset + record.len;
        return code;
    }

    fn writeHeader(journal: *Journal, fields: *const [fields_len]u8, is_synced: bool, offset: u64) c_int {
        const main = journal.main;
        // A new database has a journal before it has a page.
        main.createHeader();
        var header: [header_len]u8 = @splat(0);
        const clear = header[0..clear_header_len];
        clear[0..fields_len].* = fields.*;
        clear[fields_len] = @intFromBool(is_synced);
        if (mem.eql(u8, fields[0..8], &plain_magic_number)) clear[0..8].* = sealed_magic_number;
        header[clear_header_len..salt_end].* = main.header.?.salt;
        main.cipher.seal(
            header[salt_end..sealed_len],
            &.{},
            &associate(.journal_header, offset, clear),
            main.random.random(),
            &main.keys.journal,
        );
        journal.written_header = offset;
        return journal.base.write(&header, offset);
    }

    fn truncate(journal: *Journal, size: u64) c_int {
        journal.held = .nothing;
        journal.end = @min(journal.end, size);
        if (size == 0) journal.forgetTransaction();
        return journal.base.truncate(size);
    }
};
