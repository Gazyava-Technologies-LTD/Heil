//! Render inline terminal styles while keeping literal text safe for display.
const std = @import("std");
const plain = @import("plain.zig");
const style = @import("style.zig");
const Color = style.Color;
const Style = style.Style;

const whitespace = " \t";
const max_depth = 64;

const Scope = struct {
    name: []const u8,
    previous: Style,
};

/// Apply bracketed styles, close them with `[/]` or the matching named tag,
/// and write `[[` as `[`. Unrecognized and unmatched tags are literal text.
/// If an opening tag exceeds 64 levels, the remaining input is written literally.
pub fn render(writer: *std.Io.Writer, mode: style.ColorMode, text: []const u8) std.Io.Writer.Error!void {
    var scopes: [max_depth]Scope = undefined;
    var depth: usize = 0;
    var active: Style = .{};
    var literal_start: usize = 0;
    var cursor: usize = 0;

    while (std.mem.findScalarPos(u8, text, cursor, '[')) |opening| {
        cursor = opening + 1;
        if (cursor == text.len) break;
        if (text[cursor] == '[') {
            try plain.write(writer, text[literal_start..cursor]);
            cursor += 1;
            literal_start = cursor;
            continue;
        }

        const closing = std.mem.findAnyPos(u8, text, cursor, "[]") orelse break;
        if (text[closing] == '[') {
            cursor = closing;
            continue;
        }

        const name = std.mem.trim(u8, text[cursor..closing], whitespace);
        cursor = closing + 1;
        if (name.len == 0) continue;

        const next: Style = if (name[0] == '/') close: {
            if (depth == 0) continue;
            const scope = scopes[depth - 1];
            const closing_name = std.mem.trimStart(u8, name[1..], whitespace);
            if (closing_name.len > 0 and !namesMatch(closing_name, scope.name)) continue;
            depth -= 1;
            break :close scope.previous;
        } else open: {
            const next = parseStyle(name, active) orelse continue;
            if (depth == scopes.len) break;
            scopes[depth] = .{ .name = name, .previous = active };
            depth += 1;
            break :open next;
        };

        try plain.write(writer, text[literal_start..opening]);
        if (!std.meta.eql(active, next)) {
            try active.end(writer, mode);
            try next.start(writer, mode);
            active = next;
        }
        literal_start = cursor;
    }

    try plain.write(writer, text[literal_start..]);
    try active.end(writer, mode);
}

fn namesMatch(a: []const u8, b: []const u8) bool {
    var a_tokens = std.mem.tokenizeAny(u8, a, whitespace);
    var b_tokens = std.mem.tokenizeAny(u8, b, whitespace);
    while (a_tokens.next()) |a_token| {
        const b_token = b_tokens.next() orelse return false;
        if (!std.ascii.eqlIgnoreCase(a_token, b_token)) return false;
    }
    return b_tokens.next() == null;
}

fn parseStyle(name: []const u8, parent: Style) ?Style {
    var tokens = std.mem.tokenizeAny(u8, name, whitespace);
    var result = parent;
    while (tokens.next()) |token| {
        if (std.ascii.eqlIgnoreCase(token, "on")) {
            result.bg = parseColor(tokens.next() orelse return null) orelse return null;
        } else if (std.ascii.eqlIgnoreCase(token, "not")) {
            if (!setAttribute(&result, tokens.next() orelse return null, false)) return null;
        } else if (!setAttribute(&result, token, true)) {
            result.fg = parseColor(token) orelse return null;
        }
    }
    return result;
}

fn setAttribute(result: *Style, token: []const u8, enabled: bool) bool {
    const attributes = .{
        .{ "bold", "b" },
        .{ "dim", "d" },
        .{ "italic", "i" },
        .{ "underline", "u" },
        .{ "blink", "blink" },
        .{ "reverse", "r" },
        .{ "conceal", "c" },
        .{ "strikethrough", "strike" },
    };
    inline for (attributes) |attribute| {
        if (std.ascii.eqlIgnoreCase(token, attribute[0]) or std.ascii.eqlIgnoreCase(token, attribute[1])) {
            @field(result, attribute[0]) = enabled;
            return true;
        }
    }
    return false;
}

fn parseColor(token: []const u8) ?Color {
    if (token.len == 7 and token[0] == '#') {
        var rgb: [3]u8 = undefined;
        for (&rgb, 0..) |*channel, index| {
            const high = std.fmt.charToDigit(token[1 + index * 2], 16) catch return null;
            const low = std.fmt.charToDigit(token[2 + index * 2], 16) catch return null;
            channel.* = high * 16 + low;
        }
        return .{ .rgb = rgb };
    }
    if (token.len > 7 and std.ascii.eqlIgnoreCase(token[0..6], "color(") and token[token.len - 1] == ')') {
        const digits = token[6 .. token.len - 1];
        for (digits) |digit| {
            if (!std.ascii.isDigit(digit)) return null;
        }
        const index = std.fmt.parseInt(u8, digits, 10) catch return null;
        return .{ .index = index };
    }
    const fields = @typeInfo(Color).@"union";
    inline for (fields.field_names, fields.field_types) |name, field_type| {
        if (field_type == void and std.ascii.eqlIgnoreCase(token, name)) {
            return @unionInit(Color, name, {});
        }
    }
    return null;
}

test "nested styles restore the outer scope" {
    var buffer: [256]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try render(&writer, .truecolor, "a[bold red on black]b[#ff6644]c[/]d[/BOLD  red on black]e");
    try std.testing.expectEqualStrings(
        "a\x1b[1;31;40mb\x1b[0m\x1b[1;38;2;255;102;68;40mc\x1b[0m\x1b[1;31;40md\x1b[0me",
        writer.buffered(),
    );
}

test "unknown tags, escaped brackets, and terminal controls are handled as literal text" {
    var buffer: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try render(&writer, .none, "\x1b[2J[[bold][bold]b[/italic]c[/] [unknown] [color(256)] [/]");
    try std.testing.expectEqualStrings("[2J[bold]b[/italic]c [unknown] [color(256)] [/]", writer.buffered());
}

test "unclosed styles reset at the end of the input" {
    var buffer: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try render(&writer, .ansi256, "[bold][not bold color(123)]text");
    try std.testing.expectEqualStrings("\x1b[1m\x1b[0m\x1b[38;5;123mtext\x1b[0m", writer.buffered());
}

test "excessive nesting remains literal and resets the active style" {
    const tags: [max_depth][6]u8 = @splat("[bold]".*);
    const input = std.mem.asBytes(&tags).* ++ "[red]literal[/red]";
    var buffer: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try render(&writer, .ansi16, input);
    try std.testing.expectEqualStrings("\x1b[1m[red]literal[/red]\x1b[0m", writer.buffered());
}
