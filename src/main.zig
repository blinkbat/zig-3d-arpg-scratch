const std = @import("std");
const rl = @import("raylib");
const sim = @import("game.zig");
const controls = @import("controls.zig");
const hud = @import("hud.zig");
const lighting = @import("lighting.zig");
const menu = @import("menu.zig");
const retro = @import("retro.zig");
const Viewer = @import("hero_view.zig").Viewer;
const capture_image = @import("capture.zig");

const wardrobe_module = @import("wardrobe.zig");
const Looks = wardrobe_module.Looks;

const cycle_seconds = 20 * 60;
fn cameraFor(g: *const sim.Game) rl.Camera3D {
    const aspect = @as(f32, @floatFromInt(rl.getScreenWidth())) / @as(f32, @floatFromInt(@max(1, rl.getScreenHeight())));
    return heroCamera(g, aspect);
}

fn heroCamera(g: *const sim.Game, aspect: f32) rl.Camera3D {
    const target = g.focusPoint();
    return .{ .position = rl.math.vector3Add(target, sim.v(0, 17.05, 15.35)), .target = target, .up = sim.v(0, 1, 0),
        .projection = .orthographic, .fovy = @max(11.2, 12.76 / aspect) + 0.12 * g.shake };
}

test "the camera centers the hero at the rim, under lock-on and during impacts" {
    var g = sim.Game{ .target = 0, .shake = 1 };
    for ([_]sim.V{ sim.v(-26,0,1), sim.v(0,0,0), sim.v(20,0,15) }) |pos| {
        g.pos = pos;
        const camera = heroCamera(&g, 16.0/9.0);
        try std.testing.expectEqual(sim.v(pos.x, pos.y + 0.9, pos.z), camera.target);
    }
}

const Driver = struct {
    lag: f32 = 0,
    pending: sim.Input = .{},
    fn advance(d: *Driver, g: *sim.Game, elapsed: f32, input: sim.Input) void {
        d.lag += @min(elapsed, 0.1);
        d.pending.move = input.move;
        d.pending.run = input.run;
        if (input.toggle_lock) d.pending.toggle_lock = !d.pending.toggle_lock;
        if (input.flick_target) |flick| d.pending.flick_target = flick;
        if (input.cycle_target != 0) d.pending.cycle_target = input.cycle_target;
        if (input.guard_pressed) {
            const aim = input.facingDirection();
            d.pending.aim = sim.directionOrFacing(aim, g.face);
        } else if (!d.pending.guard_pressed) {
            d.pending.aim = input.aim;
        }
        if (input.requestedAction() != .idle) {
            d.pending.attack = input.attack;
            d.pending.heavy = input.heavy;
            d.pending.roll = input.roll;
            d.pending.combat_press = .{
                .direction = sim.directionOrFacing(input.combatDirection(), g.face),
                .moving_roll = input.movingRoll(),
            };
        }
        d.pending.guard = input.guard;
        d.pending.guard_pressed = d.pending.guard_pressed or input.guard_pressed;
        d.pending.heal = d.pending.heal or input.heal;
        while (d.lag >= sim.tick) {
            var step = d.pending;
            step.guard = step.guard or step.guard_pressed;
            g.update(step);
            d.pending = .{ .move = input.move, .aim = input.aim, .guard = input.guard, .run = input.run };
            d.lag -= sim.tick;
            if (d.lag >= sim.tick) g.vision.track(g.pos);
        }
        g.vision.reveal(g.pos);
    }
};

// Filtered menus retain the scene beneath the live film and overlay.
// Direct rendering retains the final multisampled menu, including its input hints.
const FrozenFrame = struct {
    window: rl.Vector2,
    looks: @import("wardrobe.zig").Looks,
    content: union(enum) {
        direct: struct { screen: menu.Screen, selected: menu.Row, filter_row: usize, preset: retro.Filter, pad: bool, render_size: [2]i32 },
        filtered: f32,
    },

    fn forMenu(ui: *const menu.State, window: rl.Vector2, render_size: [2]i32, pad: bool) ?FrozenFrame {
        switch (ui.screen) {
            .paused, .controls, .filters => {},
            else => return null,
        }
        return .{ .window = window, .looks = ui.looks, .content = if (ui.filter.active())
            .{ .filtered = ui.filter.value(.pixelate) }
        else
            .{ .direct = .{ .screen = ui.screen, .selected = ui.selected, .filter_row = ui.filter_row,
                .preset = ui.filter.preset, .pad = pad, .render_size = render_size } } };
    }
};

pub fn main() !void {
    var args = try std.process.argsWithAllocator(std.heap.page_allocator);
    defer args.deinit();
    _ = args.next();
    const Mode = enum { play, shot, bench };
    const run: Mode = if (args.next()) |a| blk: {
        if (args.next() != null) return error.UnknownArgument;
        if (std.mem.eql(u8, a, "--shot")) break :blk .shot;
        if (std.mem.eql(u8, a, "--bench")) break :blk .bench;
        return error.UnknownArgument;
    } else .play;
    const shots = run != .play;
    rl.setConfigFlags(.{ .window_hidden = shots, .window_unfocused = shots, .window_resizable = !shots, .vsync_hint = !shots, .msaa_4x_hint = true });
    rl.initWindow(1280, 720, "Cinder Court");
    if (!rl.isWindowReady()) return error.WindowInit;
    defer rl.closeWindow();
    var store = try wardrobe_module.Store.init();
    defer store.deinit();
    const looks = try store.load();
    var renderer = try lighting.Renderer.init(looks.generators);
    defer renderer.deinit();
    var font = try rl.loadFontFromMemory(".ttf", @embedFile("assets/Balthazar-Regular.ttf"), 64, null);
    defer rl.unloadFont(font);
    rl.genTextureMipmaps(&font.texture);
    rl.setTextureFilter(font.texture, .trilinear);
    var viewer = Viewer{};
    defer viewer.deinit();
    if (run == .bench) return bench(&renderer, font, looks);
    if (shots) {
        try captures(&renderer, font, looks);
        try captureEditors(&viewer, font, looks, &store);
        try captureGenerators(&viewer, font, looks);
        try viewer.captureSheet(font, looks);
        return viewer.captureMotion(font, looks);
    }
    rl.setExitKey(.null);
    rl.setWindowMinSize(760, 480);
    rl.setTargetFPS(60);

    var g = sim.Game{};
    g.vision.reveal(g.pos);
    var driver = Driver{};
    var pad = controls.Controls{};
    defer pad.stop();
    var ui = menu.State{ .looks = looks, .store = &store };
    var phase: f32 = 0.25;
    var frozen: ?FrozenFrame = null;
    while (!rl.windowShouldClose()) {
        const dt = std.math.clamp(rl.getFrameTime(), 0, 0.1);
        const frame = pad.read(dt, &g, cameraFor(&g), &ui.filter, ui.screen == .playing and rl.isWindowFocused());
        const size = rl.Vector2.init(@floatFromInt(rl.getScreenWidth()), @floatFromInt(rl.getScreenHeight()));
        if (rl.isWindowFocused()) {
            const previous = ui.screen;
            if (ui.update(frame.menu, pad.using_pad, rl.getMousePosition(), size, dt)) break;
            if (ui.screen == .model and ui.model == .hero) {
                if (previous != .model) viewer.reset(ui.clip);
                viewer.advance(ui.clip, dt);
            }
            if (ui.screen == .playing and previous == .playing) {
                if (frame.restart and g.state != .playing) {
                    g = .{};
                    g.vision.setPhase(phase, null);
                    driver = .{};
                    pad.stop();
                }
                if (frame.advance) phase = @mod(phase + 0.25, 1);
                phase = @mod(phase + dt / cycle_seconds, 1);
                g.vision.setPhase(phase, dt);
                driver.advance(&g, dt, frame.input);
                pad.rumble(g.motor_low, g.motor_high);
            } else {
                driver = .{};
                pad.stop();
                if (ui.screen == .title) g.time += dt;
            }
        } else {
            driver = .{};
            ui.cancelInteraction();
            pad.stop();
        }
        rl.beginDrawing();
        defer rl.endDrawing();
        if (ui.screen == .model) {
            try viewer.draw(ui.model, ui.orbit, ui.draft_looks, ui.shoot_detail);
            ui.draw(font, pad.using_pad, phase);
            frozen = null;
        } else {
            const next = FrozenFrame.forMenu(&ui, size, .{ rl.getRenderWidth(), rl.getRenderHeight() }, pad.using_pad);
            const mode: SceneDraw = if (next == null) .live else if (std.meta.eql(next, frozen)) .reuse else .freeze;
            const retained = try draw(&renderer, font, &g, phase, pad.using_pad, &ui, @floatCast(rl.getTime()), mode);
            frozen = if (retained) next else null;
        }
    }
}

const SceneDraw = enum { live, freeze, reuse };

extern var glad_glFinish: *const fn () callconv(if (@import("builtin").os.tag == .windows) .winapi else .c) void;

// Frame-cost measurement only: scripted inputs exercise each rendering path, not play quality.
fn bench(renderer: *lighting.Renderer, font: rl.Font, looks: Looks) !void {
    const Scenario = struct { name: []const u8, phase: f32, walk: bool, start: sim.V, crowd: bool = false };
    const scenarios = [_]Scenario{
        .{ .name = "night, pibs closing in", .phase = 0.75, .walk = false, .start = sim.v(9, 0, -7.5), .crowd = true },
        .{ .name = "day, standing", .phase = 0.3, .walk = false, .start = sim.v(0, 0, 3.5) },
        .{ .name = "day, walking in the grove", .phase = 0.3, .walk = true, .start = sim.v(-11, 0, 9) },
        .{ .name = "dusk, standing", .phase = 0.49, .walk = false, .start = sim.v(0, 0, 3.5) },
        .{ .name = "night, walking", .phase = 0.75, .walk = true, .start = sim.v(-11, 0, 9) },
    };
    const frames = 360;
    const ui = menu.State{ .screen = .playing, .looks = looks };
    for (scenarios) |s| {
        var g = sim.Game{ .pos = s.start };
        if (s.crowd) {
            var k: f32 = 0;
            for (&g.foes) |*f| if (f.kind == .pib) {
                f.pos = sim.v(s.start.x - 2 + 2 * k, 0, s.start.z - 2.5);
                k += 1;
            };
        }
        var driver = Driver{};
        var phase = s.phase;
        var sim_ns: u64 = 0;
        var draw_ns: u64 = 0;
        for (0..frames + 30) |i| {
            const dt: f32 = 1.0 / 60.0;
            const angle = @as(f32, @floatFromInt(i)) * 0.012;
            const input = sim.Input{ .move = if (s.walk) sim.v(@cos(angle), 0, @sin(angle)) else sim.zero };
            var timer = try std.time.Timer.start();
            phase = @mod(phase + dt / cycle_seconds, 1);
            g.vision.setPhase(phase, dt);
            driver.advance(&g, dt, input);
            const sim_lap = timer.lap();
            rl.beginDrawing();
            _ = try draw(renderer, font, &g, phase, false, &ui, g.time, .live);
            glad_glFinish();
            const draw_lap = timer.lap();
            rl.endDrawing();
            if (i >= 30) {
                sim_ns += sim_lap;
                draw_ns += draw_lap;
            }
        }
        const ms = struct {
            fn of(ns: u64) f64 {
                return @as(f64, @floatFromInt(ns)) / frames / 1e6;
            }
        }.of;
        std.debug.print("{s:<28} sim {d:>6.3} ms   draw {d:>6.3} ms\n", .{ s.name, ms(sim_ns), ms(draw_ns) });
    }
}

fn draw(renderer: *lighting.Renderer, font: rl.Font, g: *const sim.Game, phase: f32, pad: bool, ui: *const menu.State, fx_time: f32, mode: SceneDraw) !bool {
    rl.clearBackground(.black);
    if (mode == .reuse and !ui.filter.active()) {
        renderer.screen.presentDirect();
        return true;
    }
    const camera = cameraFor(g);
    if (mode == .reuse) {
        try renderer.presentFrozen(&ui.filter, fx_time);
    } else {
        try renderer.draw(g, camera, phase, &ui.filter, fx_time, ui.looks);
    }
    if (ui.screen == .playing) hud.draw(font, g, pad, camera, &ui.filter) else ui.draw(font, pad, phase);
    if (mode == .freeze and !ui.filter.active()) renderer.screen.retainDirect() catch return false;
    return mode != .live;
}

fn capture(renderer: *lighting.Renderer, font: rl.Font, g: *const sim.Game, phase: f32, ui: menu.State, comptime name: []const u8) !void {
    rl.beginDrawing();
    defer rl.endDrawing();
    var sample = g.*;
    sample.vision.setPhase(phase, null);
    sample.vision.reveal(sample.pos);
    _ = try draw(renderer, font, &sample, phase, false, &ui, g.time, .live);
    try capture_image.saveScreen(name);
}

fn captureEditors(viewer: *Viewer, font: rl.Font, looks: Looks, store: *wardrobe_module.Store) !void {
    const wardrobe = @import("wardrobe.zig");
    const models = std.enums.values(wardrobe.Model);
    var sheet = capture_image.Sheet.thumbnails(models.len);
    defer sheet.deinit();
    var editor = menu.State{ .store = store, .screen = .model, .looks = looks, .draft_looks = looks };
    for (models, 0..) |model, i| {
        editor.selectModel(model);
        rl.beginDrawing();
        defer rl.endDrawing();
        try viewer.draw(model, editor.orbit, editor.draft_looks, editor.shoot_detail);
        editor.draw(font, false, 0);
        const frame = try capture_image.readScreen();
        defer rl.unloadImage(frame);
        if (model == .ruins) try capture_image.saveImage(frame, "ruins-editor.png");
        if (model == .hero) try capture_image.saveImage(frame, "hero-editor.png");
        if (model == .bloat) try capture_image.saveImage(frame, "caustic-bloat-editor.png");
        sheet.addWhole(frame, i);
        if (model == .tree) {
            editor.slot = .leaves;
            editor.selectPanel(.texture);
            try viewer.draw(model, editor.orbit, looks, false);
            editor.draw(font, false, 0);
            try capture_image.saveScreen("material-texture.png");
            editor.selectPanel(.variation);
            try viewer.draw(model, editor.orbit, looks, false);
            editor.draw(font, false, 0);
            try capture_image.saveScreen("material-variation.png");
            editor.selectPanel(.color);
        }
        // Authors can legitimately choose grayscale or flatten all contrast.
        // Probe the shader with a known responsive dye after capturing their work.
        const probe = Looks{};
        try viewer.draw(model, editor.orbit, probe, false);
        const normal = try screenHash();
        if (model == .tree) {
            var varied = probe;
            varied.leaves.hue_low = 224;
            varied.leaves.hue_high = 224;
            try viewer.draw(model, editor.orbit, varied, false);
            if (normal == try screenHash()) return error.InactiveLeafVariation;
        }
        for (model.parts()) |part| {
            var changed = probe;
            wardrobe.material(&changed, part).red ^= 255;
            try viewer.draw(model, editor.orbit, changed, false);
            if (normal == try screenHash()) {
                std.log.err("Preview dye had no effect on {s}/{s}", .{ @tagName(model), @tagName(part) });
                return error.InactivePreviewPart;
            }
        }
    }
    try sheet.save("model-editor.png");
}

fn captureGenerators(viewer: *Viewer, font: rl.Font, looks: Looks) !void {
    const gen = @import("generation.zig");
    const Model = @import("wardrobe.zig").Model;
    const canopy = gen.Tree{ .branching = .whorled, .leaf_shape = .fan, .arrangement = .whorled, .crown = .spreading };
    const samples = [_]struct { model: Model, detail: bool = false, recipes: gen.Recipes }{
        .{ .model = .tree, .recipes = .{ .tree = canopy } },
        .{ .model = .tree, .detail = true, .recipes = .{ .tree = canopy } },
        .{ .model = .tree, .detail = true, .recipes = .{ .tree = .{ .leaf_shape = .lobed, .arrangement = .opposite } } },
        .{ .model = .tree, .detail = true, .recipes = .{ .tree = .{ .leaf_shape = .lance, .arrangement = .alternate, .crown = .weeping } } },
        .{ .model = .snag, .recipes = .{ .snag = .{ .crown = .splintered, .limbs = .reaching, .trunk = .leaning, .roots = .buttressed } } },
        .{ .model = .grass, .recipes = .{ .grass = .{ .tuft = .clumps, .blade = .broad, .bend = .arching, .arrangement = .swept } } },
    };
    var sheet = capture_image.Sheet.thumbnails(samples.len);
    defer sheet.deinit();
    var editor = menu.State{ .screen = .model, .looks = looks, .draft_looks = looks };
    for (samples, 0..) |sample, i| {
        editor.selectModel(sample.model);
        editor.selectGenerator();
        editor.shoot_detail = sample.detail;
        editor.orbit.pitch = if (sample.detail) 0.82 else 0.26;
        editor.draft_looks.generators = sample.recipes;
        rl.beginDrawing();
        defer rl.endDrawing();
        try viewer.draw(sample.model, editor.orbit, editor.draft_looks, sample.detail);
        editor.draw(font, false, 0);
        const frame = try capture_image.readScreen();
        defer rl.unloadImage(frame);
        sheet.addWhole(frame, i);
    }
    try sheet.save("model-generators.png");
}

fn screenHash() !u64 {
    const frame = try capture_image.readScreen();
    defer rl.unloadImage(frame);
    const pixels = try rl.loadImageColors(frame);
    defer rl.unloadImageColors(pixels);
    return std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(pixels));
}

fn checkCourtMaterials(renderer: *lighting.Renderer) !void {
    const wardrobe = @import("wardrobe.zig");
    const arena = @import("arena.zig");
    for (std.enums.values(wardrobe.Model)) |model| {
        var g = sim.Game{};
        g.pos = switch (model) {
            .tree => sim.v(arena.trees[0].x, 0, arena.trees[0].z + 2),
            .snag => sim.v(arena.snags[0].x, 0, arena.snags[0].z + 2),
            .ruins => sim.v(arena.ruins[0].x, 0, arena.ruins[0].z + 2),
            .brazier => sim.v(arena.braziers[0].x, 0, arena.braziers[0].z + 2),
            else => arena.hero_start,
        };
        g.foes[arena.firstSpawn(.slime).?].pos = sim.v(g.pos.x + 1.5, 0, g.pos.z - 1);
        g.foes[arena.firstSpawn(.pib).?].pos = sim.v(g.pos.x - 1.5, 0, g.pos.z - 1);
        if (model == .bloat) {
            const b = &g.foes[arena.firstSpawn(.bloat).?];
            b.pos = sim.v(g.pos.x + 2.2, 0, g.pos.z + 1);
            b.face = sim.v(0, 0, 1);
        }
        g.vision.reveal(g.pos);
        const parts = model.parts();
        var baseline: u64 = 0;
        for (0..parts.len + 1) |i| {
            var looks = wardrobe.Looks{};
            if (i > 0) wardrobe.material(&looks, parts[i - 1]).red = 0;
            rl.beginDrawing();
            defer rl.endDrawing();
            rl.clearBackground(.black);
            try renderer.draw(&g, cameraFor(&g), 0.25, &.{}, 0, looks);
            const hash = try screenHash();
            if (i == 0) {
                baseline = hash;
            } else if (baseline == hash) {
                std.log.err("Court dye had no effect on {s}/{s}", .{ @tagName(model), @tagName(parts[i - 1]) });
                return error.InactiveCourtPart;
            }
        }
    }
}

fn captureCourt(renderer: *lighting.Renderer, g: *const sim.Game, camera: rl.Camera3D, looks: Looks) !rl.Image {
    rl.beginDrawing();
    defer rl.endDrawing();
    rl.clearBackground(.black);
    try renderer.draw(g, camera, 0.25, &.{}, 0, looks);
    return capture_image.readScreen();
}

// Change only the leaf dye across a known horizontal fog boundary. Visible leaf
// pixels must stop at the projected floor edge, even high above the trunk.
fn checkCanopyFog(renderer: *lighting.Renderer) !void {
    const vision = @import("vision.zig");
    const arena = @import("arena.zig");
    const tree = arena.trees[0];
    var g = sim.Game{ .pos = sim.v(tree.x, 0, tree.z + 2) };
    const camera = cameraFor(&g);
    const edge_z = tree.z - 2;
    for (0..vision.side) |row| {
        const z = (@as(f32, @floatFromInt(row)) + 0.5) * vision.cell_size - vision.span / 2;
        const level: u8 = if (z < edge_z) 255 else 0;
        g.vision.fillRows(row, row + 1, rl.Color.init(level, level, 0, 0));
    }
    const edge = rl.getWorldToScreen(sim.v(tree.x, arena.floor_y, edge_z), camera).y;
    var frames: [2]rl.Image = undefined;
    var count: usize = 0;
    defer for (frames[0..count]) |frame| rl.unloadImage(frame);
    for (&frames, 0..) |*frame, i| {
        var looks = Looks{};
        looks.leaves.red = if (i == 0) 0 else 255;
        frame.* = try captureCourt(renderer, &g, camera, looks);
        count += 1;
    }
    var revealed: usize = 0;
    var y: i32 = 0;
    while (y < frames[0].height) : (y += 2) {
        var x: i32 = 0;
        while (x < frames[0].width) : (x += 2) {
            const before = rl.getImageColor(frames[0], x, y);
            const after = rl.getImageColor(frames[1], x, y);
            if (before.r == after.r) continue;
            // Bilinear filtering feathers one fog texel on either side.
            if (@as(f32, @floatFromInt(y)) > edge + 8) return error.CanopyOutsideFloorFog;
            revealed += 1;
        }
    }
    if (revealed < 50) return error.CanopyMissingInsideFloorFog;
}

// Hide the floor beneath a visible ruin. Its foreground leaf silhouette should
// exactly match the fully revealed scene, where only the depth buffer occludes leaves.
fn checkCanopyOverRuin(renderer: *lighting.Renderer) !void {
    const arena = @import("arena.zig");
    var g = sim.Game{};
    const camera = cameraFor(&g);
    const ruin = arena.ruins[1];
    const top = rl.getWorldToScreen(sim.v(ruin.x - ruin.w, ruin.top, ruin.z - ruin.d), camera);
    const bottom = rl.getWorldToScreen(sim.v(ruin.x + ruin.w, arena.floor_y, ruin.z + ruin.d), camera);
    const x0: i32 = @intFromFloat(@ceil(top.x) + 2);
    const y0: i32 = @intFromFloat(@ceil(top.y) + 2);
    const x1: i32 = @intFromFloat(@floor(bottom.x) - 2);
    const y1: i32 = @intFromFloat(@floor(bottom.y) - 2);
    var frames: [4]rl.Image = undefined;
    var count: usize = 0;
    defer for (frames[0..count]) |frame| rl.unloadImage(frame);
    for (&frames, 0..) |*frame, i| {
        const floor: u8 = if (i < 2) 255 else 0;
        g.vision.fillRows(0, @import("vision.zig").side, rl.Color.init(floor, floor, 255, 255));
        var looks = Looks{};
        looks.leaves.red = if (i % 2 == 0) 0 else 255;
        frame.* = try captureCourt(renderer, &g, camera, looks);
        count += 1;
    }
    var leaves: usize = 0;
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            const expected = rl.getImageColor(frames[0], x, y).r != rl.getImageColor(frames[1], x, y).r;
            const visible = rl.getImageColor(frames[2], x, y).r != rl.getImageColor(frames[3], x, y).r;
            if (expected != visible) return error.RuinClipsForegroundCanopy;
            leaves += @intFromBool(expected);
        }
    }
    if (leaves < 50) return error.MissingRuinCanopyOverlap;
}

fn veilCheckLuma(c: rl.Color) f32 {
    return 0.299 * @as(f32, @floatFromInt(c.r)) + 0.587 * @as(f32, @floatFromInt(c.g)) + 0.114 * @as(f32, @floatFromInt(c.b));
}

fn checkExploration(renderer: *lighting.Renderer) !void {
    var g = sim.Game{ .pos = sim.v(-1, 0, 2) };
    g.clearFoes();
    const camera = cameraFor(&g);
    const pixel = rl.getWorldToScreen(sim.v(0, @import("arena.zig").floor_y, 0), camera);
    var levels: [3]f32 = undefined;
    for ([_]f32{ 13, 2, 13 }, &levels) |z, *level| {
        g.pos.z = z;
        g.vision.reveal(g.pos);
        const frame = try captureCourt(renderer, &g, camera, .{});
        defer rl.unloadImage(frame);
        level.* = veilCheckLuma(rl.getImageColor(frame, @intFromFloat(pixel.x), @intFromFloat(pixel.y)));
    }
    if (levels[0] != 0 or levels[2] <= levels[0] or levels[1] <= levels[2]) return error.ExploredFloorExposure;
}

fn checkCoverVeil(renderer: *lighting.Renderer) !void {
    const arena = @import("arena.zig");
    var g = sim.Game{ .pos = sim.v(arena.pillar_x, 0, arena.gate_z - arena.pillar_depth / 2 - 0.5) };
    g.clearFoes();
    const camera = cameraFor(&g);
    const chest = rl.getWorldToScreen(g.focusPoint(), camera);
    const x: i32 = @intFromFloat(chest.x);
    const y: i32 = @intFromFloat(chest.y);
    g.vision.reveal(g.pos);
    const hidden = try captureCourt(renderer, &g, camera, .{});
    defer rl.unloadImage(hidden);
    g.pos.x += 1.5;
    g.vision.reveal(g.pos);
    const bare = try captureCourt(renderer, &g, camera, .{});
    defer rl.unloadImage(bare);
    const veiled = veilCheckLuma(rl.getImageColor(hidden, x, y));
    const open = veilCheckLuma(rl.getImageColor(bare, x, y));
    if (veiled > 0.7 * open) return error.CoverMissingFigureVeil;
}

// An isolated model render cannot detect a primitive-mode change after court geometry.
fn checkHeroBatch(renderer: *const lighting.Renderer, g: *const sim.Game) !void {
    const art = @import("art.zig");
    const target = try rl.loadRenderTexture(240, 240);
    defer rl.unloadRenderTexture(target);
    const actors = art.Actors.init(g);
    var camera = cameraFor(g);
    camera.fovy = 5;
    camera.target = sim.v(g.pos.x, 0.9, g.pos.z);
    camera.position = rl.math.vector3Add(camera.target, sim.v(0, 8, 7.2));
    const Pass = enum { court_only, flushed, batched };
    var hashes = std.EnumArray(Pass, u64).initUndefined();
    for (std.enums.values(Pass)) |pass| {
        rl.beginTextureMode(target);
        rl.clearBackground(.black);
        rl.beginMode3D(camera);
        rl.gl.rlDisableBackfaceCulling();
        art.world(&renderer.grove, g.pos, .view, .{ .id = rl.gl.rlGetShaderIdDefault(), .locs = rl.gl.rlGetShaderLocsDefault() });
        if (pass == .flushed) rl.gl.rlDrawRenderBatchActive();
        if (pass != .court_only) @import("hero.zig").draw(&actors.rig, renderer.paper.id, false);
        rl.endMode3D();
        rl.gl.rlEnableBackfaceCulling();
        rl.endTextureMode();
        const frame = try rl.loadImageFromTexture(target.texture);
        defer rl.unloadImage(frame);
        const pixels = try rl.loadImageColors(frame);
        defer rl.unloadImageColors(pixels);
        hashes.set(pass, std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(pixels)));
    }
    if (hashes.get(.court_only) == hashes.get(.flushed)) return error.HeroMissingFromCourt;
    if (hashes.get(.flushed) != hashes.get(.batched)) return error.CourtHeroBatchMismatch;
}

fn checkFrozenFrame(renderer: *lighting.Renderer, font: rl.Font, g: *const sim.Game) !void {
    var ui = menu.State{ .screen = .paused, .filter = retro.Settings.fromPreset(.pixel) };
    var hashes: [4]u64 = undefined;
    for ([_]bool{ false, true, false, true }, 0..) |reuse, i| {
        if (i == 1) ui.filter.set(.grain, 0.7);
        rl.beginDrawing();
        defer rl.endDrawing();
        if (!try draw(renderer, font, g, 0.25, false, &ui, if (i == 3) 2 else 1, if (reuse) .reuse else .freeze)) return error.FrozenSceneUnavailable;
        const frame = try capture_image.readScreen();
        defer rl.unloadImage(frame);
        const pixels = try rl.loadImageColors(frame);
        defer rl.unloadImageColors(pixels);
        hashes[i] = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(pixels));
    }
    if (hashes[1] != hashes[2]) return error.FrozenSceneMismatch;
    if (hashes[0] == hashes[1] or hashes[2] == hashes[3]) return error.FrozenFilmDidNotChange;
    ui.filter = .{};
    var direct_hash: u64 = 0;
    for ([_]SceneDraw{ .freeze, .reuse }) |mode| {
        rl.beginDrawing();
        defer rl.endDrawing();
        if (!try draw(renderer, font, g, 0.25, false, &ui, 0, mode)) return error.FrozenSceneUnavailable;
        const frame = try capture_image.readScreen();
        defer rl.unloadImage(frame);
        const pixels = try rl.loadImageColors(frame);
        defer rl.unloadImageColors(pixels);
        const hash = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(pixels));
        if (mode == .freeze) direct_hash = hash else if (hash != direct_hash) return error.FrozenDirectMismatch;
    }
}

fn checkSlashExposure(renderer: *lighting.Renderer, font: rl.Font) !void {
    for ([_]retro.Filter{ .original, .default }) |preset| {
        var g = sim.Game{};
        var ui = menu.State{ .screen = .playing, .filter = retro.Settings.fromPreset(preset) };
        var first: ?f32 = null;
        var frame_index: usize = 0;
        while (frame_index < 2 or g.action == .swing) : (frame_index += 1) {
            g.update(.{ .attack = frame_index == 1, .aim = sim.v(0, 0, -1) });
            rl.beginDrawing();
            defer rl.endDrawing();
            g.vision.reveal(g.pos);
            _ = try draw(renderer, font, &g, 0.18, false, &ui, g.time, .live);
            const image = try capture_image.readScreen();
            defer rl.unloadImage(image);
            var sum: u32 = 0;
            var samples: u32 = 0;
            var y: i32 = 8;
            while (y < image.height) : (y += 16) {
                var x: i32 = 8;
                while (x < image.width) : (x += 16) {
                    const pixel = rl.getImageColor(image, x, y);
                    sum += @as(u32, pixel.r) + 2 * @as(u32, pixel.g) + pixel.b;
                    samples += 1;
                }
            }
            const exposure = @as(f32, @floatFromInt(sum)) / @as(f32, @floatFromInt(4 * samples));
            if (@abs(exposure - (first orelse exposure)) > 5) return error.SlashChangedSceneExposure;
            if (first == null) first = exposure;
        }
    }
}

// Exercise successive shadow submissions without the per-frame readback of a capture.
fn checkMovingShadows(renderer: *lighting.Renderer, looks: Looks) !void {
    const filters = retro.Settings.fromPreset(.default);
    var g = sim.Game{ .pos = sim.v(-11, 0, 9.4) };
    for (0..360) |frame| {
        const t = @as(f32, @floatFromInt(frame)) / 60;
        const input = sim.Input{ .move = sim.v(@cos(t), 0, @sin(t)), .run = true, .roll = frame % 120 == 0 };
        g.update(input);
        g.update(.{ .move = input.move, .run = true });
        const phase = 0.2 + t * 0.1;
        g.vision.setPhase(phase, 1.0 / 60.0);
        g.vision.reveal(g.pos);
        rl.beginDrawing();
        defer rl.endDrawing();
        try renderer.draw(&g, cameraFor(&g), phase, &filters, t, looks);
    }
    const last = try capture_image.readScreen();
    defer rl.unloadImage(last);
}

noinline fn captureBloat(renderer: *lighting.Renderer, font: rl.Font, play: menu.State) !void {
    var scene = sim.Game{};
    for (&scene.foes) |*foe| foe.hp = 0;
    scene.foes[0] = .spawn(.bloat, sim.v(scene.pos.x, 0, scene.pos.z - 1.15));
    scene.foes[1] = .spawn(.bloat, sim.v(scene.pos.x + 3.25, 0, scene.pos.z - 1));
    try capture(renderer, font, &scene, 0.18, play, "caustic-bloat.png");
    scene.update(.{ .attack = true, .aim = sim.v(0, 0, -1) });
    for (0..110) |_| scene.update(.{});
    if (scene.foes[0].hp != 0 or scene.gas[0].remaining == 0) return error.MissingBloatBurst;
    try capture(renderer, font, &scene, 0.18, play, "caustic-gas.png");
    scene = sim.Game{};
    for (&scene.foes) |*foe| foe.hp = 0;
    scene.foes[0] = .spawn(.bloat, sim.v(-1.8, 0, scene.pos.z - 0.6));
    scene.foes[1] = .spawn(.bloat, sim.v(1.8, 0, scene.pos.z - 4.55));
    try capture(renderer, font, &scene, 0.75, play, "caustic-bloat-night.png");
}

fn captures(renderer: *lighting.Renderer, font: rl.Font, looks: Looks) !void {
    try capture_image.prepare();
    var g = sim.Game{};
    const play = menu.State{ .screen = .playing, .looks = looks };
    try captureBloat(renderer, font, play);
    try checkHeroBatch(renderer, &g);
    try checkCourtMaterials(renderer);
    try checkExploration(renderer);
    try checkCanopyFog(renderer);
    try checkCanopyOverRuin(renderer);
    try lighting.checkFoeLayers(renderer);
    try checkCoverVeil(renderer);
    var paused = g;
    paused.vision.reveal(paused.pos);
    try checkFrozenFrame(renderer, font, &paused);
    try checkLensEffects();
    try checkSlashExposure(renderer, font);
    try checkMovingShadows(renderer, looks);
    var scene = g;
    scene.stamina = 0;
    scene.update(.{ .attack = true });
    try capture(renderer, font, &scene, 0.18, play, "stamina-denied.png");
    scene = g;
    scene.update(.{ .toggle_lock = true });
    for (0..45) |_| scene.update(.{ .move = sim.v(-1, 0, 0) });
    try capture(renderer, font, &scene, 0.18, play, "lock-on.png");
    scene = g;
    scene.update(.{ .attack = true, .aim = sim.v(1, 0, 0) });
    while (scene.action == .swing and scene.actionProgress() < 0.43) scene.update(.{});
    try capture(renderer, font, &scene, 0.18, play, "slash.png");
    scene = g;
    scene.pos = sim.v(0, 0, 0);
    scene.foes[0].pos = sim.v(4.84, 0, 0);
    try capture(renderer, font, &scene, 0.75, play, "lantern-edge-night.png");
    var explored = sim.Game{ .pos = sim.v(1.4, 0, -4.6) };
    explored.vision.reveal(sim.v(0, 0, -10));
    try capture(renderer, font, &explored, 0.75, play, "fog-of-war.png");
    var lens = play;
    lens.filter = .{};
    lens.filter.set(.depth_blur, 0.8);
    lens.filter.set(.bloom, 0.75);
    lens.filter.set(.vignette, 0.45);
    try capture(renderer, font, &scene, 0.43, lens, "court-lens.png");
    scene = sim.Game{ .pos = sim.v(6.8, 0, 2.2) };
    for (0..18) |_| scene.update(.{ .move = sim.v(-0.55, 0, 0.75) });
    try capture(renderer, font, &scene, 0.18, play, "hero-in-game.png");
    scene = sim.Game{ .pos = sim.v(-11.0, 0, 9.4) };
    for (&scene.foes) |*foe| foe.hp = 0;
    try capture(renderer, font, &scene, 0.18, play, "grove.png");
    var edited = play;
    edited.looks.generators = .{
        .tree = .{ .branching = .opposite_pairs, .leaf_shape = .lobed, .arrangement = .opposite, .crown = .spreading },
        .grass = .{ .tuft = .clumps, .bend = .arching }, .snag = .{ .trunk = .leaning, .crown = .splintered },
    };
    try capture(renderer, font, &scene, 0.18, edited, "grove-edited.png");
    scene = sim.Game{};
    for (&scene.foes) |*foe| foe.hp = 0;
    const attacker = &scene.foes[0];
    attacker.* = .spawn(.pib, sim.v(1.2, 0, 2.5));
    attacker.state = .windup;
    attacker.timer = 0.22;
    attacker.face = sim.dirXZ(attacker.pos, scene.pos);
    const walker = &scene.foes[1];
    walker.* = .spawn(.pib, sim.v(-1.6, 0, 2.6));
    walker.stride = 0.9;
    walker.face = sim.v(0.6, 0, 0.8);
    try capture(renderer, font, &scene, 0.18, play, "pib.png");
    var ooze = sim.Game{};
    for (&ooze.foes) |*foe| foe.hp = 0;
    ooze.foes[0] = .spawn(.slime, sim.v(1.2, 0, 2.3));
    ooze.foes[0].face = sim.dirXZ(ooze.foes[0].pos, ooze.pos);
    ooze.foes[0].state = .windup;
    ooze.foes[0].timer = 0.25;
    ooze.foes[1] = .spawn(.slime_half, sim.v(-1.5, 0, 2.6));
    ooze.foes[1].state = .chase;
    ooze.foes[1].stride = 1.4;
    ooze.foes[1].face = sim.v(0.6, 0, 0.8);
    ooze.foes[2] = .spawn(.slime_quarter, sim.v(-0.4, 0, 1.7));
    ooze.poison = 2;
    ooze.poison_rate = 1;
    for (0..6) |_| ooze.fx.burst(.spore, ooze.foes[0].pos, sim.zero, 1, 0.2);
    ooze.fx.burst(.goo, ooze.foes[2].pos, sim.v(1, 0, 0), 6, 0.6);
    try capture(renderer, font, &ooze, 0.18, play, "slime.png");
    const wall = @import("arena.zig").ruins[0];
    scene = sim.Game{ .pos = sim.v(wall.x - wall.w + 0.3, 0, wall.z - wall.d - 0.45) };
    for (&scene.foes) |*foe| foe.hp = 0;
    try capture(renderer, font, &scene, 0.18, play, "hidden-hero.png");
    const broken_arch = @import("arena.zig").ruins[3];
    scene.pos = sim.v(broken_arch.x, 0, broken_arch.z + 2.5);
    try capture(renderer, font, &scene, 0.25, play, "broken-arch.png");
    const trunk = @import("arena.zig").trees[0];
    scene.pos = sim.v(trunk.x, 0, trunk.z + 2.5);
    try capture(renderer, font, &scene, 0.25, play, "trunk-blocker.png");
    try capture(renderer, font, &g, 0.18, .{ .looks = looks }, "menu.png");
    inline for (comptime std.enums.values(retro.Filter)) |preset| {
        const suffix = switch (preset) {
            .original => "day",
            .game_boy => "game-boy",
            else => @tagName(preset),
        };
        try capture(renderer, font, &g, 0.18, .{ .looks = looks, .screen = .playing, .filter = retro.Settings.fromPreset(preset) }, "court-" ++ suffix ++ ".png");
    }
    try capture(renderer, font, &g, 0.77, .{ .looks = looks, .screen = .paused, .selected = .filter, .filter = retro.Settings.fromPreset(.crt) }, "pause.png");
    try capture(renderer, font, &g, 0.18, .{ .looks = looks, .screen = .filters, .filter = retro.Settings.fromPreset(.default) }, "filters.png");
    try capture(renderer, font, &g, 0.77, .{ .looks = looks, .screen = .controls, .return_to = .paused }, "controls.png");
    try capture(renderer, font, &g, 0.77, play, "court-night.png");
    g.pos = sim.v(-0.5, 0, 0.9);
    g.foes[0].pos = sim.v(0.5, 0, 0);
    const aim = sim.dirXZ(g.pos, g.foes[0].pos);
    g.update(.{ .heavy = true, .aim = aim });
    for (0..120) |_| {
        g.update(.{ .aim = aim });
        if (g.foes[0].hp < g.foes[0].max_hp) break;
    }
    if (g.foes[0].hp == g.foes[0].max_hp) return error.HeavyCaptureMissed;
    for (0..5) |_| g.update(.{});
    try capture(renderer, font, &g, 0.43, play, "heavy-impact.png");

    g = .{};
    g.pos = sim.v(-0.5, 0, 0.9);
    g.foes[0].pos = sim.v(0.5, 0, 0);
    for (0..150) |_| {
        const incoming = g.foes[0].state == .windup and g.foes[0].timer < 0.08;
        g.update(.{ .aim = sim.dirXZ(g.pos, g.foes[0].pos), .guard = incoming });
        if (g.feedback == .parry) break;
    }
    if (g.feedback != .parry) return error.ParryCaptureMissed;
    for (0..9) |_| g.update(.{ .guard = true });
    try capture(renderer, font, &g, 0.69, play, "parry.png");
}

fn checkLensEffects() !void {
    var screen = retro.Screen{};
    defer screen.deinit();
    var settings = retro.Settings{};
    settings.set(.depth_blur, 1);
    try screen.prepare(&settings);
    const camera = rl.Camera3D{ .position = sim.v(0, 0, 10), .target = sim.zero, .up = sim.v(0, 1, 0), .fovy = 4, .projection = .orthographic };
    screen.setFocus(camera, sim.zero);
    screen.begin(rl.Color.init(48, 48, 48, 255));
    rl.beginMode3D(camera);
    const near = sim.v(-1, 0, 0);
    const far = sim.v(2.2, 0, -8);
    const far_center = sim.v(0, 0, -8);
    for ([_]sim.V{ near, far, far_center }) |p| rl.drawCube(p, 0.04, 0.55, 0.02, .white);
    rl.endMode3D();
    rl.endTextureMode();
    const left: i32 = @intFromFloat(rl.getWorldToScreen(near, camera).x);
    const right: i32 = @intFromFloat(rl.getWorldToScreen(far, camera).x);
    const y = @divTrunc(rl.getScreenHeight(), 2);
    var reference: [4]u8 = undefined;
    for ([_]?retro.Effect{ null, .depth_blur, .bloom, .vignette }) |effect| {
        settings = .{};
        if (effect) |e| settings.set(e, 1);
        rl.beginDrawing();
        defer rl.endDrawing();
        rl.clearBackground(.black);
        screen.present(&settings, 0);
        const frame = try capture_image.readScreen();
        defer rl.unloadImage(frame);
        const pixels = [4]u8{ rl.getImageColor(frame, left, y).r, rl.getImageColor(frame, right, y).r,
            rl.getImageColor(frame, right + 6, y).r, rl.getImageColor(frame, 5, 5).r };
        if (effect) |e| switch (e) {
            .depth_blur => {
                if (pixels[0] != reference[0] or pixels[1] +| 10 >= reference[1] or pixels[2] <= reference[2]) return error.DepthBlurCaptureFailed;
                const center = rl.getImageColor(frame, @divTrunc(rl.getScreenWidth(), 2), y).r;
                if (center <= pixels[1] +| 10) return error.CenterFocusCaptureFailed;
            },
            .bloom => if (pixels[2] <= reference[2] +| 5 or pixels[3] != reference[3]) return error.BloomCaptureFailed,
            .vignette => if (pixels[3] >= reference[3] or pixels[0] != reference[0]) return error.VignetteCaptureFailed,
            else => unreachable,
        } else reference = pixels;
    }
}

test "frozen menu frames reuse the court across film edits and invalidate on scene changes" {
    const size = rl.Vector2.init(1280, 720);
    const framebuffer = [2]i32{ 1280, 720 };
    var ui = menu.State{ .screen = .paused };
    const initial = FrozenFrame.forMenu(&ui, size, framebuffer, false).?;
    ui.filter.set(.grain, 0.7);
    try std.testing.expectEqual(initial, FrozenFrame.forMenu(&ui, size, framebuffer, false).?);
    try std.testing.expect(!std.meta.eql(initial, FrozenFrame.forMenu(&ui, rl.Vector2.init(1440, 720), framebuffer, false).?));
    ui.filter.set(.pixelate, 0.8);
    try std.testing.expect(!std.meta.eql(initial, FrozenFrame.forMenu(&ui, size, framebuffer, false).?));
    ui.filter = retro.Settings.fromPreset(.default);
    ui.looks.cape.green -= 1;
    try std.testing.expect(!std.meta.eql(initial, FrozenFrame.forMenu(&ui, size, framebuffer, false).?));
    ui.looks = .{};
    ui.screen = .controls;
    try std.testing.expectEqual(initial, FrozenFrame.forMenu(&ui, size, framebuffer, false).?);
    ui.screen = .playing;
    try std.testing.expect(FrozenFrame.forMenu(&ui, size, framebuffer, false) == null);
    ui.screen = .paused;
    ui.filter = .{};
    const direct = FrozenFrame.forMenu(&ui, size, framebuffer, false).?;
    try std.testing.expect(!std.meta.eql(direct, FrozenFrame.forMenu(&ui, size, .{ 2560, 1440 }, false).?));
    ui.dial_held += 0.1;
    try std.testing.expectEqual(direct, FrozenFrame.forMenu(&ui, size, framebuffer, false).?);
    try std.testing.expect(!std.meta.eql(direct, FrozenFrame.forMenu(&ui, size, framebuffer, true).?));
    ui.selected = .filter;
    try std.testing.expect(!std.meta.eql(direct, FrozenFrame.forMenu(&ui, size, framebuffer, false).?));
    ui.selected = .start;
    ui.filter.set(.grain, 0.5);
    try std.testing.expect(!std.meta.eql(direct, FrozenFrame.forMenu(&ui, size, framebuffer, false).?));
}

test "a sub-tick attack preserves its direction and is spent once" {
    var d = Driver{};
    var g = sim.Game{};
    d.advance(&g, sim.tick * 0.4, .{ .attack = true, .aim = sim.v(1, 0, 0) });
    try std.testing.expectEqual(.idle, g.action);
    d.advance(&g, sim.tick * 0.7, .{});
    try std.testing.expectEqual(.swing, g.action);
    try std.testing.expect(g.face.x > 0.99 and !d.pending.attack);
}
test {
    _ = @import("game.zig");
    _ = @import("controls.zig");
    _ = @import("lighting.zig");
    _ = @import("menu.zig");
    _ = @import("retro.zig");
}

test "a later guard press leaves a buffered strike aimed at its target" {
    var d = Driver{};
    var g = sim.Game{};
    d.advance(&g, sim.tick * 0.3, .{ .attack = true, .aim = sim.v(1, 0, 0) });
    d.advance(&g, sim.tick * 0.8, .{ .guard_pressed = true, .aim = sim.v(0, 0, -1) });
    try std.testing.expectEqual(.swing, g.action);
    try std.testing.expect(g.face.x > 0.99);
}

test "an unaffordable strike stays queued toward its target while guarding elsewhere" {
    var d = Driver{};
    var g = sim.Game{ .stamina = 0 };
    d.advance(&g, sim.tick * 0.3, .{ .attack = true, .aim = sim.v(1, 0, 0) });
    d.advance(&g, sim.tick * 0.8, .{ .guard_pressed = true, .aim = sim.v(0, 0, -1) });
    try std.testing.expectEqual(.idle, g.action);
    try std.testing.expectEqual(.swing, g.queued);
    try std.testing.expect(g.queue_direction.x > 0.99 and g.guard and g.face.z < -0.99);
}

test "latest combat sample wins and simultaneous attacks keep simulation priority" {
    var d = Driver{};
    var g = sim.Game{};
    d.advance(&g, sim.tick * 0.3, .{ .roll = true, .move = sim.v(1, 0, 0) });
    d.advance(&g, sim.tick * 0.8, .{ .heavy = true, .attack = true, .aim = sim.v(0, 0, -1) });
    try std.testing.expectEqual(.heavy, g.action);
    try std.testing.expect(g.face.z < -0.99);
}

test "a stationary roll uses the target acquired in the same tick" {
    var d = Driver{};
    var g = sim.Game{ .pos = sim.zero };
    g.foes[0].pos = sim.v(2, 0, 0);
    d.advance(&g, sim.tick, .{ .toggle_lock = true, .roll = true });
    try std.testing.expect(g.target == 0 and g.action == .roll and g.roll_heading.x > 0.99);
}

test "a sub-tick sideways dodge keeps its direction under lock" {
    var d = Driver{};
    var g = sim.Game{ .target = 0 };
    d.advance(&g, sim.tick * 0.4, .{ .roll = true, .move = sim.v(1, 0, 0) });
    d.advance(&g, sim.tick * 0.7, .{});
    try std.testing.expectEqual(.roll, g.action);
    try std.testing.expect(g.face.x > 0.99);
}
