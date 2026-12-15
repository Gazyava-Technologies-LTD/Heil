//! Rounded terminal tables with width-aware, multiline cells.
const std = @import("std");
const context = @import("context.zig");
const display = @import("width.zig");
const Style = @import("style.zig").Style;
const Context = context.Context;
const Alignment = context.Alignment;

pub const Column = struct {
    header: []const u8,
    alignment: Alignment = .left,
    style: Style = .{},
    /// Interpret bracketed markup only in this column's data cells.
    markup: bool = false,
};

pub const Table = struct {
    columns: []const Column,
    /// Missing cells are empty. Cells beyond the column list are ignored.
    rows: []const []const []const u8 = &.{},
    header_style: Style = .{ .bold = true },
    border_style: Style = .{ .dim = true },
};

const Rule = struct {
    left: []const u8,
    join: []const u8,
    right: []const u8,
};

const Box = struct {
    horizontal: []const u8,
    vertical: []const u8,
    top: Rule,
    divider: Rule,
    bottom: Rule,
};

const rounded_box = Box{
    .horizontal = "─",
    .vertical = "│",
    .top = .{ .left = "╭", .join = "┬", .right = "╮" },
    .divider = .{ .left = "├", .join = "┼", .right = "┤" },
    .bottom = .{ .left = "╰", .join = "┴", .right = "╯" },
};

const ascii_rule = Rule{ .left = "+", .join = "+", .right = "+" };
const ascii_box = Box{
    .horizontal = "-",
    .vertical = "|",
    .top = ascii_rule,
    .divider = ascii_rule,
    .bottom = ascii_rule,
};

// Reuse measurements and line iterators for typical tables. Wider tables
// can still render by computing later columns as needed.
const cache_size = 64;

const Layout = struct {
    table: Table,
    count: usize,
    padding: usize,
    extra_budget: usize,
    extra_requested: u128 = 0,
    cached_widths: [cache_size]usize = undefined,

    fn init(table: Table, limit: usize, framed: bool) Layout {
        const count = if (framed) @min(table.columns.len, (limit - 1) / 2) else 1;
        const padding: usize = @intFromBool(framed and count <= (limit - 1) / 4);
        const border_cells = if (framed) count + 1 else 0;
        var layout = Layout{
            .table = table,
            .count = count,
            .padding = padding,
            .extra_budget = limit - border_cells - count * (1 + 2 * padding),
        };
        for (0..count) |column| {
            const natural = naturalWidth(table, column);
            if (column < cache_size) layout.cached_widths[column] = natural;
            layout.extra_requested += natural - 1;
        }
        return layout;
    }

    fn widths(layout: *const Layout) Widths {
        return .{
            .layout = layout,
            .remaining_budget = layout.extra_budget,
            .remaining_requested = layout.extra_requested,
        };
    }
};

const Widths = struct {
    layout: *const Layout,
    remaining_budget: usize,
    remaining_requested: u128,

    fn take(self: *Widths, column: usize) usize {
        const natural = if (column < cache_size)
            self.layout.cached_widths[column]
        else
            naturalWidth(self.layout.table, column);
        const requested = natural - 1;
        // Reserve one cell per visible column and distribute the remaining
        // space in proportion to how much room each column can use.
        const extra: usize = if (self.remaining_requested <= self.remaining_budget)
            requested
        else
            @intCast(@as(u128, requested) * self.remaining_budget / self.remaining_requested);
        self.remaining_budget -= extra;
        self.remaining_requested -= requested;
        return 1 + extra;
    }
};

fn naturalWidth(table: Table, column: usize) usize {
    var natural = @max(1, display.width(table.columns[column].header));
    for (table.rows) |row| {
        if (column >= row.len) continue;
        const cells = if (table.columns[column].markup)
            @import("markup.zig").lineWidth(row[column])
        else
            display.width(row[column]);
        natural = @max(natural, cells);
    }
    return natural;
}

fn rowCell(table: Table, row: ?[]const []const u8, column: usize) []const u8 {
    const cells = row orelse return table.columns[column].header;
    return if (column < cells.len) cells[column] else "";
}

fn lineAt(cell: []const u8, index: usize) []const u8 {
    var lines = std.mem.splitScalar(u8, cell, '\n');
    for (0..index) |_| _ = lines.next() orelse return "";
    return lines.next() orelse "";
}

fn renderRule(ctx: Context, layout: *const Layout, box: Box, rule: Rule) std.Io.Writer.Error!void {
    const style = layout.table.border_style;
    var widths = layout.widths();
    try ctx.styled(rule.left, style);
    for (0..layout.count) |column| {
        if (column != 0) try ctx.styled(rule.join, style);
        try ctx.repeat(box.horizontal, widths.take(column) + 2 * layout.padding, style);
    }
    try ctx.styled(rule.right, style);
    try ctx.writer.writeByte('\n');
}

fn renderRow(ctx: Context, layout: *const Layout, vertical: []const u8, row: ?[]const []const u8) std.Io.Writer.Error!void {
    var height: usize = 1;
    var iterators: [cache_size]std.mem.SplitIterator(u8, .scalar) = undefined;
    for (0..layout.count) |column| {
        const cell = rowCell(layout.table, row, column);
        height = @max(height, 1 + std.mem.countScalar(u8, cell, '\n'));
        if (column < cache_size) iterators[column] = std.mem.splitScalar(u8, cell, '\n');
    }

    for (0..height) |line_index| {
        var widths = layout.widths();
        if (vertical.len != 0) try ctx.styled(vertical, layout.table.border_style);
        for (layout.table.columns[0..layout.count], 0..) |column, index| {
            const line = if (index < cache_size)
                iterators[index].next() orelse ""
            else
                lineAt(rowCell(layout.table, row, index), line_index);
            const style = if (row == null) layout.table.header_style else column.style;
            if (layout.padding != 0) try ctx.repeat(" ", layout.padding, style);
            const cells = widths.take(index);
            if (row != null and column.markup) {
                try ctx.markupCell(line, cells, column.alignment, style);
            } else {
                try ctx.cell(line, cells, column.alignment, style);
            }
            if (layout.padding != 0) try ctx.repeat(" ", layout.padding, style);
            if (vertical.len != 0) try ctx.styled(vertical, layout.table.border_style);
        }
        try ctx.writer.writeByte('\n');
    }
}

/// Fit the table to ctx.width. In narrow layouts, remove padding before
/// hiding rightmost columns. Widths of one or two show the first column
/// without a frame. A zero width or zero columns produces no output.
pub fn render(ctx: Context, table: Table) std.Io.Writer.Error!void {
    if (ctx.width == 0 or table.columns.len == 0) return;

    const framed = ctx.width >= 3;
    const box = if (ctx.ascii) ascii_box else rounded_box;
    const layout = Layout.init(table, ctx.width, framed);
    const vertical = if (framed) box.vertical else "";
    if (framed) try renderRule(ctx, &layout, box, box.top);
    try renderRow(ctx, &layout, vertical, null);
    if (framed and table.rows.len != 0) try renderRule(ctx, &layout, box, box.divider);
    for (table.rows) |row| try renderRow(ctx, &layout, vertical, row);
    if (framed) try renderRule(ctx, &layout, box, box.bottom);
}

test "rounded table aligns multiline and irregular rows" {
    var buffer: [1024]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try render(.{ .writer = &writer, .mode = .none, .width = 80, .ascii = false }, .{
        .columns = &.{
            .{ .header = "Name" },
            .{ .header = "Qty", .alignment = .right },
            .{ .header = "Yes", .alignment = .center },
        },
        .rows = &.{
            &.{ "界\ngo", "7", "x" },
            &.{ "a", "12", "yes", "ignored" },
            &.{"b"},
        },
    });
    try std.testing.expectEqualStrings(
        "╭──────┬─────┬─────╮\n" ++
            "│ Name │ Qty │ Yes │\n" ++
            "├──────┼─────┼─────┤\n" ++
            "│ 界   │   7 │  x  │\n" ++
            "│ go   │     │     │\n" ++
            "│ a    │  12 │ yes │\n" ++
            "│ b    │     │     │\n" ++
            "╰──────┴─────┴─────╯\n",
        writer.buffered(),
    );
}

test "narrow tables fit every line in unicode and ASCII modes" {
    var buffer: [1024]u8 = undefined;
    const table = Table{
        .columns = &.{ .{ .header = "Item" }, .{ .header = "Value" } },
        .rows = &.{&.{ "界界界", "ABCD" }},
    };
    for ([_]bool{ false, true }) |ascii| {
        for (0..23) |limit| {
            var writer = std.Io.Writer.fixed(&buffer);
            try render(.{ .writer = &writer, .mode = .none, .width = limit, .ascii = ascii }, table);
            const output = writer.buffered();
            if (limit == 0) {
                try std.testing.expectEqual(@as(usize, 0), output.len);
                continue;
            }
            try std.testing.expect(std.mem.endsWith(u8, output, "\n"));
            const expected = @min(limit, 18);
            var lines = std.mem.splitScalar(u8, output[0 .. output.len - 1], '\n');
            if (limit == 5) try std.testing.expectEqualStrings(if (ascii) "+-+-+" else "╭─┬─╮", lines.peek().?);
            while (lines.next()) |line| try std.testing.expectEqual(expected, display.width(line));
        }
    }
}

test "table renders columns beyond its measurement cache" {
    var buffer: [2048]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    var columns: [cache_size + 1]Column = @splat(.{ .header = "x" });
    columns[cache_size].header = "last\nline";
    try render(.{ .writer = &writer, .mode = .none, .width = 400, .ascii = true }, .{ .columns = &columns });
    try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), "| last |\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), "| line |\n") != null);
}
