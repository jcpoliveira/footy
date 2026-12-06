//! Minimal Objective-C runtime bindings.

const std = @import("std");
const builtin = @import("builtin");

pub const Id = *opaque {};
pub const Sel = *opaque {};
pub const Imp = *const anyopaque;

/// `BOOL` is `bool` on arm64 and `signed char` on x86_64.
pub const BOOL = if (builtin.cpu.arch == .x86_64) i8 else bool;
pub const YES: BOOL = if (BOOL == bool) true else 1;
pub const NO: BOOL = if (BOOL == bool) false else 0;
/// Type encoding of `BOOL`, for method signatures passed to `defineClass`.
pub const bool_encoding = if (BOOL == bool) "B" else "c";

pub const CGFloat = f64;
pub const NSInteger = isize;
pub const NSUInteger = usize;
pub const NSPoint = extern struct { x: CGFloat, y: CGFloat };
pub const NSSize = extern struct { width: CGFloat, height: CGFloat };
pub const NSRect = extern struct { origin: NSPoint, size: NSSize };

const ObjcSuper = extern struct { receiver: Id, super_class: Id };

extern "c" fn objc_getClass(name: [*:0]const u8) ?Id;
extern "c" fn sel_registerName(name: [*:0]const u8) Sel;
extern "c" fn objc_allocateClassPair(superclass: Id, name: [*:0]const u8, extra_bytes: usize) ?Id;
extern "c" fn objc_registerClassPair(cls: Id) void;
extern "c" fn class_addMethod(cls: Id, name: Sel, imp: Imp, types: [*:0]const u8) BOOL;
extern "c" fn objc_msgSend() void;
extern "c" fn objc_msgSendSuper() void;
pub extern "c" fn objc_autoreleasePoolPush() *anyopaque;
pub extern "c" fn objc_autoreleasePoolPop(pool: *anyopaque) void;

pub fn class(name: [*:0]const u8) Id {
    return objc_getClass(name) orelse @panic("Objective-C class not found");
}

pub fn sel(name: [*:0]const u8) Sel {
    return sel_registerName(name);
}

/// Sends `selector` to `target` with `args` (a tuple of C-ABI values).
/// Struct returns are not supported (x86_64 would need `objc_msgSend_stret`).
pub fn send(comptime R: type, target: anytype, selector: [*:0]const u8, args: anytype) R {
    return invoke(R, &objc_msgSend, target, sel(selector), args);
}

/// Like `send`, but starts the method lookup at `superclass` (`[super selector]`).
pub fn sendSuper(comptime R: type, target: Id, superclass: Id, selector: [*:0]const u8, args: anytype) R {
    var super: ObjcSuper = .{ .receiver = target, .super_class = superclass };
    return invoke(R, &objc_msgSendSuper, &super, sel(selector), args);
}

fn invoke(comptime R: type, comptime func: *const fn () callconv(.c) void, receiver: anytype, s: Sel, args: anytype) R {
    const T = @TypeOf(receiver);
    const A = @typeInfo(@TypeOf(args)).@"struct".field_types;
    return switch (A.len) {
        0 => @as(*const fn (T, Sel) callconv(.c) R, @ptrCast(func))(receiver, s),
        1 => @as(*const fn (T, Sel, A[0]) callconv(.c) R, @ptrCast(func))(receiver, s, args[0]),
        2 => @as(*const fn (T, Sel, A[0], A[1]) callconv(.c) R, @ptrCast(func))(receiver, s, args[0], args[1]),
        3 => @as(*const fn (T, Sel, A[0], A[1], A[2]) callconv(.c) R, @ptrCast(func))(receiver, s, args[0], args[1], args[2]),
        4 => @as(*const fn (T, Sel, A[0], A[1], A[2], A[3]) callconv(.c) R, @ptrCast(func))(receiver, s, args[0], args[1], args[2], args[3]),
        5 => @as(*const fn (T, Sel, A[0], A[1], A[2], A[3], A[4]) callconv(.c) R, @ptrCast(func))(receiver, s, args[0], args[1], args[2], args[3], args[4]),
        else => @compileError("objc.send supports at most 5 arguments"),
    };
}

/// Registers a subclass of `superclass` whose methods are `{ selector, type encoding, imp }` tuples.
pub fn defineClass(name: [*:0]const u8, superclass: [*:0]const u8, methods: anytype) Id {
    const cls = objc_allocateClassPair(class(superclass), name, 0) orelse @panic("Objective-C class already exists");
    inline for (methods) |m| {
        if (class_addMethod(cls, sel(m[0]), @ptrCast(m[2]), m[1]) == NO) @panic("class_addMethod failed");
    }
    objc_registerClassPair(cls);
    return cls;
}

/// `[[Class alloc] init]`; the caller owns the result.
pub fn new(class_name: [*:0]const u8) Id {
    return send(Id, send(Id, class(class_name), "alloc", .{}), "init", .{});
}

pub fn nsString(str: [*:0]const u8) Id {
    return send(Id, class("NSString"), "stringWithUTF8String:", .{str});
}

/// Formats into a short NSString. Only for small, bounded messages.
pub fn nsFormat(comptime fmt: []const u8, args: anytype) Id {
    var buf: [256]u8 = undefined;
    const str = std.mem.printSentinel(&buf, fmt, args, 0) catch @panic("nsFormat message too long");
    return nsString(str.ptr);
}

/// `[a stringByAppendingString:b]` for each of `parts`.
pub fn concat(parts: anytype) Id {
    var result: Id = parts[0];
    inline for (1..parts.len) |i| result = send(Id, result, "stringByAppendingString:", .{@as(Id, parts[i])});
    return result;
}

pub fn nsArray(items: []const Id) Id {
    return send(Id, class("NSArray"), "arrayWithObjects:count:", .{ items.ptr, items.len });
}
