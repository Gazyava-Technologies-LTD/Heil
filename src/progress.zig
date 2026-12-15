//! Determinate progress bars and indeterminate spinners.
const std = @import("std");
const context = @import("context.zig");
const Context = context.Context;
const Style = @import("style.zig").Style;
const display = @import("width.zig");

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
