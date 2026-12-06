//! Short, soft sounds around reading: a higher beep when it starts, a lower
//! one when it finishes or is stopped (each optional in Settings), and an
//! always-on low double beep when a read cannot happen (no model, no text,
//! model or audio failure). The tones are synthesized once into in-memory WAV
//! data and played with NSSound, which uses the default output like speech.
//! Main thread only; use `postError` from other threads.

const std = @import("std");
const objc = @import("objc.zig");
const settings = @import("settings.zig");
const debug = @import("debug.zig");

const Id = objc.Id;
const send = objc.send;

extern fn dispatch_async_f(queue: *anyopaque, context: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void;
extern var _dispatch_main_q: u8;

const sample_rate = 44_100;
const fade_ms = 12;
/// Peak amplitude (0–1): clearly audible but well below speech.
const amplitude = 0.22;
const header_size = 44;

/// A sound is a sequence of tones; frequency 0 is silence.
pub const Tone = struct { frequency: f64, ms: u32 };

pub const start_tones = [_]Tone{.{ .frequency = 880, .ms = 90 }};
pub const end_tones = [_]Tone{.{ .frequency = 587, .ms = 90 }};
pub const error_tones = [_]Tone{
    .{ .frequency = 311, .ms = 80 },
    .{ .frequency = 0, .ms = 60 },
    .{ .frequency = 233, .ms = 120 },
};

var start_sound: ?Id = null;
var end_sound: ?Id = null;
var error_sound: ?Id = null;

/// Beep for a read starting, if enabled.
pub fn playStart() void {
    if (settings.beepBefore()) play(&start_sound, &start_tones);
}

/// Beep for a read finishing or being stopped, if enabled.
pub fn playEnd() void {
    if (settings.beepAfter()) play(&end_sound, &end_tones);
}

/// Error sound for a read that could not happen. Always on.
pub fn playError() void {
    play(&error_sound, &error_tones);
}

/// `playError` from any thread.
pub fn postError() void {
    dispatch_async_f(&_dispatch_main_q, null, &errorOnMain);
}

fn errorOnMain(_: ?*anyopaque) callconv(.c) void {
    playError();
}

fn play(sound: *?Id, comptime tones: []const Tone) void {
    const s = sound.* orelse blk: {
        const wav = renderWav(tones);
        const data = send(Id, objc.class("NSData"), "dataWithBytes:length:", .{ @as([*]const u8, &wav), @as(objc.NSUInteger, wav.len) });
        const created = send(?Id, send(Id, objc.class("NSSound"), "alloc", .{}), "initWithData:", .{data}) orelse {
            return debug.log(objc.nsString("beeps: could not create the sound"));
        };
        sound.* = created;
        break :blk created;
    };
    // Restart if it is still playing.
    _ = send(objc.BOOL, s, "stop", .{});
    _ = send(objc.BOOL, s, "play", .{});
}

fn frames(ms: u32) usize {
    return sample_rate * ms / 1000;
}

fn frameCount(comptime tones: []const Tone) usize {
    var total: usize = 0;
    for (tones) |tone| total += frames(tone.ms);
    return total;
}

/// Sine tones with raised-cosine fades (no clicks), as a 16-bit mono WAV file.
pub fn renderWav(comptime tones: []const Tone) [header_size + frameCount(tones) * 2]u8 {
    const frame_count = comptime frameCount(tones);
    var wav: [header_size + frame_count * 2]u8 = undefined;
    writeHeader(&wav, frame_count);

    const fade_frames: f64 = @floatFromInt(frames(fade_ms));
    var offset: usize = 0;
    inline for (tones) |tone| {
        const count = frames(tone.ms);
        for (0..count) |i| {
            const t: f64 = @floatFromInt(i);
            const edge = @min(t, @as(f64, @floatFromInt(count - 1 - i)));
            const envelope = if (edge < fade_frames) 0.5 - 0.5 * @cos(std.math.pi * edge / fade_frames) else 1.0;
            const value = amplitude * envelope * @sin(2.0 * std.math.pi * tone.frequency * t / sample_rate);
            const sample: i16 = @intFromFloat(value * 32767.0);
            std.mem.writeInt(i16, wav[header_size + (offset + i) * 2 ..][0..2], sample, .little);
        }
        offset += count;
    }
    return wav;
}

fn writeHeader(wav: []u8, frame_count: usize) void {
    const data_size: u32 = @intCast(frame_count * 2);
    @memcpy(wav[0..4], "RIFF");
    std.mem.writeInt(u32, wav[4..8], 36 + data_size, .little);
    @memcpy(wav[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, wav[16..20], 16, .little); // fmt chunk size
    std.mem.writeInt(u16, wav[20..22], 1, .little); // PCM
    std.mem.writeInt(u16, wav[22..24], 1, .little); // mono
    std.mem.writeInt(u32, wav[24..28], sample_rate, .little);
    std.mem.writeInt(u32, wav[28..32], sample_rate * 2, .little); // byte rate
    std.mem.writeInt(u16, wav[32..34], 2, .little); // block align
    std.mem.writeInt(u16, wav[34..36], 16, .little); // bits per sample
    @memcpy(wav[36..40], "data");
    std.mem.writeInt(u32, wav[40..44], data_size, .little);
}
