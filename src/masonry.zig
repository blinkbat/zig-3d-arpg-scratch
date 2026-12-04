const std = @import("std");
const rl = @import("raylib");
const P = rl.Vector2;
const V = rl.Vector3;
const p = P.init;
pub const floor_y: f32 = -0.015;
pub const body_height: f32 = 1.8;
pub const max_stones = 40;
pub const voussoirs = 9;
const keystone = voussoirs / 2;
// The voussoirs over the right post, which falls once they are all missing.
const right_half = voussoirs - 1 - keystone;
const chipped_voussoirs = [_]usize{ 2, 7 };
pub const tones = [_]u24{ 0x939383, 0x878b7d, 0x969386, 0x808777, 0xa09a89, 0x929489, 0x899182, 0x989688, 0x828779, 0x9c9989, 0x8b887c };

// Yaw in degrees as the cosine and sine of the turn; 0 faces +Z. Quarter turns are exact.
pub const Turn = struct {
    c: f32 = 1,
    s: f32 = 0,

    pub fn of(degrees: f32) Turn {
        const wrapped = @rem(degrees, 360);
        const quarters = wrapped / 90;
        if (quarters == @round(quarters)) {
            const q: i32 = @mod(@as(i32, @intFromFloat(quarters)), 4);
            return switch (q) {
                0 => .{ .c = 1, .s = 0 },
                1 => .{ .c = 0, .s = 1 },
                2 => .{ .c = -1, .s = 0 },
                else => .{ .c = 0, .s = -1 },
            };
        }
        const r = std.math.degreesToRadians(wrapped);
        return .{ .c = @cos(r), .s = @sin(r) };
    }

    // Local x runs along (c, -s) and local z along (s, c).
    pub fn apply(t: Turn, lx: f32, lz: f32) P {
        return p(t.c * lx + t.s * lz, -t.s * lx + t.c * lz);
    }

    pub fn undo(t: Turn, dx: f32, dz: f32) P {
        return p(t.c * dx - t.s * dz, t.s * dx + t.c * dz);
    }

    pub fn forward(t: Turn) P {
        return t.apply(0, 1);
    }

    pub fn yawFacing(dx: f32, dz: f32) f32 {
        const degrees = std.math.radiansToDegrees(std.math.atan2(@as(f64, dx), @as(f64, dz)));
        return @floatCast(@mod(degrees, 360));
    }
};

// A box standing on the floor: half extents `w` along its own x and `d` along its own z.
pub const Block = struct {
    x: f32,
    z: f32,
    w: f32,
    d: f32,
    top: f32,
    turn: Turn = .{},
    bottom: f32 = floor_y,

    pub fn local(b: Block, x: f32, z: f32) P {
        return b.turn.undo(x - b.x, z - b.z);
    }

    pub fn world(b: Block, lx: f32, lz: f32) P {
        const o = b.turn.apply(lx, lz);
        return p(b.x + o.x, b.z + o.y);
    }

    pub fn contains(b: Block, x: f32, z: f32) bool {
        const l = b.local(x, z);
        return @abs(l.x) <= b.w and @abs(l.y) <= b.d;
    }

    pub fn near(b: Block, x: f32, z: f32, pad: f32) bool {
        return @abs(x - b.x) < b.extentX() + pad and @abs(z - b.z) < b.extentZ() + pad;
    }

    pub fn within(b: Block, x: f32, z: f32, pad: f32) bool {
        if (!b.near(x, z, pad)) return false;
        const l = b.local(x, z);
        return @abs(l.x) < b.w + pad and @abs(l.y) < b.d + pad;
    }

    pub fn extentX(b: Block) f32 {
        return @abs(b.turn.c) * b.w + @abs(b.turn.s) * b.d;
    }

    pub fn extentZ(b: Block) f32 {
        return @abs(b.turn.s) * b.w + @abs(b.turn.c) * b.d;
    }
};

// A cut stone is a convex elevation extruded between two parallel wall faces, in its ruin's frame.
pub const Stone = struct {
    profile: [4]P,
    across: f32,
    depth: f32,
    origin: P,
    turn: Turn,
    tone: u8,

    pub fn vertex(s: Stone, point: P, side: f32) V {
        const o = s.turn.apply(point.x, s.across + side * s.depth);
        return V.init(s.origin.x + o.x, point.y, s.origin.y + o.y);
    }

    // World x/z into the stone's elevation axis and its offset from the wall's center plane.
    pub fn local(s: Stone, x: f32, z: f32) struct { along: f32, across: f32 } {
        const l = s.turn.undo(x - s.origin.x, z - s.origin.y);
        return .{ .along = l.x, .across = l.y - s.across };
    }

    pub fn localFootprint(s: Stone, ceiling: f32) ?Block {
        return s.localSection(ceiling, .below);
    }

    pub fn localSection(s: Stone, ceiling: f32, region: enum { below, at }) ?Block {
        var lo = std.math.inf(f32);
        var hi = -lo;
        var top = floor_y;
        for (s.profile, 0..) |a, i| {
            const b = s.profile[(i + 1) % s.profile.len];
            top = @max(top, a.y);
            if (region == .below and a.y <= ceiling) {
                lo = @min(lo, a.x);
                hi = @max(hi, a.x);
            }
            if ((a.y <= ceiling) != (b.y <= ceiling)) {
                const x = std.math.lerp(a.x, b.x, (ceiling - a.y) / (b.y - a.y));
                lo = @min(lo, x);
                hi = @max(hi, x);
            }
        }
        if (hi <= lo) return null;
        return .{ .x = (lo + hi) / 2, .z = s.across, .w = (hi - lo) / 2, .d = s.depth, .top = top };
    }

    pub fn footprint(s: Stone, ceiling: f32) ?Block {
        return s.place(s.localFootprint(ceiling) orelse return null);
    }

    pub fn place(s: Stone, local_box: Block) Block {
        const o = s.turn.apply(local_box.x, local_box.z);
        return .{ .x = s.origin.x + o.x, .z = s.origin.y + o.y, .w = local_box.w, .d = local_box.d, .top = local_box.top, .turn = s.turn };
    }
};

pub const Kind = enum { arch, pier, wall };
pub const Site = struct {
    x: f32,
    z: f32,
    // Half-length along the run and half-thickness through the wall.
    w: f32,
    d: f32,
    top: f32,
    kind: Kind,
    yaw: f32 = 0,
    mirror: bool = false,
    missing: usize = 0,
    // Raises the built stones; `Fabric.build` stays on the floor and callers shift by it.
    lift: f32 = 0,

    pub fn bounds(s: Site) Block {
        return .{ .x = s.x, .z = s.z, .w = s.w, .d = s.d, .top = s.top, .turn = .of(s.yaw) };
    }
};
const arch_inner: f32 = 0.61;
const arch_outer: f32 = 0.94;

pub fn archPost(w: f32) f32 {
    return w * (arch_inner + arch_outer) / 2;
}
// Course heights: the arch's in metres, the pier's as fractions of its height.
const arch_plinth = 0.19;
const arch_impost = 0.16;
const pier_base = 0.11;
const pier_plinth = 0.19;
const pier_drum = 0.166;
const pier_drums = 4;
const pier_capital = 0.92;
// Below this springing height the shaft courses invert.
const arch_min_spring: f32 = 0.55;

pub fn archMinTop(w: f32) f32 {
    return floor_y + w * arch_outer + arch_min_spring;
}

pub const Fabric = struct {
    stones: [max_stones]Stone = undefined,
    count: usize = 0,

    fn add(f: *Fabric, site: Site, points: [4]P, depth: f32) void {
        var profile = points;
        for (&profile, 0..) |*q, i| {
            const a = points[if (site.mirror) points.len - 1 - i else i];
            q.* = p(if (site.mirror) -a.x else a.x, floor_y + a.y);
        }
        f.stones[f.count] = .{ .profile = profile, .across = 0, .depth = depth, .origin = p(site.x, site.z), .turn = .of(site.yaw), .tone = @intCast((f.count * 13 + f.count / 3 * 7) % tones.len) };
        f.count += 1;
    }

    fn course(f: *Fabric, s: Site, x: f32, w: f32, y: f32, top: f32, d: f32, break_y: f32) void {
        f.add(s, .{ p(x - w, y), p(x + w, y), p(x + w, top - @min(break_y, 0.8 * (top - y))), p(x - w, top) }, d);
    }

    pub fn build(s: Site) Fabric {
        var f = Fabric{};
        const span = s.w;
        const d = s.d;
        const h = s.top - floor_y;
        switch (s.kind) {
            .arch => {
                const shaft_rows = 4;
                const inner = span * arch_inner;
                const outer = span * arch_outer;
                const spring = h - outer;
                const post = archPost(span);
                const shaft = (outer - inner) / 2;
                const shaft_height = spring - (arch_plinth + arch_impost);
                for ([_]f32{ -post, post }, 0..) |x, side| {
                    f.course(s, x, span - post, 0, arch_plinth, d, 0);
                    const broken = side == 1 and s.missing >= right_half;
                    for (0..shaft_rows) |row| {
                        const y = arch_plinth + shaft_height * number(row) / shaft_rows;
                        if (broken and row > 1) break;
                        f.course(s, x, shaft, y, y + shaft_height / shaft_rows, d * 0.81, if (broken and row == 1) 0.12 else 0);
                    }
                    if (!broken) f.course(s, x, span - post, spring - arch_impost, spring, d, 0);
                }
                const laid = voussoirs -| s.missing;
                for (0..laid) |i| {
                    const a = std.math.pi * number(i) / voussoirs;
                    const b = std.math.pi * number(i + 1) / voussoirs;
                    const crown: f32 = if (i == keystone) 0.06 else 0;
                    const max_chip = 0.8 * (outer + crown - inner);
                    const chip_a: f32 = if (std.mem.indexOfScalar(usize, &chipped_voussoirs, i) != null) 0.13 else 0.025 * number(i % 3);
                    const chip_b: f32 = if (i + 1 == laid and s.missing > 0) 0.23 else 0.031 * number((i + 1) % 3);
                    const outer_a = outer + crown - @min(max_chip, chip_a);
                    const outer_b = outer + crown - @min(max_chip, chip_b);
                    f.add(s, .{ p(-inner * @cos(a), spring + inner * @sin(a)), p(-inner * @cos(b), spring + inner * @sin(b)), p(-outer_b * @cos(b), spring + outer_b * @sin(b)), p(-outer_a * @cos(a), spring + outer_a * @sin(a)) }, d * (if (i == keystone) @as(f32, 0.97) else 0.87));
                }
                if (s.missing > 0) {
                    const reach = 0.65;
                    const fit = @min(1, span / reach);
                    f.add(s, .{ p(0.12 * fit, 0), p(reach * fit, 0), p(0.58 * fit, 0.33), p(0.21 * fit, 0.45) }, d * 0.74);
                }
            },
            .pier => {
                f.course(s, 0, span, 0, h * pier_base, d, 0);
                f.course(s, 0, span * 0.91, h * pier_base, h * pier_plinth, d * 0.91, 0);
                for (0..pier_drums) |row| {
                    const y = h * (pier_plinth + pier_drum * number(row));
                    f.course(s, 0, span * 0.71, y, y + h * pier_drum, d * 0.71, 0);
                    for ([_]f32{ -0.47, 0.47 }) |flute| {
                        f.course(s, span * flute, span * 0.103, y, y + h * pier_drum, d * 0.83, 0);
                    }
                }
                f.course(s, 0, span * 0.84, h * (pier_plinth + pier_drum * pier_drums), h * pier_capital, d * 0.84, 0);
                f.course(s, -span * 0.28, span * 0.58, h * pier_capital, h, d * 0.86, h * 0.06);
            },
            .wall => {
                const ends = [_]f32{ 1, 0.92, 0.53, 0.08, -0.39 };
                const stones = [ends.len]usize{ 4, 3, 3, 2, 1 };
                for (ends, stones, 0..) |end, n, row| {
                    const lo = -span + (if (row == ends.len - 1) 0.09 else @as(f32, 0));
                    const hi = span * end;
                    var left = lo;
                    // Under half a stone each way, so neighbouring joints never cross on a short wall.
                    const jitter = @min(0.09, 0.45 * (hi - lo) / number(n));
                    for (0..n) |i| {
                        const frac = number(i + 1) / number(n);
                        const right = if (i + 1 == n) hi else std.math.lerp(lo, hi, frac) + jitter * @sin(number(row * 7 + i * 3));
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

test "large yaw values retain the angle within their last turn" {
    try std.testing.expectEqual(Turn.of(280), Turn.of(1_000_000_000));
    try std.testing.expectEqual(Turn.of(-280), Turn.of(-1_000_000_000));
}

test "every ruin's stones fit the fabric for each count of missing stones" {
    const world = @import("world.zig");
    for ([_]Kind{ .arch, .pier, .wall }) |kind| for (0..world.max_missing + 1) |missing| {
        const fabric = Fabric.build(.{ .kind = kind, .x = 0, .z = 0, .w = 1.7, .d = 0.46, .top = 3.1, .missing = missing });
        try std.testing.expect(fabric.count <= max_stones);
    };
}

test "every stone of the shortest wall winds the same way as a long wall's" {
    const shortest = @import("world.zig").limits(.wall, .w).?[0];
    for ([_]f32{ shortest, 0.32, 0.34, 1 }) |width| {
        const fabric = Fabric.build(.{ .kind = .wall, .x = 0, .z = 0, .w = width, .d = 0.25, .top = 2 });
        for (fabric.stones[0..fabric.count]) |stone| try std.testing.expect(stone.profile[1].x > stone.profile[0].x);
    }
}

test "every pier course stands on the course below it" {
    const fabric = Fabric.build(.{ .kind = .pier, .x = 0, .z = 0, .w = 0.75, .d = 0.7, .top = 2.4 });
    for (fabric.stones[0..fabric.count]) |stone| {
        const bottom = stone.profile[0].y;
        if (bottom == floor_y) continue;
        for (fabric.stones[0..fabric.count]) |below| {
            if (@abs(below.profile[3].y - bottom) < 1e-5) break;
        } else return error.TestUnexpectedResult;
    }
}

test "short narrow broken arches retain convex stones on both sides" {
    const width = 0.3;
    for ([_]bool{ false, true }) |mirror| for (0..voussoirs) |missing| {
        const fabric = Fabric.build(.{ .kind = .arch, .x = 0, .z = 0, .w = width, .d = 0.25, .top = archMinTop(width), .missing = missing, .mirror = mirror });
        for (fabric.stones[0..fabric.count]) |stone| {
            for (stone.profile, 0..) |a, i| {
                const b = stone.profile[(i + 1) % stone.profile.len];
                const c = stone.profile[(i + 2) % stone.profile.len];
                try std.testing.expect((b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x) > 0);
            }
        }
    };
}
