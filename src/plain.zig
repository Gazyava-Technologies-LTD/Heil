const std = @import("std");

const Rune = struct { cp: u21, len: usize };
const invalid: Rune = .{ .cp = std.unicode.replacement_character, .len = 1 };

/// Decode one scalar from a nonempty slice. Invalid input consumes one byte.
pub fn decode(bytes: []const u8) Rune {
    if (bytes[0] < 128) return .{ .cp = bytes[0], .len = 1 };
    const len = std.unicode.utf8ByteSequenceLength(bytes[0]) catch return invalid;
    if (bytes.len < len) return invalid;
    const cp = std.unicode.utf8Decode(bytes[0..len]) catch return invalid;
    return .{ .cp = cp, .len = len };
}

pub fn dropped(cp: u21) bool {
    return switch (cp) {
        0...8, 11...31, 127...159 => true,
        else => false,
    };
}

/// Only library-generated control sequences should reach the terminal.
/// Keep LF, expand tabs to one space and replace malformed UTF-8 byte by byte.
pub fn write(writer: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void {
    var start: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        const rune = decode(text[i..]);
        i += rune.len;
        const replacement: []const u8 = if (dropped(rune.cp)) "" else switch (rune.cp) {
            '\t' => " ",
            std.unicode.replacement_character => if (rune.len == 1) "�" else continue,
            else => continue,
        };
        try writer.writeAll(text[start .. i - rune.len]);
        try writer.writeAll(replacement);
        start = i;
    }
    try writer.writeAll(text[start..]);
}

test "literal output cannot inject terminal commands" {
    var buf: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buf);
    try write(&writer, "🌿\t\x1b[2J\r\n\x07\u{9b}text\xff\xf0\x80!");
    try std.testing.expectEqualStrings("🌿 [2J\ntext���!", writer.buffered());
}
