const std = @import("std");
const rl = @import("raylib");

pub const Pattern = enum {
    ash,
    moss,
    peat,
    brick,

    pub fn name(p: Pattern) [:0]const u8 {
        return switch (p) {
            .ash => "Ash fleck",
            .moss => "Moss patches",
            .peat => "Peat check",
            .brick => "Brick stitch",
        };
    }

    pub fn pixel(p: Pattern, x: usize, y: usize) u8 {
        return tiles.get(p)[y % tile_side][x % tile_side] - '0';
    }
};

// Four ink densities per tile. The editor swatches and both shaders use these pixels.
pub const tile_side = 8;
const tiles = std.EnumArray(Pattern, [tile_side]*const [tile_side]u8).init(.{
    .ash = .{ "11222212", "12232221", "22222222", "22112223", "22012222", "22222212", "32222222", "22223112" },
    .moss = .{ "11122211", "10122111", "00111100", "11001101", "22111112", "23222122", "22223322", "11222221" },
    .peat = .{ "01012212", "11112122", "10112221", "11112222", "22121101", "12221011", "22231111", "22221101" },
    .brick = .{ "11222211", "12332211", "22222111", "11111100", "22111122", "22111233", "21112222", "11001111" },
});

pub const Model = enum {
    hero, warden, tree, snag, grass, ruins, brazier, floor,

    pub fn name(m: Model) [:0]const u8 {
        return switch (m) {
            .hero => "Hero", .warden => "Warden", .tree => "Tree", .snag => "Snag",
            .grass => "Grass", .ruins => "Ruins", .brazier => "Brazier", .floor => "Floor tile",
        };
    }

    pub fn generator(m: Model) ?@import("generation.zig").Kind {
        return switch (m) {
            .tree => .tree, .snag => .snag, .grass => .grass, else => null,
        };
    }

    pub fn parts(m: Model) []const Part {
        return switch (m) {
            .hero => &.{ .hat, .coat, .cape },
            .warden => &.{ .tunic, .helm, .boots },
            .tree => &.{ .bark, .leaves },
            .snag => &.{.wood},
            .grass => &.{.blades},
            .ruins => &.{.stone},
            .brazier => &.{.bowl},
            .floor => &.{.moss},
        };
    }
};

pub const Part = enum {
    hat, coat, cape, tunic, helm, boots, bark, leaves, wood, blades, stone, bowl, moss,

    pub fn name(p: Part) [:0]const u8 {
        return switch (p) {
            .hat => "Hat", .coat => "Coat", .cape => "Cape", .tunic => "Tunic", .helm => "Helm", .boots => "Boots",
            .bark => "Bark", .leaves => "Leaves", .wood => "Wood", .blades => "Blades", .stone => "Stone",
            .bowl => "Bowl", .moss => "Moss",
        };
    }

    pub fn pigment(p: Part) u24 {
        return switch (p) {
            .hat => 0xb09ab8, .coat => 0x9a82a3, .cape => 0x91a273,
            .tunic => 0x993e36, .helm => 0x797875, .boots => 0x393b39,
            .bark => 0x472e31, .leaves => 0x6ab86f, .wood => 0x655b55, .blades => 0x98b37f,
            .stone => 0x8b9286, .bowl => 0x505753, .moss => 0x474b3a,
        };
    }

    pub fn onHero(p: Part) bool {
        return @intFromEnum(p) < hero_parts;
    }

    // Hero cloth keeps bands 1-3 beside the steel band; scene parts follow it.
    pub fn band(p: Part) u8 {
        const i: u8 = @intFromEnum(p);
        return if (p.onHero()) first_cloth_band + i else prop_band_start + i - hero_parts;
    }

    pub fn texCoord(p: Part) f32 {
        return @floatFromInt(@as(u16, p.band()) * band_stride);
    }

    // Cells per paper unit on the hero, and per meter (doubled for the size slider's midpoint) elsewhere.
    fn density(p: Part) f32 {
        return switch (p) {
            .hat, .coat, .cape => 23,
            .moss => 9,
            .stone => 11,
            else => 11,
        };
    }

    fn defaults(p: Part) Material {
        var m = Material.fromPigment(p.pigment());
        switch (p) {
            .hat => m.pattern = .ash,
            .coat => m.pattern = .peat,
            .cape => m.pattern = .moss,
            .stone => {
                m.pattern = .brick;
                m.variance = 34;
            },
            .moss => {
                m.pattern = .moss;
                m.variance = 11;
            },
            else => m.variance = 0,
        }
        return m;
    }
};

pub const first_cloth_band: u8 = 1;
pub const steel_band: u8 = 5;
pub const band_stride: u8 = 8;
const hero_parts: u8 = Model.hero.parts().len;
const prop_band_start: u8 = 6;
const part_count = std.meta.fields(Part).len;
comptime {
    if (steel_band >= first_cloth_band and steel_band < first_cloth_band + hero_parts) @compileError("steel shares a cloth band");
    if (steel_band >= prop_band_start) @compileError("steel shares a scene band");
    for (Model.hero.parts(), 0..) |p, i| if (@intFromEnum(p) != i) @compileError("hero parts must lead the part list");
}

const stains = [_][3]f32{
    .{ 0.41, 0.36, 0.32 }, .{ 0.64, 0.59, 0.52 },
    .{ 0.88, 0.83, 0.74 }, .{ 1.10, 1.05, 0.93 },
};
const ink_neutral: f32 = 0.82;
const ink_variance: f32 = 1.38;

pub const shader_material_data = blk: {
    @setEvalBranchQuota(100_000);
    const fmt = std.fmt.comptimePrint;
    var source: []const u8 = fmt(
        "const int clothStart = {d}, heroParts = {d}, partCount = {d}, propBandStart = {d}, steelBand = {d}, bandStride = {d}, tileSide = {d};\n" ++
            "const float inkNeutral = {d:.2}, inkVariance = {d:.2};\n",
        .{ first_cloth_band, hero_parts, part_count, prop_band_start, steel_band, band_stride, tile_side, ink_neutral, ink_variance },
    );
    source = source ++ fmt("const vec3 stains[{d}] = vec3[{d}](", .{ stains.len, stains.len });
    for (stains, 0..) |c, i| {
        source = source ++ fmt("vec3({d:.2},{d:.2},{d:.2})", .{ c[0], c[1], c[2] }) ++ (if (i + 1 == stains.len) ");\n" else ",");
    }
    source = source ++ "const vec3 baseDye[partCount] = vec3[partCount](";
    for (std.enums.values(Part), 0..) |part, i| {
        const c = Material.fromPigment(part.pigment());
        source = source ++ fmt("vec3({d},{d},{d})", .{ c.red, c.green, c.blue }) ++ (if (i + 1 == part_count) ");\n" else ",");
    }
    source = source ++ "const float patternDensity[partCount] = float[partCount](";
    for (std.enums.values(Part), 0..) |part, i| {
        source = source ++ fmt("{d:.1}", .{part.density()}) ++ (if (i + 1 == part_count) ");\n" else ",");
    }
    source = source ++ fmt("const int stonePart = {d}, mossPart = {d};\n", .{ @intFromEnum(Part.stone), @intFromEnum(Part.moss) });
    const patterns = std.enums.values(Pattern);
    const rows = patterns.len * tile_side;
    source = source ++ fmt("const int clothRows[{d}] = int[{d}](", .{ rows, rows });
    for (patterns, 0..) |pattern, i| {
        for (0..tile_side) |y| {
            var bits: u16 = 0;
            for (0..tile_side) |x| bits |= @as(u16, pattern.pixel(x, y)) << @intCast(2 * x);
            source = source ++ fmt("{d}", .{bits}) ++ (if (i + 1 == patterns.len and y + 1 == tile_side) ");\n" else ",");
        }
    }
    break :blk source;
};

pub const Slider = enum {
    smoothness, variance, size, red, green, blue,

    pub fn name(s: Slider) [:0]const u8 {
        return switch (s) {
            .smoothness => "Smoothness", .variance => "Shade variance", .size => "Pixel size",
            .red => "Red", .green => "Green", .blue => "Blue",
        };
    }

    pub fn isColor(s: Slider) bool {
        return @intFromEnum(s) >= @intFromEnum(Slider.red);
    }
};

pub const Material = struct {
    pattern: Pattern = .ash,
    smoothness: u8 = 0,
    variance: u8 = 185,
    size: u8 = 128,
    red: u8,
    green: u8,
    blue: u8,

    fn fromPigment(c: u24) Material {
        return .{ .red = @truncate(c >> 16), .green = @truncate(c >> 8), .blue = @truncate(c) };
    }

    pub fn swatch(m: Material, level: u8) rl.Color {
        const base = [_]u8{ m.red, m.green, m.blue };
        var color: [3]u8 = undefined;
        for (base, stains[level], &color) |channel_value, stain, *out| {
            const factor = std.math.lerp(ink_neutral, stain, ink_variance * unit(m.variance));
            out.* = @intFromFloat(@min(255, @as(f32, @floatFromInt(channel_value)) * factor));
        }
        return rl.Color.init(color[0], color[1], color[2], 255);
    }

    pub fn channel(m: *Material, s: Slider) *u8 {
        inline for (std.meta.fields(Slider)) |field| {
            if (s == @field(Slider, field.name)) return &@field(m, field.name);
        }
        unreachable;
    }
};

pub const Looks = blk: {
    const Recipes = @import("generation.zig").Recipes;
    const defaults = Recipes{};
    var fields: [part_count + 1]std.builtin.Type.StructField = undefined;
    fields[part_count] = .{ .name = "generators", .type = Recipes, .default_value_ptr = &defaults, .is_comptime = false, .alignment = @alignOf(Recipes) };
    for (std.enums.values(Part), fields[0..part_count]) |part, *field| {
        const value: Material = part.defaults();
        field.* = .{ .name = @tagName(part), .type = Material, .default_value_ptr = &value, .is_comptime = false, .alignment = @alignOf(Material) };
    }
    break :blk @Type(.{ .@"struct" = .{ .layout = .auto, .fields = &fields, .decls = &.{}, .is_tuple = false } });
};

pub fn material(looks: *Looks, part: Part) *Material {
    return switch (part) {
        inline else => |p| &@field(looks, @tagName(p)),
    };
}

pub fn materialOf(looks: Looks, part: Part) Material {
    return switch (part) {
        inline else => |p| @field(looks, @tagName(p)),
    };
}

pub const Uniforms = struct {
    settings: i32,
    dyes: i32,

    pub fn init(shader: rl.Shader) Uniforms {
        return .{ .settings = rl.getShaderLocation(shader, "materialSettings[0]"), .dyes = rl.getShaderLocation(shader, "materialDyes[0]") };
    }

    pub fn apply(u: Uniforms, shader: rl.Shader, looks: Looks) void {
        var settings: [part_count]rl.Vector4 = undefined;
        var dyes: [part_count]rl.Vector3 = undefined;
        for (std.enums.values(Part), &settings, &dyes) |part, *s, *d| {
            const m = materialOf(looks, part);
            s.* = rl.Vector4.init(@floatFromInt(@intFromEnum(m.pattern)), unit(m.smoothness), unit(m.variance), unit(m.size));
            d.* = rl.Vector3.init(unit(m.red), unit(m.green), unit(m.blue));
        }
        rl.setShaderValueV(shader, u.settings, &settings, .vec4, settings.len);
        rl.setShaderValueV(shader, u.dyes, &dyes, .vec3, dyes.len);
    }
};

pub fn unit(n: u8) f32 {
    return @as(f32, @floatFromInt(n)) / 255;
}

const file_name = "looks.json";
const allocator = std.heap.page_allocator;

pub fn saveTo(looks: Looks, dir: std.fs.Dir) !void {
    var file = try dir.atomicFile(file_name, .{});
    defer file.deinit();
    try std.json.stringify(looks, .{ .whitespace = .indent_2 }, file.file.writer());
    try file.file.writer().writeByte('\n');
    try file.finish();
}

pub fn readFrom(dir: std.fs.Dir) !Looks {
    const data = dir.readFileAlloc(allocator, file_name, 256 * 1024) catch |err| switch (err) {
        error.FileNotFound => return readOutfit(dir),
        else => return err,
    };
    defer allocator.free(data);
    return parseLooks(data);
}

fn parseLooks(data: []const u8) !Looks {
    const value = try std.json.parseFromSlice(Looks, allocator, data, .{ .ignore_unknown_fields = true });
    defer value.deinit();
    return value.value;
}

// The earlier editor saved only the hero's three garments to hero.json.
fn readOutfit(dir: std.fs.Dir) !Looks {
    const Finish = struct { smoothness: u8 = 0, variance: u8 = 185, size: u8 = 128, red: u8, green: u8, blue: u8 };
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
    var looks = Looks{};
    inline for (.{ "hat", "coat", "cape" }) |garment| {
        const m = &@field(looks, garment);
        if (@field(value.value, garment)) |pattern| m.pattern = pattern;
        if (@field(value.value.finishes, garment)) |f| {
            inline for (std.meta.fields(Finish)) |field| @field(m, field.name) = @field(f, field.name);
        }
    }
    return looks;
}

fn directory(create: bool) !std.fs.Dir {
    const path = try std.fs.getAppDataDir(allocator, "Cinder Court");
    defer allocator.free(path);
    if (create) try std.fs.cwd().makePath(path);
    return std.fs.openDirAbsolute(path, .{});
}

const asset_dir = "src/assets";
const asset_file = asset_dir ++ "/" ++ file_name;

fn findProject(start: []const u8) !?std.fs.Dir {
    var path = start;
    while (true) {
        var dir = try std.fs.openDirAbsolute(path, .{});
        if (dir.access("build.zig.zon", .{})) |_| {
            if (dir.access("src/wardrobe.zig", .{})) |_| return dir else |_| {}
        } else |_| {}
        dir.close();
        path = std.fs.path.dirname(path) orelse return null;
    }
}

pub const Store = struct {
    root: ?std.fs.Dir,
    publisher: @import("model_publish.zig").Publisher = .{},

    pub fn init() !Store {
        const cwd = try std.fs.cwd().realpathAlloc(allocator, ".");
        defer allocator.free(cwd);
        if (try findProject(cwd)) |root| return .{ .root = root };
        const exe_dir = try std.fs.selfExeDirPathAlloc(allocator);
        defer allocator.free(exe_dir);
        return .{ .root = try findProject(exe_dir) };
    }

    pub fn deinit(s: *Store) void {
        s.publisher.finish();
        if (s.root) |*root| root.close();
    }

    pub fn load(s: *const Store) !Looks {
        const bundled = @embedFile("assets/looks.json");
        if (s.root) |root| {
            var assets = try root.openDir(asset_dir, .{});
            defer assets.close();
            return readFrom(assets) catch |err| switch (err) {
                error.FileNotFound => parseLooks(bundled),
                else => err,
            };
        }
        var dir = directory(false) catch return parseLooks(bundled);
        defer dir.close();
        return readFrom(dir) catch parseLooks(bundled);
    }

    pub fn save(s: *Store, looks: Looks) !void {
        if (s.root) |root| {
            var assets = try root.openDir(asset_dir, .{});
            defer assets.close();
            try saveTo(looks, assets);
            root.access(".git", .{}) catch return;
            s.publisher.request(root);
        } else {
            var dir = try directory(true);
            defer dir.close();
            try saveTo(looks, dir);
        }
    }
};

test "look parsing checks the entire JSON document" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const padded = "{\"leaves\":{\"pattern\":\"brick\",\"red\":1,\"green\":2,\"blue\":3}" ++ (" " ** 4096) ++ "}";
    try tmp.dir.writeFile(.{ .sub_path = file_name, .data = padded });
    const parsed = try readFrom(tmp.dir);
    try std.testing.expectEqual(Pattern.brick, parsed.leaves.pattern);
    try std.testing.expectEqual((Looks{}).cape, parsed.cape);
    try tmp.dir.writeFile(.{ .sub_path = file_name, .data = "{\"cape\":{\"red\":1,\"green\":2,\"blue\":3}}" ++ (" " ** 4096) ++ "!" });
    try std.testing.expectError(error.SyntaxError, readFrom(tmp.dir));
}

test "a checkout loads and edits the model asset from a nested launch directory" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath(asset_dir);
    try tmp.dir.makePath("zig-out/bin");
    try tmp.dir.writeFile(.{ .sub_path = "build.zig.zon", .data = "" });
    try tmp.dir.writeFile(.{ .sub_path = "src/wardrobe.zig", .data = "" });
    const bundled = @embedFile("assets/looks.json");
    try tmp.dir.writeFile(.{ .sub_path = asset_file, .data = bundled });
    const bin = try tmp.dir.realpathAlloc(std.testing.allocator, "zig-out/bin");
    defer std.testing.allocator.free(bin);
    var store = Store{ .root = (try findProject(bin)).? };
    defer store.deinit();
    var looks = try store.load();
    try std.testing.expectEqual(try parseLooks(bundled), looks);
    looks.generators.tree.seed_variation +%= 1;
    try store.save(looks);
    const written = try tmp.dir.readFileAlloc(std.testing.allocator, asset_file, 256 * 1024);
    defer std.testing.allocator.free(written);
    try std.testing.expectEqual(looks, try parseLooks(written));
}

test "saves replace the previous looks and a legacy hero outfit migrates" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "hero.json", .data = "{\"finishes\":{\"coat\":{\"smoothness\":127,\"variance\":202,\"size\":11,\"red\":58,\"green\":64,\"blue\":201}},\"coat\":\"brick\"}" });
    const migrated = try readFrom(tmp.dir);
    try std.testing.expectEqual(Material{ .pattern = .brick, .smoothness = 127, .variance = 202, .size = 11, .red = 58, .green = 64, .blue = 201 }, migrated.coat);
    try std.testing.expectEqual((Looks{}).hat, migrated.hat);
    var next = migrated;
    material(&next, .stone).red = 9;
    next.leaves.pattern = .peat;
    try saveTo(next, tmp.dir);
    try std.testing.expectEqual(next, try readFrom(tmp.dir));
}

test "every model lists its own parts once and every part has a distinct band" {
    var seen = std.EnumSet(Part).initEmpty();
    for (std.enums.values(Model)) |m| for (m.parts()) |p| {
        try std.testing.expect(!seen.contains(p));
        seen.insert(p);
    };
    try std.testing.expectEqual(@as(usize, part_count), seen.count());
    for (std.enums.values(Part)) |p| {
        try std.testing.expect(p.band() != steel_band and p.band() != 0);
        for (std.enums.values(Part)) |q| if (p != q) try std.testing.expect(p.band() != q.band());
    }
}

test "shader band decoding maps tagged UVs back to each part" {
    const decode = struct {
        fn part(u: f32) ?Part {
            const b: i32 = @intFromFloat(@floor(u / band_stride + 0.5));
            if (b >= first_cloth_band and b < first_cloth_band + hero_parts) return @enumFromInt(b - first_cloth_band);
            if (b >= prop_band_start and b < prop_band_start + part_count - hero_parts) return @enumFromInt(b - prop_band_start + hero_parts);
            return null;
        }
    }.part;
    for (std.enums.values(Part)) |p| {
        try std.testing.expectEqual(@as(?Part, p), decode(p.texCoord()));
    }
    try std.testing.expect(decode(0) == null and decode(steel_band * band_stride) == null);
}
