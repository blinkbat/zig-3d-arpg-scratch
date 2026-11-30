const std = @import("std");
const V = @import("raylib").Vector3;
const v = V.init;

pub const floor_y: f32 = -0.015;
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

pub const Block = struct { x: f32, z: f32, w: f32, d: f32, top: f32 };

// Keep travel lanes open while varying the footprint and height at each site.
pub const ruins = blk: {
    @setEvalBranchQuota(5000);
    const sites = [_][2]f32{ .{ -5.6, 5.2 }, .{ 5.9, 4.7 }, .{ -9.4, 0.8 }, .{ 9.8, -2.8 }, .{ -7.6, -6.2 }, .{ 5.8, -9.3 }, .{ -2.8, -11.0 }, .{ 1.9, 10.3 } };
    var sizes: [sites.len]Block = undefined;
    var rng = std.Random.DefaultPrng.init(0x63696e646572);
    for (sites, &sizes) |site, *block| {
        block.* = .{ .x = site[0], .z = site[1], .w = 0.58 + rng.random().float(f32) * 0.88,
            .d = 0.42 + rng.random().float(f32) * 0.64, .top = 0.9 + rng.random().float(f32) * 1.25 };
    }
    break :blk sizes;
};
pub const blocks = blk: {
    var posts: [pillar_xs.len]Block = undefined;
    for (&posts, pillar_xs) |*p, x| p.* = .{ .x = x, .z = gate_z, .w = pillar_width / 2, .d = pillar_depth / 2, .top = pillar_top };
    break :blk posts ++ ruins;
};

pub const Tree = struct { x: f32, z: f32, radius: f32, scale: f32, seed: u64, snag: bool };
pub const trunk_top: f32 = 2.2;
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
    for (braziers) |b| if ((x - b.x) * (x - b.x) + (z - b.z) * (z - b.z) < 2.2 * 2.2) return false;
    for (blocks) |box| if (@abs(x - box.x) < box.w + 1.3 and @abs(z - box.z) < box.d + 1.3) return false;
    for (placed) |t| {
        const spacing = 3.2 + 1.8 * t.scale;
        if ((x - t.x) * (x - t.x) + (z - t.z) * (z - t.z) < spacing * spacing) return false;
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

const strike_front = blk: {
    var front = solids_front;
    for (trees) |t| front = @max(front, t.z + t.radius);
    break :blk front;
};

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

fn avoidProps(point: V) V {
    var p = point;
    for (braziers) |b| avoidCircle(&p, b.x, b.z, actor_radius + brazier_radius);
    for (trees) |t| avoidCircle(&p, t.x, t.z, actor_radius + t.radius);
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
    var p = avoidProps(next);
    const inner_radius = apothem - actor_radius;
    if (p.x * p.x + p.z * p.z < inner_radius * inner_radius) return p;
    const clearance = floorClearance(p);
    if (clearance >= actor_radius) return p;
    for (normals) |n| {
        const overflow = p.x * n.x + p.z * n.z - inner_radius;
        if (overflow <= 0) continue;
        p.x -= overflow * n.x;
        p.z -= overflow * n.z;
    }
    // Reject a step which the rim redirects into a solid.
    const checked = avoidProps(p);
    if (@abs(checked.x - p.x) + @abs(checked.z - p.z) > 0.00001) return from;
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

    fn rectangle(t: *Interval, a: V, b: V, x: f32, z: f32, w: f32, d: f32) bool {
        return t.clip(x - w - a.x, x - w - b.x) and t.clip(a.x - x - w, b.x - x - w) and
            t.clip(z - d - a.z, z - d - b.z) and t.clip(a.z - z - d, b.z - z - d);
    }
};

pub const Coverage = struct { ground: f32, object: f32 };
pub const ground_feather: f32 = 0.060;
pub const feather_ratio: f32 = 0.65;
pub const feather_cap: f32 = 0.32;

pub fn ease(t: f32, lo: f32, hi: f32) f32 {
    const u = std.math.clamp((t - lo) / (hi - lo), 0, 1);
    return u * u * (3 - 2 * u);
}

fn transmission(occlusion: f32) f32 {
    return ease(1 - occlusion, 0, 1);
}

pub const SightBlocks = std.StaticBitSet(blocks.len);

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
        if (overlapsAxis(midpoint, half, center, extent)) candidates.set(i);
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
        // Feather into the hidden wedge. Approaching a visible wall never hides the floor.
        const half_width = @min(w, d);
        const feather = @min(feather_cap, half_width * feather_ratio);
        // The floor follows the stone silhouette closely. Figures still fade
        // over the wider shoulder of the visibility boundary.
        line.ground = @max(line.ground, penetration / @min(ground_feather, feather));
        if (past_face > 0) line.object = @max(line.object, penetration / feather);
    }

    fn coverage(line: SightLine) Coverage {
        return .{ .ground = transmission(line.ground), .object = transmission(line.object) };
    }
};

const clear_sight = Coverage{ .ground = 1, .object = 1 };
const blocked_sight = Coverage{ .ground = 0, .object = 0 };

pub fn sightCoverage(a: V, b: V) Coverage {
    var line = SightLine.init(a, b);
    if (line.half_length < 0.001) return clear_sight;
    for (blocks) |box| {
        if (!overlapsAxis(line.mid_x, line.hx, box.x, box.w) or !overlapsAxis(line.mid_z, line.hz, box.z, box.d)) continue;
        line.consider(box);
        if (line.object >= 1) return blocked_sight;
    }
    return line.coverage();
}

pub fn gridSightCoverage(a: V, b: V, candidates: SightBlocks) Coverage {
    if (candidates.count() == 0) return clear_sight;
    var line = SightLine.init(a, b);
    if (line.half_length < 0.001) return clear_sight;
    var iter = candidates.iterator(.{});
    while (iter.next()) |i| {
        line.consider(blocks[i]);
        if (line.object >= 1) return blocked_sight;
    }
    return line.coverage();
}

pub fn clearStrike(a: V, b: V) bool {
    if (@min(a.z, b.z) > strike_front) return true;
    for (trees) |trunk| {
        var t = Interval{};
        if (!t.clip(floor_y - a.y, floor_y - b.y) or !t.clip(a.y - trunk_top, b.y - trunk_top)) continue;
        const low = v(a.x + (b.x - a.x) * t.low, 0, a.z + (b.z - a.z) * t.low);
        const high = v(a.x + (b.x - a.x) * t.high, 0, a.z + (b.z - a.z) * t.high);
        if (crossesCircle(low, high, trunk.x, trunk.z, trunk.radius)) return false;
    }
    for (blocks) |box| {
        var t = Interval{};
        if (t.rectangle(a, b, box.x, box.z, box.w, box.d) and
            t.clip(floor_y - a.y, floor_y - b.y) and t.clip(a.y - box.top, b.y - box.top)) return false;
    }
    for (braziers) |bowl| {
        const lip = bowl.y - brazier_lip_drop;
        var t = Interval{};
        if (!t.clip(floor_y - a.y, floor_y - b.y) or !t.clip(a.y - lip, b.y - lip)) continue;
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
    const r = actor_radius - 0.00001;
    for (braziers) |bowl| if (crossesCircle(a, b, bowl.x, bowl.z, brazier_radius + r)) return false;
    for (blocks) |box| {
        const x = box.x;
        const w = box.w;
        const d = box.d;
        if (@min(a.x, b.x) > x + w + r or @max(a.x, b.x) < x - w - r or
            @min(a.z, b.z) > box.z + d + r or @max(a.z, b.z) < box.z - d - r) continue;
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
            const limit = apothem - actor_radius - 0.00001;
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

const walk_distances = blk: {
    @setEvalBranchQuota(2_000_000);
    var distances: [waypoints.len][waypoints.len]f32 = undefined;
    for (waypoints, 0..) |a, i| {
        for (waypoints, 0..) |b, j| distances[i][j] = if (clearWalk(a, b)) distXZ(a, b) else std.math.inf(f32);
    }
    for (0..waypoints.len) |k| {
        for (&distances) |*row| {
            for (row, 0..) |*distance, j| distance.* = @min(distance.*, row[k] + distances[k][j]);
        }
    }
    break :blk distances;
};

fn skirtTrunks(from: V, target: V) V {
    var nearest: ?Tree = null;
    var best = std.math.inf(f32);
    for (trees) |t| {
        if (!crossesCircle(from, target, t.x, t.z, t.radius + actor_radius)) continue;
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
    const d = @sqrt(cx * cx + cz * cz);
    const r = t.radius + actor_radius + 0.05;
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

fn routeAroundBlocks(from: V, to: V) V {
    if (clearWalk(from, to)) return to;
    var exits: [waypoints.len]f32 = undefined;
    for (waypoints, &exits) |p, *exit| exit.* = if (clearWalk(p, to)) distXZ(p, to) else std.math.inf(f32);
    var best = std.math.inf(f32);
    var target = to;
    for (waypoints, walk_distances) |p, row| {
        const approach = distXZ(from, p);
        if (approach < 0.00001 or approach >= best or !clearWalk(from, p)) continue;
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

test "ruins share their footprint across movement, visibility, strikes and pursuit" {
    for (ruins) |box| {
        const from = v(box.x - box.w - actor_radius - 0.2, 0, box.z);
        const to = v(box.x + box.w + actor_radius + 0.2, 0, box.z);
        try std.testing.expectEqual(@as(f32, 1), sightCoverage(from, v(box.x - box.w - 0.01, 0, box.z)).ground);
        const grazing = box.z + box.d + 0.015;
        try std.testing.expectEqual(@as(f32, 1), sightCoverage(v(from.x, 0, grazing), v(to.x, 0, grazing)).ground);
        const back = sightCoverage(from, v(box.x + box.w - 0.01, 0, box.z));
        try std.testing.expect(back.object == 1 and back.ground == 0);
        try std.testing.expectEqual(@as(f32, 0), sightCoverage(from, v(box.x + box.w + 0.01, 0, box.z)).ground);
        try std.testing.expect(!clearWalk(from, to) and sightCoverage(from, to).object == 0);
        try std.testing.expect(!clearStrike(v(from.x, 0.7, from.z), v(to.x, 0.7, to.z)));
        const stopped = move(from, v(box.x - box.w - 0.01, 0, box.z));
        try std.testing.expectApproxEqAbs(box.x - box.w - actor_radius, stopped.x, 0.0001);
        const waypoint = pursuitTarget(from, to);
        try std.testing.expect(clearWalk(from, waypoint) and distXZ(waypoint, from) > 0.01 and distXZ(waypoint, to) > 0.01);
    }
}

test "trees keep clear of props and spawns, block strikes below the crown and divert pursuit" {
    try std.testing.expect(leafy.len >= 20);
    for (snags, 0..) |t, i| try std.testing.expect(treeSiteOpen(t.x, t.z, snags[0..i]));
    for (trees, 0..) |t, i| {
        if (i < leafy.len) try std.testing.expect(treeSiteOpen(t.x, t.z, leafy[0..i]) and treeSiteOpen(t.x, t.z, &snags));
        const side = v(t.x - t.radius - actor_radius - 0.3, 0, t.z);
        const far = v(t.x + t.radius + actor_radius + 0.3, 0, t.z);
        try std.testing.expect(!clearStrike(v(side.x, 0.95, side.z), v(far.x, 0.95, far.z)));
        try std.testing.expect(clearStrike(v(side.x, trunk_top + 0.1, side.z), v(far.x, trunk_top + 0.1, far.z)));
        const stopped = move(side, v(t.x, 0, t.z + 0.001));
        try std.testing.expect(distXZ(stopped, v(t.x, 0, t.z)) >= t.radius + actor_radius - 0.0001);
        const detour = pursuitTarget(side, far);
        try std.testing.expect(!crossesCircle(side, detour, t.x, t.z, t.radius + actor_radius) and distXZ(detour, far) > 0.1);
    }
}

test "strikes can skim the gatepost face and cross over brazier rims" {
    const front = gate_z + pillar_depth / 2;
    try std.testing.expect(!clearStrike(v(0.7, 1, front - 0.002), v(2.1, 1, front - 0.002)));
    try std.testing.expect(clearStrike(v(0.7, 1, front + 0.002), v(2.1, 1, front + 0.002)));
    const b = braziers[0];
    try std.testing.expect(!clearStrike(v(b.x - 1, 0.3, b.z), v(b.x + 1, 0.3, b.z)));
    try std.testing.expect(clearStrike(v(b.x - 1, b.y, b.z), v(b.x + 1, b.y, b.z)));
    try std.testing.expect(clearStrike(v(b.x - 1, 0.05, b.z + 0.36), v(b.x + 1, 0.05, b.z + 0.36)));
}
