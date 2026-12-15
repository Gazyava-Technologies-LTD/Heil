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

const Span = struct { text: []const u8, style: Style };

/// The parser borrows the input. Empty runs preserve consecutive tag changes.
const Parser = struct {
    rest: []const u8,
    active: Style = .{},
    scopes: [max_depth]Scope = undefined,
    depth: usize = 0,

    fn next(self: *Parser) ?Span {
        const text = self.rest;
        if (text.len == 0) return null;
        const current = self.active;
        var cursor: usize = 0;
        while (std.mem.findScalarPos(u8, text, cursor, '[')) |opening| {
            cursor = opening + 1;
            if (cursor == text.len) break;
            if (text[cursor] == '[') {
                self.rest = text[cursor + 1 ..];
                return .{ .text = text[0..cursor], .style = current };
            }
            const closing = std.mem.findAnyPos(u8, text, cursor, "[]") orelse break;
            if (text[closing] == '[') {
                cursor = closing;
                continue;
            }

            const name = std.mem.trim(u8, text[cursor..closing], whitespace);
            cursor = closing + 1;
            if (name.len == 0) continue;
            if (name[0] == '/') {
                if (self.depth == 0) continue;
                const scope = self.scopes[self.depth - 1];
                const closing_name = std.mem.trimStart(u8, name[1..], whitespace);
                if (closing_name.len > 0 and !namesMatch(closing_name, scope.name)) continue;
                self.depth -= 1;
                self.active = scope.previous;
            } else {
                const child = parseStyle(name, current) orelse continue;
                if (self.depth == self.scopes.len) break;
                self.scopes[self.depth] = .{ .name = name, .previous = current };
                self.depth += 1;
                self.active = child;
            }
            self.rest = text[cursor..];
            return .{ .text = text[0..opening], .style = current };
        }
        self.rest = "";
        return .{ .text = text, .style = current };
    }
};

/// Apply bracketed styles, close them with `[/]` or the matching named tag,
/// and write `[[` as `[`. Unrecognized and unmatched tags are literal text.
/// If an opening tag exceeds 64 levels, the remaining input is written literally.
pub fn render(writer: *std.Io.Writer, mode: style.ColorMode, text: []const u8) std.Io.Writer.Error!void {
    var parser: Parser = .{ .rest = text };
    while (parser.next()) |span| {
        try plain.write(writer, span.text);
        if (!std.meta.eql(span.style, parser.active)) {
            try span.style.end(writer, mode);
            try parser.active.start(writer, mode);
        }
    }
    try parser.active.end(writer, mode);
}

const display = @import("width.zig");
const context = @import("context.zig");

/// Measure the visible columns printed by Console.markup, including
/// style scopes that cross literal line feeds.
pub fn width(text: []const u8) usize {
    var line = Line.init(text, .{});
    var widest: usize = 0;
    var current: usize = 0;
    while (line.hasText()) {
        if (line.pending.text[0] == '\n') {
            line.advance(1);
            widest = @max(widest, current);
            current = 0;
        } else current += display.nextCluster(&line).cells;
    }
    return @max(widest, current);
}

/// A panel and a table treat explicit lines as separate markup documents.
pub fn lineWidth(text: []const u8) usize {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var widest: usize = 0;
    while (lines.next()) |line| widest = @max(widest, width(line));
    return widest;
}

/// A logical line of markup can occupy multiple rows of a panel. Look ahead
/// on a copy to decide the wrap point before emitting padding and ANSI styles.
pub const Line = struct {
    parser: Parser,
    pending: Span = .{ .text = "", .style = .{} },
    base: Style,

    pub fn init(text: []const u8, base: Style) Line {
        return .{ .parser = .{ .rest = text, .active = base }, .base = base };
    }

    pub fn literal(text: []const u8, base: Style) Line {
        var line = init("", base);
        line.pending = .{ .text = text, .style = base };
        return line;
    }

    fn hasText(self: *Line) bool {
        while (self.pending.text.len == 0) self.pending = self.parser.next() orelse return false;
        return true;
    }

    pub fn peek(self: *Line) []const u8 {
        return if (self.hasText()) self.pending.text else "";
    }

    pub fn advance(self: *Line, n: usize) void {
        self.pending.text = self.pending.text[n..];
    }

    const Fit = struct {
        bytes: usize = 0,
        cells: usize = 0,
        clipped: bool = false,
    };

    fn measure(self: *const Line, limit: usize, behavior: enum { wrap, clip, prefix }) Fit {
        var scan = self.*;
        var fit: Fit = .{};
        var at_space: ?Fit = null;
        while (scan.hasText()) {
            const text = scan.pending.text;
            if (behavior == .wrap and text[0] == ' ' and fit.cells != 0) at_space = fit;
            const glyph = display.nextCluster(&scan);
            if (glyph.cells > limit - fit.cells) {
                if (behavior == .wrap) {
                    if (at_space) |boundary| return boundary;
                    // A two-cell glyph cannot fit a one-cell line.
                    if (fit.cells == 0) return .{ .bytes = fit.bytes + glyph.len, .cells = 1, .clipped = true };
                } else if (behavior == .clip) {
                    var prefix_fit = self.measure(limit - 1, .prefix);
                    prefix_fit.cells += 1;
                    prefix_fit.clipped = true;
                    return prefix_fit;
                }
                return fit;
            }
            fit.cells += glyph.cells;
            fit.bytes += glyph.len;
        }
        return fit;
    }

    /// Write one row and return whether any wrapped content remains.
    pub fn row(self: *Line, ctx: context.Context, cells: usize, alignment: context.Alignment, wrap: bool) std.Io.Writer.Error!bool {
        if (cells == 0) return false;
        const fit = self.measure(cells, if (wrap) .wrap else .clip);
        const padding = cells - fit.cells;
        const left = switch (alignment) {
            .left => 0,
            .center => padding / 2,
            .right => padding,
        };
        try ctx.repeat(" ", left, .{});
        var remaining = fit.bytes;
        while (remaining > 0 and self.hasText()) {
            const n = @min(remaining, self.pending.text.len);
            if (!wrap or !fit.clipped) try ctx.styled(self.pending.text[0..n], self.pending.style);
            self.pending.text = self.pending.text[n..];
            remaining -= n;
        }
        if (fit.clipped) try ctx.styled(if (ctx.ascii) "~" else "…", self.base);
        try ctx.repeat(" ", padding - left, .{});
        if (!wrap) return false;
        while (self.hasText() and self.pending.text[0] == ' ') self.pending.text = self.pending.text[1..];
        return self.hasText();
    }
};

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

test "measure markup without counting tags and clip without style leaks" {
    try std.testing.expectEqual(5, width("[red]界[/] [[x\n[bold]ab[/]"));
    try std.testing.expectEqual(9, width("[unknown]"));
    try std.testing.expectEqual(1, width("[red]x\ny[/]"));
    try std.testing.expectEqual(4, lineWidth("[red]x\ny[/]"));
    try std.testing.expectEqual(0, width("[bold][/bold]"));
    var buf: [256]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buf);
    const out: context.Context = .{ .writer = &writer, .mode = .ansi16 };
    try out.markupCell("[bold]ab[red]界[/]c[/]", 4, .right, .{});
    try out.text("|");
    try out.markupCell("[bold]z[/]", 3, .center, .{ .fg = .green });
    try std.testing.expectEqualStrings(" \x1b[1mab\x1b[0m…| \x1b[1;32mz\x1b[0m ", writer.buffered());
}

test "markup in a panel preserves styles across automatic line breaks" {
    var buf: [512]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buf);
    const out: context.Context = .{ .writer = &writer, .mode = .ansi16, .ascii = true, .width = 9 };
    try out.panel(.{ .body = "[red]one [bold]two[/] abcdef[/]", .markup = true, .border_style = .{} });
    try std.testing.expectEqualStrings(
        "+-------+\n" ++
            "| \x1b[31mone\x1b[0m   |\n" ++
            "| \x1b[1;31mtwo\x1b[0m   |\n" ++
            "| \x1b[31mabcde\x1b[0m |\n" ++
            "| \x1b[31mf\x1b[0m     |\n" ++
            "+-------+\n",
        writer.buffered(),
    );
}

test "markup is opt-in per column and header text stays literal" {
    var buf: [512]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buf);
    const out: context.Context = .{ .writer = &writer, .ascii = true };
    try out.table(.{
        .columns = &.{ .{ .header = "[b]", .markup = true }, .{ .header = "id" } },
        .rows = &.{&.{ "[red]界[/]\n[bold]yes[/]", "[b]x" }},
    });
    try std.testing.expectEqualStrings(
        "+-----+------+\n" ++
            "| [b] | id   |\n" ++
            "+-----+------+\n" ++
            "| 界  | [b]x |\n" ++
            "| yes |      |\n" ++
            "+-----+------+\n",
        writer.buffered(),
    );
}

test "markup stays within the requested width in narrow panels" {
    var buf: [2048]u8 = undefined;
    for (1..22) |limit| {
        var writer = std.Io.Writer.fixed(&buf);
        const out: context.Context = .{ .writer = &writer, .width = limit };
        const input = "[b]Снег [cyan]雪👩‍💻[/][/] [[ok]";
        try out.panel(.{ .body = input, .markup = true });
        try out.panel(.{ .body = input, .markup = true, .wrap = false });
        try out.panel(.{ .body = input, .markup = true, .expand = false });
        try std.testing.expect(display.width(writer.buffered()) <= limit);
        try std.testing.expect(std.unicode.utf8ValidateSlice(writer.buffered()));
    }
}

test "tag boundaries do not split visible clusters" {
    const examples = [_][]const u8{ "❤[red]️[/]", "👩[red]‍💻[/]", "🇺[red]🇸[/]" };
    for (examples) |source| {
        try std.testing.expectEqual(2, width(source));
        var buf: [128]u8 = undefined;
        var writer = std.Io.Writer.fixed(&buf);
        const out: context.Context = .{ .writer = &writer, .width = 3 };
        try out.panel(.{ .body = source, .markup = true });
        try std.testing.expectEqualStrings("╭─╮\n│…│\n╰─╯\n", writer.buffered());
        writer.end = 0;
        try out.markupCell(source, 2, .left, .{});
        try std.testing.expectEqual(2, display.width(writer.buffered()));
    }
}
