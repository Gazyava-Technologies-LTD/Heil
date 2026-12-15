//! Arrange single-line strings in a terminal-width grid.
const std = @import("std");
const context = @import("context.zig");
const display = @import("width.zig");
const Context = context.Context;
const Style = @import("style.zig").Style;

pub const Columns = struct {
    /// Only the first line of each item is displayed.
    items: []const []const u8,
    gap: usize = 2,
    alignment: context.Alignment = .left,
    style: Style = .{},
    /// Fill down each column, with any extra rows in the leftmost columns.
    column_first: bool = false,
};

const cached_columns = 128;

fn itemAt(opts: Columns, count: usize, row: usize, column: usize) []const u8 {
    const index = if (opts.column_first)
        column * (opts.items.len / count) + @min(column, opts.items.len % count) + row
    else
        row * count + column;
    return context.firstLine(opts.items[index]);
}

fn columnWidth(opts: Columns, count: usize, column: usize) usize {
    const rows = opts.items.len / count + @as(usize, @intFromBool(column < opts.items.len % count));
    var width: usize = 1;
    for (0..rows) |row| width = @max(width, display.width(itemAt(opts, count, row, column)));
    return width;
}

fn fit(opts: Columns, limit: usize, widths: *[cached_columns]usize) usize {
    var smallest = limit;
    var largest: usize = 1;
    for (opts.items) |item| {
        const width = @max(1, display.width(context.firstLine(item)));
        smallest = @min(smallest, width);
        largest = @max(largest, width);
    }
    widths[0] = @min(limit, largest);
    if (largest >= limit) return 1;

    // Test only counts that could fit even if all columns were the narrowest item.
    const min_stride = smallest +| opts.gap;
    var count = @min(opts.items.len, 1 + (limit - smallest) / min_stride);
    while (count > 1) : (count -= 1) {
        var space = limit - smallest - (count - 1) * min_stride;
        for (0..count) |column| {
            const width = columnWidth(opts, count, column);
            const extra = width - smallest;
            if (extra > space) break;
            space -= extra;
            if (column < widths.len) widths[column] = width;
        } else return count;
    }
    widths[0] = largest;
    return 1;
}

pub fn render(ctx: Context, opts: Columns) std.Io.Writer.Error!void {
    if (ctx.width == 0 or opts.items.len == 0) return;

    var widths: [cached_columns]usize = undefined;
    const count = fit(opts, ctx.width, &widths);
    const rows = 1 + (opts.items.len - 1) / count;
    const remainder = opts.items.len % count;
    for (0..rows) |row| {
        var used_columns = if (row == rows - 1 and remainder != 0) remainder else count;
        var last_item_width: usize = 0;
        while (used_columns > 0) : (used_columns -= 1) {
            last_item_width = display.width(itemAt(opts, count, row, used_columns - 1));
            if (last_item_width != 0) break;
        }
        for (0..used_columns) |column| {
            const item = itemAt(opts, count, row, column);
            const width = if (column < widths.len) widths[column] else columnWidth(opts, count, column);
            if (column != 0) try ctx.repeat(" ", opts.gap, .{});
            if (column + 1 < used_columns) {
                try ctx.cell(item, width, opts.alignment, opts.style);
                continue;
            }
            // Preserve leading alignment on the last item and omit padding after it.
            const used = if (last_item_width <= width)
                last_item_width
            else
                1 + display.width(display.prefix(item, width - 1));
            const leading = switch (opts.alignment) {
                .left => 0,
                .center => (width - used) / 2,
                .right => width - used,
            };
            try ctx.repeat(" ", leading, .{});
            try ctx.cell(item, used, .left, opts.style);
        }
        try ctx.writer.writeByte('\n');
    }
}

test "columns fit by display width in either order" {
    var buffer: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    const ctx: Context = .{ .writer = &writer, .width = 11 };
    var opts: Columns = .{ .items = &.{ "界", "b", "c", "long", "e", "f" }, .alignment = .right };
    try render(ctx, opts);
    try std.testing.expectEqualStrings("  界  b  c\nlong  e  f\n", writer.buffered());

    writer = .fixed(&buffer);
    opts.column_first = true;
    try render(ctx, opts);
    try std.testing.expectEqualStrings("界     c  e\n b  long  f\n", writer.buffered());

    writer = .fixed(&buffer);
    opts.items = &.{ "a", "b", "c", "d", "e" };
    try render(.{ .writer = &writer, .width = 7 }, opts);
    try std.testing.expectEqualStrings("a  c  e\nb  d\n", writer.buffered());
}

test "columns omit trailing padding and clip long items at narrow widths" {
    var buffer: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    var ctx: Context = .{ .writer = &writer, .width = 11 };
    try render(ctx, .{ .items = &.{ "wide", "long", "q", "x\nignored" }, .gap = 1, .alignment = .center });
    try std.testing.expectEqualStrings("wide long q\n x\n", writer.buffered());

    writer = .fixed(&buffer);
    ctx.width = 2;
    try render(ctx, .{ .items = &.{ "界界", "", "x" } });
    try std.testing.expectEqualStrings("…\n\nx\n", writer.buffered());

    writer = .fixed(&buffer);
    ctx.width = 0;
    try render(ctx, .{ .items = &.{"x"} });
    try std.testing.expectEqualStrings("", writer.buffered());
}
