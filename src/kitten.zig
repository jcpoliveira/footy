//! KittenTTS mini v0.1 through sherpa-onnx: settings, voices and synthesis.
//!
//! An 80M-parameter English-only model with eight voices. Text is phonemized
//! by espeak-ng (American English). Threads and chunking are fixed when the
//! model is created, so changing them reloads it; voice, speed and pauses
//! apply per read.

const std = @import("std");
const objc = @import("objc.zig");
const debug = @import("debug.zig");
const engine_mod = @import("engine.zig");
const sherpa_tts = @import("sherpa_tts.zig");

const Option = engine_mod.Option;
const Snapshot = engine_mod.Snapshot;
const allocator = std.heap.c_allocator;

/// Speaker ids in voices.bin, from the model's `speaker_names` metadata.
const speaker_names = [_][]const u8{
    "expr-voice-2-m", "expr-voice-2-f", "expr-voice-3-m", "expr-voice-3-f",
    "expr-voice-4-m", "expr-voice-4-f", "expr-voice-5-m", "expr-voice-5-f",
};

const voice_options = [_]Option{
    .{ .id = "expr-voice-2-f", .label = "Voice 2 (female)" },
    .{ .id = "expr-voice-3-f", .label = "Voice 3 (female)" },
    .{ .id = "expr-voice-4-f", .label = "Voice 4 (female)" },
    .{ .id = "expr-voice-5-f", .label = "Voice 5 (female)" },
    .{ .id = "expr-voice-2-m", .label = "Voice 2 (male)" },
    .{ .id = "expr-voice-3-m", .label = "Voice 3 (male)" },
    .{ .id = "expr-voice-4-m", .label = "Voice 4 (male)" },
    .{ .id = "expr-voice-5-m", .label = "Voice 5 (male)" },
};

const voice_setting = 0;
const speed_setting = 1;
const pause_setting = 2;
const threads_setting = 3;

pub const engine: engine_mod.Engine = .{
    .id = "kitten",
    .name = "Kitten",
    .settings = &.{
        .{
            .key = "voice",
            .label = "Voice",
            .control = .{ .choice = .{ .options = &voice_options } },
            .default = .{ .choice = 0 },
        },
        sherpa_tts.speed,
        sherpa_tts.pause,
        sherpa_tts.threads,
    },
    .resolve = &resolve,
    .sample_text = &sampleText,
    .prepare = &prepare,
    .generate = &generate,
    .unload = &unload,
};

/// English only: nothing to adapt per text.
fn resolve(_: *Snapshot, _: objc.Id) void {}

fn sampleText(_: *const Snapshot) [:0]const u8 {
    return "Hello! This is how Footy sounds with Kitten and this voice.";
}

comptime {
    for (voice_options) |v| _ = sherpa_tts.speakerId(&speaker_names, v.id);
}

// Worker queue only.

const LoadConfig = struct { threads: i32 };

var loaded: ?struct { tts: *const sherpa_tts.Tts, config: LoadConfig } = null;

fn prepare(model_dir: [:0]const u8, s: *const Snapshot) ?u32 {
    const config: LoadConfig = .{
        .threads = @intFromFloat(s.number(threads_setting)),
    };
    if (loaded) |current| {
        if (std.meta.eql(current.config, config)) return sherpa_tts.sampleRate(current.tts);
        unload();
    }
    debug.postLog(objc.nsFormat("kitten: loading, {d} threads…", .{config.threads}));
    const tts = create(model_dir, config) catch {
        debug.postLog(objc.nsString("kitten: out of memory"));
        return null;
    } orelse return null;
    loaded = .{ .tts = tts, .config = config };
    return sherpa_tts.sampleRate(tts);
}

fn create(model_dir: [:0]const u8, config: LoadConfig) !?*const sherpa_tts.Tts {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = model_dir;

    var c = std.mem.zeroes(sherpa_tts.Config);
    c.model.kitten.model = try a.printSentinel("{s}/model.fp16.onnx", .{d}, 0);
    c.model.kitten.voices = try a.printSentinel("{s}/voices.bin", .{d}, 0);
    c.model.kitten.tokens = try a.printSentinel("{s}/tokens.txt", .{d}, 0);
    c.model.kitten.data_dir = try a.printSentinel("{s}/espeak-ng-data", .{d}, 0);
    c.model.kitten.length_scale = 1.0;
    c.model.num_threads = config.threads;
    c.model.provider = "cpu";
    return sherpa_tts.create("kitten", &c);
}

fn generate(text: [:0]const u8, s: *const Snapshot, sink: engine_mod.Sink) void {
    sherpa_tts.generate(
        loaded.?.tts,
        text,
        sherpa_tts.speakerId(&speaker_names, voice_options[s.choice(voice_setting)].id),
        s.number(speed_setting),
        s.number(pause_setting),
        sink,
    );
}

fn unload() void {
    const current = loaded orelse return;
    sherpa_tts.destroy(current.tts);
    loaded = null;
}
