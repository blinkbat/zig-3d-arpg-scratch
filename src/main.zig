const std = @import("std");
const rl = @import("raylib");
const controls = @import("controls.zig");
const hud = @import("hud.zig");
const lighting = @import("lighting.zig");
const menu = @import("menu.zig");
const Viewer = @import("hero_view.zig").Viewer;
const vision = @import("vision.zig");
const world = @import("world.zig");
const arena = @import("arena.zig");
const editor = @import("editor.zig");
const wardrobe = @import("wardrobe.zig");
const looks_store = @import("looks_store.zig");
const render_target = @import("render_target.zig");
const EditorSession = @import("editor_session.zig").Session;
const step = @import("driver.zig");
const Driver = step.Driver;
const freshGame = step.freshGame;
const play_view = @import("play_view.zig");
const cameraFor = play_view.cameraFor;
const draw = play_view.draw;
const FrozenFrame = play_view.FrozenFrame;
const SceneDraw = play_view.SceneDraw;
const shot = @import("shot.zig");
const bench = @import("bench.zig");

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
    var store = try looks_store.Store.init();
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
        .bench => return bench.run(&renderer, &viewer, font, looks, area),
        .ground_examples => return shot.captureGroundExamples(&renderer, &viewer, font, looks, area),
        .shot => return shot.run(&renderer, &viewer, font, looks, area),
    }
    rl.setExitKey(.null);
    rl.setWindowMinSize(@intFromFloat(menu.min_window.x), @intFromFloat(menu.min_window.y));
    rl.setTargetFPS(step.frames_per_second);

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
        const dt = std.math.clamp(rl.getFrameTime(), 0, step.max_frame_dt);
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

test {
    _ = @import("art.zig");
    _ = @import("ground_art.zig");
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
    _ = @import("looks_store.zig");
    _ = @import("weather.zig");
    _ = @import("arena.zig");
    _ = @import("arena_navigation.zig");
    _ = @import("arena_sight.zig");
    _ = @import("world.zig");
    _ = @import("terrain.zig");
    _ = @import("jitter.zig");
    _ = @import("editor.zig");
    _ = @import("editor_tool.zig");
    _ = @import("editor_look.zig");
    _ = @import("editor_view.zig");
    _ = @import("editor_panel.zig");
    _ = @import("game.zig");
    _ = @import("controls.zig");
    _ = @import("driver.zig");
    _ = @import("play_view.zig");
    _ = @import("editor_session.zig");
    _ = @import("lighting.zig");
    _ = @import("menu.zig");
    _ = @import("retro.zig");
}
