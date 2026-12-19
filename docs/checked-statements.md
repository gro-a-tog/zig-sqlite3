# Checked statements

`sqlite.query` holds statements whose SQL text the compiler reads. The
compiler counts the parameters of each statement, checks the values of
every call against them, and reads rows into Zig types in one call. This
document describes it in full. The [README](../README.md) has an example.

## The statement type

`sqlite.query.Statement(sql)` is the type of a statement compiled from SQL
text known at compile time. `prepare` compiles it on a connection, and
`finalize` frees it. The type keeps the text that SQLite compiles in its
declaration `sql`, and the parameters in `parameters`. A program keeps such
statements in fields of that type. SQL text that exists only at run time
goes through `Database.prepare`.

## How the compiler reads SQL text

The compiler reads the text the way SQLite's tokenizer does. It skips
strings, quoted names and comments, and it numbers the parameters as SQLite
does. It fails to compile when SQLite could not read the text the same way,
for example when the text leaves a quote open. `prepare` then asks SQLite
for the number and the names of the parameters, and fails with
`error.Misuse` when they differ from the compiler's.

Text with more than one statement does not compile, because a statement of
`sqlite.query` compiles one. Whitespace, comments and semicolons may follow
it, as `Database.prepare` allows. The compiler finds where a statement ends
the way `sqlite3_incomplete` in SQLite's `complete.c` does. So a semicolon
in the body of a trigger, between `CREATE TRIGGER` and its `END`, does not
end the statement.

## Binding values

Every run binds a value to each parameter.

- **A tuple binds by position.** Its first value goes to the parameter that
  SQLite numbers 1, and it holds exactly one value for each parameter.
- **A struct binds by name,** so every parameter needs a name. A field binds
  every parameter that has its name after the prefix, so `.id` binds `:id`,
  `@id` and `$id`. A field that names no parameter does not compile, and
  neither does a parameter without a field.

A value whose parameter has no typed marker binds the way `Statement.bind`
binds it.

### Typed markers

A typed marker puts a type in braces right after a marker, as in `?{i64}`,
`?2{text}` and `:body{?text}`. SQLite never sees the braces. The value of
that parameter coerces to the type, as an argument coerces to the type of a
function parameter, and binds as that type. So `?{f64}` binds the literal
`3` as a floating-point number.

The names of the types come from zig-sqlite:

- `bool`
- the integer types, `usize` and `isize`
- `f16`, `f32` and `f64`
- text as `text`, `[]const u8` or `[]u8`
- `sqlite.Blob` as `blob`
- each of them after `?`, for a value that may be NULL

An integer type must fit `i64`, and a float type must fit `f64`, because
SQLite's integers are 64-bit signed integers and its real numbers are
doubles. So `?{u64}` and `?{f128}` do not compile, and neither does
`?{usize}` on a 64-bit target, where `usize` is `u64`. Name `?{i64}`
instead and cast the value to `i64` first, or name `?{f64}` for a float.

### Enums in typed markers

A typed marker may also name an enum, by a name that is none of those
above, as `?{Direction}` and `?{Store.Trust}` do. The compiler cannot reach
the enum from the SQL text, so it checks the name instead:

- The value's type must be an exhaustive enum whose name is `Direction` or
  ends in `.Direction`.
- The value binds as the name of its tag, the way `Statement.bind` binds an
  enum and `getColumn` reads one back.
- A path such as `Store.Trust` tells apart two enums with the same name.
- An enum literal such as `.incoming` carries no enum type, so it does not
  compile there.

In `parameters`, the type of such a marker is `NamedEnum("Direction")`.

## Reading rows

Each call below reads rows as a `T`. A struct reads the columns in order,
one field for each. Any other type reads the only column. The types are
those that `Statement.getColumn` reads, and like it, these calls read a
column without converting its datatype.

| Call | Returns | Text and blobs in the rows |
|---|---|---|
| `readOne(T, values, diagnostics)` | the first row, or null | belong to the statement until it runs again, resets or finalizes |
| `readOneAlloc(T, allocator, values, diagnostics)` | the first row, or null | are copies in memory from `allocator` |
| `readAllAlloc(T, allocator, values, diagnostics)` | every row, in a slice from `allocator` | are copies in memory from `allocator` |
| `next(diagnostics)` of `iterate(T, values)` | the next row, or null after the last | belong to the statement until the next call |
| `nextAlloc(allocator, diagnostics)` of `iterate(T, values)` | the next row, or null after the last | are copies in memory from `allocator` |
| `hasRow(values, diagnostics)` | whether the statement returns a row | are not read |

`exec(values, diagnostics)` runs a statement to its end and skips the rows
it returns. `hasRow` steps once, reads no column and resets the statement,
which suits a check whether a row exists.

A row from `readOne` that holds text or a blob keeps the statement on that
row, and with it a read transaction. This lasts until the statement runs
again or `reset` ends the run. For a row without text or blobs, `readOne`
resets the statement before it returns. `readOneAlloc` always does.

A column that does not fit its field fails with the error of `getColumn`,
and the diagnostics name the column and the field. A row with another
number of columns than `T` reads fails with `error.TypeMismatch` in every
build mode, and the diagnostics say how many columns `T` reads.

## Copies and secrets

The copies belong to the caller. An arena frees them together, as std's own
functions that read into Zig types expect. A call that fails frees the
copies it made.

A `[]u8` field takes a copy of text or of a blob, which the caller may
change. Read a secret, such as a private key, into a `[]u8` field, and wipe
it with `std.crypto.secureZero` before you free it. A call that fails wipes
the copies it made in `[]u8` fields the same way before it frees them.

`Allocator.free` alone does not wipe memory. The bytes it writes over a
block in safe builds may be left out of a ReleaseFast build. A `[]const u8`
or `sqlite.Blob` copy is freed without a wipe. The copy of a value that
SQLite itself keeps is SQLite's to manage.

## Compile errors

A compile error of `sqlite.query` points into `src/query.zig`, because Zig
reports a `@compileError` where it is written. It does the same for the
format errors of `std.Io.Writer.print`. The message names the SQL text, the
parameter or the field it is about, and the function, such as `readOne`.

Under `referenced by:`, Zig lists the calls that led to the error. By
default it lists only the first two, and both may be inside `sqlite.query`
or inside a wrapper of yours. `zig build -freference-trace` lists all of
them, down to the line in your code that made the call.

An error that `Statement.bind` gives for a parameter without a typed marker
names the type it cannot bind, but not the statement. The reference trace
leads to it too.

## Performance

`zig build measure-query -Doptimize=ReleaseFast` times inserts, a scan, and
lookups by key, each done both ways. The statements of `sqlite.query` and
the bind and step calls that do the same work take the same time per row,
within the noise of the measurement. The one difference is the reset that
`readOne` makes for a row without text, which costs what a call to `reset`
costs.

## What comes from zig-sqlite

`sqlite.query` ports two features of
[zig-sqlite](https://github.com/vrischmann/zig-sqlite) by Vincent
Rischmann, from a copy of zig-sqlite updated for Zig master:

- The check of a statement's values at compile time, with the syntax of
  typed markers and the names of their types.
- Reading rows into Zig types, which zig-sqlite does with `one`,
  `oneAlloc`, `all`, and an iterator with `next` and `nextAlloc`.

The port is new code on these bindings. Where zig-sqlite differs, the port
follows this document:

- A tuple binds by position and a struct by name, and the compiler checks
  the names. zig-sqlite binds a field that names no parameter by its
  position.
- A value coerces to the type of its typed marker. zig-sqlite asks for
  exactly that type.
- zig-sqlite's `one`, `oneAlloc`, `all` and `iterator` are `readOne`,
  `readOneAlloc`, `readAllAlloc` and `iterate` here, because a function
  name in zig-sqlite3 starts with a verb. The iterator keeps `next` and
  `nextAlloc`, the names std gives an iterator's functions.
- A failure fills an optional `?*Diagnostics`. Text that `readOne` reads
  belongs to the statement, as with `getColumn`. zig-sqlite reads such text
  into an array.
- The compiler reads comments and numbered parameters as SQLite does, and
  `prepare` checks the result against SQLite.

zig-sqlite and zig-sqlite3 are both under the MIT license. `src/query.zig`
begins with zig-sqlite's copyright and permission notice, as that license
requires.
