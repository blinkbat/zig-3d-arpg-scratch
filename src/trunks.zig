const std = @import("std");
const rl = @import("raylib");
const gen = @import("generation.zig");
const masonry = @import("masonry.zig");
const V = rl.Vector3;
const v = V.init;
const vec = rl.math;
const Random = std.Random;
const tau: f32 = std.math.tau;
const toByte = @import("arena.zig").toByte;
const between = @import("arena.zig").between;

// A tilt of `angle` radians toward the compass bearing `toward`, about a foot on the floor.
pub const bush_scale: f32 = 0.42;

pub const Lean = struct {
    angle: f32 = 0,
    toward: f32 = 0,

    pub fn degrees(angle: f32, toward: f32) Lean {
        return .{ .angle = std.math.degreesToRadians(angle), .toward = std.math.degreesToRadians(@rem(toward, 360)) };
    }

    // `d` is relative to the foot.
    pub fn apply(l: Lean, d: V) V {
        if (l.angle == 0) return d;
        const ux = @sin(l.toward);
        const uz = @cos(l.toward);
        const along = d.x * ux + d.z * uz;
        const cl = @cos(l.angle);
        const sl = @sin(l.angle);
        const shift = along * cl + d.y * sl - along;
        return v(d.x + shift * ux, -along * sl + d.y * cl, d.z + shift * uz);
    }

    pub fn about(l: Lean, foot_x: f32, foot_z: f32, p: V) V {
        const d = l.apply(v(p.x - foot_x, p.y - masonry.floor_y, p.z - foot_z));
        return v(foot_x + d.x, masonry.floor_y + d.y, foot_z + d.z);
    }

    pub fn afterTurn(l: Lean, turn: masonry.Turn, d: V) V {
        const xz = turn.apply(d.x, d.z);
        return l.apply(v(xz.x, d.y, xz.y));
    }
};

pub const Tree = struct {
    x: f32,
    z: f32,
    scale: f32,
    seed: u64,
    snag: bool,
    bush: bool = false,
    turn: masonry.Turn = .{},
    lean: Lean = .{},
    // Raises the grown tree; `grow` stays on the floor and callers shift by it.
    lift: f32 = 0,
    style: ?gen.Style = null,

    pub fn radius(t: Tree) f32 {
        return (if (t.snag) @as(f32, 0.275) else 0.205) * t.scale;
    }

    pub fn footRadius(t: Tree) f32 {
        return t.radius() * (if (t.snag) @as(f32, 1.45) else 1.3);
    }

    pub fn upright(t: Tree) bool {
        return std.meta.eql(t.turn, masonry.Turn{}) and t.lean.angle == 0;
    }

    pub fn pose(t: Tree, p: V) V {
        const foot = v(t.x, masonry.floor_y, t.z);
        return vec.vector3Add(foot, t.lean.afterTurn(t.turn, vec.vector3Subtract(p, foot)));
    }
};

pub const corner: f32 = std.math.sqrt2 - 1;
pub const apothem_ratio: f32 = @cos(@as(f32, std.math.pi) / rim.len);
pub const rim = [_]V{ v(1, 0, corner), v(corner, 0, 1), v(-corner, 0, 1), v(-1, 0, corner), v(-1, 0, -corner), v(-corner, 0, -1), v(corner, 0, -1), v(1, 0, -corner) };
pub const diagonal: f32 = 1.0 / std.math.sqrt2;

// One outward normal per pair of opposite rim faces.
pub const normals = blk: {
    var out: [rim.len / 2]V = undefined;
    for (&out, rim[0..out.len], rim[1 .. out.len + 1]) |*n, a, b| {
        const length = @sqrt((b.x - a.x) * (b.x - a.x) + (b.z - a.z) * (b.z - a.z));
        n.* = v((b.z - a.z) / length, 0, (a.x - b.x) / length);
    }
    break :blk out;
};

// How far out (dx, dz) lies in units of the octagon's apothem.
pub fn gauge(dx: f32, dz: f32) f32 {
    var most: f32 = 0;
    for (normals) |n| most = @max(most, @abs(dx * n.x + dz * n.z));
    return most;
}

// The unit octagon's support along (dx, dz).
pub fn support(dx: f32, dz: f32) f32 {
    var most: f32 = 0;
    for (rim[0 .. rim.len / 2]) |p| most = @max(most, @abs(dx * p.x + dz * p.z));
    return most;
}

pub const max_nodes = 8;
const Node = struct { p: V, r: f32 };
pub const Limb = struct {
    nodes: [max_nodes]Node = undefined,
    len: usize = 0,

    pub fn add(l: *Limb, p: V, r: f32) void {
        l.nodes[l.len] = .{ .p = p, .r = r };
        l.len += 1;
    }
    pub fn tip(l: *const Limb) V {
        return l.nodes[l.len - 1].p;
    }
    pub fn direction(l: *const Limb, i: usize) V {
        const a = l.nodes[if (i == 0) 0 else i - 1].p;
        const b = l.nodes[@min(i + 1, l.len - 1)].p;
        return vec.vector3Normalize(vec.vector3Subtract(b, a));
    }
};

// The golden-ratio increment that decorrelates derived seeds.
pub const seed_mix: u64 = 0x9e3779b97f4a7c15;

pub fn heading(azimuth: f32, elevation: f32) V {
    return v(@cos(elevation) * @cos(azimuth), @sin(elevation), @cos(elevation) * @sin(azimuth));
}

pub const Growth = struct {
    trunk: Limb,
    prng: Random.DefaultPrng,
    sample: [2]u8,
    leaf_sample: [2]u8,
    seed: u64,
    bearing: f32,
};

pub fn grow(t: Tree, shared: gen.Recipes) Growth {
    const recipes = shared.with(t.style);
    const variation = if (t.snag) recipes.snag.seed_variation else recipes.tree.seed_variation;
    const seed = t.seed ^ (@as(u64, variation) *% seed_mix);
    var prng = Random.DefaultPrng.init(seed);
    const r = prng.random();
    const sample = [2]u8{ toByte(r.float(f32)), @truncate(seed >> 8) };
    const leaves: [2]u8 = if (t.snag) @import("wardrobe.zig").neutral_sample else .{ toByte(r.float(f32)), r.int(u8) };
    var bearing: f32 = 0;
    var limb = if (t.snag) snag(t, r, recipes.snag) else leafy(t, r, recipes.tree, &bearing);
    pin(t, &limb);
    if (!t.upright()) {
        for (limb.nodes[0..limb.len]) |*node| node.p = t.pose(node.p);
        pin(t, &limb);
    }
    return .{ .trunk = limb, .prng = prng, .seed = seed, .sample = sample, .leaf_sample = leaves, .bearing = bearing };
}

// The basal flare contains the entire bole at walking height. Bending and leaning resume above it.
// Its horizontal octagon is consequently the exact standing-body projection for every recipe.
fn pin(t: Tree, limb: *Limb) void {
    limb.nodes[0].p = v(t.x, masonry.floor_y, t.z);
    limb.nodes[0].r = t.footRadius();
    for (limb.nodes[1..limb.len], limb.nodes[0 .. limb.len - 1]) |*node, prior| {
        if (prior.p.y >= masonry.body_height) break;
        const dx = node.p.x - t.x;
        const dz = node.p.z - t.z;
        const reach = gauge(dx, dz);
        const factor = @min(1, (t.footRadius() - node.r) / @max(0.00001, reach));
        node.p.x = t.x + dx * factor;
        node.p.z = t.z + dz * factor;
    }
}

test "large lean bearings give the same pose as their compass bearing" {
    const bearing: f32 = -3_600_000_256;
    try std.testing.expectEqual(Lean.degrees(4, @rem(bearing, 360)).apply(v(0, 2, 0)), Lean.degrees(4, bearing).apply(v(0, 2, 0)));
}

test "trunk height changes the tip and bough height changes the lower attachment independently" {
    const t = Tree{ .x = 0, .z = 0, .scale = 1, .seed = 71, .snag = false };
    const low = grow(t, .{ .tree = .{ .bough_height = .low } }).trunk;
    const high = grow(t, .{ .tree = .{ .bough_height = .high } }).trunk;
    const tall = grow(t, .{ .tree = .{ .trunk_height = .tall } }).trunk;
    try std.testing.expectApproxEqAbs(low.tip().y, high.tip().y, 0.0001);
    try std.testing.expect(high.nodes[2].p.y > low.nodes[2].p.y + 0.3);
    try std.testing.expect(tall.tip().y > low.tip().y + 0.8);
    var bush = t;
    bush.bush = true;
    bush.scale = bush_scale;
    try std.testing.expect(grow(bush, .{}).trunk.tip().y < low.tip().y * 0.35);
}

test "a tree leaning 4 degrees keeps its trunk foot at its site and tips its crown toward the lean" {
    const upright = Tree{ .x = 3, .z = -2, .scale = 1, .seed = 77, .snag = false };
    var leaning = upright;
    leaning.lean = .degrees(4, 90);
    const before = grow(upright, .{}).trunk;
    const after = grow(leaning, .{}).trunk;
    try std.testing.expectEqual(v(3, masonry.floor_y, -2), after.nodes[0].p);
    for (after.nodes[1..after.len], after.nodes[0 .. after.len - 1]) |node, prior| {
        if (prior.p.y >= masonry.body_height) break;
        const reach = gauge(node.p.x - leaning.x, node.p.z - leaning.z);
        try std.testing.expect(reach <= leaning.footRadius() - node.r + 0.0001);
    }
    const tip_height = before.tip().y - masonry.floor_y;
    const shift = after.tip().x - before.tip().x;
    try std.testing.expectApproxEqAbs(tip_height * @sin(leaning.lean.angle), shift, 0.05);
}

const Stem = struct {
    segments: usize,
    rise: f32,
    swing: f32,
    tilt_low: f32,
    tilt_high: f32,
    tilt_drift: f32,
    tilt_min: f32,
    tilt_max: f32,
    taper_start: f32,
    taper_end: f32,

    // Returns the final azimuth after the bole has wandered up from the flare.
    fn climb(stem: Stem, trunk: *Limb, t: Tree, r: Random, base: V, length: f32, azimuth_start: f32, tilt_start: f32) f32 {
        var azimuth = azimuth_start;
        var tilt = tilt_start;
        trunk.add(base, t.footRadius());
        var p = vec.vector3Add(base, v(0, stem.rise * t.scale, 0));
        trunk.add(p, t.radius());
        const segments: f32 = @floatFromInt(stem.segments);
        for (2..stem.segments + 1) |i| {
            azimuth += between(r, -stem.swing, stem.swing);
            tilt = std.math.clamp(tilt + between(r, stem.tilt_low, stem.tilt_high) + stem.tilt_drift, stem.tilt_min, stem.tilt_max);
            p = vec.vector3Add(p, vec.vector3Scale(heading(azimuth, std.math.pi / 2.0 - tilt), length / segments));
            const k = @as(f32, @floatFromInt(i)) / segments;
            trunk.add(p, t.radius() * std.math.lerp(stem.taper_start, stem.taper_end, k));
        }
        return azimuth;
    }
};

fn plumb(node: *Node, base: V) void {
    node.p.x = base.x;
    node.p.z = base.z;
}

fn stemBase(t: Tree) V {
    return v(t.x, masonry.floor_y - 0.06, t.z);
}

const leafy_stem = Stem{ .segments = 6, .rise = 0.22, .swing = 0.5, .tilt_low = -0.18, .tilt_high = 0.12, .tilt_drift = -0.05, .tilt_min = -0.15, .tilt_max = 0.4, .taper_start = 1.0, .taper_end = 0.32 };
const snag_stem = Stem{ .segments = 5, .rise = 0.3, .swing = 0.9, .tilt_low = -0.25, .tilt_high = 0.2, .tilt_drift = 0, .tilt_min = 0, .tilt_max = 0.42, .taper_start = 0.95, .taper_end = 0.4 };

fn leafy(t: Tree, r: Random, style: gen.Tree, bearing: *f32) Limb {
    const lean = r.float(f32) * tau;
    bearing.* = lean;
    const base = stemBase(t);
    var trunk = Limb{};
    const height: f32 = switch (style.trunk_height) { .short => 0.68, .medium => 1, .tall => 1.4 };
    const length = between(r, 3.0, 3.8) * t.scale * height * (if (t.bush) @as(f32, 0.58) else 1);
    const tilt = between(r, 0.1, 0.3);
    _ = leafy_stem.climb(&trunk, t, r, base, length, lean, tilt);
    const flare = trunk.nodes[1].p.y;
    const span = trunk.tip().y - flare;
    const shift: f32 = switch (style.bough_height) { .low => -0.75, .middle => 0, .high => 0.75 };
    for (trunk.nodes[0..trunk.len]) |*node| {
        const fraction = std.math.clamp((node.p.y - flare) / span, 0, 1);
        node.p.y += shift * span * fraction * (1 - fraction);
        const y = node.p.y - base.y;
        switch (style.trunk) {
            .bent => {},
            .straight => plumb(node, base),
            .windswept => {
                node.p.x += @cos(lean) * y * y * 0.12;
                node.p.z += @sin(lean) * y * y * 0.12;
            },
        }
    }
    return trunk;
}

fn snag(t: Tree, r: Random, style: gen.Snag) Limb {
    const base = stemBase(t);
    var trunk = Limb{};
    const length = between(r, 3.2, 4.2) * t.scale;
    const start = r.float(f32) * tau;
    const tilt = between(r, 0.12, 0.3);
    const azimuth = snag_stem.climb(&trunk, t, r, base, length, start, tilt);
    for (trunk.nodes[0..trunk.len]) |*node| switch (style.trunk) {
        .twisted => {},
        .straight => plumb(node, base),
        .leaning => {
            node.p.x += @cos(azimuth) * (node.p.y - base.y) * 0.38;
            node.p.z += @sin(azimuth) * (node.p.y - base.y) * 0.38;
        },
    };
    return trunk;
}
