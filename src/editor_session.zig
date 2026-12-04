const std = @import("std");
const rl = @import("raylib");
const sim = @import("game.zig");
const controls = @import("controls.zig");
const hud = @import("hud.zig");
const lighting = @import("lighting.zig");
const retro = @import("retro.zig");
const Viewer = @import("hero_view.zig").Viewer;
const capture_image = @import("capture.zig");
const world = @import("world.zig");
const arena = @import("arena.zig");
const editor = @import("editor.zig");
const editor_tool = @import("editor_tool.zig");
const editor_input = @import("editor_input.zig");
const editor_view = @import("editor_view.zig");
const editor_panel = @import("editor_panel.zig");
const editor_look = @import("editor_look.zig");
const editor_ui = @import("editor_ui.zig");
const wardrobe = @import("wardrobe.zig");
const looks_store = @import("looks_store.zig");
const Looks = wardrobe.Looks;
const driver = @import("driver.zig");
const Driver = driver.Driver;
const primed = driver.primed;
const cameraFor = @import("play_view.zig").cameraFor;

test "saving only looks preserves the on-disk map, and discard restores the last map and name" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath(looks_store.asset_dir);
    var store = looks_store.Store{ .root = tmp.dir };
    var session = Session{ .editor = editor.Editor.init(tmp.dir) };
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

test "F5 refuses water, starts on edited ground, and Esc restores the editor and its undo" {
    const area = try arena.testArena();
    defer area.destroy();
    var session = Session{ .editor = editor.Editor.init(null) };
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
    var session = Session{ .editor = editor.Editor.init(null) };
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
    var store = looks_store.Store{ .root = tmp.dir };
    var saved = Looks{};
    var session = Session{ .editor = editor.Editor.init(tmp.dir) };
    defer session.deinit();
    const c = Session.Context{ .store = &store, .saved = &saved, .phase = 0, .renderer = undefined, .play_map = undefined, .viewer = undefined };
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

pub const Session = struct {
    editor: editor.Editor,
    tool: editor_tool.Tool = .{},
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

    pub fn deinit(s: *Session) void {
        s.saved_map.deinit();
        s.editor.deinit();
        s.tool.deinit();
        s.panel.deinit();
        s.view.deinit();
    }

    pub fn enter(s: *Session, map: *const world.World, name: []const u8, renderer: *lighting.Renderer, saved: Looks, area: *arena.Arena) !void {
        if (!s.started) {
            s.editor.reset(try map.clone(), name);
            try s.rememberMap();
            s.draft = saved;
            s.started = true;
        }
        try s.view.adopt(&s.editor, renderer, area);
    }

    fn unsaved(s: *const Session, saved: Looks) bool {
        return s.editor.dirty or !std.meta.eql(s.draft, saved);
    }

    // Back to play on the map as last saved; unsaved edits were saved or discarded by the prompt.
    // False when the edited map can't be played, which leaves the editor open with the reason.
    fn leave(s: *Session, play_map: *world.World, renderer: *lighting.Renderer, area: *arena.Arena) !bool {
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

    fn flushEditor(s: *Session, renderer: *lighting.Renderer, area: *arena.Arena) bool {
        s.view.flush(&s.editor, renderer, s.draft.generators, area) catch |err| {
            s.editor.say("Can't finish the map: {s}", .{@errorName(err)});
            return false;
        };
        return true;
    }

    fn handToPlay(s: *Session, renderer: *lighting.Renderer, area: *arena.Arena) void {
        renderer.dropCachedShadows();
        area.applyTrunks(s.draft.generators);
        renderer.scene = null;
        s.look.setIsolated(false);
    }

    fn rememberMap(s: *Session) !void {
        const next = try s.editor.map.clone();
        s.saved_map.deinit();
        s.saved_map = next;
        s.saved_name = s.editor.name;
    }

    fn discard(s: *Session, saved: Looks) !void {
        s.editor.reset(try s.saved_map.clone(), s.saved_name.constSlice());
        s.draft = saved;
    }

    fn save(s: *Session, store: *looks_store.Store, saved: *Looks, request: editor_panel.Save) !bool {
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

    fn startPlaytest(s: *Session, renderer: *lighting.Renderer, phase: f32, area: *arena.Arena) !void {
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

    fn endPlaytest(s: *Session, renderer: *lighting.Renderer, dt: f32, area: *arena.Arena) !void {
        try area.loadEditor(&s.editor.map);
        renderer.dropCachedShadows();
        s.playtest = null;
        try s.view.frame(&s.editor, renderer, s.draft, dt, area);
    }

    pub fn openFixture(s: *Session, renderer: *lighting.Renderer, looks: Looks, kind: world.Kind, area: *arena.Arena) !world.Placement {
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

    pub fn drawFixture(s: *Session, renderer: *lighting.Renderer, viewer: *Viewer, font: rl.Font, area: *arena.Arena) !void {
        try s.view.frame(&s.editor, renderer, s.draft, driver.frame_dt, area);
        try s.draw(renderer, viewer, font, &.{}, false, area);
    }

    pub fn shootFixture(s: *Session, renderer: *lighting.Renderer, viewer: *Viewer, font: rl.Font, area: *arena.Arena, comptime name: []const u8) !void {
        rl.beginDrawing();
        defer rl.endDrawing();
        try s.drawFixture(renderer, viewer, font, area);
        try capture_image.saveScreen(name);
    }

    pub fn followSelection(s: *Session) void {
        const first = s.editor.lead() orelse return;
        if (first == editor.start_id) return s.look.selectModel(.hero);
        const p = s.editor.map.get(first) orelse return;
        s.look.selectModel(.of(p.kind));
    }

    pub fn update(s: *Session, renderer: *lighting.Renderer, store: *looks_store.Store, saved: *Looks, viewer: *Viewer, size: rl.Vector2, dt: f32, phase: f32, frame: controls.Frame, filter: *const retro.Settings, play_map: *world.World, area: *arena.Arena) !bool {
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
            const in = editor_input.Input.sample(s.editor.orbit.camera(), if (s.view.preview) filter.* else .{}, s.panel.overUi(view, rl.getMousePosition()), arrows_taken, dt);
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

    fn isolate(s: *Session, viewer: *Viewer) !void {
        try s.tool.finishGesture(&s.editor);
        try s.look.settle(&s.editor);
        s.panel.gauge = null;
        s.panel.tab = .look;
        s.look.setIsolated(true);
        viewer.reset(s.look.clip);
    }

    const Context = struct { renderer: *lighting.Renderer, store: *looks_store.Store, saved: *Looks, phase: f32, play_map: *world.World, viewer: *Viewer };

    fn handle(s: *Session, request: editor_panel.Request, c: Context, area: *arena.Arena) !bool {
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

    fn proceed(s: *Session, destination: editor_panel.Destination, c: Context, area: *arena.Arena) !bool {
        if (destination == .leave) return s.leave(c.play_map, c.renderer, area);
        s.panel.chooseMap(&s.editor, destination);
        return false;
    }

    pub fn draw(s: *Session, renderer: *lighting.Renderer, viewer: *Viewer, font: rl.Font, settings: *const retro.Settings, pad: bool, area: *arena.Arena) !void {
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
        const s: *const Session = @ptrCast(@alignCast(ctx));
        editor_view.drawOverlays(&s.view, &s.editor, &s.tool);
    }
};
