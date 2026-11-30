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
    hero, pib, slime, bloat, tree, snag, grass, ruins, brazier, floor,

    pub fn name(m: Model) [:0]const u8 {
        return switch (m) {
            .bloat => "Caustic Bloat",
            .hero => "Hero", .pib => "Pib", .slime => "Mold Slime", .tree => "Tree", .snag => "Snag",
            .grass => "Grass", .ruins => "Ruins", .brazier => "Brazier", .floor => "Floor tile",
        };
    }

    pub fn generator(m: Model) ?@import("generation.zig").Kind {
        return switch (m) {
            .tree => .tree, .snag => .snag, .grass => .grass,
            .hero, .pib, .slime, .bloat, .ruins, .brazier, .floor => null,
        };
    }

    pub fn parts(m: Model) []const Part {
        return switch (m) {
            .bloat => &.{ .sac, .tendrils, .bloat_eye },
            .hero => &.{ .hat, .coat, .cape },
            .pib => &.{ .hide, .trousers },
            .slime => &.{ .gel, .veins },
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
    hat, coat, cape, hide, trousers, bark, leaves, wood, blades, stone, bowl, moss,
    sac, tendrils, gel, veins, bloat_eye,

    pub fn name(p: Part) [:0]const u8 {
        return switch (p) {
            .bloat_eye => "Eye",
            .sac => "Gas sac", .tendrils => "Tendrils", .gel => "Gel", .veins => "Veins",
            .hat => "Hat", .coat => "Coat", .cape => "Cape",
            .hide => "Hide", .trousers => "Trousers",
            .bark => "Bark", .leaves => "Leaves", .wood => "Wood", .blades => "Blades", .stone => "Stone",
            .bowl => "Bowl", .moss => "Moss",
        };
    }

    pub fn procedural(p: Part) bool {
        return part_models.get(p).generator() != null;
    }

    pub fn pigment(p: Part) u24 {
        return switch (p) {
            .bloat_eye => 0xc9ffc2,
            .sac => 0xa97098, .tendrils => 0x382037, .gel => 0x84d0b6, .veins => 0xc28cae,
            .hat => 0xb09ab8, .coat => 0x9a82a3, .cape => 0x91a273,
            .hide => 0xe8899a, .trousers => 0x8e9bb0,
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
        return bandOffset(p.band());
    }

    // Cells per paper unit on the hero, and per meter (doubled for the size slider's midpoint) elsewhere.
    fn density(p: Part) f32 {
        return switch (p) {
            .hat, .coat, .cape => 23,
            .moss => 9,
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

const part_models = blk: {
    var owners = std.EnumArray(Part, Model).initUndefined();
    var assigned = std.EnumSet(Part).initEmpty();
    for (std.enums.values(Model)) |model| {
        for (model.parts()) |part| {
            if (assigned.contains(part)) @compileError("editable part belongs to multiple models");
            owners.set(part, model);
            assigned.insert(part);
        }
    }
    if (assigned.count() != std.meta.fields(Part).len) @compileError("editable part is missing its model");
    break :blk owners;
};

const first_cloth_band: u8 = 1;
pub const steel_band: u8 = 5;
const band_stride: u8 = 8;

pub fn bandOffset(band: u8) f32 {
    return @floatFromInt(@as(u16, band) * band_stride);
}

pub fn hexColor(hex: u24, alpha: u8) rl.Color {
    return .{ .r = @truncate(hex >> 16), .g = @truncate(hex >> 8), .b = @truncate(hex), .a = alpha };
}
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
pub const ink_levels = stains.len;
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
    source = source ++ fmt("const int sacPart = {d}, bloatEyePart = {d};\n", .{ @intFromEnum(Part.sac), @intFromEnum(Part.bloat_eye) });
    source = source ++ "struct PartTraits { bool plant; bool localUV; bool paper; };\n" ++
        "const PartTraits partTraits[partCount] = PartTraits[partCount](";
    for (std.enums.values(Part), 0..) |part, i| {
        const model = part_models.get(part);
        const local_uv = switch (model) {
            .bloat, .slime => true,
            .hero, .pib => true,
            .tree, .snag, .grass, .ruins, .brazier, .floor => false,
        };
        source = source ++ fmt("PartTraits({},{},{})", .{ part.procedural(), local_uv, model == .hero or model == .pib }) ++ (if (i + 1 == part_count) ");\n" else ",");
    }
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

pub const material_glsl = shader_material_data ++ @embedFile("hero_material.glsl");

pub const Slider = enum {
    hue, saturation, contrast, brightness, red, green, blue, smoothness, variance, size, hue_low, hue_high, value_low, value_high,

    pub fn name(s: Slider) [:0]const u8 {
        return switch (s) {
            .smoothness => "Smoothness", .variance => "Shade variance", .size => "Pixel size",
            .hue => "Hue shift", .saturation => "Saturation", .contrast => "Contrast", .brightness => "Brightness",
            .hue_low => "Minimum hue shift", .hue_high => "Maximum hue shift",
            .value_low => "Minimum brightness", .value_high => "Maximum brightness",
            .red => "Red", .green => "Green", .blue => "Blue",
        };
    }

    pub fn isRgb(s: Slider) bool {
        return std.mem.indexOfScalar(Slider, &rgb_sliders, s) != null;
    }

    pub fn isGrade(s: Slider) bool {
        return std.mem.indexOfScalar(Slider, &grade_sliders, s) != null;
    }

    pub fn valueText(s: Slider, value: u8, buf: []u8) [:0]const u8 {
        if (s.isRgb()) return std.fmt.bufPrintZ(buf, "{d}", .{value}) catch unreachable;
        const amount = signedUnit(value);
        const shown: struct { f32, []const u8 } = switch (s) {
            .hue, .hue_low, .hue_high => .{ amount * 180, " deg" },
            .saturation, .contrast => .{ (1 + amount) * 100, "%" },
            .brightness, .value_low, .value_high => .{ amount * 100, "%" },
            else => .{ unit(value) * 100, "%" },
        };
        const n: i32 = @intFromFloat(@round(shown[0]));
        return std.fmt.bufPrintZ(buf, "{d}{s}", .{ n, shown[1] }) catch unreachable;
    }
};

pub const grade_sliders = [_]Slider{ .hue, .saturation, .contrast, .brightness };
pub const rgb_sliders = [_]Slider{ .red, .green, .blue };

pub const Material = struct {
    pattern: Pattern = .ash,
    smoothness: u8 = 0,
    variance: u8 = 185,
    size: u8 = neutral,
    red: u8,
    green: u8,
    blue: u8,
    hue: u8 = neutral,
    saturation: u8 = neutral,
    contrast: u8 = neutral,
    brightness: u8 = neutral,
    hue_low: u8 = neutral,
    hue_high: u8 = neutral,
    value_low: u8 = neutral,
    value_high: u8 = neutral,

    fn fromPigment(hex: u24) Material {
        const c = hexColor(hex, 255);
        return .{ .red = c.r, .green = c.g, .blue = c.b };
    }

    pub fn resetGrade(m: *Material) void {
        for (grade_sliders) |slider| m.channel(slider).* = neutral;
    }

    // Rotate around the RGB gray axis, then apply saturation, contrast and brightness.
    // The shaders use these same three affine rows for every painted texel.
    fn grade(m: Material) [3]rl.Vector4 {
        const angle = signedUnit(m.hue) * std.math.pi;
        const c = @cos(angle);
        const t = (1 - c) / 3;
        const s = @sin(angle) / @sqrt(@as(f32, 3));
        const sat = 1 + signedUnit(m.saturation);
        const gain = 1 + signedUnit(m.contrast);
        const bias = (1 - gain) * 0.5 + signedUnit(m.brightness);
        const rot = [3][3]f32{ .{ t+c,t-s,t+s }, .{ t+s,t+c,t-s }, .{ t-s,t+s,t+c } };
        var rows: [3]rl.Vector4 = undefined;
        for (rot, &rows) |row, *out| {
            out.* = .{
                .x = gain * std.math.lerp(@as(f32, 0.2126), row[0], sat),
                .y = gain * std.math.lerp(@as(f32, 0.7152), row[1], sat),
                .z = gain * std.math.lerp(@as(f32, 0.0722), row[2], sat),
                .w = bias,
            };
        }
        return rows;
    }

    fn hsv(m: Material) rl.Vector3 {
        return rl.colorToHSV(rl.Color.init(m.red, m.green, m.blue, 255));
    }

    fn variationRange(m: Material) rl.Vector4 {
        return .init(0.5*signedUnit(m.hue_low), 0.5*signedUnit(m.hue_high), signedUnit(m.value_low), signedUnit(m.value_high));
    }

    pub fn variantChip(m: Material, hue_sample: f32, value_sample: f32) rl.Color {
        const base = m.hsv();
        const range = m.variationRange();
        const angle = @mod(base.x + 360 * std.math.lerp(range.x, range.y, hue_sample), 360);
        const c = rl.colorFromHSV(angle, base.y, 1);
        const value = base.z * (1 + std.math.lerp(range.z, range.w, value_sample));
        return m.adjusted(.{ unit(c.r)*value, unit(c.g)*value, unit(c.b)*value });
    }

    pub fn setChannel(m: *Material, slider: Slider, value: u8) void {
        m.channel(slider).* = switch (slider) {
            .hue_low => @min(value, m.hue_high), .hue_high => @max(value, m.hue_low),
            .value_low => @min(value, m.value_high), .value_high => @max(value, m.value_low),
            else => value,
        };
    }

    pub fn colorChip(m: Material) rl.Color {
        return m.adjusted(.{ unit(m.red), unit(m.green), unit(m.blue) });
    }

    fn adjusted(m: Material, rgb: [3]f32) rl.Color {
        var color: [3]u8 = undefined;
        for (m.grade(), &color) |row, *out| {
            const channel_value = row.x * rgb[0] + row.y * rgb[1] + row.z * rgb[2] + row.w;
            out.* = @intFromFloat(@round(255 * std.math.clamp(channel_value, 0, 1)));
        }
        return rl.Color.init(color[0], color[1], color[2], 255);
    }

    pub fn inks(m: Material, part: Part) [ink_levels]rl.Color {
        var result: [ink_levels]rl.Color = undefined;
        for (&result, 0..) |*ink, level| ink.* = m.swatch(part, @intCast(level));
        return result;
    }

    fn swatch(m: Material, part: Part, level: u8) rl.Color {
        const base = [_]u8{ m.red, m.green, m.blue };
        var color: [3]f32 = undefined;
        for (base, stains[level], &color) |channel_value, stain, *out| {
            const factor = std.math.lerp(ink_neutral, stain, ink_variance * unit(m.variance));
            out.* = unit(channel_value) * factor / (if (part.onHero()) @as(f32, 1) else ink_neutral);
        }
        return m.adjusted(color);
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
    grades: i32,
    ranges: i32,
    uploaded: ?Looks = null,

    pub fn init(shader: rl.Shader) Uniforms {
        return .{ .settings = rl.getShaderLocation(shader, "materialSettings[0]"), .dyes = rl.getShaderLocation(shader, "materialDyes[0]"), .grades = rl.getShaderLocation(shader, "gradeRows[0]"), .ranges = rl.getShaderLocation(shader, "variationRanges[0]") };
    }

    pub fn apply(u: *Uniforms, shader: rl.Shader, looks: Looks) void {
        if (u.uploaded) |previous| {
            if (std.meta.eql(previous, looks)) return;
        }
        var settings: [part_count]rl.Vector4 = undefined;
        var dyes: [part_count]rl.Vector3 = undefined;
        var grades: [part_count][3]rl.Vector4 = undefined;
        var ranges: [part_count]rl.Vector4 = undefined;
        for (std.enums.values(Part), &settings, &dyes, &grades, &ranges) |part, *s, *d, *g, *range| {
            const m = materialOf(looks, part);
            s.* = rl.Vector4.init(@floatFromInt(@intFromEnum(m.pattern)), unit(m.smoothness), unit(m.variance), unit(m.size));
            d.* = if (part.procedural()) m.hsv() else rl.Vector3.init(unit(m.red), unit(m.green), unit(m.blue));
            range.* = m.variationRange();
            g.* = m.grade();
        }
        rl.setShaderValueV(shader, u.settings, &settings, .vec4, settings.len);
        rl.setShaderValueV(shader, u.dyes, &dyes, .vec3, dyes.len);
        rl.setShaderValueV(shader, u.ranges, &ranges, .vec4, part_count);
        rl.setShaderValueV(shader, u.grades, &grades, .vec4, part_count * 3);
        u.uploaded = looks;
    }
};

pub fn unit(n: u8) f32 {
    return @as(f32, @floatFromInt(n)) / 255;
}

// The slider midpoint: no adjustment.
pub const neutral: u8 = 128;

fn signedUnit(n: u8) f32 {
    return (@as(f32, @floatFromInt(n)) - neutral) / (if (n >= neutral) @as(f32, 255 - neutral) else neutral);
}

const file_name = "looks.json";
const max_looks_bytes = 256 * 1024;
const allocator = std.heap.page_allocator;

fn saveTo(looks: Looks, dir: std.fs.Dir) !void {
    var file = try dir.atomicFile(file_name, .{});
    defer file.deinit();
    try std.json.stringify(looks, .{ .whitespace = .indent_2 }, file.file.writer());
    try file.file.writer().writeByte('\n');
    try file.finish();
}

fn readFrom(dir: std.fs.Dir) !Looks {
    const data = dir.readFileAlloc(allocator, file_name, max_looks_bytes) catch |err| switch (err) {
        error.FileNotFound => return readOutfit(dir),
        else => return err,
    };
    defer allocator.free(data);
    return parseLooks(data);
}

fn bundledLooks() !Looks {
    const value = try std.json.parseFromSlice(Looks, allocator, @embedFile("assets/looks.json"), .{ .ignore_unknown_fields = true });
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

fn normalizeRanges(looks: *Looks) void {
    for (std.enums.values(Part)) |part| {
        const m = material(looks, part);
        if (m.hue_low > m.hue_high) std.mem.swap(u8, &m.hue_low, &m.hue_high);
        if (m.value_low > m.value_high) std.mem.swap(u8, &m.value_low, &m.value_high);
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

fn directory(create: bool) !std.fs.Dir {
    const path = try std.fs.getAppDataDir(allocator, "Cinder Court");
    defer allocator.free(path);
    if (create) try std.fs.cwd().makePath(path);
    return std.fs.openDirAbsolute(path, .{});
}

pub const asset_dir = "src/assets";
const asset_file = asset_dir ++ "/" ++ file_name;
const project_markers = [_][]const u8{ "build.zig.zon", "src/wardrobe.zig" };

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

    pub fn load(s: *const Store) !Looks {
        return s.read() catch |err| {
            if (err != error.FileNotFound) std.log.warn("unreadable {s} ({s}); using the bundled models", .{ file_name, @errorName(err) });
            return bundledLooks();
        };
    }

    // The checkout's asset folder when running from source, the app-data folder otherwise.
    fn dir(s: *const Store, create: bool) !std.fs.Dir {
        return if (s.root) |root| root.openDir(asset_dir, .{}) else directory(create);
    }

    fn read(s: *const Store) !Looks {
        var looks_dir = try s.dir(false);
        defer looks_dir.close();
        return readFrom(looks_dir);
    }

    pub fn save(s: *const Store, looks: Looks) !void {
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
    const bundled = @embedFile("assets/looks.json");
    try tmp.dir.writeFile(.{ .sub_path = asset_file, .data = bundled });
    const bin = try tmp.dir.realpathAlloc(std.testing.allocator, "zig-out/bin");
    defer std.testing.allocator.free(bin);
    var store = Store{ .root = findProject(bin).? };
    defer store.deinit();
    var looks = try store.load();
    try std.testing.expectEqual(try parseLooks(bundled), looks);
    looks.generators.tree.seed_variation +%= 1;
    try store.save(looks);
    const written = try tmp.dir.readFileAlloc(std.testing.allocator, asset_file, max_looks_bytes);
    defer std.testing.allocator.free(written);
    try std.testing.expectEqual(looks, try parseLooks(written));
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

test "color adjustments preserve neutral defaults and have independent ranges" {
    var m = Material.fromPigment(0xff0000);
    try std.testing.expectEqual(rl.Color.init(255, 0, 0, 255), m.colorChip());
    m.hue = 213; // approximately +120 degrees
    const green = m.colorChip();
    try std.testing.expect(green.g >= 254 and green.r <= 3 and green.b <= 3);
    m.hue = 128;
    m.saturation = 0;
    const gray = m.colorChip();
    try std.testing.expect(gray.r == gray.g and gray.g == gray.b);
    m.contrast = 0;
    try std.testing.expectEqual(rl.Color.init(128, 128, 128, 255), m.colorChip());
    m.brightness = 255;
    try std.testing.expectEqual(rl.Color.white, m.colorChip());
    m.brightness = 0;
    try std.testing.expectEqual(rl.Color.black, m.colorChip());
}

test "a fixed dye varies only inside the authored plant ranges" {
    var leaves = Material.fromPigment(0x4a6f46);
    try std.testing.expectEqual(leaves.variantChip(0, 0), leaves.variantChip(1, 1));
    leaves.setChannel(.hue_low, 124);
    leaves.setChannel(.hue_high, 132);
    leaves.setChannel(.value_low, 115);
    leaves.setChannel(.value_high, 141);
    for (0..32) |h| for (0..32) |v| {
        const c = leaves.variantChip(@as(f32, @floatFromInt(h))/31, @as(f32, @floatFromInt(v))/31);
        try std.testing.expect(c.g > c.r and c.g > c.b);
    };
    try std.testing.expect(leaves.variantChip(0, 0).g < leaves.variantChip(1, 1).g);
    leaves.setChannel(.hue_low, 255);
    leaves.setChannel(.value_high, 0);
    try std.testing.expectEqual(leaves.hue_low, leaves.hue_high);
    try std.testing.expectEqual(leaves.value_low, leaves.value_high);
}
