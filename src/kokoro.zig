//! Kokoro-82M v1.0 through sherpa-onnx: settings, voices and synthesis.
//!
//! Text is turned into phonemes by the bundled lexicons (US/UK English,
//! Chinese) with espeak-ng as the fallback, or by espeak-ng alone for the
//! other languages. Language, threads and chunking are fixed when the model is
//! created, so changing them reloads it; voice, speed and pauses apply per read.

const std = @import("std");
const objc = @import("objc.zig");
const debug = @import("debug.zig");
const engine_mod = @import("engine.zig");
const sherpa_tts = @import("sherpa_tts.zig");

const Id = objc.Id;
const Option = engine_mod.Option;
const Snapshot = engine_mod.Snapshot;
const allocator = std.heap.c_allocator;

const auto = "auto";

/// A language and how sherpa-onnx's Kokoro frontend phonemizes it.
const Language = struct {
    option: Option,
    /// Lexicon files in the model directory, comma-separated; "" for espeak-ng only.
    lexicons: []const u8,
    /// espeak-ng voice for words missing from the lexicons. Must exist in espeak-ng-data,
    /// or sherpa-onnx aborts; "" keeps its default (American English).
    espeak: [:0]const u8,
    /// Needed by the Chinese lexicon (jieba word segmentation).
    uses_dict: bool,
    sample: [:0]const u8,
};

// Japanese is left out: Kokoro needs a dedicated Japanese frontend, and espeak-ng's is poor.
const languages = [_]Language{
    .{ .option = .{ .id = "en-US", .label = "English (US)" }, .lexicons = "lexicon-us-en.txt,lexicon-zh.txt", .espeak = "", .uses_dict = true, .sample = "Hello! This is how Footy sounds with this voice." },
    .{ .option = .{ .id = "en-GB", .label = "English (UK)" }, .lexicons = "lexicon-gb-en.txt,lexicon-zh.txt", .espeak = "en", .uses_dict = true, .sample = "Hello! This is how Footy sounds with this voice." },
    .{ .option = .{ .id = "es", .label = "Spanish" }, .lexicons = "", .espeak = "es", .uses_dict = false, .sample = "¡Hola! Así suena Footy con esta voz." },
    .{ .option = .{ .id = "fr", .label = "French" }, .lexicons = "", .espeak = "fr", .uses_dict = false, .sample = "Bonjour ! Voici comment Footy sonne avec cette voix." },
    .{ .option = .{ .id = "hi", .label = "Hindi" }, .lexicons = "", .espeak = "hi", .uses_dict = false, .sample = "नमस्ते! इस आवाज़ में फ़ुटी ऐसा सुनाई देता है।" },
    .{ .option = .{ .id = "it", .label = "Italian" }, .lexicons = "", .espeak = "it", .uses_dict = false, .sample = "Ciao! Ecco come suona Footy con questa voce." },
    .{ .option = .{ .id = "pt-BR", .label = "Portuguese (Brazil)" }, .lexicons = "", .espeak = "pt-br", .uses_dict = false, .sample = "Olá! É assim que o Footy soa com esta voz." },
    .{ .option = .{ .id = "zh", .label = "Chinese (Mandarin)" }, .lexicons = "lexicon-us-en.txt,lexicon-zh.txt", .espeak = "", .uses_dict = true, .sample = "你好！这是 Footy 使用这个声音的效果。" },
};

const language_options = blk: {
    var options: [languages.len + 1]Option = undefined;
    options[0] = .{ .id = auto, .label = "Automatic (detect from text)" };
    for (languages, 1..) |language, i| options[i] = language.option;
    break :blk options;
};

/// Voice options, grouped by language with the recommended voice first. `id` is the speaker name.
const voice_options = [_]Option{
    .{ .id = "af_heart", .label = "Heart (female)", .group = "en-US" },
    .{ .id = "af_bella", .label = "Bella (female)", .group = "en-US" },
    .{ .id = "af_nicole", .label = "Nicole (female, soft)", .group = "en-US" },
    .{ .id = "af_aoede", .label = "Aoede (female)", .group = "en-US" },
    .{ .id = "af_kore", .label = "Kore (female)", .group = "en-US" },
    .{ .id = "af_sarah", .label = "Sarah (female)", .group = "en-US" },
    .{ .id = "af_nova", .label = "Nova (female)", .group = "en-US" },
    .{ .id = "af_sky", .label = "Sky (female)", .group = "en-US" },
    .{ .id = "af_alloy", .label = "Alloy (female)", .group = "en-US" },
    .{ .id = "af_jessica", .label = "Jessica (female)", .group = "en-US" },
    .{ .id = "af_river", .label = "River (female)", .group = "en-US" },
    .{ .id = "am_michael", .label = "Michael (male)", .group = "en-US" },
    .{ .id = "am_fenrir", .label = "Fenrir (male)", .group = "en-US" },
    .{ .id = "am_puck", .label = "Puck (male)", .group = "en-US" },
    .{ .id = "am_echo", .label = "Echo (male)", .group = "en-US" },
    .{ .id = "am_eric", .label = "Eric (male)", .group = "en-US" },
    .{ .id = "am_liam", .label = "Liam (male)", .group = "en-US" },
    .{ .id = "am_onyx", .label = "Onyx (male)", .group = "en-US" },
    .{ .id = "am_adam", .label = "Adam (male)", .group = "en-US" },
    .{ .id = "am_santa", .label = "Santa (male)", .group = "en-US" },
    .{ .id = "bf_emma", .label = "Emma (female)", .group = "en-GB" },
    .{ .id = "bf_isabella", .label = "Isabella (female)", .group = "en-GB" },
    .{ .id = "bf_alice", .label = "Alice (female)", .group = "en-GB" },
    .{ .id = "bf_lily", .label = "Lily (female)", .group = "en-GB" },
    .{ .id = "bm_george", .label = "George (male)", .group = "en-GB" },
    .{ .id = "bm_fable", .label = "Fable (male)", .group = "en-GB" },
    .{ .id = "bm_lewis", .label = "Lewis (male)", .group = "en-GB" },
    .{ .id = "bm_daniel", .label = "Daniel (male)", .group = "en-GB" },
    .{ .id = "ef_dora", .label = "Dora (female)", .group = "es" },
    .{ .id = "em_alex", .label = "Alex (male)", .group = "es" },
    .{ .id = "em_santa", .label = "Santa (male)", .group = "es" },
    .{ .id = "ff_siwis", .label = "Siwis (female)", .group = "fr" },
    .{ .id = "hf_alpha", .label = "Alpha (female)", .group = "hi" },
    .{ .id = "hf_beta", .label = "Beta (female)", .group = "hi" },
    .{ .id = "hm_omega", .label = "Omega (male)", .group = "hi" },
    .{ .id = "hm_psi", .label = "Psi (male)", .group = "hi" },
    .{ .id = "if_sara", .label = "Sara (female)", .group = "it" },
    .{ .id = "im_nicola", .label = "Nicola (male)", .group = "it" },
    .{ .id = "pf_dora", .label = "Dora (female)", .group = "pt-BR" },
    .{ .id = "pm_alex", .label = "Alex (male)", .group = "pt-BR" },
    .{ .id = "pm_santa", .label = "Santa (male)", .group = "pt-BR" },
    .{ .id = "zf_xiaoxiao", .label = "Xiaoxiao (female)", .group = "zh" },
    .{ .id = "zf_xiaobei", .label = "Xiaobei (female)", .group = "zh" },
    .{ .id = "zf_xiaoni", .label = "Xiaoni (female)", .group = "zh" },
    .{ .id = "zf_xiaoyi", .label = "Xiaoyi (female)", .group = "zh" },
    .{ .id = "zm_yunjian", .label = "Yunjian (male)", .group = "zh" },
    .{ .id = "zm_yunxi", .label = "Yunxi (male)", .group = "zh" },
    .{ .id = "zm_yunxia", .label = "Yunxia (male)", .group = "zh" },
    .{ .id = "zm_yunyang", .label = "Yunyang (male)", .group = "zh" },
};

/// Speaker ids in voices.bin, from the model's `speaker_names` metadata.
const speaker_names = [_][]const u8{
    "af_alloy",   "af_aoede",      "af_bella",   "af_heart",    "af_jessica", "af_kore",    "af_nicole",  "af_nova",
    "af_river",   "af_sarah",      "af_sky",     "am_adam",     "am_echo",    "am_eric",    "am_fenrir",  "am_liam",
    "am_michael", "am_onyx",       "am_puck",    "am_santa",    "bf_alice",   "bf_emma",    "bf_isabella", "bf_lily",
    "bm_daniel",  "bm_fable",      "bm_george",  "bm_lewis",    "ef_dora",    "em_alex",    "ff_siwis",   "hf_alpha",
    "hf_beta",    "hm_omega",      "hm_psi",     "if_sara",     "im_nicola",  "jf_alpha",   "jf_gongitsune", "jf_nezumi",
    "jf_tebukuro", "jm_kumo",      "pf_dora",    "pm_alex",     "pm_santa",   "zf_xiaobei", "zf_xiaoni",  "zf_xiaoxiao",
    "zf_xiaoyi",  "zm_yunjian",    "zm_yunxi",   "zm_yunxia",   "zm_yunyang", "em_santa",
};

const language_setting = 0;
const voice_setting = 1;
const speed_setting = 2;
const pause_setting = 3;
const threads_setting = 4;
const chunk_setting = 5;

pub const engine: engine_mod.Engine = .{
    .id = "kokoro",
    .name = "Kokoro",
    .settings = &.{
        .{
            .key = "language",
            .label = "Language",
            .control = .{ .choice = .{ .options = &language_options } },
            .default = .{ .choice = 1 }, // English (US)
            .reloads_model = true,
            .help = "Automatic detects the language of each text and uses the chosen voice for its language, or that language's first voice.",
        },
        .{
            .key = "voice",
            .label = "Voice",
            .control = .{ .choice = .{ .options = &voice_options, .filter_by = "language" } },
            .default = .{ .choice = 0 }, // af_heart
        },
        .{
            .key = "speed",
            .label = "Speed",
            .control = .{ .slider = .{ .min = 0.5, .max = 2.0, .step = 0.05, .format = .multiplier } },
            .default = .{ .number = 1.0 },
        },
        .{
            .key = "pause",
            .label = "Pause between sentences",
            .control = .{ .slider = .{ .min = 0.0, .max = 1.0, .step = 0.05, .format = .decimal } },
            .default = .{ .number = 0.2 },
            .help = "Silence inserted between sentences, relative to the default.",
        },
        .{
            .key = "threads",
            .label = "CPU threads",
            .control = .{ .slider = .{ .min = 1, .max = 8, .step = 1, .format = .integer } },
            .default = .{ .number = 4 },
            .reloads_model = true,
            .advanced = true,
        },
        .{
            .key = "sentences_per_chunk",
            .label = "Sentences per chunk",
            .control = .{ .slider = .{ .min = 1, .max = 4, .step = 1, .format = .integer } },
            .default = .{ .number = 1 },
            .reloads_model = true,
            .advanced = true,
            .help = "How many sentences are synthesized together. 1 starts speaking soonest; more can sound smoother.",
        },
    },
    .resolve = &resolve,
    .sample_text = &sampleText,
    .prepare = &prepare,
    .generate = &generate,
    .unload = &unload,
};

fn voiceGroup(s: *const Snapshot) []const u8 {
    return voice_options[s.choice(voice_setting)].group.?;
}

/// The language actually used: the selected one, or the voice's for "Automatic".
fn effectiveLanguage(s: *const Snapshot) *const Language {
    const id = language_options[s.choice(language_setting)].id;
    const wanted = if (std.mem.eql(u8, id, auto)) voiceGroup(s) else id;
    for (&languages) |*language| {
        if (std.mem.eql(u8, language.option.id, wanted)) return language;
    }
    unreachable;
}

/// Maps NaturalLanguage codes to our language ids.
fn detectLanguage(text: Id, voice_group: []const u8) ?[]const u8 {
    const code_ns = objc.send(?Id, objc.class("NLLanguageRecognizer"), "dominantLanguageForString:", .{text}) orelse return null;
    const code = std.mem.span(objc.send([*:0]const u8, code_ns, "UTF8String", .{}));
    if (std.mem.eql(u8, code, "en")) return if (std.mem.eql(u8, voice_group, "en-GB")) "en-GB" else "en-US";
    if (std.mem.eql(u8, code, "pt")) return "pt-BR";
    if (std.mem.startsWith(u8, code, "zh")) return "zh";
    for (languages) |language| {
        if (std.mem.eql(u8, language.option.id, code)) return language.option.id;
    }
    return null;
}

fn resolve(s: *Snapshot, text: Id) void {
    if (!std.mem.eql(u8, language_options[s.choice(language_setting)].id, auto)) return;
    const voice_group = voiceGroup(s);
    const detected = detectLanguage(text, voice_group) orelse voice_group;
    const choice = engine.settings[language_setting].control.choice;
    s.values[language_setting] = .{ .choice = engine_mod.optionIndex(choice, detected).? };
    if (!std.mem.eql(u8, voice_group, detected)) {
        s.values[voice_setting] = .{ .choice = engine_mod.firstInGroup(engine.settings[voice_setting].control.choice, detected).? };
    }
    debug.log(objc.concat(.{ objc.nsString("kokoro: detected "), objc.nsString(effectiveLanguage(s).option.label) }));
}

fn sampleText(s: *const Snapshot) [:0]const u8 {
    return effectiveLanguage(s).sample;
}

fn speakerId(name: []const u8) i32 {
    for (speaker_names, 0..) |speaker, i| {
        if (std.mem.eql(u8, speaker, name)) return @intCast(i);
    }
    unreachable;
}

// Worker queue only.

const LoadConfig = struct {
    language: *const Language,
    threads: i32,
    sentences_per_chunk: i32,

    fn of(s: *const Snapshot) LoadConfig {
        return .{
            .language = effectiveLanguage(s),
            .threads = @intFromFloat(s.number(threads_setting)),
            .sentences_per_chunk = @intFromFloat(s.number(chunk_setting)),
        };
    }

    /// Languages sharing a frontend (US English and Chinese) need no reload.
    fn sameModel(a: LoadConfig, b: LoadConfig) bool {
        return std.mem.eql(u8, a.language.lexicons, b.language.lexicons) and
            std.mem.eql(u8, a.language.espeak, b.language.espeak) and
            a.threads == b.threads and a.sentences_per_chunk == b.sentences_per_chunk;
    }
};

var loaded: ?struct { tts: *const sherpa_tts.Tts, config: LoadConfig } = null;

fn prepare(model_dir: [:0]const u8, s: *const Snapshot) ?u32 {
    const config = LoadConfig.of(s);
    if (loaded) |current| {
        if (current.config.sameModel(config)) return sherpa_tts.sampleRate(current.tts);
        unload();
    }
    debug.postLog(objc.nsFormat("kokoro: loading for {s}, {d} threads, {d} sentence(s) per chunk…", .{
        config.language.option.label, config.threads, config.sentences_per_chunk,
    }));
    const tts = create(model_dir, config) catch {
        debug.postLog(objc.nsString("kokoro: out of memory"));
        return null;
    } orelse return null;
    loaded = .{ .tts = tts, .config = config };
    return sherpa_tts.sampleRate(tts);
}

fn unload() void {
    const current = loaded orelse return;
    sherpa_tts.destroy(current.tts);
    loaded = null;
}

fn create(model_dir: [:0]const u8, config: LoadConfig) !?*const sherpa_tts.Tts {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = model_dir;

    // "a.txt,b.txt" -> "<dir>/a.txt,<dir>/b.txt"
    var lexicons: std.ArrayList(u8) = .empty;
    var names = std.mem.tokenizeScalar(u8, config.language.lexicons, ',');
    while (names.next()) |name| {
        if (lexicons.items.len > 0) try lexicons.append(a, ',');
        try lexicons.print(a, "{s}/{s}", .{ d, name });
    }

    var c = std.mem.zeroes(sherpa_tts.Config);
    c.model.kokoro.model = try a.printSentinel("{s}/model.onnx", .{d}, 0);
    c.model.kokoro.voices = try a.printSentinel("{s}/voices.bin", .{d}, 0);
    c.model.kokoro.tokens = try a.printSentinel("{s}/tokens.txt", .{d}, 0);
    c.model.kokoro.data_dir = try a.printSentinel("{s}/espeak-ng-data", .{d}, 0);
    c.model.kokoro.dict_dir = if (config.language.uses_dict) try a.printSentinel("{s}/dict", .{d}, 0) else "";
    c.model.kokoro.lexicon = try a.dupeSentinel(u8, lexicons.items, 0);
    c.model.kokoro.lang = config.language.espeak;
    c.model.kokoro.length_scale = 1.0;
    c.model.num_threads = config.threads;
    c.model.provider = "cpu";
    c.max_num_sentences = config.sentences_per_chunk;
    return sherpa_tts.create("kokoro", &c);
}

fn generate(text: [:0]const u8, s: *const Snapshot, sink: engine_mod.Sink) void {
    sherpa_tts.generate(
        loaded.?.tts,
        text,
        speakerId(voice_options[s.choice(voice_setting)].id),
        s.number(speed_setting),
        s.number(pause_setting),
        sink,
    );
}
