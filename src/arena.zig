const std = @import("std");
const V = @import("raylib").Vector3;
const v = V.init;

pub const masonry = @import("masonry.zig");
pub const floor_y = masonry.floor_y;
pub const sides = 12;
pub const phase: f32 = @as(f32, std.math.pi) / sides;
pub const top_radius: f32 = 28;
pub const base_radius: f32 = top_radius - 0.64;
pub const base_y: f32 = -1.26;
pub const apothem = top_radius * @cos(phase);
pub const gate_z: f32 = -7.6;
pub const pillar_x: f32 = 1.4;
pub const pillar_xs = [_]f32{ -pillar_x, pillar_x };
pub const pillar_width: f32 = 0.65;
pub const pillar_depth: f32 = 0.71;
pub const pillar_top: f32 = 2.41;
pub const lintel_center = v(0, 2.62, gate_z);
pub const lintel_size = v(3.55, 0.43, 0.78);
pub const braziers = [2]V{ v(-3.6, 0.66, -6.7), v(3.6, 0.66, -6.7) };
pub const brazier_radius: f32 = 0.45;
pub const brazier_base_radius: f32 = 0.24;
pub const brazier_sides = 5;
pub const brazier_lip_drop: f32 = 0.04;
pub const actor_radius: f32 = 0.36;
pub const walk_apothem = apothem - actor_radius;
const touch_eps: f32 = 0.00001;

pub const Block = masonry.Block;
pub const ruins = masonry.sites;

fn contains(a: Block, b: Block) bool {
    return @abs(a.x - b.x) + b.w <= a.w + touch_eps and @abs(a.z - b.z) + b.d <= a.d + touch_eps;
}

pub const blocks = blk: {
    @setEvalBranchQuota(400000);
    var result: [pillar_xs.len + ruins.len * masonry.max_stones]Block = undefined;
    var n: usize = 0;
    for (pillar_xs) |x| {
        result[n] = .{ .x = x, .z = gate_z, .w = pillar_width / 2, .d = pillar_depth / 2, .top = pillar_top };
        n += 1;
    }
    for (masonry.fabrics) |fabric| {
        const start = n;
        for (fabric.stones[0..fabric.count]) |stone| {
            var foot = stone.footprint(masonry.body_height) orelse continue;
            var i = start;
            while (i < n) {
                const other = result[i];
                if (contains(other, foot)) break;
                const join_x = other.z == foot.z and other.d == foot.d and @abs(other.x - foot.x) <= other.w + foot.w + touch_eps;
                const join_z = other.x == foot.x and other.w == foot.w and @abs(other.z - foot.z) <= other.d + foot.d + touch_eps;
                if (join_x or join_z) {
                    const x0 = @min(other.x - other.w, foot.x - foot.w);
                    const x1 = @max(other.x + other.w, foot.x + foot.w);
                    const z0 = @min(other.z - other.d, foot.z - foot.d);
                    const z1 = @max(other.z + other.d, foot.z + foot.d);
                    foot = .{ .x = (x0 + x1) / 2, .z = (z0 + z1) / 2, .w = (x1 - x0) / 2, .d = (z1 - z0) / 2, .top = @max(other.top, foot.top) };
                } else if (!contains(foot, other)) {
                    i += 1;
                    continue;
                }
                n -= 1;
                result[i] = result[n];
                i = start;
            } else {
                result[n] = foot;
                n += 1;
            }
        }
    }
    break :blk result[0..n].*;
};

const wood = @import("trunks.zig");
pub const Tree = wood.Tree;
pub const hero_start = V{ .x = 0, .y = 0, .z = 3.5 };
pub const FoeKind = enum { pib, slime, slime_half, slime_quarter, bloat };
pub const foe_spawns = [_]struct { kind: FoeKind, pos: V }{
    .{ .kind = .slime, .pos = v(-3.5, 0, -0.8) },
    .{ .kind = .slime, .pos = v(3.8, 0, -1.9) },
    .{ .kind = .slime, .pos = v(0, 0, -4.9) },
    .{ .kind = .pib, .pos = v(-11.5, 0, 2.0) },
    .{ .kind = .pib, .pos = v(9.0, 0, -9.5) },
    .{ .kind = .pib, .pos = v(3.0, 0, 13.0) },
    .{ .kind = .bloat, .pos = v(-5.2, 0, 9.0) },
};

pub fn firstSpawn(kind: FoeKind) ?usize {
    for (foe_spawns, 0..) |spawn, i| if (spawn.kind == kind) return i;
    return null;
}

fn treeSiteOpen(x: f32, z: f32, placed: []const Tree) bool {
    const r = @sqrt(x * x + z * z);
    if (r < 6.5 or r > apothem - 1.6) return false;
    if (@abs(x) < 2.6 and @abs(z - gate_z) < 3.2) return false;
    if (@abs(x - hero_start.x) < 2 and @abs(z - hero_start.z) < 2) return false;
    for (foe_spawns) |spawn| if (distSquaredXZ(v(x, 0, z), spawn.pos) < 4) return false;
    for (braziers) |b| if (distSquaredXZ(v(x, 0, z), b) < 2.2 * 2.2) return false;
    for (ruins) |box| if (@abs(x - box.x) < box.w + 1.3 and @abs(z - box.z) < box.d + 1.3) return false;
    for (placed) |t| {
        const spacing = 3.2 + 1.8 * t.scale;
        if (distSquaredXZ(v(x, 0, z), v(t.x, 0, t.z)) < spacing * spacing) return false;
    }
    return true;
}

const snag_sites = [_][3]f32{
    .{ -12.5, 8.0, 1.0 },   .{ 13.5, 9.5, 1.1 },    .{ -4.5, -15.5, 0.95 }, .{ 6.5, -16.0, 1.15 },
    .{ -19.0, -6.0, 1.05 }, .{ 20.5, -3.5, 0.9 },   .{ -8.0, 19.0, 1.2 },   .{ 10.0, 20.5, 0.85 },
    .{ -16.5, -16.5, 1.0 }, .{ 17.0, -15.0, 1.1 },  .{ 0.5, 22.5, 1.0 },    .{ -22.5, 9.0, 0.9 },
};

pub const snags = blk: {
    var placed: [snag_sites.len]Tree = undefined;
    var rng = std.Random.DefaultPrng.init(0x736e6167);
    for (snag_sites, &placed) |site, *t| {
        t.* = .{ .x = site[0], .z = site[1], .scale = site[2], .radius = (0.24 + rng.random().float(f32) * 0.07) * site[2], .seed = rng.random().int(u64), .snag = true };
    }
    break :blk placed;
};

const leafy = blk: {
    @setEvalBranchQuota(400_000);
    var placed: [96]Tree = undefined;
    var count: usize = 0;
    var rng = std.Random.DefaultPrng.init(0x67726f7665);
    const random = rng.random();
    for (0..900) |_| {
        if (count == placed.len) break;
        const angle = random.float(f32) * std.math.tau;
        const r = @sqrt(random.float(f32)) * apothem;
        const x = r * @cos(angle);
        const z = r * @sin(angle);
        if (!treeSiteOpen(x, z, &snags) or !treeSiteOpen(x, z, placed[0..count])) continue;
        const scale = 0.78 + random.float(f32) * 0.5;
        placed[count] = .{ .x = x, .z = z, .scale = scale, .radius = (0.17 + random.float(f32) * 0.07) * scale, .seed = random.int(u64), .snag = false };
        count += 1;
    }
    break :blk placed[0..count].*;
};

pub const trees = leafy ++ snags;

const solids_front = blk: {
    var front = gate_z + pillar_depth / 2;
    for (braziers) |b| front = @max(front, b.z + brazier_radius);
    for (blocks) |box| front = @max(front, box.z + box.d);
    break :blk front;
};

const Recipes = @import("generation.zig").Recipes;
var trunk_profiles: [trees.len]wood.Limb = undefined;
var trunk_recipes: ?Recipes = null;

pub fn applyTrunks(recipes: Recipes) void {
    if (trunk_recipes) |existing| if (recipes.matches(existing, .tree) and recipes.matches(existing, .snag)) return;
    for (trees, &trunk_profiles) |t, *profile| profile.* = wood.grow(t, recipes).trunk;
    trunk_recipes = recipes;
}

const normals = blk: {
    var result: [sides]V = undefined;
    for (&result, 0..) |*n, i| {
        const angle = @as(f32, @floatFromInt(i)) * (2 * phase);
        n.* = v(@cos(angle), 0, @sin(angle));
    }
    break :blk result;
};

pub fn floorClearance(p: V) f32 {
    var extent: f32 = 0;
    for (normals) |n| extent = @max(extent, p.x * n.x + p.z * n.z);
    return apothem - extent;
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
    const local = v(p.x - tree.x, 0, p.z - tree.z);
    var nearest = std.math.inf(f32);
    var contact = local;
    var inside = true;
    var outward = local;
    for (wood.rim, 0..) |a, i| {
        const b = wood.rim[(i + 1) % wood.rim.len];
        const start = v(a.x * r, 0, a.z * r);
        const end = v(b.x * r, 0, b.z * r);
        const candidate = closestPointXZ(start, end, local, 0, 1);
        const d2 = distSquaredXZ(candidate, local);
        const dx = end.z - start.z;
        const dz = start.x - end.x;
        if ((local.x - start.x) * dx + (local.z - start.z) * dz > 0) inside = false;
        if (d2 < nearest) {
            nearest = d2;
            contact = candidate;
            const len = @sqrt(dx * dx + dz * dz);
            outward = v(dx / len, 0, dz / len);
        }
    }
    if (!inside and nearest >= actor_radius * actor_radius) return p;
    if (!inside and nearest > 1e-12) {
        const d = @sqrt(nearest);
        outward = v((local.x - contact.x) / d, 0, (local.z - contact.z) / d);
    }
    return v(tree.x + contact.x + outward.x * actor_radius, p.y, tree.z + contact.z + outward.z * actor_radius);
}

fn avoidProps(point: V) V {
    var p = point;
    for (braziers) |b| avoidCircle(&p, b.x, b.z, actor_radius + brazier_radius);
    for (trees) |t| p = treeContact(p, t);
    for (blocks) |box| {
        const x = box.x;
        const cx = std.math.clamp(p.x, x - box.w, x + box.w);
        const cz = std.math.clamp(p.z, box.z - box.d, box.z + box.d);
        if (p.x == cx and p.z == cz) {
            const sx: f32 = if (cx >= x) 1 else -1;
            const sz: f32 = if (cz >= box.z) 1 else -1;
            if (box.w - @abs(cx - x) < box.d - @abs(cz - box.z)) {
                p.x = x + sx * (box.w + actor_radius);
            } else p.z = box.z + sz * (box.d + actor_radius);
        } else avoidCircle(&p, cx, cz, actor_radius);
    }
    return p;
}

pub fn move(from: V, next: V) V {
    const steps: usize = @max(1, @as(usize, @intFromFloat(@ceil(distXZ(from, next) / (actor_radius * 0.5)))));
    if (steps == 1) return moveStep(from, next);
    const scale = 1 / @as(f32, @floatFromInt(steps));
    const delta = v((next.x - from.x) * scale, (next.y - from.y) * scale, (next.z - from.z) * scale);
    var pos = from;
    for (0..steps) |_| pos = moveStep(pos, v(pos.x + delta.x, pos.y + delta.y, pos.z + delta.z));
    return pos;
}

fn moveStep(from: V, next: V) V {
    var p = avoidProps(next);
    if (p.x * p.x + p.z * p.z < walk_apothem * walk_apothem) return p;
    const clearance = floorClearance(p);
    if (clearance >= actor_radius) return p;
    for (normals) |n| {
        const overflow = p.x * n.x + p.z * n.z - walk_apothem;
        if (overflow <= 0) continue;
        p.x -= overflow * n.x;
        p.z -= overflow * n.z;
    }
    // Reject a step which the rim redirects into a solid.
    const checked = avoidProps(p);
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

    // Keeps the part of the segment whose coordinate runs from `a` to `b` between `lo` and `hi`.
    fn slab(t: *Interval, a: f32, b: f32, lo: f32, hi: f32) bool {
        return t.clip(lo - a, lo - b) and t.clip(a - hi, b - hi);
    }

    // Keeps the part within `ra`/`rb` of zero along a projection running from `pa` to `pb`.
    fn band(t: *Interval, pa: f32, pb: f32, ra: f32, rb: f32) bool {
        return t.clip(pa - ra, pb - rb) and t.clip(-pa - ra, -pb - rb);
    }

    fn rectangle(t: *Interval, a: V, b: V, x: f32, z: f32, w: f32, d: f32) bool {
        return t.slab(a.x, b.x, x - w, x + w) and t.slab(a.z, b.z, z - d, z + d);
    }
};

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

fn transmission(occlusion: f32) f32 {
    return ease(1 - occlusion, 0, 1);
}

pub const SightBlocks = std.StaticBitSet(blocks.len + trees.len);

fn overlapsAxis(midpoint: f32, half: f32, center: f32, extent: f32) bool {
    return @abs(midpoint - center) < extent + @abs(half);
}

pub fn sightBlocks(comptime axis: enum { x, z }, from: f32, to: f32) SightBlocks {
    const half = (to - from) * 0.5;
    const midpoint = from + half;
    var candidates = SightBlocks.initEmpty();
    for (blocks, 0..) |box, i| {
        const center = if (axis == .x) box.x else box.z;
        const extent = if (axis == .x) box.w else box.d;
        if (overlapsAxis(midpoint, half, center, extent + sight_source_radius)) candidates.set(i);
    }
    for (trees, 0..) |tree, i| {
        const center = if (axis == .x) tree.x else tree.z;
        if (overlapsAxis(midpoint, half, center, tree.footRadius() + sight_source_radius)) candidates.set(blocks.len + i);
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

    fn consider(line: *SightLine, box: Block) void {
        const w = box.w;
        const d = box.d;
        const mx = line.mid_x - box.x;
        const mz = line.mid_z - box.z;
        const past_face = @max(@abs(line.end.x - box.x) - w, @abs(line.end.z - box.z) - d);
        // Separating axes for a sight segment and a rectangular post.
        const gap_x = @abs(mx) - @abs(line.hx) - w;
        const gap_z = @abs(mz) - @abs(line.hz) - d;
        const gap_normal = (@abs(line.hz * mx - line.hx * mz) - w * @abs(line.hz) - d * @abs(line.hx)) / line.half_length;
        const penetration = -@max(gap_x, gap_z, gap_normal);
        const feather = @min(feather_cap, @min(w, d) * feather_ratio);
        const extent = w * @abs(line.hx) + d * @abs(line.hz);
        line.record(penetration, feather, past_face, mx, mz, extent);
    }

    fn considerTree(line: *SightLine, t: Tree) void {
        const mx = line.mid_x - t.x;
        const mz = line.mid_z - t.z;
        const r = t.footRadius();
        var gap: f32 = -std.math.inf(f32);
        var past_face: f32 = -std.math.inf(f32);
        for (wood.normals) |n| {
            gap = @max(gap, @abs(mx * n.x + mz * n.z) - @abs(line.hx * n.x + line.hz * n.z) - r);
            past_face = @max(past_face, @abs((line.end.x - t.x) * n.x + (line.end.z - t.z) * n.z) - r);
        }
        const hx = @abs(line.hx);
        const hz = @abs(line.hz);
        const support = r * (@max(hx, hz) + wood.corner * @min(hx, hz));
        gap = @max(gap, (@abs(line.hz * mx - line.hx * mz) - support) / line.half_length);
        const feather = @min(feather_cap, r * feather_ratio);
        line.record(-gap, feather, past_face, mx, mz, support);
    }

    fn record(line: *SightLine, penetration: f32, feather: f32, past_face: f32, mx: f32, mz: f32, axial_support: f32) void {
        // Project the sight origin's width onto the blocker plane. The penumbra
        // starts at the back face and widens with the receiver's distance behind it.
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

pub fn gridSightCoverage(a: V, b: V, candidates: SightBlocks) Coverage {
    var line = SightLine.init(a, b);
    if (line.half_length < 0.001) return .{};
    var it = candidates.iterator(.{});
    while (it.next()) |i| {
        if (i < blocks.len) line.consider(blocks[i]) else line.considerTree(trees[i - blocks.len]);
        if (line.object >= 1 and line.ground >= 1) return .{ .ground = 0, .object = 0 };
    }
    return line.coverage();
}

pub fn sightTransmission(a: V, b: V) Coverage {
    const candidates = sightBlocks(.x, a.x, b.x).intersectWith(sightBlocks(.z, a.z, b.z));
    return gridSightCoverage(a, b, candidates);
}

pub fn sightCoverage(a: V, b: V) f32 {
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
    if (trunk_recipes == null) applyTrunks(.{});
    for (trees, &trunk_profiles) |tree, *limb| {
        // Even the windswept crown fits inside the total length of the bole.
        const reach = tree.scale * 4.5;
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
            const ra = std.math.lerp(lo.r, hi.r, fa);
            const rb = std.math.lerp(lo.r, hi.r, fb);
            for (wood.normals) |n| {
                const pa = ax * n.x + az * n.z;
                const pb = bx * n.x + bz * n.z;
                if (!t.band(pa, pb, ra, rb)) break;
            } else return false;
        }
    }
    for (blocks[0..pillar_xs.len]) |box| {
        var t = Interval{};
        if (t.rectangle(a, b, box.x, box.z, box.w, box.d) and t.slab(a.y, b.y, floor_y, box.top)) return false;
    }
    var beam = Interval{};
    if (beam.rectangle(a, b, lintel_center.x, lintel_center.z, lintel_size.x / 2, lintel_size.z / 2) and
        beam.slab(a.y, b.y, lintel_center.y - lintel_size.y / 2, lintel_center.y + lintel_size.y / 2)) return false;
    for (ruins, &masonry.fabrics) |site, *fabric| {
        var bounds = Interval{};
        if (!bounds.rectangle(a, b, site.x, site.z, site.w, site.d)) continue;
        for (fabric.stones[0..fabric.count]) |stone| if (hitsStone(a, b, stone)) return false;
    }
    for (braziers) |bowl| {
        const lip = bowl.y - brazier_lip_drop;
        var t = Interval{};
        if (!t.slab(a.y, b.y, floor_y, lip)) continue;
        const slope = (brazier_radius - brazier_base_radius) / (lip - floor_y);
        const half_angle: f32 = @as(f32, std.math.pi) / brazier_sides;
        const ra = (brazier_base_radius + (a.y - floor_y) * slope) * @cos(half_angle);
        const rb = (brazier_base_radius + (b.y - floor_y) * slope) * @cos(half_angle);
        for (0..brazier_sides) |i| {
            const angle = half_angle * @as(f32, @floatFromInt(2 * i + 1));
            const nx = @cos(angle);
            const nz = @sin(angle);
            const da = (a.x - bowl.x) * nx + (a.z - bowl.z) * nz - ra;
            const db = (b.x - bowl.x) * nx + (b.z - bowl.z) * nz - rb;
            if (!t.clip(da, db)) break;
        } else return false;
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

// Signed ground-plane angle that turns `from` onto `to`.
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
    if (@min(a.z, b.z) > solids_front + actor_radius) return true;
    // Allow an actor touching a prop to walk away along its tangent.
    const r = actor_radius - touch_eps;
    for (braziers) |bowl| if (crossesCircle(a, b, bowl.x, bowl.z, brazier_radius + r)) return false;
    for (blocks) |box| {
        const x = box.x;
        const w = box.w;
        const d = box.d;
        if (!segmentNear(a, b, x, box.z, w + r, d + r)) continue;
        var wide = Interval{};
        var deep = Interval{};
        if (wide.rectangle(a, b, x, box.z, w + r, d) or deep.rectangle(a, b, x, box.z, w, d + r)) return false;
        for ([_]f32{ x - w, x + w }) |cx| {
            for ([_]f32{ box.z - d, box.z + d }) |cz| if (crossesCircle(a, b, cx, cz, r)) return false;
        }
    }
    return true;
}

// Leave clearance at rectangular corners and along each brazier chord.
const waypoints = blk: {
    const ring_count = 8;
    const margin = 0.04;
    var points: [blocks.len * 4 + braziers.len * ring_count * 2]V = undefined;
    var count: usize = 0;
    for (blocks) |box| {
        for ([_]f32{ -1, 1 }) |sx| {
            for ([_]f32{ -1, 1 }) |sz| {
                points[count] = v(box.x + sx * (box.w + actor_radius + margin), 0, box.z + sz * (box.d + actor_radius + margin));
                count += 1;
            }
        }
    }
    const radius = (brazier_radius + actor_radius + margin) / @cos(@as(f32, std.math.pi) / ring_count);
    for (braziers) |bowl| {
        var ring: [ring_count]V = undefined;
        for (&ring, 0..) |*p, i| {
            const theta = @as(f32, @floatFromInt(i)) * (@as(f32, std.math.tau) / ring_count);
            p.* = v(bowl.x + radius * @cos(theta), 0, bowl.z + radius * @sin(theta));
        }
        // Keep clipped chord ends so an actor touching both bowl and rim can
        // follow the rim out to the polygon even when the next corner is off it.
        for (ring, 0..) |a, i| {
            const b = ring[(i + 1) % ring.len];
            var edge = Interval{};
            const limit = walk_apothem - touch_eps;
            for (normals) |n| {
                if (!edge.clip(a.x * n.x + a.z * n.z - limit, b.x * n.x + b.z * n.z - limit)) break;
            } else {
                points[count] = v(a.x + (b.x - a.x) * edge.low, 0, a.z + (b.z - a.z) * edge.low);
                count += 1;
                if (edge.high < 1) {
                    points[count] = v(a.x + (b.x - a.x) * edge.high, 0, a.z + (b.z - a.z) * edge.high);
                    count += 1;
                }
            }
        }
    }
    break :blk points[0..count].*;
};

const RouteTable = [waypoints.len][waypoints.len]f32;
var walk_distances: RouteTable = undefined;
var routes_ready = false;

fn prepareRoutes() void {
    if (routes_ready) return;
    for (waypoints, 0..) |a, i| {
        walk_distances[i][i] = 0;
        for (waypoints[i + 1 ..], i + 1..) |b, j| {
            const d = if (clearWalk(a, b)) distXZ(a, b) else std.math.inf(f32);
            walk_distances[i][j] = d;
            walk_distances[j][i] = d;
        }
    }
    for (0..waypoints.len) |k| {
        for (&walk_distances) |*row| {
            const to_k = row[k];
            for (row, walk_distances[k]) |*d, from_k| d.* = @min(d.*, to_k + from_k);
        }
    }
    routes_ready = true;
}

fn crossesTrunk(a: V, b: V, t: Tree) bool {
    const r = t.footRadius();
    const reach = r + actor_radius;
    if (!segmentNear(a, b, t.x, t.z, reach, reach)) return false;
    const pad = actor_radius - touch_eps;
    var interior = Interval{};
    for (wood.normals) |n| {
        const x = (a.x - t.x) * n.x + (a.z - t.z) * n.z;
        const y = (b.x - t.x) * n.x + (b.z - t.z) * n.z;
        if (!interior.band(x, y, r, r)) break;
    } else return true;
    for (wood.rim, 0..) |u, i| {
        const w = wood.rim[(i + 1) % wood.rim.len];
        const p = v(t.x + r * u.x, 0, t.z + r * u.z);
        const q = v(t.x + r * w.x, 0, t.z + r * w.z);
        if (crossesCircle(a, b, p.x, p.z, pad) or crossesCircle(p, q, a.x, a.z, pad) or crossesCircle(p, q, b.x, b.z, pad)) return true;
    }
    return false;
}

fn skirtTrunks(from: V, target: V) V {
    var nearest: ?Tree = null;
    var best = std.math.inf(f32);
    for (trees) |t| {
        if (!crossesTrunk(from, target, t)) continue;
        const d = distSquaredXZ(from, v(t.x, 0, t.z));
        if (d < best) {
            best = d;
            nearest = t;
        }
    }
    const t = nearest orelse return target;
    // Head for the tangent on the side the target lies, slightly wider than contact.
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

pub fn pursuitTarget(from: V, to: V) V {
    return skirtTrunks(from, routeAroundBlocks(from, to));
}

// Every pursuer in a tick heads for the same hero position.
var exits: [waypoints.len]f32 = undefined;
var exits_to: ?V = null;

fn routeAroundBlocks(from: V, to: V) V {
    if (clearWalk(from, to)) return to;
    prepareRoutes();
    if (exits_to == null or exits_to.?.x != to.x or exits_to.?.z != to.z) {
        for (waypoints, &exits) |p, *exit| exit.* = if (clearWalk(p, to)) distXZ(p, to) else std.math.inf(f32);
        exits_to = to;
    }
    var best = std.math.inf(f32);
    var target = to;
    for (waypoints, &walk_distances) |p, *row| {
        const approach = distXZ(from, p);
        if (approach < touch_eps or approach >= best or !clearWalk(from, p)) continue;
        for (row, exits) |between, exit| {
            const length = approach + between + exit;
            if (length < best) {
                best = length;
                target = p;
            }
        }
    }
    return target;
}

test "arches admit a standing body, sight and blade through the doorway and block each at the jamb" {
    const arch = ruins[0];
    const jamb = arch.x - arch.w * 0.775;
    const near = v(arch.x, 0, arch.z - 1.5);
    const far = v(arch.x, 0, arch.z + 1.5);
    try std.testing.expect(clearWalk(near, far));
    try std.testing.expectApproxEqAbs(far.z, move(near, far).z, 0.0001);
    try std.testing.expectEqual(far, pursuitTarget(near, far));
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
    try std.testing.expect(clearWalk(a, pursuitTarget(a, b)));
    const broken = ruins[3];
    const stump = broken.x + broken.w * 0.775;
    try std.testing.expect(!clearStrike(v(stump, 0.3, broken.z - 1), v(stump, 0.3, broken.z + 1)));
    try std.testing.expect(clearStrike(v(stump, 1.3, broken.z - 1), v(stump, 1.3, broken.z + 1)));
}

test "trees keep clear of props and spawns, block strikes below the crown and divert pursuit" {
    applyTrunks(.{});
    try std.testing.expect(leafy.len >= 20);
    for (snags, 0..) |t, i| try std.testing.expect(treeSiteOpen(t.x, t.z, snags[0..i]));
    for (trees, 0..) |t, i| {
        if (i < leafy.len) try std.testing.expect(treeSiteOpen(t.x, t.z, leafy[0..i]) and treeSiteOpen(t.x, t.z, &snags));
        const side = v(t.x - t.radius - actor_radius - 0.3, 0, t.z);
        const far = v(t.x + t.radius + actor_radius + 0.3, 0, t.z);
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
        try std.testing.expect(distXZ(stopped, v(t.x, 0, t.z)) >= t.radius + actor_radius - 0.0001);
        const detour = pursuitTarget(side, far);
        try std.testing.expect(!crossesCircle(side, detour, t.x, t.z, t.radius + actor_radius) and distXZ(detour, far) > 0.1);
    }
}

test "edited tree recipes move the blade contact with the visible octagonal rings" {
    applyTrunks(.{ .tree = .{ .trunk = .windswept, .seed_variation = 471 }, .snag = .{ .trunk = .leaning, .seed_variation = 53 } });
    defer applyTrunks(.{});
    for (&trunk_profiles) |*trunk| {
        for (trunk.nodes[0 .. trunk.len - 1], trunk.nodes[1..trunk.len]) |low, high| {
            const center = v((low.p.x + high.p.x) / 2, (low.p.y + high.p.y) / 2, (low.p.z + high.p.z) / 2);
            const radius = (low.r + high.r) / 2;
            const face = center.x + radius;
            try std.testing.expect(clearStrike(v(face + 0.003, center.y, center.z - 0.01), v(face + 0.003, center.y, center.z + 0.01)));
            try std.testing.expect(!clearStrike(v(face - 0.003, center.y, center.z - 0.01), v(face - 0.003, center.y, center.z + 0.01)));
        }
    }
}

test "strikes can skim the gatepost face and cross over brazier rims" {
    const front = gate_z + pillar_depth / 2;
    try std.testing.expect(!clearStrike(v(0, lintel_center.y, gate_z - 1), v(0, lintel_center.y, gate_z + 1)));
    try std.testing.expect(!clearStrike(v(0.7, 1, front - 0.002), v(2.1, 1, front - 0.002)));
    try std.testing.expect(clearStrike(v(0.7, 1, front + 0.002), v(2.1, 1, front + 0.002)));
    const b = braziers[0];
    try std.testing.expect(!clearStrike(v(b.x - 1, 0.3, b.z), v(b.x + 1, 0.3, b.z)));
    try std.testing.expect(clearStrike(v(b.x - 1, b.y, b.z), v(b.x + 1, b.y, b.z)));
    try std.testing.expect(clearStrike(v(b.x - 1, 0.05, b.z + 0.36), v(b.x + 1, 0.05, b.z + 0.36)));
}
