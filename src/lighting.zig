const std = @import("std");
const rl = @import("raylib");
const art = @import("art.zig");
const ground_art = @import("ground_art.zig");
const arena = @import("arena.zig");
const calc = @import("calc.zig");
const terrain = arena.terrain;
const retro = @import("retro.zig");
const game = @import("game.zig");
const wardrobe = @import("wardrobe.zig");
const paper = @import("paper.zig");
const Game = game.Game;
const vision = @import("vision.zig");
const world = @import("world.zig");

const V = rl.Vector3;
const v = V.init;
const gl = rl.gl;
extern var glad_glPixelStorei: *const fn (u32, i32) callconv(if (@import("builtin").os.tag == .windows) .winapi else .c) void;
const gl_unpack_row_length = 0x0CF2;

const sun_size = 2048;
const sun_near = 0.1;
const sun_distance = 40.0;
const sun_far = 2 * sun_distance;
const sun_extent = 46.0;
const face_size = 512;
const lamp_near = 0.24;
const lamp_far = 8.0;
const fire_range = 7.5;
// Each fading foe takes two texture units in a compositing pass.
const max_layers = @min(game.foe_slots, 6);
comptime {
    std.debug.assert(fire_range <= lamp_far);
}

// The compositor reuses units 1.. after every scene draw; scene samplers are rebound after it.
const SceneSampler = enum(i32) {
    visionMask = 5,
    sunlightDepth = 6,
    lanternDepth = 7,
    materialData = 8,
    figureDepth = 13,
    mapData = 14,
    groundData = 15,

    fn slot(s: SceneSampler) i32 {
        return @intFromEnum(s);
    }
};

comptime {
    std.debug.assert(depthSlot(max_layers - 1) < 16);
    for (std.enums.values(SceneSampler)) |s| std.debug.assert(s.slot() < 16);
}

// Project onto the active framebuffer in bottom-left OpenGL pixel coordinates.
const PixelRect = struct {
    x: i32,
    y: i32,
    width: i32,
    height: i32,

    fn edge(ndc: f32, size: i32, upper: bool) i32 {
        const extent: f32 = @floatFromInt(size);
        const pixel = (ndc + 1) * (extent * 0.5);
        const padded = if (upper) @ceil(pixel) + 1 else @floor(pixel) - 1;
        return @intFromFloat(std.math.clamp(padded, 0, extent));
    }

    fn forSphere(view_projection: rl.Matrix, center: V, radius: f32, width: i32, height: i32) ?PixelRect {
        const b = render_target.OrthoProjection.init(view_projection).sphere(center, radius);
        const x = edge(b.x - b.rx, width, false);
        const y = edge(b.y - b.ry, height, false);
        const right = edge(b.x + b.rx, width, true);
        const top = edge(b.y + b.ry, height, true);
        if (x >= right or y >= top) return null;
        return .{ .x = x, .y = y, .width = right - x, .height = top - y };
    }
};
const FadedFoes = struct {
    const Entry = struct {
        foe: usize,
        rect: ?PixelRect,
        depth: f32,

        fn farther(_: void, a: Entry, b: Entry) bool {
            return a.depth > b.depth;
        }
    };
    entries: std.BoundedArray(Entry, game.foe_slots) = .{},
    layers: usize = 0,

    fn project(actors: *const art.Actors, camera: rl.Camera3D, matrix: rl.Matrix, w: i32, h: i32) FadedFoes {
        var faded = FadedFoes{};
        const forward = render_target.cameraForward(camera);
        for (actors.visibility, 0..) |opacity, i| {
            if (opacity <= 0 or opacity >= 1) continue;
            const bounds = actors.foes[i].?.bounds();
            const rect = if (camera.projection == .orthographic)
                PixelRect.forSphere(matrix, bounds.center, bounds.radius, w, h)
            else
                PixelRect{ .x = 0, .y = 0, .width = w, .height = h };
            faded.entries.appendAssumeCapacity(.{ .foe = i, .rect = rect, .depth = rl.math.vector3DotProduct(bounds.center, forward) });
        }
        if (faded.entries.len > max_layers) std.mem.sort(Entry, faded.entries.slice(), {}, Entry.farther);
        var batches = std.mem.window(Entry, faded.entries.constSlice(), max_layers, max_layers);
        while (batches.next()) |batch| {
            var visible: usize = 0;
            for (batch) |entry| visible += @intFromBool(entry.rect != null);
            faded.layers = @max(faded.layers, visible);
        }
        return faded;
    }
};

const Air = struct {
    direction: V,
    direct: V,
    ambient: V,
    mist: V,
};

fn environment(phase: f32) Air {
    const orbit = phase * std.math.tau;
    const elevation = vision.sunElevation(phase);
    const day = vision.daylight(elevation);
    const twilight = (1.0 - @abs(elevation)) * (1.0 - @abs(elevation));
    const evening = 0.5 - 0.5 * @cos(orbit);
    const above = if (elevation >= 0) @as(f32, 1) else -1;
    const horizon = std.math.clamp(@abs(elevation) * 5, 0, 1);
    const direction = rl.math.vector3Normalize(v(-0.86 * @cos(orbit - 0.74) * above, 0.18 + 0.60 * @abs(elevation), 0.46 * above));
    const low_sun = rl.math.vector3Lerp(v(1.28, 0.78, 0.36), v(1.04, 0.74, 1.12), evening);
    const key = rl.math.vector3Lerp(v(0.32, 0.42, 0.68), rl.math.vector3Lerp(v(1.28, 1.12, 0.90), low_sun, twilight), day);
    const air = rl.math.vector3Lerp(v(0.088, 0.129, 0.199), v(0.32, 0.39, 0.40), day);
    const haze = rl.math.vector3Lerp(v(0.46, 0.35, 0.26), v(0.39, 0.31, 0.46), evening);
    const ambient = rl.math.vector3Lerp(v(0.075, 0.115, 0.186), v(0.35, 0.42, 0.50), day);
    return .{
        .direction = direction,
        .direct = rl.math.vector3Scale(key, horizon * 1.24),
        .ambient = rl.math.vector3Lerp(ambient, haze, 0.14 * twilight),
        .mist = rl.math.vector3Lerp(air, haze, 0.62 * twilight),
    };
}

const render_target = @import("render_target.zig");
const depthTarget = render_target.depthTarget;
const loadShader = render_target.loadShader;
const Grove = @import("grove.zig").Mesh;

// Snap in light space so static shadow edges hold still while the view pans.
// The coarse whole-texel step lets the cached static casters survive ~2 m of travel.
const sun_snap_texels = 89;
const sun_steps = 8192;
fn sunTarget(direction: V, focus: V) V {
    const right = rl.math.vector3Normalize(rl.math.vector3CrossProduct(v(0, 1, 0), direction));
    const up = rl.math.vector3CrossProduct(direction, right);
    const step: f32 = sun_snap_texels * sun_extent / @as(f32, sun_size);
    const x = @round(rl.math.vector3DotProduct(focus, right) / step) * step;
    const y = @round(rl.math.vector3DotProduct(focus, up) / step) * step;
    const depth = @round(rl.math.vector3DotProduct(focus, direction) / step) * step;
    return rl.math.vector3Add(rl.math.vector3Add(rl.math.vector3Scale(right, x), rl.math.vector3Scale(up, y)), rl.math.vector3Scale(direction, depth));
}

const Uniform = enum { sunlightVP, lightDirection, directColor, ambientColor, fogColor, lantern, itemCount, @"itemLights[0]", sightCircle, solidFoe, premultiply, eye, viewSource, terrainPass, figureMask, playView, groundFlat, groundLowest, groundExtent, groundBlockCount, stoneCount, trunkCount, brazierCount, model, time, flamePass };
const Uniforms = render_target.Locations(Uniform);
const LayerUniform = enum { @"opacity[0]", @"bounds[0]", layerCount, rank };

const cube_faces = [_]struct { direction: V, up: V }{
    .{ .direction = v(1, 0, 0), .up = v(0, -1, 0) },
    .{ .direction = v(-1, 0, 0), .up = v(0, -1, 0) },
    .{ .direction = v(0, 1, 0), .up = v(0, 0, 1) },
    .{ .direction = v(0, -1, 0), .up = v(0, 0, -1) },
    .{ .direction = v(0, 0, 1), .up = v(0, -1, 0) },
    .{ .direction = v(0, 0, -1), .up = v(0, -1, 0) },
};
const atlas_columns = 3;
const atlas_rows = std.math.divCeil(usize, cube_faces.len, atlas_columns) catch unreachable;

// The lantern shader finds a face by axis and sign, then projects onto that face's camera axes: x = direction × up.
const cube_glsl = blk: {
    const fmt = std.fmt.comptimePrint;
    var rights: [cube_faces.len][]const u8 = undefined;
    var ups: [cube_faces.len][]const u8 = undefined;
    var faces: [2][3]usize = undefined;
    for (cube_faces, 0..) |face, i| {
        const d = face.direction;
        const u = face.up;
        const axis: usize = if (d.x != 0) 0 else if (d.y != 0) 1 else 2;
        const sign = d.x + d.y + d.z;
        faces[@intFromBool(sign > 0)][axis] = i;
        rights[i] = fmt("vec3({d}, {d}, {d})", .{ d.y * u.z - d.z * u.y, d.z * u.x - d.x * u.z, d.x * u.y - d.y * u.x });
        ups[i] = fmt("vec3({d}, {d}, {d})", .{ u.x, u.y, u.z });
    }
    const size = fmt("{d}", .{cube_faces.len});
    const right_list = rights;
    const up_list = ups;
    break :blk render_target.glslArray("vec3", "faceRight", size, &right_list) ++ render_target.glslArray("vec3", "faceUp", size, &up_list) ++
        fmt("const ivec3 positiveFace = ivec3({d}, {d}, {d}), negativeFace = ivec3({d}, {d}, {d});\n", .{ faces[1][0], faces[1][1], faces[1][2], faces[0][0], faces[0][1], faces[0][2] });
};

// GLSL 330 requires constant indices when accessing sampler arrays.
const layer_fragment = blk: {
    const fmt = std.fmt.comptimePrint;
    var samples: []const u8 = "";
    for (0..max_layers) |i| samples = samples ++ fmt("readLayer({0d}, colors[{0d}], depths[{0d}]);\n", .{i});
    break :blk render_target.glsl(fmt("#define MAX_LAYERS {d}\n", .{max_layers}) ++
        @embedFile("foe_layer.frag") ++ "\nvoid main() {\n" ++ samples ++ "writeRank();\n}\n");
};

fn colorSlot(i: usize) i32 {
    return @intCast(1 + 2 * i);
}

fn depthSlot(i: usize) i32 {
    return colorSlot(i) + 1;
}

fn bindLayer(i: usize, color: ?u32, depth: ?u32) void {
    inline for (.{ .{ colorSlot(i), color }, .{ depthSlot(i), depth } }) |unit| {
        gl.rlActiveTextureSlot(unit[0]);
        if (unit[1]) |id| gl.rlEnableTexture(id) else gl.rlDisableTexture();
    }
}

const MapRow = enum(u8) { footprint, span, axis, trunk, brazier };
const map_rows = @typeInfo(MapRow).@"enum".fields.len;
// Below every ground level: marks a cell with no pond in the ground texture.
const dry_water: f32 = -1e6;

const surface_fragment = blk: {
    const source = @embedFile("surface.frag");
    const sight_geometry = std.fmt.comptimePrint(
        \\uniform sampler2D mapData;
        \\uniform int {s};
        \\vec4 stoneFootprint(int i) {{ return texelFetch(mapData, ivec2(i, {d}), 0); }}
        \\vec2 stoneSpan(int i) {{ return texelFetch(mapData, ivec2(i, {d}), 0).xy; }}
        \\mat2 stoneFrame(int i) {{ vec2 a = texelFetch(mapData, ivec2(i, {d}), 0).xy; return mat2(a.x, a.y, -a.y, a.x); }}
        \\vec3 trunkAt(int i) {{ return texelFetch(mapData, ivec2(i, {d}), 0).xyz; }}
        \\vec4 brazierAt(int i) {{ return texelFetch(mapData, ivec2(i, {d}), 0); }}
        \\const float visionCell = {d}, flatSightEye = {d};
        \\
    , .{ map_count_names, @intFromEnum(MapRow.footprint), @intFromEnum(MapRow.span), @intFromEnum(MapRow.axis), @intFromEnum(MapRow.trunk), @intFromEnum(MapRow.brazier), vision.cell_size, flat_sight_eye }) ++
        std.fmt.comptimePrint("const float sightSourceRadius = {d}, groundFeather = {d}, featherRatio = {d}, featherCap = {d}, dayReach = {d}, fireReach = {d}, falloffFraction = {d}, murkReach = {d};\n", .{
            arena.visibility.sight_source_radius, arena.visibility.ground_feather, arena.visibility.feather_ratio, arena.visibility.feather_cap, vision.day_radius, vision.fire_reach, vision.falloff_fraction, vision.murk_reach,
        });
    const layout = std.fmt.comptimePrint("#define ATLAS_COLUMNS {d}\nconst float floorY = {d}, groundTag = {d}, cliffTag = {d}, waterTag = {d}, landTagTolerance = {d};\n", .{
        atlas_columns, arena.floor_y, ground_art.ground_tag, ground_art.cliff_tag, ground_art.water_tag, ground_art.land_tag_tolerance,
    }) ++ art.stone_uv_glsl ++ cube_glsl;
    const golden = paper.golden_angle;
    const shapes = std.fmt.comptimePrint("const float trunkCorner = {d}, diagonalScale = {d};\nconst mat2 goldenTurn = mat2({d}, {d}, {d}, {d});\n", .{
        @import("trunks.zig").corner, @import("trunks.zig").diagonal, @cos(golden), @sin(golden), -@sin(golden), @cos(golden),
    });
    const lighting_constants = std.fmt.comptimePrint("uniform vec3 itemLights[{d}];\n", .{game.item_capacity}) ++ std.fmt.comptimePrint("const float sunDepthSpan = {d}, sunExtent = {d}, fireRange = {d}, visionSpan = {d};\nconst vec2 lanternClip = vec2({d}, {d});\n", .{
        sun_far - sun_near, sun_extent, fire_range, vision.span, lamp_near, lamp_far,
    });
    const ground_glsl = std.fmt.comptimePrint(
        \\uniform sampler2D groundData;
        \\uniform bool groundFlat;
        \\uniform float groundLowest;
        \\uniform vec2 groundExtent;
        \\const float groundCell = {d}, groundHalf = {d}, dryWater = {d}, groundStride = {d};
        \\const int groundSide = {d}, coverPlane = {d};
        \\
    , .{ terrain.cell, terrain.half, dry_water, terrain.climb, terrain.side, @as(usize, @intFromEnum(GroundPlane.cover)) * terrain.side }) ++ ground_texel_glsl;
    const banks = bank_table: {
        var turns: [terrain.turns.len][]const u8 = undefined;
        for (terrain.turns, &turns) |d, *turn| turn.* = std.fmt.comptimePrint("ivec2({d},{d})", .{ d[0], d[1] });
        var profiles: [terrain.profiles.len][]const u8 = undefined;
        for (terrain.profiles, &profiles) |p, *profile| profile.* = std.fmt.comptimePrint("vec4({d},{d},{d},{d})", .{ p.cut[0], p.cut[1], p.knee[0], p.knee[1] });
        const turn_list = turns;
        const profile_list = profiles;
        break :bank_table render_target.glslArray("ivec2", "turns", "", &turn_list) ++ render_target.glslArray("vec4", "bankProfiles", "", &profile_list);
    };
    break :blk render_target.glsl(layout ++ shapes ++ sight_geometry ++ ground_glsl ++ banks ++ lighting_constants ++ fog_glsl ++ dither_glsl ++ render_target.luma_glsl ++ wardrobe.material_glsl ++ source);
};

const fog_glsl = sightGlsl("groundSight", vision.ground_channels) ++ sightGlsl("objectSight", vision.object_channels);

fn sightGlsl(comptime name: []const u8, comptime channels: vision.Channels) []const u8 {
    return "vec2 " ++ name ++ "(vec4 texel) { return texel." ++ channels.explored ++ channels.live ++ "; }\n";
}

// The ground texture stacks one side-square block of texels per plane: the cell's shape, then its cover.
const GroundPlane = enum { shape, cover };
const ground_planes = @typeInfo(GroundPlane).@"enum".fields.len;

// Ramps slope on one axis, so two occupied slope channels mark a flat cell with rounded corners.
fn groundTexel(k: terrain.Cell, corners: u32) [4]f32 {
    return .{ k.y, if (corners == 0) k.gx else @floatFromInt(corners), if (corners == 0) k.gz else 1, if (k.wet) k.water else dry_water };
}

fn coverTexel(g: *const terrain.Ground, index: usize) [4]f32 {
    const k = g.cells[index];
    const x = index % terrain.side;
    const y = index / terrain.side;
    const uniform = uniform: {
        if (x == 0 or y == 0 or x + 1 == terrain.side or y + 1 == terrain.side) break :uniform false;
        for (y - 1..y + 2) |row| {
            const first = terrain.index(x - 1, row);
            for (g.cells[first..][0..3]) |neighbor| if (neighbor.cover != k.cover) break :uniform false;
        }
        break :uniform true;
    };
    return .{ @floatFromInt(@intFromEnum(k.cover)), @floatFromInt(@intFromEnum(k.border)), @floatFromInt(@intFromBool(uniform)), 0 };
}

fn coverUploadRows(g: *const terrain.Ground, version: u64) ?struct { first: usize, end: usize } {
    const rows = g.coverRowsSince(version) orelse return null;
    return .{ .first = rows.first -| 1, .end = @min(terrain.side, rows.end + 1) };
}

test "painting cover invalidates the surrounding uniform neighborhoods and undo restores them" {
    const g = try std.testing.allocator.create(terrain.Ground);
    defer std.testing.allocator.destroy(g);
    g.buildSurface(&.{});
    const middle = terrain.side / 2;
    const center = terrain.index(middle, middle);
    try std.testing.expectEqual(@as(f32, 1), coverTexel(g, center)[2]);
    g.setCover(center, .dirt, .tiled);
    const rows = coverUploadRows(g, 0).?;
    try std.testing.expectEqual(@as(usize, middle - 1), rows.first);
    try std.testing.expectEqual(@as(usize, middle + 2), rows.end);
    const texel = coverTexel(g, center);
    try std.testing.expectEqual(@as(f32, @intFromEnum(terrain.Cover.dirt)), texel[0]);
    try std.testing.expectEqual(@as(f32, @intFromEnum(terrain.Border.tiled)), texel[1]);
    for (middle - 2..middle + 3) |y| for (middle - 2..middle + 3) |x| {
        const mixed = x >= middle - 1 and x <= middle + 1 and y >= middle - 1 and y <= middle + 1;
        try std.testing.expectEqual(!mixed, coverTexel(g, terrain.index(x, y))[2] == 1);
    };
    g.setCover(center, .moss, .tiled);
    for (middle - 1..middle + 2) |y| for (middle - 1..middle + 2) |x| {
        try std.testing.expectEqual(@as(f32, 1), coverTexel(g, terrain.index(x, y))[2]);
    };
    for ([_]usize{ 0, terrain.side - 1 }) |edge| {
        const version = g.cover_version;
        try std.testing.expectEqual(@as(f32, 0), coverTexel(g, terrain.index(edge, middle))[2]);
        try std.testing.expectEqual(@as(f32, 0), coverTexel(g, terrain.index(middle, edge))[2]);
        g.setCover(terrain.index(middle, edge), .sand, .inherit);
        const clipped = coverUploadRows(g, version).?;
        try std.testing.expectEqual(edge -| 1, clipped.first);
        try std.testing.expectEqual(@min(terrain.side, edge + 2), clipped.end);
    }
}

const ground_texel_glsl = blk: {
    std.debug.assert(terrain.corner_bits * terrain.turns.len <= std.math.floatMantissaBits(f32) + 1);
    break :blk std.fmt.comptimePrint(
        \\bool hasCorners(vec4 k) {{ return k.y != 0.0 && k.z != 0.0; }}
        \\int cornerProfile(vec4 k, int n) {{ return ((int(k.y) >> ({d} * n)) & {d}) - 1; }}
        \\
    , .{ terrain.corner_bits, terrain.corner_mask });
};

// Named as the surface shader's count uniforms, which are declared from these names.
const MapCounts = struct { groundBlockCount: i32, stoneCount: i32, trunkCount: i32, brazierCount: i32 };
const flat_sight_eye = arena.floor_y + terrain.stride_reach;
const map_count_names = blk: {
    var names: []const u8 = "";
    for (std.meta.fieldNames(MapCounts), 0..) |name, i| names = names ++ (if (i == 0) "" else ", ") ++ name;
    break :blk names;
};

const FireRow = std.BoundedArray([4]f32, arena.max_drawn_braziers);

fn fireRow(fires: []const arena.Brazier) FireRow {
    var row = FireRow{};
    for (fires) |fire| row.appendAssumeCapacity(.{ fire.pos.x, fire.pos.y, fire.pos.z, if (fire.kind == .brazier) 1 else 0.42 });
    return row;
}

// Stone footprints at body height, then each gate's lintel, whose span starts above the floor.
fn mapTexels(allocator: std.mem.Allocator, area: *arena.Arena, fires: *const FireRow) !struct { texels: [][4]f32, width: usize, counts: MapCounts } {
    const blocks = area.opaqueBlocks();
    const gates = area.gates();
    const trees = area.trees();
    const stones = blocks.len + gates.len;
    const width = @max(arena.max_drawn_braziers, stones, trees.len);
    const texels = try allocator.alloc([4]f32, width * map_rows);
    @memset(texels, .{ 0, 0, 0, 0 });
    const at = struct {
        fn cell(t: [][4]f32, w: usize, row: MapRow, i: usize) *[4]f32 {
            return &t[@as(usize, @intFromEnum(row)) * w + i];
        }
    }.cell;
    const stone = struct {
        fn write(t: [][4]f32, w: usize, i: usize, box: arena.Block) void {
            at(t, w, .footprint, i).* = .{ box.x, box.z, box.w, box.d };
            at(t, w, .span, i).* = .{ box.top, box.bottom, 0, 0 };
            at(t, w, .axis, i).* = .{ box.turn.c, box.turn.s, 0, 0 };
        }
    }.write;
    for (blocks, 0..) |box, i| stone(texels, width, i, box);
    for (gates, blocks.len..) |gate, i| stone(texels, width, i, gate.lintel());
    var trunk_count: usize = 0;
    if (area.groundMap().flat) {
        for (trees, area.sight().trunk_tops) |tree, top| {
            if (!arena.visibility.spansEye(arena.floor_y + tree.lift, top, flat_sight_eye)) continue;
            at(texels, width, .trunk, trunk_count).* = .{ tree.x, tree.z, tree.footRadius(), 0 };
            trunk_count += 1;
        }
    }
    @memcpy(texels[@as(usize, @intFromEnum(MapRow.brazier)) * width ..][0..fires.len], fires.constSlice());
    return .{ .texels = texels, .width = width, .counts = .{
        .groundBlockCount = @intCast(blocks.len),
        .stoneCount = @intCast(stones),
        .trunkCount = @intCast(trunk_count),
        .brazierCount = @intCast(fires.len),
    } };
}

const dither_glsl = "float screenDither(vec2 pixel) {\n    return fract(52.9829189 * fract(dot(floor(pixel), vec2(0.06711056, 0.00583715))));\n}\n";

const shadow_fragment = render_target.glsl(dither_glsl ++ @embedFile("shadow.frag"));

pub const Renderer = struct {
    sun: rl.RenderTexture2D,
    sun_static: rl.RenderTexture2D,
    static_target: ?V = null,
    lamp: rl.RenderTexture2D,
    surface: rl.Shader,
    shadow: rl.Shader,
    shadow_uniforms: art.ShadowUniforms,
    composite: rl.Shader,
    layer_uniforms: render_target.Locations(LayerUniform),
    layers: [max_layers]?rl.RenderTexture2D = @splat(null),
    figure_mask: ?rl.RenderTexture2D = null,
    paper: rl.Texture2D,
    visibility: rl.Texture2D,
    uploaded_vision: vision.RowVersions = @splat(0),
    terrain_fade: vision.TerrainFade = .{},
    uniforms: Uniforms,
    materials: wardrobe.Finishes,
    screen: retro.Screen = .{},
    previous_actors: ?art.Actors = null,
    previous_light: V = v(0, 0, 0),
    sunlight_matrix: rl.Matrix = undefined,
    grove: Grove,
    figures: art.Figures = .{},
    map_data: ?rl.Texture2D = null,
    ground_data: ?rl.Texture2D = null,
    ground_serial: u64 = 0,
    cover_version: u64 = 0,
    map_version: u64 = 0,
    uploaded_fires: FireRow = .{},
    map_recipes: @import("generation.zig").Recipes = .{},
    // The editor's floor, props and live objects; null in play.
    scene: ?Scene = null,

    pub const Live = struct {
        ctx: *const anyopaque,
        // `model` is the surface shader's model-matrix uniform, or -1 when drawing depth with the shadow shader.
        draw: *const fn (ctx: *const anyopaque, shader: rl.Shader, pass: art.Pass, model: i32) void,
    };

    pub const Scene = struct {
        props: art.Props,
        live: ?Live = null,
        overlay: ?struct { ctx: *const anyopaque, draw: *const fn (*const anyopaque) void } = null,
        moved: bool = false,
    };

    pub fn init(recipes: @import("generation.zig").Recipes, map: *const world.World, area: *arena.Arena) !Renderer {
        var grove = try Grove.init(map, recipes, area.cuts(), area.groundMap());
        errdefer grove.deinit();
        const sun = try depthTarget(sun_size, sun_size, false);
        errdefer rl.unloadRenderTexture(sun);
        const sun_static = try depthTarget(sun_size, sun_size, false);
        errdefer rl.unloadRenderTexture(sun_static);
        const lamp = try depthTarget(face_size * atlas_columns, face_size * atlas_rows, false);
        errdefer rl.unloadRenderTexture(lamp);
        const surface = try loadShader(render_target.glsl(@embedFile("surface.vert")), surface_fragment, error.SurfaceShaderFailed);
        errdefer rl.unloadShader(surface);
        const shadow = try loadShader(null, shadow_fragment, error.ShadowShaderFailed);
        errdefer rl.unloadShader(shadow);
        const composite = try loadShader(render_target.glsl(@embedFile("foe_layer.vert")), layer_fragment, error.LayerShaderFailed);
        errdefer rl.unloadShader(composite);
        inline for (0..max_layers) |i| {
            const color = colorSlot(i);
            const depth = depthSlot(i);
            rl.setShaderValue(composite, rl.getShaderLocation(composite, std.fmt.comptimePrint("colors[{d}]", .{i})), &color, .int);
            rl.setShaderValue(composite, rl.getShaderLocation(composite, std.fmt.comptimePrint("depths[{d}]", .{i})), &depth, .int);
        }
        const grain = try @import("hero.zig").loadPaper();
        errdefer rl.unloadTexture(grain);
        const blank = rl.genImageColor(vision.side, vision.side, .blank);
        defer rl.unloadImage(blank);
        const visibility = try rl.loadTextureFromImage(blank);
        errdefer rl.unloadTexture(visibility);
        rl.setTextureFilter(visibility, .bilinear);
        rl.setTextureWrap(visibility, .clamp);
        try render_target.bindSamplers(SceneSampler, surface);
        const uniforms = render_target.locations(Uniform, surface);
        uniforms.put(surface, .model, rl.math.matrixIdentity());
        return .{ .visibility = visibility, .grove = grove, .sun = sun, .sun_static = sun_static, .lamp = lamp, .surface = surface, .paper = grain, .uniforms = uniforms, .materials = try .require(surface), .shadow = shadow,
            .shadow_uniforms = render_target.locations(art.ShadowUniform, shadow), .composite = composite, .layer_uniforms = render_target.locations(LayerUniform, composite) };
    }

    fn mapIsCurrent(r: *const Renderer, area: *arena.Arena) bool {
        return r.map_data != null and r.map_version == area.groundMap().serial and area.trunkRecipes().sameTrunks(r.map_recipes);
    }

    fn uploadMap(r: *Renderer, area: *arena.Arena) !void {
        const fires = fireRow(r.props(area).braziers);
        if (r.mapIsCurrent(area)) {
            if (std.mem.eql(u8, std.mem.sliceAsBytes(r.uploaded_fires.constSlice()), std.mem.sliceAsBytes(fires.constSlice()))) return;
            if (fires.len > 0) rl.updateTextureRec(r.map_data.?, .init(0, @intFromEnum(MapRow.brazier), @floatFromInt(fires.len), 1), &fires.buffer);
            r.set(.brazierCount, @as(i32, @intCast(fires.len)));
            r.uploaded_fires = fires;
            return;
        }
        const data = try mapTexels(std.heap.page_allocator, area, &fires);
        defer std.heap.page_allocator.free(data.texels);
        try render_target.uploadFloat(&r.map_data, data.texels.ptr, @intCast(data.width), map_rows);
        r.map_version = area.groundMap().serial;
        r.uploaded_fires = fires;
        r.map_recipes = area.trunkRecipes();
        inline for (comptime std.meta.fieldNames(MapCounts)) |name| r.set(@field(Uniform, name), @field(data.counts, name));
        r.dropCachedShadows();
    }

    var ground_texels: [ground_planes][terrain.count][4]f32 = undefined;

    // The drawn ground is the editor's while it is open, so this follows its build serial, not the map version.
    fn uploadGround(r: *Renderer, area: *arena.Arena) !void {
        try ground_art.bakeGround(r.props(area).ground);
        const ground = r.props(area).ground;
        const shape = &ground_texels[@intFromEnum(GroundPlane.shape)];
        const cover = &ground_texels[@intFromEnum(GroundPlane.cover)];
        if (r.ground_data) |texture| if (r.ground_serial == ground.serial) {
            const rows = coverUploadRows(ground, r.cover_version) orelse return;
            const first = rows.first * terrain.side;
            const end = rows.end * terrain.side;
            for (cover[first..end], first..) |*c, i| c.* = coverTexel(ground, i);
            const y = @intFromEnum(GroundPlane.cover) * @as(usize, terrain.side) + rows.first;
            rl.updateTextureRec(texture, .init(0, @floatFromInt(y), terrain.side, @floatFromInt(rows.end - rows.first)), &cover[first]);
            r.cover_version = ground.cover_version;
            return;
        };
        for (shape, cover, ground.cells, ground.corners, 0..) |*s, *c, k, corners, i| {
            s.* = groundTexel(k, corners);
            c.* = coverTexel(ground, i);
        }
        try render_target.uploadFloat(&r.ground_data, &ground_texels, terrain.side, terrain.side * ground_planes);
        r.ground_serial = ground.serial;
        r.cover_version = ground.cover_version;
        r.set(.groundFlat, ground.flat);
        r.set(.groundLowest, ground.lowest);
        r.set(.groundExtent, rl.Vector2.init(ground.hx, ground.hz));
    }

    pub fn deinit(r: *Renderer) void {
        r.materials.deinit();
        if (r.map_data) |texture| rl.unloadTexture(texture);
        if (r.ground_data) |texture| rl.unloadTexture(texture);
        if (r.figure_mask) |mask| rl.unloadRenderTexture(mask);
        for (r.layers) |optional| if (optional) |layer| rl.unloadRenderTexture(layer);
        rl.unloadShader(r.composite);

        rl.unloadShader(r.shadow);
        rl.unloadTexture(r.paper);
        rl.unloadTexture(r.visibility);
        r.screen.deinit();
        rl.unloadRenderTexture(r.sun);
        rl.unloadRenderTexture(r.sun_static);
        rl.unloadRenderTexture(r.lamp);
        rl.unloadShader(r.surface);
        r.grove.deinit();
        r.figures.deinit();
        ground_art.releaseGround();
    }

    // Ground and vegetation depth is cached; each actor change starts from a copy of it.
    fn sunlightMap(r: *Renderer, actors: *const art.Actors, direction: V, target: V, rebuild_static: bool, area: *arena.Arena) rl.Matrix {
        const camera = rl.Camera3D{ .position = rl.math.vector3Add(target, rl.math.vector3Scale(direction, sun_distance)), .target = target, .up = v(0, 1, 0), .fovy = sun_extent, .projection = .orthographic };
        if (rebuild_static) {
            rl.beginTextureMode(r.sun_static);
            rl.clearBackground(.white);
            gl.rlSetClipPlanes(sun_near, sun_far);
            rl.beginMode3D(camera);
            art.world(&r.grove, .sun, r.shadow, r.props(area));
            rl.endMode3D();
            rl.endTextureMode();
        }
        render_target.blit(r.sun_static.id, r.sun.id, sun_size, sun_size, render_target.depth_buffer_bit);
        rl.beginTextureMode(r.sun);
        defer rl.endTextureMode();
        gl.rlSetClipPlanes(sun_near, sun_far);
        rl.beginMode3D(camera);
        defer rl.endMode3D();
        actors.castShadows(&r.figures, null, r.shadow, r.shadow_uniforms);
        r.drawLiveShadows();
        return render_target.activeViewProjection();
    }

    fn drawLiveShadows(r: *Renderer) void {
        if (r.scene) |scene| if (scene.live) |live| {
            r.solidShadows();
            live.draw(live.ctx, r.shadow, .sun, -1);
        };
    }

    fn solidShadows(r: *const Renderer) void {
        art.solidShadows(r.shadow, r.shadow_uniforms);
    }

    fn props(r: *const Renderer, area: *arena.Arena) art.Props {
        return if (r.scene) |scene| scene.props else art.Props.loaded(area);
    }

    fn lanternMap(r: *Renderer, actors: *const art.Actors, pos: V, area: *arena.Arena) void {
        rl.beginTextureMode(r.lamp);
        defer rl.endTextureMode();
        rl.clearBackground(.white);
        gl.rlSetClipPlanes(lamp_near, lamp_far);
        const projection = rl.math.matrixPerspective(std.math.pi / 2.0, 1, lamp_near, lamp_far);
        for (cube_faces, 0..) |face, i| {
            const camera = rl.Camera3D{ .position = pos, .target = rl.math.vector3Add(pos, face.direction), .up = face.up, .fovy = 90, .projection = .perspective };
            rl.beginMode3D(camera);
            gl.rlSetMatrixProjection(projection);
            gl.rlViewport(@intCast(i % atlas_columns * face_size), @intCast(i / atlas_columns * face_size), face_size, face_size);
            actors.castLamp(&r.grove, &r.figures, .{ .origin = pos, .direction = face.direction, .near = lamp_near, .far = lamp_far }, r.shadow, r.shadow_uniforms, r.props(area));
            r.drawLiveShadows();
            rl.endMode3D();
        }
    }

    fn shadowChanges(r: *const Renderer, actors: *const art.Actors, direction: V, target: V) struct { sun: bool, static_sun: bool, lamp: bool } {
        // The lamp is attached to the hero pose. Camera changes, flashes,
        // translucent particles and smoke do not move any shadow caster.
        const live_moved = if (r.scene) |scene| scene.moved else false;
        const moved = live_moved or (if (r.previous_actors) |*previous| !std.meta.eql(previous.*, actors.*) else true);
        const static_sun = r.static_target == null or !std.meta.eql(r.static_target.?, target) or !std.meta.eql(r.previous_light, direction);
        return .{ .lamp = moved, .static_sun = static_sun, .sun = moved or static_sun };
    }

    fn drawShadows(r: *Renderer, actors: *const art.Actors, direction: V, held: V, focus: V, area: *arena.Arena) rl.Matrix {
        const target = sunTarget(direction, focus);
        const changed = r.shadowChanges(actors, direction, target);
        if (!changed.sun) return r.sunlight_matrix;
        const near = gl.rlGetCullDistanceNear();
        const far = gl.rlGetCullDistanceFar();
        defer gl.rlSetClipPlanes(near, far);
        rl.beginShaderMode(r.shadow);
        defer rl.endShaderMode();
        r.solidShadows();
        r.sunlight_matrix = r.sunlightMap(actors, direction, target, changed.static_sun, area);
        r.static_target = target;
        r.previous_light = direction;
        if (changed.lamp) {
            r.lanternMap(actors, held, area);
            r.previous_actors = actors.*;
        }
        return r.sunlight_matrix;
    }

    fn prepareLayers(r: *Renderer, width: i32, height: i32, needed: usize) !void {
        for (r.layers[0..needed]) |*optional| {
            if (optional.*) |layer| if (layer.depth.width == width and layer.depth.height == height) continue;
            const scene = gl.rlGetActiveFramebuffer();
            defer gl.rlEnableFramebuffer(scene);
            _ = try render_target.ensure(optional, width, height, true);
        }
    }

    fn prepareFigureMask(r: *Renderer, width: i32, height: i32) !void {
        _ = try render_target.ensure(&r.figure_mask, width, height, false);
    }

    pub fn dropCachedShadows(r: *Renderer) void {
        r.static_target = null;
        r.previous_actors = null;
    }

    pub fn foeVisibility(r: *const Renderer) *const [game.foe_slots]f32 {
        return &r.previous_actors.?.visibility;
    }

    pub fn adoptTerrain(r: *Renderer, map: *const world.World) void {
        r.grove.adoptTerrain(map);
    }

    pub fn loadMap(r: *Renderer, map: *const world.World, area: *arena.Arena) !void {
        try area.load(map);
        r.dropCachedShadows();
        try r.grove.rebuild(map, area.cuts(), area.groundMap());
    }

    fn set(r: *const Renderer, uniform: Uniform, value: anytype) void {
        r.uniforms.put(r.surface, uniform, value);
    }

    fn samplerTexture(r: *const Renderer, sampler: SceneSampler) ?u32 {
        return switch (sampler) {
            .visionMask => r.visibility.id,
            .sunlightDepth => r.sun.depth.id,
            .lanternDepth => r.lamp.depth.id,
            .materialData => if (r.materials.texture) |data| data.id else null,
            .figureDepth => if (r.figure_mask) |mask| mask.depth.id else null,
            .mapData => if (r.map_data) |data| data.id else null,
            .groundData => if (r.ground_data) |data| data.id else null,
        };
    }

    fn bindSceneSamplers(r: *const Renderer) void {
        for (std.enums.values(SceneSampler)) |sampler| {
            const texture = r.samplerTexture(sampler) orelse continue;
            gl.rlActiveTextureSlot(sampler.slot());
            gl.rlEnableTexture(texture);
        }
        gl.rlActiveTextureSlot(0);
    }

    fn drawFigureMask(r: *Renderer) void {
        const mask = r.figure_mask orelse return;
        const scene = gl.rlGetActiveFramebuffer();
        gl.rlActiveTextureSlot(SceneSampler.figureDepth.slot());
        gl.rlDisableTexture();
        gl.rlActiveTextureSlot(0);
        gl.rlEnableFramebuffer(mask.id);
        rl.clearBackground(.blank);
        gl.rlColorMask(false, false, false, false);
        r.set(.figureMask, true);
        r.figures.hero.draw(r.surface, r.paper.id);
        gl.rlDrawRenderBatchActive();
        r.set(.figureMask, false);
        gl.rlColorMask(true, true, true, true);
        gl.rlEnableFramebuffer(scene);
        r.bindSceneSamplers();
    }

    fn drawTranslucent(r: *Renderer, g: *const Game, effects: *const art.EffectLayers, area: *arena.Arena) void {
        r.set(.solidFoe, false);
        gl.rlColorMask(true, true, true, false);
        paper.translucent(art.EffectLayers.draw, .{ effects, g, r.props(area).braziers, area });
    }

    fn drawGelAndEffects(r: *Renderer, g: *const Game, actors: *const art.Actors, effects: *const art.EffectLayers, area: *arena.Arena) void {
        paper.translucent(drawOpaqueFoeMembranes, .{ r, actors });
        r.drawTranslucent(g, effects, area);
    }

    fn drawOpaqueFoeMembranes(r: *Renderer, actors: *const art.Actors) void {
        for (actors.visibility, 0..) |opacity, i| {
            if (opacity < 1) continue;
            actors.drawMembrane(i, &r.figures, r.surface, r.paper.id);
        }
    }

    fn drawFoesAndEffects(r: *Renderer, g: *const Game, actors: *const art.Actors, camera: rl.Camera3D, faded: *const FadedFoes, area: *arena.Arena) void {
        r.set(.solidFoe, true);
        for (actors.visibility, 0..) |opacity, i| {
            if (opacity >= 1) actors.drawFoe(i, &r.figures, r.surface, r.paper.id);
        }
        var effects: art.EffectLayers = undefined;
        effects.prepare(g, camera, r.props(area).braziers);
        r.drawGelAndEffects(g, actors, &effects, area);
        if (faded.layers == 0) return;
        var batches = std.mem.window(FadedFoes.Entry, faded.entries.constSlice(), max_layers, max_layers);
        while (batches.next()) |batch| r.compositeFoes(g, actors, &effects, batch, area);
    }

    fn compositeFoes(r: *Renderer, g: *const Game, actors: *const art.Actors, effects: *const art.EffectLayers, batch: []const FadedFoes.Entry, area: *arena.Arena) void {
        const scene = gl.rlGetActiveFramebuffer();
        var limits: [max_layers][4]i32 = undefined;
        var opacities: [max_layers]f32 = undefined;
        var count: usize = 0;
        var region: [4]i32 = .{ std.math.maxInt(i32), std.math.maxInt(i32), 0, 0 };
        gl.rlEnableScissorTest();
        defer gl.rlDisableScissorTest();
        for (batch) |entry| {
            const rect = entry.rect orelse continue;
            const foe = entry.foe;
            const layer = r.layers[count].?;
            limits[count] = .{ rect.x, rect.y, rect.x + rect.width, rect.y + rect.height };
            opacities[count] = actors.visibility[foe];
            region = .{ @min(region[0], rect.x), @min(region[1], rect.y), @max(region[2], rect.x + rect.width), @max(region[3], rect.y + rect.height) };
            count += 1;
            gl.rlScissor(rect.x, rect.y, rect.width, rect.height);
            gl.rlEnableFramebuffer(layer.id);
            gl.rlColorMask(true, true, true, true);
            rl.clearBackground(.blank);
            r.set(.solidFoe, true);
            actors.drawFoe(foe, &r.figures, r.surface, r.paper.id);
            gl.rlDrawRenderBatchActive();
            // The isolated shell needs coverage and front-surface depth even where
            // the background shows through. Store premultiplied RGB and true alpha.
            gl.rlSetBlendFactorsSeparate(gl.rl_src_alpha, gl.rl_one_minus_src_alpha, gl.rl_one, gl.rl_one_minus_src_alpha, gl.rl_func_add, gl.rl_func_add);
            rl.beginBlendMode(.custom_separate);
            actors.drawMembrane(foe, &r.figures, r.surface, r.paper.id);
            rl.endBlendMode();
            // Foreground gel and effects belong in both the occupied and empty versions
            // of this pixel. The isolated foe depth rejects anything behind it, and the
            // premultiplied blend weights the rest by the layer's own coverage.
            r.set(.premultiply, true);
            gl.rlSetBlendFactorsSeparate(gl.rl_dst_alpha, gl.rl_one_minus_src_alpha, gl.rl_zero, gl.rl_one, gl.rl_func_add, gl.rl_func_add);
            rl.beginBlendMode(.custom_separate);
            gl.rlColorMask(true, true, true, false);
            r.drawGelAndEffects(g, actors, effects, area);
            rl.endBlendMode();
            r.set(.premultiply, false);
        }
        if (count == 0) return;
        gl.rlEnableFramebuffer(scene);
        gl.rlScissor(region[0], region[1], region[2] - region[0], region[3] - region[1]);
        rl.beginShaderMode(r.composite);
        const active: i32 = @intCast(count);
        r.layer_uniforms.put(r.composite, .layerCount, active);
        rl.setShaderValueV(r.composite, r.layer_uniforms.get(.@"opacity[0]"), &opacities, .float, active);
        rl.setShaderValueV(r.composite, r.layer_uniforms.get(.@"bounds[0]"), &limits, .ivec4, active);
        for (r.layers[0..count], 0..) |optional, i| bindLayer(i, optional.?.texture.id, optional.?.depth.id);
        gl.rlActiveTextureSlot(0);
        // Each rank still tests against opaque scene geometry. Foe layers
        // blend back-to-front in the order of their actual surfaces at this pixel.
        gl.rlDisableDepthMask();
        for (0..count) |i| {
            r.layer_uniforms.put(r.composite, .rank, @as(i32, @intCast(i)));
            rl.drawTriangle3D(v(-1, -1, 0), v(3, -1, 0), v(-1, 3, 0), .white);
            gl.rlDrawRenderBatchActive();
        }
        gl.rlEnableDepthMask();
        for (0..count) |i| bindLayer(i, null, null);
        r.bindSceneSamplers();
        rl.beginShaderMode(r.surface);
    }

    fn updateVisibility(r: *Renderer, g: *const Game, area: *arena.Arena) ?*const vision.TerrainFade {
        if (r.scene == null and !area.groundMap().flat) {
            if (r.terrain_fade.update(&g.vision, g.time, area.groundMap().serial)) |rect|
                uploadVisibility(r.visibility, &r.terrain_fade.pixels, rect);
            return &r.terrain_fade;
        }
        if (r.terrain_fade.source != null) {
            r.terrain_fade.source = null;
            uploadVisibility(r.visibility, &g.vision.pixels, .{ .y0 = 0, .y1 = vision.side });
            r.uploaded_vision = g.vision.row_versions;
        } else if (vision.changedRows(&r.uploaded_vision, &g.vision.row_versions)) |rows| {
            uploadVisibility(r.visibility, &g.vision.pixels, .{ .y0 = rows.first, .y1 = rows.end });
            @memcpy(r.uploaded_vision[rows.first..rows.end], g.vision.row_versions[rows.first..rows.end]);
        }
        return null;
    }

    fn uploadVisibility(texture: rl.Texture2D, pixels: *const vision.Pixels, bounds: vision.PixelRect) void {
        const width = bounds.x1 - bounds.x0;
        const rect = rl.Rectangle.init(@floatFromInt(bounds.x0), @floatFromInt(bounds.y0), @floatFromInt(width), @floatFromInt(bounds.y1 - bounds.y0));
        if (width != vision.side) glad_glPixelStorei(gl_unpack_row_length, vision.side);
        defer if (width != vision.side) glad_glPixelStorei(gl_unpack_row_length, 0);
        rl.updateTextureRec(texture, rect, &pixels[bounds.y0 * vision.side + bounds.x0]);
    }

    pub fn presentFrozen(r: *Renderer, settings: *const retro.Settings, fx_time: f32) !void {
        // A film-only edit can enable the post-processing shader on an existing raster.
        try r.screen.prepare(settings);
        r.screen.present(settings, fx_time);
    }

    pub fn draw(r: *Renderer, g: *const Game, camera: rl.Camera3D, phase: f32, settings: *const retro.Settings, fx_time: f32, looks: wardrobe.Looks, area: *arena.Arena) !void {
        // The editor rebakes changed recipes on its worker while the old meshes keep drawing.
        if (r.scene == null and try r.grove.apply(looks.generators, area.groundMap())) {
            area.applyTrunks(looks.generators);
            r.dropCachedShadows();
        }
        try r.uploadMap(area);
        try r.uploadGround(area);
        try r.materials.apply(r.surface, looks, area.cuts());
        const filtered = settings.active();
        try r.screen.prepare(settings);
        const air = environment(phase);
        const fade = r.updateVisibility(g, area);
        const actors = art.Actors.withTerrainFade(g, fade, area);
        try r.figures.build(&actors, g);
        const w = if (filtered) r.screen.target.?.texture.width else rl.getRenderWidth();
        const h = if (filtered) r.screen.target.?.texture.height else rl.getRenderHeight();
        try r.prepareFigureMask(w, h);
        const held = actors.lantern();
        gl.rlDisableBackfaceCulling();
        const focus = v(camera.target.x, 0, camera.target.z);
        // Shading follows the clock continuously; the shadow map steps, so its static casters stay cached between steps.
        const shadow_direction = environment(@floor(phase * sun_steps) / sun_steps).direction;
        const light_matrix = r.drawShadows(&actors, shadow_direction, held, focus, area);
        if (filtered) {
            r.screen.setFocus(camera, g.focusPoint());
            r.screen.begin(.black);
        }
        r.set(.sunlightVP, light_matrix);
        r.set(.lightDirection, air.direction);
        const rain = if (r.scene == null) g.weather.rain() else 0;
        r.set(.directColor, rl.math.vector3Scale(air.direct, 1 - 0.22 * rain));
        r.set(.ambientColor, air.ambient);
        r.set(.fogColor, air.mist);
        r.set(.lantern, held);
        var lights: std.BoundedArray(V, game.item_capacity) = .{};
        for (g.items.constSlice()) |p| {
            if (!g.vision.everything and (calc.distSquaredXZ(g.pos, p) > vision.day_radius * vision.day_radius or area.sight().sightCoverage(g.pos, p) <= 0)) continue;
            lights.appendAssumeCapacity(art.crackedSoulCenter(p));
        }
        r.set(.itemCount, @as(i32, @intCast(lights.len)));
        if (lights.len > 0) rl.setShaderValueV(r.surface, r.uniforms.get(.@"itemLights[0]"), &lights.buffer, .vec3, @intCast(lights.len));
        r.set(.eye, camera.position);
        r.set(.time, fx_time);
        const perspective = camera.projection == .perspective;
        const toward_eye = if (perspective) camera.position else rl.math.vector3Negate(render_target.cameraForward(camera));
        r.set(.viewSource, rl.Vector4.init(toward_eye.x, toward_eye.y, toward_eye.z, @floatFromInt(@intFromBool(perspective))));
        r.set(.sightCircle, v(g.pos.x, g.pos.z, g.vision.reach));
        r.set(.playView, r.scene == null);
        rl.beginMode3D(camera);
        if (filtered) r.screen.matchWindowAspect();
        const faded = FadedFoes.project(&actors, camera, render_target.activeViewProjection(), w, h);
        r.prepareLayers(w, h, faded.layers) catch |err| {
            rl.endMode3D();
            gl.rlEnableBackfaceCulling();
            if (filtered) rl.endTextureMode();
            return err;
        };
        rl.beginShaderMode(r.surface);
        r.drawFigureMask();
        r.set(.terrainPass, true);
        art.world(&r.grove, .view, r.surface, r.props(area));
        gl.rlDrawRenderBatchActive();
        r.figures.chests.draw(r.surface, r.paper.id);
        if (r.scene) |scene| if (scene.live) |live| live.draw(live.ctx, r.surface, .view, r.uniforms.get(.model));
        gl.rlColorMask(true, true, true, false);
        ground_art.water(r.props(area).ground, r.surface);
        r.set(.terrainPass, false);
        r.set(.solidFoe, true);
        r.figures.hero.draw(r.surface, r.paper.id);
        r.set(.solidFoe, false);
        r.figures.birds.mesh.draw(r.surface, r.paper.id);
        r.figures.flyers.mesh.draw(r.surface, r.paper.id);
        const braziers = r.props(area).braziers;
        art.drawCoals(g.time, braziers);
        gl.rlDrawRenderBatchActive();
        r.set(.flamePass, true);
        r.set(.time, g.time);
        paper.translucent(art.drawFlames, .{ camera, braziers });
        r.set(.flamePass, false);
        r.set(.time, fx_time);
        r.drawFoesAndEffects(g, &actors, camera, &faded, area);
        gl.rlColorMask(true, true, true, true);
        rl.endShaderMode();
        if (lights.len > 0) {
            gl.rlColorMask(true, true, true, false);
            paper.translucent(art.drawCrackedSouls, .{ lights.constSlice(), g.time });
            gl.rlColorMask(true, true, true, true);
        }
        if (r.scene == null and g.weather.drawsSky()) {
            gl.rlColorMask(true, true, true, false);
            paper.translucent(@import("weather.zig").draw, .{ g.weather, g.pos, &g.vision, air.direction, vision.sunElevation(phase), area });
            gl.rlColorMask(true, true, true, true);
        }
        if (r.scene) |scene| if (scene.overlay) |overlay| overlay.draw(overlay.ctx);
        rl.endMode3D();
        gl.rlEnableBackfaceCulling();
        if (filtered) {
            rl.endTextureMode();
            r.screen.present(settings, fx_time);
        }
    }
};

pub fn checkFoeLayers(r: *Renderer, area: *arena.Arena) !void {
    const side = 256;
    const probe_foes = 3;
    const target = try rl.loadRenderTexture(side, side);
    defer rl.unloadRenderTexture(target);
    try r.prepareLayers(side, side, probe_foes);
    var probe = r.*;
    probe.figures = .{};
    defer probe.figures.deinit();
    // Isolate compositing from the change in illumination a fading caster produces.
    probe.surface = try loadShader(null, render_target.glsl(
        \\in vec2 fragTexCoord;
        \\in vec4 fragColor;
        \\out vec4 finalColor;
        \\uniform sampler2D texture0;
        \\uniform bool premultiply;
        \\void main() {
        \\    finalColor = texture(texture0, fragTexCoord) * fragColor;
        \\    if (premultiply) finalColor.rgb *= finalColor.a;
        \\}
    ), error.FoeLayerProbeShader);
    defer rl.unloadShader(probe.surface);
    probe.uniforms = render_target.locations(Uniform, probe.surface);
    const at = area.braziers()[0].pos;
    var g = Game.with(.{ .pos = v(at.x, 0, at.z + 2), .time = 1.4 }, area);
    g.clearFoes();
    g.foes[0] = .spawn(.pib, v(at.x - 0.20, 0, at.z + 0.03));
    g.foes[0].flash = 1;
    g.foes[1] = .spawn(.pib, v(at.x + 0.19, 0, at.z));
    g.foes[2] = .spawn(.pib, v(at.x + 0.30, 0, at.z + 0.28));
    g.foes[2].state = .windup;
    g.foes[2].timer = 0.29;
    g.fx.stains[0] = .{ .pos = v(at.x, 0, at.z - 0.4), .size = 0.8, .life = @import("fx.zig").Stain.lifetime };
    const center = v(at.x, 0.9, at.z);
    const camera = game.playCamera(center, 2.8);
    var actors = art.Actors.init(&g, area);
    try probe.figures.build(&actors, &g);
    const subsets = 1 << probe_foes;
    const mixed = subsets;
    const empty_unobstructed = mixed + 1;
    const full_unobstructed = mixed + 2;
    var frames: [full_unobstructed + 1][]rl.Color = undefined;
    var loaded: usize = 0;
    defer for (frames[0..loaded]) |pixels| rl.unloadImageColors(pixels);
    for (0..frames.len) |i| {
        const mask = if (i == full_unobstructed) subsets - 1 else if (i == empty_unobstructed) 0 else i;
        for (actors.visibility[0..probe_foes], 0..) |*opacity, foe| {
            opacity.* = if (i == mixed) 0.5 else @floatFromInt((mask >> @intCast(foe)) & 1);
        }
        const Scene = struct {
            probe: *Renderer,
            area: *arena.Arena,
            g: *const Game,
            actors: *const art.Actors,
            camera: rl.Camera3D,
            occluder: ?V,
            pub fn draw(s: @This()) void {
                if (s.occluder) |p| rl.drawCube(p, 0.20, 0.85, 0.18, .blue);
                rl.beginShaderMode(s.probe.surface);
                const faded = FadedFoes.project(s.actors, s.camera, render_target.activeViewProjection(), side, side);
                s.probe.drawFoesAndEffects(s.g, s.actors, s.camera, &faded, s.area);
                gl.rlColorMask(true, true, true, true);
                rl.endShaderMode();
            }
        };
        const occluder = if (i <= mixed) v(at.x + 0.30, 0.66, at.z + 0.50) else null;
        const frame = try @import("capture.zig").renderTarget(target, camera, Scene{ .probe = &probe, .area = area, .g = &g, .actors = &actors, .camera = camera, .occluder = occluder });
        defer rl.unloadImage(frame);
        frames[i] = try rl.loadImageColors(frame);
        loaded += 1;
    }
    // Independent 50% opacities give each opaque subset equal weight.
    var crossing: usize = 0;
    var triple: usize = 0;
    var occluded: usize = 0;
    for (frames[mixed], 0..) |pixel, i| {
        if (!std.meta.eql(frames[0][i], frames[1][i]) and !std.meta.eql(frames[0][i], frames[2][i])) {
            if (!std.meta.eql(frames[1][i], frames[2][i]) and std.meta.eql(frames[1][i], frames[3][i])) crossing += 1;
            if (!std.meta.eql(frames[0][i], frames[4][i])) triple += 1;
        }
        if (std.meta.eql(frames[0][i], frames[subsets - 1][i]) and
            !std.meta.eql(frames[empty_unobstructed][i], frames[full_unobstructed][i])) occluded += 1;
        inline for (.{ "r", "g", "b" }) |channel| {
            var sum: i32 = 0;
            for (frames[0..subsets]) |reference| sum += @field(reference[i], channel);
            if (@abs(subsets * @as(i32, @field(pixel, channel)) - sum) > subsets * 2) return error.FoeBlendMismatch;
        }
    }
    if (crossing == 0) return error.FoeLayerProbeMissedCrossing;
    if (triple == 0) return error.FoeLayerProbeMissedTripleOverlap;
    if (occluded == 0) return error.FoeLayerProbeMissedOccluder;
}

test "offscreen fades retain their batch positions without reserving framebuffers" {
    var actors: art.Actors = undefined;
    actors.visibility = @splat(0);
    const count = max_layers + 1;
    for (0..count) |i| {
        actors.visibility[i] = 0.5;
        const x: f32 = if (i == 0 or i == max_layers) 0 else 100;
        actors.foes[i] = .{ .pib = .{ .pos = v(x, 0, @floatFromInt(i)), .face = v(0, 0, 1) } };
    }
    var camera = game.playCamera(v(0, 0, 0), 10);
    const matrix = rl.math.matrixOrtho(-5, 5, -5, 5, 0.1, 50);
    const faded = FadedFoes.project(&actors, camera, matrix, 256, 256);
    try std.testing.expectEqual(count, faded.entries.len);
    try std.testing.expectEqual(@as(usize, 1), faded.layers);
    try std.testing.expect(faded.entries.get(0).rect != null and faded.entries.get(max_layers).rect != null);
    for (faded.entries.constSlice()[1..max_layers]) |entry| try std.testing.expectEqual(null, entry.rect);
    actors.visibility[0] = 0;
    actors.visibility[max_layers] = 0;
    try std.testing.expectEqual(@as(usize, 0), FadedFoes.project(&actors, camera, matrix, 256, 256).layers);
    camera.projection = .perspective;
    try std.testing.expectEqual(max_layers - 1, FadedFoes.project(&actors, camera, matrix, 256, 256).layers);
}

test "fade layer clips orthographic silhouettes in framebuffer pixels" {
    const view = rl.math.matrixLookAt(v(1, 2, 3), v(1, 2, 0), v(0, 1, 0));
    const projection = rl.math.matrixOrtho(-4, 4, -2, 2, 0.1, 20);
    const m = rl.math.matrixMultiply(view, projection);
    inline for (.{ .{ 800, 400 }, .{ 320, 144 } }) |size| {
        const w, const h = size;
        const rect = PixelRect.forSphere(m, v(3, 1, 0), 0.5, w, h).?;
        try std.testing.expectEqual(PixelRect{
            .x = w * 11 / 16 - 1,
            .y = h / 8 - 1,
            .width = w / 8 + 2,
            .height = h / 4 + 2,
        }, rect);
        const corner = PixelRect.forSphere(m, v(-3, 4, 0), 0.5, w, h).?;
        try std.testing.expectEqual(@as(i32, 0), corner.x);
        try std.testing.expectEqual(@as(i32, h), corner.y + corner.height);
        try std.testing.expect(PixelRect.forSphere(m, v(7, 2, 0), 0.5, w, h) == null);
    }
}

test "shadow maps follow weapon poses and light direction independently of cosmetic effects" {
    const area = try arena.testArena();
    defer area.destroy();
    var g = Game.fresh(area);
    // A pib holds still between frames; a slime's idle breathing is a real caster change.
    for (&g.foes) |*f| f.hp = 0;
    g.foes[0] = .spawn(.pib, v(-3.5, 0, -0.8));
    var actors = art.Actors.init(&g, area);
    const sun = environment(vision.noon).direction;
    const target = sunTarget(sun, g.pos);
    var r: Renderer = undefined;
    r.scene = null;
    r.previous_actors = null;
    r.previous_light = sun;
    r.static_target = target;
    try std.testing.expect(r.shadowChanges(&actors, sun, target).lamp);
    r.previous_actors = actors;
    g.time += 1;
    g.shake = 1;
    g.flash = 0.4;
    actors = art.Actors.init(&g, area);
    try std.testing.expect(!r.shadowChanges(&actors, sun, target).sun);
    const panned = r.shadowChanges(&actors, sun, v(target.x + 2, target.y, target.z));
    try std.testing.expect(panned.static_sun and panned.sun and !panned.lamp);
    r.scene = .{ .props = art.Props.loaded(area), .moved = true };
    const edit = r.shadowChanges(&actors, sun, target);
    try std.testing.expect(edit.sun and edit.lamp);
    r.scene = null;
    const new_sun = r.shadowChanges(&actors, environment(vision.midnight).direction, target);
    try std.testing.expect(new_sun.sun and !new_sun.lamp);
    g.pos.x += 0.01;
    actors = art.Actors.init(&g, area);
    try std.testing.expect(r.shadowChanges(&actors, sun, target).lamp);
    g.foes[0].state = .windup;
    g.foes[0].timer = 0.4;
    r.previous_actors = art.Actors.init(&g, area);
    g.foes[0].timer -= 0.02;
    actors = art.Actors.init(&g, area);
    const tell = r.shadowChanges(&actors, sun, target);
    try std.testing.expect(tell.sun and tell.lamp);
    r.previous_actors = actors;
    g.foes[0].hp = 0;
    actors = art.Actors.init(&g, area);
    try std.testing.expect(r.shadowChanges(&actors, sun, target).lamp);
}

test "day and night wrap at dawn and the horizon handoff fades the directional source" {
    const day = environment(vision.noon);
    const night = environment(vision.midnight);
    try std.testing.expect(day.direct.x > night.direct.x and day.ambient.x > night.ambient.x);
    try std.testing.expect(day.direction.y > 0 and night.direction.y > 0);
    try std.testing.expect(environment(0).direct.x == 0);
    try std.testing.expectApproxEqAbs(environment(0).mist.y, environment(1).mist.y, 0.0001);
}

test "horizon mist shifts from amber at sunrise to violet at sunset" {
    const sunrise = environment(0).mist;
    const sunset = environment(0.5).mist;
    try std.testing.expect(sunrise.x > sunrise.y and sunrise.y > sunrise.z);
    try std.testing.expect(sunset.z > sunset.x and sunset.x > sunset.y);
}

test "each lantern atlas view maps receiver distance to the depth used for comparison" {
    const projection = rl.math.matrixPerspective(std.math.pi / 2.0, 1, lamp_near, lamp_far);
    const center = v(3.1, 1.26, -2.7);
    for (cube_faces) |face| {
        const view = rl.math.matrixLookAt(center, rl.math.vector3Add(center, face.direction), face.up);
        const vp = rl.math.matrixMultiply(view, projection);
        for ([_]f32{ 0.26, 1.0, 7.5 }) |distance| {
            const p = rl.math.vector3Add(center, rl.math.vector3Scale(face.direction, distance));
            const clip = rl.math.quaternionTransform(.{ .x = p.x, .y = p.y, .z = p.z, .w = 1.0 }, vp);
            try std.testing.expectApproxEqAbs(@as(f32, 0), clip.x / clip.w, 0.00001);
            try std.testing.expectApproxEqAbs(@as(f32, 0), clip.y / clip.w, 0.00001);
            const depth = lamp_far / (lamp_far - lamp_near) * (1.0 - lamp_near / distance);
            try std.testing.expectApproxEqAbs(depth, 0.5 * (clip.z / clip.w + 1), 0.00001);
        }
    }
}

test "flat floor sight passes below lifted masonry and trunks" {
    const area = try arena.Arena.create();
    defer area.destroy();
    var w = world.World{};
    defer w.deinit();
    _ = try w.add(.{ .kind = .tree, .x = 3, .z = 1, .scale = world.min_scale, .lift = -world.max_lift });
    _ = try w.add(.{ .kind = .tree, .x = -3, .z = 1 });
    _ = try w.add(.{ .kind = .tree, .x = 0, .z = 1, .lift = world.max_lift });
    _ = try w.add(.{ .kind = .pier, .x = 6, .z = 1, .lift = world.max_lift, .shape = .{ .w = 0.7, .d = 0.5, .top = 2 } });
    _ = try w.add(.{ .kind = .pier, .x = 9, .z = 1, .shape = .{ .w = 0.7, .d = 0.5, .top = 2 } });
    try area.loadEditor(&w);
    for ([_]f32{ -3, 9, 0, 6 }, [_]f32{ 0, 0, 1, 1 }) |x, expected| {
        try std.testing.expectEqual(expected, area.sight().sightTransmission(v(x, 0, -1), v(x, 0, 3)).object);
    }
    const data = try mapTexels(std.testing.allocator, area, &fireRow(area.braziers()));
    defer std.testing.allocator.free(data.texels);
    try std.testing.expectEqual(@as(i32, 1), data.counts.trunkCount);
    try std.testing.expectEqual(@as(f32, -3), data.texels[@intFromEnum(MapRow.trunk) * data.width][0]);
}

test "the map texture cache distinguishes arenas and changed trunk recipes" {
    const first = try arena.Arena.create();
    defer first.destroy();
    const second = try arena.Arena.create();
    defer second.destroy();
    try first.loadEditor(&.{});
    try second.loadEditor(&.{});
    try std.testing.expectEqual(first.version(), second.version());
    var r: Renderer = undefined;
    r.map_data = std.mem.zeroes(rl.Texture2D);
    r.map_recipes = .{};
    for ([_]*arena.Arena{ first, second }) |cached| {
        r.map_version = cached.groundMap().serial;
        try std.testing.expect(r.mapIsCurrent(cached));
        try std.testing.expect(!r.mapIsCurrent(if (cached == first) second else first));
    }
    second.applyTrunks(.{ .tree = .{ .seed_variation = 19 } });
    try std.testing.expect(!r.mapIsCurrent(second));
}

test "map light texels follow a moved editor fixture and the extra ghost, then return to play" {
    var w = world.World{};
    defer w.deinit();
    const original = world.Placement{ .kind = .brazier, .x = 1, .z = 3 };
    _ = try w.add(original);
    const area = try arena.Arena.create();
    defer area.destroy();
    try area.loadEditor(&w);
    var r: Renderer = undefined;
    r.scene = null;
    const play = fireRow(r.props(area).braziers);
    var live: [arena.max_drawn_braziers]arena.Brazier = @splat(arena.brazierOf(original));
    live[0].pos.x += 2;
    live[live.len - 1] = arena.brazierOf(.{ .kind = .wall_torch, .x = -4, .z = 3, .lift = 1 });
    var props = art.Props.loaded(area);
    props.braziers = &live;
    r.scene = .{ .props = props };
    const editor_fires = fireRow(r.props(area).braziers);
    const data = try mapTexels(std.testing.allocator, area, &editor_fires);
    defer std.testing.allocator.free(data.texels);
    const row = data.texels[@as(usize, @intFromEnum(MapRow.brazier)) * data.width ..];
    try std.testing.expectEqual(@as(i32, live.len), data.counts.brazierCount);
    try std.testing.expectEqual(play.get(0)[0] + 2, row[0][0]);
    const ghost = live[live.len - 1].pos;
    try std.testing.expectEqual([4]f32{ ghost.x, ghost.y, ghost.z, 0.42 }, row[live.len - 1]);
    r.scene = null;
    try std.testing.expectEqualSlices([4]f32, play.constSlice(), fireRow(r.props(area).braziers).constSlice());
}
