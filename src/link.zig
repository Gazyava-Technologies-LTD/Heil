//! OSC 8 links for interactive terminals, with readable plain-text fallback.
const std = @import("std");
const Context = @import("context.zig").Context;
const Style = @import("style.zig").Style;

fn allowed(target: []const u8) bool {
    if (target.len > 2048) return false;
    // The target goes straight into an escape sequence. Only printable ASCII
    // URLs without spaces are eligible. Other URLs remain visible as text.
    for (target) |c| if (c < 0x21 or c > 0x7e) return false;
    const uri = std.Uri.parse(target) catch return false;
    const host = uri.host orelse return false;
    return !host.isEmpty() and
        (std.ascii.eqlIgnoreCase(uri.scheme, "https") or std.ascii.eqlIgnoreCase(uri.scheme, "http"));
}

pub fn render(ctx: Context, label: []const u8, target: []const u8, base: Style) std.Io.Writer.Error!void {
    const clickable = ctx.interactive and ctx.mode != .none and allowed(target);
    var style = base;
    style.fg = .blue;
    style.underline = true;
    const caption = if (label.len == 0) target else label;
    if (clickable) try ctx.writer.print("\x1b]8;;{s}\x1b\\", .{target});
    try ctx.styled(caption, style);
    if (clickable) {
        try ctx.writer.writeAll("\x1b]8;;\x1b\\");
    } else if (target.len > 0 and !std.mem.eql(u8, caption, target)) {
        try ctx.text(" (");
        try ctx.text(target);
        try ctx.text(")");
    }
}

test "link targets are visible on pipes and clickable in an interactive terminal" {
    var buf: [256]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buf);
    var out: Context = .{ .writer = &writer };
    try out.link("Zig", "https://ziglang.org/");
    try std.testing.expectEqualStrings("Zig (https://ziglang.org/)", writer.buffered());
    writer.end = 0;
    out.mode = .ansi16;
    out.interactive = true;
    try out.link("Zig", "https://ziglang.org/");
    try std.testing.expectEqualStrings("\x1b]8;;https://ziglang.org/\x1b\\\x1b[4;34mZig\x1b[0m\x1b]8;;\x1b\\", writer.buffered());
}

test "malformed and non-web URLs never open terminal links" {
    const invalid = [_][]const u8{
        "file:///etc/hosts", "javascript:void(0)", "http://",                 "https://abc\x1b\\\x07",
        "https://abc\u{9c}", "https://a\n/b",      "https://example.org/a b",
    };
    for (invalid) |url| {
        var buf: [256]u8 = undefined;
        var writer = std.Io.Writer.fixed(&buf);
        const out: Context = .{ .writer = &writer, .interactive = true, .mode = .truecolor };
        try out.link("tag", url);
        try std.testing.expect(std.mem.find(u8, writer.buffered(), "\x1b]") == null);
        try std.testing.expect(std.mem.findScalar(u8, writer.buffered(), 7) == null);
    }
}
