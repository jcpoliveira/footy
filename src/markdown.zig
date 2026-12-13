//! Rewrites Markdown into plain text meant to be spoken.
//!
//! Block level: headings, list items, table rows and footnotes become separate
//! sentences (a period is added when missing so the voice pauses). Tables are
//! announced with "Table." and read row by row; code blocks are announced
//! ("Go code block skipped.", "Mermaid diagram skipped.") instead of read. Front matter, horizontal rules, table
//! delimiter rows, link reference definitions and HTML comments are dropped.
//! Blockquote markers and list bullets are removed; ordered list numbers stay.
//!
//! Inline: emphasis/strikethrough markers, backticks, escapes and HTML tags are
//! removed; links keep only their text (or their URL when the text is
//! empty); images (Markdown or <img>) become a sentence of their own,
//! "Image skipped."; with `shorten_urls`, URLs are read as "link to" their
//! host name (see urls.zig); HTML entities are decoded; footnote references
//! and :emoji: shortcodes are dropped.

const std = @import("std");
const urls = @import("urls.zig");
const Allocator = std.mem.Allocator;

pub const Options = struct {
    shorten_urls: bool,
};

/// Returns the speakable text. The caller owns the result.
pub fn toSpeech(gpa: Allocator, markdown: []const u8, options: Options) Allocator.Error![:0]u8 {
    var converter: Converter = .{ .gpa = gpa, .shorten_urls = options.shorten_urls };
    errdefer converter.out.deinit(gpa);
    try converter.run(markdown);
    const out = &converter.out;
    while (out.items.len > 0 and std.ascii.isWhitespace(out.items[out.items.len - 1])) out.items.len -= 1;
    return out.toOwnedSliceSentinel(gpa, 0);
}

const Fence = struct { char: u8, len: usize, language: ?[]const u8 };

const Converter = struct {
    gpa: Allocator,
    shorten_urls: bool,
    out: std.ArrayList(u8) = .empty,
    /// Where the current block starts in `out`; null between blocks.
    block_start: ?usize = null,
    /// The current block is a paragraph or list item that later lines may continue.
    paragraph_open: bool = false,

    fn run(c: *Converter, markdown: []const u8) Allocator.Error!void {
        var lines: std.ArrayList([]const u8) = .empty;
        defer lines.deinit(c.gpa);
        var it = std.mem.splitScalar(u8, markdown, '\n');
        while (it.next()) |line| try lines.append(c.gpa, std.mem.trimEnd(u8, line, "\r"));
        const all = lines.items;

        var i = frontMatterEnd(all);
        var fence: ?Fence = null;
        var in_comment = false;
        var in_table = false;
        while (i < all.len) : (i += 1) {
            const line = content(all[i]);

            if (fence) |f| {
                if (closesFence(line, f)) fence = null;
                continue;
            }
            if (in_comment) {
                if (std.mem.indexOf(u8, line, "-->") != null) in_comment = false;
                continue;
            }
            if (line.len == 0) {
                try c.endBlock();
                in_table = false;
                continue;
            }
            if (openingFence(line)) |f| {
                fence = f;
                if (f.language) |language| {
                    if (std.mem.eql(u8, language, "Mermaid")) {
                        try c.sentence("Mermaid diagram skipped");
                        continue;
                    }
                    var buf: [64]u8 = undefined;
                    try c.sentence(std.fmt.bufPrint(&buf, "{s} code block skipped", .{language}) catch unreachable);
                } else try c.sentence("Code block skipped");
                continue;
            }
            if (std.mem.startsWith(u8, line, "<!--")) {
                try c.endBlock();
                in_comment = std.mem.indexOf(u8, line[4..], "-->") == null;
                continue;
            }
            if (c.paragraph_open and isSetextUnderline(line)) {
                // The paragraph just written was a heading.
                try c.endBlock();
                continue;
            }
            if (isThematicBreak(line)) {
                try c.endBlock();
                continue;
            }
            if (atxHeading(line)) |title| {
                try c.sentence(title);
                continue;
            }
            if (isLinkReferenceDefinition(line)) {
                try c.endBlock();
                continue;
            }
            if (isTableDelimiterRow(line)) {
                in_table = true;
                continue;
            }
            if (hasUnescapedPipe(line) and (in_table or (i + 1 < all.len and isTableDelimiterRow(content(all[i + 1]))))) {
                // The header row (followed by the delimiter row) starts a table.
                if (!in_table) try c.sentence("Table");
                in_table = true;
                try c.tableRow(line);
                continue;
            }
            in_table = false;
            if (listItem(line)) |item| {
                try c.endBlock();
                c.beginBlock();
                if (item.number) |number| {
                    try c.putSlice(number);
                    try c.putSlice(". ");
                }
                switch (item.task) {
                    .none => {},
                    .todo => try c.putSlice("To do: "),
                    .done => try c.putSlice("Done: "),
                }
                try c.inlineText(item.text);
                c.paragraph_open = true;
                continue;
            }
            if (footnoteDefinition(line)) |text| {
                try c.endBlock();
                c.beginBlock();
                try c.inlineText(text);
                c.paragraph_open = true;
                continue;
            }

            // Paragraph text; soft line breaks become spaces.
            if (c.paragraph_open) try c.put(' ') else c.beginBlock();
            try c.inlineText(line);
            c.paragraph_open = true;
        }
        try c.endBlock();
    }

    fn beginBlock(c: *Converter) void {
        c.block_start = c.out.items.len;
    }

    /// Closes the current block as a sentence on its own line.
    fn endBlock(c: *Converter) Allocator.Error!void {
        c.paragraph_open = false;
        const start = c.block_start orelse return;
        c.block_start = null;
        const out = &c.out;
        while (out.items.len > start and out.items[out.items.len - 1] == ' ') out.items.len -= 1;
        if (out.items.len == start) return;
        if (!endsWithPunctuation(out.items[start..])) try out.append(c.gpa, '.');
        try out.append(c.gpa, '\n');
    }

    /// Images interrupt the current block with a sentence of their own;
    /// any text after the image continues in a new block.
    fn skipImage(c: *Converter) Allocator.Error!void {
        const paragraph_open = c.paragraph_open;
        try c.endBlock();
        try c.out.appendSlice(c.gpa, "Image skipped.\n");
        c.beginBlock();
        c.paragraph_open = paragraph_open;
    }

    fn sentence(c: *Converter, text: []const u8) Allocator.Error!void {
        try c.endBlock();
        c.beginBlock();
        try c.inlineText(text);
        try c.endBlock();
    }

    /// Cells are read as a comma-separated sentence.
    fn tableRow(c: *Converter, line: []const u8) Allocator.Error!void {
        try c.endBlock();
        c.beginBlock();
        var row = std.mem.trim(u8, line, " \t");
        if (row.len > 0 and row[0] == '|') row = row[1..];
        if (row.len > 0 and row[row.len - 1] == '|' and !(row.len > 1 and row[row.len - 2] == '\\')) row = row[0 .. row.len - 1];

        var first = true;
        var cell_start: usize = 0;
        var i: usize = 0;
        while (i <= row.len) : (i += 1) {
            if (i < row.len) {
                if (row[i] == '\\') {
                    i += 1;
                    continue;
                }
                if (row[i] != '|') continue;
            }
            const cell = std.mem.trim(u8, row[cell_start..i], " \t");
            cell_start = i + 1;
            if (cell.len == 0) continue;
            if (!first and c.out.items.len > c.block_start.?) try c.putSlice(", ");
            first = false;
            try c.inlineText(cell);
        }
        try c.endBlock();
    }

    /// Appends one byte, collapsing whitespace.
    fn put(c: *Converter, byte: u8) Allocator.Error!void {
        const out = &c.out;
        if (byte == ' ' or byte == '\t') {
            const start = c.block_start orelse return;
            if (out.items.len == start or out.items[out.items.len - 1] == ' ') return;
            return out.append(c.gpa, ' ');
        }
        try out.append(c.gpa, byte);
    }

    fn putSlice(c: *Converter, bytes: []const u8) Allocator.Error!void {
        for (bytes) |byte| try c.put(byte);
    }

    /// Writes a URL, shortened to "link to example.com" when `shorten_urls` is on.
    fn putUrl(c: *Converter, url: []const u8) Allocator.Error!void {
        if (!c.shorten_urls) return c.putSlice(url);
        const s = urls.spoken(url);
        if (s.link) try c.putSlice(urls.link_prefix);
        try c.putSlice(s.text);
    }

    /// Writes text without Markdown meaning (code spans), still shortening URLs.
    fn putPlain(c: *Converter, s: []const u8) Allocator.Error!void {
        var i: usize = 0;
        while (i < s.len) {
            const url_end = if (c.shorten_urls) urls.urlEnd(s, i) else null;
            if (url_end) |end| {
                try c.putUrl(s[i..end]);
                i = end;
                continue;
            }
            try c.put(s[i]);
            i += 1;
        }
    }

    fn inlineText(c: *Converter, s: []const u8) Allocator.Error!void {
        var i: usize = 0;
        while (i < s.len) {
            const ch = s[i];
            switch (ch) {
                '\\' => {
                    // CommonMark: only punctuation can be escaped; otherwise the backslash is literal.
                    if (i + 1 < s.len and std.ascii.isPunctuation(s[i + 1])) {
                        try c.put(s[i + 1]);
                        i += 2;
                    } else {
                        try c.put('\\');
                        i += 1;
                    }
                    continue;
                },
                '`' => {
                    const n = runLength(s, i);
                    if (findRun(s, i + n, '`', n)) |close| {
                        try c.putPlain(std.mem.trim(u8, s[i + n .. close], " "));
                        i = close + n;
                    } else i += n;
                    continue;
                },
                '!' => if (i + 1 < s.len and s[i + 1] == '[') {
                    if (parseLink(s, i + 1)) |image| {
                        try c.skipImage();
                        i = image.end;
                        continue;
                    }
                },
                '[' => {
                    if (i + 1 < s.len and s[i + 1] == '^') {
                        if (std.mem.indexOfScalarPos(u8, s, i, ']')) |close| {
                            i = close + 1;
                            continue;
                        }
                    }
                    if (parseLink(s, i)) |link| {
                        // "[](https://x.com)" has nothing to say but its URL.
                        if (std.mem.trim(u8, link.text, " \t").len == 0 and isWebUrl(link.target)) {
                            try c.putUrl(link.target);
                        } else try c.inlineText(link.text);
                        i = link.end;
                        continue;
                    }
                },
                '<' => if (parseAngle(s, i)) |angle| {
                    switch (angle.kind) {
                        .url => try c.putUrl(angle.inner),
                        .line_break => try c.put(' '),
                        .image => try c.skipImage(),
                        .tag => {},
                    }
                    i = angle.end;
                    continue;
                },
                '&' => if (parseEntity(s, i)) |entity| {
                    var buf: [4]u8 = undefined;
                    const len = std.unicode.utf8Encode(entity.codepoint, &buf) catch 0;
                    try c.putSlice(buf[0..len]);
                    i = entity.end;
                    continue;
                },
                '*', '_' => {
                    const n = runLength(s, i);
                    const prev: u8 = if (i > 0) s[i - 1] else ' ';
                    const next: u8 = if (i + n < s.len) s[i + n] else ' ';
                    if (!isEmphasisDelimiter(ch, prev, next)) try c.putSlice(s[i .. i + n]);
                    i += n;
                    continue;
                },
                '~' => {
                    const n = runLength(s, i);
                    // "~~" is strikethrough; a single "~5" means "about 5".
                    if (n == 1) {
                        if (i + 1 < s.len and std.ascii.isDigit(s[i + 1])) try c.putSlice("about ") else try c.put('~');
                    }
                    i += n;
                    continue;
                },
                ':' => if (shortcodeEnd(s, i)) |end| {
                    i = end;
                    continue;
                },
                else => if (c.shorten_urls and std.ascii.isAlphanumeric(ch)) {
                    if (urls.urlEnd(s, i)) |end| {
                        try c.putUrl(s[i..end]);
                        i = end;
                        continue;
                    }
                },
            }
            try c.put(ch);
            i += 1;
        }
    }
};


// Block helpers. `line` is always the content after indentation and blockquote markers.

fn content(raw: []const u8) []const u8 {
    var line = std.mem.trimStart(u8, raw, " \t");
    while (line.len > 0 and line[0] == '>') line = std.mem.trimStart(u8, line[1..], " \t");
    return std.mem.trimEnd(u8, line, " \t");
}

/// Index of the first line after a leading YAML front matter block, or 0.
/// A leading "---" only opens front matter when the next line looks like YAML ("key: value").
fn frontMatterEnd(lines: []const []const u8) usize {
    if (lines.len < 2 or !std.mem.eql(u8, std.mem.trim(u8, lines[0], " \t"), "---")) return 0;
    if (std.mem.indexOfScalar(u8, lines[1], ':') == null) return 0;
    for (lines[1..], 1..) |line, i| {
        const t = std.mem.trim(u8, line, " \t");
        if (std.mem.eql(u8, t, "---") or std.mem.eql(u8, t, "...")) return i + 1;
    }
    return 0;
}

fn openingFence(line: []const u8) ?Fence {
    if (line.len < 3 or (line[0] != '`' and line[0] != '~')) return null;
    const n = runLength(line, 0);
    if (n < 3) return null;
    if (line[0] == '`' and std.mem.indexOfScalar(u8, line[n..], '`') != null) return null;
    return .{ .char = line[0], .len = n, .language = fenceLanguage(line[n..]) };
}

/// Spoken name of the language in a fence info string ("go", "{.python}", "js title=x").
fn fenceLanguage(info: []const u8) ?[]const u8 {
    const trimmed = std.mem.trimStart(u8, std.mem.trim(u8, info, " \t"), "{.");
    const end = std.mem.indexOfAny(u8, trimmed, " \t,{}") orelse trimmed.len;
    const word = trimmed[0..end];
    if (word.len == 0 or word.len > 32) return null;
    for (spoken_languages) |entry| {
        for (entry[0]) |alias| if (std.ascii.eqlIgnoreCase(word, alias)) return entry[1];
    }
    for (word) |b| if (!std.ascii.isAlphanumeric(b) and b != '-' and b != '_' and b != '+' and b != '#') return null;
    return word;
}

/// Info-string aliases and how to say them. "text" variants mean no language.
const spoken_languages = [_]struct { []const []const u8, ?[]const u8 }{
    .{ &.{ "text", "txt", "plaintext", "plain" }, null },
    .{ &.{"go"}, "Go" },
    .{ &.{"golang"}, "Golang" },
    .{ &.{ "js", "javascript", "jsx", "mjs" }, "JavaScript" },
    .{ &.{ "ts", "typescript", "tsx" }, "TypeScript" },
    .{ &.{ "py", "python", "python3" }, "Python" },
    .{ &.{"bash"}, "Bash" },
    .{ &.{ "sh", "shell", "console", "shell-session" }, "Shell" },
    .{ &.{"zsh"}, "Zsh" },
    .{ &.{ "rb", "ruby" }, "Ruby" },
    .{ &.{ "rs", "rust" }, "Rust" },
    .{ &.{ "c++", "cpp", "cxx", "hpp", "cc" }, "C plus plus" },
    .{ &.{ "c#", "cs", "csharp" }, "C sharp" },
    .{ &.{ "f#", "fs", "fsharp" }, "F sharp" },
    .{ &.{ "objc", "objective-c", "objectivec" }, "Objective-C" },
    .{ &.{ "kt", "kotlin" }, "Kotlin" },
    .{ &.{ "yml", "yaml" }, "YAML" },
    .{ &.{"json"}, "JSON" },
    .{ &.{"sql"}, "SQL" },
    .{ &.{"html"}, "HTML" },
    .{ &.{"css"}, "CSS" },
    .{ &.{"xml"}, "XML" },
    .{ &.{ "md", "markdown" }, "Markdown" },
    .{ &.{ "ps1", "powershell", "pwsh" }, "PowerShell" },
    .{ &.{ "tf", "terraform", "hcl" }, "Terraform" },
    .{ &.{ "diff", "patch" }, "Diff" },
    .{ &.{"zig"}, "Zig" },
    .{ &.{"mermaid"}, "Mermaid" },
    .{ &.{"swift"}, "Swift" },
    .{ &.{"java"}, "Java" },
    .{ &.{"c"}, "C" },
    .{ &.{"php"}, "PHP" },
    .{ &.{"dockerfile"}, "Dockerfile" },
};

fn closesFence(line: []const u8, fence: Fence) bool {
    if (line.len == 0 or line[0] != fence.char) return false;
    const n = runLength(line, 0);
    return n >= fence.len and n == line.len;
}

fn isSetextUnderline(line: []const u8) bool {
    const ch = line[0];
    if (ch != '=' and ch != '-') return false;
    for (line) |b| if (b != ch) return false;
    return true;
}

fn isThematicBreak(line: []const u8) bool {
    const ch = line[0];
    if (ch != '-' and ch != '*' and ch != '_') return false;
    var count: usize = 0;
    for (line) |b| {
        if (b == ch) count += 1 else if (b != ' ' and b != '\t') return false;
    }
    return count >= 3;
}

/// Title of an ATX heading ("## Title ##" -> "Title").
fn atxHeading(line: []const u8) ?[]const u8 {
    const n = runLength(line, 0);
    if (line[0] != '#' or n > 6 or (n < line.len and line[n] != ' ' and line[n] != '\t')) return null;
    const title = std.mem.trim(u8, line[n..], " \t");
    const without_closing = std.mem.trimEnd(u8, title, "#");
    if (without_closing.len == 0) return without_closing;
    if (without_closing.len < title.len and without_closing[without_closing.len - 1] != ' ') return title;
    return std.mem.trimEnd(u8, without_closing, " \t");
}

/// "[label]: https://..." lines only define link targets.
fn isLinkReferenceDefinition(line: []const u8) bool {
    if (line[0] != '[' or (line.len > 1 and line[1] == '^')) return false;
    const close = std.mem.indexOf(u8, line, "]:") orelse return false;
    return close > 1 and std.mem.indexOfScalar(u8, line[1..close], ']') == null and
        std.mem.trim(u8, line[close + 2 ..], " \t").len > 0;
}

fn footnoteDefinition(line: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, line, "[^")) return null;
    const close = std.mem.indexOf(u8, line, "]:") orelse return null;
    return std.mem.trimStart(u8, line[close + 2 ..], " \t");
}

fn isTableDelimiterRow(line: []const u8) bool {
    if (std.mem.indexOfScalar(u8, line, '|') == null or std.mem.indexOfScalar(u8, line, '-') == null) return false;
    for (line) |b| switch (b) {
        '|', '-', ':', ' ', '\t' => {},
        else => return false,
    };
    return true;
}

fn hasUnescapedPipe(line: []const u8) bool {
    for (line, 0..) |b, i| {
        if (b == '|' and (i == 0 or line[i - 1] != '\\')) return true;
    }
    return false;
}

const ListItem = struct {
    number: ?[]const u8,
    task: enum { none, todo, done },
    text: []const u8,
};

fn listItem(line: []const u8) ?ListItem {
    var number: ?[]const u8 = null;
    var rest: []const u8 = undefined;
    if (line[0] == '-' or line[0] == '*' or line[0] == '+') {
        rest = line[1..];
    } else {
        var n: usize = 0;
        while (n < line.len and n < 9 and std.ascii.isDigit(line[n])) n += 1;
        if (n == 0 or n >= line.len or (line[n] != '.' and line[n] != ')')) return null;
        number = line[0..n];
        rest = line[n + 1 ..];
    }
    if (rest.len > 0 and rest[0] != ' ' and rest[0] != '\t') return null;
    var item: ListItem = .{ .number = number, .task = .none, .text = std.mem.trimStart(u8, rest, " \t") };
    const t = item.text;
    if (t.len >= 3 and t[0] == '[' and t[2] == ']' and (t.len == 3 or t[3] == ' ')) {
        item.task = switch (t[1]) {
            ' ' => .todo,
            'x', 'X' => .done,
            else => return item,
        };
        item.text = std.mem.trimStart(u8, t[3..], " \t");
    }
    return item;
}

fn endsWithPunctuation(text: []const u8) bool {
    var end = text.len;
    // Look past closing quotes and brackets: `He said "hi."` already ends a sentence.
    while (end > 0 and std.mem.indexOfScalar(u8, "\"')]", text[end - 1]) != null) end -= 1;
    if (end == 0) return false;
    if (std.mem.indexOfScalar(u8, ".!?:;,", text[end - 1]) != null) return true;
    return std.mem.endsWith(u8, text[0..end], "…");
}

// Inline helpers.

fn runLength(s: []const u8, start: usize) usize {
    var n: usize = 0;
    while (start + n < s.len and s[start + n] == s[start]) n += 1;
    return n;
}

/// Start of the next run of exactly `n` `ch` bytes at or after `from`.
fn findRun(s: []const u8, from: usize, ch: u8, n: usize) ?usize {
    var i = from;
    while (i < s.len) {
        if (s[i] != ch) {
            i += 1;
            continue;
        }
        const len = runLength(s, i);
        if (len == n) return i;
        i += len;
    }
    return null;
}

fn isEmphasisDelimiter(ch: u8, prev: u8, next: u8) bool {
    const opens = !std.ascii.isWhitespace(next);
    const closes = !std.ascii.isWhitespace(prev);
    if (!opens and !closes) return false; // "a * b"
    if (ch == '_' and std.ascii.isAlphanumeric(prev) and std.ascii.isAlphanumeric(next)) return false; // snake_case
    if (ch == '*' and std.ascii.isDigit(prev) and std.ascii.isDigit(next)) return false; // 2*3
    return true;
}

/// Link text and, for `[text](target "title")`, the target; empty otherwise.
const Link = struct { text: []const u8, target: []const u8 = "", end: usize };

/// `[text](target)`, `[text][ref]` or `[text]` starting at the '['.
fn parseLink(s: []const u8, open: usize) ?Link {
    const close = matching(s, open, '[', ']') orelse return null;
    const text = s[open + 1 .. close];
    var end = close + 1;
    var target: []const u8 = "";
    if (end < s.len and s[end] == '(') {
        const paren = matching(s, end, '(', ')') orelse return null;
        const inside = std.mem.trim(u8, s[end + 1 .. paren], " \t");
        target = std.mem.trim(u8, inside[0 .. std.mem.indexOfAny(u8, inside, " \t") orelse inside.len], "<>");
        end = paren + 1;
    } else if (end < s.len and s[end] == '[') {
        end = (matching(s, end, '[', ']') orelse return null) + 1;
    }
    return .{ .text = text, .target = target, .end = end };
}

/// A link target worth saying, unlike "#install" or "docs/a.md".
fn isWebUrl(target: []const u8) bool {
    for ([_][]const u8{ "https://", "http://", "www.", "mailto:" }) |prefix| {
        if (std.mem.startsWith(u8, target, prefix)) return true;
    }
    return false;
}

/// Index of the bracket closing the one at `open`, honouring nesting and escapes.
fn matching(s: []const u8, open: usize, left: u8, right: u8) ?usize {
    var depth: usize = 0;
    var i = open;
    while (i < s.len) : (i += 1) {
        const b = s[i];
        if (b == '\\') {
            i += 1;
        } else if (b == left) {
            depth += 1;
        } else if (b == right) {
            depth -= 1;
            if (depth == 0) return i;
        }
    }
    return null;
}

const Angle = struct {
    kind: enum { url, line_break, image, tag },
    inner: []const u8,
    end: usize,
};

/// Autolinks (`<https://…>`, `<me@example.com>`), HTML tags and inline comments.
fn parseAngle(s: []const u8, open: usize) ?Angle {
    if (std.mem.startsWith(u8, s[open..], "<!--")) {
        const close = std.mem.indexOfPos(u8, s, open + 4, "-->") orelse return null;
        return .{ .kind = .tag, .inner = "", .end = close + 3 };
    }
    const close = std.mem.indexOfScalarPos(u8, s, open + 1, '>') orelse return null;
    const inner = s[open + 1 .. close];
    if (inner.len == 0) return null;
    if (std.mem.indexOfAny(u8, inner, " \t<") == null and
        (std.mem.indexOf(u8, inner, "://") != null or std.mem.indexOfScalar(u8, inner, '@') != null))
    {
        return .{ .kind = .url, .inner = inner, .end = close + 1 };
    }
    const name_start: usize = if (inner[0] == '/') 1 else 0;
    if (name_start >= inner.len or !std.ascii.isAlphabetic(inner[name_start])) return null;
    var name_end = name_start;
    while (name_end < inner.len and std.ascii.isAlphanumeric(inner[name_end])) name_end += 1;
    const name = inner[name_start..name_end];
    const kind: @FieldType(Angle, "kind") = if (std.ascii.eqlIgnoreCase(name, "br"))
        .line_break
    else if (name_start == 0 and std.ascii.eqlIgnoreCase(name, "img"))
        .image
    else
        .tag;
    return .{ .kind = kind, .inner = inner, .end = close + 1 };
}

const Entity = struct { codepoint: u21, end: usize };

fn parseEntity(s: []const u8, amp: usize) ?Entity {
    const semi = std.mem.indexOfScalarPos(u8, s, amp + 1, ';') orelse return null;
    if (semi - amp > 10) return null;
    const name = s[amp + 1 .. semi];
    const end = semi + 1;
    if (name.len > 1 and name[0] == '#') {
        const hex = name[1] == 'x' or name[1] == 'X';
        const digits = if (hex) name[2..] else name[1..];
        const value = std.fmt.parseInt(u21, digits, if (hex) 16 else 10) catch return null;
        if (value == 0) return null; // a NUL would truncate the C string
        return .{ .codepoint = value, .end = end };
    }
    const named = [_]struct { []const u8, u21 }{
        .{ "amp", '&' },     .{ "lt", '<' },         .{ "gt", '>' },
        .{ "quot", '"' },    .{ "apos", '\'' },      .{ "nbsp", ' ' },
        .{ "mdash", 0x2014 }, .{ "ndash", 0x2013 },   .{ "hellip", 0x2026 },
        .{ "copy", 0x00A9 }, .{ "reg", 0x00AE },     .{ "trade", 0x2122 },
    };
    for (named) |entry| {
        if (std.mem.eql(u8, name, entry[0])) return .{ .codepoint = entry[1], .end = end };
    }
    return null;
}

/// End of a GitHub-style `:shortcode:` starting at `colon`, if it is one.
fn shortcodeEnd(s: []const u8, colon: usize) ?usize {
    if (colon > 0 and (std.ascii.isAlphanumeric(s[colon - 1]) or s[colon - 1] == ':')) return null;
    var i = colon + 1;
    var has_letter = false;
    while (i < s.len) : (i += 1) {
        const b = s[i];
        if (std.ascii.isLower(b)) {
            has_letter = true;
        } else if (!std.ascii.isDigit(b) and b != '_' and b != '+' and b != '-') break;
    }
    if (!has_letter or i >= s.len or s[i] != ':') return null;
    if (i + 1 < s.len and (std.ascii.isAlphanumeric(s[i + 1]) or s[i + 1] == ':')) return null;
    return i + 1;
}

fn expectSpeech(markdown: []const u8, expected: []const u8) !void {
    return expectSpeechWith(markdown, expected, .{ .shorten_urls = true });
}

fn expectSpeechWith(markdown: []const u8, expected: []const u8, options: Options) !void {
    const actual = try toSpeech(std.testing.allocator, markdown, options);
    defer std.testing.allocator.free(actual);
    try std.testing.expectEqualStrings(expected, actual);
}

test "plain prose is unchanged" {
    try expectSpeech("Hello world. This is fine, isn't it?", "Hello world. This is fine, isn't it?");
}

test "headings become sentences without hashes" {
    try expectSpeech("# Title\n## Sub title ##\nBody text", "Title.\nSub title.\nBody text.");
    try expectSpeech("Setext title\n============\n\nNext\n---\n", "Setext title.\nNext.");
    try expectSpeech("#hashtag stays", "#hashtag stays.");
}

test "lists drop bullets, keep numbers and pause between items" {
    try expectSpeech("Steps:\n- one\n* two!\n+ three", "Steps:\none.\ntwo!\nthree.");
    try expectSpeech("1. Install\n2) Run it", "1. Install.\n2. Run it.");
    try expectSpeech("- [ ] write tests\n- [x] ship", "To do: write tests.\nDone: ship.");
    try expectSpeech("- item that\n  continues here", "item that continues here.");
}

test "tables are announced and read as rows of cells" {
    try expectSpeech(
        \\| Name | Age |
        \\|------|:---:|
        \\| Ana  | 31  |
        \\| Rui  | 4   |
    , "Table.\nName, Age.\nAna, 31.\nRui, 4.");
    try expectSpeech("a | b\n--- | ---\n1 | 2", "Table.\na, b.\n1, 2.");
    try expectSpeech("| x \\| y | z |\n|---|---|\n| 1 | 2 |", "Table.\nx | y, z.\n1, 2.");
    try expectSpeech("| a |\n|---|\n| 1 |\n\n| b |\n|---|\n| 2 |", "Table.\na.\n1.\nTable.\nb.\n2.");
}

test "code blocks are announced with their language, inline code is read" {
    try expectSpeech("Run this:\n```bash\nrm -rf /\n```\nDone", "Run this:\nBash code block skipped.\nDone.");
    try expectSpeech("```golang\nfunc main() {}\n```", "Golang code block skipped.");
    try expectSpeech("```js title=\"app.js\"\nx()\n```", "JavaScript code block skipped.");
    try expectSpeech("```{.python}\nx = 1\n```", "Python code block skipped.");
    try expectSpeech("```elixir\nIO.puts 1\n```", "elixir code block skipped.");
    try expectSpeech("```mermaid\ngraph TD; A-->B\n```", "Mermaid diagram skipped.");
    try expectSpeech("```text\nplain\n```\n~~~\ncode\n~~~", "Code block skipped.\nCode block skipped.");
    try expectSpeech("Call `toSpeech()` and ``a ` b``.", "Call toSpeech() and a ` b.");
}

test "links, images and URLs keep only what is worth saying" {
    try expectSpeech("See [the docs](https://example.com/a/b \"Docs\").", "See the docs.");
    try expectSpeech("Read [this][ref].\n\n[ref]: https://example.com", "Read this.");
    try expectSpeech("![A boot](boot.svg) here", "Image skipped.\nhere.");
    try expectSpeech("See <img src=\"a.png\" alt=\"A boot\"> here", "See.\nImage skipped.\nhere.");
    try expectSpeech("![](a.png)", "Image skipped.");
    try expectSpeech("Intro\n![a](a.png) ![b](b.png)\nOutro", "Intro.\nImage skipped.\nImage skipped.\nOutro.");
    try expectSpeech("- ![a](a.png) item", "Image skipped.\nitem.");
    try expectSpeech("| A | B |\n|---|---|\n| ![a](a.png) | x |", "Table.\nA, B.\nImage skipped.\nx.");
    try expectSpeech("Go to https://www.github.com/k2-fsa/sherpa-onnx.", "Go to link to github.com.");
    try expectSpeech("Mail <me@example.com> or <https://x.org/path>", "Mail me@example.com or link to x.org.");
    try expectSpeech("Mail <mailto:me@example.com>", "Mail me@example.com.");
    try expectSpeech("Bold **https://x.com/a** and `https://y.org/b`", "Bold link to x.com and link to y.org.");
    try expectSpeech("Clone github.com/jcpoliveira/footy", "Clone link to github.com.");
    try expectSpeech("[https://x.com/a/b](https://x.com/a/b)", "link to x.com.");
    try expectSpeech("See [](https://www.x.com/a) now.", "See link to x.com now.");
    try expectSpeech("[](#top) Back", "Back.");
    try expectSpeech("Read [setup](#install) and [notes](docs/a.md).", "Read setup and notes.");
}

test "URLs are read in full when not shortened" {
    const keep: Options = .{ .shorten_urls = false };
    try expectSpeechWith("Go to https://x.com/a/b.", "Go to https://x.com/a/b.", keep);
    try expectSpeechWith("See <https://x.org/path> and [](https://y.org/a)", "See https://x.org/path and https://y.org/a.", keep);
    try expectSpeechWith("See [the docs](https://x.org/path)", "See the docs.", keep);
}

test "emphasis markers are removed but literal symbols survive" {
    try expectSpeech("**bold**, *it*, __b__, _i_ and ~~gone~~", "bold, it, b, i and gone.");
    try expectSpeech("snake_case_name and 2*3 and a * b", "snake_case_name and 2*3 and a * b.");
    try expectSpeech("Escaped \\*stars\\* stay", "Escaped *stars* stay.");
    try expectSpeech("Open C:\\Users\\jco\\notes now", "Open C:\\Users\\jco\\notes now.");
    try expectSpeech("caf\\\u{e9}", "caf\\\u{e9}.");
    try expectSpeech("It takes ~5 minutes", "It takes about 5 minutes.");
}

test "html, entities, footnotes and shortcodes" {
    try expectSpeech("Line<br>break and <kbd>Ctrl</kbd> &amp; &#169; &lt;3", "Line break and Ctrl & © <3.");
    try expectSpeech("<!-- hidden -->\nVisible<!-- also hidden -->", "Visible.");
    try expectSpeech("<!--\nmulti\n-->\nAfter", "After.");
    try expectSpeech("A claim[^1] :rocket: at 10:30:00.\n\n[^1]: The source", "A claim at 10:30:00.\nThe source.");
    try expectSpeech("Use std::io::stdin and std::chrono::seconds", "Use std::io::stdin and std::chrono::seconds.");
    try expectSpeech("a &#0; b", "a &#0; b.");
}

test "front matter, rules and blockquotes" {
    try expectSpeech("---\ntitle: x\n---\n# Doc", "Doc.");
    try expectSpeech("---\nIntro paragraph\n\n---\nMore", "Intro paragraph.\nMore.");
    try expectSpeech("Before\n\n***\n\nAfter", "Before.\nAfter.");
    try expectSpeech("> quoted\n> > nested", "quoted nested.");
}

test "emphasis around emoji is removed after the emoji pass" {
    const emoji = @import("emoji.zig");
    const gpa = std.testing.allocator;
    const cases = [_][2][]const u8{
        .{ "**\u{2705} Passed**", "check mark button emoji Passed." },
        .{ "**Done \u{2705}**", "Done check mark button emoji." },
    };
    for (cases) |case| {
        const spoken = try emoji.toSpeech(gpa, case[0]);
        defer gpa.free(spoken);
        try expectSpeech(spoken, case[1]);
    }
}

test "markdown-only input becomes empty" {
    try expectSpeech("---\n\n***\n", "");
}
