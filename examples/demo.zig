//! Run with zig build demo -- --help.
const std = @import("std");
const builtin = @import("builtin");
const heil = @import("heil");

pub fn main(init: std.process.Init) !void {
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    var con = try heil.Console.detect(&stdout, init.environ_map);
    var animate = false;
    var show_report = false;

    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--color")) {
            con.mode = .truecolor;
        } else if (std.mem.eql(u8, arg, "--plain")) {
            con.mode = .none;
            con.interactive = false;
        } else if (std.mem.eql(u8, arg, "--ascii")) {
            con.ascii = true;
        } else if (std.mem.eql(u8, arg, "--report")) {
            show_report = true;
        } else if (std.mem.eql(u8, arg, "--live")) {
            animate = true;
        } else if (std.mem.startsWith(u8, arg, "--width=")) {
            const width = try std.fmt.parseInt(u16, arg["--width=".len..], 10);
            if (width == 0) return error.InvalidWidth;
            con.width = width;
        } else if (std.mem.eql(u8, arg, "--target")) {
            try con.text(@tagName(builtin.os.tag) ++ "-" ++ @tagName(builtin.cpu.arch) ++ "\n");
            return con.flush();
        } else if (std.mem.eql(u8, arg, "--help")) {
            try con.text("heil-demo [--color | --plain] [--ascii] [--width=N] [--live] [--report] [--target]\n");
            return con.flush();
        } else return error.UnknownOption;
    }
    con.width = @min(con.width, 72);
    if (show_report) try report(con, init.io, animate) else try gallery(con, init.io, animate);
    try con.flush();
}

fn gallery(con: heil.Console, io: std.Io, animate: bool) !void {
    const mint: heil.Style = .{ .fg = .{ .rgb = .{ 93, 227, 186 } }, .bold = true };
    const blue: heil.Style = .{ .fg = .{ .rgb = .{ 120, 173, 255 } } };
    const quiet: heil.Style = .{ .fg = .{ .rgb = .{ 99, 123, 156 } } };

    if (con.width >= 29) {
        try con.markup("[bold #ffb050]HEIL[/]  [bold]Terminal output for Zig[/]");
    } else try con.cell("HEIL", @min(4, con.width), .left, mint);
    if (con.width >= 45) {
        try con.repeat(" ", con.width - 29 - 12, .{});
        const swatch = if (con.ascii) "##" else "██";
        for ([_][3]u8{
            .{ 255, 176, 80 },  .{ 255, 120, 107 }, .{ 202, 149, 255 },
            .{ 120, 173, 255 }, .{ 102, 213, 246 }, .{ 93, 227, 186 },
        }) |rgb| try con.styled(swatch, .{ .fg = .{ .rgb = rgb } });
    }
    try con.text("\n\n");
    try con.panel(.{
        .title = "Quick start",
        .body = "Write to any std.Io.Writer. No allocator required.",
        .border_style = blue,
        .title_style = .{ .bold = true, .fg = .cyan },
    });
    try con.text("\n");
    if (con.width >= 56) try con.syntax(.{
        .code =
        \\const heil = @import("heil");
        \\const out = try heil.Console.detect(&stdout, env);
        \\try out.print("[bold green]Ready[/] for launch");
        ,
        .line_numbers = true,
        .highlight_line = 3,
    });
    try con.text("\n");
    try con.rule(.{ .title = "Sample build", .style = quiet, .title_style = mint });
    try con.text("\n");
    try con.table(.{
        .columns = &.{
            .{ .header = "Target", .style = blue },
            .{ .header = "Optimize" },
            .{ .header = "Tests", .alignment = .right, .style = mint },
            .{ .header = "Artifact" },
        },
        .rows = &.{
            &.{ "x86_64-linux", "ReleaseFast", "24 / 24", "orbit" },
            &.{ "aarch64-macos", "ReleaseSafe", "24 / 24", "orbit" },
            &.{ "x86_64-windows", "ReleaseSmall", "24 / 24", "orbit.exe" },
        },
        .border_style = quiet,
    });
    try con.text("\n");

    var job: heil.Progress = .{
        .label = "Packaging",
        .completed = 76,
        .total = 100,
        .bar_width = con.width -| 15,
        .fill_style = mint,
        .empty_style = quiet,
        .status_style = mint,
    };
    if (animate) {
        var live = heil.Live.init(con);
        if (con.interactive and con.width > 1) {
            for (0..50) |index| {
                job.completed = index * 2;
                try live.update(job);
                try io.sleep(.fromMilliseconds(24), .awake);
            }
        }
        job.completed = 100;
        try live.finish(job);
    } else try con.progress(job);

    try con.text("\n");
    try con.tree(.{ .label = "zig-out/", .style = blue, .children = &.{
        .{ .label = "bin/", .style = blue, .children = &.{.{ .label = "orbit" }} },
        .{ .label = "LICENSE" },
    } });
    try con.text("\n");
    if (con.width < 28) return;
    try con.log(.info, "Build settings");
    try con.inspect(.{ .target = "native", .optimize = .ReleaseSafe, .strip = false });
}

/// Sample release report. The live variant redraws three independent jobs.
fn report(con: heil.Console, io: std.Io, animate: bool) !void {
    const mint: heil.Style = .{ .fg = .{ .rgb = .{ 93, 227, 186 } }, .bold = true };
    const blue: heil.Style = .{ .fg = .{ .rgb = .{ 120, 173, 255 } } };
    const quiet: heil.Style = .{ .fg = .{ .rgb = .{ 99, 123, 156 } } };
    const amber: heil.Style = .{ .fg = .{ .rgb = .{ 255, 176, 80 } } };
    try con.panel(.{
        .title = "HEIL / sample release",
        .body = "[bold #ffb050]orbit[/] [dim]v1.4.0[/]   [bold]Build and package[/] for [cyan]3 platforms[/]",
        .markup = true,
        .border_style = blue,
        .title_style = mint,
    });
    try con.text("\n");
    try con.table(.{
        .columns = &.{
            .{ .header = "Target", .style = blue },
            .{ .header = "Unit tests", .markup = true },
            .{ .header = "Artifact" },
            .{ .header = "Size", .alignment = .right, .style = amber },
        },
        .rows = &.{
            &.{ "Linux x64", "[green]32 passed[/]", "orbit.tar.gz", "4.1 MB" },
            &.{ "macOS arm64", "[green]32 passed[/]", "orbit.dmg", "5.2 MB" },
            &.{ "Windows x64", "[yellow]1 skipped[/]", "orbit.zip", "4.8 MB" },
        },
        .border_style = quiet,
    });
    try con.text("\n");
    const names = [_][]const u8{ "Linux  ", "macOS  ", "Windows" };
    const colors = [_]heil.Style{ mint, blue, amber };
    var jobs: [names.len]heil.Progress = undefined;
    for (&jobs, names, colors, [_]u64{ 100, 72, 43 }) |*job, name, color, completed| {
        job.* = .{
            .label = name,
            .completed = completed,
            .total = 100,
            .bar_width = con.width -| 14,
            .fill_style = color,
            .empty_style = quiet,
            .status_style = color,
        };
    }
    if (animate) {
        var live = heil.MultiProgress.init(con);
        if (con.interactive and con.width > 1) {
            for (0..60) |frame| {
                for (&jobs, 0..) |*job, i| job.completed = @min(100, (frame * 100) / (30 + 15 * i));
                try live.update(&jobs);
                try io.sleep(.fromMilliseconds(32), .awake);
            }
        }
        for (&jobs) |*job| job.completed = 100;
        try live.finish(&jobs);
    } else for (jobs) |job| try con.progress(job);

    if (con.width < 28) return;
    try con.text("\n");
    try con.rule(.{ .title = "Manifest", .style = quiet, .title_style = mint });
    try con.json(
        \\{"name":"orbit","version":"1.4.0","targets":3,"signed":true}
    );
    try con.text("\n");
    try con.markdown("## Package contents\n");
    try con.columns(.{
        .items = &.{ "bin/", "assets/", "LICENSE", "README.md", "orbit.json" },
        .style = blue,
        .gap = 3,
    });
    if (con.width >= 45) try con.markdown("> Verify **checksums** before installation.");
}
