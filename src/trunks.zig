const std = @import("std");
const rl = @import("raylib");
const gen = @import("generation.zig");
const masonry = @import("masonry.zig");
const V = rl.Vector3;
const v = V.init;
const vec = rl.math;
const Random = std.Random;
const tau: f32 = std.math.tau;

pub const Tree = struct {
    x: f32,
    z: f32,
    radius: f32,
    scale: f32,
    seed: u64,
    snag: bool,

    pub fn footRadius(t: Tree) f32 {
        return t.radius * (if (t.snag) @as(f32, 1.45) else 1.3);
    }
};

pub const corner: f32 = std.math.sqrt2 - 1;
pub const apothem_ratio: f32 = @cos(@as(f32, std.math.pi) / rim.len);
pub const rim = [_]V{ v(1, 0, corner), v(corner, 0, 1), v(-corner, 0, 1), v(-1, 0, corner), v(-1, 0, -corner), v(-corner, 0, -1), v(corner, 0, -1), v(1, 0, -corner) };
pub const normals = [_]V{ v(1, 0, 0), v(0, 0, 1), v(1.0 / std.math.sqrt2, 0, 1.0 / std.math.sqrt2), v(-1.0 / std.math.sqrt2, 0, 1.0 / std.math.sqrt2) };

const max_nodes = 8;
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

fn between(r: Random, lo: f32, hi: f32) f32 {
    return lo + r.float(f32) * (hi - lo);
}

fn heading(azimuth: f32, elevation: f32) V {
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

pub fn grow(t: Tree, recipes: gen.Recipes) Growth {
    const variation = if (t.snag) recipes.snag.seed_variation else recipes.tree.seed_variation;
    const seed = t.seed ^ (@as(u64, variation) *% 0x9e3779b97f4a7c15);
    var prng = Random.DefaultPrng.init(seed);
    const r = prng.random();
    const sample = [2]u8{ @intFromFloat(@round(255 * r.float(f32))), @truncate(seed >> 8) };
    const leaves: [2]u8 = if (t.snag) .{ 128, 128 } else .{ @intFromFloat(@round(255 * r.float(f32))), r.int(u8) };
    var bearing: f32 = 0;
    var limb = if (t.snag) snag(t, r, recipes.snag) else leafy(t, r, recipes.tree, &bearing);
    // The basal flare contains the entire bole at walking height. Bending resumes above it.
    // Its horizontal octagon is consequently the exact standing-body projection for every recipe.
    limb.nodes[0].p = v(t.x, masonry.floor_y, t.z);
    limb.nodes[0].r = t.footRadius();
    for (limb.nodes[1..limb.len], limb.nodes[0 .. limb.len - 1]) |*node, prior| {
        if (prior.p.y >= masonry.body_height) break;
        const dx = node.p.x - t.x;
        const dz = node.p.z - t.z;
        const reach = @max(@abs(dx), @abs(dz), (@abs(dx) + @abs(dz)) / std.math.sqrt2);
        const factor = @min(1, (t.footRadius() - node.r) / @max(0.00001, reach));
        node.p.x = t.x + dx * factor;
        node.p.z = t.z + dz * factor;
    }
    return .{ .trunk = limb, .prng = prng, .seed = seed, .sample = sample, .leaf_sample = leaves, .bearing = bearing };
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
        trunk.add(p, t.radius);
        const segments: f32 = @floatFromInt(stem.segments);
        for (2..stem.segments + 1) |i| {
            azimuth += between(r, -stem.swing, stem.swing);
            tilt = std.math.clamp(tilt + between(r, stem.tilt_low, stem.tilt_high) + stem.tilt_drift, stem.tilt_min, stem.tilt_max);
            p = vec.vector3Add(p, vec.vector3Scale(heading(azimuth, std.math.pi / 2.0 - tilt), length / segments));
            const k = @as(f32, @floatFromInt(i)) / segments;
            trunk.add(p, t.radius * std.math.lerp(stem.taper_start, stem.taper_end, k));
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
    const length = between(r, 3.0, 3.8) * t.scale;
    const tilt = between(r, 0.1, 0.3);
    _ = leafy_stem.climb(&trunk, t, r, base, length, lean, tilt);
    for (trunk.nodes[0..trunk.len]) |*node| {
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
