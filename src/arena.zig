const std = @import("std");
const V = @import("raylib").Vector3;
const v = V.init;

pub const masonry = @import("masonry.zig");
pub const terrain = @import("terrain.zig");
const world = @import("world.zig");
const wood = @import("trunks.zig");
const sim = @import("game.zig");
const wardrobe = @import("wardrobe.zig");
pub const floor_y = masonry.floor_y;
pub const base_y: f32 = -1.26;
pub const plinth_inset: f32 = 0.64;
pub const pillar_x: f32 = 1.4;
pub const pillar_width: f32 = 0.65;
pub const pillar_depth: f32 = 0.71;
pub const pillar_top: f32 = 2.41;
pub const lintel_y: f32 = 2.62;
pub const lintel_size = v(3.55, 0.43, 0.78);
pub const brazier_y: f32 = 0.66;
pub const brazier_radius: f32 = 0.45;
pub const brazier_base_radius: f32 = 0.24;
pub const brazier_sides = 5;
pub const brazier_lip_drop: f32 = 0.04;
pub const brazier_lip_y: f32 = brazier_y - brazier_lip_drop;
const brazier_taper = (brazier_radius - brazier_base_radius) / (brazier_lip_y - floor_y);

// The bowl's corner radius at local height `y`, from the base at the floor to the rim at the lip.
pub fn brazierRadiusAt(y: f32) f32 {
    return brazier_base_radius + (y - floor_y) * brazier_taper;
}
pub const actor_radius: f32 = 0.36;
const touch_eps: f32 = 0.00001;

pub const max_gates = 32;
pub const max_braziers = 8;
// The editor also draws its ghost.
pub const max_drawn_gates = max_gates + 1;
pub const max_drawn_braziers = max_braziers + 1;
pub const max_ruins = 128;
pub const max_blocks = max_gates * Gate.pillar_count + max_ruins * masonry.max_stones;
pub const max_trees = 1024;
pub const max_spawns = 32;

pub const PlacementCap = enum {
    gates, braziers, ruins, trees, spawns, ramps, ladders, birds,

    pub fn of(kind: world.Kind) ?PlacementCap {
        return switch (kind) {
            .gate => .gates,
            .brazier => .braziers,
            .arch, .pier, .wall => .ruins,
            .tree, .snag => .trees,
            .pib, .slime, .bloat, .golem => .spawns,
            .ramp => .ramps,
            .ladder => .ladders,
            .grass => null,
            .bird => .birds,
        };
    }

    pub fn limit(cap: PlacementCap) usize {
        return switch (cap) {
            .gates => max_gates,
            .braziers => max_braziers,
            .ruins => max_ruins,
            .trees => max_trees,
            .spawns => max_spawns,
            .birds => 64,
            .ramps => terrain.max_ramps,
            .ladders => terrain.max_ladders,
        };
    }
};

pub const Block = masonry.Block;
pub const Site = masonry.Site;
pub const Tree = wood.Tree;
pub const FoeKind = enum { pib, slime, slime_half, slime_quarter, bloat, golem };
pub const Spawn = struct { kind: FoeKind, pos: V, yaw: f32 = 0, fitting: wardrobe.Fitting = .{} };
pub const Gate = struct {
    x: f32,
    z: f32,
    // The ground it stands on, above the floor.
    y: f32 = 0,
    seed: u64 = 0,
    fitting: wardrobe.Fitting = .{},

    const pillar_offsets = [_]f32{ -pillar_x, pillar_x };
    pub const pillar_count = pillar_offsets.len;

    pub fn pillars(g: Gate) [pillar_count]Block {
        var result: [pillar_count]Block = undefined;
        for (&result, pillar_offsets) |*b, dx| b.* = .{ .x = g.x + dx, .z = g.z, .w = pillar_width / 2, .d = pillar_depth / 2, .top = g.y + pillar_top, .bottom = floor_y + g.y };
        return result;
    }

    pub fn lintelCenter(g: Gate) V {
        return v(g.x, g.y + lintel_y, g.z);
    }

    pub fn lintel(g: Gate) Block {
        const c = g.lintelCenter();
        return .{ .x = c.x, .z = c.z, .w = lintel_size.x / 2, .d = lintel_size.z / 2, .top = c.y + lintel_size.y / 2, .bottom = c.y - lintel_size.y / 2 };
    }
};

pub const Brazier = struct {
    pos: V,
    foot: V,
    scale: f32,
    axis_x: V,
    axis_y: V,
    axis_z: V,
    contact: V,
    radius: f32,
    seed: u64,
    fitting: wardrobe.Fitting = .{},

    pub fn world(b: Brazier, p: V) V {
        const math = @import("raylib").math;
        const up = math.vector3Scale(b.axis_y, (p.y - floor_y) * b.scale);
        const side = math.vector3Scale(b.axis_x, p.x * b.scale);
        const forward = math.vector3Scale(b.axis_z, p.z * b.scale);
        return math.vector3Add(b.foot, math.vector3Add(up, math.vector3Add(side, forward)));
    }

    fn local(b: Brazier, p: V) V {
        const math = @import("raylib").math;
        const d = math.vector3Scale(math.vector3Subtract(p, b.foot), 1 / b.scale);
        return v(math.vector3DotProduct(d, b.axis_x), floor_y + math.vector3DotProduct(d, b.axis_y), math.vector3DotProduct(d, b.axis_z));
    }
};
pub const Ruin = struct { site: Site, fabric: masonry.Fabric };

const Layout = struct {
    showers: bool = false,
    half_x: f32 = world.default_floor / 2,
    half_z: f32 = world.default_floor / 2,
    start: V = v(0, 0, 0),
    start_yaw: f32 = 0,
    gates: std.BoundedArray(Gate, PlacementCap.limit(.gates)) = .{},
    birds: std.BoundedArray(world.Placement, PlacementCap.limit(.birds)) = .{},
    braziers: std.BoundedArray(Brazier, PlacementCap.limit(.braziers)) = .{},
    ruins: std.BoundedArray(Ruin, PlacementCap.limit(.ruins)) = .{},
    blocks: std.BoundedArray(Block, max_blocks) = .{},
    trees: std.BoundedArray(Tree, PlacementCap.limit(.trees)) = .{},
    spawns: std.BoundedArray(Spawn, PlacementCap.limit(.spawns)) = .{},
    cuts: wardrobe.Cuts = .{},
    solids_front: f32 = -std.math.inf(f32),

    fn floor(c: *const Layout) world.Floor {
        return .{ .hx = c.half_x, .hz = c.half_z };
    }

    fn walkable(c: *const Layout) world.Floor {
        return c.floor().inset(actor_radius);
    }
};

var loaded_layout: Layout = .{};
var layout: *const Layout = &loaded_layout;
var staging: Layout = .{};
var loaded = false;
var generation: u64 = 0;
// The loaded ground and the one the next load builds; a failed load keeps the current one.
var grounds: [2]terrain.Ground = undefined;
var current_ground: usize = 0;
var active_ground: *const terrain.Ground = &grounds[0];
var paths: [2]terrain.Paths = .{ .{}, .{} };
var paths_goal: [2]?usize = .{ null, null };
var regions: [2]terrain.Regions = .{ .{}, .{} };
var regions_ready: [2]bool = .{ false, false };
// The cells a failed route showed have no way to any goal in `region`.
const Stranded = struct { region: u16 = terrain.Regions.none, cells: std.StaticBitSet(terrain.count) = .initEmpty() };
var stranded: [2]Stranded = .{ .{}, .{} };

fn ensure() void {
    if (loaded) return;
    var w = (if (@import("builtin").is_test) world.loadBundled(world.fixture_map) else world.startingMap()) catch world.World{};
    defer w.deinit();
    load(&w) catch unreachable;
}

pub fn version() u64 {
    ensure();
    return generation;
}

pub fn hasShowers() bool {
    ensure();
    return layout.showers;
}

pub fn halfX() f32 {
    ensure();
    return layout.half_x;
}

pub fn halfZ() f32 {
    ensure();
    return layout.half_z;
}

pub fn heroStart() V {
    ensure();
    return layout.start;
}

pub fn heroStartYaw() f32 {
    ensure();
    return layout.start_yaw;
}

pub fn groundMap() *const terrain.Ground {
    ensure();
    return active_ground;
}

pub fn withPreviewFloor(comptime run: anytype, args: anytype) void {
    const Preview = struct {
        var empty: Layout = undefined;
        var ground: terrain.Ground = undefined;
        var ready = false;
    };
    ensure();
    if (!Preview.ready) {
        Preview.empty = .{};
        Preview.ground.build(&.{});
        Preview.ready = true;
    }
    const previous_layout = layout;
    const previous_ground = active_ground;
    layout = &Preview.empty;
    active_ground = &Preview.ground;
    defer {
        layout = previous_layout;
        active_ground = previous_ground;
    }
    @call(.auto, run, args);
}

pub fn rise(x: f32, z: f32) f32 {
    return groundMap().rise(x, z);
}

pub fn floorAt(x: f32, z: f32) f32 {
    return floor_y + rise(x, z);
}

pub fn gates() []const Gate {
    ensure();
    return layout.gates.constSlice();
}

pub fn birds() []const world.Placement {
    ensure();
    return layout.birds.constSlice();
}

pub fn braziers() []const Brazier {
    ensure();
    return layout.braziers.constSlice();
}

pub fn ruins() []const Ruin {
    ensure();
    return layout.ruins.constSlice();
}

pub fn blocks() []const Block {
    ensure();
    return layout.blocks.constSlice();
}

pub fn trees() []const Tree {
    ensure();
    return layout.trees.constSlice();
}

pub fn spawns() []const Spawn {
    ensure();
    return layout.spawns.constSlice();
}

pub fn firstSpawn(kind: FoeKind) ?usize {
    for (spawns(), 0..) |spawn, i| if (spawn.kind == kind) return i;
    return null;
}

pub fn siteOf(p: world.Placement) Site {
    return .{
        .x = p.x,
        .z = p.z,
        .w = p.shape.w,
        .d = p.shape.d,
        .top = p.shape.top,
        .kind = world.sameTag(masonry.Kind, p.kind).?,
        .yaw = p.yaw,
        .mirror = p.shape.mirror,
        .missing = p.shape.missing,
        .lift = p.lift,
    };
}

pub fn treeOf(p: world.Placement) Tree {
    return .{
        .x = p.x,
        .z = p.z,
        .scale = p.scale,
        .seed = p.seed,
        .snag = p.kind == .snag,
        .turn = .of(p.yaw),
        .lean = .degrees(p.lean, p.lean_dir),
        .lift = p.lift,
        .style = p.style,
    };
}

// Seated placements carry their ground in `lift`; foes stand on it.
pub fn spawnOf(p: world.Placement) Spawn {
    return .{ .kind = world.sameTag(FoeKind, p.kind).?, .pos = v(p.x, p.lift, p.z), .yaw = p.yaw };
}

pub fn fitted(value: anytype, fitting: wardrobe.Fitting) @TypeOf(value) {
    var dressed = value;
    dressed.fitting = fitting;
    return dressed;
}

// One table for play and the editor: each load and each edit keeps every worn cut in its slot.
pub fn cuts() *const wardrobe.Cuts {
    ensure();
    return &loaded_layout.cuts;
}

pub fn syncCuts(placements: []const world.Placement) !void {
    ensure();
    try loaded_layout.cuts.sync(placements);
}

pub fn gateOf(p: world.Placement) Gate {
    return .{ .x = p.x, .z = p.z, .y = p.lift, .seed = p.seed };
}

pub fn brazierOf(p: world.Placement) Brazier {
    const turn = masonry.Turn.of(p.yaw);
    const lean = wood.Lean.degrees(p.lean, p.lean_dir);
    const side = turn.apply(1, 0);
    const forward = turn.forward();
    var b = Brazier{
        .pos = undefined,
        .foot = v(p.x, floor_y + p.lift, p.z),
        .scale = p.scale,
        .axis_x = lean.apply(v(side.x, 0, side.y)),
        .axis_y = lean.apply(v(0, 1, 0)),
        .axis_z = lean.apply(v(forward.x, 0, forward.y)),
        .contact = undefined,
        .radius = undefined,
        .seed = p.seed,
    };
    b.pos = b.world(v(0, brazier_y, 0));
    const lip = b.world(v(0, brazier_lip_y, 0));
    const offset = distXZ(lip, b.foot);
    const top = brazier_radius * p.scale;
    const base = brazier_base_radius * p.scale;
    b.radius = @max(top, (offset + top + base) / 2);
    const fraction = if (offset > 0) (b.radius - top) / offset else 0;
    b.contact = v(std.math.lerp(lip.x, b.foot.x, fraction), lip.y, std.math.lerp(lip.z, b.foot.z, fraction));
    return b;
}

fn contains(a: Block, b: Block) bool {
    return @abs(a.x - b.x) + b.w <= a.w + touch_eps and @abs(a.z - b.z) + b.d <= a.d + touch_eps;
}

// Stones of one ruin merge, in the ruin's own frame, into the fewest boxes that cover their footprint at body height.
pub fn addFabric(list: anytype, fabric: *const masonry.Fabric) !void {
    const start = list.len;
    const result = &list.buffer;
    var n: usize = list.len;
    for (fabric.stones[0..fabric.count]) |stone| {
        var foot = stone.localFootprint(masonry.body_height) orelse continue;
        var i = start;
        while (i < n) {
            const other = result[i];
            if (contains(other, foot)) {
                result[i].top = @max(other.top, foot.top);
                break;
            }
            const join_x = other.z == foot.z and other.d == foot.d and @abs(other.x - foot.x) <= other.w + foot.w + touch_eps;
            const join_z = other.x == foot.x and other.w == foot.w and @abs(other.z - foot.z) <= other.d + foot.d + touch_eps;
            if (join_x or join_z) {
                const x0 = @min(other.x - other.w, foot.x - foot.w);
                const x1 = @max(other.x + other.w, foot.x + foot.w);
                const z0 = @min(other.z - other.d, foot.z - foot.d);
                const z1 = @max(other.z + other.d, foot.z + foot.d);
                foot = .{ .x = (x0 + x1) / 2, .z = (z0 + z1) / 2, .w = (x1 - x0) / 2, .d = (z1 - z0) / 2, .top = @max(other.top, foot.top) };
            } else if (contains(foot, other)) {
                foot.top = @max(foot.top, other.top);
            } else {
                i += 1;
                continue;
            }
            n -= 1;
            result[i] = result[n];
            i = start;
        } else {
            if (n == result.len) return error.TooManyBlocks;
            result[n] = foot;
            n += 1;
        }
    }
    if (fabric.count > 0) for (result[start..n]) |*box| {
        box.* = fabric.stones[0].place(box.*);
    };
    list.len = n;
}

pub fn load(w: *const world.World) !void {
    try stage(w);
    activate(try Routes.build(&staging));
}

pub fn loadEditor(w: *const world.World) !void {
    try stage(w);
    activate(.{});
}

pub fn loadPlaytest(w: *const world.World, target: V) !?V {
    try stage(w);
    const spot = startIn(&staging, &grounds[1 - current_ground], target) orelse return null;
    activate(try Routes.build(&staging));
    return spot;
}

pub fn validateEditor(w: *const world.World) !void {
    try stage(w);
}

fn stage(w: *const world.World) !void {
    if (w.count(.ladder) > PlacementCap.limit(.ladders)) return error.TooManyLadders;
    if (w.count(.ramp) > PlacementCap.limit(.ramps)) return error.TooManyRamps;
    const ground = &grounds[1 - current_ground];
    ground.build(w);
    staging = .{ .half_x = w.halfX(), .half_z = w.halfZ(), .start = v(w.start.x, ground.rise(w.start.x, w.start.z), w.start.z), .start_yaw = w.start.yaw, .cuts = loaded_layout.cuts };
    const next = &staging;
    next.showers = w.climate == .showers;
    try next.cuts.sync(w.placements.items);
    for (w.placements.items) |raw| {
        const p = ground.seat(raw);
        const fitting = next.cuts.fitting(p);
        switch (PlacementCap.of(p.kind) orelse continue) {
            .gates => next.gates.append(fitted(gateOf(p), fitting)) catch return error.TooManyGates,
            .braziers => next.braziers.append(fitted(brazierOf(p), fitting)) catch return error.TooManyBraziers,
            .ruins => {
                const site = siteOf(p);
                next.ruins.append(.{ .site = site, .fabric = masonry.Fabric.build(site) }) catch return error.TooManyRuins;
            },
            .trees => next.trees.append(treeOf(p)) catch return error.TooManyTrees,
            .spawns => next.spawns.append(fitted(spawnOf(p), fitting)) catch return error.TooManySpawns,
            .birds => next.birds.append(p) catch return error.TooManyBirds,
            .ramps, .ladders => {},
        }
    }
    if (sim.slotsNeeded(next.spawns.constSlice()) > sim.foe_slots) return error.TooManySpawns;
    for (next.gates.constSlice()) |gate| next.blocks.appendSlice(&gate.pillars()) catch return error.TooManyBlocks;
    for (next.ruins.constSlice()) |*ruin| {
        const first = next.blocks.len;
        try addFabric(&next.blocks, &ruin.fabric);
        for (next.blocks.slice()[first..]) |*box| {
            box.top += ruin.site.lift;
            box.bottom += ruin.site.lift;
        }
    }
    for (next.braziers.constSlice()) |b| next.solids_front = @max(next.solids_front, b.contact.z + b.radius);
    for (next.blocks.constSlice()) |box| next.solids_front = @max(next.solids_front, box.z + box.extentZ());
}

fn activate(next_routes: Routes) void {
    routes.deinit();
    routes = next_routes;
    trunks_ready = false;
    loaded_layout = staging;
    current_ground = 1 - current_ground;
    active_ground = &grounds[current_ground];
    paths_goal = .{ null, null };
    regions_ready = .{ false, false };
    stranded = .{ .{}, .{} };
    loaded = true;
    generation += 1;
}

const gpa = std.heap.page_allocator;

const Recipes = @import("generation.zig").Recipes;
var trunk_profiles: [max_trees]wood.Limb = undefined;
var trunk_tops: [max_trees]f32 = undefined;
var trunk_reach: [max_trees]f32 = undefined;
// The recipes the trunk profiles follow; they outlive a load, which only invalidates the profiles.
var trunk_recipes: Recipes = .{};
var trunks_ready = false;

pub fn applyTrunks(recipes: Recipes) void {
    ensure();
    if (trunks_ready and recipes.sameTrunks(trunk_recipes)) return;
    const n = layout.trees.len;
    for (layout.trees.constSlice(), trunk_profiles[0..n], trunk_tops[0..n], trunk_reach[0..n]) |t, *profile, *top, *reach| {
        profile.* = wood.grow(t, recipes).trunk;
        top.* = -std.math.inf(f32);
        reach.* = 0;
        for (profile.nodes[0..profile.len]) |*node| {
            node.p.y += t.lift;
            top.* = @max(top.*, node.p.y);
            // The octagon's faces include both axes, so its half-width bounds it along x and z.
            reach.* = @max(reach.*, @abs(node.p.x - t.x) + node.r, @abs(node.p.z - t.z) + node.r);
        }
        reach.* += touch_eps;
    }
    trunk_recipes = recipes;
    trunks_ready = true;
}

fn ensureTrunks() void {
    if (layout.trees.len != 0 and !trunks_ready) applyTrunks(trunk_recipes);
}

pub fn floorClearance(p: V) f32 {
    ensure();
    return layout.floor().clearance(p.x, p.z);
}

pub fn flightFloor(p: V) f32 {
    var height = groundMap().top(p.x, p.z);
    for (layout.blocks.constSlice()) |box| {
        if (@abs(p.x - box.x) > box.extentX() + actor_radius or @abs(p.z - box.z) > box.extentZ() + actor_radius) continue;
        const local = box.local(p.x, p.z);
        if (@abs(local.x) < box.w + actor_radius and @abs(local.y) < box.d + actor_radius)
            height = @max(height, box.top - floor_y);
    }
    ensureTrunks();
    for (layout.trees.constSlice(), 0..) |tree, i| {
        const r = tree.footRadius() + actor_radius;
        if (distSquaredXZ(p, v(tree.x, 0, tree.z)) < r * r) height = @max(height, trunk_tops[i] - floor_y);
    }
    for (braziers()) |b| {
        const r = b.radius + actor_radius;
        if (distSquaredXZ(p, b.contact) < r * r) height = @max(height, b.pos.y - floor_y);
    }
    return height;
}

fn avoidCircle(p: *V, cx: f32, cz: f32, radius: f32) void {
    const dx = p.x - cx;
    const dz = p.z - cz;
    const square = dx * dx + dz * dz;
    if (square >= radius * radius) return;
    if (square < 1e-10) {
        p.z = cz + radius;
        return;
    }
    const k = radius / @sqrt(square);
    p.x = cx + dx * k;
    p.z = cz + dz * k;
}

fn treeContact(p: V, tree: Tree) V {
    const r = tree.footRadius();
    if (@abs(p.x - tree.x) >= r + actor_radius or @abs(p.z - tree.z) >= r + actor_radius) return p;
    var foot: [wood.rim.len]terrain.Point = undefined;
    // `polygonContact` takes clockwise points; the rim runs anticlockwise, and its first edge still comes first.
    for (&foot, 0..) |*q, i| {
        const corner = wood.rim[(wood.rim.len - i) % wood.rim.len];
        q.* = .{ tree.x + corner.x * r, tree.z + corner.z * r };
    }
    var out = p;
    _ = terrain.polygonContact(&out.x, &out.z, actor_radius, &foot);
    return out;
}

fn avoidProps(c: *const Layout, point: V) V {
    var p = point;
    for (c.braziers.constSlice()) |b| avoidCircle(&p, b.contact.x, b.contact.z, actor_radius + b.radius);
    for (c.trees.constSlice()) |t| p = treeContact(p, t);
    for (c.blocks.constSlice()) |box| {
        if (@abs(p.x - box.x) >= box.extentX() + actor_radius or @abs(p.z - box.z) >= box.extentZ() + actor_radius) continue;
        const l = box.local(p.x, p.z);
        var q = v(l.x, p.y, l.y);
        const cx = std.math.clamp(q.x, -box.w, box.w);
        const cz = std.math.clamp(q.z, -box.d, box.d);
        if (q.x == cx and q.z == cz) {
            const sx: f32 = if (cx >= 0) 1 else -1;
            const sz: f32 = if (cz >= 0) 1 else -1;
            if (box.w - @abs(cx) < box.d - @abs(cz)) {
                q.x = sx * (box.w + actor_radius);
            } else q.z = sz * (box.d + actor_radius);
        } else avoidCircle(&q, cx, cz, actor_radius);
        if (q.x == l.x and q.z == l.y) continue;
        const back = box.world(q.x, q.z);
        p.x = back.x;
        p.z = back.y;
    }
    return p;
}

pub fn move(from: V, next: V) V {
    ensure();
    const steps: usize = @max(1, @as(usize, @intFromFloat(@ceil(distXZ(from, next) / (actor_radius * 0.5)))));
    if (steps == 1) return moveStep(layout, active_ground, from, next);
    const scale = 1 / @as(f32, @floatFromInt(steps));
    const delta = v((next.x - from.x) * scale, (next.y - from.y) * scale, (next.z - from.z) * scale);
    var pos = from;
    for (0..steps) |_| pos = moveStep(layout, active_ground, pos, v(pos.x + delta.x, pos.y + delta.y, pos.z + delta.z));
    return pos;
}

pub fn playtestStart(target: V) ?V {
    ensure();
    return startIn(layout, active_ground, target);
}

fn startIn(c: *const Layout, ground: *const terrain.Ground, target: V) ?V {
    var x = target.x;
    var z = target.z;
    c.walkable().clamp(&x, &z);
    const start = v(x, ground.rise(x, z), z);
    var p = moveStep(c, ground, start, start);
    p.y = ground.rise(p.x, p.z);
    if (!ground.clear(p.x, p.z, actor_radius - touch_eps, p.y + terrain.climb) or !clearWalkIn(c, p, p)) return null;
    for (c.trees.constSlice()) |tree| {
        if (distXZ(treeContact(p, tree), p) > touch_eps) return null;
    }
    return p;
}

fn moveStep(c: *const Layout, ground: *const terrain.Ground, from: V, next: V) V {
    const p = slide(c, ground, from, next);
    return landing(c, ground, from, p) orelse from;
}

// A step ends only where the body fits at its new height, nudged clear of the walls there; a gap narrower than it is a wall.
fn landing(c: *const Layout, ground: *const terrain.Ground, from: V, p: V) ?V {
    const land = ground.rise(p.x, p.z);
    if (land >= from.y or ground.clear(p.x, p.z, actor_radius - touch_eps, land + terrain.climb)) return p;
    var q = p;
    if (!ground.push(&q.x, &q.z, actor_radius, land + terrain.climb)) return null;
    c.walkable().clamp(&q.x, &q.z);
    const settled = ground.rise(q.x, q.z);
    if (@abs(settled - land) > terrain.stride_reach) return null;
    if (!ground.clear(q.x, q.z, actor_radius - touch_eps, settled + terrain.climb)) return null;
    const checked = avoidProps(c, q);
    if (@abs(checked.x - q.x) + @abs(checked.z - q.z) > touch_eps) return null;
    return q;
}

fn slide(c: *const Layout, ground: *const terrain.Ground, from: V, next: V) V {
    var p = avoidProps(c, next);
    if (!ground.flat) {
        const above = from.y + terrain.climb;
        const props = p;
        const clear = ground.push(&p.x, &p.z, actor_radius, above);
        if (!clear and !ground.clear(p.x, p.z, actor_radius - touch_eps, above)) return from;
        if (props.x != next.x or props.z != next.z or props.x != p.x or props.z != p.z) {
            const again = avoidProps(c, p);
            if (@abs(again.x - p.x) + @abs(again.z - p.z) > touch_eps) {
                if (!ground.clear(again.x, again.z, actor_radius - touch_eps, above)) return from;
                p = again;
            }
        }
    }
    if (c.floor().clearance(p.x, p.z) >= actor_radius) return p;
    c.walkable().clamp(&p.x, &p.z);
    if (!ground.clear(p.x, p.z, actor_radius - touch_eps, from.y + terrain.climb)) return from;
    const checked = avoidProps(c, p);
    if (@abs(checked.x - p.x) + @abs(checked.z - p.z) > touch_eps) return from;
    return p;
}

// A negative signed distance lies inside a convex solid's face.
const Interval = struct {
    low: f32 = 0,
    high: f32 = 1,

    fn clip(interval: *Interval, a: f32, b: f32) bool {
        if (a > 0 and b > 0) return false;
        if ((a > 0) != (b > 0)) {
            const t = a / (a - b);
            if (a > 0) interval.low = @max(interval.low, t) else interval.high = @min(interval.high, t);
        }
        return interval.low <= interval.high;
    }

    fn slab(t: *Interval, a: f32, b: f32, lo: f32, hi: f32) bool {
        return t.clip(lo - a, lo - b) and t.clip(a - hi, b - hi);
    }

    fn band(t: *Interval, pa: f32, pb: f32, ra: f32, rb: f32) bool {
        return t.clip(pa - ra, pb - rb) and t.clip(-pa - ra, -pb - rb);
    }

    fn rectangle(t: *Interval, a: V, b: V, x: f32, z: f32, w: f32, d: f32) bool {
        return t.slab(a.x, b.x, x - w, x + w) and t.slab(a.z, b.z, z - d, z + d);
    }

    fn footprint(t: *Interval, a: V, b: V, box: Block, pad_w: f32, pad_d: f32) bool {
        const la = box.local(a.x, a.z);
        const lb = box.local(b.x, b.z);
        return t.slab(la.x, lb.x, -box.w - pad_w, box.w + pad_w) and t.slab(la.y, lb.y, -box.d - pad_d, box.d + pad_d);
    }

    fn solid(t: *Interval, a: V, b: V, box: Block) bool {
        return t.footprint(a, b, box, 0, 0) and t.slab(a.y, b.y, box.bottom, box.top);
    }

    // Offsets from a trunk's axis through its octagon of half-width ra at `a` and rb at `b`.
    fn octagon(t: *Interval, ax: f32, az: f32, bx: f32, bz: f32, ra: f32, rb: f32) bool {
        for (wood.normals) |n| if (!t.band(ax * n.x + az * n.z, bx * n.x + bz * n.z, ra, rb)) return false;
        return true;
    }
};

fn rimEdge(i: usize, r: f32) [2]V {
    const a = wood.rim[i];
    const b = wood.rim[(i + 1) % wood.rim.len];
    return .{ v(a.x * r, 0, a.z * r), v(b.x * r, 0, b.z * r) };
}

fn segmentNear(a: V, b: V, x: f32, z: f32, rx: f32, rz: f32) bool {
    return @min(a.x, b.x) <= x + rx and @max(a.x, b.x) >= x - rx and
        @min(a.z, b.z) <= z + rz and @max(a.z, b.z) >= z - rz;
}

pub const ground_feather: f32 = 0.13;
pub const sight_source_radius: f32 = 1.55;
pub const feather_ratio: f32 = 0.65;
pub const feather_cap: f32 = 0.32;

pub fn ease(t: f32, lo: f32, hi: f32) f32 {
    const u = std.math.clamp((t - lo) / (hi - lo), 0, 1);
    return u * u * (3 - 2 * u);
}

pub fn toByte(unit: f32) u8 {
    return @intFromFloat(@round(255 * unit));
}

pub fn between(r: std.Random, lo: f32, hi: f32) f32 {
    return lo + r.float(f32) * (hi - lo);
}

fn transmission(occlusion: f32) f32 {
    return ease(1 - occlusion, 0, 1);
}

const Bits = struct {
    const word_bits = @bitSizeOf(u64);

    fn wordsFor(n: usize) usize {
        return (n + word_bits - 1) / word_bits;
    }

    fn set(masks: []u64, i: usize) void {
        masks[i / word_bits] |= @as(u64, 1) << @intCast(i % word_bits);
    }

    const Iterator = struct {
        masks: []const u64,
        word: usize = 0,
        bits: u64,

        fn next(it: *Iterator) ?usize {
            while (it.bits == 0) {
                it.word += 1;
                if (it.word >= it.masks.len) return null;
                it.bits = it.masks[it.word];
            }
            const bit = @ctz(it.bits);
            it.bits &= it.bits - 1;
            return it.word * word_bits + bit;
        }
    };

    fn iterate(masks: []const u64) Iterator {
        return .{ .masks = masks, .bits = if (masks.len == 0) 0 else masks[0] };
    }
};

// Candidate sight blockers: blocks first, then trees. Only the words covering the loaded layout are touched.
pub const SightBlocks = struct {
    const capacity = max_blocks + max_trees;
    pub const max_words = Bits.wordsFor(capacity);
    masks: [max_words]u64,

    fn words() usize {
        return Bits.wordsFor(layout.blocks.len + layout.trees.len);
    }

    pub fn initEmpty() SightBlocks {
        var s: SightBlocks = undefined;
        @memset(s.masks[0..words()], 0);
        return s;
    }

    pub fn intersect(out: *SightBlocks, a: *const SightBlocks, b: *const SightBlocks) void {
        for (out.masks[0..words()], a.masks[0..words()], b.masks[0..words()]) |*o, x, y| o.* = x & y;
    }

    pub fn intersectWith(a: SightBlocks, b: SightBlocks) SightBlocks {
        var out: SightBlocks = undefined;
        out.intersect(&a, &b);
        return out;
    }

    fn iterator(s: *const SightBlocks) Bits.Iterator {
        return Bits.iterate(s.masks[0..words()]);
    }
};

fn overlapsAxis(midpoint: f32, half: f32, center: f32, extent: f32) bool {
    return @abs(midpoint - center) < extent + @abs(half);
}

pub fn sightBlocks(comptime axis: enum { x, z }, from: f32, to: f32) SightBlocks {
    const half = (to - from) * 0.5;
    const midpoint = from + half;
    const all = blocks();
    var candidates = SightBlocks.initEmpty();
    for (all, 0..) |box, i| {
        const center = if (axis == .x) box.x else box.z;
        const extent = if (axis == .x) box.extentX() else box.extentZ();
        if (overlapsAxis(midpoint, half, center, extent + sight_source_radius)) Bits.set(&candidates.masks, i);
    }
    const first_tree = layout.blocks.len;
    for (layout.trees.constSlice(), 0..) |tree, i| {
        const center = if (axis == .x) tree.x else tree.z;
        if (overlapsAxis(midpoint, half, center, tree.footRadius() + sight_source_radius)) Bits.set(&candidates.masks, first_tree + i);
    }
    return candidates;
}

const SightLine = struct {
    end: V,
    hx: f32,
    hz: f32,
    mid_x: f32,
    mid_z: f32,
    half_length: f32,
    ground: f32 = 0,
    object: f32 = 0,

    fn init(a: V, b: V) SightLine {
        const hx = (b.x - a.x) * 0.5;
        const hz = (b.z - a.z) * 0.5;
        return .{ .end = b, .hx = hx, .hz = hz, .mid_x = a.x + hx, .mid_z = a.z + hz, .half_length = @sqrt(hx * hx + hz * hz) };
    }

    // Separating axes for a sight segment and a rectangular post, in the post's own frame.
    fn consider(line: *SightLine, box: Block) void {
        const w = box.w;
        const d = box.d;
        const m = box.local(line.mid_x, line.mid_z);
        const h = box.turn.undo(line.hx, line.hz);
        const e = box.local(line.end.x, line.end.z);
        const past_face = @max(@abs(e.x) - w, @abs(e.y) - d);
        const gap_x = @abs(m.x) - @abs(h.x) - w;
        const gap_z = @abs(m.y) - @abs(h.y) - d;
        const gap_normal = (@abs(h.y * m.x - h.x * m.y) - w * @abs(h.y) - d * @abs(h.x)) / line.half_length;
        const penetration = -@max(gap_x, gap_z, gap_normal);
        const feather = @min(feather_cap, @min(w, d) * feather_ratio);
        const extent = w * @abs(h.x) + d * @abs(h.y);
        line.record(penetration, feather, past_face, line.mid_x - box.x, line.mid_z - box.z, extent);
    }

    fn considerTree(line: *SightLine, t: Tree) void {
        const mx = line.mid_x - t.x;
        const mz = line.mid_z - t.z;
        const r = t.footRadius();
        var gap: f32 = -std.math.inf(f32);
        const past_face = wood.gauge(line.end.x - t.x, line.end.z - t.z) - r;
        for (wood.normals) |n| {
            gap = @max(gap, @abs(mx * n.x + mz * n.z) - @abs(line.hx * n.x + line.hz * n.z) - r);
        }
        const hx = @abs(line.hx);
        const hz = @abs(line.hz);
        const support = r * (@max(hx, hz) + wood.corner * @min(hx, hz));
        gap = @max(gap, (@abs(line.hz * mx - line.hx * mz) - support) / line.half_length);
        const feather = @min(feather_cap, r * feather_ratio);
        line.record(-gap, feather, past_face, mx, mz, support);
    }

    fn record(line: *SightLine, penetration: f32, feather: f32, past_face: f32, mx: f32, mz: f32, axial_support: f32) void {
        // The penumbra starts at the back face and widens with the receiver's distance behind it.
        const extent = axial_support / line.half_length;
        const mid_offset = (mx * line.hx + mz * line.hz) / line.half_length;
        const behind = @max(0, line.half_length + mid_offset - extent);
        const in_front = @max(0, line.half_length - mid_offset - extent);
        const spread = @min(sight_source_radius, in_front) * @min(1, behind / (2 * line.half_length));
        const occlusion = (penetration + spread) / (@min(ground_feather, feather) + 2 * spread);
        line.ground = @max(line.ground, occlusion);
        if (past_face > 0) line.object = @max(line.object, penetration / feather);
    }

    fn coverage(line: SightLine) Coverage {
        return .{ .ground = transmission(line.ground), .object = transmission(line.object) };
    }
};

pub const Coverage = struct { ground: f32 = 1, object: f32 = 1 };
const clear_sight: f32 = 1;
const blocked_sight: f32 = 0;

// As with high ground, a blocker hides what lies past it only where it rises above the eye of the one looking.
fn sightEye(a: V) f32 {
    return floor_y + groundMap().eye(a.x, a.z);
}

pub fn gridSightCoverage(a: V, b: V, candidates: *const SightBlocks) Coverage {
    var it = candidates.iterator();
    var i = it.next() orelse return .{};
    var line = SightLine.init(a, b);
    if (line.half_length < 0.001) return .{};
    ensureTrunks();
    const eye = sightEye(a);
    const first_tree = layout.blocks.len;
    while (true) {
        if (i < first_tree) {
            const box = layout.blocks.buffer[i];
            if (box.top > eye) line.consider(box);
        } else if (trunk_tops[i - first_tree] > eye) line.considerTree(layout.trees.buffer[i - first_tree]);
        if (line.object >= 1 and line.ground >= 1) return .{ .ground = 0, .object = 0 };
        i = it.next() orelse break;
    }
    return line.coverage();
}

pub fn sightTransmission(a: V, b: V) Coverage {
    const candidates = sightBlocks(.x, a.x, b.x).intersectWith(sightBlocks(.z, a.z, b.z));
    return gridSightCoverage(a, b, &candidates);
}

pub fn sightCoverage(a: V, b: V) f32 {
    if (!groundMap().overlooks(.{ a.x, a.z }, .{ b.x, b.z })) return 0;
    return sightTransmission(a, b).object;
}

test "a post casts a dense contact shadow and a wider penumbra behind it" {
    const source = v(0, 0, 0);
    const post = Block{ .x = 0, .z = 2, .w = 0.30, .d = 0.30, .top = 2 };
    var near = SightLine.init(source, v(0, 0, 2.5));
    var far = SightLine.init(source, v(0, 0, 6));
    near.consider(post);
    far.consider(post);
    try std.testing.expectEqual(@as(f32, 0), near.coverage().ground);
    try std.testing.expect(far.coverage().ground > 0.05 and far.coverage().ground < 0.5);
    try std.testing.expectEqual(@as(f32, 0), far.coverage().object);
}

fn hitsStone(a: V, b: V, s: masonry.Stone) bool {
    var t = Interval{};
    const la = s.local(a.x, a.z);
    const lb = s.local(b.x, b.z);
    if (!t.slab(la.across, lb.across, -s.depth, s.depth)) return false;
    for (s.profile, 0..) |u, i| {
        const w = s.profile[(i + 1) % s.profile.len];
        const dx = w.x - u.x;
        const dy = w.y - u.y;
        if (!t.clip(dy * (la.along - u.x) - dx * (a.y - u.y), dy * (lb.along - u.x) - dx * (b.y - u.y))) return false;
    }
    return true;
}

pub fn clearStrike(a: V, b: V) bool {
    ensureTrunks();
    for (layout.trees.constSlice(), trunk_profiles[0..layout.trees.len], trunk_reach[0..layout.trees.len]) |tree, *limb, reach| {
        if (!segmentNear(a, b, tree.x, tree.z, reach, reach)) continue;
        for (limb.nodes[0 .. limb.len - 1], limb.nodes[1..limb.len]) |lo, hi| {
            var t = Interval{};
            if (!t.slab(a.y, b.y, lo.p.y, hi.p.y)) continue;
            const fa = (a.y - lo.p.y) / (hi.p.y - lo.p.y);
            const fb = (b.y - lo.p.y) / (hi.p.y - lo.p.y);
            const ax = a.x - std.math.lerp(lo.p.x, hi.p.x, fa);
            const az = a.z - std.math.lerp(lo.p.z, hi.p.z, fa);
            const bx = b.x - std.math.lerp(lo.p.x, hi.p.x, fb);
            const bz = b.z - std.math.lerp(lo.p.z, hi.p.z, fb);
            if (t.octagon(ax, az, bx, bz, std.math.lerp(lo.r, hi.r, fa), std.math.lerp(lo.r, hi.r, fb))) return false;
        }
    }
    for (layout.gates.constSlice()) |gate| {
        for (gate.pillars() ++ [_]Block{gate.lintel()}) |box| {
            var t = Interval{};
            if (t.solid(a, b, box)) return false;
        }
    }
    for (layout.ruins.constSlice()) |*ruin| {
        var bounds = Interval{};
        if (!bounds.footprint(a, b, ruin.site.bounds(), 0, 0)) continue;
        const la = v(a.x, a.y - ruin.site.lift, a.z);
        const lb = v(b.x, b.y - ruin.site.lift, b.z);
        for (ruin.fabric.stones[0..ruin.fabric.count]) |stone| if (hitsStone(la, lb, stone)) return false;
    }
    for (layout.braziers.constSlice()) |brazier| {
        const start = brazier.local(a);
        const end = brazier.local(b);
        var t = Interval{};
        if (!t.slab(start.y, end.y, floor_y, brazier_lip_y)) continue;
        const half_angle: f32 = @as(f32, std.math.pi) / brazier_sides;
        const ra = brazierRadiusAt(start.y) * @cos(half_angle);
        const rb = brazierRadiusAt(end.y) * @cos(half_angle);
        for (0..brazier_sides) |i| {
            const angle = half_angle * @as(f32, @floatFromInt(2 * i + 1));
            const nx = @cos(angle);
            const nz = @sin(angle);
            const da = start.x * nx + start.z * nz - ra;
            const db = end.x * nx + end.z * nz - rb;
            if (!t.clip(da, db)) break;
        } else return false;
    }
    return clearOfGround(a, b);
}

fn clearOfGround(a: V, b: V) bool {
    const ground = active_ground;
    if (ground.flat) return true;
    if (a.y < floor_y + ground.rise(a.x, a.z) - 0.01) return false;
    var line = terrain.March.init(.{ a.x, a.z }, .{ b.x, b.z });
    line.n += 1; // Strike rays also sample the far end of a vertical segment.
    while (line.nextFraction()) |t| {
        if (std.math.lerp(a.y, b.y, t) < floor_y + ground.rise(std.math.lerp(a.x, b.x, t), std.math.lerp(a.z, b.z, t)) - 0.01) return false;
    }
    return true;
}

pub fn distSquaredXZ(a: V, b: V) f32 {
    const dx = a.x - b.x;
    const dz = a.z - b.z;
    return dx * dx + dz * dz;
}

pub fn distXZ(a: V, b: V) f32 {
    return @sqrt(distSquaredXZ(a, b));
}

pub fn lengthXZ(p: V) f32 {
    return @sqrt(p.x * p.x + p.z * p.z);
}

pub fn angleXZ(from: V, to: V) f32 {
    return std.math.atan2(from.x * to.z - from.z * to.x, from.x * to.x + from.z * to.z);
}

pub fn closestPointXZ(a: V, b: V, point: V, lo: f32, hi: f32) V {
    const dx = b.x - a.x;
    const dz = b.z - a.z;
    const dot = (point.x - a.x) * dx + (point.z - a.z) * dz;
    const t = std.math.clamp(dot / @max(1e-12, dx * dx + dz * dz), lo, hi);
    return v(a.x + t * dx, a.y + t * (b.y - a.y), a.z + t * dz);
}

fn crossesCircle(a: V, b: V, x: f32, z: f32, radius: f32) bool {
    const center = v(x, 0, z);
    return distSquaredXZ(closestPointXZ(a, b, center, 0, 1), center) < radius * radius;
}

fn clearWalk(a: V, b: V) bool {
    return clearWalkIn(layout, a, b);
}

fn clearWalkIn(c: *const Layout, a: V, b: V) bool {
    if (@min(a.z, b.z) > c.solids_front + actor_radius) return true;
    // Allow an actor touching a prop to walk away along its tangent.
    const r = actor_radius - touch_eps;
    for (c.braziers.constSlice()) |bowl| if (crossesCircle(a, b, bowl.contact.x, bowl.contact.z, bowl.radius + r)) return false;
    for (c.blocks.constSlice()) |box| {
        if (!segmentNear(a, b, box.x, box.z, box.extentX() + r, box.extentZ() + r)) continue;
        var wide = Interval{};
        var deep = Interval{};
        if (wide.footprint(a, b, box, r, 0) or deep.footprint(a, b, box, 0, r)) return false;
        for ([_]f32{ -box.w, box.w }) |lx| {
            for ([_]f32{ -box.d, box.d }) |lz| {
                const corner = box.world(lx, lz);
                if (crossesCircle(a, b, corner.x, corner.y, r)) return false;
            }
        }
    }
    return true;
}

fn buildWaypoints(c: *const Layout) ![]V {
    const ring_count = 8;
    const margin = 0.04;
    const limits = c.walkable().inset(touch_eps);
    var points = std.ArrayList(V).init(gpa);
    errdefer points.deinit();
    for (c.blocks.constSlice()) |box| {
        for ([_]f32{ -1, 1 }) |sx| {
            for ([_]f32{ -1, 1 }) |sz| {
                const corner = box.world(sx * (box.w + actor_radius + margin), sz * (box.d + actor_radius + margin));
                if (!limits.contains(corner.x, corner.y)) continue;
                try points.append(v(corner.x, 0, corner.y));
            }
        }
    }
    for (c.braziers.constSlice()) |brazier| {
        const bowl = brazier.contact;
        const radius = (brazier.radius + actor_radius + margin) / @cos(@as(f32, std.math.pi) / ring_count);
        var ring: [ring_count]V = undefined;
        for (&ring, 0..) |*p, i| {
            const theta = @as(f32, @floatFromInt(i)) * (@as(f32, std.math.tau) / ring_count);
            p.* = v(bowl.x + radius * @cos(theta), 0, bowl.z + radius * @sin(theta));
        }
        // Keep clipped chord ends so an actor touching bowl and rim can follow the rim out to the edge.
        for (ring, 0..) |a, i| {
            const b = ring[(i + 1) % ring.len];
            var edge = Interval{};
            if (edge.rectangle(a, b, 0, 0, limits.hx, limits.hz)) {
                try points.append(v(a.x + (b.x - a.x) * edge.low, 0, a.z + (b.z - a.z) * edge.low));
                if (edge.high < 1) try points.append(v(a.x + (b.x - a.x) * edge.high, 0, a.z + (b.z - a.z) * edge.high));
            }
        }
    }
    var reachable: usize = 0;
    for (points.items) |p| if (clearWalkIn(c, p, p)) {
        points.items[reachable] = p;
        reachable += 1;
    };
    points.shrinkRetainingCapacity(reachable);
    return points.toOwnedSlice();
}

var routes = Routes{};

const Routes = struct {
    points: []V = &.{},
    edges: []u64 = &.{},
    distances: []f32 = &.{},
    settled: []bool = &.{},
    goals: [sim.foe_slots]?Goal = @splat(null),
    queries: u64 = 0,

    const Goal = struct { x: f32, z: f32, used: u64 };

    fn build(c: *const Layout) !Routes {
        var graph = Routes{};
        errdefer graph.deinit();
        graph.points = try buildWaypoints(c);
        const n = graph.points.len;
        const words = Bits.wordsFor(n);
        graph.edges = try gpa.alloc(u64, n * words);
        @memset(graph.edges, 0);
        graph.distances = try gpa.alloc(f32, n * graph.goals.len);
        graph.settled = try gpa.alloc(bool, n);
        for (graph.points, 0..) |a, i| {
            for (graph.points[i + 1 ..], i + 1..) |b, j| {
                if (!clearWalkIn(c, a, b)) continue;
                Bits.set(graph.edges[i * words ..][0..words], j);
                Bits.set(graph.edges[j * words ..][0..words], i);
            }
        }
        return graph;
    }

    fn deinit(graph: *Routes) void {
        gpa.free(graph.points);
        gpa.free(graph.edges);
        gpa.free(graph.distances);
        gpa.free(graph.settled);
    }

    // Terrain detours reuse cell centres. Keep the exact endpoint for the hero and ladder approaches.
    fn toGoal(graph: *Routes, c: *const Layout, to: V) []const f32 {
        const n = graph.points.len;
        var slot: usize = 0;
        graph.queries += 1;
        for (&graph.goals, 0..) |*entry, i| {
            if (entry.*) |*goal| {
                if (goal.x == to.x and goal.z == to.z) {
                    goal.used = graph.queries;
                    return graph.distances[i * n ..][0..n];
                }
                if (goal.used < graph.goals[slot].?.used) slot = i;
            } else {
                slot = i;
                break;
            }
        }
        graph.goals[slot] = .{ .x = to.x, .z = to.z, .used = graph.queries };
        const dist = graph.distances[slot * n ..][0..n];
        for (graph.points, dist) |p, *d| d.* = if (clearWalkIn(c, p, to)) distXZ(p, to) else std.math.inf(f32);
        @memset(graph.settled, false);
        const words = Bits.wordsFor(n);
        while (true) {
            var nearest = std.math.inf(f32);
            var next: usize = undefined;
            for (dist, graph.settled, 0..) |d, done, i| {
                if (!done and d < nearest) {
                    nearest = d;
                    next = i;
                }
            }
            if (std.math.isInf(nearest)) break;
            graph.settled[next] = true;
            var neighbors = Bits.iterate(graph.edges[next * words ..][0..words]);
            while (neighbors.next()) |j| {
                if (!graph.settled[j]) dist[j] = @min(dist[j], nearest + distXZ(graph.points[next], graph.points[j]));
            }
        }
        return dist;
    }
};

fn crossesTrunk(a: V, b: V, t: Tree) bool {
    const r = t.footRadius();
    const reach = r + actor_radius;
    if (!segmentNear(a, b, t.x, t.z, reach, reach)) return false;
    const pad = actor_radius - touch_eps;
    var interior = Interval{};
    if (interior.octagon(a.x - t.x, a.z - t.z, b.x - t.x, b.z - t.z, r, r)) return true;
    for (0..wood.rim.len) |i| {
        const u, const w = rimEdge(i, r);
        const p = v(t.x + u.x, 0, t.z + u.z);
        const q = v(t.x + w.x, 0, t.z + w.z);
        if (crossesCircle(a, b, p.x, p.z, pad) or crossesCircle(p, q, a.x, a.z, pad) or crossesCircle(p, q, b.x, b.z, pad)) return true;
    }
    return false;
}

fn skirtTrunks(from: V, target: V) V {
    var nearest: ?Tree = null;
    var best = std.math.inf(f32);
    for (layout.trees.constSlice()) |t| {
        if (!crossesTrunk(from, target, t)) continue;
        const d = distSquaredXZ(from, v(t.x, 0, t.z));
        if (d < best) {
            best = d;
            nearest = t;
        }
    }
    const t = nearest orelse return target;
    const cx = t.x - from.x;
    const cz = t.z - from.z;
    const d = distXZ(from, v(t.x, 0, t.z));
    const r = t.footRadius() / wood.apothem_ratio + actor_radius + 0.05;
    if (d < 1e-6) return v(from.x + r, 0, from.z);
    const side: f32 = if (cx * (target.z - from.z) - cz * (target.x - from.x) >= 0) 1 else -1;
    if (d <= r + 0.001) return v(from.x - side * cz / d * 0.5, 0, from.z + side * cx / d * 0.5);
    const angle = side * std.math.asin(r / d);
    const reach = @sqrt(d * d - r * r) + 0.1;
    const ux = (cx * @cos(angle) - cz * @sin(angle)) / d;
    const uz = (cx * @sin(angle) + cz * @cos(angle)) / d;
    return v(from.x + ux * reach, 0, from.z + uz * reach);
}

pub fn pursuitTarget(from: V, to: V, ladders: bool) V {
    ensure();
    return skirtTrunks(from, routeAroundBlocks(from, terrainWaypoint(from, to, ladders) orelse return from));
}

// Where to head on the way to `to` when the ground between rules out a straight walk: the farthest cell of
// the shortest climbable route still in a straight walk, or the ladder that route takes. Null when no route exists.
fn terrainWaypoint(from: V, to: V, ladders: bool) ?V {
    const ground = active_ground;
    if (ground.direct(.{ from.x, from.y, from.z }, .{ to.x, to.z })) return to;
    const goal = terrain.cellAt(to.x, to.z) orelse return to;
    const start = terrain.cellAt(from.x, from.z) orelse return to;
    const slot = @intFromBool(ladders);
    if (!regions_ready[slot]) {
        regions[slot].build(ground, ladders);
        regions_ready[slot] = true;
    }
    const region = regions[slot].of[goal];
    if (region != terrain.Regions.none and stranded[slot].region == region and stranded[slot].cells.isSet(start)) return null;
    const route = &paths[slot];
    if (paths_goal[slot] == null or paths_goal[slot].? != goal) {
        route.start(ground, goal, ladders);
        paths_goal[slot] = goal;
    }
    route.reach(start);
    if (std.math.isInf(route.dist[start])) {
        if (region != terrain.Regions.none) stranded[slot] = .{ .region = region, .cells = route.stranded() };
        return null;
    }
    var target: ?V = null;
    var c = start;
    for (0..32) |_| {
        if (c == goal) return if (target == null or ground.direct(.{ from.x, from.y, from.z }, .{ to.x, to.z })) to else target;
        if (route.via[c] >= 0) {
            const l = ground.ladders.get(@intCast(route.via[c]));
            const at = if (c == l.foot) l.back(-0.6) else l.back(0.6);
            return target orelse v(at[0], from.y, at[1]);
        }
        const next = route.next[c];
        const m = terrain.center(next);
        if (target != null and !ground.direct(.{ from.x, from.y, from.z }, m)) break;
        target = v(m[0], from.y, m[1]);
        c = next;
    }
    return target;
}

pub fn settle(pos: *V, fall: *f32, dt: f32) void {
    const floor = groundMap().rise(pos.x, pos.z);
    if (fall.* == 0 and pos.y - floor <= terrain.stride_reach) {
        pos.y = floor;
        return;
    }
    fall.* += terrain.gravity * dt;
    pos.y -= fall.* * dt;
    if (pos.y <= floor) {
        pos.y = floor;
        fall.* = 0;
    }
}

pub const Climb = struct {
    ladder: u8,
    // 0 at the foot, 1 at the top.
    t: f32,
    up: bool,

    pub const Pose = struct {
        weight: f32 = 0,
        beat: f32 = 0,
    };

    pub fn pose(climb: ?Climb) Pose {
        const c = climb orelse return .{};
        const ladders = &groundMap().ladders;
        if (c.ladder >= ladders.len) return .{};
        const ladder = ladders.get(c.ladder);
        const travel = c.t * (ladder.high - ladder.low);
        const remaining = (1 - c.t) * (ladder.high - ladder.low);
        return .{
            .weight = ease(@min(travel, remaining), 0, 0.25),
            .beat = @sin(travel * std.math.tau / 1.2),
        };
    }
};

const ladder_reach: f32 = 0.45;

pub fn ladderStart(pos: V, heading: V) ?Climb {
    const ground = groundMap();
    for (ground.ladders.constSlice(), 0..) |l, i| {
        if (!l.usable()) continue;
        const along = (pos.x - l.x) * l.dx + (pos.z - l.z) * l.dz;
        const across = @abs((pos.x - l.x) * l.dz - (pos.z - l.z) * l.dx);
        const into = heading.x * l.dx + heading.z * l.dz;
        if (across > ladder_reach) continue;
        if (@abs(pos.y - l.low) < terrain.climb and along > -(actor_radius + 0.2) and along <= 0 and into > 0.6) return .{ .ladder = @intCast(i), .t = 0, .up = true };
        if (@abs(pos.y - l.high) < terrain.climb and along >= 0 and along < actor_radius + 0.3 and into < -0.6) return .{ .ladder = @intCast(i), .t = 1, .up = false };
    }
    return null;
}

// True once the body steps off at the far end.
pub fn climbStep(c: *Climb, pos: *V, face: *V, dt: f32) bool {
    const ground = groundMap();
    if (c.ladder >= ground.ladders.len) return true;
    const l = ground.ladders.get(c.ladder);
    const rate = terrain.climb_speed / (l.high - l.low) * dt;
    c.t = std.math.clamp(if (c.up) c.t + rate else c.t - rate, 0, 1);
    const foot = l.back(actor_radius + 0.02);
    pos.* = v(foot[0], std.math.lerp(l.low, l.high, c.t), foot[1]);
    face.* = v(l.dx, 0, l.dz);
    if (c.up and c.t >= 1) {
        const top = l.back(-(actor_radius + 0.05));
        pos.* = v(top[0], l.high, top[1]);
        return true;
    }
    return !c.up and c.t <= 0;
}

fn routeAroundBlocks(from: V, to: V) V {
    if (clearWalk(from, to)) return to;
    const to_goal = routes.toGoal(layout, to);
    var best = std.math.inf(f32);
    var target = to;
    for (routes.points, to_goal) |p, rest| {
        const approach = distXZ(from, p);
        const length = approach + rest;
        if (approach < touch_eps or length >= best or !clearWalk(from, p)) continue;
        best = length;
        target = p;
    }
    return target;
}

test "the floor edge cannot squeeze a moving body into a cliff" {
    var w = world.World{ .floor_w = 8, .floor_d = 8 };
    defer w.deinit();
    w.terrain.levels[terrain.cellAt(3.25, 0.25).?] = 1;
    _ = try w.add(.{ .kind = .ladder, .x = 3.25, .z = -0.25 });
    try load(&w);
    defer {
        loaded = false;
        ensure();
    }
    const from = v(w.halfX() - actor_radius, 0, -0.34);
    const ground = groundMap();
    try std.testing.expect(ground.clear(from.x, from.z, actor_radius, terrain.climb));
    const to = move(from, v(from.x + 0.11, 0, from.z + 0.11));
    try std.testing.expect(ground.clear(to.x, to.z, actor_radius - touch_eps, terrain.climb));
}

test "a body walks off a ledge into a pit it fits but never wedges into a narrower slot" {
    var w = world.World{ .floor_w = 8, .floor_d = 8 };
    defer w.deinit();
    for (0..terrain.side) |j| for (0..terrain.side) |i| {
        const m = terrain.center(terrain.index(i, j));
        if (@abs(m[0]) > w.halfX() or @abs(m[1]) > w.halfZ()) continue;
        const slot = m[0] > 0 and m[0] < terrain.cell and @abs(m[1]) < 2;
        const pit = m[0] < -1.5;
        w.terrain.levels[terrain.index(i, j)] = if (slot or pit) 0 else 1;
    };
    try std.testing.expect(terrain.cell < 2 * actor_radius);
    try load(&w);
    defer {
        loaded = false;
        ensure();
    }
    const ground = groundMap();
    const dt: f32 = 1.0 / 60.0;
    for ([_]V{ v(1.2, terrain.step, 0), v(-0.8, terrain.step, 3) }, [_]f32{ terrain.step, 0 }) |start, rest| {
        var pos = start;
        var fall: f32 = 0;
        for (0..240) |_| {
            pos = move(pos, v(pos.x - 0.04, pos.y, pos.z));
            settle(&pos, &fall, dt);
        }
        try std.testing.expectEqual(rest, pos.y);
        try std.testing.expect(ground.clear(pos.x, pos.z, actor_radius - touch_eps, pos.y + terrain.climb));
    }
}

test "on rough ground a walking body always ends its step standing where it fits" {
    var prng = std.Random.DefaultPrng.init(7);
    const rand = prng.random();
    const dt: f32 = 1.0 / 60.0;
    defer {
        loaded = false;
        ensure();
    }
    const levels = [_]i8{ -1, 0, 0, 0, 1, 1 };
    for (0..48) |case| {
        var w = world.World{ .floor_w = 8, .floor_d = 8 };
        defer w.deinit();
        for (0..terrain.side) |j| for (0..terrain.side) |i| {
            const m = terrain.center(terrain.index(i, j));
            if (@abs(m[0]) > w.halfX() or @abs(m[1]) > w.halfZ()) continue;
            w.terrain.levels[terrain.index(i, j)] = levels[rand.uintLessThan(usize, levels.len)];
        };
        for (0..3) |_| {
            const yaw: f32 = @floatFromInt(90 * rand.uintLessThan(u32, 4));
            _ = try w.add(.{ .kind = .ramp, .x = rand.float(f32) * 5 - 2.5, .z = rand.float(f32) * 5 - 2.5, .yaw = yaw, .shape = .{ .w = 1.5, .d = 1 } });
        }
        try load(&w);
        const ground = groundMap();
        for (0..6) |_| {
            var pos = v(rand.float(f32) * 7 - 3.5, 0, rand.float(f32) * 7 - 3.5);
            pos.y = ground.rise(pos.x, pos.z);
            if (!ground.clear(pos.x, pos.z, actor_radius - touch_eps, pos.y + terrain.climb)) continue;
            var fall: f32 = 0;
            for (0..120) |frame| {
                const angle = rand.float(f32) * std.math.tau;
                pos = move(pos, v(pos.x + 0.07 * @cos(angle), pos.y, pos.z + 0.07 * @sin(angle)));
                settle(&pos, &fall, dt);
                if (fall != 0) continue;
                if (!ground.clear(pos.x, pos.z, actor_radius - touch_eps, pos.y + terrain.climb)) {
                    std.debug.print("wedged: case {d} frame {d} at {d:.3} {d:.3} {d:.3}\n", .{ case, frame, pos.x, pos.y, pos.z });
                    return error.Wedged;
                }
            }
        }
    }
}

test "a playtest can start on a raised step but cannot start in the pond" {
    var w = try world.loadBundled(world.terrain_fixture);
    defer w.deinit();
    try load(&w);
    defer {
        loaded = false;
        ensure();
    }
    try std.testing.expect(groundMap().wet(0, -7));
    try std.testing.expect(playtestStart(v(0, 0, -7)) == null);
    try std.testing.expectEqual(v(3, terrain.step, 4), playtestStart(v(3, 0, 4)).?);
}

test "waypoint routes preserve all-pairs costs and reuse alternating exact goals" {
    var w = try world.loadBundled(world.fixture_map);
    defer w.deinit();
    try loadEditor(&w);
    defer {
        loaded = false;
        ensure();
    }
    try std.testing.expectEqual(@as(usize, 0), routes.points.len);
    try load(&w);
    const n = routes.points.len;
    try std.testing.expect(n > 1);
    const pairs = try std.testing.allocator.alloc(f32, n * n);
    defer std.testing.allocator.free(pairs);
    for (routes.points, 0..) |a, i| {
        for (routes.points, pairs[i * n ..][0..n]) |b, *d| {
            d.* = if (clearWalk(a, b)) distXZ(a, b) else std.math.inf(f32);
        }
    }
    for (0..n) |k| {
        const through = pairs[k * n ..][0..n];
        for (0..n) |i| {
            const row = pairs[i * n ..][0..n];
            const to_k = row[k];
            for (row, through) |*d, from_k| d.* = @min(d.*, to_k + from_k);
        }
    }
    const pillar = gates()[0].pillars()[0];
    const face = pillar.z + pillar.d + actor_radius - touch_eps;
    const inside = v(pillar.x, 0, face - 0.001);
    const outside = v(pillar.x, 0, face + 0.001);
    try std.testing.expectEqual(terrain.cellAt(inside.x, inside.z), terrain.cellAt(outside.x, outside.z));
    const inner = routes.toGoal(layout, inside);
    for (inner) |d| try std.testing.expect(std.math.isInf(d));
    const outer = routes.toGoal(layout, outside);
    try std.testing.expect(std.mem.min(f32, outer) < std.math.inf(f32));
    for (outer, 0..) |actual, i| {
        var expected = std.math.inf(f32);
        for (routes.points, pairs[i * n ..][0..n]) |p, cost| {
            if (clearWalk(p, outside)) expected = @min(expected, cost + distXZ(p, outside));
        }
        if (std.math.isInf(expected)) try std.testing.expect(std.math.isInf(actual)) else
            try std.testing.expectApproxEqAbs(expected, actual, 0.0001);
    }
    try std.testing.expect(inner.ptr != outer.ptr);
    try std.testing.expect(inner.ptr == routes.toGoal(layout, inside).ptr);
    try std.testing.expect(outer.ptr == routes.toGoal(layout, outside).ptr);
    try std.testing.expect(routes.goals[2] == null);
}

test "arches admit a standing body, sight and blade through the doorway and block each at the jamb" {
    const arch = ruins()[0].site;
    const jamb = arch.x - arch.w * 0.775;
    const near = v(arch.x, 0, arch.z - 1.5);
    const far = v(arch.x, 0, arch.z + 1.5);
    try std.testing.expect(clearWalk(near, far));
    try std.testing.expectApproxEqAbs(far.z, move(near, far).z, 0.0001);
    try std.testing.expectEqual(far, pursuitTarget(near, far, false));
    try std.testing.expectEqual(clear_sight, sightCoverage(near, far));
    try std.testing.expect(clearStrike(v(near.x, 1.2, near.z), v(far.x, 1.2, far.z)));
    const crown_y = arch.top - 0.1;
    try std.testing.expect(!clearStrike(v(near.x, crown_y, near.z), v(far.x, crown_y, far.z)));
    const a = v(jamb, 0, near.z);
    const b = v(jamb, 0, far.z);
    try std.testing.expect(!clearWalk(a, b));
    try std.testing.expectApproxEqAbs(arch.z - arch.d - actor_radius, move(a, b).z, 0.0001);
    try std.testing.expectEqual(blocked_sight, sightCoverage(a, b));
    try std.testing.expect(!clearStrike(v(jamb, 0.8, a.z), v(jamb, 0.8, b.z)));
    try std.testing.expect(clearWalk(a, pursuitTarget(a, b, false)));
    const broken = ruins()[3].site;
    const stump = broken.x + broken.w * 0.775;
    try std.testing.expect(!clearStrike(v(stump, 0.3, broken.z - 1), v(stump, 0.3, broken.z + 1)));
    try std.testing.expect(clearStrike(v(stump, 1.3, broken.z - 1), v(stump, 1.3, broken.z + 1)));
}

test "trees block strikes below the crown, block sight and divert pursuit" {
    applyTrunks(.{});
    try std.testing.expect(trees().len >= 20);
    for (trees(), 0..) |t, i| {
        const side = v(t.x - t.radius() - actor_radius - 0.3, 0, t.z);
        const far = v(t.x + t.radius() + actor_radius + 0.3, 0, t.z);
        const trunk = &trunk_profiles[i];
        const chest = trunk.nodes[2].p;
        try std.testing.expect(!clearStrike(v(side.x, chest.y, chest.z), v(far.x, chest.y, chest.z)));
        try std.testing.expect(clearStrike(v(side.x, trunk_profiles[i].tip().y + 0.1, side.z), v(far.x, trunk_profiles[i].tip().y + 0.1, far.z)));
        try std.testing.expectEqual(blocked_sight, sightCoverage(side, far));
        try std.testing.expectEqual(clear_sight, sightCoverage(side, v(t.x, 0, t.z)));
        const r = t.footRadius();
        const grazing = v(t.x + r * 0.84, 0, t.z + r * 0.84);
        try std.testing.expectEqual(clear_sight, sightCoverage(grazing, v(grazing.x + 0.05, 0, grazing.z - 0.05)));
        const stopped = move(side, v(t.x, 0, t.z + 0.001));
        try std.testing.expect(distXZ(stopped, v(t.x, 0, t.z)) >= t.radius() + actor_radius - 0.0001);
        const detour = pursuitTarget(side, far, false);
        try std.testing.expect(!crossesCircle(side, detour, t.x, t.z, t.radius() + actor_radius) and distXZ(detour, far) > 0.1);
    }
}

fn rimDistance(p: V, t: Tree) f32 {
    const local = v(p.x - t.x, 0, p.z - t.z);
    var nearest = std.math.inf(f32);
    for (0..wood.rim.len) |i| {
        const a, const b = rimEdge(i, t.footRadius());
        nearest = @min(nearest, distXZ(closestPointXZ(a, b, local, 0, 1), local));
    }
    return if (wood.gauge(local.x, local.z) < t.footRadius()) -nearest else nearest;
}

test "a body pushed off a trunk clears its octagonal foot by its radius and a clear body stays put" {
    const t = Tree{ .x = 1, .z = -2, .scale = 1.1, .seed = 0, .snag = false };
    for (0..24) |ring| for (0..64) |step| {
        const angle = @as(f32, @floatFromInt(step)) * (std.math.tau / 64.0) + 0.01;
        const reach = (t.footRadius() + actor_radius) * @as(f32, @floatFromInt(ring)) / 20;
        const p = v(t.x + reach * @cos(angle), 0, t.z + reach * @sin(angle));
        const out = treeContact(p, t);
        if (rimDistance(p, t) >= actor_radius) try std.testing.expectEqual(p, out) else try std.testing.expectApproxEqAbs(actor_radius, rimDistance(out, t), 0.0001);
    };
}

test "edited tree recipes move the blade contact with the visible octagonal rings" {
    applyTrunks(.{ .tree = .{ .trunk = .windswept, .seed_variation = 471 }, .snag = .{ .trunk = .leaning, .seed_variation = 53 } });
    defer applyTrunks(.{});
    for (trunk_profiles[0..trees().len]) |*trunk| {
        for (trunk.nodes[0 .. trunk.len - 1], trunk.nodes[1..trunk.len]) |low, high| {
            const center = v((low.p.x + high.p.x) / 2, (low.p.y + high.p.y) / 2, (low.p.z + high.p.z) / 2);
            const radius = (low.r + high.r) / 2;
            const face = center.x + radius;
            try std.testing.expect(clearStrike(v(face + 0.003, center.y, center.z - 0.01), v(face + 0.003, center.y, center.z + 0.01)));
            try std.testing.expect(!clearStrike(v(face - 0.003, center.y, center.z - 0.01), v(face - 0.003, center.y, center.z + 0.01)));
        }
    }
}

test "trunk profiles keep the applied recipes across a reload" {
    const edited = Recipes{ .tree = .{ .trunk = .windswept, .seed_variation = 471 } };
    applyTrunks(edited);
    defer applyTrunks(.{});
    const before = trunk_profiles[0];
    var w = try world.loadBundled(world.fixture_map);
    defer w.deinit();
    try load(&w);
    try std.testing.expect(clearStrike(v(-100, 1, -100), v(-99, 1, -100)));
    try std.testing.expectEqual(before.len, trunk_profiles[0].len);
    for (before.nodes[0..before.len], trunk_profiles[0].nodes[0..before.len]) |a, b| try std.testing.expectEqual(a.p, b.p);
}

test "a blocker below the eye hides nothing past it, while one rising above the eye still does" {
    var w = try world.loadBundled(world.cliffs_fixture);
    defer w.deinit();
    try load(&w);
    defer {
        loaded = false;
        ensure();
    }
    applyTrunks(.{});
    var wall_top = -std.math.inf(f32);
    for (blocks()) |box| wall_top = @max(wall_top, box.top);
    const above = v(2.5, terrain.step, -1);
    try std.testing.expect(wall_top < sightEye(above));
    try std.testing.expectEqual(clear_sight, sightCoverage(above, v(-4, 0, -1)));
    try std.testing.expectEqual(blocked_sight, sightCoverage(v(-0.5, 0, -1), v(-4, 0, -1)));
    const trunk = trees()[1];
    try std.testing.expect(trunk_tops[1] > sightEye(above));
    try std.testing.expectEqual(blocked_sight, sightCoverage(v(2.5, terrain.step, trunk.z), v(-3.5, 0, trunk.z)));
}

test "a merged ruin box stands as tall as the tallest stone it covers below body height" {
    var w = world.World{};
    defer w.deinit();
    _ = try w.add(.{ .kind = .wall, .x = 0, .z = 0, .shape = .{ .w = 1.6, .d = 0.45, .top = 2.2 } });
    try load(&w);
    defer {
        loaded = false;
        ensure();
    }
    const fabric = masonry.Fabric.build(siteOf(w.placements.items[0]));
    var tallest: f32 = masonry.floor_y;
    for (fabric.stones[0..fabric.count]) |stone| if (stone.localFootprint(masonry.body_height)) |foot| {
        tallest = @max(tallest, foot.top);
    };
    var top: f32 = masonry.floor_y;
    for (blocks()) |box| top = @max(top, box.top);
    try std.testing.expectEqual(tallest, top);
}

test "strikes can skim the gatepost face and cross over brazier rims" {
    const gate = gates()[0];
    const front = gate.z + pillar_depth / 2;
    try std.testing.expect(!clearStrike(v(0, lintel_y, gate.z - 1), v(0, lintel_y, gate.z + 1)));
    try std.testing.expect(!clearStrike(v(0.7, 1, front - 0.002), v(2.1, 1, front - 0.002)));
    try std.testing.expect(clearStrike(v(0.7, 1, front + 0.002), v(2.1, 1, front + 0.002)));
    const b = braziers()[0].pos;
    try std.testing.expect(!clearStrike(v(b.x - 1, 0.3, b.z), v(b.x + 1, 0.3, b.z)));
    try std.testing.expect(clearStrike(v(b.x - 1, b.y, b.z), v(b.x + 1, b.y, b.z)));
    try std.testing.expect(clearStrike(v(b.x - 1, 0.05, b.z + 0.36), v(b.x + 1, 0.05, b.z + 0.36)));
}

test "a seated brazier carries its light, strikes and walking footprint through its pose" {
    var w = world.World{};
    defer w.deinit();
    _ = try w.add(.{ .kind = .brazier, .x = 3, .z = 2, .yaw = 45, .lean = 30, .lean_dir = 90, .scale = 2, .lift = 1 });
    try load(&w);
    defer {
        loaded = false;
        ensure();
    }
    const bowl = braziers()[0];
    try std.testing.expectApproxEqAbs(@as(f32, 3 + (brazier_y - floor_y)), bowl.pos.x, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2), bowl.pos.z, 0.0001);
    const p = v(0.12, 0.35, -0.21);
    const back = bowl.local(bowl.world(p));
    try std.testing.expectApproxEqAbs(p.x, back.x, 0.0001);
    try std.testing.expectApproxEqAbs(p.y, back.y, 0.0001);
    try std.testing.expectApproxEqAbs(p.z, back.z, 0.0001);
    try std.testing.expect(!clearStrike(bowl.world(v(-1, 0.3, 0)), bowl.world(v(1, 0.3, 0))));
    try std.testing.expect(clearStrike(bowl.world(v(-1, brazier_y, 0)), bowl.world(v(1, brazier_y, 0))));
    const contact = move(v(bowl.contact.x, 0, 5), bowl.contact);
    try std.testing.expectApproxEqAbs(actor_radius + bowl.radius, distXZ(contact, bowl.contact), 0.0001);
}

test "a wall at yaw 30 blocks a segment through its centre and admits one just past its rotated end" {
    var w = world.World{};
    defer w.deinit();
    _ = try w.add(.{ .kind = .wall, .x = 2, .z = -1, .yaw = 30, .shape = .{ .w = 1.6, .d = 0.45, .top = 2.2 } });
    try load(&w);
    defer {
        loaded = false;
        ensure();
    }
    const turn = masonry.Turn.of(30);
    const run = turn.apply(1, 0);
    const through = turn.apply(0, 1);
    const center = v(2, 0, -1);
    const offsetAlong = struct {
        fn at(c: V, r: @TypeOf(run), t: @TypeOf(through), along: f32, across: f32) V {
            return v(c.x + r.x * along + t.x * across, 0, c.z + r.y * along + t.y * across);
        }
    }.at;
    const a = offsetAlong(center, run, through, 0, -2);
    const b = offsetAlong(center, run, through, 0, 2);
    try std.testing.expect(!clearWalk(a, b));
    try std.testing.expectEqual(blocked_sight, sightCoverage(a, b));
    try std.testing.expect(!clearStrike(v(a.x, 0.8, a.z), v(b.x, 0.8, b.z)));
    const stopped = move(a, b);
    try std.testing.expectApproxEqAbs(@as(f32, 0.45 + actor_radius), -(through.x * (stopped.x - center.x) + through.y * (stopped.z - center.z)), 0.001);
    const past = 1.6 + actor_radius + 0.05;
    const c = offsetAlong(center, run, through, past, -2);
    const d = offsetAlong(center, run, through, past, 2);
    try std.testing.expect(clearWalk(c, d));
    try std.testing.expectEqual(clear_sight, sightCoverage(c, d));
    try std.testing.expect(clearStrike(v(c.x, 0.8, c.z), v(d.x, 0.8, d.z)));
    try std.testing.expectApproxEqAbs(d.x, move(c, d).x, 0.0001);
    const detour = pursuitTarget(a, b, false);
    try std.testing.expect(clearWalk(a, detour) and distXZ(detour, b) > 0.1);
}

test "a loaded map's floor rectangle clamps movement at its own edge" {
    var w = world.World{ .floor_w = 20, .floor_d = 12 };
    defer w.deinit();
    try load(&w);
    defer {
        loaded = false;
        ensure();
    }
    const stopped = move(v(0, 0, 0), v(30, 0, 30));
    try std.testing.expectApproxEqAbs(@as(f32, 10 - actor_radius), stopped.x, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 6 - actor_radius), stopped.z, 0.0001);
    try std.testing.expectEqual(@as(usize, 0), blocks().len);
}
