const std = @import("std");
const rl = @import("raylib");
const gen = @import("generation.zig");
const render_target = @import("render_target.zig");

pub const Pattern = enum {
    ash,
    moss,
    peat,
    brick,
    rough_grass,
    wood_grain,
    pebbles,
    twill,

    pub fn name(p: Pattern) [:0]const u8 {
        return switch (p) {
            .ash => "Ash fleck",
            .moss => "Moss patches",
            .peat => "Peat check",
            .brick => "Brick stitch",
            .rough_grass => "Rough grass",
            .wood_grain => "Wood grain",
            .pebbles => "Pebbles",
            .twill => "Twill",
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
    .rough_grass = .{ "12111311", "13112312", "03112312", "13203123", "11203121", "11120121", "21220111", "21211112" },
    .wood_grain = .{ "12211201", "12211201", "21221120", "20121120", "20321121", "20121120", "21221120", "12211201" },
    .pebbles = .{ "11211001", "23320122", "22210232", "01100221", "10221000", "02332122", "01221032", "10110021" },
    .twill = .{ "33211012", "23321101", "12332110", "01233211", "10123321", "11012332", "21101233", "32110123" },
});

pub const Model = enum {
    hero, pib, slime, bloat, golem, tree, snag, grass, ruins, brazier, floor, bird, cracked_soul, chest,

    pub fn name(m: Model) [:0]const u8 {
        return switch (m) {
            .bird => "Bird",
            .cracked_soul => "Cracked Soul",
            .chest => "Chest",
            .bloat => "Caustic Bloat",
            .golem => "Mud Golem",
            .hero => "Hero", .pib => "Pib", .slime => "Mold Slime", .tree => "Tree", .snag => "Snag",
            .grass => "Grass", .ruins => "Ruins", .brazier => "Brazier", .floor => "Ground",
        };
    }

    pub fn of(kind: world.Kind) Model {
        return world.sameTag(Model, kind.base()) orelse switch (kind.group()) {
            .ruin, .fixture => .ruins,
            .landform => .floor,
            .trunk, .tuft, .foe, .wildlife, .item, .container => unreachable,
        };
    }

    pub const Group = enum {
        units,
        props,
        ground,
        interactables,
    };

    pub fn group(m: Model) Group {
        return switch (m) {
            .hero, .pib, .slime, .bloat, .golem, .bird => .units,
            .tree, .snag, .grass, .ruins, .brazier => .props,
            .floor => .ground,
            .chest, .cracked_soul => .interactables,
        };
    }

    pub fn generator(m: Model) ?gen.Kind {
        return world.sameTag(gen.Kind, m);
    }

    // The hero and the ground have one look each; every other placed object may wear its own.
    pub fn tailored(m: Model) bool {
        return m.parts().len != 0 and m != .hero and m != .floor;
    }

    pub fn parts(m: Model) []const Part {
        return switch (m) {
            .cracked_soul, .chest => &.{},
            .bird => &.{.plumage},
            .bloat => &.{ .sac, .tendrils, .bloat_eye },
            .golem => &.{ .mud, .drips },
            .hero => &.{ .hat, .coat, .cape },
            .pib => &.{ .hide, .trousers },
            .slime => &.{ .gel, .veins },
            .tree => &.{ .bark, .leaves },
            .snag => &.{.wood},
            .grass => &.{.blades},
            .ruins => &.{.stone},
            .brazier => &.{.bowl},
            .floor => &floor_parts,
        };
    }
};

const floor_parts = blk: {
    const covers = std.enums.values(terrain.Cover);
    var parts: [covers.len]Part = undefined;
    for (covers, &parts) |cover, *part| part.* = Part.ofCover(cover);
    break :blk parts ++ [_]Part{.cliff};
};

pub const Part = enum {
    hat, coat, cape, hide, trousers, bark, leaves, wood, blades, stone, bowl, moss,
    sac, tendrils, gel, veins, bloat_eye, cliff, plumage, loam, dirt, dark_dirt, light_grass, mud, drips,
    sand, river_gravel, red_clay, pine_duff, dry_grass, lichen,

    pub fn name(p: Part) [:0]const u8 {
        return switch (p) {
            .plumage => "Plumage",
            .mud => "Mud", .drips => "Drips",
            .bloat_eye => "Eye",
            .sac => "Gas sac", .tendrils => "Tendrils", .gel => "Gel", .veins => "Veins",
            .hat => "Hat", .coat => "Coat", .cape => "Cape",
            .hide => "Hide", .trousers => "Trousers",
            .bark => "Bark", .leaves => "Leaves", .wood => "Wood", .blades => "Blades", .stone => "Stone",
            .bowl => "Bowl", .moss => "Moss", .cliff => "Cliff",
            .loam => "Loamy tufts", .dirt => "Dirt", .dark_dirt => "Dark dirt", .light_grass => "Light grass",
            .sand => "Sand", .river_gravel => "River gravel", .red_clay => "Red clay", .pine_duff => "Pine duff", .dry_grass => "Dry grass", .lichen => "Lichen",
        };
    }

    pub fn procedural(p: Part) bool {
        return part_models.get(p).generator() != null;
    }

    // Each object's seed picks its point in the part's Variation range.
    pub fn varied(p: Part) bool {
        return p.procedural() or p == .stone or p == .bowl;
    }

    pub fn layered(p: Part) bool {
        return p == .cliff;
    }

    pub fn cover(p: Part) ?terrain.Cover {
        return world.sameTag(terrain.Cover, p);
    }

    pub fn ofCover(c: terrain.Cover) Part {
        return world.sameTag(Part, c).?;
    }

    // Clumps per meter that tuft the cover; zero lies flat.
    fn tufts(p: Part) f32 {
        return switch (p) {
            .loam => 1.3,
            .light_grass => 2.1,
            .dry_grass => 1.7,
            else => 0,
        };
    }

    pub fn pigment(p: Part) u24 {
        return switch (p) {
            .plumage => 0xf6f3e9,
            .mud => 0x7a6450, .drips => 0x4f3e2f,
            .bloat_eye => 0xc9ffc2,
            .sac => 0xa97098, .tendrils => 0x382037, .gel => 0x84d0b6, .veins => 0xc28cae,
            .hat => 0xb09ab8, .coat => 0x9a82a3, .cape => 0x91a273,
            .hide => 0xe8899a, .trousers => 0x8e9bb0,
            .bark => 0x472e31, .leaves => 0x6ab86f, .wood => 0x655b55, .blades => 0x98b37f,
            .stone => 0x8b9286, .bowl => 0x505753, .moss => 0x474b3a, .cliff => 0x795237,
            .loam => 0x4f4a33, .dirt => 0x6a5541, .dark_dirt => 0x33291f, .light_grass => 0x66753f,
            .sand => 0xc1aa7e, .river_gravel => 0x89857a, .red_clay => 0xa16b50, .pine_duff => 0x71583f, .dry_grass => 0xa29761, .lichen => 0x889176,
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

    pub fn color(p: Part) rl.Color {
        return hexColor(p.pigment(), 255);
    }

    // Cells per paper unit on the hero, and per meter (doubled for the size slider's midpoint) elsewhere.
    fn density(p: Part) f32 {
        if (p.onHero()) return 23;
        return if (p.cover() != null) 9 else 11;
    }

    fn defaults(p: Part) Material {
        var m = Material.fromPigment(p.pigment());
        switch (p) {
            .sand => {
                m.pattern = .ash;
                m.variance = 35;
                m.smoothness = 190;
                m.size = 53;
            },
            .river_gravel => {
                m.pattern = .pebbles;
                m.variance = 87;
                m.smoothness = 96;
                m.size = 77;
            },
            .red_clay => {
                m.pattern = .peat;
                m.variance = 34;
                m.smoothness = 220;
                m.size = 145;
            },
            .pine_duff => {
                m.pattern = .wood_grain;
                m.variance = 62;
                m.smoothness = 145;
                m.size = 65;
            },
            .dry_grass => {
                m.pattern = .rough_grass;
                m.variance = 55;
                m.smoothness = 160;
                m.size = 83;
            },
            .lichen => {
                m.pattern = .moss;
                m.variance = 49;
                m.smoothness = 202;
                m.size = 145;
            },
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
            .loam => {
                m.pattern = .moss;
                m.variance = 26;
            },
            .dirt => {
                m.pattern = .pebbles;
                m.variance = 40;
            },
            .dark_dirt => {
                m.pattern = .peat;
                m.variance = 30;
            },
            .light_grass => {
                m.pattern = .rough_grass;
                m.variance = 30;
            },
            .mud => {
                m.pattern = .pebbles;
                m.variance = 24;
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

// The sample at the middle of every Variation range: no hue or brightness shift.
pub const neutral_sample = [2]u8{ neutral, neutral };

pub fn hexColor(hex: u24, alpha: u8) rl.Color {
    return .{ .r = @truncate(hex >> 16), .g = @truncate(hex >> 8), .b = @truncate(hex), .a = alpha };
}
const hero_parts: u8 = Model.hero.parts().len;
const prop_band_start: u8 = 6;
const part_count = std.meta.fields(Part).len;
pub const golem_iris_band = prop_band_start + part_count - hero_parts;
comptime {
    if (steel_band >= first_cloth_band and steel_band < first_cloth_band + hero_parts) @compileError("steel shares a cloth band");
    if (steel_band >= prop_band_start) @compileError("steel shares a scene band");
    for (Model.hero.parts(), 0..) |p, i| if (@intFromEnum(p) != i) @compileError("hero parts must lead the part list");
    if (max_cuts > uncut_alpha) @compileError("a stone cut must fit below the opaque alpha");
}

const stains = [_][3]f32{
    .{ 0.41, 0.36, 0.32 }, .{ 0.64, 0.59, 0.52 },
    .{ 0.88, 0.83, 0.74 }, .{ 1.10, 1.05, 0.93 },
};
pub const ink_levels = stains.len;
const ink_bits = std.math.log2_int_ceil(usize, ink_levels);
const ink_mask = (1 << ink_bits) - 1;
comptime {
    std.debug.assert(std.math.isPowerOfTwo(tile_side));
    std.debug.assert(tile_side * ink_bits <= @bitSizeOf(u16));
}
const ink_neutral: f32 = 0.82;
const ink_variance: f32 = 1.38;

pub const shader_material_data = blk: {
    @setEvalBranchQuota(100_000);
    const fmt = std.fmt.comptimePrint;
    const source = fmt(
        "const int clothStart = {d}, heroParts = {d}, partCount = {d}, propBandStart = {d}, steelBand = {d}, bandStride = {d}, tileSide = {d}, golemIrisBand = {d}, inkBits = {d}, inkMask = {d};\n" ++
            "const int cutBandStart = {d}, maxCuts = {d}, uncutAlpha = {d};\n" ++
            "const int settingsRow = {d}, dyeRow = {d}, rangeRow = {d}, gradeRow = {d};\n" ++
            "const float inkNeutral = {d:.2}, inkVariance = {d:.2};\n",
        .{
            first_cloth_band, hero_parts, part_count, prop_band_start, steel_band, band_stride, tile_side, golem_iris_band, ink_bits, ink_mask,
            cut_band_start, max_cuts, uncut_alpha,
            @intFromEnum(MaterialRow.settings), @intFromEnum(MaterialRow.dye), @intFromEnum(MaterialRow.range), @intFromEnum(MaterialRow.grade),
            ink_neutral, ink_variance,
        },
    );
    var inks: [stains.len][]const u8 = undefined;
    for (stains, &inks) |c, *ink| ink.* = fmt("vec3({d:.2},{d:.2},{d:.2})", .{ c[0], c[1], c[2] });
    var dyes: [part_count][]const u8 = undefined;
    var densities: [part_count][]const u8 = undefined;
    var traits: [part_count][]const u8 = undefined;
    for (std.enums.values(Part), &dyes, &densities, &traits) |part, *dye, *density, *trait| {
        const c = Material.fromPigment(part.pigment());
        dye.* = fmt("vec3({d},{d},{d})", .{ c.red, c.green, c.blue });
        density.* = fmt("{d:.1}", .{part.density()});
        const uv: enum { paper, local, world } = switch (part_models.get(part)) {
            .cracked_soul, .chest => unreachable,
            .hero, .pib, .golem => .paper,
            .bird, .bloat, .slime => .local,
            .tree, .snag, .grass, .ruins, .brazier, .floor => .world,
        };
        const cover_index: i32 = if (part.cover()) |painted| @intFromEnum(painted) else -1;
        trait.* = fmt("PartTraits({},{},{},{},{d})", .{ part.procedural(), uv != .world, uv == .paper, part.varied(), cover_index });
    }
    const covers = std.enums.values(terrain.Cover);
    var cover_parts: [covers.len][]const u8 = undefined;
    var cover_tufts: [covers.len][]const u8 = undefined;
    var edge_scales: [covers.len][]const u8 = undefined;
    for (covers, &edge_scales) |c, *scale| scale.* = switch (c) {
        .moss, .lichen => "vec2(5, 5)",
        .light_grass, .dry_grass, .loam => "vec2(12, 3)",
        .sand => "vec2(2, 4)",
        .river_gravel => "vec2(10, 10)",
        .pine_duff => "vec2(4, 13)",
        .red_clay, .dirt, .dark_dirt => "vec2(3, 3)",
    };
    const edge_scale_list = edge_scales;
    var border_ids: []const u8 = "";
    for (std.enums.values(terrain.Border)) |border| {
        border_ids = border_ids ++ fmt("const int border_{s} = {d};\n", .{ @tagName(border), @intFromEnum(border) });
    }
    for (covers, &cover_parts, &cover_tufts) |c, *part, *tuft| {
        part.* = fmt("{d}", .{@intFromEnum(Part.ofCover(c))});
        tuft.* = fmt("{d:.2}", .{Part.ofCover(c).tufts()});
    }
    const cover_part_list = cover_parts;
    const cover_tuft_list = cover_tufts;
    const patterns = std.enums.values(Pattern);
    var rows: [patterns.len * tile_side][]const u8 = undefined;
    for (patterns, 0..) |pattern, i| {
        for (0..tile_side) |y| {
            var bits: u16 = 0;
            for (0..tile_side) |x| {
                const ink = pattern.pixel(x, y);
                std.debug.assert(ink < ink_levels);
                bits |= @as(u16, ink) << @intCast(ink_bits * x);
            }
            rows[i * tile_side + y] = fmt("{d}", .{bits});
        }
    }
    const ink_list = inks;
    const dye_list = dyes;
    const density_list = densities;
    const trait_list = traits;
    const row_list = rows;
    const array = render_target.glslArray;
    break :blk source ++ border_ids ++
        array("vec3", "stains", fmt("{d}", .{stains.len}), &ink_list) ++
        array("vec3", "baseDye", "partCount", &dye_list) ++
        array("float", "patternDensity", "partCount", &density_list) ++
        fmt("const int stonePart = {d}, cliffPart = {d};\n", .{ @intFromEnum(Part.stone), @intFromEnum(Part.cliff) }) ++
        fmt("const int sacPart = {d}, bloatEyePart = {d};\n", .{ @intFromEnum(Part.sac), @intFromEnum(Part.bloat_eye) }) ++
        fmt("const int coverCount = {d}, baseCover = {d};\n", .{ covers.len, @intFromEnum(terrain.Cover.base) }) ++
        array("int", "coverParts", "coverCount", &cover_part_list) ++
        array("vec2", "coverEdgeScale", "coverCount", &edge_scale_list) ++
        array("float", "coverTufts", "coverCount", &cover_tuft_list) ++
        "struct PartTraits { bool plant; bool localUV; bool paper; bool varied; int cover; };\n" ++
        array("PartTraits", "partTraits", "partCount", &trait_list) ++
        array("int", "clothRows", fmt("{d}", .{rows.len}), &row_list);
};

pub const material_glsl = shader_material_data ++ @embedFile("hero_material.glsl");

pub const Slider = enum {
    hue, saturation, contrast, brightness, red, green, blue, smoothness, variance, size, hue_low, hue_high, value_low, value_high,
    spacing, banding, waviness, grit,

    pub fn name(s: Slider) [:0]const u8 {
        return switch (s) {
            .smoothness => "Smoothness", .variance => "Shade variance", .size => "Pixel size",
            .hue => "Hue shift", .saturation => "Saturation", .contrast => "Contrast", .brightness => "Brightness",
            .hue_low => "Minimum hue shift", .hue_high => "Maximum hue shift",
            .value_low => "Minimum brightness", .value_high => "Maximum brightness",
            .red => "Red", .green => "Green", .blue => "Blue",
            .spacing => "Band spacing", .banding => "Band contrast", .waviness => "Band waviness", .grit => "Grit",
        };
    }

    pub fn isRgb(s: Slider) bool {
        return std.mem.indexOfScalar(Slider, &rgb_sliders, s) != null;
    }

    pub fn isGrade(s: Slider) bool {
        return std.mem.indexOfScalar(Slider, &grade_sliders, s) != null;
    }

    pub fn isStrata(s: Slider) bool {
        return std.mem.indexOfScalar(Slider, &strata_sliders, s) != null;
    }

    pub fn valueText(s: Slider, value: u8, buf: []u8) [:0]const u8 {
        if (s.isRgb()) return std.fmt.bufPrintZ(buf, "{d}", .{value}) catch unreachable;
        if (s.isStrata()) return std.fmt.bufPrintZ(buf, "{d}%", .{@as(i32, @intFromFloat(@round(Strata.factor(s, value) * 100)))}) catch unreachable;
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
pub const texture_sliders = [_]Slider{ .smoothness, .variance, .size };
pub const strata_sliders = [_]Slider{ .spacing, .banding, .waviness, .grit };
const range_pairs = [_][2]Slider{ .{ .hue_low, .hue_high }, .{ .value_low, .value_high } };
pub const variation_sliders = blk: {
    var flat: [2 * range_pairs.len]Slider = undefined;
    for (range_pairs, 0..) |pair, i| flat[2 * i ..][0..2].* = pair;
    break :blk flat;
};

comptime {
    var seen = std.EnumSet(Slider).initEmpty();
    for (grade_sliders ++ rgb_sliders ++ texture_sliders ++ variation_sliders ++ strata_sliders) |slider| {
        if (seen.contains(slider)) @compileError("Repeated slider: " ++ @tagName(slider));
        seen.insert(slider);
    }
    for (std.enums.values(Slider)) |slider| {
        if (!seen.contains(slider)) @compileError("Ungrouped slider: " ++ @tagName(slider));
    }
}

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

    pub fn dye(m: Material) rl.Color {
        return rl.Color.init(m.red, m.green, m.blue, 255);
    }

    fn dyeUnit(m: Material) [3]f32 {
        return .{ unit(m.red), unit(m.green), unit(m.blue) };
    }

    fn hsv(m: Material) rl.Vector3 {
        var out = rl.colorToHSV(m.dye());
        // raylib gives black a NaN hue.
        if (std.math.isNan(out.x)) out.x = 0;
        return out;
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
        var bounded = value;
        for (range_pairs) |pair| {
            if (slider == pair[0]) bounded = @min(bounded, m.channel(pair[1]).*);
            if (slider == pair[1]) bounded = @max(bounded, m.channel(pair[0]).*);
        }
        m.channel(slider).* = bounded;
    }

    pub fn colorChip(m: Material) rl.Color {
        return m.adjusted(m.dyeUnit());
    }

    fn adjusted(m: Material, rgb: [3]f32) rl.Color {
        var color: [3]u8 = undefined;
        for (m.grade(), &color) |row, *out| {
            const channel_value = row.x * rgb[0] + row.y * rgb[1] + row.z * rgb[2] + row.w;
            out.* = @import("arena.zig").toByte(std.math.clamp(channel_value, 0, 1));
        }
        return rl.Color.init(color[0], color[1], color[2], 255);
    }

    pub fn inks(m: Material, part: Part) [ink_levels]rl.Color {
        var result: [ink_levels]rl.Color = undefined;
        for (&result, 0..) |*ink, level| ink.* = m.swatch(part, @intCast(level));
        return result;
    }

    fn swatch(m: Material, part: Part, level: u8) rl.Color {
        var color: [3]f32 = undefined;
        for (m.dyeUnit(), stains[level], &color) |channel_value, stain, *out| {
            const factor = std.math.lerp(ink_neutral, stain, ink_variance * unit(m.variance));
            out.* = channel_value * factor / (if (part.onHero()) @as(f32, 1) else ink_neutral);
        }
        return m.adjusted(color);
    }

    pub fn channel(m: *Material, s: Slider) *u8 {
        return fieldOf(m, s);
    }
};

fn fieldOf(owner: anytype, s: Slider) *u8 {
    inline for (std.meta.fields(Slider)) |field| {
        if (comptime @hasField(@TypeOf(owner.*), field.name)) {
            if (s == @field(Slider, field.name)) return &@field(owner, field.name);
        }
    }
    unreachable;
}

// How the cliff part's soil bands lie; every slider's midpoint is the authored look.
pub const Strata = struct {
    spacing: u8 = neutral,
    banding: u8 = neutral,
    waviness: u8 = neutral,
    grit: u8 = neutral,

    pub fn channel(s: *Strata, slider: Slider) *u8 {
        return fieldOf(s, slider);
    }

    // The multiplier the shader applies: spacing widens the bands geometrically, the others scale from none to double.
    pub fn factor(slider: Slider, value: u8) f32 {
        const amount = signedUnit(value);
        return if (slider == .spacing) std.math.exp2(spacing_octaves * amount) else 1 + amount;
    }

    fn factors(s: Strata) rl.Vector4 {
        return .init(factor(.spacing, s.spacing), factor(.banding, s.banding), factor(.waviness, s.waviness), factor(.grit, s.grit));
    }
};
const spacing_octaves: f32 = 1.5;

pub fn channel(looks: *Looks, part: Part, s: Slider) *u8 {
    return if (s.isStrata()) looks.strata.channel(s) else material(looks, part).channel(s);
}

pub fn valueOf(looks: Looks, part: Part, s: Slider) u8 {
    var copy = looks;
    return channel(&copy, part, s).*;
}

pub fn setChannel(looks: *Looks, part: Part, s: Slider, value: u8) void {
    if (s.isStrata()) looks.strata.channel(s).* = value else material(looks, part).setChannel(s, value);
}

pub const Looks = blk: {
    const Recipes = gen.Recipes;
    const defaults = Recipes{};
    const strata = Strata{};
    var fields: [part_count + 2]std.builtin.Type.StructField = undefined;
    fields[part_count] = .{ .name = "generators", .type = Recipes, .default_value_ptr = &defaults, .is_comptime = false, .alignment = @alignOf(Recipes) };
    fields[part_count + 1] = .{ .name = "strata", .type = Strata, .default_value_ptr = &strata, .is_comptime = false, .alignment = @alignOf(Strata) };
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

pub const Trait = std.meta.FieldEnum(Material);

// One part's own settings on a placed object; the traits it leaves unset follow the model's look.
pub const Tailor = struct {
    set: std.EnumSet(Trait) = .initEmpty(),
    values: Material = blank,

    const blank = Material{ .red = 0, .green = 0, .blue = 0 };

    pub fn empty(t: Tailor) bool {
        return t.set.count() == 0;
    }

    pub fn over(t: Tailor, base: Material) Material {
        var m = base;
        inline for (comptime std.meta.fieldNames(Material)) |name| {
            if (t.set.contains(@field(Trait, name))) @field(m, name) = @field(t.values, name);
        }
        for (range_pairs) |pair| {
            const low = m.channel(pair[0]);
            const high = m.channel(pair[1]);
            if (low.* <= high.*) continue;
            if (!t.owns(pair[1])) low.* = high.* else if (!t.owns(pair[0])) high.* = low.* else std.mem.swap(u8, low, high);
        }
        return m;
    }

    pub fn adopt(t: *Tailor, before: Material, after: Material) void {
        inline for (comptime std.meta.fieldNames(Material)) |name| {
            if (@field(before, name) != @field(after, name)) {
                t.set.insert(@field(Trait, name));
                @field(t.values, name) = @field(after, name);
            }
        }
    }

    pub fn owns(t: Tailor, slider: Slider) bool {
        return t.set.contains(traitOf(slider) orelse return false);
    }
};

pub fn traitOf(slider: Slider) ?Trait {
    return world.sameTag(Trait, slider);
}

pub fn tailorable(kind: world.Kind) bool {
    return Model.of(kind).tailored();
}

pub const max_tailored_parts = blk: {
    var most = 0;
    for (std.enums.values(world.Kind)) |kind| {
        if (tailorable(kind)) most = @max(most, Model.of(kind).parts().len);
    }
    break :blk most;
};

fn partIndex(part: Part) usize {
    return std.mem.indexOfScalar(Part, part_models.get(part).parts(), part).?;
}

// A placed object's own settings, one `Tailor` per part of its model in `Model.parts` order.
pub const Tailoring = struct {
    parts: [max_tailored_parts]Tailor = @splat(.{}),

    pub fn of(t: Tailoring, part: Part) Tailor {
        return t.parts[partIndex(part)];
    }

    pub fn at(t: *Tailoring, part: Part) *Tailor {
        return &t.parts[partIndex(part)];
    }

    pub fn empty(t: Tailoring) bool {
        for (t.parts) |p| if (!p.empty()) return false;
        return true;
    }

    pub fn over(t: Tailoring, looks: Looks, model: Model) Looks {
        var worn = looks;
        for (model.parts()) |part| {
            const m = material(&worn, part);
            m.* = t.of(part).over(m.*);
        }
        return worn;
    }
};

// The cut each part of one object wears; null wears the model's look.
pub const Fitting = struct {
    cuts: [max_tailored_parts]?u8 = @splat(null),

    fn cutOf(f: Fitting, part: Part) ?u8 {
        const i = partIndex(part);
        return if (i < f.cuts.len) f.cuts[i] else null;
    }

    pub fn band(f: Fitting, part: Part) u8 {
        return if (f.cutOf(part)) |cut| cut_band_start + cut else part.band();
    }

    pub fn texCoord(f: Fitting, part: Part) f32 {
        return bandOffset(f.band(part));
    }

    pub fn sampledUV(f: Fitting, part: Part, sample: [2]u8) rl.Vector2 {
        return .init(f.texCoord(part) + unit(sample[0]), unit(sample[1]));
    }

    // Stone UVs carry the fog point, so its cut rides in the vertex alpha; opaque wears the model's look.
    pub fn stoneAlpha(f: Fitting) u8 {
        return f.cutOf(.stone) orelse uncut_alpha;
    }
};

pub const Cut = struct { part: Part, tailor: Tailor };

pub const uncut_alpha: u8 = std.math.maxInt(u8);
const cut_band_start: u8 = golem_iris_band + 1;
pub const max_cuts = @as(usize, std.math.maxInt(u8)) + 1 - cut_band_start;

// The distinct own settings a map's objects wear, each at a stable slot the shader reads after the parts.
pub const Cuts = struct {
    slots: [max_cuts]?Cut = @splat(null),

    fn find(c: *const Cuts, cut: Cut) ?u8 {
        for (c.slots, 0..) |slot, i| if (slot) |s| if (std.meta.eql(s, cut)) return @intCast(i);
        return null;
    }

    // Cuts still worn keep their slots, so meshes baked before an edit keep drawing right.
    pub fn sync(c: *Cuts, placements: []const world.Placement) error{TooManyLooks}!void {
        var worn = std.StaticBitSet(max_cuts).initEmpty();
        var it = Worn{ .placements = placements };
        while (it.next()) |cut| if (c.find(cut)) |i| worn.set(i);
        for (&c.slots, 0..) |*slot, i| if (!worn.isSet(i)) {
            slot.* = null;
        };
        it = .{ .placements = placements };
        while (it.next()) |cut| if (c.find(cut) == null) {
            for (&c.slots) |*slot| {
                if (slot.* == null) {
                    slot.* = cut;
                    break;
                }
            } else return error.TooManyLooks;
        };
    }

    pub fn fitting(c: *const Cuts, p: world.Placement) Fitting {
        var f = Fitting{};
        if (!tailorable(p.kind)) return f;
        for (Model.of(p.kind).parts(), p.tailoring.parts[0..Model.of(p.kind).parts().len], 0..) |part, tailor, i| {
            if (!tailor.empty()) f.cuts[i] = c.find(.{ .part = part, .tailor = tailor });
        }
        return f;
    }

    const Worn = struct {
        placements: []const world.Placement,
        index: usize = 0,
        part: usize = 0,

        fn next(w: *Worn) ?Cut {
            while (w.index < w.placements.len) {
                const p = w.placements[w.index];
                const parts = if (tailorable(p.kind)) Model.of(p.kind).parts() else &.{};
                if (w.part >= parts.len) {
                    w.index += 1;
                    w.part = 0;
                    continue;
                }
                const i = w.part;
                w.part += 1;
                if (!p.tailoring.parts[i].empty()) return .{ .part = parts[i], .tailor = p.tailoring.parts[i] };
            }
            return null;
        }
    };
};

const MaterialRow = enum { settings, dye, range, grade };
const grade_rows = 3;
const material_rows = @as(usize, @intFromEnum(MaterialRow.grade)) + grade_rows;
const material_columns = part_count + max_cuts;
const MaterialTexels = [material_rows][material_columns][4]f32;

fn writeMaterial(texels: *MaterialTexels, column: usize, part: Part, m: Material) void {
    const hsv = m.hsv();
    const dye = if (part.varied()) [3]f32{ hsv.x, hsv.y, hsv.z } else m.dyeUnit();
    const range = m.variationRange();
    texels[@intFromEnum(MaterialRow.settings)][column] = .{ @floatFromInt(@intFromEnum(m.pattern)), unit(m.smoothness), unit(m.variance), unit(m.size) };
    texels[@intFromEnum(MaterialRow.dye)][column] = .{ dye[0], dye[1], dye[2], @floatFromInt(@intFromEnum(part)) };
    texels[@intFromEnum(MaterialRow.range)][column] = .{ range.x, range.y, range.z, range.w };
    for (m.grade(), 0..) |g, i| texels[@intFromEnum(MaterialRow.grade) + i][column] = .{ g.x, g.y, g.z, g.w };
}

fn materialTexels(looks: Looks, cuts: *const Cuts, texels: *MaterialTexels) void {
    for (texels) |*r| @memset(r, .{ 0, 0, 0, 0 });
    for (std.enums.values(Part), 0..) |part, i| writeMaterial(texels, i, part, materialOf(looks, part));
    for (cuts.slots, part_count..) |slot, column| if (slot) |cut| {
        writeMaterial(texels, column, cut.part, cut.tailor.over(materialOf(looks, cut.part)));
    };
}

// Every part's material and every cut's, in the `materialData` texture the material GLSL reads, and the cliff strata.
pub const Finishes = struct {
    strata: i32,
    texture: ?rl.Texture2D = null,
    uploaded: ?struct { looks: Looks, cuts: Cuts } = null,

    pub fn require(shader: rl.Shader) !Finishes {
        return .{ .strata = (try render_target.requireLocations(enum { cliffStrata }, shader)).get(.cliffStrata) };
    }

    pub fn deinit(f: *Finishes) void {
        if (f.texture) |t| rl.unloadTexture(t);
        f.* = .{ .strata = f.strata };
    }

    pub fn apply(f: *Finishes, shader: rl.Shader, looks: Looks, cuts: *const Cuts) !void {
        if (f.uploaded) |previous| {
            if (std.meta.eql(previous.looks, looks) and std.meta.eql(previous.cuts, cuts.*)) return;
        }
        var texels: MaterialTexels = undefined;
        materialTexels(looks, cuts, &texels);
        try render_target.uploadFloat(&f.texture, &texels, material_columns, material_rows);
        rl.setShaderValue(shader, f.strata, &looks.strata.factors(), .vec4);
        f.uploaded = .{ .looks = looks, .cuts = cuts.* };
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

fn normalizeRanges(looks: *Looks) void {
    for (std.enums.values(Part)) |part| {
        const m = material(looks, part);
        for (range_pairs) |pair| {
            const low = m.channel(pair[0]);
            const high = m.channel(pair[1]);
            if (low.* > high.*) std.mem.swap(u8, low, high);
        }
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

const world = @import("world.zig");
const terrain = @import("terrain.zig");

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

test "tailored variation ranges stay ordered when defaults or other selected objects differ" {
    const base = Part.leaves.defaults();
    var own = Tailor{};
    var edit = base;
    edit.hue_low = 215;
    edit.value_high = 45;
    own.adopt(base, edit);
    var defaults = base;
    defaults.hue_high = 180;
    defaults.value_low = 90;
    const worn = own.over(defaults);
    try std.testing.expectEqual(defaults.hue_high, worn.hue_low);
    try std.testing.expectEqual(defaults.value_low, worn.value_high);
    var second = edit;
    second.hue_high = 120;
    own.adopt(edit, second);
    const both = own.over(defaults);
    try std.testing.expectEqual(second.hue_high, both.hue_low);
    try std.testing.expectEqual(edit.hue_low, both.hue_high);
}

test "strata midpoints are neutral and old saves inherit the bundled strata" {
    try std.testing.expectEqual(rl.Vector4.init(1, 1, 1, 1), (Strata{}).factors());
    var s = Strata{ .spacing = 255, .banding = 0 };
    try std.testing.expectApproxEqAbs(std.math.exp2(spacing_octaves), s.factors().x, 1e-6);
    try std.testing.expectEqual(@as(f32, 0), s.factors().y);
    s.channel(.grit).* = 7;
    try std.testing.expectEqual(@as(u8, 7), s.grit);
    try std.testing.expectEqual((try bundledLooks()).strata, (try parseLooks("{}")).strata);
}

fn ownRed(p: *world.Placement, part: Part, red: u8) void {
    const own = p.tailoring.at(part);
    own.set.insert(.red);
    own.values.red = red;
}

test "worn cuts keep their slots, a freed slot is reused, and the texture holds each cut after the parts" {
    var placements = [_]world.Placement{
        .{ .kind = .tree, .x = 0, .z = 0 },
        .{ .kind = .tree, .x = 1, .z = 0 },
        .{ .kind = .gate, .x = 2, .z = 0 },
    };
    ownRed(&placements[0], .leaves, 10);
    ownRed(&placements[1], .leaves, 20);
    ownRed(&placements[2], .stone, 30);
    var cuts = Cuts{};
    try cuts.sync(&placements);
    try std.testing.expectEqual(cut_band_start + 1, cuts.fitting(placements[1]).band(.leaves));
    try std.testing.expectEqual(Part.bark.band(), cuts.fitting(placements[1]).band(.bark));
    try std.testing.expectEqual(@as(u8, 2), cuts.fitting(placements[2]).stoneAlpha());
    try std.testing.expectEqual(uncut_alpha, (Fitting{}).stoneAlpha());

    placements[0].tailoring = .{};
    try cuts.sync(&placements);
    try std.testing.expectEqual(Part.leaves.band(), cuts.fitting(placements[0]).band(.leaves));
    try std.testing.expectEqual(cut_band_start + 1, cuts.fitting(placements[1]).band(.leaves));
    ownRed(&placements[0], .bark, 40);
    try cuts.sync(&placements);
    try std.testing.expectEqual(cut_band_start, cuts.fitting(placements[0]).band(.bark));

    var texels: MaterialTexels = undefined;
    const looks = Looks{};
    materialTexels(looks, &cuts, &texels);
    const dye = @intFromEnum(MaterialRow.dye);
    try std.testing.expectEqual(@as(f32, @floatFromInt(@intFromEnum(Part.leaves))), texels[dye][part_count + 1][3]);
    var expected: MaterialTexels = undefined;
    var leaves = looks.leaves;
    leaves.red = 20;
    writeMaterial(&expected, 0, .leaves, leaves);
    for (0..material_rows) |row| try std.testing.expectEqual(expected[row][0], texels[row][part_count + 1]);
}

test "a map wearing more distinct looks than the shader holds is refused" {
    var crowd: [max_cuts + 1]world.Placement = undefined;
    for (&crowd, 0..) |*p, i| {
        p.* = .{ .kind = .grass, .x = 0, .z = 0 };
        const own = p.tailoring.at(.blades);
        own.set = .initMany(&.{ .red, .green });
        own.values.red = @intCast(i % 256);
        own.values.green = @intCast(i / 256);
    }
    var cuts = Cuts{};
    try cuts.sync(crowd[0..max_cuts]);
    try std.testing.expectEqual(@as(u8, std.math.maxInt(u8)), cuts.fitting(crowd[max_cuts - 1]).band(.blades));
    try std.testing.expectError(error.TooManyLooks, cuts.sync(&crowd));
}
