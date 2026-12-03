const std = @import("std");
const arena = @import("arena.zig");
const sim = @import("game.zig");
const terrain = @import("terrain.zig");
const world = @import("world.zig");
const wood = @import("trunks.zig");
const Bits = @import("arena_bits.zig");
const V = @import("raylib").Vector3;
const v = V.init;
const gpa = std.heap.page_allocator;
const Layout = arena.Layout;
const Interval = arena.Interval;
const Tree = wood.Tree;
const distXZ = arena.distXZ;
const distSquaredXZ = arena.distSquaredXZ;
const closestPointXZ = arena.closestPointXZ;
const actor_radius = arena.actor_radius;
const touch_eps = arena.touch_eps;
const rimEdge = arena.rimEdge;
const segmentNear = arena.segmentNear;

// The cells a failed route showed have no way to any goal in `region`.
const Stranded = struct { region: u16 = terrain.Regions.none, cells: std.StaticBitSet(terrain.count) = .initEmpty() };

pub const Navigation = struct {
    paths: [2]terrain.Paths = .{ .{}, .{} },
    paths_goal: [2]?usize = .{ null, null },
    regions: [2]terrain.Regions = .{ .{}, .{} },
    regions_ready: [2]bool = .{ false, false },
    stranded: [2]Stranded = .{ .{}, .{} },
    routes: Routes = .{},

    pub fn replaceRoutes(self: *Navigation, routes: Routes) void {
        self.routes.deinit();
        self.routes = routes;
        self.paths_goal = .{ null, null };
        self.regions_ready = .{ false, false };
        self.stranded = .{ .{}, .{} };
    }

    fn skirtTrunks(layout: *const Layout, from: V, target: V) V {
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

    pub fn pursuitTarget(self: *Navigation, layout: *const Layout, ground: *const terrain.Ground, from: V, to: V, ladders: bool) V {
        return skirtTrunks(layout, from, self.routeAroundBlocks(layout, from, self.terrainWaypoint(ground, from, to, ladders) orelse return from));
    }

    fn terrainWaypoint(self: *Navigation, ground: *const terrain.Ground, from: V, to: V, ladders: bool) ?V {
        if (ground.direct(.{ from.x, from.y, from.z }, .{ to.x, to.z })) return to;
        const goal = terrain.cellAt(to.x, to.z) orelse return to;
        const start = terrain.cellAt(from.x, from.z) orelse return to;
        const slot = @intFromBool(ladders);
        if (!self.regions_ready[slot]) {
            self.regions[slot].build(ground, ladders);
            self.regions_ready[slot] = true;
        }
        const region = self.regions[slot].of[goal];
        if (region != terrain.Regions.none and self.stranded[slot].region == region and self.stranded[slot].cells.isSet(start)) return null;
        const route = &self.paths[slot];
        if (self.paths_goal[slot] == null or self.paths_goal[slot].? != goal) {
            route.start(ground, goal, ladders);
            self.paths_goal[slot] = goal;
        }
        route.reach(start);
        if (std.math.isInf(route.dist[start])) {
            if (region != terrain.Regions.none) self.stranded[slot] = .{ .region = region, .cells = route.stranded() };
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

    fn routeAroundBlocks(self: *Navigation, layout: *const Layout, from: V, to: V) V {
        if (clearWalkIn(layout, from, to)) return to;
        const to_goal = self.routes.toGoal(layout, to);
        var best = std.math.inf(f32);
        var target = to;
        for (self.routes.points, to_goal) |p, rest| {
            const approach = distXZ(from, p);
            const length = approach + rest;
            if (approach < touch_eps or length >= best or !clearWalkIn(layout, from, p)) continue;
            best = length;
            target = p;
        }
        return target;
    }

};

pub fn crossesCircle(a: V, b: V, x: f32, z: f32, radius: f32) bool {
    const center = v(x, 0, z);
    return distSquaredXZ(closestPointXZ(a, b, center, 0, 1), center) < radius * radius;
}

pub fn clearWalkIn(c: *const Layout, a: V, b: V) bool {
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

pub const Routes = struct {
    points: []V = &.{},
    edges: []u64 = &.{},
    distances: []f32 = &.{},
    settled: []bool = &.{},
    goals: [sim.foe_slots]?Goal = @splat(null),
    queries: u64 = 0,

    const Goal = struct { x: f32, z: f32, used: u64 };

    pub fn build(c: *const Layout) !Routes {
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

    pub fn deinit(graph: *Routes) void {
        gpa.free(graph.points);
        gpa.free(graph.edges);
        gpa.free(graph.distances);
        gpa.free(graph.settled);
    }

    // Terrain detours reuse cell centres. Keep the exact endpoint for the hero and ladder approaches.
    pub fn toGoal(graph: *Routes, c: *const Layout, to: V) []const f32 {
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

test "waypoint routes preserve all-pairs costs and reuse alternating exact goals" {
    const scene = try arena.testArena();
    defer scene.destroy();
    var w = try world.loadBundled(world.fixture_map);
    defer w.deinit();
    try scene.loadEditor(&w);
    try std.testing.expectEqual(@as(usize, 0), scene.navigation.routes.points.len);
    try scene.load(&w);
    const n = scene.navigation.routes.points.len;
    try std.testing.expect(n > 1);
    const pairs = try std.testing.allocator.alloc(f32, n * n);
    defer std.testing.allocator.free(pairs);
    for (scene.navigation.routes.points, 0..) |a, i| {
        for (scene.navigation.routes.points, pairs[i * n ..][0..n]) |b, *d| {
            d.* = if (clearWalkIn(&scene.loaded_layout, a, b)) distXZ(a, b) else std.math.inf(f32);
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
    const pillar = scene.gates()[0].pillars()[0];
    const face = pillar.z + pillar.d + actor_radius - touch_eps;
    const inside = v(pillar.x, 0, face - 0.001);
    const outside = v(pillar.x, 0, face + 0.001);
    try std.testing.expectEqual(terrain.cellAt(inside.x, inside.z), terrain.cellAt(outside.x, outside.z));
    const inner = scene.navigation.routes.toGoal(&scene.loaded_layout, inside);
    for (inner) |d| try std.testing.expect(std.math.isInf(d));
    const outer = scene.navigation.routes.toGoal(&scene.loaded_layout, outside);
    try std.testing.expect(std.mem.min(f32, outer) < std.math.inf(f32));
    for (outer, 0..) |actual, i| {
        var expected = std.math.inf(f32);
        for (scene.navigation.routes.points, pairs[i * n ..][0..n]) |p, cost| {
            if (clearWalkIn(&scene.loaded_layout, p, outside)) expected = @min(expected, cost + distXZ(p, outside));
        }
        if (std.math.isInf(expected)) try std.testing.expect(std.math.isInf(actual)) else
            try std.testing.expectApproxEqAbs(expected, actual, 0.0001);
    }
    try std.testing.expect(inner.ptr != outer.ptr);
    try std.testing.expect(inner.ptr == scene.navigation.routes.toGoal(&scene.loaded_layout, inside).ptr);
    try std.testing.expect(outer.ptr == scene.navigation.routes.toGoal(&scene.loaded_layout, outside).ptr);
    try std.testing.expect(scene.navigation.routes.goals[2] == null);
}
