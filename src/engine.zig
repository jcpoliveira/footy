//! The interface every TTS engine implements, and the declarative settings it
//! exposes. The Models tab builds its controls from `Engine.settings`, the
//! settings store persists them, and `speech.zig` drives `prepare`/`generate`.

const std = @import("std");
const objc = @import("objc.zig");

pub const Option = struct {
    /// Stable identifier, used in the settings file.
    id: [:0]const u8,
    label: [:0]const u8,
    /// For choices filtered by another setting: the option id of that setting this belongs to.
    group: ?[:0]const u8 = null,
};

pub const Choice = struct {
    options: []const Option,
    /// Key of another choice setting. Only options whose `group` equals its selected option id are
    /// listed; when no option has that group (e.g. "Automatic"), all options are listed under headers.
    filter_by: ?[:0]const u8 = null,
};

pub const Slider = struct {
    min: f64,
    max: f64,
    step: f64,
    format: enum { multiplier, decimal, integer },
};

pub const Setting = struct {
    key: [:0]const u8,
    label: [:0]const u8,
    control: union(enum) { choice: Choice, slider: Slider },
    default: Value,
    /// Changing it reloads the model before the next read.
    reloads_model: bool = false,
    /// Shown only after expanding "Advanced".
    advanced: bool = false,
    help: ?[:0]const u8 = null,
};

pub const Value = union(enum) {
    number: f64,
    /// Index into the setting's `Choice.options`.
    choice: usize,
};

pub const max_settings = 16;

/// An immutable copy of a model's settings, safe to hand to the speech worker.
pub const Snapshot = struct {
    values: [max_settings]Value,

    pub fn number(s: *const Snapshot, index: usize) f64 {
        return s.values[index].number;
    }

    pub fn choice(s: *const Snapshot, index: usize) usize {
        return s.values[index].choice;
    }
};

/// Receives generated audio on the worker thread; returns false to stop generating.
pub const Sink = struct {
    context: ?*anyopaque,
    write: *const fn (context: ?*anyopaque, samples: []const f32) bool,
};

pub const Engine = struct {
    /// Stable identifier, used for the settings file name.
    id: [:0]const u8,
    name: [:0]const u8,
    settings: []const Setting,
    /// Main thread: adapts the settings to the text about to be read (e.g. automatic language).
    resolve: *const fn (snapshot: *Snapshot, text: objc.Id) void,
    /// Main thread: a short sentence for the "Test voice" button, in the snapshot's language.
    sample_text: *const fn (snapshot: *const Snapshot) [:0]const u8,
    /// Worker: loads (or reloads) the model for these settings. Returns the sample rate, or null on failure.
    prepare: *const fn (model_dir: [:0]const u8, snapshot: *const Snapshot) ?u32,
    /// Worker: synthesizes `text`, streaming mono f32 samples to `sink`.
    generate: *const fn (text: [:0]const u8, snapshot: *const Snapshot, sink: Sink) void,
    /// Worker: frees the loaded model, if any (called when another engine takes over).
    unload: *const fn () void,

    /// Index of the setting with `key`, if any.
    pub fn find(engine: *const Engine, key: []const u8) ?usize {
        for (engine.settings, 0..) |setting, i| {
            if (std.mem.eql(u8, setting.key, key)) return i;
        }
        return null;
    }
};

/// Index of the option with `id` in a choice, if any.
pub fn optionIndex(choice: Choice, id: []const u8) ?usize {
    for (choice.options, 0..) |option, i| {
        if (std.mem.eql(u8, option.id, id)) return i;
    }
    return null;
}

/// First option of `choice` in `group`, if any.
pub fn firstInGroup(choice: Choice, group: []const u8) ?usize {
    for (choice.options, 0..) |option, i| {
        if (option.group) |g| if (std.mem.eql(u8, g, group)) return i;
    }
    return null;
}
