//! Bounded diagnostic formatting for Zig values.
const std = @import("std");
const Context = @import("context.zig").Context;
const Style = @import("style.zig").Style;
const Error = std.Io.Writer.Error;

const depth_limit = 5;
const items_limit = 12;
const values_limit = 96;
const string_limit = 80;

const number_style: Style = .{ .fg = .yellow };
const keyword_style: Style = .{ .fg = .magenta };
const name_style: Style = .{ .fg = .cyan };
const string_style: Style = .{ .fg = .green };
const muted_style: Style = .{ .dim = true };

/// Pretty-print a value with two-space indentation and a final line feed.
/// Slices and string literals are read within their declared bounds.
/// Other pointers display their type without being dereferenced.
pub fn render(ctx: Context, value: anytype) Error!void {
    var printer: Printer = .{ .ctx = ctx };
    try printer.value(value, 0);
    try ctx.writer.writeByte('\n');
}

const Printer = struct {
    ctx: Context,
    remaining: usize = values_limit,

    fn value(self: *Printer, item: anytype, depth: usize) Error!void {
        if (depth >= depth_limit or self.remaining == 0) return self.ellipsis();
        self.remaining -= 1;

        const T = @TypeOf(item);
        switch (@typeInfo(T)) {
            .@"struct" => |info| try self.fields(item, info, depth),
            .array => |info| if (info.child == u8) try self.string(&item) else try self.list(&item, depth),
            .pointer => |info| {
                const attrs = info.attrs;
                if (attrs.@"volatile" or attrs.@"allowzero" or (attrs.@"addrspace" orelse .generic) != .generic) return self.typeName(T);
                switch (info.size) {
                    .slice => if (info.child == u8) try self.string(item) else try self.list(item, depth),
                    .one => switch (@typeInfo(info.child)) {
                        .array => |array| if (attrs.@"const" and array.child == u8 and array.sentinel() == 0) {
                            try self.string(item);
                        } else try self.typeName(T),
                        else => try self.typeName(T),
                    },
                    else => try self.typeName(T),
                }
            },
            .int, .comptime_int => try self.formatted(number_style, "{d}", .{item}),
            .float, .comptime_float => try self.formatted(number_style, "{}", .{item}),
            .bool => try self.ctx.styled(if (item) "true" else "false", keyword_style),
            .null => try self.ctx.styled("null", keyword_style),
            .void => try self.ctx.styled("void", keyword_style),
            .type => try self.typeName(item),
            .optional => if (item) |payload| try self.value(payload, depth) else try self.ctx.styled("null", keyword_style),
            .error_union => if (item) |payload| try self.value(payload, depth) else |err| try self.value(err, depth),
            .error_set => try self.identifier(keyword_style, "error.", @errorName(item), ""),
            .enum_literal => try self.identifier(name_style, ".", @tagName(item), ""),
            .@"enum" => if (std.enums.tagName(T, item)) |name| {
                try self.identifier(name_style, ".", name, "");
            } else try self.formatted(name_style, "@fromBackingInt({d})", .{@backingInt(item)}),
            .@"union" => |info| if (info.tag_type != null) {
                switch (item) {
                    inline else => |payload, tag| {
                        try self.identifier(name_style, ".", @tagName(tag), "");
                        if (@TypeOf(payload) != void) {
                            try self.ctx.writer.writeByte('(');
                            try self.value(payload, depth + 1);
                            try self.ctx.writer.writeByte(')');
                        }
                    },
                }
            } else try self.typeName(T),
            else => try self.typeName(T),
        }
    }

    fn fields(self: *Printer, item: anytype, comptime info: std.lang.Type.Struct, depth: usize) Error!void {
        const writer = self.ctx.writer;
        try writer.writeByte('{');
        var written: usize = 0;
        inline for (info.field_names[0..@min(info.field_names.len, items_limit)]) |name| {
            if (self.remaining > 0) {
                try self.newline(depth + 1);
                if (!info.is_tuple) try self.identifier(name_style, ".", name, " = ");
                try self.value(@field(item, name), depth + 1);
                try writer.writeByte(',');
                written += 1;
            }
        }
        try self.endContainer(written < info.field_names.len, info.field_names.len, depth, '}');
    }

    fn list(self: *Printer, items: anytype, depth: usize) Error!void {
        const writer = self.ctx.writer;
        try writer.writeByte('[');
        var written: usize = 0;
        while (written < @min(items.len, items_limit) and self.remaining > 0) : (written += 1) {
            try self.newline(depth + 1);
            try self.value(items[written], depth + 1);
            try writer.writeByte(',');
        }
        try self.endContainer(written < items.len, items.len, depth, ']');
    }

    fn endContainer(self: *Printer, truncated: bool, len: usize, depth: usize, closing: u8) Error!void {
        if (truncated) {
            try self.newline(depth + 1);
            try self.ellipsis();
        }
        if (len != 0) try self.newline(depth);
        try self.ctx.writer.writeByte(closing);
    }

    fn newline(self: *Printer, depth: usize) Error!void {
        try self.ctx.writer.writeByte('\n');
        try self.ctx.writer.splatByteAll(' ', depth * 2);
    }

    fn ellipsis(self: *Printer) Error!void {
        try self.ctx.styled("...", muted_style);
    }

    fn string(self: *Printer, bytes: []const u8) Error!void {
        const writer = self.ctx.writer;
        try string_style.start(writer, self.ctx.mode);
        try writer.writeByte('"');
        try escape(writer, bytes[0..@min(bytes.len, string_limit)]);
        try writer.writeByte('"');
        try string_style.end(writer, self.ctx.mode);
        if (bytes.len > string_limit) try self.ellipsis();
    }

    fn typeName(self: *Printer, comptime T: type) Error!void {
        const writer = self.ctx.writer;
        try muted_style.start(writer, self.ctx.mode);
        try writer.writeByte('<');
        try escape(writer, @typeName(T));
        try writer.writeByte('>');
        try muted_style.end(writer, self.ctx.mode);
    }

    fn identifier(self: *Printer, style: Style, prefix: []const u8, name: []const u8, suffix: []const u8) Error!void {
        const writer = self.ctx.writer;
        try style.start(writer, self.ctx.mode);
        try writer.writeAll(prefix);
        if (std.zig.isValidId(name)) {
            try writer.writeAll(name);
        } else {
            try writer.writeAll("@\"");
            try escape(writer, name);
            try writer.writeByte('"');
        }
        try writer.writeAll(suffix);
        try style.end(writer, self.ctx.mode);
    }

    fn formatted(self: *Printer, style: Style, comptime format: []const u8, args: anytype) Error!void {
        try style.start(self.ctx.writer, self.ctx.mode);
        try self.ctx.writer.print(format, args);
        try style.end(self.ctx.writer, self.ctx.mode);
    }
};

fn escape(writer: *std.Io.Writer, bytes: []const u8) Error!void {
    // Zig's string escaping preserves most UTF-8 encoded C1 controls.
    var start: usize = 0;
    for (bytes, 0..) |byte, index| {
        if (byte != 0xc2 or index + 1 == bytes.len or bytes[index + 1] < 0x80 or bytes[index + 1] > 0x9f) continue;
        try std.zig.stringEscape(bytes[start..index], writer);
        try writer.print("\\xc2\\x{x}", .{bytes[index + 1]});
        start = index + 2;
    }
    try std.zig.stringEscape(bytes[start..], writer);
}

test "nested values and escaped strings" {
    var buffer: [256]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    const items: []const ?i8 = &.{ 4, null };
    try render(.{ .writer = &writer }, .{ .items = items, .label = "a\x1b\u{9b}\n", .active = true, .status = .ok });
    try std.testing.expectEqualStrings(
        "{\n  .items = [\n    4,\n    null,\n  ],\n  .label = \"a\\x1b\\xc2\\x9b\\n\",\n  .active = true,\n  .status = .ok,\n}\n",
        writer.buffered(),
    );
}

test "large collections are truncated and ordinary pointers show their type" {
    var buffer: [256]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    var number: i32 = 1;
    const values: [100]*i32 = @splat(&number);
    try render(.{ .writer = &writer }, values);
    try std.testing.expectEqual(items_limit, std.mem.count(u8, writer.buffered(), "<*i32>"));
    try std.testing.expect(std.mem.endsWith(u8, writer.buffered(), "  ...\n]\n"));
}

test "terminal mode styles primitive values" {
    var buffer: [64]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try render(.{ .writer = &writer, .mode = .ansi16 }, false);
    try std.testing.expectEqualStrings("\x1b[35mfalse\x1b[0m\n", writer.buffered());
}
