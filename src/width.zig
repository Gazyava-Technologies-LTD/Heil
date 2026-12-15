//! Approximate terminal display widths without allocation.
//! Groups combining marks, emoji modifiers, variation selectors, regional-indicator
//! pairs and ZWJ sequences. Terminal fonts and Unicode versions can disagree;
//! ambiguous-width characters are treated as narrow. This is not a full Unicode
//! grapheme-break or East Asian Width implementation.
const std = @import("std");

const plain = @import("plain.zig");
const decode = plain.decode;

fn extend(c: u32) bool {
    return switch (c) {
        0x300...0x36f,
        0x1ab0...0x1aff,
        0x1dc0...0x1dff,
        0x20d0...0x20ff,
        0xfe20...0xfe2f, // Combining marks.
        0xfe00...0xfe0f,
        0xe0100...0xe01ef, // Variation selectors.
        0x1f3fb...0x1f3ff,
        => true, // Emoji modifiers.
        else => false,
    };
}

fn regional(c: u32) bool {
    return c >= 0x1f1e6 and c <= 0x1f1ff;
}

fn emoji(c: u32) bool {
    return switch (c) {
        0x2300...0x23ff, 0x2600...0x27ff, 0x1f000...0x1faff => true,
        else => false,
    };
}

fn cell(c: u32) usize {
    if (c == 9) return 1;
    if (extend(c)) return 0;
    return switch (c) {
        0...0x1f, 0x7f...0x9f, 0x200b...0x200f, 0x202a...0x202e, 0x2060...0x206f, 0xfeff => 0,
        // Common wide characters and default-emoji symbols.
        0x1100...0x115f,
        0x2329...0x232a,
        0x231a...0x231b,
        0x23e9...0x23ec,
        0x23f0,
        0x23f3,
        0x25fd...0x25fe,
        0x2614...0x2615,
        0x2648...0x2653,
        0x267f,
        0x2693,
        0x26a1,
        0x26aa...0x26ab,
        0x26bd...0x26be,
        0x26c4...0x26c5,
        0x26ce,
        0x26d4,
        0x26ea,
        0x26f2...0x26f3,
        0x26f5,
        0x26fa,
        0x26fd,
        0x2705,
        0x270a...0x270b,
        0x2728,
        0x274c,
        0x274e,
        0x2753...0x2755,
        0x2757,
        0x2795...0x2797,
        0x27b0,
        0x27bf,
        0x2b1b...0x2b1c,
        0x2b50,
        0x2b55,
        0x2e80...0xa4cf,
        0xac00...0xd7a3,
        0xf900...0xfaff,
        0xfe10...0xfe19,
        0xfe30...0xfe6f,
        0xff01...0xff60,
        0xffe0...0xffe6,
        0x1f000...0x1faff,
        0x20000...0x3fffd,
        => 2,
        else => 1,
    };
}

const Cluster = struct { len: usize, cells: usize };

const Slice = struct {
    rest: []const u8,

    fn peek(self: *Slice) []const u8 {
        return self.rest;
    }

    fn advance(self: *Slice, n: usize) void {
        self.rest = self.rest[n..];
    }
};

/// Read a display cluster from a nonempty stream of plain text slices.
/// Style boundaries and discarded controls do not split a joined emoji.
/// The byte count excludes markup delimiters skipped by the stream.
pub fn nextCluster(stream: anytype) Cluster {
    const first = decode(stream.peek());
    stream.advance(first.len);
    var result: Cluster = .{ .len = first.len, .cells = cell(first.cp) };
    const emoji_sequence = emoji(first.cp);
    var allow_flag_pair = regional(first.cp);
    var after_joiner = false;
    while (true) {
        const text = stream.peek();
        if (text.len == 0) break;
        const next = decode(text);
        if (!plain.dropped(next.cp)) {
            if (after_joiner) {
                if (!emoji_sequence or !emoji(next.cp)) break;
                result.cells = @max(result.cells, cell(next.cp));
                after_joiner = false;
            } else if (extend(next.cp)) {
                if ((next.cp == 0xfe0f or next.cp == 0x20e3) and result.cells != 0) result.cells = 2;
            } else if (next.cp == 0x200d) {
                after_joiner = true;
            } else if (!(allow_flag_pair and regional(next.cp))) break;
            allow_flag_pair = false;
        }
        stream.advance(next.len);
        result.len += next.len;
    }
    return result;
}

fn cluster(text: []const u8) Cluster {
    var stream: Slice = .{ .rest = text };
    return nextCluster(&stream);
}

/// Maximum display width of any line. Tabs count as one cell; other C0/C1
/// controls except LF count as zero. Each malformed byte counts as U+FFFD.
pub fn width(text: []const u8) usize {
    var result: usize = 0;
    var line: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '\n') {
            result = @max(result, line);
            line = 0;
            i += 1;
            continue;
        }
        const c = cluster(text[i..]);
        line += c.cells;
        i += c.len;
    }
    return @max(result, line);
}

/// Longest prefix fitting in max_cells, ending at a cluster boundary or LF.
pub fn prefix(text: []const u8, max_cells: usize) []const u8 {
    var i: usize = 0;
    var cells: usize = 0;
    while (i < text.len and text[i] != '\n') {
        const c = cluster(text[i..]);
        if (c.cells > max_cells - cells) break;
        cells += c.cells;
        i += c.len;
    }
    return text[0..i];
}

test "width and cluster fitting" {
    try std.testing.expectEqual(@as(usize, 4), width("e\u{301}界x\nhi"));
    try std.testing.expectEqualStrings("e\u{301}界", prefix("e\u{301}界x", 3));
    try std.testing.expectEqual(@as(usize, 2), width("👩‍💻"));
    try std.testing.expectEqualStrings("", prefix("👩‍💻x", 1));
    try std.testing.expectEqualStrings("🇺🇸", prefix("🇺🇸x", 2));
    try std.testing.expectEqual(@as(usize, 2), width("❤️"));
    try std.testing.expectEqual(@as(usize, 3), width("\xff\t\x1bX"));
    try std.testing.expectEqualStrings("a", prefix("a\nb", 4));
}

test "zero width characters and emoji" {
    try std.testing.expectEqual(@as(usize, 2), width("a\u{200d}b"));
    try std.testing.expectEqualStrings("a\u{200d}", prefix("a\u{200d}b", 1));
    try std.testing.expectEqual(@as(usize, 2), width("a\u{200b}\u{200c}\u{200e}\u{feff}b"));
    try std.testing.expectEqual(@as(usize, 4), width("✅⏳"));
}

test "discarded terminal controls do not break visible clusters" {
    try std.testing.expectEqual(2, width("☎\x1b\u{fe0f}"));
    try std.testing.expectEqual(2, width("👩\u{9b}‍\x07💻"));
    try std.testing.expectEqual(2, width("🇺\r🇸"));
    try std.testing.expectEqualStrings("a\r", prefix("a\r\nb", 3));
}
