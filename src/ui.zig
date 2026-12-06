//! Small AppKit view helpers. Tab pages use flipped views so frames are laid
//! out from the top-left corner.

const objc = @import("objc.zig");

const Id = objc.Id;
const send = objc.send;

pub const Autoresize = struct {
    pub const min_x: objc.NSUInteger = 1;
    pub const width: objc.NSUInteger = 2;
    pub const max_x: objc.NSUInteger = 4;
    pub const min_y: objc.NSUInteger = 8;
    pub const height: objc.NSUInteger = 16;
    /// In a flipped view this is the bottom margin, i.e. "stick to the top".
    pub const max_y: objc.NSUInteger = 32;
};

const NSFontWeightRegular: objc.CGFloat = 0;
const NSBezelBorder: objc.NSUInteger = 2;
const NSButtonTypeMomentaryPushIn: objc.NSUInteger = 7;
const NSBezelStylePush: objc.NSUInteger = 1;

/// Initial size of a tab page. NSTabView resizes pages to its content area and
/// subviews follow via their autoresizing masks.
pub const page_width: objc.CGFloat = 480;
pub const page_height: objc.CGFloat = 540;
pub const margin: objc.CGFloat = 16;

pub fn rect(x: objc.CGFloat, y: objc.CGFloat, width: objc.CGFloat, height: objc.CGFloat) objc.NSRect {
    return .{ .origin = .{ .x = x, .y = y }, .size = .{ .width = width, .height = height } };
}

var flipped_view_class: ?Id = null;

fn isFlipped(_: Id, _: objc.Sel) callconv(.c) objc.BOOL {
    return objc.YES;
}

/// An NSView whose origin is the top-left corner.
pub fn flippedView(frame: objc.NSRect) Id {
    const cls = flipped_view_class orelse blk: {
        const cls = objc.defineClass("FootyFlippedView", "NSView", .{
            .{ "isFlipped", objc.bool_encoding ++ "@:", &isFlipped },
        });
        flipped_view_class = cls;
        break :blk cls;
    };
    return send(Id, send(Id, cls, "alloc", .{}), "initWithFrame:", .{frame});
}

pub fn add(parent: Id, child: Id, frame: objc.NSRect, autoresize: objc.NSUInteger) void {
    send(void, child, "setFrame:", .{frame});
    send(void, child, "setAutoresizingMask:", .{autoresize});
    send(void, parent, "addSubview:", .{child});
}

pub fn label(text: Id, font: Id) Id {
    const field = send(Id, objc.class("NSTextField"), "labelWithString:", .{text});
    send(void, field, "setFont:", .{font});
    return field;
}

pub fn systemFont(size: objc.CGFloat) Id {
    return send(Id, objc.class("NSFont"), "systemFontOfSize:", .{size});
}

pub fn boldFont(size: objc.CGFloat) Id {
    return send(Id, objc.class("NSFont"), "boldSystemFontOfSize:", .{size});
}

pub fn monospacedFont(size: objc.CGFloat) Id {
    return send(Id, objc.class("NSFont"), "monospacedSystemFontOfSize:weight:", .{ size, NSFontWeightRegular });
}

pub fn color(name: [*:0]const u8) Id {
    return send(Id, objc.class("NSColor"), name, .{});
}

/// A push button of class `class_name` (NSButton or a subclass).
pub fn button(class_name: [*:0]const u8, title: Id, target: ?Id, action: [*:0]const u8) Id {
    const b = send(Id, send(Id, objc.class(class_name), "alloc", .{}), "initWithFrame:", .{rect(0, 0, 0, 0)});
    send(void, b, "setButtonType:", .{NSButtonTypeMomentaryPushIn});
    send(void, b, "setBezelStyle:", .{NSBezelStylePush});
    send(void, b, "setTitle:", .{title});
    send(void, b, "setTarget:", .{target});
    send(void, b, "setAction:", .{objc.sel(action)});
    return b;
}

pub const TextArea = struct { scroll_view: Id, text_view: Id };

/// A bordered, scrollable, read-only (but selectable) monospaced text view.
pub fn textArea() TextArea {
    const scroll_view = send(Id, objc.class("NSTextView"), "scrollableTextView", .{});
    send(void, scroll_view, "setBorderType:", .{NSBezelBorder});
    const text_view = send(Id, scroll_view, "documentView", .{});
    send(void, text_view, "setEditable:", .{objc.NO});
    send(void, text_view, "setFont:", .{monospacedFont(12)});
    return .{ .scroll_view = scroll_view, .text_view = text_view };
}
