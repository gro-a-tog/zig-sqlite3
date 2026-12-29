# zig-sqlite3

Zig bindings for [SQLite](https://sqlite.org/), the embedded SQL database
engine. The build compiles SQLite 3.54.1 into a static library and puts a
typed Zig layer on top of it. Calling code holds no pointer to a C object
and writes no pointer cast.

zig-sqlite3 follows Zig master. This version is tested with 0.18.0-dev.2015
([x86_64 Linux](https://ziglang.org/builds/zig-x86_64-linux-0.18.0-dev.2015+515fccac4.tar.xz)),
the newest build on ziglang.org on 2026-12-24, and needs that build or a
newer one. SQLite needs nothing but the C library.

## Install

```sh
zig fetch --save=sqlite git+https://github.com/gro-a-tog/zig-sqlite3#<commit>
```

```zig
// build.zig
const sqlite = b.dependency("sqlite", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("sqlite", sqlite.module("sqlite"));
```

The module brings SQLite with it as a static library, so you link nothing
else. The package has two dependencies, each pinned by commit:
[sqlite](https://github.com/gro-a-tog/sqlite), which holds the SQLite
amalgamation, and [translate-c](https://github.com/gro-a-tog/translate-c),
which translates `sqlite3.h` to Zig during the build.

## Usage

```zig
const std = @import("std");
const sqlite = @import("sqlite");

pub fn main() !void {
    var diagnostics: sqlite.Diagnostics = .{};
    defer diagnostics.deinit();
    errdefer std.log.err("{f}", .{diagnostics});

    const db: sqlite.Database = try .open("notes.db", .{}, &diagnostics);
    defer db.close();
    try db.exec("CREATE TABLE IF NOT EXISTS note (id INTEGER PRIMARY KEY, body TEXT NOT NULL)", &diagnostics);

    const insert = try db.prepare("INSERT INTO note (body) VALUES (?1)", .{}, &diagnostics);
    defer insert.finalize();
    try insert.bindAll(.{"Buy milk"});
    _ = try insert.step(&diagnostics);

    const select = try db.prepare("SELECT id, body FROM note ORDER BY id", .{}, &diagnostics);
    defer select.finalize();
    while (try select.step(&diagnostics)) {
        const note = try select.getRow(struct { id: i64, body: []const u8 });
        std.log.info("{d}. {s}", .{ note.id, note.body });
    }
}
```

The same program with the checked statements of `sqlite.query`, whose SQL
text the compiler reads:

```zig
const std = @import("std");
const sqlite = @import("sqlite");

const Insert = sqlite.query.Statement("INSERT INTO note (body) VALUES (?{text})");
const Select = sqlite.query.Statement("SELECT id, body FROM note ORDER BY id");

pub fn main() !void {
    var diagnostics: sqlite.Diagnostics = .{};
    defer diagnostics.deinit();
    errdefer std.log.err("{f}", .{diagnostics});

    const db: sqlite.Database = try .open("notes.db", .{}, &diagnostics);
    defer db.close();
    try db.exec("CREATE TABLE IF NOT EXISTS note (id INTEGER PRIMARY KEY, body TEXT NOT NULL)", &diagnostics);

    const insert: Insert = try .prepare(db, .{}, &diagnostics);
    defer insert.finalize();
    try insert.exec(.{"Buy milk"}, &diagnostics);

    const select: Select = try .prepare(db, .{}, &diagnostics);
    defer select.finalize();
    var notes = try select.iterate(struct { id: i64, body: []const u8 }, .{});
    while (try notes.next(&diagnostics)) |note| {
        std.log.info("{d}. {s}", .{ note.id, note.body });
    }
}
```

The compiler counts the parameters of each statement and checks every call
against them. It also checks each value against the type that a marker such
as `?{text}` names. So `insert.exec(.{}, &diagnostics)` does not compile,
and neither do `insert.exec(.{ "Buy milk", 2 }, &diagnostics)` and
`insert.exec(.{42}, &diagnostics)`.

`examples/notes.zig` and `examples/checked_notes.zig` are the two programs
in full.

## Features

- **Handles with methods.** `Database` stands for `sqlite3 *` and
  `Statement` for `sqlite3_stmt *`. Each holds one pointer, so copying one
  copies the pointer, not the object.
- **One Zig function for each bound C function.** Each name is the one the
  standard library would give it. `sqlite3_prepare_v3` is
  `Database.prepare`, and `sqlite3_wal_checkpoint_v2` is
  `Database.checkpointWal`. Every doc comment says "Wraps" and the C name,
  so searching the source for a C name finds its Zig form.
- **Errors and diagnostics.** A failure is an error from `sqlite.Error`,
  one for each primary result code. A function whose failure SQLite
  explains in words takes a `?*Diagnostics` last. It fills it with the
  extended result code, a copy of SQLite's message and the offset in the
  SQL text.
- **Typed values.** `bind` and `bindAll` choose the C function from the Zig
  type at compile time. They take integers, floats, booleans, text,
  `sqlite.Blob`, exhaustive enums, optionals and `null`. `getColumn` and
  `getRow` read the same types back. They fail with `error.TypeMismatch`
  instead of letting SQLite convert a value. A `u64` does not bind, because
  an integer column holds an `i64`.
- **Typed callbacks.** A busy handler or a WAL hook is an ordinary Zig
  function that takes its data as a pointer of its real type. A handler with
  the wrong signature does not compile.
- **Checked statements.** `sqlite.query` checks the values of each call
  against the SQL text at compile time and reads rows into Zig types in one
  call.
- **Encrypted databases.** `sqlite.encryption.open` opens a database whose
  files are encrypted with a key, and `sqlite.encryption.encryptFile`
  encrypts one that is plain.
- **The C API.** `sqlite.c` is `sqlite3.h` translated to Zig, for anything
  the Zig layer does not bind yet. `src/upstream.zig` lists every
  declaration in `sqlite3.h` and what stands for it in Zig.

A few conventions run through the API:

- Parameters count from 1, as `?1` does in SQL. Columns count from 0, as
  SQLite counts them.
- Text and blobs that a getter returns belong to the statement until it
  steps, resets or finalizes.
- A function that allocates memory for you takes a `std.mem.Allocator` and
  ends in `Alloc`, such as `Statement.expandSqlAlloc`.
- `close` ends a connection and `finalize` ends a statement.

[docs/design.md](docs/design.md) explains how each Zig name follows its C
name, the rules the Zig layer follows, and the std code each choice is
modeled on.

## Checked statements

`sqlite.query.Statement(sql)` is the type of a statement made from SQL text
known at compile time. `prepare` compiles it on a connection and `finalize`
frees it. `prepare` also asks SQLite for the parameters and fails with
`error.Misuse` when SQLite finds other parameters than the compiler did. SQL
text that exists only at run time goes through `Database.prepare`.

Every call binds one value to each parameter:

- A tuple binds by position. Its first value goes to parameter 1.
- A struct binds by name. A field `id` binds `:id`, `@id` and `$id`. A
  field that names no parameter does not compile, and neither does a
  parameter without a field.

A typed marker puts a type in braces right after a parameter, as in
`?{i64}`, `?2{text}` and `:body{?text}`. SQLite never sees the braces. The
value coerces to that type, as an argument coerces to the type of a
function parameter. The types are `bool`, integer types that fit `i64`,
float types that fit `f64`, `text` for `[]const u8`, `blob` for
`sqlite.Blob`, the name of an exhaustive enum, and any of them after `?`
for a value that may be NULL.

These calls read rows as a type `T`. A struct reads the columns in order,
one field for each. Any other type reads the only column.

| Call | Returns | Text and blobs in the rows |
|---|---|---|
| `readOne(T, values, diagnostics)` | the first row, or null | belong to the statement until it runs again, resets or finalizes |
| `readOneAlloc(T, allocator, values, diagnostics)` | the first row, or null | are copies in memory from `allocator` |
| `readAllAlloc(T, allocator, values, diagnostics)` | every row, in a slice from `allocator` | are copies in memory from `allocator` |
| `next(diagnostics)` of `iterate(T, values)` | the next row, or null after the last | belong to the statement until the next call |
| `nextAlloc(allocator, diagnostics)` of `iterate(T, values)` | the next row, or null after the last | are copies in memory from `allocator` |
| `hasRow(values, diagnostics)` | whether the statement returns a row | are not read |

`exec(values, diagnostics)` runs a statement to its end and skips any rows
it returns. The copies that the `Alloc` calls make belong to the caller,
and an arena frees them together.

[docs/checked-statements.md](docs/checked-statements.md) covers the rest:
how the compiler reads SQL text, enums in typed markers, reading secrets,
compile errors, performance, and what comes from zig-sqlite.

## Encrypted databases

```zig
const db = try sqlite.encryption.open(io, "notes.db", &key, .{}, &diagnostics);
defer db.close();
```

The connection is a `Database` like any other. The database, its write-ahead
log and its rollback journal are encrypted with AEGIS-256, and temporary data
stays in memory. The key is 32 random bytes that you keep somewhere safe. A
password is no key, because it can be guessed: derive a key from it with
`std.crypto.pwhash.argon2` first.

- A wrong key is `error.WrongKey`, and a plain database is
  `error.NotEncrypted`.
- A changed byte in a file is `error.InputOutput` with the code
  `io_error_data` when SQLite reads the place. After a crash it may instead
  end the log or the rollback there, as at the place where the crash stopped
  the writing. The document below lists this and the few other exceptions.
- `encryptFile` encrypts a plain database in place. A crash at any moment
  leaves a whole database, plain or encrypted. A damaged database is
  `error.Corrupt` and stays as it was. Close every other connection first.
- `openPlain` opens a plain database to look at it before that, and writes
  nothing. `isEncrypted` tells whether the file under a connection from
  `Database.open` is encrypted.

[docs/encryption.md](docs/encryption.md) describes the files and says what
the encryption does not protect. The most important limits: a key beside the
database protects nothing, and someone who can write to the disk can put an
older copy of the file back.

## Compile options

`build.zig` compiles SQLite with these options. `sqlite.isCompileOptionUsed`
and `PRAGMA compile_options` report them.

| Option | Effect |
|---|---|
| `SQLITE_THREADSAFE=1` | Serialized mode, SQLite's default. Threads may share a connection, and a connection may open without its mutex. |
| `SQLITE_DQS=0` | A double-quoted word is always an identifier, never a string literal. |
| `SQLITE_DEFAULT_FOREIGN_KEYS=1` | Foreign key constraints are enforced from the moment a connection opens, without `PRAGMA foreign_keys = ON`. |
| `SQLITE_OMIT_LOAD_EXTENSION` | SQLite cannot load an extension from a shared library. |
| `SQLITE_OMIT_DEPRECATED` | The deprecated functions and pragmas do not exist. |
| `SQLITE_OMIT_SHARED_CACHE` | Shared-cache mode does not exist. |

Three settings stay at SQLite's defaults, because a program can change them
at run time:

- `PRAGMA synchronous` stays FULL.
- `PRAGMA temp_store` stays at its default, so temporary tables and indices
  go to files. A program that keeps secrets sets it to MEMORY.
- SQLite keeps its memory statistics, which costs a mutex around each
  allocation.

[docs/compiling.md](docs/compiling.md) gives the reason for each option,
the defines the build adds on Linux, and how the features the build leaves
out are tracked.

## Threads

Threads may share a connection, and SQLite holds the connection's mutex
during each call. A connection keeps only its latest error message, so a
thread that shares a connection can read another thread's message in its
diagnostics.

Threads that each open their own connection to the file do not wait on a
shared mutex and do not see each other's messages. In WAL mode, readers do
not block the writer. A connection that only one thread uses can open
without its mutex:

```zig
const db: sqlite.Database = try .open("notes.db", .{ .flags = .{ .threading = .multi_thread } }, &diagnostics);
```

`setBusyTimeout` makes a connection wait for a lock that another connection
holds. A write transaction that begins with `BEGIN IMMEDIATE` waits for the
lock at its start, where waiting is safe. A transaction that begins with a
read and then writes can fail with `error.Busy` at the write, whatever the
timeout, because waiting there could deadlock.

## Build and test

| Command | What it does |
|---|---|
| `zig build` | Compiles SQLite into `zig-out/lib/libsqlite3.a` and installs `sqlite3.h`. |
| `zig build test` | Runs every test and builds the examples. |
| `zig build lint` | Checks the code against the conventions std follows. See [lint/README.md](lint/README.md). |
| `zig build example-notes -- <file> [<note>...]` | Runs `examples/notes.zig`. |
| `zig build example-checked_notes -- <file> [<note>...]` | Runs `examples/checked_notes.zig`, the same program on `sqlite.query`. |
| `zig build measure-query -Doptimize=ReleaseFast` | Times `sqlite.query` against the bind and step calls that do the same work. See [Performance](docs/checked-statements.md#performance). |

[docs/upgrading.md](docs/upgrading.md) describes how to move the bindings
to a new SQLite release.

## License

MIT. See [LICENSE](LICENSE). SQLite itself is in the public domain.

Parts of `src/query.zig` are ported from
[zig-sqlite](https://github.com/vrischmann/zig-sqlite) by Vincent
Rischmann, which is also under the MIT license. That file keeps
zig-sqlite's copyright and permission notice.
[docs/checked-statements.md](docs/checked-statements.md#what-comes-from-zig-sqlite)
says what the port takes and where it differs.
