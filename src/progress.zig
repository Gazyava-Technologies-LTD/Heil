//! Determinate progress bars and indeterminate spinners.
const std = @import("std");
const context = @import("context.zig");
const Context = context.Context;
const Style = @import("style.zig").Style;
const display = @import("width.zig");
const Error = std.Io.Writer.Error;

pub const Progress = struct {
    label: []const u8 = "",
    completed: u64,
    /// A zero total uses completed as the spinner's animation phase.
    total: u64,
    /// Maximum width of the determinate bar, in terminal cells.
    /// A value of zero hides the bar.
    bar_width: usize = 24,
    label_style: Style = .{},
    fill_style: Style = .{ .fg = .green },
    empty_style: Style = .{ .dim = true },
    status_style: Style = .{},
};

/// Write one LF-terminated line fitted to the context width.
pub fn render(ctx: Context, progress: Progress) std.Io.Writer.Error!void {
    try writeLine(ctx, progress, ctx.width);
    try ctx.writer.writeByte('\n');
}

/// Owns the current terminal line from the first update through finish.
pub const Live = struct {
    ctx: Context,

    pub fn init(ctx: Context) Live {
        return .{ .ctx = ctx };
    }

    /// Replace the current terminal line and flush it for immediate display.
    pub fn update(self: *Live, progress: Progress) std.Io.Writer.Error!void {
        if (!self.ctx.interactive or self.ctx.width <= 1) return;
        try self.draw(progress);
        try self.ctx.flush();
    }

    /// Commit the final progress line. Redirected output contains this line only.
    pub fn finish(self: *Live, progress: Progress) std.Io.Writer.Error!void {
        if (self.ctx.interactive and self.ctx.width > 1) {
            try self.draw(progress);
            try self.ctx.writer.writeByte('\n');
        } else {
            var ctx = self.ctx;
            ctx.mode = .none;
            try render(ctx, progress);
        }
        try self.ctx.flush();
    }

    fn draw(self: *Live, progress: Progress) std.Io.Writer.Error!void {
        try self.ctx.writer.writeAll("\r\x1b[2K");
        // Leave the last column empty so the terminal cannot auto-wrap the line.
        try writeLine(self.ctx, progress, self.ctx.width -| 1);
    }
};

/// Displays a block of progress rows starting at the current terminal line.
/// Keep the block within the viewport and reserve this writer for it until
/// finish or clear. Each call consumes its items without retaining the slice.
pub const MultiProgress = struct {
    ctx: Context,
    rows: usize = 0,
    cursor_row: usize = 0,

    pub fn init(ctx: Context) MultiProgress {
        return .{ .ctx = ctx };
    }

    /// Replace the current block and flush it for immediate display.
    /// An empty slice clears the block.
    pub fn update(self: *MultiProgress, items: []const Progress) Error!void {
        if (!self.ctx.interactive or self.ctx.width <= 1) return;
        if (items.len == 0) return self.clear();
        try self.draw(items);
        try self.ctx.flush();
    }

    /// Commit the supplied rows and release the terminal block. Redirected
    /// output receives one plain line per item. An empty slice clears the block.
    pub fn finish(self: *MultiProgress, items: []const Progress) Error!void {
        if (items.len == 0) return self.clear();
        if (self.ctx.interactive and self.ctx.width > 1) {
            try self.draw(items);
            try self.ctx.writer.writeAll("\r\n");
            self.rows = 0;
            self.cursor_row = 0;
        } else {
            var ctx = self.ctx;
            ctx.mode = .none;
            for (items) |item| try render(ctx, item);
        }
        try self.ctx.flush();
    }

    /// Erase the tracked rows and leave the cursor at the start of the block.
    pub fn clear(self: *MultiProgress) Error!void {
        if (self.rows == 0) return;
        try self.draw(&.{});
        try self.ctx.flush();
    }

    fn draw(self: *MultiProgress, items: []const Progress) Error!void {
        const writer = self.ctx.writer;
        try self.moveUp(0);
        for (0..@max(self.rows, items.len)) |row| {
            if (row > 0) {
                // Move inside the old block. Use LF only when adding rows so
                // that the terminal can scroll if the block reaches the bottom.
                try writer.writeAll(if (row < self.rows) "\x1b[B" else "\n");
                self.cursor_row = row;
            }
            self.rows = @max(self.rows, row + 1);
            try writer.writeAll("\r\x1b[2K");
            if (row < items.len) try writeLine(self.ctx, items[row], self.ctx.width -| 1);
        }
        try self.moveUp(items.len -| 1);
        self.rows = items.len;
    }

    fn moveUp(self: *MultiProgress, row: usize) Error!void {
        if (self.cursor_row == row) return;
        try self.ctx.writer.print("\x1b[{d}A", .{self.cursor_row - row});
        self.cursor_row = row;
    }
};

fn writeLine(ctx: Context, progress: Progress, available: usize) std.Io.Writer.Error!void {
    if (available == 0) return;

    const determinate = progress.total != 0;
    const completed = @min(progress.completed, progress.total);
    var status_buffer: [4]u8 = undefined;
    const status = if (determinate) blk: {
        const percentage = scale(completed, progress.total, 100);
        break :blk std.fmt.bufPrint(&status_buffer, "{d}%", .{percentage}) catch unreachable;
    } else spinner(progress.completed, ctx.ascii);
    const status_style = if (determinate) progress.status_style else progress.fill_style;
    const status_width = display.width(status);
    if (status_width > available) {
        const done = if (ctx.ascii) "+" else "✓";
        return ctx.styled(if (completed == progress.total) done else spinner(completed, ctx.ascii), progress.fill_style);
    }

    const label = context.firstLine(progress.label);
    const label_width = display.width(label);
    // Reserve room for 100% so the bar keeps its width as the percentage grows.
    const before_status = available - if (determinate) @min(available, status_buffer.len) else status_width;
    const max_bar_width = before_status -| 1;
    // A long label can use up to half of the space also available to the bar.
    const label_space = if (label_width == 0) 0 else @min(label_width +| 1, max_bar_width / 2);
    const bar_width = if (determinate) @min(progress.bar_width, max_bar_width - label_space) else 0;
    const before_bar = before_status - bar_width - @intFromBool(bar_width > 0);
    const fitted_label = @min(label_width, before_bar -| 1);

    if (fitted_label > 0) {
        try ctx.cell(label, fitted_label, .left, progress.label_style);
        try ctx.writer.writeByte(' ');
    }
    if (bar_width > 0) {
        const filled = scale(completed, progress.total, bar_width);
        if (filled > 0) try ctx.repeat(if (ctx.ascii) "=" else "━", filled, progress.fill_style);
        if (filled < bar_width) try ctx.repeat(if (ctx.ascii) "-" else "─", bar_width - filled, progress.empty_style);
        try ctx.writer.writeByte(' ');
    }
    try ctx.styled(status, status_style);
}

fn scale(completed: u64, total: u64, cells: usize) usize {
    return @intCast(@as(u128, completed) * cells / total);
}

fn spinner(phase: u64, ascii: bool) []const u8 {
    const frames: []const []const u8 = if (ascii) &.{ "|", "/", "-", "\\" } else &.{ "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" };
    return frames[@intCast(phase % frames.len)];
}

test "determinate progress styles the bar and clamps completed work" {
    var buffer: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    const ctx: Context = .{ .writer = &writer, .width = 16, .mode = .ansi16, .ascii = false };
    try render(ctx, .{ .label = "Load", .completed = 1, .total = 2, .bar_width = 4 });
    try std.testing.expectEqualStrings("Load \x1b[32m━━\x1b[0m\x1b[2m──\x1b[0m 50%\n", writer.buffered());

    writer.end = 0;
    try render(ctx, .{ .completed = std.math.maxInt(u64), .total = std.math.maxInt(u64) - 1, .bar_width = 2 });
    try std.testing.expectEqualStrings("\x1b[32m━━\x1b[0m 100%\n", writer.buffered());

    writer.end = 0;
    try render(ctx, .{ .completed = std.math.maxInt(u64) - 1, .total = std.math.maxInt(u64), .bar_width = 2 });
    try std.testing.expectEqualStrings("\x1b[32m━\x1b[0m\x1b[2m─\x1b[0m 99%\n", writer.buffered());
}

test "indeterminate progress follows the phase and uses the first label line" {
    var buffer: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    const ctx: Context = .{ .writer = &writer, .width = 12, .mode = .none, .ascii = true };
    try render(ctx, .{ .label = "Wait\nsecond", .completed = 1, .total = 0 });
    try render(ctx, .{ .label = "Wait", .completed = std.math.maxInt(u64), .total = 0 });
    try std.testing.expectEqualStrings("Wait /\nWait \\\n", writer.buffered());
}

test "long labels and narrow progress stay within the context width" {
    var buffer: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    for (0..20) |columns| {
        writer.end = 0;
        const ctx: Context = .{ .writer = &writer, .width = columns, .mode = .none, .ascii = false };
        try render(ctx, .{ .label = "界界界界界界", .completed = 123, .total = 123 });
        const output = writer.buffered();
        try std.testing.expectEqual(@as(usize, 1), std.mem.countScalar(u8, output, '\n'));
        try std.testing.expect(output[output.len - 1] == '\n');
        try std.testing.expect(display.width(output) <= columns);
        if (columns >= 4) try std.testing.expect(std.mem.endsWith(u8, output, "100%\n"));
    }
}

test "interactive live updates clear the line and reserve the last column" {
    var buffer: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    var live = Live.init(.{ .writer = &writer, .width = 8, .mode = .none, .ascii = true, .interactive = true });
    try live.update(.{ .completed = 1, .total = 2 });
    try live.finish(.{ .completed = 2, .total = 2 });
    try std.testing.expectEqualStrings("\r\x1b[2K=- 50%\r\x1b[2K== 100%\n", writer.buffered());
}

test "redirected live updates write only the final line without control sequences" {
    var buffer: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    var live = Live.init(.{ .writer = &writer, .width = 8, .mode = .ansi16, .ascii = true, .interactive = false });
    try live.update(.{ .completed = 1, .total = 2 });
    try std.testing.expectEqualStrings("", writer.buffered());
    try live.finish(.{ .completed = 2, .total = 2 });
    try std.testing.expectEqualStrings("=== 100%\n", writer.buffered());
}

test "interactive live updates flush their writer" {
    var buffer: [128]u8 = undefined;
    var sink = std.Io.Writer.Discarding.init(&buffer);
    var live = Live.init(.{ .writer = &sink.writer, .interactive = true });
    try live.update(.{ .completed = 1, .total = 2, .bar_width = 0 });
    try std.testing.expectEqual(@as(u64, 8), sink.count);
    try live.finish(.{ .completed = 2, .total = 2, .bar_width = 0 });
    try std.testing.expectEqual(@as(u64, 18), sink.count);
}

test "very large requested bars propagate bounded writer errors" {
    var buffer: [8]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    const ctx: Context = .{ .writer = &writer, .width = std.math.maxInt(usize) };
    try std.testing.expectError(error.WriteFailed, render(ctx, .{
        .completed = 1,
        .total = 1,
        .bar_width = std.math.maxInt(usize),
    }));
}

test "one column terminals retain the final status without redrawing" {
    var buf: [64]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buf);
    var live = Live.init(.{ .writer = &writer, .interactive = true, .width = 1 });
    try live.update(.{ .completed = 1, .total = 2 });
    try live.finish(.{ .completed = 2, .total = 2 });
    try std.testing.expectEqualStrings("✓\n", writer.buffered());
}

test "multi progress grows, updates and shrinks within its terminal block" {
    var buffer: [256]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    var multi = MultiProgress.init(.{ .writer = &writer, .interactive = true, .ascii = true });
    const build: Progress = .{ .label = "Build", .completed = 1, .total = 2, .bar_width = 0 };
    var scan: Progress = .{ .label = "Scan", .completed = 1, .total = 0 };

    try writer.writeAll("Header\n");
    try multi.update(&.{build});
    try std.testing.expectEqualStrings("Header\n\r\x1b[2KBuild 50%", writer.buffered());

    writer.end = 0;
    try multi.update(&.{ build, scan });
    try std.testing.expectEqualStrings("\r\x1b[2KBuild 50%\n\r\x1b[2KScan /", writer.buffered());

    writer.end = 0;
    scan.completed += 1;
    try multi.update(&.{ build, scan });
    try std.testing.expectEqualStrings("\x1b[1A\r\x1b[2KBuild 50%\x1b[B\r\x1b[2KScan -", writer.buffered());

    writer.end = 0;
    try multi.update(&.{build});
    try std.testing.expectEqualStrings("\x1b[1A\r\x1b[2KBuild 50%\x1b[B\r\x1b[2K\x1b[1A", writer.buffered());

    writer.end = 0;
    try multi.finish(&.{ build, scan });
    try multi.clear();
    try std.testing.expectEqualStrings("\r\x1b[2KBuild 50%\n\r\x1b[2KScan -\r\n", writer.buffered());
}

test "multi progress can clear and finish early without adding lines" {
    var buffer: [256]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    var multi = MultiProgress.init(.{ .writer = &writer, .interactive = true, .ascii = true });
    const item: Progress = .{ .completed = 1, .total = 0 };
    try multi.clear();
    try multi.finish(&.{});
    try std.testing.expectEqualStrings("", writer.buffered());

    try multi.update(&.{ item, item });
    writer.end = 0;
    try multi.clear();
    try multi.clear();
    try std.testing.expectEqualStrings("\x1b[1A\r\x1b[2K\x1b[B\r\x1b[2K\x1b[1A", writer.buffered());

    writer.end = 0;
    try multi.update(&.{item});
    try multi.finish(&.{});
    try std.testing.expectEqualStrings("\r\x1b[2K/\r\x1b[2K", writer.buffered());

    writer.end = 0;
    try multi.finish(&.{item});
    try std.testing.expectEqualStrings("\r\x1b[2K/\r\n", writer.buffered());
}

test "redirected multi progress writes only its final items without ANSI" {
    var buffer: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    var multi = MultiProgress.init(.{ .writer = &writer, .mode = .ansi16, .ascii = true });
    const build: Progress = .{ .label = "Build", .completed = 2, .total = 2, .bar_width = 2 };
    const scan: Progress = .{ .label = "Scan", .completed = 1, .total = 0 };
    try multi.update(&.{build});
    try multi.update(&.{ build, scan });
    try multi.clear();
    try multi.finish(&.{});
    try std.testing.expectEqualStrings("", writer.buffered());

    try multi.finish(&.{ scan, build });
    try std.testing.expectEqualStrings("Scan /\nBuild == 100%\n", writer.buffered());
}

test "multi progress fits narrow terminals and flushes redraws" {
    var buffer: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    var narrow = MultiProgress.init(.{ .writer = &writer, .width = 2, .interactive = true, .ascii = true });
    const item: Progress = .{ .label = "Wide name", .completed = 2, .total = 2 };
    try narrow.update(&.{ item, item });
    try std.testing.expectEqualStrings("\r\x1b[2K+\n\r\x1b[2K+", writer.buffered());

    writer.end = 0;
    var single_column = MultiProgress.init(.{ .writer = &writer, .width = 1, .interactive = true, .ascii = true });
    try single_column.update(&.{ item, item });
    try single_column.finish(&.{ item, item });
    try std.testing.expectEqualStrings("+\n+\n", writer.buffered());

    var sink = std.Io.Writer.Discarding.init(&buffer);
    var multi = MultiProgress.init(.{ .writer = &sink.writer, .interactive = true, .ascii = true });
    try multi.update(&.{ item, item });
    try std.testing.expectEqual(@as(usize, 0), sink.writer.end);
    const count = sink.count;
    try multi.clear();
    try std.testing.expectEqual(@as(usize, 0), sink.writer.end);
    try std.testing.expect(sink.count > count);
}

test "multi progress can clear after a row fails to render" {
    var buffer: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(buffer[0..12]);
    var multi = MultiProgress.init(.{ .writer = &writer, .interactive = true, .ascii = true });
    const item: Progress = .{ .completed = 1, .total = 0 };
    try std.testing.expectError(error.WriteFailed, multi.update(&.{ item, item }));
    try std.testing.expectEqualStrings("\r\x1b[2K/\n\r\x1b[2K", writer.buffered());

    writer = .fixed(&buffer);
    try multi.clear();
    try std.testing.expectEqualStrings("\x1b[1A\r\x1b[2K\x1b[B\r\x1b[2K\x1b[1A", writer.buffered());
}
