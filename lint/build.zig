// SPDX-License-Identifier: GPL-3.0-or-later

//! Builds the linter and runs it over the library, one directory up.
//!
//! The linter is a package of its own so that the library's build never
//! compiles zlinter's build script: a dependency listed in the library's
//! `build.zig.zon` has its `build` function compiled into every `zig build`,
//! here and in every project that depends on the library. A zlinter that
//! lags a newer Zig then fails `zig build lint` and nothing else.
//!
//! A built-in rule is in the set when std's own code follows it. README.md
//! in this directory has the numbers for each rule, on and off.

const std = @import("std");
const zlinter = @import("zlinter");

pub fn build(b: *std.Build) void {
    const test_step = b.step("test", "Test the project's own rules");
    const zlinter_dependency = b.dependency("zlinter", .{});
    const zlinter_module = zlinter_dependency.module("zlinter");
    for ([_][]const u8{ "no_name_prefix", "no_unapproved_vtable" }) |name| {
        const rule_tests = b.addTest(.{
            .name = name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("rules/{s}.zig", .{name})),
                .target = b.graph.host,
                .imports = &.{.{ .name = "zlinter", .module = zlinter_module }},
            }),
        });
        test_step.dependOn(&b.addRunArtifact(rule_tests).step);
    }

    var builder = zlinter.builder(b, .{ .dependency = zlinter_dependency });

    // Names. std has no limit on the length of a name, so those checks are off.
    builder.addRule(.{ .builtin = .declaration_naming }, .{
        .decl_name_min_len = .off,
        .decl_name_max_len = .off,
    });
    builder.addRule(.{ .builtin = .field_naming }, .{
        // std names a field that holds a type like any other field: `child: type`.
        .struct_field_that_is_type = .{ .@"error" = .snake_case },
        .error_field_min_len = .off,
        .error_field_max_len = .off,
        .enum_field_min_len = .off,
        .enum_field_max_len = .off,
        .struct_field_min_len = .off,
        .struct_field_max_len = .off,
        .union_field_min_len = .off,
        .union_field_max_len = .off,
    });
    builder.addRule(.{ .builtin = .function_naming }, .{});
    builder.addRule(.{ .builtin = .file_naming }, .{});

    // Dead and outdated code.
    builder.addRule(.{ .builtin = .no_unused }, .{ .container_declaration = .@"error" });
    builder.addRule(.{ .builtin = .no_deprecated }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .no_comment_out_code }, .{ .severity = .@"error" });

    // Idioms std keeps to.
    builder.addRule(.{ .builtin = .require_fmt }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .no_hidden_allocations }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .no_orelse_unreachable }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .no_literal_only_bool_expression }, .{});
    builder.addRule(.{ .builtin = .switch_case_ordering }, .{ .else_is_last = .@"error" });

    // The project's own rules.
    builder.addRule(.{ .custom = .{ .name = "no_name_prefix", .path = "rules/no_name_prefix.zig" } }, .{
        // The language, and the module, whose name C puts in front of every name.
        .prefixes = &[_][]const u8{ "zig", "sqlite" },
    });
    builder.addRule(.{ .custom = .{ .name = "no_unapproved_vtable", .path = "rules/no_unapproved_vtable.zig" } }, .{});

    builder.addPaths(.{
        .include_dirs = &.{
            b.path("../src"),
            b.path("../test"),
            b.path("../examples"),
            b.path("rules"),
        },
        .include_files = &.{
            b.path("../build.zig"),
            b.path("build.zig"),
        },
    });

    // Run from the library's root, so the linter reports paths relative to it.
    const run_linter = builder.build();
    run_linter.cast(std.Build.Step.Run).?.setCwd(b.path(".."));
    // A rule that fails its own tests has no business judging the library.
    run_linter.dependOn(test_step);

    const lint_step = b.step("lint", "Lint the library, after testing the project's own rules");
    lint_step.dependOn(run_linter);
}
