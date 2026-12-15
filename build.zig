const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const heil = b.addModule("heil", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const demo = b.addExecutable(.{
        .name = "heil-demo",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/demo.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "heil", .module = heil }},
        }),
    });
    b.installArtifact(demo);

    const run = b.addRunArtifact(demo);
    // Let the gallery detect stdout independently of the build runner's stderr.
    run.color = .manual;
    run.addPassthruArgs();
    b.step("demo", "Show the terminal gallery").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = heil });
    const check = b.step("test", "Run library tests and compile the gallery");
    check.dependOn(&b.addRunArtifact(tests).step);
    check.dependOn(&demo.step);
}
