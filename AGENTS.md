# Working in this repository

Zig bindings for SQLite, the embedded SQL database engine. `README.md` has
what a user needs and the build commands. `docs/design.md` has the rules the
Zig layer follows and how Zig names follow C names, `docs/compiling.md` the
compile-time options, and `docs/upgrading.md` the procedure for a new SQLite
release.
This file holds the rules the code cannot tell you.

## Zig master is the only Zig

The project follows Zig master and never pins a version. Remembered Zig is
stale here: `@cImport` is gone, `std.builtin` is `std.lang`, `packed struct`
is `bitpack struct`, `**` is gone, and `@typeInfo` has a new shape.

The installed std is the source of truth (`zig env` prints `std_dir`). Study
it before every write to a Zig file, small edits included: find the std code
that does the same kind of thing, read it, and model yours on it. You are
ready to write when you can name the std file your code follows.

When a name is missing from std or the compiler, it was renamed or removed on
master. Find the commit that did it in Zig's history
(`codeberg.org/ziglang/zig`, file history of the std file) and use what
replaced it.

## Name things the way std does

- Group with namespaces. A language or module prefix on a Zig name is a
  defect.
- Functions are camelCase and verb-first, booleans read `isX` or `hasX`,
  namespaces and values are snake_case, and a struct field is snake_case even
  when it holds a type.
- A type nests under the type it belongs to and spells its words out:
  `Database.OpenFlags`, `Database.CheckpointMode`. Abbreviate only where std
  does.

## Comments

Comments follow std's. A doc comment states the contract in one to three
lines: what the declaration does or returns, who owns memory, what its
errors mean. An inline comment says why when the code cannot: a
specification section, a constraint of a platform or library, an
invariant. History, dates, incidents and the paths of notes outside the
code belong in commit messages, since a reader of the code cannot use
them.

## Become the language

Write Zig the way std is written. Other projects depend on this library, so
it assumes nothing about any one of them. For every idiom, find how the
installed std does the same thing and do it that way. `docs/design.md` has a table
of the std files the current code follows. Add a row when you add an idiom.

- Use std's own interfaces where they fit: `std.mem.Allocator` for memory, a
  `format` method and `*std.Io.Writer` for printing, `std.Io.Duration` for
  time.
- What std already has is left to std. SQLite's allocator, `printf`,
  dynamic strings, mutexes and random numbers are accounted for in
  `src/upstream.zig` as replaced, with the std declaration named.
- Reach first for concrete types, typed callbacks and comptime generics. std
  has four hand-built interfaces in its 569 files: `Allocator`, `Io`,
  `Io.Reader` and `Io.Writer`. A new interface is justified only when a
  caller must supply its own implementation of several operations that
  outlives one call. Raise it with the user before building one. A VFS is
  such a case, and it is not bound.

## Two requirements hold together

Neither gives way to the other.

The bindings are idiomatic Zig with strong types. Calling code holds no
pointer to a C object and never writes a pointer cast. The section "How the
Zig layer is written" in `docs/design.md` lists the rules, and
`test/examples.zig` enforces the result on `examples/`.

The bindings follow upstream C. There is one Zig function for each C
function they bind. Its name is the one std would give it: verb first
(`sqlite3_wal_checkpoint_v2` is `Database.checkpointWal`), a constructor on
the type it makes (`sqlite3_open_v2` is `Database.open`), no abbreviations
std would not use. Find the closest std precedent for each name. The section
"How a Zig name relates to its C name" in `docs/design.md` records the
conventions and the choices already made.

Its doc comment says "Wraps" and the C name, which is how a C programmer
finds the Zig form, and `src/upstream.zig` accounts for every declaration in
`sqlite3.h`. Binding a function means changing its entry there from
`unbound` to `bound`. An enum member or a flag that stands for a macro names
the macro in its doc comment, and a test compares their values.

A failure is an error from `Error`. A function whose failure SQLite explains
in words takes a `?*Diagnostics` last. A function that hands over memory
takes a `std.mem.Allocator` and ends in `Alloc`.

## The checked layer

`src/query.zig` is `sqlite.query`, the statements whose SQL text the
compiler checks. It calls only public declarations of the bindings and no C
function, and the bindings never call it. It does not follow C function for
function, so `src/upstream.zig` has no entry for it and its doc comments say
no "Wraps". When it needs something the bindings lack, bind that first.

Parts of it come from zig-sqlite under the MIT license. Keep the notice at
the top of `src/query.zig`, and copy it to the top of any other file that
takes code from zig-sqlite.

Its function names follow std as the rest of the bindings do, verb first,
even where zig-sqlite chose other names. zig-sqlite's `one`, `oneAlloc`,
`all` and `iterator` are `readOne`, `readOneAlloc`, `readAllAlloc` and
`iterate` here, and the iterator keeps std's `next`. `docs/design.md` names the
std functions that each name follows.

Its parser follows SQLite's tokenizer, and `prepare` checks the parser
against SQLite. Each parser test prepares its SQL text, so SQLite checks a
new case too. Before and after a change to how it binds or reads, run
`zig build measure-query -Doptimize=ReleaseFast`, and report both.

## Upstream's C is read-only

`build.zig.zon` pins one commit of `gro-a-tog/sqlite`, which holds the
amalgamation of one release as sqlite.org published it. The build compiles
that file as it is. A compile-time option belongs in `build.zig` with its
reason in `docs/compiling.md`. When a change to the C file looks unavoidable, stop
and tell the user.

## Dependencies live on GitHub

The copy of SQLite and translate-c, which translates `sqlite3.h` since Zig
master's build system no longer does, are the only dependencies. Ask the
user before adding another. An approved one is hosted under
`github.com/gro-a-tog` first, and `build.zig.zon` points at it by commit.

Programs pin commits of `master`, so never rewrite it or force a push to
it.

## License

The project is MIT. Each source file starts with the SPDX line. A file with
code from zig-sqlite also keeps zig-sqlite's copyright and permission
notice, as `src/query.zig` does.

## Proof

A change is done when you have run it and seen it work. Run `zig build test`
and `zig build lint`; `lint/README.md` explains each lint rule. Tests write
only to databases in memory and to temporary directories.

Report the real output, including failures.

## Commits

Hooks gate every commit. Write the body as whole sentences in active voice
and check it against the pstack `unslop` skill, then end the commit command
with the shell comment `# unslopped`. Leave out AI attribution lines; the hook
rejects them.
