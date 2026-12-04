const std = @import("std");
const rl = @import("raylib");
const sim = @import("game.zig");
const controls = @import("controls.zig");
const hud = @import("hud.zig");
const lighting = @import("lighting.zig");
const menu = @import("menu.zig");
const retro = @import("retro.zig");
const Viewer = @import("hero_view.zig").Viewer;
const vision = @import("vision.zig");
const capture_image = @import("capture.zig");
const world = @import("world.zig");
const arena = @import("arena.zig");
const editor = @import("editor.zig");
const editor_view = @import("editor_view.zig");
const editor_panel = @import("editor_panel.zig");
const editor_look = @import("editor_look.zig");
const editor_ui = @import("editor_ui.zig");

const wardrobe = @import("wardrobe.zig");
const Looks = wardrobe.Looks;

const render_target = @import("render_target.zig");

const cycle_seconds = 10 * 60;
const frames_per_second = 60;
const frame_dt: f32 = 1.0 / @as(f32, frames_per_second);
const max_frame_dt: f32 = 0.1;
const shot_morning: f32 = 0.18;
const shot_night: f32 = 0.77;
const shot_afternoon: f32 = 0.43;
const shot_evening: f32 = 0.69;
const shot_dusk: f32 = 0.49;
const grove_spot = sim.v(-11, 0, 9);
const terrain_spot = sim.v(-4, 0, 1);
const grove_view = sim.v(grove_spot.x, 0, grove_spot.z + 0.4);

// Bench and capture spots are hand-placed on the loaded fixture's open floor.
fn fixtureSpot(at: sim.V, area: *arena.Arena) !sim.V {
    const open = area.playtestStart(at) orelse return error.FixtureSpotBlocked;
    if (!std.meta.eql(open, at)) return error.FixtureSpotBlocked;
    return at;
}

fn passTime(phase: f32, dt: f32, advance: bool) f32 {
    const start = if (advance) @mod(phase + vision.six_hours, 1) else phase;
    return @mod(start + dt / cycle_seconds, 1);
}

test "the play clock advances by elapsed time and wraps a six-hour jump" {
    const elapsed = cycle_seconds / 8;
    const late = passTime(vision.midnight, elapsed, false);
    try std.testing.expectEqual(@as(f32, 0.875), late);
    try std.testing.expectEqual(vision.noon, passTime(late, elapsed, true));
}

fn cameraFor(g: *const sim.Game) rl.Camera3D {
    return heroCamera(g, render_target.windowAspect());
}

fn heroCamera(g: *const sim.Game, aspect: f32) rl.Camera3D {
    return sim.playCamera(g.focusPoint(), sim.playViewHeight(aspect) + 0.12 * g.shake);
}

test "the editor opens on the play camera" {
    const area = try arena.testArena();
    defer area.destroy();
    var g = sim.Game.with(.{}, area);
    g.pos = sim.v(4, 0, -3);
    const play = heroCamera(&g, 16.0 / 9.0);
    const edit = (editor.Orbit{ .target = play.target }).camera();
    try std.testing.expectEqual(play.projection, edit.projection);
    try std.testing.expectApproxEqAbs(play.fovy, edit.fovy, 0.0001);
    inline for (.{ "x", "y", "z" }) |axis| try std.testing.expectApproxEqAbs(@field(play.position, axis), @field(edit.position, axis), 0.0001);
}

test "the noon sight pool fades out near the edges of a wide screen" {
    const aspect = 16.0 / 9.0;
    const half_width = sim.playViewHeight(aspect) * aspect / 2;
    const half_light = vision.sightReach(vision.noon) * (1 - vision.falloff_fraction / 2);
    try std.testing.expect(half_light > 0.8 * half_width and half_light < half_width);
}

test "the camera centers the hero at the rim, under lock-on and during impacts" {
    const area = try arena.testArena();
    defer area.destroy();
    var g = sim.Game.with(.{ .target = 0, .shake = 1 }, area);
    for ([_]sim.V{ sim.v(-26,0,1), sim.v(0,0,0), sim.v(20,0,15) }) |pos| {
        g.pos = pos;
        const camera = heroCamera(&g, 16.0/9.0);
        try std.testing.expectEqual(sim.v(pos.x, pos.y + sim.focus_y, pos.z), camera.target);
    }
}

const Driver = struct {
    lag: f32 = 0,
    pending: sim.Input = .{},

    fn run(d: *Driver, g: *sim.Game, phase: *f32, elapsed: f32, input: sim.Input, advance_clock: bool, area: *arena.Arena) void {
        phase.* = passTime(phase.*, elapsed, advance_clock);
        g.vision.setPhase(phase.*, elapsed);
        d.advance(g, elapsed, input, area);
    }

    fn advance(d: *Driver, g: *sim.Game, elapsed: f32, input: sim.Input, area: *arena.Arena) void {
        d.lag += @min(elapsed, max_frame_dt);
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
            d.pending.parry = input.parry;
            d.pending.roll = input.roll;
            d.pending.combat_press = .{
                .direction = sim.directionOrFacing(input.combatDirection(), g.face),
                .moving_roll = input.movingRoll(),
            };
        }
        d.pending.guard = input.guard;
        d.pending.guard_pressed = d.pending.guard_pressed or input.guard_pressed;
        d.pending.interact = d.pending.interact or input.interact;
        d.pending.heal = d.pending.heal or input.heal;
        while (d.lag >= sim.tick) {
            var step = d.pending;
            step.guard = step.guard or step.guard_pressed;
            g.update(step, area);
            d.pending = .{ .move = input.move, .aim = input.aim, .guard = input.guard, .run = input.run };
            d.lag -= sim.tick;
            if (d.lag >= sim.tick) g.vision.track(g.pos, area);
        }
        g.vision.reveal(g.pos, area);
    }
};

// Filtered menus retain the scene beneath the live film and overlay.
// Direct rendering retains the final multisampled menu, including its input hints.
const FrozenFrame = struct {
    window: rl.Vector2,
    looks: Looks,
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
    const Mode = enum { play, shot, bench, ground_examples };
    var run: Mode = .play;
    var map_path: ?[]const u8 = null;
    while (args.next()) |a| {
        const mode: ?Mode = inline for (comptime std.enums.values(Mode)[1..]) |m| {
            const flag = comptime blk: {
                var name = @tagName(m)[0..].*;
                std.mem.replaceScalar(u8, &name, '_', '-');
                break :blk "--" ++ name;
            };
            if (std.mem.eql(u8, a, flag)) break m;
        } else null;
        if (mode) |m| {
            if (run != .play) return error.RepeatedArgument;
            run = m;
        } else if (std.mem.eql(u8, a, "--map")) {
            if (map_path != null) return error.RepeatedArgument;
            const path = args.next() orelse return error.MissingMapPath;
            if (path.len == 0 or std.mem.startsWith(u8, path, "--")) return error.MissingMapPath;
            map_path = path;
        } else return error.UnknownArgument;
    }
    const hidden = run != .play;
    if (hidden and map_path != null) return error.MapRequiresPlayMode;
    var store = try wardrobe.Store.init();
    defer store.deinit();
    var map = if (map_path) |path|
        try world.readFile(std.fs.cwd(), path)
    else if (hidden)
        try world.loadBundled(world.fixture_map)
    else if (world.startingName()) |name|
        try (world.Store{ .root = store.root }).load(name)
    else
        world.World{};
    defer map.deinit();
    const area = try arena.Arena.create();
    defer area.destroy();
    try area.load(&map);
    rl.setConfigFlags(.{ .window_hidden = hidden, .window_unfocused = hidden, .window_resizable = !hidden, .vsync_hint = !hidden, .msaa_4x_hint = true });
    rl.initWindow(1280, 720, world.app_name);
    if (!rl.isWindowReady()) return error.WindowInit;
    defer rl.closeWindow();
    try hud.init();
    defer hud.deinit();
    const looks = try store.load();
    area.applyTrunks(looks.generators);
    var renderer = try lighting.Renderer.init(looks.generators, &map, area);
    defer renderer.deinit();
    const font = try @import("hud_art.zig").loadFont(@embedFile("assets/Balthazar-Regular.ttf"));
    defer rl.unloadFont(font);
    var viewer = Viewer{};
    defer viewer.deinit();
    switch (run) {
        .play => {},
        .bench => return bench(&renderer, &viewer, font, looks, area),
        .ground_examples => return captureGroundExamples(&renderer, &viewer, font, looks, area),
        .shot => {
            try capture_image.prepare();
            try captureSoulGrove(&renderer, font, looks, area);
            try captureChests(&renderer, &viewer, font, looks, area);
            try captureTreePreview(&renderer, looks, area);
            try captureBrazier(&renderer, looks, area);
            try captureTorches(&renderer, looks, area);
            try captureGolem(&renderer, looks, area);
            try captureBirds(&renderer, font, looks, area);
            if (true) return;
            try captureTerrain(&renderer, font, looks, area);
            try captures(&renderer, font, looks, area);
            try captureEditors(&viewer, font, looks);
            try captureGenerators(&viewer, font, looks);
            try captureMapEditor(&renderer, &viewer, font, looks, area);
            try viewer.captureSheet(font, looks);
            return viewer.captureMotion(font, looks);
        },
    }
    rl.setExitKey(.null);
    rl.setWindowMinSize(@intFromFloat(menu.min_window.x), @intFromFloat(menu.min_window.y));
    rl.setTargetFPS(frames_per_second);

    var phase: f32 = vision.noon;
    var g = freshGame(phase, area);
    var driver = Driver{};
    var pad = controls.Controls{};
    defer pad.stop();
    var ui = menu.State{ .looks = looks };
    var frozen: ?FrozenFrame = null;
    var session = EditorSession{ .editor = editor.Editor.init(store.root) };
    defer session.deinit();
    const map_name: []const u8 = if (map_path) |path| (world.Store{ .root = store.root }).nameOf(path) orelse "" else world.startingName() orelse "";
    while (!rl.windowShouldClose()) {
        const toggle_fullscreen = rl.isWindowFocused() and rl.isKeyPressed(.enter) and (rl.isKeyDown(.left_alt) or rl.isKeyDown(.right_alt));
        if (toggle_fullscreen) rl.toggleBorderlessWindowed();
        const dt = std.math.clamp(rl.getFrameTime(), 0, max_frame_dt);
        const playtesting = ui.screen == .map and session.playtest != null;
        const pad_game = if (playtesting) &session.playtest.? else &g;
        var frame = pad.read(dt, pad_game, cameraFor(pad_game), &ui.filter, (ui.screen == .playing or playtesting) and rl.isWindowFocused(), ui.screen == .map and !playtesting);
        const size = render_target.windowPixels();
        if (toggle_fullscreen) frame.menu.confirm = false;
        if (ui.screen == .map and !toggle_fullscreen and rl.isWindowFocused() and try session.update(&renderer, &store, &ui.looks, &viewer, size, dt, phase, frame, &ui.filter, &map, area)) {
            ui.screen = ui.map_from;
            // The Esc or click that left the editor must not also drive the menu it returns to.
            frame.menu = .{};
            g = freshGame(phase, area);
        }
        if (ui.screen == .map) {
            if (rl.isWindowFocused() and session.playtest != null) {
                const game = &session.playtest.?;
                pad.rumble(game.motor_low, game.motor_high);
            } else {
                session.driver = .{};
                pad.stop();
            }
        } else if (rl.isWindowFocused()) {
            const previous = ui.screen;
            if (ui.update(frame.menu, pad.using_pad, rl.getMousePosition(), size, dt)) break;
            if (ui.screen == .map) {
                try session.enter(&map, map_name, &renderer, ui.looks, area);
                try session.view.frame(&session.editor, &renderer, session.draft, 0, area);
            }
            if (ui.screen == .playing and previous == .playing) {
                if (frame.restart and g.state == .dead) {
                    g = freshGame(phase, area);
                    driver = .{};
                    pad.stop();
                }
                driver.run(&g, &phase, dt, frame.input, frame.advance, area);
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
        if (ui.screen == .map) {
            try session.draw(&renderer, &viewer, font, &ui.filter, pad.using_pad, area);
            frozen = null;
            continue;
        }
        const next = FrozenFrame.forMenu(&ui, size, .{ rl.getRenderWidth(), rl.getRenderHeight() }, pad.using_pad);
        const mode: SceneDraw = if (next == null) .live else if (std.meta.eql(next, frozen)) .reuse else .freeze;
        const retained = try draw(&renderer, font, &g, phase, pad.using_pad, &ui, @floatCast(rl.getTime()), mode, area);
        frozen = if (retained) next else null;
    }
}

const SceneDraw = enum { live, freeze, reuse };

test "saving only looks preserves the on-disk map, and discard restores the last map and name" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath(wardrobe.asset_dir);
    var store = wardrobe.Store{ .root = tmp.dir };
    var session = EditorSession{ .editor = editor.Editor.init(tmp.dir) };
    defer session.deinit();
    var saved = Looks{};
    session.editor.newMap("test_saved", 28, 30);
    try std.testing.expect(try session.save(&store, &saved, .{}));
    var external = world.World{ .floor_w = 48 };
    defer external.deinit();
    try session.editor.store.save(&external, "test_saved");
    session.draft.cape.green ^= 1;
    try std.testing.expect(try session.save(&store, &saved, .{}));
    try std.testing.expectEqual(session.draft, try store.load());
    var disk = try session.editor.store.load("test_saved");
    defer disk.deinit();
    try std.testing.expectEqual(external.floor_w, disk.floor_w);
    session.editor.newMap("test_unsaved", 40, 40);
    try session.discard(saved);
    try std.testing.expectEqualStrings("test_saved", session.editor.name.constSlice());
    try std.testing.expectEqual(@as(f32, 28), session.editor.map.floor_w);
}

fn freshGame(phase: f32, area: *arena.Arena) sim.Game {
    return primed(sim.Game.fresh(area), phase, area);
}

test "F5 refuses water, starts on edited ground, and Esc restores the editor and its undo" {
    const area = try arena.testArena();
    defer area.destroy();
    var session = EditorSession{ .editor = editor.Editor.init(null) };
    defer session.deinit();
    const e = &session.editor;
    e.reset(try world.loadBundled(world.terrain_fixture), world.terrain_fixture);
    var renderer: lighting.Renderer = undefined;
    renderer.grove = try @import("grove.zig").Mesh.generate(&e.map, session.draft.generators, &.{});
    defer renderer.grove.deinit();
    try session.view.adopt(e, &renderer, area);
    const id = e.map.placements.items[0].id;
    e.select(id, false);
    try e.beginStroke();
    e.paint(-11, -11, false);
    try e.endStroke();
    try session.view.frame(e, &renderer, session.draft, 0, area);
    const version = area.version();
    e.orbit.target = sim.v(0, 0, -7);
    try session.startPlaytest(&renderer, editor_view.day_phase, area);
    try std.testing.expect(session.playtest == null and renderer.scene != null);
    try std.testing.expectEqual(version, area.version());

    e.orbit.target = sim.v(-11, 0, -11);
    try session.startPlaytest(&renderer, editor_view.day_phase, area);
    try std.testing.expect(renderer.scene == null);
    try std.testing.expectEqual(sim.v(-11, arena.terrain.step, -11), session.playtest.?.pos);
    const play_version = area.version();
    try session.endPlaytest(&renderer, 0, area);
    try std.testing.expect(area.version() > play_version);
    try std.testing.expect(session.playtest == null and renderer.scene.?.props.ground == &e.ground);
    try std.testing.expect(e.selected(id));
    try std.testing.expectEqual(arena.terrain.step, area.rise(-11, -11));
    _ = try e.undo();
    try std.testing.expectEqual(@as(f32, 0), e.groundNow().rise(-11, -11));
}

test "F5 flushes a pending bake and Esc preserves the selected edit" {
    const area = try arena.Arena.create();
    defer area.destroy();
    var session = EditorSession{ .editor = editor.Editor.init(null) };
    defer session.deinit();
    const e = &session.editor;
    var renderer: lighting.Renderer = undefined;
    renderer.grove = try @import("grove.zig").Mesh.generate(&e.map, .{}, &.{});
    defer renderer.grove.deinit();
    try session.view.adopt(e, &renderer, area);
    const id = try e.place(.{ .kind = .brazier, .x = 5, .z = 3 });
    e.select(id, false);
    try session.view.frame(e, &renderer, session.draft, editor_view.bake_delay, area);
    try std.testing.expect(session.view.bake != null);
    e.orbit.target = sim.zero;
    try session.startPlaytest(&renderer, editor_view.day_phase, area);
    try std.testing.expect(session.playtest != null and session.view.bake == null);
    try std.testing.expectEqual(@as(usize, 1), session.view.bakes);
    try session.endPlaytest(&renderer, 0, area);
    try std.testing.expect(e.selected(id));
    _ = try e.undo();
    try std.testing.expect(e.map.get(id) == null);
}

test "open and new protect pending map edits while keeping look edits in the draft" {
    const area = try arena.testArena();
    defer area.destroy();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = wardrobe.Store{ .root = tmp.dir };
    var saved = Looks{};
    var session = EditorSession{ .editor = editor.Editor.init(tmp.dir) };
    defer session.deinit();
    const c = EditorSession.Context{ .store = &store, .saved = &saved, .phase = 0, .renderer = undefined, .play_map = undefined, .viewer = undefined };
    session.draft.cape.green ^= 1;
    _ = try session.handle(.{ .transition = .open }, c, area);
    try std.testing.expect(session.panel.prompt.? == .open);
    session.panel.deinit();

    try session.editor.beginGesture();
    session.editor.setFloor(30, 32);
    _ = try session.handle(.{ .transition = .new }, c, area);
    try std.testing.expectEqual(editor_panel.Destination.new, session.panel.prompt.?.unsaved);
    session.panel.deinit();
    _ = try session.handle(.{ .discard = .new }, c, area);
    session.panel.deinit();
    try std.testing.expect(session.editor.dirty and session.editor.map.floor_w == 30);
    _ = try session.handle(.{ .save = .{ .then = .open } }, c, area);
    const save_as = session.panel.prompt.?.new.save_as.?;
    try std.testing.expect(save_as.then == .open);
    session.panel.deinit();
    session.editor.rename("forbidden_in_tests");
    _ = try session.handle(.{ .save = save_as }, c, area);
    try std.testing.expect(session.editor.dirty and session.panel.prompt == null);
    session.editor.rename("test_before_open");
    _ = try session.handle(.{ .save = save_as }, c, area);
    try std.testing.expect(!session.editor.dirty and session.panel.prompt.? == .open);
    try std.testing.expect(!std.meta.eql(saved, session.draft));
    var written = try session.editor.store.load("test_before_open");
    defer written.deinit();
    try std.testing.expectEqual(@as(f32, 30), written.floor_w);
}

fn primed(game: sim.Game, phase: f32, area: *arena.Arena) sim.Game {
    var g = game;
    g.vision.setPhase(phase, null);
    g.vision.reveal(g.pos, area);
    return g;
}

const EditorSession = struct {
    editor: editor.Editor,
    tool: editor.Tool = .{},
    panel: editor_panel.Panel = .{},
    view: editor_view.View = .{},
    look: editor_look.Look = .{},
    // Look edits apply to this draft; the caller's saved looks are what looks.json holds.
    draft: Looks = .{},
    look_idle: f32 = 0,
    started: bool = false,
    saved_map: world.World = .{},
    saved_name: world.Name = .{},
    playtest: ?sim.Game = null,
    playtest_phase: f32 = 0,
    driver: Driver = .{},

    fn deinit(s: *EditorSession) void {
        s.saved_map.deinit();
        s.editor.deinit();
        s.tool.deinit();
        s.panel.deinit();
        s.view.deinit();
    }

    fn enter(s: *EditorSession, map: *const world.World, name: []const u8, renderer: *lighting.Renderer, saved: Looks, area: *arena.Arena) !void {
        if (!s.started) {
            s.editor.reset(try map.clone(), name);
            try s.rememberMap();
            s.draft = saved;
            s.started = true;
        }
        try s.view.adopt(&s.editor, renderer, area);
    }

    fn unsaved(s: *const EditorSession, saved: Looks) bool {
        return s.editor.dirty or !std.meta.eql(s.draft, saved);
    }

    // Back to play on the map as last saved; unsaved edits were saved or discarded by the prompt.
    // False when the edited map can't be played, which leaves the editor open with the reason.
    fn leave(s: *EditorSession, play_map: *world.World, renderer: *lighting.Renderer, area: *arena.Arena) !bool {
        if (!s.flushEditor(renderer, area)) return false;
        std.debug.assert(!s.editor.dirty);
        var next = try s.editor.map.clone();
        defer next.deinit();
        area.load(&next) catch |err| {
            s.editor.say("Can't play this map: {s}", .{@errorName(err)});
            return false;
        };
        s.handToPlay(renderer, area);
        // A terrain edit that changed nothing baked did not need a grove bake.
        renderer.adoptTerrain(&next);
        std.mem.swap(world.World, play_map, &next);
        return true;
    }

    fn flushEditor(s: *EditorSession, renderer: *lighting.Renderer, area: *arena.Arena) bool {
        s.view.flush(&s.editor, renderer, s.draft.generators, area) catch |err| {
            s.editor.say("Can't finish the map: {s}", .{@errorName(err)});
            return false;
        };
        return true;
    }

    fn handToPlay(s: *EditorSession, renderer: *lighting.Renderer, area: *arena.Arena) void {
        renderer.dropCachedShadows();
        area.applyTrunks(s.draft.generators);
        renderer.scene = null;
        s.look.setIsolated(false);
    }

    fn rememberMap(s: *EditorSession) !void {
        const next = try s.editor.map.clone();
        s.saved_map.deinit();
        s.saved_map = next;
        s.saved_name = s.editor.name;
    }

    fn discard(s: *EditorSession, saved: Looks) !void {
        s.editor.reset(try s.saved_map.clone(), s.saved_name.constSlice());
        s.draft = saved;
    }

    fn save(s: *EditorSession, store: *wardrobe.Store, saved: *Looks, request: editor_panel.Save) !bool {
        try s.editor.bankLooks();
        const looks_dirty = (request.then == null or request.then == .leave) and !std.meta.eql(s.draft, saved.*);
        // The map saves even when the looks can't, since each file has its own location.
        var looks_failed: ?anyerror = null;
        if (looks_dirty) {
            if (store.save(s.draft)) |_| saved.* = s.draft else |err| {
                looks_failed = err;
                s.editor.say("Saving looks failed: {s}", .{@errorName(err)});
            }
        }
        if (!s.editor.dirty) {
            if (looks_failed != null) return false;
            if (looks_dirty) s.editor.say("Saved the models", .{}) else s.editor.say("No changes to save", .{});
            return true;
        }
        if (s.editor.name.len == 0) {
            s.panel.prompt = .{ .new = .{ .w = s.editor.map.floor_w, .d = s.editor.map.floor_d, .save_as = request } };
            return false;
        }
        s.editor.save() catch |err| {
            s.editor.say("Save failed: {s}", .{@errorName(err)});
            return false;
        };
        try s.rememberMap();
        var path: world.Store.Path = undefined;
        const saved_path = world.Store.relative(&path, s.editor.name.constSlice()) catch s.editor.name.constSlice();
        if (looks_failed) |err| {
            s.editor.say("Saved {s}; saving looks failed: {s}", .{ saved_path, @errorName(err) });
            return false;
        }
        s.editor.say("Saved {s}", .{saved_path});
        return true;
    }

    fn startPlaytest(s: *EditorSession, renderer: *lighting.Renderer, phase: f32, area: *arena.Arena) !void {
        if (!s.flushEditor(renderer, area)) return;
        const start = area.loadPlaytest(&s.editor.map, s.editor.orbit.target) catch |err| {
            return s.editor.say("Can't playtest: {s}", .{@errorName(err)});
        };
        const spot = start orelse return s.editor.say("Move the camera target to open ground to playtest", .{});
        s.handToPlay(renderer, area);
        var g = sim.Game.fresh(area);
        g.pos = spot;
        s.playtest = primed(g, phase, area);
        s.playtest_phase = phase;
        s.driver = .{};
    }

    fn endPlaytest(s: *EditorSession, renderer: *lighting.Renderer, dt: f32, area: *arena.Arena) !void {
        try area.loadEditor(&s.editor.map);
        renderer.dropCachedShadows();
        s.playtest = null;
        try s.view.frame(&s.editor, renderer, s.draft, dt, area);
    }

    fn openFixture(s: *EditorSession, renderer: *lighting.Renderer, looks: Looks, kind: world.Kind, area: *arena.Arena) !world.Placement {
        var map = try world.loadBundled(world.fixture_map);
        defer map.deinit();
        try s.enter(&map, world.fixture_map, renderer, looks, area);
        const e = &s.editor;
        const p = for (e.map.placements.items) |p| {
            if (p.kind == kind) break p;
        } else return error.FixtureMissingKind;
        e.select(p.id, false);
        e.focus();
        return p;
    }

    fn drawFixture(s: *EditorSession, renderer: *lighting.Renderer, viewer: *Viewer, font: rl.Font, area: *arena.Arena) !void {
        try s.view.frame(&s.editor, renderer, s.draft, frame_dt, area);
        try s.draw(renderer, viewer, font, &.{}, false, area);
    }

    fn shootFixture(s: *EditorSession, renderer: *lighting.Renderer, viewer: *Viewer, font: rl.Font, area: *arena.Arena, comptime name: []const u8) !void {
        rl.beginDrawing();
        defer rl.endDrawing();
        try s.drawFixture(renderer, viewer, font, area);
        try capture_image.saveScreen(name);
    }

    fn followSelection(s: *EditorSession) void {
        const first = s.editor.lead() orelse return;
        if (first == editor.start_id) return s.look.selectModel(.hero);
        const p = s.editor.map.get(first) orelse return;
        s.look.selectModel(.of(p.kind));
    }

    fn update(s: *EditorSession, renderer: *lighting.Renderer, store: *wardrobe.Store, saved: *Looks, viewer: *Viewer, size: rl.Vector2, dt: f32, phase: f32, frame: controls.Frame, filter: *const retro.Settings, play_map: *world.World, area: *arena.Arena) !bool {
        if (s.playtest) |*g| {
            if (frame.menu.pause) {
                try s.endPlaytest(renderer, dt, area);
                return false;
            }
            if (frame.restart and g.state == .dead) {
                try s.startPlaytest(renderer, s.playtest_phase, area);
                return false;
            }
            s.driver.run(g, &s.playtest_phase, dt, frame.input, frame.advance, area);
            return false;
        }
        const menu_input = frame.menu;
        const before_draft = s.draft;
        const prompt_was_open = s.panel.prompt != null;
        const context = Context{ .renderer = renderer, .store = store, .saved = saved, .phase = phase, .play_map = play_map, .viewer = viewer };
        const previous_selection = s.editor.lead();
        if (menu_input.mouse_pressed) try s.editor.bankLooks();
        const request = try s.panel.update(&s.editor, &s.look, &s.draft, menu_input, size, rl.getMousePosition(), dt, area);
        const look_changed = !std.meta.eql(before_draft, s.draft);
        if (look_changed) s.editor.changeLooks(before_draft, s.draft);
        if (try s.handle(request, context, area)) return true;
        if (s.playtest != null) return false;
        const view = editor_ui.view(size);
        const modal = prompt_was_open or s.panel.prompt != null;
        if (!modal) {
            const arrows_taken = s.panel.tab == .look and s.look.tuning;
            const in = editor.Input.sample(s.editor.orbit.camera(), if (s.view.preview) filter.* else .{}, s.panel.overUi(view, rl.getMousePosition()), arrows_taken, dt);
            if (s.look.isolated) {
                if (in.escape or in.isolate) {
                    s.look.setIsolated(false);
                } else if (in.save) {
                    _ = try s.handle(.{ .save = .{} }, context, area);
                } else if (in.playtest) {
                    _ = try s.handle(.playtest, context, area);
                } else if (in.undo or in.redo) {
                    const change = if (in.undo) try s.editor.undo() else try s.editor.redo();
                    if (change) |l| s.draft = l.after;
                } else {
                    s.look.orbitIsolated(menu_input, view.toView(rl.getMousePosition()), view, dt);
                    if (s.look.model == .hero) viewer.advance(s.look.clip, dt);
                    if (s.look.model == .golem) viewer.golem_time += dt;
                }
            } else switch (try s.tool.update(&s.editor, in)) {
                .none => {},
                .looks => |after| s.draft = after,
                .isolate => try s.isolate(viewer),
                .preview => s.view.preview = !s.view.preview,
                .menu => |m| s.panel.prompt = .{ .menu = m },
                .save => if (try s.handle(.{ .save = .{} }, context, area)) return true,
                .playtest => if (try s.handle(.playtest, context, area)) return true,
                .leave => if (try s.handle(.{ .transition = .leave }, context, area)) return true,
            }
            if (s.editor.lead() != previous_selection) s.followSelection();
        }
        s.look_idle = if (look_changed) 0 else s.look_idle + dt;
        if (!s.look.dragging() and s.look_idle > editor.settle_seconds) try s.editor.bankLooks();
        if (s.playtest == null) try s.view.frame(&s.editor, renderer, s.draft, dt, area);
        return false;
    }

    fn isolate(s: *EditorSession, viewer: *Viewer) !void {
        try s.tool.finishGesture(&s.editor);
        try s.look.settle(&s.editor);
        s.panel.gauge = null;
        s.panel.tab = .look;
        s.look.setIsolated(true);
        viewer.reset(s.look.clip);
    }

    const Context = struct { renderer: *lighting.Renderer, store: *wardrobe.Store, saved: *Looks, phase: f32, play_map: *world.World, viewer: *Viewer };

    fn handle(s: *EditorSession, request: editor_panel.Request, c: Context, area: *arena.Arena) !bool {
        if (request != .none and request != .opened) {
            try s.tool.finishGesture(&s.editor);
            s.panel.gauge = null;
        }
        switch (request) {
            .none => {},
            .opened => try s.rememberMap(),
            .save => |req| if (try s.save(c.store, c.saved, req)) {
                if (req.then) |dest| return s.proceed(dest, c, area);
            },
            .playtest => try s.startPlaytest(c.renderer, c.phase, area),
            .isolate => try s.isolate(c.viewer),
            .transition => |dest| {
                const dirty = if (dest == .leave) s.unsaved(c.saved.*) else s.editor.dirty;
                if (dirty) s.panel.prompt = .{ .unsaved = dest } else return s.proceed(dest, c, area);
            },
            .discard => |dest| {
                if (dest == .leave) try s.discard(c.saved.*);
                return s.proceed(dest, c, area);
            },
        }
        return false;
    }

    fn proceed(s: *EditorSession, destination: editor_panel.Destination, c: Context, area: *arena.Arena) !bool {
        if (destination == .leave) return s.leave(c.play_map, c.renderer, area);
        s.panel.chooseMap(&s.editor, destination);
        return false;
    }

    fn draw(s: *EditorSession, renderer: *lighting.Renderer, viewer: *Viewer, font: rl.Font, settings: *const retro.Settings, pad: bool, area: *arena.Arena) !void {
        rl.clearBackground(.black);
        if (s.playtest) |*g| {
            const camera = cameraFor(g);
            try renderer.draw(g, camera, s.playtest_phase, settings, @floatCast(rl.getTime()), s.draft, area);
            hud.draw(font, g, s.playtest_phase, pad, camera, settings, renderer.foeVisibility(), .playtest, area);
            return;
        }
        if (s.look.isolated) {
            try viewer.draw(s.look.model, s.look.orbit, s.draft, s.look.shoot_detail);
        } else {
            const camera = s.editor.orbit.camera();
            const curved = s.view.preview and settings.value(.curve) > 0;
            if (curved) renderer.scene.?.overlay = .{ .ctx = s, .draw = drawOverlays };
            defer renderer.scene.?.overlay = null;
            try s.view.draw(renderer, camera, s.draft, settings, @floatCast(rl.getTime()), area);
            if (!curved) {
                rl.beginMode3D(camera);
                defer rl.endMode3D();
                editor_view.drawOverlays(&s.view, &s.editor, &s.tool);
            }
        }
        s.panel.draw(&s.editor, &s.tool, &s.look, s.draft, font, pad);
    }

    fn drawOverlays(ctx: *const anyopaque) void {
        const s: *const EditorSession = @ptrCast(@alignCast(ctx));
        editor_view.drawOverlays(&s.view, &s.editor, &s.tool);
    }
};

extern var glad_glFinish: *const fn () callconv(if (@import("builtin").os.tag == .windows) .winapi else .c) void;

fn finishBenchDraw() void {
    rl.gl.rlDrawRenderBatchActive();
    glad_glFinish();
}

// Frame-cost measurement only: scripted inputs exercise each rendering path, not play quality.
fn bench(renderer: *lighting.Renderer, viewer: *Viewer, font: rl.Font, looks: Looks, area: *arena.Arena) !void {
    const Scenario = struct { name: []const u8, phase: f32, walk: bool, start: sim.V, crowd: bool = false };
    const scenarios = [_]Scenario{
        .{ .name = "night, pibs closing in", .phase = vision.midnight, .walk = false, .start = try fixtureSpot(sim.v(9, 0, -7.5), area), .crowd = true },
        .{ .name = "day, standing", .phase = editor_view.day_phase, .walk = false, .start = area.heroStart() },
        .{ .name = "day, walking in the grove", .phase = editor_view.day_phase, .walk = true, .start = try fixtureSpot(grove_spot, area) },
        .{ .name = "dusk, standing", .phase = shot_dusk, .walk = false, .start = area.heroStart() },
        .{ .name = "night, walking", .phase = vision.midnight, .walk = true, .start = try fixtureSpot(grove_spot, area) },
    };
    const ui = playing(looks);
    for (scenarios) |s| {
        var g = sim.Game.with(.{ .pos = s.start }, area);
        if (s.crowd) {
            var k: f32 = 0;
            for (&g.foes) |*f| if (f.kind == .pib) {
                f.pos = sim.v(s.start.x - 2 + 2 * k, 0, s.start.z - 2.5);
                k += 1;
            };
        }
        var driver = Driver{};
        var phase = s.phase;
        var sim_time = Tally{};
        var draw_time = Tally{};
        for (0..bench_frames + bench_warmup) |i| {
            const angle = @as(f32, @floatFromInt(i)) * 0.012;
            const input = sim.Input{ .move = if (s.walk) sim.v(@cos(angle), 0, @sin(angle)) else sim.zero };
            var timer = try std.time.Timer.start();
            driver.run(&g, &phase, frame_dt, input, false, area);
            const sim_lap = timer.lap();
            rl.beginDrawing();
            _ = try draw(renderer, font, &g, phase, false, &ui, g.time, .live, area);
            finishBenchDraw();
            const draw_lap = timer.lap();
            rl.endDrawing();
            sim_time.add(i, sim_lap);
            draw_time.add(i, draw_lap);
        }
        std.debug.print("{s:<28} sim {d:>6.3} ms   draw {d:>6.3} ms\n", .{ s.name, sim_time.mean(), draw_time.mean() });
    }
    try benchEditor(renderer, viewer, font, looks, area);
}

const bench_frames = 360;
const bench_warmup = 30;

const Tally = struct {
    total: u64 = 0,
    worst: u64 = 0,

    fn add(t: *Tally, frame: usize, ns: u64) void {
        if (frame < bench_warmup) return;
        t.total += ns;
        t.worst = @max(t.worst, ns);
    }

    fn mean(t: Tally) f64 {
        return ms(t.total) / bench_frames;
    }
};

fn ms(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_ms;
}

// Drags one tree and scrubs its yaw through the live tier; the target is under 8 ms a frame.
fn benchEditor(renderer: *lighting.Renderer, viewer: *Viewer, font: rl.Font, looks: Looks, area: *arena.Arena) !void {
    var session = EditorSession{ .editor = editor.Editor.init(null) };
    defer session.deinit();
    defer renderer.scene = null;
    const tree = try session.openFixture(renderer, looks, .tree, area);
    const e = &session.editor;
    try e.beginGesture();
    var frame_time = Tally{};
    for (0..bench_frames + bench_warmup) |i| {
        var timer = try std.time.Timer.start();
        const t = @as(f32, @floatFromInt(i)) * frame_dt;
        const Drag = struct {
            fn to(at: [2]f32, p: *world.Placement) void {
                p.x = at[0];
                p.z = at[1];
                p.yaw += 2;
            }
        };
        e.editSelection([2]f32{ tree.x + 2 * @sin(t), tree.z + 2 * @cos(t) }, Drag.to);
        rl.beginDrawing();
        try session.drawFixture(renderer, viewer, font, area);
        finishBenchDraw();
        rl.endDrawing();
        frame_time.add(i, timer.read());
    }
    try e.endGesture();
    var timer = try std.time.Timer.start();
    try session.view.flush(e, renderer, looks.generators, area);
    const bake_ms = ms(timer.read());
    std.debug.print("{s:<28} frame {d:>6.3} ms   worst {d:>6.3} ms   bake {d:>7.3} ms   bakes {d}   live left {d}\n", .{
        "editor, dragging a tree",
        frame_time.mean(),
        ms(frame_time.worst),
        bake_ms,
        session.view.bakes,
        session.view.live.count(),
    });
}

fn captureMapEditor(renderer: *lighting.Renderer, viewer: *Viewer, font: rl.Font, looks: Looks, area: *arena.Arena) !void {
    var session = EditorSession{ .editor = editor.Editor.init(null) };
    defer session.deinit();
    defer renderer.scene = null;
    const arch = try session.openFixture(renderer, looks, .arch, area);
    const e = &session.editor;
    e.orbit.dist = 16;
    e.armed = .{ .kind = .tree };
    e.rollGhost(arch.x + 3, arch.z + 2);
    inline for (.{ .{ editor_panel.Tab.object, "map-editor.png" }, .{ editor_panel.Tab.look, "map-editor-look.png" } }) |shot| {
        session.panel.tab = shot[0];
        session.followSelection();
        try session.shootFixture(renderer, viewer, font, area, shot[1]);
    }
    for (e.map.placements.items) |p| {
        if (p.id == arch.id) continue;
        e.select(p.id, true);
        break;
    }
    session.panel.tab = .object;
    try session.shootFixture(renderer, viewer, font, area, "editor-group.png");
}

fn captureTreePreview(renderer: *lighting.Renderer, looks: Looks, area: *arena.Arena) !void {
    var e = editor.Editor.init(null);
    defer e.deinit();
    var view = editor_view.View{};
    defer view.deinit();
    try renderer.loadMap(&e.map, area);
    defer reloadFixture(renderer, area);
    defer renderer.scene = null;
    try view.adopt(&e, renderer, area);
    _ = try e.place(.{ .kind = .tree, .x = -2, .z = 0, .seed = 41, .yaw = 27, .lean = 22, .lean_dir = 80, .scale = 1.4 });
    _ = try e.place(.{ .kind = .snag, .x = 2, .z = 0, .seed = 53, .yaw = 62, .lean = 18, .lean_dir = 250, .scale = 1.25 });
    const camera = sim.playCamera(sim.v(0, 2, 0), 8);
    var live: ?rl.Image = null;
    defer if (live) |image| rl.unloadImage(image);
    inline for (.{ "tree-preview.png", "tree-baked.png" }, 0..) |name, i| {
        if (i == 1) try view.flush(&e, renderer, looks.generators, area);
        try view.frame(&e, renderer, looks, 0, area);
        if (i == 0 and (view.live.count() != 2 or view.draws.items.len < 2)) return error.MissingLiveTrees;
        if (i == 1 and (view.live.count() != 0 or renderer.grove.trees.items.len != 2)) return error.MissingBakedTrees;
        rl.beginDrawing();
        defer rl.endDrawing();
        rl.clearBackground(.black);
        try view.draw(renderer, camera, looks, &.{}, 0, area);
        const frame = try capture_image.readScreen();
        defer if (i == 1) rl.unloadImage(frame);
        if (i == 0) live = frame;
        try capture_image.saveImage(frame, name);
        if (i == 1) {
            var changed: usize = 0;
            for (0..@intCast(frame.height)) |y| for (0..@intCast(frame.width)) |x| {
                const a = rl.getImageColor(live.?, @intCast(x), @intCast(y));
                const b = rl.getImageColor(frame, @intCast(x), @intCast(y));
                const diff = @max(@abs(@as(i16, a.r) - b.r), @abs(@as(i16, a.g) - b.g), @abs(@as(i16, a.b) - b.b));
                if (diff > 12) changed += 1;
            };
            if (changed > @as(usize, @intCast(frame.width * frame.height)) / 1000) {
                std.log.err("tree bake changed {d} preview pixels", .{changed});
                return error.TreePreviewMismatch;
            }
        }
    }
}

fn draw(renderer: *lighting.Renderer, font: rl.Font, g: *const sim.Game, phase: f32, pad: bool, ui: *const menu.State, fx_time: f32, mode: SceneDraw, area: *arena.Arena) !bool {
    rl.clearBackground(.black);
    if (mode == .reuse and !ui.filter.active()) {
        renderer.screen.presentDirect();
        return true;
    }
    const camera = cameraFor(g);
    if (mode == .reuse) {
        try renderer.presentFrozen(&ui.filter, fx_time);
    } else {
        try renderer.draw(g, camera, phase, &ui.filter, fx_time, ui.looks, area);
    }
    if (ui.screen == .playing) hud.draw(font, g, phase, pad, camera, &ui.filter, renderer.foeVisibility(), .play, area) else ui.draw(font, pad, phase);
    if (mode == .freeze and !ui.filter.active()) renderer.screen.retainDirect() catch return false;
    return mode != .live;
}

fn playing(looks: Looks) menu.State {
    return .{ .screen = .playing, .looks = looks };
}

fn capture(renderer: *lighting.Renderer, font: rl.Font, g: *const sim.Game, phase: f32, ui: menu.State, comptime name: []const u8, area: *arena.Arena) !void {
    rl.beginDrawing();
    defer rl.endDrawing();
    const sample = primed(g.*, phase, area);
    _ = try draw(renderer, font, &sample, phase, false, &ui, g.time, .live, area);
    try capture_image.saveScreen(name);
}

fn captureSoulGrove(renderer: *lighting.Renderer, font: rl.Font, looks: Looks, area: *arena.Arena) !void {
    var meadow = world.World{};
    defer meadow.deinit();
    meadow.start.z = 1.8;
    _ = try meadow.add(.{ .kind = .cracked_soul, .x = 5.7, .z = 0.4 });
    _ = try meadow.add(.{ .kind = .tree, .x = -3, .z = 0.8, .seed = 131, .style = .{ .tree = .{ .trunk_height = .tall, .bough_height = .high } } });
    _ = try meadow.add(.{ .kind = .bush, .x = 3.2, .z = -1.5, .seed = 131, .style = .{ .tree = .{ .bough_height = .low } } });
    try renderer.loadMap(&meadow, area);
    defer reloadFixture(renderer, area);
    const g = sim.Game.fresh(area);
    try capture(renderer, font, &g, vision.noon, playing(looks), "bush-and-tree.png", area);
    try capture(renderer, font, &g, vision.midnight, playing(looks), "cracked-soul.png", area);
}

fn captureChests(renderer: *lighting.Renderer, viewer: *Viewer, font: rl.Font, looks: Looks, area: *arena.Arena) !void {
    var camp = world.World{};
    defer camp.deinit();
    camp.start.z = 1.6;
    _ = try camp.add(.{ .kind = .chest, .x = -1.3, .z = -0.4, .yaw = 15 });
    _ = try camp.add(.{ .kind = .chest, .x = 1.3, .z = -0.4, .yaw = -20, .item = .flask });
    try renderer.loadMap(&camp, area);
    defer reloadFixture(renderer, area);
    {
        var g = sim.Game.fresh(area);
        g.time = 10;
        g.chests.slice()[1].opened = g.time - 2 * @import("chest.zig").open_time;
        g.acquired = .{ .item = .flask, .at = g.time - 0.5 };
        try capture(renderer, font, &g, vision.noon, playing(looks), "chests.png", area);
    }
    var session = EditorSession{ .editor = editor.Editor.init(null) };
    defer session.deinit();
    defer renderer.scene = null;
    try session.enter(&camp, "test_chests", renderer, looks, area);
    const e = &session.editor;
    e.select(e.map.placements.items[1].id, false);
    e.focus();
    e.orbit.dist = 9;
    session.followSelection();
    try session.shootFixture(renderer, viewer, font, area, "editor-chest.png");
}

fn captureBrazier(renderer: *lighting.Renderer, looks: Looks, area: *arena.Arena) !void {
    const bowl = area.braziers()[0];
    var g = sim.Game.fresh(area);
    g.clearFoes();
    g.pos = sim.v(bowl.pos.x - 3, bowl.foot.y, bowl.pos.z + 2);
    g.vision.revealAll();
    const camera = sim.playCamera(sim.v(bowl.pos.x, bowl.pos.y + 0.59 * bowl.scale, bowl.pos.z), 3.35 * bowl.scale);
    const times = [_]f32{ 0.17, 0.49, 0.86 };
    var strip = capture_image.Sheet.init(times.len, times.len, 384, 384);
    defer strip.deinit();
    for (times, 0..) |time, i| {
        g.time = time;
        rl.beginDrawing();
        defer rl.endDrawing();
        try drawScene(renderer, &g, camera, if (i == times.len - 1) vision.midnight else vision.noon, 0, looks, area);
        try strip.addScreen(capture_image.squareView(), i);
    }
    try strip.save("brazier.png");
}

fn captureTorches(renderer: *lighting.Renderer, looks: Looks, area: *arena.Arena) !void {
    var yard = world.World{};
    defer yard.deinit();
    _ = try yard.add(.{ .kind = .standing_torch, .x = -1.1, .z = 0.65, .seed = 31 });
    _ = try yard.add(.{ .kind = .wall, .x = 1.1, .z = -0.28, .shape = .{ .w = 0.96, .d = 0.28, .top = 1.7 } });
    _ = try yard.add(.{ .kind = .wall_torch, .x = 1.1, .z = 0, .seed = 99 });
    try renderer.loadMap(&yard, area);
    defer reloadFixture(renderer, area);
    var g = sim.Game.fresh(area);
    g.pos = sim.v(4.2, 0, 2.7);
    g.vision.revealAll();
    g.time = 0.72;
    var camera = sim.playCamera(sim.v(0.05, 0.78, 0.25), 2.6);
    camera.position = sim.v(1.5, 2.4, 6);
    rl.beginDrawing();
    defer rl.endDrawing();
    try drawScene(renderer, &g, camera, vision.midnight, g.time, looks, area);
    try capture_image.saveScreen("torches.png");
}

fn captureGolem(renderer: *lighting.Renderer, looks: Looks, area: *arena.Arena) !void {
    var yard = world.World{};
    defer yard.deinit();
    try renderer.loadMap(&yard, area);
    defer reloadFixture(renderer, area);
    var g = sim.Game.fresh(area);
    g.pos = sim.v(-4, 0, 3);
    g.vision.revealAll();
    const foe = &g.foes[0];
    foe.* = .spawn(.golem, sim.zero);
    foe.face = sim.v(0, 0, 1);
    foe.blow = @intFromEnum(sim.GolemBlow.slam);
    var camera = sim.playCamera(sim.v(0, 2.55, 1.4), 8.3);
    camera.position = sim.v(7, 5.1, 12);
    const progress = [_]f32{ 0, 0.81, 0.953, 1, 0 };
    var strip = capture_image.Sheet.init(progress.len, progress.len, 450, 450);
    defer strip.deinit();
    const crop = capture_image.squareView();
    for (progress, 0..) |t, i| {
        const night = i == progress.len - 1;
        foe.state = if (i == 0 or night) .idle else .windup;
        foe.timer = (1 - t) * foe.attack().tell;
        g.time = t * foe.attack().tell;
        if (i == 3) {
            foe.state = .recover;
            foe.timer = foe.attack().recover;
            _ = @import("golem.zig").slamImpact(foe.*, g.time, g.pos, &g.fx, area);
            for (0..8) |_| g.fx.update(sim.tick, area);
        }
        rl.beginDrawing();
        defer rl.endDrawing();
        if (night) g.fx = .{};
        try drawScene(renderer, &g, camera, if (night) vision.midnight else vision.noon, 0, looks, area);
        try strip.addScreen(crop, i);
    }
    try strip.save("mud-golem-slam.png");
}

fn captureBirds(renderer: *lighting.Renderer, font: rl.Font, looks: Looks, area: *arena.Arena) !void {
    var meadow = world.World{};
    defer meadow.deinit();
    _ = try meadow.add(.{ .kind = .bird, .x = -1.4, .z = -3.5, .yaw = -68, .seed = 23 });
    _ = try meadow.add(.{ .kind = .bird, .x = 1.1, .z = -3.9, .yaw = 112, .seed = 9 });
    try renderer.loadMap(&meadow, area);
    defer reloadFixture(renderer, area);
    var g = sim.Game.fresh(area);
    const play = playing(looks);
    for (0..600) |_| {
        g.update(.{}, area);
        if (g.birds.get(0).pose(g.time).?.peck > 0.9) break;
    }
    try capture(renderer, font, &g, editor_view.day_phase, play, "birds-foraging.png", area);
    g.pos.z = -2;
    for (0..59) |_| g.update(.{}, area);
    try capture(renderer, font, &g, editor_view.day_phase, play, "birds-takeoff.png", area);
    var probe = sim.Game.fresh(area);
    var seed: u32 = 1;
    while (true) : (seed +%= 0x9e3779b9) {
        probe.weather = .{ .phase = .birds, .age = 5, .duration = 10, .seed = seed, .anchor = probe.pos };
        const poses = @import("weather.zig").flyover(probe.weather);
        if (poses[2] != null) break;
    }
    inline for (.{ 0.3, 0.45, 0.6 }, .{ "tmp-flyover-a.png", "tmp-flyover-b.png", "tmp-flyover-c.png" }) |t, name| {
        probe.weather.age = t * 10;
        try capture(renderer, font, &probe, shot_morning, play, name, area);
    }
}

// Every cover in turn, in blocks of 1.5 by 1 m, so each borders the others and the fixture's steps.
fn paintCoverBlocks(map: *world.World) void {
    const covers = std.enums.values(arena.terrain.Cover);
    for (&map.terrain.cover, 0..) |*cover, c| {
        const at = arena.terrain.center(c);
        cover.* = covers[@intFromFloat(@mod(@floor(at[0] / 1.5) + 3 * @floor(at[1]), @as(f32, @floatFromInt(covers.len))))];
    }
}

fn captureGroundExamples(renderer: *lighting.Renderer, viewer: *Viewer, font: rl.Font, looks: Looks, area: *arena.Arena) !void {
    const Cover = arena.terrain.Cover;
    const Example = struct { name: []const u8, base: Cover, path: Cover, shoulder: Cover, border: arena.terrain.Border, showcase: bool = false };
    const folder = "ground-examples";
    const camera = sim.playCamera(sim.zero, 6);
    try std.fs.cwd().makePath(capture_image.dir ++ "/" ++ folder);
    for ([_]Example{
        .{ .name = "moss-to-dirt", .base = .moss, .path = .dirt, .shoulder = .moss, .border = .natural, .showcase = true },
        .{ .name = "gravel-wash", .base = .sand, .path = .river_gravel, .shoulder = .red_clay, .border = .speckle },
        .{ .name = "woodland-path", .base = .lichen, .path = .dark_dirt, .shoulder = .pine_duff, .border = .scallop },
        .{ .name = "meadow-track", .base = .light_grass, .path = .loam, .shoulder = .dry_grass, .border = .frayed },
    }) |example| {
        var map = world.World{};
        defer map.deinit();
        for (&map.terrain.cover, 0..) |*cover, c| {
            const at = arena.terrain.center(c);
            const offset = @abs(at[1] - 1.25 * @sin(at[0] * 0.58) - 0.22 * at[0]);
            cover.* = if (offset < 0.85) example.path else if (offset < 1.65) example.shoulder else example.base;
            if (cover.* == example.path) map.terrain.border[c] = example.border;
        }
        try renderer.loadMap(&map, area);
        var g = sim.Game.fresh(area);
        g.pos = sim.v(12, 0, 12);
        g.vision.revealAll();
        var filename: [96]u8 = undefined;
        try saveScene(renderer, &g, camera, looks, area, try std.fmt.bufPrint(&filename, folder ++ "/{s}.png", .{example.name}));
        if (example.showcase) {
            {
                var session = EditorSession{ .editor = editor.Editor.init(null) };
                defer session.deinit();
                defer renderer.scene = null;
                try session.enter(&map, "Woodland path", renderer, looks, area);
                session.editor.arm(.{ .cover = example.path });
                session.look.selectModel(.floor);
                session.look.selectSlot(wardrobe.Part.ofCover(example.path));
                session.editor.orbit.dist = 12;
                session.tool.cursor = sim.v(2, 0, 1);
                try session.shootFixture(renderer, viewer, font, area, folder ++ "/terrain-brush.png");
            }
            for (std.enums.values(arena.terrain.Border)[1..]) |border| {
                for (&map.terrain.border, &map.terrain.cover) |*edge, cover| {
                    if (cover == example.path) edge.* = border;
                }
                try renderer.loadMap(&map, area);
                try saveScene(renderer, &g, camera, looks, area, try std.fmt.bufPrint(&filename, folder ++ "/border-{s}.png", .{@tagName(border)}));
            }
        }
    }
}

fn terrainGame(area: *arena.Arena) !sim.Game {
    var g = sim.Game.fresh(area);
    g.clearFoes();
    g.pos = try fixtureSpot(terrain_spot, area);
    return g;
}

fn captureTerrain(renderer: *lighting.Renderer, font: rl.Font, looks: Looks, area: *arena.Arena) !void {
    var map = try world.loadBundled(world.terrain_fixture);
    defer map.deinit();
    try renderer.loadMap(&map, area);
    defer reloadFixture(renderer, area);
    const play = playing(looks);
    var g = try terrainGame(area);
    try capture(renderer, font, &g, editor_view.day_phase, play, "terrain.png", area);
    g.pos = try fixtureSpot(sim.v(1.5, 0, -3.2), area);
    g.face = sim.v(0, 0, -1);
    try capture(renderer, font, &g, editor_view.day_phase, play, "terrain-water.png", area);
    try capture(renderer, font, &g, vision.midnight, play, "terrain-water-night.png", area);
    inline for (.{ .{ .moderate, "weather-rain.png" }, .{ .clearing, "weather-sun.png" }, .{ .birds, "weather-birds.png" } }) |study| {
        g.weather = .{ .phase = study[0], .age = 5, .duration = 10, .seed = 97, .anchor = g.pos };
        try capture(renderer, font, &g, editor_view.day_phase, play, study[1], area);
    }
    g.weather = .{};
    g.pos = try fixtureSpot(sim.v(0.25, 0, 0.9), area);
    for (0..70) |_| g.update(.{ .move = sim.v(0, 0, 1) }, area);
    const climb = g.climb orelse return error.FixtureMissedLadder;
    var ladder_camera = sim.playCamera(g.focusPoint(), 3.8);
    ladder_camera.position = rl.math.vector3Add(ladder_camera.target, sim.v(5, 2, -4));
    g.vision.revealAll();
    inline for (.{ "terrain-ladder.png", "pib-ladder.png" }, 0..) |name, i| {
        if (i == 1) {
            g.foes[0] = .spawn(.pib, g.pos);
            g.foes[0].face = g.face;
            g.foes[0].climb = climb;
            g.climb = null;
            g.pos = try fixtureSpot(terrain_spot, area);
        }
        try saveScene(renderer, &g, ladder_camera, looks, area, name);
    }
    paintCoverBlocks(&map);
    try renderer.loadMap(&map, area);
    g = try terrainGame(area);
    try capture(renderer, font, &g, editor_view.day_phase, play, "terrain-cover.png", area);

    var shore = try world.loadBundled(world.shore_fixture);
    defer shore.deinit();
    try renderer.loadMap(&shore, area);
    g = sim.Game.fresh(area);
    g.clearFoes();
    try capture(renderer, font, &g, editor_view.day_phase, play, "terrain-inlet.png", area);
    for (&shore.terrain.levels) |*level| level.* = -level.*;
    @memset(&shore.terrain.water, arena.terrain.dry);
    shore.start = .{ .x = -2.25, .z = -1.25 };
    try renderer.loadMap(&shore, area);
    g = sim.Game.fresh(area);
    g.clearFoes();
    try capture(renderer, font, &g, editor_view.day_phase, play, "terrain-headland.png", area);
}

const editor_shots = std.enums.EnumFieldStruct(wardrobe.Model, ?[]const u8, @as(?[]const u8, null)){
    .ruins = "ruins-editor.png",
    .hero = "hero-editor.png",
    .bloat = "caustic-bloat-editor.png",
    .bird = "bird-editor.png",
};

fn captureEditors(viewer: *Viewer, font: rl.Font, looks: Looks) !void {
    const models = std.enums.values(wardrobe.Model);
    var sheet = capture_image.Sheet.thumbnails(models.len);
    defer sheet.deinit();
    var model_ui = editor_look.Look{ .isolated = true };
    const draft = looks;
    for (models, 0..) |model, i| {
        model_ui.selectModel(model);
        rl.beginDrawing();
        defer rl.endDrawing();
        try viewer.draw(model, model_ui.orbit, draft, model_ui.shoot_detail);
        editor_panel.drawLook(&model_ui, draft, font);
        switch (model) {
            inline else => |m| if (comptime @field(editor_shots, @tagName(m))) |name| try capture_image.saveScreen(name),
        }
        try sheet.addScreen(null, i);
        if (model == .tree) {
            model_ui.slot = .leaves;
            inline for (.{ .{ editor_look.Panel.texture, "material-texture.png" }, .{ editor_look.Panel.variation, "material-variation.png" } }) |shot| {
                model_ui.selectPanel(shot[0]);
                try viewer.draw(model, model_ui.orbit, draft, false);
                editor_panel.drawLook(&model_ui, draft, font);
                try capture_image.saveScreen(shot[1]);
            }
            model_ui.selectPanel(.color);
        }
        // Authors may choose grayscale or zero contrast, so probe the shader with a known responsive dye.
        const preview = PreviewProbe{ .viewer = viewer, .model = model, .orbit = model_ui.orbit };
        if (model == .floor) try checkFloorPatterns(preview);
        const normal = try preview.hash(.{});
        try expectPartsRespond(preview, model, normal, .vary, "Variation", error.InactiveVariation);
        try expectPartsRespond(preview, model, normal, .invert_red, "Preview dye", error.InactivePreviewPart);
    }
    try sheet.save("model-editor.png");
}

const PartEdit = enum {
    vary,
    invert_red,
    zero_red,

    fn apply(edit: PartEdit, part: wardrobe.Part) ?Looks {
        var looks = Looks{};
        const m = wardrobe.material(&looks, part);
        switch (edit) {
            .vary => {
                if (!part.varied()) return null;
                m.hue_low = 224;
                m.hue_high = 224;
            },
            .invert_red => m.red ^= 255,
            .zero_red => m.red = 0,
        }
        return looks;
    }
};

fn checkFloorPatterns(probe: anytype) !void {
    const patterns = comptime std.enums.values(wardrobe.Pattern);
    var hashes: [patterns.len]u64 = undefined;
    var looks = Looks{};
    looks.moss.variance = 255;
    for (patterns, 0..) |pattern, i| {
        looks.moss.pattern = pattern;
        hashes[i] = try probe.hash(looks);
        if (std.mem.indexOfScalar(u64, hashes[0..i], hashes[i]) != null) return error.IndistinguishablePattern;
    }
}

fn expectPartsRespond(probe: anytype, model: wardrobe.Model, baseline: u64, edit: PartEdit, comptime what: []const u8, failure: anyerror) !void {
    for (model.parts()) |part| {
        const looks = edit.apply(part) orelse continue;
        if (baseline == try probe.hash(looks)) {
            std.log.err(what ++ " had no effect on {s}/{s}", .{ @tagName(model), @tagName(part) });
            return failure;
        }
    }
}

const PreviewProbe = struct {
    viewer: *Viewer,
    model: wardrobe.Model,
    orbit: @import("hero_view.zig").Orbit,

    fn hash(p: PreviewProbe, looks: Looks) !u64 {
        try p.viewer.draw(p.model, p.orbit, looks, false);
        return screenHash();
    }
};

const SceneProbe = struct {
    area: *arena.Arena,
    renderer: *lighting.Renderer,
    g: *const sim.Game,

    fn hash(p: SceneProbe, looks: Looks) !u64 {
        return imageHash(try captureScene(p.renderer, p.g, cameraFor(p.g), looks, p.area));
    }
};

fn captureGenerators(viewer: *Viewer, font: rl.Font, looks: Looks) !void {
    const gen = @import("generation.zig");
    const Model = wardrobe.Model;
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
    var model_ui = editor_look.Look{ .isolated = true };
    var draft = looks;
    for (samples, 0..) |sample, i| {
        model_ui.selectModel(sample.model);
        model_ui.selectGenerator();
        model_ui.shoot_detail = sample.detail;
        model_ui.orbit.pitch = if (sample.detail) editor_look.leaf_spray_pitch else 0.26;
        draft.generators = sample.recipes;
        rl.beginDrawing();
        defer rl.endDrawing();
        try viewer.draw(sample.model, model_ui.orbit, draft, sample.detail);
        editor_panel.drawLook(&model_ui, draft, font);
        try sheet.addScreen(null, i);
    }
    try sheet.save("model-generators.png");
}

fn screenHash() !u64 {
    return imageHash(try capture_image.readScreen());
}

// Hashes and unloads `frame`.
fn imageHash(frame: rl.Image) u64 {
    defer rl.unloadImage(frame);
    std.debug.assert(frame.format == .uncompressed_r8g8b8a8);
    const bytes: [*]const u8 = @ptrCast(frame.data);
    const width: usize = @intCast(frame.width);
    const height: usize = @intCast(frame.height);
    return std.hash.Wyhash.hash(0, bytes[0 .. width * height * @sizeOf(rl.Color)]);
}

fn fixtureSpawn(kind: arena.FoeKind, area: *arena.Arena) !usize {
    return area.firstSpawn(kind) orelse error.FixtureMissingFoe;
}

fn firstTree(snag: bool, area: *arena.Arena) !arena.Tree {
    for (area.trees()) |t| if (t.snag == snag) return t;
    return error.FixtureMissingTree;
}

fn firstRuin(kind: @import("masonry.zig").Kind, broken: bool, area: *arena.Arena) !arena.Site {
    for (area.ruins()) |r| if (r.site.kind == kind and (r.site.missing > 0) == broken) return r.site;
    return error.FixtureMissingRuin;
}

fn infront(x: f32, z: f32) sim.V {
    return sim.v(x, 0, z + 2);
}

fn checkSceneMaterials(renderer: *lighting.Renderer, area: *arena.Arena) !void {
    for (std.enums.values(wardrobe.Model)) |model| {
        var g = sim.Game.fresh(area);
        g.pos = switch (model) {
            .tree, .snag => blk: {
                const t = try firstTree(model == .snag, area);
                break :blk infront(t.x, t.z);
            },
            .ruins => infront(area.ruins()[0].site.x, area.ruins()[0].site.z),
            .brazier => infront(area.braziers()[0].pos.x, area.braziers()[0].pos.z),
            else => area.heroStart(),
        };
        g.foes[try fixtureSpawn(.slime, area)].pos = sim.v(g.pos.x + 1.5, 0, g.pos.z - 1);
        g.foes[try fixtureSpawn(.pib, area)].pos = sim.v(g.pos.x - 1.5, 0, g.pos.z - 1);
        if (model == .golem) {
            g.clearFoes();
            g.foes[0] = .spawn(.golem, sim.v(g.pos.x + 2, g.pos.y, g.pos.z - 1));
        }
        if (model == .bird) {
            g.birds = .{};
            try g.birds.append(sim.Bird.spawn(.{ .kind = .bird, .x = g.pos.x + 1, .z = g.pos.z + 1 }, .{}));
        }
        if (model == .bloat) {
            const b = &g.foes[try fixtureSpawn(.bloat, area)];
            b.pos = sim.v(g.pos.x + 2.2, 0, g.pos.z + 1);
            b.face = sim.v(0, 0, 1);
        }
        g.vision.reveal(g.pos, area);
        const scene = SceneProbe{ .area = area, .renderer = renderer, .g = &g };
        if (model == .floor) {
            try checkFloorPatterns(scene);
            try checkGroundParts(renderer, area);
            continue;
        }
        const baseline = try scene.hash(.{});
        try expectPartsRespond(scene, model, baseline, .zero_red, "Scene dye", error.InactiveScenePart);
        try expectPartsRespond(scene, model, baseline, .vary, "Scene variation", error.InactiveSceneVariation);
    }
}

// Cliff faces need ground that steps, so the ground's parts answer on the terrain fixture, painted with every cover.
fn checkGroundParts(renderer: *lighting.Renderer, area: *arena.Arena) !void {
    var map = try world.loadBundled(world.terrain_fixture);
    defer map.deinit();
    paintCoverBlocks(&map);
    try renderer.loadMap(&map, area);
    defer reloadFixture(renderer, area);
    var g = try terrainGame(area);
    g.vision.reveal(g.pos, area);
    const scene = SceneProbe{ .area = area, .renderer = renderer, .g = &g };
    try expectPartsRespond(scene, .floor, try scene.hash(.{}), .zero_red, "Scene dye", error.InactiveScenePart);
}

fn reloadFixture(renderer: *lighting.Renderer, area: *arena.Arena) void {
    var fixture = world.loadBundled(world.fixture_map) catch unreachable;
    defer fixture.deinit();
    renderer.loadMap(&fixture, area) catch unreachable;
}

fn drawScene(renderer: *lighting.Renderer, g: *const sim.Game, camera: rl.Camera3D, phase: f32, fx_time: f32, looks: Looks, area: *arena.Arena) !void {
    rl.clearBackground(.black);
    try renderer.draw(g, camera, phase, &.{}, fx_time, looks, area);
}

fn captureScene(renderer: *lighting.Renderer, g: *const sim.Game, camera: rl.Camera3D, looks: Looks, area: *arena.Arena) !rl.Image {
    rl.beginDrawing();
    defer rl.endDrawing();
    try drawScene(renderer, g, camera, vision.noon, 0, looks, area);
    return capture_image.readScreen();
}

fn saveScene(renderer: *lighting.Renderer, g: *const sim.Game, camera: rl.Camera3D, looks: Looks, area: *arena.Arena, name: []const u8) !void {
    const frame = try captureScene(renderer, g, camera, looks, area);
    defer rl.unloadImage(frame);
    try capture_image.saveImage(frame, name);
}

fn checkCanopyFog(renderer: *lighting.Renderer, area: *arena.Arena) !void {
    const tree = try firstTree(false, area);
    var g = sim.Game.with(.{ .pos = infront(tree.x, tree.z) }, area);
    const camera = cameraFor(&g);
    const edge_z = tree.z - 2;
    for (0..vision.side) |row| {
        const z = vision.cellCenter(row);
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
        if (i == 0) rl.unloadImage(try captureScene(renderer, &g, camera, looks, area));
        frame.* = try captureScene(renderer, &g, camera, looks, area);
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
            if (@as(f32, @floatFromInt(y)) > edge + 8) {
                std.log.err("canopy fog changed pixel ({d}, {d}) below edge {d:.2}: RGB ({d}, {d}, {d}) to ({d}, {d}, {d})",
                    .{ x, y, edge, before.r, before.g, before.b, after.r, after.g, after.b });
                return error.CanopyOutsideFloorFog;
            }
            revealed += 1;
        }
    }
    if (revealed < 50) return error.CanopyMissingInsideFloorFog;
}

fn checkCanopyOverRuin(renderer: *lighting.Renderer, area: *arena.Arena) !void {
    var g = sim.Game.fresh(area);
    const camera = cameraFor(&g);
    const ruin = try firstRuin(.pier, false, area);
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
        g.vision.fillRows(0, vision.side, rl.Color.init(floor, floor, 255, 255));
        var looks = Looks{};
        looks.leaves.red = if (i % 2 == 0) 0 else 255;
        frame.* = try captureScene(renderer, &g, camera, looks, area);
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

fn checkExploration(renderer: *lighting.Renderer, area: *arena.Arena) !void {
    var g = sim.Game.with(.{ .pos = sim.v(-1, 0, 2) }, area);
    g.clearFoes();
    const camera = cameraFor(&g);
    const pixel = rl.getWorldToScreen(sim.v(0, arena.floor_y, 0), camera);
    var levels: [3]f32 = undefined;
    const away = g.vision.reach * vision.murk_reach + vision.cell_size;
    for ([_]f32{ away, 2, away }, &levels) |z, *level| {
        g.pos.z = z;
        g.vision.reveal(g.pos, area);
        const frame = try captureScene(renderer, &g, camera, .{}, area);
        defer rl.unloadImage(frame);
        level.* = render_target.luma(rl.getImageColor(frame, @intFromFloat(pixel.x), @intFromFloat(pixel.y)));
    }
    if (levels[0] != 0 or levels[2] <= levels[0] or levels[1] <= levels[2]) return error.ExploredFloorExposure;
}

fn checkCoverVeil(renderer: *lighting.Renderer, area: *arena.Arena) !void {
    var g = sim.Game.with(.{ .pos = sim.v(area.gates()[0].x + arena.pillar_x, 0, area.gates()[0].z - arena.pillar_depth / 2 - 0.5) }, area);
    g.clearFoes();
    const camera = cameraFor(&g);
    const chest = rl.getWorldToScreen(g.focusPoint(), camera);
    const x: i32 = @intFromFloat(chest.x);
    const y: i32 = @intFromFloat(chest.y);
    g.vision.reveal(g.pos, area);
    const hidden = try captureScene(renderer, &g, camera, .{}, area);
    defer rl.unloadImage(hidden);
    g.pos.x += 1.5;
    g.vision.reveal(g.pos, area);
    const bare = try captureScene(renderer, &g, camera, .{}, area);
    defer rl.unloadImage(bare);
    const veiled = render_target.luma(rl.getImageColor(hidden, x, y));
    const open = render_target.luma(rl.getImageColor(bare, x, y));
    if (veiled > 0.7 * open) return error.CoverMissingFigureVeil;
}

fn checkFrozenFrame(renderer: *lighting.Renderer, font: rl.Font, g: *const sim.Game, area: *arena.Arena) !void {
    var ui = menu.State{ .screen = .paused, .filter = retro.Settings.fromPreset(.pixel) };
    var hashes: [4]u64 = undefined;
    for ([_]bool{ false, true, false, true }, 0..) |reuse, i| {
        if (i == 1) ui.filter.set(.grain, 0.7);
        rl.beginDrawing();
        defer rl.endDrawing();
        if (!try draw(renderer, font, g, vision.noon, false, &ui, if (i == 3) 2 else 1, if (reuse) .reuse else .freeze, area)) return error.FrozenSceneUnavailable;
        hashes[i] = try screenHash();
    }
    if (hashes[1] != hashes[2]) return error.FrozenSceneMismatch;
    if (hashes[0] == hashes[1] or hashes[2] == hashes[3]) return error.FrozenFilmDidNotChange;
    ui.filter = .{};
    var direct_hash: u64 = 0;
    for ([_]SceneDraw{ .freeze, .reuse }) |mode| {
        rl.beginDrawing();
        defer rl.endDrawing();
        if (!try draw(renderer, font, g, vision.noon, false, &ui, 0, mode, area)) return error.FrozenSceneUnavailable;
        const hash = try screenHash();
        if (mode == .freeze) direct_hash = hash else if (hash != direct_hash) return error.FrozenDirectMismatch;
    }
}

fn checkSlashExposure(renderer: *lighting.Renderer, font: rl.Font, area: *arena.Arena) !void {
    for ([_]retro.Filter{ .original, .default }) |preset| {
        var g = sim.Game.fresh(area);
        var ui = menu.State{ .screen = .playing, .filter = retro.Settings.fromPreset(preset) };
        var first: ?f32 = null;
        var frame_index: usize = 0;
        while (frame_index < 2 or g.action == .swing) : (frame_index += 1) {
            g.update(.{ .attack = frame_index == 1, .aim = sim.v(0, 0, -1) }, area);
            rl.beginDrawing();
            defer rl.endDrawing();
            g.vision.reveal(g.pos, area);
            _ = try draw(renderer, font, &g, shot_morning, false, &ui, g.time, .live, area);
            const image = try capture_image.readScreen();
            defer rl.unloadImage(image);
            var sum: f32 = 0;
            var samples: f32 = 0;
            var y: i32 = 8;
            while (y < image.height) : (y += 16) {
                var x: i32 = 8;
                while (x < image.width) : (x += 16) {
                    sum += 255 * render_target.luma(rl.getImageColor(image, x, y));
                    samples += 1;
                }
            }
            const exposure = sum / samples;
            if (@abs(exposure - (first orelse exposure)) > 5) return error.SlashChangedSceneExposure;
            if (first == null) first = exposure;
        }
    }
}

fn checkMovingShadows(renderer: *lighting.Renderer, looks: Looks, area: *arena.Arena) !void {
    const filters = retro.Settings.fromPreset(.default);
    var g = sim.Game.with(.{ .pos = try fixtureSpot(grove_view, area) }, area);
    for (0..360) |frame| {
        const t = @as(f32, @floatFromInt(frame)) * frame_dt;
        const input = sim.Input{ .move = sim.v(@cos(t), 0, @sin(t)), .run = true, .roll = frame % 120 == 0 };
        g.update(input, area);
        g.update(.{ .move = input.move, .run = true }, area);
        const phase = 0.2 + t * 0.1;
        g.vision.setPhase(phase, frame_dt);
        g.vision.reveal(g.pos, area);
        rl.beginDrawing();
        defer rl.endDrawing();
        try renderer.draw(&g, cameraFor(&g), phase, &filters, t, looks, area);
    }
    const last = try capture_image.readScreen();
    defer rl.unloadImage(last);
}

noinline fn captureBloat(renderer: *lighting.Renderer, font: rl.Font, play: menu.State, area: *arena.Arena) !void {
    var scene = sim.Game.fresh(area);
    scene.clearFoes();
    scene.foes[0] = .spawn(.bloat, sim.v(scene.pos.x, 0, scene.pos.z - 1.15));
    scene.foes[1] = .spawn(.bloat, sim.v(scene.pos.x + 3.25, 0, scene.pos.z - 1));
    try capture(renderer, font, &scene, shot_morning, play, "caustic-bloat.png", area);
    scene.foes[0].pos.y = scene.pos.y;
    scene.update(.{ .attack = true, .aim = sim.v(0, 0, -1) }, area);
    for (0..60) |_| {
        if (scene.gas[0].remaining > 0) break;
        scene.update(.{}, area);
    }
    for (0..8) |_| scene.update(.{}, area);
    try capture(renderer, font, &scene, shot_morning, play, "caustic-pop.png", area);
    for (0..310) |_| scene.update(.{}, area);
    if (scene.foes[0].hp != 0 or scene.gas[0].remaining == 0) return error.MissingBloatBurst;
    try capture(renderer, font, &scene, shot_morning, play, "caustic-gas.png", area);
    scene = sim.Game.fresh(area);
    scene.clearFoes();
    scene.foes[0] = .spawn(.bloat, sim.v(-1.8, 0, scene.pos.z - 0.6));
    scene.foes[1] = .spawn(.bloat, sim.v(1.8, 0, scene.pos.z - 4.55));
    try capture(renderer, font, &scene, vision.midnight, play, "caustic-bloat-night.png", area);
}

fn captures(renderer: *lighting.Renderer, font: rl.Font, looks: Looks, area: *arena.Arena) !void {
    const play = playing(looks);
    try captureBloat(renderer, font, play, area);
    try checkSceneMaterials(renderer, area);
    try checkExploration(renderer, area);
    try checkCanopyFog(renderer, area);
    try checkCanopyOverRuin(renderer, area);
    try lighting.checkFoeLayers(renderer, area);
    try checkCoverVeil(renderer, area);
    var paused = sim.Game.fresh(area);
    paused.vision.reveal(paused.pos, area);
    try checkFrozenFrame(renderer, font, &paused, area);
    try checkLensEffects();
    try checkSlashExposure(renderer, font, area);
    try checkMovingShadows(renderer, looks, area);
    try capturePlayScenes(renderer, font, looks, play, area);
}

noinline fn capturePlayScenes(renderer: *lighting.Renderer, font: rl.Font, looks: Looks, play: menu.State, area: *arena.Arena) !void {
    const slime = try fixtureSpawn(.slime, area);
    var g = sim.Game.fresh(area);
    var scene = g;
    scene.stamina = 0;
    scene.update(.{ .attack = true }, area);
    try capture(renderer, font, &scene, shot_morning, play, "stamina-denied.png", area);
    scene = g;
    scene.update(.{ .toggle_lock = true }, area);
    for (0..45) |_| scene.update(.{ .move = sim.v(-1, 0, 0) }, area);
    try capture(renderer, font, &scene, shot_morning, play, "lock-on.png", area);
    scene = g;
    scene.update(.{ .attack = true, .aim = sim.v(1, 0, 0) }, area);
    while (scene.action == .swing and scene.actionProgress() < 0.43) scene.update(.{}, area);
    try capture(renderer, font, &scene, shot_morning, play, "slash.png", area);
    scene = g;
    scene.pos = sim.v(0, 0, 0);
    scene.foes[slime].pos = sim.v(4.84, 0, 0);
    try capture(renderer, font, &scene, vision.midnight, play, "lantern-edge-night.png", area);
    var explored = sim.Game.with(.{ .pos = try fixtureSpot(sim.v(1.4, 0, -4.6), area) }, area);
    explored.vision.reveal(sim.v(0, 0, -10), area);
    try capture(renderer, font, &explored, vision.midnight, play, "fog-of-war.png", area);
    var lens = play;
    lens.filter = .{};
    lens.filter.set(.depth_blur, 0.8);
    lens.filter.set(.bloom, 0.75);
    lens.filter.set(.vignette, 0.45);
    try capture(renderer, font, &scene, shot_afternoon, lens, "lens.png", area);
    scene = sim.Game.with(.{ .pos = try fixtureSpot(sim.v(6.8, 0, 2.2), area) }, area);
    for (0..18) |_| scene.update(.{ .move = sim.v(-0.55, 0, 0.75) }, area);
    try capture(renderer, font, &scene, shot_morning, play, "hero-in-game.png", area);
    scene = sim.Game.with(.{ .pos = try fixtureSpot(grove_view, area) }, area);
    scene.clearFoes();
    try capture(renderer, font, &scene, shot_morning, play, "grove.png", area);
    var edited = play;
    edited.looks.generators = .{
        .tree = .{ .branching = .opposite_pairs, .leaf_shape = .lobed, .arrangement = .opposite, .crown = .spreading },
        .grass = .{ .tuft = .clumps, .bend = .arching }, .snag = .{ .trunk = .leaning, .crown = .splintered },
    };
    try capture(renderer, font, &scene, shot_morning, edited, "grove-edited.png", area);
    scene = sim.Game.fresh(area);
    scene.clearFoes();
    const attacker = &scene.foes[0];
    attacker.* = .spawn(.pib, sim.v(1.2, 0, 2.5));
    attacker.state = .windup;
    attacker.timer = 0.22;
    attacker.face = sim.dirXZ(attacker.pos, scene.pos);
    const walker = &scene.foes[1];
    walker.* = .spawn(.pib, sim.v(-1.6, 0, 2.6));
    walker.stride = 0.9;
    walker.face = sim.v(0.6, 0, 0.8);
    try capture(renderer, font, &scene, shot_morning, play, "pib.png", area);
    scene = sim.Game.fresh(area);
    scene.clearFoes();
    scene.foes[0] = .spawn(.slime, sim.v(1.2, 0, 2.3));
    scene.foes[0].face = sim.dirXZ(scene.foes[0].pos, scene.pos);
    scene.foes[0].state = .windup;
    scene.foes[0].timer = 0.25;
    scene.foes[1] = .spawn(.slime_half, sim.v(-1.5, 0, 2.6));
    scene.foes[1].state = .chase;
    scene.foes[1].stride = 1.4;
    scene.foes[1].face = sim.v(0.6, 0, 0.8);
    scene.foes[2] = .spawn(.slime_quarter, sim.v(-0.4, 0, 1.7));
    scene.poison = 2;
    scene.poison_rate = 1;
    for (0..6) |_| scene.fx.burst(.spore, scene.foes[0].pos, sim.zero, 1, 0.2);
    scene.fx.burst(.goo, scene.foes[2].pos, sim.v(1, 0, 0), 6, 0.6);
    try capture(renderer, font, &scene, shot_morning, play, "slime.png", area);
    const arch = try firstRuin(.arch, false, area);
    scene = sim.Game.with(.{ .pos = sim.v(arch.x - arch.w + 0.3, 0, arch.z - arch.d - 0.45) }, area);
    scene.clearFoes();
    try capture(renderer, font, &scene, shot_morning, play, "hidden-hero.png", area);
    const broken_arch = try firstRuin(.arch, true, area);
    scene.pos = sim.v(broken_arch.x, 0, broken_arch.z + 2.5);
    try capture(renderer, font, &scene, vision.noon, play, "broken-arch.png", area);
    const trunk = try firstTree(false, area);
    scene.pos = sim.v(trunk.x, 0, trunk.z + 2.5);
    try capture(renderer, font, &scene, vision.noon, play, "trunk-blocker.png", area);
    try capture(renderer, font, &g, shot_morning, .{ .looks = looks }, "menu.png", area);
    inline for (comptime std.enums.values(retro.Filter)) |preset| {
        const suffix = switch (preset) {
            .original => "day",
            .game_boy => "game-boy",
            else => @tagName(preset),
        };
        try capture(renderer, font, &g, shot_morning, .{ .looks = looks, .screen = .playing, .filter = retro.Settings.fromPreset(preset) }, "filter-" ++ suffix ++ ".png", area);
    }
    try capture(renderer, font, &g, shot_night, .{ .looks = looks, .screen = .paused, .selected = .filter, .filter = retro.Settings.fromPreset(.crt) }, "pause.png", area);
    try capture(renderer, font, &g, shot_morning, .{ .looks = looks, .screen = .filters, .filter = retro.Settings.fromPreset(.default) }, "filters.png", area);
    try capture(renderer, font, &g, shot_night, .{ .looks = looks, .screen = .controls, .return_to = .paused }, "controls.png", area);
    try capture(renderer, font, &g, shot_night, play, "night.png", area);
    g.pos = sim.v(-0.5, 0, 0.9);
    g.foes[slime].pos = sim.v(0.5, 0, 0);
    const aim = sim.dirXZ(g.pos, g.foes[slime].pos);
    g.update(.{ .heavy = true, .aim = aim }, area);
    for (0..120) |_| {
        g.update(.{ .aim = aim }, area);
        if (g.foes[slime].hp < g.foes[slime].max_hp) break;
    }
    if (g.foes[slime].hp == g.foes[slime].max_hp) return error.HeavyCaptureMissed;
    for (0..5) |_| g.update(.{}, area);
    try capture(renderer, font, &g, shot_afternoon, play, "heavy-impact.png", area);

    g = sim.Game.fresh(area);
    g.pos = sim.v(-0.5, 0, 0.9);
    g.foes[slime].pos = sim.v(0.5, 0, 0);
    for (0..150) |_| {
        const incoming = g.foes[slime].state == .windup and g.foes[slime].timer < 0.08;
        g.update(.{ .aim = sim.dirXZ(g.pos, g.foes[slime].pos), .parry = incoming and g.action == .idle }, area);
        if (g.feedback == .parry) break;
    }
    if (g.feedback != .parry) return error.ParryCaptureMissed;
    for (0..9) |_| g.update(.{}, area);
    try capture(renderer, font, &g, shot_evening, play, "parry.png", area);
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

test "frozen menu frames reuse the scene across film edits and invalidate on scene changes" {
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
    const area = try arena.testArena();
    defer area.destroy();
    var d = Driver{};
    var g = sim.Game.fresh(area);
    d.advance(&g, sim.tick * 0.4, .{ .attack = true, .aim = sim.v(1, 0, 0) }, area);
    try std.testing.expectEqual(.idle, g.action);
    d.advance(&g, sim.tick * 0.7, .{}, area);
    try std.testing.expectEqual(.swing, g.action);
    try std.testing.expect(g.face.x > 0.99 and !d.pending.attack);
}
test {
    _ = @import("art.zig");
    _ = @import("bird.zig");
    _ = @import("bloat.zig");
    _ = @import("chest.zig");
    _ = @import("fx.zig");
    _ = @import("generation.zig");
    _ = @import("grove.zig");
    _ = @import("hero.zig");
    _ = @import("hero_motion.zig");
    _ = @import("hero_view.zig");
    _ = @import("masonry.zig");
    _ = @import("melee.zig");
    _ = @import("paper.zig");
    _ = @import("pib.zig");
    _ = @import("golem.zig");
    _ = @import("slime.zig");
    _ = @import("trunks.zig");
    _ = @import("vision.zig");
    _ = @import("wardrobe.zig");
    _ = @import("weather.zig");
    _ = @import("arena.zig");
    _ = @import("arena_navigation.zig");
    _ = @import("arena_sight.zig");
    _ = @import("world.zig");
    _ = @import("terrain.zig");
    _ = @import("jitter.zig");
    _ = @import("editor.zig");
    _ = @import("editor_look.zig");
    _ = @import("editor_view.zig");
    _ = @import("editor_panel.zig");
    _ = @import("game.zig");
    _ = @import("controls.zig");
    _ = @import("lighting.zig");
    _ = @import("menu.zig");
    _ = @import("retro.zig");
}

test "a later guard press leaves a buffered strike aimed at its target" {
    const area = try arena.testArena();
    defer area.destroy();
    var d = Driver{};
    var g = sim.Game.fresh(area);
    d.advance(&g, sim.tick * 0.3, .{ .attack = true, .aim = sim.v(1, 0, 0) }, area);
    d.advance(&g, sim.tick * 0.8, .{ .guard_pressed = true, .aim = sim.v(0, 0, -1) }, area);
    try std.testing.expectEqual(.swing, g.action);
    try std.testing.expect(g.face.x > 0.99);
}

test "an unaffordable strike stays queued toward its target while guarding elsewhere" {
    const area = try arena.testArena();
    defer area.destroy();
    var d = Driver{};
    var g = sim.Game.with(.{ .stamina = 0 }, area);
    d.advance(&g, sim.tick * 0.3, .{ .attack = true, .aim = sim.v(1, 0, 0) }, area);
    d.advance(&g, sim.tick * 0.8, .{ .guard_pressed = true, .aim = sim.v(0, 0, -1) }, area);
    try std.testing.expectEqual(.idle, g.action);
    try std.testing.expectEqual(.swing, g.queued);
    try std.testing.expect(g.queue_direction.x > 0.99 and g.guard and g.face.z < -0.99);
}

test "latest combat sample wins and simultaneous attacks keep simulation priority" {
    const area = try arena.testArena();
    defer area.destroy();
    var d = Driver{};
    var g = sim.Game.fresh(area);
    d.advance(&g, sim.tick * 0.3, .{ .roll = true, .move = sim.v(1, 0, 0) }, area);
    d.advance(&g, sim.tick * 0.8, .{ .heavy = true, .attack = true, .aim = sim.v(0, 0, -1) }, area);
    try std.testing.expectEqual(.heavy, g.action);
    try std.testing.expect(g.face.z < -0.99);
}

test "a stationary roll uses the target acquired in the same tick" {
    const area = try arena.testArena();
    defer area.destroy();
    var d = Driver{};
    var g = sim.Game.with(.{ .pos = sim.zero }, area);
    g.foes[0].pos = sim.v(2, 0, 0);
    d.advance(&g, sim.tick, .{ .toggle_lock = true, .roll = true }, area);
    try std.testing.expect(g.target == 0 and g.action == .roll and g.roll_heading.x > 0.99);
}

test "a sub-tick sideways dodge keeps its direction under lock" {
    const area = try arena.testArena();
    defer area.destroy();
    var d = Driver{};
    var g = sim.Game.with(.{ .target = 0 }, area);
    d.advance(&g, sim.tick * 0.4, .{ .roll = true, .move = sim.v(1, 0, 0) }, area);
    d.advance(&g, sim.tick * 0.7, .{}, area);
    try std.testing.expectEqual(.roll, g.action);
    try std.testing.expect(g.face.x > 0.99);
}
