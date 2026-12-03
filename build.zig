const std = @import("std");
const map_files = @import("src/map_files.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const raylib = b.dependency("raylib_zig", .{
        .target = target,
        .optimize = optimize,
        .linux_display_backend = .X11,
        .raudio = false,
    });
    const root = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "worlds", .module = bundledWorlds(b) },
            .{ .name = "raylib", .module = raylib.module("raylib") },
        },
    });
    root.linkLibrary(raylib.artifact("raylib"));
    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names contain these strings") orelse &.{};
    const exe = addGame(b, root);
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Play Wanderer").dependOn(&run.step);
    b.step("test", "Run gameplay and engine tests").dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = root, .filters = filters })).step);
    // Artifacts whose binary nothing asks for compile with -fno-emit-bin: analysis without LLVM.
    const check = b.step("check", "Type-check the demo and tests");
    check.dependOn(&addGame(b, root).step);
    check.dependOn(&b.addTest(.{ .root_module = root, .filters = filters }).step);
}

fn addGame(b: *std.Build, root: *std.Build.Module) *std.Build.Step.Compile {
    const exe = b.addExecutable(.{ .name = "wanderer", .root_module = root });
    if (root.resolved_target.?.result.os.tag == .windows) exe.subsystem = .Windows;
    // Each Game carries its fog grid by value, and the capture harness keeps several alive.
    exe.stack_size = 64 * 1024 * 1024;
    return exe;
}

// Every worlds/*.world ships embedded, like looks.json: shipping maps as `maps`, test_ fixtures as `fixtures`.
fn bundledWorlds(b: *std.Build) *std.Build.Module {
    const files = b.addWriteFiles();
    var names = std.ArrayList([]const u8).init(b.allocator);
    map_files.appendNames(b.build_root.handle, b.allocator, &names, std.math.maxInt(usize)) catch |err| std.debug.panic("Reading {s}: {s}", .{ map_files.dir_name, @errorName(err) });
    for (names.items) |name| if (name.len > map_files.max_name) std.debug.panic("{s}: map names are at most {d} bytes", .{ name, map_files.max_name });
    map_files.sortNames(names.items);
    var source = std.ArrayList(u8).init(b.allocator);
    source.appendSlice("const Map = struct { name: []const u8, text: []const u8 };\n") catch @panic("OOM");
    for ([_]bool{ false, true }) |fixtures| {
        source.appendSlice(if (fixtures) "pub const fixtures = &[_]Map{\n" else "pub const maps = &[_]Map{\n") catch @panic("OOM");
        for (names.items) |name| {
            if (map_files.isFixture(name) != fixtures) continue;
            const escaped = std.zig.fmtEscapes(name);
            source.writer().print("    .{{ .name = \"{}\", .text = @embedFile(\"{}" ++ map_files.extension ++ "\") }},\n", .{ escaped, escaped }) catch @panic("OOM");
        }
        source.appendSlice("};\n") catch @panic("OOM");
    }
    for (names.items) |name| _ = files.addCopyFile(b.path(b.fmt(map_files.path_format, .{name})), b.fmt(map_files.file_format, .{name}));
    return b.createModule(.{ .root_source_file = files.add("worlds.zig", source.items) });
}
