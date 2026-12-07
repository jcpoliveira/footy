//! Menu bar agent: a status item that opens the Footy window (Settings,
//! Models and Debug tabs) on left click and a menu with Quit on right click.

const objc = @import("objc.zig");
const ui = @import("ui.zig");
const debug = @import("debug.zig");
const settings = @import("settings.zig");
const models = @import("models.zig");
const speech = @import("speech.zig");
const audio_output = @import("audio_output.zig");

const Id = objc.Id;
const Sel = objc.Sel;
const send = objc.send;
const nsString = objc.nsString;

const NSApplicationActivationPolicyAccessory: objc.NSInteger = 1;
const NSVariableStatusItemLength: objc.CGFloat = -1;
const NSWindowStyleMaskTitled: objc.NSUInteger = 1 << 0;
const NSWindowStyleMaskClosable: objc.NSUInteger = 1 << 1;
const NSWindowStyleMaskMiniaturizable: objc.NSUInteger = 1 << 2;
const NSBackingStoreBuffered: objc.NSUInteger = 2;
const NSEventMaskLeftMouseUp: u64 = 1 << 2;
const NSEventMaskRightMouseUp: u64 = 1 << 4;
const NSEventTypeRightMouseUp: objc.NSUInteger = 4;

const window_width: objc.CGFloat = 520;
const window_height: objc.CGFloat = 620;

/// Menu bar icons, one per state; all share one frame so switching never shifts the item.
const Icon = enum { idle, loading, speaking };
const icon_files = [_]struct { svg: []const u8, template: bool, description: [*:0]const u8 }{
    // Template images follow light/dark menu bars; the speaking icon keeps its green.
    .{ .svg = @embedFile("footy.svg"), .template = true, .description = "Footy" },
    .{ .svg = @embedFile("loading.svg"), .template = true, .description = "Footy, loading the model" },
    .{ .svg = @embedFile("active.svg"), .template = false, .description = "Footy, speaking" },
};

extern fn dispatch_async_f(queue: *anyopaque, context: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void;
extern var _dispatch_main_q: u8;

// AppKit state; only touched on the main thread.
var ns_app: Id = undefined;
var status_item: Id = undefined;
var menu: Id = undefined;
var window: Id = undefined;
/// Main thread: images for `Icon` (null if AppKit could not read the SVG) and the state behind it.
var icons: [icon_files.len]?Id = undefined;
var speaking = false;
var loading = false;

/// Sets up the status item and runs the AppKit event loop. Must be called on the main thread.
pub fn run() void {
    const pool = objc.objc_autoreleasePoolPush();

    ns_app = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
    // No Dock icon or app menu, even when launched outside the .app bundle.
    _ = send(objc.BOOL, ns_app, "setActivationPolicy:", .{NSApplicationActivationPolicyAccessory});

    const controller_class = objc.defineClass("FootyController", "NSObject", .{
        .{ "statusItemClicked:", "v@:@", &statusItemClicked },
    });
    const controller = send(Id, send(Id, controller_class, "alloc", .{}), "init", .{});

    settings.migrateLegacyDefaults();
    // Built up front so the Debug log and the global shortcut work before the window is first shown.
    speech.init();
    window = createWindow();
    audio_output.watch();

    menu = objc.new("NSMenu");
    const quit_item = send(Id, send(Id, objc.class("NSMenuItem"), "alloc", .{}), "initWithTitle:action:keyEquivalent:", .{
        nsString("Quit Footy"),
        objc.sel("terminate:"),
        nsString("q"),
    });
    send(void, quit_item, "setTarget:", .{ns_app});
    send(void, menu, "addItem:", .{quit_item});

    const status_bar = send(Id, objc.class("NSStatusBar"), "systemStatusBar", .{});
    status_item = send(Id, send(Id, status_bar, "statusItemWithLength:", .{NSVariableStatusItemLength}), "retain", .{});
    for (&icons, icon_files) |*icon, file| {
        icon.* = send(?Id, send(Id, objc.class("NSImage"), "alloc", .{}), "initWithData:", .{
            send(Id, objc.class("NSData"), "dataWithBytes:length:", .{ @as([*]const u8, file.svg.ptr), @as(objc.NSUInteger, file.svg.len) }),
        });
        if (icon.*) |img| {
            send(void, img, "setTemplate:", .{@as(objc.BOOL, if (file.template) objc.YES else objc.NO)});
            send(void, img, "setAccessibilityDescription:", .{nsString(file.description)});
        }
    }
    showIcon();
    const button = send(Id, status_item, "button", .{});
    send(void, button, "setTarget:", .{controller});
    send(void, button, "setAction:", .{objc.sel("statusItemClicked:")});
    _ = send(objc.NSInteger, button, "sendActionOn:", .{NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp});

    objc.objc_autoreleasePoolPop(pool);
    send(void, ns_app, "run", .{});
}

/// The speech worker is busy with a read (or not). Main thread.
pub fn setSpeaking(on: bool) void {
    speaking = on;
    showIcon();
}

/// A model starts or finishes loading into memory. Any thread.
pub fn postLoading(on: bool) void {
    dispatch_async_f(&_dispatch_main_q, null, if (on) &loadingOnMain else &loadedOnMain);
}

fn loadingOnMain(_: ?*anyopaque) callconv(.c) void {
    loading = true;
    showIcon();
}

fn loadedOnMain(_: ?*anyopaque) callconv(.c) void {
    loading = false;
    showIcon();
}

/// Loading wins over speaking: a read waits on the model before it makes a sound.
fn showIcon() void {
    const icon: Icon = if (loading) .loading else if (speaking) .speaking else .idle;
    const button = send(Id, status_item, "button", .{});
    if (icons[@intFromEnum(icon)]) |img| {
        send(void, button, "setImage:", .{img});
    } else {
        send(void, button, "setTitle:", .{nsString("Footy")});
    }
}

fn statusItemClicked(_: Id, _: Sel, sender: ?Id) callconv(.c) void {
    const event = send(?Id, ns_app, "currentEvent", .{});
    if (event != null and send(objc.NSUInteger, event.?, "type", .{}) == NSEventTypeRightMouseUp) {
        // Attach the menu only for this click so left clicks keep reaching this action.
        send(void, status_item, "setMenu:", .{menu});
        send(void, sender, "performClick:", .{@as(?Id, null)});
        send(void, status_item, "setMenu:", .{@as(?Id, null)});
        return;
    }
    showWindow();
}

fn showWindow() void {
    if (send(objc.BOOL, ns_app, "respondsToSelector:", .{objc.sel("activate")}) == objc.YES) {
        send(void, ns_app, "activate", .{});
    } else {
        send(void, ns_app, "activateIgnoringOtherApps:", .{objc.YES});
    }
    send(void, window, "makeKeyAndOrderFront:", .{@as(?Id, null)});
    // macOS 14+ activation is cooperative and may be refused; still put the window on top.
    send(void, window, "orderFrontRegardless", .{});
}

fn createWindow() Id {
    const w = send(Id, send(Id, objc.class("NSWindow"), "alloc", .{}), "initWithContentRect:styleMask:backing:defer:", .{
        ui.rect(0, 0, window_width, window_height),
        NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable,
        NSBackingStoreBuffered,
        objc.NO,
    });
    // Closing only hides the window; it is reused on the next click.
    send(void, w, "setReleasedWhenClosed:", .{objc.NO});
    send(void, w, "setTitle:", .{nsString("Footy")});

    // The Debug page owns the log the other pages write to, so it is built first.
    const debug_page = debug.createPage();
    const tab_view = objc.new("NSTabView");
    addTab(tab_view, "Settings", settings.createPage());
    addTab(tab_view, "Models", models.createPage());
    addTab(tab_view, "Debug", debug_page);
    ui.add(send(Id, w, "contentView", .{}), tab_view, ui.rect(12, 12, window_width - 24, window_height - 20), ui.Autoresize.width | ui.Autoresize.height);

    send(void, w, "center", .{});
    return w;
}

fn addTab(tab_view: Id, title: [*:0]const u8, page: Id) void {
    const item = send(Id, send(Id, objc.class("NSTabViewItem"), "alloc", .{}), "initWithIdentifier:", .{nsString(title)});
    send(void, item, "setLabel:", .{nsString(title)});
    send(void, item, "setView:", .{page});
    send(void, tab_view, "addTabViewItem:", .{item});
}
