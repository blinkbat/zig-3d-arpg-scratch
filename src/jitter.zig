const std = @import("std");
const world = @import("world.zig");
const arena = @import("arena.zig");
const masonry = @import("masonry.zig");
const sim = @import("game.zig");
const Kind = world.Kind;
const Placement = world.Placement;

pub const Range = struct {
    lo: f32,
    hi: f32,

    fn pick(r: Range, random: std.Random) f32 {
        return if (r.lo == r.hi) r.lo else arena.between(random, r.lo, r.hi);
    }
};

pub const Bounds = struct { yaw: Range, lean: Range, scale: Range };

// Tree and snag scales match the old generated ranges; the rest are starting values to tune by eye.
pub fn bounds(kind: Kind) Bounds {
    return switch (kind) {
        .tree => .{ .yaw = .{ .lo = 0, .hi = 360 }, .lean = .{ .lo = 0, .hi = 4 }, .scale = .{ .lo = 0.78, .hi = 1.28 } },
        .snag => .{ .yaw = .{ .lo = 0, .hi = 360 }, .lean = .{ .lo = 0, .hi = 8 }, .scale = .{ .lo = 0.85, .hi = 1.20 } },
        .grass => .{ .yaw = .{ .lo = 0, .hi = 360 }, .lean = .{ .lo = 0, .hi = 12 }, .scale = .{ .lo = 0.80, .hi = 1.25 } },
        .arch, .pier, .wall => .{ .yaw = .{ .lo = 0, .hi = 360 }, .lean = .{ .lo = 0, .hi = 2 }, .scale = .{ .lo = 1, .hi = 1 } },
        .brazier => .{ .yaw = .{ .lo = 0, .hi = 360 }, .lean = .{ .lo = 0, .hi = 3 }, .scale = .{ .lo = 0.95, .hi = 1.05 } },
        .gate => .{ .yaw = .{ .lo = 0, .hi = 0 }, .lean = .{ .lo = 0, .hi = 0 }, .scale = .{ .lo = 1, .hi = 1 } },
        .bird, .pib, .slime, .bloat, .golem => .{ .yaw = .{ .lo = 0, .hi = 360 }, .lean = .{ .lo = 0, .hi = 0 }, .scale = .{ .lo = 1, .hi = 1 } },
        .ramp, .ladder => .{ .yaw = .{ .lo = 0, .hi = 0 }, .lean = .{ .lo = 0, .hi = 0 }, .scale = .{ .lo = 1, .hi = 1 } },
    };
}

// Ruins are sized by their shape, so every stone stays one size across ruins.
pub fn defaultShape(kind: Kind) world.Shape {
    return switch (kind) {
        .arch => .{ .w = 1.7, .d = 0.46, .top = 3.1 },
        .pier => .{ .w = 0.75, .d = 0.7, .top = 2.4 },
        .wall => .{ .w = 1.6, .d = 0.44, .top = 2.0 },
        .ramp => .{ .w = 1.5, .d = 1 },
        else => .{},
    };
}

pub fn roll(kind: Kind, random: std.Random, x: f32, z: f32) Placement {
    const b = bounds(kind);
    return .{
        .kind = kind,
        .x = x,
        .z = z,
        .yaw = @round(b.yaw.pick(random)),
        .lean = b.lean.pick(random),
        .lean_dir = if (b.lean.hi > 0) @round(random.float(f32) * 360) else 0,
        .scale = b.scale.pick(random),
        .seed = if (kind.seeded()) newSeed(random) else 0,
        .shape = defaultShape(kind),
    };
}

pub fn newSeed(random: std.Random) u64 {
    return random.int(u32);
}

pub fn reroll(p: Placement, random: std.Random) Placement {
    const fresh = roll(p.kind, random, p.x, p.z);
    var next = p;
    if (!p.kind.landform()) next.yaw = fresh.yaw;
    next.lean = fresh.lean;
    next.lean_dir = fresh.lean_dir;
    next.scale = fresh.scale;
    next.seed = fresh.seed;
    return next;
}

pub const refusal: f32 = 0.9;

pub const Shape = union(enum) {
    circle: struct { x: f32, z: f32, r: f32 },
    box: masonry.Block,

    fn contains(s: Shape, x: f32, z: f32) bool {
        return switch (s) {
            .circle => |c| (x - c.x) * (x - c.x) + (z - c.z) * (z - c.z) <= c.r * c.r,
            .box => |b| b.contains(x, z),
        };
    }

    fn extent(s: Shape) Extent {
        const pad = 0.001;
        const x, const z, const ex, const ez = switch (s) {
            .circle => |c| .{ c.x, c.z, c.r, c.r },
            .box => |b| .{ b.x, b.z, b.extentX(), b.extentZ() },
        };
        return .{ .lo_x = x - ex - pad, .hi_x = x + ex + pad, .lo_z = z - ez - pad, .hi_z = z + ez + pad };
    }
};

pub const Footprint = struct {
    shapes: [@max(masonry.max_stones, arena.Gate.pillar_count)]Shape = undefined,
    len: usize = 0,

    fn add(f: *Footprint, s: Shape) void {
        f.shapes[f.len] = s;
        f.len += 1;
    }

    pub fn contains(f: *const Footprint, x: f32, z: f32) bool {
        for (f.shapes[0..f.len]) |s| if (s.contains(x, z)) return true;
        return false;
    }

    // Padded so rounding in a box's turn never drops a point `contains` would accept.
    fn extent(f: *const Footprint) Extent {
        var b = Extent{ .lo_x = std.math.inf(f32), .hi_x = -std.math.inf(f32), .lo_z = std.math.inf(f32), .hi_z = -std.math.inf(f32) };
        for (f.shapes[0..f.len]) |s| {
            const part = s.extent();
            b.lo_x = @min(b.lo_x, part.lo_x);
            b.hi_x = @max(b.hi_x, part.hi_x);
            b.lo_z = @min(b.lo_z, part.lo_z);
            b.hi_z = @max(b.hi_z, part.hi_z);
        }
        return b;
    }
};

const Extent = struct {
    lo_x: f32,
    hi_x: f32,
    lo_z: f32,
    hi_z: f32,

    fn overlaps(a: Extent, b: Extent) bool {
        return a.lo_x <= b.hi_x and b.lo_x <= a.hi_x and a.lo_z <= b.hi_z and b.lo_z <= a.hi_z;
    }
};

pub const tuft_radius: f32 = 0.15;

// The ground shapes collision uses; canopies never count.
pub fn footprint(p: Placement) Footprint {
    var f = Footprint{};
    switch (p.kind) {
        .tree, .snag => f.add(.{ .circle = .{ .x = p.x, .z = p.z, .r = arena.treeOf(p).footRadius() } }),
        .bird => f.add(.{ .circle = .{ .x = p.x, .z = p.z, .r = 0.32 * p.scale } }),
        .grass => f.add(.{ .circle = .{ .x = p.x, .z = p.z, .r = tuft_radius * p.scale } }),
        .brazier => {
            const bowl = arena.brazierOf(p);
            f.add(.{ .circle = .{ .x = bowl.contact.x, .z = bowl.contact.z, .r = bowl.radius } });
        },
        .pib, .slime, .bloat, .golem => f.add(.{ .circle = .{ .x = p.x, .z = p.z, .r = sim.tuning(world.sameTag(arena.FoeKind, p.kind).?).girth } }),
        .arch => {
            var boxes: std.BoundedArray(arena.Block, masonry.max_stones) = .{};
            arena.addFabric(&boxes, &masonry.Fabric.build(arena.siteOf(p))) catch unreachable;
            for (boxes.constSlice()) |box| f.add(.{ .box = box });
        },
        .pier, .wall => f.add(.{ .box = arena.siteOf(p).bounds() }),
        .gate => for (arena.gateOf(p).pillars()) |pillar| f.add(.{ .box = pillar }),
        // Landforms are ground, so anything may stand on them.
        .ramp, .ladder => {},
    }
    return f;
}

const samples = 20;

// The share of `next`'s footprint that `existing` already covers, sampled on a grid over each shape.
pub fn coverage(existing: Footprint, next: Footprint) f32 {
    var inside: f64 = 0;
    var total: f64 = 0;
    for (next.shapes[0..next.len], 0..) |s, n| {
        const weight = switch (s) {
            .circle => |c| c.r * c.r,
            .box => |b| b.w * b.d,
        };
        for (0..samples) |j| for (0..samples) |i| {
            const u = (@as(f32, @floatFromInt(i)) + 0.5) / samples * 2 - 1;
            const w = (@as(f32, @floatFromInt(j)) + 0.5) / samples * 2 - 1;
            const point: ?[2]f32 = switch (s) {
                .circle => |c| if (u * u + w * w <= 1) .{ c.x + u * c.r, c.z + w * c.r } else null,
                .box => |b| blk: {
                    const at = b.world(u * b.w, w * b.d);
                    break :blk .{ at.x, at.y };
                },
            };
            const at = point orelse continue;
            for (next.shapes[0..n]) |previous| {
                if (previous.contains(at[0], at[1])) break;
            } else {
                total += weight;
                if (existing.contains(at[0], at[1])) inside += weight;
            }
        };
    }
    return if (total == 0) 0 else @floatCast(inside / total);
}

pub const Refusal = enum { ok, overlap, full };

pub fn full(map: *const world.World, kind: Kind) bool {
    const cap = arena.PlacementCap.of(kind) orelse return false;
    var count: usize = 1;
    var bodies: usize = if (world.sameTag(arena.FoeKind, kind)) |foe| sim.slotsFor(foe) else 0;
    for (map.placements.items) |p| {
        if (arena.PlacementCap.of(p.kind) != cap) continue;
        count += 1;
        if (cap == .spawns) bodies += sim.slotsFor(world.sameTag(arena.FoeKind, p.kind).?);
    }
    return count > cap.limit() or bodies > sim.foe_slots;
}

// `ignore` lists ids that move with the candidate, such as the rest of a dragged selection.
pub fn check(map: *const world.World, candidate: Placement, ignore: []const u32) Refusal {
    if (candidate.id == world.unplaced_id and full(map, candidate.kind)) return .full;
    const mine = footprint(candidate);
    if (mine.len == 0) return .ok;
    const reach = mine.extent();
    for (map.placements.items) |p| {
        if (p.id == candidate.id) continue;
        if (p.kind == .arch) {
            const bounds_shape = Shape{ .box = arena.siteOf(p).bounds() };
            if (!reach.overlaps(bounds_shape.extent())) continue;
        }
        // Disjoint bounds cover nothing, so most placements skip the sampled coverage.
        const theirs = footprint(p);
        if (!reach.overlaps(theirs.extent())) continue;
        if (std.mem.indexOfScalar(u32, ignore, p.id) != null) continue;
        if (coverage(theirs, mine) >= refusal) return .overlap;
    }
    return .ok;
}

test "a ghost's jitter stays inside its kind's bounds and foes only turn" {
    var prng = std.Random.DefaultPrng.init(5);
    for (std.enums.values(Kind)) |kind| {
        const b = bounds(kind);
        for (0..200) |_| {
            const p = roll(kind, prng.random(), 1, 2);
            try std.testing.expect(p.yaw >= b.yaw.lo and p.yaw <= b.yaw.hi);
            try std.testing.expect(p.lean >= b.lean.lo and p.lean <= b.lean.hi);
            try std.testing.expect(p.scale >= b.scale.lo and p.scale <= b.scale.hi);
            try std.testing.expect(p.lean_dir >= 0 and p.lean_dir <= 360);
            if (kind.foe()) try std.testing.expect(p.lean == 0 and p.scale == 1 and p.seed == 0);
        }
    }
}

test "placement is refused only when one footprint covers 90 percent of the new one" {
    var map = world.World{};
    defer map.deinit();
    _ = try map.add(.{ .kind = .tree, .x = 0, .z = 0 });
    const r = arena.treeOf(.{ .kind = .tree, .x = 0, .z = 0 }).footRadius();
    try std.testing.expectEqual(Refusal.overlap, check(&map, .{ .kind = .tree, .x = 0.01, .z = 0 }, &.{}));
    try std.testing.expectEqual(Refusal.ok, check(&map, .{ .kind = .tree, .x = r * 0.4, .z = 0 }, &.{}));
    try std.testing.expectEqual(Refusal.overlap, check(&map, .{ .kind = .grass, .x = 0.05, .z = 0, .scale = 0.5 }, &.{}));
    try std.testing.expectEqual(Refusal.ok, check(&map, .{ .kind = .grass, .x = 1.5, .z = 0 }, &.{}));
    try std.testing.expectEqual(Refusal.ok, check(&map, .{ .kind = .tree, .x = 0, .z = 0 }, &.{map.placements.items[0].id}));
    var same = Footprint{};
    same.add(.{ .circle = .{ .x = 0, .z = 0, .r = 1 } });
    try std.testing.expectApproxEqAbs(@as(f32, 1), coverage(same, same), 0.001);
    var half = Footprint{};
    half.add(.{ .box = .{ .x = 0.5, .z = 0, .w = 0.5, .d = 1, .top = 1 } });
    var whole = Footprint{};
    whole.add(.{ .box = .{ .x = 0, .z = 0, .w = 1, .d = 1, .top = 1 } });
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), coverage(half, whole), 0.001);
}

test "a brazier past the cap is refused" {
    var map = world.World{};
    defer map.deinit();
    for (0..arena.max_braziers) |i| _ = try map.add(.{ .kind = .brazier, .x = @as(f32, @floatFromInt(i)) * 2, .z = 0 });
    try std.testing.expectEqual(Refusal.full, check(&map, .{ .kind = .brazier, .x = 0, .z = 9 }, &.{}));
}

test "a rotated arch admits grass in its doorway and refuses grass inside a post" {
    var map = world.World{};
    defer map.deinit();
    _ = try map.add(.{ .kind = .arch, .x = 3, .z = -1, .yaw = 90, .shape = defaultShape(.arch) });
    try std.testing.expectEqual(Refusal.ok, check(&map, .{ .kind = .grass, .x = 3, .z = -1 }, &.{}));
    try std.testing.expectEqual(Refusal.overlap, check(&map, .{ .kind = .grass, .x = 3, .z = 0.35 }, &.{}));
}

test "foes are refused once their splits would overflow the foe slots" {
    var map = world.World{};
    defer map.deinit();
    while (!full(&map, .slime)) _ = try map.add(.{ .kind = .slime, .x = 0, .z = 0 });
    var spawns: std.BoundedArray(arena.Spawn, arena.max_spawns) = .{};
    for (map.placements.items) |p| try spawns.append(arena.spawnOf(p));
    try std.testing.expect(sim.slotsNeeded(spawns.constSlice()) <= sim.foe_slots);
    try std.testing.expect(sim.slotsNeeded(spawns.constSlice()) + sim.slotsNeeded(&.{spawns.get(0)}) > sim.foe_slots);
}
