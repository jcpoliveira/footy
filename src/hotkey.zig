//! One system-wide hotkey via Carbon's RegisterEventHotKey, which needs no
//! Accessibility permission. Presses are delivered on the main thread by the
//! AppKit run loop.

const EventTargetRef = *opaque {};
const EventHandlerCallRef = *opaque {};
const EventRef = *opaque {};
const EventHotKeyRef = *opaque {};
const EventHandlerProc = *const fn (EventHandlerCallRef, EventRef, ?*anyopaque) callconv(.c) i32;
const EventTypeSpec = extern struct { event_class: u32, event_kind: u32 };
const EventHotKeyID = extern struct { signature: u32, id: u32 };

extern fn GetApplicationEventTarget() EventTargetRef;
extern fn InstallEventHandler(target: EventTargetRef, handler: EventHandlerProc, num_types: usize, types: [*]const EventTypeSpec, user_data: ?*anyopaque, out_ref: ?*?*anyopaque) i32;
extern fn RegisterEventHotKey(key_code: u32, modifiers: u32, id: EventHotKeyID, target: EventTargetRef, options: u32, out_ref: *?EventHotKeyRef) i32;
extern fn UnregisterEventHotKey(ref: EventHotKeyRef) i32;

const kEventClassKeyboard: u32 = 0x6B657962; // 'keyb'
const kEventHotKeyPressed: u32 = 5;
const signature: u32 = 0x46745479; // 'FtTy'

/// Carbon modifier masks, as passed to `register`.
pub const Modifier = struct {
    pub const command: u32 = 0x0100;
    pub const shift: u32 = 0x0200;
    pub const option: u32 = 0x0800;
    pub const control: u32 = 0x1000;
};

var registered: ?EventHotKeyRef = null;
var on_press: *const fn () void = undefined;

fn handleEvent(_: EventHandlerCallRef, _: EventRef, _: ?*anyopaque) callconv(.c) i32 {
    on_press();
    return 0;
}

/// Installs the event handler; call once before `register`.
pub fn install(callback: *const fn () void) void {
    on_press = callback;
    const spec = [_]EventTypeSpec{.{ .event_class = kEventClassKeyboard, .event_kind = kEventHotKeyPressed }};
    const status = InstallEventHandler(GetApplicationEventTarget(), &handleEvent, spec.len, &spec, null, null);
    if (status != 0) @panic("InstallEventHandler failed");
}

/// Replaces the current hotkey. Returns the OSStatus (0 on success); on failure no hotkey is registered.
pub fn register(key_code: u32, modifiers: u32) i32 {
    unregister();
    return RegisterEventHotKey(key_code, modifiers, .{ .signature = signature, .id = 1 }, GetApplicationEventTarget(), 0, &registered);
}

pub fn unregister() void {
    const ref = registered orelse return;
    _ = UnregisterEventHotKey(ref);
    registered = null;
}
