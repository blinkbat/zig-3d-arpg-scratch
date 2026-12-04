const std = @import("std");
const rl = @import("raylib");
const arena = @import("arena.zig");
const calc = @import("calc.zig");
const vision = @import("vision.zig");
const bird = @import("bird.zig");
const fx = @import("fx.zig");
const paper = @import("paper.zig");
const melee = @import("melee.zig");
const BirdPose = bird.Pose;
pub const flyover_slots = 3;
const V = rl.Vector3;
const v = V.init;
const gl = rl.gl;

pub const Phase = enum { clear, light, moderate, clearing, birds, fair };

const durations = std.EnumArray(Phase, [2]f32).init(.{
    .clear = .{ 0, 0 },
    .light = .{ 60, 180 },
    .moderate = .{ 50, 150 },
    .clearing = .{ 35, 80 },
    .birds = .{ 8, 11 },
    .fair = .{ 180, 480 },
});

fn spellLength(phase: Phase, seed: u32) f32 {
    const bounds = durations.get(phase);
    return std.math.lerp(bounds[0], bounds[1], unit(seed +% 17));
}

const Shower = struct { strength: f32, density: f32, fall: f32, streak: f32, slant: f32, ripple: f32, gust: f32 };

fn showerBounds(phase: Phase) ?[2]Shower {
    return switch (phase) {
        .light => .{
            .{ .strength = 0.28, .density = 0.3, .fall = 0.5, .streak = 0.3, .slant = 0.05, .ripple = 0.7, .gust = 0 },
            .{ .strength = 0.62, .density = 0.72, .fall = 0.85, .streak = 0.65, .slant = 0.45, .ripple = 1.1, .gust = 0.6 },
        },
        .moderate => .{
            .{ .strength = 0.72, .density = 0.7, .fall = 0.8, .streak = 0.5, .slant = 0.15, .ripple = 0.9, .gust = 0 },
            .{ .strength = 1, .density = 1, .fall = 1.2, .streak = 0.95, .slant = 0.7, .ripple = 1.4, .gust = 0.5 },
        },
        .clear, .clearing, .birds, .fair => null,
    };
}

const Beams = struct { count: f32, brightness: f32, drift: f32, spread: f32 };
const max_beams = 4;
const beam_bounds = [2]Beams{
    .{ .count = 1, .brightness = 9, .drift = 0.02, .spread = 7 },
    .{ .count = max_beams + 0.99, .brightness = 22, .drift = 0.08, .spread = 14 },
};

const Flock = struct { height: f32, flap: f32, crossing: f32, drift: f32 };
const flock_bounds = [2]Flock{
    .{ .height = 6.5, .flap = 9, .crossing = 30, .drift = 0.8 },
    .{ .height = 10, .flap = 15, .crossing = 50, .drift = 3 },
};
const flyer_scale = [2]f32{ 0.38, 0.68 };

fn vary(comptime T: type, bounds: [2]T, seed: u32) T {
    var out: T = undefined;
    inline for (std.meta.fields(T), 0..) |field, i| {
        @field(out, field.name) = std.math.lerp(@field(bounds[0], field.name), @field(bounds[1], field.name), unit(seed +% @as(u32, 0x51ed27 * (i + 1))));
    }
    return out;
}

const gust_rate: f32 = 0.35;
// The 32-bit golden-ratio step that decorrelates successive seeds.
const seed_step: u32 = 0x9e3779b9;
const spell_ramp: f32 = 6;

pub const Weather = struct {
    phase: Phase = .clear,
    age: f32 = 0,
    duration: f32 = 0,
    seed: u32 = 0,
    anchor: V = v(0, 0, 0),

    pub fn showers(seed: u32) Weather {
        return .{ .phase = .light, .seed = seed, .duration = spellLength(.light, seed) };
    }

    fn rainfall(w: Weather) ?Shower {
        var s = vary(Shower, showerBounds(w.phase) orelse return null, w.seed);
        if (unit(w.seed +% 29) < 0.5) s.slant = -s.slant;
        return s;
    }

    pub fn advance(w: *Weather, dt: f32, pos: V) void {
        if (w.phase == .clear) return;
        w.age += dt;
        while (w.age >= w.duration) {
            w.age -= w.duration;
            w.seed +%= seed_step;
            const roll = unit(w.seed);
            w.phase = switch (w.phase) {
                .light => if (roll < 0.43) .moderate else .clearing,
                .moderate => .clearing,
                .clearing => .birds,
                .birds => .fair,
                .fair => .light,
                .clear => unreachable,
            };
            w.anchor = pos;
            w.duration = spellLength(w.phase, w.seed);
        }
    }

    fn envelope(w: Weather) f32 {
        return calc.ease(@min(w.age, w.duration - w.age), 0, spell_ramp);
    }

    pub fn rain(w: Weather) f32 {
        const s = w.rainfall() orelse return 0;
        return s.strength * w.envelope();
    }

    pub fn drawsSky(w: Weather) bool {
        return w.rainfall() != null or w.phase == .clearing;
    }
};

fn unit(seed: u32) f32 {
    var h = (seed ^ (seed >> 16)) *% 0x21f0aaad;
    h = (h ^ (h >> 15)) *% 0x735a2d97;
    return @as(f32, @floatFromInt((h ^ (h >> 15)) >> 8)) / 16777216;
}

fn tint(r: u8, g: u8, b: u8, alpha: f32) rl.Color {
    return .{ .r = r, .g = g, .b = b, .a = @intFromFloat(alpha) };
}

const ripple_depth: f32 = 0.6;
// Each drop falls until `fall_end` of its cycle and ripples until `ripple_end`; a ripple's splash lasts `splash_end` of the ripple.
const fall_end: f32 = 0.6;
const ripple_end: f32 = 0.88;
const splash_end: f32 = 0.45;
// Drops land in `tile_size`-metre tiles out to `tile_reach` tiles each way from the eye.
const tile_size: f32 = 2;
const tile_reach = 7;
const tile_span = 2 * tile_reach + 1;
const ripple_sides = 8;

fn shower(w: Weather, s: Shower, eye: V, fog: *const vision.Vision, area: *arena.Arena) void {
    const ground = area.groundMap();
    const col: i32 = @intFromFloat(@floor(eye.x / tile_size));
    const row: i32 = @intFromFloat(@floor(eye.z / tile_size));
    const strength = w.rain();
    const lull = s.gust * (0.5 + 0.5 * @sin(w.age * gust_rate + std.math.tau * unit(w.seed +% 31)));
    const density = s.density * (1 - lull);
    const hx = area.halfX();
    const hz = area.halfZ();
    for (0..tile_span) |j| for (0..tile_span) |i| {
        const cx = col + @as(i32, @intCast(i)) - tile_reach;
        const cz = row + @as(i32, @intCast(j)) - tile_reach;
        const tile = w.seed +% (@as(u32, @bitCast(cx)) *% 73856093) +% (@as(u32, @bitCast(cz)) *% 19349663);
        const clock = w.age * s.fall + unit(tile);
        const event = tile +% (@as(u32, @intFromFloat(clock)) *% seed_step);
        if (unit(event +% 3) > density) continue;
        const x = tile_size * (@as(f32, @floatFromInt(cx)) + unit(event +% 5));
        const z = tile_size * (@as(f32, @floatFromInt(cz)) + unit(event +% 9));
        if (@abs(x) >= hx or @abs(z) >= hz) continue;
        const p = v(x, arena.floor_y + ground.top(x, z) + 0.018, z);
        const t = clock - @floor(clock);
        if (t >= ripple_end) continue;
        const opacity = strength * fog.groundVisibility(p);
        if (opacity < 0.02) continue;
        if (t < fall_end) {
            const height = (fall_end - t) * 7;
            const slant = s.slant;
            const length = s.streak + 0.20 * unit(event +% 13);
            const head = v(x - height * slant, p.y + height, z);
            const tail = v(head.x - length * slant, head.y + length, z);
            const color = fx.particleColor(tint(174, 194, 202, 76 * opacity), 1 - t / fall_end);
            gl.rlBegin(gl.rl_quads);
            gl.rlColor4ub(color.r, color.g, color.b, color.a);
            gl.rlVertex3f(head.x - 0.025, head.y, z);
            gl.rlVertex3f(head.x + 0.025, head.y, z);
            gl.rlColor4ub(color.r, color.g, color.b, color.a / 4);
            gl.rlVertex3f(tail.x + 0.015, tail.y, z);
            gl.rlVertex3f(tail.x - 0.015, tail.y, z);
            gl.rlEnd();
        } else {
            const age = (t - fall_end) / (ripple_end - fall_end);
            const wet = ground.wet(x, z);
            if (!wet and unit(event +% 11) > 0.28) continue;
            const radius = s.ripple * (if (wet) 0.035 + 0.14 * age else 0.055 + 0.035 * age);
            const color = if (wet) tint(195, 212, 209, 147 * opacity * (1 - age)) else tint(42, 54, 54, 115 * opacity * (1 - age));
            const inner = @max(0, radius - 0.026);
            const depth: f32 = if (wet) ripple_depth else 1;
            const outer_ring = paper.ringFrom(ripple_sides, p, radius, depth * radius, 0);
            const inner_ring = paper.ringFrom(ripple_sides, p, inner, depth * inner, 0);
            for (0..ripple_sides) |k| {
                const n = (k + 1) % ripple_sides;
                if (wet) {
                    rl.drawTriangle3D(outer_ring[k], inner_ring[k], outer_ring[n], color);
                    rl.drawTriangle3D(outer_ring[n], inner_ring[k], inner_ring[n], color);
                } else rl.drawTriangle3D(p, outer_ring[k], outer_ring[n], color);
            }
            if (wet and age < splash_end) {
                const h = 0.12 * melee.arch(age / splash_end);
                const droplet = fx.particleColor(color, 1 - age / splash_end);
                rl.drawLine3D(v(x, p.y + h, z), v(x + 0.012, p.y + h + 0.035, z), droplet);
            }
        }
    };
}

fn beamVertex(p: V, alpha: f32) void {
    gl.rlColor4ub(255, 228, 170, @intFromFloat(alpha));
    gl.rlVertex3f(p.x, p.y, p.z);
}

fn beams(w: Weather, sun: V, day: f32, area: *arena.Arena) void {
    const b = vary(Beams, beam_bounds, w.seed);
    const alpha = b.brightness * day * w.envelope();
    if (alpha < 1) return;
    const axis = rl.math.vector3Normalize(v(sun.x * 0.32, sun.y + 0.55, sun.z * 0.32));
    gl.rlBegin(gl.rl_quads);
    defer gl.rlEnd();
    for (0..@min(max_beams, @as(usize, @intFromFloat(b.count)))) |i| {
        const n = w.seed +% @as(u32, @intCast(i)) *% 23;
        const x = w.anchor.x + (unit(n) - 0.5) * b.spread + b.drift * w.age;
        const z = w.anchor.z + (unit(n +% 1) - 0.5) * 9;
        const foot = v(x, arena.floor_y + area.groundMap().top(x, z), z);
        const width = 0.32 + 0.55 * unit(n +% 7);
        const levels = [_]f32{ 0, 1.2, 8 };
        for (0..2) |band| for (0..2) |half| {
            for ([_][2]usize{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }) |corner| {
                const lane = half + corner[0];
                const level = band + corner[1];
                const d = levels[level];
                var p = paper.along(foot, axis, d);
                p.x += (@as(f32, @floatFromInt(lane)) - 1) * width * (1 - 0.055 * d);
                beamVertex(p, if (lane == 1 and level == 1) alpha else 0);
            }
        };
    }
}

pub fn flyover(w: Weather) [flyover_slots]?BirdPose {
    var poses: [flyover_slots]?BirdPose = @splat(null);
    if (w.phase != .birds) return poses;
    const t = w.age / w.duration;
    const f = vary(Flock, flock_bounds, w.seed);
    const direction: f32 = if (unit(w.seed) < 0.5) -1 else 1;
    const count = 1 + @as(usize, @intFromFloat(flyover_slots * unit(w.seed +% 3)));
    for (0..count) |i| {
        const n: f32 = @floatFromInt(i);
        const x = w.anchor.x + direction * (f.crossing * (t - 0.5) - 0.67 * n);
        const height = f.height + 0.2 * n;
        const z = w.anchor.z + height * 0.9 - 3.4 + f.drift * t + 0.48 * n;
        const y = w.anchor.y + height;
        const slot: u32 = @intCast(i);
        poses[i] = .{
            .pos = v(x, y, z),
            .yaw = std.math.atan2(direction * f.crossing, f.drift),
            .scale = std.math.lerp(flyer_scale[0], flyer_scale[1], unit(w.seed +% 37 +% slot)),
            .shade = bird.brightness(unit(w.seed +% 31 +% slot)),
            .spread = 1,
            .flap = @sin(w.age * f.flap + n) * @max(0, @sin(w.age * f.flap * 0.14 + n)),
        };
    }
    return poses;
}

pub fn draw(w: Weather, pos: V, fog: *const vision.Vision, sun: V, elevation: f32, area: *arena.Arena) void {
    if (w.rainfall()) |s| return shower(w, s, pos, fog, area);
    if (w.phase == .clearing) beams(w, sun, std.math.clamp(elevation * 3, 0, 1), area);
}

test "showers clear before birds and vary across cycles" {
    var w = Weather.showers(13);
    var moderate: usize = 0;
    var light: usize = 0;
    for (0..100) |_| {
        const previous = w.phase;
        w.advance(w.duration - w.age, v(1, 2, 3));
        try std.testing.expectEqual(v(1, 2, 3), w.anchor);
        if (w.phase == .moderate) moderate += 1;
        if (w.phase == .light) light += 1;
        if (w.phase == .birds) try std.testing.expect(previous == .clearing);
        if (w.phase == .clearing) try std.testing.expect(previous == .light or previous == .moderate);
        w.advance(w.duration / 2, w.anchor);
        try std.testing.expectEqual(w.phase == .light or w.phase == .moderate, w.rain() > 0);
    }
    try std.testing.expect(moderate > 0 and moderate < light);
}

fn expectSpread(comptime T: type, bounds: [2]T) !void {
    inline for (std.meta.fields(T)) |field| {
        const lo = @field(bounds[0], field.name);
        const hi = @field(bounds[1], field.name);
        var least = hi;
        var most = lo;
        for (0..64) |seed| {
            const value = @field(vary(T, bounds, @as(u32, @intCast(seed)) *% seed_step), field.name);
            try std.testing.expect(value >= @min(lo, hi) and value <= @max(lo, hi));
            least = @min(least, value);
            most = @max(most, value);
        }
        try std.testing.expect(most - least >= 0.75 * (hi - lo));
    }
}

test "spells draw every trait of their rain, beams and flock across its whole range" {
    for (std.enums.values(Phase)) |phase| if (showerBounds(phase)) |bounds| try expectSpread(Shower, bounds);
    try expectSpread(Beams, beam_bounds);
    try expectSpread(Flock, flock_bounds);
}

test "flyover birds vary in size within a flock" {
    var least: f32 = 1;
    var most: f32 = 0;
    var mixed = false;
    for (0..64) |s| {
        const w = Weather{ .phase = .birds, .age = 5, .duration = 10, .seed = @as(u32, @intCast(s)) *% seed_step };
        var first: ?f32 = null;
        for (flyover(w)) |optional| if (optional) |pose| {
            try std.testing.expect(pose.scale >= flyer_scale[0] and pose.scale <= flyer_scale[1]);
            least = @min(least, pose.scale);
            most = @max(most, pose.scale);
            if (first) |scale| mixed = mixed or @abs(scale - pose.scale) > 0.05 else first = pose.scale;
        };
    }
    try std.testing.expect(mixed and most - least >= 0.75 * (flyer_scale[1] - flyer_scale[0]));
}

test "a full cycle of weather takes several minutes" {
    var w = Weather.showers(5);
    var since: f32 = 0;
    var cycles: usize = 0;
    for (0..200) |_| {
        since += w.duration - w.age;
        w.advance(w.duration - w.age, v(0, 0, 0));
        if (w.phase != .light) continue;
        try std.testing.expect(since >= 4 * 60);
        since = 0;
        cycles += 1;
    }
    try std.testing.expect(cycles > 10);
}
