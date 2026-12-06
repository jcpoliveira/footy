//! Models tab: one row per TTS model with a radio button to make it the active
//! model, its download/install status and a Download button; below, the
//! active model's settings, generated from its engine's setting descriptors.
//!
//! Models are sherpa-onnx packagings downloaded from its GitHub releases and
//! installed to ~/Library/Application Support/Footy/models/<directory>.

const objc = @import("objc.zig");
const ui = @import("ui.zig");
const debug = @import("debug.zig");
const engine_mod = @import("engine.zig");
const kokoro = @import("kokoro.zig");
const kitten = @import("kitten.zig");
const model_settings = @import("model_settings.zig");
const settings_ui = @import("settings_ui.zig");
const speech = @import("speech.zig");

const Id = objc.Id;
const Sel = objc.Sel;
const send = objc.send;
const nsString = objc.nsString;
const A = ui.Autoresize;

/// The model used for reading, with its settings and install directory.
pub const Active = struct {
    engine: *const engine_mod.Engine,
    store: *model_settings.Store,
    dir: Id,
};

const release_url = "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/";
const defaults_active_model = "ActiveModel";
const NSControlStateValueOn: objc.NSInteger = 1;

extern fn NSHomeDirectory() Id;
extern fn dispatch_async_f(queue: *anyopaque, context: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void;
extern var _dispatch_main_q: u8;

const State = enum { idle, downloading, installing, installed, deleting };
const NSBoxSeparator: objc.NSUInteger = 2;
const NSAlertFirstButtonReturn: objc.NSInteger = 1000;
/// NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
const hover_tracking_options: objc.NSUInteger = 0x01 | 0x80 | 0x200;
const NSTextAlignmentRight: objc.NSInteger = if (@import("builtin").cpu.arch == .x86_64) 1 else 2;

const Model = struct {
    engine: *const engine_mod.Engine,
    detail: [:0]const u8,
    /// Directory inside the archive, installed under the models directory.
    dir_name: [:0]const u8,
    /// A file present only once installation finished (the directory is moved into place last).
    marker: [:0]const u8,

    state: State = .idle,
    store: model_settings.Store = undefined,
    radio: Id = undefined,
    download_button: Id = undefined,
    unload_button: Id = undefined,
    delete_button: Id = undefined,
    /// The model is loaded in memory by its engine (reported by the speech worker).
    loaded: bool = false,
    progress: Id = undefined,
    status_label: Id = undefined,
    /// Names the action button under the pointer (tooltips only appear while Footy is the active app).
    hover_label: Id = undefined,
    last_reported_mb: i64 = -1,
    /// Retained message for a failure noticed before the download task completes.
    pending_error: ?Id = null,

    fn archiveName(model: *const Model) Id {
        return objc.concat(.{ nsString(model.dir_name), nsString(".tar.bz2") });
    }
};

var models = [_]Model{
    .{
        .engine = &kokoro.engine,
        .detail = "Kokoro-82M v1.0 · 8 languages · 49 voices · 350 MB",
        .dir_name = "kokoro-multi-lang-v1_0",
        .marker = "model.onnx",
    },
    .{
        .engine = &kitten.engine,
        .detail = "KittenTTS mini v0.1 (80M) · English · 8 voices · 157 MB",
        .dir_name = "kitten-mini-en-v0_1-fp16",
        .marker = "model.fp16.onnx",
    },
};

var active_index: usize = 0;
var controller: Id = undefined;
/// Retained ~/Library/Application Support/Footy/models.
var models_dir: Id = undefined;
/// Holds the active model's settings controls; rebuilt when the active model changes.
var settings_view: Id = undefined;

const row_height: objc.CGFloat = 80;

pub fn createPage() Id {
    models_dir = send(Id, send(Id, NSHomeDirectory(), "stringByAppendingPathComponent:", .{
        nsString("Library/Application Support/Footy/models"),
    }), "retain", .{});

    const controller_class = objc.defineClass("FootyModelsController", "NSObject", .{
        .{ "download:", "v@:@", &downloadClicked },
        .{ "unload:", "v@:@", &unloadClicked },
        .{ "delete:", "v@:@", &deleteClicked },
        .{ "activate:", "v@:@", &activateClicked },
        .{ "mouseEntered:", "v@:@", &mouseEntered },
        .{ "mouseExited:", "v@:@", &mouseExited },
        .{ "URLSession:downloadTask:didWriteData:totalBytesWritten:totalBytesExpectedToWrite:", "v@:@@qqq", &didWriteData },
        .{ "URLSession:downloadTask:didFinishDownloadingToURL:", "v@:@@@", &didFinishDownloading },
        .{ "URLSession:task:didCompleteWithError:", "v@:@@@", &didComplete },
        .{ "installModel:", "v@:@", &installModel },
        .{ "installFinished:", "v@:@", &installFinished },
    });
    controller = send(Id, send(Id, controller_class, "alloc", .{}), "init", .{});

    const defaults = send(Id, objc.class("NSUserDefaults"), "standardUserDefaults", .{});
    if (send(?Id, defaults, "stringForKey:", .{nsString(defaults_active_model)})) |saved| {
        for (&models, 0..) |*model, i| {
            if (send(objc.BOOL, saved, "isEqualToString:", .{nsString(model.engine.id)}) == objc.YES) active_index = i;
        }
    }

    const page = ui.flippedView(ui.rect(0, 0, ui.page_width, ui.page_height));
    for (&models, 0..) |*model, i| {
        model.store = model_settings.Store.init(model.engine);
        addRow(page, model, i, ui.margin + @as(objc.CGFloat, @floatFromInt(i)) * row_height);
    }

    // A separator keeps the model list apart from the active model's settings.
    const rows_bottom = ui.margin + @as(objc.CGFloat, @floatFromInt(models.len)) * row_height;
    const separator = send(Id, send(Id, objc.class("NSBox"), "alloc", .{}), "initWithFrame:", .{ui.rect(0, 0, 0, 0)});
    send(void, separator, "setBoxType:", .{NSBoxSeparator});
    ui.add(page, separator, ui.rect(ui.margin, rows_bottom + 4, ui.page_width - 2 * ui.margin, 1), A.width | A.max_y);

    const settings_top = rows_bottom + 18;
    settings_view = ui.flippedView(ui.rect(0, 0, 0, 0));
    ui.add(page, settings_view, ui.rect(0, settings_top, ui.page_width, ui.page_height - settings_top), A.width | A.height);
    showActiveSettings();
    return page;
}

fn addRow(page: Id, model: *Model, index: usize, top: objc.CGFloat) void {
    const m = ui.margin;
    const width = ui.page_width - 2 * m;
    const text_x = m + 24;
    const buttons_width: objc.CGFloat = 3 * 34 - 4;

    model.radio = send(Id, objc.class("NSButton"), "radioButtonWithTitle:target:action:", .{ nsString(""), controller, objc.sel("activate:") });
    send(void, model.radio, "setToolTip:", .{nsString("Use this model for reading")});
    ui.add(page, model.radio, ui.rect(m, top + 1, 20, 18), A.max_x | A.max_y);

    ui.add(page, ui.label(nsString(model.engine.name), ui.boldFont(13)), ui.rect(text_x, top, width - buttons_width - 32, 18), A.width | A.max_y);
    const detail = ui.label(nsString(model.detail), ui.systemFont(11));
    send(void, detail, "setTextColor:", .{ui.color("secondaryLabelColor")});
    ui.add(page, detail, ui.rect(text_x, top + 20, width - buttons_width - 32, 16), A.width | A.max_y);

    model.download_button = iconButton("arrow.down.circle", "Download", "download:");
    model.unload_button = iconButton("eject", "Unload from memory", "unload:");
    model.delete_button = iconButton("trash", "Delete from disk", "delete:");
    for ([_]Id{ model.download_button, model.unload_button, model.delete_button }, [_][*:0]const u8{ "Download", "Unload from memory", "Delete from disk" }, 0..) |button, title, i| {
        const x = m + width - buttons_width + @as(objc.CGFloat, @floatFromInt(i)) * 34;
        ui.add(page, button, ui.rect(x, top + 2, 30, 28), A.min_x | A.max_y);
        addHoverLabel(button, title, index);
    }
    const hover_width: objc.CGFloat = 150;
    model.hover_label = ui.label(nsString(""), ui.systemFont(11));
    send(void, model.hover_label, "setAlignment:", .{NSTextAlignmentRight});
    ui.add(page, model.hover_label, ui.rect(m + width - hover_width, top + 34, hover_width, 16), A.min_x | A.max_y);

    model.progress = objc.new("NSProgressIndicator");
    send(void, model.progress, "setIndeterminate:", .{objc.NO});
    send(void, model.progress, "setMinValue:", .{@as(f64, 0)});
    send(void, model.progress, "setMaxValue:", .{@as(f64, 1)});
    send(void, model.progress, "setHidden:", .{objc.YES});
    ui.add(page, model.progress, ui.rect(text_x, top + 58, width - 24, 12), A.width | A.max_y);

    model.status_label = ui.label(nsString(""), ui.systemFont(11));
    ui.add(page, model.status_label, ui.rect(text_x, top + 38, width - 24 - hover_width, 16), A.width | A.max_y);

    for ([_]Id{ model.radio, model.download_button, model.unload_button, model.delete_button }) |control| {
        send(void, control, "setTag:", .{@as(objc.NSInteger, @intCast(index))});
    }

    if (send(objc.BOOL, fileManager(), "fileExistsAtPath:", .{installedPath(model, model.marker)}) == objc.YES) {
        showInstalled(model);
    } else {
        showNotDownloaded(model);
    }
}

/// A small push button showing an SF Symbol, with `title` as tooltip and accessibility label.
fn iconButton(symbol: [*:0]const u8, title: [*:0]const u8, action: [*:0]const u8) Id {
    const image = send(Id, objc.class("NSImage"), "imageWithSystemSymbolName:accessibilityDescription:", .{ nsString(symbol), nsString(title) });
    const button = send(Id, objc.class("NSButton"), "buttonWithImage:target:action:", .{ image, controller, objc.sel(action) });
    send(void, button, "setToolTip:", .{nsString(title)});
    return button;
}

/// Shows `title` in the row's hover label while the pointer is over `button`.
fn addHoverLabel(button: Id, title: [*:0]const u8, row: usize) void {
    const info = send(Id, objc.class("NSMutableDictionary"), "dictionary", .{});
    send(void, info, "setObject:forKey:", .{ nsString(title), nsString("label") });
    send(void, info, "setObject:forKey:", .{ send(Id, objc.class("NSNumber"), "numberWithUnsignedLong:", .{@as(c_ulong, row)}), nsString("row") });
    const area = send(Id, send(Id, objc.class("NSTrackingArea"), "alloc", .{}), "initWithRect:options:owner:userInfo:", .{
        ui.rect(0, 0, 0, 0), hover_tracking_options, controller, info,
    });
    send(void, button, "addTrackingArea:", .{area});
    send(void, area, "release", .{});
}

fn hoverInfo(event: Id) Id {
    return send(Id, send(Id, event, "trackingArea", .{}), "userInfo", .{});
}

fn hoveredModel(info: Id) *Model {
    return &models[send(c_ulong, send(Id, info, "objectForKey:", .{nsString("row")}), "unsignedLongValue", .{})];
}

fn mouseEntered(_: Id, _: Sel, event: Id) callconv(.c) void {
    const info = hoverInfo(event);
    send(void, hoveredModel(info).hover_label, "setStringValue:", .{send(Id, info, "objectForKey:", .{nsString("label")})});
}

fn mouseExited(_: Id, _: Sel, event: Id) callconv(.c) void {
    send(void, hoveredModel(hoverInfo(event)).hover_label, "setStringValue:", .{nsString("")});
}

/// Enables the row's actions that make sense in its current state.
fn updateButtons(model: *Model) void {
    const enabled = [_]bool{ model.state == .idle, model.loaded, model.state == .installed };
    for ([_]Id{ model.download_button, model.unload_button, model.delete_button }, enabled) |button, on| {
        send(void, button, "setEnabled:", .{if (on) objc.YES else objc.NO});
    }
}

/// Called (on the main thread) when an engine loads or frees its model.
pub fn setLoaded(engine: *const engine_mod.Engine, loaded: bool) void {
    for (&models) |*model| {
        if (model.engine != engine) continue;
        model.loaded = loaded;
        if (model.state == .installed) showInstalled(model) else updateButtons(model);
    }
}

/// The model to read with, or null while it is not installed. Main thread.
pub fn active() ?Active {
    const model = &models[active_index];
    if (model.state != .installed) return null;
    return .{ .engine = model.engine, .store = &model.store, .dir = installedPath(model, null) };
}

fn showActiveSettings() void {
    const subviews = send(Id, send(Id, settings_view, "subviews", .{}), "copy", .{});
    defer send(void, subviews, "release", .{});
    send(void, subviews, "makeObjectsPerformSelector:", .{objc.sel("removeFromSuperview")});
    _ = settings_ui.build(settings_view, 0, &models[active_index].store);
}

/// Checked for the active model; only installed models can be chosen.
fn updateRadio(model: *Model, index: usize) void {
    send(void, model.radio, "setState:", .{@as(objc.NSInteger, if (index == active_index) NSControlStateValueOn else 0)});
    send(void, model.radio, "setEnabled:", .{if (model.state == .installed) objc.YES else objc.NO});
}

fn fileManager() Id {
    return send(Id, objc.class("NSFileManager"), "defaultManager", .{});
}

fn modelsPath(component: Id) Id {
    return send(Id, models_dir, "stringByAppendingPathComponent:", .{component});
}

/// The model's install directory, or a file inside it.
fn installedPath(model: *const Model, file: ?[:0]const u8) Id {
    const dir = modelsPath(nsString(model.dir_name));
    const name = file orelse return dir;
    return send(Id, dir, "stringByAppendingPathComponent:", .{nsString(name)});
}

fn modelForTag(sender: ?Id) *Model {
    return &models[@intCast(send(objc.NSInteger, sender.?, "tag", .{}))];
}

fn indexOf(model: *const Model) usize {
    return (@intFromPtr(model) - @intFromPtr(&models[0])) / @sizeOf(Model);
}

fn logPrefix(model: *const Model) Id {
    return objc.concat(.{ nsString(model.engine.id), nsString(": ") });
}

fn setStatus(model: *Model, text: Id, is_error: bool) void {
    send(void, model.status_label, "setStringValue:", .{text});
    send(void, model.status_label, "setTextColor:", .{ui.color(if (is_error) "systemRedColor" else "secondaryLabelColor")});
}

fn hideProgress(model: *Model) void {
    send(void, model.progress, "stopAnimation:", .{@as(?Id, null)});
    send(void, model.progress, "setHidden:", .{objc.YES});
}

fn showInstalled(model: *Model) void {
    model.state = .installed;
    hideProgress(model);
    setStatus(model, nsString(if (model.loaded) "Installed · loaded in memory" else "Installed"), false);
    updateButtons(model);
    updateRadio(model, indexOf(model));
}

fn showNotDownloaded(model: *Model) void {
    model.state = .idle;
    hideProgress(model);
    setStatus(model, nsString("Not downloaded"), false);
    updateButtons(model);
    updateRadio(model, indexOf(model));
}

fn fail(model: *Model, message: Id) void {
    model.state = .idle;
    hideProgress(model);
    updateButtons(model);
    setStatus(model, objc.concat(.{ nsString("Failed: "), message }), true);
    debug.log(objc.concat(.{ logPrefix(model), nsString("failed: "), message }));
}

fn errorText(err: ?Id) Id {
    const e = err orelse return nsString("unknown error");
    return send(Id, e, "localizedDescription", .{});
}

fn setPendingError(model: *Model, message: Id) void {
    if (model.pending_error) |old| send(void, old, "release", .{});
    model.pending_error = send(Id, message, "retain", .{});
}

// FootyModelsController methods. The URL session delivers its delegate
// callbacks on the main queue; installModel: runs on a background thread.

fn activateClicked(_: Id, _: Sel, sender: ?Id) callconv(.c) void {
    const chosen = modelForTag(sender);
    const index = indexOf(chosen);
    if (index != active_index) {
        active_index = index;
        const defaults = send(Id, objc.class("NSUserDefaults"), "standardUserDefaults", .{});
        send(void, defaults, "setObject:forKey:", .{ nsString(chosen.engine.id), nsString(defaults_active_model) });
        showActiveSettings();
        debug.log(objc.concat(.{ nsString("models: active model is now "), nsString(chosen.engine.name) }));
    }
    // Rows live in one view and share an action, so AppKit groups the radios; re-assert anyway.
    for (&models, 0..) |*model, i| updateRadio(model, i);
}

fn unloadClicked(_: Id, _: Sel, sender: ?Id) callconv(.c) void {
    const model = modelForTag(sender);
    debug.log(objc.concat(.{ logPrefix(model), nsString("unloading from memory") }));
    speech.unload(model.engine, null, null);
}

fn deleteClicked(_: Id, _: Sel, sender: ?Id) callconv(.c) void {
    const model = modelForTag(sender);
    if (model.state != .installed) return;

    const alert = objc.new("NSAlert");
    defer send(void, alert, "release", .{});
    send(void, alert, "setMessageText:", .{objc.concat(.{ nsString("Delete "), nsString(model.engine.name), nsString(" from disk?") })});
    send(void, alert, "setInformativeText:", .{nsString("The downloaded model files are removed. Its settings are kept, and you can download it again later.")});
    const delete_button = send(Id, alert, "addButtonWithTitle:", .{nsString("Delete")});
    send(void, delete_button, "setHasDestructiveAction:", .{objc.YES});
    _ = send(Id, alert, "addButtonWithTitle:", .{nsString("Cancel")});
    if (send(objc.NSInteger, alert, "runModal", .{}) != NSAlertFirstButtonReturn) return;

    model.state = .deleting;
    updateButtons(model);
    updateRadio(model, indexOf(model));
    setStatus(model, nsString("Deleting…"), false);
    debug.log(objc.concat(.{ logPrefix(model), nsString("deleting "), installedPath(model, null) }));
    // Free the model first; the files are removed on the speech worker right after.
    speech.unload(model.engine, @ptrFromInt(indexOf(model) + 1), &deleteOnWorker);
}

/// Speech worker, after the engine was unloaded. `context` is the model index + 1.
fn deleteOnWorker(context: ?*anyopaque) callconv(.c) void {
    const pool = objc.objc_autoreleasePoolPush();
    defer objc.objc_autoreleasePoolPop(pool);
    const model = &models[@intFromPtr(context) - 1];
    _ = send(objc.BOOL, fileManager(), "removeItemAtPath:error:", .{ installedPath(model, null), @as(?*?Id, null) });
    dispatch_async_f(&_dispatch_main_q, context, &deleteFinished);
}

fn deleteFinished(context: ?*anyopaque) callconv(.c) void {
    const model = &models[@intFromPtr(context) - 1];
    if (send(objc.BOOL, fileManager(), "fileExistsAtPath:", .{installedPath(model, null)}) == objc.YES) {
        showInstalled(model);
        setStatus(model, nsString("Failed: could not delete the model files"), true);
        return debug.log(objc.concat(.{ logPrefix(model), nsString("could not delete the model files") }));
    }
    showNotDownloaded(model);
    debug.log(objc.concat(.{ logPrefix(model), nsString("deleted from disk") }));
}

/// The task description carries the model index through the URL session callbacks.
fn modelForTask(task: Id) *Model {
    return &models[@intCast(send(objc.NSInteger, send(Id, task, "taskDescription", .{}), "integerValue", .{}))];
}

fn downloadClicked(_: Id, _: Sel, sender: ?Id) callconv(.c) void {
    const model = modelForTag(sender);
    if (model.state != .idle) return;
    model.state = .downloading;
    model.last_reported_mb = -1;
    if (model.pending_error) |old| send(void, old, "release", .{});
    model.pending_error = null;

    updateButtons(model);
    send(void, model.progress, "setIndeterminate:", .{objc.NO});
    send(void, model.progress, "setDoubleValue:", .{@as(f64, 0)});
    send(void, model.progress, "setHidden:", .{objc.NO});
    setStatus(model, nsString("Starting download…"), false);

    const url_string = objc.concat(.{ nsString(release_url), model.archiveName() });
    debug.log(objc.concat(.{ logPrefix(model), nsString("downloading "), url_string }));
    const session = send(Id, objc.class("NSURLSession"), "sessionWithConfiguration:delegate:delegateQueue:", .{
        send(Id, objc.class("NSURLSessionConfiguration"), "defaultSessionConfiguration", .{}),
        controller,
        send(Id, objc.class("NSOperationQueue"), "mainQueue", .{}),
    });
    const task = send(Id, session, "downloadTaskWithURL:", .{send(Id, objc.class("NSURL"), "URLWithString:", .{url_string})});
    send(void, task, "setTaskDescription:", .{objc.nsFormat("{d}", .{indexOf(model)})});
    send(void, task, "resume", .{});
    // Releases the session (and its strong reference to the delegate) once the task ends.
    send(void, session, "finishTasksAndInvalidate", .{});
}

fn didWriteData(_: Id, _: Sel, _: Id, task: Id, _: i64, written: i64, expected: i64) callconv(.c) void {
    const model = modelForTask(task);
    const mb = @divTrunc(written, 1_000_000);
    if (mb == model.last_reported_mb) return;
    model.last_reported_mb = mb;
    if (expected > 0) {
        send(void, model.progress, "setDoubleValue:", .{@as(f64, @floatFromInt(written)) / @as(f64, @floatFromInt(expected))});
        setStatus(model, objc.nsFormat("Downloading… {d} / {d} MB", .{ mb, @divTrunc(expected, 1_000_000) }), false);
    } else {
        setStatus(model, objc.nsFormat("Downloading… {d} MB", .{mb}), false);
    }
}

/// `location` is deleted when this returns, so the archive is moved here.
fn didFinishDownloading(_: Id, _: Sel, _: Id, task: Id, location: Id) callconv(.c) void {
    const model = modelForTask(task);
    const response = send(?Id, task, "response", .{});
    const status_code = if (response) |r| send(objc.NSInteger, r, "statusCode", .{}) else 0;
    if (status_code != 200) return setPendingError(model, objc.nsFormat("server returned HTTP {d}", .{status_code}));

    const fm = fileManager();
    var err: ?Id = null;
    if (send(objc.BOOL, fm, "createDirectoryAtPath:withIntermediateDirectories:attributes:error:", .{
        models_dir, objc.YES, @as(?Id, null), &err,
    }) == objc.NO) return setPendingError(model, errorText(err));

    const archive = modelsPath(model.archiveName());
    _ = send(objc.BOOL, fm, "removeItemAtPath:error:", .{ archive, @as(?*?Id, null) });
    const destination = send(Id, objc.class("NSURL"), "fileURLWithPath:", .{archive});
    if (send(objc.BOOL, fm, "moveItemAtURL:toURL:error:", .{ location, destination, &err }) == objc.NO) {
        return setPendingError(model, errorText(err));
    }
}

fn didComplete(_: Id, _: Sel, _: Id, task: Id, err: ?Id) callconv(.c) void {
    const model = modelForTask(task);
    if (err != null) return fail(model, errorText(err));
    if (model.pending_error) |message| {
        model.pending_error = null;
        fail(model, message);
        send(void, message, "release", .{});
        return;
    }

    model.state = .installing;
    updateButtons(model);
    send(void, model.progress, "setIndeterminate:", .{objc.YES});
    send(void, model.progress, "startAnimation:", .{@as(?Id, null)});
    setStatus(model, nsString("Extracting…"), false);
    debug.log(objc.concat(.{ logPrefix(model), nsString("download finished, extracting") }));
    const index = send(Id, objc.class("NSNumber"), "numberWithUnsignedLong:", .{@as(c_ulong, indexOf(model))});
    send(void, controller, "performSelectorInBackground:withObject:", .{ objc.sel("installModel:"), index });
}

/// Background thread: extracts, then reports `[index, error or NSNull]` to installFinished:.
fn installModel(_: Id, _: Sel, index: ?Id) callconv(.c) void {
    const pool = objc.objc_autoreleasePoolPush();
    defer objc.objc_autoreleasePoolPop(pool);
    const model = &models[send(c_ulong, index.?, "unsignedLongValue", .{})];
    const result = extractArchive(model) orelse send(Id, objc.class("NSNull"), "null", .{});
    send(void, controller, "performSelectorOnMainThread:withObject:waitUntilDone:", .{
        objc.sel("installFinished:"),
        objc.nsArray(&[_]Id{ index.?, result }),
        objc.NO,
    });
}

/// Extracts into a staging directory, then moves the model directory into
/// place. Returns an error message, or null on success. Background thread;
/// only reads the model's constant fields.
fn extractArchive(model: *const Model) ?Id {
    const fm = fileManager();
    const no_error: ?*?Id = null;
    const archive = modelsPath(model.archiveName());
    const staging = modelsPath(objc.concat(.{ nsString(".staging-"), nsString(model.dir_name) }));
    defer {
        _ = send(objc.BOOL, fm, "removeItemAtPath:error:", .{ staging, no_error });
        _ = send(objc.BOOL, fm, "removeItemAtPath:error:", .{ archive, no_error });
    }

    var err: ?Id = null;
    _ = send(objc.BOOL, fm, "removeItemAtPath:error:", .{ staging, no_error });
    if (send(objc.BOOL, fm, "createDirectoryAtPath:withIntermediateDirectories:attributes:error:", .{
        staging, objc.YES, @as(?Id, null), &err,
    }) == objc.NO) return errorText(err);

    const tar = objc.new("NSTask");
    defer send(void, tar, "release", .{});
    send(void, tar, "setExecutableURL:", .{send(Id, objc.class("NSURL"), "fileURLWithPath:", .{nsString("/usr/bin/tar")})});
    send(void, tar, "setArguments:", .{objc.nsArray(&[_]Id{ nsString("-xjf"), archive, nsString("-C"), staging })});
    if (send(objc.BOOL, tar, "launchAndReturnError:", .{&err}) == objc.NO) return errorText(err);
    send(void, tar, "waitUntilExit", .{});
    const exit_status = send(c_int, tar, "terminationStatus", .{});
    if (exit_status != 0) return objc.nsFormat("tar exited with status {d}", .{exit_status});

    const target = installedPath(model, null);
    const extracted = send(Id, staging, "stringByAppendingPathComponent:", .{nsString(model.dir_name)});
    _ = send(objc.BOOL, fm, "removeItemAtPath:error:", .{ target, no_error });
    if (send(objc.BOOL, fm, "moveItemAtPath:toPath:error:", .{ extracted, target, &err }) == objc.NO) return errorText(err);
    return null;
}

fn installFinished(_: Id, _: Sel, result: ?Id) callconv(.c) void {
    const pair = result.?;
    const model = &models[send(c_ulong, send(Id, pair, "objectAtIndex:", .{@as(objc.NSUInteger, 0)}), "unsignedLongValue", .{})];
    const err = send(Id, pair, "objectAtIndex:", .{@as(objc.NSUInteger, 1)});
    if (send(objc.BOOL, err, "isKindOfClass:", .{objc.class("NSString")}) == objc.YES) return fail(model, err);
    showInstalled(model);
    debug.log(objc.concat(.{ logPrefix(model), nsString("installed in "), installedPath(model, null) }));
}
