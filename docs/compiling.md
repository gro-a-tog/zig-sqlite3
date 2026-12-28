# How SQLite is compiled

`build.zig` compiles `sqlite3.c` from the pinned commit of the
[sqlite](https://github.com/gro-a-tog/sqlite) package, unchanged. This
document gives the reason for each compile-time option the build sets.

## Options

`build.zig` compiles `sqlite3.c` with these options.
`sqlite.isCompileOptionUsed` and `PRAGMA compile_options` report them.

| Option | Why |
|---|---|
| `SQLITE_THREADSAFE=1` | This is SQLite's default, stated in the build. Threads may share a connection, because SQLite holds a mutex around each call, and a connection may open without the mutex. `SQLITE_THREADSAFE=2` would remove that choice. |
| `SQLITE_DQS=0` | A double-quoted word is always an identifier. Otherwise SQLite reads `"name"` as a string when no column has that name, which hides a typo. sqlite.org recommends this option. |
| `SQLITE_DEFAULT_FOREIGN_KEYS=1` | SQLite enforces a FOREIGN KEY constraint from the moment a connection opens. Otherwise each connection has to run `PRAGMA foreign_keys = ON` first, and one that forgets corrupts the data without an error. |
| `SQLITE_OMIT_LOAD_EXTENSION` | SQLite cannot load a shared library, so no SQL text can make it run code from a file. SQLite's own configure script for the amalgamation offers this option as `--disable-load-extension`. |
| `SQLITE_OMIT_DEPRECATED` | The deprecated functions and pragmas do not exist, so nothing can call them. sqlite.org recommends this option. |
| `SQLITE_OMIT_SHARED_CACHE` | Connections cannot share a page cache. SQLite discourages that mode, and leaving it out removes checks from the code that reads pages. sqlite.org recommends this option. |

sqlite.org warns that an `SQLITE_OMIT_*` option may not work with the
amalgamation, because some of them change the parser. The three above leave
the parser alone. Two of them are on sqlite.org's list of recommended
options, which sqlite.org tests together. SQLite's configure script for the
amalgamation offers the third.

## Defines on Linux

On Linux, `build.zig` also defines what SQLite's configure script finds
there, such as `HAVE_USLEEP`, `HAVE_FDATASYNC` and `HAVE_PREAD`. With them,
SQLite uses those functions instead of its fallbacks. The list follows the
checks in `autosetup/sqlite-config.tcl` of the release's autoconf archive.

## The cipher

`src/encryption/aegis256.zig` is compiled apart from the module, always with
`-Doptimize=fast`. In a debug build of the module AEGIS-256 takes 90 µs for a
page of 4096 bytes and not 0.4 µs, which makes a program slow to work on.

For an x86-64 target without the AES instructions, such as the baseline
processor, the build compiles the file a second time with them.
`src/encryption/Cipher.zig` asks the processor and chooses one of the two.
[encryption.md](encryption.md) has the times.

## Settings left at their defaults

Other options stay at SQLite's defaults, because a program can choose them
at run time:

- **`synchronous` stays FULL.** sqlite.org recommends NORMAL with WAL. That
  setting can lose the latest commits after a power loss, though it does
  not corrupt the database. A program sets `PRAGMA synchronous` itself.
- **Temporary tables and indices go to files** unless `PRAGMA temp_store`
  says otherwise. A program that keeps secrets sets it to MEMORY.
- **SQLite tracks how much memory it uses,** which costs a mutex around
  each allocation. `SQLITE_DEFAULT_MEMSTATUS=0` would save that cost, but
  it would make SQLite's memory statistics read 0.

## Features the build leaves out

`src/upstream.zig` lists the features this build does not compile as
`not_compiled`, each with the option that would compile it. A test reads
the symbol table of the compiled library. It fails when a function that an
entry needs is missing, or when a function that an entry says the build
leaves out is present.
