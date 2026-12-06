//! Rewrites emoji and ASCII emoticons into spoken names, e.g. "🙂" and ":)"
//! become "smiling face emoji".
//!
//! Emoji are looked up in a table of common ones (longest match wins, so ZWJ
//! sequences such as "❤️‍🔥" beat their parts). Variation selectors and skin
//! tone modifiers are ignored; a ZWJ sequence missing from the table is read
//! part by part. Emoji not in the table are left as they are.
//!
//! Emoticons only count as whole words (whitespace or punctuation around
//! them), so "http://", "12:30" and "Note:" are left alone.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Returns `text` with emoji and emoticons replaced by names. The caller owns the result.
pub fn toSpeech(gpa: Allocator, text: []const u8) Allocator.Error![:0]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < text.len) {
        if (matchEmoji(text, i) orelse matchEmoticon(text, i)) |m| {
            try say(gpa, &out, m.name, text, m.end);
            i = m.end;
        } else {
            try out.append(gpa, text[i]);
            i += 1;
        }
    }
    return out.toOwnedSliceSentinel(gpa, 0);
}

const Match = struct { name: []const u8, end: usize };

/// Appends " name emoji ", adding spaces only where the neighbours need them.
fn say(gpa: Allocator, out: *std.ArrayList(u8), name: []const u8, text: []const u8, end: usize) Allocator.Error!void {
    if (out.items.len > 0) {
        const last = out.items[out.items.len - 1];
        if (!std.ascii.isWhitespace(last) and !std.ascii.isPunctuation(last)) try out.append(gpa, ' ');
    }
    try out.appendSlice(gpa, name);
    try out.appendSlice(gpa, " emoji");
    if (end < text.len and !std.ascii.isWhitespace(text[end]) and !std.ascii.isPunctuation(text[end])) {
        try out.append(gpa, ' ');
    }
}

fn isClosingPunctuation(b: u8) bool {
    return std.mem.indexOfScalar(u8, ".,!?;:)]}\"'", b) != null;
}

fn matchEmoji(text: []const u8, start: usize) ?Match {
    if (text[start] < 0x80 or (text[start] & 0xC0) == 0x80) return null;
    var best: ?Match = null;
    for (emoji_table) |entry| {
        const end = matchSequence(text, start, entry[0]) orelse continue;
        if (best == null or end > best.?.end) best = .{ .name = entry[1], .end = end };
    }
    var m = best orelse return null;
    // Trailing selectors/skin tones, and a joiner to a part the table lacks.
    while (true) {
        const n = ignorableLen(text, m.end);
        if (n > 0) {
            m.end += n;
        } else if (std.mem.startsWith(u8, text[m.end..], zwj)) {
            m.end += zwj.len;
        } else break;
    }
    return m;
}

/// Matches `pattern` at `start`, skipping variation selectors and skin tones in `text`.
fn matchSequence(text: []const u8, start: usize, pattern: []const u8) ?usize {
    var t = start;
    for (pattern, 0..) |b, p| {
        if (p > 0 and (b & 0xC0) != 0x80) t += ignorableLen(text, t);
        if (t >= text.len or text[t] != b) return null;
        t += 1;
    }
    return t;
}

const zwj = "\u{200D}";

/// Length of a variation selector (U+FE0E/F) or skin tone modifier (U+1F3FB–F) at `i`.
fn ignorableLen(text: []const u8, i: usize) usize {
    const rest = text[i..];
    if (std.mem.startsWith(u8, rest, "\u{FE0F}") or std.mem.startsWith(u8, rest, "\u{FE0E}")) return 3;
    if (rest.len >= 4 and std.mem.eql(u8, rest[0..3], "\xF0\x9F\x8F") and rest[3] >= 0xBB and rest[3] <= 0xBF) return 4;
    return 0;
}

fn matchEmoticon(text: []const u8, start: usize) ?Match {
    if (start > 0 and !std.ascii.isWhitespace(text[start - 1]) and std.mem.indexOfScalar(u8, "(\"'", text[start - 1]) == null) return null;
    for (emoticons) |entry| {
        if (!std.mem.startsWith(u8, text[start..], entry[0])) continue;
        const end = start + entry[0].len;
        if (end < text.len and !std.ascii.isWhitespace(text[end]) and !isClosingPunctuation(text[end])) continue;
        return .{ .name = entry[1], .end = end };
    }
    return null;
}

const Entry = struct { []const u8, []const u8 };

/// ASCII emoticons. Each must stand alone as a word (see matchEmoticon).
const emoticons = [_]Entry{
    .{ ":-)", "smiling face" },
    .{ ":)", "smiling face" },
    .{ "=)", "smiling face" },
    .{ ":-(", "frowning face" },
    .{ ":(", "frowning face" },
    .{ "=(", "frowning face" },
    .{ ";-)", "winking face" },
    .{ ";)", "winking face" },
    .{ ":-D", "grinning face" },
    .{ ":D", "grinning face" },
    .{ "=D", "grinning face" },
    .{ "XD", "laughing face" },
    .{ "xD", "laughing face" },
    .{ ":-P", "face with tongue" },
    .{ ":P", "face with tongue" },
    .{ ":-p", "face with tongue" },
    .{ ":p", "face with tongue" },
    .{ ";-P", "winking face with tongue" },
    .{ ";P", "winking face with tongue" },
    .{ ":-O", "surprised face" },
    .{ ":O", "surprised face" },
    .{ ":-o", "surprised face" },
    .{ ":o", "surprised face" },
    .{ ":-/", "confused face" },
    .{ ":/", "confused face" },
    .{ ":-\\", "confused face" },
    .{ ":\\", "confused face" },
    .{ ":'-(", "crying face" },
    .{ ":'(", "crying face" },
    .{ ":'-)", "face with tears of joy" },
    .{ ":')", "face with tears of joy" },
    .{ ":-*", "face blowing a kiss" },
    .{ ":*", "face blowing a kiss" },
    .{ ">:-(", "angry face" },
    .{ ">:(", "angry face" },
    .{ ">:-)", "smiling face with horns" },
    .{ ">:)", "smiling face with horns" },
    .{ "O:-)", "smiling face with halo" },
    .{ "O:)", "smiling face with halo" },
    .{ "B-)", "smiling face with sunglasses" },
    .{ "8-)", "smiling face with sunglasses" },
    .{ "^_^", "happy face" },
    .{ "^^", "happy face" },
    .{ "-_-", "expressionless face" },
    .{ "o_O", "astonished face" },
    .{ "O_o", "astonished face" },
    .{ "o.O", "astonished face" },
    .{ "T_T", "loudly crying face" },
};

/// Common emoji with their CLDR short names. Sequences are written without
/// variation selectors (U+FE0F); the matcher skips those in the text.
const emoji_table = [_]Entry{
    // ZWJ sequences and ASCII art (matched without word boundaries).
    .{ "\u{2764}\u{200D}\u{1F525}", "heart on fire" },
    .{ "\u{2764}\u{200D}\u{1FA79}", "mending heart" },
    .{ "\u{1F3F3}\u{200D}\u{1F308}", "rainbow flag" },
    .{ "\u{1F636}\u{200D}\u{1F32B}", "face in clouds" },
    .{ "\u{1F62E}\u{200D}\u{1F4A8}", "face exhaling" },
    .{ "\u{1F468}\u{200D}\u{1F4BB}", "man technologist" },
    .{ "\u{1F469}\u{200D}\u{1F4BB}", "woman technologist" },
    .{ "\u{1F9D1}\u{200D}\u{1F4BB}", "technologist" },
    .{ "\u{1F937}\u{200D}\u{2642}", "man shrugging" },
    .{ "\u{1F937}\u{200D}\u{2640}", "woman shrugging" },
    .{ "\u{1F926}\u{200D}\u{2642}", "man facepalming" },
    .{ "\u{1F926}\u{200D}\u{2640}", "woman facepalming" },
    .{ "¯\\_(ツ)_/¯", "shrug" },

    // Faces.
    .{ "\u{1F600}", "grinning face" },
    .{ "\u{1F603}", "grinning face with big eyes" },
    .{ "\u{1F604}", "grinning face with smiling eyes" },
    .{ "\u{1F601}", "beaming face with smiling eyes" },
    .{ "\u{1F606}", "grinning squinting face" },
    .{ "\u{1F605}", "grinning face with sweat" },
    .{ "\u{1F923}", "rolling on the floor laughing" },
    .{ "\u{1F602}", "face with tears of joy" },
    .{ "\u{1F642}", "slightly smiling face" },
    .{ "\u{1F643}", "upside-down face" },
    .{ "\u{1FAE0}", "melting face" },
    .{ "\u{1F609}", "winking face" },
    .{ "\u{1F60A}", "smiling face with smiling eyes" },
    .{ "\u{1F607}", "smiling face with halo" },
    .{ "\u{1F970}", "smiling face with hearts" },
    .{ "\u{1F60D}", "smiling face with heart-eyes" },
    .{ "\u{1F929}", "star-struck" },
    .{ "\u{1F618}", "face blowing a kiss" },
    .{ "\u{1F617}", "kissing face" },
    .{ "\u{263A}", "smiling face" },
    .{ "\u{1F61A}", "kissing face with closed eyes" },
    .{ "\u{1F972}", "smiling face with tear" },
    .{ "\u{1F60B}", "face savoring food" },
    .{ "\u{1F61B}", "face with tongue" },
    .{ "\u{1F61C}", "winking face with tongue" },
    .{ "\u{1F92A}", "zany face" },
    .{ "\u{1F61D}", "squinting face with tongue" },
    .{ "\u{1F911}", "money-mouth face" },
    .{ "\u{1F917}", "hugging face" },
    .{ "\u{1F92D}", "face with hand over mouth" },
    .{ "\u{1FAE3}", "face with peeking eye" },
    .{ "\u{1F92B}", "shushing face" },
    .{ "\u{1F914}", "thinking face" },
    .{ "\u{1FAE1}", "saluting face" },
    .{ "\u{1F910}", "zipper-mouth face" },
    .{ "\u{1F928}", "face with raised eyebrow" },
    .{ "\u{1F610}", "neutral face" },
    .{ "\u{1F611}", "expressionless face" },
    .{ "\u{1F636}", "face without mouth" },
    .{ "\u{1F60F}", "smirking face" },
    .{ "\u{1F612}", "unamused face" },
    .{ "\u{1F644}", "face with rolling eyes" },
    .{ "\u{1F62C}", "grimacing face" },
    .{ "\u{1F925}", "lying face" },
    .{ "\u{1F60C}", "relieved face" },
    .{ "\u{1F614}", "pensive face" },
    .{ "\u{1F62A}", "sleepy face" },
    .{ "\u{1F924}", "drooling face" },
    .{ "\u{1F634}", "sleeping face" },
    .{ "\u{1F637}", "face with medical mask" },
    .{ "\u{1F912}", "face with thermometer" },
    .{ "\u{1F915}", "face with head-bandage" },
    .{ "\u{1F922}", "nauseated face" },
    .{ "\u{1F92E}", "face vomiting" },
    .{ "\u{1F927}", "sneezing face" },
    .{ "\u{1F975}", "hot face" },
    .{ "\u{1F976}", "cold face" },
    .{ "\u{1F974}", "woozy face" },
    .{ "\u{1F635}", "face with crossed-out eyes" },
    .{ "\u{1F92F}", "exploding head" },
    .{ "\u{1F920}", "cowboy hat face" },
    .{ "\u{1F973}", "partying face" },
    .{ "\u{1F60E}", "smiling face with sunglasses" },
    .{ "\u{1F913}", "nerd face" },
    .{ "\u{1F9D0}", "face with monocle" },
    .{ "\u{1F615}", "confused face" },
    .{ "\u{1F61F}", "worried face" },
    .{ "\u{1F641}", "slightly frowning face" },
    .{ "\u{2639}", "frowning face" },
    .{ "\u{1F62E}", "face with open mouth" },
    .{ "\u{1F62F}", "hushed face" },
    .{ "\u{1F632}", "astonished face" },
    .{ "\u{1F633}", "flushed face" },
    .{ "\u{1F97A}", "pleading face" },
    .{ "\u{1F979}", "face holding back tears" },
    .{ "\u{1F626}", "frowning face with open mouth" },
    .{ "\u{1F627}", "anguished face" },
    .{ "\u{1F628}", "fearful face" },
    .{ "\u{1F630}", "anxious face with sweat" },
    .{ "\u{1F625}", "sad but relieved face" },
    .{ "\u{1F622}", "crying face" },
    .{ "\u{1F62D}", "loudly crying face" },
    .{ "\u{1F631}", "face screaming in fear" },
    .{ "\u{1F616}", "confounded face" },
    .{ "\u{1F623}", "persevering face" },
    .{ "\u{1F61E}", "disappointed face" },
    .{ "\u{1F613}", "downcast face with sweat" },
    .{ "\u{1F629}", "weary face" },
    .{ "\u{1F62B}", "tired face" },
    .{ "\u{1F971}", "yawning face" },
    .{ "\u{1F624}", "face with steam from nose" },
    .{ "\u{1F621}", "enraged face" },
    .{ "\u{1F620}", "angry face" },
    .{ "\u{1F92C}", "face with symbols on mouth" },
    .{ "\u{1F608}", "smiling face with horns" },
    .{ "\u{1F47F}", "angry face with horns" },
    .{ "\u{1F480}", "skull" },
    .{ "\u{2620}", "skull and crossbones" },
    .{ "\u{1F4A9}", "pile of poo" },
    .{ "\u{1F921}", "clown face" },
    .{ "\u{1F47B}", "ghost" },
    .{ "\u{1F47D}", "alien" },
    .{ "\u{1F916}", "robot" },
    .{ "\u{1F648}", "see-no-evil monkey" },
    .{ "\u{1F649}", "hear-no-evil monkey" },
    .{ "\u{1F64A}", "speak-no-evil monkey" },

    // Hearts and marks.
    .{ "\u{2764}", "red heart" },
    .{ "\u{1F9E1}", "orange heart" },
    .{ "\u{1F49B}", "yellow heart" },
    .{ "\u{1F49A}", "green heart" },
    .{ "\u{1F499}", "blue heart" },
    .{ "\u{1F49C}", "purple heart" },
    .{ "\u{1F5A4}", "black heart" },
    .{ "\u{1F90D}", "white heart" },
    .{ "\u{1F90E}", "brown heart" },
    .{ "\u{1F494}", "broken heart" },
    .{ "\u{1F495}", "two hearts" },
    .{ "\u{1F496}", "sparkling heart" },
    .{ "\u{1F497}", "growing heart" },
    .{ "\u{1F498}", "heart with arrow" },
    .{ "\u{1F49D}", "heart with ribbon" },
    .{ "\u{1F49E}", "revolving hearts" },
    .{ "\u{1F48B}", "kiss mark" },
    .{ "\u{1F4AF}", "hundred points" },
    .{ "\u{1F4A2}", "anger symbol" },
    .{ "\u{1F4A5}", "collision" },
    .{ "\u{1F4AB}", "dizzy" },
    .{ "\u{1F4A6}", "sweat droplets" },
    .{ "\u{1F4A8}", "dashing away" },
    .{ "\u{1F4AC}", "speech balloon" },
    .{ "\u{1F4AD}", "thought balloon" },
    .{ "\u{1F4A4}", "zzz" },

    // Hands, people and body.
    .{ "\u{1F44B}", "waving hand" },
    .{ "\u{1F44C}", "OK hand" },
    .{ "\u{270C}", "victory hand" },
    .{ "\u{1F91E}", "crossed fingers" },
    .{ "\u{1F91F}", "love-you gesture" },
    .{ "\u{1F918}", "sign of the horns" },
    .{ "\u{1F919}", "call me hand" },
    .{ "\u{1F448}", "backhand index pointing left" },
    .{ "\u{1F449}", "backhand index pointing right" },
    .{ "\u{1F446}", "backhand index pointing up" },
    .{ "\u{1F447}", "backhand index pointing down" },
    .{ "\u{261D}", "index pointing up" },
    .{ "\u{1F44D}", "thumbs up" },
    .{ "\u{1F44E}", "thumbs down" },
    .{ "\u{270A}", "raised fist" },
    .{ "\u{1F44A}", "oncoming fist" },
    .{ "\u{1F44F}", "clapping hands" },
    .{ "\u{1F64C}", "raising hands" },
    .{ "\u{1F450}", "open hands" },
    .{ "\u{1F932}", "palms up together" },
    .{ "\u{1F91D}", "handshake" },
    .{ "\u{1F64F}", "folded hands" },
    .{ "\u{270D}", "writing hand" },
    .{ "\u{1F4AA}", "flexed biceps" },
    .{ "\u{1F440}", "eyes" },
    .{ "\u{1F441}", "eye" },
    .{ "\u{1F9E0}", "brain" },
    .{ "\u{1F476}", "baby" },
    .{ "\u{1F9D1}", "person" },
    .{ "\u{1F468}", "man" },
    .{ "\u{1F469}", "woman" },
    .{ "\u{1F937}", "person shrugging" },
    .{ "\u{1F926}", "person facepalming" },
    .{ "\u{1F64B}", "person raising hand" },
    .{ "\u{1F645}", "person gesturing no" },
    .{ "\u{1F646}", "person gesturing OK" },
    .{ "\u{1F481}", "person tipping hand" },
    .{ "\u{1F483}", "woman dancing" },
    .{ "\u{1F57A}", "man dancing" },

    // Animals and nature.
    .{ "\u{1F436}", "dog face" },
    .{ "\u{1F431}", "cat face" },
    .{ "\u{1F42D}", "mouse face" },
    .{ "\u{1F430}", "rabbit face" },
    .{ "\u{1F98A}", "fox" },
    .{ "\u{1F43B}", "bear" },
    .{ "\u{1F43C}", "panda" },
    .{ "\u{1F428}", "koala" },
    .{ "\u{1F42F}", "tiger face" },
    .{ "\u{1F981}", "lion" },
    .{ "\u{1F42E}", "cow face" },
    .{ "\u{1F437}", "pig face" },
    .{ "\u{1F438}", "frog" },
    .{ "\u{1F435}", "monkey face" },
    .{ "\u{1F414}", "chicken" },
    .{ "\u{1F427}", "penguin" },
    .{ "\u{1F426}", "bird" },
    .{ "\u{1F984}", "unicorn" },
    .{ "\u{1F41D}", "honeybee" },
    .{ "\u{1F98B}", "butterfly" },
    .{ "\u{1F40C}", "snail" },
    .{ "\u{1F41B}", "bug" },
    .{ "\u{1F422}", "turtle" },
    .{ "\u{1F40D}", "snake" },
    .{ "\u{1F419}", "octopus" },
    .{ "\u{1F988}", "shark" },
    .{ "\u{1F433}", "spouting whale" },
    .{ "\u{1F42C}", "dolphin" },
    .{ "\u{1F41F}", "fish" },
    .{ "\u{1F339}", "rose" },
    .{ "\u{1F33A}", "hibiscus" },
    .{ "\u{1F338}", "cherry blossom" },
    .{ "\u{1F33B}", "sunflower" },
    .{ "\u{1F337}", "tulip" },
    .{ "\u{1F331}", "seedling" },
    .{ "\u{1F332}", "evergreen tree" },
    .{ "\u{1F334}", "palm tree" },
    .{ "\u{1F335}", "cactus" },
    .{ "\u{1F340}", "four leaf clover" },
    .{ "\u{1F341}", "maple leaf" },
    .{ "\u{1F344}", "mushroom" },
    .{ "\u{2600}", "sun" },
    .{ "\u{1F31E}", "sun with face" },
    .{ "\u{1F319}", "crescent moon" },
    .{ "\u{2B50}", "star" },
    .{ "\u{1F31F}", "glowing star" },
    .{ "\u{2728}", "sparkles" },
    .{ "\u{26A1}", "high voltage" },
    .{ "\u{1F525}", "fire" },
    .{ "\u{1F308}", "rainbow" },
    .{ "\u{2601}", "cloud" },
    .{ "\u{1F327}", "cloud with rain" },
    .{ "\u{2744}", "snowflake" },
    .{ "\u{2603}", "snowman" },
    .{ "\u{1F30A}", "water wave" },
    .{ "\u{1F4A7}", "droplet" },
    .{ "\u{1F30D}", "globe showing Europe-Africa" },
    .{ "\u{1F30E}", "globe showing Americas" },
    .{ "\u{1F30F}", "globe showing Asia-Australia" },

    // Food and drink.
    .{ "\u{1F34E}", "red apple" },
    .{ "\u{1F34C}", "banana" },
    .{ "\u{1F347}", "grapes" },
    .{ "\u{1F353}", "strawberry" },
    .{ "\u{1F351}", "peach" },
    .{ "\u{1F352}", "cherries" },
    .{ "\u{1F34D}", "pineapple" },
    .{ "\u{1F951}", "avocado" },
    .{ "\u{1F955}", "carrot" },
    .{ "\u{1F336}", "hot pepper" },
    .{ "\u{1F35E}", "bread" },
    .{ "\u{1F9C0}", "cheese wedge" },
    .{ "\u{1F354}", "hamburger" },
    .{ "\u{1F35F}", "french fries" },
    .{ "\u{1F355}", "pizza" },
    .{ "\u{1F32D}", "hot dog" },
    .{ "\u{1F32E}", "taco" },
    .{ "\u{1F363}", "sushi" },
    .{ "\u{1F35C}", "steaming bowl" },
    .{ "\u{1F369}", "doughnut" },
    .{ "\u{1F36A}", "cookie" },
    .{ "\u{1F382}", "birthday cake" },
    .{ "\u{1F370}", "shortcake" },
    .{ "\u{1F36B}", "chocolate bar" },
    .{ "\u{1F37F}", "popcorn" },
    .{ "\u{2615}", "hot beverage" },
    .{ "\u{1F375}", "teacup without handle" },
    .{ "\u{1F37A}", "beer mug" },
    .{ "\u{1F37B}", "clinking beer mugs" },
    .{ "\u{1F377}", "wine glass" },
    .{ "\u{1F378}", "cocktail glass" },
    .{ "\u{1F942}", "clinking glasses" },
    .{ "\u{1F37E}", "bottle with popping cork" },

    // Activities and objects.
    .{ "\u{1F389}", "party popper" },
    .{ "\u{1F38A}", "confetti ball" },
    .{ "\u{1F388}", "balloon" },
    .{ "\u{1F381}", "wrapped gift" },
    .{ "\u{1F384}", "Christmas tree" },
    .{ "\u{1F383}", "jack-o-lantern" },
    .{ "\u{1F386}", "fireworks" },
    .{ "\u{1F3C6}", "trophy" },
    .{ "\u{1F947}", "first place medal" },
    .{ "\u{1F948}", "second place medal" },
    .{ "\u{1F949}", "third place medal" },
    .{ "\u{1F3C5}", "sports medal" },
    .{ "\u{26BD}", "soccer ball" },
    .{ "\u{1F3C0}", "basketball" },
    .{ "\u{1F3AE}", "video game" },
    .{ "\u{1F3B2}", "game die" },
    .{ "\u{1F3AF}", "bullseye" },
    .{ "\u{1F3B5}", "musical note" },
    .{ "\u{1F3B6}", "musical notes" },
    .{ "\u{1F3A4}", "microphone" },
    .{ "\u{1F3A7}", "headphone" },
    .{ "\u{1F3B8}", "guitar" },
    .{ "\u{1F3AC}", "clapper board" },
    .{ "\u{1F4F7}", "camera" },
    .{ "\u{1F4F1}", "mobile phone" },
    .{ "\u{1F4BB}", "laptop" },
    .{ "\u{1F5A5}", "desktop computer" },
    .{ "\u{2328}", "keyboard" },
    .{ "\u{1F4BE}", "floppy disk" },
    .{ "\u{1F4C1}", "file folder" },
    .{ "\u{1F4C4}", "page facing up" },
    .{ "\u{1F4DD}", "memo" },
    .{ "\u{1F4CC}", "pushpin" },
    .{ "\u{1F4CD}", "round pushpin" },
    .{ "\u{1F4CE}", "paperclip" },
    .{ "\u{1F4C8}", "chart increasing" },
    .{ "\u{1F4C9}", "chart decreasing" },
    .{ "\u{1F4CA}", "bar chart" },
    .{ "\u{1F4C5}", "calendar" },
    .{ "\u{1F4E7}", "e-mail" },
    .{ "\u{2709}", "envelope" },
    .{ "\u{1F4E2}", "loudspeaker" },
    .{ "\u{1F4E3}", "megaphone" },
    .{ "\u{1F514}", "bell" },
    .{ "\u{1F515}", "bell with slash" },
    .{ "\u{1F4D6}", "open book" },
    .{ "\u{1F4DA}", "books" },
    .{ "\u{1F4A1}", "light bulb" },
    .{ "\u{1F50D}", "magnifying glass" },
    .{ "\u{1F50E}", "magnifying glass" },
    .{ "\u{1F512}", "locked" },
    .{ "\u{1F513}", "unlocked" },
    .{ "\u{1F511}", "key" },
    .{ "\u{1F528}", "hammer" },
    .{ "\u{1F527}", "wrench" },
    .{ "\u{1F6E0}", "hammer and wrench" },
    .{ "\u{2699}", "gear" },
    .{ "\u{1F9EA}", "test tube" },
    .{ "\u{1F52C}", "microscope" },
    .{ "\u{1F48A}", "pill" },
    .{ "\u{1F4B0}", "money bag" },
    .{ "\u{1F4B5}", "dollar banknote" },
    .{ "\u{1F4B8}", "money with wings" },
    .{ "\u{1F48E}", "gem stone" },
    .{ "\u{23F0}", "alarm clock" },
    .{ "\u{231A}", "watch" },
    .{ "\u{23F3}", "hourglass not done" },
    .{ "\u{231B}", "hourglass done" },
    .{ "\u{1F680}", "rocket" },
    .{ "\u{2708}", "airplane" },
    .{ "\u{1F697}", "automobile" },
    .{ "\u{1F6B2}", "bicycle" },
    .{ "\u{1F3E0}", "house" },
    .{ "\u{1F6A7}", "construction" },
    .{ "\u{1F6A8}", "police car light" },
    .{ "\u{1F3C1}", "chequered flag" },
    .{ "\u{1F6A9}", "triangular flag" },

    // Symbols.
    .{ "\u{2705}", "check mark button" },
    .{ "\u{2714}", "check mark" },
    .{ "\u{2611}", "check box with check" },
    .{ "\u{274C}", "cross mark" },
    .{ "\u{274E}", "cross mark button" },
    .{ "\u{2753}", "red question mark" },
    .{ "\u{2754}", "white question mark" },
    .{ "\u{2757}", "red exclamation mark" },
    .{ "\u{2755}", "white exclamation mark" },
    .{ "\u{203C}", "double exclamation mark" },
    .{ "\u{2049}", "exclamation question mark" },
    .{ "\u{26A0}", "warning" },
    .{ "\u{26D4}", "no entry" },
    .{ "\u{1F6AB}", "prohibited" },
    .{ "\u{1F6D1}", "stop sign" },
    .{ "\u{2B06}", "up arrow" },
    .{ "\u{2B07}", "down arrow" },
    .{ "\u{27A1}", "right arrow" },
    .{ "\u{2B05}", "left arrow" },
    .{ "\u{1F504}", "counterclockwise arrows button" },
    .{ "\u{1F501}", "repeat button" },
    .{ "\u{2795}", "plus" },
    .{ "\u{2796}", "minus" },
    .{ "\u{1F195}", "new button" },
    .{ "\u{1F197}", "OK button" },
    .{ "\u{1F192}", "cool button" },
    .{ "\u{1F193}", "free button" },
    .{ "\u{1F534}", "red circle" },
    .{ "\u{1F7E0}", "orange circle" },
    .{ "\u{1F7E1}", "yellow circle" },
    .{ "\u{1F7E2}", "green circle" },
    .{ "\u{1F535}", "blue circle" },
    .{ "\u{1F7E3}", "purple circle" },
    .{ "\u{26AB}", "black circle" },
    .{ "\u{26AA}", "white circle" },
    .{ "\u{1F7E5}", "red square" },
    .{ "\u{1F7E9}", "green square" },
    .{ "\u{2B1B}", "black large square" },
    .{ "\u{2B1C}", "white large square" },
    .{ "\u{1F536}", "large orange diamond" },
    .{ "\u{1F537}", "large blue diamond" },
};

fn expectSpeech(text: []const u8, expected: []const u8) !void {
    const actual = try toSpeech(std.testing.allocator, text);
    defer std.testing.allocator.free(actual);
    try std.testing.expectEqualStrings(expected, actual);
}

test "text without emoji is unchanged" {
    try expectSpeech("Hello world. Note: meet at 12:30, see http://x.com/a:b", "Hello world. Note: meet at 12:30, see http://x.com/a:b");
}

test "emoji become names" {
    try expectSpeech("Great job \u{1F389}", "Great job party popper emoji");
    try expectSpeech("\u{1F389}Great", "party popper emoji Great");
    try expectSpeech("Done\u{2705}.", "Done check mark button emoji.");
    try expectSpeech("\u{1F44D}\u{1F44D}", "thumbs up emoji thumbs up emoji");
    try expectSpeech("\u{263A}", "smiling face emoji");
}

test "variation selectors, skin tones and ZWJ sequences" {
    try expectSpeech("I \u{2764}\u{FE0F} it", "I red heart emoji it");
    try expectSpeech("Nice \u{1F44D}\u{1F3FD}!", "Nice thumbs up emoji!");
    try expectSpeech("\u{2764}\u{FE0F}\u{200D}\u{1F525}", "heart on fire emoji");
    try expectSpeech("\u{1F469}\u{1F3FB}\u{200D}\u{1F4BB}", "woman technologist emoji");
    // Not in the table as a sequence: read part by part.
    try expectSpeech("\u{1F468}\u{200D}\u{1F525}", "man emoji fire emoji");
}

test "unknown emoji are left alone" {
    try expectSpeech("a \u{1FABC} b", "a \u{1FABC} b");
}

test "emoticons as whole words" {
    try expectSpeech("I'm happy :)", "I'm happy smiling face emoji");
    try expectSpeech("ok :-( but ;) and :P.", "ok frowning face emoji but winking face emoji and face with tongue emoji.");
    try expectSpeech("(like this :))", "(like this smiling face emoji)");
    try expectSpeech("n <3 and x </3", "n <3 and x </3");
    try expectSpeech(">:( XD ^_^", "angry face emoji laughing face emoji happy face emoji");
    try expectSpeech("hmm :/", "hmm confused face emoji");
    try expectSpeech("a:)b x:D XDD", "a:)b x:D XDD");
    try expectSpeech("¯\\_(ツ)_/¯ whatever", "shrug emoji whatever");
    // Table delimiter rows must survive for markdown table detection.
    try expectSpeech("| :-| -: |", "| :-| -: |");
}
