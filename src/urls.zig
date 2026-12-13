//! Shortens URLs for speech: "https://www.github.com/k2-fsa/sherpa-onnx" is
//! read as "link to github.com". Recognised are "http(s)://…", "www.…" and
//! "host.tld/…" for common top-level domains. E-mail addresses are kept as
//! they are, without any "mailto:".

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const link_prefix = "link to ";

/// Returns `text` with every bare URL shortened. The caller owns the result.
pub fn toSpeech(gpa: Allocator, text: []const u8) Allocator.Error![:0]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < text.len) {
        if (urlEnd(text, i)) |end| {
            const s = spoken(text[i..end]);
            if (s.link) try out.appendSlice(gpa, link_prefix);
            try out.appendSlice(gpa, s.text);
            i = end;
        } else {
            try out.append(gpa, text[i]);
            i += 1;
        }
    }
    return out.toOwnedSliceSentinel(gpa, 0);
}

pub const Spoken = struct {
    /// Whether to say `link_prefix` first.
    link: bool,
    text: []const u8,
};

/// How to say `url`: "https://www.example.com/a?b" -> link to "example.com",
/// "mailto:me@x.org" -> "me@x.org".
pub fn spoken(url: []const u8) Spoken {
    if (std.mem.startsWith(u8, url, "mailto:")) return .{ .link = false, .text = url["mailto:".len..] };
    const rest = if (std.mem.indexOf(u8, url, "://")) |scheme_end|
        url[scheme_end + 3 ..]
    else if (std.mem.indexOfScalar(u8, url, '@') != null)
        return .{ .link = false, .text = url } // an e-mail address
    else
        url;
    const host = hostName(rest);
    if (host.len == 0) return .{ .link = false, .text = url };
    return .{ .link = true, .text = host };
}

/// End of a bare URL starting at `start`, if one starts there.
pub fn urlEnd(s: []const u8, start: usize) ?usize {
    if (start > 0 and !isBoundary(s[start - 1])) return null;
    const rest = s[start..];
    if (!std.mem.startsWith(u8, rest, "https://") and !std.mem.startsWith(u8, rest, "http://") and
        !std.mem.startsWith(u8, rest, "www.") and !isSchemelessUrl(rest)) return null;
    var end = start;
    while (end < s.len and !std.ascii.isWhitespace(s[end]) and std.mem.indexOfScalar(u8, "<>\"`", s[end]) == null) end += 1;
    // Sentence punctuation and emphasis right after a URL are not part of it;
    // a closing parenthesis is, when the URL opened one (Wikipedia links).
    while (end > start) : (end -= 1) {
        const last = s[end - 1];
        if (last == ')' and std.mem.indexOfScalar(u8, s[start..end], '(') != null) break;
        if (std.mem.indexOfScalar(u8, ".,;:!?)'*_", last) == null) break;
    }
    if (spoken(s[start..end]).link == false) return null;
    return end;
}

/// Characters after which a URL may start.
fn isBoundary(b: u8) bool {
    return std.ascii.isWhitespace(b) or std.mem.indexOfScalar(u8, "(\"'*_[`>", b) != null;
}

/// "github.com/…": host labels ending in a common top-level domain, then a '/'.
fn isSchemelessUrl(s: []const u8) bool {
    const slash = std.mem.indexOfScalar(u8, s, '/') orelse return false;
    const host = s[0..slash];
    const dot = std.mem.lastIndexOfScalar(u8, host, '.') orelse return false;
    for (host) |b| if (!std.ascii.isAlphanumeric(b) and b != '-' and b != '.') return false;
    if (host[0] == '.' or std.mem.indexOf(u8, host, "..") != null) return false;
    const tld = host[dot + 1 ..];
    for (common_tlds) |known| if (std.ascii.eqlIgnoreCase(tld, known)) return true;
    return false;
}

/// Without a scheme, only these count, so "Node.js/Deno" stays prose.
const common_tlds = [_][]const u8{
    "com", "org", "net", "io", "dev", "app", "ai",  "co", "gov", "edu", "me", "info",
    "xyz", "sh",  "uk",  "de", "fr",  "es",  "pt",  "it", "nl",  "eu",  "br", "us",
};

/// "user@www.example.com:8080/path?q" -> "example.com".
fn hostName(authority_and_path: []const u8) []const u8 {
    var host = authority_and_path;
    if (std.mem.indexOfAny(u8, host, "/?#")) |end| host = host[0..end];
    if (std.mem.lastIndexOfScalar(u8, host, '@')) |at| host = host[at + 1 ..];
    var end: usize = 0;
    while (end < host.len and (std.ascii.isAlphanumeric(host[end]) or host[end] == '-' or host[end] == '.' or host[end] >= 0x80)) end += 1;
    host = std.mem.trimEnd(u8, host[0..end], ".");
    if (std.mem.startsWith(u8, host, "www.")) host = host[4..];
    return host;
}

fn expectSpeech(text: []const u8, expected: []const u8) !void {
    const actual = try toSpeech(std.testing.allocator, text);
    defer std.testing.allocator.free(actual);
    try std.testing.expectEqualStrings(expected, actual);
}

test "URLs are read as their host name" {
    try expectSpeech("Go to https://www.github.com/k2-fsa/sherpa-onnx.", "Go to link to github.com.");
    try expectSpeech("http://user@x.org:8080/a?b#c, then", "link to x.org, then");
    try expectSpeech("see www.example.com", "see link to example.com");
    try expectSpeech("clone github.com/jcpoliveira/footy now", "clone link to github.com now");
    try expectSpeech("(https://x.com/a)", "(link to x.com)");
    try expectSpeech("https://en.wikipedia.org/wiki/Zig_(language) is", "link to en.wikipedia.org is");
    try expectSpeech("**https://x.com**", "**link to x.com**");
    try expectSpeech("`https://x.com/a/b`", "`link to x.com`");
}

test "text that only looks like a URL is kept" {
    try expectSpeech("Node.js/Deno and e.g./i.e. and src/main.zig", "Node.js/Deno and e.g./i.e. and src/main.zig");
    try expectSpeech("xhttps://x.com and https:// alone", "xhttps://x.com and https:// alone");
    try expectSpeech("mail me@example.com", "mail me@example.com");
    try expectSpeech("at 12:30, see http://x.com/a:b", "at 12:30, see link to x.com");
}
