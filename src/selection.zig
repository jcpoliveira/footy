//! Reads the text selected in the frontmost app.
//!
//! 1. Accessibility: the focused element's AXSelectedText. Native text views
//!    answer this directly and the clipboard is never touched.
//! 2. Otherwise a synthetic ⌘C (browsers, Electron apps, terminals): wait for
//!    the pasteboard to change, take its text, then put the previous
//!    pasteboard contents back.
//!
//! Both need the Accessibility permission. The ⌘C wait is asynchronous so the
//! main thread never blocks.

const std = @import("std");
const objc = @import("objc.zig");
const debug = @import("debug.zig");

const Id = objc.Id;
const send = objc.send;
const nsString = objc.nsString;

// ApplicationServices (HIServices)
const AXUIElementRef = *opaque {};
extern fn AXIsProcessTrusted() u8;
extern fn AXIsProcessTrustedWithOptions(options: Id) u8;
extern var kAXTrustedCheckOptionPrompt: Id;
extern fn AXUIElementCreateSystemWide() AXUIElementRef;
extern fn AXUIElementSetMessagingTimeout(element: AXUIElementRef, seconds: f32) i32;
extern fn AXUIElementCopyAttributeValue(element: *anyopaque, attribute: Id, value: *?*anyopaque) i32;
extern fn CFRelease(object: *anyopaque) void;
extern fn CFGetTypeID(object: *anyopaque) usize;
extern fn CFStringGetTypeID() usize;

// CoreGraphics events
const CGEventRef = *opaque {};
extern fn CGEventCreateKeyboardEvent(source: ?*anyopaque, key_code: u16, key_down: bool) ?CGEventRef;
extern fn CGEventSetFlags(event: CGEventRef, flags: u64) void;
extern fn CGEventPost(tap: u32, event: CGEventRef) void;
const kCGHIDEventTap: u32 = 0;
const kCGEventFlagMaskCommand: u64 = 0x100000;
const kVK_ANSI_C: u16 = 0x08;

// libdispatch
extern fn dispatch_time(when: u64, delta_ns: i64) u64;
extern fn dispatch_after_f(when: u64, queue: *anyopaque, context: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void;
extern var _dispatch_main_q: u8;
const DISPATCH_TIME_NOW: u64 = 0;

extern var NSPasteboardTypeString: Id;

/// Receives the selected text, or null when nothing is selected or it cannot be read.
pub const Callback = *const fn (?Id) void;

const poll_interval_ns: i64 = 20_000_000;
/// Give the frontmost app up to 300 ms to answer ⌘C before reporting no selection.
const max_polls = 15;
/// After that, check once more in case a slow app answers late and overwrites the clipboard.
const late_check_ns: i64 = 500_000_000;

var pending: ?Callback = null;
/// Retained copy of the pasteboard items from before the synthetic ⌘C.
var saved_items: ?Id = null;
var change_count_before: objc.NSInteger = 0;
var polls: u32 = 0;

/// Calls `callback` (on the main thread) with the current selection. Main thread.
pub fn read(callback: Callback) void {
    if (AXIsProcessTrusted() == 0) {
        // Shows the system prompt that leads to Privacy & Security → Accessibility.
        const prompt = send(Id, objc.class("NSDictionary"), "dictionaryWithObject:forKey:", .{
            send(Id, objc.class("NSNumber"), "numberWithBool:", .{objc.YES}),
            kAXTrustedCheckOptionPrompt,
        });
        _ = AXIsProcessTrustedWithOptions(prompt);
        debug.log(nsString("selection: needs Accessibility permission (System Settings → Privacy & Security → Accessibility)"));
        return callback(null);
    }
    if (accessibilitySelection()) |text| {
        debug.log(nsString("selection: read via Accessibility"));
        return callback(text);
    }
    copySelection(callback);
}

fn accessibilitySelection() ?Id {
    const system = AXUIElementCreateSystemWide();
    defer CFRelease(system);
    // Do not hang on an unresponsive app.
    _ = AXUIElementSetMessagingTimeout(system, 0.5);

    var focused: ?*anyopaque = null;
    if (AXUIElementCopyAttributeValue(system, nsString("AXFocusedUIElement"), &focused) != 0) return null;
    const element = focused orelse return null;
    defer CFRelease(element);

    var value: ?*anyopaque = null;
    if (AXUIElementCopyAttributeValue(element, nsString("AXSelectedText"), &value) != 0) return null;
    const selected = value orelse return null;
    if (CFGetTypeID(selected) != CFStringGetTypeID()) {
        CFRelease(selected);
        return null;
    }
    const text = send(Id, @as(Id, @ptrCast(selected)), "autorelease", .{});
    return if (isBlank(text)) null else text;
}

fn isBlank(text: Id) bool {
    const trimmed = send(Id, text, "stringByTrimmingCharactersInSet:", .{
        send(Id, objc.class("NSCharacterSet"), "whitespaceAndNewlineCharacterSet", .{}),
    });
    return send(objc.NSUInteger, trimmed, "length", .{}) == 0;
}

fn pasteboard() Id {
    return send(Id, objc.class("NSPasteboard"), "generalPasteboard", .{});
}

/// Text on the general pasteboard, if any (the fallback when nothing is selected).
pub fn clipboardText() ?Id {
    return send(?Id, pasteboard(), "stringForType:", .{NSPasteboardTypeString});
}

fn copySelection(callback: Callback) void {
    const pb = pasteboard();
    change_count_before = send(objc.NSInteger, pb, "changeCount", .{});
    saved_items = snapshot(pb);
    postCommandC();
    pending = callback;
    polls = 0;
    schedulePoll();
}

/// Deep copy of every item and type on the pasteboard, so it can be restored.
fn snapshot(pb: Id) Id {
    const copies = objc.new("NSMutableArray");
    const items = send(?Id, pb, "pasteboardItems", .{}) orelse return copies;
    const item_count = send(objc.NSUInteger, items, "count", .{});
    for (0..item_count) |i| {
        const item = send(Id, items, "objectAtIndex:", .{i});
        const copy = objc.new("NSPasteboardItem");
        const types = send(Id, item, "types", .{});
        for (0..send(objc.NSUInteger, types, "count", .{})) |t| {
            const pasteboard_type = send(Id, types, "objectAtIndex:", .{t});
            if (send(?Id, item, "dataForType:", .{pasteboard_type})) |data| {
                _ = send(objc.BOOL, copy, "setData:forType:", .{ data, pasteboard_type });
            }
        }
        send(void, copies, "addObject:", .{copy});
        send(void, copy, "release", .{});
    }
    return copies;
}

fn postCommandC() void {
    inline for (.{ true, false }) |key_down| {
        if (CGEventCreateKeyboardEvent(null, kVK_ANSI_C, key_down)) |event| {
            CGEventSetFlags(event, kCGEventFlagMaskCommand);
            CGEventPost(kCGHIDEventTap, event);
            CFRelease(event);
        }
    }
}

fn schedulePoll() void {
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, poll_interval_ns), &_dispatch_main_q, null, &poll);
}

fn poll(_: ?*anyopaque) callconv(.c) void {
    const pb = pasteboard();
    if (send(objc.NSInteger, pb, "changeCount", .{}) != change_count_before) {
        const copied = send(?Id, pb, "stringForType:", .{NSPasteboardTypeString});
        restore(pb, saved_items.?);
        const text = if (copied) |c| (if (isBlank(c)) null else c) else null;
        if (text != null) debug.log(nsString("selection: read via ⌘C"));
        return finish(text);
    }
    polls += 1;
    if (polls >= max_polls) {
        // Nothing copied yet: report no selection, but keep the snapshot so a
        // late ⌘C answer can still be undone.
        scheduleLateCheck(saved_items.?);
        saved_items = null;
        return finish(null);
    }
    schedulePoll();
}

/// Puts back what the user had on the clipboard before the synthetic ⌘C.
fn restore(pb: Id, items: Id) void {
    _ = send(objc.NSInteger, pb, "clearContents", .{});
    _ = send(objc.BOOL, pb, "writeObjects:", .{items});
}

/// State for one late check; owns its retained `items`, independent of any newer read.
const LateCheck = struct {
    items: Id,
    change_count_before: objc.NSInteger,
};

fn scheduleLateCheck(items: Id) void {
    const check = std.heap.c_allocator.create(LateCheck) catch {
        send(void, items, "release", .{});
        return;
    };
    check.* = .{ .items = items, .change_count_before = change_count_before };
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, late_check_ns), &_dispatch_main_q, check, &lateCheck);
}

fn lateCheck(context: ?*anyopaque) callconv(.c) void {
    const check: *LateCheck = @ptrCast(@alignCast(context.?));
    defer std.heap.c_allocator.destroy(check);
    defer send(void, check.items, "release", .{});
    const pb = pasteboard();
    // Skip while a newer read is polling: restoring would look like its ⌘C answer.
    if (pending == null and send(objc.NSInteger, pb, "changeCount", .{}) != check.change_count_before) {
        debug.log(nsString("selection: late ⌘C answer, restoring clipboard"));
        restore(pb, check.items);
    }
}

fn finish(text: ?Id) void {
    if (saved_items) |items| send(void, items, "release", .{});
    saved_items = null;
    const callback = pending.?;
    pending = null;
    callback(text);
}
