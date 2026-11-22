# Lint

`zig build lint`, run from the repository root, builds
[zlinter](https://github.com/gro-a-tog/zlinter) with the rules in
`build.zig` here and runs it over the library. It first runs the tests of the
project's own rules, which live in `rules/`.

| Command | What it does |
|---|---|
| `zig build lint` | Tests the project's rules, then lints the library. |
| `zig build lint -- --rule no_unused` | Runs one rule. `-- --help` lists the other options. |
| `cd lint && zig build test` | Tests the project's rules only. |

## Why the linter is a package of its own

A dependency listed in the library's `build.zig.zon` has its `build`
function compiled into every `zig build`, here and in every project that
depends on the library. A zlinter whose build script lagged a newer Zig
would then stop all of them from building. Here the library's `build.zig`
only starts a child `zig build` in this directory, so such a zlinter fails
`zig build lint` and nothing else.

`build.zig.zon` pins zlinter by commit. To move to a newer one:

    cd lint && zig fetch --save=zlinter git+https://github.com/gro-a-tog/zlinter#<commit>

## Answering a finding

Fix the code when the rule is right. When it is wrong for one line, put
zlinter's comment on the line above and say why after the dash:

    // zlinter-disable-next-line declaration_naming - a type unwrapped from an optional, which the rule reads as a value

The linter's last line counts the findings such comments silence as
"skipped".

## The project's rules

| Rule | Flags |
|---|---|
| `no_name_prefix` | A function or container-level declaration whose first word is `zig` or `sqlite`. `extern` and `export` declarations keep their C names. |
| `no_unapproved_vtable` | A struct declared as `VTable`, and a struct field named `vtable`. |

An approved interface carries the disable comment with its reason. The rule
also flags a `zlinter-disable-next-line` comment that gives no reason. It
cannot do that for `zlinter-disable-current-line` or a `zlinter-disable`
block: zlinter drops every report on the lines those cover before a rule can
object.

Both rule files are copies of the ones in the xmpp client's `lint/rules`,
as in zig-strophe. The client has a third rule, which keeps C out of every
directory but one. It does not fit a binding library, whose whole job is to
touch C. `test/examples.zig` does that job here: it keeps C out of calling
code.

## The built-in rules, and the evidence

A built-in rule is on when std itself follows it. Each one ran over the std
of Zig `0.18.0-dev.1272+2ff397f75`: 571 files, 467,323 lines. Names in
`c`, `os`, `posix`, `Target`, the ELF, Mach-O, COFF, DWARF, PDB, Wasm and
SPIR-V files, `valgrind`, `zig/llvm`, `zig/system` and `zig/c_translation`
copy a foreign format, so the counts below use the other 393 files (313,941
lines) unless they say "all std".

The test is this. Where the places a rule applies to can be counted, std
breaks it in under 5% of them. Where they cannot, std breaks it less than
once in 10,000 lines. A rule whose limit is a free number stays off, because
any limit can be tuned until std passes.

### On

| Rule | What std does |
|---|---|
| `declaration_naming` | 902 of 46,600 declarations break the style (1.9%). The length limits are off: 5,555 names are shorter than three characters. |
| `field_naming` | 594 of 16,069 fields break the style (3.7%), 505 of them enum fields in 19 files. A field that holds a type is snake_case, as in `child: type`: std has 22 of those and 4 in TitleCase. The length limits are off. |
| `function_naming` | 154 of 9,956 functions (1.5%) and 86 of 21,844 parameters (0.4%). |
| `file_naming` | 1 of 393 files. |
| `require_fmt` | No file fails `zig fmt`. |
| `switch_case_ordering` | 82 of 3,685 `else` prongs in all std are not last (2.2%). |
| `no_orelse_unreachable` | 4 uses, against 1,404 of `.?`. |
| `no_hidden_allocations` | 3 findings, in one file. |
| `no_comment_out_code` | 15 findings. |
| `no_literal_only_bool_expression` | 18 findings in 5 files. |
| `no_unused` | 204 of 3,835 private container-level declarations are unused (5.3%). On by judgment: the 16 checked by hand are all dead code, and the compiler already rejects an unused local. |
| `no_deprecated` | 548 references in 83 files, half of them three renames std has not finished, such as `std.builtin` to `std.lang`. On by judgment: each finding quotes std's own instruction, and AGENTS.md already requires the new names. |

### Off

| Rule | What std does |
|---|---|
| `require_doc_comment` | 2,910 of 6,191 public functions have no doc comment (47%), and 2,734 of 3,748 other public declarations (73%). |
| `no_redundant_comptime` | 717 of 779 `type` parameters are written `comptime T: type` (92%). |
| `no_inferred_error_unions` | 389 of 2,022 public functions that return an error infer the set (19%). |
| `no_swallow_error` | 247 `catch unreachable` and 112 empty `catch` among 1,622 `catch` expressions. |
| `field_ordering` | 417 findings in 112 files. std does not sort fields. |
| `import_ordering` | 81 findings in 73 files. std does not sort imports. |
| `require_braces` | 565 findings in 84 files. |
| `require_exhaustive_enum_switch` | 248 findings in 33 files. |
| `no_literal_args` | 336 findings in 61 files. |
| `no_panic` | 315 findings in 35 files. |
| `no_todo` | 185 findings in 62 files. |
| `require_labeled_continue` | 84 findings in 29 files. |
| `no_empty_block` | 76 findings in 24 files. std writes `{}` as the void value and as an empty branch. |
| `no_global_vars` | All 52 container-level `var` declarations. |
| `no_unsafe_undefined` | 7,426 findings, 7,365 of them scalars and buffers. |
| `max_positional_args` | A free number. 221 functions in 72 files take more than five parameters. |
| `require_errdefer_dealloc` | 23 findings in 14 files, under the line. Off because upstream marks the rule experimental, and it misreads an arena-backed list in `zig/PkgConfig.zig`. |
| `build_zig_zon` | std has no `build.zig.zon` to test it against. |
