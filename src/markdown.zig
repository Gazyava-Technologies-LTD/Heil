//! A small, allocation-free Markdown renderer. Each input line becomes one
//! output line, except code fence markers, which are omitted.
const std = @import("std");
const Context = @import("context.zig").Context;
const Style = @import("style.zig").Style;
const Error = std.Io.Writer.Error;

fn inlineText(ctx: Context, text: []const u8, base: Style) Error!void {
    var i: usize = 0;
    var start: usize = 0;
    while (i < text.len) {
        var end: ?usize = null;
        var after: usize = 0;
        var content_start: usize = 0;
        var style = base;
        var url: ?[]const u8 = null;
        if (std.mem.startsWith(u8, text[i..], "**")) {
            if (std.mem.findPos(u8, text, i + 2, "**")) |j| {
                end = j;
                content_start = i + 2;
                after = j + 2;
                style.bold = true;
            }
        } else if (text[i] == '*' or text[i] == '`') {
            if (std.mem.findScalarPos(u8, text, i + 1, text[i])) |j| {
                end = j;
                content_start = i + 1;
                after = j + 1;
                if (text[i] == '*') style.italic = true else style.fg = .green;
            }
        } else if (text[i] == '[') {
            if (std.mem.findAnyPos(u8, text, i + 1, "[]")) |j| links: {
                if (!std.mem.startsWith(u8, text[j..], "](")) break :links;
                if (std.mem.findScalarPos(u8, text, j + 2, ')')) |k| {
                    const target = text[j + 2 .. k];
                    if (std.mem.startsWith(u8, target, "https://") or std.mem.startsWith(u8, target, "http://")) {
                        end = j;
                        content_start = i + 1;
                        after = k + 1;
                        url = target;
                    }
                }
            }
        }
        if (end) |j| {
            try ctx.styled(text[start..i], base);
            if (url) |target| {
                try @import("link.zig").render(ctx, text[content_start..j], target, style);
            } else try ctx.styled(text[content_start..j], style);
            i = after;
            start = i;
        } else i += 1;
    }
    try ctx.styled(text[start..], base);
}

fn isRule(line: []const u8) bool {
    var marker: u8 = 0;
    var count: usize = 0;
    for (line) |c| {
        if (c == ' ' or c == '\t') continue;
        if (c != '-' and c != '*' and c != '_') return false;
        if (marker == 0) marker = c;
        if (c != marker) return false;
        count += 1;
    }
    return count >= 3;
}

pub fn render(ctx: Context, input: []const u8) Error!void {
    var pos: usize = 0;
    var fenced = false;
    var zig = false;
    while (pos < input.len) {
        const end = std.mem.findScalarPos(u8, input, pos, '\n') orelse input.len;
        var line = input[pos..end];
        if (line.len > 0 and line[line.len - 1] == '\r') line = line[0 .. line.len - 1];
        pos = if (end < input.len) end + 1 else end;
        const trimmed = std.mem.trimStart(u8, line, " ");
        if (std.mem.startsWith(u8, trimmed, "```")) {
            if (fenced) {
                if (std.mem.trim(u8, trimmed[3..], " \t").len == 0) {
                    fenced = false;
                    continue;
                }
            } else {
                fenced = true;
                zig = std.mem.eql(u8, std.mem.trim(u8, trimmed[3..], " \t"), "zig");
                continue;
            }
        }
        if (fenced) {
            if (zig) try ctx.syntax(.{ .code = line }) else {
                try ctx.styled(line, .{ .fg = .green });
                try ctx.text("\n");
            }
            continue;
        }
        if (isRule(trimmed)) {
            try ctx.repeat(if (ctx.ascii) "-" else "─", ctx.width, .{ .dim = true });
            try ctx.text("\n");
            continue;
        }
        var body = line;
        var base: Style = .{};
        var hashes: usize = 0;
        while (hashes < trimmed.len and hashes < 6 and trimmed[hashes] == '#') : (hashes += 1) {}
        if (hashes > 0 and hashes < trimmed.len and trimmed[hashes] == ' ') {
            body = std.mem.trimStart(u8, trimmed[hashes..], " ");
            base = .{ .fg = .cyan, .bold = true };
        } else if (trimmed.len > 0 and trimmed[0] == '>' and (trimmed.len == 1 or trimmed[1] == ' ')) {
            try ctx.styled(if (ctx.ascii) "| " else "│ ", .{ .fg = .cyan });
            body = if (trimmed.len > 1) trimmed[2..] else "";
            base.dim = true;
        } else if (trimmed.len >= 2 and (trimmed[0] == '-' or trimmed[0] == '+' or trimmed[0] == '*') and trimmed[1] == ' ') {
            try ctx.text(line[0 .. line.len - trimmed.len]);
            try ctx.styled(if (ctx.ascii) "* " else "• ", .{ .fg = .cyan });
            body = trimmed[2..];
        } else {
            var digits: usize = 0;
            while (digits < trimmed.len and std.ascii.isDigit(trimmed[digits])) : (digits += 1) {}
            if (digits > 0 and digits + 1 < trimmed.len and trimmed[digits] == '.' and trimmed[digits + 1] == ' ') {
                try ctx.text(line[0 .. line.len - trimmed.len]);
                try ctx.styled(trimmed[0 .. digits + 2], .{ .fg = .cyan });
                body = trimmed[digits + 2 ..];
            }
        }
        try inlineText(ctx, body, base);
        try ctx.text("\n");
    }
}

test "markdown plain output and UTF-8" {
    var buf: [2048]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    try render(.{ .writer = &out, .width = 4, .ascii = true }, "# Привет\r\n- **мир** и *да* `код`\r\n> [сайт](https://ex.test)\r\n---\r\n1. конец");
    try std.testing.expectEqualStrings("Привет\n* мир и да код\n| сайт (https://ex.test)\n----\n1. конец\n", out.buffered());
}

test "code fences and color" {
    var buf: [2048]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    try render(.{ .writer = &out, .mode = .ansi16 }, "```zig\nconst x = 1; // мир\n```\n\n```text\nhello\n```\n");
    try std.testing.expect(std.mem.find(u8, out.buffered(), "\x1b[1;35mconst\x1b[0m") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "мир") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "\n\n\x1b[32mhello\x1b[0m\n") != null);
}

test "unmatched delimiters remain literal and escapes are sanitized" {
    var buf: [256]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    try render(.{ .writer = &out }, "текст *незакрыто \x1b[31m\n");
    try std.testing.expectEqualStrings("текст *незакрыто [31m\n", out.buffered());
}
