// SPDX-License-Identifier: GPL-3.0-or-later

//! Reads the declarations out of the text of `sqlite3.h`, so that
//! `upstream.zig` can compare them with its account of the header.
//!
//! This is not a C parser. It knows the shapes `sqlite3.h` uses: a
//! `#define`, a `typedef`, a `struct` definition, a function prototype and
//! the declaration of a variable. Anything else is an error, so a new shape
//! upstream is noticed instead of skipped.
//!
//! The scanner reads every branch of every `#if`, because the account names
//! each declaration the header can make, whichever branch makes it. Two
//! branches that declare one name in two ways give two declarations.

const std = @import("std");

/// One declaration of the header.
pub const Declaration = struct {
    kind: Kind,
    /// What the declaration declares: `sqlite3_open_v2`, `SQLITE_OK`,
    /// `struct sqlite3_io_methods`.
    name: []const u8,
    /// The whole declaration with its whitespace normalised and without the
    /// closing semicolon.
    text: []const u8,

    /// What sort of thing a declaration declares.
    pub const Kind = enum {
        /// `#define NAME ...`
        macro,
        /// A `typedef` of a struct or a scalar, or a `struct` definition.
        type,
        /// A `typedef` of a function pointer.
        callback,
        /// A function prototype.
        function,
        /// A variable the library defines, such as `sqlite3_temp_directory`.
        variable,
    };
};

/// What `scan` fails with.
pub const ScanError = std.mem.Allocator.Error || error{
    /// The header has a declaration of a shape this file does not know. The
    /// declaration is printed.
    UnrecognisedDeclaration,
};

/// Every declaration in `source`, in the order the header writes them.
pub fn scan(arena: std.mem.Allocator, source: []const u8) ScanError![]const Declaration {
    const code = try stripComments(arena, source);
    var declarations: std.ArrayList(Declaration) = .empty;
    var statement: std.ArrayList(u8) = .empty;
    var depth: usize = 0;

    var lines = std.mem.splitScalar(u8, code, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");

        if (std.mem.startsWith(u8, line, "#")) {
            // A directive runs on while its lines end in a backslash.
            var directive: std.ArrayList(u8) = .empty;
            var part = line;
            while (std.mem.endsWith(u8, part, "\\")) {
                try directive.appendSlice(arena, part[0 .. part.len - 1]);
                try directive.append(arena, ' ');
                part = std.mem.trim(u8, lines.next() orelse "", " \t\r");
            }
            try directive.appendSlice(arena, part);

            const body = std.mem.trimStart(u8, directive.items[1..], " \t");
            if (!std.mem.startsWith(u8, body, "define")) continue;
            const definition = std.mem.trimStart(u8, body["define".len..], " \t");
            try declarations.append(arena, .{
                .kind = .macro,
                .name = definition[0..identifierLen(definition)],
                .text = try arena.print("#define {s}", .{try normalize(arena, definition)}),
            });
            continue;
        }

        // The braces of `extern "C" { ... }` wrap each part of the header
        // for C++.
        const is_between_statements = depth == 0 and std.mem.trim(u8, statement.items, " ").len == 0;
        if (is_between_statements and (std.mem.eql(u8, line, "extern \"C\" {") or std.mem.eql(u8, line, "}"))) continue;

        for (line) |byte| {
            switch (byte) {
                '{' => depth += 1,
                '}' => depth -|= 1,
                ';' => if (depth == 0) {
                    try declarations.append(arena, try classify(try normalize(arena, statement.items)));
                    statement.clearRetainingCapacity();
                    continue;
                },
                else => {},
            }
            try statement.append(arena, byte);
        }
        try statement.append(arena, ' ');
    }

    const rest = std.mem.trim(u8, statement.items, " ");
    if (rest.len != 0) return unrecognised(rest);
    return declarations.items;
}

fn classify(text: []const u8) ScanError!Declaration {
    if (std.mem.startsWith(u8, text, "typedef ")) {
        const brace = std.mem.findScalar(u8, text, '{') orelse text.len;
        if (std.mem.find(u8, text, "(*")) |open| {
            if (open < brace) {
                const name = text[open + 2 ..];
                return .{ .kind = .callback, .name = name[0..identifierLen(name)], .text = text };
            }
        }
        const name = lastIdentifier(text);
        if (name.len == 0) return unrecognised(text);
        return .{ .kind = .type, .name = name, .text = text };
    }
    if (std.mem.startsWith(u8, text, "struct ")) {
        const brace = std.mem.find(u8, text, " {") orelse return unrecognised(text);
        return .{ .kind = .type, .name = text[0..brace], .text = text };
    }

    // A variable: `SQLITE_API SQLITE_EXTERN char *sqlite3_temp_directory`,
    // or an array, `SQLITE_API SQLITE_EXTERN const char sqlite3_version[]`.
    const open = std.mem.findScalar(u8, text, '(') orelse {
        if (!std.mem.startsWith(u8, text, "SQLITE_API ")) return unrecognised(text);
        const end = std.mem.findScalar(u8, text, '[') orelse text.len;
        const name = lastIdentifier(text[0..end]);
        if (name.len == 0) return unrecognised(text);
        return .{ .kind = .variable, .name = name, .text = text };
    };

    // A prototype, which upstream marks with `SQLITE_API` and may mark with
    // `SQLITE_DEPRECATED` or `SQLITE_EXPERIMENTAL`.
    const name = lastIdentifier(text[0..open]);
    if (name.len == 0) return unrecognised(text);
    return .{ .kind = .function, .name = name, .text = text };
}

fn unrecognised(text: []const u8) ScanError {
    std.debug.print("\nsqlite3.h has a declaration src/header.zig does not recognise:\n  {s}\n", .{text});
    return error.UnrecognisedDeclaration;
}

/// `source` with every comment replaced by a space. A string literal is
/// copied as it is, so a `/*` inside one survives.
fn stripComments(arena: std.mem.Allocator, source: []const u8) std.mem.Allocator.Error![]const u8 {
    var code: std.ArrayList(u8) = try .initCapacity(arena, source.len);
    var state: enum { code, string, block_comment, line_comment } = .code;
    var i: usize = 0;
    while (i < source.len) : (i += 1) {
        const byte = source[i];
        const next = if (i + 1 < source.len) source[i + 1] else 0;
        switch (state) {
            .code => if (byte == '/' and next == '*') {
                state = .block_comment;
                i += 1;
            } else if (byte == '/' and next == '/') {
                state = .line_comment;
                i += 1;
            } else {
                if (byte == '"') state = .string;
                code.appendAssumeCapacity(byte);
            },
            .string => {
                code.appendAssumeCapacity(byte);
                if (byte == '\\' and next != 0) {
                    code.appendAssumeCapacity(next);
                    i += 1;
                } else if (byte == '"' or byte == '\n') {
                    // A quote that a line ends inside is an apostrophe in
                    // text the scanner never reads, such as an `#error`.
                    state = .code;
                }
            },
            .block_comment => if (byte == '*' and next == '/') {
                state = .code;
                i += 1;
                code.appendAssumeCapacity(' ');
            } else if (byte == '\n') {
                // Keep the line structure, which directives depend on.
                code.appendAssumeCapacity('\n');
            },
            .line_comment => if (byte == '\n') {
                state = .code;
                code.appendAssumeCapacity('\n');
            },
        }
    }
    return code.items;
}

/// `text` with each run of whitespace as one space, and no space after `(`
/// or `*` or before `)`, `,`, `;` or `[`. That writes a declaration on one
/// line the same way, whatever way upstream wrapped it.
fn normalize(arena: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = try .initCapacity(arena, text.len);
    var is_space_pending = false;
    for (text) |byte| {
        if (std.ascii.isWhitespace(byte)) {
            is_space_pending = out.items.len != 0;
            continue;
        }
        if (is_space_pending) {
            is_space_pending = false;
            const follows = switch (out.items[out.items.len - 1]) {
                '(', '*' => false,
                else => true,
            };
            const precedes = switch (byte) {
                ')', ',', ';', '[' => false,
                else => true,
            };
            if (follows and precedes) out.appendAssumeCapacity(' ');
        }
        out.appendAssumeCapacity(byte);
    }
    return out.items;
}

fn isIdentifierByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

fn identifierLen(text: []const u8) usize {
    for (text, 0..) |byte, i| {
        if (!isIdentifierByte(byte)) return i;
    }
    return text.len;
}

fn lastIdentifier(text: []const u8) []const u8 {
    const trimmed = std.mem.trimEnd(u8, text, " ");
    var start = trimmed.len;
    while (start > 0 and isIdentifierByte(trimmed[start - 1])) start -= 1;
    return trimmed[start..];
}

const testing = std.testing;

test "scan reads each shape sqlite3.h uses" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const declarations = try scan(arena,
        \\/* A comment with a ; and a "quote in it. */
        \\#ifndef GUARD
        \\#define GUARD
        \\#ifdef __cplusplus
        \\extern "C" {
        \\#endif
        \\#define SQLITE_VERSION        "3.54.1"  /* the /* is not a comment */
        \\#define SQLITE_OPEN_URI   0x00000040  /* Ok for sqlite3_open_v2() */
        \\#define SQLITE_IOERR_READ (SQLITE_IOERR | (1<<8))
        \\#define SQLITE_STATIC      ((sqlite3_destructor_type)0)
        \\# define sqlite3_compileoption_used(X) 0
        \\#define JOIN(a, b) a \
        \\    b
        \\#ifdef SQLITE_INT64_TYPE
        \\  typedef SQLITE_INT64_TYPE sqlite_int64;
        \\#else
        \\  typedef long long int sqlite_int64;
        \\#endif
        \\typedef struct sqlite3 sqlite3;
        \\typedef const char *sqlite3_filename;
        \\typedef struct sqlite3_snapshot {
        \\  unsigned char hidden[48];
        \\} sqlite3_snapshot;
        \\struct sqlite3_file {
        \\  const struct sqlite3_io_methods *pMethods;  /* Methods for an open file */
        \\};
        \\struct sqlite3_index_info {
        \\  int nConstraint;
        \\  struct sqlite3_index_constraint {
        \\     int iColumn;
        \\  } *aConstraint;
        \\};
        \\typedef int (*sqlite3_callback)(void*,int,char**, char**);
        \\SQLITE_API SQLITE_EXTERN const char sqlite3_version[];
        \\SQLITE_API SQLITE_EXTERN char *sqlite3_temp_directory;
        \\SQLITE_API int sqlite3_open_v2(
        \\  const char *filename,   /* Database filename (UTF-8) */
        \\  sqlite3 **ppDb,         /* OUT: SQLite db handle */
        \\  int flags,              /* Flags */
        \\  const char *zVfs        /* Name of VFS module to use */
        \\);
        \\SQLITE_API SQLITE_DEPRECATED int sqlite3_expired(sqlite3_stmt*);
        \\SQLITE_API int sqlite3_auto_extension(void(*xEntryPoint)(void));
        \\SQLITE_API int sqlite3_config(int, ...);
        \\#ifdef __cplusplus
        \\}
        \\#endif
        \\#endif
    );

    const expected = [_]Declaration{
        .{ .kind = .macro, .name = "GUARD", .text = "#define GUARD" },
        .{ .kind = .macro, .name = "SQLITE_VERSION", .text = "#define SQLITE_VERSION \"3.54.1\"" },
        .{ .kind = .macro, .name = "SQLITE_OPEN_URI", .text = "#define SQLITE_OPEN_URI 0x00000040" },
        .{ .kind = .macro, .name = "SQLITE_IOERR_READ", .text = "#define SQLITE_IOERR_READ (SQLITE_IOERR | (1<<8))" },
        .{ .kind = .macro, .name = "SQLITE_STATIC", .text = "#define SQLITE_STATIC ((sqlite3_destructor_type)0)" },
        .{ .kind = .macro, .name = "sqlite3_compileoption_used", .text = "#define sqlite3_compileoption_used(X) 0" },
        .{ .kind = .macro, .name = "JOIN", .text = "#define JOIN(a, b) a b" },
        .{ .kind = .type, .name = "sqlite_int64", .text = "typedef SQLITE_INT64_TYPE sqlite_int64" },
        .{ .kind = .type, .name = "sqlite_int64", .text = "typedef long long int sqlite_int64" },
        .{ .kind = .type, .name = "sqlite3", .text = "typedef struct sqlite3 sqlite3" },
        .{ .kind = .type, .name = "sqlite3_filename", .text = "typedef const char *sqlite3_filename" },
        .{ .kind = .type, .name = "sqlite3_snapshot", .text = "typedef struct sqlite3_snapshot { unsigned char hidden[48]; } sqlite3_snapshot" },
        .{ .kind = .type, .name = "struct sqlite3_file", .text = "struct sqlite3_file { const struct sqlite3_io_methods *pMethods; }" },
        .{ .kind = .type, .name = "struct sqlite3_index_info", .text = "struct sqlite3_index_info { int nConstraint; struct sqlite3_index_constraint { int iColumn; } *aConstraint; }" },
        .{ .kind = .callback, .name = "sqlite3_callback", .text = "typedef int (*sqlite3_callback)(void*,int,char**, char**)" },
        .{ .kind = .variable, .name = "sqlite3_version", .text = "SQLITE_API SQLITE_EXTERN const char sqlite3_version[]" },
        .{ .kind = .variable, .name = "sqlite3_temp_directory", .text = "SQLITE_API SQLITE_EXTERN char *sqlite3_temp_directory" },
        .{ .kind = .function, .name = "sqlite3_open_v2", .text = "SQLITE_API int sqlite3_open_v2(const char *filename, sqlite3 **ppDb, int flags, const char *zVfs)" },
        .{ .kind = .function, .name = "sqlite3_expired", .text = "SQLITE_API SQLITE_DEPRECATED int sqlite3_expired(sqlite3_stmt*)" },
        .{ .kind = .function, .name = "sqlite3_auto_extension", .text = "SQLITE_API int sqlite3_auto_extension(void(*xEntryPoint)(void))" },
        .{ .kind = .function, .name = "sqlite3_config", .text = "SQLITE_API int sqlite3_config(int, ...)" },
    };
    try testing.expectEqual(expected.len, declarations.len);
    for (expected, declarations) |want, found| {
        try testing.expectEqual(want.kind, found.kind);
        try testing.expectEqualStrings(want.name, found.name);
        try testing.expectEqualStrings(want.text, found.text);
    }
}
