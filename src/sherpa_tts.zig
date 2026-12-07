//! Pieces shared by the engines that run on sherpa-onnx's offline TTS
//! (Kokoro, Kitten): model creation with timing logs and streaming synthesis.
//! Worker queue only.

const std = @import("std");
const sherpa = @import("sherpa_onnx");
const objc = @import("objc.zig");
const debug = @import("debug.zig");
const app = @import("app.zig");
const engine_mod = @import("engine.zig");
const text_pieces = @import("text_pieces.zig");

pub const Tts = sherpa.SherpaOnnxOfflineTts;
pub const Config = sherpa.SherpaOnnxOfflineTtsConfig;

extern fn CFAbsoluteTimeGetCurrent() f64;

pub const speed: engine_mod.Setting = .{
    .key = "speed",
    .label = "Speed",
    .control = .{ .slider = .{ .min = 0.5, .max = 2.0, .step = 0.05, .format = .multiplier } },
    .default = .{ .number = 1.0 },
};

pub const pause: engine_mod.Setting = .{
    .key = "pause",
    .label = "Pause between sentences",
    .control = .{ .slider = .{ .min = 0.05, .max = 1.0, .step = 0.05, .format = .decimal } },
    .default = .{ .number = 0.2 },
    .help = "Silence inserted between sentences, relative to the default.",
};

pub const threads: engine_mod.Setting = .{
    .key = "threads",
    .label = "CPU threads",
    .control = .{ .slider = .{ .min = 1, .max = 8, .step = 1, .format = .integer } },
    .default = .{ .number = 4 },
    .reloads_model = true,
    .advanced = true,
};

/// Index of `name` in the model's speaker table. A missing name is a compile
/// error when called at comptime, which the engines do to check their tables.
pub fn speakerId(names: []const []const u8, name: []const u8) i32 {
    for (names, 0..) |speaker, i| {
        if (std.mem.eql(u8, speaker, name)) return @intCast(i);
    }
    unreachable;
}

/// Creates the model, logging how long it took; `name` prefixes the log lines.
/// The menu bar shows the loading icon meanwhile.
pub fn create(name: []const u8, config: *const Config) ?*const Tts {
    app.postLoading(true);
    defer app.postLoading(false);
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

const Stream = struct { sink: engine_mod.Sink, stopped: bool = false };

/// Synthesizes `text`, streaming each generated chunk to `sink`. sherpa keeps a
/// call's whole audio until it returns, so the text goes in pieces.
pub fn generate(tts: *const Tts, text: [:0]const u8, speaker: i32, speed_scale: f64, silence_scale: f64, sink: engine_mod.Sink) void {
    var config = std.mem.zeroes(sherpa.SherpaOnnxGenerationConfig);
    config.sid = speaker;
    config.speed = @floatCast(speed_scale);
    config.silence_scale = @floatCast(silence_scale);
    var stream: Stream = .{ .sink = sink };
    var buf: [text_pieces.max_len + 1]u8 = undefined;
    var rest: []const u8 = text;
    while (rest.len > 0 and !stream.stopped) {
        const len = text_pieces.nextLen(rest);
        const piece = std.mem.trim(u8, rest[0..len], &std.ascii.whitespace);
        rest = rest[len..];
        if (piece.len == 0) continue;
        @memcpy(buf[0..piece.len], piece);
        buf[piece.len] = 0;
        const audio = sherpa.SherpaOnnxOfflineTtsGenerateWithConfig(tts, &buf, &config, &onSamples, &stream);
        // Everything was already streamed through onSamples.
        if (audio != null) sherpa.SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio);
    }
}

fn onSamples(samples: [*c]const f32, count: i32, _: f32, context: ?*anyopaque) callconv(.c) i32 {
    const stream: *Stream = @ptrCast(@alignCast(context));
    if (count <= 0) return 1;
    if (stream.sink.write(stream.sink.context, samples[0..@intCast(count)])) return 1;
    stream.stopped = true;
    return 0;
}
