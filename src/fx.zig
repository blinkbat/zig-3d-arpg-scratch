const std = @import("std");
const rl = @import("raylib");
const arena = @import("arena.zig");
const V = rl.Vector3;
const v = V.init;
const zero = v(0, 0, 0);

pub const Kind = enum { blood, spark, dust, ember, heal, goo, spore, bubble, ichor };

const Range = [2]f32;
const Style = struct {
    life: Range = .{ 0.35, 0.68 },
    height: Range = .{ 0.48, 0.98 },
    size: Range = .{ 0.05, 0.115 },
    gravity: f32,
    // Drifting motes shed their launch speed quickly.
    drifts: bool = false,
    rise_cap: ?f32 = null,
    fluid: ?Stain.Fluid = null,
};

const styles = std.EnumArray(Kind, Style).init(.{
    .blood = .{ .size = .{ 0.03, 0.06 }, .gravity = 14, .fluid = .blood },
    .spark = .{ .size = .{ 0.035, 0.085 }, .gravity = 14 },
    .dust = .{ .life = .{ 0.14, 0.31 }, .height = .{ 0.04, 0.16 }, .gravity = 7 },
    .ember = .{ .gravity = 2 },
    .heal = .{ .gravity = 2 },
    .goo = .{ .life = .{ 0.5, 0.9 }, .size = .{ 0.04, 0.085 }, .gravity = 11, .fluid = .goo },
    .spore = .{ .life = .{ 1.4, 2.6 }, .height = .{ 0.3, 0.75 }, .size = .{ 0.018, 0.034 }, .gravity = -0.35, .drifts = true, .rise_cap = 0.45 },
    .bubble = .{ .life = .{ 0.6, 1.0 }, .height = .{ 0.3, 1.2 }, .size = .{ 0.03, 0.055 }, .gravity = -1.6, .drifts = true },
    .ichor = .{ .gravity = 11, .fluid = .ichor },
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
};

test "the floor catches particles above solid ground and lets off-edge sparks and blood fall" {
    var e = Effects{};
    const sample = Particle{ .kind = .spark, .pos = v(arena.apothem - 0.12, 0.014, 0), .velocity = v(0, -5, 0), .life = 1, .size = 0.08 };
    e.particles[0] = sample;
    e.particles[1] = sample;
    e.particles[1].pos.x = arena.apothem + 0.12;
    e.particles[2] = sample;
    e.particles[2].kind = .blood;
    e.particles[3] = e.particles[2];
    e.particles[3].pos.x = arena.apothem + 0.12;
    e.update(0.02);
    try std.testing.expect(e.particles[0].bounced and e.particles[0].velocity.y > 0);
    try std.testing.expect(!e.particles[1].bounced and e.particles[1].pos.y < arena.floor_y);
    try std.testing.expectEqual(@as(usize, 1), e.next_stain);
    try std.testing.expect(e.particles[3].life > 0 and e.particles[3].pos.y < arena.floor_y);
    try std.testing.expect(e.stains[0].pos.y > arena.floor_y and e.stains[0].size * e.stains[0].stretch <= 0.121);
}

pub const Stain = struct {
    pub const lifetime: f32 = 15;
    pub const Fluid = enum { blood, goo, ichor };
    fluid: Fluid = .blood,
    life: f32 = 0,
    pos: V = zero,
    size: f32 = 0,
    angle: f32 = 0,
    stretch: f32 = 1,
    shade: f32 = 0,

    pub fn opacity(s: Stain) f32 {
        return 0.72 * arena.ease(s.life / lifetime, 0, 1);
    }
};

pub const Effects = struct {
    particles: [160]Particle = @splat(.{}),
    stains: [96]Stain = @splat(.{}),
    next_particle: usize = 0,
    next_stain: usize = 0,
    prng: std.Random.DefaultPrng = std.Random.DefaultPrng.init(0xC1D3),

    fn between(e: *Effects, lo: f32, hi: f32) f32 {
        return lo + (hi - lo) * e.prng.random().float(f32);
    }

    // Mostly small beads with the odd fat glob, each shaken loose at its own speed.
    pub fn drip(e: *Effects, pos: V, height: f32) void {
        const swell = e.between(0, 1);
        e.particles[e.next_particle] = .{
            .kind = .ichor, .pos = v(pos.x + e.between(-0.16, 0.16), pos.y + height - e.between(0, 0.08), pos.z + e.between(-0.16, 0.16)),
            .velocity = v(e.between(-0.12, 0.12), -e.between(0.02, 0.45), e.between(-0.12, 0.12)),
            .size = 0.018 + 0.06 * swell * swell * swell, .life = 1.3, .max_life = 1.3,
        };
        e.next_particle = (e.next_particle + 1) % e.particles.len;
    }

    pub fn burst(e: *Effects, kind: Kind, origin: V, direction: V, count: usize, power: f32) void {
        const style = styles.get(kind);
        for (0..count) |_| {
            const angle = e.between(0, std.math.tau);
            const spread = e.between(0.3, 2.3) * power;
            const forward = e.between(0.4, 3.3) * power;
            const duration = e.between(style.life[0], style.life[1]);
            const height = e.between(style.height[0], style.height[1]);
            e.particles[e.next_particle] = .{
                .pos = v(origin.x + e.between(-0.08, 0.08), origin.y + height, origin.z + e.between(-0.08, 0.08)),
                .velocity = v(@sin(angle) * spread + direction.x * forward, e.between(0.8, 3.5) * power, @cos(angle) * spread + direction.z * forward),
                .size = e.between(style.size[0], style.size[1]),
                .life = duration,
                .max_life = duration,
                .kind = kind,
            };
            e.next_particle = (e.next_particle + 1) % e.particles.len;
        }
    }

    pub fn stain(e: *Effects, pos: V, direction: V, size: f32, fluid: Stain.Fluid) void {
        const clearance = arena.floorClearance(pos);
        if (clearance <= 0) return;
        const stretch = e.between(1.1, 2.0);
        e.stains[e.next_stain] = .{
            .fluid = fluid,
            .life = Stain.lifetime,
            .pos = v(pos.x, arena.floor_y + 0.004, pos.z),
            .size = @min(size, clearance / stretch),
            .angle = std.math.atan2(direction.x, direction.z) + e.between(-0.3, 0.3),
            .stretch = stretch,
            .shade = e.between(0, 1),
        };
        e.next_stain = (e.next_stain + 1) % e.stains.len;
    }

    pub fn update(e: *Effects, dt: f32) void {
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
            if (p.pos.y > arena.floor_y or old.y < arena.floor_y) continue;
            const fall = old.y - p.pos.y;
            const contact = rl.math.vector3Lerp(old, p.pos, if (fall > 0) (old.y - arena.floor_y) / fall else 0);
            if (arena.floorClearance(contact) < 0) continue;
            p.pos = contact;
            p.pos.y = arena.floor_y;
            if (style.fluid) |fluid| {
                e.stain(p.pos, p.velocity, p.size, fluid);
                p.life = 0;
            } else if (p.kind == .spark and !p.bounced) {
                p.bounced = true;
                p.velocity.y *= -0.38;
                p.velocity.x *= 0.58;
                p.velocity.z *= 0.58;
            } else p.life = 0;
        }
    }
};

test "floor stains fade gradually and reused slots start fresh" {
    var e = Effects{};
    e.stain(zero, v(1, 0, 0), 0.06, .blood);
    const initial = e.stains[0].opacity();
    try std.testing.expect(initial > 0);
    e.update(Stain.lifetime / 2);
    try std.testing.expectApproxEqAbs(initial / 2, e.stains[0].opacity(), 0.0001);
    e.update(Stain.lifetime);
    try std.testing.expectEqual(@as(f32, 0), e.stains[0].opacity());
    for (0..e.stains.len) |_| e.stain(zero, v(1, 0, 0), 0.06, .blood);
    try std.testing.expectEqual(initial, e.stains[0].opacity());
}

test "particles sample the rim at the instant they cross the floor" {
    var e = Effects{};
    for ([_]f32{ 1, -1 }, 0..) |sign, i| {
        e.particles[i] = .{
            .kind = .blood,
            .pos = v(arena.apothem - sign * 0.015, arena.floor_y + 0.001, 0),
            .velocity = v(sign * 4, -1, 0),
            .life = 1,
            .size = 0.08,
        };
    }
    e.update(1.0 / 120.0);
    try std.testing.expectEqual(@as(usize, 1), e.next_stain);
    try std.testing.expectEqual(@as(f32, 0), e.particles[0].life);
    try std.testing.expect(e.stains[0].pos.x < arena.apothem and e.particles[1].pos.y < arena.floor_y);
}
