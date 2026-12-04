const std = @import("std");
const rl = @import("raylib");
const render_target = @import("render_target.zig");

pub const Filter = enum {
    original,
    default,
    pixel,
    crt,
    ps1,
    vhs,
    game_boy,

    pub fn displayName(self: Filter) [:0]const u8 {
        return switch (self) {
            .original => "Original",
            .default => "Default",
            .pixel => "Pixel",
            .crt => "CRT",
            .ps1 => "PS1",
            .vhs => "VHS",
            .game_boy => "Game Boy",
        };
    }
};

pub const Effect = enum {
    pixelate,
    chroma,
    posterize,
    dither,
    gameboy,
    cga,
    palette,
    sepia,
    mono,
    amber,
    edges,
    scanlines,
    curve,
    vhs,
    grain,
    depth_blur,
    bloom,
    vignette,
    deep_shadows,
    bright_highlights,

    pub fn displayName(self: Effect) [:0]const u8 {
        return effect_info.get(self).name;
    }
};

const Info = struct { name: [:0]const u8, uniform: ?[:0]const u8 };
const effect_info = std.EnumArray(Effect, Info).init(.{
    .pixelate = .{ .name = "Pixelate", .uniform = null },
    .chroma = .{ .name = "Chroma Fringe", .uniform = "fChroma" },
    .posterize = .{ .name = "Posterize", .uniform = "fPosterize" },
    .dither = .{ .name = "Dither", .uniform = "fDither" },
    .gameboy = .{ .name = "Game Boy", .uniform = "fGameBoy" },
    .cga = .{ .name = "CGA", .uniform = "fCGA" },
    .palette = .{ .name = "Palette 16", .uniform = "fPalette" },
    .sepia = .{ .name = "Sepia", .uniform = "fSepia" },
    .mono = .{ .name = "Mono", .uniform = "fMono" },
    .amber = .{ .name = "Amber CRT", .uniform = "fAmber" },
    .edges = .{ .name = "Ink Edges", .uniform = "fEdges" },
    .scanlines = .{ .name = "Scanlines", .uniform = "fScanlines" },
    .curve = .{ .name = "CRT Curve", .uniform = "fCurve" },
    .vhs = .{ .name = "VHS", .uniform = "fVHS" },
    .grain = .{ .name = "Film Grain", .uniform = "fGrain" },
    .depth_blur = .{ .name = "Depth Blur", .uniform = "fDepthBlur" },
    .bloom = .{ .name = "Bloom", .uniform = "fBloom" },
    .vignette = .{ .name = "Vignette", .uniform = "fVignette" },
    .deep_shadows = .{ .name = "Deep Shadows", .uniform = "fDeepShadows" },
    .bright_highlights = .{ .name = "Bright Highlights", .uniform = "fBrightHighlights" },
});

const Values = std.EnumArray(Effect, f32);
const Stop = struct { strength: f32, lines: f32 };
const pixel_stop = Stop{ .strength = 0.35, .lines = 240 };
const game_boy_stop = Stop{ .strength = 0.45, .lines = 144 };
const raster_stops = [_]Stop{ pixel_stop, game_boy_stop, .{ .strength = 1, .lines = 72 } };
const tube = struct {
    fn coefficients(strength: f32) rl.Vector4 {
        const amount = strength * (1.5 - 0.5 * strength);
        return rl.Vector4.init(0.14 * amount, 0.18 * amount, 0.18, 1.24);
    }

    // `Settings.curvePointer` is this mapping on the CPU.
    const glsl =
        \\vec2 tubeUV(vec2 uv, vec4 curve){
        \\  vec2 p = 2.0*uv - 1.0;
        \\  vec2 square = p*p;
        \\  return 0.5 + 0.5*p*(1.0 + curve.xy*(square.yx + curve.z*square))/(1.0 + curve.w*curve.xy);
        \\}
        \\
    ;
};
const film_fragment = render_target.glsl(render_target.luma_glsl ++ tube.glsl ++ @embedFile("retro.frag"));

pub const Settings = struct {
    preset: Filter = .original,
    values: Values = .initFill(0),

    pub fn fromPreset(preset: Filter) Settings {
        var s = Settings{ .preset = preset };
        switch (preset) {
            .original => {},
            .default => {
                s.set(.pixelate, 0.20);
                s.set(.chroma, 0.20);
                s.set(.dither, 0.15);
                s.set(.depth_blur, 0.20);
                s.set(.bloom, 0.50);
                s.set(.vignette, 0.30);
                s.set(.deep_shadows, 0.25);
                s.set(.bright_highlights, 0.30);
                s.set(.gameboy, 0.02);
                s.set(.cga, 0.05);
                s.set(.palette, 0.05);
                s.set(.sepia, 0.03);
                s.set(.amber, 0.05);
                s.set(.scanlines, 0.30);
                s.set(.curve, 0.05);
                s.set(.edges, 0.10);
            },
            .pixel => s.set(.pixelate, pixel_stop.strength),
            .crt => {
                s.set(.scanlines, 0.60);
                s.set(.chroma, 0.45);
                s.set(.curve, 0.55);
                s.set(.grain, 0.25);
            },
            .ps1 => {
                s.set(.pixelate, pixel_stop.strength);
                s.set(.dither, 0.55);
                s.set(.posterize, 0.25);
            },
            .vhs => {
                s.set(.vhs, 0.65);
                s.set(.chroma, 0.55);
                s.set(.grain, 0.35);
                s.set(.sepia, 0.15);
            },
            .game_boy => {
                s.set(.gameboy, 1);
                s.set(.pixelate, game_boy_stop.strength);
                s.set(.dither, 0.4);
            },
        }
        return s;
    }

    pub fn selectPreset(s: *Settings, preset: Filter) void {
        s.* = fromPreset(preset);
    }
    pub fn set(s: *Settings, effect: Effect, strength: f32) void {
        const amount = if (!std.math.isFinite(strength) or strength < 0.000001) 0 else if (strength > 0.999999) 1 else strength;
        s.values.set(effect, amount);
    }
    pub fn value(s: *const Settings, effect: Effect) f32 {
        return s.values.get(effect);
    }
    pub fn isCustom(s: *const Settings) bool {
        const defaults = fromPreset(s.preset);
        for (s.values.values, defaults.values.values) |a, b| if (@abs(a - b) > 0.00001) return true;
        return false;
    }
    pub fn active(s: *const Settings) bool {
        for (s.values.values) |a| if (a > 0) return true;
        return false;
    }
    fn needsShader(s: *const Settings) bool {
        for (std.enums.values(Effect)) |effect| {
            if (effect_info.get(effect).uniform != null and s.value(effect) > 0) return true;
        }
        return false;
    }

    pub fn curvePointer(s: *const Settings, pixel: rl.Vector2, w: f32, h: f32) rl.Vector2 {
        const strength = s.value(.curve);
        if (strength == 0 or w <= 0 or h <= 0) return pixel;
        const c = tube.coefficients(strength);
        const x = 2 * pixel.x / w - 1;
        const y = 2 * pixel.y / h - 1;
        return rl.Vector2.init(
            w * (0.5 + 0.5 * x * (1 + c.x * (y * y + c.z * x * x)) / (1 + c.w * c.x)),
            h * (0.5 + 0.5 * y * (1 + c.y * (x * x + c.z * y * y)) / (1 + c.w * c.y)),
        );
    }

    pub fn projectWorld(s: *const Settings, world: rl.Vector3, camera: rl.Camera3D, size: rl.Vector2) rl.Vector2 {
        const w = @round(size.x);
        const h = @round(size.y);
        const pixel = rl.getWorldToScreenEx(world, camera, @intFromFloat(w), @intFromFloat(h));
        return s.curveProjection(pixel, w, h);
    }

    pub fn curveProjection(s: *const Settings, pixel: rl.Vector2, w: f32, h: f32) rl.Vector2 {
        if (s.value(.curve) == 0 or w <= 0 or h <= 0) return pixel;
        var display = pixel;
        for (0..12) |_| {
            const probe = rl.Vector2.init(std.math.clamp(display.x, 0, w), std.math.clamp(display.y, 0, h));
            const tap = s.curvePointer(probe, w, h);
            const next = rl.Vector2.init(pixel.x + (probe.x - tap.x), pixel.y + (probe.y - tap.y));
            if (@max(@abs(next.x - display.x), @abs(next.y - display.y)) < 0.01) return next;
            display = next;
        }
        return display;
    }
};

const Size = struct {
    width: i32,
    height: i32,

    fn window() Size {
        const pixels = render_target.windowPixels();
        return .{ .width = @intFromFloat(pixels.x), .height = @intFromFloat(pixels.y) };
    }
    fn aspect(s: Size) f32 {
        return @as(f32, @floatFromInt(s.width)) / @as(f32, @floatFromInt(s.height));
    }
    fn raster(s: Size, strength: f32) Size {
        if (strength == 0) return s;
        var from = Stop{ .strength = 0, .lines = @floatFromInt(s.height) };
        const lines = for (raster_stops) |to| {
            if (strength <= to.strength) break std.math.lerp(from.lines, to.lines, (strength - from.strength) / (to.strength - from.strength));
            from = to;
        } else from.lines;
        const height: i32 = @min(s.height, @as(i32, @intFromFloat(@round(lines))));
        const width = @divTrunc(@as(i64, s.width) * height + @divTrunc(s.height, 2), s.height);
        return .{ .width = @intCast(@max(1, width)), .height = height };
    }
};

const FilmUniform = enum { resolution, time, lens, sceneDepth };

const EffectUniform = blk: {
    var fields: []const std.builtin.Type.EnumField = &.{};
    for (std.enums.values(Effect)) |effect| if (effect_info.get(effect).uniform) |name| {
        fields = fields ++ [_]std.builtin.Type.EnumField{.{ .name = name, .value = @intFromEnum(effect) }};
    };
    break :blk @Type(.{ .@"enum" = .{ .tag_type = @typeInfo(Effect).@"enum".tag_type, .fields = fields, .decls = &.{}, .is_exhaustive = true } });
};

const Film = struct {
    shader: rl.Shader,
    effects: render_target.Locations(EffectUniform),
    uniforms: render_target.Locations(FilmUniform),
    applied: ?Values = null,
    size: Size = .{ .width = 0, .height = 0 },

    fn init() !Film {
        const shader = try render_target.loadShader(null, film_fragment, error.FilterShaderFailed);
        errdefer rl.unloadShader(shader);
        const effects = render_target.requireLocations(EffectUniform, shader) catch return error.FilterUniformMissing;
        return .{ .shader = shader, .effects = effects, .uniforms = render_target.locations(FilmUniform, shader) };
    }

    fn bind(f: *Film, s: *const Settings, size: Size, seconds: f32) void {
        if (!std.meta.eql(f.size, size)) {
            const res = rl.Vector2.init(@floatFromInt(size.width), @floatFromInt(size.height));
            f.uniforms.put(f.shader, .resolution, res);
            f.size = size;
        }
        for (std.enums.values(EffectUniform)) |uniform| {
            const effect: Effect = @enumFromInt(@intFromEnum(uniform));
            const strength = s.value(effect);
            if (f.applied != null and f.applied.?.get(effect) == strength) continue;
            if (effect == .curve) f.effects.put(f.shader, uniform, tube.coefficients(strength)) else f.effects.put(f.shader, uniform, strength);
        }
        f.applied = s.values;
        if (s.value(.vhs) > 0 or s.value(.grain) > 0) f.uniforms.put(f.shader, .time, seconds);
        rl.beginShaderMode(f.shader);
    }
};

pub const Screen = struct {
    target: ?rl.RenderTexture2D = null,
    film: ?Film = null,
    linear: bool = false,
    failed_direct_size: ?Size = null,
    lens: rl.Vector4 = .{ .x = 0, .y = 1, .z = 1, .w = 0 },

    pub fn setFocus(s: *Screen, camera: rl.Camera3D, point: rl.Vector3) void {
        const direction = render_target.cameraForward(camera);
        const focus = rl.math.vector3DotProduct(rl.math.vector3Subtract(point, camera.position), direction);
        s.lens = rl.Vector4.init(@floatCast(rl.gl.rlGetCullDistanceNear()), @floatCast(rl.gl.rlGetCullDistanceFar()),
            focus, @floatFromInt(@intFromBool(camera.projection == .perspective)));
    }

    pub fn prepare(s: *Screen, settings: *const Settings) !void {
        if (!settings.active()) return;
        if (settings.needsShader() and s.film == null) s.film = try Film.init();
        const size = Size.window().raster(settings.value(.pixelate));
        try s.prepareTarget(size, settings.value(.pixelate) == 0);
    }

    fn prepareTarget(s: *Screen, size: Size, linear: bool) !void {
        const fresh = try render_target.ensure(&s.target, size.width, size.height, true);
        const texture = s.target.?.texture;
        if (fresh) rl.setTextureWrap(texture, .clamp);
        if (fresh or linear != s.linear) {
            rl.setTextureFilter(texture, if (linear) .bilinear else .point);
            s.linear = linear;
        }
    }

    pub fn retainDirect(s: *Screen) !void {
        const size = Size{ .width = rl.getRenderWidth(), .height = rl.getRenderHeight() };
        if (s.failed_direct_size) |failed| if (std.meta.eql(failed, size)) return error.DirectTargetUnavailable;
        s.prepareTarget(size, false) catch |err| {
            s.failed_direct_size = size;
            return err;
        };
        s.failed_direct_size = null;
        rl.gl.rlDrawRenderBatchActive();
        // Resolve after the menu so its edges retain the window's multisampling.
        render_target.blit(0, s.target.?.id, size.width, size.height, render_target.color_buffer_bit);
    }

    pub fn presentDirect(s: *Screen) void {
        rl.gl.rlDisableColorBlend();
        s.present(&.{}, 0);
        rl.gl.rlDrawRenderBatchActive();
        rl.gl.rlEnableColorBlend();
    }
    pub fn begin(s: *const Screen, background: rl.Color) void {
        rl.beginTextureMode(s.target.?);
        rl.clearBackground(background);
    }
    pub fn matchWindowAspect(s: *const Screen) void {
        const texture = s.target.?.texture;
        const size = Size{ .width = texture.width, .height = texture.height };
        var projection = rl.gl.rlGetMatrixProjection();
        projection.m0 *= size.aspect() / render_target.windowAspect();
        rl.gl.rlSetMatrixProjection(projection);
    }
    pub fn present(s: *Screen, settings: *const Settings, seconds: f32) void {
        const texture = s.target.?.texture;
        const window = Size.window();
        const source = rl.Rectangle.init(0, 0, @floatFromInt(texture.width), -@as(f32, @floatFromInt(texture.height)));
        const dest = rl.Rectangle.init(0, 0, @floatFromInt(window.width), @floatFromInt(window.height));
        const filtered = settings.needsShader();
        if (filtered) {
            const film = &s.film.?;
            film.bind(settings, .{ .width = texture.width, .height = texture.height }, seconds);
            if (settings.value(.depth_blur) > 0) {
                film.uniforms.put(film.shader, .lens, s.lens);
                rl.setShaderValueTexture(film.shader, film.uniforms.get(.sceneDepth), s.target.?.depth);
            }
        }
        rl.drawTexturePro(texture, source, dest, rl.Vector2.init(0, 0), 0, .white);
        if (filtered) rl.endShaderMode();
    }
    pub fn deinit(s: *Screen) void {
        if (s.target) |target| rl.unloadRenderTexture(target);
        if (s.film) |film| rl.unloadShader(film.shader);
    }
};

test "selecting a preset clears old effects; zero sliders restore the direct scene" {
    var s = Settings.fromPreset(.game_boy);
    try std.testing.expect(s.active() and !s.isCustom());
    s.set(.amber, 1.2);
    try std.testing.expect(s.isCustom() and s.value(.amber) == 1);
    s.selectPreset(.vhs);
    try std.testing.expect(!s.isCustom() and s.value(.gameboy) == 0 and s.value(.amber) == 0);
    for (std.enums.values(Effect)) |effect| s.set(effect, 0);
    try std.testing.expect(!s.active());
    s.set(.posterize, 0.25);
    for (0..5) |_| s.set(.posterize, s.value(.posterize) - 0.05);
    try std.testing.expect(s.value(.posterize) == 0 and !s.active());
}

test "raster sizes fit the window and preserve target framing" {
    for ([_]Size{ .{ .width = 1280, .height = 720 }, .{ .width = 760, .height = 1080 }, .{ .width = 3295, .height = 719 }, .{ .width = 190, .height = 103 } }) |w| {
        for ([_]f32{ 0, 0.15, 0.35, 0.45, 0.7, 1 }) |strength| {
            const t = w.raster(strength);
            try std.testing.expect(t.width > 0 and t.height > 0 and t.height <= w.height);
            try std.testing.expect(@abs(t.aspect() - w.aspect()) <= 0.5 / @as(f32, @floatFromInt(t.height)) + 1e-6);
        }
    }
}

test "curved cursor and world label round trip at center, sides and corners" {
    var s = Settings{};
    for ([_]f32{ 0, 0.15, 0.55, 1 }) |curve| {
        s.set(.curve, curve);
        for ([_]f32{ 0, 640, 1280 }) |x| for ([_]f32{ 0, 360, 720 }) |y| {
            const p = rl.Vector2.init(x, y);
            const displayed = s.curveProjection(s.curvePointer(p, 1280, 720), 1280, 720);
            try std.testing.expectApproxEqAbs(x, displayed.x, 0.03);
            try std.testing.expectApproxEqAbs(y, displayed.y, 0.03);
        };
    }
}
