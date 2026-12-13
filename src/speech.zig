//! Reads text aloud with the active TTS engine.
//!
//! Synthesis runs on a serial background queue. The engine streams audio as
//! it generates it and each chunk is handed to an AudioQueue straight away,
//! so playback starts after the first sentence instead of after the whole
//! text. Engines keep their model loaded between reads.

const std = @import("std");
const objc = @import("objc.zig");
const debug = @import("debug.zig");
const models = @import("models.zig");
const settings = @import("settings.zig");
const markdown = @import("markdown.zig");
const urls = @import("urls.zig");
const emoji = @import("emoji.zig");
const selection = @import("selection.zig");
const engine_mod = @import("engine.zig");
const audio_output = @import("audio_output.zig");
const beeps = @import("beeps.zig");
const app = @import("app.zig");

const Id = objc.Id;
const nsString = objc.nsString;
const allocator = std.heap.c_allocator;

// libdispatch
const DispatchSemaphore = *opaque {};
const DispatchFunction = *const fn (?*anyopaque) callconv(.c) void;
extern fn dispatch_queue_create(label: [*:0]const u8, attr: ?*anyopaque) *anyopaque;
extern fn dispatch_async_f(queue: *anyopaque, context: ?*anyopaque, work: DispatchFunction) void;
extern fn dispatch_semaphore_create(value: isize) DispatchSemaphore;
extern fn dispatch_semaphore_signal(semaphore: DispatchSemaphore) isize;
extern fn dispatch_semaphore_wait(semaphore: DispatchSemaphore, timeout: u64) isize;
extern fn dispatch_release(object: DispatchSemaphore) void;
extern var _dispatch_main_q: u8;
const DISPATCH_TIME_FOREVER: u64 = ~@as(u64, 0);

// os_unfair_lock
const UnfairLock = extern struct { value: u32 = 0 };
extern fn os_unfair_lock_lock(lock: *UnfairLock) void;
extern fn os_unfair_lock_unlock(lock: *UnfairLock) void;

// AudioToolbox
const AudioQueueRef = *opaque {};
const AudioQueueBuffer = extern struct {
    capacity: u32,
    data: [*]u8,
    byte_size: u32,
    user_data: ?*anyopaque,
    packet_description_capacity: u32,
    packet_descriptions: ?*anyopaque,
    packet_description_count: u32,
};
const AudioStreamBasicDescription = extern struct {
    sample_rate: f64,
    format_id: u32,
    format_flags: u32,
    bytes_per_packet: u32,
    frames_per_packet: u32,
    bytes_per_frame: u32,
    channels_per_frame: u32,
    bits_per_channel: u32,
    reserved: u32 = 0,
};
const AudioQueueOutputCallback = *const fn (?*anyopaque, AudioQueueRef, *AudioQueueBuffer) callconv(.c) void;
extern fn AudioQueueNewOutput(format: *const AudioStreamBasicDescription, callback: AudioQueueOutputCallback, user_data: ?*anyopaque, run_loop: ?*anyopaque, run_loop_mode: ?*anyopaque, flags: u32, out_queue: *?AudioQueueRef) i32;
extern fn AudioQueueAllocateBuffer(queue: AudioQueueRef, capacity: u32, out_buffer: *?*AudioQueueBuffer) i32;
extern fn AudioQueueEnqueueBuffer(queue: AudioQueueRef, buffer: *AudioQueueBuffer, num_packet_descriptions: u32, packet_descriptions: ?*const anyopaque) i32;
extern fn AudioQueueFreeBuffer(queue: AudioQueueRef, buffer: *AudioQueueBuffer) i32;
extern fn AudioQueueStart(queue: AudioQueueRef, start_time: ?*const anyopaque) i32;
extern fn AudioQueueStop(queue: AudioQueueRef, immediate: u8) i32;
extern fn AudioQueueDispose(queue: AudioQueueRef, immediate: u8) i32;
const AudioQueuePropertyListener = *const fn (?*anyopaque, AudioQueueRef, u32) callconv(.c) void;
extern fn AudioQueueAddPropertyListener(queue: AudioQueueRef, id: u32, listener: AudioQueuePropertyListener, user_data: ?*anyopaque) i32;
extern fn AudioQueueRemovePropertyListener(queue: AudioQueueRef, id: u32, listener: AudioQueuePropertyListener, user_data: ?*anyopaque) i32;
extern fn AudioQueueGetProperty(queue: AudioQueueRef, id: u32, data: *anyopaque, data_size: *u32) i32;
const kAudioFormatLinearPCM: u32 = 0x6C70636D; // 'lpcm'
const kAudioFormatFlagIsFloat: u32 = 1 << 0;
const kAudioFormatFlagIsPacked: u32 = 1 << 3;
const kAudioQueueProperty_IsRunning: u32 = 0x6171726E; // 'aqrn'
const kAudioQueueProperty_CurrentDevice: u32 = 0x61716364; // 'aqcd'
const watched_queue_properties = [_]u32{ kAudioQueueProperty_CurrentDevice, kAudioQueueProperty_IsRunning };

const Request = struct {
    id: u32,
    text: [:0]u8,
    model_dir: [:0]u8,
    engine: *const engine_mod.Engine,
    /// The model's settings at the time of the request, resolved for this text.
    snapshot: engine_mod.Snapshot,
    /// Signalled when playback has drained or the request was stopped.
    finished: DispatchSemaphore,
    /// Set by the worker; read by `stop` under `lock`.
    queue: ?AudioQueueRef = null,
    started: bool = false,
    pending_buffers: std.atomic.Value(u32) = .init(0),
    generation_done: std.atomic.Value(bool) = .init(false),
};

var worker: *anyopaque = undefined;
/// Guards `active` and enqueue/stop on its audio queue.
var lock: UnfairLock = .{};
var active: ?*Request = null;
/// The id of the request allowed to produce audio; bumping it cancels the others.
var current_id: std.atomic.Value(u32) = .init(0);
/// Main thread: id of the request being spoken, 0 when idle.
var speaking_id: u32 = 0;
/// Main thread: a selection read (possibly waiting on ⌘C) is in progress.
var reading_selection = false;
/// Main thread: engine of the request being spoken.
var speaking_engine: ?*const engine_mod.Engine = null;
/// Worker: the engine that last loaded a model, unloaded when another one takes over.
var loaded_engine: ?*const engine_mod.Engine = null;

pub fn init() void {
    worker = dispatch_queue_create("io.github.jcpoliveira.footy.speech", null);
}

/// Speaks the selected text (or the clipboard, see Settings), or stops if already speaking. Main thread.
pub fn toggle() void {
    if (speaking_id != 0) {
        stop();
        debug.log(nsString("speech: stopped"));
        beeps.playEnd();
        return;
    }
    if (reading_selection) return;
    if (models.active() == null) return logNotInstalled();
    reading_selection = true;
    selection.read(&onSelection);
}

/// Speaks the active model's test sentence with its current settings. Main thread.
pub fn speakSample() void {
    if (speaking_id != 0) stop();
    const model = models.active() orelse return logNotInstalled();
    const snapshot = model.store.snapshot();
    const text = allocator.dupeSentinel(u8, model.engine.sample_text(&snapshot), 0) catch return fail("speech: out of memory");
    debug.showSpokenText(text);
    start(text, model, snapshot) catch {
        allocator.free(text);
        return fail("speech: out of memory");
    };
    debug.log(nsString("speech: reading the test sentence"));
    beeps.playStart();
}

fn logNotInstalled() void {
    fail("speech: the active model is not installed; download it in the Models tab");
}

/// Logs why a read cannot happen and plays the error sound. Main thread.
fn fail(message: [*:0]const u8) void {
    debug.log(nsString(message));
    beeps.playError();
}

fn onSelection(selected: ?Id) void {
    reading_selection = false;
    const model = models.active() orelse return logNotInstalled();
    const found = if (selected) |text| found: {
        debug.log(nsString("speech: reading from the selection"));
        break :found text;
    } else found: {
        if (!settings.fallbackToClipboard()) return fail("speech: no text selected (clipboard fallback is off)");
        debug.log(nsString("speech: nothing selected, reading from the clipboard"));
        break :found selection.clipboardText() orelse return fail("speech: the clipboard has no text");
    };
    const text = objc.send(Id, found, "stringByTrimmingCharactersInSet:", .{
        objc.send(Id, objc.class("NSCharacterSet"), "whitespaceAndNewlineCharacterSet", .{}),
    });
    if (objc.send(objc.NSUInteger, text, "length", .{}) == 0) {
        return fail("speech: the clipboard has no text");
    }
    const utf8_text = utf8(text) orelse return fail("speech: the text is not valid Unicode");
    const spoken = prepare(utf8_text) catch return fail("speech: out of memory");
    if (spoken.len == 0) {
        allocator.free(spoken);
        return fail("speech: nothing left to read after removing Markdown");
    }
    debug.showSpokenText(spoken);
    var snapshot = model.store.snapshot();
    model.engine.resolve(&snapshot, text);
    const characters = std.unicode.utf8CountCodepoints(spoken) catch spoken.len;
    start(spoken, model, snapshot) catch {
        allocator.free(spoken);
        return fail("speech: out of memory");
    };
    debug.log(objc.nsFormat("speech: reading {d} characters", .{characters}));
    beeps.playStart();
}

/// Applies the emoji, Markdown and URL settings. Emoji go first so emoticons
/// such as ":-*" are named before the Markdown pass strips `*`. The Markdown
/// pass shortens URLs itself, as it knows which ones are link targets.
fn prepare(raw: []const u8) ![:0]u8 {
    const named = if (settings.readEmoji()) try emoji.toSpeech(allocator, raw) else null;
    defer if (named) |n| allocator.free(n);
    const text = named orelse raw;
    const shorten_urls = settings.shortenUrls();
    if (settings.mindfulOfMarkdown()) return markdown.toSpeech(allocator, text, .{ .shorten_urls = shorten_urls });
    if (shorten_urls) return urls.toSpeech(allocator, text);
    return allocator.dupeSentinel(u8, text, 0);
}

/// Null when the string has no UTF-8 form, e.g. an unpaired UTF-16 surrogate.
fn utf8(string: Id) ?[:0]const u8 {
    return std.mem.span(objc.send(?[*:0]const u8, string, "UTF8String", .{}) orelse return null);
}

/// Queues `text` (ownership passes to the request on success) for speaking.
fn start(text: [:0]u8, model: models.Active, snapshot: engine_mod.Snapshot) !void {
    const req = try allocator.create(Request);
    errdefer allocator.destroy(req);
    const model_dir = try allocator.dupeSentinel(u8, utf8(model.dir).?, 0);
    req.* = .{
        .id = current_id.fetchAdd(1, .acq_rel) +% 1,
        .text = text,
        .model_dir = model_dir,
        .engine = model.engine,
        .snapshot = snapshot,
        .finished = dispatch_semaphore_create(0),
    };
    setSpeakingId(req.id);
    speaking_engine = model.engine;
    dispatch_async_f(worker, req, &run);
}

const UnloadJob = struct {
    engine: *const engine_mod.Engine,
    context: ?*anyopaque,
    after: ?DispatchFunction,
};

/// Frees `engine`'s model (stopping a read that uses it), then runs `after(context)` on the
/// speech worker, so nothing can use the model's files in between. Main thread.
pub fn unload(engine: *const engine_mod.Engine, context: ?*anyopaque, after: ?DispatchFunction) void {
    if (speaking_id != 0 and speaking_engine == engine) {
        stop();
        debug.log(nsString("speech: stopped"));
        beeps.playEnd();
    }
    const job = allocator.create(UnloadJob) catch return debug.log(nsString("speech: out of memory"));
    job.* = .{ .engine = engine, .context = context, .after = after };
    dispatch_async_f(worker, job, &unloadOnWorker);
}

fn unloadOnWorker(context: ?*anyopaque) callconv(.c) void {
    const job: *UnloadJob = @ptrCast(@alignCast(context));
    defer allocator.destroy(job);
    job.engine.unload();
    if (loaded_engine == job.engine) loaded_engine = null;
    reportLoaded(job.engine, false);
    if (job.after) |after| after(job.context);
}

/// Tells the Models tab (on the main thread) whether `engine` holds a model in memory.
fn reportLoaded(engine: *const engine_mod.Engine, loaded: bool) void {
    dispatch_async_f(&_dispatch_main_q, @constCast(engine), if (loaded) &loadedOnMain else &unloadedOnMain);
}

fn loadedOnMain(context: ?*anyopaque) callconv(.c) void {
    models.setLoaded(@ptrCast(@alignCast(context)), true);
}

fn unloadedOnMain(context: ?*anyopaque) callconv(.c) void {
    models.setLoaded(@ptrCast(@alignCast(context)), false);
}

fn stop() void {
    _ = current_id.fetchAdd(1, .acq_rel);
    setSpeakingId(0);
    os_unfair_lock_lock(&lock);
    defer os_unfair_lock_unlock(&lock);
    const req = active orelse return;
    if (req.queue) |queue| _ = AudioQueueStop(queue, 1);
    _ = dispatch_semaphore_signal(req.finished);
}

fn isCurrent(req: *const Request) bool {
    return current_id.load(.acquire) == req.id;
}

// Worker queue.

fn run(context: ?*anyopaque) callconv(.c) void {
    const req: *Request = @ptrCast(@alignCast(context));
    const pool = objc.objc_autoreleasePoolPush();
    defer objc.objc_autoreleasePoolPop(pool);

    speak(req);
    dispatch_async_f(&_dispatch_main_q, @ptrFromInt(req.id), &finishedOnMain);

    dispatch_release(req.finished);
    allocator.free(req.text);
    allocator.free(req.model_dir);
    allocator.destroy(req);
}

fn speak(req: *Request) void {
    if (!isCurrent(req)) return;
    if (loaded_engine) |previous| if (previous != req.engine) {
        previous.unload();
        reportLoaded(previous, false);
    };
    loaded_engine = req.engine;
    const sample_rate = req.engine.prepare(req.model_dir, &req.snapshot) orelse return beeps.postError();
    reportLoaded(req.engine, true);
    if (!isCurrent(req)) return;

    const format: AudioStreamBasicDescription = .{
        .sample_rate = @floatFromInt(sample_rate),
        .format_id = kAudioFormatLinearPCM,
        .format_flags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        .bytes_per_packet = @sizeOf(f32),
        .frames_per_packet = 1,
        .bytes_per_frame = @sizeOf(f32),
        .channels_per_frame = 1,
        .bits_per_channel = 32,
    };
    var queue: ?AudioQueueRef = null;
    const status = AudioQueueNewOutput(&format, &onBufferPlayed, req, null, null, 0, &queue);
    if (status != 0) {
        debug.postLog(objc.nsFormat("speech: could not open audio output (OSStatus {d})", .{status}));
        return beeps.postError();
    }
    // The queue follows the default output; log where it plays and when that changes or it stops.
    for (watched_queue_properties) |property| _ = AudioQueueAddPropertyListener(queue.?, property, &onQueueProperty, req);
    debug.postLog(objc.concat(.{ nsString("audio: reading on "), audio_output.defaultOutputName() }));
    {
        os_unfair_lock_lock(&lock);
        defer os_unfair_lock_unlock(&lock);
        req.queue = queue;
        active = req;
    }

    req.engine.generate(req.text, &req.snapshot, .{ .context = req, .write = &enqueueSamples });

    // seq_cst on both sides: with release/acquire the worker and onBufferPlayed
    // can each miss the other's write, and nobody signals `finished`.
    req.generation_done.store(true, .seq_cst);
    if (req.pending_buffers.load(.seq_cst) == 0) _ = dispatch_semaphore_signal(req.finished);
    _ = dispatch_semaphore_wait(req.finished, DISPATCH_TIME_FOREVER);

    os_unfair_lock_lock(&lock);
    active = null;
    os_unfair_lock_unlock(&lock);
    // After a natural end every buffer has been returned; let the output tail play out.
    const completed = isCurrent(req);
    // Remove the listeners first: they point at `req`, which is freed right after.
    for (watched_queue_properties) |property| _ = AudioQueueRemovePropertyListener(queue.?, property, &onQueueProperty, req);
    _ = AudioQueueDispose(queue.?, if (completed) 0 else 1);
    if (completed) {
        debug.postLog(nsString("speech: finished"));
        dispatch_async_f(&_dispatch_main_q, null, &finishedBeepOnMain);
    }
}

/// AudioQueue thread: the queue switched device or started/stopped running.
fn onQueueProperty(context: ?*anyopaque, queue: AudioQueueRef, property: u32) callconv(.c) void {
    const req: *Request = @ptrCast(@alignCast(context));
    const pool = objc.objc_autoreleasePoolPush();
    defer objc.objc_autoreleasePoolPop(pool);
    switch (property) {
        kAudioQueueProperty_CurrentDevice => debug.postLog(objc.concat(.{ nsString("audio: reading moved to "), audio_output.defaultOutputName() })),
        kAudioQueueProperty_IsRunning => {
            var running: u32 = 1;
            var size: u32 = @sizeOf(u32);
            if (AudioQueueGetProperty(queue, kAudioQueueProperty_IsRunning, &running, &size) != 0) return;
            // Stopping is expected at the end or after stop(); with audio still queued it means playback was cut off.
            const pending = req.pending_buffers.load(.acquire);
            if (running == 0 and pending > 0 and isCurrent(req)) {
                debug.postLog(objc.nsFormat("audio: output stopped with {d} chunk(s) still queued", .{pending}));
            }
        },
        else => {},
    }
}

/// Engine sink: queues one chunk for playback. Returns false to stop generating.
fn enqueueSamples(context: ?*anyopaque, samples: []const f32) bool {
    const req: *Request = @ptrCast(@alignCast(context));
    if (samples.len == 0) return true;
    const bytes: u32 = @intCast(samples.len * @sizeOf(f32));

    os_unfair_lock_lock(&lock);
    defer os_unfair_lock_unlock(&lock);
    // Checked under the lock so a concurrent stop() cannot be followed by more audio.
    if (!isCurrent(req)) return false;
    const queue = req.queue.?;
    var maybe_buffer: ?*AudioQueueBuffer = null;
    if (AudioQueueAllocateBuffer(queue, bytes, &maybe_buffer) != 0) return false;
    const buffer = maybe_buffer.?;
    @memcpy(buffer.data[0..bytes], std.mem.sliceAsBytes(samples));
    buffer.byte_size = bytes;

    _ = req.pending_buffers.fetchAdd(1, .acq_rel);
    if (AudioQueueEnqueueBuffer(queue, buffer, 0, null) != 0) {
        _ = req.pending_buffers.fetchSub(1, .acq_rel);
        _ = AudioQueueFreeBuffer(queue, buffer);
        return false;
    }
    if (!req.started) {
        req.started = true;
        _ = AudioQueueStart(queue, null);
    }
    return true;
}

/// AudioQueue callback (its own thread) after a buffer has been played.
fn onBufferPlayed(context: ?*anyopaque, queue: AudioQueueRef, buffer: *AudioQueueBuffer) callconv(.c) void {
    const req: *Request = @ptrCast(@alignCast(context));
    _ = AudioQueueFreeBuffer(queue, buffer);
    if (req.pending_buffers.fetchSub(1, .seq_cst) == 1 and req.generation_done.load(.seq_cst)) {
        _ = dispatch_semaphore_signal(req.finished);
    }
}

/// Marks the request idle unless a newer one has started since.
fn finishedOnMain(context: ?*anyopaque) callconv(.c) void {
    const id: u32 = @intCast(@intFromPtr(context));
    if (speaking_id == id) setSpeakingId(0);
}

/// Keeps the menu bar icon in step with `speaking_id`. Main thread.
fn setSpeakingId(id: u32) void {
    speaking_id = id;
    app.setSpeaking(id != 0);
}

fn finishedBeepOnMain(_: ?*anyopaque) callconv(.c) void {
    beeps.playEnd();
}
