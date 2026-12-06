//! The system audio output device, as seen by CoreAudio: its name, and a
//! Debug-log line whenever the default output changes (speakers, headphones,
//! Bluetooth, …). Speech always plays on the default output.

const objc = @import("objc.zig");
const debug = @import("debug.zig");

const Id = objc.Id;

const AudioObjectID = u32;
const PropertyAddress = extern struct { selector: u32, scope: u32, element: u32 };
const PropertyListener = *const fn (AudioObjectID, u32, [*]const PropertyAddress, ?*anyopaque) callconv(.c) i32;

extern fn AudioObjectGetPropertyData(object: AudioObjectID, address: *const PropertyAddress, qualifier_size: u32, qualifier: ?*const anyopaque, data_size: *u32, data: *anyopaque) i32;
extern fn AudioObjectAddPropertyListener(object: AudioObjectID, address: *const PropertyAddress, listener: PropertyListener, client_data: ?*anyopaque) i32;

const kAudioObjectSystemObject: AudioObjectID = 1;
const kAudioObjectPropertyScopeGlobal: u32 = 0x676C6F62; // 'glob'
const kAudioObjectPropertyElementMain: u32 = 0;
const kAudioHardwarePropertyDefaultOutputDevice: u32 = 0x644F7574; // 'dOut'
const kAudioObjectPropertyName: u32 = 0x6C6E616D; // 'lnam'

const default_output: PropertyAddress = .{
    .selector = kAudioHardwarePropertyDefaultOutputDevice,
    .scope = kAudioObjectPropertyScopeGlobal,
    .element = kAudioObjectPropertyElementMain,
};

/// Name of the current default output device (autoreleased), or "unknown device".
pub fn defaultOutputName() Id {
    var device: AudioObjectID = 0;
    var size: u32 = @sizeOf(AudioObjectID);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &default_output, 0, null, &size, &device) != 0 or device == 0) {
        return objc.nsString("unknown device");
    }
    const name_address: PropertyAddress = .{
        .selector = kAudioObjectPropertyName,
        .scope = kAudioObjectPropertyScopeGlobal,
        .element = kAudioObjectPropertyElementMain,
    };
    var name: ?Id = null;
    size = @sizeOf(?Id);
    if (AudioObjectGetPropertyData(device, &name_address, 0, null, &size, @ptrCast(&name)) != 0) return objc.nsString("unknown device");
    // The HAL returns the CFString retained; hand it to the autorelease pool.
    return objc.send(Id, name orelse return objc.nsString("unknown device"), "autorelease", .{});
}

/// Logs the current output and every later change of the default output device. Main thread, once.
pub fn watch() void {
    debug.log(objc.concat(.{ objc.nsString("audio: output is "), defaultOutputName() }));
    if (AudioObjectAddPropertyListener(kAudioObjectSystemObject, &default_output, &onDefaultOutputChanged, null) != 0) {
        debug.log(objc.nsString("audio: could not watch the output device"));
    }
}

/// CoreAudio HAL thread.
fn onDefaultOutputChanged(_: AudioObjectID, _: u32, _: [*]const PropertyAddress, _: ?*anyopaque) callconv(.c) i32 {
    const pool = objc.objc_autoreleasePoolPush();
    defer objc.objc_autoreleasePoolPop(pool);
    debug.postLog(objc.concat(.{ objc.nsString("audio: output changed to "), defaultOutputName() }));
    return 0;
}
