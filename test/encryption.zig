// SPDX-License-Identifier: MIT

//! Runs a workload on a disk in memory that loses power, loses the process
//! or fills up, and checks that the database is one the workload committed.
//! A plain database shows that the disk itself keeps SQLite's rules.

const std = @import("std");
const sqlite = @import("sqlite");
const c = sqlite.c;
const testing = std.testing;
const mem = std.mem;

/// A disk whose files are in memory. A write reaches the platter when it is
/// synced, or by chance.
const Disk = struct {
    gpa: mem.Allocator,
    files: std.array_hash_map.String(*Entry) = .empty,
    random: std.Random,
    /// The count of writes, truncations, syncs and deletions so far.
    operations: u64 = 0,
    /// The operation from which on everything fails, as after a power cut.
    stop_at: u64 = std.math.maxInt(u64),
    /// The operations that find the disk full.
    full: Span = .{},
    /// Which read, counted from here, ends early.
    short_read_at: ?u64 = null,
    /// Which read at the start of a journal, counted from here, finds the
    /// write of another process half done.
    torn_read_at: ?u64 = null,
    /// Whether a file cannot be deleted while it is open, as on Windows.
    keeps_open_files: bool = false,
    /// Text that no write may hold.
    forbidden: ?[]const u8 = null,
    has_leaked: bool = false,
    /// How often SQLite's log told of damage, or of a write that the
    /// encryption refused. This disk never causes either by itself.
    complaints: usize = 0,

    const Span = struct {
        from: u64 = std.math.maxInt(u64),
        to: u64 = std.math.maxInt(u64),
    };

    const Entry = struct {
        /// What a power cut cannot take.
        durable: std.ArrayList(u8) = .empty,
        /// What the process sees.
        current: std.ArrayList(u8) = .empty,
        pending: std.ArrayList(Change) = .empty,
        is_deleted: bool = false,
        /// Whether a power cut may bring the deleted file back.
        may_return: bool = false,
        locks: Locks = .{},
        shared: std.ArrayList([]align(16) u8) = .empty,
        /// How many connections map the shared memory.
        shared_users: usize = 0,
        shared_locks: [c.SQLITE_SHM_NLOCK]Locks = @splat(.{}),

        fn clearPending(entry: *Entry, gpa: mem.Allocator) void {
            for (entry.pending.items) |change| switch (change) {
                .write => |write| gpa.free(write.bytes),
                .truncate => {},
            };
            entry.pending.clearRetainingCapacity();
        }

        fn deinit(entry: *Entry, gpa: mem.Allocator) void {
            entry.clearPending(gpa);
            entry.pending.deinit(gpa);
            entry.durable.deinit(gpa);
            entry.current.deinit(gpa);
            for (entry.shared.items) |region| gpa.free(region);
            entry.shared.deinit(gpa);
        }
    };

    /// Who holds a lock. A number stands for an open file.
    const Locks = struct {
        shared: u64 = 0,
        reserved: ?u6 = null,
        exclusive: ?u6 = null,

        fn isFree(locks: Locks, by: u6) bool {
            return locks.shared & ~(@as(u64, 1) << by) == 0 and (locks.exclusive orelse by) == by;
        }
    };

    const Change = union(enum) {
        write: struct { offset: usize, bytes: []u8 },
        truncate: usize,
    };

    fn deinit(disk: *Disk) void {
        for (disk.files.keys(), disk.files.values()) |name, entry| {
            entry.deinit(disk.gpa);
            disk.gpa.destroy(entry);
            disk.gpa.free(name);
        }
        disk.files.deinit(disk.gpa);
    }

    /// Counts an operation, and returns the code it fails with.
    fn begin(disk: *Disk) c_int {
        const n = disk.operations;
        disk.operations += 1;
        if (n >= disk.stop_at) return c.SQLITE_IOERR;
        if (n >= disk.full.from and n < disk.full.to) return c.SQLITE_FULL;
        return c.SQLITE_OK;
    }

    fn isStopped(disk: *const Disk) bool {
        return disk.operations > disk.stop_at;
    }

    const End = enum {
        /// The process dies. The files keep what it wrote.
        kill,
        /// The power goes. Of each write that was not synced, any sectors
        /// may be missing.
        power_cut,
    };

    /// Starts the machine again after everything has stopped.
    fn restart(disk: *Disk, end: End) !void {
        for (disk.files.values()) |entry| {
            for (entry.shared.items) |region| disk.gpa.free(region);
            entry.shared.clearRetainingCapacity();
            entry.shared_users = 0;
            entry.shared_locks = @splat(.{});
            entry.locks = .{};
            switch (end) {
                .kill => {},
                .power_cut => {
                    if (entry.is_deleted and entry.may_return and disk.random.boolean()) entry.is_deleted = false;
                    for (entry.pending.items) |change| try disk.persistSome(entry, change);
                    try replace(disk.gpa, &entry.current, entry.durable.items);
                },
            }
            entry.clearPending(disk.gpa);
            try replace(disk.gpa, &entry.durable, entry.current.items);
        }
        disk.stop_at = std.math.maxInt(u64);
        disk.full = .{};
        disk.short_read_at = null;
    }

    fn persistSome(disk: *Disk, entry: *Entry, change: Change) !void {
        const sector_len = 512;
        switch (change) {
            .truncate => |size| if (disk.random.boolean()) {
                try resize(disk.gpa, &entry.durable, size);
            },
            .write => |write| {
                var start: usize = 0;
                const is_whole = disk.random.boolean();
                while (start < write.bytes.len) {
                    const at = write.offset + start;
                    const len = @min(sector_len - at % sector_len, write.bytes.len - start);
                    if (is_whole or disk.random.boolean()) {
                        if (entry.durable.items.len < at + len) try resize(disk.gpa, &entry.durable, at + len);
                        @memcpy(entry.durable.items[at..][0..len], write.bytes[start..][0..len]);
                    }
                    start += len;
                }
            },
        }
    }

    /// Makes the file `name` hold `bytes`, which are durable.
    fn putFile(disk: *Disk, name: []const u8, bytes: []const u8) !void {
        const entry = disk.files.get(name) orelse entry: {
            const entry = try disk.gpa.create(Entry);
            entry.* = .{};
            try disk.files.put(disk.gpa, try disk.gpa.dupe(u8, name), entry);
            break :entry entry;
        };
        entry.is_deleted = false;
        entry.clearPending(disk.gpa);
        try replace(disk.gpa, &entry.current, bytes);
        try replace(disk.gpa, &entry.durable, bytes);
    }

    fn replace(gpa: mem.Allocator, list: *std.ArrayList(u8), bytes: []const u8) !void {
        list.clearRetainingCapacity();
        try list.appendSlice(gpa, bytes);
    }

    fn resize(gpa: mem.Allocator, list: *std.ArrayList(u8), size: usize) !void {
        const old = list.items.len;
        try list.resize(gpa, size);
        if (size > old) @memset(list.items[old..], 0);
    }
};

/// The VFS that serves `current_disk`.
/// Prints SQLite's log, to find out why a trial fails.
const is_verbose = false;

const disk_vfs = struct {
    var current_disk: *Disk = undefined;

    var vfs: c.sqlite3_vfs = .{
        .iVersion = 1,
        .szOsFile = @sizeOf(File),
        .mxPathname = 256,
        .pNext = null,
        .zName = "test-disk",
        .pAppData = null,
        .xOpen = open,
        .xDelete = delete,
        .xAccess = access,
        .xFullPathname = fullPathname,
        .xDlOpen = null,
        .xDlError = null,
        .xDlSym = null,
        .xDlClose = null,
        .xRandomness = randomness,
        .xSleep = sleep,
        .xCurrentTime = currentTime,
        .xGetLastError = null,
        .xCurrentTimeInt64 = null,
        .xSetSystemCall = null,
        .xGetSystemCall = null,
        .xNextSystemCall = null,
    };

    fn register(disk: *Disk) !void {
        if (!is_logging) {
            _ = c.sqlite3_shutdown();
            const code = c.sqlite3_config(c.SQLITE_CONFIG_LOG, @as(*const fn (?*anyopaque, c_int, [*c]const u8) callconv(.c) void, &log), @as(?*anyopaque, null));
            try testing.expectEqual(c.SQLITE_OK, code);
            is_logging = true;
        }
        current_disk = disk;
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_vfs_register(&vfs, 0));
    }

    var is_logging = false;

    fn log(_: ?*anyopaque, code: c_int, message: [*c]const u8) callconv(.c) void {
        if (is_verbose) std.debug.print("LOG {d} {s}\n", .{ code, message });
        if (code == c.SQLITE_IOERR_DATA or code == c.SQLITE_IOERR_WRITE) current_disk.complaints += 1;
    }

    const File = extern struct {
        file: c.sqlite3_file,
        entry: *Disk.Entry,
        number: u8,
        is_mapped: bool,
        is_journal: bool,
    };

    /// Numbers the open files.
    var next_number: u6 = 0;

    fn fileOf(file: [*c]c.sqlite3_file) *File {
        return @ptrCast(@alignCast(file));
    }

    const methods: c.sqlite3_io_methods = .{
        .iVersion = 2,
        .xClose = close,
        .xRead = read,
        .xWrite = write,
        .xTruncate = truncate,
        .xSync = sync,
        .xFileSize = fileSize,
        .xLock = lock,
        .xUnlock = unlock,
        .xCheckReservedLock = checkReservedLock,
        .xFileControl = control,
        .xSectorSize = sectorSize,
        .xDeviceCharacteristics = characteristics,
        .xShmMap = shmMap,
        .xShmLock = shmLock,
        .xShmBarrier = shmBarrier,
        .xShmUnmap = shmUnmap,
        .xFetch = null,
        .xUnfetch = null,
    };

    fn entryOf(file: [*c]c.sqlite3_file) *Disk.Entry {
        return fileOf(file).entry;
    }

    fn open(_: [*c]c.sqlite3_vfs, name: c.sqlite3_filename, file: [*c]c.sqlite3_file, flags: c_int, out_flags: [*c]c_int) callconv(.c) c_int {
        const disk = current_disk;
        file.*.pMethods = null;
        if (name == null) return c.SQLITE_CANTOPEN;
        const path = mem.span(name);
        const existing = disk.files.get(path);
        const entry = existing orelse blk: {
            if (flags & c.SQLITE_OPEN_CREATE == 0) return c.SQLITE_CANTOPEN;
            const entry = disk.gpa.create(Disk.Entry) catch return c.SQLITE_NOMEM;
            entry.* = .{};
            const key = disk.gpa.dupe(u8, path) catch return c.SQLITE_NOMEM;
            disk.files.put(disk.gpa, key, entry) catch return c.SQLITE_NOMEM;
            break :blk entry;
        };
        if (entry.is_deleted) {
            if (flags & c.SQLITE_OPEN_CREATE == 0) return c.SQLITE_CANTOPEN;
            entry.is_deleted = false;
            entry.clearPending(disk.gpa);
            entry.durable.clearRetainingCapacity();
            entry.current.clearRetainingCapacity();
        }
        const opened: *File = @ptrCast(@alignCast(file));
        opened.entry = entry;
        opened.number = next_number;
        opened.is_mapped = false;
        opened.is_journal = flags & c.SQLITE_OPEN_MAIN_JOURNAL != 0;
        next_number +%= 1;
        opened.file.pMethods = &methods;
        if (out_flags != null) out_flags.* = flags;
        return c.SQLITE_OK;
    }

    fn delete(_: [*c]c.sqlite3_vfs, name: [*c]const u8, sync_dir: c_int) callconv(.c) c_int {
        const code = current_disk.begin();
        if (code != c.SQLITE_OK) return code;
        const entry = current_disk.files.get(mem.span(name)) orelse return c.SQLITE_IOERR_DELETE_NOENT;
        if (entry.is_deleted) return c.SQLITE_IOERR_DELETE_NOENT;
        entry.is_deleted = true;
        entry.may_return = sync_dir == 0;
        return c.SQLITE_OK;
    }

    fn access(_: [*c]c.sqlite3_vfs, name: [*c]const u8, _: c_int, out: [*c]c_int) callconv(.c) c_int {
        const entry = current_disk.files.get(mem.span(name));
        out.* = @intFromBool(if (entry) |present| !present.is_deleted and present.current.items.len != 0 else false);
        return c.SQLITE_OK;
    }

    fn fullPathname(_: [*c]c.sqlite3_vfs, name: [*c]const u8, len: c_int, out: [*c]u8) callconv(.c) c_int {
        _ = c.sqlite3_snprintf(len, out, "%s", name);
        return c.SQLITE_OK;
    }

    fn randomness(_: [*c]c.sqlite3_vfs, len: c_int, out: [*c]u8) callconv(.c) c_int {
        current_disk.random.bytes(out[0..@intCast(len)]);
        return len;
    }

    fn sleep(_: [*c]c.sqlite3_vfs, microseconds: c_int) callconv(.c) c_int {
        return microseconds;
    }

    fn currentTime(_: [*c]c.sqlite3_vfs, out: [*c]f64) callconv(.c) c_int {
        out.* = 2_460_000.5;
        return c.SQLITE_OK;
    }

    fn close(_: [*c]c.sqlite3_file) callconv(.c) c_int {
        return c.SQLITE_OK;
    }

    fn read(file: [*c]c.sqlite3_file, out: ?*anyopaque, len: c_int, offset: c.sqlite3_int64) callconv(.c) c_int {
        if (current_disk.isStopped()) return c.SQLITE_IOERR_READ;
        const buffer = @as([*]u8, @ptrCast(out.?))[0..@intCast(len)];
        const bytes = entryOf(file).current.items;
        const start = @min(bytes.len, @as(usize, @intCast(offset)));
        var n = @min(buffer.len, bytes.len - start);
        if (current_disk.short_read_at) |*left| {
            if (left.* == 0) {
                n /= 2;
                current_disk.short_read_at = null;
            } else left.* -= 1;
        }
        @memcpy(buffer[0..n], bytes[start..][0..n]);
        @memset(buffer[n..], 0);
        if (offset == 0 and fileOf(file).is_journal) if (current_disk.torn_read_at) |*left| {
            if (left.* == 0) {
                @memset(buffer[buffer.len / 2 ..], 0);
                current_disk.torn_read_at = null;
            } else left.* -= 1;
        };
        return if (n < buffer.len) c.SQLITE_IOERR_SHORT_READ else c.SQLITE_OK;
    }

    fn write(file: [*c]c.sqlite3_file, data: ?*const anyopaque, len: c_int, offset: c.sqlite3_int64) callconv(.c) c_int {
        const disk = current_disk;
        const code = disk.begin();
        if (code != c.SQLITE_OK) return code;
        const bytes = @as([*]const u8, @ptrCast(data.?))[0..@intCast(len)];
        if (disk.forbidden) |text| if (mem.find(u8, bytes, text) != null) {
            disk.has_leaked = true;
        };
        const entry = entryOf(file);
        const start: usize = @intCast(offset);
        if (entry.current.items.len < start + bytes.len) {
            Disk.resize(disk.gpa, &entry.current, start + bytes.len) catch return c.SQLITE_NOMEM;
        }
        @memcpy(entry.current.items[start..][0..bytes.len], bytes);
        const copy = disk.gpa.dupe(u8, bytes) catch return c.SQLITE_NOMEM;
        entry.pending.append(disk.gpa, .{ .write = .{ .offset = start, .bytes = copy } }) catch return c.SQLITE_NOMEM;
        return c.SQLITE_OK;
    }

    fn truncate(file: [*c]c.sqlite3_file, size: c.sqlite3_int64) callconv(.c) c_int {
        const disk = current_disk;
        const code = disk.begin();
        if (code != c.SQLITE_OK) return code;
        const entry = entryOf(file);
        Disk.resize(disk.gpa, &entry.current, @intCast(size)) catch return c.SQLITE_NOMEM;
        entry.pending.append(disk.gpa, .{ .truncate = @intCast(size) }) catch return c.SQLITE_NOMEM;
        return c.SQLITE_OK;
    }

    fn sync(file: [*c]c.sqlite3_file, _: c_int) callconv(.c) c_int {
        const disk = current_disk;
        const code = disk.begin();
        if (code != c.SQLITE_OK) return code;
        // A file system that syncs a file also keeps what was done to its
        // directories before.
        for (disk.files.values()) |other| other.may_return = false;
        const entry = entryOf(file);
        entry.clearPending(disk.gpa);
        Disk.replace(disk.gpa, &entry.durable, entry.current.items) catch return c.SQLITE_NOMEM;
        return c.SQLITE_OK;
    }

    fn fileSize(file: [*c]c.sqlite3_file, out: [*c]c.sqlite3_int64) callconv(.c) c_int {
        out.* = @intCast(entryOf(file).current.items.len);
        return c.SQLITE_OK;
    }

    fn lock(file: [*c]c.sqlite3_file, level: c_int) callconv(.c) c_int {
        const locks = &entryOf(file).locks;
        const number: u6 = @intCast(fileOf(file).number);
        switch (level) {
            c.SQLITE_LOCK_SHARED => {
                if ((locks.exclusive orelse number) != number) return c.SQLITE_BUSY;
                locks.shared |= @as(u64, 1) << number;
            },
            c.SQLITE_LOCK_RESERVED => {
                if ((locks.reserved orelse number) != number) return c.SQLITE_BUSY;
                locks.reserved = number;
            },
            else => {
                if ((locks.reserved orelse number) != number or !locks.isFree(number)) return c.SQLITE_BUSY;
                locks.exclusive = number;
            },
        }
        return c.SQLITE_OK;
    }

    fn unlock(file: [*c]c.sqlite3_file, level: c_int) callconv(.c) c_int {
        const locks = &entryOf(file).locks;
        const number: u6 = @intCast(fileOf(file).number);
        if (locks.reserved == number) locks.reserved = null;
        if (locks.exclusive == number) locks.exclusive = null;
        if (level == c.SQLITE_LOCK_NONE) locks.shared &= ~(@as(u64, 1) << number);
        return c.SQLITE_OK;
    }

    fn checkReservedLock(file: [*c]c.sqlite3_file, out: [*c]c_int) callconv(.c) c_int {
        out.* = @intFromBool(entryOf(file).locks.reserved != null);
        return c.SQLITE_OK;
    }

    fn control(_: [*c]c.sqlite3_file, _: c_int, _: ?*anyopaque) callconv(.c) c_int {
        return c.SQLITE_NOTFOUND;
    }

    fn sectorSize(_: [*c]c.sqlite3_file) callconv(.c) c_int {
        return 512;
    }

    fn characteristics(_: [*c]c.sqlite3_file) callconv(.c) c_int {
        const kept: c_int = if (current_disk.keeps_open_files) c.SQLITE_IOCAP_UNDELETABLE_WHEN_OPEN else 0;
        return kept | c.SQLITE_IOCAP_POWERSAFE_OVERWRITE | c.SQLITE_IOCAP_SUBPAGE_READ;
    }

    fn shmMap(file: [*c]c.sqlite3_file, region: c_int, size: c_int, extend: c_int, out: [*c]?*volatile anyopaque) callconv(.c) c_int {
        const entry = entryOf(file);
        if (!fileOf(file).is_mapped) {
            fileOf(file).is_mapped = true;
            entry.shared_users += 1;
        }
        const index: usize = @intCast(region);
        while (entry.shared.items.len <= index) {
            if (extend == 0) {
                out.* = null;
                return c.SQLITE_OK;
            }
            const memory = current_disk.gpa.alignedAlloc(u8, .@"16", @intCast(size)) catch return c.SQLITE_NOMEM;
            @memset(memory, 0);
            entry.shared.append(current_disk.gpa, memory) catch return c.SQLITE_NOMEM;
        }
        out.* = entry.shared.items[index].ptr;
        return c.SQLITE_OK;
    }

    fn shmLock(file: [*c]c.sqlite3_file, offset: c_int, n: c_int, flags: c_int) callconv(.c) c_int {
        const number: u6 = @intCast(fileOf(file).number);
        const slots = entryOf(file).shared_locks[@intCast(offset)..][0..@intCast(n)];
        const is_shared = flags & c.SQLITE_SHM_SHARED != 0;
        if (flags & c.SQLITE_SHM_UNLOCK != 0) {
            for (slots) |*slot| {
                slot.shared &= ~(@as(u64, 1) << number);
                if (slot.exclusive == number) slot.exclusive = null;
            }
            return c.SQLITE_OK;
        }
        for (slots) |slot| {
            if (if (is_shared) (slot.exclusive orelse number) != number else !slot.isFree(number)) return c.SQLITE_BUSY;
        }
        for (slots) |*slot| {
            if (is_shared) slot.shared |= @as(u64, 1) << number else slot.exclusive = number;
        }
        return c.SQLITE_OK;
    }

    fn shmBarrier(_: [*c]c.sqlite3_file) callconv(.c) void {}

    fn shmUnmap(file: [*c]c.sqlite3_file, _: c_int) callconv(.c) c_int {
        const entry = entryOf(file);
        if (!fileOf(file).is_mapped) return c.SQLITE_OK;
        fileOf(file).is_mapped = false;
        entry.shared_users -= 1;
        if (entry.shared_users != 0) return c.SQLITE_OK;
        for (entry.shared.items) |region| current_disk.gpa.free(region);
        entry.shared.clearRetainingCapacity();
        return c.SQLITE_OK;
    }
};

const forbidden_text = "zanzibar";
const test_key = "0123456789abcdef0123456789abcdef";

const Setup = struct {
    is_encrypted: bool,
    journal_mode: enum { delete, truncate, persist, wal },
    locking_mode: enum { normal, exclusive },
    synchronous: enum { off, normal, full, extra },
    auto_vacuum: enum { none, full, incremental },
    page_size: u32,
    /// How many pages the cache holds before a transaction writes some out.
    cache_size: u32,

    fn choose(random: std.Random, is_encrypted: bool) Setup {
        return .{
            .is_encrypted = is_encrypted,
            .journal_mode = random.enumValue(@FieldType(Setup, "journal_mode")),
            .locking_mode = random.enumValue(@FieldType(Setup, "locking_mode")),
            .synchronous = random.enumValue(@FieldType(Setup, "synchronous")),
            .auto_vacuum = random.enumValue(@FieldType(Setup, "auto_vacuum")),
            .page_size = ([_]u32{ 1024, 4096, 8192 })[random.uintLessThan(usize, 3)],
            .cache_size = ([_]u32{ 4, 20, 2000 })[random.uintLessThan(usize, 3)],
        };
    }

    fn open(setup: Setup) !sqlite.Database {
        const options: sqlite.Database.OpenOptions = .{ .vfs = "test-disk" };
        const db: sqlite.Database = if (setup.is_encrypted)
            try sqlite.encryption.open(testing.io, "test.db", test_key, options, null)
        else
            try .open("test.db", options, null);
        errdefer db.close();
        var buffer: [512]u8 = undefined;
        try db.exec(try mem.printSentinel(&buffer,
            \\PRAGMA temp_store = MEMORY;
            \\PRAGMA page_size = {d};
            \\PRAGMA auto_vacuum = {t};
            \\PRAGMA cache_size = {d};
            \\PRAGMA synchronous = {t};
            \\PRAGMA locking_mode = {t};
            \\PRAGMA wal_autocheckpoint = 40;
            \\PRAGMA journal_mode = {t};
        , .{ setup.page_size, setup.auto_vacuum, setup.cache_size, setup.synchronous, setup.locking_mode, setup.journal_mode }, 0), null);
        return db;
    }
};

/// The hash of the content after each commit, by the number of the commit.
const History = struct {
    hashes: std.ArrayList(u64) = .empty,
    /// The last commit that SQLite confirmed.
    confirmed: usize = 0,
};

fn hashContent(db: sqlite.Database) !u64 {
    var hasher: std.hash.Wyhash = .init(0);
    const rows = try db.prepare("SELECT id, body FROM item ORDER BY id", .{}, null);
    defer rows.finalize();
    while (try rows.step(null)) {
        const id = rows.getColumnInt(0);
        hasher.update(mem.asBytes(&id));
        hasher.update(try rows.getColumnBlob(1) orelse "");
    }
    return hasher.final();
}

fn readInt(db: sqlite.Database, sql: []const u8) !i64 {
    const statement = try db.prepare(sql, .{}, null);
    defer statement.finalize();
    if (!try statement.step(null)) return error.NoRow;
    return statement.getColumnInt(0);
}

fn expectWhole(db: sqlite.Database) !void {
    const statement = try db.prepare("PRAGMA integrity_check", .{}, null);
    defer statement.finalize();
    try testing.expect(try statement.step(null));
    try testing.expectEqualStrings("ok", (try statement.getColumnText(0)).?);
}

/// One transaction that changes rows at random and ends by numbering itself.
fn runTransaction(db: sqlite.Database, random: std.Random, number: usize) !void {
    try db.exec("BEGIN", null);
    errdefer db.exec("ROLLBACK", null) catch {};
    var body: [9000]u8 = undefined;
    const put = try db.prepare("INSERT INTO item (id, body) VALUES (?, ?) ON CONFLICT (id) DO UPDATE SET body = excluded.body", .{}, null);
    defer put.finalize();
    const remove = try db.prepare("DELETE FROM item WHERE id BETWEEN ?1 AND ?1 + ?2", .{}, null);
    defer remove.finalize();

    for (0..random.uintLessThan(usize, 12)) |step| {
        if (random.uintLessThan(u8, 20) == 0) try db.exec("ROLLBACK; BEGIN", null);
        const is_undone = random.uintLessThan(u8, 5) == 0;
        if (is_undone) try db.exec("SAVEPOINT try", null);
        if (random.uintLessThan(u8, 4) == 0) {
            try remove.bindInt(1, random.uintLessThan(u32, 60));
            try remove.bindInt(2, random.uintLessThan(u32, 20));
            _ = try remove.step(null);
            remove.reset();
        } else for (0..random.uintLessThan(usize, 8)) |i| {
            const len = if (random.boolean()) random.uintLessThan(usize, 200) else random.uintLessThan(usize, body.len);
            for (body[0..len], 0..) |*byte, at| byte.* = forbidden_text[(at + step + i) % forbidden_text.len];
            try put.bindInt(1, random.uintLessThan(u32, 80));
            try put.bindBlob(2, body[0..len]);
            _ = try put.step(null);
            put.reset();
        }
        if (is_undone) try db.exec("ROLLBACK TO try; RELEASE try", null);
    }
    var buffer: [64]u8 = undefined;
    try db.exec(try mem.printSentinel(&buffer, "UPDATE count SET n = {d}", .{number}, 0), null);
    try db.exec("COMMIT", null);
}

/// Runs transactions until one fails or `n` are done.
fn work(gpa: mem.Allocator, disk: *Disk, setup: Setup, random: std.Random, history: *History, n: usize) !void {
    const db = try setup.open();
    defer db.close();
    if (history.hashes.items.len == 0) {
        try history.hashes.append(gpa, 0);
        try db.exec(
            \\BEGIN;
            \\CREATE TABLE count (n INTEGER);
            \\INSERT INTO count VALUES (0);
            \\CREATE TABLE item (id INTEGER PRIMARY KEY, body BLOB);
            \\CREATE INDEX item_body ON item (length(body), substr(body, 1, 40));
            \\COMMIT;
        , null);
        history.hashes.items[0] = try hashContent(db);
        history.confirmed = 0;
    }
    for (0..n) |_| {
        const number = history.confirmed + 1;
        // A commit may be on the disk though SQLite could not confirm it, so
        // the hash is taken from a run in memory.
        const seed = random.int(u64);
        const hash = try predict(gpa, db, seed, number) orelse return error.Stopped;
        history.hashes.shrinkRetainingCapacity(number);
        try history.hashes.append(gpa, hash);
        var prng: std.Random.DefaultPrng = .init(seed);
        runTransaction(db, prng.random(), number) catch |err| {
            if (disk.isStopped()) return error.Stopped;
            // The connection goes on once there is room again.
            disk.full = .{};
            try expectState(db, history, .{ .may_lose = false });
            return err;
        };
        history.confirmed = number;
        if (random.uintLessThan(u8, 20) == 0) db.exec("PRAGMA wal_checkpoint(TRUNCATE)", null) catch {};
        if (random.uintLessThan(u8, 25) == 0) db.exec("PRAGMA incremental_vacuum", null) catch {};
        if (random.uintLessThan(u8, 25) == 0) db.exec("VACUUM", null) catch {};
        if (disk.isStopped()) return error.Stopped;
    }
}

/// The hash of the content that the transaction of `seed` will leave.
fn predict(gpa: mem.Allocator, db: sqlite.Database, seed: u64, number: usize) !?u64 {
    _ = gpa;
    const copy: sqlite.Database = try .open(":memory:", .{}, null);
    defer copy.close();
    try copy.exec("CREATE TABLE count (n INTEGER); INSERT INTO count VALUES (0); CREATE TABLE item (id INTEGER PRIMARY KEY, body BLOB)", null);
    const rows = db.prepare("SELECT id, body FROM item", .{}, null) catch return null;
    defer rows.finalize();
    const put = try copy.prepare("INSERT INTO item VALUES (?, ?)", .{}, null);
    defer put.finalize();
    while (rows.step(null) catch return null) {
        try put.bindInt(1, rows.getColumnInt(0));
        try put.bindBlob(2, try rows.getColumnBlob(1) orelse "");
        _ = try put.step(null);
        put.reset();
    }
    var prng: std.Random.DefaultPrng = .init(seed);
    try runTransaction(copy, prng.random(), number);
    return try hashContent(copy);
}

/// Checks that the database is whole and holds what one of the commits left:
/// the last confirmed one or the one under way, or an earlier one when a
/// power cut may lose some.
fn expectState(db: sqlite.Database, history: *History, options: struct { may_lose: bool }) !void {
    try expectWhole(db);
    const n: usize = @intCast(try readInt(db, "SELECT n FROM count"));
    try testing.expect(n < history.hashes.items.len);
    if (!options.may_lose) try testing.expect(n >= history.confirmed);
    try testing.expectEqual(history.hashes.items[n], try hashContent(db));
    history.confirmed = n;
}

const Trial = struct {
    seed: u64,
    is_encrypted: bool,
    kind: enum { none, kill, power_cut, full },
};

/// Works, breaks off, starts again and checks, several times on one disk.
fn runTrial(trial: Trial) !void {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(trial.seed);
    const random = prng.random();
    var disk: Disk = .{ .gpa = gpa, .random = random, .keeps_open_files = trial.seed % 2 == 0 };
    defer disk.deinit();
    try disk_vfs.register(&disk);
    if (trial.is_encrypted) disk.forbidden = forbidden_text;

    var setup: Setup = .choose(random, trial.is_encrypted);
    // SQLite promises that a power cut damages nothing in WAL mode with
    // NORMAL, and otherwise with FULL.
    if (trial.kind == .power_cut) switch (setup.synchronous) {
        .off => setup.synchronous = .full,
        .normal => if (setup.journal_mode != .wal) {
            setup.synchronous = .full;
        },
        .full, .extra => {},
    };
    errdefer std.debug.print("{any}\n{any}\n", .{ trial, setup });

    var history: History = .{};
    defer history.hashes.deinit(gpa);
    for (0..4) |_| {
        const at = disk.operations + random.uintLessThan(u64, 600);
        switch (trial.kind) {
            .none => {},
            .kill, .power_cut => disk.stop_at = at,
            .full => disk.full = .{ .from = at, .to = at + 1 + random.uintLessThan(u64, 40) },
        }
        work(gpa, &disk, setup, random, &history, 25) catch |err| switch (err) {
            error.TestUnexpectedResult, error.TestExpectedEqual => return err,
            // Nothing else may fail before the disk does.
            else => if (trial.kind == .none or disk.operations <= at) return err,
        };
        try disk.restart(if (trial.kind == .power_cut) .power_cut else .kill);

        const db = try setup.open();
        defer db.close();
        // In WAL mode with NORMAL, the next checkpoint syncs a commit. With a
        // journal that is deleted, only EXTRA syncs the directory.
        const may_lose = trial.kind == .power_cut and (setup.synchronous == .normal or
            (setup.journal_mode == .delete and setup.synchronous != .extra));
        const is_created = (readInt(db, "SELECT count(*) FROM sqlite_schema") catch |err| return err) != 0;
        if (!is_created) {
            // The first transaction was not confirmed.
            if (!may_lose) try testing.expectEqual(0, history.confirmed);
            history.confirmed = 0;
            history.hashes.clearRetainingCapacity();
            continue;
        }
        if (history.hashes.items.len == 1 and history.hashes.items[0] == 0) history.hashes.items[0] = try hashContent(db);
        try expectState(db, &history, .{ .may_lose = may_lose });
    }
    try testing.expect(!disk.has_leaked);
    try testing.expectEqual(0, disk.complaints);
}

fn runTrials(is_encrypted: bool, kind: @FieldType(Trial, "kind"), n: u64) !void {
    for (0..n) |i| try runTrial(.{ .seed = testing.random_seed +% i, .is_encrypted = is_encrypted, .kind = kind });
}

/// A debug build of SQLite takes ten times as long.
const trials = if (is_debug) 12 else 100;
const is_debug = @import("builtin").mode == .debug;

test "a plain database keeps what it is given" {
    try runTrials(false, .none, trials);
}

test "an encrypted database keeps what it is given" {
    try runTrials(true, .none, trials);
}

test "a plain database survives a killed process" {
    try runTrials(false, .kill, trials);
}

test "an encrypted database survives a killed process" {
    try runTrials(true, .kill, trials);
}

test "a plain database survives a power cut" {
    try runTrials(false, .power_cut, trials);
}

test "an encrypted database survives a power cut" {
    try runTrials(true, .power_cut, trials);
}

test "a plain database survives a full disk" {
    try runTrials(false, .full, trials);
}

test "an encrypted database survives a full disk" {
    try runTrials(true, .full, trials);
}

/// Opens "test.db" on the disk that `disk_vfs` serves.
fn openOnDisk(is_encrypted: bool) !sqlite.Database {
    const options: sqlite.Database.OpenOptions = .{ .vfs = "test-disk" };
    if (is_encrypted) return sqlite.encryption.open(testing.io, "test.db", test_key, options, null);
    const db: sqlite.Database = try .open("test.db", options, null);
    var reserved_bytes: c_int = 48;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_file_control(db.handle, "main", c.SQLITE_FCNTL_RESERVE_BYTES, &reserved_bytes));
    return db;
}

/// The hash of what is in the table and in its index, or the failure that
/// reading them ends with.
fn readAll(db: sqlite.Database) !u64 {
    var hasher: std.hash.Wyhash = .init(try hashContent(db));
    const entries = try db.prepare("SELECT id, substr(body, 1, 40) FROM item INDEXED BY item_body WHERE substr(body, 1, 40) >= '' ORDER BY 2", .{}, null);
    defer entries.finalize();
    while (try entries.step(null)) {
        const id = entries.getColumnInt(0);
        hasher.update(mem.asBytes(&id));
        hasher.update(try entries.getColumnBlob(1) orelse "");
    }
    return hasher.final();
}

const small_database =
    \\PRAGMA page_size = 1024;
    \\BEGIN;
    \\CREATE TABLE item (id INTEGER PRIMARY KEY, body BLOB);
    \\CREATE INDEX item_body ON item (substr(body, 1, 40));
    \\INSERT INTO item (body) VALUES (hex(zeroblob(1500))), ('zanzibar'), (hex(randomblob(700)));
    \\INSERT INTO item (body) VALUES (hex(randomblob(600))), (hex(randomblob(800))), (hex(randomblob(900)));
    \\INSERT INTO item (body) VALUES (hex(randomblob(20))), (hex(randomblob(30))), (hex(randomblob(40)));
    \\INSERT INTO item (body) VALUES (hex(randomblob(700)));
    \\COMMIT;
;

test "an encrypted database loses nothing to a write that fails" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    for ([_][:0]const u8{ "DELETE", "TRUNCATE", "PERSIST", "WAL" }) |mode| for ([_][:0]const u8{ "COMMIT", "ROLLBACK" }) |end| {
        var disk: Disk = .{ .gpa = gpa, .random = prng.random() };
        defer disk.deinit();
        try disk_vfs.register(&disk);
        const db = try openOnDisk(true);
        defer db.close();
        try db.exec(small_database, null);
        var sql: [200]u8 = undefined;
        try db.exec(try mem.printSentinel(&sql, "PRAGMA journal_mode = {s}; PRAGMA synchronous = FULL; PRAGMA wal_autocheckpoint = 5", .{mode}, 0), null);

        var failures: usize = 0;
        var late_failures: usize = 0;
        for (0..1000) |step| {
            // With all pages in the cache, SQLite syncs the journal once. A
            // journal that it keeps then has old records at other places
            // than the new ones.
            try db.exec("PRAGMA cache_size = 100; UPDATE item SET body = hex(randomblob(900)); PRAGMA cache_size = 2", null);
            const expected = try readAll(db);
            const failing = disk.operations + step;
            disk.full = .{ .from = failing, .to = failing + 1 };
            const result = db.exec(try mem.printSentinel(&sql, "BEGIN; UPDATE item SET body = hex(randomblob(900)); INSERT OR REPLACE INTO item VALUES (2, '{d}'); {s}", .{ step, end }, 0), null);
            const is_done = disk.operations <= failing;
            disk.full = .{};
            if (result) |_| {} else |_| {
                failures += 1;
                db.exec("ROLLBACK", null) catch {};
            }
            const found = try readAll(db);
            if (found != expected) {
                try testing.expectEqualStrings("COMMIT", end);
                try testing.expectEqual(@as(i64, @intCast(step)), try readInt(db, "SELECT CAST(body AS INTEGER) FROM item WHERE id = 2"));
                if (std.meta.isError(result)) late_failures += 1;
            }
            if (is_done) break;
        } else return error.TestUnexpectedResult;
        try testing.expect(failures > 10);
        try testing.expectEqual(0, disk.complaints);
        // The last sync of a commit comes after the point of no return.
        try testing.expect(late_failures <= 1);
    };
}

fn expectDamage(db: sqlite.Database) !void {
    try testing.expectError(error.InputOutput, readAll(db));
    try testing.expectEqual(.io_error_data, db.getExtendedErrorCode());
}

test "damage: each changed byte of the database is found" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    var disk: Disk = .{ .gpa = gpa, .random = prng.random() };
    defer disk.deinit();
    try disk_vfs.register(&disk);

    const expected = expected: {
        const db = try openOnDisk(true);
        defer db.close();
        try db.exec(small_database, null);
        break :expected try readAll(db);
    };
    const bytes = disk.files.get("test.db").?.current.items;
    try testing.expect(bytes.len >= 8 * 1024);
    for (bytes, 0..) |*byte, i| {
        // Each damaged page takes a pause to read, so a debug build looks
        // at some of the bytes.
        if (is_debug and i >= 48 and prng.random().uintLessThan(u8, 10) != 0) continue;
        byte.* ^= @as(u8, 1) << @intCast(i % 8);
        defer byte.* ^= @as(u8, 1) << @intCast(i % 8);
        const db = openOnDisk(true) catch |err| {
            // The first bytes tell what the file is and check the key.
            try testing.expect(i < 16);
            try testing.expect(err == error.WrongKey or err == error.NotADatabase);
            continue;
        };
        defer db.close();
        try expectDamage(db);
    }
    const db = try openOnDisk(true);
    defer db.close();
    try testing.expectEqual(expected, try readAll(db));
}

test "damage: a page opens only in its own place" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    var disk: Disk = .{ .gpa = gpa, .random = prng.random() };
    defer disk.deinit();
    try disk_vfs.register(&disk);
    for (0..2) |_| {
        // The second time round, the pages come from another database with
        // the same key.
        const earlier = if (disk.files.get("test.db")) |entry| try gpa.dupe(u8, entry.current.items) else null;
        defer if (earlier) |pages| gpa.free(pages);
        if (disk.files.get("test.db")) |entry| entry.is_deleted = true;
        {
            const db = try openOnDisk(true);
            defer db.close();
            try db.exec(small_database, null);
        }
        const bytes = disk.files.get("test.db").?.current.items;
        const pages: []u8 = earlier orelse bytes;
        for (1..bytes.len / 1024) |i| {
            const from = if (earlier == null) i % (bytes.len / 1024 - 1) + 1 else i;
            const saved: [1024]u8 = bytes[i * 1024 ..][0..1024].*;
            const other: [1024]u8 = pages[from * 1024 ..][0..1024].*;
            bytes[i * 1024 ..][0..1024].* = other;
            defer bytes[i * 1024 ..][0..1024].* = saved;
            const db = try openOnDisk(true);
            defer db.close();
            try expectDamage(db);
        }
    }
}

test "damage: each changed byte of the write-ahead log is found, or ends it" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    var disk: Disk = .{ .gpa = gpa, .random = prng.random() };
    defer disk.deinit();
    try disk_vfs.register(&disk);

    const db = try openOnDisk(true);
    defer db.close();
    try db.exec("PRAGMA page_size = 1024; PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0", null);
    // The content after each transaction in the log.
    var states: [5]u64 = undefined;
    try db.exec(small_database, null);
    for (&states, 0..) |*state, i| {
        if (i != 0) try db.exec("INSERT INTO item (body) VALUES (hex(randomblob(500)))", null);
        state.* = try readAll(db);
    }

    // The connection knows where each frame is and reads it by its place.
    const log = disk.files.get("test.db-wal").?.current.items;
    var i: usize = 32;
    while (i < log.len) : (i += if (testing.random_seed % 2 == 0) 13 else 17) {
        log[i] ^= 0x10;
        defer log[i] ^= 0x10;
        const other = try openOnDisk(true);
        defer other.close();
        const found = readAll(other) catch |err| {
            try testing.expectEqual(error.InputOutput, err);
            continue;
        };
        // A later frame took the place of the changed one.
        try testing.expectEqual(states[4], found);
    }

    // After a crash SQLite reads the log from its start.
    const main = disk.files.get("test.db").?;
    const saved_log = try gpa.dupe(u8, log);
    defer gpa.free(saved_log);
    const saved_main = try gpa.dupe(u8, main.current.items);
    defer gpa.free(saved_main);
    var crashed: Disk = .{ .gpa = gpa, .random = prng.random() };
    defer crashed.deinit();
    i = 0;
    while (i < log.len) : (i += if (i < 32 + 24) 1 else 101) {
        try disk_vfs.register(&crashed);
        defer disk_vfs.register(&disk) catch unreachable;
        try crashed.putFile("test.db", saved_main);
        try crashed.putFile("test.db-wal", saved_log);
        crashed.files.get("test.db-wal").?.current.items[i] ^= 0x10;
        const other = try openOnDisk(true);
        defer other.close();
        const found = readAll(other) catch |err| switch (err) {
            // The log is not one of this format any more, or it ends before
            // the transaction that made the table.
            error.CannotOpen => {
                try testing.expect(i < 32);
                continue;
            },
            error.SqlLogic => continue,
            else => return err,
        };
        try testing.expect(mem.findScalar(u64, &states, found) != null);
    }
}

test "damage: a frame opens only in its own log" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    var disk: Disk = .{ .gpa = gpa, .random = prng.random() };
    defer disk.deinit();
    try disk_vfs.register(&disk);
    const db = try openOnDisk(true);
    defer db.close();
    try db.exec(
        \\PRAGMA journal_mode = WAL;
        \\CREATE TABLE a (n INTEGER);
        \\INSERT INTO a VALUES (0);
        \\CREATE TABLE b (n INTEGER);
        \\INSERT INTO b VALUES (0);
        \\PRAGMA wal_checkpoint(TRUNCATE);
        \\UPDATE a SET n = 1;
    , null);
    const log = disk.files.get("test.db-wal").?;
    const earlier = try gpa.dupe(u8, log.current.items);
    defer gpa.free(earlier);
    try db.exec("PRAGMA wal_checkpoint(TRUNCATE); UPDATE b SET n = 1", null);
    try testing.expectEqual(earlier.len, log.current.items.len);
    @memcpy(log.current.items[32..], earlier[32..]);
    const other = try openOnDisk(true);
    defer other.close();
    try testing.expectError(error.InputOutput, readInt(other, "SELECT n FROM b"));
    try testing.expectEqual(.io_error_data, other.getExtendedErrorCode());
}

test "damage: each changed byte of the rollback journal is found" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    var disk: Disk = .{ .gpa = gpa, .random = prng.random() };
    defer disk.deinit();
    try disk_vfs.register(&disk);

    // A transaction that has written to the database when the process dies.
    const expected = expected: {
        const db = try openOnDisk(true);
        defer db.close();
        try db.exec(small_database, null);
        const expected = try readAll(db);
        try db.exec("PRAGMA synchronous = FULL; PRAGMA cache_size = 2; BEGIN; UPDATE item SET body = hex(randomblob(900)); DELETE FROM item WHERE id = 2", null);
        try db.exec("SELECT sum(length(body)) FROM item", null);
        disk.stop_at = disk.operations;
        break :expected expected;
    };
    try disk.restart(.kill);
    const saved_journal = try gpa.dupe(u8, disk.files.get("test.db-journal").?.current.items);
    defer gpa.free(saved_journal);
    const saved_main = try gpa.dupe(u8, disk.files.get("test.db").?.current.items);
    defer gpa.free(saved_main);

    var changed: usize = 0;
    for (0..saved_journal.len + 1) |i| {
        try disk.putFile("test.db", saved_main);
        try disk.putFile("test.db-journal", saved_journal);
        if (i < saved_journal.len) disk.files.get("test.db-journal").?.current.items[i] ^= 0x04;
        const db = try openOnDisk(true);
        defer db.close();
        const found = readAll(db) catch |err| {
            try testing.expect(i < saved_journal.len);
            try testing.expect(err == error.InputOutput or err == error.CannotOpen);
            changed += 1;
            continue;
        };
        // The rest of a header is not used, nor are the records that the
        // process had not synced.
        try testing.expectEqual(expected, found);
    }
    try testing.expect(changed > 1000);
}

test "damage: a rollback that meets a changed byte leaves no wrong data" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    var disk: Disk = .{ .gpa = gpa, .random = prng.random() };
    defer disk.deinit();
    try disk_vfs.register(&disk);

    const db = try openOnDisk(true);
    defer db.close();
    try db.exec(small_database, null);
    try db.exec("PRAGMA synchronous = FULL; PRAGMA cache_size = 2", null);
    const expected = try readAll(db);
    var failures: usize = 0;
    for (0..60) |_| {
        // The small cache makes SQLite write to the database before the end
        // of the transaction.
        try db.exec("BEGIN; UPDATE item SET body = hex(randomblob(900)); DELETE FROM item WHERE id = 2", null);
        const journal = disk.files.get("test.db-journal").?.current.items;
        const i = prng.random().uintLessThan(usize, journal.len);
        journal[i] ^= 0x04;
        // SQLite reports a rollback that failed at the next read.
        try db.exec("ROLLBACK", null);
        if (readAll(db)) |found| {
            try testing.expectEqual(expected, found);
        } else |err| {
            try testing.expectEqual(error.InputOutput, err);
            failures += 1;
        }
        // The journal is then still there, and the right byte in it brings
        // everything back.
        if (disk.files.get("test.db-journal")) |entry| {
            if (!entry.is_deleted) entry.current.items[i] ^= 0x04;
        }
        try testing.expectEqual(expected, try readAll(db));
    }
    try testing.expect(failures > 0);
}

test "damage: a rollback checks each byte of a journal's headers" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    var disk: Disk = .{ .gpa = gpa, .random = prng.random() };
    defer disk.deinit();
    try disk_vfs.register(&disk);

    const db = try openOnDisk(true);
    defer db.close();
    try db.exec("PRAGMA journal_mode = PERSIST", null);
    try db.exec(small_database, null);
    const expected = try readAll(db);
    // SQLite writes one header without syncs, and else one after each sync.
    for ([_][:0]const u8{ "PRAGMA synchronous = OFF", "PRAGMA synchronous = FULL" }) |pragma| {
        try db.exec(pragma, null);
        var failures: usize = 0;
        for (0..2) |sector| for (0..85) |i| {
            try db.exec("BEGIN; UPDATE item SET body = hex(randomblob(900))", null);
            try testing.expectEqual(c.SQLITE_OK, c.sqlite3_db_cacheflush(db.handle));
            const journal = disk.files.get("test.db-journal").?.current.items;
            const headers = [_]usize{ 0, mem.findLast(u8, journal, "\x00ZS1jrnl").? };
            journal[headers[sector] + i] ^= 0x04;
            try db.exec("ROLLBACK", null);
            if (readAll(db)) |found| {
                try testing.expectEqual(expected, found);
            } else |err| {
                try testing.expectEqual(error.InputOutput, err);
                failures += 1;
                // The right byte brings everything back.
                journal[headers[sector] + i] ^= 0x04;
            }
            try testing.expectEqual(expected, try readAll(db));
        };
        try testing.expectEqual(2 * 85, failures);
    }
}

const Damage = union(enum) {
    /// The offset of a changed byte.
    byte: usize,
    /// The size of a file that was cut short.
    size: usize,
};

/// Reads a number from a copy of the files as a crash leaves them, with
/// `damage` in the file `name`. Returns null when SQLite finds that.
fn readAfterCrash(disk: *Disk, is_encrypted: bool, name: []const u8, damage: Damage, sql: []const u8) !?i64 {
    var crashed: Disk = .{ .gpa = disk.gpa, .random = disk.random };
    defer crashed.deinit();
    try disk_vfs.register(&crashed);
    defer disk_vfs.register(disk) catch unreachable;
    for ([_][]const u8{ "test.db", name }) |file| try crashed.putFile(file, disk.files.get(file).?.current.items);
    const current = &crashed.files.get(name).?.current;
    switch (damage) {
        .byte => |offset| current.items[offset] ^= 0x10,
        .size => |size| current.shrinkRetainingCapacity(size),
    }
    const db = try openOnDisk(is_encrypted);
    defer db.close();
    return readInt(db, sql) catch |err| switch (err) {
        error.InputOutput => null,
        else => return err,
    };
}

test "damage: after a crash a damaged log or journal ends at the damage, or is reported" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const modes = [_][:0]const u8{ "FULL", "NORMAL", "OFF" };
    // The records before SQLite first writes its small cache out, each a
    // number, a page and a checksum.
    const record_count = 3;
    const record_len = 4 + 1024 + 4;
    const damages = [_]Damage{
        // SQLite's checksum of a record covers every 200th byte of the page.
        .{ .byte = 4 + 424 },
        .{ .byte = 4 + 425 },
        .{ .byte = prng.random().uintLessThan(usize, record_len) },
        .{ .size = 0 },
        .{ .size = 2 },
        .{ .size = 4 + 500 },
    };
    // What a plain and an encrypted database hold afterwards.
    var from_log: [2][4]?i64 = undefined;
    var from_journal: [2][modes.len][damages.len][record_count]?i64 = undefined;
    for ([_]bool{ false, true }, &from_log, &from_journal) |is_encrypted, *log_results, *journal_results| {
        var disk: Disk = .{ .gpa = gpa, .random = prng.random() };
        defer disk.deinit();
        try disk_vfs.register(&disk);
        const db = try openOnDisk(is_encrypted);
        defer db.close();
        try db.exec(
            \\PRAGMA page_size = 1024;
            \\PRAGMA journal_mode = WAL;
            \\PRAGMA wal_autocheckpoint = 0;
            \\CREATE TABLE a (n INTEGER);
            \\CREATE TABLE b (n INTEGER);
            \\CREATE TABLE d (n INTEGER);
            \\INSERT INTO a VALUES (100);
            \\INSERT INTO b VALUES (0);
            \\INSERT INTO d VALUES (0);
            \\PRAGMA wal_checkpoint(TRUNCATE);
            \\BEGIN;
            \\UPDATE a SET n = 90;
            \\UPDATE b SET n = 10;
            \\COMMIT;
            \\BEGIN;
            \\UPDATE a SET n = 50;
            \\UPDATE d SET n = 40;
            \\COMMIT;
            \\PRAGMA wal_checkpoint(PASSIVE);
        , null);
        for (log_results, 0..) |*found, frame| {
            const offset = 32 + frame * (24 + 1024) + 24 + 500;
            found.* = try readAfterCrash(&disk, is_encrypted, "test.db-wal", .{ .byte = offset }, "SELECT (SELECT n FROM a) + (SELECT n FROM b) + (SELECT n FROM d)");
        }

        try db.exec(
            \\PRAGMA journal_mode = DELETE;
            \\CREATE TABLE item (id INTEGER PRIMARY KEY, body TEXT);
            \\WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 60)
            \\INSERT INTO item SELECT i, 'old' || hex(zeroblob(200)) FROM n;
            \\PRAGMA cache_size = 12;
        , null);
        for (modes, journal_results) |mode, *results| {
            var pragma: [64]u8 = undefined;
            try db.exec(try mem.printSentinel(&pragma, "PRAGMA synchronous = {s}", .{mode}, 0), null);
            try db.exec("BEGIN; UPDATE item SET body = 'new' || substr(body, 4)", null);
            for (damages, results) |damage, *of_records| for (of_records, 0..) |*found, i| {
                const start = 512 + i * record_len;
                found.* = try readAfterCrash(&disk, is_encrypted, "test.db-journal", switch (damage) {
                    .byte => |offset| .{ .byte = start + offset },
                    .size => |size| .{ .size = start + size },
                }, "SELECT count(*) FROM item WHERE body LIKE 'new%'");
            };
            try db.exec("ROLLBACK", null);
        }
    }

    // Every transaction left a sum of 100. The log ends at the changed frame,
    // and the pages that a checkpoint had copied from later frames stay.
    try testing.expectEqualSlices(?i64, &from_log[0], &from_log[1]);
    try testing.expect(mem.findScalar(?i64, &from_log[1], 140) != null);
    // The rollback ends at the damaged record. An encrypted database reports
    // it when the record was synced before SQLite counted it.
    for (from_journal[0], from_journal[1], modes) |plain, encrypted, mode| {
        const stops = plain[0];
        try testing.expect(stops[0].? > 0);
        for (encrypted) |found| {
            const is_reported = mem.eql(u8, mode, "FULL");
            try testing.expectEqual(if (is_reported) @as([record_count]?i64, @splat(null)) else stops, found);
        }
        // A plain database does not see most bytes, and puts the page back
        // with the changed one.
        try testing.expectEqual(@as([record_count]?i64, @splat(0)), plain[1]);
        for (plain[3..]) |found| try testing.expectEqual(stops, found);
    }
}

test "damage: the journal of another database is found" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    var disk: Disk = .{ .gpa = gpa, .random = prng.random() };
    defer disk.deinit();
    try disk_vfs.register(&disk);

    // A transaction that makes a database leaves no record in its journal,
    // so the header alone says that the file was empty before.
    const journal = journal: {
        const db = try openOnDisk(true);
        defer db.close();
        try db.exec("PRAGMA cache_size = 2; BEGIN; CREATE TABLE other (body BLOB); INSERT INTO other VALUES (zeroblob(90000))", null);
        const journal = try gpa.dupe(u8, disk.files.get("test.db-journal").?.current.items);
        errdefer gpa.free(journal);
        try db.exec("ROLLBACK", null);
        break :journal journal;
    };
    defer gpa.free(journal);
    const expected = expected: {
        const db = try openOnDisk(true);
        defer db.close();
        try db.exec(small_database, null);
        break :expected try readAll(db);
    };
    try disk.putFile("test.db-journal", journal);
    {
        const db = try openOnDisk(true);
        defer db.close();
        try testing.expectError(error.InputOutput, readAll(db));
    }
    _ = disk_vfs.delete(null, "test.db-journal", 0);
    const db = try openOnDisk(true);
    defer db.close();
    try testing.expectEqual(expected, try readAll(db));
}

test "an encrypted database reads a journal's header again when a write to it was half done" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    var disk: Disk = .{ .gpa = gpa, .random = prng.random() };
    defer disk.deinit();
    try disk_vfs.register(&disk);
    const db = try openOnDisk(true);
    defer db.close();
    try db.exec(small_database, null);
    const expected = try readAll(db);
    try db.exec("PRAGMA cache_size = 2; BEGIN; UPDATE item SET body = hex(randomblob(900))", null);
    // One read looks for a journal to roll back, and the next begins to.
    for (0..2) |at| {
        var crashed: Disk = .{ .gpa = gpa, .random = disk.random, .torn_read_at = at };
        defer crashed.deinit();
        try disk_vfs.register(&crashed);
        defer disk_vfs.register(&disk) catch unreachable;
        for ([_][]const u8{ "test.db", "test.db-journal" }) |name| {
            try crashed.putFile(name, disk.files.get(name).?.current.items);
        }
        const other = try openOnDisk(true);
        defer other.close();
        try testing.expectEqual(expected, try readAll(other));
        try testing.expectEqual(null, crashed.torn_read_at);
        try testing.expectEqual(0, crashed.complaints);
    }
}

test "damage: a read that ends early is an error" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    var disk: Disk = .{ .gpa = gpa, .random = prng.random() };
    defer disk.deinit();
    try disk_vfs.register(&disk);
    for ([_][:0]const u8{ "PRAGMA journal_mode = DELETE", "PRAGMA journal_mode = WAL" }) |mode| {
        const db = try openOnDisk(true);
        defer db.close();
        try db.exec("PRAGMA wal_autocheckpoint = 0", null);
        try db.exec(mode, null);
        try db.exec("DROP TABLE IF EXISTS item", null);
        try db.exec(small_database, null);
        const expected = try readAll(db);
        var failed: usize = 0;
        for (0..200) |i| {
            disk.short_read_at = i;
            defer disk.short_read_at = null;
            const other = openOnDisk(true) catch {
                failed += 1;
                continue;
            };
            defer other.close();
            const found = readAll(other) catch {
                failed += 1;
                continue;
            };
            try testing.expectEqual(expected, found);
        }
        try testing.expect(failed > 5);
        try testing.expectEqual(expected, try readAll(db));
    }
}

test "damage: a crash may leave anything in a free page" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    for ([_]struct { mode: []const u8, is_checkpointed: bool }{
        .{ .mode = "DELETE", .is_checkpointed = true },
        .{ .mode = "PERSIST", .is_checkpointed = true },
        .{ .mode = "WAL", .is_checkpointed = true },
        // A crash in the middle of a checkpoint.
        .{ .mode = "WAL", .is_checkpointed = false },
    }) |case| {
        // How many leaves the first trunk page of the freelist has depends
        // on this. A transaction may use them all and then the trunk page.
        const row_count = random.intRangeAtMost(u16, 330, 420);
        // A plain database made in the same way has the same free pages.
        var free_pages: std.ArrayList(u32) = .empty;
        defer free_pages.deinit(gpa);
        for ([_]bool{ false, true }) |is_encrypted| {
            var disk: Disk = .{ .gpa = gpa, .random = random };
            defer disk.deinit();
            try disk_vfs.register(&disk);
            const db = try openOnDisk(is_encrypted);
            defer db.close();
            try db.exec("PRAGMA page_size = 1024", null);
            var setup: [400]u8 = undefined;
            try db.exec(try mem.printSentinel(&setup,
                \\PRAGMA journal_mode = {s};
                \\PRAGMA wal_autocheckpoint = 0;
                \\CREATE TABLE item (id INTEGER PRIMARY KEY, body BLOB);
                \\WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < {d})
                \\INSERT INTO item (id, body) SELECT i, zeroblob(2900) FROM n;
                \\DELETE FROM item WHERE id > 20;
                \\PRAGMA wal_checkpoint(TRUNCATE);
            , .{ case.mode, row_count }, 0), null);
            const entry = disk.files.get("test.db").?;
            if (!is_encrypted) {
                const bytes = entry.current.items;
                var trunk = mem.readInt(u32, bytes[32..36], .big);
                while (trunk != 0) {
                    const page = bytes[(trunk - 1) * 1024 ..][0..1024];
                    for (0..mem.readInt(u32, page[4..8], .big)) |i| {
                        try free_pages.append(gpa, mem.readInt(u32, page[8 + i * 4 ..][0..4], .big));
                    }
                    trunk = mem.readInt(u32, page[0..4], .big);
                }
                try testing.expect(free_pages.items.len > 800);
                continue;
            }
            for (free_pages.items) |number| entry.current.items[(number - 1) * 1024 + 100] ^= 1;
            if (!case.is_checkpointed) {
                // Each page that the log holds may be torn in the file.
                try db.exec("INSERT INTO item (id, body) VALUES (999, zeroblob(9000)); DELETE FROM item WHERE id = 999", null);
                const log = disk.files.get("test.db-wal").?.current.items;
                var offset: usize = 32;
                while (offset < log.len) : (offset += 24 + 1024) {
                    const number = mem.readInt(u32, log[offset..][0..4], .big);
                    random.bytes(entry.current.items[(number - 1) * 1024 ..][0..1024][24..]);
                }
            }

            // A backup copies the free pages too. A new connection has none
            // of them in its cache.
            const before = try hashContent(db);
            {
                const source = try openOnDisk(true);
                defer source.close();
                const copy: sqlite.Database = try .open(":memory:", .{}, null);
                defer copy.close();
                const backup = c.sqlite3_backup_init(copy.handle, "main", source.handle, "main") orelse return error.TestUnexpectedResult;
                try testing.expectEqual(c.SQLITE_DONE, c.sqlite3_backup_step(backup, -1));
                try testing.expectEqual(c.SQLITE_OK, c.sqlite3_backup_finish(backup));
                try testing.expectEqual(before, try hashContent(copy));
            }

            // A page is used and freed before SQLite writes it. Reading the
            // table drops it from the cache, and it is used again.
            for (0..40) |round| {
                var sql: [160]u8 = undefined;
                try db.exec(try mem.printSentinel(&sql, "PRAGMA cache_size = {d}; BEGIN", .{random.intRangeAtMost(u8, 2, 14)}, 0), null);
                for (0..random.intRangeAtMost(u8, 1, 30)) |i| switch (random.uintLessThan(u8, 4)) {
                    0, 1 => {
                        const id: usize = 1000 + round * 100 + i;
                        try db.exec(try mem.printSentinel(&sql, "INSERT INTO item (id, body) VALUES ({d}, zeroblob({d}))", .{
                            id, random.uintLessThan(u32, 9000),
                        }, 0), null);
                    },
                    2 => try db.exec(try mem.printSentinel(&sql, "DELETE FROM item WHERE id IN (SELECT id FROM item WHERE id >= 1000 ORDER BY id DESC LIMIT {d})", .{
                        random.intRangeAtMost(u8, 1, 3),
                    }, 0), null),
                    else => _ = try readInt(db, try mem.printSentinel(&sql, "SELECT sum(length(CAST(body AS TEXT))) FROM (SELECT body FROM item LIMIT {d})", .{
                        random.intRangeAtMost(u8, 1, 20),
                    }, 0)),
                };
                try db.exec("DELETE FROM item WHERE id >= 1000", null);
                try db.exec(if (random.boolean()) "COMMIT" else "ROLLBACK", null);
                try testing.expectEqual(before, try hashContent(db));
            }
            try expectWhole(db);
        }
    }
}

test "damage: a file that is cut short is found" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    var disk: Disk = .{ .gpa = gpa, .random = prng.random() };
    defer disk.deinit();
    try disk_vfs.register(&disk);
    {
        const db = try openOnDisk(true);
        defer db.close();
        try db.exec(small_database, null);
    }
    const saved = try gpa.dupe(u8, disk.files.get("test.db").?.current.items);
    defer gpa.free(saved);
    var len: usize = 1;
    while (len < saved.len) : (len += 97) {
        try disk.putFile("test.db", saved[0..len]);
        const db = openOnDisk(true) catch |err| {
            try testing.expect(len < 16);
            try testing.expectEqual(error.NotADatabase, err);
            continue;
        };
        defer db.close();
        // SQLite itself may see that pages are missing.
        try testing.expect(if (readAll(db)) |_| false else |err| err == error.InputOutput or err == error.Corrupt);
    }
}

test "damage: a page that the end of the file cut off is found" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    var disk: Disk = .{ .gpa = gpa, .random = prng.random() };
    defer disk.deinit();
    try disk_vfs.register(&disk);
    const db = try openOnDisk(true);
    defer db.close();
    // The log knows the number of the pages, so SQLite does not see that the
    // file is too short. The last pages of the file are one long value.
    try db.exec(
        \\PRAGMA page_size = 1024;
        \\PRAGMA journal_mode = WAL;
        \\PRAGMA wal_autocheckpoint = 0;
        \\CREATE TABLE note (body BLOB);
        \\CREATE TABLE item (body BLOB);
        \\INSERT INTO item VALUES (randomblob(9000));
        \\PRAGMA wal_checkpoint(TRUNCATE);
        \\INSERT INTO note VALUES (1);
    , null);
    const size = disk.files.get("test.db").?.current.items.len;
    const log = disk.files.get("test.db-wal").?.current.items;
    for (1..8) |cut| for ([_][:0]const u8{ "BEGIN", "BEGIN; INSERT INTO note VALUES (2)" }) |begin| {
        var short: Disk = .{ .gpa = gpa, .random = disk.random };
        defer short.deinit();
        try disk_vfs.register(&short);
        defer disk_vfs.register(&disk) catch unreachable;
        try short.putFile("test.db", disk.files.get("test.db").?.current.items[0 .. size - cut * 1024]);
        try short.putFile("test.db-wal", log);
        const other = try openOnDisk(true);
        defer other.close();
        try other.exec(begin, null);
        try testing.expectError(error.InputOutput, readInt(other, "SELECT sum(length(hex(body))) FROM item"));
    };
}

test "an encrypted database reads a page that it never wrote" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    for ([_][:0]const u8{ "DELETE", "PERSIST", "WAL" }) |mode| for ([_]bool{ true, false }) |is_new| {
        for (0..if (is_debug) 5 else 40) |_| {
            var disk: Disk = .{ .gpa = gpa, .random = random };
            defer disk.deinit();
            try disk_vfs.register(&disk);
            const db = try openOnDisk(true);
            defer db.close();
            var sql: [160]u8 = undefined;
            try db.exec(try mem.printSentinel(&sql, "PRAGMA page_size = 1024; PRAGMA journal_mode = {s}", .{mode}, 0), null);
            const create = "CREATE TABLE item (id INTEGER PRIMARY KEY, body BLOB)";
            if (!is_new) try db.exec(create ++ "; INSERT INTO item VALUES (0, zeroblob(9000))", null);
            try db.exec(try mem.printSentinel(&sql, "PRAGMA cache_size = {d}; BEGIN", .{random.intRangeAtMost(u8, 2, 14)}, 0), null);
            if (is_new) try db.exec(create ++ "; INSERT INTO item VALUES (0, zeroblob(9000))", null);
            // SQLite frees a page before it wrote it, drops it from its small
            // cache, and reads it when it takes it again.
            for (1..60) |id| {
                try db.exec(try mem.printSentinel(&sql, "INSERT INTO item VALUES ({d}, zeroblob({d}))", .{ id, random.uintLessThan(u32, 9000) }, 0), null);
                if (random.boolean()) try db.exec(try mem.printSentinel(&sql, "DELETE FROM item WHERE id = {d}", .{random.intRangeAtMost(usize, 1, id)}, 0), null);
                try testing.expectEqual(18000, try readInt(db, "SELECT length(hex(body)) FROM item WHERE id = 0"));
            }
            try db.exec("COMMIT", null);
            try expectWhole(db);
            try testing.expectEqual(0, disk.complaints);
        }
    };
}

test "an encrypted database outlives an attempt to create it" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const begin = "PRAGMA cache_size = 2; BEGIN; CREATE TABLE a (body BLOB); INSERT INTO a VALUES (zeroblob(90000))";
    for ([_][:0]const u8{ "DELETE", "TRUNCATE", "PERSIST" }) |mode| for ([_]bool{ false, true }) |keeps_open_files| {
        var finished = false;
        var at: u64 = 0;
        while (!finished) : (at += 1) {
            var disk: Disk = .{ .gpa = gpa, .random = prng.random(), .keeps_open_files = keeps_open_files };
            defer disk.deinit();
            try disk_vfs.register(&disk);
            var connections: [2]sqlite.Database = undefined;
            for (&connections) |*db| {
                db.* = try openOnDisk(true);
                var pragma: [64]u8 = undefined;
                try db.exec(try mem.printSentinel(&pragma, "PRAGMA journal_mode = {s}", .{mode}, 0), null);
            }
            defer for (connections) |db| db.close();

            // The disk is full from one operation on. The first connection
            // draws a salt that never gets into the database, and a header
            // of a journal that SQLite keeps may have it still.
            disk.full = .{ .from = disk.operations + at };
            finished = if (attempt(connections[0], begin)) |_| true else |_| false;
            disk.full = .{};
            if (finished) break;
            connections[0].exec("ROLLBACK", null) catch {};
            // The last step of a commit may fail when the database is there.
            if (try readInt(connections[0], "SELECT count(*) FROM sqlite_schema") != 0) continue;

            // A crash of the second leaves a journal with another salt.
            if (at % 2 == 0) {
                try connections[1].exec(begin, null);
                const main = try gpa.dupe(u8, disk.files.get("test.db").?.current.items);
                defer gpa.free(main);
                const journal = try gpa.dupe(u8, disk.files.get("test.db-journal").?.current.items);
                defer gpa.free(journal);
                try connections[1].exec("ROLLBACK", null);
                try disk.putFile("test.db", main);
                try disk.putFile("test.db-journal", journal);
                try testing.expectEqual(0, try readInt(connections[0], "SELECT count(*) FROM sqlite_schema"));
            }

            // The other connection may keep its cache, since the count of the
            // changes is the same as in the first attempt. SQLite does the
            // same with a plain database.
            const writer = connections[(at / 2) % 2];
            try attempt(writer, begin);
            const reader = try openOnDisk(true);
            defer reader.close();
            for ([_]sqlite.Database{ writer, reader }) |db| {
                try expectWhole(db);
                try testing.expectEqual(90000, try readInt(db, "SELECT length(body) FROM a"));
            }
            try testing.expectEqual(0, disk.complaints);
        }
        try testing.expect(at > 10);
    };
}

fn attempt(db: sqlite.Database, begin: [:0]const u8) !void {
    try db.exec(begin, null);
    try db.exec("COMMIT", null);
}

/// Two connections in one log, of which one starts the log again while the
/// other knows its frames.
fn expectSharedLog(is_encrypted: bool) !void {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    var disk: Disk = .{ .gpa = gpa, .random = prng.random() };
    defer disk.deinit();
    try disk_vfs.register(&disk);
    {
        const writer = try openOnDisk(is_encrypted);
        try writer.exec(
            \\PRAGMA journal_mode = WAL;
            \\CREATE TABLE a (n INTEGER);
            \\INSERT INTO a VALUES (0);
            \\CREATE TABLE b (n INTEGER);
            \\INSERT INTO b VALUES (0);
        , null);
        const reader = try openOnDisk(is_encrypted);
        try writer.exec("PRAGMA wal_checkpoint(TRUNCATE); UPDATE a SET n = 1", null);
        try testing.expectEqual(1, try readInt(reader, "SELECT n FROM a"));
        try writer.exec("PRAGMA wal_checkpoint(RESTART); UPDATE a SET n = 2", null);
        try testing.expectEqual(2, try readInt(reader, "SELECT n FROM a"));
        try reader.exec("UPDATE a SET n = n + 10", null);
        try testing.expectEqual(12, try readInt(writer, "SELECT n FROM a"));

        // The same frame now holds a page of the other table, and the
        // connection that closes last copies it into the database.
        try writer.exec("PRAGMA wal_checkpoint(TRUNCATE); UPDATE a SET n = 3", null);
        try testing.expectEqual(3, try readInt(reader, "SELECT n FROM a"));
        try writer.exec("PRAGMA wal_checkpoint(RESTART); UPDATE b SET n = 4", null);
        writer.close();
        reader.close();
    }
    const db = try openOnDisk(is_encrypted);
    defer db.close();
    try testing.expectEqual(3, try readInt(db, "SELECT n FROM a"));
    try testing.expectEqual(4, try readInt(db, "SELECT n FROM b"));
    try expectWhole(db);
}

/// Connections that write, read and move the log in turns, at random.
fn expectConnectionsAgree(is_encrypted: bool) !void {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    for (0..if (is_debug) 3 else 20) |_| {
        var disk: Disk = .{ .gpa = gpa, .random = random };
        defer disk.deinit();
        try disk_vfs.register(&disk);
        var connections: [3]sqlite.Database = undefined;
        for (&connections) |*db| db.* = try openOnDisk(is_encrypted);
        defer for (connections) |db| db.close();
        try connections[0].exec(
            \\PRAGMA page_size = 1024;
            \\PRAGMA journal_mode = WAL;
            \\CREATE TABLE item (id INTEGER PRIMARY KEY, n INTEGER, body TEXT);
        , null);
        var expected: [40]i64 = @splat(0);
        var sql: [256]u8 = undefined;
        for (0..expected.len) |id| {
            try connections[0].exec(try mem.printSentinel(&sql, "INSERT INTO item VALUES ({d}, 0, hex(randomblob(200)))", .{id}, 0), null);
        }
        for (0..400) |_| {
            const db = &connections[random.uintLessThan(usize, connections.len)];
            switch (random.uintLessThan(u8, 10)) {
                0...4 => {
                    const id = random.uintLessThan(usize, expected.len);
                    try db.exec(try mem.printSentinel(&sql, "UPDATE item SET n = n + 1 WHERE id = {d}", .{id}, 0), null);
                    expected[id] += 1;
                },
                5 => try db.exec("PRAGMA wal_checkpoint(RESTART)", null),
                6 => try db.exec("PRAGMA wal_checkpoint(TRUNCATE)", null),
                7 => {
                    db.close();
                    db.* = try openOnDisk(is_encrypted);
                },
                8 => try db.exec("PRAGMA cache_size = 3", null),
                else => {
                    const id = random.uintLessThan(usize, expected.len);
                    const found = try readInt(db.*, try mem.printSentinel(&sql, "SELECT n FROM item WHERE id = {d}", .{id}, 0));
                    try testing.expectEqual(expected[id], found);
                },
            }
        }
        for (connections) |db| {
            try expectWhole(db);
            for (expected, 0..) |n, id| {
                try testing.expectEqual(n, try readInt(db, try mem.printSentinel(&sql, "SELECT n FROM item WHERE id = {d}", .{id}, 0)));
            }
        }
        try testing.expectEqual(0, disk.complaints);
    }
}

test "a plain database shares its log between connections" {
    try expectSharedLog(false);
    try expectConnectionsAgree(false);
}

test "an encrypted database shares its log between connections" {
    try expectSharedLog(true);
}

test "an encrypted database shows each connection what the others wrote" {
    try expectConnectionsAgree(true);
}

test "an encrypted database shares its log with a connection that never read the page size" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    for ([_]bool{ true, false }) |is_new| {
        var disk: Disk = .{ .gpa = gpa, .random = prng.random() };
        defer disk.deinit();
        try disk_vfs.register(&disk);
        const maker = try openOnDisk(true);
        defer maker.close();
        // One that opened the file while it was empty, and one that finds a
        // log that it can write to without a look at its header.
        const early = if (is_new) try openOnDisk(true) else null;
        defer if (early) |db| db.close();
        try maker.exec(
            \\PRAGMA page_size = 1024;
            \\PRAGMA journal_mode = WAL;
            \\CREATE TABLE a (n INTEGER);
            \\INSERT INTO a VALUES (0);
            \\CREATE TABLE c (n INTEGER);
            \\CREATE TABLE d (n INTEGER);
            \\CREATE TABLE e (n INTEGER);
            \\CREATE TABLE b (n INTEGER);
            \\INSERT INTO b VALUES (0);
            \\PRAGMA wal_checkpoint(TRUNCATE);
        , null);
        // The log then holds page 1 alone, or another page alone.
        try maker.exec(if (is_new) "PRAGMA user_version = 1" else "UPDATE a SET n = 1", null);
        const late = if (is_new) null else try openOnDisk(true);
        defer if (late) |db| db.close();
        const other = early orelse late.?;
        try other.exec("UPDATE b SET n = 2", null);
        try testing.expectEqual(@intFromBool(!is_new), try readInt(other, "SELECT n FROM a"));
        try testing.expectEqual(2, try readInt(maker, "SELECT n FROM b"));
        try expectWhole(maker);
    }
}
