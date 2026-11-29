const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const raylib = b.dependency("raylib_zig", .{
        .target = target,
        .optimize = optimize,
        .linux_display_backend = .X11,
        .raudio = false,
    });
    const options: std.Build.Module.CreateOptions = .{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    };
    const exe = b.addExecutable(.{ .name = "cinder-court", .root_module = b.createModule(options) });
    if (target.result.os.tag == .windows) exe.subsystem = .Windows;
    const suite = b.addTest(.{ .root_module = b.createModule(options) });
    for ([_]*std.Build.Step.Compile{ exe, suite }) |artifact| {
        artifact.root_module.addImport("raylib", raylib.module("raylib"));
        artifact.linkLibrary(raylib.artifact("raylib"));
    }
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Play Cinder Court").dependOn(&run.step);
    b.step("test", "Run gameplay and engine tests").dependOn(&b.addRunArtifact(suite).step);
    const check = b.step("check", "Type-check the demo and tests");
    check.dependOn(&exe.step);
    check.dependOn(&suite.step);
}
