// SPDX-License-Identifier: MIT

const std = @import("std");
const Translator = @import("translate_c").Translator;

/// The compile-time options that choose what SQLite does. docs/compiling.md
/// says why each one is here.
const library_options = [_][]const u8{
    // SQLite's default, stated: several threads may use SQLite, and a
    // connection has a mutex unless it opens without one.
    "-DSQLITE_THREADSAFE=1",
    // A double-quoted word is an identifier and never a string.
    "-DSQLITE_DQS=0",
    // Foreign keys are enforced without PRAGMA foreign_keys.
    "-DSQLITE_DEFAULT_FOREIGN_KEYS=1",
    // SQLite never loads a shared library.
    "-DSQLITE_OMIT_LOAD_EXTENSION=1",
    // Neither the deprecated functions nor the deprecated pragmas exist.
    "-DSQLITE_OMIT_DEPRECATED=1",
    // Connections cannot share a page cache, which SQLite discourages.
    "-DSQLITE_OMIT_SHARED_CACHE=1",
};

/// What SQLite's own configure finds on Linux with a current C library and
/// writes to its `sqlite_cfg.h`: the checks of `sqlite-check-common-system-deps`
/// in `autosetup/sqlite-config.tcl` of the release's autoconf archive.
const linux_options = [_][]const u8{
    "-DHAVE_STDINT_H=1",
    "-DHAVE_INTTYPES_H=1",
    "-DHAVE_MALLOC_H=1",
    "-DHAVE_GMTIME_R=1",
    "-DHAVE_ISNAN=1",
    "-DHAVE_LOCALTIME_R=1",
    "-DHAVE_USLEEP=1",
    "-DHAVE_UTIME=1",
    "-DHAVE_PREAD=1",
    "-DHAVE_PREAD64=1",
    "-DHAVE_PWRITE=1",
    "-DHAVE_PWRITE64=1",
    "-DHAVE_FDATASYNC=1",
    "-DHAVE_NANOSLEEP=1",
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const upstream = b.dependency("sqlite", .{});

    var flags: std.ArrayList([]const u8) = .empty;
    flags.appendSlice(b.allocator, &library_options) catch @panic("OOM");
    if (target.result.os.tag == .linux) flags.appendSlice(b.allocator, &linux_options) catch @panic("OOM");
    const lib_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    lib_mod.addCSourceFile(.{ .file = upstream.path("sqlite3.c"), .flags = flags.items });
    lib_mod.addIncludePath(upstream.path(""));
    const lib = b.addLibrary(.{
        .name = "sqlite3",
        .root_module = lib_mod,
        .linkage = .static,
    });
    lib.installHeader(upstream.path("sqlite3.h"), "sqlite3.h");
    b.installArtifact(lib);

    // The raw layer: sqlite3.h translated to Zig.
    const translated: Translator = .init(b, b.dependency("translate_c", .{}), .{
        .c_source_file = upstream.path("sqlite3.h"),
        .target = target,
        .optimize = optimize,
    });
    const c_mod = translated.mod;

    // The Zig layer, which is what callers import.
    const sqlite_mod = b.addModule("sqlite", .{
        .root_source_file = b.path("src/sqlite.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "c", .module = c_mod }},
    });
    sqlite_mod.linkLibrary(lib);
    addCipher(b, sqlite_mod, target);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = sqlite_mod })).step);

    // The account of sqlite3.h, checked against the header of the pinned commit.
    const upstream_mod = b.createModule(.{
        .root_source_file = b.path("src/upstream.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "sqlite", .module = sqlite_mod }},
    });
    upstream_mod.addAnonymousImport("sqlite3.h", .{ .root_source_file = upstream.path("sqlite3.h") });
    // The test reads the symbols the library defines from its archive.
    const upstream_options = b.addOptions();
    upstream_options.addOptionPath("library", lib.getEmittedBin());
    upstream_mod.addOptions("build_options", upstream_options);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{
        .name = "upstream",
        .root_module = upstream_mod,
    })).step);

    // Encrypted databases on a disk that fails. Each part takes seconds, so
    // they are programs that run side by side.
    for ([_]struct { name: []const u8, filters: []const []const u8 }{
        .{ .name = "encryption-plain", .filters = &.{"a plain database"} },
        .{ .name = "encryption-crash", .filters = &.{"an encrypted database"} },
        .{ .name = "encryption-damage", .filters = &.{"damage:"} },
    }) |part| {
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{
            .name = part.name,
            .filters = part.filters,
            .root_module = b.createModule(.{
                .root_source_file = b.path("test/encryption.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "sqlite", .module = sqlite_mod }},
            }),
        })).step);
    }

    // Processes that share an encrypted database.
    const connection = b.addExecutable(.{
        .name = "connection",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/connection.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "sqlite", .module = sqlite_mod }},
        }),
    });
    const processes_options = b.addOptions();
    processes_options.addOptionPath("connection", connection.getEmittedBin());
    const processes = b.addTest(.{
        .name = "encryption-processes",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/processes.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    processes.root_module.addOptions("build_options", processes_options);
    test_step.dependOn(&b.addRunArtifact(processes).step);

    // Mistakes that must not compile, each with text its error must hold.
    const compile_errors = [_]struct { file: []const u8, message: []const u8 }{
        .{ .file = "bind_unsigned_64", .message = "Statement.bind cannot bind a u64, which may not fit an i64; cast it to i64 first" },
        .{ .file = "bind_pointer", .message = "Statement.bind cannot bind a *const i64" },
        .{ .file = "bind_all_not_tuple", .message = "Statement.bindAll takes a tuple, found comptime_int" },
        .{ .file = "get_column_mutable_text", .message = "Statement.getColumn cannot read a []u8" },
        .{ .file = "get_row_not_struct", .message = "Statement.getRow reads a row into a struct, found i64" },
        .{ .file = "busy_handler_wrong_return", .message = "found fn (u32) bool" },
        .{ .file = "busy_handler_data_by_value", .message = "must be a pointer to one item, found u32" },
        .{ .file = "query_too_few_values", .message = "expected 2 values for 'INSERT INTO note (id, body) VALUES (?, ?)', found 1" },
        .{ .file = "query_too_many_values", .message = "expected 2 values for 'INSERT INTO note (id, body) VALUES (?, ?)', found 3" },
        .{ .file = "query_marker_wrong_type", .message = "expected i64 for parameter 1 of 'INSERT INTO note (id, body) VALUES (?{i64}, ?{text})', found *const [5:0]u8" },
        .{ .file = "query_marker_unsigned_64", .message = "the typed marker {u64} in 'SELECT body FROM note WHERE id = ?{u64}' names a u64, which may not fit an i64" },
        .{ .file = "query_field_names_no_parameter", .message = "expected a field 'body' for the parameter :body of 'INSERT INTO note (id, body) VALUES (:id, :body)'" },
        .{ .file = "query_read_pointer", .message = "the field 'id' of a row of 'SELECT id FROM note' is a *const i64, which no column can be read into" },
        .{ .file = "query_read_mutable_text", .message = "readOne cannot read a row of 'SELECT body FROM note WHERE id = ?' into a []u8, because the bytes of a column belong to the statement; readOneAlloc, readAllAlloc and nextAlloc copy them" },
        .{ .file = "query_next_mutable_text", .message = "the field 'body' of a row of query_next_mutable_text.Note is a []u8, which Iterator.next cannot fill, because the bytes of a column belong to the statement; readOneAlloc, readAllAlloc and nextAlloc copy them" },
        .{ .file = "query_skipped_parameter", .message = "'SELECT body FROM note WHERE id = ?2' has no marker for parameter 1, which a higher number skips" },
        .{ .file = "query_unclosed_quote", .message = "'SELECT body FROM note WHERE body = 'it''s' opens a ' without closing it" },
        .{ .file = "query_enum_marker_wrong_enum", .message = "expected an exhaustive enum named Direction for parameter 1 of 'UPDATE note SET direction = ?{Direction}', found query_enum_marker_wrong_enum.Color" },
        .{ .file = "query_enum_marker_literal", .message = "expected an exhaustive enum named Direction for parameter 1 of 'UPDATE note SET direction = ?{Direction}', found @EnumLiteral()" },
        .{ .file = "query_two_statements", .message = "'UPDATE note SET body = ?{text}; DELETE FROM note' holds more than one statement, and a query.Statement compiles one; make one for each" },
    };
    for (compile_errors) |case| {
        const object = b.addObject(.{
            .name = case.file,
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("test/compile_errors/{s}.zig", .{case.file})),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "sqlite", .module = sqlite_mod }},
            }),
        });
        object.expect_errors = .{ .contains = case.message };
        test_step.dependOn(&object.step);
    }

    // The examples: each is built, gets a step that runs it, and is checked
    // for using nothing but the Zig layer.
    const examples = exampleNames(b);
    const examples_options = b.addOptions();
    examples_options.addOption([]const []const u8, "examples", examples);
    const examples_check_mod = b.createModule(.{
        .root_source_file = b.path("test/examples.zig"),
        .target = target,
        .optimize = optimize,
    });
    examples_check_mod.addOptions("build_options", examples_options);
    for (examples) |file| {
        const source = b.path(b.pathJoin(&.{ "examples", file }));
        examples_check_mod.addAnonymousImport(file, .{ .root_source_file = source });

        const name = std.Io.Dir.path.stem(file);
        const exe = b.addExecutable(.{
            .name = name,
            .root_module = b.createModule(.{
                .root_source_file = source,
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "sqlite", .module = sqlite_mod }},
            }),
        });
        test_step.dependOn(&exe.step);

        const run = b.addRunArtifact(exe);
        run.addPassthruArgs();
        b.step(b.fmt("example-{s}", .{name}), b.fmt("Run examples/{s}", .{file})).dependOn(&run.step);
    }
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{
        .name = "examples",
        .root_module = examples_check_mod,
    })).step);

    // Times `sqlite.query` against the bind and step calls that do the same
    // work. Run it with -Doptimize=ReleaseFast.
    const measure_exe = b.addExecutable(.{
        .name = "measure-query",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/measure_query.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "sqlite", .module = sqlite_mod }},
        }),
    });
    test_step.dependOn(&measure_exe.step);
    const measure = b.addRunArtifact(measure_exe);
    measure.has_side_effects = true;
    b.step("measure-query", "Time sqlite.query against the bind and step calls, per row").dependOn(&measure.step);

    // The linter runs as a child build, so a zlinter that lags a newer Zig
    // fails this step alone.
    const lint = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "lint", "--" });
    lint.setCwd(b.path("lint"));
    lint.addPassthruArgs();
    lint.has_side_effects = true;
    const lint_step = b.step("lint", "Check the code against the conventions std follows");
    lint_step.dependOn(&lint.step);
}

/// Adds the cipher of `src/encryption.zig` as objects of their own. They are
/// optimized in every build, since a page takes 200 times as long otherwise.
fn addCipher(b: *std.Build, sqlite_mod: *std.Build.Module, target: std.Build.ResolvedTarget) void {
    const cpu = target.result.cpu;
    // A build for any x86_64 processor gets a second object for the ones with
    // AES, which almost all are, and chooses between the two as it runs.
    const has_accelerated = cpu.arch == .x86_64 and !(cpu.has(.x86, .aes) and cpu.has(.x86, .avx));

    const encryption_options = b.addOptions();
    encryption_options.addOption(bool, "has_accelerated", has_accelerated);
    sqlite_mod.addOptions("encryption_options", encryption_options);

    sqlite_mod.addObject(cipherObject(b, target, ""));
    if (has_accelerated) {
        var query = target.query;
        query.cpu_features_add.addFeature(@backingInt(std.Target.x86.Feature.aes));
        query.cpu_features_add.addFeature(@backingInt(std.Target.x86.Feature.avx));
        sqlite_mod.addObject(cipherObject(b, b.resolveTargetQuery(query), "_aesni"));
    }
}

fn cipherObject(b: *std.Build, target: std.Build.ResolvedTarget, suffix: []const u8) *std.Build.Step.Compile {
    const options = b.addOptions();
    options.addOption([]const u8, "suffix", suffix);
    const mod = b.createModule(.{
        .root_source_file = b.path("src/encryption/aegis256.zig"),
        .target = target,
        .optimize = .fast,
        // A program may link the objects into a shared library.
        .pic = true,
    });
    mod.addOptions("build_options", options);
    return b.addObject(.{ .name = b.fmt("aegis256{s}", .{suffix}), .root_module = mod });
}

/// The files under `examples/`, sorted.
fn exampleNames(b: *std.Build) []const []const u8 {
    const graph = b.graph;
    const io = graph.io;
    b.dependOnDirectoryContents(b.path("examples"));
    var dir = b.package.root.openDir(io, "examples", .{ .iterate = true }) catch |err|
        std.debug.panic("cannot open the examples directory: {t}", .{err});
    defer dir.close(io);

    var names: std.ArrayList([]const u8) = .empty;
    var entries = dir.iterate();
    while (entries.next(io) catch |err| std.debug.panic("cannot list the examples directory: {t}", .{err})) |entry| {
        // Every file is an example, so that none escapes the check.
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".zig")) {
            std.debug.panic("examples/{s} is not a Zig file. The directory holds one .zig file per example.", .{entry.name});
        }
        names.append(graph.arena, graph.dupeString(entry.name)) catch @panic("OOM");
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lessThan(_: void, a: []const u8, b_name: []const u8) bool {
            return std.mem.lessThan(u8, a, b_name);
        }
    }.lessThan);
    return names.items;
}
