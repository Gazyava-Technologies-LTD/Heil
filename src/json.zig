//! Validated, source-preserving JSON formatting and highlighting.
const std = @import("std");
const Context = @import("context.zig").Context;
const Style = @import("style.zig").Style;

pub const Error = std.Io.Writer.Error || error{ InvalidJson, TooDeep };

const max_depth = 64;
const whitespace = " \t\r\n";
const key_style: Style = .{ .fg = .cyan };
const string_style: Style = .{ .fg = .green };
const number_style: Style = .{ .fg = .yellow };
const constant_style: Style = .{ .fg = .magenta };

/// Validate a single UTF-8 JSON value, then write it with two-space indentation
/// and a final line feed. Up to 64 nested objects or arrays are accepted.
/// Preserve number spellings and string escapes, with raw DEL and C1 control
/// characters rewritten as JSON escapes for safe display.
pub fn render(ctx: Context, input: []const u8) Error!void {
    try scan(input, null);
    try scan(input, ctx);
}

fn scan(input: []const u8, ctx: ?Context) Error!void {
    // The scanner uses one bit per nesting level. Leave room for array growth.
    const stack_bytes = (max_depth + 7) / 8;
    var stack_buffer: [std.ArrayList(u8).growCapacity(stack_bytes)]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&stack_buffer);
    var scanner = std.json.Scanner.initCompleteInput(fixed.allocator(), input);
    defer scanner.deinit();
    scanner.ensureTotalStackCapacity(max_depth) catch return error.TooDeep;

    var position: std.json.Diagnostics = .{};
    if (ctx != null) scanner.enableDiagnostics(&position);
    var previous_end: usize = 0;
    var previous_was_open = false;

    while (true) {
        const kind = scanner.peekNextTokenType() catch return error.InvalidJson;
        if (kind == .end_of_document) break;
        const opens = kind == .object_begin or kind == .array_begin;
        const closes = kind == .object_end or kind == .array_end;
        if (opens and scanner.stackHeight() >= max_depth) return error.TooDeep;

        const start: usize = if (ctx != null) @intCast(position.getByteOffset()) else 0;
        try consume(&scanner);

        if (ctx) |out| {
            const end: usize = @intCast(position.getByteOffset());
            const separator = std.mem.trim(u8, input[previous_end..start], whitespace);
            const depth = scanner.stackHeight() - @as(usize, @intFromBool(opens));
            if (separator.len != 0) {
                switch (separator[0]) {
                    ':' => try out.writer.writeAll(": "),
                    ',' => {
                        try out.writer.writeByte(',');
                        try newline(out, depth);
                    },
                    else => unreachable,
                }
            } else if (closes != previous_was_open) {
                // An opening delimiter immediately followed by its close stays inline.
                try newline(out, depth);
            }

            const source = input[start..end];
            switch (kind) {
                .string => {
                    const following = std.mem.trimStart(u8, input[end..], whitespace);
                    const is_key = following.len != 0 and following[0] == ':';
                    try writeString(out, source, if (is_key) key_style else string_style);
                },
                .number => try out.styled(source, number_style),
                .true, .false, .null => try out.styled(source, constant_style),
                else => try out.writer.writeAll(source),
            }
            previous_end = end;
            previous_was_open = opens;
        }
    }

    if (ctx) |out| try out.writer.writeByte('\n');
}

fn consume(scanner: *std.json.Scanner) Error!void {
    // Escaped strings can produce multiple tokens. Their original spelling is
    // available from the source range after consuming the final string token.
    while (true) {
        switch (scanner.next() catch return error.InvalidJson) {
            .partial_string,
            .partial_string_escaped_1,
            .partial_string_escaped_2,
            .partial_string_escaped_3,
            .partial_string_escaped_4,
            => continue,
            else => return,
        }
    }
}

fn newline(ctx: Context, depth: usize) std.Io.Writer.Error!void {
    try ctx.writer.writeByte('\n');
    try ctx.writer.splatByteAll(' ', depth * 2);
}

fn writeString(ctx: Context, source: []const u8, style: Style) std.Io.Writer.Error!void {
    const writer = ctx.writer;
    try style.start(writer, ctx.mode);
    var start: usize = 0;
    for (source, 0..) |byte, index| {
        const control = switch (byte) {
            0x7f => byte,
            0xc2 => c1: {
                if (index + 1 == source.len) continue;
                const next = source[index + 1];
                if (next < 0x80 or next > 0x9f) continue;
                break :c1 next;
            },
            else => continue,
        };
        try writer.writeAll(source[start..index]);
        try writer.print("\\u00{x}", .{control});
        start = index + if (byte == 0xc2) @as(usize, 2) else 1;
    }
    try writer.writeAll(source[start..]);
    try style.end(writer, ctx.mode);
}

test "indent JSON without changing number or string spellings" {
    var buffer: [512]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try render(.{ .writer = &writer }, "\t{ \"\\u0061\": [ {}, -0, 9007199254740993123, 5.1200E+20000, true, null, \"雪\\r\\\"\\uD83D\\uDE00\" ], \"b\": [] }\r\n");
    try std.testing.expectEqualStrings(
        \\{
        \\  "\u0061": [
        \\    {},
        \\    -0,
        \\    9007199254740993123,
        \\    5.1200E+20000,
        \\    true,
        \\    null,
        \\    "雪\r\"\uD83D\uDE00"
        \\  ],
        \\  "b": []
        \\}
        \\
    , writer.buffered());
}

test "invalid documents do not write partial output" {
    const invalid = [_][]const u8{
        "",            "  ",       "[1,]",    "{\"a\":0,}", "{\"a\" 0}",      "{\"a\":}", "[\"ok\"}", "[0] true",
        "01",          "-",        "1.",      "1e+",        "+1",             "NaN",      "\"\\q\"",  "\"\\uD800\"",
        "\"bad\xff\"", "\"\x1b\"", "// null", "{a:1}",      "\xef\xbb\xbf{}",
    };
    for (invalid) |input| {
        var buffer: [32]u8 = undefined;
        var writer = std.Io.Writer.fixed(&buffer);
        try writer.writeAll("prefix");
        try std.testing.expectError(error.InvalidJson, render(.{ .writer = &writer }, input));
        try std.testing.expectEqualStrings("prefix", writer.buffered());
    }
}

test "bounded nesting rejects a document before writing" {
    const opens: [max_depth]u8 = @splat('[');
    const closes: [max_depth]u8 = @splat(']');
    const accepted = opens ++ closes;
    const rejected = opens ++ "[]" ++ closes;
    var discard = std.Io.Writer.Discarding.init(&.{});
    try render(.{ .writer = &discard.writer }, &accepted);

    var buffer: [32]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try std.testing.expectError(error.TooDeep, render(.{ .writer = &writer }, rejected));
    try std.testing.expectEqualStrings("", writer.buffered());
}

test "JSON highlights tokens and escapes raw terminal controls" {
    var buffer: [256]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try render(.{ .writer = &writer, .mode = .ansi16 }, "{\"a\":\"\u{9b}\x7f\",\"b\":1,\"c\":false}");
    try std.testing.expectEqualStrings(
        "{\n  \x1b[36m\"a\"\x1b[0m: \x1b[32m\"\\u009b\\u007f\"\x1b[0m,\n" ++
            "  \x1b[36m\"b\"\x1b[0m: \x1b[33m1\x1b[0m,\n" ++
            "  \x1b[36m\"c\"\x1b[0m: \x1b[35mfalse\x1b[0m\n}\n",
        writer.buffered(),
    );
    var tiny: [1]u8 = undefined;
    var constrained = std.Io.Writer.fixed(&tiny);
    try std.testing.expectError(error.WriteFailed, render(.{ .writer = &constrained }, "true"));
}
