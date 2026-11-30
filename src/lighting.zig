const std = @import("std");
const rl = @import("raylib");
const art = @import("art.zig");
const arena = @import("arena.zig");
const retro = @import("retro.zig");
const game = @import("game.zig");
const wardrobe = @import("wardrobe.zig");
const Game = game.Game;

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
comptime {
    std.debug.assert(fire_range <= lamp_far);
}
const sun_slot: i32 = 6;
const lamp_slot: i32 = 7;
const figure_slot: i32 = 13;

fn daylight(elevation: f32) f32 {
    return std.math.clamp(0.5 + elevation * 1.65, 0, 1);
}

fn sunElevation(phase: f32) f32 {
    return @sin(phase * std.math.tau);
}

const Air = struct {
    direction: V,
    direct: V,
    ambient: V,
    mist: V,
};

fn environment(phase: f32) Air {
    const orbit = phase * std.math.tau;
    const elevation = sunElevation(phase);
    const day = daylight(elevation);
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

const Uniform = enum { sunlightVP, lightDirection, directColor, ambientColor, fogColor, lantern, eye, viewSource, terrainPass, figureMask };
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

const surface_fragment = blk: {
    const source = @embedFile("court.frag");
    var fires: []const u8 = "";
    for (arena.braziers, 0..) |fire, i| fires = fires ++ (if (i > 0) "," else "") ++ std.fmt.comptimePrint("vec3({d},{d},{d})", .{ fire.x, fire.y, fire.z });
    const layout = std.fmt.comptimePrint("#define BRAZIER_COUNT {d}\n#define ATLAS_COLUMNS {d}\n#define ATLAS_ROWS {d}\nconst float floorY = {d};\n", .{
        arena.braziers.len, atlas_columns, atlas_rows, arena.floor_y,
    }) ++ (if (arena.braziers.len > 0) "const vec3 braziers[BRAZIER_COUNT] = vec3[](" ++ fires ++ ");\n" else "");
    const lighting_constants = std.fmt.comptimePrint("const float sunDepthSpan = {d}, fireRange = {d};\nconst vec2 lanternClip = vec2({d}, {d});\n", .{
        sun_far - sun_near, fire_range, lamp_near, lamp_far,
    });
    break :blk afterVersion(source, layout ++ lighting_constants ++ dither_glsl ++ wardrobe.material_glsl);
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
    figure_mask: ?rl.RenderTexture2D = null,
    paper: rl.Texture2D,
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
        const paper = try @import("hero.zig").loadPaper();
        errdefer rl.unloadTexture(paper);
        rl.setShaderValue(surface, rl.getShaderLocation(surface, "sunlightDepth"), &sun_slot, .int);
        rl.setShaderValue(surface, rl.getShaderLocation(surface, "lanternDepth"), &lamp_slot, .int);
        rl.setShaderValue(surface, rl.getShaderLocation(surface, "figureDepth"), &figure_slot, .int);
        return .{ .grove = grove, .sun = sun, .sun_static = sun_static, .lamp = lamp, .surface = surface, .paper = paper, .uniforms = uniformLocations(surface), .materials = .init(surface), .shadow = shadow, .shadow_opacity = rl.getShaderLocation(shadow, "opacity") };
    }

    pub fn deinit(r: *Renderer) void {
        if (r.figure_mask) |mask| rl.unloadRenderTexture(mask);
        rl.unloadShader(r.shadow);
        rl.unloadTexture(r.paper);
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

    fn drawFoesAndEffects(r: *Renderer, g: *const Game, actors: *const art.Actors, camera: rl.Camera3D) void {
        for (actors.foes, 0..) |pose, i| {
            if (pose != null) actors.drawFoe(i, &r.figures, r.surface, r.paper.id);
        }
        gl.rlDrawRenderBatchActive();
        gl.rlDisableDepthMask();
        for (0..actors.foes.len) |i| actors.drawMembrane(i, &r.figures, r.surface, r.paper.id);
        art.translucentEffects(g, camera);
        gl.rlDrawRenderBatchActive();
        gl.rlEnableDepthMask();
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
        r.figures.hero.draw(r.surface, r.paper.id);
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
