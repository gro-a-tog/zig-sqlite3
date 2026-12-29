# Design of the bindings

This document is for contributors. It describes the layers of the module, how a Zig name relates to its C name, the rules the Zig layer
follows, the std code each choice is modeled on, and what the tests check.

## The layers

`sqlite.c` is the raw layer. It is `sqlite3.h` of the pinned SQLite commit,
translated during the build by the
[translate-c](https://github.com/gro-a-tog/translate-c) package. That
package took over from the build system's own C translation on Zig master.
Nobody copies a C declaration by hand.

Everything else in the module is the Zig layer, and it is what callers use.
`examples/` may use nothing else. `zig build test` fails if an example
contains `@ptrCast`, `@alignCast`, `@constCast`, `@intFromPtr`, `anyopaque`
or `[*c]`, or uses `sqlite.c`. An example that needs one of those has found
a hole in the Zig layer, and the fix belongs in the layer.

`sqlite.query` is part of the Zig layer. It calls only the public
declarations of the bindings and no C function. It wraps no C function
either, so `src/upstream.zig` does not list it.
[checked-statements.md](checked-statements.md) describes it.

`sqlite.encryption` opens databases whose files are encrypted. Its public
functions are part of the Zig layer. Under them, `src/encryption/vfs.zig` is
a VFS written against `sqlite3.h`. It is private, because a VFS as a public
interface would be an interface of this layer's own, and because it serves
one purpose. [encryption.md](encryption.md) describes it.

## How a Zig name relates to its C name

There is one Zig function for each C function that the layer binds. Its
name is the one the standard library would give it, so it need not
resemble the C name. Two things tie them together:

- The doc comment says "Wraps" and the C name in backticks. Searching the
  source for `sqlite3_prepare_v3` finds `Database.prepare`.
- `src/upstream.zig` lists every declaration in `sqlite3.h` next to what
  stands for it.

| C | Zig | The convention |
|---|---|---|
| `sqlite3 *` | `Database` | A handle is a type with methods. |
| `sqlite3_stmt *` | `Statement` | The same. |
| `sqlite3_open_v2(name, &db, flags, vfs)` | `Database.open(name, .{ .flags = ... }, &diagnostics)` | A constructor lives on the type it makes and takes its options as a struct. |
| `sqlite3_close_v2(db)` | `db.close()` | The method that ends a handle has the name std gives the same thing. |
| `sqlite3_prepare_v3(db, ...)` | `db.prepare(...)` | A function that takes a handle first is a method of the handle. |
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
the newer form. `src/upstream.zig` marks the older one `superseded` and
names the Zig function that does its job. So `sqlite3_open` is superseded
by `Database.open`, which wraps `sqlite3_open_v2`.

A function that takes or gives UTF-16 text, such as `sqlite3_open16`, is not
bound, because Zig text is UTF-8. `std.unicode` converts between the two.

### Choices between two std conventions

Where std has two conventions that both fit, this is the one each name
follows, and why:

- **`close` and `finalize`, not `deinit`.** std names the method that ends
  a file or a socket `close`, and `deinit` frees memory. `finalize` keeps
  the name that SQLite and its documentation give the end of a statement.
- **`bindInt`, `bindFloat`, `bindText` and `bindBlob`.** The C names say
  `int64`, `double` and `text64`, which are C's types and C's sizes. The Zig
  names say what Zig calls the values: an integer, a float, text and bytes.
- **`getColumnInt` and `getColumn(i64, index)`.** Each property is read
  with `get`, as zig-strophe reads one. `getColumn` is the comptime form. It
  chooses the C function by type and checks the value's datatype first.
- **`describe`.** This follows `std.http.Status.phrase`, which gives the
  English text of a status code. The text SQLite gives is a description, not
  a phrase.
- **`err` and `fromError` on `ResultCode`.** These follow
  `std.os.uefi.Status`.
- **`checkpointWal`.** C's name is `wal_checkpoint`. The verb comes first.
- **`getSchemaName`.** SQLite's documentation calls "main", "temp" and the
  name of an attached database a schema name.
- **`readAllAlloc` in `sqlite.query`, not `readAllocAll`.**
  `std.Io.Reader.readAllocAll` puts `All` last, where it means that the read
  fills the whole length. Here `All` means every row, and a function that
  hands over memory ends in `Alloc`, as `std.Io.Dir.readFileAlloc` does.

## How the Zig layer is written

The layer follows these rules. Keep to them when you add to it.

1. **Handles are small values.** `Database` and `Statement` each hold one C
   pointer, in a field called `handle`, and carry the methods. Copying one
   copies the pointer, not the object.
2. **Public signatures use Zig types.** These are error unions, slices,
   optionals, enums, `bitpack struct` flags and `std.Io.Duration`. Where C
   uses a magic number or a sentinel value, the layer has a type for it. A
   busy handler returns `BusyResult.retry` or `.fail`, not 1 or 0. A schema
   that does not exist is null, not -1.
3. **A failure is an error from `Error`.** There is one error for each
   primary result code. `ResultCode.err` is the one function that maps codes
   to errors.
4. **Diagnostics are optional and come last.** A function whose failure
   SQLite explains in words takes a `?*Diagnostics` last. It fills it with
   the extended result code, a copy of SQLite's message and the offset in
   the SQL text. Those functions are `open`, `exec`, `prepare`, `step`,
   `checkpointWal`, `getUserVersion` and `setUserVersion`. A bind fails only
   with a code that says everything, such as `error.OutOfRange`, so the bind
   functions take no diagnostics.
5. **Indices are `usize`.** Parameters count from 1, as `?1` does in SQL.
   Columns count from 0, as SQLite counts them.
6. **Strings go in and come out as slices.** A string argument is a
   `[:0]const u8` where C needs the terminator. Text and blobs that a getter
   returns belong to the statement until it steps, resets or finalizes.
   Memory that SQLite allocates for the caller comes back in memory from a
   `std.mem.Allocator` the caller gives, from a function whose name ends in
   `Alloc`.
7. **A typed binding chooses the C function at compile time.** `bind` and
   `bindAll` take integers, floats, booleans, text, `sqlite.Blob`,
   exhaustive enums, optionals and `null`. A type that does not fit does not
   compile. `getColumn` and `getRow` read the same types back and fail with
   `error.TypeMismatch` instead of letting SQLite convert a value. `getRow`
   fails the same way when the row has another number of columns than the
   struct has fields. A `u64` does not bind, because an integer column holds
   an `i64`.
8. **A callback is an ordinary Zig function.** It takes its data as its
   last parameter, with its real type, and the registering function takes a
   pointer of exactly that type. The layer generates the C callback at
   compile time, so a handler with the wrong signature does not compile.
9. **Every public declaration has a doc comment.** A test checks it.

The layer uses std's own interfaces instead of copies of them. SQLite's own
helpers for C programs are not bound: its allocator, its `printf`, its
dynamic strings, its mutexes and its random numbers. `src/upstream.zig`
names the std declaration that replaces each one, and a test checks that
the declaration exists. The layer adds no interface of its own.

### The std code each choice follows

Each of these choices follows a piece of the standard library. Read the std
file before you change the code that follows it.

| Choice | Modeled on |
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
| An encrypted block has its nonce and tag beside it, and a function that finds a wrong tag returns an error and wipes what it decrypted. | `std/crypto/tls/Client.zig` and `std/crypto/aegis.zig`, `decrypt` |
| Keys are derived with an info string of their own. | `std/crypto/hkdf.zig` and `std/crypto/tls.zig`, `hkdfExpandLabel` |
| A processor's features are read with CPUID at run time. | `std/zig/system/x86.zig`, `detectFeatures` |
| A file is replaced by a new one that is written beside it and renamed. | `std/Io/File/Atomic.zig`, `replace` |
| Failures of a function that opens a file join the errors of its parts. | `std/Io/Dir.zig`, `ReadFileAllocError` |
| A copy that may hold a secret is memory the caller owns and wipes with `std.crypto.secureZero`, and a read that fails overwrites what it already copied. | `std/crypto.zig`, `secureZero`, and `std/crypto/aes_gcm.zig`, `decrypt` |

## Tests

`zig build test` runs five groups:

- **The unit tests in `src/`.** They open databases in memory and in
  temporary directories under `.zig-cache/tmp`. The tests of
  `src/query.zig` prepare each SQL text they parse, so SQLite confirms every
  parameter the compiler finds.
- **The account of `sqlite3.h` in `src/upstream.zig`.** These tests fail
  when a declaration in the header is missing from the list, when an entry
  no longer matches the header, or when an entry names something that does
  not exist. Another test reads the symbols of the compiled library. It
  fails when a function that an entry needs is missing, or when a function
  that an entry says the build leaves out is present.
  [upgrading.md](upgrading.md) shows how to read their output.
- **The files in `test/compile_errors/`.** Each is a mistake that must fail
  to compile. For the bindings they are binding a `u64`, binding a pointer,
  passing a value to `bindAll` instead of a tuple, reading text as bytes the
  caller may change, reading a row into a type that is not a struct, and a
  busy handler with the wrong return type or with its data passed by value.
  For `sqlite.query` they are:
  - too few values, and too many values
  - a value of the wrong type for its typed marker
  - a typed marker for a `u64`
  - a struct field that names no parameter
  - a field that no column can be read into
  - text the caller may change, read without an allocator, from `readOne`
    and from `Iterator.next`
  - a numbered parameter that skips a number
  - a quote left open
  - a value of another enum for a marker that names an enum, and an enum
    literal for one
  - SQL text that holds two statements
- **The trials of encrypted databases in `test/encryption.zig`.** A disk in
  memory loses power, loses the process, fills up, or fails one write after
  another while a random workload runs. After each, the database has to be one
  that the workload committed, and SQLite's log may not tell of damage. The
  same trials run on a plain database, which shows that the disk keeps
  SQLite's rules. Other tests change each byte of the three files and expect
  an error. One makes the same damage in a plain database, where SQLite itself
  cannot tell damage from a crash. A trial that fails prints its seed, and
  the test runs it again when the test program gets `--seed=<seed>`.
- **The processes in `test/processes.zig`.** Each is a `test/connection.zig`
  that holds one connection and runs the SQL it is sent. SQLite's locks belong
  to a process, so connections in one process do not show all of what two
  programs may meet.
- **The check on `examples/`.** `test/examples.zig` checks that the
  examples use only the Zig layer. The step also builds each example and
  `test/measure_query.zig`.
