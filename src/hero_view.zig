const std = @import("std");
const rl = @import("raylib");
const hero = @import("hero.zig");
const sim = @import("game.zig");
const wardrobe = @import("wardrobe.zig");
const grove = @import("grove.zig");
const arena = @import("arena.zig");
const art = @import("art.zig");
const capture_image = @import("capture.zig");
const V = rl.Vector3.init;

pub const Orbit = struct {
    yaw: f32 = -0.12,
    pitch: f32 = 0.12,

    pub fn turn(o: *Orbit, horizontal: f32, vertical: f32) void {
        o.yaw = @mod(o.yaw + horizontal, std.math.tau);
        o.pitch = std.math.clamp(o.pitch + vertical, -std.math.pi / 2.0, std.math.pi / 2.0);
    }

    fn camera(o: Orbit, model: wardrobe.Model, aspect: f32) rl.Camera3D {
        const s = @sin(o.yaw);
        const c = @cos(o.yaw);
        const h = @cos(o.pitch);
        const y = @sin(o.pitch);
        const frame: struct { target_y: f32, height: f32, width: f32 } = switch (model) {
            .hero => .{ .target_y = 0.99, .height = 2.64, .width = 3.12 },
            .warden => .{ .target_y = 0.85, .height = 2.3, .width = 3.5 },
            .tree => .{ .target_y = 1.8, .height = 5.3, .width = 7.3 },
            .snag => .{ .target_y = 1.8, .height = 4.8, .width = 5.8 },
            .grass => .{ .target_y = 0.23, .height = 1.0, .width = 1.9 },
            .ruins => .{ .target_y = arena.ruins[0].top / 2, .height = 3.7, .width = 5.4 },
            .brazier => .{ .target_y = 0.32, .height = 1.28, .width = 1.8 },
            .floor => .{ .target_y = 0, .height = 4.9, .width = 7.4 },
        };
        return .{ .position = V(5 * s * h, frame.target_y + 5 * y, 5 * c * h), .target = V(0, frame.target_y, 0), .up = V(-s * y, h, -c * y), .projection = .orthographic, .fovy = @max(frame.height, frame.width / aspect) };
    }
};

const Material = struct {
    texture: rl.Texture2D,
    cloth: rl.Shader,
    finishes: @import("wardrobe.zig").Uniforms,
    light: i32,
    eye: i32,
    lantern: i32,

    fn init() !Material {
        const texture = try hero.loadPaper();
        errdefer rl.unloadTexture(texture);
        const fragment = "#version 330\n" ++ @import("wardrobe.zig").shader_material_data ++ @embedFile("hero_material.glsl") ++ @embedFile("hero.frag");
        const cloth = try rl.loadShaderFromMemory(@embedFile("hero.vert"), fragment);
        if (cloth.id == rl.gl.rlGetShaderIdDefault()) return error.ModelShader;
        return .{ .texture = texture, .cloth = cloth, .eye = rl.getShaderLocation(cloth, "viewDir"), .finishes = .init(cloth), .lantern = rl.getShaderLocation(cloth, "lanternPos"), .light = rl.getShaderLocation(cloth, "keyLight") };
    }
};

pub const Clip = enum {
    idle,
    walk,
    run,
    strafe,
    guard,
    block,
    parry,
    slash,
    heavy,
    roll,
    stagger,
    fallen,
    pub fn name(clip: Clip) [:0]const u8 {
        return switch (clip) {
            .idle => "Idle",
            .walk => "Walk",
            .run => "Run",
            .strafe => "Strafe",
            .guard => "Guard",
            .block => "Block",
            .parry => "Parry",
            .slash => "Slash",
            .heavy => "Heavy attack",
            .roll => "Dodge roll",
            .stagger => "Stagger",
            .fallen => "Fallen",
        };
    }
};

const preview_origin = V(0, 0, 0);
const preview_loop_ticks = 168;
fn mannequin() sim.Game {
    var g = sim.Game{ .pos = preview_origin, .face = V(0, 0, 1) };
    for (&g.foes) |*foe| foe.hp = 0;
    return g;
}

pub const Viewer = struct {
    material: ?Material = null,
    plant: ?grove.Specimen = null,
    game: sim.Game = mannequin(),
    clip: Clip = .idle,
    ticks: usize = 0,
    lag: f32 = 0,

    pub fn reset(viewer: *Viewer, clip: Clip) void {
        viewer.clip = clip;
        viewer.ticks = 0;
        viewer.lag = 0;
        viewer.game = mannequin();
    }

    pub fn advance(viewer: *Viewer, clip: Clip, dt: f32) void {
        if (clip != viewer.clip) viewer.reset(clip);
        viewer.lag += dt;
        while (viewer.lag >= sim.tick) {
            viewer.lag -= sim.tick;
            const g = &viewer.game;
            const phase = viewer.ticks % preview_loop_ticks;
            const cue = phase == 15;
            var input = sim.Input{ .aim = V(0, 0, 1) };
            switch (clip) {
                .idle => {},
                .walk, .run => {
                    input.move = V(0, 0, 1);
                    input.run = clip == .run;
                },
                .strafe => {
                    input.guard = true;
                    input.move = V(1, 0, 0);
                },
                .guard => input.guard = true,
                .block, .parry => {
                    input.guard = phase >= (if (clip == .block) @as(usize, 8) else 34) and phase < 122;
                    if (phase == 44) g.foes[0] = .{ .pos = V(0, 0, 1.30), .face = V(0, 0, -1), .state = .windup, .timer = sim.tick };
                },
                .slash => input.attack = cue,
                .heavy => input.heavy = cue,
                .roll => input.roll = cue,
                .stagger => if (cue) {
                    g.action = .stagger;
                    g.timer = sim.stagger_time;
                    g.duration = sim.stagger_time;
                },
                .fallen => g.state = .dead,
            }
            g.stamina = sim.max_stamina;
            g.updatePreview(input);
            if (clip == .block or clip == .parry) g.foes[0].hp = 0;
            g.pos = preview_origin;
            viewer.ticks += 1;
        }
    }

    pub fn deinit(viewer: *Viewer) void {
        if (viewer.plant) |p| p.deinit();
        if (viewer.material) |m| {
            rl.unloadShader(m.cloth);
            rl.unloadTexture(m.texture);
        }
    }

    pub fn draw(viewer: *Viewer, model: wardrobe.Model, orbit: Orbit, looks: wardrobe.Looks, shoot_detail: bool) !void {
        if (viewer.material == null) viewer.material = try Material.init();
        switch (model) {
            .tree, .snag, .grass => if (viewer.plant == null or viewer.plant.?.model != model or !viewer.plant.?.recipes.matches(looks.generators, model.generator().?)) {
                const next = try grove.Specimen.init(model, looks.generators);
                if (viewer.plant) |p| p.deinit();
                viewer.plant = next;
            },
            else => {},
        }
        const m = viewer.material.?;
        const w = @max(1, rl.getScreenWidth());
        const h = @max(1, rl.getScreenHeight());
        const width: f32 = @floatFromInt(w);
        const height: f32 = @floatFromInt(h);
        var camera = orbit.camera(model, width / height);
        if (model.generator()) |kind| {
            const inspecting = shoot_detail and model == .tree;
            if (inspecting or !looks.generators.matches(.{}, kind)) {
                const plant = viewer.plant.?;
                const bounds = if (inspecting) plant.shoot.? else plant.bounds;
                const offset = rl.math.vector3Subtract(camera.position, camera.target);
                camera.target = bounds.center;
                camera.position = rl.math.vector3Add(camera.target, offset);
                camera.fovy = bounds.radius * @max(2.16, 3.8 * height / width);
            }
        }
        if (model == .hero) switch (viewer.clip) {
            .slash, .heavy, .roll => camera.fovy *= 1.39,
            else => {},
        };
        const canvas = rl.Rectangle.init(0, 0, width, height);
        rl.clearBackground(rl.Color.init(225, 215, 193, 255));
        rl.drawTexturePro(m.texture, canvas, canvas, rl.Vector2.init(0, 0), 0, rl.Color.init(200, 187, 164, 100));
        rl.beginMode3D(camera);
        rl.gl.rlDisableBackfaceCulling();
        const key = V(-0.58 * @cos(orbit.yaw) + 0.46 * @sin(orbit.yaw), 0.67, 0.58 * @sin(orbit.yaw) + 0.46 * @cos(orbit.yaw));
        const view_dir = rl.math.vector3Normalize(rl.math.vector3Subtract(camera.position, camera.target));
        rl.setShaderValue(m.cloth, m.eye, &view_dir, .vec3);
        rl.setShaderValue(m.cloth, m.light, &key, .vec3);
        m.finishes.apply(m.cloth, looks);
        rl.beginShaderMode(m.cloth);
        if (model != .hero) {
            const distant_lamp = V(0, -100, 0);
            rl.setShaderValue(m.cloth, m.lantern, &distant_lamp, .vec3);
        }
        switch (model) {
            .hero => {
                const actors = art.Actors.init(&viewer.game);
                const lamp = actors.lantern();
                rl.setShaderValue(m.cloth, m.lantern, &lamp, .vec3);
                hero.draw(&actors.rig, m.texture.id, false);
            },
            .warden => art.previewWarden(),
            .tree, .snag, .grass => viewer.plant.?.draw(model == .tree and shoot_detail),
            .ruins => art.previewRuin(),
            .brazier => art.brazier(V(0, arena.braziers[0].y, 0)),
            .floor => art.previewFloor(),
        }
        rl.endShaderMode();
        if (model == .hero) {
            rl.gl.rlDisableDepthMask();
            art.previewSwoosh(&viewer.game, camera);
            rl.gl.rlDrawRenderBatchActive();
            rl.gl.rlEnableDepthMask();
        }
        rl.gl.rlEnableBackfaceCulling();
        rl.endMode3D();

    }

    pub fn captureMotion(viewer: *Viewer, font: rl.Font, looks: wardrobe.Looks) !void {
        // One complete action loop per column, sampled from the same fixed-step player as the menu.
        const studies = [std.meta.fields(Clip).len]struct { clip: Clip, yaw: f32, peak: usize }{
            .{ .clip = .walk, .yaw = -1.18, .peak = 9 },
            .{ .clip = .run, .yaw = 2.41, .peak = 6 },
            .{ .clip = .strafe, .yaw = 0.48, .peak = 9 },
            .{ .clip = .slash, .yaw = -0.42, .peak = 5 },
            .{ .clip = .heavy, .yaw = -1.24, .peak = 9 },
            .{ .clip = .roll, .yaw = -1.36, .peak = 4 },
            .{ .clip = .guard, .yaw = 0.55, .peak = 12 },
            .{ .clip = .block, .yaw = -0.85, .peak = 8 },
            .{ .clip = .parry, .yaw = 0.69, .peak = 8 },
            .{ .clip = .idle, .yaw = -0.65, .peak = 2 },
            .{ .clip = .stagger, .yaw = -0.9, .peak = 6 },
            .{ .clip = .fallen, .yaw = -1.12, .peak = 24 },
        };
        comptime {
            var seen = std.EnumSet(Clip).initEmpty();
            for (studies) |study| {
                if (seen.contains(study.clip)) @compileError("duplicate capture study for " ++ @tagName(study.clip));
                seen.insert(study.clip);
            }
        }
        const side = rl.getScreenHeight();
        const span: f32 = @floatFromInt(side);
        const left: f32 = @floatFromInt(@divTrunc(rl.getScreenWidth() - side, 2));
        const tile = 288;
        const frames = 28;
        var film = rl.genImageColor(tile * studies.len, tile * frames, .blank);
        defer rl.unloadImage(film);
        var poses = rl.genImageColor(side * 3, side * @as(i32, (studies.len + 2) / 3), .blank);
        defer rl.unloadImage(poses);
        for (studies, 0..) |study, col| {
            const clip = study.clip;
            viewer.reset(clip);
            for (0..frames) |frame| {
                const ticks: usize = if (clip == .fallen) 16 else @divExact(preview_loop_ticks, frames);
                for (0..ticks) |_| viewer.advance(clip, sim.tick);
                rl.beginDrawing();
                defer rl.endDrawing();
                try viewer.draw(.hero, .{ .yaw = study.yaw }, looks, false);
                rl.drawTextEx(font, clip.name(), rl.Vector2.init(left + 20, span - 48), 30, 0.4, rl.Color.init(74, 61, 54, 255));
                const screen = try capture_image.readScreen();
                defer rl.unloadImage(screen);
                const src = rl.Rectangle.init(left, 0, span, span);
                if (frame == study.peak) {
                    rl.imageDraw(&poses, screen, src, rl.Rectangle.init(span * @as(f32, @floatFromInt(col % 3)), span * @as(f32, @floatFromInt(col / 3)), span, span), .white);
                }
                rl.imageDraw(&film, screen, src, rl.Rectangle.init(tile * @as(f32, @floatFromInt(col)), tile * @as(f32, @floatFromInt(frame)), tile, tile), .white);
            }
        }
        if (!rl.exportImage(poses, "shots/hero-actions.png") or !rl.exportImage(film, "shots/hero-motion-strip.png")) return error.CaptureFailed;
    }

    pub fn captureSheet(viewer: *Viewer, font: rl.Font, looks: wardrobe.Looks) !void {
        const half_pi: f32 = std.math.pi / 2.0;
        const views = [_]struct { [:0]const u8, Orbit }{
            .{ "Front", .{ .yaw = 0, .pitch = 0.07 } },
            .{ "Back", .{ .yaw = std.math.pi, .pitch = 0.07 } },
            .{ "Sword side", .{ .yaw = -half_pi, .pitch = 0.03 } },
            .{ "Shield side", .{ .yaw = half_pi, .pitch = 0.03 } },
            .{ "Above", .{ .yaw = 0, .pitch = half_pi } },
            .{ "Below", .{ .yaw = 0, .pitch = -half_pi } },
        };
        const side = rl.getScreenHeight();
        const span: f32 = @floatFromInt(side);
        var sheet = rl.genImageColor(side * 3, side * 2, .blank);
        defer rl.unloadImage(sheet);
        for (views, 0..) |sample, i| {
            rl.beginDrawing();
            defer rl.endDrawing();
            try viewer.draw(.hero, sample[1], looks, false);
            const left: f32 = @floatFromInt(@divTrunc(rl.getScreenWidth() - side, 2));
            rl.drawTextEx(font, sample[0], rl.Vector2.init(left + 20, span - 47), 25, 0.4, rl.Color.init(74, 61, 54, 255));
            const frame = try capture_image.readScreen();
            defer rl.unloadImage(frame);
            rl.imageDraw(&sheet, frame, .{ .x = left, .y = 0, .width = span, .height = span }, .{ .x = span * @as(f32, @floatFromInt(i % 3)), .y = span * @as(f32, @floatFromInt(i / 3)), .width = span, .height = span }, .white);
        }
        if (!rl.exportImage(sheet, "shots/hero-turnaround.png")) return error.CaptureFailed;
    }
};

test "viewer plays live game actions and advances cloth independently of render rate" {
    var a = Viewer{};
    var b = Viewer{};
    a.advance(.run, 24 * sim.tick);
    for (0..24) |_| b.advance(.run, sim.tick);
    try std.testing.expectApproxEqAbs(a.game.motion.gait, b.game.motion.gait, 0.03);
    const folds = b.game.motion.folds();
    try std.testing.expect(folds[1][3].z < folds[0][3].z and folds[0][3].z < 0);
    try std.testing.expectEqual(preview_origin, b.game.pos);
    for (0..35) |_| b.advance(.heavy, sim.tick);
    try std.testing.expectEqual(.heavy, b.game.action);
    try std.testing.expect(b.game.vision.observer == null);
    try std.testing.expect(std.mem.allEqual(u8, std.mem.asBytes(&b.game.vision.pixels), 0));
    b.reset(.idle);
    try std.testing.expectEqual(@as(f32, 0), b.game.motion.moving);
}

test "camera remains upright and points at the hero at either orbital pole" {
    var orbit = Orbit{};
    for ([_]f32{ -5, 10 }) |tilt| {
        orbit.turn(1.23, tilt);
        const camera = orbit.camera(.hero, 1);
        const direction = rl.math.vector3Normalize(rl.math.vector3Subtract(camera.target, camera.position));
        try std.testing.expectApproxEqAbs(@as(f32, 0), rl.math.vector3DotProduct(camera.up, direction), 0.00001);
        try std.testing.expectApproxEqAbs(@as(f32, 1), rl.math.vector3Length(camera.up), 0.00001);
    }
}

test "shield studies receive the same hit as a held or timed gameplay guard" {
    for ([_]Clip{ .block, .parry }) |clip| {
        var viewer = Viewer{};
        for (0..54) |_| viewer.advance(clip, sim.tick);
        try std.testing.expectEqual(if (clip == .block) sim.Feedback.block else sim.Feedback.parry, viewer.game.feedback);
        try std.testing.expect(viewer.game.guard);
    }
}

test "running keeps the gaze within six degrees of horizontal" {
    var viewer = Viewer{};
    for (0..180) |_| {
        viewer.advance(.run, sim.tick);
        const actors = art.Actors.init(&viewer.game);
        const r = actors.rig;
        const pitch = actors.hero.body.tilt + std.math.atan2(r.bend_sin, r.bend_cos) + std.math.atan2(r.head_sin, r.head_cos);
        try std.testing.expect(@abs(pitch) < std.math.degreesToRadians(@as(f32, 6)));
    }
    try std.testing.expect(viewer.game.motion.run() > 0.99);
}
