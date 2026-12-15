//! Terminal colors and Select Graphic Rendition (SGR) styles.
const std = @import("std");

pub const ColorMode = enum { none, ansi16, ansi256, truecolor };

pub const Color = union(enum) {
    black,
    red,
    green,
    yellow,
    blue,
    magenta,
    cyan,
    white,
    bright_black,
    bright_red,
    bright_green,
    bright_yellow,
    bright_blue,
    bright_magenta,
    bright_cyan,
    bright_white,
    /// Red, green, and blue channels in that order.
    rgb: [3]u8,
    /// An index in the xterm 256-color palette.
    index: u8,

    fn write(self: Color, params: *Parameters, mode: ColorMode, background: bool) std.Io.Writer.Error!void {
        switch (self) {
            .rgb => |rgb| switch (mode) {
                .none => {},
                .ansi16 => try params.named(nearestAnsi16(rgb), background),
                .ansi256 => try params.indexed(nearestAnsi256(rgb), background),
                .truecolor => try params.add("{d};2;{d};{d};{d}", .{
                    extendedCode(background), rgb[0], rgb[1], rgb[2],
                }),
            },
            .index => |index| switch (mode) {
                .none => {},
                .ansi16 => try params.named(if (index < 16) index else nearestAnsi16(indexRgb(index)), background),
                .ansi256, .truecolor => try params.indexed(index, background),
            },
            else => try params.named(@backingInt(std.meta.activeTag(self)), background),
        }
    }
};

pub const Style = struct {
    fg: ?Color = null,
    bg: ?Color = null,
    bold: bool = false,
    dim: bool = false,
    italic: bool = false,
    underline: bool = false,
    blink: bool = false,
    reverse: bool = false,
    conceal: bool = false,
    strikethrough: bool = false,

    /// Apply this style to subsequent terminal output.
    pub fn start(self: Style, writer: *std.Io.Writer, mode: ColorMode) std.Io.Writer.Error!void {
        if (mode == .none) return;

        var params: Parameters = .{ .writer = writer };
        if (self.bold) try params.add("1", .{});
        if (self.dim) try params.add("2", .{});
        if (self.italic) try params.add("3", .{});
        if (self.underline) try params.add("4", .{});
        if (self.blink) try params.add("5", .{});
        if (self.reverse) try params.add("7", .{});
        if (self.conceal) try params.add("8", .{});
        if (self.strikethrough) try params.add("9", .{});
        if (self.fg) |fg| try fg.write(&params, mode, false);
        if (self.bg) |bg| try bg.write(&params, mode, true);
        if (params.started) try writer.writeByte('m');
    }

    /// Reset terminal formatting if this style applied any SGR parameters.
    pub fn end(self: Style, writer: *std.Io.Writer, mode: ColorMode) std.Io.Writer.Error!void {
        if (mode != .none and !std.meta.eql(self, Style{})) try writer.writeAll("\x1b[0m");
    }
};

const Parameters = struct {
    writer: *std.Io.Writer,
    started: bool = false,

    fn add(self: *Parameters, comptime format: []const u8, args: anytype) std.Io.Writer.Error!void {
        try self.writer.writeAll(if (self.started) ";" else "\x1b[");
        self.started = true;
        try self.writer.print(format, args);
    }

    fn named(self: *Parameters, index: u8, background: bool) std.Io.Writer.Error!void {
        const foreground_code: u8 = if (index < 8) 30 + index else 90 + index - 8;
        try self.add("{d}", .{foreground_code + if (background) @as(u8, 10) else 0});
    }

    fn indexed(self: *Parameters, index: u8, background: bool) std.Io.Writer.Error!void {
        try self.add("{d};5;{d}", .{ extendedCode(background), index });
    }
};

fn extendedCode(background: bool) u8 {
    return if (background) 48 else 38;
}

const ansi16_palette: [16][3]u8 = .{
    .{ 0, 0, 0 },       .{ 205, 0, 0 },   .{ 0, 205, 0 },   .{ 205, 205, 0 },
    .{ 0, 0, 238 },     .{ 205, 0, 205 }, .{ 0, 205, 205 }, .{ 229, 229, 229 },
    .{ 127, 127, 127 }, .{ 255, 0, 0 },   .{ 0, 255, 0 },   .{ 255, 255, 0 },
    .{ 92, 92, 255 },   .{ 255, 0, 255 }, .{ 0, 255, 255 }, .{ 255, 255, 255 },
};

const cube_levels = [6]u8{ 0, 95, 135, 175, 215, 255 };

fn indexRgb(index: u8) [3]u8 {
    if (index < 16) return ansi16_palette[index];
    if (index >= 232) return @splat(8 + 10 * (index - 232));

    const cube = index - 16;
    return .{ cube_levels[cube / 36], cube_levels[cube / 6 % 6], cube_levels[cube % 6] };
}

fn nearestAnsi16(rgb: [3]u8) u8 {
    var best: u8 = 0;
    var best_distance = distance(rgb, ansi16_palette[0]);
    for (ansi16_palette[1..], 1..) |candidate, index| {
        const candidate_distance = distance(rgb, candidate);
        if (candidate_distance < best_distance) {
            best_distance = candidate_distance;
            best = @intCast(index);
        }
    }
    return best;
}

fn nearestAnsi256(rgb: [3]u8) u8 {
    const cube_index = 16 + 36 * nearestCubeLevel(rgb[0]) + 6 * nearestCubeLevel(rgb[1]) + nearestCubeLevel(rgb[2]);
    // The closest grayscale entry is the one nearest to the mean of the three channels.
    const mean = (@as(u16, rgb[0]) + rgb[1] + rgb[2] + 1) / 3;
    const gray_index: u8 = 232 + @as(u8, @intCast((std.math.clamp(mean, 8, 238) - 3) / 10));
    return if (distance(rgb, indexRgb(gray_index)) < distance(rgb, indexRgb(cube_index))) gray_index else cube_index;
}

fn nearestCubeLevel(channel: u8) u8 {
    // The initial gap is wider than the 40-step gaps from 95 onward.
    if (channel <= 47) return 0;
    if (channel <= 115) return 1;
    return 2 + (channel - 116) / 40;
}

fn distance(a: [3]u8, b: [3]u8) u32 {
    var result: u32 = 0;
    for (a, b) |a_channel, b_channel| {
        const delta = @as(i32, a_channel) - b_channel;
        result += @intCast(delta * delta);
    }
    return result;
}

test "empty styles and disabled color emit nothing" {
    var buffer: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    const default_style: Style = .{};
    const colorful: Style = .{ .bold = true, .fg = .green };
    try default_style.start(&writer, .truecolor);
    try default_style.end(&writer, .truecolor);
    try colorful.start(&writer, .none);
    try colorful.end(&writer, .none);
    try std.testing.expectEqualStrings("", writer.buffered());
}

test "styles combine attributes with foreground and background colors" {
    var buffer: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    const style: Style = .{ .bold = true, .underline = true, .fg = .bright_magenta, .bg = .blue };
    try style.start(&writer, .ansi16);
    try writer.writeAll("text");
    try style.end(&writer, .ansi16);
    try std.testing.expectEqualStrings("\x1b[1;4;95;44mtext\x1b[0m", writer.buffered());
}

test "colors downsample to the available palette" {
    const style: Style = .{ .fg = .{ .rgb = .{ 255, 0, 0 } }, .bg = .{ .index = 21 } };
    const cases = [_]struct { mode: ColorMode, expected: []const u8 }{
        .{ .mode = .truecolor, .expected = "\x1b[38;2;255;0;0;48;5;21m" },
        .{ .mode = .ansi256, .expected = "\x1b[38;5;196;48;5;21m" },
        .{ .mode = .ansi16, .expected = "\x1b[91;44m" },
    };
    for (cases) |case| {
        var buffer: [128]u8 = undefined;
        var writer = std.Io.Writer.fixed(&buffer);
        try style.start(&writer, case.mode);
        try std.testing.expectEqualStrings(case.expected, writer.buffered());
    }
}

test "RGB gray uses the xterm grayscale ramp" {
    try std.testing.expectEqual(245, nearestAnsi256(.{ 138, 138, 138 }));
}
