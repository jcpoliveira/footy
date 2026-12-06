//! Splits long text into pieces for separate synthesis calls. sherpa-onnx keeps
//! all audio of a call in memory until it returns, so one call per piece bounds
//! memory to one piece instead of the whole read.

const std = @import("std");

/// About 1.5–2 minutes of speech, ~10 MB of audio.
pub const max_len = 1500;

/// Length of the next piece of `text`: all of it when short enough, otherwise
/// cut after the last line break, else sentence end, else space, else at a
/// UTF-8 character boundary. Always > 0 for non-empty text.
pub fn nextLen(text: []const u8) usize {
    if (text.len <= max_len) return text.len;
    const window = text[0..max_len];
    if (std.mem.lastIndexOfScalar(u8, window, '\n')) |i| return i + 1;
    if (lastSentenceEnd(window)) |end| return end;
    if (std.mem.lastIndexOfScalar(u8, window, ' ')) |i| return i + 1;
    var end: usize = max_len;
    while (end > 0 and text[end] & 0xC0 == 0x80) end -= 1; // don't split a character
    return if (end == 0) max_len else end;
}

/// End of the last sentence in `window`: ". " "! " "? " or a CJK full stop, "！" or "？".
fn lastSentenceEnd(window: []const u8) ?usize {
    var end = window.len;
    while (end > 0) : (end -= 1) {
        const prefix = window[0..end];
        for ([_][]const u8{ "。", "！", "？" }) |mark| {
            if (std.mem.endsWith(u8, prefix, mark)) return end;
        }
        if (end < window.len and std.mem.indexOfScalar(u8, ".!?", prefix[end - 1]) != null and std.ascii.isWhitespace(window[end])) return end;
    }
    return null;
}

fn rep(comptime s: []const u8, comptime n: usize) *const [s.len * n]u8 {
    @setEvalBranchQuota(10_000);
    var out: [s.len * n]u8 = undefined;
    for (0..n) |i| @memcpy(out[i * s.len ..][0..s.len], s);
    const final = out;
    return &final;
}

fn expectPieces(text: []const u8, expected: []const usize) !void {
    var rest = text;
    for (expected) |len| {
        try std.testing.expectEqual(len, nextLen(rest));
        rest = rest[len..];
    }
    try std.testing.expectEqual(0, rest.len);
}

test "short text is one piece" {
    try expectPieces("Hello there.\nSecond line.", &.{25});
}

test "cuts after the last line break" {
    const text = comptime rep("a", 1000) ++ "\n" ++ rep("b", 1000);
    try expectPieces(text, &.{ 1001, 1000 });
}

test "without line breaks, cuts after the last sentence end" {
    const text = comptime rep("a", 999) ++ ". " ++ rep("b", 999) ++ "? " ++ rep("c", 800);
    try expectPieces(text, &.{ 1000, 1001, 801 });
}

test "CJK full stop counts as a sentence end" {
    const text = comptime rep("字", 300) ++ "。" ++ rep("字", 300);
    try expectPieces(text, &.{ 903, 900 });
}

test "falls back to the last space" {
    const text = comptime rep("a", 1200) ++ " " ++ rep("b", 1200);
    try expectPieces(text, &.{ 1201, 1200 });
}

test "hard cut never splits a UTF-8 character" {
    const text = comptime rep("字", 1000); // 3 bytes each, no breaks
    try expectPieces(text, &.{ 1500, 1500 });
    const shifted = comptime "a" ++ rep("字", 1000);
    try std.testing.expectEqual(1498, nextLen(shifted));
}
