// Shared by build.zig, which embeds the maps, and world.zig, which loads and saves them.
const std = @import("std");

pub const dir_name = "worlds";
pub const extension = ".world";
pub const fixture_prefix = "test_";
pub const max_name = 64;
pub const file_format = "{s}" ++ extension;
pub const path_format = dir_name ++ "/" ++ file_format;

pub fn mapName(file_name: []const u8) ?[]const u8 {
    if (!std.mem.endsWith(u8, file_name, extension)) return null;
    return file_name[0 .. file_name.len - extension.len];
}

pub fn isFixture(name: []const u8) bool {
    return std.mem.startsWith(u8, name, fixture_prefix);
}

// Appends the name of every map file in `root`'s worlds folder up to `max_len` bytes long; no folder adds none.
pub fn appendNames(root: std.fs.Dir, allocator: std.mem.Allocator, names: *std.ArrayList([]const u8), max_len: usize) !void {
    var dir = root.openDir(dir_name, .{ .iterate = true }) catch |err| {
        if (err == error.FileNotFound) return;
        return err;
    };
    defer dir.close();
    var it = dir.iterate();
    while (try it.next()) |entry| {
        if (entry.kind != .file) continue;
        const name = mapName(entry.name) orelse continue;
        if (name.len > max_len) continue;
        try names.ensureUnusedCapacity(1);
        names.appendAssumeCapacity(try allocator.dupe(u8, name));
    }
}

pub fn sortNames(names: [][]const u8) void {
    std.mem.sort([]const u8, names, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
}
