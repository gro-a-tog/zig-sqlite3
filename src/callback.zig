// SPDX-License-Identifier: GPL-3.0-or-later

//! Checks typed Zig handlers at compile time, so that each can be wrapped
//! into the C callback SQLite calls.
//!
//! C passes every callback a `void *userdata`. Here a handler declares the
//! real type of its data as its last parameter, and the function that
//! registers it takes a value of exactly that type. A handler that needs no
//! data leaves the parameter out, and the caller passes `{}`.

const std = @import("std");

/// One kind of handler.
pub const Shape = struct {
    /// What compile errors call it, for example "a stanza handler".
    name: []const u8,
    /// The parameters every handler of this kind takes, before its data.
    params: []const type,
    /// What it returns.
    returns: Returns,
    /// Whether `null` may be passed in place of a handler, to remove it.
    is_nullable: bool = false,

    pub const Returns = union(enum) {
        /// Exactly this type.
        exactly: type,
        /// An error union with this payload. An error tells SQLite the
        /// callback failed.
        error_union_of: type,
    };
};

/// The type of the data a handler of type `Handler` takes: the type of its
/// last parameter, or `void` when it has none or `Handler` is the type of
/// `null`. Rejects a handler that does not fit `shape`.
pub fn UserData(comptime Handler: type, comptime shape: Shape) type {
    if (Handler == @TypeOf(null)) {
        if (shape.is_nullable) return void;
        @compileError(shape.name ++ " cannot be null");
    }
    const function = switch (@typeInfo(Handler)) {
        .@"fn" => |function| function,
        else => @compileError(shape.name ++ " must be a function, found " ++ @typeName(Handler)),
    };
    const count = function.param_types.len;
    if (count != shape.params.len and count != shape.params.len + 1) {
        @compileError(shape.name ++ " must be " ++ describe(shape) ++ ", found " ++ @typeName(Handler));
    }
    for (shape.params, function.param_types[0..shape.params.len]) |Expected, Actual| {
        if (Actual != Expected) {
            @compileError(shape.name ++ " must be " ++ describe(shape) ++ ", found " ++ @typeName(Handler));
        }
    }
    // zlinter-disable-next-line declaration_naming - a type unwrapped from an optional, which the rule reads as a value
    const Return = function.return_type orelse
        @compileError(shape.name ++ " cannot have a generic return type");
    const return_fits = switch (shape.returns) {
        .exactly => |Expected| Return == Expected,
        .error_union_of => |Payload| switch (@typeInfo(Return)) {
            .error_union => |error_union| error_union.payload == Payload,
            else => false,
        },
    };
    if (!return_fits) {
        @compileError(shape.name ++ " must be " ++ describe(shape) ++ ", found " ++ @typeName(Handler));
    }
    if (count == shape.params.len) return void;

    // zlinter-disable-next-line declaration_naming - a type unwrapped from an optional, which the rule reads as a value
    const Data = function.param_types[count - 1] orelse
        @compileError("the data parameter of " ++ shape.name ++ " cannot be generic");
    if (!isSinglePointer(Data)) {
        @compileError("the data parameter of " ++ shape.name ++ " must be a pointer to one item, found " ++ @typeName(Data));
    }
    return Data;
}

fn isSinglePointer(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => |pointer| pointer.size == .one,
        .optional => |optional| switch (@typeInfo(optional.child)) {
            .pointer => |pointer| pointer.size == .one,
            else => false,
        },
        else => false,
    };
}

/// The signature `shape` asks for, for compile errors.
fn describe(comptime shape: Shape) []const u8 {
    comptime {
        var text: []const u8 = "fn (";
        for (shape.params) |Param| text = text ++ @typeName(Param) ++ ", ";
        text = text ++ "data: *T) ";
        text = text ++ switch (shape.returns) {
            .exactly => |Return| @typeName(Return),
            .error_union_of => |Payload| "E!" ++ @typeName(Payload),
        };
        return text ++ ", where the data parameter is optional";
    }
}

/// `data` as the `void *userdata` C stores.
pub fn toUserData(data: anytype) ?*anyopaque {
    if (@TypeOf(data) == void) return null;
    return @ptrCast(@constCast(data));
}

/// Calls `handler` with `args`, then with `userdata` as its typed data when
/// it takes any.
pub inline fn call(
    comptime handler: anytype,
    comptime Data: type,
    args: anytype,
    userdata: ?*anyopaque,
) @typeInfo(@TypeOf(handler)).@"fn".return_type.? {
    if (Data == void) return @call(.auto, handler, args);
    const data: Data = @ptrCast(@alignCast(userdata));
    return @call(.auto, handler, args ++ .{data});
}

const testing = std.testing;

test "UserData is the type of the handler's last parameter" {
    const shape: Shape = .{ .name = "a test handler", .params = &.{u8}, .returns = .{ .exactly = bool } };
    const handlers = struct {
        fn withData(_: u8, _: *u32) bool {
            return true;
        }
        fn withOptionalData(_: u8, _: ?*const u32) bool {
            return true;
        }
        fn withoutData(_: u8) bool {
            return true;
        }
    };
    try testing.expectEqual(*u32, UserData(@TypeOf(handlers.withData), shape));
    try testing.expectEqual(?*const u32, UserData(@TypeOf(handlers.withOptionalData), shape));
    try testing.expectEqual(void, UserData(@TypeOf(handlers.withoutData), shape));
}

test "call passes the data back with its type" {
    const handlers = struct {
        fn add(amount: u32, total: *u32) void {
            total.* += amount;
        }
        fn double(amount: u32) u32 {
            return amount * 2;
        }
    };
    var total: u32 = 1;
    call(handlers.add, *u32, .{@as(u32, 41)}, toUserData(&total));
    try testing.expectEqual(@as(u32, 42), total);
    try testing.expectEqual(@as(u32, 8), call(handlers.double, void, .{@as(u32, 4)}, toUserData({})));
}
