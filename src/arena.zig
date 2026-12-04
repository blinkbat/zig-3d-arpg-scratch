const std = @import("std");
const V = @import("raylib").Vector3;
const v = V.init;

const nav = @import("arena_navigation.zig");
const Routes = nav.Routes;
const clearWalkIn = nav.clearWalkIn;
pub const visibility = @import("arena_sight.zig");
pub const SightBlocks = visibility.SightBlocks;
pub const Coverage = visibility.Coverage;
pub const masonry = @import("masonry.zig");
pub const terrain = @import("terrain.zig");
const world = @import("world.zig");
const wood = @import("trunks.zig");
const sim = @import("game.zig");
const wardrobe = @import("wardrobe.zig");
pub const floor_y = masonry.floor_y;
pub const pillar_x: f32 = 1.4;
pub const pillar_width: f32 = 0.65;
pub const pillar_depth: f32 = 0.71;
pub const pillar_top: f32 = 2.41;
pub const lintel_y: f32 = 2.62;
pub const lintel_size = v(3.55, 0.43, 0.78);
pub const brazier_y: f32 = 0.66;
pub const brazier_radius: f32 = 0.45;
pub const brazier_base_radius: f32 = 0.24;
pub const brazier_sides = 10;
pub const brazier_lip_drop: f32 = 0.04;
pub const brazier_lip_y: f32 = brazier_y - brazier_lip_drop;
const brazier_taper = (brazier_radius - brazier_base_radius) / (brazier_lip_y - floor_y);

// The bowl's corner radius at local height `y`, from the base at the floor to the rim at the lip.
pub fn brazierRadiusAt(y: f32) f32 {
    return brazier_base_radius + (y - floor_y) * brazier_taper;
}
pub const actor_radius: f32 = 0.36;
pub const touch_eps: f32 = 0.00001;
// How far a body reaches when testing where it fits; touching a wall still fits.
pub const body_clearance = actor_radius - touch_eps;

pub const max_gates = 32;
pub const max_braziers = 32;
pub const max_drawn_gates = PlacementCap.gates.drawn();
pub const max_drawn_braziers = PlacementCap.braziers.drawn();
pub const max_ruins = 128;
pub const max_blocks = max_gates * Gate.pillar_count + max_ruins * masonry.max_stones + max_chests;
pub const max_sight_blocks = max_blocks + max_gates;
pub const max_trees = 1024;
pub const max_birds = 64;
pub const max_spawns = 32;
pub const max_chests = 32;
pub const max_items = 64;

pub const PlacementCap = enum {
    gates, braziers, ruins, trees, spawns, ramps, ladders, birds, items, chests,

    pub fn of(kind: world.Kind) ?PlacementCap {
        return switch (kind) {
            .gate => .gates,
            .brazier, .standing_torch, .wall_torch => .braziers,
            .arch, .pier, .wall => .ruins,
            .tree, .bush, .snag => .trees,
            .pib, .slime, .bloat, .golem => .spawns,
            .ramp => .ramps,
            .ladder => .ladders,
            .grass => null,
            .bird => .birds,
            .cracked_soul => .items,
            .chest => .chests,
        };
    }

    pub fn limit(cap: PlacementCap) usize {
        return switch (cap) {
            .gates => max_gates,
            .braziers => max_braziers,
            .ruins => max_ruins,
            .trees => max_trees,
            .spawns => max_spawns,
            .birds => max_birds,
            .items => max_items,
            .chests => max_chests,
            .ramps => terrain.max_ramps,
            .ladders => terrain.max_ladders,
        };
    }

    // The editor's placement ghost draws beside a full map.
    pub fn drawn(cap: PlacementCap) usize {
        return cap.limit() + 1;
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

    pub fn stones(g: Gate) [pillar_count + 1]Block {
        return g.pillars() ++ [_]Block{g.lintel()};
    }
};

pub const Brazier = struct {
    kind: @import("world.zig").Kind = .brazier,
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

    pub fn torchHead(b: Brazier) V {
        return if (b.kind == .wall_torch) v(0, 1.28, 0.31) else v(0, 1.19, 0);
    }

    pub fn grounded(b: Brazier) bool {
        return b.kind != .wall_torch;
    }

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

pub const Chest = struct {
    x: f32,
    z: f32,
    // The ground it stands on, above the floor.
    y: f32 = 0,
    turn: masonry.Turn = .{},
    item: world.Item = .cracked_soul,

    pub fn block(c: Chest) Block {
        const size = @import("chest.zig");
        return .{ .x = c.x, .z = c.z, .w = size.half_width, .d = size.half_depth, .top = floor_y + c.y + size.height, .bottom = floor_y + c.y, .turn = c.turn };
    }
};

pub fn chestOf(p: world.Placement) Chest {
    return .{ .x = p.x, .z = p.z, .y = p.lift, .turn = .of(p.yaw), .item = p.item };
}

pub const Layout = struct {
    showers: bool = false,
    half_x: f32 = world.default_floor / 2,
    half_z: f32 = world.default_floor / 2,
    start: V = v(0, 0, 0),
    start_yaw: f32 = 0,
    gates: std.BoundedArray(Gate, PlacementCap.limit(.gates)) = .{},
    items: std.BoundedArray(V, PlacementCap.limit(.items)) = .{},
    chests: std.BoundedArray(Chest, PlacementCap.limit(.chests)) = .{},
    birds: std.BoundedArray(world.Placement, PlacementCap.limit(.birds)) = .{},
    braziers: std.BoundedArray(Brazier, PlacementCap.limit(.braziers)) = .{},
    ruins: std.BoundedArray(Ruin, PlacementCap.limit(.ruins)) = .{},
    blocks: std.BoundedArray(Block, max_blocks) = .{},
    trees: std.BoundedArray(Tree, PlacementCap.limit(.trees)) = .{},
    spawns: std.BoundedArray(Spawn, PlacementCap.limit(.spawns)) = .{},
    cuts: wardrobe.Cuts = .{},
    solids_front: f32 = -std.math.inf(f32),
    upper_sight_from: f32 = std.math.inf(f32),
    // Chests follow these in `blocks`: they stop bodies and blades but are too low to hide anything.
    opaque_blocks: usize = 0,

    fn floor(c: *const Layout) world.Floor {
        return .{ .hx = c.half_x, .hz = c.half_z };
    }

    pub fn walkable(c: *const Layout) world.Floor {
        return c.floor().inset(actor_radius);
    }
};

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
        .scale = if (p.kind == .bush) p.scale * wood.bush_scale else p.scale,
        .bush = p.kind == .bush,
        .seed = p.seed,
        .snag = p.kind == .snag,
        .turn = .of(p.yaw),
        .lean = .degrees(p.lean, p.lean_dir),
        .lift = p.lift,
        .style = p.style,
    };
}

// Seated placements carry their ground in `lift`; foes stand on it.
pub fn foeKind(kind: world.Kind) ?FoeKind {
    return world.sameTag(FoeKind, kind);
}

pub fn spawnOf(p: world.Placement) Spawn {
    return .{ .kind = foeKind(p.kind).?, .pos = v(p.x, p.lift, p.z), .yaw = p.yaw };
}

pub fn fitted(value: anytype, fitting: wardrobe.Fitting) @TypeOf(value) {
    var dressed = value;
    dressed.fitting = fitting;
    return dressed;
}

pub fn gateOf(p: world.Placement) Gate {
    return .{ .x = p.x, .z = p.z, .y = p.lift, .seed = p.seed };
}

pub fn brazierOf(p: world.Placement) Brazier {
    const turn = masonry.Turn.of(p.yaw);
    const lean = wood.Lean.degrees(p.lean, p.lean_dir);
    var b = Brazier{
        .kind = p.kind,
        .pos = undefined,
        .foot = v(p.x, floor_y + p.lift, p.z),
        .scale = p.scale,
        .axis_x = lean.afterTurn(turn, v(1, 0, 0)),
        .axis_y = lean.apply(v(0, 1, 0)),
        .axis_z = lean.afterTurn(turn, v(0, 0, 1)),
        .contact = undefined,
        .radius = undefined,
        .seed = p.seed,
    };
    if (p.kind != .brazier) {
        b.pos = b.world(b.torchHead());
        b.radius = 0.09 * p.scale;
        b.contact = b.pos;
        return b;
    }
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
    try addFabricSection(list, fabric, null);
}

fn addRuinBlocks(list: anytype, ruin: *const Ruin, eye: ?f32) !void {
    const section: ?f32 = if (eye) |height| section: {
        const local = height - ruin.site.lift;
        if (local < floor_y) return;
        break :section if (local >= masonry.body_height) local else null;
    } else null;
    const first = list.len;
    try addFabricSection(list, &ruin.fabric, section);
    for (list.slice()[first..]) |*box| {
        box.top += ruin.site.lift;
        box.bottom += ruin.site.lift;
    }
}

fn addFabricSection(list: anytype, fabric: *const masonry.Fabric, eye: ?f32) !void {
    const start = list.len;
    const result = &list.buffer;
    var n: usize = list.len;
    for (fabric.stones[0..fabric.count]) |stone| {
        var foot = (if (eye) |y| stone.localSection(y, .at) else stone.localFootprint(masonry.body_height)) orelse continue;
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

pub fn testArena() !*Arena {
    var fixture = try world.loadBundled(world.fixture_map);
    defer fixture.deinit();
    const scene = try Arena.create();
    errdefer scene.destroy();
    try scene.load(&fixture);
    return scene;
}

pub const Arena = struct {
    loaded_layout: Layout = .{},
    staging: Layout = .{},
    generation: u64 = 0,
    grounds: [2]terrain.Ground = undefined,
    current_ground: usize = 0,
    trunk_profiles: [max_trees]wood.Limb = undefined,
    trunk_tops: [max_trees]f32 = undefined,
    trunk_reach: [max_trees]f32 = undefined,
    trunks_ready: bool = false,
    // The recipes the trunk profiles follow; they outlive a load, which only invalidates the profiles.
    trunk_recipes: Recipes = .{},
    navigation: nav.Navigation = .{},
    sight_sections: [visibility.SightSource.count]SightSection = @splat(.{}),

    const SightSection = struct {
        map: u64 = 0,
        eye: f32 = 0,
        blocks: std.BoundedArray(Block, max_sight_blocks) = .{},
    };

    pub fn create() !*Arena {
        const self = try gpa.create(Arena);
        self.* = .{};
        self.grounds[0].build(&.{});
        return self;
    }

    pub fn destroy(self: *Arena) void {
        self.navigation.deinit();
        gpa.destroy(self);
    }

    pub fn version(self: *const Arena) u64 {
        return self.generation;
    }

    pub fn hasShowers(self: *const Arena) bool {
        return self.loaded_layout.showers;
    }

    pub fn halfX(self: *const Arena) f32 {
        return self.loaded_layout.half_x;
    }

    pub fn halfZ(self: *const Arena) f32 {
        return self.loaded_layout.half_z;
    }

    pub fn heroStart(self: *const Arena) V {
        return self.loaded_layout.start;
    }

    pub fn heroStartYaw(self: *const Arena) f32 {
        return self.loaded_layout.start_yaw;
    }

    pub fn groundMap(self: *const Arena) *const terrain.Ground {
        return &self.grounds[self.current_ground];
    }

    pub fn rise(self: *const Arena, x: f32, z: f32) f32 {
        return self.groundMap().rise(x, z);
    }

    pub fn floorAt(self: *const Arena, x: f32, z: f32) f32 {
        return floor_y + self.rise(x, z);
    }

    pub fn gates(self: *const Arena) []const Gate {
        return self.loaded_layout.gates.constSlice();
    }

    pub fn items(self: *const Arena) []const V {
        return self.loaded_layout.items.constSlice();
    }

    pub fn chests(self: *const Arena) []const Chest {
        return self.loaded_layout.chests.constSlice();
    }

    pub fn birds(self: *const Arena) []const world.Placement {
        return self.loaded_layout.birds.constSlice();
    }

    pub fn braziers(self: *const Arena) []const Brazier {
        return self.loaded_layout.braziers.constSlice();
    }

    pub fn ruins(self: *const Arena) []const Ruin {
        return self.loaded_layout.ruins.constSlice();
    }

    pub fn blocks(self: *const Arena) []const Block {
        return self.loaded_layout.blocks.constSlice();
    }

    pub fn opaqueBlocks(self: *const Arena) []const Block {
        return self.blocks()[0..self.loaded_layout.opaque_blocks];
    }

    pub fn trees(self: *const Arena) []const Tree {
        return self.loaded_layout.trees.constSlice();
    }

    pub fn trunkRecipes(self: *const Arena) Recipes {
        return self.trunk_recipes;
    }

    pub fn spawns(self: *const Arena) []const Spawn {
        return self.loaded_layout.spawns.constSlice();
    }

    pub fn firstSpawn(self: *const Arena, kind: FoeKind) ?usize {
        for (self.spawns(), 0..) |spawn, i| if (spawn.kind == kind) return i;
        return null;
    }

    // One table for play and the editor: each load and each edit keeps every worn cut in its slot.
    pub fn cuts(self: *const Arena) *const wardrobe.Cuts {
        return &self.loaded_layout.cuts;
    }

    pub fn syncCuts(self: *Arena, placements: []const world.Placement) !void {
        try self.loaded_layout.cuts.sync(placements);
    }

    pub fn load(self: *Arena, w: *const world.World) !void {
        try self.stage(w);
        try self.activatePlay();
    }

    pub fn loadEditor(self: *Arena, w: *const world.World) !void {
        try self.stage(w);
        self.activate(.{});
    }

    pub fn loadPlaytest(self: *Arena, w: *const world.World, target: V) !?V {
        try self.stage(w);
        const spot = startIn(&self.staging, &self.grounds[1 - self.current_ground], target) orelse return null;
        try self.activatePlay();
        return spot;
    }

    pub fn validateEditor(self: *Arena, w: *const world.World) !void {
        try self.stage(w);
    }

    fn stage(self: *Arena, w: *const world.World) !void {
        if (w.count(.ladder) > PlacementCap.limit(.ladders)) return error.TooManyLadders;
        if (w.count(.ramp) > PlacementCap.limit(.ramps)) return error.TooManyRamps;
        const ground = &self.grounds[1 - self.current_ground];
        ground.buildSurface(w);
        self.staging = .{ .half_x = w.halfX(), .half_z = w.halfZ(), .start = v(w.start.x, ground.rise(w.start.x, w.start.z), w.start.z), .start_yaw = w.start.yaw, .cuts = self.loaded_layout.cuts };
        const next = &self.staging;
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
                .items => next.items.append(v(p.x, p.lift, p.z)) catch return error.TooManyItems,
                .chests => next.chests.append(chestOf(p)) catch return error.TooManyChests,
                .birds => next.birds.append(p) catch return error.TooManyBirds,
                .ramps, .ladders => {},
            }
        }
        if (sim.slotsNeeded(next.spawns.constSlice()) > sim.foe_slots) return error.TooManySpawns;
        for (next.gates.constSlice()) |gate| {
            next.blocks.appendSlice(&gate.pillars()) catch return error.TooManyBlocks;
            next.upper_sight_from = @min(next.upper_sight_from, gate.lintel().bottom);
        }
        for (next.ruins.constSlice()) |*ruin| {
            next.upper_sight_from = @min(next.upper_sight_from, masonry.body_height + ruin.site.lift);
            try addRuinBlocks(&next.blocks, ruin, null);
        }
        next.opaque_blocks = next.blocks.len;
        for (next.chests.constSlice()) |c| next.blocks.append(c.block()) catch return error.TooManyBlocks;
        for (next.braziers.constSlice()) |b| next.solids_front = @max(next.solids_front, b.contact.z + b.radius);
        for (next.blocks.constSlice()) |box| next.solids_front = @max(next.solids_front, box.z + box.extentZ());
        for (ground.ladders.slice()) |*ladder| {
            if (!ladder.usable) continue;
            ladder.usable = clearOfProps(next, ladder.endpoint(.foot)) and clearOfProps(next, ladder.endpoint(.top));
        }
    }

    fn activatePlay(self: *Arena) !void {
        self.grounds[1 - self.current_ground].prepareRoutes();
        self.activate(try Routes.build(&self.staging));
    }

    fn activate(self: *Arena, next_routes: Routes) void {
        self.navigation.replaceRoutes(next_routes);
        self.trunks_ready = false;
        self.loaded_layout = self.staging;
        self.current_ground = 1 - self.current_ground;
        self.generation += 1;
    }

    pub fn applyTrunks(self: *Arena, recipes: Recipes) void {
        if (self.trunks_ready and recipes.sameTrunks(self.trunk_recipes)) return;
        const n = self.loaded_layout.trees.len;
        for (self.loaded_layout.trees.constSlice(), self.trunk_profiles[0..n], self.trunk_tops[0..n], self.trunk_reach[0..n]) |t, *profile, *top, *reach| {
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
        self.trunk_recipes = recipes;
        self.trunks_ready = true;
    }

    fn ensureTrunks(self: *Arena) void {
        if (self.loaded_layout.trees.len != 0 and !self.trunks_ready) self.applyTrunks(self.trunk_recipes);
    }

    pub fn floorClearance(self: *const Arena, p: V) f32 {
        return self.loaded_layout.floor().clearance(p.x, p.z);
    }

    pub fn flightFloor(self: *Arena, p: V) f32 {
        var height = self.groundMap().top(p.x, p.z);
        for (self.gates()) |gate| for (gate.stones()) |box| {
            if (box.within(p.x, p.z, actor_radius)) height = @max(height, box.top - floor_y);
        };
        for (self.chests()) |c| {
            const box = c.block();
            if (box.within(p.x, p.z, actor_radius)) height = @max(height, box.top - floor_y);
        }
        for (self.ruins()) |*ruin| {
            const bounds = ruin.site.bounds();
            if (!bounds.within(p.x, p.z, actor_radius)) continue;
            const local = bounds.local(p.x, p.z);
            for (ruin.fabric.stones[0..ruin.fabric.count]) |stone| {
                const box = stone.localFootprint(std.math.inf(f32)) orelse continue;
                if (box.within(local.x, local.y, actor_radius)) height = @max(height, box.top + ruin.site.lift - floor_y);
            }
        }
        self.ensureTrunks();
        for (self.loaded_layout.trees.constSlice(), 0..) |tree, i| {
            const reach = self.trunk_reach[i] + actor_radius;
            if (@abs(p.x - tree.x) > reach or @abs(p.z - tree.z) > reach) continue;
            const limb = &self.trunk_profiles[i];
            for (limb.nodes[0 .. limb.len - 1], limb.nodes[1..limb.len]) |a, b| {
                var t = Interval{};
                if (!t.octagon(p.x - a.p.x, p.z - a.p.z, p.x - b.p.x, p.z - b.p.z, a.r + actor_radius, b.r + actor_radius)) continue;
                const highest = if (b.p.y >= a.p.y) t.high else t.low;
                height = @max(height, std.math.lerp(a.p.y, b.p.y, highest) - floor_y);
            }
        }
        for (self.braziers()) |b| {
            if (!b.grounded()) continue;
            const r = b.radius + actor_radius;
            if (distSquaredXZ(p, b.contact) < r * r) height = @max(height, b.pos.y - floor_y);
        }
        return height;
    }

    pub fn move(self: *const Arena, from: V, next: V) V {
        const steps: usize = @max(1, @as(usize, @intFromFloat(@ceil(distXZ(from, next) / (actor_radius * 0.5)))));
        if (steps == 1) return moveStep(&self.loaded_layout, self.groundMap(), from, next);
        const scale = 1 / @as(f32, @floatFromInt(steps));
        const delta = v((next.x - from.x) * scale, (next.y - from.y) * scale, (next.z - from.z) * scale);
        var pos = from;
        for (0..steps) |_| pos = moveStep(&self.loaded_layout, self.groundMap(), pos, v(pos.x + delta.x, pos.y + delta.y, pos.z + delta.z));
        return pos;
    }

    pub fn playtestStart(self: *const Arena, target: V) ?V {
        return startIn(&self.loaded_layout, self.groundMap(), target);
    }

    pub fn sight(self: *Arena) visibility.Geometry {
        self.ensureTrunks();
        return .{ .area = self, .trunk_tops = self.trunk_tops[0..self.trees().len] };
    }

    pub fn sightBlocksAt(self: *Arena, eye: f32, source: visibility.SightSource) []const Block {
        if (eye < self.loaded_layout.upper_sight_from) return self.opaqueBlocks();
        const cache = &self.sight_sections[source.index()];
        if (cache.map == self.groundMap().serial and cache.eye == eye) return cache.blocks.constSlice();
        cache.blocks.len = 0;
        for (self.gates()) |gate| for (gate.stones()) |box| {
            if (visibility.spansEye(box.bottom, box.top, eye)) cache.blocks.appendAssumeCapacity(box);
        };
        for (self.ruins()) |*ruin| addRuinBlocks(&cache.blocks, ruin, eye) catch unreachable;
        cache.map = self.groundMap().serial;
        cache.eye = eye;
        return cache.blocks.constSlice();
    }

    pub fn clearStrike(self: *Arena, a: V, b: V) bool {
        self.ensureTrunks();
        for (self.loaded_layout.trees.constSlice(), self.trunk_profiles[0..self.loaded_layout.trees.len], self.trunk_reach[0..self.loaded_layout.trees.len]) |tree, *limb, reach| {
            if (!segmentNear(a, b, tree.x, tree.z, reach, reach)) continue;
            for (limb.nodes[0 .. limb.len - 1], limb.nodes[1..limb.len]) |first, second| {
                if (first.p.y == second.p.y) continue;
                const lo, const hi = if (first.p.y < second.p.y) .{ first, second } else .{ second, first };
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
        for (self.loaded_layout.gates.constSlice()) |gate| {
            for (gate.stones()) |box| {
                var t = Interval{};
                if (t.solid(a, b, box)) return false;
            }
        }
        for (self.loaded_layout.chests.constSlice()) |c| {
            var t = Interval{};
            if (t.solid(a, b, c.block())) return false;
        }
        for (self.loaded_layout.ruins.constSlice()) |*ruin| {
            var bounds = Interval{};
            if (!bounds.footprint(a, b, ruin.site.bounds(), 0, 0)) continue;
            const la = v(a.x, a.y - ruin.site.lift, a.z);
            const lb = v(b.x, b.y - ruin.site.lift, b.z);
            for (ruin.fabric.stones[0..ruin.fabric.count]) |stone| if (hitsStone(la, lb, stone)) return false;
        }
        for (self.loaded_layout.braziers.constSlice()) |brazier| {
            const start = brazier.local(a);
            const end = brazier.local(b);
            var t = Interval{};
            if (brazier.kind != .brazier) {
                const head = brazier.torchHead();
                const low: f32 = if (brazier.grounded()) floor_y else head.y - 0.41;
                if (t.slab(start.y, end.y, low, head.y) and t.slab(start.x, end.x, -0.065, 0.065) and
                    t.slab(start.z, end.z, head.z - 0.065, head.z + 0.065)) return false;
                continue;
            }
            if (!t.slab(start.y, end.y, floor_y, brazier_lip_y)) continue;
            const half_angle: f32 = @as(f32, std.math.pi) / brazier_sides;
            const ra = brazierRadiusAt(start.y) * @cos(half_angle);
            const rb = brazierRadiusAt(end.y) * @cos(half_angle);
            for (0..brazier_sides) |i| {
                const angle = half_angle * @as(f32, @floatFromInt(2 * i));
                const nx = @cos(angle);
                const nz = @sin(angle);
                const da = start.x * nx + start.z * nz - ra;
                const db = end.x * nx + end.z * nz - rb;
                if (!t.clip(da, db)) break;
            } else return false;
        }
        return self.clearOfGround(a, b);
    }

    fn clearOfGround(self: *const Arena, a: V, b: V) bool {
        const ground = self.groundMap();
        if (ground.flat) return true;
        if (a.y < self.floorAt(a.x, a.z) - ground_skin) return false;
        var line = terrain.March.init(.{ a.x, a.z }, .{ b.x, b.z });
        line.n += 1; // Strike rays also sample the far end of a vertical segment.
        while (line.nextFraction()) |t| {
            if (std.math.lerp(a.y, b.y, t) < self.floorAt(std.math.lerp(a.x, b.x, t), std.math.lerp(a.z, b.z, t)) - ground_skin) return false;
        }
        return true;
    }

    fn clearWalk(self: *const Arena, a: V, b: V) bool {
        return clearWalkIn(&self.loaded_layout, a, b);
    }

    pub fn pursuitTarget(self: *Arena, from: V, to: V, ladders: bool) V {
        return self.navigation.pursuitTarget(&self.loaded_layout, self.groundMap(), from, to, ladders);
    }

    pub fn settle(self: *const Arena, pos: *V, fall: *f32, dt: f32) void {
        const floor = self.groundMap().rise(pos.x, pos.z);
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

    pub fn ladderStart(self: *const Arena, pos: V, heading: V) ?Climb {
        const ground = self.groundMap();
        for (ground.ladders.constSlice(), 0..) |l, i| {
            if (!l.usable) continue;
            const along = (pos.x - l.x) * l.dx + (pos.z - l.z) * l.dz;
            const across = @abs((pos.x - l.x) * l.dz - (pos.z - l.z) * l.dx);
            const into = heading.x * l.dx + heading.z * l.dz;
            if (across > ladder_reach) continue;
            if (@abs(pos.y - l.low) < terrain.climb and along > -ladder_mount_foot and along <= 0 and into > ladder_mount_facing) return .{ .ladder = @intCast(i), .t = 0, .up = true };
            if (@abs(pos.y - l.high) < terrain.climb and along >= 0 and along < ladder_mount_top and into < -ladder_mount_facing) return .{ .ladder = @intCast(i), .t = 1, .up = false };
        }
        return null;
    }

    // True once the body steps off at the far end.
    pub fn climbStep(self: *const Arena, c: *Climb, pos: *V, face: *V, dt: f32) bool {
        const ground = self.groundMap();
        if (c.ladder >= ground.ladders.len) return true;
        const l = ground.ladders.get(c.ladder);
        const rate = terrain.climb_speed / (l.high - l.low) * dt;
        c.t = std.math.clamp(if (c.up) c.t + rate else c.t - rate, 0, 1);
        pos.* = l.endpoint(.foot);
        pos.y = std.math.lerp(l.low, l.high, c.t);
        face.* = v(l.dx, 0, l.dz);
        if (c.up and c.t >= 1) {
            pos.* = l.endpoint(.top);
            return true;
        }
        return !c.up and c.t <= 0;
    }
};

const gpa = std.heap.page_allocator;

const Recipes = @import("generation.zig").Recipes;

fn avoidCircle(p: *V, cx: f32, cz: f32, radius: f32) bool {
    const dx = p.x - cx;
    const dz = p.z - cz;
    const square = dx * dx + dz * dz;
    if (square >= radius * radius) return false;
    if (square < 1e-10) {
        p.z = cz + radius;
        return true;
    }
    const k = radius / @sqrt(square);
    p.x = cx + dx * k;
    p.z = cz + dz * k;
    return true;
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

fn avoidProps(c: *const Layout, point: V) ?V {
    var p = point;
    var corrected = false;
    for (c.braziers.constSlice()) |b| {
        if (!b.grounded()) continue;
        if (avoidCircle(&p, b.contact.x, b.contact.z, actor_radius + b.radius)) corrected = true;
    }
    for (c.trees.constSlice()) |t| {
        const contact = treeContact(p, t);
        corrected = corrected or p.x != contact.x or p.z != contact.z;
        p = contact;
    }
    for (c.blocks.constSlice()) |box| {
        if (!box.near(p.x, p.z, actor_radius)) continue;
        const l = box.local(p.x, p.z);
        var x = l.x;
        var z = l.y;
        if (!terrain.pushOut(&x, &z, actor_radius, .{ .x0 = -box.w, .x1 = box.w, .z0 = -box.d, .z1 = box.d })) continue;
        const back = box.world(x, z);
        p.x = back.x;
        p.z = back.y;
        corrected = true;
    }
    if (corrected and !clearOfProps(c, p)) return null;
    return p;
}

fn clearOfProps(c: *const Layout, p: V) bool {
    if (!clearWalkIn(c, p, p)) return false;
    for (c.trees.constSlice()) |tree| if (distSquaredXZ(treeContact(p, tree), p) > touch_eps * touch_eps) return false;
    return true;
}

fn startIn(c: *const Layout, ground: *const terrain.Ground, target: V) ?V {
    var x = target.x;
    var z = target.z;
    c.walkable().clamp(&x, &z);
    const start = v(x, ground.rise(x, z), z);
    var p = moveStep(c, ground, start, start);
    p.y = ground.rise(p.x, p.z);
    if (!ground.fitsBody(p.x, p.z, p.y) or !clearOfProps(c, p)) return null;
    return p;
}

fn displaced(a: V, b: V) bool {
    return @abs(a.x - b.x) + @abs(a.z - b.z) > touch_eps;
}

fn moveStep(c: *const Layout, ground: *const terrain.Ground, from: V, next: V) V {
    const p = slide(c, ground, from, next);
    return landing(c, ground, from, p) orelse from;
}

// A step ends only where the body fits at its new height, nudged clear of the walls there; a gap narrower than it is a wall.
fn landing(c: *const Layout, ground: *const terrain.Ground, from: V, p: V) ?V {
    const land = ground.rise(p.x, p.z);
    if (land >= from.y or ground.fitsBody(p.x, p.z, land)) return p;
    var q = p;
    if (!ground.push(&q.x, &q.z, actor_radius, land + terrain.climb)) return null;
    c.walkable().clamp(&q.x, &q.z);
    const settled = ground.rise(q.x, q.z);
    if (@abs(settled - land) > terrain.stride_reach) return null;
    if (!ground.fitsBody(q.x, q.z, settled)) return null;
    if (!clearOfProps(c, q)) return null;
    return q;
}

fn slide(c: *const Layout, ground: *const terrain.Ground, from: V, next: V) V {
    var p = avoidProps(c, next) orelse return from;
    if (!ground.flat) {
        const props = p;
        const clear = ground.push(&p.x, &p.z, actor_radius, from.y + terrain.climb);
        if (!clear and !ground.fitsBody(p.x, p.z, from.y)) return from;
        if (props.x != next.x or props.z != next.z or props.x != p.x or props.z != p.z) {
            const again = avoidProps(c, p) orelse return from;
            if (displaced(again, p)) {
                if (!ground.fitsBody(again.x, again.z, from.y)) return from;
                p = again;
            }
        }
    }
    if (c.floor().clearance(p.x, p.z) >= actor_radius) return p;
    c.walkable().clamp(&p.x, &p.z);
    if (!ground.fitsBody(p.x, p.z, from.y)) return from;
    if (!clearOfProps(c, p)) return from;
    return p;
}

// A negative signed distance lies inside a convex solid's face.
pub const Interval = struct {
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

    pub fn rectangle(t: *Interval, a: V, b: V, x: f32, z: f32, w: f32, d: f32) bool {
        return t.slab(a.x, b.x, x - w, x + w) and t.slab(a.z, b.z, z - d, z + d);
    }

    pub fn footprint(t: *Interval, a: V, b: V, box: Block, pad_w: f32, pad_d: f32) bool {
        const la = box.local(a.x, a.z);
        const lb = box.local(b.x, b.z);
        return t.slab(la.x, lb.x, -box.w - pad_w, box.w + pad_w) and t.slab(la.y, lb.y, -box.d - pad_d, box.d + pad_d);
    }

    fn solid(t: *Interval, a: V, b: V, box: Block) bool {
        return t.footprint(a, b, box, 0, 0) and t.slab(a.y, b.y, box.bottom, box.top);
    }

    // Offsets from a trunk's axis through its octagon of half-width ra at `a` and rb at `b`.
    pub fn octagon(t: *Interval, ax: f32, az: f32, bx: f32, bz: f32, ra: f32, rb: f32) bool {
        for (wood.normals) |n| if (!t.band(ax * n.x + az * n.z, bx * n.x + bz * n.z, ra, rb)) return false;
        return true;
    }
};

pub fn rimEdge(i: usize, r: f32) [2]V {
    const a = wood.rim[i];
    const b = wood.rim[(i + 1) % wood.rim.len];
    return .{ v(a.x * r, 0, a.z * r), v(b.x * r, 0, b.z * r) };
}

pub fn segmentNear(a: V, b: V, x: f32, z: f32, rx: f32, rz: f32) bool {
    return @min(a.x, b.x) <= x + rx and @max(a.x, b.x) >= x - rx and
        @min(a.z, b.z) <= z + rz and @max(a.z, b.z) >= z - rz;
}

pub fn ramp(t: f32, lo: f32, hi: f32) f32 {
    return std.math.clamp((t - lo) / (hi - lo), 0, 1);
}

pub fn ease(t: f32, lo: f32, hi: f32) f32 {
    const u = ramp(t, lo, hi);
    return u * u * (3 - 2 * u);
}

pub fn toByte(unit: f32) u8 {
    return @intFromFloat(@round(255 * unit));
}

pub fn between(r: std.Random, lo: f32, hi: f32) f32 {
    return lo + r.float(f32) * (hi - lo);
}

const clear_sight: f32 = 1;
const blocked_sight: f32 = 0;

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

pub fn dotXZ(a: V, b: V) f32 {
    return a.x * b.x + a.z * b.z;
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

pub const Climb = struct {
    ladder: std.math.IntFittingRange(0, terrain.max_ladders - 1),
    // 0 at the foot, 1 at the top.
    t: f32,
    up: bool,

    pub const Pose = struct {
        weight: f32 = 0,
        travel: f32 = 0,

        pub fn rungOffset(p: Pose, side: f32) f32 {
            const spacing = terrain.Ladder.rung_spacing;
            const lead = spacing / 4;
            const phase = @mod(p.travel + lead + (if (side > 0) spacing else 0), 2 * spacing);
            return floor_y + terrain.Ladder.first_rung + terrain.Ladder.rung_thickness / 2 + lead - phase + 2 * spacing * ease(phase, spacing, 2 * spacing);
        }
    };

    pub fn pose(climb: ?Climb, scene: *Arena) Pose {
        const c = climb orelse return .{};
        const ladders = &scene.groundMap().ladders;
        if (c.ladder >= ladders.len) return .{};
        const ladder = ladders.get(c.ladder);
        const travel = c.t * (ladder.high - ladder.low);
        const remaining = (1 - c.t) * (ladder.high - ladder.low);
        return .{
            .weight = ease(@min(travel, remaining), 0, 0.25),
            .travel = travel,
        };
    }
};

const ladder_reach: f32 = 0.45;
// A body mounts from within these distances of the foot or top, facing the ladder past `ladder_mount_facing`.
const ladder_mount_foot = actor_radius + 0.2;
const ladder_mount_top = actor_radius + 0.3;
const ladder_mount_facing: f32 = 0.6;
pub const ladder_approach: f32 = 0.6;
const ground_skin: f32 = 0.01;

test "a ladder needs room to step off on the floor before a body can mount or route over it" {
    const scene = try testArena();
    defer scene.destroy();
    var w = world.World{ .floor_w = 8, .floor_d = 8 };
    defer w.deinit();
    _ = try w.add(.{ .kind = .ladder, .x = 3.25, .z = 0.25, .yaw = 90 });
    for (0..terrain.side) |j| for (0..terrain.side) |i| {
        const c = terrain.index(i, j);
        if (terrain.center(c)[0] >= 3.5) w.terrain.levels[c] = 1;
    };
    try scene.load(&w);
    const from = v(3.5 - actor_radius, 0, 0.25);
    const goal = v(4 - actor_radius, terrain.step, 0.25);
    try std.testing.expect(scene.ladderStart(from, v(1, 0, 0)) == null);
    try std.testing.expectEqual(from, scene.pursuitTarget(from, goal, true));
    w.floor_w = 9;
    try scene.load(&w);
    try std.testing.expect(scene.ladderStart(from, v(1, 0, 0)) != null);
    try std.testing.expect(!std.meta.eql(from, scene.pursuitTarget(from, goal, true)));
    const ladder = scene.groundMap().ladders.get(0);
    for ([_]V{ ladder.endpoint(.foot), ladder.endpoint(.top) }) |at| {
        _ = try w.add(.{ .kind = .pier, .x = at.x, .z = at.z, .shape = .{ .w = 0.5, .d = 0.4, .top = 2 } });
        try scene.load(&w);
        try std.testing.expect(scene.ladderStart(from, v(1, 0, 0)) == null);
        try std.testing.expectEqual(from, scene.pursuitTarget(from, goal, true));
        _ = w.placements.pop();
    }
}

test "walking into a narrow gap keeps the body clear of both walls in either placement order" {
    const scene = try Arena.create();
    defer scene.destroy();
    for ([_]f32{ -1, 1 }) |side| {
        var w = world.World{};
        defer w.deinit();
        for ([_]f32{ side, -side }) |sign| {
            _ = try w.add(.{ .kind = .wall, .x = sign * 0.8, .z = 0, .shape = .{ .w = 0.5, .d = 1, .top = 2 } });
        }
        try scene.loadEditor(&w);
        var p = v(0, 0, -1.25);
        for (0..3) |_| {
            p = scene.move(p, v(p.x, p.y, p.z + 0.15));
            for ([_]f32{ -0.3, 0.3 }) |x| try std.testing.expect(distXZ(p, v(x, 0, -1)) >= body_clearance);
            try std.testing.expect(p.z <= -1);
        }
    }
}

test "the floor edge cannot squeeze a moving body into a cliff" {
    const scene = try testArena();
    defer scene.destroy();
    var w = world.World{ .floor_w = 8, .floor_d = 8 };
    defer w.deinit();
    w.terrain.levels[terrain.cellAt(3.25, 0.25).?] = 1;
    _ = try w.add(.{ .kind = .ladder, .x = 3.25, .z = -0.25 });
    try scene.load(&w);
    const from = v(w.halfX() - actor_radius, 0, -0.34);
    const ground = scene.groundMap();
    try std.testing.expect(ground.clear(from.x, from.z, actor_radius, terrain.climb));
    const to = scene.move(from, v(from.x + 0.11, 0, from.z + 0.11));
    try std.testing.expect(ground.fitsBody(to.x, to.z, 0));
}

test "a body walks off a ledge into a pit it fits but never wedges into a narrower slot" {
    const scene = try testArena();
    defer scene.destroy();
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
    try scene.load(&w);
    const ground = scene.groundMap();
    const dt: f32 = 1.0 / 60.0;
    for ([_]V{ v(1.2, terrain.step, 0), v(-0.8, terrain.step, 3) }, [_]f32{ terrain.step, 0 }) |start, rest| {
        var pos = start;
        var fall: f32 = 0;
        for (0..240) |_| {
            pos = scene.move(pos, v(pos.x - 0.04, pos.y, pos.z));
            scene.settle(&pos, &fall, dt);
        }
        try std.testing.expectEqual(rest, pos.y);
        try std.testing.expect(ground.fitsBody(pos.x, pos.z, pos.y));
    }
}

test "on rough ground a walking body always ends its step standing where it fits" {
    const scene = try testArena();
    defer scene.destroy();
    var prng = std.Random.DefaultPrng.init(7);
    const rand = prng.random();
    const dt: f32 = 1.0 / 60.0;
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
        try scene.load(&w);
        const ground = scene.groundMap();
        for (0..6) |_| {
            var pos = v(rand.float(f32) * 7 - 3.5, 0, rand.float(f32) * 7 - 3.5);
            pos.y = ground.rise(pos.x, pos.z);
            if (!ground.fitsBody(pos.x, pos.z, pos.y)) continue;
            var fall: f32 = 0;
            for (0..120) |frame| {
                const angle = rand.float(f32) * std.math.tau;
                pos = scene.move(pos, v(pos.x + 0.07 * @cos(angle), pos.y, pos.z + 0.07 * @sin(angle)));
                scene.settle(&pos, &fall, dt);
                if (fall != 0) continue;
                if (!ground.fitsBody(pos.x, pos.z, pos.y)) {
                    std.debug.print("wedged: case {d} frame {d} at {d:.3} {d:.3} {d:.3}\n", .{ case, frame, pos.x, pos.y, pos.z });
                    return error.Wedged;
                }
            }
        }
    }
}

test "a playtest can start on a raised step but cannot start in the pond" {
    const scene = try testArena();
    defer scene.destroy();
    var w = try world.loadBundled(world.terrain_fixture);
    defer w.deinit();
    try scene.load(&w);
    try std.testing.expect(scene.groundMap().wet(0, -7));
    try std.testing.expect(scene.playtestStart(v(0, 0, -7)) == null);
    try std.testing.expectEqual(v(3, terrain.step, 4), scene.playtestStart(v(3, 0, 4)).?);
}

test "arches admit a standing body, sight and blade through the doorway and block each at the jamb" {
    const scene = try testArena();
    defer scene.destroy();
    const arch = scene.ruins()[0].site;
    const jamb = arch.x - masonry.archPost(arch.w);
    const near = v(arch.x, 0, arch.z - 1.5);
    const far = v(arch.x, 0, arch.z + 1.5);
    try std.testing.expect(scene.clearWalk(near, far));
    try std.testing.expectApproxEqAbs(far.z, scene.move(near, far).z, 0.0001);
    try std.testing.expectEqual(far, scene.pursuitTarget(near, far, false));
    try std.testing.expectEqual(clear_sight, scene.sight().sightCoverage(near, far));
    try std.testing.expect(scene.clearStrike(v(near.x, 1.2, near.z), v(far.x, 1.2, far.z)));
    const crown_y = arch.top - 0.1;
    try std.testing.expect(!scene.clearStrike(v(near.x, crown_y, near.z), v(far.x, crown_y, far.z)));
    const a = v(jamb, 0, near.z);
    const b = v(jamb, 0, far.z);
    try std.testing.expect(!scene.clearWalk(a, b));
    try std.testing.expectApproxEqAbs(arch.z - arch.d - actor_radius, scene.move(a, b).z, 0.0001);
    try std.testing.expectEqual(blocked_sight, scene.sight().sightCoverage(a, b));
    try std.testing.expect(!scene.clearStrike(v(jamb, 0.8, a.z), v(jamb, 0.8, b.z)));
    try std.testing.expect(scene.clearWalk(a, scene.pursuitTarget(a, b, false)));
    const broken = scene.ruins()[3].site;
    const stump = broken.x + masonry.archPost(broken.w);
    try std.testing.expect(!scene.clearStrike(v(stump, 0.3, broken.z - 1), v(stump, 0.3, broken.z + 1)));
    try std.testing.expect(scene.clearStrike(v(stump, 1.3, broken.z - 1), v(stump, 1.3, broken.z + 1)));
}

test "trees block strikes below the crown, block sight and divert pursuit" {
    const scene = try testArena();
    defer scene.destroy();
    scene.applyTrunks(.{});
    try std.testing.expect(scene.trees().len >= 20);
    for (scene.trees(), 0..) |t, i| {
        const side = v(t.x - t.radius() - actor_radius - 0.3, 0, t.z);
        const far = v(t.x + t.radius() + actor_radius + 0.3, 0, t.z);
        const trunk = &scene.trunk_profiles[i];
        const chest = trunk.nodes[2].p;
        try std.testing.expect(!scene.clearStrike(v(side.x, chest.y, chest.z), v(far.x, chest.y, chest.z)));
        try std.testing.expect(scene.clearStrike(v(side.x, scene.trunk_profiles[i].tip().y + 0.1, side.z), v(far.x, scene.trunk_profiles[i].tip().y + 0.1, far.z)));
        try std.testing.expectEqual(blocked_sight, scene.sight().sightCoverage(side, far));
        try std.testing.expectEqual(clear_sight, scene.sight().sightCoverage(side, v(t.x, 0, t.z)));
        const r = t.footRadius();
        const grazing = v(t.x + r * 0.84, 0, t.z + r * 0.84);
        try std.testing.expectEqual(clear_sight, scene.sight().sightCoverage(grazing, v(grazing.x + 0.05, 0, grazing.z - 0.05)));
        const stopped = scene.move(side, v(t.x, 0, t.z + 0.001));
        try std.testing.expect(distXZ(stopped, v(t.x, 0, t.z)) >= t.radius() + actor_radius - 0.0001);
        const detour = scene.pursuitTarget(side, far, false);
        try std.testing.expect(!nav.crossesCircle(side, detour, t.x, t.z, t.radius() + actor_radius) and distXZ(detour, far) > 0.1);
    }
}

test "flight clears a leaning trunk above its displaced tip" {
    var map = world.World{};
    defer map.deinit();
    _ = try map.add(.{ .kind = .tree, .x = 0, .z = 0, .scale = 2, .seed = 77, .lean = 30, .lean_dir = 90 });
    const scene = try Arena.create();
    defer scene.destroy();
    try scene.load(&map);
    scene.applyTrunks(.{ .tree = .{ .trunk_height = .tall } });
    const tip = scene.trunk_profiles[0].tip();
    try std.testing.expect(lengthXZ(tip) > scene.trees()[0].footRadius() + actor_radius);
    try std.testing.expectApproxEqAbs(tip.y - floor_y, scene.flightFloor(tip), 0.0001);
    try std.testing.expectEqual(@as(f32, 0), scene.flightFloor(v(scene.trunk_reach[0] + actor_radius + 1, 0, 0)));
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
    const scene = try testArena();
    defer scene.destroy();
    scene.applyTrunks(.{ .tree = .{ .trunk = .windswept, .seed_variation = 471 }, .snag = .{ .trunk = .leaning, .seed_variation = 53 } });
    defer scene.applyTrunks(.{});
    for (scene.trunk_profiles[0..scene.trees().len]) |*trunk| {
        for (trunk.nodes[0 .. trunk.len - 1], trunk.nodes[1..trunk.len]) |low, high| {
            const center = v((low.p.x + high.p.x) / 2, (low.p.y + high.p.y) / 2, (low.p.z + high.p.z) / 2);
            const radius = (low.r + high.r) / 2;
            const face = center.x + radius;
            try std.testing.expect(scene.clearStrike(v(face + 0.003, center.y, center.z - 0.01), v(face + 0.003, center.y, center.z + 0.01)));
            try std.testing.expect(!scene.clearStrike(v(face - 0.003, center.y, center.z - 0.01), v(face - 0.003, center.y, center.z + 0.01)));
        }
    }
}

test "a trunk segment stops the blade whichever way it runs" {
    const scene = try testArena();
    defer scene.destroy();
    scene.applyTrunks(.{});
    for (scene.trunk_profiles[0..scene.trees().len]) |*trunk| std.mem.reverse(@TypeOf(trunk.nodes[0]), trunk.nodes[0..trunk.len]);
    for (scene.trunk_profiles[0..scene.trees().len]) |*trunk| {
        for (trunk.nodes[0 .. trunk.len - 1], trunk.nodes[1..trunk.len]) |high, low| {
            const center = v((low.p.x + high.p.x) / 2, (low.p.y + high.p.y) / 2, (low.p.z + high.p.z) / 2);
            const face = center.x + (low.r + high.r) / 2;
            try std.testing.expect(scene.clearStrike(v(face + 0.003, center.y, center.z - 0.01), v(face + 0.003, center.y, center.z + 0.01)));
            try std.testing.expect(!scene.clearStrike(v(face - 0.003, center.y, center.z - 0.01), v(face - 0.003, center.y, center.z + 0.01)));
        }
    }
}

test "trunk profiles keep the applied recipes across a reload" {
    const scene = try testArena();
    defer scene.destroy();
    const edited = Recipes{ .tree = .{ .trunk = .windswept, .seed_variation = 471 } };
    scene.applyTrunks(edited);
    defer scene.applyTrunks(.{});
    const before = scene.trunk_profiles[0];
    var w = try world.loadBundled(world.fixture_map);
    defer w.deinit();
    try scene.load(&w);
    try std.testing.expect(scene.clearStrike(v(-100, 1, -100), v(-99, 1, -100)));
    try std.testing.expectEqual(before.len, scene.trunk_profiles[0].len);
    for (before.nodes[0..before.len], scene.trunk_profiles[0].nodes[0..before.len]) |a, b| try std.testing.expectEqual(a.p, b.p);
}

test "a blocker below the eye hides nothing past it, while one rising above the eye still does" {
    const scene = try testArena();
    defer scene.destroy();
    var w = try world.loadBundled(world.cliffs_fixture);
    defer w.deinit();
    try scene.load(&w);
    scene.applyTrunks(.{});
    var wall_top = -std.math.inf(f32);
    for (scene.blocks()) |box| wall_top = @max(wall_top, box.top);
    const above = v(2.5, terrain.step, -1);
    try std.testing.expect(wall_top < scene.sight().sightEye(above));
    try std.testing.expectEqual(clear_sight, scene.sight().sightCoverage(above, v(-4, 0, -1)));
    try std.testing.expectEqual(blocked_sight, scene.sight().sightCoverage(v(-0.5, 0, -1), v(-4, 0, -1)));
    const trunk = scene.trees()[1];
    try std.testing.expect(scene.trunk_tops[1] > scene.sight().sightEye(above));
    try std.testing.expectEqual(blocked_sight, scene.sight().sightCoverage(v(2.5, terrain.step, trunk.z), v(-3.5, 0, trunk.z)));
}

test "a merged ruin box stands as tall as the tallest stone it covers below body height" {
    const scene = try testArena();
    defer scene.destroy();
    var w = world.World{};
    defer w.deinit();
    _ = try w.add(.{ .kind = .wall, .x = 0, .z = 0, .shape = .{ .w = 1.6, .d = 0.45, .top = 2.2 } });
    try scene.load(&w);
    const fabric = masonry.Fabric.build(siteOf(w.placements.items[0]));
    var tallest: f32 = masonry.floor_y;
    for (fabric.stones[0..fabric.count]) |stone| if (stone.localFootprint(masonry.body_height)) |foot| {
        tallest = @max(tallest, foot.top);
    };
    var top: f32 = masonry.floor_y;
    for (scene.blocks()) |box| top = @max(top, box.top);
    try std.testing.expectEqual(tallest, top);
}

test "flight clears a gate lintel and the remaining upper courses of a turned wall" {
    const scene = try Arena.create();
    defer scene.destroy();
    var w = world.World{};
    defer w.deinit();
    _ = try w.add(.{ .kind = .gate, .x = 7, .z = 2 });
    _ = try w.add(.{ .kind = .wall, .x = 0, .z = 0, .yaw = 90, .lift = 0.5, .shape = .{ .w = 2, .d = 0.45, .top = 5 } });
    try scene.loadEditor(&w);
    try std.testing.expectApproxEqAbs(scene.gates()[0].lintel().top - floor_y, scene.flightFloor(v(7, 0, 2)), 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 5.5) - floor_y, scene.flightFloor(v(0, 0, 1.5)), 0.0001);
    try std.testing.expect(scene.flightFloor(v(0, 0, -1.5)) < 3);
    try std.testing.expectEqual(@as(f32, 0), scene.flightFloor(v(2, 0, 1.5)));
}

test "strikes can skim the gatepost face and cross over brazier rims" {
    const scene = try testArena();
    defer scene.destroy();
    const gate = scene.gates()[0];
    const front = gate.z + pillar_depth / 2;
    try std.testing.expect(!scene.clearStrike(v(0, lintel_y, gate.z - 1), v(0, lintel_y, gate.z + 1)));
    try std.testing.expect(!scene.clearStrike(v(0.7, 1, front - 0.002), v(2.1, 1, front - 0.002)));
    try std.testing.expect(scene.clearStrike(v(0.7, 1, front + 0.002), v(2.1, 1, front + 0.002)));
    const b = scene.braziers()[0].pos;
    try std.testing.expect(!scene.clearStrike(v(b.x - 1, 0.3, b.z), v(b.x + 1, 0.3, b.z)));
    try std.testing.expect(scene.clearStrike(v(b.x - 1, b.y, b.z), v(b.x + 1, b.y, b.z)));
    try std.testing.expect(scene.clearStrike(v(b.x - 1, 0.05, b.z + 0.36), v(b.x + 1, 0.05, b.z + 0.36)));
}

test "a seated brazier carries its light, strikes and walking footprint through its pose" {
    const scene = try testArena();
    defer scene.destroy();
    var w = world.World{};
    defer w.deinit();
    _ = try w.add(.{ .kind = .brazier, .x = 3, .z = 2, .yaw = 45, .lean = 30, .lean_dir = 90, .scale = 2, .lift = 1 });
    try scene.load(&w);
    const bowl = scene.braziers()[0];
    try std.testing.expectApproxEqAbs(@as(f32, 3 + (brazier_y - floor_y)), bowl.pos.x, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2), bowl.pos.z, 0.0001);
    const p = v(0.12, 0.35, -0.21);
    const back = bowl.local(bowl.world(p));
    try std.testing.expectApproxEqAbs(p.x, back.x, 0.0001);
    try std.testing.expectApproxEqAbs(p.y, back.y, 0.0001);
    try std.testing.expectApproxEqAbs(p.z, back.z, 0.0001);
    try std.testing.expect(!scene.clearStrike(bowl.world(v(-1, 0.3, 0)), bowl.world(v(1, 0.3, 0))));
    try std.testing.expect(scene.clearStrike(bowl.world(v(-1, brazier_y, 0)), bowl.world(v(1, brazier_y, 0))));
    const rim = @import("paper.zig").ring(brazier_sides, v(0, brazier_lip_y, 0), brazier_radius, brazier_radius);
    for (rim, 0..) |a, i| {
        const b = rim[(i + 1) % rim.len];
        const x = (a.x + b.x) / 2;
        const z = (a.z + b.z) / 2;
        for ([_]f32{ 0.99, 1.01 }) |scale| {
            const from = bowl.world(v(x * scale, brazier_lip_y + 0.01, z * scale));
            const to = bowl.world(v(x * scale, brazier_lip_y - 0.001, z * scale));
            try std.testing.expectEqual(scale > 1, scene.clearStrike(from, to));
        }
    }
    const contact = scene.move(v(bowl.contact.x, 0, 5), bowl.contact);
    try std.testing.expectApproxEqAbs(actor_radius + bowl.radius, distXZ(contact, bowl.contact), 0.0001);
}

test "a wall at yaw 30 blocks a segment through its centre and admits one just past its rotated end" {
    const scene = try testArena();
    defer scene.destroy();
    var w = world.World{};
    defer w.deinit();
    _ = try w.add(.{ .kind = .wall, .x = 2, .z = -1, .yaw = 30, .shape = .{ .w = 1.6, .d = 0.45, .top = 2.2 } });
    try scene.load(&w);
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
    try std.testing.expect(!scene.clearWalk(a, b));
    try std.testing.expectEqual(blocked_sight, scene.sight().sightCoverage(a, b));
    try std.testing.expect(!scene.clearStrike(v(a.x, 0.8, a.z), v(b.x, 0.8, b.z)));
    const stopped = scene.move(a, b);
    try std.testing.expectApproxEqAbs(@as(f32, 0.45 + actor_radius), -(through.x * (stopped.x - center.x) + through.y * (stopped.z - center.z)), 0.001);
    const past = 1.6 + actor_radius + 0.05;
    const c = offsetAlong(center, run, through, past, -2);
    const d = offsetAlong(center, run, through, past, 2);
    try std.testing.expect(scene.clearWalk(c, d));
    try std.testing.expectEqual(clear_sight, scene.sight().sightCoverage(c, d));
    try std.testing.expect(scene.clearStrike(v(c.x, 0.8, c.z), v(d.x, 0.8, d.z)));
    try std.testing.expectApproxEqAbs(d.x, scene.move(c, d).x, 0.0001);
    const detour = scene.pursuitTarget(a, b, false);
    try std.testing.expect(scene.clearWalk(a, detour) and distXZ(detour, b) > 0.1);
}

test "a loaded map's floor rectangle clamps movement at its own edge" {
    const scene = try testArena();
    defer scene.destroy();
    var w = world.World{ .floor_w = 20, .floor_d = 12 };
    defer w.deinit();
    try scene.load(&w);
    const stopped = scene.move(v(0, 0, 0), v(30, 0, 30));
    try std.testing.expectApproxEqAbs(@as(f32, 10 - actor_radius), stopped.x, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 6 - actor_radius), stopped.z, 0.0001);
    try std.testing.expectEqual(@as(usize, 0), scene.blocks().len);
}

test "independent arenas publish only successful loads" {
    const play = try testArena();
    defer play.destroy();
    const editor = try Arena.create();
    defer editor.destroy();
    var wet = try world.loadBundled(world.terrain_fixture);
    defer wet.deinit();
    try editor.loadEditor(&wet);
    try std.testing.expectEqual(play.version(), editor.version());
    try std.testing.expect(play.groundMap().serial != editor.groundMap().serial);
    const ground = play.groundMap();
    const graph = play.navigation.routes.points.ptr;
    const gate = play.gates()[0];
    const from = v(gate.x + pillar_x, 0, gate.z - 2);
    const target = v(from.x, 0, gate.z + 2);
    const detour = play.pursuitTarget(from, target, false);
    const revision = play.groundMap().serial;
    const start = play.heroStart();
    try std.testing.expect(editor.groundMap().wet(0, -7));
    try std.testing.expect((try play.loadPlaytest(&wet, v(0, 0, -7))) == null);
    var invalid = world.World{};
    defer invalid.deinit();
    for (0..max_gates + 1) |_| _ = try invalid.add(.{ .kind = .gate, .x = 0, .z = 0 });
    try std.testing.expectError(error.TooManyGates, play.load(&invalid));
    try std.testing.expect(play.groundMap() == ground and play.navigation.routes.points.ptr == graph);
    try std.testing.expectEqual(start, play.heroStart());
    try std.testing.expectEqual(detour, play.pursuitTarget(from, target, false));
    try std.testing.expectEqual(revision, play.groundMap().serial);
    try std.testing.expectEqual(editor.version(), play.version());
    try play.loadEditor(&wet);
    try std.testing.expectEqual(editor.version() + 1, play.version());
}
