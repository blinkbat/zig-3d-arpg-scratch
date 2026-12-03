const std = @import("std");
const rl = @import("raylib");
const world = @import("world.zig");
const arena = @import("arena.zig");
const art = @import("art.zig");
const grove = @import("grove.zig");
const paper = @import("paper.zig");
const sim = @import("game.zig");
const lighting = @import("lighting.zig");
const retro = @import("retro.zig");
const gen = @import("generation.zig");
const wardrobe = @import("wardrobe.zig");
const editor = @import("editor.zig");
const ui = @import("editor_ui.zig");
const jitter = @import("jitter.zig");
const Placement = world.Placement;
const V = rl.Vector3;
const v = V.init;
const gl = rl.gl;
const gpa = std.heap.page_allocator;

pub const bake_delay: f32 = 0.25;
pub const day_phase: f32 = 0.3;

const Key = struct {
    kind: world.Kind,
    seed: u64,
    shape: world.Shape = .{},
    recipe: u64 = 0,
    style: ?gen.Style = null,
    fitting: wardrobe.Fitting = .{},

    fn of(p: Placement, batch: *Collection) Key {
        var k = Key{ .kind = p.kind, .seed = p.seed, .style = p.style, .fitting = arena.cuts().fitting(p) };
        if (p.kind.ruin()) {
            k.shape = p.shape;
        } else if (wardrobe.Model.of(p.kind).generator()) |generator| k.recipe = batch.recipeHash(generator);
        return k;
    }
};

const Collection = struct {
    recipes: gen.Recipes,
    hashes: std.EnumArray(gen.Kind, ?u64) = .initFill(null),
    specimens_used: usize = 0,
    spawns: std.BoundedArray(arena.Spawn, sim.foe_slots) = .{},

    fn recipeHash(c: *Collection, generator: gen.Kind) u64 {
        const cached = c.hashes.getPtr(generator);
        if (cached.*) |hash| return hash;
        var h = std.hash.Wyhash.init(@intFromEnum(generator));
        switch (generator) {
            inline else => |tag| std.hash.autoHash(&h, @field(c.recipes, @tagName(tag))),
        }
        cached.* = h.final();
        return cached.*.?;
    }
};

const KeyContext = struct {
    pub fn hash(_: KeyContext, k: Key) u64 {
        var h = std.hash.Wyhash.init(0);
        std.hash.autoHash(&h, k.kind);
        std.hash.autoHash(&h, k.seed);
        std.hash.autoHash(&h, k.recipe);
        std.hash.autoHash(&h, k.style);
        std.hash.autoHash(&h, k.fitting);
        inline for (std.meta.fields(world.Shape)) |f| {
            const value = @field(k.shape, f.name);
            // `autoHash` refuses floats; adding zero folds -0 into 0 so equal shapes hash alike.
            if (@typeInfo(f.type) == .float) std.hash.autoHash(&h, @as(std.meta.Int(.unsigned, @bitSizeOf(f.type)), @bitCast(value + 0))) else std.hash.autoHash(&h, value);
        }
        return h.final();
    }
    pub fn eql(_: KeyContext, a: Key, b: Key) bool {
        return std.meta.eql(a, b);
    }
};

// A change in ground height moves both baked meshes and the fixtures used for lighting.
fn seatHash(e: *const editor.Editor) u64 {
    var h = std.hash.Wyhash.init(1);
    for (e.map.placements.items) |p| {
        if (!grove.baked(p.kind) and !p.kind.fixture()) continue;
        std.hash.autoHash(&h, p.id);
        std.hash.autoHash(&h, @as(u32, @bitCast(e.ground.rise(p.x, p.z))));
    }
    return h.final();
}

// The batch is held by value: a later `specimens.put` in the same pass may rehash the map.
const Draw = struct { batch: grove.Batch, matrix: rl.Matrix, casts_shadow: bool };
const Caster = struct { vao: u32, matrix: rl.Matrix };
const Specimen = struct { batch: grove.Batch, used: u64 };
const CollectionInputs = struct { revision: editor.SceneRevision, ghost: ?Placement, recipes: gen.Recipes };
const max_specimens = 512;

const Bake = struct {
    map: world.World,
    recipes: gen.Recipes,
    cuts: wardrobe.Cuts,
    stamp: u64,
    ground_serial: u32,
    result: ?grove.Mesh = null,
    done: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,

    fn run(b: *Bake) void {
        b.result = grove.Mesh.generate(&b.map, b.recipes, &b.cuts) catch null;
        b.done.store(true, .release);
    }

    fn wait(b: *Bake) void {
        if (b.thread) |t| t.join();
        b.thread = null;
    }
};

pub const View = struct {
    // Ids edited since the last bake, with the edit stamp that made them live.
    live: std.AutoArrayHashMapUnmanaged(u32, u64) = .{},
    stamp: u64 = 0,
    specimens: std.HashMapUnmanaged(Key, Specimen, KeyContext, 80) = .{},
    collected: u64 = 0,
    last_collection: ?CollectionInputs = null,
    draws: std.ArrayListUnmanaged(Draw) = .{},
    casters: std.ArrayListUnmanaged(Caster) = .{},
    sweep_at: usize = max_specimens,
    live_moved: bool = false,
    gates: std.BoundedArray(arena.Gate, arena.max_drawn_gates) = .{},
    braziers: std.BoundedArray(arena.Brazier, arena.max_drawn_braziers) = .{},
    fixture_ghost: ?Placement = null,
    bake: ?*Bake = null,
    since_edit: f32 = 0,
    stale: bool = false,
    preview: bool = false,
    game: sim.Game = .{},
    revealed: bool = false,
    bakes: usize = 0,
    recipes: gen.Recipes = .{},
    ground_serial: u32 = 0,
    map_serial: u32 = 0,
    seats: u64 = 0,

    fn markStale(view: *View) void {
        view.stale = true;
        view.since_edit = 0;
    }

    fn dropBake(view: *View) void {
        const b = view.bake orelse return;
        b.wait();
        if (b.result) |*m| m.deinit();
        b.map.deinit();
        gpa.destroy(b);
        view.bake = null;
    }

    pub fn deinit(view: *View) void {
        view.dropBake();
        view.dropSpecimens();
        view.specimens.deinit(gpa);
        view.live.deinit(gpa);
        view.draws.deinit(gpa);
        view.casters.deinit(gpa);
    }

    fn dropSpecimens(view: *View) void {
        var it = view.specimens.valueIterator();
        while (it.next()) |s| s.batch.deinit();
        view.specimens.clearRetainingCapacity();
    }

    fn dropStaleSpecimens(view: *View) void {
        var stale = std.ArrayListUnmanaged(Key){};
        defer stale.deinit(gpa);
        var it = view.specimens.iterator();
        while (it.next()) |entry| if (entry.value_ptr.used + 1 < view.collected) stale.append(gpa, entry.key_ptr.*) catch return;
        for (stale.items) |key| if (view.specimens.fetchRemove(key)) |gone| gone.value.batch.deinit();
    }

    fn specimen(view: *View, p: Placement, c: *Collection) !grove.Batch {
        const key = Key.of(p, c);
        if (view.specimens.getPtr(key)) |s| {
            if (s.used != view.collected) c.specimens_used += 1;
            s.used = view.collected;
            return s.batch;
        }
        var batch = grove.Batch{ .vertices = try grove.localVertices(p, c.recipes, arena.cuts().fitting(p)), .items = &.{} };
        errdefer batch.deinit();
        batch.items = try gpa.alloc(grove.Item, 1);
        batch.items[0] = .{ .center = v(0, 0, 0), .radius = 0, .first = 0, .count = @intCast(batch.vertices.len) };
        try batch.upload();
        try view.specimens.put(gpa, key, .{ .batch = batch, .used = view.collected });
        c.specimens_used += 1;
        return batch;
    }

    // The renderer already holds the baked grove for this map.
    pub fn adopt(view: *View, e: *editor.Editor, renderer: *lighting.Renderer) !void {
        try renderer.loadEditorArena(&e.map);
        view.last_collection = null;
        view.map_serial = e.map_serial;
        view.recipes = renderer.grove.recipes;
        view.live.clearRetainingCapacity();
        view.stale = false;
        e.changes.clearRetainingCapacity();
        e.floor_changed = false;
        _ = e.groundNow();
        view.ground_serial = e.ground_serial;
        view.seats = seatHash(e);
    }

    fn sync(view: *View, e: *editor.Editor, renderer: *lighting.Renderer) !void {
        if (e.map_serial != view.map_serial) {
            view.dropBake();
            try arena.syncCuts(e.map.placements.items);
            try renderer.grove.rebuild(&e.map, arena.cuts());
            try view.adopt(e, renderer);
        }
        var it = e.changes.iterator();
        var shadows_moved = e.floor_changed;
        var went_live = false;
        while (it.next()) |entry| {
            const id = entry.key_ptr.*;
            const kind = entry.value_ptr.*;
            if (kind.foe()) continue;
            view.stamp += 1;
            const slot = try view.live.getOrPut(gpa, id);
            slot.value_ptr.* = view.stamp;
            // A live id is already hidden in the current bake; the cached sun and lantern depth still holds
            // the baked copy once, and gates and braziers draw into it directly on every move.
            if (!slot.found_existing) {
                went_live = true;
                if (grove.baked(kind) and grove.castsShadow(kind)) shadows_moved = true;
            }
            if (kind.fixture()) shadows_moved = true;
            view.markStale();
        }
        e.changes.clearRetainingCapacity();
        if (went_live) renderer.grove.hide(&view.live);
        // New ground under baked objects re-seats them on the next bake; a stroke that moves none of them needs none.
        if (view.groundChanged(e, &renderer.grove)) shadows_moved = true;
        if (e.floor_changed) {
            e.floor_changed = false;
            view.markStale();
        }
        if (view.fixtureGhostMoved(e.ghost)) shadows_moved = true;
        if (shadows_moved) {
            renderer.dropCachedShadows();
        }
    }

    fn groundChanged(view: *View, e: *editor.Editor, baked: *const grove.Mesh) bool {
        const ground = e.groundNow();
        if (e.ground_serial == view.ground_serial) return false;
        view.ground_serial = e.ground_serial;
        const seats = seatHash(e);
        // While a bake runs, the drawn grove predates it; its swap checks the footings against the ground then.
        if (seats != view.seats or (!view.stale and view.bake == null and baked.footingMoved(ground))) {
            view.seats = seats;
            view.markStale();
        }
        return true;
    }

    fn fixtureGhostMoved(view: *View, ghost: ?Placement) bool {
        const fixture = if (ghost != null and ghost.?.kind.fixture()) ghost else null;
        const moved = !std.meta.eql(view.fixture_ghost, fixture);
        view.fixture_ghost = fixture;
        return moved;
    }

    fn startBake(view: *View, e: *const editor.Editor, recipes: gen.Recipes) !void {
        try arena.syncCuts(e.map.placements.items);
        const b = try gpa.create(Bake);
        errdefer gpa.destroy(b);
        b.* = .{ .map = try e.map.clone(), .recipes = recipes, .cuts = arena.cuts().*, .stamp = view.stamp, .ground_serial = e.ground_serial };
        errdefer b.map.deinit();
        b.thread = try std.Thread.spawn(.{}, Bake.run, .{b});
        view.bake = b;
        view.seats = seatHash(e);
        view.stale = false;
    }

    // Swaps a finished bake in; anything edited after the bake started stays live.
    fn finishBake(view: *View, e: *editor.Editor, renderer: *lighting.Renderer) !void {
        const b = view.bake orelse return;
        if (!b.done.load(.acquire)) return;
        b.wait();
        view.bake = null;
        defer {
            b.map.deinit();
            gpa.destroy(b);
        }
        var mesh = b.result orelse {
            view.markStale();
            return;
        };
        errdefer mesh.deinit();
        try mesh.upload();
        try renderer.loadEditorArena(&b.map);
        renderer.grove.deinit();
        renderer.grove = mesh;
        var i: usize = 0;
        while (i < view.live.count()) {
            if (view.live.values()[i] <= b.stamp) {
                view.live.swapRemoveAt(i);
            } else i += 1;
        }
        renderer.grove.hide(&view.live);
        view.bakes += 1;
        view.last_collection = null;
        const ground = e.groundNow();
        if (e.ground_serial != b.ground_serial and !view.stale and renderer.grove.footingMoved(ground)) view.markStale();
    }

    pub fn flush(view: *View, e: *editor.Editor, renderer: *lighting.Renderer, recipes: gen.Recipes) !void {
        try view.sync(e, renderer);
        if (view.bake) |b| {
            b.wait();
            try view.finishBake(e, renderer);
        }
        if (view.stale or view.live.count() > 0 or !std.meta.eql(renderer.grove.recipes, recipes)) {
            try view.startBake(e, recipes);
            view.bake.?.wait();
            try view.finishBake(e, renderer);
            if (view.stale) return error.BakeFailed;
        }
    }

    pub fn frame(view: *View, e: *editor.Editor, renderer: *lighting.Renderer, looks: wardrobe.Looks, dt: f32) !void {
        try view.sync(e, renderer);
        if (!std.meta.eql(view.recipes, looks.generators)) {
            view.recipes = looks.generators;
            view.markStale();
        }
        view.since_edit += dt;
        try view.finishBake(e, renderer);
        const behind = !std.meta.eql(renderer.grove.recipes, looks.generators);
        if ((view.stale or behind) and view.bake == null and view.since_edit >= bake_delay and e.gesture == null) try view.startBake(e, looks.generators);
        try view.collect(e, looks.generators);
        renderer.scene = .{
            .props = .{ .gates = view.gates.constSlice(), .braziers = view.braziers.constSlice(), .ground = &e.ground, .cull = false },
            .live = .{ .ctx = view, .draw = drawLive },
            .moved = view.live_moved,
        };
    }

    // The cached sun map already holds last frame's live casters, so it only redraws when they change.
    fn trackCasters(view: *View) !void {
        var n: usize = 0;
        for (view.draws.items) |d| {
            if (!d.casts_shadow) continue;
            const caster = Caster{ .vao = d.batch.vao(), .matrix = d.matrix };
            if (n == view.casters.items.len) {
                try view.casters.append(gpa, caster);
                view.live_moved = true;
            } else if (!std.meta.eql(caster, view.casters.items[n])) {
                view.casters.items[n] = caster;
                view.live_moved = true;
            }
            n += 1;
        }
        if (view.casters.items.len > n) {
            view.casters.shrinkRetainingCapacity(n);
            view.live_moved = true;
        }
    }

    fn collect(view: *View, e: *const editor.Editor, recipes: gen.Recipes) !void {
        const inputs = CollectionInputs{ .revision = e.sceneRevision(), .ghost = e.ghost, .recipes = recipes };
        if (view.last_collection) |previous| {
            if (std.meta.eql(inputs, previous)) return;
        }
        view.last_collection = null;
        try arena.syncCuts(e.map.placements.items);
        view.draws.clearRetainingCapacity();
        view.collected += 1;
        view.gates = .{};
        view.braziers = .{};
        view.game.birds = .{};
        var c = Collection{ .recipes = recipes };
        for (e.map.placements.items) |p| try view.collectOne(p, &e.ground, &c);
        if (e.ghost) |p| try view.collectOne(p, &e.ground, &c);
        view.trimSpecimens(c.specimens_used);
        view.pose(e, c.spawns.constSlice());
        try view.trackCasters();
        if (view.specimens.count() < max_specimens or view.specimens.count() == c.specimens_used) view.last_collection = inputs;
    }

    fn trimSpecimens(view: *View, active: usize) void {
        const count = view.specimens.count();
        if (count < max_specimens or count == active) return;
        if (count < view.sweep_at and view.collected % 60 != 0) return;
        view.dropStaleSpecimens();
        view.sweep_at = @max(max_specimens, view.specimens.count() + max_specimens / 4);
    }

    fn collectOne(view: *View, p: Placement, ground: *const arena.terrain.Ground, c: *Collection) !void {
        const fitting = arena.cuts().fitting(p);
        switch (p.kind) {
            .bird => view.game.birds.append(sim.Bird.spawn(ground.seat(p), fitting)) catch {},
            .gate => view.gates.append(arena.fitted(arena.gateOf(ground.seat(p)), fitting)) catch {},
            .brazier => view.braziers.append(arena.fitted(arena.brazierOf(ground.seat(p)), fitting)) catch {},
            else => if (p.kind.foe()) {
                c.spawns.append(arena.fitted(arena.spawnOf(ground.seat(p)), fitting)) catch {};
            } else if (grove.baked(p.kind) and (p.id == world.unplaced_id or view.live.contains(p.id)))
                try view.draws.append(gpa, .{ .batch = try view.specimen(p, c), .matrix = grove.matrixOf(ground.seat(p)), .casts_shadow = grove.castsShadow(p.kind) }),
        }
    }

    fn pose(view: *View, e: *const editor.Editor, spawns: []const arena.Spawn) void {
        const g = &view.game;
        if (!view.revealed) {
            g.vision.revealAll();
            view.revealed = true;
        }
        g.pos = e.startPosition();
        g.face = sim.facingOf(e.map.start.yaw);
        g.placeFoes(spawns);
    }

    pub fn draw(view: *View, renderer: *lighting.Renderer, camera: rl.Camera3D, looks: wardrobe.Looks, settings: *const retro.Settings, time: f32) !void {
        const off = retro.Settings{};
        view.game.time = time;
        try renderer.draw(&view.game, camera, day_phase, if (view.preview) settings else &off, time, looks);
        view.live_moved = false;
    }
};

fn drawLive(ctx: *const anyopaque, shader: rl.Shader, pass: art.Pass, model: i32) void {
    const view: *const View = @ptrCast(@alignCast(ctx));
    if (view.draws.items.len == 0) return;
    const view_projection = paper.beginVertexArrays(shader, gl.rlGetTextureIdDefault());
    defer paper.endVertexArrays();
    const mvp_location = shader.locs[@intFromEnum(rl.ShaderLocationIndex.matrix_mvp)];
    for (view.draws.items) |d| {
        if (pass == .sun and !d.casts_shadow) continue;
        if (model >= 0) {
            gl.rlSetUniformMatrix(model, d.matrix);
        } else gl.rlSetUniformMatrix(mvp_location, rl.math.matrixMultiply(d.matrix, view_projection));
        d.batch.drawAll();
    }
    if (model >= 0) gl.rlSetUniformMatrix(model, rl.math.matrixIdentity());
}

pub fn drawOverlays(e: *const editor.Editor, tool: *const editor.Tool, camera: rl.Camera3D) void {
    rl.beginMode3D(camera);
    defer rl.endMode3D();
    for (e.selection.items) |id| {
        const p = e.map.at(id) orelse continue;
        outline(e, p, ui.chosen);
    }
    if (tool.hover) |id| if (!e.selected(id)) if (e.map.at(id)) |p| {
        outline(e, p, ui.hover_ring);
    };
    if (e.armed.paints()) if (tool.cursor) |c| ring(on(e, c.x, c.z), if (e.armed == .water) arena.terrain.cell / 2 else e.brush.radius, if (e.armed == .water) ui.water_blue else ui.ghost_white);
    const marker = on(e, e.map.start.x, e.map.start.z);
    const marker_color = if (e.selected(editor.start_id)) ui.chosen else ui.water_blue;
    ring(marker, 0.55, marker_color);
    const facing = sim.facingOf(e.map.start.yaw);
    rl.drawLine3D(marker, v(marker.x + facing.x * 0.9, marker.y, marker.z + facing.z * 0.9), marker_color);
    if (e.ghost) |g| outline(e, g, if (e.ghost_state == .ok) ui.ghost_white else ui.refused);
    const hx = e.map.halfX();
    const hz = e.map.halfZ();
    // The floor's outline runs over the ground along its rim.
    const corners = [_][2]f32{ .{ -hx, -hz }, .{ hx, -hz }, .{ hx, hz }, .{ -hx, hz } };
    for (corners, 0..) |a, i| {
        const b = corners[(i + 1) % corners.len];
        const steps: usize = if (e.ground.flat) 1 else @intFromFloat(@ceil(@max(@abs(b[0] - a[0]), @abs(b[1] - a[1])) / (arena.terrain.cell / 2)));
        var last = on(e, a[0] * 0.9999, a[1] * 0.9999);
        for (1..steps + 1) |k| {
            const t = @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(steps));
            const next = on(e, std.math.lerp(a[0], b[0], t) * 0.9999, std.math.lerp(a[1], b[1], t) * 0.9999);
            rl.drawLine3D(last, next, ui.floor_edge);
            last = next;
        }
    }
}

test "a generator rule change marks only that model's specimens dirty" {
    const kinds = [_]world.Kind{ .tree, .snag, .grass, .arch, .brazier };
    for ([_]gen.Kind{ .tree, .snag, .grass }) |changed| {
        var recipes = gen.Recipes{};
        recipes.step(changed, 0, true);
        var original = Collection{ .recipes = .{} };
        var edited = Collection{ .recipes = recipes };
        for (kinds) |kind| {
            const p = Placement{ .kind = kind, .x = 0, .z = 0, .seed = 7, .shape = .{ .w = 1.7, .d = 0.46, .top = 3.1 } };
            const same = std.meta.eql(Key.of(p, &original), Key.of(p, &edited));
            try std.testing.expectEqual(wardrobe.Model.of(kind).generator() != changed, same);
        }
    }
}

test "a tree's own style gives it its own specimen" {
    var c = Collection{ .recipes = .{} };
    const plain = Placement{ .kind = .tree, .x = 0, .z = 0, .seed = 7 };
    var styled = plain;
    styled.style = .{ .tree = .{ .crown = .weeping } };
    try std.testing.expect(!KeyContext.eql(.{}, Key.of(plain, &c), Key.of(styled, &c)));
    try std.testing.expect(KeyContext.hash(.{}, Key.of(plain, &c)) != KeyContext.hash(.{}, Key.of(styled, &c)));
}

test "moving the hero start and placing a foe updates the posed actors without a grove bake" {
    var e = editor.Editor{};
    defer e.deinit();
    var view = View{};
    defer view.deinit();
    _ = e.groundNow();
    view.ground_serial = e.ground_serial;
    try e.placeStart(3, 4);
    _ = try e.place(.{ .kind = .pib, .x = 1, .z = 2 });
    var renderer: lighting.Renderer = undefined;
    try view.sync(&e, &renderer);
    try view.collect(&e, .{});
    try std.testing.expect(!view.stale and view.live.count() == 0);
    try std.testing.expectEqual(v(3, 0, 4), view.game.pos);
    try std.testing.expectEqual(v(1, 0, 2), view.game.foes[0].pos);
    try view.collect(&e, .{});
    try std.testing.expectEqual(@as(u64, 1), view.collected);
    e.ghost = .{ .kind = .pib, .x = 2, .z = 3 };
    try view.collect(&e, .{});
    try std.testing.expectEqual(v(2, 0, 3), view.game.foes[1].pos);
    e.ghost = null;
    e.moveStart(-2, 1);
    try view.collect(&e, .{});
    try std.testing.expectEqual(v(-2, 0, 1), view.game.pos);
    try std.testing.expectEqual(@as(u8, 0), view.game.foes[1].hp);
    e.paint(-2, 1, false);
    _ = e.groundNow();
    try view.collect(&e, .{});
    try std.testing.expectEqual(arena.terrain.step, view.game.pos.y);
}

test "fixture ghosts invalidate cached shadows when placed, moved or removed" {
    var view = View{};
    for ([_]world.Kind{ .gate, .brazier }) |kind| {
        var ghost = Placement{ .kind = kind, .x = 1, .z = 2 };
        try std.testing.expect(view.fixtureGhostMoved(ghost));
        try std.testing.expect(!view.fixtureGhostMoved(ghost));
        ghost.x += 1;
        try std.testing.expect(view.fixtureGhostMoved(ghost));
        try std.testing.expect(view.fixtureGhostMoved(null));
        try std.testing.expect(!view.fixtureGhostMoved(null));
    }
    try std.testing.expect(!view.fixtureGhostMoved(.{ .kind = .tree, .x = 1, .z = 2 }));
}

test "terrain edits compare object heights and plant footings to the latest bake" {
    var e = editor.Editor{};
    defer e.deinit();
    var view = View{};
    defer view.deinit();
    e.brush.radius = 0.25;
    e.paint(2.25, 0.25, false);
    var bare = try grove.Mesh.generate(&e.map, .{}, &.{});
    defer bare.deinit();
    const id = try e.place(.{ .kind = .tree, .x = 0.25, .z = 0.25 });
    try std.testing.expect(view.groundChanged(&e, &bare));
    const flat = view.seats;
    e.map.get(id).?.x = 2.25;
    try view.startBake(&e, .{});
    var baked = try grove.Mesh.generate(&e.map, .{}, &.{});
    defer baked.deinit();
    try std.testing.expect(flat != view.seats and !view.stale);
    e.paint(-15.25, 0.25, false);
    try std.testing.expect(view.groundChanged(&e, &baked) and !view.stale);
    e.paint(4.25, 0.25, false);
    try std.testing.expect(view.groundChanged(&e, &baked) and !view.stale);
    view.dropBake();
    e.paint(4.25, 0.25, true);
    try std.testing.expect(view.groundChanged(&e, &baked) and !view.stale);
    e.paint(4.25, 0.25, false);
    try std.testing.expect(view.groundChanged(&e, &baked) and view.stale);
    try std.testing.expectEqual(seatHash(&e), view.seats);
    view.stale = false;
    e.paint(2.25, 0.25, true);
    try std.testing.expect(view.groundChanged(&e, &baked) and view.stale);
    try std.testing.expectEqual(flat, view.seats);
}

test "moving grass leaves live shadow maps cached while caster additions and removals invalidate them" {
    var view = View{};
    defer view.deinit();
    const draw = Draw{ .batch = .{ .items = &.{}, .vertices = &.{} }, .matrix = rl.math.matrixIdentity(), .casts_shadow = false };
    try view.draws.append(gpa, draw);
    try view.trackCasters();
    try std.testing.expect(!view.live_moved);
    view.draws.items[0].casts_shadow = true;
    try view.trackCasters();
    try std.testing.expect(view.live_moved);
    view.live_moved = false;
    try view.draws.append(gpa, draw);
    view.draws.items[1].matrix.m12 = 5;
    try view.trackCasters();
    try std.testing.expect(!view.live_moved);
    view.draws.items[0].casts_shadow = false;
    try view.trackCasters();
    try std.testing.expect(view.live_moved);
}

test "an idle specimen cache retains active entries and eventually frees entries from the previous frame" {
    var view = View{ .collected = 2 };
    defer view.deinit();
    var c = Collection{ .recipes = .{} };
    for (0..max_specimens) |i| {
        const key = Key.of(.{ .kind = .grass, .seed = i, .x = 0, .z = 0 }, &c);
        try view.specimens.put(gpa, key, .{ .batch = .{ .items = &.{}, .vertices = &.{} }, .used = view.collected });
    }
    view.trimSpecimens(max_specimens);
    try std.testing.expectEqual(@as(usize, max_specimens), view.sweep_at);
    view.collected += 1;
    view.trimSpecimens(0);
    try std.testing.expectEqual(@as(usize, max_specimens), view.specimens.count());
    try std.testing.expect(view.sweep_at > max_specimens);
    view.collected = 60;
    view.trimSpecimens(0);
    try std.testing.expectEqual(@as(usize, 0), view.specimens.count());
}

fn on(e: *const editor.Editor, x: f32, z: f32) V {
    return v(x, arena.floor_y + 0.02 + e.topAt(x, z), z);
}

fn outline(e: *const editor.Editor, p: Placement, color: rl.Color) void {
    const footprint = jitter.footprint(p);
    if (footprint.len == 0) {
        ring(on(e, p.x, p.z), @max(0.35, e.bound(p).radius * 0.45), color);
        return;
    }
    for (footprint.shapes[0..footprint.len]) |shape| switch (shape) {
        .circle => |c| ring(on(e, c.x, c.z), c.r, color),
        .box => |b| {
            const corners = [_]rl.Vector2{ b.world(-b.w, -b.d), b.world(b.w, -b.d), b.world(b.w, b.d), b.world(-b.w, b.d) };
            for (corners, 0..) |a, i| {
                const next = corners[(i + 1) % corners.len];
                rl.drawLine3D(on(e, a.x, a.y), on(e, next.x, next.y), color);
            }
        },
    };
}

const ring_segments = 40;
const unit_circle = blk: {
    var points: [ring_segments + 1][2]f32 = undefined;
    for (&points, 0..) |*point, i| {
        const a = std.math.tau * @as(f32, @floatFromInt(i)) / ring_segments;
        point.* = .{ @cos(a), @sin(a) };
    }
    break :blk points;
};

fn ring(center: V, radius: f32, color: rl.Color) void {
    for (unit_circle[0..ring_segments], unit_circle[1..]) |a, b| {
        rl.drawLine3D(v(center.x + a[0] * radius, center.y, center.z + a[1] * radius), v(center.x + b[0] * radius, center.y, center.z + b[1] * radius), color);
    }
}
