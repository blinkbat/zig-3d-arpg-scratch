const std = @import("std");
const rl = @import("raylib");
const arena = @import("arena.zig");
const calc = @import("calc.zig");
const V = rl.Vector3;
const v = V.init;
pub const light_start: f32 = 0.28;
pub const light_end: f32 = 0.56;
pub const light_recover: f32 = 0.62;
pub const heavy_start: f32 = 0.38;
pub const heavy_active_start: f32 = 0.47;
pub const heavy_end: f32 = 0.62;
pub const shoulder_y: f32 = 1.14;
const strike_shoulder_y: f32 = 1.1;
pub const blade_base_offset: f32 = 0.17;
pub const upper_arm_length: f32 = 0.261;
pub const forearm_length: f32 = 0.249;
pub const chest_pivot = v(0, 0.82, 0);
pub const pitch_pivot_y: f32 = 0.79;

pub fn shoulderSocket(side: f32) V {
    return v(side * 0.282, shoulder_y, 0);
}

pub const Stroke = struct {
    yaw: f32,
    pitch: f32,
    reach: f32,
    hand: ?V = null,
    roll: f32 = 0,
    twist: f32 = 0,
    bend: f32 = 0,
    tilt: f32 = 0,
    dip: f32 = 0,
    brace: f32 = 0,

    pub fn axis(s: Stroke) V {
        return v(@sin(s.yaw) * @cos(s.pitch), @sin(s.pitch), @cos(s.yaw) * @cos(s.pitch));
    }
    pub fn grip(s: Stroke) V {
        if (s.hand) |hand| return hand;
        const a = s.axis();
        return v(0.40 + 0.16 * a.x, 0.88 + 0.23 * a.y, 0.14 + 0.30 * a.z);
    }
    pub fn localEdge(s: Stroke, fraction: f32) V {
        return rl.math.vector3Add(s.grip(), rl.math.vector3Scale(s.axis(), blade_base_offset + s.reach * fraction));
    }
    pub fn edgeDirection(s: Stroke) V {
        const down = v(@sin(s.yaw) * @sin(s.pitch), -@cos(s.pitch), @cos(s.yaw) * @sin(s.pitch));
        const sideways = v(@cos(s.yaw), 0, -@sin(s.yaw));
        return rl.math.vector3Add(rl.math.vector3Scale(down, @cos(s.roll)), rl.math.vector3Scale(sideways, @sin(s.roll)));
    }
};

pub fn heroPose(hand: V, yaw: f32, pitch: f32, roll: f32) Stroke {
    return .{ .hand = hand, .yaw = yaw, .pitch = pitch, .roll = roll, .reach = 1.10 };
}

pub const carry = heroPose(v(0.39, 0.72, 0.14), 0.43, -0.39, 0);

pub fn blend(a: Stroke, b: Stroke, u: f32) Stroke {
    return heroPose(rl.math.vector3Lerp(a.grip(), b.grip(), u), std.math.lerp(a.yaw, b.yaw, u), std.math.lerp(a.pitch, b.pitch, u), std.math.lerp(a.roll, b.roll, u));
}

const ease = calc.ease;
const ramp = calc.ramp;

pub fn plunge(t: f32, from: f32) f32 {
    const u = ramp(t, from, 1);
    return u * u;
}

const rad = std.math.degreesToRadians;
const mul = rl.math.matrixMultiply;
const transform = rl.math.vector3Transform;
const grip_pitch = rad(@as(f32, 34));
const grip_out = rad(@as(f32, 8));
const blade_axis = v(@sin(grip_pitch) * @sin(grip_out), -@cos(grip_pitch), @sin(grip_pitch) * @cos(grip_out));
const blade_edge = v(-@cos(grip_pitch) * @sin(grip_out), -@sin(grip_pitch), -@cos(grip_pitch) * @cos(grip_out));
fn rx(deg: f32) rl.Matrix {
    return rl.math.matrixRotateX(rad(deg));
}
fn ry(deg: f32) rl.Matrix {
    return rl.math.matrixRotateY(rad(deg));
}
fn rz(deg: f32) rl.Matrix {
    return rl.math.matrixRotateZ(rad(deg));
}

pub fn arch(t: f32) f32 {
    return @sin(t * std.math.pi);
}

pub fn window(t: f32, rise_start: f32, rise_end: f32, fall_start: f32, fall_end: f32) f32 {
    return ease(t, rise_start, rise_end) * (1 - ease(t, fall_start, fall_end));
}

fn bump(t: f32, lo: f32, hi: f32) f32 {
    const mid = (lo + hi) * 0.5;
    return window(t, lo, mid, mid, hi);
}

pub fn approach(value: f32, target: f32, down: f32, up: f32) f32 {
    return value + std.math.clamp(target - value, -down, up);
}

pub const Rotation = struct {
    s: f32 = 0,
    c: f32 = 1,

    pub fn of(angle: f32) Rotation {
        return .{ .s = @sin(angle), .c = @cos(angle) };
    }

    pub fn pitchAbout(r: Rotation, a: V, pivot_y: f32) V {
        const h = a.y - pivot_y;
        return v(a.x, h * r.c - a.z * r.s + pivot_y, h * r.s + a.z * r.c);
    }

    pub fn rollAbout(r: Rotation, a: V, pivot_y: f32) V {
        const h = a.y - pivot_y;
        return v(a.x * r.c - h * r.s, a.x * r.s + h * r.c + pivot_y, a.z);
    }

    pub fn yaw(r: Rotation, a: V) V {
        const turned = @import("masonry.zig").Turn.apply(.{ .c = r.c, .s = r.s }, a.x, a.z);
        return v(turned.x, a.y, turned.y);
    }
};

// Soulslike's shoulder-to-wrist rotation chain, mirrored into the paper rig's
// sword-side +X and evaluated at this character's arm lengths.
const SwordArm = struct {
    shoulder: rl.Matrix,
    elbow: f32,
    wrist: rl.Matrix,
    grip_turn: f32 = 0,
    twist: f32,
    bend: f32,
    tilt: f32,
    dip: f32,

    fn stroke(a: SwordArm, weight: f32) Stroke {
        const chest = mul(rx(a.bend), ry(a.twist));
        const upper = mul(a.shoulder, chest);
        const fore = mul(rx(-a.elbow), upper);
        const wrist = mul(a.wrist, fore);
        const socket = rl.math.vector3Add(chest_pivot, transform(rl.math.vector3Subtract(shoulderSocket(1), chest_pivot), chest));
        const elbow = rl.math.vector3Add(socket, transform(v(0, -upper_arm_length, 0), upper));
        const hand = rl.math.vector3Add(rl.math.vector3Add(elbow, transform(v(0, -forearm_length, 0), fore)), transform(v(0, -0.065, 0.008), wrist));
        const held = mul(rx(a.grip_turn), wrist);
        // Retarget the resting grip in wrist space so the recovery can cross
        // the back of the body without interpolating opposing blade directions.
        const inverse_rest = mul(rz(-9), rx(6));
        const rest_axis = transform(carry.axis(), inverse_rest);
        const dir = rl.math.vector3Normalize(transform(rl.math.vector3Lerp(rest_axis, blade_axis, weight), held));
        const yaw = std.math.atan2(dir.x, dir.z);
        const pitch = std.math.atan2(dir.y, calc.lengthXZ(dir));
        var s = heroPose(rl.math.vector3Lerp(carry.grip(), hand, weight), yaw, pitch, 0);
        const rest_edge = transform(carry.edgeDirection(), inverse_rest);
        const across = transform(rl.math.vector3Lerp(rest_edge, blade_edge, weight), held);
        s.roll = std.math.atan2(rl.math.vector3DotProduct(across, v(@cos(yaw), 0, -@sin(yaw))), rl.math.vector3DotProduct(across, s.edgeDirection()));
        s.twist = rad(a.twist);
        s.bend = rad(a.bend);
        s.tilt = rad(a.tilt);
        s.dip = a.dip;
        s.brace = weight;
        return s;
    }
};

pub const Cut = enum {
    fore,
    back,

    fn side(c: Cut) f32 {
        return if (c == .back) -1 else 1;
    }

    fn cock(c: Cut) f32 {
        return if (c == .back) 0.62 else 1;
    }
};

pub fn light(t: f32, cut: Cut) Stroke {
    const rec = 1 - ease(t, light_recover, 1);
    const wind = ease(t, 0, light_start) * rec;
    const pelvis = ease(t, light_start, 0.48) * rec;
    const chest = ease(t, 0.31, 0.51) * rec;
    const elbow = ease(t, light_start, 0.36) * rec;
    const wrist = ease(t, 0.34, 0.54) * rec;
    const over = 6 * bump(t, 0.54, 0.77);
    const side = cut.side();
    const back = 72 * cut.cock();
    const sweep = side * (back * wind - (back + 64) * ease(t, 0.31, 0.55) * rec - 0.9 * over);
    const level = ease(t, 0.05, light_start) * rec;
    const arm = SwordArm{
        .twist = side * (26 * wind - 50 * pelvis + 1.35 * (26 * wind - 50 * chest) - over),
        .bend = 5 * chest,
        .tilt = 1.5 * chest,
        .dip = 0.029 * wind + 0.027 * pelvis,
        .shoulder = mul(mul(rx(-55 * wind - 24 * ease(t, 0.22, 0.30) * rec), ry(sweep)), rz(9 + 10 * wind)),
        .elbow = 6 + 90 * wind - 88 * elbow,
        .wrist = mul(mul(ry(side * -90 * level), rx(-10 * level)), rz(side * (-18 * wind + 30 * wrist))),
        .grip_turn = 34 * level,
    };
    return arm.stroke(wind);
}

pub fn heavy(t: f32) Stroke {
    const rec = 1 - ease(t, 0.72, 1);
    const wind = ease(t, 0, 0.34) * rec;
    const pelvis = ease(t, heavy_start, 0.52) * rec;
    const chest = ease(t, 0.405, 0.545) * rec;
    const shoulder = ease(t, 0.43, 0.57) * rec;
    const elbow = ease(t, 0.455, 0.595) * rec;
    const wrist = ease(t, 0.48, heavy_end) * rec;
    const gather = ease(t, 0.29, 0.43) * (1 - shoulder) * rec;
    const recoil = bump(t, 0.57, 0.72) * rec;
    const arm = SwordArm{
        .twist = 11 * wind - 22 * pelvis,
        .bend = -10 * wind + 26 * chest,
        .tilt = 9 * pelvis,
        .dip = 0.036 * wind + 0.054 * pelvis - 0.014 * recoil,
        .shoulder = mul(rx(-158 * wind - 9 * gather + 120 * shoulder + 7 * recoil), rz(9 + 8 * wind - 58 * wind * (1 - shoulder))),
        .elbow = 6 + 86 * wind + 5 * gather - 82 * elbow,
        .wrist = rx(22 * wind - 50 * wrist + 8 * recoil),
    };
    return arm.stroke(wind);
}

pub fn posePoint(local: V, tilt: f32) V {
    return Rotation.of(tilt).pitchAbout(local, pitch_pivot_y);
}

// How far past a body's girth the heavy's edge still connects.
const edge_slop: f32 = 0.13;

pub const CuttingEdge = struct {
    from: V,
    to: V,
    hand: V,
    shoulder: V,

    pub fn init(pos: V, facing: V, t: f32) CuttingEdge {
        const s = heavy(t);
        var points = [_]V{ s.localEdge(0), s.localEdge(1), s.grip() };
        for (&points) |*point| point.* = bodyPoint(pos, facing, s.tilt, -s.dip, point.*);
        return .{ .from = points[0], .to = points[1], .hand = points[2], .shoulder = v(pos.x, pos.y + strike_shoulder_y, pos.z) };
    }

    // `girth` is how far the target's body reaches out from its center.
    pub fn touches(s: CuttingEdge, target: V, girth: f32, area: *arena.Arena) bool {
        const dy = s.to.y - s.from.y;
        const low = target.y + 0.04;
        const high = target.y + 1.70;
        var lo: f32 = 0;
        var hi: f32 = 1;
        if (@abs(dy) > 0.00001) {
            const t0 = (low - s.from.y) / dy;
            const t1 = (high - s.from.y) / dy;
            lo = @max(0, @min(t0, t1));
            hi = @min(1, @max(t0, t1));
            if (lo > hi) return false;
        } else if (s.from.y < low or s.from.y > high) return false;
        const edge = calc.closestPointXZ(s.from, s.to, target, lo, hi);
        const reach = girth + edge_slop;
        if (calc.distSquaredXZ(edge, target) > reach * reach) return false;
        return area.clearStrike(s.shoulder, s.hand) and area.clearStrike(s.hand, edge) and
            area.clearStrike(edge, v(target.x, edge.y, target.z));
    }
};

pub fn worldPoint(pos: V, face: V, bob: f32, p: V) V {
    return v(pos.x + p.x * face.z + p.z * face.x, pos.y + p.y + bob, pos.z + p.z * face.z - p.x * face.x);
}

pub fn mirror(local: V) V {
    return v(-local.x, local.y, local.z);
}

pub fn bodyPoint(pos: V, face: V, tilt: f32, bob: f32, local: V) V {
    return worldPoint(pos, face, bob, posePoint(mirror(local), tilt));
}

fn forehand(t: f32) Stroke {
    return light(t, .fore);
}

fn backhand(t: f32) Stroke {
    return light(t, .back);
}

test "sword pose crosses the overhead apex and returns to carry without flipping" {
    for ([_]*const fn (f32) Stroke{ forehand, backhand, heavy }) |sample| {
        var previous = carry;
        for (1..401) |i| {
            const t = @as(f32, @floatFromInt(i)) / 400;
            const pose = sample(t);
            try std.testing.expect(rl.math.vector3DotProduct(previous.axis(), pose.axis()) > 0.97);
            try std.testing.expect(rl.math.vector3DotProduct(previous.edgeDirection(), pose.edgeDirection()) > 0.90);
            previous = pose;
        }
        try std.testing.expect(rl.math.vector3Distance(previous.localEdge(1), carry.localEdge(1)) < 0.0001);
    }
}

test "a backhand cuts back across the way the forehand came" {
    var travel: [2]f32 = undefined;
    for ([_]Cut{ .fore, .back }, &travel) |cut, *x| {
        const from = light(light_start, cut).localEdge(1);
        const to = light(light_end, cut).localEdge(1);
        x.* = to.x - from.x;
    }
    try std.testing.expect(travel[0] * travel[1] < 0);
    try std.testing.expect(@abs(travel[1]) > 0.5 * @abs(travel[0]));
}
