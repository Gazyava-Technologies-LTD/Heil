const std = @import("std");
const builtin = @import("builtin");
const Context = @import("context.zig").Context;
const ColorMode = @import("style.zig").ColorMode;
const Map = std.process.Environ.Map;

pub fn detect(out: *std.Io.File.Writer, env: *const Map) std.Io.Cancelable!Context {
    const term = env.get("TERM") orelse "";
    const dumb = std.mem.eql(u8, term, "dumb");
    const tty = !dumb and try out.file.isTty(out.io);
    const ansi = tty and try std.Io.Terminal.Mode.detect(out.io, out.file, false, false) == .escape_codes;
    return .{
        .writer = &out.interface,
        .mode = colorMode(ansi, term, env),
        .width = columns(env) orelse (if (tty) windowWidth(out.file) else null) orelse 80,
        .ascii = dumb,
        .interactive = ansi,
    };
}

fn colorMode(ansi: bool, term: []const u8, env: *const Map) ColorMode {
    const no_color = env.get("NO_COLOR") orelse "";
    if (no_color.len != 0) return .none;
    const force = env.get("CLICOLOR_FORCE") orelse "";
    if (!ansi and (force.len == 0 or std.mem.eql(u8, force, "0"))) return .none;

    const hint = env.get("COLORTERM") orelse "";
    if (std.ascii.eqlIgnoreCase(hint, "truecolor") or std.ascii.eqlIgnoreCase(hint, "24bit") or
        std.mem.endsWith(u8, term, "-direct")) return .truecolor;
    if (std.mem.find(u8, term, "256color") != null) return .ansi256;
    return .ansi16;
}

fn columns(env: *const Map) ?usize {
    const value = env.get("COLUMNS") orelse return null;
    const n = std.fmt.parseInt(u16, value, 10) catch return null;
    return if (n > 0) n else null;
}

fn windowWidth(file: std.Io.File) ?usize {
    if (builtin.os.tag != .linux) return null;
    const linux = std.os.linux;
    var size: std.posix.winsize = undefined;
    if (linux.ioctl(file.handle, linux.T.IOCGWINSZ, @intFromPtr(&size)) != 0) return null;
    return if (size.col > 0) size.col else null;
}

test "color detection respects the output stream and user preferences" {
    var env = Map.init(std.testing.allocator);
    defer env.deinit();
    try std.testing.expectEqual(ColorMode.none, colorMode(false, "xterm", &env));
    try std.testing.expectEqual(ColorMode.ansi16, colorMode(true, "xterm", &env));
    try std.testing.expectEqual(ColorMode.ansi256, colorMode(true, "xterm-256color", &env));
    try env.put("COLORTERM", "truecolor");
    try std.testing.expectEqual(ColorMode.truecolor, colorMode(true, "xterm", &env));
    try env.put("CLICOLOR_FORCE", "1");
    try std.testing.expectEqual(ColorMode.truecolor, colorMode(false, "xterm", &env));
    try env.put("NO_COLOR", "1");
    try std.testing.expectEqual(ColorMode.none, colorMode(true, "xterm", &env));
    try env.put("COLUMNS", "0");
    try std.testing.expectEqual(null, columns(&env));
    try env.put("COLUMNS", "54");
    try std.testing.expectEqual(@as(?usize, 54), columns(&env));
}
