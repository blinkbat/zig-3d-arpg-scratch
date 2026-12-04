const std = @import("std");
const wardrobe = @import("wardrobe.zig");
const world = @import("world.zig");
const Looks = wardrobe.Looks;
const Material = wardrobe.Material;
const Pattern = wardrobe.Pattern;
const material = wardrobe.material;
const normalizeRanges = wardrobe.normalizeRanges;

const file_name = "looks.json";
const max_looks_bytes = 256 * 1024;
const allocator = std.heap.page_allocator;

fn saveTo(looks: Looks, dir: std.fs.Dir) !void {
    try world.writeAtomic(dir, file_name, looks, writeLooks, max_looks_bytes);
}

fn writeLooks(looks: Looks, out: anytype) !void {
    try std.json.stringify(looks, .{ .whitespace = .indent_2 }, out);
    try out.writeByte('\n');
}

fn readFrom(dir: std.fs.Dir) !Looks {
    const data = dir.readFileAlloc(allocator, file_name, max_looks_bytes) catch |err| switch (err) {
        // Only looks.json is guarded against overwrites; a bad legacy outfit is as good as none.
        error.FileNotFound => return readOutfit(dir) catch error.FileNotFound,
        else => return err,
    };
    defer allocator.free(data);
    return parseLooks(data);
}

fn bundledLooks() !Looks {
    const value = try std.json.parseFromSlice(Looks, allocator, bundled_json, .{ .ignore_unknown_fields = true });
    defer value.deinit();
    var looks = value.value;
    normalizeRanges(&looks);
    return looks;
}

fn parseLooks(data: []const u8) !Looks {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, data, .{});
    defer parsed.deinit();
    var looks = try bundledLooks();
    try applySavedFields(&looks, parsed.value);
    normalizeRanges(&looks);
    return looks;
}

// Older saves inherit newly introduced settings from the authored models.
fn applySavedFields(target: anytype, value: std.json.Value) !void {
    const T = @TypeOf(target.*);
    if (@typeInfo(T) != .@"struct") {
        target.* = try std.json.parseFromValueLeaky(T, allocator, value, .{});
        return;
    }
    if (value != .object) return error.UnexpectedToken;
    inline for (std.meta.fields(T)) |field| {
        if (value.object.get(field.name)) |saved| {
            try applySavedFields(&@field(target.*, field.name), saved);
        } else if (field.default_value_ptr == null) return error.MissingField;
    }
}

// The earlier editor saved only the hero's three garments to hero.json.
fn readOutfit(dir: std.fs.Dir) !Looks {
    const defaults = Material{ .red = 0, .green = 0, .blue = 0 };
    const Finish = struct { smoothness: u8 = defaults.smoothness, variance: u8 = defaults.variance, size: u8 = defaults.size, red: u8, green: u8, blue: u8 };
    const Outfit = struct {
        finishes: struct { hat: ?Finish = null, coat: ?Finish = null, cape: ?Finish = null } = .{},
        hat: ?Pattern = null,
        coat: ?Pattern = null,
        cape: ?Pattern = null,
    };
    const data = try dir.readFileAlloc(allocator, "hero.json", 64 * 1024);
    defer allocator.free(data);
    const value = try std.json.parseFromSlice(Outfit, allocator, data, .{ .ignore_unknown_fields = true });
    defer value.deinit();
    var looks = try bundledLooks();
    inline for (.{ "hat", "coat", "cape" }) |garment| {
        const m = &@field(looks, garment);
        if (@field(value.value, garment)) |pattern| m.pattern = pattern;
        if (@field(value.value.finishes, garment)) |f| {
            inline for (std.meta.fields(Finish)) |field| @field(m, field.name) = @field(f, field.name);
        }
    }
    return looks;
}

// Paths from the checkout root; `@embedFile` resolves from this file's folder.
const source_dir = "src";
const asset_folder = "assets";
pub const asset_dir = source_dir ++ "/" ++ asset_folder;
const asset_file = asset_dir ++ "/" ++ file_name;
const bundled_json = @embedFile(asset_folder ++ "/" ++ file_name);
const project_markers = [_][]const u8{ "build.zig.zon", source_dir ++ "/wardrobe.zig" };

fn isProject(dir: std.fs.Dir) bool {
    for (project_markers) |marker| dir.access(marker, .{}) catch return false;
    return true;
}

fn findProject(start: []const u8) ?std.fs.Dir {
    var path = start;
    while (true) {
        var dir = std.fs.openDirAbsolute(path, .{}) catch return null;
        if (isProject(dir)) return dir;
        dir.close();
        path = std.fs.path.dirname(path) orelse return null;
    }
}

pub const Store = struct {
    root: ?std.fs.Dir,
    unreadable: bool = false,

    pub fn init() !Store {
        const cwd = try std.fs.cwd().realpathAlloc(allocator, ".");
        defer allocator.free(cwd);
        if (findProject(cwd)) |root| return .{ .root = root };
        const exe_dir = try std.fs.selfExeDirPathAlloc(allocator);
        defer allocator.free(exe_dir);
        return .{ .root = findProject(exe_dir) };
    }

    pub fn deinit(s: *Store) void {
        if (s.root) |*root| root.close();
    }

    // A file on disk that fails to load must not be replaced by the bundled copy on the next save.
    pub fn load(s: *Store) !Looks {
        return s.read() catch |err| {
            if (err != error.FileNotFound) {
                std.log.warn("unreadable {s} ({s}); using the bundled models", .{ file_name, @errorName(err) });
                s.unreadable = true;
            }
            return bundledLooks();
        };
    }

    fn dir(s: *const Store, create: bool) !std.fs.Dir {
        return world.storeDir(s.root, asset_dir, create);
    }

    fn read(s: *const Store) !Looks {
        var looks_dir = try s.dir(false);
        defer looks_dir.close();
        return readFrom(looks_dir);
    }

    pub fn save(s: *const Store, looks: Looks) !void {
        if (s.unreadable) return error.UnreadableLooksOnDisk;
        var looks_dir = try s.dir(true);
        defer looks_dir.close();
        try saveTo(looks, looks_dir);
    }
};

test "look parsing checks the entire JSON document" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const padded = "{\"leaves\":{\"pattern\":\"brick\",\"red\":1,\"green\":2,\"blue\":3}" ++ (" " ** 4096) ++ "}";
    try tmp.dir.writeFile(.{ .sub_path = file_name, .data = padded });
    const parsed = try readFrom(tmp.dir);
    try std.testing.expectEqual(Pattern.brick, parsed.leaves.pattern);
    const bundled = try bundledLooks();
    try std.testing.expectEqual(bundled.cape, parsed.cape);
    try std.testing.expectEqual(bundled.trousers, parsed.trousers);
    try std.testing.expectEqual(bundled.leaves.smoothness, parsed.leaves.smoothness);
    try std.testing.expectEqual(bundled.generators, parsed.generators);
    try tmp.dir.writeFile(.{ .sub_path = file_name, .data = "{\"cape\":{\"red\":1,\"green\":2,\"blue\":3}}" ++ (" " ** 4096) ++ "!" });
    try std.testing.expectError(error.SyntaxError, readFrom(tmp.dir));
}

test "a checkout loads and edits the model asset from a nested launch directory" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath(asset_dir);
    try tmp.dir.makePath("zig-out/bin");
    for (project_markers) |marker| try tmp.dir.writeFile(.{ .sub_path = marker, .data = "" });
    try tmp.dir.writeFile(.{ .sub_path = asset_file, .data = bundled_json });
    const bin = try tmp.dir.realpathAlloc(std.testing.allocator, "zig-out/bin");
    defer std.testing.allocator.free(bin);
    var store = Store{ .root = findProject(bin).? };
    defer store.deinit();
    var looks = try store.load();
    try std.testing.expectEqual(try parseLooks(bundled_json), looks);
    looks.generators.tree.seed_variation +%= 1;
    try store.save(looks);
    const written = try tmp.dir.readFileAlloc(std.testing.allocator, asset_file, max_looks_bytes);
    defer std.testing.allocator.free(written);
    try std.testing.expectEqual(looks, try parseLooks(written));
}

test "an unreadable looks file loads the bundled models and is never overwritten" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath(asset_dir);
    try tmp.dir.writeFile(.{ .sub_path = asset_file, .data = "{\"cape\":" });
    var store = Store{ .root = try tmp.dir.openDir(".", .{}) };
    defer store.deinit();
    try std.testing.expectEqual(try bundledLooks(), try store.load());
    try std.testing.expectError(error.UnreadableLooksOnDisk, store.save(try bundledLooks()));
    const kept = try tmp.dir.readFileAlloc(std.testing.allocator, asset_file, max_looks_bytes);
    defer std.testing.allocator.free(kept);
    try std.testing.expectEqualStrings("{\"cape\":", kept);
}

test "partial generator and material saves inherit only missing settings" {
    var expected = try bundledLooks();
    expected.generators.tree.trunk = .straight;
    expected.leaves.red = 7;
    expected.leaves.green = 8;
    expected.leaves.blue = 9;
    expected.leaves.hue_low = 68;
    expected.leaves.hue_high = 163;
    const saved = try parseLooks(
        \\{"generators":{"tree":{"trunk":"straight"}},"leaves":{"red":7,"green":8,"blue":9,"hue_low":163,"hue_high":68}}
    );
    try std.testing.expectEqual(expected, saved);
    try std.testing.expectError(error.MissingField, parseLooks("{\"hat\":{\"red\":1}}"));
}

test "saves replace the previous looks and a legacy hero outfit migrates" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "hero.json", .data = "{\"finishes\":{\"coat\":{\"smoothness\":127,\"variance\":202,\"size\":11,\"red\":58,\"green\":64,\"blue\":201}},\"coat\":\"brick\"}" });
    const migrated = try readFrom(tmp.dir);
    var expected = try bundledLooks();
    expected.coat.pattern = .brick;
    expected.coat.smoothness = 127;
    expected.coat.variance = 202;
    expected.coat.size = 11;
    expected.coat.red = 58;
    expected.coat.green = 64;
    expected.coat.blue = 201;
    try std.testing.expectEqual(expected, migrated);
    var next = migrated;
    material(&next, .stone).red = 9;
    next.leaves.pattern = .peat;
    try saveTo(next, tmp.dir);
    try std.testing.expectEqual(next, try readFrom(tmp.dir));
}

test "old saves inherit the bundled strata" {
    try std.testing.expectEqual((try bundledLooks()).strata, (try parseLooks("{}")).strata);
}
