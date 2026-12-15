const std = @import("std");
const Context = @import("context.zig").Context;
const Style = @import("style.zig").Style;

pub const Syntax = struct {
    code: []const u8,
    line_numbers: bool = false,
    first_line: usize = 1,
    highlight_line: ?usize = null,
};

const keyword_style: Style = .{ .fg = .magenta, .bold = true };
const type_style: Style = .{ .fg = .cyan };
const string_style: Style = .{ .fg = .green };
const number_style: Style = .{ .fg = .yellow };
const comment_style: Style = .{ .dim = true };
const builtin_style: Style = .{ .fg = .blue };
const plain: Style = .{};

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn contains(words: []const []const u8, word: []const u8) bool {
    for (words) |item| if (std.mem.eql(u8, item, word)) return true;
    return false;
}

fn wordStyle(word: []const u8) Style {
    const types = [_][]const u8{ "anyerror", "bool", "comptime_float", "comptime_int", "f16", "f32", "f64", "f80", "f128", "isize", "noreturn", "type", "usize", "void", "true", "false", "null", "undefined" };
    if (std.zig.Token.getKeyword(word) != null) return keyword_style;
    if (contains(&types, word)) return type_style;
    if (word.len > 1 and (word[0] == 'u' or word[0] == 'i')) {
        for (word[1..]) |c| if (!std.ascii.isDigit(c)) return plain;
        return type_style;
    }
    return plain;
}

fn renderLine(ctx: Context, line: []const u8) std.Io.Writer.Error!void {
    var i: usize = 0;
    while (i < line.len) {
        const start = i;
        const c = line[i];
        var style = plain;
        if (c == '/' and i + 1 < line.len and line[i + 1] == '/') {
            i = line.len;
            style = comment_style;
        } else if (c == '\\' and i + 1 < line.len and line[i + 1] == '\\') {
            i = line.len;
            style = string_style;
        } else if (c == '"' or c == '\'') {
            i += 1;
            while (i < line.len) {
                if (line[i] == '\\' and i + 1 < line.len) {
                    i += 2;
                } else if (line[i] == c) {
                    i += 1;
                    break;
                } else i += 1;
            }
            style = string_style;
        } else if (c == '@' and i + 1 < line.len and (std.ascii.isAlphabetic(line[i + 1]) or line[i + 1] == '_')) {
            i += 2;
            while (i < line.len and isWord(line[i])) : (i += 1) {}
            style = builtin_style;
        } else if (std.ascii.isAlphabetic(c) or c == '_') {
            i += 1;
            while (i < line.len and isWord(line[i])) : (i += 1) {}
            style = wordStyle(line[start..i]);
        } else if (std.ascii.isDigit(c)) {
            i += 1;
            while (i < line.len) {
                const n = line[i];
                if (isWord(n) or (n == '.' and i + 1 < line.len and line[i + 1] != '.')) {
                    i += 1;
                } else if ((n == '+' or n == '-') and i > start and (line[i - 1] == 'e' or line[i - 1] == 'E' or line[i - 1] == 'p' or line[i - 1] == 'P')) {
                    i += 1;
                } else break;
            }
            style = number_style;
        } else {
            i += @import("plain.zig").decode(line[i..]).len;
        }
        try ctx.styled(line[start..i], style);
    }
}

pub fn render(ctx: Context, syntax: Syntax) std.Io.Writer.Error!void {
    var count: usize = 1;
    for (syntax.code, 0..) |c, index| {
        if (c == '\n' and index + 1 < syntax.code.len) count += 1;
    }
    const last = std.math.add(usize, syntax.first_line, count - 1) catch std.math.maxInt(usize);
    var digits: usize = 1;
    var n = last;
    while (n >= 10) : (n /= 10) digits += 1;
    var start: usize = 0;
    var line_no = syntax.first_line;
    while (true) {
        const end = if (std.mem.findScalarPos(u8, syntax.code, start, '\n')) |p| p else syntax.code.len;
        const line = syntax.code[start..end];
        if (syntax.line_numbers) {
            var buf: [32]u8 = undefined;
            const label = std.fmt.bufPrint(&buf, "{d}", .{line_no}) catch unreachable;
            try ctx.cell(label, digits, .right, comment_style);
            try ctx.styled(if (ctx.ascii) " | " else " │ ", comment_style);
        }
        if (syntax.highlight_line != null and syntax.highlight_line.? == line_no) {
            try ctx.styled(if (ctx.ascii) "> " else "▸ ", .{ .fg = .yellow, .bold = true });
        } else if (syntax.highlight_line != null) {
            try ctx.styled("  ", plain);
        }
        try renderLine(ctx, line);
        try ctx.writer.writeAll("\n");
        if (end == syntax.code.len or end + 1 == syntax.code.len) break;
        start = end + 1;
        line_no = std.math.add(usize, line_no, 1) catch std.math.maxInt(usize);
    }
}

test "classify zig words" {
    try std.testing.expectEqualDeep(keyword_style, wordStyle("const"));
    try std.testing.expectEqualDeep(type_style, wordStyle("u128"));
    try std.testing.expectEqualDeep(plain, wordStyle("user"));
}

test "render plain text with UTF-8 and line numbers" {
    var buf: [512]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    const ctx: Context = .{ .writer = &out };
    try render(ctx, .{ .code = "雪 // привет\nconst x = 1;\n" });
    try std.testing.expectEqualStrings("雪 // привет\nconst x = 1;\n", out.buffered());
    out = std.Io.Writer.fixed(&buf);
    try render(ctx, .{ .code = "雪 // привет\nconst x = 1;\n", .line_numbers = true, .first_line = 9, .highlight_line = 10 });
    try std.testing.expectEqualStrings(" 9 │   雪 // привет\n10 │ ▸ const x = 1;\n", out.buffered());
}

test "render ANSI styling and sanitize escapes" {
    var buf: [512]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    try render(.{ .writer = &out, .mode = .ansi16 }, .{ .code = "const x = \"雪\"; // мир" });
    try std.testing.expect(std.mem.find(u8, out.buffered(), "\x1b[1;35mconst\x1b[0m") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "雪") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "мир") != null);
    out = std.Io.Writer.fixed(&buf);
    try render(.{ .writer = &out }, .{ .code = "a\x1b[31m\tb" });
    try std.testing.expectEqualStrings("a[31m b\n", out.buffered());
}
