//! Heil formats terminal output through a caller-owned std.Io.Writer.
//! Use Console.detect for stdout/stderr, or construct Console directly for
//! capture, tests, and explicit color or width settings.

pub const Console = @import("context.zig").Context;
pub const Alignment = @import("context.zig").Alignment;
pub const Color = @import("style.zig").Color;
pub const ColorMode = @import("style.zig").ColorMode;
pub const Style = @import("style.zig").Style;
pub const Panel = @import("panel.zig").Panel;
pub const Rule = @import("panel.zig").Rule;
pub const Column = @import("table.zig").Column;
pub const Table = @import("table.zig").Table;
pub const Columns = @import("columns.zig").Columns;
pub const JsonError = @import("json.zig").Error;
pub const MultiProgress = @import("progress.zig").MultiProgress;
pub const Progress = @import("progress.zig").Progress;
pub const Live = @import("progress.zig").Live;
pub const Node = @import("tree.zig").Node;
pub const Syntax = @import("syntax.zig").Syntax;

/// Approximate the number of terminal cells on the widest plain text line.
pub const width = @import("width.zig").width;
/// Measure inline markup, excluding formatting tags.
pub const markupWidth = @import("markup.zig").width;
/// Return a borrowed prefix that fits on one line within a cell budget.
pub const prefix = @import("width.zig").prefix;

test {
    _ = @import("context.zig");
    _ = @import("terminal.zig");
    _ = @import("markup.zig");
    _ = @import("panel.zig");
    _ = @import("table.zig");
    _ = @import("progress.zig");
    _ = @import("tree.zig");
    _ = @import("syntax.zig");
    _ = @import("columns.zig");
    _ = @import("link.zig");
    _ = @import("markdown.zig");
    _ = @import("json.zig");
    _ = @import("inspect.zig");
}

test "the same document renders with and without ANSI formatting" {
    const std = @import("std");
    var plain_buf: [1024]u8 = undefined;
    var color_buf: [4096]u8 = undefined;
    var raw = std.Io.Writer.fixed(&plain_buf);
    var ansi = std.Io.Writer.fixed(&color_buf);
    const outputs = [_]Console{
        .{ .writer = &raw, .width = 28 },
        .{ .writer = &ansi, .width = 28, .mode = .truecolor },
    };
    for (outputs) |out| {
        try out.print("[bold]Zig [#ff6644]build[/][/]");
        try out.panel(.{ .body = "готово", .title = "✓" });
        try out.table(.{
            .columns = &.{.{ .header = "Name", .style = .{ .fg = .green } }},
            .rows = &.{&.{"東京"}},
        });
        try out.progress(.{ .completed = 1, .total = 2 });
        try out.inspect(.{ .success = true });
        try out.log(.info, "saved");
    }
    try std.testing.expect(ansi.end > raw.end);
    try std.testing.expect(std.mem.findScalar(u8, raw.buffered(), 0x1b) == null);
    var visible: [1024]u8 = undefined;
    var stripped = std.Io.Writer.fixed(&visible);
    var bytes: []const u8 = ansi.buffered();
    while (std.mem.findScalar(u8, bytes, 0x1b)) |i| {
        try stripped.writeAll(bytes[0..i]);
        try std.testing.expect(bytes[i + 1] == '[');
        const end = std.mem.findScalarPos(u8, bytes, i + 2, 'm') orelse return error.MissingSGR;
        bytes = bytes[end + 1 ..];
    }
    try stripped.writeAll(bytes);
    try std.testing.expectEqualStrings(raw.buffered(), stripped.buffered());
}
