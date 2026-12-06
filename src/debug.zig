//! Debug tab: the text last sent to TTS and a timestamped event log.

const objc = @import("objc.zig");
const ui = @import("ui.zig");

const Id = objc.Id;
const send = objc.send;
const nsString = objc.nsString;
const A = ui.Autoresize;

extern fn dispatch_async_f(queue: *anyopaque, context: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void;
extern var _dispatch_main_q: u8;

var spoken_view: Id = undefined;
var log_view: Id = undefined;
var time_formatter: Id = undefined;

/// Builds the tab page. Must run before `log`.
pub fn createPage() Id {
    const page = ui.flippedView(ui.rect(0, 0, ui.page_width, ui.page_height));
    const spoken_height: objc.CGFloat = 120;
    const m = ui.margin;

    spoken_view = section(page, "Spoken text", m, spoken_height, A.max_y);
    const log_top = m + 34 + spoken_height;
    log_view = section(page, "Log", log_top, ui.page_height - log_top - 22 - m, A.height);

    time_formatter = objc.new("NSDateFormatter");
    send(void, time_formatter, "setDateFormat:", .{nsString("HH:mm:ss")});
    return page;
}

/// A bold title above a text area; returns the text view.
fn section(page: Id, title: [*:0]const u8, top: objc.CGFloat, height: objc.CGFloat, vertical: objc.NSUInteger) Id {
    const m = ui.margin;
    const width = ui.page_width - 2 * m;
    ui.add(page, ui.label(nsString(title), ui.boldFont(13)), ui.rect(m, top, width, 18), A.width | A.max_y);
    const area = ui.textArea();
    ui.add(page, area.scroll_view, ui.rect(m, top + 22, width, height), A.width | vertical);
    return area.text_view;
}

/// Shows the exact text handed to the TTS engine.
pub fn showSpokenText(text: [:0]const u8) void {
    send(void, spoken_view, "setString:", .{nsString(text.ptr)});
}

/// `log` from any thread: the line is appended on the main thread.
pub fn postLog(message: Id) void {
    dispatch_async_f(&_dispatch_main_q, send(Id, message, "retain", .{}), &logOnMain);
}

fn logOnMain(context: ?*anyopaque) callconv(.c) void {
    const message: Id = @ptrCast(context);
    log(message);
    send(void, message, "release", .{});
}

/// Appends a timestamped line to the log.
pub fn log(message: Id) void {
    const time = send(Id, time_formatter, "stringFromDate:", .{send(Id, objc.class("NSDate"), "date", .{})});
    const line = objc.concat(.{ time, nsString("  "), message, nsString("\n") });
    const attributed = send(Id, send(Id, objc.class("NSAttributedString"), "alloc", .{}), "initWithString:attributes:", .{
        line,
        send(Id, log_view, "typingAttributes", .{}),
    });
    send(void, send(Id, log_view, "textStorage", .{}), "appendAttributedString:", .{attributed});
    send(void, attributed, "release", .{});
    send(void, log_view, "scrollToEndOfDocument:", .{@as(?Id, null)});
}
