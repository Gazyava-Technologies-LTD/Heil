const std = @import("std");
const context = @import("context.zig");
const Context = context.Context;
const Style = @import("style.zig").Style;
const display = @import("width.zig");
const Error = std.Io.Writer.Error;

pub const Rule = struct {
    title: []const u8 = "",
    alignment: context.Alignment = .center,
    style: Style = .{ .dim = true },
    title_style: Style = .{ .bold = true },
};

pub const Panel = struct {
    body: []const u8,
    title: []const u8 = "",
    alignment: context.Alignment = .left,
    style: Style = .{},
    border_style: Style = .{ .fg = .cyan },
    title_style: Style = .{ .bold = true },
    /// Use the full console width. When false, shrink to fit the content.
    expand: bool = true,
    /// Break long lines at spaces, then at cluster boundaries. Disable to clip.
    wrap: bool = true,
};

pub fn rule(ctx: Context, options: Rule) Error!void {
    if (ctx.width == 0) return;
    try divider(ctx, ctx.width, options);
    try ctx.writer.writeByte('\n');
}

fn divider(ctx: Context, width: usize, options: Rule) Error!void {
    const line = if (ctx.ascii) "-" else "─";
    const title = context.firstLine(options.title);
    if (title.len == 0 or width < 3) return ctx.repeat(line, width, options.style);

    const cells = @min(width - 2, display.width(title));
    const remaining = width - cells - 2;
    const left = switch (options.alignment) {
        .left => @min(1, remaining),
        .center => remaining / 2,
        .right => remaining -| 1,
    };
    try ctx.repeat(line, left, options.style);
    try ctx.writer.writeByte(' ');
    try ctx.cell(title, cells, .left, options.title_style);
    try ctx.writer.writeByte(' ');
    try ctx.repeat(line, remaining - left, options.style);
}

pub fn render(ctx: Context, panel: Panel) Error!void {
    if (ctx.width == 0) return;
    const natural = @max(display.width(panel.body), display.width(context.firstLine(panel.title)) +| 2);
    const width = if (panel.expand) ctx.width else @min(ctx.width, natural +| 4);
    const framed = width >= 3;
    const edge: usize = if (width >= 6) 2 else @intFromBool(framed);
    const inner = width - 2 * edge;
    const style = panel.border_style;

    if (framed) {
        try ctx.styled(if (ctx.ascii) "+" else "╭", style);
        try divider(ctx, width - 2, .{
            .title = panel.title,
            .alignment = .left,
            .style = style,
            .title_style = panel.title_style,
        });
        try ctx.styled(if (ctx.ascii) "+" else "╮", style);
        try ctx.writer.writeByte('\n');
    }

    var lines = std.mem.splitScalar(u8, panel.body, '\n');
    while (lines.next()) |line| {
        var rest = line;
        while (true) {
            var part = rest;
            if (panel.wrap) {
                part = display.prefix(rest, inner);
                if (part.len == 0) {
                    // A double-width glyph cannot fit in a one-cell interior.
                    // Consume that cluster and let cell() show an ellipsis.
                    part = display.prefix(rest, 2);
                } else if (part.len < rest.len and rest[part.len] != ' ') {
                    if (std.mem.findScalarLast(u8, part, ' ')) |space| {
                        if (space != 0) part = part[0..space];
                    }
                }
            }
            if (framed) try ctx.styled(if (ctx.ascii) "|" else "│", style);
            if (edge == 2) try ctx.writer.writeByte(' ');
            try ctx.cell(part, inner, panel.alignment, panel.style);
            if (edge == 2) try ctx.writer.writeByte(' ');
            if (framed) try ctx.styled(if (ctx.ascii) "|" else "│", style);
            try ctx.writer.writeByte('\n');
            if (part.len == rest.len) break;
            rest = std.mem.trimStart(u8, rest[part.len..], " ");
            if (rest.len == 0) break;
        }
    }

    if (framed) {
        try ctx.styled(if (ctx.ascii) "+" else "╰", style);
        try ctx.repeat(if (ctx.ascii) "-" else "─", width - 2, style);
        try ctx.styled(if (ctx.ascii) "+" else "╯", style);
        try ctx.writer.writeByte('\n');
    }
}

test "panel wraps words and aligns a wide glyph" {
    var buf: [256]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    const ctx: Context = .{ .writer = &out, .width = 10 };
    try render(ctx, .{ .title = "job", .body = "build here\n雪", .alignment = .center });
    try std.testing.expectEqualStrings(
        "╭─ job ──╮\n" ++
            "│ build  │\n" ++
            "│  here  │\n" ++
            "│   雪   │\n" ++
            "╰────────╯\n",
        out.buffered(),
    );
}

test "rules and panels are bounded even at one column" {
    var buf: [2048]u8 = undefined;
    for (0..24) |width| {
        for ([_]bool{ true, false }) |ascii| {
            var out = std.Io.Writer.fixed(&buf);
            const ctx: Context = .{ .writer = &out, .width = width, .ascii = ascii };
            try rule(ctx, .{ .title = "a long title", .alignment = .right });
            try render(ctx, .{ .title = "hello", .body = "👩‍💻雪 test\n\nе\u{301}" });
            if (width == 0) {
                try std.testing.expectEqual(0, out.end);
                continue;
            }
            var lines = std.mem.splitScalar(u8, out.buffered()[0 .. out.end - 1], '\n');
            while (lines.next()) |line| try std.testing.expectEqual(width, display.width(line));
        }
    }
}

test "ASCII panel can shrink to fit or clip" {
    var buf: [256]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    var ctx: Context = .{ .writer = &out, .ascii = true };
    try render(ctx, .{ .body = "hi", .expand = false });
    ctx.width = 6;
    try render(ctx, .{ .body = "hello", .wrap = false });
    try std.testing.expectEqualStrings("+----+\n| hi |\n+----+\n+----+\n| h~ |\n+----+\n", out.buffered());
}
