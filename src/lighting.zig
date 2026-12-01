const std = @import("std");
const rl = @import("raylib");
const art = @import("art.zig");
const arena = @import("arena.zig");
const retro = @import("retro.zig");
const game = @import("game.zig");
const wardrobe = @import("wardrobe.zig");
const Game = game.Game;
const vision = @import("vision.zig");

const V = rl.Vector3;
const v = V.init;
const gl = rl.gl;
const sun_size = 2048;
const sun_near = 0.1;
const sun_far = 80.0;
const sun_distance = 40.0;
const sun_extent = 46.0;
const face_size = 512;
const lamp_near = 0.24;
const lamp_far = 8.0;
// Lantern and brazier light stays inside the lantern shadow's far plane.
const fire_range = 7.5;
// Each fading foe takes two texture units in a compositing pass.
const max_layers = @min(game.foe_slots, 6);
// The compositor reuses units 1.. after every court draw; scene samplers are rebound after it.
const vision_slot: i32 = 5;
comptime {
    std.debug.assert(fire_range <= lamp_far);
}
const sun_slot: i32 = 6;
const lamp_slot: i32 = 7;
const figure_slot: i32 = 13;

comptime {
    std.debug.assert(colorSlot(max_layers - 1) + 1 < 16);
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
        const m = view_projection;
        const c = rl.math.vector3Transform(center, m);
        const rx = radius * rl.math.vector3Length(v(m.m0, m.m4, m.m8));
        const ry = radius * rl.math.vector3Length(v(m.m1, m.m5, m.m9));
        const x = edge(c.x - rx, width, false);
        const y = edge(c.y - ry, height, false);
        const right = edge(c.x + rx, width, true);
        const top = edge(c.y + ry, height, true);
        if (x >= right or y >= top) return null;
        return .{ .x = x, .y = y, .width = right - x, .height = top - y };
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
    const dusk = (1.0 - @abs(elevation)) * (1.0 - @abs(elevation));
    const above = if (elevation >= 0) @as(f32, 1) else -1;
    const horizon = std.math.clamp(@abs(elevation) * 5, 0, 1);
    const direction = rl.math.vector3Normalize(v(-0.86 * @cos(orbit - 0.74) * above, 0.18 + 0.60 * @abs(elevation), 0.46 * above));
    const key = rl.math.vector3Lerp(v(0.34, 0.44, 0.70), v(1.28, 1.12 - 0.49 * dusk, 0.90 - 0.53 * dusk), day);
    const air = rl.math.vector3Lerp(v(0.095, 0.138, 0.204), v(0.32, 0.39, 0.40), day);
    return .{
        .direction = direction,
        .direct = rl.math.vector3Scale(key, horizon),
        .ambient = rl.math.vector3Lerp(v(0.095, 0.145, 0.225), v(0.44, 0.52, 0.62), day),
        .mist = rl.math.vector3Lerp(air, v(0.43, 0.33, 0.32), 0.62 * dusk),
    };
}

const depthTarget = @import("render_target.zig").depthTarget;
const gl_depth_buffer_bit: i32 = 0x0100;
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

const Uniform = enum { sunlightVP, lightDirection, directColor, ambientColor, fogColor, lantern, sightCircle, solidFoe, premultiply, eye, viewSource, terrainPass, figureMask };
const Uniforms = std.EnumArray(Uniform, i32);

fn uniformLocations(shader: rl.Shader) Uniforms {
    var uniforms = Uniforms.initUndefined();
    inline for (comptime std.enums.values(Uniform)) |key| uniforms.set(key, rl.getShaderLocation(shader, @tagName(key)));
    return uniforms;
}

fn loadShader(vertex: ?[:0]const u8, fragment: ?[:0]const u8, failure: anyerror) !rl.Shader {
    const shader = try rl.loadShaderFromMemory(vertex, fragment);
    if (shader.id == gl.rlGetShaderIdDefault()) return failure;
    return shader;
}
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

// GLSL 330 requires constant indices when accessing sampler arrays.
const layer_fragment = blk: {
    const fmt = std.fmt.comptimePrint;
    var samples: []const u8 = "";
    for (0..max_layers) |i| samples = samples ++ fmt("readLayer({0d}, colors[{0d}], depths[{0d}]);\n", .{i});
    break :blk "#version 330\n" ++ fmt("#define MAX_LAYERS {d}\n", .{max_layers}) ++
        @embedFile("foe_layer.frag") ++ "\nvoid main() {\n" ++ samples ++ "writeRank();\n}\n";
};

fn colorSlot(i: usize) i32 {
    return @intCast(1 + 2 * i);
}

const surface_fragment = blk: {
    const source = @embedFile("court.frag");
    @setEvalBranchQuota(400000);
    var boxes: []const u8 = "";
    var heights: []const u8 = "";
    for (arena.blocks, 0..) |box, i| {
        if (i > 0) boxes = boxes ++ ",";
        boxes = boxes ++ std.fmt.comptimePrint("vec4({d},{d},{d},{d})", .{ box.x, box.z, box.w, box.d });
        heights = heights ++ std.fmt.comptimePrint("{d},", .{box.top});
    }
    const lintel = arena.lintel_size;
    const center = arena.lintel_center;
    const sight_geometry = "const vec4 stoneFootprints[] = vec4[](" ++ boxes ++
        std.fmt.comptimePrint(",vec4({d},{d},{d},{d}));\n", .{ center.x, center.z, lintel.x / 2, lintel.z / 2 }) ++
        "const float stoneTops[] = float[](" ++ heights ++ std.fmt.comptimePrint("{d});\n", .{center.y + lintel.y / 2}) ++
        std.fmt.comptimePrint("const int groundBlockCount = {d};\nconst float lintelBottom = {d}, visionCell = {d};\n", .{
            arena.blocks.len, center.y - lintel.y / 2, vision.cell_size,
        }) ++
        std.fmt.comptimePrint("const float sightSourceRadius = {d}, groundFeather = {d}, featherRatio = {d}, featherCap = {d}, dayReach = {d}, fireReach = {d}, falloffFraction = {d};\n", .{
            arena.sight_source_radius, arena.ground_feather, arena.feather_ratio, arena.feather_cap, vision.day_radius, vision.fire_reach, vision.falloff_fraction,
        });
    var trunks: []const u8 = "";
    for (arena.trees, 0..) |tree, i| {
        if (i > 0) trunks = trunks ++ ",";
        trunks = trunks ++ std.fmt.comptimePrint("vec3({d},{d},{d})", .{ tree.x, tree.z, tree.footRadius() });
    }
    const trunk_geometry = "const vec3 trunks[] = vec3[](" ++ trunks ++ ");\n";
    var fires: []const u8 = "";
    for (arena.braziers, 0..) |fire, i| fires = fires ++ (if (i > 0) "," else "") ++ std.fmt.comptimePrint("vec3({d},{d},{d})", .{ fire.x, fire.y, fire.z });
    const layout = std.fmt.comptimePrint("#define BRAZIER_COUNT {d}\n#define ATLAS_COLUMNS {d}\n#define ATLAS_ROWS {d}\nconst float floorY = {d};\n", .{
        arena.braziers.len, atlas_columns, atlas_rows, arena.floor_y,
    }) ++ (if (arena.braziers.len > 0) "const vec3 braziers[BRAZIER_COUNT] = vec3[](" ++ fires ++ ");\n" else "");
    const lighting_constants = std.fmt.comptimePrint("const float sunDepthSpan = {d}, sunExtent = {d}, fireRange = {d}, visionSpan = {d};\nconst vec2 lanternClip = vec2({d}, {d});\n", .{
        sun_far - sun_near, sun_extent, fire_range, vision.span, lamp_near, lamp_far,
    });
    break :blk afterVersion(source, layout ++ sight_geometry ++ trunk_geometry ++ lighting_constants ++ dither_glsl ++ wardrobe.material_glsl);
};

const dither_glsl = "float screenDither(vec2 pixel) {\n    return fract(52.9829189 * fract(dot(floor(pixel), vec2(0.06711056, 0.00583715))));\n}\n";

const shadow_fragment = afterVersion(@embedFile("shadow.frag"), dither_glsl);

fn afterVersion(comptime source: []const u8, comptime prelude: []const u8) [:0]const u8 {
    const version_end = std.mem.indexOfScalar(u8, source, '\n').? + 1;
    const joined = source[0..version_end] ++ prelude ++ source[version_end..];
    var terminated: [joined.len:0]u8 = undefined;
    @memcpy(terminated[0..joined.len], joined);
    const final = terminated;
    return &final;
}

pub const Renderer = struct {
    sun: rl.RenderTexture2D,
    sun_static: rl.RenderTexture2D,
    static_target: ?V = null,
    lamp: rl.RenderTexture2D,
    surface: rl.Shader,
    shadow: rl.Shader,
    shadow_opacity: i32,
    composite: rl.Shader,
    layer_bounds: i32,
    layer_opacity: i32,
    layer_count: i32,
    layer_rank: i32,
    layers: [max_layers]?rl.RenderTexture2D = @splat(null),
    figure_mask: ?rl.RenderTexture2D = null,
    paper: rl.Texture2D,
    visibility: rl.Texture2D,
    uploaded_vision: vision.RowVersions = @splat(0),
    uniforms: Uniforms,
    materials: @import("wardrobe.zig").Uniforms,
    screen: retro.Screen = .{},
    previous_actors: ?art.Actors = null,
    previous_light: V = v(0, 0, 0),
    sunlight_matrix: rl.Matrix = undefined,
    grove: Grove,
    figures: art.Figures = .{},

    pub fn init(recipes: @import("generation.zig").Recipes) !Renderer {
        var grove = try Grove.init(recipes);
        errdefer grove.deinit();
        const sun = try depthTarget(sun_size, sun_size, false);
        errdefer rl.unloadRenderTexture(sun);
        const sun_static = try depthTarget(sun_size, sun_size, false);
        errdefer rl.unloadRenderTexture(sun_static);
        const lamp = try depthTarget(face_size * atlas_columns, face_size * atlas_rows, false);
        errdefer rl.unloadRenderTexture(lamp);
        const surface = try loadShader(@embedFile("court.vert"), surface_fragment, error.CourtShaderFailed);
        errdefer rl.unloadShader(surface);
        const shadow = try loadShader(null, shadow_fragment, error.ShadowShaderFailed);
        errdefer rl.unloadShader(shadow);
        const composite = try loadShader(@embedFile("foe_layer.vert"), layer_fragment, error.LayerShaderFailed);
        errdefer rl.unloadShader(composite);
        inline for (0..max_layers) |i| {
            const color = colorSlot(i);
            const depth = color + 1;
            rl.setShaderValue(composite, rl.getShaderLocation(composite, std.fmt.comptimePrint("colors[{d}]", .{i})), &color, .int);
            rl.setShaderValue(composite, rl.getShaderLocation(composite, std.fmt.comptimePrint("depths[{d}]", .{i})), &depth, .int);
        }
        const paper = try @import("hero.zig").loadPaper();
        errdefer rl.unloadTexture(paper);
        const blank = rl.genImageColor(vision.side, vision.side, .blank);
        defer rl.unloadImage(blank);
        const visibility = try rl.loadTextureFromImage(blank);
        errdefer rl.unloadTexture(visibility);
        rl.setTextureFilter(visibility, .bilinear);
        rl.setTextureWrap(visibility, .clamp);
        rl.setShaderValue(surface, rl.getShaderLocation(surface, "visionMask"), &vision_slot, .int);
        rl.setShaderValue(surface, rl.getShaderLocation(surface, "sunlightDepth"), &sun_slot, .int);
        rl.setShaderValue(surface, rl.getShaderLocation(surface, "lanternDepth"), &lamp_slot, .int);
        rl.setShaderValue(surface, rl.getShaderLocation(surface, "figureDepth"), &figure_slot, .int);
        return .{ .visibility = visibility, .grove = grove, .sun = sun, .sun_static = sun_static, .lamp = lamp, .surface = surface, .paper = paper, .uniforms = uniformLocations(surface), .materials = .init(surface), .shadow = shadow, .shadow_opacity = rl.getShaderLocation(shadow, "opacity"), .composite = composite,
            .layer_opacity = rl.getShaderLocation(composite, "opacity[0]"), .layer_bounds = rl.getShaderLocation(composite, "bounds[0]"),
            .layer_count = rl.getShaderLocation(composite, "layerCount"), .layer_rank = rl.getShaderLocation(composite, "rank") };
    }

    pub fn deinit(r: *Renderer) void {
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
    }

    // Court and vegetation depth is cached; each actor change starts from a copy of it.
    fn sunlightMap(r: *Renderer, actors: *const art.Actors, direction: V, target: V, rebuild_static: bool) rl.Matrix {
        const camera = rl.Camera3D{ .position = rl.math.vector3Add(target, rl.math.vector3Scale(direction, sun_distance)), .target = target, .up = v(0, 1, 0), .fovy = sun_extent, .projection = .orthographic };
        if (rebuild_static) {
            rl.beginTextureMode(r.sun_static);
            rl.clearBackground(.white);
            gl.rlSetClipPlanes(sun_near, sun_far);
            rl.beginMode3D(camera);
            art.world(&r.grove, target, .sun, r.shadow);
            rl.endMode3D();
            rl.endTextureMode();
        }
        gl.rlBindFramebuffer(gl.rl_read_framebuffer, r.sun_static.id);
        gl.rlBindFramebuffer(gl.rl_draw_framebuffer, r.sun.id);
        gl.rlBlitFramebuffer(0, 0, sun_size, sun_size, 0, 0, sun_size, sun_size, gl_depth_buffer_bit);
        gl.rlBindFramebuffer(gl.rl_read_framebuffer, 0);
        gl.rlBindFramebuffer(gl.rl_draw_framebuffer, 0);
        rl.beginTextureMode(r.sun);
        defer rl.endTextureMode();
        gl.rlSetClipPlanes(sun_near, sun_far);
        rl.beginMode3D(camera);
        defer rl.endMode3D();
        actors.castShadows(&r.figures, null, r.shadow, r.shadow_opacity);
        return rl.math.matrixMultiply(gl.rlGetMatrixModelview(), gl.rlGetMatrixProjection());
    }

    fn lanternMap(r: *Renderer, actors: *const art.Actors, pos: V) void {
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
            actors.castLamp(&r.grove, &r.figures, .{ .origin = pos, .direction = face.direction, .near = lamp_near, .far = lamp_far }, r.shadow, r.shadow_opacity);
            rl.endMode3D();
        }
    }

    fn shadowChanges(r: *const Renderer, actors: *const art.Actors, direction: V) struct { sun: bool, lamp: bool } {
        // The lamp is attached to the hero pose. Camera changes, flashes,
        // translucent particles and smoke do not move any shadow caster.
        const moved = if (r.previous_actors) |*previous| !std.meta.eql(previous.*, actors.*) else true;
        return .{ .lamp = moved, .sun = moved or !std.meta.eql(r.previous_light, direction) };
    }

    fn drawShadows(r: *Renderer, actors: *const art.Actors, direction: V, held: V, focus: V) rl.Matrix {
        const changed = r.shadowChanges(actors, direction);
        const target = sunTarget(direction, focus);
        const static_stale = r.static_target == null or !std.meta.eql(r.static_target.?, target) or !std.meta.eql(r.previous_light, direction);
        if (!changed.lamp and !static_stale) return r.sunlight_matrix;
        const near = gl.rlGetCullDistanceNear();
        const far = gl.rlGetCullDistanceFar();
        defer gl.rlSetClipPlanes(near, far);
        rl.beginShaderMode(r.shadow);
        defer rl.endShaderMode();
        const full: f32 = 1;
        rl.setShaderValue(r.shadow, r.shadow_opacity, &full, .float);
        r.sunlight_matrix = r.sunlightMap(actors, direction, target, static_stale);
        r.static_target = target;
        r.previous_light = direction;
        if (changed.lamp) {
            r.lanternMap(actors, held);
            r.previous_actors = actors.*;
        }
        return r.sunlight_matrix;
    }

    fn prepareLayers(r: *Renderer, width: i32, height: i32, visibility: []const f32) !void {
        var needed: usize = 0;
        for (visibility) |opacity| needed += @intFromBool(opacity > 0 and opacity < 1);
        for (r.layers[0..@min(needed, max_layers)]) |*optional| {
            if (optional.*) |layer| {
                if (layer.texture.width == width and layer.texture.height == height) continue;
            }
            const next = try depthTarget(width, height, true);
            if (optional.*) |old| rl.unloadRenderTexture(old);
            optional.* = next;
        }
    }

    fn prepareFigureMask(r: *Renderer, width: i32, height: i32) !void {
        if (r.figure_mask) |mask| {
            if (mask.depth.width == width and mask.depth.height == height) return;
        }
        const mask = try depthTarget(width, height, false);
        if (r.figure_mask) |old| rl.unloadRenderTexture(old);
        r.figure_mask = mask;
    }

    fn setFlag(r: *const Renderer, flag: Uniform, on: bool) void {
        const value: i32 = @intFromBool(on);
        rl.setShaderValue(r.surface, r.uniforms.get(flag), &value, .int);
    }

    fn bindSceneSamplers(r: *const Renderer) void {
        gl.rlActiveTextureSlot(vision_slot);
        gl.rlEnableTexture(r.visibility.id);
        gl.rlActiveTextureSlot(sun_slot);
        gl.rlEnableTexture(r.sun.depth.id);
        gl.rlActiveTextureSlot(lamp_slot);
        gl.rlEnableTexture(r.lamp.depth.id);
        if (r.figure_mask) |mask| {
            gl.rlActiveTextureSlot(figure_slot);
            gl.rlEnableTexture(mask.depth.id);
        }
        gl.rlActiveTextureSlot(0);
    }

    // Court surfaces in front of the hero's depth veil the hero.
    fn drawFigureMask(r: *Renderer) void {
        const mask = r.figure_mask orelse return;
        const scene = gl.rlGetActiveFramebuffer();
        gl.rlActiveTextureSlot(figure_slot);
        gl.rlDisableTexture();
        gl.rlActiveTextureSlot(0);
        gl.rlEnableFramebuffer(mask.id);
        rl.clearBackground(.blank);
        gl.rlColorMask(false, false, false, false);
        r.setFlag(.figureMask, true);
        r.figures.hero.draw(r.surface, r.paper.id);
        gl.rlDrawRenderBatchActive();
        r.setFlag(.figureMask, false);
        gl.rlColorMask(true, true, true, true);
        gl.rlEnableFramebuffer(scene);
        r.bindSceneSamplers();
    }

    fn drawTranslucent(r: *Renderer, g: *const Game, camera: rl.Camera3D) void {
        r.setFlag(.solidFoe, false);
        gl.rlColorMask(true, true, true, false);
        gl.rlDisableDepthMask();
        art.translucentEffects(g, camera);
        gl.rlDrawRenderBatchActive();
        gl.rlEnableDepthMask();
    }

    fn drawVisibleMembranes(r: *Renderer, actors: *const art.Actors, faded: []const usize) void {
        for (actors.visibility, 0..) |opacity, i| {
            if (opacity <= 0 or std.mem.indexOfScalar(usize, faded, i) != null) continue;
            actors.drawMembrane(i, &r.figures, r.surface, r.paper.id);
        }
    }

    fn drawFoesAndEffects(r: *Renderer, g: *const Game, actors: *const art.Actors, camera: rl.Camera3D) void {
        r.setFlag(.solidFoe, true);
        var faded: [game.foe_slots]usize = undefined;
        var fade_count: usize = 0;
        for (actors.visibility, 0..) |opacity, i| {
            if (opacity <= 0) continue;
            if (opacity >= 1) {
                actors.drawFoe(i, &r.figures, r.surface, r.paper.id);
            } else {
                faded[fade_count] = i;
                fade_count += 1;
            }
        }
        gl.rlDrawRenderBatchActive();
        gl.rlDisableDepthMask();
        r.drawVisibleMembranes(actors, faded[0..fade_count]);
        gl.rlEnableDepthMask();
        r.drawTranslucent(g, camera);
        if (fade_count == 0) return;

        const all = faded[0..fade_count];
        if (all.len > max_layers) {
            const Order = struct {
                poses: *const art.Actors,
                forward: V,
                fn farther(o: @This(), a: usize, b: usize) bool {
                    return rl.math.vector3DotProduct(o.poses.foes[a].?.bounds().center, o.forward) >
                        rl.math.vector3DotProduct(o.poses.foes[b].?.bounds().center, o.forward);
                }
            };
            std.mem.sort(usize, all, Order{ .poses = actors, .forward = rl.math.vector3Subtract(camera.target, camera.position) }, Order.farther);
        }
        var batches = std.mem.window(usize, all, max_layers, max_layers);
        while (batches.next()) |batch| r.compositeFoes(g, actors, camera, all, batch);
    }

    fn compositeFoes(r: *Renderer, g: *const Game, actors: *const art.Actors, camera: rl.Camera3D, faded: []const usize, batch: []const usize) void {
        const scene = gl.rlGetActiveFramebuffer();
        const view_projection = rl.math.matrixMultiply(gl.rlGetMatrixModelview(), gl.rlGetMatrixProjection());
        var limits: [max_layers][4]i32 = undefined;
        var opacities: [max_layers]f32 = undefined;
        var count: usize = 0;
        var region: [4]i32 = .{ std.math.maxInt(i32), std.math.maxInt(i32), 0, 0 };
        gl.rlEnableScissorTest();
        defer gl.rlDisableScissorTest();
        for (batch) |foe| {
            const layer = r.layers[count].?;
            const w = layer.texture.width;
            const h = layer.texture.height;
            const bounds = actors.foes[foe].?.bounds();
            const rect = if (camera.projection == .orthographic)
                PixelRect.forSphere(view_projection, bounds.center, bounds.radius, w, h) orelse continue
            else
                PixelRect{ .x = 0, .y = 0, .width = w, .height = h };
            limits[count] = .{ rect.x, rect.y, rect.x + rect.width, rect.y + rect.height };
            opacities[count] = actors.visibility[foe];
            region = .{ @min(region[0], rect.x), @min(region[1], rect.y), @max(region[2], rect.x + rect.width), @max(region[3], rect.y + rect.height) };
            count += 1;
            gl.rlScissor(rect.x, rect.y, rect.width, rect.height);
            gl.rlEnableFramebuffer(layer.id);
            gl.rlColorMask(true, true, true, true);
            rl.clearBackground(.blank);
            r.setFlag(.solidFoe, true);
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
            r.setFlag(.premultiply, true);
            gl.rlSetBlendFactorsSeparate(gl.rl_dst_alpha, gl.rl_one_minus_src_alpha, gl.rl_zero, gl.rl_one, gl.rl_func_add, gl.rl_func_add);
            rl.beginBlendMode(.custom_separate);
            gl.rlColorMask(true, true, true, false);
            gl.rlDisableDepthMask();
            r.drawVisibleMembranes(actors, faded);
            gl.rlEnableDepthMask();
            r.drawTranslucent(g, camera);
            rl.endBlendMode();
            r.setFlag(.premultiply, false);
        }
        if (count == 0) return;
        gl.rlEnableFramebuffer(scene);
        gl.rlScissor(region[0], region[1], region[2] - region[0], region[3] - region[1]);
        rl.beginShaderMode(r.composite);
        const active: i32 = @intCast(count);
        rl.setShaderValue(r.composite, r.layer_count, &active, .int);
        rl.setShaderValueV(r.composite, r.layer_opacity, &opacities, .float, active);
        rl.setShaderValueV(r.composite, r.layer_bounds, &limits, .ivec4, active);
        for (r.layers[0..count], 0..) |optional, i| {
            gl.rlActiveTextureSlot(colorSlot(i));
            gl.rlEnableTexture(optional.?.texture.id);
            gl.rlActiveTextureSlot(colorSlot(i) + 1);
            gl.rlEnableTexture(optional.?.depth.id);
        }
        gl.rlActiveTextureSlot(0);
        // Each rank still tests against opaque court geometry. Foe layers
        // blend back-to-front in the order of their actual surfaces at this pixel.
        gl.rlDisableDepthMask();
        for (0..count) |i| {
            const rank: i32 = @intCast(i);
            rl.setShaderValue(r.composite, r.layer_rank, &rank, .int);
            rl.drawTriangle3D(v(-1, -1, 0), v(3, -1, 0), v(-1, 3, 0), .white);
            gl.rlDrawRenderBatchActive();
        }
        gl.rlEnableDepthMask();
        for (0..count) |i| {
            gl.rlActiveTextureSlot(colorSlot(i));
            gl.rlDisableTexture();
            gl.rlActiveTextureSlot(colorSlot(i) + 1);
            gl.rlDisableTexture();
        }
        r.bindSceneSamplers();
        rl.beginShaderMode(r.surface);
    }

    pub fn presentFrozen(r: *Renderer, settings: *const retro.Settings, fx_time: f32) !void {
        // A film-only edit can enable the post-processing shader on an existing raster.
        try r.screen.prepare(settings);
        r.screen.present(settings, fx_time);
    }

    pub fn draw(r: *Renderer, g: *const Game, camera: rl.Camera3D, phase: f32, settings: *const retro.Settings, fx_time: f32, looks: wardrobe.Looks) !void {
        if (try r.grove.apply(looks.generators)) {
            r.previous_actors = null;
            r.static_target = null;
        }
        const filtered = settings.active();
        try r.screen.prepare(settings);
        const air = environment(phase);
        const actors = art.Actors.init(g);
        try r.figures.build(&actors, g);
        const w = if (filtered) r.screen.target.?.texture.width else rl.getRenderWidth();
        const h = if (filtered) r.screen.target.?.texture.height else rl.getRenderHeight();
        try r.prepareFigureMask(w, h);
        try r.prepareLayers(w, h, &actors.visibility);
        const held = actors.lantern();
        gl.rlDisableBackfaceCulling();
        const focus = v(camera.target.x, 0, camera.target.z);
        // Shading follows the clock continuously; the shadow map steps every ~0.15 s of game time.
        const shadow_direction = environment(@floor(phase * sun_steps) / sun_steps).direction;
        const light_matrix = r.drawShadows(&actors, shadow_direction, held, focus);
        if (filtered) {
            r.screen.setFocus(camera, g.focusPoint());
            r.screen.begin(.black);
        }
        if (vision.changedRows(&r.uploaded_vision, &g.vision.row_versions)) |rows| {
            const rect = rl.Rectangle.init(0, @floatFromInt(rows.first), vision.side, @floatFromInt(rows.end - rows.first));
            rl.updateTextureRec(r.visibility, rect, &g.vision.pixels[rows.first * vision.side]);
            @memcpy(r.uploaded_vision[rows.first..rows.end], g.vision.row_versions[rows.first..rows.end]);
        }
        r.bindSceneSamplers();
        rl.setShaderValueMatrix(r.surface, r.uniforms.get(.sunlightVP), light_matrix);
        rl.setShaderValue(r.surface, r.uniforms.get(.lightDirection), &air.direction, .vec3);
        rl.setShaderValue(r.surface, r.uniforms.get(.directColor), &air.direct, .vec3);
        rl.setShaderValue(r.surface, r.uniforms.get(.ambientColor), &air.ambient, .vec3);
        rl.setShaderValue(r.surface, r.uniforms.get(.fogColor), &air.mist, .vec3);
        rl.setShaderValue(r.surface, r.uniforms.get(.lantern), &held, .vec3);
        rl.setShaderValue(r.surface, r.uniforms.get(.eye), &camera.position, .vec3);
        const perspective = camera.projection == .perspective;
        const toward_eye = if (perspective) camera.position else rl.math.vector3Normalize(rl.math.vector3Subtract(camera.position, camera.target));
        const view_source = rl.Vector4.init(toward_eye.x, toward_eye.y, toward_eye.z, @floatFromInt(@intFromBool(perspective)));
        rl.setShaderValue(r.surface, r.uniforms.get(.viewSource), &view_source, .vec4);
        const sight_circle = v(g.pos.x, g.pos.z, g.vision.reach);
        rl.setShaderValue(r.surface, r.uniforms.get(.sightCircle), &sight_circle, .vec3);
        rl.beginMode3D(camera);
        if (filtered) r.screen.matchWindowAspect();
        r.materials.apply(r.surface, looks);
        rl.beginShaderMode(r.surface);
        r.drawFigureMask();
        r.setFlag(.terrainPass, true);
        art.world(&r.grove, focus, .view, r.surface);
        gl.rlDrawRenderBatchActive();
        r.setFlag(.terrainPass, false);
        gl.rlColorMask(true, true, true, false);
        r.setFlag(.solidFoe, true);
        r.figures.hero.draw(r.surface, r.paper.id);
        r.setFlag(.solidFoe, false);
        art.opaqueEffects(g);
        gl.rlDrawRenderBatchActive();
        r.drawFoesAndEffects(g, &actors, camera);
        gl.rlColorMask(true, true, true, true);
        rl.endShaderMode();
        rl.endMode3D();
        gl.rlEnableBackfaceCulling();
        if (filtered) {
            rl.endTextureMode();
            r.screen.present(settings, fx_time);
        }
    }
};

pub fn checkFoeLayers(r: *Renderer) !void {
    const side = 256;
    const target = try rl.loadRenderTexture(side, side);
    defer rl.unloadRenderTexture(target);
    try r.prepareLayers(side, side, &.{ 0.5, 0.5, 0.5 });
    var probe = r.*;
    probe.figures = .{};
    defer probe.figures.deinit();
    // Isolate compositing from the change in illumination a fading caster produces.
    probe.surface = try loadShader(null,
        \\#version 330
        \\in vec2 fragTexCoord;
        \\in vec4 fragColor;
        \\out vec4 finalColor;
        \\uniform sampler2D texture0;
        \\uniform bool premultiply;
        \\void main() {
        \\    finalColor = texture(texture0, fragTexCoord) * fragColor;
        \\    if (premultiply) finalColor.rgb *= finalColor.a;
        \\}
    , error.FoeLayerProbeShader);
    defer rl.unloadShader(probe.surface);
    probe.uniforms = uniformLocations(probe.surface);
    const at = arena.braziers[0];
    var g = Game{ .pos = v(at.x, 0, at.z + 2), .time = 1.4 };
    g.clearFoes();
    g.foes[0] = .spawn(.pib, v(at.x - 0.20, 0, at.z + 0.03));
    g.foes[0].flash = 1;
    g.foes[1] = .spawn(.pib, v(at.x + 0.19, 0, at.z));
    g.foes[2] = .spawn(.pib, v(at.x + 0.30, 0, at.z + 0.28));
    g.foes[2].state = .windup;
    g.foes[2].timer = 0.29;
    g.fx.stains[0] = .{ .pos = v(at.x, 0, at.z - 0.4), .size = 0.8, .life = @import("fx.zig").Stain.lifetime };
    const center = v(at.x, 0.9, at.z);
    const camera = rl.Camera3D{ .position = rl.math.vector3Add(center, v(0, 17.05, 15.35)), .target = center, .up = v(0, 1, 0), .fovy = 2.8, .projection = .orthographic };
    var actors = art.Actors.init(&g);
    try probe.figures.build(&actors, &g);
    const subsets = 1 << 3;
    const mixed = subsets;
    const empty_unobstructed = mixed + 1;
    const full_unobstructed = mixed + 2;
    var frames: [full_unobstructed + 1][]rl.Color = undefined;
    var loaded: usize = 0;
    defer for (frames[0..loaded]) |pixels| rl.unloadImageColors(pixels);
    for (0..frames.len) |i| {
        const mask = if (i == full_unobstructed) subsets - 1 else if (i == empty_unobstructed) 0 else i;
        for (actors.visibility[0..3], 0..) |*opacity, foe| {
            opacity.* = if (i == mixed) 0.5 else @floatFromInt((mask >> @intCast(foe)) & 1);
        }
        rl.beginTextureMode(target);
        rl.clearBackground(.black);
        rl.beginMode3D(camera);
        gl.rlDisableBackfaceCulling();
        if (i <= mixed) rl.drawCube(v(at.x + 0.30, 0.66, at.z + 0.50), 0.20, 0.85, 0.18, .blue);
        probe.drawFoesAndEffects(&g, &actors, camera);
        gl.rlColorMask(true, true, true, true);
        gl.rlEnableBackfaceCulling();
        rl.endShaderMode();
        rl.endMode3D();
        rl.endTextureMode();
        const frame = try rl.loadImageFromTexture(target.texture);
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
    var g = Game{};
    // A pib holds still between frames; a slime's idle breathing is a real caster change.
    for (&g.foes) |*f| f.hp = 0;
    g.foes[0] = .spawn(.pib, v(-3.5, 0, -0.8));
    var actors = art.Actors.init(&g);
    const sun = environment(0.25).direction;
    var r: Renderer = undefined;
    r.previous_actors = null;
    r.previous_light = sun;
    try std.testing.expect(r.shadowChanges(&actors, sun).lamp);
    r.previous_actors = actors;
    g.time += 1;
    g.shake = 1;
    g.flash = 0.4;
    actors = art.Actors.init(&g);
    try std.testing.expect(!r.shadowChanges(&actors, sun).sun);
    const new_sun = r.shadowChanges(&actors, environment(0.75).direction);
    try std.testing.expect(new_sun.sun and !new_sun.lamp);
    g.pos.x += 0.01;
    actors = art.Actors.init(&g);
    try std.testing.expect(r.shadowChanges(&actors, sun).lamp);
    g.foes[0].state = .windup;
    g.foes[0].timer = 0.4;
    r.previous_actors = art.Actors.init(&g);
    g.foes[0].timer -= 0.02;
    actors = art.Actors.init(&g);
    const tell = r.shadowChanges(&actors, sun);
    try std.testing.expect(tell.sun and tell.lamp);
    r.previous_actors = actors;
    g.foes[0].hp = 0;
    actors = art.Actors.init(&g);
    try std.testing.expect(r.shadowChanges(&actors, sun).lamp);
}

test "day and night wrap at dawn and the horizon handoff fades the directional source" {
    const day = environment(0.25);
    const night = environment(0.75);
    try std.testing.expect(day.direct.x > night.direct.x and day.ambient.x > night.ambient.x);
    try std.testing.expect(day.direction.y > 0 and night.direction.y > 0);
    try std.testing.expect(environment(0).direct.x == 0);
    try std.testing.expectApproxEqAbs(environment(0).mist.y, environment(1).mist.y, 0.0001);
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
