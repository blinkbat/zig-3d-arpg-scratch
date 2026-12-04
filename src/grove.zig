const std = @import("std");
const gpa = std.heap.page_allocator;
const rl = @import("raylib");
const arena = @import("arena.zig");
const calc = @import("calc.zig");
const art = @import("art.zig");
const LampFace = art.LampFace;
const V = rl.Vector3;
const v = V.init;
const Color = rl.Color;
const Random = std.Random;
const tau: f32 = std.math.tau;
const golden_angle = paper.golden_angle;
const vec = rl.math;

const gen = @import("generation.zig");
const world_file = @import("world.zig");
const terrain = @import("terrain.zig");

fn groundOf(w: *const World) !*terrain.Ground {
    const ground = try gpa.create(terrain.Ground);
    ground.buildSurface(w);
    return ground;
}
const World = world_file.World;
const wardrobe = @import("wardrobe.zig");
const Part = wardrobe.Part;
const gl = rl.gl;
const paper = @import("paper.zig");
pub const Vertex = paper.Vertex;
// One placement's run of vertices; the editor hides an item while its object draws live.
pub const Item = struct { center: V, radius: f32, first: u32, count: u32, id: u32 = world_file.unplaced_id, hidden: bool = false, footing: ?Footing = null, joint: Joint = .whole };
const Joint = union(enum) { whole, segment: u8, crown: u8 };
const max_tree_parts = 2 * trunk_mesh.max_nodes;
const TreeParts = std.BoundedArray(Item, max_tree_parts);
// The ground a plant's fog anchor was read from, so new terrain can tell whether it changed.
pub const Footing = struct { window: terrain.Window, level: f32, sig: u64 };

pub const View = union(enum) {
    all,
    ortho: @import("render_target.zig").OrthoProjection,
    lamp: LampFace,

    fn sees(view: View, item: Item) bool {
        return switch (view) {
            .all => true,
            .ortho => |projection| blk: {
                const b = projection.sphere(item.center, item.radius);
                break :blk @abs(b.x) <= 1 + b.rx and @abs(b.y) <= 1 + b.ry;
            },
            .lamp => |face| face.sees(item.center, item.radius),
        };
    }
};

test "orthographic culling keeps distant and edge-straddling items inside a wide view" {
    const projection = rl.math.matrixOrtho(-40, 40, -8, 8, 0.1, 100);
    const view = View{ .ortho = .init(projection) };
    var item = Item{ .center = v(35, 0, -1), .radius = 1, .first = 0, .count = 1 };
    try std.testing.expect(view.sees(item));
    item.center.x = 40.5;
    try std.testing.expect(view.sees(item));
    item.center.x = 41.5;
    try std.testing.expect(!view.sees(item));
    item.center = v(0, 9.5, -1);
    try std.testing.expect(!view.sees(item));
}

pub const Batch = struct {
    vertices: []Vertex = &.{},
    items: []Item = &.{},
    array: ?paper.VertexArray = null,

    fn take(b: *Builder, items: *std.ArrayListUnmanaged(Item)) !Batch {
        const owned = try b.toOwned();
        errdefer gpa.free(owned);
        return .{ .vertices = owned, .items = try items.toOwnedSlice(gpa) };
    }

    // Items are built back to back from the start of the buffer.
    pub fn upload(batch: *Batch) !void {
        if (batch.vertices.len == 0) return;
        var array = try uploadOwned(&batch.vertices);
        array.count = if (batch.items.len == 0) 0 else batch.items[batch.items.len - 1].first + batch.items[batch.items.len - 1].count;
        batch.array = array;
    }

    pub fn deinit(batch: Batch) void {
        if (batch.array) |array| array.deinit();
        gpa.free(batch.vertices);
        gpa.free(batch.items);
    }

    // Draws the whole batch once; the caller has bound the shader and its matrices.
    pub fn drawAll(batch: Batch) void {
        const array = batch.array orelse return;
        if (batch.items.len == 0) return;
        const first = batch.items[0].first;
        var whole = paper.Run.Once{ .run = .{ .first = first, .count = array.count - first } };
        array.drawRuns(&whole);
    }

    fn draw(batch: Batch, view: View) void {
        const array = batch.array orelse return;
        var runs = SeenRuns{ .items = batch.items, .view = view };
        array.drawRuns(&runs);
    }
};

const SeenRuns = struct {
    items: []const Item,
    view: View,
    next_item: usize = 0,

    pub fn next(r: *SeenRuns) ?paper.Run {
        var run: ?paper.Run = null;
        while (r.next_item < r.items.len) {
            const item = r.items[r.next_item];
            r.next_item += 1;
            if (!item.hidden and r.view.sees(item)) {
                if (run) |*open| open.count += item.count else run = .{ .first = item.first, .count = item.count };
            } else if (run != null) return run;
        }
        return run;
    }
};

fn uploadOwned(vertices: *[]Vertex) !paper.VertexArray {
    const array = try paper.loadVertexArray(vertices.ptr, vertices.len, false);
    gpa.free(vertices.*);
    vertices.* = &.{};
    return array;
}

pub const Mesh = struct {
    ruins: Batch = .{},
    trees: Batch = .{},
    grass: Batch = .{},
    recipes: gen.Recipes = .{},
    cuts: wardrobe.Cuts,
    world: World,
    ground_serial: u64 = 0,

    pub fn adoptTerrain(m: *Mesh, map: *const World) void {
        m.world.terrain = map.terrain;
    }

    fn buildRuins(w: *const World, ground: *const terrain.Ground, cuts: *const wardrobe.Cuts) !Batch {
        var b = Builder{};
        defer b.list.deinit(gpa);
        var items = std.ArrayListUnmanaged(Item){};
        defer items.deinit(gpa);
        for (w.placements.items) |raw| {
            if (!raw.kind.ruin()) continue;
            const p = ground.seat(raw);
            const first = b.list.items.len;
            b.fitting = cuts.fitting(p);
            try b.ruin(p);
            if (p.lean != 0 or p.lift != 0) {
                const placing = Placing.of(p);
                for (b.list.items[first..]) |*vertex| vertex.p = placing.tilt(vertex.p);
            }
            try items.append(gpa, b.item(first, p.id));
        }
        return Batch.take(&b, &items);
    }

    fn buildTrees(w: *const World, ground: *const terrain.Ground, recipes: gen.Recipes, cuts: *const wardrobe.Cuts) !Batch {
        var b = Builder{ .recipes = recipes };
        defer b.list.deinit(gpa);
        var items = std.ArrayListUnmanaged(Item){};
        defer items.deinit(gpa);
        for (w.placements.items) |raw| {
            if (!raw.kind.trunked()) continue;
            const p = ground.seat(raw);
            const first = b.list.items.len;
            b.fitting = cuts.fitting(p);
            b.tree(arena.treeOf(p));
            var item = b.item(first, p.id);
            item.footing = try anchor(b.list.items[first..], ground, p.x, p.z);
            try items.append(gpa, item);
        }
        return Batch.take(&b, &items);
    }

    fn buildGrass(w: *const World, ground: *const terrain.Ground, style: gen.Grass, cuts: *const wardrobe.Cuts) !Batch {
        var b = Builder{ .recipes = .{ .grass = style } };
        defer b.list.deinit(gpa);
        var items = std.ArrayListUnmanaged(Item){};
        defer items.deinit(gpa);
        for (w.placements.items) |raw| {
            if (raw.kind != .grass) continue;
            const p = ground.seat(raw);
            const first = b.list.items.len;
            b.fitting = cuts.fitting(p);
            placeTuft(&b, p);
            if (b.list.items.len == first) continue;
            var item = b.item(first, p.id);
            item.footing = try anchor(b.list.items[first..], ground, p.x, p.z);
            try items.append(gpa, item);
        }
        return Batch.take(&b, &items);
    }

    pub fn snapshot(w: *const World, recipes: gen.Recipes, cuts: *const wardrobe.Cuts) !Mesh {
        return .{ .world = try w.clone(), .recipes = recipes, .cuts = cuts.* };
    }

    pub fn generateBatches(mesh: *Mesh) !void {
        const ground = try groundOf(&mesh.world);
        defer gpa.destroy(ground);
        try mesh.generateOn(ground);
    }

    fn generateOn(mesh: *Mesh, ground: *const terrain.Ground) !void {
        const w = &mesh.world;
        const trees = try buildTrees(w, ground, mesh.recipes, &mesh.cuts);
        errdefer trees.deinit();
        const ruins = try buildRuins(w, ground, &mesh.cuts);
        errdefer ruins.deinit();
        const grass = try buildGrass(w, ground, mesh.recipes.grass, &mesh.cuts);
        for (mesh.batches()) |batch| batch.deinit();
        mesh.trees = trees;
        mesh.ruins = ruins;
        mesh.grass = grass;
        mesh.ground_serial = ground.serial;
    }

    pub fn generate(w: *const World, recipes: gen.Recipes, cuts: *const wardrobe.Cuts) !Mesh {
        var mesh = try snapshot(w, recipes, cuts);
        errdefer mesh.deinit();
        try mesh.generateBatches();
        return mesh;
    }

    pub fn upload(mesh: *Mesh) !void {
        for (mesh.batches()) |batch| try batch.upload();
    }

    pub fn init(w: *const World, recipes: gen.Recipes, cuts: *const wardrobe.Cuts, ground: *const terrain.Ground) !Mesh {
        var mesh = try snapshot(w, recipes, cuts);
        errdefer mesh.deinit();
        try mesh.generateOn(ground);
        try mesh.upload();
        return mesh;
    }

    pub fn batches(m: *Mesh) [3]*Batch {
        return .{ &m.ruins, &m.trees, &m.grass };
    }

    pub fn footingMoved(m: *const Mesh, ground: *const terrain.Ground) bool {
        for ([_]*const Batch{ &m.trees, &m.grass }) |batch| for (batch.items) |item| {
            const f = item.footing orelse continue;
            if (footingSig(ground, f.window, f.level) != f.sig) return true;
        };
        return false;
    }

    // `ids` is any set with `contains(u32)`; one sweep hides every item it holds.
    pub fn hide(m: *Mesh, ids: anytype) void {
        for (m.batches()) |batch| for (batch.items) |*item| {
            if (ids.contains(item.id)) item.hidden = true;
        };
    }

    pub fn rebuild(m: *Mesh, w: *const World, cuts: *const wardrobe.Cuts, ground: *const terrain.Ground) !void {
        var next = try init(w, m.recipes, cuts, ground);
        errdefer next.deinit();
        m.deinit();
        m.* = next;
    }

    pub fn apply(m: *Mesh, recipes: gen.Recipes, active_ground: *const terrain.Ground) !bool {
        if (std.meta.eql(m.recipes, recipes)) return false;
        const owned = if (m.ground_serial == active_ground.serial) null else try groundOf(&m.world);
        defer if (owned) |ground| gpa.destroy(ground);
        const ground = owned orelse active_ground;
        var trees = if (!recipes.sameTrunks(m.recipes)) try buildTrees(&m.world, ground, recipes, &m.cuts) else null;
        errdefer if (trees) |batch| batch.deinit();
        if (trees) |*batch| try batch.upload();
        if (!recipes.matches(m.recipes, .grass)) {
            var grass = try buildGrass(&m.world, ground, recipes.grass, &m.cuts);
            errdefer grass.deinit();
            try grass.upload();
            m.grass.deinit();
            m.grass = grass;
        }
        if (trees) |batch| {
            m.trees.deinit();
            m.trees = batch;
        }
        m.recipes = recipes;
        return true;
    }

    pub fn deinit(m: *Mesh) void {
        for (m.batches()) |batch| batch.deinit();
        m.world.deinit();
    }

    pub fn draw(m: *const Mesh, shader: rl.Shader, view: View, casting: bool) void {
        drawBatches(shader, view, if (!casting or castsShadow(.grass)) &.{ &m.ruins, &m.trees, &m.grass } else &.{ &m.ruins, &m.trees });
    }
};

pub fn castsShadow(kind: world_file.Kind) bool {
    return kind != .grass;
}

// Null `view` draws every item.
pub fn drawBatches(shader: rl.Shader, view: ?View, list: []const *const Batch) void {
    _ = paper.beginVertexArrays(shader, gl.rlGetTextureIdDefault());
    defer paper.endVertexArrays();
    for (list) |batch| if (view) |seen| batch.draw(seen) else batch.drawAll();
}

pub fn specimenTree(dead: bool) arena.Tree {
    return arena.treeOf(if (dead)
        .{ .kind = .snag, .x = 0, .z = 0, .seed = 8785674172304009172 }
    else
        .{ .kind = .tree, .x = 0, .z = 0, .scale = 0.7952426, .seed = 13881388324489138260 });
}

pub const Specimen = struct {
    kind: gen.Kind,
    vertices: []Vertex,
    array: ?paper.VertexArray = null,

    recipes: gen.Recipes,
    shoot: ?Item,
    bounds: Item,

    pub fn init(kind: gen.Kind, recipes: gen.Recipes) !Specimen {
        var b = Builder{ .recipes = recipes };
        errdefer b.list.deinit(gpa);
        switch (kind) {
            .tree, .snag => b.tree(specimenTree(kind == .snag)),
            .grass => {
                var prng = Random.DefaultPrng.init(42);
                for ([_]V{ v(-0.32, 0, 0.08), v(0.12, 0, -0.19), v(0.31, 0, 0.12), v(-0.02, 0, 0.23) }, 0..) |p, i| {
                    b.sample = .{ @intCast(i * 85), @intCast((3 - i) * 85) };
                    tuft(true, &b, &prng, p, Part.blades.color());
                }
            },
        }
        if (b.failed) return error.OutOfMemory;
        const bounds = b.close(0);
        return .{ .kind = kind, .recipes = recipes, .bounds = bounds, .shoot = b.detail, .vertices = try b.toOwned() };
    }

    pub fn deinit(s: Specimen) void {
        if (s.array) |array| array.deinit();
        gpa.free(s.vertices);
    }

    pub fn upload(s: *Specimen) !void {
        if (s.array != null) return;
        s.array = try uploadOwned(&s.vertices);
    }

    pub fn draw(s: Specimen, shader: rl.Shader, detail: bool) void {
        const item = if (detail) s.shoot.? else s.bounds;
        s.array.?.drawRange(shader, gl.rlGetTextureIdDefault(), item.first, item.count);
    }
};

const Builder = struct {
    part: Part = .bark,
    recipes: gen.Recipes = .{},
    fitting: wardrobe.Fitting = .{},
    shoot_seed: u64 = 0,
    sample: [2]u8 = wardrobe.neutral_sample,
    leaf_sample: [2]u8 = wardrobe.neutral_sample,
    detail: ?Item = null,
    list: std.ArrayListUnmanaged(Vertex) = .{},
    // Set by a triangle that could not be stored; `toOwned` reports it.
    failed: bool = false,

    fn tree(b: *Builder, t: arena.Tree) void {
        const parts = b.treeParts(t);
        const transforms = treeMatrices(t, b.recipes, parts.constSlice());
        for (parts.constSlice(), transforms.constSlice()) |part, matrix| {
            for (b.list.items[part.first..][0..part.count]) |*vertex| vertex.p = vec.vector3Transform(vertex.p, matrix);
        }
        if (b.detail) |d| b.detail = b.span(d.first, d.count);
    }

    fn treeParts(b: *Builder, t: arena.Tree) TreeParts {
        const shared = b.recipes;
        b.recipes = shared.with(t.style);
        defer b.recipes = shared;
        const local = arena.Tree{ .x = 0, .z = 0, .scale = 1, .seed = t.seed, .snag = t.snag, .bush = t.bush, .style = t.style };
        var growth = trunk_mesh.grow(local, shared);
        b.shoot_seed = growth.seed;
        b.sample = growth.sample;
        b.leaf_sample = growth.leaf_sample;
        b.detail = null;
        b.part = if (t.snag) .wood else .bark;
        var parts = TreeParts{};
        drawTrunk(b, &growth.trunk, b.part.color(), &parts);
        if (t.snag) snag(b, growth.trunk, local.radius(), growth.prng.random(), &parts) else leafy(b, growth.trunk, growth.bearing, growth.prng.random(), &parts);
        return parts;
    }

    fn finishPart(b: *const Builder, parts: *TreeParts, first: usize, joint: Joint) void {
        parts.appendAssumeCapacity(.{ .first = @intCast(first), .count = @intCast(b.list.items.len - first), .center = v(0, 0, 0), .radius = 0, .joint = joint });
    }

    fn ruin(b: *Builder, p: world_file.Placement) !void {
        const fabric = arena.masonry.Fabric.build(arena.siteOf(p));
        try art.ruin(&fabric, &b.list, art.variationSample(p.seed), b.fitting, .world);
    }

    pub fn tri(b: *Builder, p: V, q: V, r: V, c: Color) void {
        const uv = b.fitting.sampledUV(b.part, if (b.part == .leaves) b.leaf_sample else b.sample);
        paper.appendTri(&b.list, p, q, r, c, uv) catch {
            b.failed = true;
        };
    }

    const quad = paper.quad;
    const join = paper.join;
    const strip = paper.strip;

    fn toOwned(b: *Builder) ![]Vertex {
        if (b.failed) return error.OutOfMemory;
        return b.list.toOwnedSlice(gpa);
    }

    fn close(b: *const Builder, first: usize) Item {
        return b.span(first, b.list.items.len - first);
    }

    fn item(b: *const Builder, first: usize, id: u32) Item {
        var result = b.close(first);
        result.id = id;
        return result;
    }

    fn span(b: *const Builder, first: usize, count: usize) Item {
        if (b.failed) return .{ .center = v(0, 0, 0), .radius = 0, .first = @intCast(first), .count = @intCast(count) };
        return itemOver(b.list.items, first, count);
    }
};

const vision = @import("vision.zig");
// Cliff shadows soften over a ground cell and the fog texture blends neighbouring cells.
const anchor_margin = terrain.cell + vision.cell_size;
// No steeper than the sight circle's own falloff.
const anchor_blend = vision.day_radius * vision.falloff_fraction;

fn fogSamples(p: V, base: f32) [2][2]f32 {
    const eye = @import("game.zig").view_offset;
    const drop = p.y - base;
    return .{ .{ p.x, p.z }, .{ p.x - eye.x / eye.y * drop, p.z - eye.z / eye.y * drop } };
}

// A plant part's fog follows the floor under and behind it, unless that floor nears other ground levels:
// there it eases over to the fog of the plant's foot, so no cliff line cuts across the plant.
fn anchor(run: []Vertex, ground: *const terrain.Ground, x: f32, z: f32) !Footing {
    const level = ground.rise(x, z);
    const base = arena.floor_y + level;
    const reach = anchor_margin + anchor_blend;
    var lo = [2]f32{ x, z };
    var hi = lo;
    for (run) |vertex| for (fogSamples(vertex.p, base)) |q| {
        lo = .{ @min(lo[0], q[0]), @min(lo[1], q[1]) };
        hi = .{ @max(hi[0], q[0]), @max(hi[1], q[1]) };
    };
    const mid = [2]f32{ (lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2 };
    const half = [2]f32{ (hi[0] - lo[0]) / 2 + reach, (hi[1] - lo[1]) / 2 + reach };
    const win = terrain.Window.around(mid[0], mid[1], half[0], half[1]);
    // The rim test also reads each window cell's neighbours.
    const read = terrain.Window.around(mid[0], mid[1], half[0] + terrain.cell, half[1] + terrain.cell);
    const footing = Footing{ .window = read, .level = level, .sig = footingSig(ground, read, level) };
    if (footing.sig == 0) return footing;
    var rim = std.ArrayListUnmanaged([2]f32){};
    defer rim.deinit(gpa);
    var cells = win.cells();
    while (cells.next()) |c| {
        if (!ground.departs(c, level)) continue;
        const edge = for (terrain.grid_steps) |d| {
            const n = terrain.neighbor(c, d[0], d[1]) orelse continue;
            if (!ground.departs(n, level)) break true;
        } else false;
        if (edge) try rim.append(gpa, terrain.center(c));
    }
    if (rim.items.len == 0) return footing;
    for (run) |*vertex| {
        const nearest = distance: {
            var squared: f32 = reach * reach;
            for (fogSamples(vertex.p, base)) |q| {
                if (terrain.cellAt(q[0], q[1])) |c| if (ground.departs(c, level)) break :distance 0;
                for (rim.items) |m| {
                    const dx = @max(0, @abs(q[0] - m[0]) - terrain.cell / 2);
                    const dz = @max(0, @abs(q[1] - m[1]) - terrain.cell / 2);
                    squared = @min(squared, dx * dx + dz * dz);
                    if (squared <= anchor_margin * anchor_margin) break :distance 0;
                }
            }
            break :distance @sqrt(squared);
        };
        vertex.anchor = .{ x, z, 1 - calc.ease(nearest, anchor_margin, reach) };
    }
    return footing;
}

fn footingSig(ground: *const terrain.Ground, win: terrain.Window, level: f32) u64 {
    if (ground.lowest >= level - terrain.stride_reach and ground.highest <= level + terrain.stride_reach) return 0;
    var h = std.hash.Wyhash.init(0);
    var bits: u64 = 0;
    var occupied: u64 = 0;
    var count: usize = 0;
    var cells = win.cells();
    while (cells.next()) |c| {
        bits = bits << 1 | @intFromBool(ground.departs(c, level));
        count += 1;
        if (count % 64 == 0) {
            occupied |= bits;
            h.update(std.mem.asBytes(&bits));
        }
    }
    if (occupied | bits == 0) return 0;
    h.update(std.mem.asBytes(&bits));
    return @max(1, h.final());
}

pub fn itemOver(list: []const Vertex, first: usize, count: usize) Item {
    const run = list[first..][0..count];
    var lo = run[0].p;
    var hi = run[0].p;
    for (run) |vertex| {
        lo = vec.vector3Min(lo, vertex.p);
        hi = vec.vector3Max(hi, vertex.p);
    }
    return .{ .center = vec.vector3Lerp(lo, hi, 0.5), .radius = 0.5 * vec.vector3Distance(lo, hi), .first = @intCast(first), .count = @intCast(count) };
}

fn mix(a: Color, b: Color, t: f32) Color {
    const lerp = struct {
        fn channel(x: u8, y: u8, k: f32) u8 {
            return @intFromFloat(std.math.clamp(std.math.lerp(@as(f32, @floatFromInt(x)), @as(f32, @floatFromInt(y)), k), 0, 255));
        }
    }.channel;
    return .{ .r = lerp(a.r, b.r, t), .g = lerp(a.g, b.g, t), .b = lerp(a.b, b.b, t), .a = 255 };
}

const shade = paper.tint;

const between = calc.between;
const heading = trunk_mesh.heading;

fn elevationOf(d: V) f32 {
    return std.math.asin(std.math.clamp(d.y, -1, 1));
}

fn azimuthOf(d: V) f32 {
    return std.math.atan2(d.z, d.x);
}

const trunk_mesh = @import("trunks.zig");
const Limb = trunk_mesh.Limb;

fn drawTrunk(b: *Builder, limb: *const Limb, color: Color, parts: *TreeParts) void {
    for (1..limb.len) |i| {
        const first = b.list.items.len;
        var low: [trunk_mesh.rim.len]V = undefined;
        var high: [trunk_mesh.rim.len]V = undefined;
        for (trunk_mesh.rim, &low, &high) |unit, *a, *z| {
            a.* = vec.vector3Scale(unit, limb.nodes[i - 1].r);
            z.* = vec.vector3Scale(unit, limb.nodes[i].r);
            z.y = 1;
        }
        b.strip(&low, &high, if (i + 1 == limb.len) v(0, 1, 0) else null, color);
        b.finishPart(parts, first, .{ .segment = @intCast(i - 1) });
    }
}

// Rings are carried along the limb so consecutive bands never twist.
fn tube(b: *Builder, limb: *const Limb, comptime sides: usize, color: Color, pointed: bool) void {
    var previous: [sides]V = undefined;
    var axis = limb.direction(0);
    var u = vec.vector3Normalize(vec.vector3CrossProduct(axis, if (@abs(axis.y) < 0.9) v(0, 1, 0) else v(1, 0, 0)));
    const last = if (pointed) limb.len - 1 else limb.len;
    for (0..last) |i| {
        axis = limb.direction(i);
        u = vec.vector3Subtract(u, vec.vector3Scale(axis, vec.vector3DotProduct(u, axis)));
        if (vec.vector3Length(u) < 1e-4) u = vec.vector3CrossProduct(axis, v(1, 0, 0));
        u = vec.vector3Normalize(u);
        const w = vec.vector3CrossProduct(axis, u);
        var ring: [sides]V = undefined;
        const node = limb.nodes[i];
        for (&ring, 0..) |*p, k| {
            const a = tau * @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(sides));
            p.* = vec.vector3Add(node.p, vec.vector3Add(vec.vector3Scale(u, @cos(a) * node.r), vec.vector3Scale(w, @sin(a) * node.r)));
        }
        if (i > 0) b.join(&previous, &ring, shade(color, 0.92 + 0.08 * @as(f32, @floatFromInt(i % 2))));
        previous = ring;
    }
    for (0..sides) |k| b.tri(previous[k], previous[(k + 1) % sides], limb.tip(), color);
}

fn grow(r: Random, from: V, start: V, length: f32, segments: usize, r0: f32, r1: f32, bend: f32, kink: f32, rise: f32) Limb {
    var limb = Limb{};
    limb.add(from, r0);
    var azimuth = azimuthOf(start);
    var elevation = elevationOf(start);
    var p = from;
    const step = length / @as(f32, @floatFromInt(segments));
    for (1..segments + 1) |i| {
        const zig = if (i % 2 == 0) @as(f32, 1) else -1;
        azimuth += between(r, -bend, bend) + zig * kink;
        elevation = std.math.clamp(elevation + rise + between(r, -bend, bend) * 0.6, -0.6, 1.45);
        p = vec.vector3Add(p, vec.vector3Scale(heading(azimuth, elevation), step * between(r, 0.8, 1.2)));
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(segments));
        limb.add(p, std.math.lerp(r0, r1, t));
    }
    return limb;
}

// `r` is the stream later limbs follow, so its draws stay fixed; `look` varies only this lump's shape.
fn lump(comptime build_mesh: bool, b: *Builder, r: Random, look: Random, center: V, radius: f32, base_height: f32, color: Color) void {
    const sides = 6;
    const phase = r.float(f32) * tau;
    const puff: f32 = if (build_mesh) between(look, 0.88, 1.18) else 1;
    const taper: f32 = if (build_mesh) between(look, 0.45, 0.8) else 0.62;
    const height = base_height * (if (build_mesh) between(look, 0.75, 1.35) else 1);
    const levels = [_][2]f32{ .{ 0.82, 0 }, .{ puff, 0.32 }, .{ taper, 0.74 } };
    var rings: [levels.len][sides]V = undefined;
    for (&rings, levels) |*ring, level| {
        for (ring, 0..) |*p, k| {
            const wobble = radius * level[0] * between(r, 0.84, 1.14);
            const jitter = between(r, -0.04, 0.04);
            if (build_mesh) {
                const a = phase + tau * @as(f32, @floatFromInt(k)) / sides;
                const stretch = 0.18 * @cos(a - phase) * wobble;
                p.* = v(center.x + @cos(a) * wobble + @cos(phase) * stretch, center.y + height * level[1] + jitter * height, center.z + @sin(a) * wobble + @sin(phase) * stretch);
            }
        }
    }
    const top = v(center.x + between(r, -0.15, 0.15) * radius, center.y + height, center.z + between(r, -0.15, 0.15) * radius);
    if (!build_mesh) return;
    const bottom = v(center.x, center.y - 0.02, center.z);
    for (0..sides) |k| b.tri(bottom, rings[0][(k + 1) % sides], rings[0][k], shade(color, 0.8));
    b.join(&rings[0], &rings[1], shade(color, 0.94));
    b.join(&rings[1], &rings[2], color);
    for (0..sides) |k| b.tri(rings[2][k], rings[2][(k + 1) % sides], top, mix(color, Color.white, 0.06));
}

fn leafTone(color: Color, warmth: f32) Color {
    return mix(color, if (warmth < 0.5) Color.init(76, 112, 108, 255) else Color.init(185, 159, 78, 255), 0.23 * @abs(2 * warmth - 1));
}

fn pad(comptime build_mesh: bool, b: *Builder, r: Random, at: V, size: f32, leaves: Color) void {
    b.part = .leaves;
    defer b.part = .bark;
    var prng = Random.DefaultPrng.init(0);
    if (build_mesh) {
        b.shoot_seed +%= trunk_mesh.seed_mix;
        prng = Random.DefaultPrng.init(b.shoot_seed);
    }
    const look = prng.random();
    const count = 2 + r.uintLessThan(u32, 2);
    for (0..count) |i| {
        const angle = r.float(f32) * tau;
        const offset = if (i == 0) 0 else size * between(r, 0.3, 0.55);
        const radius = size * between(r, 0.55, 0.82);
        const height = radius * between(r, 0.38, 0.52);
        const jitter = between(r, -0.08, 0.1);
        const tint = between(r, 0.9, 1.07);
        if (!build_mesh) {
            lump(false, b, r, look, at, radius, height, leaves);
            continue;
        }
        const grown = radius * between(look, 0.8, 1.25);
        const center = v(at.x + @cos(angle) * offset, at.y - 0.18 * height + (if (i == 0) 0 else jitter), at.z + @sin(angle) * offset);
        lump(true, b, r, look, center, grown, height * grown / radius, leafTone(shade(leaves, tint * between(look, 0.92, 1.08)), look.float(f32)));
    }
    if (!build_mesh) return;
    for (0..look.uintLessThan(usize, 3)) |_| {
        const angle = look.float(f32) * tau;
        const offset = size * between(look, 0.35, 0.7);
        const radius = size * between(look, 0.3, 0.55);
        const center = v(at.x + @cos(angle) * offset, at.y + size * between(look, -0.25, 0.12), at.z + @sin(angle) * offset);
        lump(true, b, look, look, center, radius, radius * between(look, 0.36, 0.56), leafTone(shade(leaves, between(look, 0.84, 1.1)), look.float(f32)));
    }
}

// Width along the midrib, from the petiole to the tip.
const Profile = struct { along: f32, width: f32 };
fn leaf(b: *Builder, at: V, angle: f32, length: f32, lift: f32, color: Color, r: Random) void {
    const shape = b.recipes.tree.leaf_shape;
    if (shape == .pads) {
        const center = vec.vector3Add(at, vec.vector3Scale(heading(angle, lift), length * 0.43));
        return lump(true, b, r, r, center, length * 0.47, length * 0.20, color);
    }
    const outline: []const Profile = switch (shape) {
        .oval => &.{ .{ .along = 0.18, .width = 0.21 }, .{ .along = 0.47, .width = 0.33 }, .{ .along = 0.77, .width = 0.23 } },
        .lance => &.{ .{ .along = 0.22, .width = 0.13 }, .{ .along = 0.55, .width = 0.11 }, .{ .along = 0.82, .width = 0.05 } },
        .lobed => &.{ .{ .along = 0.17, .width = 0.23 }, .{ .along = 0.28, .width = 0.10 }, .{ .along = 0.39, .width = 0.34 }, .{ .along = 0.49, .width = 0.15 }, .{ .along = 0.61, .width = 0.30 }, .{ .along = 0.71, .width = 0.12 }, .{ .along = 0.81, .width = 0.19 } },
        .fan => &.{ .{ .along = 0.23, .width = 0.055 }, .{ .along = 0.60, .width = 0.34 }, .{ .along = 0.86, .width = 0.48 }, .{ .along = 0.97, .width = 0.31 } },
        .pads => unreachable,
    };
    const axis = vec.vector3Scale(heading(angle, lift), length);
    const side = vec.vector3Scale(v(-@sin(angle), 0, @cos(angle)), length * between(r, 0.83, 1.17));
    const curl = between(r, 0.06, 0.20);
    const sweep = between(r, -0.15, 0.15);
    var left = at;
    var right = at;
    var ridge = at;
    const light = mix(color, Color.white, 0.08);
    for (outline, 0..) |point, i| {
        var mid = vec.vector3Add(at, vec.vector3Scale(axis, point.along));
        mid = vec.vector3Add(mid, vec.vector3Scale(side, sweep * point.along * point.along));
        mid.y += length * curl * @import("melee.zig").arch(point.along);
        const wing = vec.vector3Scale(side, point.width);
        const l = vec.vector3Subtract(mid, wing);
        const h = vec.vector3Add(mid, wing);
        mid.y += 0.19 * point.width * length;
        if (i == 0) {
            b.tri(at, l, mid, color);
            b.tri(at, mid, h, light);
        } else {
            b.quad(left, l, mid, ridge, color);
            b.quad(ridge, mid, h, right, light);
        }
        left = l;
        right = h;
        ridge = mid;
    }
    const tip = vec.vector3Add(vec.vector3Add(at, axis), vec.vector3Scale(side, sweep));
    b.tri(left, tip, ridge, color);
    b.tri(ridge, tip, right, light);
}

fn foliage(b: *Builder, r: Random, at: V, direction: V, base_size: f32, leaves: Color) void {
    const style = b.recipes.tree;
    const size = base_size * switch (style.leaf_size) {
        .small => @as(f32, 0.65),
        .medium => 1,
        .large => 1.45,
    };
    if (style.leaf_shape == .pads and style.arrangement == .tip_cluster and style.fullness == .natural)
        return pad(true, b, r, at, size, leaves);
    // Advance the original pad's random stream so leaf edits cannot move later limbs.
    pad(false, b, r, at, size, leaves);
    b.shoot_seed +%= trunk_mesh.seed_mix;
    var prng = Random.DefaultPrng.init(b.shoot_seed);
    const rng = prng.random();
    const angle = if (@abs(direction.y) > 0.9) rng.float(f32) * tau else azimuthOf(direction);
    const axis = vec.vector3Scale(heading(angle, 0.24), base_size * 1.2);
    const clustered = style.arrangement == .tip_cluster;
    const nodes: usize = switch (style.fullness) {
        .sparse => 2,
        .natural => 4,
        .dense => 6,
    };
    const per_node: usize = switch (style.arrangement) {
        .opposite => 2,
        .whorled => 3,
        else => 1,
    };
    if (!clustered) {
        var stem = Limb{};
        stem.add(at, base_size * 0.04);
        stem.add(vec.vector3Add(at, axis), base_size * 0.012);
        tube(b, &stem, 3, Part.bark.color(), false);
    }
    b.part = .leaves;
    defer b.part = .bark;
    for (0..nodes) |i| {
        const u = @as(f32, @floatFromInt(i + 1)) / @as(f32, @floatFromInt(nodes));
        const base = if (clustered) at else vec.vector3Add(at, vec.vector3Scale(axis, u));
        for (0..per_node) |j| {
            const yaw = angle + switch (style.arrangement) {
                .tip_cluster => tau * u,
                .alternate => if (i % 2 == 0) @as(f32, 1) else -1,
                .opposite => if (j == 0) @as(f32, 1.15) else -1.15,
                .whorled => tau * @as(f32, @floatFromInt(j)) / 3 + @as(f32, @floatFromInt(i)) * 0.57,
            } + between(rng, -0.12, 0.12);
            const lift = between(rng, 0.02, 0.44) - (if (style.crown == .weeping) @as(f32, 0.65) else 0);
            const length = size * between(rng, 0.9, 1.25) * (if (clustered) @as(f32, 1.45) else 1.05 - 0.32 * u);
            leaf(b, base, yaw, length, lift, leafTone(shade(leaves, between(rng, 0.86, 1.08)), rng.float(f32)), rng);
        }
    }
}

fn shapeLimb(limb: *Limb, spread: f32, rise: f32) void {
    const root = limb.nodes[0].p;
    for (limb.nodes[1..limb.len], 1..) |*node, i| {
        const dx = node.p.x - root.x;
        const dz = node.p.z - root.z;
        node.p.x = root.x + dx * spread;
        node.p.z = root.z + dz * spread;
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(limb.len - 1));
        node.p.y += rise * t * @sqrt(dx * dx + dz * dz);
    }
}

fn crownLimb(limb: *Limb, style: gen.Tree) void {
    switch (style.crown) {
        .natural => {},
        .spreading => shapeLimb(limb, 1.42, -0.23),
        .upright => shapeLimb(limb, 0.56, 0.92),
        .weeping => shapeLimb(limb, 1.08, -1.12),
    }
}

fn leafy(b: *Builder, trunk: Limb, lean: f32, r: Random, parts: *TreeParts) void {
    const segments = trunk.len - 1;
    const style = b.recipes.tree;
    const bark = Part.bark.color();
    const leaves = Part.leaves.color();
    const tip_first = b.list.items.len;
    foliage(b, r, v(0, 0, 0), trunk.direction(trunk.len - 1), between(r, 0.72, 0.88), leaves);
    b.finishPart(parts, tip_first, .{ .crown = @intCast(segments) });
    var spin = r.float(f32) * tau;
    for (2..segments) |i| {
        const branch_first = b.list.items.len;
        const forks: usize = switch (style.branching) {
            .spiral => if (i == segments - 1) 1 else 1 + r.uintLessThan(usize, 2),
            .opposite_pairs => 2,
            .whorled => 3,
        };
        for (0..forks) |j| {
            if (style.branching == .spiral) spin += golden_angle + between(r, -0.3, 0.3) else spin = lean + @as(f32, @floatFromInt(i)) * 1.45 + tau * @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(forks));
            const node = trunk.nodes[i];
            const reach = between(r, 1.3, 2.0) * (1.25 - 0.1 * @as(f32, @floatFromInt(i)));
            var branch = grow(r, v(0, 0, 0), heading(spin, between(r, 0.15, 0.45)), reach, 3, node.r * 0.55, 0.035, 0.25, 0, 0.16);
            crownLimb(&branch, style);
            tube(b, &branch, 4, bark, false);
            const first = b.list.items.len;
            foliage(b, r, branch.tip(), branch.direction(branch.len - 1), between(r, 0.55, 0.75), leaves);
            if (b.detail == null) b.detail = b.close(first);
            if (r.float(f32) < 0.45) {
                const mid = branch.nodes[1];
                var twig = grow(r, mid.p, heading(spin + between(r, 0.6, 1.1) * (if (r.boolean()) @as(f32, 1) else -1), 0.45), reach * 0.55, 2, mid.r * 0.6, 0.025, 0.25, 0, 0.2);
                crownLimb(&twig, style);
                tube(b, &twig, 3, bark, false);
                foliage(b, r, twig.tip(), twig.direction(twig.len - 1), between(r, 0.4, 0.55), leaves);
            }
        }
        b.finishPart(parts, branch_first, .{ .crown = @intCast(i) });
    }
}

fn snag(b: *Builder, trunk: Limb, radius: f32, r: Random, parts: *TreeParts) void {
    const segments = trunk.len - 1;
    const style = b.recipes.snag;
    const wood = Part.wood.color();
    const roots = 3 + r.uintLessThan(usize, 3);
    var spin = r.float(f32) * tau;
    const root_first = b.list.items.len;
    for (0..roots) |_| {
        spin += tau / @as(f32, @floatFromInt(roots)) + between(r, -0.4, 0.4);
        const from = v(@cos(spin) * radius * 0.6, 0.3, @sin(spin) * radius * 0.6);
        var root = Limb{};
        root.add(from, radius * 0.45);
        const reach = between(r, 0.5, 0.95);
        var bend = spin;
        for (1..4) |k| {
            bend += between(r, -0.6, 0.6);
            const along = reach * @as(f32, @floatFromInt(k)) / 3;
            const lift = if (k == 3) 0.015 else between(r, 0.03, 0.12) * @as(f32, @floatFromInt(3 - k));
            root.add(v(from.x + @cos(bend) * along, lift, from.z + @sin(bend) * along), radius * std.math.lerp(0.45, 0.04, @as(f32, @floatFromInt(k)) / 3));
        }
        for (root.nodes[0..root.len]) |*node| switch (style.roots) {
            .natural => {},
            .buttressed => {
                node.r *= 1.8;
                node.p.y += node.r * 1.3;
            },
            .shallow => {
                node.r *= 0.72;
                node.p.y *= 0.55;
            },
        };
        tube(b, &root, 4, shade(wood, 0.9), true);
    }
    b.finishPart(parts, root_first, .{ .crown = 0 });
    const tip_first = b.list.items.len;
    const tip = v(0, 0, 0);
    const tip_radius = trunk.nodes[segments].r;
    // The bundled split crown's draws always run, so another crown cannot move the limbs below it.
    if (style.crown == .split) prongs(true, b, r, .split, tip, tip_radius, &spin) else {
        const crown_spin = spin;
        prongs(false, b, r, .split, tip, tip_radius, &spin);
        var prng = Random.DefaultPrng.init(b.shoot_seed +% trunk_mesh.seed_mix);
        var own_spin = crown_spin;
        prongs(true, b, prng.random(), style.crown, tip, tip_radius, &own_spin);
    }
    b.finishPart(parts, tip_first, .{ .crown = @intCast(segments) });
    for (1..segments) |i| {
        const branch_first = b.list.items.len;
        const forks = 1 + r.uintLessThan(usize, 2);
        for (0..forks) |_| {
            spin += golden_angle + between(r, -0.4, 0.4);
            const node = trunk.nodes[i];
            const reach = between(r, 0.9, 1.6) * (1.2 - 0.1 * @as(f32, @floatFromInt(i)));
            var branch = grow(r, v(0, 0, 0), heading(spin, between(r, 0.05, 0.45)), reach, 5, node.r * 0.5, 0.012, 0.25, 0.45, 0.17);
            switch (style.limbs) {
                .jagged => {},
                .reaching => shapeLimb(&branch, 1.15, 0.85),
                .drooping => shapeLimb(&branch, 1.15, -0.9),
            }
            tube(b, &branch, 4, wood, true);
            if (r.float(f32) < 0.6) {
                const mid = branch.nodes[2];
                const twig = grow(r, mid.p, heading(spin + between(r, 0.5, 1.0) * (if (r.boolean()) @as(f32, 1) else -1), 0.7), reach * 0.45, 3, mid.r * 0.7, 0.01, 0.3, 0.4, 0.15);
                tube(b, &twig, 3, wood, true);
            }
        }
        b.finishPart(parts, branch_first, .{ .crown = @intCast(i) });
    }
}

fn prongs(comptime build_mesh: bool, b: *Builder, r: Random, crown: @FieldType(gen.Snag, "crown"), at: V, radius: f32, spin: *f32) void {
    const count: usize = switch (crown) {
        .split => 2 + r.uintLessThan(usize, 2),
        .splintered => 6,
        .single_spike => 1,
    };
    for (0..count) |_| {
        spin.* += tau / @as(f32, @floatFromInt(count)) + between(r, -0.5, 0.5);
        const prong = grow(r, at, heading(spin.*, between(r, 0.95, 1.3)), between(r, 0.6, 1.1), 4, radius * 0.8, 0.012, 0.3, 0.35, 0.02);
        if (build_mesh) tube(b, &prong, 4, Part.wood.color(), true);
    }
}

// A placement's transform about its foot on the floor: scale, yaw, then lean, then lift.
pub const Placing = struct {
    x: f32,
    z: f32,
    scale: f32,
    turn: arena.masonry.Turn,
    lean: trunk_mesh.Lean,
    lift: f32,

    pub fn of(p: world_file.Placement) Placing {
        return .{
            .x = p.x,
            .z = p.z,
            .scale = if (p.kind.resizable()) p.scale else 1,
            .turn = .of(p.yaw),
            .lean = .degrees(p.lean, p.lean_dir),
            .lift = p.lift,
        };
    }

    // `local` is relative to the foot, with y measured from the floor.
    pub fn apply(pl: Placing, local: V) V {
        const offset = pl.lean.afterTurn(pl.turn, vec.vector3Scale(local, pl.scale));
        return vec.vector3Add(v(pl.x, arena.floor_y + pl.lift, pl.z), offset);
    }

    pub fn tilt(pl: Placing, p: V) V {
        var out = pl.lean.about(pl.x, pl.z, p);
        out.y += pl.lift;
        return out;
    }
};

pub fn baked(kind: world_file.Kind) bool {
    return kind.plant() or kind.ruin();
}

pub fn localBatch(p: world_file.Placement, recipes: gen.Recipes, fitting: wardrobe.Fitting) !Batch {
    var b = Builder{ .recipes = recipes, .fitting = fitting };
    errdefer b.list.deinit(gpa);
    var local = p;
    local.x = 0;
    local.z = 0;
    local.yaw = 0;
    local.lean = 0;
    local.lean_dir = 0;
    local.scale = 1;
    local.lift = 0;
    var parts = TreeParts{};
    if (p.kind.trunked()) {
        parts = b.treeParts(arena.treeOf(local));
    } else {
        if (p.kind.ruin()) try b.ruin(local) else if (p.kind == .grass) placeTuft(&b, local);
        b.finishPart(&parts, 0, .whole);
    }
    const vertices = try b.toOwned();
    errdefer gpa.free(vertices);
    return .{ .vertices = vertices, .items = try gpa.dupe(Item, parts.constSlice()) };
}

const Matrices = std.BoundedArray(rl.Matrix, max_tree_parts);

pub fn liveMatrices(p: world_file.Placement, recipes: gen.Recipes, parts: []const Item) Matrices {
    if (p.kind.trunked()) return treeMatrices(arena.treeOf(p), recipes, parts);
    var matrices = Matrices{};
    std.debug.assert(parts.len == 1);
    matrices.appendAssumeCapacity(matrixOf(p));
    return matrices;
}

fn treeMatrices(t: arena.Tree, recipes: gen.Recipes, parts: []const Item) Matrices {
    const limb = trunk_mesh.grow(t, recipes).trunk;
    const right = t.lean.afterTurn(t.turn, v(t.scale, 0, 0));
    const up = t.lean.apply(v(0, t.scale, 0));
    const forward = t.lean.afterTurn(t.turn, v(0, 0, t.scale));
    var matrices = Matrices{};
    for (parts) |part| {
        const matrix = switch (part.joint) {
            .segment => |i| segment: {
                const from = limb.nodes[i].p;
                const to = limb.nodes[i + 1].p;
                break :segment affine(v(from.x, from.y + t.lift, from.z), v(t.scale, 0, 0), vec.vector3Subtract(to, from), v(0, 0, t.scale));
            },
            .crown => |i| crown: {
                const node = limb.nodes[i].p;
                break :crown affine(v(node.x, node.y + t.lift, node.z), right, up, forward);
            },
            .whole => unreachable,
        };
        matrices.appendAssumeCapacity(matrix);
    }
    return matrices;
}

pub fn matrixOf(p: world_file.Placement) rl.Matrix {
    const placing = Placing.of(p);
    const o = placing.apply(v(0, 0, 0));
    const ex = vec.vector3Subtract(placing.apply(v(1, 0, 0)), o);
    const ey = vec.vector3Subtract(placing.apply(v(0, 1, 0)), o);
    const ez = vec.vector3Subtract(placing.apply(v(0, 0, 1)), o);
    const t = vec.vector3Subtract(o, vec.vector3Scale(ey, arena.floor_y));
    return affine(t, ex, ey, ez);
}

fn affine(t: V, ex: V, ey: V, ez: V) rl.Matrix {
    return .{
        .m0 = ex.x, .m4 = ey.x, .m8 = ez.x, .m12 = t.x,
        .m1 = ex.y, .m5 = ey.y, .m9 = ez.y, .m13 = t.y,
        .m2 = ex.z, .m6 = ey.z, .m10 = ez.z, .m14 = t.z,
        .m3 = 0, .m7 = 0, .m11 = 0, .m15 = 1,
    };
}

fn placeTuft(b: *Builder, p: world_file.Placement) void {
    var prng = Random.DefaultPrng.init(p.seed);
    b.sample = art.variationSample(p.seed);
    const first = b.list.items.len;
    tuft(false, b, &prng, v(0, arena.floor_y, 0), Part.blades.color());
    const placing = Placing.of(p);
    for (b.list.items[first..]) |*vertex| vertex.p = placing.apply(v(vertex.p.x, vertex.p.y - arena.floor_y, vertex.p.z));
}

fn tuft(comptime shared_stream: bool, b: *Builder, layout_rng: *Random.DefaultPrng, at: V, color: Color) void {
    const style = b.recipes.grass;
    if (std.meta.eql(style, gen.Grass{})) return grassBlades(true, b, layout_rng.random(), at, color, style);
    var variant = layout_rng.*;
    // The next preview tuft starts where the default recipe left its shared stream.
    if (shared_stream) grassBlades(false, b, layout_rng.random(), at, color, .{});
    if (style.seed_variation != 0) variant = Random.DefaultPrng.init(variant.random().int(u64) ^ style.seed_variation);
    grassBlades(true, b, variant.random(), at, color, style);
}

fn grassBlades(comptime build_mesh: bool, b: *Builder, r: Random, at: V, color: Color, style: gen.Grass) void {
    b.part = .blades;
    const big = switch (style.tuft) {
        .mixed => r.float(f32) < 0.32,
        .sprigs => false,
        .clumps => true,
    };
    const blades: usize = if (big) 5 + r.uintLessThan(usize, 4) else 2 + r.uintLessThan(usize, 3);
    const tall = if (big) between(r, 0.4, 0.72) else between(r, 0.16, 0.34);
    const fan = r.float(f32) * tau;
    const spread: f32 = switch (style.arrangement) {
        .fan => if (big) tau * 0.9 else between(r, 1.2, 1.9),
        .radial => tau * 0.9,
        .swept => 0.6,
    };
    const width = tall * between(r, 0.1, 0.14) * switch (style.blade) {
        .tapered => @as(f32, 1),
        .broad => 1.8,
        .needle => 0.38,
    };
    for (0..blades) |k| {
        const u = if (blades == 1) 0.5 else @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(blades - 1));
        const offcenter = @abs(u - 0.5) * 2;
        const azimuth = fan + spread * (u - 0.5) + between(r, -0.2, 0.2);
        var lean = (if (big) std.math.lerp(0.12, 0.85, offcenter) else std.math.lerp(0.2, 0.75, offcenter)) + between(r, -0.08, 0.08);
        switch (style.bend) {
            .natural => {},
            .upright => lean *= 0.32,
            .arching => lean += 0.55,
        }
        const length = tall * std.math.lerp(1.0, 0.6, offcenter) * between(r, 0.85, 1.1);
        const root_offset = between(r, 0.01, 0.05);
        const tint = between(r, 0.92, 1.05);
        if (!build_mesh) continue;
        const out = v(@cos(azimuth), 0, @sin(azimuth));
        const side = v(-out.z * width, 0, out.x * width);
        const dir = v(out.x * @sin(lean), @cos(lean), out.z * @sin(lean));
        const root = vec.vector3Add(at, vec.vector3Scale(out, root_offset));
        const mid = vec.vector3Add(vec.vector3Add(root, vec.vector3Scale(dir, length * 0.5)), vec.vector3Scale(out, 0.06 * length));
        const tip = vec.vector3Add(vec.vector3Add(root, vec.vector3Scale(dir, length)), v(out.x * 0.22 * length, -0.06 * length, out.z * 0.22 * length));
        const narrow = vec.vector3Scale(side, 0.6);
        const blade = shade(color, tint);
        b.quad(vec.vector3Subtract(root, side), vec.vector3Add(root, side), vec.vector3Add(mid, narrow), vec.vector3Subtract(mid, narrow), shade(blade, 0.86));
        b.tri(vec.vector3Subtract(mid, narrow), vec.vector3Add(mid, narrow), tip, blade);
    }
}

test "every tree and snag has geometry around its trunk and every tuft stands where it was placed" {
    const recipes = gen.Recipes{ .tree = .{ .leaf_shape = .oval } };
    var w = try world_file.loadBundled(world_file.fixture_map);
    defer w.deinit();
    const tufts = [_]world_file.Placement{
        .{ .kind = .grass, .x = 3.1, .z = -2.2, .yaw = 75, .scale = 0.92, .seed = 120 },
        .{ .kind = .grass, .x = -4, .z = 6, .yaw = 200, .scale = 1.2, .seed = 99 },
    };
    for (tufts) |p| _ = try w.add(p);
    var specimen = specimenTree(false);
    specimen.x = 7;
    specimen.z = -3;
    _ = try w.add(.{ .kind = .tree, .x = 7, .z = -3, .scale = specimen.scale, .seed = specimen.seed });
    const ground = try groundOf(&w);
    defer gpa.destroy(ground);
    var mesh = try Mesh.snapshot(&w, recipes, &.{});
    defer mesh.deinit();
    try mesh.generateOn(ground);
    try std.testing.expect(!try mesh.apply(recipes, ground));
    const preview = try Specimen.init(.tree, recipes);
    defer preview.deinit();
    try std.testing.expectEqual(preview.vertices.len, mesh.trees.items[mesh.trees.items.len - 1].count);
    var index: usize = 0;
    for (w.placements.items) |p| {
        if (!p.kind.trunked()) continue;
        const t = arena.treeOf(p);
        const item = mesh.trees.items[index];
        index += 1;
        try std.testing.expect(item.count > 0 and item.count % 3 == 0);
        try std.testing.expect(calc.distXZ(item.center, v(t.x, 0, t.z)) < item.radius);
        var top: f32 = 0;
        for (mesh.trees.vertices[item.first..][0..item.count]) |vertex| top = @max(top, vertex.p.y);
        try std.testing.expect(top > (if (t.snag) @as(f32, 2.6) else 2.5) * t.scale);
    }
    try std.testing.expectEqual(w.count(.grass), mesh.grass.items.len);
    for (mesh.grass.items[mesh.grass.items.len - tufts.len ..], tufts) |item, p| {
        try std.testing.expect(item.count % 3 == 0);
        for (mesh.grass.vertices[item.first..][0..item.count]) |vertex| {
            try std.testing.expect(vertex.p.y < 0.7 * p.scale + arena.floor_y + 0.01);
            try std.testing.expect(calc.distXZ(vertex.p, v(p.x, 0, p.z)) < 0.6 * p.scale);
        }
    }
}

test "a styled tree grows, bakes and stands exactly as the shared recipe with its rows would grow it" {
    const shared = gen.Recipes{ .tree = .{ .leaf_shape = .oval, .seed_variation = 3 }, .snag = .{ .roots = .shallow } };
    inline for (.{ world_file.Kind.tree, world_file.Kind.snag }) |kind| {
        var own: @FieldType(gen.Style, @tagName(kind)) = .{};
        inline for (std.meta.fields(@TypeOf(own))) |f| {
            const options = std.enums.values(@typeInfo(f.type).optional.child);
            @field(own, f.name) = options[options.len - 1];
        }
        const style = @unionInit(gen.Style, @tagName(kind), own);
        const plain = world_file.Placement{ .kind = kind, .x = 2, .z = -1, .yaw = 40, .lean = 6, .lean_dir = 70, .scale = 1.1, .seed = 515 };
        var styled = plain;
        styled.style = style;
        const resolved = shared.with(style);
        try std.testing.expect(!std.meta.eql(resolved, shared));

        const expected = try localBatch(plain, resolved, .{});
        defer expected.deinit();
        const got = try localBatch(styled, shared, .{});
        defer got.deinit();
        try std.testing.expect(sameVertices(expected.vertices, got.vertices));
        const unstyled = try localBatch(plain, shared, .{});
        defer unstyled.deinit();
        try std.testing.expect(!sameVertices(expected.vertices, unstyled.vertices));

        const profile = trunk_mesh.grow(arena.treeOf(styled), shared).trunk;
        const want = trunk_mesh.grow(arena.treeOf(plain), resolved).trunk;
        try std.testing.expectEqual(want.len, profile.len);
        for (want.nodes[0..want.len], profile.nodes[0..profile.len]) |a, b| try std.testing.expect(std.meta.eql(a, b));

        var w = World{};
        defer w.deinit();
        _ = try w.add(styled);
        _ = try w.add(plain);
        var mesh = try Mesh.generate(&w, shared, &.{});
        defer mesh.deinit();
        const first = mesh.trees.items[0];
        var reference = World{};
        defer reference.deinit();
        _ = try reference.add(plain);
        var alone = try Mesh.generate(&reference, resolved, &.{});
        defer alone.deinit();
        try std.testing.expect(sameVertices(alone.trees.vertices, mesh.trees.vertices[first.first..][0..first.count]));
    }
}

fn sameVertices(a: []const Vertex, b: []const Vertex) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.meta.eql(x, y)) return false;
    return true;
}

test "a footing changes only when the departure mask in its window changes" {
    var w = World{};
    const ground = try groundOf(&w);
    defer gpa.destroy(ground);
    const win = terrain.Window.around(0, 0, 4, 4);
    const flat = footingSig(ground, win, 0);
    w.terrain.levels[terrain.cellAt(8, 0).?] = 1;
    ground.build(&w);
    try std.testing.expectEqual(flat, footingSig(ground, win, 0));

    const first = terrain.index(win.i0, win.j0);
    w.terrain.levels[first] = -1;
    ground.build(&w);
    const low = footingSig(ground, win, 0);
    try std.testing.expect(low != flat);
    w.terrain.levels[first] = 0;
    w.terrain.levels[terrain.index(win.i1, win.j1)] = 1;
    ground.build(&w);
    const high = footingSig(ground, win, 0);
    try std.testing.expect(high != flat and high != low);
}

test "a fog anchor saturates at the near and far cliff margins" {
    var w = World{};
    w.terrain.levels[terrain.cellAt(0.25, 0.25).?] = 1;
    const ground = try groundOf(&w);
    defer gpa.destroy(ground);
    const reach = anchor_margin + anchor_blend;
    for ([_]f32{ 0, anchor_margin, anchor_margin + anchor_blend * 0.5, reach, reach + 0.25 }) |distance| {
        var vertices = [_]Vertex{.{ .p = v(terrain.cell + distance, arena.floor_y, 0.25), .c = .white, .uv = .{ .x = 0, .y = 0 } }};
        _ = try anchor(&vertices, ground, 1, 0.25);
        try std.testing.expectEqual(1 - calc.ease(distance, anchor_margin, reach), vertices[0].anchor[2]);
    }
}

test "plants that reach other ground levels take their whole fog from their foot, and flat ground anchors none" {
    var cliffs = try world_file.loadBundled(world_file.cliffs_fixture);
    defer cliffs.deinit();
    var mesh = try Mesh.generate(&cliffs, .{}, &.{});
    defer mesh.deinit();
    const ground = try groundOf(&cliffs);
    defer gpa.destroy(ground);
    var index: usize = 0;
    for (cliffs.placements.items) |p| {
        if (!p.kind.trunked()) continue;
        const item = mesh.trees.items[index];
        index += 1;
        const level = ground.rise(p.x, p.z);
        var strongest: f32 = 0;
        for (mesh.trees.vertices[item.first..][0..item.count]) |vertex| {
            strongest = @max(strongest, vertex.anchor[2]);
            try std.testing.expect(vertex.anchor[2] >= 0 and vertex.anchor[2] <= 1);
            for (fogSamples(vertex.p, arena.floor_y + level)) |q| {
                if (ground.departs(terrain.cellAt(q[0], q[1]).?, level)) try std.testing.expectEqual([3]f32{ p.x, p.z, 1 }, vertex.anchor);
            }
        }
        if (p.x == 6 and p.z == 3) try std.testing.expect(strongest < 1) else try std.testing.expectEqual(@as(f32, 1), strongest);
    }
    var flat = try world_file.loadBundled(world_file.fixture_map);
    defer flat.deinit();
    var plain = try Mesh.generate(&flat, .{}, &.{});
    defer plain.deinit();
    for ([_][]const Vertex{ plain.trees.vertices, plain.grass.vertices }) |list| {
        for (list) |vertex| try std.testing.expectEqual(@as(f32, 0), vertex.anchor[2]);
    }
}

test "live object matrices reproduce baked vertices and pin each tree ring to its collision profile" {
    const cases = [_]world_file.Placement{
        .{ .kind = .grass, .x = 3, .z = -2, .yaw = 75, .scale = 1.1, .lean = 9, .lean_dir = 40, .lift = 0.02, .seed = 120 },
        .{ .kind = .arch, .x = -4, .z = 5, .yaw = 37, .lean = 1.5, .lean_dir = 200, .seed = 4, .shape = .{ .w = 1.7, .d = 0.46, .top = 3.1, .missing = 3 } },
        .{ .kind = .wall, .x = 1, .z = 1, .yaw = 270, .shape = .{ .w = 1.6, .d = 0.44, .top = 2 } },
        .{ .kind = .tree, .x = 6, .z = 2, .seed = 99 },
        .{ .kind = .tree, .x = -6, .z = 2, .lift = -0.3, .seed = 98 },
        .{ .kind = .tree, .x = 32, .z = -12, .yaw = 22.5, .lean = 21, .lean_dir = 127, .scale = 0.43, .lift = 0.4, .seed = 51, .style = .{ .tree = .{ .trunk = .windswept } } },
        .{ .kind = .snag, .x = -9, .z = -7, .yaw = 63, .lean = -13, .lean_dir = 49, .scale = 1.8, .lift = -0.7, .seed = 75 },
        .{ .kind = .pier, .x = 2, .z = -6, .scale = 2, .shape = .{ .w = 0.5, .d = 0.5, .top = 2.4 } },
    };
    const recipes = gen.Recipes{ .tree = .{ .leaf_shape = .oval }, .snag = .{ .roots = .shallow } };
    for (cases) |p| {
        var w = World{};
        defer w.deinit();
        _ = try w.add(p);
        var mesh = try Mesh.generate(&w, recipes, &.{});
        defer mesh.deinit();
        const batch = switch (p.kind) {
            .grass => &mesh.grass,
            .tree, .snag => &mesh.trees,
            else => &mesh.ruins,
        };
        const local = try localBatch(p, recipes, .{});
        defer local.deinit();
        try std.testing.expectEqual(local.vertices.len, batch.vertices.len);
        const matrices = liveMatrices(p, recipes, local.items);
        var worst: f32 = 0;
        var end: usize = 0;
        for (local.items, matrices.constSlice()) |part, m| {
            try std.testing.expectEqual(end, part.first);
            end += part.count;
            for (local.vertices[part.first..end], batch.vertices[part.first..end]) |a, b| {
                worst = @max(worst, vec.vector3Distance(vec.vector3Transform(a.p, m), b.p));
            }
            if (part.joint == .segment) {
                const limb = trunk_mesh.grow(arena.treeOf(p), recipes).trunk;
                const node = limb.nodes[part.joint.segment];
                const point = vec.vector3Transform(local.vertices[part.first].p, m);
                const expected = vec.vector3Add(v(node.p.x, node.p.y + p.lift, node.p.z), vec.vector3Scale(trunk_mesh.rim[0], node.r));
                try std.testing.expect(vec.vector3Distance(point, expected) < 0.0001);
            } else if (part.joint == .crown) {
                const limb = trunk_mesh.grow(arena.treeOf(p), recipes).trunk;
                const node = limb.nodes[part.joint.crown].p;
                try std.testing.expectEqual(v(node.x, node.y + p.lift, node.z), vec.vector3Transform(v(0, 0, 0), m));
            }
        }
        try std.testing.expectEqual(local.vertices.len, end);
        try std.testing.expect(worst < 0.0005);
    }
}

test "an object's own look bakes into its cut's band, and a ruin's into its stone alpha" {
    var w = World{};
    defer w.deinit();
    var tree = world_file.Placement{ .kind = .tree, .x = 6, .z = 2, .seed = 99 };
    tree.tailoring.at(.leaves).set.insert(.red);
    var wall = world_file.Placement{ .kind = .wall, .x = 1, .z = 1, .shape = .{ .w = 1.6, .d = 0.44, .top = 2 } };
    wall.tailoring.at(.stone).set.insert(.blue);
    _ = try w.add(tree);
    _ = try w.add(wall);
    var cuts = wardrobe.Cuts{};
    try cuts.sync(w.placements.items);
    var mesh = try Mesh.generate(&w, .{}, &cuts);
    defer mesh.deinit();
    const own_leaves = cuts.fitting(w.placements.items[0]).band(.leaves);
    try std.testing.expect(own_leaves != Part.leaves.band());
    var counts = [2]usize{ 0, 0 };
    for (mesh.trees.vertices) |vertex| {
        const band: u8 = @intFromFloat(@floor(vertex.uv.x / wardrobe.bandOffset(1) + 0.5));
        try std.testing.expect(band != Part.leaves.band());
        if (band == own_leaves) counts[0] += 1;
        if (band == Part.bark.band()) counts[1] += 1;
    }
    try std.testing.expect(counts[0] > 0 and counts[1] > 0);
    const alpha = cuts.fitting(w.placements.items[1]).stoneAlpha();
    try std.testing.expect(alpha != wardrobe.uncut_alpha);
    for (mesh.ruins.vertices) |vertex| try std.testing.expectEqual(alpha, vertex.c.a);
}

test "plant specimens tag whole triangles and include every editable part" {
    for (std.enums.values(wardrobe.Model)) |model| {
        const kind = model.generator() orelse continue;
        const plant = try Specimen.init(kind, .{});
        defer plant.deinit();
        try std.testing.expectEqual(@as(usize, plant.bounds.count), plant.vertices.len);
        if (plant.shoot) |shoot| {
            try std.testing.expect(shoot.count > 0);
            try std.testing.expect(shoot.first + shoot.count <= plant.bounds.count);
        }
        var found = std.EnumSet(Part).initEmpty();
        var triangles = std.mem.window(Vertex, plant.vertices, 3, 3);
        while (triangles.next()) |tri| {
            try std.testing.expectEqual(@as(usize, 3), tri.len);
            try std.testing.expectEqual(tri[0].uv, tri[1].uv);
            try std.testing.expectEqual(tri[1].uv, tri[2].uv);
            for (model.parts()) |p| {
                if (tri[0].uv.x >= p.texCoord() and tri[0].uv.x <= p.texCoord() + 1) {
                    found.insert(p);
                    break;
                }
            } else return error.UnexpectedPlantMaterial;
        }
        try std.testing.expectEqual(model.parts().len, found.count());
    }
}

test "an independently seeded tuft matches the preview stream at the same state" {
    const origin = v(0, arena.floor_y, 0);
    const color = Part.blades.color();
    for ([_]u16{ 0, 59 }) |seed_variation| {
        var placed = Builder{ .recipes = .{ .grass = .{ .tuft = .clumps, .seed_variation = seed_variation } } };
        defer placed.list.deinit(gpa);
        var preview = Builder{ .recipes = placed.recipes };
        defer preview.list.deinit(gpa);
        var shared = Random.DefaultPrng.init(42);
        for (0..4) |_| {
            var independent = shared;
            tuft(false, &placed, &independent, origin, color);
            tuft(true, &preview, &shared, origin, color);
        }
        try std.testing.expectEqualSlices(Vertex, preview.list.items, placed.list.items);
    }
}

test "a snag's crown choice leaves its side limbs where they were" {
    const base = try Specimen.init(.snag, .{});
    defer base.deinit();
    for (std.enums.values(@FieldType(gen.Snag, "crown"))) |crown| {
        const edited = try Specimen.init(.snag, .{ .snag = .{ .crown = crown } });
        defer edited.deinit();
        const limbs = 240;
        try std.testing.expectEqualSlices(Vertex, base.vertices[base.vertices.len - limbs ..], edited.vertices[edited.vertices.len - limbs ..]);
    }
}

test "generator rules change model geometry reproducibly" {
    for (std.enums.values(gen.Kind)) |kind| {
        const base = try Specimen.init(kind, .{});
        defer base.deinit();
        for (gen.rows(kind), 0..) |_, i| {
            var recipes = gen.Recipes{};
            recipes.step(kind, i, true);
            const edited = try Specimen.init(kind, recipes);
            defer edited.deinit();
            const repeat = try Specimen.init(kind, recipes);
            defer repeat.deinit();
            const changed = base.vertices.len != edited.vertices.len or changed: {
                for (base.vertices, edited.vertices) |a, b| if (!std.meta.eql(a, b)) break :changed true;
                break :changed false;
            };
            try std.testing.expect(changed);
            try std.testing.expectEqualSlices(Vertex, edited.vertices, repeat.vertices);
        }
    }
}
