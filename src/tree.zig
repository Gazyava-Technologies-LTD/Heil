const std = @import("std");
const context = @import("context.zig");
const Context = context.Context;
const Style = @import("style.zig").Style;
const display = @import("width.zig");

pub const Node = struct {
    label: []const u8,
    style: Style = .{},
    children: []const Node = &.{},
    guide_style: Style = .{ .dim = true },
};

/// One label per line. Stop descending when the guide would fill the line.
/// The depth limit also bounds recursion on cyclic input.
pub fn render(ctx: Context, root: Node) std.Io.Writer.Error!void {
    var last: [64]bool = undefined;
    try branch(ctx, root, &last, 0);
}

fn branch(ctx: Context, node: Node, last: *[64]bool, depth: usize) std.Io.Writer.Error!void {
    const indent = depth * 4;
    if (indent >= ctx.width) return;
    for (last[0..depth], 0..) |is_last, i| {
        const connector: []const u8 = if (i + 1 == depth)
            if (is_last) (if (ctx.ascii) "`-- " else "└── ") else (if (ctx.ascii) "|-- " else "├── ")
        else if (is_last) "    " else if (ctx.ascii) "|   " else "│   ";
        try ctx.styled(connector, node.guide_style);
    }
    const label = context.firstLine(node.label);
    try ctx.cell(label, @min(display.width(label), ctx.width - indent), .left, node.style);
    try ctx.writer.writeByte('\n');
    if (depth == last.len or indent + 4 >= ctx.width) return;
    for (node.children, 0..) |child, i| {
        last[depth] = i + 1 == node.children.len;
        try branch(ctx, child, last, depth + 1);
    }
}

test "tree connects siblings and stops at available columns" {
    var buf: [256]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    const tree = Node{ .label = "src", .children = &.{
        .{ .label = "lib", .children = &.{.{ .label = "root.zig" }} },
        .{ .label = "main.zig" },
    } };
    try render(.{ .writer = &out }, tree);
    try std.testing.expectEqualStrings("src\n├── lib\n│   └── root.zig\n└── main.zig\n", out.buffered());
    out.end = 0;
    try render(.{ .writer = &out, .width = 8, .ascii = true }, tree);
    try std.testing.expectEqualStrings("src\n|-- lib\n`-- mai~\n", out.buffered());
}
