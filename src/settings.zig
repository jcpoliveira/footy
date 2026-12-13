//! Settings tab: a shortcut recorder that registers a global hotkey, plus
//! options for what the shortcut reads and how.

const std = @import("std");
const objc = @import("objc.zig");
const ui = @import("ui.zig");
const debug = @import("debug.zig");
const hotkey = @import("hotkey.zig");
const speech = @import("speech.zig");

const Id = objc.Id;
const Sel = objc.Sel;
const send = objc.send;
const nsString = objc.nsString;
const A = ui.Autoresize;
const Modifier = hotkey.Modifier;

// NSEventModifierFlags
const NSEventModifierFlagShift: objc.NSUInteger = 1 << 17;
const NSEventModifierFlagControl: objc.NSUInteger = 1 << 18;
const NSEventModifierFlagOption: objc.NSUInteger = 1 << 19;
const NSEventModifierFlagCommand: objc.NSUInteger = 1 << 20;

// Virtual key codes (HIToolbox/Events.h)
const kVK_Escape: u16 = 0x35;
const kVK_Delete: u16 = 0x33;
const kVK_ForwardDelete: u16 = 0x75;

const defaults_key_code = "ShortcutKeyCode";
const defaults_modifiers = "ShortcutModifiers";
const defaults_display = "ShortcutDisplay";
/// Set once Footy has added itself to Login Items on first launch.
const defaults_launch_initialized = "LaunchOnStartupInitialized";
const NSControlStateValueOn: objc.NSInteger = 1;

const Option = struct {
    defaults_key: [*:0]const u8,
    title: [*:0]const u8,
    description: [*:0]const u8,
    default: bool,
    enabled: bool = false,
};

const markdown_option = 0;
const urls_option = 1;
const fallback_option = 2;
const beep_before_option = 3;
const beep_after_option = 4;
const emoji_option = 5;
const launch_option = 6;
var options = [_]Option{
    .{
        .defaults_key = "MindfulOfMarkdown",
        .title = "Be mindful of Markdown",
        .description = "Skip Markdown syntax: heading marks, list bullets, table pipes, emphasis and " ++
            "link URLs. Tables and code blocks are announced; code is not read.",
        .default = false,
    },
    .{
        .defaults_key = "ShortenUrls",
        .title = "Shorten URLs",
        .description = "Read web addresses by their domain: https://www.github.com/a/b becomes " ++
            "\"link to github.com\".",
        .default = true,
    },
    .{
        .defaults_key = "FallbackToClipboard",
        .title = "Fallback from selection to clipboard",
        .description = "When no text is selected, read the clipboard instead.",
        .default = true,
    },
    .{
        .defaults_key = "BeepBeforeReading",
        .title = "Beep before reading",
        .description = "Play a short, soft beep when reading starts.",
        .default = true,
    },
    .{
        .defaults_key = "BeepAfterReading",
        .title = "Beep after reading",
        .description = "Play a short, lower beep when reading finishes or is stopped.",
        .default = true,
    },
    .{
        .defaults_key = "ReadEmoji",
        .title = "Read emoji aloud",
        .description = "Say emoji and emoticons by name: 🙂 and :) become \"smiling face emoji\". " ++
            "Otherwise most voices skip them.",
        .default = false,
    },
    .{
        .defaults_key = "LaunchOnStartup",
        .title = "Launch on startup",
        .description = "Start Footy automatically when you log in.",
        .default = true,
    },
};

const hint_text = "Click the box, then press the keys. Esc cancels, ⌫ clears.";

const Shortcut = struct {
    key_code: u16,
    modifiers: u32,
    /// Retained NSString such as "⌥⌘K".
    display: Id,
};

var recorder: Id = undefined;
var hint_label: Id = undefined;
var recording = false;
var current: ?Shortcut = null;

/// Defaults domain of releases up to 0.0.4, whose bundle id was dev.jco.footy.
const legacy_domain = "dev.jco.footy";

/// Moves the options saved under the old bundle id into this app's defaults,
/// then deletes the old domain. Must run before anything reads the defaults. Main thread.
pub fn migrateLegacyDefaults() void {
    const defaults = send(Id, objc.class("NSUserDefaults"), "standardUserDefaults", .{});
    const legacy = send(?Id, defaults, "persistentDomainForName:", .{nsString(legacy_domain)}) orelse return;
    // Nil when run outside the app bundle; the defaults then use another domain.
    const domain = send(?Id, send(Id, objc.class("NSBundle"), "mainBundle", .{}), "bundleIdentifier", .{}) orelse return;
    // Never overwrite options already saved under the new id.
    if (send(?Id, defaults, "persistentDomainForName:", .{domain}) == null) {
        const migrated = send(Id, legacy, "mutableCopy", .{});
        defer send(void, migrated, "release", .{});
        // Login Items registrations belong to the bundle id, so the new id starts outside them:
        // let the first-launch step add Footy back unless the user had turned it off.
        const launch = send(?Id, migrated, "objectForKey:", .{nsString(options[launch_option].defaults_key)});
        if (launch == null or send(objc.BOOL, launch.?, "boolValue", .{}) == objc.YES) {
            send(void, migrated, "removeObjectForKey:", .{nsString(defaults_launch_initialized)});
        }
        send(void, defaults, "setPersistentDomain:forName:", .{ migrated, domain });
        debug.postLog(objc.concat(.{ nsString("settings: moved the saved options from "), nsString(legacy_domain) }));
    }
    send(void, defaults, "removePersistentDomainForName:", .{nsString(legacy_domain)});
}

/// Builds the tab page and registers the saved shortcut, if any.
pub fn createPage() Id {
    const page = ui.flippedView(ui.rect(0, 0, ui.page_width, ui.page_height));
    const m = ui.margin;
    const label_width: objc.CGFloat = 95;
    const recorder_x = m + label_width + 8;

    const label = ui.label(nsString("TTS shortcut"), ui.systemFont(13));
    ui.add(page, label, ui.rect(m, m + 9, label_width, 18), A.max_x | A.max_y);

    _ = objc.defineClass("FootyShortcutRecorder", "NSButton", .{
        .{ "acceptsFirstResponder", objc.bool_encoding ++ "@:", &acceptsFirstResponder },
        .{ "resignFirstResponder", objc.bool_encoding ++ "@:", &resignFirstResponder },
        .{ "keyDown:", "v@:@", &keyDown },
        .{ "performKeyEquivalent:", objc.bool_encoding ++ "@:@", &performKeyEquivalent },
        .{ "recorderClicked:", "v@:@", &recorderClicked },
        .{ "windowDidResignKey:", "v@:@", &windowDidResignKey },
    });
    recorder = ui.button("FootyShortcutRecorder", nsString(""), null, "recorderClicked:");
    send(void, recorder, "setTarget:", .{recorder});
    // AppKit doesn't resign first responder when the window loses key status,
    // so stop recording there too or the hotkey stays unregistered.
    send(void, send(Id, objc.class("NSNotificationCenter"), "defaultCenter", .{}), "addObserver:selector:name:object:", .{
        recorder,
        objc.sel("windowDidResignKey:"),
        nsString("NSWindowDidResignKeyNotification"),
        @as(?Id, null),
    });
    ui.add(page, recorder, ui.rect(recorder_x, m, 180, 32), A.max_x | A.max_y);

    hint_label = ui.label(nsString(hint_text), ui.systemFont(11));
    ui.add(page, hint_label, ui.rect(recorder_x + 4, m + 36, ui.page_width - recorder_x - m, 16), A.width | A.max_y);
    setHint(nsString(hint_text), false);

    _ = objc.defineClass("FootySettingsController", "NSObject", .{
        .{ "optionToggled:", "v@:@", &optionToggled },
    });
    const controller = objc.new("FootySettingsController");
    const defaults = send(Id, objc.class("NSUserDefaults"), "standardUserDefaults", .{});
    // Add Footy to Login Items on first launch only; afterwards the user owns it.
    if (send(?Id, defaults, "objectForKey:", .{nsString(defaults_launch_initialized)}) == null) {
        applyLaunchOnStartup(true);
        send(void, defaults, "setBool:forKey:", .{ objc.YES, nsString(defaults_launch_initialized) });
    }
    var top = m + 72;
    for (&options, 0..) |*option, index| {
        const registered = send(Id, objc.class("NSDictionary"), "dictionaryWithObject:forKey:", .{
            send(Id, objc.class("NSNumber"), "numberWithBool:", .{if (option.default) objc.YES else objc.NO}),
            nsString(option.defaults_key),
        });
        send(void, defaults, "registerDefaults:", .{registered});
        option.enabled = if (index == launch_option)
            loginItemEnabled()
        else
            send(objc.BOOL, defaults, "boolForKey:", .{nsString(option.defaults_key)}) == objc.YES;

        const checkbox = send(Id, objc.class("NSButton"), "checkboxWithTitle:target:action:", .{
            nsString(option.title),
            controller,
            objc.sel("optionToggled:"),
        });
        send(void, checkbox, "setTag:", .{@as(objc.NSInteger, @intCast(index))});
        send(void, checkbox, "setState:", .{@as(objc.NSInteger, if (option.enabled) NSControlStateValueOn else 0)});
        ui.add(page, checkbox, ui.rect(m, top, ui.page_width - 2 * m, 18), A.width | A.max_y);
        const description = send(Id, objc.class("NSTextField"), "wrappingLabelWithString:", .{nsString(option.description)});
        send(void, description, "setFont:", .{ui.systemFont(11)});
        send(void, description, "setTextColor:", .{ui.color("secondaryLabelColor")});
        ui.add(page, description, ui.rect(m + 20, top + 22, ui.page_width - 2 * m - 20, 30), A.width | A.max_y);
        top += 64;
    }

    hotkey.install(&onHotkey);
    loadSaved();
    updateTitle();
    return page;
}

fn onHotkey() void {
    speech.toggle();
}

/// Whether text is converted from Markdown before speaking. Main thread.
pub fn mindfulOfMarkdown() bool {
    return options[markdown_option].enabled;
}

/// Whether URLs are read as "link to" their domain. Main thread.
pub fn shortenUrls() bool {
    return options[urls_option].enabled;
}

/// Whether emoji and emoticons are read by name. Main thread.
pub fn readEmoji() bool {
    return options[emoji_option].enabled;
}

/// Whether a beep plays when reading starts. Main thread.
pub fn beepBefore() bool {
    return options[beep_before_option].enabled;
}

/// Whether a beep plays when reading finishes or is stopped. Main thread.
pub fn beepAfter() bool {
    return options[beep_after_option].enabled;
}

/// Whether the clipboard is read when no text is selected. Main thread.
pub fn fallbackToClipboard() bool {
    return options[fallback_option].enabled;
}

fn optionToggled(_: Id, _: Sel, sender: ?Id) callconv(.c) void {
    const checkbox = sender.?;
    const option = &options[@intCast(send(objc.NSInteger, checkbox, "tag", .{}))];
    option.enabled = send(objc.NSInteger, checkbox, "state", .{}) == NSControlStateValueOn;
    const defaults = send(Id, objc.class("NSUserDefaults"), "standardUserDefaults", .{});
    send(void, defaults, "setBool:forKey:", .{ if (option.enabled) objc.YES else objc.NO, nsString(option.defaults_key) });
    debug.log(objc.concat(.{ nsString(option.title), nsString(if (option.enabled) ": on" else ": off") }));
    if (option == &options[launch_option]) {
        applyLaunchOnStartup(option.enabled);
        // Show the real state in case registering failed or needs approval.
        option.enabled = loginItemEnabled();
        send(void, checkbox, "setState:", .{@as(objc.NSInteger, if (option.enabled) NSControlStateValueOn else 0)});
    }
}

// SMAppServiceStatus
const SMAppServiceStatusEnabled: objc.NSInteger = 1;

/// Whether Footy is currently in the user's Login Items.
fn loginItemEnabled() bool {
    const service = send(Id, objc.class("SMAppService"), "mainAppService", .{});
    return send(objc.NSInteger, service, "status", .{}) == SMAppServiceStatusEnabled;
}

/// Adds or removes Footy from the user's Login Items.
fn applyLaunchOnStartup(enabled: bool) void {
    if (enabled == loginItemEnabled()) return;
    const service = send(Id, objc.class("SMAppService"), "mainAppService", .{});
    var err: ?Id = null;
    const ok = send(objc.BOOL, service, if (enabled) "registerAndReturnError:" else "unregisterAndReturnError:", .{&err});
    if (ok == objc.NO) {
        const reason = if (err) |e| send(Id, e, "localizedDescription", .{}) else nsString("unknown error");
        debug.log(objc.concat(.{ nsString("could not update login item: "), reason }));
    }
}

fn loadSaved() void {
    const defaults = send(Id, objc.class("NSUserDefaults"), "standardUserDefaults", .{});
    const display = send(?Id, defaults, "stringForKey:", .{nsString(defaults_display)}) orelse return;
    const key_code = std.math.cast(u16, send(objc.NSInteger, defaults, "integerForKey:", .{nsString(defaults_key_code)})) orelse return;
    const modifiers = std.math.cast(u32, send(objc.NSInteger, defaults, "integerForKey:", .{nsString(defaults_modifiers)})) orelse return;
    current = .{
        .key_code = key_code,
        .modifiers = modifiers,
        .display = send(Id, display, "retain", .{}),
    };
    _ = registerCurrent();
}

fn save() void {
    const defaults = send(Id, objc.class("NSUserDefaults"), "standardUserDefaults", .{});
    if (current) |s| {
        send(void, defaults, "setInteger:forKey:", .{ @as(objc.NSInteger, s.key_code), nsString(defaults_key_code) });
        send(void, defaults, "setInteger:forKey:", .{ @as(objc.NSInteger, s.modifiers), nsString(defaults_modifiers) });
        send(void, defaults, "setObject:forKey:", .{ s.display, nsString(defaults_display) });
    } else {
        send(void, defaults, "removeObjectForKey:", .{nsString(defaults_key_code)});
        send(void, defaults, "removeObjectForKey:", .{nsString(defaults_modifiers)});
        send(void, defaults, "removeObjectForKey:", .{nsString(defaults_display)});
    }
}

/// Registers `current` with the system; on failure shows and logs why.
fn registerCurrent() bool {
    const s = current orelse return true;
    const status = hotkey.register(s.key_code, s.modifiers);
    if (status == 0) return true;
    const reason = objc.concat(.{ s.display, nsString(" is already in use by another app or the system.") });
    setHint(reason, true);
    debug.log(objc.concat(.{ nsString("could not register shortcut "), s.display, objc.nsFormat(" (OSStatus {d})", .{status}) }));
    return false;
}

fn replaceCurrent(shortcut: ?Shortcut) void {
    if (current) |old| send(void, old.display, "release", .{});
    current = shortcut;
}

fn updateTitle() void {
    const title = if (recording)
        nsString("Type shortcut…")
    else if (current) |s|
        s.display
    else
        nsString("Click to record");
    send(void, recorder, "setTitle:", .{title});
}

fn setHint(text: Id, is_error: bool) void {
    send(void, hint_label, "setStringValue:", .{text});
    send(void, hint_label, "setTextColor:", .{ui.color(if (is_error) "systemRedColor" else "secondaryLabelColor")});
}

fn startRecording() void {
    recording = true;
    // Free the current combination so pressing it again can be recorded.
    hotkey.unregister();
    setHint(nsString(hint_text), false);
    updateTitle();
    _ = send(objc.BOOL, send(Id, recorder, "window", .{}), "makeFirstResponder:", .{recorder});
}

/// Leaves recording mode. `current` must already be registered (or null).
fn finishRecording(clear_focus: bool) void {
    recording = false;
    updateTitle();
    if (clear_focus) _ = send(objc.BOOL, send(Id, recorder, "window", .{}), "makeFirstResponder:", .{@as(?Id, null)});
}

fn cancelRecording(clear_focus: bool) void {
    _ = registerCurrent();
    finishRecording(clear_focus);
}

fn handleRecordingKey(event: Id) void {
    const key_code = send(u16, event, "keyCode", .{});
    const modifiers = carbonModifiers(send(objc.NSUInteger, event, "modifierFlags", .{}));

    if (modifiers == 0 and key_code == kVK_Escape) return cancelRecording(true);
    if (modifiers == 0 and (key_code == kVK_Delete or key_code == kVK_ForwardDelete)) {
        replaceCurrent(null);
        save();
        debug.log(nsString("shortcut cleared"));
        return finishRecording(true);
    }
    if (modifiers & (Modifier.command | Modifier.option | Modifier.control) == 0 and functionKeyName(key_code) == null) {
        setHint(nsString("Include ⌃, ⌥ or ⌘ (plain F-keys are fine too)."), true);
        return;
    }

    const display = send(Id, displayString(event, key_code, modifiers), "retain", .{});
    const previous = current;
    current = .{ .key_code = key_code, .modifiers = modifiers, .display = display };
    if (registerCurrent()) {
        if (previous) |old| send(void, old.display, "release", .{});
        save();
        setHint(nsString(hint_text), false);
        debug.log(objc.concat(.{ nsString("shortcut registered: "), display }));
    } else {
        send(void, display, "release", .{});
        current = previous;
        // Keep the error hint from the failed attempt while restoring the old hotkey.
        if (previous) |old| _ = hotkey.register(old.key_code, old.modifiers);
    }
    finishRecording(true);
}

fn carbonModifiers(flags: objc.NSUInteger) u32 {
    var mods: u32 = 0;
    if (flags & NSEventModifierFlagControl != 0) mods |= Modifier.control;
    if (flags & NSEventModifierFlagOption != 0) mods |= Modifier.option;
    if (flags & NSEventModifierFlagShift != 0) mods |= Modifier.shift;
    if (flags & NSEventModifierFlagCommand != 0) mods |= Modifier.command;
    return mods;
}

fn functionKeyName(key_code: u16) ?[*:0]const u8 {
    return switch (key_code) {
        0x7A => "F1",
        0x78 => "F2",
        0x63 => "F3",
        0x76 => "F4",
        0x60 => "F5",
        0x61 => "F6",
        0x62 => "F7",
        0x64 => "F8",
        0x65 => "F9",
        0x6D => "F10",
        0x67 => "F11",
        0x6F => "F12",
        0x69 => "F13",
        0x6B => "F14",
        0x71 => "F15",
        0x6A => "F16",
        0x40 => "F17",
        0x4F => "F18",
        0x50 => "F19",
        0x5A => "F20",
        else => null,
    };
}

fn specialKeyName(key_code: u16) ?[*:0]const u8 {
    return switch (key_code) {
        0x24 => "↩",
        0x30 => "⇥",
        0x31 => "Space",
        0x33 => "⌫",
        0x35 => "⎋",
        0x75 => "⌦",
        0x7B => "←",
        0x7C => "→",
        0x7D => "↓",
        0x7E => "↑",
        0x73 => "↖",
        0x77 => "↘",
        0x74 => "⇞",
        0x79 => "⇟",
        else => functionKeyName(key_code),
    };
}

/// "⌃⌥⇧⌘" prefix (Apple's order) followed by the key, e.g. "⌥⌘K".
fn displayString(event: Id, key_code: u16, modifiers: u32) Id {
    var prefix: [16:0]u8 = undefined;
    var len: usize = 0;
    inline for (.{
        .{ Modifier.control, "⌃" },
        .{ Modifier.option, "⌥" },
        .{ Modifier.shift, "⇧" },
        .{ Modifier.command, "⌘" },
    }) |entry| {
        if (modifiers & entry[0] != 0) {
            @memcpy(prefix[len..][0..entry[1].len], entry[1]);
            len += entry[1].len;
        }
    }
    prefix[len] = 0;

    const key = if (specialKeyName(key_code)) |name|
        nsString(name)
    else
        send(Id, send(Id, event, "charactersByApplyingModifiers:", .{@as(objc.NSUInteger, 0)}), "uppercaseString", .{});
    return objc.concat(.{ nsString(&prefix), key });
}

// FootyShortcutRecorder (NSButton subclass) methods.

fn acceptsFirstResponder(_: Id, _: Sel) callconv(.c) objc.BOOL {
    return objc.YES;
}

fn resignFirstResponder(self: Id, _: Sel) callconv(.c) objc.BOOL {
    if (recording) cancelRecording(false);
    return objc.sendSuper(objc.BOOL, self, objc.class("NSButton"), "resignFirstResponder", .{});
}

fn windowDidResignKey(self: Id, _: Sel, notification: Id) callconv(.c) void {
    const window = send(?Id, self, "window", .{});
    if (recording and window != null and send(?Id, notification, "object", .{}) == window) cancelRecording(false);
}

fn keyDown(self: Id, _: Sel, event: Id) callconv(.c) void {
    if (recording) return handleRecordingKey(event);
    objc.sendSuper(void, self, objc.class("NSButton"), "keyDown:", .{event});
}

fn performKeyEquivalent(self: Id, _: Sel, event: Id) callconv(.c) objc.BOOL {
    if (recording) {
        handleRecordingKey(event);
        return objc.YES;
    }
    return objc.sendSuper(objc.BOOL, self, objc.class("NSButton"), "performKeyEquivalent:", .{event});
}

fn recorderClicked(_: Id, _: Sel, _: ?Id) callconv(.c) void {
    if (recording) cancelRecording(true) else startRecording();
}
