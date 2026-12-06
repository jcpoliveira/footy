//! Pieces shared by the engines that run on sherpa-onnx's offline TTS
//! (Kokoro, Kitten): model creation with timing logs and streaming synthesis.
//! Worker queue only.

const std = @import("std");
const sherpa = @import("sherpa_onnx");
const objc = @import("objc.zig");
const debug = @import("debug.zig");
const engine_mod = @import("engine.zig");

pub const Tts = sherpa.SherpaOnnxOfflineTts;
pub const Config = sherpa.SherpaOnnxOfflineTtsConfig;

extern fn CFAbsoluteTimeGetCurrent() f64;

/// Creates the model, logging how long it took; `name` prefixes the log lines.
pub fn create(name: []const u8, config: *const Config) ?*const Tts {
    const started = CFAbsoluteTimeGetCurrent();
    const tts: *const Tts = sherpa.SherpaOnnxCreateOfflineTts(config) orelse {
        debug.postLog(objc.nsFormat("{s}: could not load the model", .{name}));
        return null;
    };
    debug.postLog(objc.nsFormat("{s}: loaded in {d:.1} s", .{ name, CFAbsoluteTimeGetCurrent() - started }));
    return tts;
}

pub fn destroy(tts: *const Tts) void {
    sherpa.SherpaOnnxDestroyOfflineTts(tts);
}

pub fn sampleRate(tts: *const Tts) u32 {
    return @intCast(sherpa.SherpaOnnxOfflineTtsSampleRate(tts));
}

/// Synthesizes `text`, streaming each generated chunk to `sink`.
pub fn generate(tts: *const Tts, text: [:0]const u8, speaker: i32, speed: f64, silence_scale: f64, sink: engine_mod.Sink) void {
    var config = std.mem.zeroes(sherpa.SherpaOnnxGenerationConfig);
    config.sid = speaker;
    config.speed = @floatCast(speed);
    config.silence_scale = @floatCast(silence_scale);
    var sink_copy = sink;
    const audio = sherpa.SherpaOnnxOfflineTtsGenerateWithConfig(tts, text.ptr, &config, &onSamples, &sink_copy);
    // Everything was already streamed through onSamples.
    if (audio != null) sherpa.SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio);
}

fn onSamples(samples: [*c]const f32, count: i32, _: f32, context: ?*anyopaque) callconv(.c) i32 {
    const sink: *const engine_mod.Sink = @ptrCast(@alignCast(context));
    if (count <= 0) return 1;
    return if (sink.write(sink.context, samples[0..@intCast(count)])) 1 else 0;
}
