const std = @import("std");
const rl = @import("raylib");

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
            .default => "Cinder",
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
});

const Values = std.EnumArray(Effect, f32);
const pixelate_240 = 0.35;
const pixelate_144 = 0.45;
const tube = struct {
    fn coefficients(strength: f32) rl.Vector4 {
        const amount = strength * (1.5 - 0.5 * strength);
        return rl.Vector4.init(0.14 * amount, 0.18 * amount, 0.18, 1.24);
    }
};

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
                s.set(.gameboy, 0.02);
                s.set(.cga, 0.05);
                s.set(.palette, 0.05);
                s.set(.sepia, 0.03);
                s.set(.amber, 0.05);
                s.set(.scanlines, 0.30);
                s.set(.curve, 0.05);
                s.set(.edges, 0.10);
            },
            .pixel => s.set(.pixelate, pixelate_240),
            .crt => {
                s.set(.scanlines, 0.60);
                s.set(.chroma, 0.45);
                s.set(.curve, 0.55);
                s.set(.grain, 0.25);
            },
            .ps1 => {
                s.set(.pixelate, pixelate_240);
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
                s.set(.pixelate, pixelate_144);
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
        return .{ .width = @max(1, rl.getScreenWidth()), .height = @max(1, rl.getScreenHeight()) };
    }
    fn aspect(s: Size) f32 {
        return @as(f32, @floatFromInt(s.width)) / @as(f32, @floatFromInt(s.height));
    }
    fn raster(s: Size, strength: f32) Size {
        if (strength == 0) return s;
        const full: f32 = @floatFromInt(s.height);
        // The PS1/Pixel and Game Boy presets land at 240 and 144 lines.
        const lines = if (strength <= pixelate_240)
            std.math.lerp(full, @min(full, 240), strength / pixelate_240)
        else if (strength <= pixelate_144)
            std.math.lerp(@as(f32, 240), 144, (strength - pixelate_240) / (pixelate_144 - pixelate_240))
        else
            std.math.lerp(@as(f32, 144), 72, (strength - pixelate_144) / (1 - pixelate_144));
        const height: i32 = @min(s.height, @as(i32, @intFromFloat(@round(lines))));
        const width = @divTrunc(@as(i64, s.width) * height + @divTrunc(s.height, 2), s.height);
        return .{ .width = @intCast(@max(1, width)), .height = height };
    }
};

const Film = struct {
    shader: rl.Shader,
    locations: std.EnumArray(Effect, i32),
    resolution: i32,
    seconds: i32,
    lens: i32,
    depth: i32,
    applied: ?Values = null,
    size: Size = .{ .width = 0, .height = 0 },

    fn init() !Film {
        const shader = try rl.loadShaderFromMemory(null, @embedFile("retro.frag"));
        if (shader.id == rl.gl.rlGetShaderIdDefault()) return error.FilterShaderFailed;
        var locations = std.EnumArray(Effect, i32).initFill(-1);
        for (std.enums.values(Effect)) |effect| {
            if (effect_info.get(effect).uniform) |name| locations.set(effect, rl.getShaderLocation(shader, name));
        }
        return .{ .shader = shader, .locations = locations, .resolution = rl.getShaderLocation(shader, "resolution"), .seconds = rl.getShaderLocation(shader, "time"),
            .lens = rl.getShaderLocation(shader, "lens"), .depth = rl.getShaderLocation(shader, "sceneDepth") };
    }

    fn bind(f: *Film, s: *const Settings, size: Size, seconds: f32) void {
        if (!std.meta.eql(f.size, size)) {
            const res = rl.Vector2.init(@floatFromInt(size.width), @floatFromInt(size.height));
            rl.setShaderValue(f.shader, f.resolution, &res, .vec2);
            f.size = size;
        }
        for (std.enums.values(Effect)) |effect| {
            const strength = s.value(effect);
            if (f.locations.get(effect) < 0 or (f.applied != null and f.applied.?.get(effect) == strength)) continue;
            if (effect == .curve) {
                const c = tube.coefficients(strength);
                rl.setShaderValue(f.shader, f.locations.get(effect), &c, .vec4);
            } else rl.setShaderValue(f.shader, f.locations.get(effect), &strength, .float);
        }
        f.applied = s.values;
        if (s.value(.vhs) > 0 or s.value(.grain) > 0) rl.setShaderValue(f.shader, f.seconds, &seconds, .float);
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
        const direction = rl.math.vector3Normalize(rl.math.vector3Subtract(camera.target, camera.position));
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
        if (s.target) |target| {
            if (target.texture.width == size.width and target.texture.height == size.height) {
                if (linear != s.linear) {
                    rl.setTextureFilter(target.texture, if (linear) .bilinear else .point);
                    s.linear = linear;
                }
                return;
            }
        }
        const target = try @import("render_target.zig").depthTarget(size.width, size.height, true);
        rl.setTextureFilter(target.texture, if (linear) .bilinear else .point);
        rl.setTextureWrap(target.texture, .clamp);
        if (s.target) |old| rl.unloadRenderTexture(old);
        s.target = target;
        s.linear = linear;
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
        rl.gl.rlBindFramebuffer(rl.gl.rl_draw_framebuffer, s.target.?.id);
        // Resolve after the menu so its edges retain the window's multisampling.
        const color_buffer_bit = 0x4000;
        rl.gl.rlBlitFramebuffer(0, 0, size.width, size.height, 0, 0, size.width, size.height, color_buffer_bit);
        rl.gl.rlBindFramebuffer(rl.gl.rl_draw_framebuffer, 0);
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
        projection.m0 *= size.aspect() / Size.window().aspect();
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
                rl.setShaderValue(film.shader, film.lens, &s.lens, .vec4);
                rl.setShaderValueTexture(film.shader, film.depth, s.target.?.depth);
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
            try std.testing.expectApproxEqAbs(1 / w.aspect(), (1 / t.aspect()) * (t.aspect() / w.aspect()), 1e-6);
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
