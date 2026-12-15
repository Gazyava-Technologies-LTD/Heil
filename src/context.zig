const std = @import("std");
const plain = @import("plain.zig");
const display = @import("width.zig");
const Style = @import("style.zig").Style;
const ColorMode = @import("style.zig").ColorMode;
const Error = std.Io.Writer.Error;

pub const Alignment = enum { left, center, right };

/// A small, copyable view of a borrowed writer. The caller owns the buffer
/// and controls flushing. Defaults are suitable for files and in-memory tests.
pub const Context = struct {
    writer: *std.Io.Writer,
    mode: ColorMode = .none,
    width: usize = 80,
    ascii: bool = false,
    interactive: bool = false,

    /// Borrow a file writer and inspect its terminal and environment settings.
    pub fn detect(out: *std.Io.File.Writer, env: *const std.process.Environ.Map) std.Io.Cancelable!Context {
        return @import("terminal.zig").detect(out, env);
    }

    /// Parse trusted markup without appending a newline.
    pub fn markup(self: Context, value: []const u8) Error!void {
        try @import("markup.zig").render(self.writer, self.mode, value);
    }

    /// Parse a line of trusted markup and append a newline.
    pub fn print(self: Context, value: []const u8) Error!void {
        try self.markup(value);
        try self.writer.writeByte('\n');
    }

    pub fn rule(self: Context, options: @import("panel.zig").Rule) Error!void {
        try @import("panel.zig").rule(self, options);
    }

    pub fn panel(self: Context, options: @import("panel.zig").Panel) Error!void {
        try @import("panel.zig").render(self, options);
    }

    pub fn table(self: Context, options: @import("table.zig").Table) Error!void {
        try @import("table.zig").render(self, options);
    }

    /// Link a literal caption to a web URL. Pipes retain the URL in parentheses.
    pub fn link(self: Context, label: []const u8, url: []const u8) Error!void {
        try @import("link.zig").render(self, label, url, .{});
    }

    /// Lay out single-line items in as many columns as will fit.
    pub fn columns(self: Context, options: @import("columns.zig").Columns) Error!void {
        try @import("columns.zig").render(self, options);
    }

    /// Print the supported Markdown subset, including fenced Zig examples.
    pub fn markdown(self: Context, source: []const u8) Error!void {
        try @import("markdown.zig").render(self, source);
    }

    /// Validate one JSON document before emitting its highlighted representation.
    pub fn json(self: Context, source: []const u8) @import("json.zig").Error!void {
        try @import("json.zig").render(self, source);
    }

    pub fn progress(self: Context, options: @import("progress.zig").Progress) Error!void {
        try @import("progress.zig").render(self, options);
    }

    pub fn tree(self: Context, root: @import("tree.zig").Node) Error!void {
        try @import("tree.zig").render(self, root);
    }

    /// Highlight a Zig source snippet, optionally with line numbers.
    pub fn syntax(self: Context, options: @import("syntax.zig").Syntax) Error!void {
        try @import("syntax.zig").render(self, options);
    }

    /// Print a bounded, indented representation of a Zig value.
    pub fn inspect(self: Context, value: anytype) Error!void {
        try @import("inspect.zig").render(self, value);
    }

    /// Write a labeled log entry, keeping continuation lines aligned.
    pub fn log(self: Context, level: std.log.Level, message: []const u8) Error!void {
        const label, const color: @import("style.zig").Color = switch (level) {
            .debug => .{ "DEBUG", .magenta },
            .info => .{ "INFO ", .cyan },
            .warn => .{ "WARN ", .yellow },
            .err => .{ "ERROR", .red },
        };
        try self.styled(label, .{ .fg = color, .bold = true });
        try self.writer.writeAll("  ");
        var lines = std.mem.splitScalar(u8, message, '\n');
        try self.text(lines.first());
        while (lines.next()) |line| {
            try self.writer.writeAll("\n       ");
            try self.text(line);
        }
        try self.writer.writeByte('\n');
    }

    pub fn flush(self: Context) Error!void {
        try self.writer.flush();
    }

    /// Literal text, without interpreting markup or terminal escape sequences.
    pub fn text(self: Context, value: []const u8) Error!void {
        try plain.write(self.writer, value);
    }

    pub fn styled(self: Context, value: []const u8, style: Style) Error!void {
        if (value.len == 0) return;
        try style.start(self.writer, self.mode);
        try self.text(value);
        try style.end(self.writer, self.mode);
    }

    /// Repeat a trusted drawing glyph, setting its style only once.
    pub fn repeat(self: Context, glyph: []const u8, count: usize, style: Style) Error!void {
        if (count == 0 or glyph.len == 0) return;
        // Writer adds the buffered byte count to glyph.len * count.
        if (count > std.math.maxInt(isize) / glyph.len) return error.WriteFailed;
        try style.start(self.writer, self.mode);
        try self.writer.splatBytesAll(glyph, count);
        try style.end(self.writer, self.mode);
    }

    /// Fit trusted inline markup, reserving space only for visible glyphs.
    pub fn markupCell(self: Context, value: []const u8, cells: usize, alignment: Alignment, style: Style) Error!void {
        var line = @import("markup.zig").Line.init(firstLine(value), style);
        _ = try line.row(self, cells, alignment, false);
    }

    /// Fit the first line into exactly `cells` columns, including padding.
    pub fn cell(self: Context, value: []const u8, cells: usize, alignment: Alignment, style: Style) Error!void {
        if (cells == 0) return;
        const line = firstLine(value);
        const natural = display.width(line);
        const clipped = natural > cells;
        const body = if (clipped) display.prefix(line, cells - 1) else line;
        const padding = if (clipped) cells - 1 - display.width(body) else cells - natural;
        const left = switch (alignment) {
            .left => 0,
            .center => padding / 2,
            .right => padding,
        };
        try self.repeat(" ", left, .{});
        try style.start(self.writer, self.mode);
        try self.text(body);
        if (clipped) try self.writer.writeAll(if (self.ascii) "~" else "…");
        try style.end(self.writer, self.mode);
        try self.repeat(" ", padding - left, .{});
    }
};

pub fn firstLine(value: []const u8) []const u8 {
    return value[0 .. std.mem.findScalar(u8, value, '\n') orelse value.len];
}

test "cell padding, truncation, and control characters" {
    var buf: [128]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    const ctx: Context = .{ .writer = &out };
    try ctx.cell("雪\nsecond", 4, .center, .{});
    try ctx.cell("Zig⚡", 3, .right, .{});
    try ctx.cell("abc", 0, .right, .{});
    try ctx.cell("a\t\x1bb", 4, .right, .{});
    try std.testing.expectEqualStrings(" 雪 Zi… a b", out.buffered());
}

test "propagate errors from a bounded writer" {
    var buf: [1]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    const ctx: Context = .{ .writer = &out };
    try std.testing.expectError(error.WriteFailed, ctx.styled("abc", .{}));
}

test "public print, literal log and markup share a writer" {
    var buf: [128]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    const ctx: Context = .{ .writer = &out };
    try ctx.markup("[b]starting[/] ");
    try ctx.print("[green]now[/]");
    try ctx.log(.warn, "[bold]literal\nsecond");
    try std.testing.expectEqualStrings("starting now\nWARN   [bold]literal\n       second\n", out.buffered());
}

test "cell fitting accounts for sanitization before measuring" {
    var buf: [128]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    const ctx: Context = .{ .writer = &out, .width = 1 };
    const value = "☎\x1b\u{fe0f}";
    try ctx.panel(.{ .body = value });
    try ctx.table(.{ .columns = &.{.{ .header = value }} });
    try std.testing.expectEqualStrings("…\n…\n", out.buffered());
}
