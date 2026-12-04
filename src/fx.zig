const std = @import("std");
const rl = @import("raylib");
const arena = @import("arena.zig");
const calc = @import("calc.zig");
const V = rl.Vector3;
const v = V.init;
const zero = v(0, 0, 0);

pub const Kind = enum { blood, spark, dust, ember, heal, goo, spore, bubble, ichor, membrane, mud };

pub fn particleColor(base: rl.Color, remaining: f32) rl.Color {
    const life = std.math.clamp(remaining, 0, 1);
    var color = base;
    inline for (.{ "r", "g", "b" }, .{ 0.55, 0.66, 0.80 }, .{ 255, 248, 237 }) |channel, cool, light| {
        const value: f32 = @floatFromInt(@field(base, channel));
        const lit = std.math.lerp(value * cool, value, life);
        @field(color, channel) = @intFromFloat(std.math.lerp(lit, @as(f32, light), 0.36 * life * life));
    }
    color.a = @intFromFloat(@as(f32, @floatFromInt(base.a)) * calc.ease(life, 0, 0.48));
    return color;
}

const Range = [2]f32;
const Style = struct {
    life: Range = .{ 0.35, 0.68 },
    height: Range = .{ 0.48, 0.98 },
    size: Range = .{ 0.05, 0.115 },
    gravity: f32,
    drifts: bool = false,
    rise_cap: ?f32 = null,
    fluid: ?Stain.Fluid = null,
    // Bounces once off the floor, keeping these fractions of its vertical and ground speed.
    bounce: ?struct { up: f32, keep: f32 } = null,
};

const styles = std.EnumArray(Kind, Style).init(.{
    .blood = .{ .size = .{ 0.03, 0.06 }, .gravity = 14, .fluid = .blood },
    .spark = .{ .size = .{ 0.035, 0.085 }, .gravity = 14, .bounce = .{ .up = 0.38, .keep = 0.58 } },
    .dust = .{ .life = .{ 0.14, 0.31 }, .height = .{ 0.04, 0.16 }, .gravity = 7 },
    .ember = .{ .gravity = 2 },
    .heal = .{ .gravity = 2 },
    .goo = .{ .life = .{ 0.5, 0.9 }, .size = .{ 0.05, 0.105 }, .gravity = 11, .fluid = .goo },
    .spore = .{ .life = .{ 1.4, 2.6 }, .height = .{ 0.3, 0.75 }, .size = .{ 0.018, 0.034 }, .gravity = -0.35, .drifts = true, .rise_cap = 0.45 },
    .bubble = .{ .life = .{ 0.6, 1.0 }, .height = .{ 0.3, 1.2 }, .size = .{ 0.03, 0.055 }, .gravity = -1.6, .drifts = true },
    .ichor = .{ .gravity = 11, .fluid = .ichor },
    .membrane = .{ .gravity = 10 },
    .mud = .{ .size = .{ 0.045, 0.1 }, .gravity = 15, .fluid = .mud },
});

pub fn fluidKind(fluid: Stain.Fluid) Kind {
    return switch (fluid) {
        inline else => |f| @field(Kind, @tagName(f)),
    };
}

comptime {
    for (std.enums.values(Stain.Fluid)) |fluid| {
        if (styles.get(fluidKind(fluid)).fluid != fluid) @compileError("fluid particle does not stain its own fluid");
    }
}

pub const Particle = struct {
    pos: V = zero,
    velocity: V = zero,
    size: f32 = 0,
    life: f32 = 0,
    max_life: f32 = 1,
    kind: Kind = .dust,
    bounced: bool = false,

    pub fn visualLife(p: Particle, area: *arena.Arena) f32 {
        const remaining = p.life / p.max_life;
        if (p.velocity.y >= 0 or (styles.get(p.kind).bounce != null and !p.bounced) or area.floorClearance(p.pos) <= 0) return remaining;
        const above = p.pos.y - area.floorAt(p.pos.x, p.pos.z);
        if (above < 0) return remaining;
        return @min(remaining, above / (-p.velocity.y * 0.16));
    }
};

test "the floor catches particles above solid ground and lets off-edge sparks and blood fall" {
    const area = try arena.testArena();
    defer area.destroy();
    var e = Effects{};
    const sample = Particle{ .kind = .spark, .pos = v(area.halfX() - 0.12, 0.014, 0), .velocity = v(0, -5, 0), .life = 1, .size = 0.08 };
    e.particles[0] = sample;
    e.particles[1] = sample;
    e.particles[1].pos.x = area.halfX() + 0.12;
    e.particles[2] = sample;
    e.particles[2].kind = .blood;
    e.particles[3] = e.particles[2];
    e.particles[3].pos.x = area.halfX() + 0.12;
    e.update(0.02, area);
    try std.testing.expect(e.particles[0].bounced and e.particles[0].velocity.y > 0);
    try std.testing.expect(!e.particles[1].bounced and e.particles[1].pos.y < arena.floor_y);
    try std.testing.expectEqual(@as(usize, 1), e.next_stain);
    try std.testing.expect(e.particles[3].life > 0 and e.particles[3].pos.y < arena.floor_y);
    try std.testing.expect(e.stains[0].pos.y > arena.floor_y and e.stains[0].size * e.stains[0].stretch <= 0.121);
}

pub const Stain = struct {
    pub const lifetime: f32 = 15;
    pub const Fluid = enum { blood, goo, ichor, mud };
    fluid: Fluid = .blood,
    life: f32 = 0,
    pos: V = zero,
    size: f32 = 0,
    angle: f32 = 0,
    stretch: f32 = 1,
    shade: f32 = 0,

    pub fn opacity(s: Stain) f32 {
        return 0.72 * calc.ease(s.life / lifetime, 0, 1);
    }
};

pub const Effects = struct {
    particles: [160]Particle = @splat(.{}),
    stains: [96]Stain = @splat(.{}),
    next_particle: usize = 0,
    next_stain: usize = 0,
    prng: std.Random.DefaultPrng = std.Random.DefaultPrng.init(0xC1D3),

    fn between(e: *Effects, lo: f32, hi: f32) f32 {
        return calc.between(e.prng.random(), lo, hi);
    }

    fn push(e: *Effects, particle: Particle) void {
        e.particles[e.next_particle] = particle;
        e.next_particle = (e.next_particle + 1) % e.particles.len;
    }

    pub fn drip(e: *Effects, pos: V, height: f32, fluid: Stain.Fluid) void {
        const swell = e.between(0, 1);
        const life: f32 = 1.3;
        e.push(.{
            .kind = fluidKind(fluid), .pos = v(pos.x + e.between(-0.16, 0.16), pos.y + height - e.between(0, 0.08), pos.z + e.between(-0.16, 0.16)),
            .velocity = v(e.between(-0.12, 0.12), -e.between(0.02, 0.45), e.between(-0.12, 0.12)),
            .size = if (fluid == .mud) 0.055 + 0.035 * swell else 0.018 + 0.06 * swell * swell * swell, .life = life, .max_life = life,
        });
    }

    pub fn rupture(e: *Effects, origin: V) void {
        const phase = e.between(0, std.math.tau);
        const center_y = origin.y + @import("bloat.zig").burst_height;
        for (0..30) |i| {
            const skin = i % 3 == 0;
            const a = phase + @as(f32, @floatFromInt(i)) * @import("paper.zig").golden_angle + e.between(-0.14, 0.14);
            const speed = e.between(1.6, if (skin) 3.6 else 5.2);
            const y = e.between(-0.32, 0.38);
            const rim = @sqrt(0.22 - y * y);
            const life = e.between(0.65, 1.15);
            e.push(.{
                .kind = if (skin) .membrane else .ichor,
                .pos = v(origin.x + rim * @cos(a), center_y + y, origin.z + rim * @sin(a)),
                .velocity = v(speed * @cos(a), 4 * y + e.between(0.2, 2.1), speed * @sin(a)),
                .size = if (skin) e.between(0.11, 0.20) else e.between(0.025, 0.07),
                .life = life,
                .max_life = life,
            });
        }
    }

    pub fn burst(e: *Effects, kind: Kind, origin: V, direction: V, count: usize, power: f32) void {
        e.burstScaled(kind, origin, direction, count, power, 1);
    }

    pub fn burstScaled(e: *Effects, kind: Kind, origin: V, direction: V, count: usize, power: f32, size_scale: f32) void {
        const style = styles.get(kind);
        const pieces = if (kind == .goo) count - count / 2 else count;
        for (0..pieces) |_| {
            const angle = e.between(0, std.math.tau);
            const spread = e.between(0.3, 2.3) * power;
            const forward = e.between(0.4, 3.3) * power;
            const duration = e.between(style.life[0], style.life[1]);
            const height = e.between(style.height[0], style.height[1]);
            e.push(.{
                .pos = v(origin.x + e.between(-0.08, 0.08), origin.y + height, origin.z + e.between(-0.08, 0.08)),
                .velocity = v(@sin(angle) * spread + direction.x * forward, e.between(0.8, 3.5) * power, @cos(angle) * spread + direction.z * forward),
                .size = size_scale * e.between(style.size[0], style.size[1]),
                .life = duration,
                .max_life = duration,
                .kind = kind,
            });
        }
    }

    pub fn stain(e: *Effects, pos: V, direction: V, size: f32, fluid: Stain.Fluid, area: *arena.Arena) void {
        const clearance = area.floorClearance(pos);
        if (clearance <= 0) return;
        const stretch = e.between(1.1, 2.0);
        const fitted = @min(size, clearance / stretch);
        const level = area.rise(pos.x, pos.z);
        if (!area.groundMap().supportsStain(pos.x, pos.z, fitted * stretch, level)) return;
        e.stains[e.next_stain] = .{
            .fluid = fluid,
            .life = Stain.lifetime,
            .pos = v(pos.x, arena.floor_y + level + 0.004, pos.z),
            .size = fitted,
            .angle = std.math.atan2(direction.x, direction.z) + e.between(-0.3, 0.3),
            .stretch = stretch,
            .shade = e.between(0, 1),
        };
        e.next_stain = (e.next_stain + 1) % e.stains.len;
    }

    pub fn update(e: *Effects, dt: f32, area: *arena.Arena) void {
        for (&e.stains) |*s| s.life = @max(0, s.life - dt);
        for (&e.particles) |*p| {
            if (p.life <= 0) continue;
            p.life = @max(0, p.life - dt);
            const style = styles.get(p.kind);
            p.velocity.y -= style.gravity * dt;
            if (style.drifts) {
                const keep = 1 / (1 + 3.5 * dt);
                p.velocity.x *= keep;
                p.velocity.z *= keep;
                if (style.rise_cap) |cap| p.velocity.y = @min(p.velocity.y, cap);
            }
            const old = p.pos;
            p.pos.x += p.velocity.x * dt;
            p.pos.y += p.velocity.y * dt;
            p.pos.z += p.velocity.z * dt;
            const floor = area.floorAt(p.pos.x, p.pos.z);
            if (p.pos.y > floor) continue;
            const start_floor = area.floorAt(old.x, old.z);
            if (old.y < start_floor) continue;
            const contact = floorContact(old, p.pos, start_floor, floor, area);
            if (area.floorClearance(contact) < 0) continue;
            const surface = area.floorAt(contact.x, contact.z);
            if (contact.y < surface - 0.002) {
                p.life = 0;
                continue;
            }
            p.pos = contact;
            p.pos.y = surface;
            if (style.fluid) |fluid| {
                e.stain(p.pos, p.velocity, p.size, fluid, area);
                p.life = 0;
            } else if (style.bounce != null and !p.bounced) {
                const b = style.bounce.?;
                p.bounced = true;
                const g = area.groundMap();
                const slope_speed = if (g.surfaceCell(contact.x, contact.z)) |i|
                    g.cells[i].gx * p.velocity.x + g.cells[i].gz * p.velocity.z
                else
                    0;
                p.velocity.y = b.keep * slope_speed + b.up * (slope_speed - p.velocity.y);
                p.velocity.x *= b.keep;
                p.velocity.z *= b.keep;
            } else p.life = 0;
        }
    }
};

fn floorContact(from: V, to: V, start_floor: f32, end_floor: f32, area: *arena.Arena) V {
    const lerp = rl.math.vector3Lerp;
    if (start_floor == end_floor) {
        const fall = from.y - to.y;
        return lerp(from, to, if (fall > 0) (from.y - start_floor) / fall else 0);
    }
    var lo: f32 = 0;
    var hi: f32 = 1;
    for (0..12) |_| {
        const mid = (lo + hi) * 0.5;
        const p = lerp(from, to, mid);
        if (p.y > area.floorAt(p.x, p.z)) lo = mid else hi = mid;
    }
    return lerp(from, to, hi);
}

test "an uphill spark bounces where its flight meets the ramp" {
    const area = try arena.testArena();
    defer area.destroy();
    const maps = @import("world.zig");
    var w = try maps.loadBundled(maps.terrain_fixture);
    defer w.deinit();
    try area.loadEditor(&w);
    var e = Effects{};
    const base = area.floorAt(6, 2);
    const start = v(6, base + 0.01, 2);
    e.particles[0] = .{ .kind = .spark, .pos = start, .velocity = v(0, -0.5, 3), .life = 1 };
    e.particles[1] = .{ .kind = .spark, .pos = start, .velocity = v(0, 0.8, 3), .life = 1 };
    e.update(0.02, area);
    const spark = e.particles[0];
    try std.testing.expect(spark.bounced);
    try std.testing.expect(spark.pos.z > start.z and spark.pos.z < start.z + 0.06);
    try std.testing.expectApproxEqAbs(area.floorAt(spark.pos.x, spark.pos.z), spark.pos.y, 0.0001);
    try std.testing.expectApproxEqAbs(start.y - (spark.pos.z - start.z) * 0.78 / 3, spark.pos.y, 0.0001);
    try std.testing.expect(e.particles[1].bounced);
    e.update(0.02, area);
    try std.testing.expect(e.particles[1].life > 0);
    const rising = e.particles[1].pos;
    try std.testing.expect(rising.y > area.floorAt(rising.x, rising.z));
}

test "a slam stain needs support inside its footprint at a faceted pit" {
    const area = try arena.testArena();
    defer area.destroy();
    var map = @import("world.zig").World{};
    const pit = @import("terrain.zig").cellAt(0.25, 0.25).?;
    map.terrain.levels[pit] = -1;
    try area.loadEditor(&map);
    try std.testing.expect(area.groundMap().corners[pit] != 0);
    try std.testing.expect(area.rise(0.25, 0.25) < area.rise(-0.03, -0.03));
    var e = Effects{};
    const center = v(-0.03, 0, -0.03);
    e.stain(center, zero, @import("golem.zig").fist_radius * 1.6, .mud, area);
    try std.testing.expectEqual(@as(usize, 0), e.next_stain);
    e.stain(center, zero, 0.02, .mud, area);
    try std.testing.expectEqual(@as(usize, 1), e.next_stain);
}

test "floor stains fade gradually and reused slots start fresh" {
    const area = try arena.testArena();
    defer area.destroy();
    var e = Effects{};
    e.stain(zero, v(1, 0, 0), 0.06, .blood, area);
    const initial = e.stains[0].opacity();
    try std.testing.expect(initial > 0);
    e.update(Stain.lifetime / 2, area);
    try std.testing.expectApproxEqAbs(initial / 2, e.stains[0].opacity(), 0.0001);
    e.update(Stain.lifetime, area);
    try std.testing.expectEqual(@as(f32, 0), e.stains[0].opacity());
    for (0..e.stains.len) |_| e.stain(zero, v(1, 0, 0), 0.06, .blood, area);
    try std.testing.expectEqual(initial, e.stains[0].opacity());
}

test "particles sample the rim at the instant they cross the floor" {
    const area = try arena.testArena();
    defer area.destroy();
    var e = Effects{};
    for ([_]f32{ 1, -1 }, 0..) |sign, i| {
        e.particles[i] = .{
            .kind = .blood,
            .pos = v(area.halfX() - sign * 0.015, arena.floor_y + 0.001, 0),
            .velocity = v(sign * 4, -1, 0),
            .life = 1,
            .size = 0.08,
        };
    }
    e.update(@import("game.zig").tick, area);
    try std.testing.expectEqual(@as(usize, 1), e.next_stain);
    try std.testing.expectEqual(@as(f32, 0), e.particles[0].life);
    try std.testing.expect(e.stains[0].pos.x < area.halfX() and e.particles[1].pos.y < arena.floor_y);
}
