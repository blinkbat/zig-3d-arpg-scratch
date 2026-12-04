const std = @import("std");
const rl = @import("raylib");
const sim = @import("game.zig");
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
const wardrobe = @import("wardrobe.zig");
const Looks = wardrobe.Looks;
const render_target = @import("render_target.zig");
const EditorSession = @import("editor_session.zig").Session;
const driver = @import("driver.zig");
const frame_dt = driver.frame_dt;
const primed = driver.primed;
const play_view = @import("play_view.zig");
const cameraFor = play_view.cameraFor;
const draw = play_view.draw;
const playing = play_view.playing;
const SceneDraw = play_view.SceneDraw;

const shot_morning: f32 = 0.18;
const shot_night: f32 = 0.77;
const shot_afternoon: f32 = 0.43;
const shot_evening: f32 = 0.69;
pub const grove_spot = sim.v(-11, 0, 9);
const terrain_spot = sim.v(-4, 0, 1);
const grove_view = sim.v(grove_spot.x, 0, grove_spot.z + 0.4);

// Bench and capture spots are hand-placed on the loaded fixture's open floor.
pub fn fixtureSpot(at: sim.V, area: *arena.Arena) !sim.V {
    const open = area.playtestStart(at) orelse return error.FixtureSpotBlocked;
    if (!std.meta.eql(open, at)) return error.FixtureSpotBlocked;
    return at;
}

pub fn run(renderer: *lighting.Renderer, viewer: *Viewer, font: rl.Font, looks: Looks, area: *arena.Arena) !void {
    try capture_image.prepare();
    try captureSoulGrove(renderer, font, looks, area);
    try captureChests(renderer, viewer, font, looks, area);
    try captureTreePreview(renderer, looks, area);
    try captureBrazier(renderer, looks, area);
    try captureTorches(renderer, looks, area);
    try captureGolem(renderer, looks, area);
    try captureBirds(renderer, font, looks, area);
    try captureTerrain(renderer, font, looks, area);
    try captures(renderer, font, looks, area);
    try captureEditors(viewer, font, looks);
    try captureGenerators(viewer, font, looks);
    try captureMapEditor(renderer, viewer, font, looks, area);
    try viewer.captureSheet(font, looks);
    return viewer.captureMotion(font, looks);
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
}

// Every cover in turn, in blocks of 1.5 by 1 m, so each borders the others and the fixture's steps.
fn paintCoverBlocks(map: *world.World) void {
    const covers = std.enums.values(arena.terrain.Cover);
    for (&map.terrain.cover, 0..) |*cover, c| {
        const at = arena.terrain.center(c);
        cover.* = covers[@intFromFloat(@mod(@floor(at[0] / 1.5) + 3 * @floor(at[1]), @as(f32, @floatFromInt(covers.len))))];
    }
}

pub fn captureGroundExamples(renderer: *lighting.Renderer, viewer: *Viewer, font: rl.Font, looks: Looks, area: *arena.Arena) !void {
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
