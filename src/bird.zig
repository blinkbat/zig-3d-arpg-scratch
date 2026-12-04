const std = @import("std");
const rl = @import("raylib");
const paper = @import("paper.zig");
const world = @import("world.zig");
const arena = @import("arena.zig");
const calc = @import("calc.zig");
const wardrobe = @import("wardrobe.zig");
const melee = @import("melee.zig");
const V = rl.Vector3;
const v = V.init;
const plumage = @import("wardrobe.zig").Part.plumage.pigment();
const orange = 0xe6a054;
const escape_time = 4.5;

pub fn brightness(sample: f32) f32 {
    return std.math.lerp(@as(f32, 0.84), 1.03, sample);
}

pub const Bird = struct {
    pos: V,
    yaw: f32,
    scale: f32,
    phase: f32,
    shade: f32,
    departure_yaw: f32 = 0,
    flight: ?f32 = null,
    fitting: wardrobe.Fitting = .{},

    pub fn spawn(p: world.Placement, fitting: wardrobe.Fitting) Bird {
        var random = std.Random.DefaultPrng.init(p.seed ^ @as(u64, @bitCast([2]f32{ p.x, p.z })));
        const phase = calc.between(random.random(), 0, 24);
        return .{ .pos = v(p.x, arena.floor_y + p.lift, p.z), .yaw = std.math.degreesToRadians(@rem(p.yaw, 360)), .scale = p.scale, .phase = phase, .shade = brightness(random.random().float(f32)), .fitting = fitting };
    }

    pub fn update(b: *Bird, player: V, dt: f32, area: *arena.Arena) void {
        if (b.flight == null) {
            const delta = b.pos.subtract(player);
            if (delta.lengthSqr() > 3.2 * 3.2) return;
            b.departure_yaw = if (calc.distSquaredXZ(b.pos, player) > 0.001)
                std.math.atan2(delta.x, delta.z)
            else
                b.yaw;
            b.flight = 0;
        }
        const t = b.flight.?;
        if (t >= escape_time) return;
        b.flight = t + dt;
        const stride = @min(5.8, 0.45 + 6 * t) * dt;
        const turn = std.math.atan2(@sin(b.departure_yaw - b.yaw), @cos(b.departure_yaw - b.yaw));
        b.yaw += std.math.clamp(turn, -12 * dt, 12 * dt);
        const x = b.pos.x + @sin(b.departure_yaw) * stride;
        const z = b.pos.z + @cos(b.departure_yaw) * stride;
        b.pos.y += (2.2 + 1.4 * @exp(-2 * t)) * dt;
        if (b.pos.y >= area.floorAt(x, z)) {
            b.pos.x = x;
            b.pos.z = z;
        }
    }

    pub fn pose(b: Bird, time: f32) ?Pose {
        const t = time + b.phase;
        if (b.flight) |age| {
            if (age >= escape_time) return null;
            return .{ .pos = b.pos, .yaw = b.yaw, .scale = b.scale, .shade = b.shade, .spread = @min(1, age * 7), .flap = @sin(age * 17 + 0.18), .fitting = b.fitting };
        }
        const step = @max(0, @sin(t * 1.43));
        const shift = step * step * @sin(t * 5.2);
        const peck = @max(0, @sin(t * 1.43 + std.math.pi)) * @max(0, @cos(t * 6.1));
        return .{ .pos = b.pos, .yaw = b.yaw + 0.24 * shift, .scale = b.scale, .shade = b.shade, .peck = peck, .shift = shift, .fitting = b.fitting };
    }
};

test "a bird starts at its wrapped map heading even after many revolutions" {
    for ([_]f32{ 360_000_032, -360_000_032 }) |yaw| {
        const bird = Bird.spawn(.{ .kind = .bird, .x = 0, .z = 0, .yaw = yaw }, .{});
        try std.testing.expectEqual(std.math.degreesToRadians(@as(f32, if (yaw > 0) 32 else -32)), bird.yaw);
    }
}

test "a placed bird shifts and pecks, then climbs away once startled" {
    const tick = @import("game.zig").tick;
    const area = try arena.testArena();
    defer area.destroy();
    var bird = Bird.spawn(.{ .kind = .bird, .x = 1, .z = 1, .yaw = 90, .seed = 17 }, .{});
    const perch = bird.pos;
    const perched_shade = bird.pose(0).?.shade;
    try std.testing.expect(perched_shade >= 0.84 and perched_shade <= 1.03);
    var pecks: f32 = 0;
    var shifts: f32 = 0;
    for (0..900) |i| {
        bird.update(v(-8, 0, 1), tick, area);
        const pose = bird.pose(@as(f32, @floatFromInt(i)) * tick).?;
        pecks = @max(pecks, pose.peck);
        shifts = @max(shifts, @abs(pose.shift));
    }
    try std.testing.expect(pecks > 0.85 and shifts > 0.85);
    try std.testing.expectEqual(perch, bird.pos);
    bird.update(v(2, 0, 1), tick, area);
    for (0..120) |_| bird.update(v(-8, 0, 1), tick, area);
    try std.testing.expect(bird.pos.x < perch.x - 2 and bird.pos.y > perch.y + 2);
    try std.testing.expectEqual(@as(f32, 1), bird.pose(1).?.spread);
    try std.testing.expectEqual(perched_shade, bird.pose(1).?.shade);
    for (0..600) |_| bird.update(v(-8, 0, 1), tick, area);
    try std.testing.expect(bird.pose(6) == null);
}

pub const Pose = struct {
    pos: V,
    yaw: f32,
    scale: f32 = 1,
    shade: f32 = 1,
    peck: f32 = 0,
    shift: f32 = 0,
    spread: f32 = 0,
    flap: f32 = 0,
    fitting: wardrobe.Fitting = .{},

    const Map = struct {
        pose: Pose,
        turn: melee.Rotation,
        pub const rod_sides = 4;

        pub fn point(m: Map, p: V) V {
            return m.pose.pos.add(m.turn.yaw(p).scale(m.pose.scale));
        }
    };
    const Pen = paper.Figure(Map);

    fn tinted(s: Pose, pigment: u24) u24 {
        const c = paper.tint(@import("wardrobe.zig").hexColor(pigment, 255), s.shade);
        return (@as(u24, c.r) << 16) | (@as(u24, c.g) << 8) | c.b;
    }

    fn oval(p: Pen, center: V, radii: V, color: u24) void {
        const bottom = center.subtract(v(0, radii.y, 0));
        const top = center.add(v(0, radii.y, 0));
        const low = paper.ring(7, center.subtract(v(0, radii.y * 0.34, 0)), radii.x * 0.88, radii.z * 0.91);
        const high = paper.ring(7, center.add(v(0, radii.y * 0.4, 0)), radii.x, radii.z);
        paper.strip(p, &low, &high, top, color);
        p.fan(bottom, &low, color);
    }

    fn still(s: Pose) Pose {
        return .{ .pos = s.pos, .yaw = s.yaw, .scale = s.scale, .shade = s.shade, .fitting = s.fitting };
    }

    pub fn append(s: Pose, mesh: *paper.Mesh) void {
        const p = Pen{ .mesh = mesh, .map = .{ .pose = s, .turn = .of(s.yaw) }, .fitting = s.fitting };
        const feathers = p.painted(.plumage);
        const coat = s.tinted(plumage);
        const bill_color = s.tinted(orange);
        const body = v(0.037 * s.shift, 0.34 + 0.025 * @abs(s.shift), 0);
        oval(feathers, body, v(0.185, 0.17, 0.34), coat);
        const neck = body.add(v(0, 0.07, 0.18));
        const angle = 1.65 * s.peck + 0.27 * s.spread;
        const up = v(0, @cos(angle), @sin(angle));
        const forward = v(0, -@sin(angle), @cos(angle));
        const head = neck.add(up.scale(0.17)).add(forward.scale(0.09));
        feathers.rod(neck, head, 0.13, 0.105, coat);
        oval(feathers, head, v(0.122, 0.13, 0.15), coat);
        const bill = head.add(forward.scale(0.10)).subtract(up.scale(0.016));
        p.rod(bill, bill.add(forward.scale(0.19)).subtract(up.scale(0.035)), 0.058, 0.008, bill_color);
        for ([_]f32{ -1, 1 }) |side| {
            oval(p, head.add(v(side * 0.108, 0, 0)).add(forward.scale(0.045)), v(0.019, 0.02, 0.021), s.tinted(0x302d29));
            const ankle = v(side * 0.086, 0.027 + 0.07 * @max(0, side * s.shift) + 0.12 * s.spread, 0.05 * side * s.shift - 0.17 * s.spread);
            p.rod(body.add(v(side * 0.08, -0.12, 0)), ankle, 0.022, 0.016, bill_color);
            for ([_]f32{ -1, 0, 1 }) |toe| p.rod(ankle, ankle.add(v(0.039 * toe, -0.016, 0.082)), 0.014, 0.004, bill_color);

            const root = body.add(v(side * 0.12, 0.07, 0.18));
            const joint = body.add(v(side * (0.215 + 0.24 * s.spread), 0.09 + 0.21 * s.flap * s.spread, -0.02 + 0.12 * s.spread));
            const tip = body.add(v(side * (0.12 + 0.67 * s.spread), 0.04 + 0.51 * s.flap * s.spread, -0.45 + 0.25 * s.spread));
            const trailing = body.add(v(side * (0.19 + 0.21 * s.spread), -0.035 + 0.19 * s.flap * s.spread, -0.25));
            const ridge = joint.add(v(0, 0.055, -0.08));
            const rim = [_]V{ root, joint, tip, trailing };
            feathers.fan(ridge, &rim, coat);
            feathers.fan(root.subtract(v(0, 0.045, 0)), &rim, s.tinted(0xe1ded6));
        }
        feathers.rod(body.add(v(0, 0.012, -0.21)), body.add(v(0, 0.095, -0.55)), 0.105, 0.022, coat);
    }
};

fn nextBand(poses: *[]const ?Pose) ?u8 {
    while (poses.len > 0) {
        const head = poses.*[0];
        poses.* = poses.*[1..];
        if (head) |bird| return bird.fitting.band(.plumage);
    }
    return null;
}

fn sameLayout(a: []const ?Pose, b: []const ?Pose) bool {
    var left = a;
    var right = b;
    while (nextBand(&left)) |band| if (band != nextBand(&right)) return false;
    return nextBand(&right) == null;
}

pub fn appendFlock(poses: []const ?Pose, previous: ?[]const ?Pose, mesh: *paper.Mesh) void {
    for (poses) |optional| if (optional) |pose| pose.append(mesh);
    const key = paper.Mesh.LayoutKey{ .shape = .flock };
    if (previous) |prior| if (sameLayout(prior, poses) and mesh.drapeCached(key)) return;
    const rest = paper.restLayout();
    for (poses) |optional| if (optional) |pose| pose.still().append(rest);
    mesh.cacheDrape(key);
}

test "texture rides with a bird's wings and neck as it flaps and pecks" {
    var still = paper.Mesh{};
    defer still.deinit();
    var moving = paper.Mesh{};
    defer moving.deinit();
    const perched = Pose{ .pos = v(0, 0, 0), .yaw = 0.4 };
    appendFlock(&.{perched}, null, still.start());
    appendFlock(&.{Pose{ .pos = perched.pos, .yaw = perched.yaw, .peck = 0.7, .shift = 0.5, .spread = 1, .flap = 0.8 }}, null, moving.start());
    try paper.expectPaintedOn(still.vertices.items, moving.vertices.items);
}

test "flock rest UVs follow visible plumage bands through animation and slot changes" {
    const plain = Pose{ .pos = v(0, 0, 0), .yaw = 0.4 };
    var cut = plain;
    cut.fitting.cuts[0] = 3;
    var flying = plain;
    flying.spread = 1;
    flying.flap = 0.7;
    flying.pos = v(3, 2, -1);
    const frames = [_][3]?Pose{
        .{ plain, null, cut },
        .{ null, flying, cut },
        .{ cut, null, flying },
        .{ null, cut, null },
        .{ null, null, null },
        .{ flying, null, null },
    };
    var mesh = paper.Mesh{};
    defer mesh.deinit();
    var fresh = paper.Mesh{};
    defer fresh.deinit();
    var previous: ?[]const ?Pose = null;
    for (&frames, 0..) |*frame, i| {
        const scratch = paper.restLayout();
        appendFlock(frame, previous, mesh.start());
        if (i == 1) try std.testing.expectEqual(@as(usize, 0), scratch.vertices.items.len);
        appendFlock(frame, null, fresh.start());
        try std.testing.expectEqualSlices(paper.Vertex, fresh.vertices.items, mesh.vertices.items);
        previous = frame;
    }
}
