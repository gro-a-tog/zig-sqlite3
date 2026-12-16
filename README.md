# zig-sqlite3

Zig bindings for [SQLite](https://sqlite.org/), the embedded SQL database
engine.

The build compiles SQLite 3.54.1 from one pinned commit of
`github.com/gro-a-tog/sqlite`, which holds the amalgamation of
that release, and puts a typed Zig layer on top of it. Calling code holds no
pointer to a C object and writes no pointer cast:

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

On top of that layer, `sqlite.query` has statements whose SQL text the
compiler reads. It counts the parameters of each statement, checks the
values of every call against them, and checks each value against the type
that a marker such as `?{text}` names. Rows come back as Zig values in one
call. The same program with it:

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

`insert.exec(.{})` or `insert.exec(.{ "Buy milk", 2 })` does not compile, and
neither does `insert.exec(.{42})`. `examples/notes.zig` and
`examples/checked_notes.zig` are the two programs in full.

Licensed under the GNU General Public License, version 3 or later. See
[LICENSE](LICENSE). SQLite itself is in the public domain. Parts of
`src/query.zig` come from zig-sqlite under the MIT license, as "What comes
from zig-sqlite" says.

## Depend on it

You need Zig master. The project follows Zig master and does not pin a Zig
version. SQLite needs nothing but the C library.

Add the package, pinned to a commit:

    zig fetch --save=sqlite git+https://github.com/gro-a-tog/zig-sqlite3#<commit>

Then import its module in `build.zig`:

```zig
const sqlite = b.dependency("sqlite", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("sqlite", sqlite.module("sqlite"));
```

The module brings SQLite with it as a static library, so nothing else has to
be linked.

## Build

| Command | What it does |
|---|---|
| `zig build` | Compiles SQLite into `zig-out/lib/libsqlite3.a` and installs `sqlite3.h`. |
| `zig build test` | Runs every test and builds the examples. |
| `zig build lint` | Checks the code against the conventions std follows. See [lint/README.md](lint/README.md). |
| `zig build example-notes -- <file> [<note>...]` | Runs `examples/notes.zig`. |
| `zig build example-checked_notes -- <file> [<note>...]` | Runs `examples/checked_notes.zig`, the same program on `sqlite.query`. |
| `zig build measure-query -Doptimize=ReleaseFast` | Times `sqlite.query` against the bind and step calls that do the same work. See "Checked statements". |

## The layers

`sqlite.c` is the raw layer: `sqlite3.h` of the pinned commit, translated
during the build by the translate-c package of `gro/translate-c`, which took
over from the build system's own translation on Zig master. Nobody copies a
C declaration by hand.

Everything else in the module is the Zig layer, and it is what callers use.
`examples/` may use nothing else. `zig build test` fails if an example
contains `@ptrCast`, `@alignCast`, `@constCast`, `@intFromPtr`, `anyopaque`
or `[*c]`, or uses `sqlite.c`. An example that needs one of those has found
a hole in the Zig layer, and the fix belongs there.

`sqlite.query` is part of the Zig layer. It calls only the public
declarations of the bindings and no C function. It wraps no C function
either, so `src/upstream.zig` does not account for it. "Checked statements"
describes it.

## How a Zig name relates to its C name

There is one Zig function for each C function that the layer binds. Its name
is the one the standard library would give it, so it need not resemble the
C name. Two things tie them together. The doc comment says "Wraps" and the C
name in backticks, so searching the source for `sqlite3_prepare_v3` finds
`Database.prepare`. And `src/upstream.zig` lists every declaration in
`sqlite3.h` next to what stands for it.

| C | Zig | The convention |
|---|---|---|
| `sqlite3 *` | `Database` | A handle is a type with methods. |
| `sqlite3_stmt *` | `Statement` | The same. |
| `sqlite3_open_v2(name, &db, flags, vfs)` | `Database.open(name, .{ .flags = ... }, &diagnostics)` | A constructor lives on the type it makes and takes its options as a struct. |
| `sqlite3_close_v2(db)` | `db.close()` | The method that ends a handle is named as std names it for the same thing. |
| `sqlite3_prepare_v3(db, ...)` | `db.prepare(...)` | A method of the handle it takes first. |
| `sqlite3_busy_timeout(db, ms)` | `db.setBusyTimeout(duration)` | A setter starts with `set`, and a span of time is a `std.Io.Duration`. |
| `sqlite3_last_insert_rowid(db)` | `db.getLastInsertRowId()` | A getter starts with `get`. |
| `sqlite3_get_autocommit(db)` | `db.isAutocommit()` | A function that returns a boolean reads `isX`. |
| `sqlite3_wal_checkpoint_v2(...)` | `db.checkpointWal(...)` | The verb comes first, and the words are spelled out. |
| `sqlite3_bind_int64(stmt, i, v)` | `statement.bindInt(i, v)` | A family of C functions keeps its verb, and the type is the Zig type's name. |
| `sqlite3_column_double(stmt, i)` | `statement.getColumnFloat(i)` | The same, with `get` for a getter. |
| `sqlite3_expanded_sql(stmt)` | `statement.expandSqlAlloc(allocator)` | A function that hands over memory takes a `std.mem.Allocator` and ends in `Alloc`. |
| `sqlite3_errstr(code)` | `code.describe()` | A function of a value is a method of its type. |
| `SQLITE_CONSTRAINT_UNIQUE` | `ResultCode.constraint_unique` | A constant is a snake_case member, tied to its macro by value. |
| `SQLITE_OPEN_READWRITE` | `Database.OpenFlags.Access.read_write` | Flags are a `bitpack struct`. Bits that only make sense together form an enum field. |
| `SQLITE_INTEGER` | `Datatype.integer` | A set of codes is an enum. |
| `sqlite3_libversion()` | `sqlite.getVersionString()` | A function that takes no handle is a function of the module. |

Where C has an older and a newer form of one function, the Zig layer binds
the newer form and `src/upstream.zig` marks the older one `superseded`, with
the Zig function that does its job. `sqlite3_open` and `sqlite3_open16` are
`Database.open`, which wraps `sqlite3_open_v2`. A function that takes or
gives UTF-16 text is not bound, because Zig text is UTF-8.

Where std has two conventions that both fit, this is the one each name
follows and why:

- `close` and `finalize`, not `deinit`. std names the method that ends a
  file or a socket `close`, and `deinit` frees memory. `finalize` keeps the
  name SQLite and its documentation give the end of a statement.
- `bindInt`, `bindFloat`, `bindText` and `bindBlob`. The C names say
  `int64`, `double` and `text64`, which are C's types and C's sizes. The Zig
  names say what Zig calls the values: an integer, a float, text and bytes.
- `getColumnInt` and `getColumn(i64, index)`. Each property is read with
  `get`, as zig-strophe reads one. `getColumn` is the comptime form that
  chooses the C function by type and checks the value's datatype first.
- `describe`, after `std.http.Status.phrase`, which gives the English text
  of a status code. The text SQLite gives is a description, not a phrase.
- `err` and `fromError` on `ResultCode`, after `std.os.uefi.Status`.
- `checkpointWal`. C's name is `wal_checkpoint`. The verb comes first.
- `getSchemaName`. SQLite's documentation calls "main", "temp" and an
  attached database's name a schema name.
- `readAllAlloc` in `sqlite.query`, not `readAllocAll`.
  `std.Io.Reader.readAllocAll` puts `All` last, where it means that the read
  fills the whole length. Here `All` means every row, and a function that
  hands over memory ends in `Alloc`, as `std.Io.Dir.readFileAlloc` does.

## How the Zig layer is written

These are the rules the layer follows. Keep to them when adding to it.

1. Handles are small values. `Database` and `Statement` each hold one C
   pointer, in a field called `handle`, and carry the methods. Copying one
   copies the pointer, not the object.
2. Public signatures use Zig types: error unions, slices, optionals, enums,
   `bitpack struct` flags and `std.Io.Duration`. Where C uses a magic number
   or a sentinel value, the layer has a type for it. A busy handler returns
   `BusyResult.retry` or `.fail`, not 1 or 0. A schema that does not exist
   is null, not -1.
3. A failure is an error from `Error`, one error for each primary result
   code. `ResultCode.err` is the one function that maps codes to errors.
4. A function whose failure SQLite explains in words takes a
   `?*Diagnostics` last and fills it with the extended result code, a copy
   of SQLite's message and the offset in the SQL text. Those are `open`,
   `exec`, `prepare`, `step`, `checkpointWal` and the two functions on
   `user_version`. A bind fails only with a code that says everything, such
   as `error.OutOfRange`, so the bind functions take no diagnostics.
5. Indices are `usize`. Parameters count from 1, as `?1` does in SQL, and
   columns count from 0, as SQLite counts them.
6. Strings go in as slices, or as `[:0]const u8` where C needs the
   terminator, and come out as slices. Text and blobs that a getter returns
   belong to the statement until it steps, resets or finalizes. Memory that
   SQLite allocates for the caller comes back in memory from a
   `std.mem.Allocator` the caller gives, from a function whose name ends in
   `Alloc`.
7. A typed binding chooses the C function at compile time. `bind` and
   `bindAll` take integers, floats, booleans, text, `sqlite.Blob`, exhaustive
   enums, optionals and `null`, and a type that does not fit does not
   compile. `getColumn` and `getRow` read the same types back and fail with
   `error.TypeMismatch` instead of letting SQLite convert a value. `getRow`
   fails the same way when the row has another number of columns than the
   struct has fields. A `u64` does not bind, because an integer column holds
   an `i64`.
8. A callback is an ordinary Zig function. It takes its data as its last
   parameter with its real type, and the registering function takes a
   pointer of exactly that type. The C callback is generated at compile
   time, so a handler with the wrong signature does not compile.
9. Every public declaration has a doc comment. A test checks it.

The layer uses std's own interfaces instead of copies of them. SQLite's own
helpers for C programs, such as its allocator, its `printf`, its dynamic
strings, its mutexes and its random numbers, are not bound.
`src/upstream.zig` names the std declaration that replaces each one, and a
test checks that the declaration exists. The layer adds no interface of its
own.

Each of these choices follows a piece of the standard library. Read the std
file before changing the code that follows it.

| Choice | Modelled on |
|---|---|
| A handle is a file-as-struct with a `handle` field and methods that take it by value. | `std/Io/File.zig`, `std/Io/Dir.zig` |
| A type nests under the type it belongs to. | `std/Io/File.zig`, `File.Stat` |
| Optional arguments are a struct with defaults. | `std/Io/Dir.zig`, `OpenOptions` |
| Flags are a `bitpack struct`, and bits that go together are an enum field. | `std/os/linux.zig`, `O` and its `ACCMODE` |
| A result code is an open enum. | `std/http.zig`, `Status` |
| One method turns a code into an error union, and another goes back. | `std/os/uefi/status.zig`, `Status.err` and `Status.fromError` |
| The English text of a code is a method of the code. | `std/http.zig`, `Status.phrase` |
| A failure's details go into diagnostics the caller passes and frees. | `std/zon/parse.zig`, `Diagnostics`, and `std/zip.zig`, `Diagnostics` |
| `format` takes a `*std.Io.Writer`. | `std/SemanticVersion.zig`, `format` |
| Reading a value into a Zig type is generic over the type. | `std/zon/parse.zig`, `fromSlice` |
| An enum is stored as the name of its tag and read back by name. | `std/zon/stringify.zig`, `serialize`, and `std/meta.zig`, `stringToEnum` |
| A getter returns a view, and its allocating twin takes an allocator and ends in `Alloc`. | `std/process/Environ.zig`, `getPosix` and `getAlloc` |
| A typed function becomes a C callback through a local struct with a `callconv(.c)` function. | `std/Thread.zig`, `PosixThreadImpl.spawn` |
| A span of time is a `std.Io.Duration`. | `std/Io.zig`, `Duration` |
| An enum member that is a Zig keyword is written `.@"error"`. | `std/lang.zig`, `Type` |
| Text known at compile time is read at compile time, and the arguments of a call are checked against it with "expected …, found …" errors. | `std/Io/Writer.zig`, `print`, and `std/fmt.zig`, `Placeholder` |
| A type made from compile-time arguments calls itself `Self`. | `std/array_list.zig`, `Aligned` |
| A call that runs a statement and reads its rows starts with `read`, says `One` or `All` for how many rows, and ends in `Alloc` when it copies them. The call that returns an iterator is `iterate`. | `std/Io/Dir.zig`, `readFile`, `readFileAlloc` and `iterate`, and `std/Io.zig`, `Queue.getOne` and `Queue.putAll` |
| A function that tells whether a statement returns a row is `hasRow`, as a function of std that tells whether something has a part is `hasX`. | `std/zig/Zoir.zig`, `hasCompileErrors`, and `std/fmt.zig`, `hasUnusedArgs` |
| An iterator's `next` returns an error union of an optional, and null again after the last item. Its twin that copies is `nextAlloc`. | `std/Io/Dir.zig`, `Iterator.next`, and `std/json/Scanner.zig`, `nextAlloc` |
| Values read into Zig types with an allocator are the caller's to free, all at once with an arena. | `std/json/static.zig`, `parseFromSliceLeaky`, and `std/zon/parse.zig`, `fromSlice` |
| A copy that may hold a secret is memory the caller owns and wipes with `std.crypto.secureZero`, and a read that fails overwrites what it already copied. | `std/crypto.zig`, `secureZero`, and `std/crypto/aes_gcm.zig`, `decrypt` |

## Checked statements

`sqlite.query.Statement(sql)` is the type of a statement compiled from SQL
text that the compiler has read. `prepare` compiles it on a connection and
`finalize` frees it. The type keeps the text that SQLite compiles in `sql`
and the parameters in `parameters`, and a program keeps such statements in
fields of that type. SQL text that only exists at run time goes through
`Database.prepare`.

The compiler reads the text the way SQLite's tokenizer does. It passes over
strings, quoted names and comments, numbers the parameters as SQLite does,
and fails to compile when SQLite could not read the text the same way, for
example when the text leaves a quote open. `prepare` then asks SQLite for the number
and the names of the parameters, and fails with `error.Misuse` when they
differ from the compiler's.

Text with more than one statement does not compile, because a statement of
`sqlite.query` compiles one. Whitespace, comments and semicolons may follow
it, as `Database.prepare` allows. The compiler finds where a statement ends
the way `sqlite3_incomplete` in SQLite's `complete.c` does, so a semicolon
in the body of a trigger, between `CREATE TRIGGER` and its `END`, ends no
statement.

Every run binds a value to each parameter.

- A tuple binds by position. Its first value goes to the parameter that
  SQLite numbers 1, and it holds exactly one value for each parameter.
- A struct binds by name, so every parameter needs a name. A field binds
  every parameter that has its name after the prefix, so `.id` binds `:id`,
  `@id` and `$id`. A field that names no parameter does not compile, and
  neither does a parameter without a field.

A typed marker puts a type in braces right after a marker, as in `?{i64}`,
`?2{text}` and `:body{?text}`. SQLite never sees the braces. The value of
that parameter coerces to the type, as an argument coerces to the type of a
parameter of a function, and binds as that type, so `?{f64}` binds the
literal `3` as a floating-point number. A value whose parameter has no typed
marker binds the way `Statement.bind` binds it. The names of the types come
from zig-sqlite: `bool`, the integer types, `usize` and `isize`, `f16`,
`f32` and `f64`, text as `text`, `[]const u8` or `[]u8`, `sqlite.Blob` as
`blob`, and each of them after `?` for a value that may be NULL.

An integer type must fit `i64` and a float type must fit `f64`, because
SQLite's integers are 64-bit signed integers and its real numbers are
doubles. So `?{u64}` and `?{f128}` do not compile, and neither does
`?{usize}` on a 64-bit target, where `usize` is `u64`. Name `?{i64}`
instead and cast the value to `i64` first, or name `?{f64}` for a float.

A typed marker may also name an enum by a name that is none of those above,
as `?{Direction}` and `?{Store.Trust}` do. The compiler cannot reach the
enum from the SQL text, so it checks the name. The value's type must be an
exhaustive enum whose name is `Direction` or ends in `.Direction`, and the
value binds as the name of its tag, the way `Statement.bind` binds an enum
and `getColumn` reads one back. A path such as `Store.Trust` tells two
enums of one name apart. An enum literal such as `.incoming` carries no
enum type, so it does not compile there. In `parameters`, the type of such
a marker is `NamedEnum("Direction")`.

Each call below reads rows as a `T`. A struct reads the columns in order,
one field for each, and any other type reads the only column. The types are
those that `Statement.getColumn` reads, and like it they read a column
without converting its datatype.

| Call | Returns | Text and blobs in the rows |
|---|---|---|
| `readOne(T, values, diagnostics)` | the first row, or null | belong to the statement until it runs again, resets or finalizes |
| `readOneAlloc(T, allocator, values, diagnostics)` | the first row, or null | are copies in memory from `allocator` |
| `readAllAlloc(T, allocator, values, diagnostics)` | every row, in a slice from `allocator` | are copies in memory from `allocator` |
| `next(diagnostics)` of `iterate(T, values)` | the next row, or null after the last | belong to the statement until the next call |
| `nextAlloc(allocator, diagnostics)` of `iterate(T, values)` | the next row, or null after the last | are copies in memory from `allocator` |
| `hasRow(values, diagnostics)` | whether the statement returns a row | are not read |

`exec(values, diagnostics)` runs a statement to its end and passes over the
rows it returns. `hasRow` steps once, reads no column and resets the
statement, which suits a check whether a row exists. A row from `readOne`
that holds text or a blob keeps the statement on that row, and with it a
read transaction, until the statement runs again or `reset` ends the run. For a row without them, `readOne` resets
the statement before it returns, and `readOneAlloc` always does. A column
that does not fit its field fails with the error of `getColumn`, and the
diagnostics name the column and the field. A row with another number of
columns than `T` reads fails with `error.TypeMismatch` in every build mode,
and the diagnostics say how many columns `T` reads.

The copies belong to the caller. An arena frees them together, as std's own
functions that read into Zig types expect. A call that fails frees the copies
it made.

A `[]u8` field takes a copy of text or of a blob, which the caller may
change. Read a secret, such as a private key, into a `[]u8` field, and wipe
it with `std.crypto.secureZero` before freeing it. A call that fails wipes
the copies it made in `[]u8` fields the same way before it frees them.
`Allocator.free` alone does not wipe, because the bytes it writes over a
block in safe builds may be left out of a ReleaseFast build. A `[]const u8`
or `sqlite.Blob` copy is freed without a wipe, and the copy of a value that
SQLite itself keeps is SQLite's to manage.

A compile error of `sqlite.query` points into `src/query.zig`, because Zig
reports a `@compileError` where it is written, as it does for the format
errors of `std.Io.Writer.print`. The message names the SQL text and the
parameter or the field it is about, and the function, such as `readOne`.
Under `referenced by:`, Zig lists the calls that led to the error, but only
the first two unless told otherwise, and both may be inside `sqlite.query`
or inside a wrapper of yours. `zig build -freference-trace` lists all of
them, down to the line in your code that made the call. An error that
`Statement.bind` gives for a parameter without a typed marker names the
type it cannot bind but not the statement, and the trace leads to it too.

`zig build measure-query -Doptimize=ReleaseFast` times inserts, a scan and
lookups by key both ways. The statements of `sqlite.query` and the bind and
step calls that do the same work take the same time per row, within the
noise of the measurement. The one difference is the reset that `readOne`
makes for a row without text, which costs what a call to `reset` costs.

## What comes from zig-sqlite

`sqlite.query` ports two features of
[zig-sqlite](https://github.com/vrischmann/zig-sqlite) by Vincent Rischmann,
in the copy that `github.com/gro-a-tog/zig-sqlite` keeps on Zig
master. One is the check of a statement's values at compile time, with the
syntax of typed markers and the names of their types. The other is reading
rows into Zig types, which zig-sqlite does with `one`, `oneAlloc`, `all` and
an iterator with `next` and `nextAlloc`. The port is new code on these
bindings, and it follows this README where zig-sqlite differs.

- A tuple binds by position and a struct by name, and the compiler checks
  the names. zig-sqlite binds a field that names no parameter by its
  position.
- A value coerces to the type of its typed marker. zig-sqlite asks for
  exactly that type.
- zig-sqlite's `one`, `oneAlloc`, `all` and `iterator` are `readOne`,
  `readOneAlloc`, `readAllAlloc` and `iterate` here, because a function
  name in zig-sqlite3 starts with a verb. The iterator keeps `next` and
  `nextAlloc`, the names std gives an iterator's functions.
- A failure fills an optional `?*Diagnostics`, and text that `readOne`
  reads belongs to the statement, as with `getColumn`. zig-sqlite reads such
  text into an array.
- The compiler reads comments and numbered parameters as SQLite does, and
  `prepare` checks the result against SQLite.

zig-sqlite is under the MIT license, and zig-sqlite3 is under the GNU General
Public License, version 3 or later. The MIT license lets its code become part
of a work under the GPL as long as its copyright and permission notice stay
with the code. `src/query.zig` begins with that notice, and zig-sqlite3 as a whole
stays under GPL-3.0-or-later.

## How SQLite is compiled

`build.zig` compiles `sqlite3.c` with these options, which `isCompileOptionUsed`
and `PRAGMA compile_options` report:

| Option | Why |
|---|---|
| `SQLITE_THREADSAFE=1` | SQLite's default, stated in the build. Threads may share a connection, because SQLite holds a mutex around each call, and a connection may open without the mutex. `SQLITE_THREADSAFE=2` would remove that choice. |
| `SQLITE_DQS=0` | A double-quoted word is always an identifier. Otherwise SQLite reads `"name"` as a string when no column has that name, which hides a typo. sqlite.org recommends this option. |
| `SQLITE_DEFAULT_FOREIGN_KEYS=1` | SQLite enforces a FOREIGN KEY constraint from the moment a connection opens. Otherwise each connection has to run `PRAGMA foreign_keys = ON` first, and one that forgets corrupts the data quietly. |
| `SQLITE_OMIT_LOAD_EXTENSION` | SQLite cannot load a shared library, so no SQL text can make it run code from a file. SQLite's own configure for the amalgamation offers it as `--disable-load-extension`. |
| `SQLITE_OMIT_DEPRECATED` | The deprecated functions and pragmas do not exist, so nothing can call them. sqlite.org recommends this option. |
| `SQLITE_OMIT_SHARED_CACHE` | Connections cannot share a page cache. SQLite discourages that mode, and leaving it out removes checks from the code that reads pages. sqlite.org recommends this option. |

sqlite.org warns that an `SQLITE_OMIT_*` option may not work with the
amalgamation, because some of them change the parser. The three above leave
the parser alone. Two are on sqlite.org's list of recommended options, which
it tests together, and SQLite's configure for the amalgamation offers the
third.

On Linux, `build.zig` also defines what SQLite's configure finds there, such
as `HAVE_USLEEP`, `HAVE_FDATASYNC` and `HAVE_PREAD`, so that SQLite uses
those functions instead of its fallbacks. The list follows the checks in
`autosetup/sqlite-config.tcl` of the release's autoconf archive.

Other options stay at SQLite's defaults, because a program can choose them
at run time:

- `synchronous` stays FULL. sqlite.org recommends NORMAL with WAL, which
  can lose the latest commits after a power loss, though not corrupt the
  database. A program sets `PRAGMA synchronous` itself.
- Temporary tables and indices go to files unless `PRAGMA temp_store`
  says otherwise. A program that keeps secrets sets it to MEMORY.
- SQLite tracks how much memory it uses, which costs a mutex around each
  allocation. `SQLITE_DEFAULT_MEMSTATUS=0` would save that cost, but it
  would make SQLite's memory statistics read 0.

The features this build does not compile are listed in `src/upstream.zig`
as `not_compiled`, each with the option that would compile it. A test reads
the symbol table of the compiled library and fails when a function is
missing that an entry needs, or present that an entry says the build leaves
out.

## Threads

SQLite compiled this way lets threads share a connection, and SQLite holds
the connection's mutex during each call. A connection keeps one error
message, the latest, so a thread that shares a connection can read another
thread's message in its diagnostics. Two threads that each open their own
connection to one file avoid both the mutex and that confusion, and in WAL
mode readers do not block the writer. A connection that one thread owns can
open with `.threading = .multi_thread`, which drops the mutex.

`setBusyTimeout` makes a connection wait for a lock that another connection
holds. A write transaction that begins with `BEGIN IMMEDIATE` waits for the
lock at its start, where waiting is safe. A transaction that begins with a
read and then writes can fail with `error.Busy` at the write, whatever the
timeout, because waiting there could deadlock.

## Tests

`zig build test` runs four groups:

- The unit tests in `src/`. They open databases in memory and in temporary
  directories under `.zig-cache/tmp`. Those of `src/query.zig` prepare each
  SQL text they parse, so SQLite confirms every parameter the compiler finds.
- The account of `sqlite3.h` in `src/upstream.zig`, described below.
- The files in `test/compile_errors/`, each a mistake that must fail to
  compile: binding a `u64`, a pointer, or a value instead of a tuple,
  reading text as bytes the caller may change, reading a row into a type
  that is not a struct, and busy handlers with the wrong return type or with
  data passed by value. For `sqlite.query` they are too few values, too many
  values, a value of the wrong type for its typed marker, a typed marker for
  a `u64`, a struct field that names no parameter, a field that no column
  can be read into, text the caller may change without an allocator, from
  `readOne` and from `Iterator.next`, a numbered parameter that skips a
  number, a quote left open, a value of another enum for a marker that
  names an enum, an enum literal for one, and SQL text that holds two
  statements.
- The check on `examples/`, in `test/examples.zig`, and the build of each
  example and of `test/measure_query.zig`.

## Moving to a new SQLite release

`build.zig.zon` pins one commit of `gro/sqlite`. An update changes
that commit, and the tests say what else has to change.

1. Take the new release into `gro/sqlite`, as its README says.
2. Change the pin:

       zig fetch --save=sqlite git+https://github.com/gro-a-tog/sqlite#<commit>

3. Run `zig build test`. Work through what it reports, in this order.
   - `sqlite3.h and src/upstream.zig disagree`. Each line says `added`,
     `removed` or `changed`, with the declaration.
     - For `added`, add an entry to `entries` in `src/upstream.zig`. Bind
       the declaration in the Zig layer, name the std declaration that
       replaces it, mark it `not_compiled` or `unbound`, or give the reason
       nothing in Zig corresponds to it.
     - For `removed`, delete the entry and what it was bound to.
     - For `changed`, replace the entry's text with the new declaration and
       read the Zig function it is bound to against the new signature.
   - A compile error in the Zig layer. A signature changed in a way the
     wrapper cannot absorb. Fix the wrapper.
   - `the library lacks` or `the library defines`. A function moved in or
     out of the default build. Change its entry.
   - The other tests in `src/upstream.zig`. Each names the Zig declaration,
     value or doc comment that no longer matches its entry.
4. Read SQLite's release notes for changes in behaviour that a header
   cannot show.
5. Run `zig build lint`.
6. Update the version in the second paragraph of this README.
