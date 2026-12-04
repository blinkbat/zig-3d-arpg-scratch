const std = @import("std");
const rl = @import("raylib");
const hero = @import("hero.zig");
const golem_model = @import("golem.zig");
const sim = @import("game.zig");
const wardrobe = @import("wardrobe.zig");
const grove = @import("grove.zig");
const arena = @import("arena.zig");
const art = @import("art.zig");
const ground_art = @import("ground_art.zig");
const paper = @import("paper.zig");
const capture_image = @import("capture.zig");
const render_target = @import("render_target.zig");
const V = rl.Vector3.init;

pub const Framing = struct { target_y: f32, height: f32, width: f32, pitch: f32 = 0.12 };

pub fn framing(model: wardrobe.Model) Framing {
    return switch (model) {
        .hero => .{ .target_y = 0.99, .height = 2.64, .width = 3.12 },
        .slime => .{ .target_y = 0.32, .height = 1.3, .width = 1.9 },
        .pib => .{ .target_y = 0.78, .height = 1.95, .width = 2.7 },
        .cracked_soul => .{ .target_y = 0.55, .height = 1.8, .width = 2.1 },
        .chest => .{ .target_y = 0.42, .height = 1.5, .width = 1.9, .pitch = 0.32 },
        .bird => .{ .target_y = 0.34, .height = 1.22, .width = 1.65 },
        .bloat => .{ .target_y = 1.26, .height = 2.1, .width = 2.3 },
        .golem => .{ .target_y = 1.2 * golem_model.scale, .height = 2.8 * golem_model.scale, .width = 3.3 * golem_model.scale },
        .tree => .{ .target_y = 1.8, .height = 5.3, .width = 7.3 },
        .snag => .{ .target_y = 1.8, .height = 4.8, .width = 5.8 },
        .grass => .{ .target_y = 0.23, .height = 1.0, .width = 1.9, .pitch = 0.32 },
        .ruins => .{ .target_y = art.preview_ruins[0].top / 2, .height = 4.8, .width = 8.8, .pitch = 0.27 },
        .brazier => .{ .target_y = 0.32, .height = 1.28, .width = 1.8, .pitch = 0.32 },
        .floor => .{ .target_y = 0, .height = 4.9, .width = 7.4, .pitch = 0.84 },
    };
}

pub const Orbit = struct {
    yaw: f32 = -0.12,
    pitch: f32 = framing(.hero).pitch,

    pub fn turn(o: *Orbit, horizontal: f32, vertical: f32) void {
        o.yaw = @mod(o.yaw + horizontal, std.math.tau);
        o.pitch = std.math.clamp(o.pitch + vertical, -std.math.pi / 2.0, std.math.pi / 2.0);
    }

    fn camera(o: Orbit, model: wardrobe.Model, aspect: f32) rl.Camera3D {
        const s = @sin(o.yaw);
        const c = @cos(o.yaw);
        const h = @cos(o.pitch);
        const y = @sin(o.pitch);
        const frame = framing(model);
        return .{ .position = V(5 * s * h, frame.target_y + 5 * y, 5 * c * h), .target = V(0, frame.target_y, 0), .up = V(-s * y, h, -c * y), .projection = .orthographic, .fovy = @max(frame.height, frame.width / aspect) };
    }
};

const ClothUniform = enum { viewDir, lanternPos, keyLight };
// The paper is unit 0; the viewer shows the models' own looks, never a map's cuts.
const ClothSampler = enum(i32) { materialData = 1 };
const no_cuts = wardrobe.Cuts{};

const Material = struct {
    texture: rl.Texture2D,
    cloth: rl.Shader,
    finishes: wardrobe.Finishes,
    uniforms: render_target.Locations(ClothUniform),

    fn init() !Material {
        const texture = try hero.loadPaper();
        errdefer rl.unloadTexture(texture);
        const cloth = try render_target.loadShader(render_target.glsl(@embedFile("hero.vert")), render_target.glsl(wardrobe.material_glsl ++ @embedFile("hero.frag")), error.ModelShader);
        errdefer rl.unloadShader(cloth);
        try render_target.bindSamplers(ClothSampler, cloth);
        return .{ .texture = texture, .cloth = cloth, .finishes = try .require(cloth), .uniforms = render_target.locations(ClothUniform, cloth) };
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
    return .{ .pos = preview_origin, .face = V(0, 0, 1) };
}

fn previewArena() *arena.Arena {
    const Preview = struct {
        var floor: arena.Arena = .{};
    };
    if (Preview.floor.version() == 0) Preview.floor.loadEditor(&.{}) catch unreachable;
    return &Preview.floor;
}

pub const Viewer = struct {
    material: ?Material = null,
    plant: ?grove.Specimen = null,
    ruin: ?paper.VertexArray = null,
    figure: paper.Mesh = .{},
    shell: paper.Mesh = .{},
    figure_model: ?wardrobe.Model = null,
    game: sim.Game = mannequin(),
    clip: Clip = .idle,
    ticks: usize = 0,
    lag: f32 = 0,
    golem_time: f32 = 0,

    pub fn reset(viewer: *Viewer, clip: Clip) void {
        viewer.clip = clip;
        viewer.ticks = 0;
        viewer.lag = 0;
        viewer.game = mannequin();
    }

    pub fn advance(viewer: *Viewer, clip: Clip, dt: f32) void {
        const area = previewArena();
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
                    input.guard = clip == .block and phase >= 8 and phase < 122;
                    input.parry = clip == .parry and phase == 34;
                    if (phase == 44) {
                        g.foes[0] = .spawn(.pib, V(0, 0, 1.30));
                        g.foes[0].face = V(0, 0, -1);
                        g.foes[0].state = .windup;
                        g.foes[0].timer = sim.tick;
                    }
                },
                .slash => input.attack = cue,
                .heavy => input.heavy = cue,
                .roll => input.roll = cue,
                .stagger => if (cue) g.start(.stagger),
                .fallen => g.state = .dead,
            }
            g.stamina = sim.max_stamina;
            g.update(input, area);
            if (clip == .block or clip == .parry) g.foes[0].hp = 0;
            g.pos = preview_origin;
            viewer.ticks += 1;
        }
    }

    pub fn deinit(viewer: *Viewer) void {
        viewer.figure.deinit();
        viewer.shell.deinit();
        if (viewer.plant) |p| p.deinit();
        if (viewer.ruin) |ruin| ruin.deinit();
        if (viewer.material) |*m| {
            m.finishes.deinit();
            rl.unloadShader(m.cloth);
            rl.unloadTexture(m.texture);
        }
    }

    pub fn draw(viewer: *Viewer, model: wardrobe.Model, orbit: Orbit, looks: wardrobe.Looks, shoot_detail: bool) !void {
        if (viewer.material == null) viewer.material = try Material.init();
        const m = &viewer.material.?;
        const window = render_target.windowPixels();
        const width = window.x;
        const height = window.y;
        var camera = orbit.camera(model, render_target.windowAspect());
        const inspecting = shoot_detail and model == .tree;
        if (model.generator()) |kind| {
            if (viewer.plant == null or viewer.plant.?.kind != kind or !viewer.plant.?.recipes.matches(looks.generators, kind)) {
                var next = try grove.Specimen.init(kind, looks.generators);
                errdefer next.deinit();
                try next.upload();
                if (viewer.plant) |p| p.deinit();
                viewer.plant = next;
            }
            if (inspecting or !looks.generators.matches(.{}, kind)) {
                const plant = viewer.plant.?;
                const bounds = if (inspecting) plant.shoot.? else plant.bounds;
                const offset = rl.math.vector3Subtract(camera.position, camera.target);
                camera.target = bounds.center;
                camera.position = rl.math.vector3Add(camera.target, offset);
                camera.fovy = bounds.radius * @max(2.16, 3.8 * height / width);
            }
        }
        if (model == .ruins and viewer.ruin == null) viewer.ruin = try art.previewRuin();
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
        m.uniforms.put(m.cloth, .viewDir, rl.math.vector3Negate(render_target.cameraForward(camera)));
        m.uniforms.put(m.cloth, .keyLight, key);
        try m.finishes.apply(m.cloth, looks, &no_cuts);
        rl.beginShaderMode(m.cloth);
        rl.gl.rlActiveTextureSlot(@intFromEnum(ClothSampler.materialData));
        rl.gl.rlEnableTexture(m.finishes.texture.?.id);
        rl.gl.rlActiveTextureSlot(0);
        if (model != .hero) {
            m.uniforms.put(m.cloth, .lanternPos, V(0, -100, 0));
        }
        const facing = V(0, 0, 1);
        switch (model) {
            .hero => {
                viewer.figure_model = null;
                const actors = art.Actors.init(&viewer.game, previewArena());
                m.uniforms.put(m.cloth, .lanternPos, actors.lantern());
                try hero.build(&actors.rig, false, &viewer.figure);
                viewer.drawFigure(m, false);
            },
            .cracked_soul => {},
            .chest => {
                viewer.figure_model = null;
                const swing: f32 = @floatCast(0.5 - 0.5 * @cos(rl.getTime() * 1.6));
                const pose = @import("chest.zig").Pose{ .pos = preview_origin, .turn = .of(-30), .open = swing };
                pose.append(viewer.figure.start());
                try viewer.figure.upload();
                viewer.drawFigure(m, false);
            },
            .bird => {
                if (viewer.figure_model != model) {
                    viewer.figure_model = null;
                    const mesh = viewer.figure.start();
                    const pose = @import("bird.zig").Pose{ .pos = preview_origin, .yaw = 0.8 };
                    pose.append(mesh);
                    try mesh.upload();
                    viewer.figure_model = model;
                }
                viewer.drawFigure(m, false);
            },
            .slime, .pib, .bloat, .golem => {
                const pose: art.FoePose = switch (model) {
                    .slime => .{ .slime = .{ .pos = preview_origin, .face = facing } },
                    .pib => .{ .pib = .{ .pos = preview_origin, .face = facing } },
                    .bloat => .{ .bloat = .{ .pos = preview_origin, .face = facing } },
                    .golem => .{ .golem = .{ .pos = preview_origin, .face = facing, .wave = viewer.golem_time * golem_model.wave_rate } },
                    else => unreachable,
                };
                if (viewer.figure_model != model or model == .golem) {
                    viewer.figure_model = null;
                    try pose.build(false, false, &viewer.figure, &viewer.shell);
                    viewer.figure_model = model;
                }
                viewer.drawFigure(m, pose.hasMembrane());
            },
            .tree, .snag, .grass => viewer.plant.?.draw(m.cloth, inspecting),
            .ruins => viewer.ruin.?.drawRange(m.cloth, rl.gl.rlGetTextureIdDefault(), 0, viewer.ruin.?.count),
            .brazier => art.brazier(V(0, arena.brazier_y, 0)),
            .floor => ground_art.previewFloor(),
        }
        rl.endShaderMode();
        if (model == .cracked_soul) paper.translucent(art.drawCrackedSoul, .{ art.crackedSoulCenter(preview_origin), @as(f32, @floatCast(rl.getTime())) });
        if (model == .hero) paper.translucent(art.previewSwoosh, .{ &viewer.game, camera });
        rl.gl.rlEnableBackfaceCulling();
        rl.endMode3D();
    }

    fn drawFigure(viewer: *const Viewer, m: *const Material, membrane: bool) void {
        viewer.figure.draw(m.cloth, m.texture.id);
        if (membrane) paper.translucent(paper.Mesh.draw, .{ &viewer.shell, m.cloth, m.texture.id });
    }

    pub fn captureMotion(viewer: *Viewer, font: rl.Font, looks: wardrobe.Looks) !void {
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
        const square = capture_image.squareView();
        const side: i32 = @intFromFloat(square.width);
        const tile = 288;
        const frames = 28;
        var film = capture_image.Sheet.init(studies.len * frames, studies.len, tile, tile);
        defer film.deinit();
        var poses = capture_image.Sheet.init(studies.len, 3, side, side);
        defer poses.deinit();
        for (studies, 0..) |study, col| {
            const clip = study.clip;
            viewer.reset(clip);
            for (0..frames) |frame| {
                const ticks: usize = if (clip == .fallen) 16 else @divExact(preview_loop_ticks, frames);
                for (0..ticks) |_| viewer.advance(clip, sim.tick);
                rl.beginDrawing();
                defer rl.endDrawing();
                try viewer.draw(.hero, .{ .yaw = study.yaw }, looks, false);
                captionSquare(font, clip.name(), square, 30);
                if (frame == study.peak) try poses.addScreen(square, col);
                try film.addScreen(square, frame * studies.len + col);
            }
        }
        try poses.save("hero-actions.png");
        try film.save("hero-motion-strip.png");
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
        const square = capture_image.squareView();
        const side: i32 = @intFromFloat(square.width);
        var sheet = capture_image.Sheet.init(views.len, 3, side, side);
        defer sheet.deinit();
        for (views, 0..) |sample, i| {
            rl.beginDrawing();
            defer rl.endDrawing();
            try viewer.draw(.hero, sample[1], looks, false);
            captionSquare(font, sample[0], square, 25);
            try sheet.addScreen(square, i);
        }
        try sheet.save("hero-turnaround.png");
    }
};

fn captionSquare(font: rl.Font, text: [:0]const u8, square: rl.Rectangle, size: f32) void {
    rl.drawTextEx(font, text, rl.Vector2.init(square.x + 20, square.y + square.height - 48), size, 0.4, rl.Color.init(74, 61, 54, 255));
}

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
    b.reset(.idle);
    try std.testing.expectEqual(@as(f32, 0), b.game.motion.moving);
}

test "camera remains upright and points at the hero at either orbital pole" {
    var orbit = Orbit{};
    for ([_]f32{ -5, 10 }) |tilt| {
        orbit.turn(1.23, tilt);
        const camera = orbit.camera(.hero, 1);
        const direction = render_target.cameraForward(camera);
        try std.testing.expectApproxEqAbs(@as(f32, 0), rl.math.vector3DotProduct(camera.up, direction), 0.00001);
        try std.testing.expectApproxEqAbs(@as(f32, 1), rl.math.vector3Length(camera.up), 0.00001);
    }
}

test "shield studies receive the same hit as a held or timed gameplay guard" {
    const area = try arena.testArena();
    defer area.destroy();
    const maps = @import("world.zig");
    var raised = maps.World{};
    defer raised.deinit();
    @memset(&raised.terrain.levels, 1);
    _ = try raised.add(.{ .kind = .pier, .x = 0, .z = 0.65, .shape = .{ .w = 0.5, .d = 0.4, .top = 2.0 } });
    try area.loadEditor(&raised);
    const raised_ground = area.groundMap();
    for ([_]Clip{ .block, .parry }) |clip| {
        var viewer = Viewer{};
        for (0..54) |_| viewer.advance(clip, sim.tick);
        try std.testing.expectEqual(if (clip == .block) sim.Feedback.block else sim.Feedback.parry, viewer.game.feedback);
        try std.testing.expectEqual(clip == .block, viewer.game.guard);
        try std.testing.expectEqual(raised_ground, area.groundMap());
        try std.testing.expect(area.blocks().len > 0);
    }
}

test "running keeps the gaze within six degrees of horizontal" {
    var viewer = Viewer{};
    for (0..180) |_| {
        viewer.advance(.run, sim.tick);
        const actors = art.Actors.init(&viewer.game, previewArena());
        const r = actors.rig;
        const pitch = actors.hero.body.tilt + std.math.atan2(r.bend.s, r.bend.c) + std.math.atan2(r.head.s, r.head.c);
        try std.testing.expect(@abs(pitch) < std.math.degreesToRadians(@as(f32, 6)));
    }
    try std.testing.expect(viewer.game.motion.run() > 0.99);
}
