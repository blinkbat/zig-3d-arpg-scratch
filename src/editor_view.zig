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
const editor_tool = @import("editor_tool.zig");
const ui = @import("editor_ui.zig");
const jitter = @import("jitter.zig");
const Placement = world.Placement;
const V = rl.Vector3;
const v = V.init;
const gl = rl.gl;
const gpa = std.heap.page_allocator;

pub const bake_delay: f32 = 0.25;
pub const day_phase: f32 = 0.3;
// Draws the floor's outline a hair inside its edge, where the ground still has a height.
const rim_inset: f32 = 0.9999;

const Key = struct {
    kind: world.Kind,
    seed: u64,
    shape: world.Shape = .{},
    recipe: u64 = 0,
    style: ?gen.Style = null,
    fitting: wardrobe.Fitting = .{},

    fn of(p: Placement, batch: *Collection, area: *arena.Arena) Key {
        var k = Key{ .kind = p.kind, .seed = p.seed, .style = p.style, .fitting = area.cuts().fitting(p) };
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
        inline for (std.meta.fields(Key)) |key| {
            if (key.type != world.Shape) {
                std.hash.autoHash(&h, @field(k, key.name));
            } else inline for (std.meta.fields(world.Shape)) |f| {
                const value = @field(k.shape, f.name);
                // `autoHash` refuses floats; adding zero folds -0 into 0 so equal shapes hash alike.
                if (@typeInfo(f.type) == .float) std.hash.autoHash(&h, @as(std.meta.Int(.unsigned, @bitSizeOf(f.type)), @bitCast(value + 0))) else std.hash.autoHash(&h, value);
            }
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

const Draw = struct { array: ?paper.VertexArray, run: paper.Run, matrix: rl.Matrix, casts_shadow: bool };
const Caster = struct { vao: u32, run: paper.Run, matrix: rl.Matrix };
const Specimen = struct { batch: grove.Batch, used: u64 };
const CollectionInputs = struct {
    revision: editor.SceneRevision,
    cuts_serial: u64,
    arena_serial: u64,
    ghost: ?Placement,
    recipes: gen.Recipes,

    fn sameCuts(a: CollectionInputs, b: CollectionInputs) bool {
        return a.cuts_serial == b.cuts_serial and a.arena_serial == b.arena_serial;
    }
};
const max_specimens = 512;

const Bake = struct {
    mesh: grove.Mesh,
    stamp: u64,
    ground_serial: u64,
    result: anyerror!void = error.BakePending,
    done: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,

    fn run(b: *Bake) void {
        b.result = b.mesh.generateBatches();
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
    bake_failure: ?anyerror = null,
    preview: bool = false,
    game: sim.Game = .{},
    revealed: bool = false,
    bakes: usize = 0,
    recipes: gen.Recipes = .{},
    ground_serial: u64 = 0,
    map_serial: u32 = 0,
    seats: u64 = 0,
    rim: Rim = .{},

    fn markStale(view: *View) void {
        view.stale = true;
        view.bake_failure = null;
        view.since_edit = 0;
    }

    fn dropBake(view: *View) void {
        const b = view.bake orelse return;
        b.wait();
        b.mesh.deinit();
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

    fn specimen(view: *View, p: Placement, c: *Collection, area: *arena.Arena) !grove.Batch {
        const key = Key.of(p, c, area);
        if (view.specimens.getPtr(key)) |s| {
            if (s.used != view.collected) c.specimens_used += 1;
            s.used = view.collected;
            return s.batch;
        }
        var batch = try grove.localBatch(p, c.recipes, key.fitting);
        errdefer batch.deinit();
        try batch.upload();
        try view.specimens.put(gpa, key, .{ .batch = batch, .used = view.collected });
        c.specimens_used += 1;
        return batch;
    }

    // The renderer already holds the baked grove for this map.
    pub fn adopt(view: *View, e: *editor.Editor, renderer: *lighting.Renderer, area: *arena.Arena) !void {
        try area.loadEditor(&e.map);
        renderer.dropCachedShadows();
        view.last_collection = null;
        view.map_serial = e.map_serial;
        view.recipes = renderer.grove.recipes;
        view.live.clearRetainingCapacity();
        view.stale = false;
        view.bake_failure = null;
        e.changes.clearRetainingCapacity();
        e.floor_changed = false;
        view.ground_serial = e.groundNow().serial;
        buildRim(&view.rim, e);
        view.seats = seatHash(e);
    }

    fn sync(view: *View, e: *editor.Editor, renderer: *lighting.Renderer, area: *arena.Arena) !void {
        if (e.map_serial != view.map_serial) {
            view.dropBake();
            try area.syncCuts(e.map.placements.items);
            try renderer.grove.rebuild(&e.map, area.cuts(), e.groundNow());
            try view.adopt(e, renderer, area);
        }
        var it = e.changes.iterator();
        var shadows_moved = e.floor_changed;
        var went_live = false;
        while (it.next()) |entry| {
            const id = entry.key_ptr.*;
            const kind = entry.value_ptr.*;
            switch (kind.group()) {
                .foe, .wildlife, .item => continue,
                else => {},
            }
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
        if (ground.serial == view.ground_serial) return false;
        view.ground_serial = ground.serial;
        buildRim(&view.rim, e);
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

    fn startBake(view: *View, e: *const editor.Editor, recipes: gen.Recipes, area: *arena.Arena) !void {
        try area.syncCuts(e.map.placements.items);
        const b = try gpa.create(Bake);
        errdefer gpa.destroy(b);
        b.* = .{ .mesh = try grove.Mesh.snapshot(&e.map, recipes, area.cuts()), .stamp = view.stamp, .ground_serial = e.ground.serial };
        errdefer b.mesh.deinit();
        b.thread = try std.Thread.spawn(.{}, Bake.run, .{b});
        view.bake = b;
        view.seats = seatHash(e);
        view.stale = false;
        view.bake_failure = null;
    }

    // Swaps a finished bake in; anything edited after the bake started stays live.
    fn finishBake(view: *View, e: *editor.Editor, renderer: *lighting.Renderer, area: *arena.Arena) void {
        const b = view.bake orelse return;
        if (!b.done.load(.acquire)) return;
        b.wait();
        view.bake = null;
        defer gpa.destroy(b);
        view.installBake(b, e, renderer, area) catch |err| {
            b.mesh.deinit();
            if (view.stale) return;
            if (b.ground_serial != e.groundNow().serial) view.markStale() else view.bakeFailed(e, err);
        };
    }

    fn bakeFailed(view: *View, e: *editor.Editor, err: anyerror) void {
        view.bake_failure = err;
        e.say("Baking map failed: {s}", .{@errorName(err)});
    }

    fn installBake(view: *View, b: *Bake, e: *editor.Editor, renderer: *lighting.Renderer, area: *arena.Arena) !void {
        try b.result;
        try b.mesh.upload();
        try area.loadEditor(&b.mesh.world);
        renderer.dropCachedShadows();
        renderer.grove.deinit();
        renderer.grove = b.mesh;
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
        if (ground.serial != b.ground_serial and !view.stale and renderer.grove.footingMoved(ground)) view.markStale();
    }

    pub fn flush(view: *View, e: *editor.Editor, renderer: *lighting.Renderer, recipes: gen.Recipes, area: *arena.Arena) !void {
        try view.sync(e, renderer, area);
        if (view.bake) |b| {
            b.wait();
            view.finishBake(e, renderer, area);
        }
        if (view.bake_failure != null or view.stale or view.live.count() > 0 or !std.meta.eql(renderer.grove.recipes, recipes)) {
            try view.startBake(e, recipes, area);
            view.bake.?.wait();
            view.finishBake(e, renderer, area);
            if (view.bake_failure) |err| return err;
        }
    }

    pub fn frame(view: *View, e: *editor.Editor, renderer: *lighting.Renderer, looks: wardrobe.Looks, dt: f32, area: *arena.Arena) !void {
        try view.sync(e, renderer, area);
        if (!std.meta.eql(view.recipes, looks.generators)) {
            view.recipes = looks.generators;
            view.markStale();
        }
        view.since_edit += dt;
        view.finishBake(e, renderer, area);
        const behind = !std.meta.eql(renderer.grove.recipes, looks.generators);
        if (view.bake_failure == null and (view.stale or behind) and view.bake == null and view.since_edit >= bake_delay and e.gesture == null and e.stroke == null) {
            view.startBake(e, looks.generators, area) catch |err| view.bakeFailed(e, err);
        }
        try view.collect(e, looks.generators, area);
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
            const caster = Caster{ .vao = if (d.array) |array| array.vao else 0, .run = d.run, .matrix = d.matrix };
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

    fn collect(view: *View, e: *const editor.Editor, recipes: gen.Recipes, area: *arena.Arena) !void {
        const inputs = CollectionInputs{ .revision = e.sceneRevision(), .cuts_serial = e.cuts_serial, .arena_serial = area.groundMap().serial, .ghost = e.ghost, .recipes = recipes };
        var sync_cuts = true;
        if (view.last_collection) |previous| {
            if (std.meta.eql(inputs, previous)) return;
            sync_cuts = !inputs.sameCuts(previous);
        }
        view.last_collection = null;
        if (sync_cuts) try area.syncCuts(e.map.placements.items);
        view.draws.clearRetainingCapacity();
        view.collected += 1;
        view.gates = .{};
        view.braziers = .{};
        view.game.birds = .{};
        view.game.items = .{};
        view.game.chests = .{};
        var c = Collection{ .recipes = recipes };
        for (e.map.placements.items) |p| try view.collectOne(p, &e.ground, &c, area);
        if (e.ghost) |p| try view.collectOne(p, &e.ground, &c, area);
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

    fn collectOne(view: *View, p: Placement, ground: *const arena.terrain.Ground, c: *Collection, area: *arena.Arena) !void {
        if (arena.PlacementCap.of(p.kind)) |cap| switch (cap) {
            .trees, .ruins => {},
            else => return view.collectActor(cap, ground.seat(p), area.cuts().fitting(p), c),
        };
        if (p.id != world.unplaced_id and !view.live.contains(p.id)) return;
        const batch = try view.specimen(p, c, area);
        const matrices = grove.liveMatrices(ground.seat(p), c.recipes, batch.items);
        for (batch.items, matrices.constSlice()) |item, matrix| {
            if (item.count == 0) continue;
            try view.draws.append(gpa, .{
                .array = batch.array,
                .run = .{ .first = item.first, .count = item.count },
                .matrix = matrix,
                .casts_shadow = grove.castsShadow(p.kind),
            });
        }
    }

    fn collectActor(view: *View, cap: arena.PlacementCap, seated: Placement, fitting: wardrobe.Fitting, c: *Collection) void {
        switch (cap) {
            .items => view.game.items.appendAssumeCapacity(sim.v(seated.x, seated.lift, seated.z)),
            .chests => view.game.chests.append(.{ .at = arena.chestOf(seated) }) catch {},
            .birds => view.game.birds.append(sim.Bird.spawn(seated, fitting)) catch {},
            .gates => view.gates.append(arena.fitted(arena.gateOf(seated), fitting)) catch {},
            .braziers => view.braziers.append(arena.fitted(arena.brazierOf(seated), fitting)) catch {},
            .spawns => c.spawns.append(arena.fitted(arena.spawnOf(seated), fitting)) catch {},
            .ramps, .ladders, .trees, .ruins => {},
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

    pub fn draw(view: *View, renderer: *lighting.Renderer, camera: rl.Camera3D, looks: wardrobe.Looks, settings: *const retro.Settings, time: f32, area: *arena.Arena) !void {
        const off = retro.Settings{};
        view.game.time = time;
        try renderer.draw(&view.game, camera, day_phase, if (view.preview) settings else &off, time, looks, area);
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
        const array = d.array orelse continue;
        if (model >= 0) {
            gl.rlSetUniformMatrix(model, d.matrix);
        } else gl.rlSetUniformMatrix(mvp_location, rl.math.matrixMultiply(d.matrix, view_projection));
        var once = paper.Run.Once{ .run = d.run };
        array.drawRuns(&once);
    }
    if (model >= 0) gl.rlSetUniformMatrix(model, rl.math.matrixIdentity());
}

pub fn drawOverlays(view: *const View, e: *const editor.Editor, tool: *const editor_tool.Tool) void {
    for (e.selection.items) |id| {
        const p = e.map.at(id) orelse continue;
        outline(e, p, ui.chosen);
    }
    if (tool.hover) |id| if (!e.selected(id)) if (e.map.at(id)) |p| {
        outline(e, p, ui.hover_ring);
    };
    if (e.armed.paints()) if (tool.cursor) |c| {
        if (e.armed == .water) {
            ring(e.overlayPoint(c.x, c.z), arena.terrain.cell / 2, ui.water_blue);
        } else {
            var previous: ?V = null;
            for (unit_circle) |point| {
                const divisor = e.brush.shape.polygonDistance(point[0], point[1]) orelse 1;
                const r = e.brush.radius / divisor;
                const next = e.overlayPoint(c.x + point[0] * r, c.z + point[1] * r);
                if (previous) |last| rl.drawLine3D(last, next, ui.ghost_white);
                previous = next;
            }
        }
    };
    const marker = e.startMarker();
    const marker_color = if (e.selected(editor.start_id)) ui.chosen else ui.water_blue;
    ring(marker, 0.55, marker_color);
    const facing = sim.facingOf(e.map.start.yaw);
    rl.drawLine3D(marker, v(marker.x + facing.x * 0.9, marker.y, marker.z + facing.z * 0.9), marker_color);
    if (e.ghost) |g| outline(e, g, if (e.ghost_state == .ok) ui.ghost_white else ui.refused);
    const rim = view.rim.constSlice();
    if (rim.len > 1) for (rim[0 .. rim.len - 1], rim[1..]) |a, b| rl.drawLine3D(a, b, ui.floor_edge);
}

const Rim = std.BoundedArray(V, 1 + 8 * arena.terrain.side);

fn buildRim(points: *Rim, e: *const editor.Editor) void {
    points.len = 0;
    const hx = e.map.halfX();
    const hz = e.map.halfZ();
    const corners = [_][2]f32{ .{ -hx, -hz }, .{ hx, -hz }, .{ hx, hz }, .{ -hx, hz } };
    for (corners, 0..) |a, i| {
        const b = corners[(i + 1) % corners.len];
        const steps: usize = if (e.ground.flat) 1 else @intFromFloat(@ceil(@max(@abs(b[0] - a[0]), @abs(b[1] - a[1])) / (arena.terrain.cell / 2)));
        if (i == 0) points.appendAssumeCapacity(e.overlayPoint(a[0] * rim_inset, a[1] * rim_inset));
        for (1..steps + 1) |k| {
            const t = @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(steps));
            const next = e.overlayPoint(std.math.lerp(a[0], b[0], t) * rim_inset, std.math.lerp(a[1], b[1], t) * rim_inset);
            if (k > 1 and points.get(points.len - 1).y == next.y and points.get(points.len - 2).y == next.y) {
                points.buffer[points.len - 1] = next;
            } else points.appendAssumeCapacity(next);
        }
    }
}

test "a large sculpted floor draws four rim segments until an edge changes height" {
    var e = editor.Editor{};
    defer e.deinit();
    e.map.floor_w = world.max_floor;
    e.map.floor_d = world.max_floor;
    arena.terrain.paint(&e.map, -1, 1, -1, 1, 1);
    var rim = Rim{};
    _ = e.groundNow();
    try std.testing.expect(!e.ground.flat);
    buildRim(&rim, &e);
    try std.testing.expectEqual(@as(usize, 5), rim.len);
    try std.testing.expectEqual(rim.get(0), rim.get(4));
    arena.terrain.paint(&e.map, -2, 2, -e.map.halfZ() - 1, -e.map.halfZ() + 1, 1);
    e.ground_stale = true;
    _ = e.groundNow();
    buildRim(&rim, &e);
    try std.testing.expect(rim.len > 5);
    for (rim.constSlice()) |at| if (at.y >= arena.terrain.step) return;
    return error.MissingRaisedEdge;
}

test "a generator rule change marks only that model's specimens dirty" {
    const area = try arena.testArena();
    defer area.destroy();
    const kinds = [_]world.Kind{ .tree, .snag, .grass, .arch, .brazier };
    for ([_]gen.Kind{ .tree, .snag, .grass }) |changed| {
        var recipes = gen.Recipes{};
        recipes.step(changed, 0, true);
        var original = Collection{ .recipes = .{} };
        var edited = Collection{ .recipes = recipes };
        for (kinds) |kind| {
            const p = Placement{ .kind = kind, .x = 0, .z = 0, .seed = 7, .shape = jitter.defaultShape(.arch) };
            const same = std.meta.eql(Key.of(p, &original, area), Key.of(p, &edited, area));
            try std.testing.expectEqual(wardrobe.Model.of(kind).generator() != changed, same);
        }
    }
}

test "a tree's own style gives it its own specimen" {
    const area = try arena.testArena();
    defer area.destroy();
    var c = Collection{ .recipes = .{} };
    const plain = Placement{ .kind = .tree, .x = 0, .z = 0, .seed = 7 };
    var styled = plain;
    styled.style = .{ .tree = .{ .crown = .weeping } };
    try std.testing.expect(!KeyContext.eql(.{}, Key.of(plain, &c, area), Key.of(styled, &c, area)));
    try std.testing.expect(KeyContext.hash(.{}, Key.of(plain, &c, area)) != KeyContext.hash(.{}, Key.of(styled, &c, area)));
}

test "moving and posing a live tree reuses its specimen for every surface and shadow range" {
    const area = try arena.testArena();
    defer area.destroy();
    for ([_]world.Kind{ .tree, .snag }) |kind| {
        var view = View{ .collected = 1 };
        defer view.deinit();
        var c = Collection{ .recipes = .{} };
        var p = Placement{ .kind = kind, .x = 1, .z = 2, .seed = 29 };
        const key = Key.of(p, &c, area);
        const batch = try grove.localBatch(p, c.recipes, area.cuts().fitting(p));
        try view.specimens.put(gpa, key, .{ .batch = batch, .used = 0 });
        const ground = area.groundMap();
        try view.collectOne(p, ground, &c, area);
        try view.trackCasters();
        try std.testing.expect(view.draws.items.len > 1);
        view.live_moved = false;
        view.draws.clearRetainingCapacity();
        view.collected += 1;
        p.x += 2;
        p.yaw = 37;
        p.lean = 13;
        p.lean_dir = 94;
        p.scale = 0.8;
        p.lift = 0.5;
        try std.testing.expect(KeyContext.eql(.{}, key, Key.of(p, &c, area)));
        try view.collectOne(p, ground, &c, area);
        try view.trackCasters();
        try std.testing.expect(view.live_moved);
        try std.testing.expectEqual(@as(usize, 1), view.specimens.count());
        const matrices = grove.liveMatrices(ground.seat(p), c.recipes, batch.items);
        var i: usize = 0;
        var count: usize = 0;
        for (batch.items, matrices.constSlice()) |item, matrix| {
            if (item.count == 0) continue;
            const draw = view.draws.items[i];
            const caster = view.casters.items[i];
            try std.testing.expectEqual(count, draw.run.first);
            try std.testing.expectEqual(item.count, draw.run.count);
            try std.testing.expectEqual(draw.run, caster.run);
            try std.testing.expectEqual(matrix, draw.matrix);
            try std.testing.expectEqual(draw.matrix, caster.matrix);
            count += draw.run.count;
            i += 1;
        }
        try std.testing.expectEqual(batch.vertices.len, count);
        try std.testing.expectEqual(i, view.casters.items.len);
        try std.testing.expectEqual(i, view.draws.items.len);
    }
}

test "moving the hero start and placing a foe updates the posed actors without a grove bake" {
    const area = try arena.testArena();
    defer area.destroy();
    var e = editor.Editor{};
    defer e.deinit();
    var view = View{};
    defer view.deinit();
    view.ground_serial = e.groundNow().serial;
    try e.placeStart(3, 4);
    var pib = Placement{ .kind = .pib, .x = 1, .z = 2 };
    pib.tailoring.at(.hide).set.insert(.red);
    pib.tailoring.at(.hide).values.red = 120;
    const id = try e.place(pib);
    var renderer: lighting.Renderer = undefined;
    try view.sync(&e, &renderer, area);
    try view.collect(&e, .{}, area);
    try std.testing.expect(!view.stale and view.live.count() == 0);
    try std.testing.expectEqual(v(3, 0, 4), view.game.pos);
    try std.testing.expectEqual(v(1, 0, 2), view.game.foes[0].pos);
    try view.collect(&e, .{}, area);
    try std.testing.expectEqual(@as(u64, 1), view.collected);
    const before_ghost = view.last_collection.?;
    e.select(id, false);
    e.editSelection(@as(f32, 4), struct {
        fn move(x: f32, p: *Placement) void {
            p.x = x;
        }
    }.move);
    try view.collect(&e, .{}, area);
    try std.testing.expectEqual(v(4, 0, 2), view.game.foes[0].pos);
    try std.testing.expect(view.last_collection.?.sameCuts(before_ghost));
    e.ghost = .{ .kind = .pib, .x = 2, .z = 3 };
    try view.collect(&e, .{}, area);
    try std.testing.expectEqual(v(2, 0, 3), view.game.foes[1].pos);
    try std.testing.expect(view.last_collection.?.sameCuts(before_ghost));
    try area.loadEditor(&.{});
    try std.testing.expectEqual(wardrobe.Part.hide.band(), area.cuts().fitting(pib).band(.hide));
    try view.collect(&e, .{}, area);
    try std.testing.expect(!view.last_collection.?.sameCuts(before_ghost));
    try std.testing.expect(area.cuts().fitting(pib).band(.hide) != wardrobe.Part.hide.band());
    e.ghost = null;
    e.moveStart(-2, 1);
    try view.collect(&e, .{}, area);
    try std.testing.expectEqual(v(-2, 0, 1), view.game.pos);
    try std.testing.expectEqual(@as(u8, 0), view.game.foes[1].hp);
    e.paint(-2, 1, false);
    _ = e.groundNow();
    try view.collect(&e, .{}, area);
    try std.testing.expectEqual(arena.terrain.step, view.game.pos.y);
    try e.untailor(.hide);
    try view.collect(&e, .{}, area);
    try std.testing.expectEqual(wardrobe.Part.hide.band(), area.cuts().fitting(pib).band(.hide));
    _ = try e.undo();
    try view.collect(&e, .{}, area);
    try std.testing.expect(area.cuts().fitting(pib).band(.hide) != wardrobe.Part.hide.band());
    _ = try e.redo();
    try view.collect(&e, .{}, area);
    try std.testing.expectEqual(wardrobe.Part.hide.band(), area.cuts().fitting(pib).band(.hide));
}

test "bird and pickup edits reach the editor and playtest without rebaking the grove" {
    const area = try arena.Arena.create();
    defer area.destroy();
    var e = editor.Editor{};
    defer e.deinit();
    var view = View{};
    defer view.deinit();
    var renderer: lighting.Renderer = undefined;
    renderer.grove = try grove.Mesh.snapshot(&e.map, .{}, area.cuts());
    defer renderer.grove.deinit();
    try view.adopt(&e, &renderer, area);
    const bird = try e.place(.{ .kind = .bird, .x = 1, .z = 2, .lift = 0.5 });
    _ = try e.place(.{ .kind = .cracked_soul, .x = 3, .z = 4 });
    e.select(bird, false);
    try e.beginGesture();
    e.editSelection(@as(f32, 5), struct {
        fn move(x: f32, p: *Placement) void {
            p.x = x;
        }
    }.move);
    try e.endGesture();
    try view.frame(&e, &renderer, .{}, bake_delay, area);
    try std.testing.expect(view.bake == null and !view.stale and view.live.count() == 0);
    try view.flush(&e, &renderer, .{}, area);
    try std.testing.expectEqual(@as(usize, 0), view.bakes);
    try std.testing.expectEqual(v(5, arena.floor_y + 0.5, 2), view.game.birds.get(0).pos);
    try std.testing.expectEqual(v(3, 0, 4), view.game.items.get(0));
    try std.testing.expect((try area.loadPlaytest(&e.map, v(0, 0, 0))) != null);
    const play = sim.Game.fresh(area);
    try std.testing.expectEqual(view.game.birds.get(0).pos, play.birds.get(0).pos);
    try std.testing.expectEqual(view.game.items.get(0), play.items.get(0));
}

test "a full map still poses the next chest ghost" {
    const area = try arena.testArena();
    defer area.destroy();
    var e = editor.Editor{};
    defer e.deinit();
    for (0..arena.PlacementCap.limit(.chests)) |i| {
        _ = try e.map.add(.{ .kind = .chest, .x = @as(f32, @floatFromInt(i % 8)) * 2, .z = @as(f32, @floatFromInt(i / 8)) * 2 });
    }
    _ = e.groundNow();
    e.ghost = .{ .kind = .chest, .x = -3, .z = -4 };
    var view = View{};
    defer view.deinit();
    try view.collect(&e, .{}, area);
    try std.testing.expectEqual(e.map.placements.items.len + 1, view.game.chests.len);
    const actors = art.Actors.init(&view.game, area);
    try std.testing.expectEqual(v(-3, arena.floor_y, -4), actors.chests[e.map.placements.items.len].?.pos);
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
    const area = try arena.testArena();
    defer area.destroy();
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
    try view.startBake(&e, .{}, area);
    const worker = view.bake.?;
    worker.wait();
    try worker.result;
    try std.testing.expect(worker.mesh.world.placements.items.ptr != e.map.placements.items.ptr);
    try std.testing.expectEqual(e.map.at(id).?, worker.mesh.world.at(id).?);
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
    const draw = Draw{ .array = null, .run = .{ .first = 0, .count = 3 }, .matrix = rl.math.matrixIdentity(), .casts_shadow = false };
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
    const area = try arena.testArena();
    defer area.destroy();
    var view = View{ .collected = 2 };
    defer view.deinit();
    var c = Collection{ .recipes = .{} };
    for (0..max_specimens) |i| {
        const key = Key.of(.{ .kind = .grass, .seed = i, .x = 0, .z = 0 }, &c, area);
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

fn outline(e: *const editor.Editor, p: Placement, color: rl.Color) void {
    const footprint = jitter.footprint(p);
    if (footprint.len == 0) {
        ring(e.overlayPoint(p.x, p.z), @max(0.35, e.bound(p).radius * 0.45), color);
        return;
    }
    for (footprint.shapes[0..footprint.len]) |shape| switch (shape) {
        .circle => |c| ring(e.overlayPoint(c.x, c.z), c.r, color),
        .box => |b| {
            const corners = [_]rl.Vector2{ b.world(-b.w, -b.d), b.world(b.w, -b.d), b.world(b.w, b.d), b.world(-b.w, b.d) };
            for (corners, 0..) |a, i| {
                const next = corners[(i + 1) % corners.len];
                rl.drawLine3D(e.overlayPoint(a.x, a.y), e.overlayPoint(next.x, next.y), color);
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

test "a failed bake keeps its cause until the input changes or a flush retries it" {
    const area = try arena.testArena();
    defer area.destroy();
    var e = editor.Editor.init(null);
    defer e.deinit();
    var view = View{};
    defer view.deinit();
    var renderer: lighting.Renderer = undefined;
    renderer.grove = try grove.Mesh.generate(&e.map, .{}, &.{});
    defer renderer.grove.deinit();
    try view.adopt(&e, &renderer, area);
    var looks = wardrobe.Looks{};
    looks.generators.grass.seed_variation = 2;
    view.recipes = looks.generators;
    try view.live.put(gpa, 7, view.stamp);
    const revision = area.version();
    const b = try gpa.create(Bake);
    b.* = .{ .mesh = try grove.Mesh.snapshot(&e.map, looks.generators, area.cuts()), .stamp = view.stamp, .ground_serial = e.groundNow().serial, .result = error.OutOfMemory };
    b.done.store(true, .release);
    view.bake = b;
    for (0..3) |_| try view.frame(&e, &renderer, looks, bake_delay, area);
    try std.testing.expectEqual(error.OutOfMemory, view.bake_failure.?);
    try std.testing.expect(std.mem.indexOf(u8, e.message.constSlice(), "OutOfMemory") != null);
    try std.testing.expect(view.bake == null and view.live.contains(7));
    try std.testing.expectEqual(revision, area.version());

    try view.flush(&e, &renderer, looks.generators, area);
    try std.testing.expect(view.bake_failure == null and view.live.count() == 0);
    try std.testing.expectEqual(@as(usize, 1), view.bakes);
    try std.testing.expectEqual(looks.generators, renderer.grove.recipes);

    const old = try gpa.create(Bake);
    old.* = .{ .mesh = try grove.Mesh.snapshot(&e.map, looks.generators, area.cuts()), .stamp = view.stamp, .ground_serial = e.groundNow().serial, .result = error.OutOfMemory };
    old.done.store(true, .release);
    view.bake = old;
    looks.generators.grass.seed_variation += 1;
    try view.frame(&e, &renderer, looks, bake_delay, area);
    try std.testing.expect(view.bake_failure == null and view.bake != null);
    try view.flush(&e, &renderer, looks.generators, area);
    try std.testing.expectEqual(@as(usize, 2), view.bakes);

    const previous = area.version();
    for (0..arena.max_gates + 1) |_| _ = try e.map.add(.{ .kind = .gate, .x = 0, .z = 0 });
    view.markStale();
    try std.testing.expectError(error.TooManyGates, view.flush(&e, &renderer, looks.generators, area));
    try std.testing.expectEqual(previous, area.version());
    try std.testing.expectEqual(@as(usize, 2), view.bakes);
}
