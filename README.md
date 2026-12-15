# Heil

Terminal formatting for **Zig 0.17.1**, inspired by [Rich](https://github.com/Textualize/rich). Write styled text, tables, Markdown, JSON, progress bars and diagnostics to any `std.Io.Writer`. The library has no external dependencies and needs no allocator.

![Heil demo showing a titled panel, highlighted Zig code, a sample build matrix and a progress bar](docs/preview.png)

## Run the gallery

```sh
zig build demo -- --live
zig build demo -- --report --live
zig build demo -- --color --width=56
zig build demo -- --plain --ascii --width=40
zig build test
```

[The gallery](examples/demo.zig) uses sample data. Add `--live` to watch the packaging step update in place. Redirect it to a file and only the final progress line is written.

## Native builds and releases

[GitHub Actions](https://github.com/Gazyava-Technologies-LTD/Heil/actions/workflows/ci.yml) builds, tests and runs the demo on native x86-64 and ARM64 runners for Linux, macOS and Windows. Each target uses a baseline CPU instruction set. The executable reports its compiled platform with `heil-demo --target`.

| Platform | x86-64 | ARM64 | Format |
| --- | --- | --- | --- |
| Windows | `windows-x86_64` | `windows-aarch64` | ZIP |
| macOS | `macos-x86_64` (Intel) | `macos-aarch64` (Apple Silicon) | tar.gz |
| Linux | `linux-x86_64` | `linux-aarch64` | tar.gz |

Download an archive from a successful workflow run or the [releases page](https://github.com/Gazyava-Technologies-LTD/Heil/releases). Extract it and run `bin/heil-demo --report --live` (`bin\heil-demo.exe` on Windows). The demo binary works without a Zig installation. The same archive contains the Zig module, build files, examples, documentation and license.

Pull requests, pushes to `main` and manual runs produce build artifacts. Each run verifies all six archives and writes `SHA256SUMS`. Only pushing a version tag matching `build.zig.zon`, such as `v0.2.0`, publishes a GitHub Release. Publication waits for all native tests and archive checks.

## Add Heil to a project

From the directory containing your application's `build.zig.zon`, fetch a pinned revision.

```sh
zig fetch --save=heil https://github.com/Gazyava-Technologies-LTD/Heil/archive/e5920e7394f89d85e6ce5807d5101be37288a5e3.tar.gz
```

If `zig fetch` reports `TooManyHttpRedirects`, download the same source archive and let Zig import it locally. Keep the archive with your project while the dependency URL points to the local file.

```sh
curl -fL https://github.com/Gazyava-Technologies-LTD/Heil/archive/e5920e7394f89d85e6ce5807d5101be37288a5e3.tar.gz -o heil.tar.gz
zig fetch --save=heil ./heil.tar.gz
```

In `build.zig`, add the module to your executable after creating `exe`.

```zig
const heil = b.dependency("heil", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("heil", heil.module("heil"));
```

### First program

```zig
const std = @import("std");
const heil = @import("heil");

pub fn main(init: std.process.Init) !void {
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    const out = try heil.Console.detect(&stdout, init.environ_map);

    try out.print("[bold green]Ready[/] for [#ffb050]Zig[/]");
    try out.panel(.{ .title = "Build", .body = "All checks passed.", .expand = false });
    try out.flush();
}
```

The console borrows the writer. Keep the writer and its buffer alive, then flush when you finish. For a fixed buffer or a custom writer, set the fields directly.

```zig
var bytes: [256]u8 = undefined;
var writer = std.Io.Writer.fixed(&bytes);
const out: heil.Console = .{ .writer = &writer, .width = 32 };
try out.print("[bold]Ready[/]");
try std.testing.expectEqualStrings("Ready\n", writer.buffered());
```

## Text and colors

`print` parses markup and adds a newline. `markup` does the same without the newline. Use `text` and `styled` for literal data, including filenames and user input. Panel bodies and table cells default to literal text. Tree labels and log messages always stay literal.

```zig
try out.print("[bold]Build [green]passed[/][/]");
try out.markup("[#ffd080 on black]warning[/] ");
try out.styled("config[0]", .{ .fg = .{ .index = 39 }, .underline = true });
try out.text("\n");
```

- A style can combine foreground, background after `on`, and attributes such as `bold`, `dim`, `italic`, `underline`, `reverse` and `strikethrough`. Nested tags inherit styles. Use `not bold` to disable an inherited attribute.
- Choose one of the 16 ANSI names, `color(0)` through `color(255)`, or `#RRGGBB`. RGB colors adapt to the selected palette.
- `[/]` closes the innermost style. A matching closing tag such as `[/bold red]` works too. Write `[[` for a literal opening bracket. Unknown tags stay visible. Nesting is limited to 64 scopes.
- Literal text preserves line feeds, converts tabs to a single space, strips other C0/C1 controls and replaces malformed UTF-8 bytes with `�`.

## Layout

```zig
try out.rule(.{ .title = "Jobs" });
try out.table(.{
    .columns = &.{
        .{ .header = "Task", .style = .{ .fg = .cyan } },
        .{ .header = "Count", .alignment = .right },
    },
    .rows = &.{
        &.{ "Compile", "12" },
        &.{ "Test", "240" },
    },
});
try out.tree(.{ .label = "src", .children = &.{
    .{ .label = "main.zig" },
    .{ .label = "root.zig" },
} });
```

Panels wrap at word boundaries by default. Set `.wrap = false` for clipping or `.expand = false` to shrink the box to its content. Tables align multiline cells, shrink columns and hide rightmost columns when even a one-cell column cannot fit. Trees stop at the available width or 64 levels.

`heil.width(text)` estimates the widest plain text line in terminal cells. `heil.prefix(text, cells)` returns a borrowed slice of the first line. They handle common CJK characters, combining marks, flags and joined emoji. Widths vary across terminals and Unicode versions.

### Markup in layouts

Opt in to trusted markup for a panel or individual data columns. Tags carry across automatic word wraps. Each explicit line in a box starts a fresh style scope. Headers and titles stay literal.

```zig
try out.panel(.{
    .title = "Tests",
    .body = "[bold green]Passed[/] on [cyan]all three targets[/]",
    .markup = true,
});
try out.table(.{
    .columns = &.{ .{ .header = "File" }, .{ .header = "State", .markup = true } },
    .rows = &.{&.{ "src/[id].zig", "[green]ready[/]" }},
});
try out.columns(.{ .items = &.{ "src/", "tests/", "LICENSE", "build.zig" }, .gap = 3 });
```

`heil.markupWidth(text)` measures printed markup. `out.markupCell(text, cells, alignment, style)` aligns or clips a styled line. `out.columns` lays out single-line items in a grid, filling rows by default. Set `.column_first = true` to fill down the page.

## Markdown, JSON and links

```zig
try out.markdown("## Build\n- **Compile** the sources\n- Run `zig build test`");
try out.json(
    \\{"name":"orbit","targets":3,"signed":true}
);
try out.link("Zig", "https://ziglang.org/");
try out.text("\n");
```

`markdown` handles ATX headings, list markers, quotes, rules, triple-backtick fences, inline code, bold, italics and HTTP(S) links. Zig fences get syntax highlighting. The parser is line-oriented, preserves long lines and supports one level of inline formatting.

`json` validates the document before writing. It preserves number spellings and string escapes, then indents by two spaces. Malformed input returns `error.InvalidJson`. More than 64 nested objects or arrays returns `error.TooDeep`.

An interactive color console emits OSC 8 links for printable ASCII web URLs up to 2,048 bytes. Other destinations, pipes and plain mode display the URL alongside its caption.

## Progress and diagnostics

```zig
var live = heil.Live.init(out);
try live.update(.{ .label = "Indexing", .completed = 1, .total = 4 });
try live.finish(.{ .label = "Indexing", .completed = 4, .total = 4 });

try out.log(.info, "Index written");
try out.inspect(.{ .files = 4, .cached = true });
try out.syntax(.{ .code = "const limit: u32 = 42;", .line_numbers = true });
```

`Live` flushes each interactive frame and owns the current line until `finish`. Set `.total = 0` and advance `.completed` to animate a spinner. Use `out.progress` for a single snapshot. `inspect` limits recursion and collection sizes. `syntax` is a lightweight Zig highlighter. Both preserve long lines.

### Multiple live tasks

```zig
var group = heil.MultiProgress.init(out);
var tasks = [_]heil.Progress{
    .{ .label = "Build", .completed = 2, .total = 4 },
    .{ .label = "Tests", .completed = 1, .total = 8 },
};
try group.update(&tasks);
for (&tasks) |*task| task.completed = task.total;
try group.finish(&tasks);
```

Pass a new slice on every update to add or remove tasks. `clear()` erases the block. Until `finish()` or `clear()`, reserve the writer for the group and keep the rows within the terminal's visible height. Pipes receive only the final rows, without ANSI codes.

Run `zig build demo -- --report --live` to see the sample release in motion.

![Sample report with three progress bars, JSON and package contents](docs/report.png)

## Terminal detection

`Console.detect` checks the output stream, `TERM`, `COLORTERM`, `NO_COLOR` and `CLICOLOR_FORCE`. A nonempty `NO_COLOR` disables color. A dumb terminal uses ASCII drawing characters. The console uses `COLUMNS`, then the Linux terminal width when available, then 80 columns.

Set `.mode` to `.none`, `.ansi16`, `.ansi256` or `.truecolor` for explicit color control. Set `.interactive = false` to disable cursor movement independently, or `.ascii = true` to switch the drawing characters. See the [public API](src/root.zig) and [console methods](src/context.zig).

[BSD 2-Clause](LICENSE) · Gazyava Technologies LTD.
