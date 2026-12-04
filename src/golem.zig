const arena = @import("arena.zig");
const calc = @import("calc.zig");
const std = @import("std");
const rl = @import("raylib");
const paper = @import("paper.zig");
const melee = @import("melee.zig");
const motion = @import("hero_motion.zig");
const game = @import("game.zig");
const Part = @import("wardrobe.zig").Part;
const V = rl.Vector3;
const v = V.init;
const vm = rl.math;
const tau = std.math.tau;
const along = paper.along;
const Rotation = melee.Rotation;

const hip_x: f32 = 0.25;
const stance_x: f32 = 0.29;
const thigh: f32 = 0.45;
const shin: f32 = 0.43;
const leg_length = thigh + shin;
const ankle_y: f32 = 0.14;
const hip_y = ankle_y + 0.95 * leg_length;
const upper_arm: f32 = 0.44;
const forearm: f32 = 0.42;
const pillar_socket = v(-0.74, 1.8, 0);
const arm_socket = v(0.62, 1.5, 0.04);
const rest_hand = v(0.98, 0.86, 0.18);
const rest_swing: f32 = -0.3;
const rest_rise: f32 = -1.27;
const rest_length: f32 = 1.36;
pub const scale: f32 = 1.34;
pub const wave_rate: f32 = 3.4;
const knuckle: f32 = 0.40;
pub const fist_radius = knuckle * scale;
pub const height = 2.4 * scale;
pub const marks = paper.Marks{ .bar = 2.75 * scale, .lock = 1.55 * scale };

const mud = Part.mud.pigment();
const mud_dark = 0x5d4a39;
const mud_light = 0x8c7560;
const drip = Part.drips.pigment();
const sclera = 0xf1ebdd;
const pupil = 0x1b1512;
const ink = 0x2a201a;
const maw = 0x24130f;
const tooth = 0xe6dcc4;
const mouth_rest: f32 = 0.05;
const mouth_bared: f32 = 0.08;
const mouth_agape: f32 = 0.22;
const fang_share: f32 = 0.6;
const tell_glow = paper.tell_glow;

fn planted(phase: f32) bool {
    return motion.stride(phase + 0.001, 0).hip < motion.stride(phase, 0).hip;
}

fn reachAhead(phase: f32) f32 {
    const a = motion.stride(phase, 0);
    return thigh * @sin(a.hip) + shin * @sin(a.hip - a.knee);
}

const stance: struct { start: f32, span: f32 } = blk: {
    @setEvalBranchQuota(400_000);
    const samples = 480;
    var first: ?f32 = null;
    var span: f32 = 0;
    for (0..samples) |k| {
        const phase = @as(f32, @floatFromInt(k)) / samples;
        if (!planted(phase)) {
            if (first != null) break;
            continue;
        }
        if (first == null) first = phase;
        span = phase - first.?;
    }
    break :blk .{ .start = first.?, .span = span };
};

// Ground covered per gait cycle: the planted foot's backward sweep over the stance.
const cycle_length = (reachAhead(stance.start) - reachAhead(stance.start + stance.span)) / stance.span;

fn plantedAhead(phase: f32) f32 {
    const into = @mod(phase - stance.start, 1);
    return reachAhead(stance.start) - cycle_length * into;
}

const step_clearance: f32 = 0.14;

fn swingLift(phase: f32) f32 {
    const into = @mod(phase - stance.start, 1);
    if (into <= stance.span) return 0;
    return step_clearance * melee.arch((into - stance.span) / (1 - stance.span));
}

const weak_side: f32 = 1;
const hobble: f32 = 0.4;
const hobble_dip: f32 = 0.07;
const hobble_lean: f32 = 0.1;
const weak_stance_mid = stance.start + stance.span / 2 + (if (weak_side > 0) 0 else 0.5);

fn hobbled(cycle: f32) f32 {
    return cycle + hobble / tau * @sin(tau * (cycle - weak_stance_mid));
}

// Stride radians per second at `speed`.
pub fn cadence(speed: f32) f32 {
    return tau * speed / (cycle_length * scale);
}

pub const Pose = struct {
    pos: V,
    face: V = v(0, 0, 1),
    stride: f32 = 0,
    pace: f32 = 0,
    pivot: f32 = 0,
    twist: f32 = 0,
    roll: f32 = 0,
    hop: f32 = 0,
    tilt: f32 = 0,
    drop: f32 = 0,
    // The right foot leads and the left trails by this share of a planted step.
    brace: f32 = 0,
    // The pillar arm from its shoulder: yaw toward the right, rise above level, and length.
    swing: f32 = rest_swing,
    rise: f32 = rest_rise,
    length: f32 = rest_length,
    // The short arm's hand, in torso space.
    hand: V = rest_hand,
    wave: f32 = 0,
    // 1 with teeth bared through a blow; 1 with the jaw dropped and eye shut when hit.
    grit: f32 = 0,
    wince: f32 = 0,
    fitting: @import("wardrobe.zig").Fitting = .{},

    fn gape(p: Pose) f32 {
        return std.math.lerp(std.math.lerp(mouth_rest, mouth_bared, p.grit), mouth_agape, p.wince);
    }

    fn cycle(p: Pose) f32 {
        return p.stride / tau;
    }

    fn gait(p: Pose) f32 {
        return hobbled(p.cycle());
    }

    // The body lurches ahead of its steady position as the gait hurries, so planted feet hold still.
    fn surge(p: Pose) f32 {
        return p.pace * cycle_length * (p.gait() - p.cycle());
    }

    fn favor(p: Pose) f32 {
        return p.pace * @max(0, @cos(tau * (p.gait() - weak_stance_mid)));
    }

    fn bob(p: Pose) f32 {
        return -0.035 * @cos(2 * tau * p.gait()) * p.pace - hobble_dip * p.favor() - p.drop;
    }

    fn torso(p: Pose, a: V) V {
        return Map.init(&p).torso(a);
    }

    fn shoulder(p: Pose) V {
        return p.torso(pillar_socket);
    }

    fn reach(p: Pose) V {
        const level = @cos(p.rise) * p.length;
        const relative = p.swing - p.pivot;
        return v(@sin(relative) * level, @sin(p.rise) * p.length, @cos(relative) * level);
    }

    pub fn fist(p: Pose) V {
        return vm.vector3Add(p.shoulder(), p.reach());
    }

    pub fn worldFist(p: Pose) V {
        return p.world(p.fist());
    }

    // Sets the pillar so its fist rests at `target`, in body space.
    fn aim(p: *Pose, target: V) void {
        const r = vm.vector3Subtract(target, p.shoulder());
        p.length = vm.vector3Length(r);
        p.swing = p.pivot + std.math.atan2(r.x, r.z);
        p.rise = std.math.atan2(r.y, calc.lengthXZ(r));
    }

    fn world(p: Pose, a: V) V {
        return Map.init(&p).world(a);
    }

    pub fn bounds(p: Pose) paper.Bounds {
        const core = v(0, 1.25, 0);
        return .{ .center = p.world(core), .radius = scale * @max(1.85, vm.vector3Distance(core, p.fist()) + knuckle + 0.15) };
    }
};

const animated = .{ "pivot", "twist", "tilt", "roll", "drop", "brace", "swing", "rise", "length" };

fn mix(a: Pose, b: Pose, u: f32) Pose {
    var out = a;
    inline for (animated) |name| @field(out, name) = std.math.lerp(@field(a, name), @field(b, name), u);
    out.hand = vm.vector3Lerp(a.hand, b.hand, u);
    return out;
}


const Blow = game.GolemBlow;

fn cocked(base: Pose, blow: Blow) Pose {
    var p = base;
    switch (blow) {
        .whack => {
            p.hand = v(0.95, 1.85, -0.36);
            p.twist = 0.42;
            p.roll = -0.24;
            p.tilt = -0.16;
            p.brace = 0.5;
        },
        .sweep => {
            p.swing = -2.75;
            p.rise = -0.5;
            p.length = 2.12;
            p.twist = -0.5;
            p.roll = 0.32;
            p.tilt = -0.13;
            p.drop = 0.06;
            p.brace = 0.85;
        },
        .slam => {
            p.swing = 0.12;
            p.rise = 1.85;
            p.length = 2.05;
            p.twist = 0.16;
            p.roll = -0.27;
            p.tilt = -0.27;
            p.drop = 0.04;
            p.brace = 0.65;
        },
    }
    return p;
}

// Where the slam's fist comes down: its lane's far end, short of an opponent standing at the reach.
pub fn slamLanding() V {
    return v(0, knuckle, (game.golem_blows.get(.slam).reach - fist_radius - arena.actor_radius) / scale);
}

fn struck(base: Pose, blow: Blow) Pose {
    var p = base;
    switch (blow) {
        .whack => {
            p.hand = v(0.18, 1.05, 1.08);
            p.twist = -0.36;
            p.roll = 0.20;
            p.rise = -0.79;
            p.tilt = 0.31;
            p.drop = 0.05;
            p.brace = 0.5;
        },
        .sweep => {
            p.pivot = 2.65;
            p.swing = 2.75;
            p.rise = -0.55;
            p.length = 2.12;
            p.twist = 0.55;
            p.roll = -0.33;
            p.tilt = 0.22;
            p.drop = 0.06;
            p.brace = 0.85;
        },
        .slam => {
            p.twist = -0.1;
            p.roll = 0.32;
            p.tilt = 0.48;
            p.drop = 0.13;
            p.brace = 0.65;
            p.aim(slamLanding());
        },
    }
    return p;
}

pub fn of(foe: game.Foe, time: f32) Pose {
    var base = Pose{ .pos = foe.pos, .face = foe.face, .stride = foe.stride, .pace = foe.pace, .wave = time * wave_rate, .fitting = foe.fitting };
    const swing = @cos(tau * base.gait()) * foe.pace;
    base.rise += 0.14 * swing;
    base.hand.z -= 0.16 * swing;
    base.twist = 0.05 * @sin(tau * base.gait()) * foe.pace;
    const blow = foe.golemBlow().?;
    var pose = switch (foe.state) {
        .windup => blk: {
            const t = foe.attackProgress();
            const hold = game.golemCommit(blow);
            const cock: f32 = if (foe.return_sweep) 1 else calc.ease(t, 0, hold - 0.1);
            const set = if (foe.return_sweep) struck(base, blow) else mix(base, cocked(base, blow), cock);
            const end = if (foe.return_sweep) cocked(base, blow) else struck(base, blow);
            var impact = mix(set, end, melee.plunge(t, hold));
            const flight = game.golemFlight(blow, t);
            impact.hop = game.golem_moves.get(blow).hop * 4 * flight * (1 - flight);
            impact.grit = cock;
            break :blk impact;
        },
        .recover => blk: {
            const u = 1 - foe.recoverProgress();
            const end = if (foe.return_sweep) cocked(base, blow) else struck(base, blow);
            const settle = calc.ease(u, if (blow == .slam) 0.3 else 0.15, 1);
            var p = mix(end, base, settle);
            p.grit = 1 - settle;
            if (blow == .slam) p.aim(vm.vector3Lerp(slamLanding(), base.fist(), calc.ease(u, 0.4, 1)));
            break :blk p;
        },
        .stagger, .parried => blk: {
            var p = base;
            p.tilt = -0.2;
            p.twist = 0.12;
            p.rise = -0.9;
            p.hand = v(0.9, 1.3, -0.05);
            break :blk p;
        },
        .idle, .chase, .crouch, .dash, .fallen => base,
    };
    pose.wince = foe.wince();
    if (pose.fist().y < knuckle + 0.035 and blow != .slam and (foe.state == .windup or foe.state == .recover))
        pose.rise = std.math.asin(std.math.clamp((knuckle + 0.035 - pose.shoulder().y) / pose.length, -1, 1));
    return pose;
}

const Space = enum { body, torso };

const Map = struct {
    pose: *const Pose,
    space: Space = .torso,
    pivot: Rotation,
    twist: Rotation,
    tilt: Rotation,
    roll: Rotation,
    surge: f32,
    bob: f32,

    pub const rod_sides = 6;

    fn init(p: *const Pose) Map {
        return .{
            .pose = p, .pivot = .of(p.pivot), .twist = .of(p.twist), .tilt = .of(p.tilt),
            .roll = .of(p.roll - weak_side * hobble_lean * p.favor()), .surge = p.surge(), .bob = p.bob(),
        };
    }

    fn torso(m: Map, a: V) V {
        const p = m.pose;
        const band = a.y - hip_y;
        const weight = std.math.clamp(band / 0.95, 0, 1);
        const ripple = @sin(p.wave - band * 3.4);
        const swell = 1 + 0.055 * ripple * weight;
        var soft = v(a.x * swell + 0.048 * ripple * weight, a.y, a.z / swell);
        soft.y += 0.038 * @cos(p.wave - band * 3.4) * weight;
        var q = m.roll.rollAbout(m.tilt.pitchAbout(m.twist.yaw(soft), hip_y), hip_y);
        q.x += p.roll * 0.42;
        q.z += p.tilt * 0.48;
        q.y += m.bob;
        return q;
    }

    fn world(m: Map, a: V) V {
        const p = m.pose;
        return melee.bodyPoint(p.pos, p.face, 0, 0, vm.vector3Scale(m.pivot.yaw(v(a.x, a.y + p.hop, a.z + m.surge)), scale));
    }

    pub fn point(m: Map, a: V) V {
        return m.world(if (m.space == .torso) m.torso(a) else a);
    }
};

const Paper = paper.Figure(Map);

fn in(p: Paper, space: Space) Paper {
    var q = p;
    q.map.space = space;
    return q;
}

// A smooth swell over a direction, so lumps hold still as the figure moves.
fn lump(d: V, seed: f32) f32 {
    return 1 + 0.075 * @sin(5.1 * d.x + seed) * @cos(4.3 * d.y - 1.7 * seed) + 0.055 * @sin(6.7 * d.z + 2.3 * seed);
}

const Frame = paper.Frame;

fn frameAlong(axis: V) Frame {
    const z = vm.vector3Normalize(axis);
    const x = paper.orthogonal(v(1, 0, 0), z);
    return .{ .x = x, .y = vm.vector3CrossProduct(z, x), .z = z };
}

const level_frame = Frame{ .x = v(1, 0, 0), .y = v(0, 1, 0), .z = v(0, 0, 1) };

fn blob(p: Paper, center: V, f: Frame, radii: V, seed: f32, color: u24, shade: u24) void {
    const sides = 7;
    const bands = 4;
    var previous: [sides]V = undefined;
    const bottom = along(center, f.y, -radii.y * lump(vm.vector3Negate(f.y), seed));
    for (1..bands) |row| {
        const phi = @as(f32, @floatFromInt(row)) * std.math.pi / bands;
        var ring: [sides]V = undefined;
        for (&ring, 0..) |*point, i| {
            const a = (@as(f32, @floatFromInt(i)) + 0.5 * @as(f32, @floatFromInt(row % 2))) * tau / sides;
            const d = v(@sin(phi) * @cos(a), -@cos(phi), @sin(phi) * @sin(a));
            const k = lump(d, seed);
            point.* = f.at(center).point(vm.vector3Scale(vm.vector3Multiply(radii, d), k));
        }
        if (row == 1) p.fan(bottom, &ring, shade) else p.join(&previous, &ring, if (row == 2) shade else color);
        previous = ring;
    }
    p.fan(along(center, f.y, radii.y * lump(f.y, seed)), &previous, color);
}

// A point on a blob's surface along local direction `d`, lifted a little so ink sits proud of the facets.
fn onBlob(center: V, f: Frame, radii: V, seed: f32, d: V) V {
    const n = vm.vector3Normalize(d);
    const k = 1.07 * lump(n, seed);
    return f.at(center).point(vm.vector3Scale(vm.vector3Multiply(radii, n), k));
}

const LimbDrip = struct { station: usize, vertex: usize, length: f32, width: f32 };

fn limb(p: Paper, points: []const V, radii: []const f32, seed: f32, color: u24, drop: LimbDrip) void {
    const sides = 7;
    var previous: [sides]V = undefined;
    for (points, radii, 0..) |center, radius, j| {
        const ahead = points[@min(j + 1, points.len - 1)];
        const behind = points[if (j == 0) 0 else j - 1];
        const f = frameAlong(vm.vector3Subtract(ahead, behind));
        var ring: [sides]V = undefined;
        for (&ring, 0..) |*point, i| {
            const a = @as(f32, @floatFromInt(i)) * tau / sides;
            const k = radius * lump(v(@cos(a), @sin(a), @as(f32, @floatFromInt(j)) * 0.7), seed);
            point.* = along(along(center, f.x, k * @cos(a)), f.y, k * @sin(a));
        }
        if (j == drop.station) dribble(p, vm.vector3Lerp(ring[drop.vertex], center, 0.12), drop.length, drop.width);
        if (j == 0) p.fan(center, &ring, color) else p.join(&previous, &ring, color);
        previous = ring;
    }
    p.fan(points[points.len - 1], &previous, color);
}

fn dribble(p: Paper, root: V, length: f32, width: f32) void {
    const at = if (p.map.space == .torso) p.map.pose.torso(root) else root;
    const wet = in(p, .body).painted(.drips);
    const pulse = @sin(p.map.pose.wave + at.y * 3 + at.x * 4);
    const hang = length * (1.65 + 0.16 * pulse);
    const neck = paper.ring(5, v(at.x, at.y - hang * 0.53, at.z), width * 0.64, width * 0.72);
    const end = v(at.x + width * 0.32, at.y - hang * 0.84, at.z + width * 0.2);
    const bead = paper.ring(5, end, width * 1.24, width * 1.2);
    wet.join(&paper.ring(5, at, width * 1.65, width * 1.5), &neck, drip);
    wet.join(&neck, &bead, drip);
    wet.fan(v(end.x, at.y - hang, end.z), &bead, drip);
}

fn stroke(p: Paper, points: []const V, width: f32) void {
    const pen = p.plain();
    for (points[0 .. points.len - 1], points[1..]) |a, b| {
        const d = vm.vector3Normalize(v(b.y - a.y, a.x - b.x, 0));
        pen.quad(along(a, d, width), along(b, d, width), along(b, d, -width), along(a, d, -width), ink);
    }
}

const Leg = struct {
    hip: V,
    knee: V,
    ankle: V,
    pitch: f32,

    fn stations(l: Leg) [5]V {
        return .{ l.hip, vm.vector3Lerp(l.hip, l.knee, 0.5), l.knee, vm.vector3Lerp(l.knee, l.ankle, 0.5), l.ankle };
    }
};

fn leg(p: Pose, side: f32) Leg {
    const phase = p.gait() + (if (side > 0) @as(f32, 0) else 0.5);
    const a = motion.stride(phase, 0);
    const set = p.brace * (if (side > 0) @as(f32, 0.42) else -0.3);
    const flex = p.pace * a.hip + set;
    const hip = p.torso(v(side * hip_x, hip_y, 0));
    const bend = flex - p.pace * a.knee;
    var ankle = along(along(hip, v(0, -@cos(flex), @sin(flex)), thigh), v(0, -@cos(bend), @sin(bend)), shin);
    ankle.x = side * stance_x;
    ankle.z -= hip.z;
    if (planted(phase)) {
        ankle.y = ankle_y;
        ankle.z += p.pace * (plantedAhead(phase) - reachAhead(phase));
    } else ankle.y = std.math.lerp(ankle_y, @max(ankle_y + swingLift(phase), ankle.y), p.pace);
    const solved = paper.twoBone(hip, ankle, thigh, shin, v(0, 0, 1));
    return .{ .hip = hip, .knee = solved.middle, .ankle = solved.end, .pitch = p.pace * (a.foot + 0.18 * bend) };
}

const Build = struct { radii: [5]f32, foot: V };
const strong_leg = Build{ .radii = .{ 0.22, 0.21, 0.18, 0.175, 0.165 }, .foot = v(0.19, 0.1, 0.26) };
const scrawny_leg = Build{ .radii = .{ 0.13, 0.085, 0.112, 0.072, 0.08 }, .foot = v(0.11, 0.075, 0.2) };

fn legs(p: Paper) void {
    const body = in(p, .body);
    const skin = body.painted(.mud);
    for ([_]f32{ -1, 1 }) |side| {
        const l = leg(p.map.pose.*, side);
        const frame = if (side == weak_side) scrawny_leg else strong_leg;
        limb(skin, &l.stations(), &frame.radii, 3 + side, mud, .{ .station = 2, .vertex = if (side < 0) 3 else 0, .length = 0.11, .width = 0.029 });
        const turn = Rotation.of(-l.pitch);
        const foot = Frame{ .x = v(1, 0, 0), .y = turn.pitchAbout(v(0, 1, 0), 0), .z = turn.pitchAbout(v(0, 0, 1), 0) };
        blob(skin, along(along(l.ankle, foot.y, -0.033), foot.z, 0.08), foot, frame.foot, 5 + side, mud, mud_dark);
    }
}

const torso_levels = [_][5]f32{
    .{ 0.9, 0.36, 0.3, 0, -0.01 },
    .{ 1.1, 0.46, 0.36, 0.02, 0.01 },
    .{ 1.32, 0.53, 0.4, 0.03, 0.03 },
    .{ 1.52, 0.6, 0.42, 0, 0.03 },
    .{ 1.7, 0.56, 0.4, -0.04, 0.02 },
    .{ 1.86, 0.42, 0.32, -0.06, 0 },
};

const head_center = v(0.33, 2.01, 0.06);
const head_radii = v(0.40, 0.44, 0.36);
const head_seed: f32 = 1.3;
const mound_center = v(-0.58, 1.86, -0.02);

fn trunk(p: Paper) void {
    const skin = p.painted(.mud);
    const sides = 9;
    var previous: [sides]V = undefined;
    for (torso_levels, 0..) |level, j| {
        var ring: [sides]V = undefined;
        for (&ring, 0..) |*point, i| {
            const a = (@as(f32, @floatFromInt(i)) + 0.5 * @as(f32, @floatFromInt(j % 2))) * tau / sides;
            const k = lump(v(@cos(a), level[0], @sin(a)), 0.4);
            point.* = v(level[3] + level[1] * k * @cos(a), level[0], level[4] + level[2] * k * @sin(a));
        }
        if (j == 0) skin.fan(v(0, 0.84, 0), &ring, mud_dark) else skin.join(&previous, &ring, if (j == 1) mud_dark else mud);
        previous = ring;
    }
    skin.fan(v(-0.05, 1.92, 0), &previous, mud);
    blob(skin, head_center, level_frame, head_radii, head_seed, mud_light, mud);
    const shelf = paper.ring(7, v(-0.67, 2.18, -0.05), 0.32, 0.27);
    const ledge = paper.ring(7, v(-0.64, 2.06, -0.04), 0.42, 0.36);
    const under = paper.ring(7, v(-0.57, 1.72, -0.02), 0.38, 0.34);
    skin.fan(v(-0.73, 2.20, -0.04), &shelf, mud_light);
    skin.join(&shelf, &ledge, mud_light);
    skin.join(&ledge, &under, mud);
    skin.fan(mound_center, &under, mud_dark);
    blob(skin, v(0.58, 1.56, 0.03), level_frame, v(0.22, 0.2, 0.22), 4.1, mud, mud_dark);
    dribble(p, vm.vector3Lerp(under[2], mound_center, 0.12), 0.13, 0.036);
    dribble(p, vm.vector3Lerp(under[5], mound_center, 0.12), 0.09, 0.028);
}

fn face(p: Paper, glare: bool) void {
    const look = vm.vector3Normalize(v(0.15, 0.12, 1));
    const center = onBlob(head_center, level_frame, head_radii, head_seed, look);
    const normal = vm.vector3Normalize(v(look.x / head_radii.x, look.y / head_radii.y, look.z / head_radii.z));
    const across = vm.vector3Normalize(vm.vector3CrossProduct(v(0, 1, 0), normal));
    const up = vm.vector3CrossProduct(normal, across);
    const flat = p.plain();
    const outer = paper.section(10, along(center, normal, -0.095), across, up, 0.23, 0.205);
    const brow = paper.section(10, along(center, normal, 0.017), across, up, 0.154, 0.147);
    const white = paper.section(10, along(center, normal, -0.023), across, up, 0.105, 0.099);
    p.painted(.mud).join(&outer, &brow, mud);
    flat.join(&brow, &white, mud_dark);
    flat.fan(along(center, normal, -0.008), &white, sclera);
    const iris = along(along(center, normal, -0.005), across, -0.01);
    const ring = paper.section(8, iris, across, up, 0.055, 0.065);
    flat.banded(@import("wardrobe.zig").golem_iris_band).fan(along(iris, normal, 0.006), &ring, if (glare) tell_glow else pupil);
    const shine = paper.section(6, along(along(along(iris, normal, 0.01), across, 0.02), up, 0.025), across, up, 0.016, 0.016);
    flat.fan(along(along(along(iris, normal, 0.012), across, 0.02), up, 0.025), &shine, 0xffffff);
    const lid = paper.lid(10, along(center, normal, 0.016), across, up, 0.105, 0.099, p.map.pose.wince);
    flat.fan(lid.center, &lid.edge, mud_light);
    mouth(p);
}

const frown = [_][2]f32{ .{ 0.0, 1.71 }, .{ 0.02, 1.75 }, .{ 0.08, 1.78 }, .{ 0.15, 1.785 }, .{ 0.23, 1.74 }, .{ 0.3, 1.66 }, .{ 0.33, 1.58 } };

fn sag(i: f32) f32 {
    return melee.arch(i / (frown.len - 1));
}

const tooth_lift: f32 = 0.006;
const lip_lift: f32 = 0.012;

fn onTorso(a: V, lift: f32) V {
    return v(a.x, a.y, torsoFront(a.x, a.y) + lift);
}

const Mouth = struct { upper: [frown.len]V, lower: [frown.len]V };

fn mouthOf(pose: Pose) Mouth {
    var m: Mouth = undefined;
    for (&m.upper, &m.lower, frown, 0..) |*top, *bottom, xy, i| {
        top.* = v(xy[0], xy[1], 0);
        bottom.* = v(xy[0], xy[1] - pose.gape() * sag(@floatFromInt(i)), 0);
    }
    return m;
}

fn mouth(p: Paper) void {
    const flat = p.plain();
    const m = mouthOf(p.map.pose.*);
    const bite = fang_share * p.map.pose.gape() * p.map.pose.grit;
    for (0..frown.len - 1) |i| {
        flat.quad(onTorso(m.lower[i], 0), onTorso(m.lower[i + 1], 0), onTorso(m.upper[i + 1], 0), onTorso(m.upper[i], 0), maw);
        const mid = vm.vector3Lerp(m.upper[i], m.upper[i + 1], 0.5);
        const fang = v(mid.x, mid.y - bite * sag(@as(f32, @floatFromInt(i)) + 0.5), 0);
        flat.tri(onTorso(m.upper[i], tooth_lift), onTorso(fang, tooth_lift), onTorso(m.upper[i + 1], tooth_lift), tooth);
    }
    for (1..frown.len - 1) |i| {
        const left = vm.vector3Lerp(m.lower[i - 1], m.lower[i], 0.5);
        const right = vm.vector3Lerp(m.lower[i], m.lower[i + 1], 0.5);
        const fang = v(m.lower[i].x, m.lower[i].y + bite * sag(@floatFromInt(i)), 0);
        flat.tri(onTorso(left, tooth_lift), onTorso(right, tooth_lift), onTorso(fang, tooth_lift), tooth);
    }
    var upper: [frown.len]V = undefined;
    var lower: [frown.len]V = undefined;
    for (&upper, &lower, m.upper, m.lower) |*top, *bottom, a, b| {
        top.* = onTorso(a, lip_lift);
        bottom.* = onTorso(b, lip_lift);
    }
    stroke(p, &upper, 0.017);
    stroke(p, &lower, 0.017);
}

// The torso's front surface at (x, y), lifted so ink rides over its facets.
fn torsoFront(x: f32, y: f32) f32 {
    var i: usize = 0;
    while (i + 2 < torso_levels.len and torso_levels[i + 1][0] < y) i += 1;
    const a = torso_levels[i];
    const b = torso_levels[i + 1];
    const t = calc.ramp(y, a[0], b[0]);
    const rx = std.math.lerp(a[1], b[1], t);
    const rz = std.math.lerp(a[2], b[2], t);
    const cx = std.math.lerp(a[3], b[3], t);
    const cz = std.math.lerp(a[4], b[4], t);
    const u = std.math.clamp((x - cx) / rx, -0.95, 0.95);
    return cz + 1.12 * rz * @sqrt(1 - u * u);
}

fn shortArm(p: Paper) void {
    const pose = p.map.pose;
    const body = in(p, .body);
    const skin = body.painted(.mud);
    const shoulder = pose.torso(arm_socket);
    const solved = paper.twoBone(shoulder, pose.torso(pose.hand), upper_arm, forearm, v(0.6, -0.3, -0.75));
    const hand = solved.end;
    const elbow = solved.middle;
    const wrist = along(elbow, vm.vector3Normalize(vm.vector3Subtract(hand, elbow)), forearm - 0.08);
    limb(skin, &.{ shoulder, elbow, wrist }, &.{ 0.15, 0.13, 0.11 }, 6.2, mud, .{ .station = 1, .vertex = 4, .length = 0.08, .width = 0.026 });
    const grip = frameAlong(vm.vector3Subtract(hand, elbow));
    blob(skin, hand, grip, v(0.15, 0.15, 0.17), 7.4, mud, mud_dark);
    blob(skin, along(along(hand, grip.y, 0.1), grip.x, -0.08), grip, v(0.06, 0.06, 0.07), 8.1, mud, mud);
}

const Pillar = struct {
    points: [8]V,
    radii: [8]f32,
    palm: V,
    frame: Frame,
};

fn pillarShape(pose: Pose) Pillar {
    const root = pose.shoulder();
    const fist = pose.fist();
    const f = frameAlong(vm.vector3Subtract(fist, root));
    const stretch = std.math.clamp((pose.length - rest_length) / 2, 0, 1);
    const stations = [_]f32{ 0, 0.19, 0.36, 0.45, 0.55, 0.73, 0.88, 1 };
    const widths = [_]f32{ 0.34, 0.32, 0.26, 0.235, 0.255, 0.32, 0.335, 0.30 };
    const elbow = v(-0.42 + 0.047 * @sin(pose.wave - 2.5), 0.08 + 0.52 * stretch, -0.36);
    const palm = along(fist, f.x, 0.045);
    const wrist = along(palm, f.z, -0.19);
    var points: [stations.len]V = undefined;
    var radii: [stations.len]f32 = undefined;
    for (&points, &radii, stations, widths) |*point, *radius, t, w| {
        const fold = if (t <= 0.47) t / 0.47 else (1 - t) / 0.53;
        point.* = along(vm.vector3Lerp(root, wrist, t), elbow, fold);
        radius.* = w * (1 - 0.27 * stretch * fold);
    }
    return .{ .points = points, .radii = radii, .palm = palm, .frame = f };
}

const slam_margin: f32 = 0.12;

pub fn slamImpact(foe: game.Foe, time: f32, target: V, effects: *@import("fx.zig").Effects, area: *arena.Arena) bool {
    const pose = of(foe, time);
    const arm = pillarShape(pose);
    var hit = false;
    var previous = pose.world(arm.points[0]);
    for (arm.points[1..], 1..) |point, i| {
        const at = pose.world(point);
        const radius = arena.actor_radius + slam_margin + scale * @max(arm.radii[i - 1], arm.radii[i]) * 1.1;
        const nearest = calc.closestPointXZ(previous, at, target, 0, 1);
        hit = hit or calc.distSquaredXZ(nearest, target) <= radius * radius;
        const side: f32 = if (i % 2 == 0) 1 else -1;
        const outward = v(foe.face.z * side, 0, -foe.face.x * side);
        effects.burstScaled(.dust, v(at.x, area.rise(at.x, at.z), at.z), outward, 11, 1.2, 2.4);
        previous = at;
    }
    const fist = pose.world(pose.fist());
    const ground = v(fist.x, area.rise(fist.x, fist.z), fist.z);
    effects.burstScaled(.dust, ground, v(0, 0, 0), 48, 1.8, 3.2);
    effects.burst(.mud, ground, foe.face, 18, 1.25);
    effects.stain(ground, foe.face, fist_radius * 1.6, .mud, area);
    return hit or calc.distXZ(fist, target) <= fist_radius + arena.actor_radius + slam_margin;
}

fn pillar(p: Paper) void {
    const body = in(p, .body);
    const skin = body.painted(.mud);
    const arm = pillarShape(p.map.pose.*);
    const f = arm.frame;
    const palm = arm.palm;
    limb(skin, &arm.points, &arm.radii, 9.3, mud, .{ .station = 4, .vertex = 0, .length = 0.16, .width = 0.042 });
    const cuff = paper.section(7, along(palm, f.z, -0.27), f.x, f.y, 0.32, 0.27);
    const knuckles = paper.section(7, along(palm, f.z, 0.12), f.x, f.y, knuckle * 1.07, knuckle * 0.88);
    const end = paper.section(7, along(along(palm, f.z, 0.32), f.x, -0.05), f.x, f.y, knuckle * 0.83, knuckle * 0.67);
    skin.join(&cuff, &knuckles, mud);
    skin.join(&knuckles, &end, mud_light);
    skin.fan(along(palm, f.z, 0.37), &end, mud_dark);
}

fn emit(p: Paper, glare: bool) void {
    legs(p);
    trunk(p);
    face(p, glare and !p.flash);
    shortArm(p);
    pillar(p);
}

const rest_pose = Pose{ .pos = v(0, 0, 0) };

fn dress(pose: Pose, flash: bool, glare: bool, mesh: *paper.Mesh) void {
    emit(.{ .map = .init(&pose), .flash = flash, .mesh = mesh.start(), .fitting = pose.fitting }, glare);
    const key = paper.Mesh.LayoutKey{ .shape = .golem, .flash = flash, .fitting = pose.fitting };
    if (mesh.drapeCached(key)) return;
    emit(.{ .map = .init(&rest_pose), .flash = flash, .mesh = paper.restLayout(), .fitting = pose.fitting }, glare);
    mesh.cacheDrape(key);
}

pub fn build(pose: Pose, flash: bool, glare: bool, mesh: *paper.Mesh) !void {
    dress(pose, flash, glare, mesh);
    try mesh.upload();
}

fn vertices(pose: Pose, mesh: *paper.Mesh) []const paper.Vertex {
    dress(pose, false, false, mesh);
    return mesh.vertices.items;
}

test "rest UV reuse matches fresh emission across motion, cuts and flash" {
    var reused = paper.Mesh{};
    defer reused.deinit();
    var pose = rest_pose;
    for (0..6) |i| {
        pose.wave += 0.4;
        if (i == 2) pose.fitting.cuts[0] = 3;
        const flash = i == 3;
        const glare = i % 2 == 1;
        var fresh = paper.Mesh{};
        defer fresh.deinit();
        dress(pose, flash, glare, &fresh);
        const scratch = paper.restLayout();
        dress(pose, flash, glare, &reused);
        try std.testing.expectEqual(i == 1 or i == 5, scratch.vertices.items.len == 0);
        try std.testing.expect(!reused.drapeCached(.{ .shape = .bloat_core, .fitting = pose.fitting, .flash = flash }));
        try std.testing.expectEqualSlices(paper.Vertex, fresh.vertices.items, reused.vertices.items);
    }
}

fn golemAt(state: game.FoeState, blow: Blow, progress: f32) game.Foe {
    var foe = game.Foe.spawn(.golem, v(0, 0, 0));
    foe.state = state;
    foe.blow = @intFromEnum(blow);
    const b = foe.attack();
    foe.timer = if (state == .windup) (1 - progress) * b.tell else (1 - progress) * b.recover;
    return foe;
}

test "a planted foot holds still while the golem walks at its speed" {
    const t = game.tuning(.golem);
    var foe = game.Foe.spawn(.golem, v(0, 0, 0));
    foe.pace = 1;
    var slip: f32 = 0;
    var travel: f32 = 0;
    var last: [2]?V = .{ null, null };
    for (0..240) |_| {
        foe.stride += game.tick * t.cadence;
        foe.pos.z += t.speed * game.tick;
        const pose = of(foe, 0);
        for ([_]f32{ -1, 1 }, &last) |side, *previous| {
            const l = leg(pose, side);
            try std.testing.expectApproxEqAbs(thigh, vm.vector3Distance(l.hip, l.knee), 0.0005);
            try std.testing.expectApproxEqAbs(shin, vm.vector3Distance(l.knee, l.ankle), 0.0005);
            const foot = pose.world(l.ankle);
            const down = l.ankle.y <= ankle_y + 0.0001;
            if (down) if (previous.*) |before| {
                slip += vm.vector3Distance(before, foot);
                travel += t.speed * game.tick;
            };
            previous.* = if (down) foot else null;
        }
    }
    try std.testing.expect(travel > t.speed);
    try std.testing.expect(slip < 0.02 * travel);
}

test "texture rides with the golem's limbs instead of sliding over them" {
    var still = paper.Mesh{};
    defer still.deinit();
    var moving = paper.Mesh{};
    defer moving.deinit();
    var foe = golemAt(.windup, .sweep, 0.7);
    foe.stride = 2.1;
    foe.pace = 1;
    try paper.expectPaintedOn(vertices(rest_pose, &still), vertices(of(foe, 1.3), &moving));
}

test "the golem hobbles, hurrying off its scrawny leg and sinking onto it" {
    const t = game.tuning(.golem);
    var foe = game.Foe.spawn(.golem, v(0, 0, 0));
    foe.pace = 1;
    var planted_ticks: [2]f32 = .{ 0, 0 };
    var sink: [2]f32 = .{ 0, 0 };
    for (0..600) |_| {
        foe.stride += game.tick * t.cadence;
        foe.pos.z += t.speed * game.tick;
        const pose = of(foe, 0);
        for ([_]f32{ -1, 1 }, 0..) |side, i| {
            if (leg(pose, side).ankle.y > ankle_y + 0.0001 or leg(pose, -side).ankle.y <= ankle_y + 0.0001) continue;
            planted_ticks[i] += 1;
            sink[i] += pose.bob();
        }
    }
    const weak: usize = if (weak_side > 0) 1 else 0;
    try std.testing.expect(planted_ticks[weak] < 0.8 * planted_ticks[1 - weak]);
    try std.testing.expect(sink[weak] / planted_ticks[weak] < sink[1 - weak] / planted_ticks[1 - weak] - 0.5 * hobble_dip);
}

test "every vertex stays inside the bounds and above the ground through each blow" {
    var mesh = paper.Mesh{};
    defer mesh.deinit();
    for (std.enums.values(Blow)) |blow| for ([_]game.FoeState{ .windup, .recover }) |state| {
        for (0..41) |i| {
            const pose = of(golemAt(state, blow, @as(f32, @floatFromInt(i)) / 40), @as(f32, @floatFromInt(i)) * 0.41);
            const box = pose.bounds();
            for (vertices(pose, &mesh)) |vertex| {
                try std.testing.expect(box.contains(vertex.p));
                if (vertex.p.y <= -0.02) {
                    std.debug.print("buried {s} {s} {d} at {any}\n", .{ @tagName(blow), @tagName(state), i, vertex.p });
                    return error.BuriedVertex;
                }
            }
        }
    };
}

test "the slam's fist comes down on the ground at the far end of its lane" {
    const slam = game.golem_blows.get(.slam);
    const pose = of(golemAt(.windup, .slam, 1), 0);
    const fist = pose.world(pose.fist());
    const airborne = of(golemAt(.windup, .slam, game.golemCommit(.slam)), 0);
    try std.testing.expect(airborne.hop * scale > 0.23 and pose.hop < 0.001);
    try std.testing.expectApproxEqAbs(fist_radius, fist.y, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0), fist.x, 0.001);
    try std.testing.expectApproxEqAbs(slam.reach - fist_radius - arena.actor_radius, fist.z, 0.001);
    const raised = of(golemAt(.windup, .slam, 0.8), 0);
    try std.testing.expect(raised.world(raised.fist()).y > 4);
    const dragged = of(golemAt(.recover, .slam, 0.3), 0);
    try std.testing.expectApproxEqAbs(fist.z, dragged.world(dragged.fist()).z, 0.001);
}

test "the slam hits along the posed arm and kicks up dust even on a miss" {
    const area = try arena.testArena();
    defer area.destroy();
    var foe = golemAt(.recover, .slam, 0);
    foe.pos = v(2, 0, -1);
    for ([_]V{ v(0, 0, 1), v(1, 0, 0) }) |facing| {
        foe.face = facing;
        const pose = of(foe, 1.2);
        const arm = pillarShape(pose);
        var fx = @import("fx.zig").Effects{};
        for (arm.points) |point| try std.testing.expect(slamImpact(foe, 1.2, pose.world(point), &fx, area));
        try std.testing.expect(slamImpact(foe, 1.2, pose.world(pose.fist()), &fx, area));
        fx = .{};
        try std.testing.expect(!slamImpact(foe, 1.2, along(foe.pos, facing, -2), &fx, area));
        var dust: usize = 0;
        var splash: usize = 0;
        for (fx.particles[0..fx.next_particle]) |piece| {
            try std.testing.expect(piece.life > 0);
            dust += @intFromBool(piece.kind == .dust);
            splash += @intFromBool(piece.kind == .mud);
        }
        try std.testing.expect(dust >= 120 and splash > 0 and dust + splash == fx.next_particle);
    }
}

test "the sweep carries the fist across the front from the left at torso height" {
    const cocked_pose = of(golemAt(.windup, .sweep, game.golemCommit(.sweep)), 0);
    const swept = of(golemAt(.windup, .sweep, 1), 0);
    const from = cocked_pose.fist();
    const to = Rotation.of(swept.pivot).yaw(swept.fist());
    try std.testing.expect(from.x < -1 and from.z < 0);
    try std.testing.expect(to.z < 0 and swept.swing - cocked_pose.swing > 5.4);
    try std.testing.expect(to.y > 0.5 and to.y < 1.3);
}

test "the sweeping forearm clears the torso through both passes" {
    for ([_]bool{ false, true }) |reverse| {
        for (0..41) |i| {
            const t = std.math.lerp(game.golemCommit(.sweep), 1, @as(f32, @floatFromInt(i)) / 40);
            var foe = golemAt(.windup, .sweep, t);
            foe.return_sweep = reverse;
            const pose = of(foe, t * foe.attack().tell);
            const arm = pillarShape(pose);
            for (arm.points[3..], arm.radii[3..]) |point, radius| {
                const center = pose.torso(v(0, point.y, 0));
                try std.testing.expect(calc.distXZ(point, center) > 0.6 + radius);
            }
        }
    }
}

test "the golem's jaw hangs open, grits through a blow and drops agape with the eye shut when hit" {
    const rest = of(game.Foe.spawn(.golem, v(0, 0, 0)), 0);
    try std.testing.expect(rest.grit == 0 and rest.wince == 0 and rest.gape() > 0);
    for (std.enums.values(Blow)) |blow| {
        try std.testing.expectEqual(@as(f32, 1), of(golemAt(.windup, blow, game.golemCommit(blow)), 0).grit);
        try std.testing.expectEqual(@as(f32, 1), of(golemAt(.recover, blow, 0), 0).grit);
        try std.testing.expectEqual(@as(f32, 0), of(golemAt(.recover, blow, 1), 0).grit);
    }
    const hit = of(golemAt(.stagger, .whack, 0), 0);
    try std.testing.expectEqual(@as(f32, 1), hit.wince);
    const open = mouthOf(rest);
    const agape = mouthOf(hit);
    try std.testing.expect(agape.lower[3].y < open.lower[3].y - 0.1);
    try std.testing.expectEqual(open.upper, agape.upper);
    try std.testing.expect(2 * fang_share > 1);
    const shut = paper.lid(10, v(0, 0, 0), v(1, 0, 0), v(0, 1, 0), 0.105, 0.099, 1);
    try std.testing.expectEqual(paper.section(10, v(0, 0, 0), v(1, 0, 0), v(0, 1, 0), 0.105, 0.099), shut.edge);
    for (paper.lid(10, v(0, 0, 0), v(1, 0, 0), v(0, 1, 0), 0.105, 0.099, 0).edge) |point| try std.testing.expectEqual(@as(f32, 0.099), point.y);
}
