const std = @import("std");
const rl = @import("raylib");
const P = rl.Vector2;
const V = rl.Vector3;
const p = P.init;
pub const floor_y: f32 = -0.015;
pub const body_height: f32 = 1.8;
pub const Block = struct { x: f32, z: f32, w: f32, d: f32, top: f32 };
pub const max_stones = 40;
pub const tones = [_]u24{ 0x939383, 0x878b7d, 0x969386, 0x808777, 0xa09a89, 0x929489, 0x899182, 0x989688, 0x828779, 0x9c9989, 0x8b887c };

// A cut stone is a convex elevation extruded between two parallel wall faces.
pub const Stone = struct {
    profile: [4]P,
    across: f32,
    depth: f32,
    turned: bool,
    tone: u8,

    pub fn vertex(s: Stone, point: P, side: f32) V {
        const w = s.across + side * s.depth;
        return if (s.turned) V.init(w, point.y, point.x) else V.init(point.x, point.y, w);
    }

    // World x/z into the stone's elevation axis and its offset from the wall's center plane.
    pub fn local(s: Stone, x: f32, z: f32) struct { along: f32, across: f32 } {
        return if (s.turned) .{ .along = z, .across = x - s.across } else .{ .along = x, .across = z - s.across };
    }

    pub fn footprint(s: Stone, ceiling: f32) ?Block {
        var lo = std.math.inf(f32);
        var hi = -lo;
        var top = floor_y;
        for (s.profile, 0..) |a, i| {
            const b = s.profile[(i + 1) % s.profile.len];
            top = @max(top, a.y);
            if (a.y <= ceiling) {
                lo = @min(lo, a.x);
                hi = @max(hi, a.x);
            }
            if ((a.y < ceiling) != (b.y < ceiling)) {
                const x = std.math.lerp(a.x, b.x, (ceiling - a.y) / (b.y - a.y));
                lo = @min(lo, x);
                hi = @max(hi, x);
            }
        }
        if (hi <= lo) return null;
        const c = s.vertex(p((lo + hi) / 2, 0), 0);
        const half = (hi - lo) / 2;
        return .{ .x = c.x, .z = c.z, .w = if (s.turned) s.depth else half, .d = if (s.turned) half else s.depth, .top = top };
    }
};

const Kind = enum { arch, pier, wall };
pub const Site = struct {
    x: f32,
    z: f32,
    w: f32,
    d: f32,
    top: f32,
    kind: Kind,
    turned: bool = false,
    mirror: bool = false,
    missing: usize = 0,

    // Position along the wall's run and the wall's center plane.
    fn along(s: Site) f32 {
        return if (s.turned) s.z else s.x;
    }
    fn across(s: Site) f32 {
        return if (s.turned) s.x else s.z;
    }
    // Half-length along the run and half-thickness through the wall.
    fn span(s: Site) f32 {
        return if (s.turned) s.d else s.w;
    }
    fn thickness(s: Site) f32 {
        return if (s.turned) s.w else s.d;
    }
};
pub const sites = [_]Site{
    .{ .x = -5.6, .z = 5.2, .w = 1.78, .d = 0.48, .top = 3.22, .kind = .arch },
    .{ .x = 5.9, .z = 4.7, .w = 0.81, .d = 0.76, .top = 2.62, .kind = .pier },
    .{ .x = -9.4, .z = 0.8, .w = 0.47, .d = 1.77, .top = 2.26, .kind = .wall, .turned = true },
    .{ .x = 9.8, .z = -2.8, .w = 1.68, .d = 0.46, .top = 3.03, .kind = .arch, .missing = 4 },
    .{ .x = -7.6, .z = -6.2, .w = 1.58, .d = 0.42, .top = 1.96, .kind = .wall, .mirror = true },
    .{ .x = 5.8, .z = -9.3, .w = 0.42, .d = 1.64, .top = 2.96, .kind = .arch, .turned = true, .missing = 5 },
    .{ .x = -2.8, .z = -11, .w = 0.64, .d = 0.61, .top = 1.77, .kind = .pier, .mirror = true },
    .{ .x = 1.9, .z = 10.3, .w = 1.57, .d = 0.44, .top = 1.83, .kind = .wall },
};

pub const Fabric = struct {
    stones: [max_stones]Stone = undefined,
    count: usize = 0,

    fn add(f: *Fabric, site: Site, points: [4]P, depth: f32) void {
        var profile = points;
        for (&profile, 0..) |*q, i| {
            const a = points[if (site.mirror) points.len - 1 - i else i];
            q.* = p(site.along() + (if (site.mirror) -a.x else a.x), floor_y + a.y);
        }
        f.stones[f.count] = .{ .profile = profile, .across = site.across(), .depth = depth, .turned = site.turned, .tone = @intCast((f.count * 13 + f.count / 3 * 7) % tones.len) };
        f.count += 1;
    }

    fn course(f: *Fabric, s: Site, x: f32, w: f32, y: f32, top: f32, d: f32, break_y: f32) void {
        f.add(s, .{ p(x - w, y), p(x + w, y), p(x + w, top - break_y), p(x - w, top) }, d);
    }

    pub fn build(s: Site) Fabric {
        var f = Fabric{};
        const span = s.span();
        const d = s.thickness();
        const h = s.top - floor_y;
        switch (s.kind) {
            .arch => {
                const shaft_rows = 4;
                const voussoirs = 9;
                const inner = span * 0.61;
                const outer = span * 0.94;
                const spring = h - outer;
                const post = (inner + outer) / 2;
                const shaft = (outer - inner) / 2;
                for ([_]f32{ -post, post }, 0..) |x, side| {
                    f.course(s, x, span - post, 0, 0.19, d, 0);
                    const broken = side == 1 and s.missing >= 4;
                    for (0..shaft_rows) |row| {
                        const y = 0.19 + (spring - 0.35) * number(row) / shaft_rows;
                        if (broken and row > 1) break;
                        f.course(s, x, shaft, y, y + (spring - 0.35) / shaft_rows, d * 0.81, if (broken and row == 1) 0.12 else 0);
                    }
                    if (!broken) f.course(s, x, span - post, spring - 0.16, spring, d, 0);
                }
                const laid = voussoirs - s.missing;
                for (0..laid) |i| {
                    const a = std.math.pi * number(i) / voussoirs;
                    const b = std.math.pi * number(i + 1) / voussoirs;
                    const crown: f32 = if (i == 4) 0.06 else 0;
                    const outer_a = outer + crown - (if (i == 7 or i == 2) @as(f32, 0.13) else 0.025 * number(i % 3));
                    const outer_b = outer + crown - (if (i + 1 == laid and s.missing > 0) @as(f32, 0.23) else 0.031 * number((i + 1) % 3));
                    f.add(s, .{ p(-inner * @cos(a), spring + inner * @sin(a)), p(-inner * @cos(b), spring + inner * @sin(b)), p(-outer_b * @cos(b), spring + outer_b * @sin(b)), p(-outer_a * @cos(a), spring + outer_a * @sin(a)) }, d * (if (i == 4) @as(f32, 0.97) else 0.87));
                }
                if (s.missing > 0) {
                    f.add(s, .{ p(0.12, 0), p(0.65, 0), p(0.58, 0.33), p(0.21, 0.45) }, d * 0.74);
                }
            },
            .pier => {
                f.course(s, 0, span, 0, h * 0.11, d, 0);
                f.course(s, 0, span * 0.91, h * 0.11, h * 0.19, d * 0.91, 0);
                for (0..4) |row| {
                    const y = h * (0.19 + 0.166 * number(row));
                    f.course(s, 0, span * 0.71, y, y + h * 0.166, d * 0.71, 0);
                    for ([_]f32{ -0.47, 0.47 }) |flute| {
                        f.course(s, span * flute, span * 0.103, y, y + h * 0.166, d * 0.83, 0);
                    }
                }
                // A shattered capital retains one shoulder and exposes its bedding.
                f.course(s, 0, span * 0.84, h * 0.854, h * 0.92, d * 0.84, 0);
                f.course(s, -span * 0.28, span * 0.58, h * 0.92, h, d * 0.86, h * 0.06);
            },
            .wall => {
                // Stagger the vertical joints and leave a stepped, fractured wall head.
                const ends = [_]f32{ 1, 0.92, 0.53, 0.08, -0.39 };
                const stones = [ends.len]usize{ 4, 3, 3, 2, 1 };
                for (ends, stones, 0..) |end, n, row| {
                    const lo = -span + (if (row == ends.len - 1) 0.09 else @as(f32, 0));
                    const hi = span * end;
                    var left = lo;
                    for (0..n) |i| {
                        const frac = number(i + 1) / number(n);
                        const right = if (i + 1 == n) hi else std.math.lerp(lo, hi, frac) + 0.09 * @sin(number(row * 7 + i * 3));
                        const depth = if (row == 0) d else d * (0.90 + 0.07 * @cos(number(i * 3 + row)));
                        f.course(s, (left + right) / 2, (right - left) / 2, h * number(row) / ends.len, h * number(row + 1) / ends.len, depth, if (i + 1 == n) h * 0.075 else 0);
                        left = right;
                    }
                }
            },
        }
        return f;
    }
};

fn number(i: usize) f32 {
    return @floatFromInt(i);
}

pub const fabrics = blk: {
    @setEvalBranchQuota(40000);
    var result: [sites.len]Fabric = undefined;
    for (sites, &result) |site, *fabric| fabric.* = Fabric.build(site);
    break :blk result;
};
