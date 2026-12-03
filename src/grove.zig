const std = @import("std");
const rl = @import("raylib");
const arena = @import("arena.zig");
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
    const ground = try std.heap.page_allocator.create(terrain.Ground);
    ground.build(w);
    return ground;
}
const World = world_file.World;
const wardrobe = @import("wardrobe.zig");
const Part = wardrobe.Part;
const gl = rl.gl;
const paper = @import("paper.zig");
pub const Vertex = paper.Vertex;
// One placement's run of vertices; the editor hides an item while its object draws live.
pub const Item = struct { center: V, radius: f32, first: u32, count: u32, id: u32 = world_file.unplaced_id, hidden: bool = false, footing: ?Footing = null };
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
    vertices: []Vertex,
    items: []Item,
    array: ?paper.VertexArray = null,

    fn take(b: *Builder, items: *std.ArrayListUnmanaged(Item)) !Batch {
        const gpa = std.heap.page_allocator;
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

    pub fn vao(batch: Batch) u32 {
        return if (batch.array) |array| array.vao else 0;
    }

    pub fn deinit(batch: Batch) void {
        if (batch.array) |array| array.deinit();
        std.heap.page_allocator.free(batch.vertices);
        std.heap.page_allocator.free(batch.items);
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

// Consecutive items the view sees, merged into one draw.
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
    std.heap.page_allocator.free(vertices.*);
    vertices.* = &.{};
    return array;
}

pub const Mesh = struct {
    ruins: Batch,
    trees: Batch,
    grass: Batch,
    recipes: gen.Recipes = .{},
    cuts: wardrobe.Cuts,
    world: World,

    fn buildRuins(w: *const World, ground: *const terrain.Ground, cuts: *const wardrobe.Cuts) !Batch {
        const gpa = std.heap.page_allocator;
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
        const gpa = std.heap.page_allocator;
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
            if (p.lift != 0) for (b.list.items[first..]) |*vertex| {
                vertex.p.y += p.lift;
            };
            var item = b.item(first, p.id);
            item.footing = try anchor(b.list.items[first..], ground, p.x, p.z);
            try items.append(gpa, item);
        }
        return Batch.take(&b, &items);
    }

    fn buildGrass(w: *const World, ground: *const terrain.Ground, style: gen.Grass, cuts: *const wardrobe.Cuts) !Batch {
        const gpa = std.heap.page_allocator;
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

    // CPU only, so a worker thread can bake while the main thread keeps drawing.
    pub fn generate(w: *const World, recipes: gen.Recipes, cuts: *const wardrobe.Cuts) !Mesh {
        var copy = try w.clone();
        errdefer copy.deinit();
        const ground = try groundOf(w);
        defer std.heap.page_allocator.destroy(ground);
        const trees = try buildTrees(w, ground, recipes, cuts);
        errdefer trees.deinit();
        const ruins = try buildRuins(w, ground, cuts);
        errdefer ruins.deinit();
        return .{ .ruins = ruins, .trees = trees, .grass = try buildGrass(w, ground, recipes.grass, cuts), .recipes = recipes, .cuts = cuts.*, .world = copy };
    }

    pub fn upload(mesh: *Mesh) !void {
        for (mesh.batches()) |batch| try batch.upload();
    }

    pub fn init(w: *const World, recipes: gen.Recipes, cuts: *const wardrobe.Cuts) !Mesh {
        var mesh = try generate(w, recipes, cuts);
        errdefer mesh.deinit();
        try mesh.upload();
        arena.applyTrunks(recipes);
        return mesh;
    }

    pub fn batches(m: *Mesh) [3]*Batch {
        return .{ &m.ruins, &m.trees, &m.grass };
    }

    // Whether `ground` would change the fog any baked plant takes from near its foot.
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

    pub fn rebuild(m: *Mesh, w: *const World, cuts: *const wardrobe.Cuts) !void {
        var next = try init(w, m.recipes, cuts);
        errdefer next.deinit();
        m.deinit();
        m.* = next;
    }

    pub fn apply(m: *Mesh, recipes: gen.Recipes) !bool {
        if (std.meta.eql(m.recipes, recipes)) return false;
        const ground = try groundOf(&m.world);
        defer std.heap.page_allocator.destroy(ground);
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
            arena.applyTrunks(recipes);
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
        const gpa = std.heap.page_allocator;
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
        std.heap.page_allocator.free(s.vertices);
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
        const shared = b.recipes;
        b.recipes = shared.with(t.style);
        defer b.recipes = shared;
        var growth = trunk_mesh.grow(t, shared);
        b.shoot_seed = growth.seed;
        b.sample = growth.sample;
        b.leaf_sample = growth.leaf_sample;
        b.detail = null;
        b.part = if (t.snag) .wood else .bark;
        drawTrunk(b, &growth.trunk, b.part.color());
        const crown = b.list.items.len;
        const detail_before = b.detail;
        if (t.snag) snag(b, t, growth.upright, growth.prng.random()) else leafy(b, t, growth.upright, growth.bearing, growth.prng.random());
        if (t.upright()) return;
        for (b.list.items[crown..]) |*vertex| vertex.p = t.pose(vertex.p);
        if (b.detail != null and detail_before == null) b.detail = b.span(b.detail.?.first, b.detail.?.count);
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
        return b.list.toOwnedSlice(std.heap.page_allocator);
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

// The floor a plant part's fog follows: under it, and behind it on screen down to the plant's own ground.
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
    if (ground.flat) return footing;
    const gpa = std.heap.page_allocator;
    var rim = std.ArrayListUnmanaged([2]f32){};
    defer rim.deinit(gpa);
    for (win.j0..win.j1 + 1) |j| for (win.i0..win.i1 + 1) |i| {
        const c = terrain.index(i, j);
        if (!ground.departs(c, level)) continue;
        const edge = for (terrain.grid_steps) |d| {
            const n = terrain.neighbor(c, d[0], d[1]) orelse continue;
            if (!ground.departs(n, level)) break true;
        } else false;
        if (edge) try rim.append(gpa, terrain.center(c));
    };
    if (rim.items.len == 0) return footing;
    for (run) |*vertex| {
        var nearest: f32 = reach;
        for (fogSamples(vertex.p, base)) |q| {
            const c = terrain.cellAt(q[0], q[1]);
            if (c != null and ground.departs(c.?, level)) nearest = 0;
            for (rim.items) |m| {
                const dx = @max(0, @abs(q[0] - m[0]) - terrain.cell / 2);
                const dz = @max(0, @abs(q[1] - m[1]) - terrain.cell / 2);
                nearest = @min(nearest, @sqrt(dx * dx + dz * dz));
            }
        }
        vertex.anchor = .{ x, z, 1 - arena.ease(nearest, anchor_margin, reach) };
    }
    return footing;
}

fn footingSig(ground: *const terrain.Ground, win: terrain.Window, level: f32) u64 {
    var h = std.hash.Wyhash.init(0);
    var bits: u64 = 0;
    var count: usize = 0;
    for (win.j0..win.j1 + 1) |j| for (win.i0..win.i1 + 1) |i| {
        bits = bits << 1 | @intFromBool(ground.departs(terrain.index(i, j), level));
        count += 1;
        if (count % 64 == 0) h.update(std.mem.asBytes(&bits));
    };
    h.update(std.mem.asBytes(&bits));
    return h.final();
}

// The draw run of `count` vertices from `first`, bounded by the sphere around their box.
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

const shade = art.tint;

const between = arena.between;
const heading = trunk_mesh.heading;

fn elevationOf(d: V) f32 {
    return std.math.asin(std.math.clamp(d.y, -1, 1));
}

fn azimuthOf(d: V) f32 {
    return std.math.atan2(d.z, d.x);
}

const trunk_mesh = @import("trunks.zig");
const Limb = trunk_mesh.Limb;

fn drawTrunk(b: *Builder, limb: *const Limb, color: Color) void {
    var previous: [trunk_mesh.rim.len]V = undefined;
    for (limb.nodes[0..limb.len], 0..) |node, i| {
        var ring: [trunk_mesh.rim.len]V = undefined;
        for (trunk_mesh.rim, &ring) |unit, *vertex| vertex.* = vec.vector3Add(node.p, vec.vector3Scale(unit, node.r));
        if (i > 0) b.strip(&previous, &ring, if (i + 1 == limb.len) node.p else null, color);
        previous = ring;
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

fn lump(comptime build_mesh: bool, b: *Builder, r: Random, center: V, radius: f32, height: f32, color: Color) void {
    const sides = 6;
    const phase = r.float(f32) * tau;
    const levels = [_][2]f32{ .{ 0.82, 0 }, .{ 1.0, 0.32 }, .{ 0.62, 0.74 } };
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
    for ([_]usize{ 1, 4 }) |k| {
        const root = vec.vector3Lerp(rings[1][k], rings[1][k + 1], 0.35);
        const yaw = azimuthOf(vec.vector3Subtract(root, center));
        const length = radius * (0.42 + 0.10 * @sin(yaw));
        const axis = vec.vector3Scale(heading(yaw + 0.2, -0.24), length);
        const mid = vec.vector3Add(root, vec.vector3Scale(axis, 0.52));
        const side = vec.vector3Scale(heading(yaw + std.math.pi * 0.5, 0), length * 0.26);
        const ridge = vec.vector3Add(mid, v(0, length * 0.10, 0));
        const tip = vec.vector3Add(root, axis);
        const ink = leafTone(color, 0.5 + 0.5 * @sin(yaw));
        b.quad(root, vec.vector3Subtract(mid, side), tip, ridge, ink);
        b.quad(root, ridge, tip, vec.vector3Add(mid, side), shade(ink, 1.05));
    }
}

fn leafTone(color: Color, warmth: f32) Color {
    return mix(color, if (warmth < 0.5) Color.init(76, 112, 108, 255) else Color.init(185, 159, 78, 255), 0.23 * @abs(2 * warmth - 1));
}

fn pad(comptime build_mesh: bool, b: *Builder, r: Random, at: V, size: f32, leaves: Color) void {
    b.part = .leaves;
    defer b.part = .bark;
    const count = 2 + r.uintLessThan(u32, 2);
    for (0..count) |i| {
        const angle = r.float(f32) * tau;
        const offset = if (i == 0) 0 else size * between(r, 0.3, 0.55);
        const radius = size * between(r, 0.55, 0.82);
        const height = radius * between(r, 0.38, 0.52);
        const jitter = between(r, -0.08, 0.1);
        const tint = between(r, 0.9, 1.07);
        const center = if (build_mesh) v(at.x + @cos(angle) * offset, at.y - 0.18 * height + (if (i == 0) 0 else jitter), at.z + @sin(angle) * offset) else at;
        lump(build_mesh, b, r, center, radius, height, if (build_mesh) leafTone(shade(leaves, tint), 0.5 + 0.5 * @sin(angle)) else leaves);
    }
}

// Width along the midrib, from the petiole to the tip.
const Profile = struct { along: f32, width: f32 };
fn leaf(b: *Builder, at: V, angle: f32, length: f32, lift: f32, color: Color, r: Random) void {
    const shape = b.recipes.tree.leaf_shape;
    if (shape == .pads) {
        const center = vec.vector3Add(at, vec.vector3Scale(heading(angle, lift), length * 0.43));
        return lump(true, b, r, center, length * 0.47, length * 0.20, color);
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
        mid.y += length * curl * @sin(std.math.pi * point.along);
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
    if (style.leaf_shape != .pads) {
        const root = if (clustered) at else vec.vector3Add(at, axis);
        const yaw = angle + between(rng, -0.38, 0.38);
        for ([_]f32{ -0.44, 0.62 }) |turn| {
            const lift = between(rng, 0.2, 0.53) - (if (style.crown == .weeping) @as(f32, 0.55) else 0);
            leaf(b, root, yaw + turn, size * between(rng, 0.42, 0.67), lift, leafTone(leaves, between(rng, 0.62, 1)), rng);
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

fn leafy(b: *Builder, t: arena.Tree, trunk: Limb, lean: f32, r: Random) void {
    const s = t.scale;
    const segments = trunk.len - 1;
    const style = b.recipes.tree;
    const bark = Part.bark.color();
    const leaves = Part.leaves.color();
    foliage(b, r, trunk.tip(), trunk.direction(trunk.len - 1), between(r, 0.72, 0.88) * s, leaves);
    var spin = r.float(f32) * tau;
    for (2..segments) |i| {
        const forks: usize = switch (style.branching) {
            .spiral => if (i == segments - 1) 1 else 1 + r.uintLessThan(usize, 2),
            .opposite_pairs => 2,
            .whorled => 3,
        };
        for (0..forks) |j| {
            if (style.branching == .spiral) spin += golden_angle + between(r, -0.3, 0.3) else spin = lean + @as(f32, @floatFromInt(i)) * 1.45 + tau * @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(forks));
            const node = trunk.nodes[i];
            const reach = between(r, 1.3, 2.0) * s * (1.25 - 0.1 * @as(f32, @floatFromInt(i)));
            var branch = grow(r, node.p, heading(spin, between(r, 0.15, 0.45)), reach, 3, node.r * 0.55, 0.035 * s, 0.25, 0, 0.16);
            crownLimb(&branch, style);
            tube(b, &branch, 4, bark, false);
            const first = b.list.items.len;
            foliage(b, r, branch.tip(), branch.direction(branch.len - 1), between(r, 0.55, 0.75) * s, leaves);
            if (b.detail == null) b.detail = b.close(first);
            if (r.float(f32) < 0.45) {
                const mid = branch.nodes[1];
                var twig = grow(r, mid.p, heading(spin + between(r, 0.6, 1.1) * (if (r.boolean()) @as(f32, 1) else -1), 0.45), reach * 0.55, 2, mid.r * 0.6, 0.025 * s, 0.25, 0, 0.2);
                crownLimb(&twig, style);
                tube(b, &twig, 3, bark, false);
                foliage(b, r, twig.tip(), twig.direction(twig.len - 1), between(r, 0.4, 0.55) * s, leaves);
            }
        }
    }
}

fn snag(b: *Builder, t: arena.Tree, trunk: Limb, r: Random) void {
    const s = t.scale;
    const segments = trunk.len - 1;
    const style = b.recipes.snag;
    const wood = Part.wood.color();
    const roots = 3 + r.uintLessThan(usize, 3);
    var spin = r.float(f32) * tau;
    for (0..roots) |_| {
        spin += tau / @as(f32, @floatFromInt(roots)) + between(r, -0.4, 0.4);
        const from = v(t.x + @cos(spin) * t.radius() * 0.6, arena.floor_y + 0.3 * s, t.z + @sin(spin) * t.radius() * 0.6);
        var root = Limb{};
        root.add(from, t.radius() * 0.45);
        const reach = between(r, 0.5, 0.95) * s;
        var bend = spin;
        for (1..4) |k| {
            bend += between(r, -0.6, 0.6);
            const along = reach * @as(f32, @floatFromInt(k)) / 3;
            const lift = if (k == 3) 0.015 else between(r, 0.03, 0.12) * s * @as(f32, @floatFromInt(3 - k));
            root.add(v(from.x + @cos(bend) * along, arena.floor_y + lift, from.z + @sin(bend) * along), t.radius() * std.math.lerp(0.45, 0.04, @as(f32, @floatFromInt(k)) / 3));
        }
        for (root.nodes[0..root.len]) |*node| switch (style.roots) {
            .natural => {},
            .buttressed => {
                node.r *= 1.8;
                node.p.y += node.r * 1.3;
            },
            .shallow => {
                node.r *= 0.72;
                node.p.y = std.math.lerp(arena.floor_y, node.p.y, 0.55);
            },
        };
        tube(b, &root, 4, shade(wood, 0.9), true);
    }
    const crown = trunk.nodes[segments];
    // The bundled split crown's draws always run, so another crown cannot move the limbs below it.
    if (style.crown == .split) prongs(true, b, r, .split, crown.p, crown.r, s, &spin) else {
        const crown_spin = spin;
        prongs(false, b, r, .split, crown.p, crown.r, s, &spin);
        var prng = Random.DefaultPrng.init(b.shoot_seed +% trunk_mesh.seed_mix);
        var own_spin = crown_spin;
        prongs(true, b, prng.random(), style.crown, crown.p, crown.r, s, &own_spin);
    }
    for (1..segments) |i| {
        const forks = 1 + r.uintLessThan(usize, 2);
        for (0..forks) |_| {
            spin += golden_angle + between(r, -0.4, 0.4);
            const node = trunk.nodes[i];
            const reach = between(r, 0.9, 1.6) * s * (1.2 - 0.1 * @as(f32, @floatFromInt(i)));
            var branch = grow(r, node.p, heading(spin, between(r, 0.05, 0.45)), reach, 5, node.r * 0.5, 0.012, 0.25, 0.45, 0.17);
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
    }
}

fn prongs(comptime build_mesh: bool, b: *Builder, r: Random, crown: @FieldType(gen.Snag, "crown"), at: V, radius: f32, s: f32, spin: *f32) void {
    const count: usize = switch (crown) {
        .split => 2 + r.uintLessThan(usize, 2),
        .splintered => 6,
        .single_spike => 1,
    };
    for (0..count) |_| {
        spin.* += tau / @as(f32, @floatFromInt(count)) + between(r, -0.5, 0.5);
        const prong = grow(r, at, heading(spin.*, between(r, 0.95, 1.3)), between(r, 0.6, 1.1) * s, 4, radius * 0.8, 0.012, 0.3, 0.35, 0.02);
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
        const o = pl.turn.apply(local.x * pl.scale, local.z * pl.scale);
        return pl.tilt(v(pl.x + o.x, arena.floor_y + local.y * pl.scale, pl.z + o.y));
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

// The live mesh is upright at the origin at scale 1, drawn under `matrixOf`.
pub fn localVertices(p: world_file.Placement, recipes: gen.Recipes, fitting: wardrobe.Fitting) ![]Vertex {
    const gpa = std.heap.page_allocator;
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
    if (p.kind.ruin()) try b.ruin(local) else switch (p.kind) {
        .tree, .snag => b.tree(arena.treeOf(local)),
        .grass => placeTuft(&b, local),
        else => {},
    }
    return b.toOwned();
}

// The affine map `Placing.apply` makes, as a matrix over vertices whose y already includes the floor.
pub fn matrixOf(p: world_file.Placement) rl.Matrix {
    const placing = Placing.of(p);
    const o = placing.apply(v(0, 0, 0));
    const ex = vec.vector3Subtract(placing.apply(v(1, 0, 0)), o);
    const ey = vec.vector3Subtract(placing.apply(v(0, 1, 0)), o);
    const ez = vec.vector3Subtract(placing.apply(v(0, 0, 1)), o);
    const t = vec.vector3Subtract(o, vec.vector3Scale(ey, arena.floor_y));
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
    var mesh = try Mesh.generate(&w, recipes, &.{});
    defer mesh.deinit();
    try std.testing.expect(!try mesh.apply(recipes));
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
        try std.testing.expect(arena.distXZ(item.center, v(t.x, 0, t.z)) < item.radius);
        var top: f32 = 0;
        for (mesh.trees.vertices[item.first..][0..item.count]) |vertex| top = @max(top, vertex.p.y);
        try std.testing.expect(top > (if (t.snag) @as(f32, 2.6) else 2.5) * t.scale);
    }
    try std.testing.expectEqual(w.count(.grass), mesh.grass.items.len);
    for (mesh.grass.items[mesh.grass.items.len - tufts.len ..], tufts) |item, p| {
        try std.testing.expect(item.count % 3 == 0);
        for (mesh.grass.vertices[item.first..][0..item.count]) |vertex| {
            try std.testing.expect(vertex.p.y < 0.7 * p.scale + arena.floor_y + 0.01);
            try std.testing.expect(arena.distXZ(vertex.p, v(p.x, 0, p.z)) < 0.6 * p.scale);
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

        const expected = try localVertices(plain, resolved, .{});
        defer std.heap.page_allocator.free(expected);
        const got = try localVertices(styled, shared, .{});
        defer std.heap.page_allocator.free(got);
        try std.testing.expect(sameVertices(expected, got));
        const unstyled = try localVertices(plain, shared, .{});
        defer std.heap.page_allocator.free(unstyled);
        try std.testing.expect(!sameVertices(expected, unstyled));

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

test "plants that reach other ground levels take their whole fog from their foot, and flat ground anchors none" {
    var cliffs = try world_file.loadBundled(world_file.cliffs_fixture);
    defer cliffs.deinit();
    var mesh = try Mesh.generate(&cliffs, .{}, &.{});
    defer mesh.deinit();
    const ground = try groundOf(&cliffs);
    defer std.heap.page_allocator.destroy(ground);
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

test "a baked object's vertices equal its live mesh under its matrix" {
    const cases = [_]world_file.Placement{
        .{ .kind = .grass, .x = 3, .z = -2, .yaw = 75, .scale = 1.1, .lean = 9, .lean_dir = 40, .lift = 0.02, .seed = 120 },
        .{ .kind = .arch, .x = -4, .z = 5, .yaw = 37, .lean = 1.5, .lean_dir = 200, .seed = 4, .shape = .{ .w = 1.7, .d = 0.46, .top = 3.1, .missing = 3 } },
        .{ .kind = .wall, .x = 1, .z = 1, .yaw = 270, .shape = .{ .w = 1.6, .d = 0.44, .top = 2 } },
        .{ .kind = .tree, .x = 6, .z = 2, .seed = 99 },
        .{ .kind = .tree, .x = -6, .z = 2, .lift = -0.3, .seed = 98 },
        .{ .kind = .pier, .x = 2, .z = -6, .scale = 2, .shape = .{ .w = 0.5, .d = 0.5, .top = 2.4 } },
    };
    for (cases) |p| {
        var w = World{};
        defer w.deinit();
        _ = try w.add(p);
        var mesh = try Mesh.generate(&w, .{}, &.{});
        defer mesh.deinit();
        const batch = switch (p.kind) {
            .grass => &mesh.grass,
            .tree, .snag => &mesh.trees,
            else => &mesh.ruins,
        };
        const local = try localVertices(p, .{}, .{});
        defer std.heap.page_allocator.free(local);
        try std.testing.expectEqual(local.len, batch.vertices.len);
        const m = matrixOf(p);
        var worst: f32 = 0;
        for (local, batch.vertices) |a, b| worst = @max(worst, vec.vector3Distance(vec.vector3Transform(a.p, m), b.p));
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
    try std.testing.expect(alpha != std.math.maxInt(u8));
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
        defer placed.list.deinit(std.heap.page_allocator);
        var preview = Builder{ .recipes = placed.recipes };
        defer preview.list.deinit(std.heap.page_allocator);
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
