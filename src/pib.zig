const std = @import("std");
const rl = @import("raylib");
const wardrobe = @import("wardrobe.zig");
const paper = @import("paper.zig");
const melee = @import("melee.zig");
const V = rl.Vector3;
const v = V.init;
const vm = rl.math;

const hide = wardrobe.Part.hide.pigment();
const shade = 0xc97482;
const snout = 0xd77b8a;
const inner_ear = 0x8e4654;
const trousers = wardrobe.Part.trousers.pigment();
const cuff = 0x6f7a8f;
const hoof = 0x46302f;
const nostril = 0x4a2329;
const brow_ink = 0x2e2022;
const eye = 0x140e0f;
const blade = 0xbfc2bc;
const edge_glint = 0xe4e4dc;
const tell_glow = 0xffa153;
const wrap_dark = 0x2b2423;
const wrap_light = 0x6b5b4e;
const hip_y: f32 = 0.28;
const blade_length: f32 = 0.62;

pub const Pose = struct {
    pos: V,
    face: V,
    stride: f32 = 0,
    tilt: f32 = 0,
    raise: f32 = 0,
    chop: f32 = 0,
    lunge: f32 = 0,
    drop: f32 = 0,
    fall: f32 = 0,

    pub fn center(p: Pose) V {
        const forward = 0.6 * p.fall;
        return v(p.pos.x + p.face.x * forward, p.pos.y + 0.7 - 0.4 * p.fall, p.pos.z + p.face.z * forward);
    }
    pub const radius: f32 = 1.5;

    const Lean = struct { tilt_cos: f32, tilt_sin: f32, sway_cos: f32, sway_sin: f32, lift: f32, fall_cos: f32, fall_sin: f32 };

    fn lean(p: Pose) Lean {
        const stride = @sin(p.stride);
        const sway = 0.08 * stride;
        const topple = 1.48 * p.fall;
        return .{ .tilt_cos = @cos(p.tilt), .tilt_sin = @sin(p.tilt), .sway_cos = @cos(sway), .sway_sin = @sin(sway), .lift = 0.025 * @abs(stride) - p.drop,
            .fall_cos = @cos(topple), .fall_sin = @sin(topple) };
    }

    // Legs stay planted; everything above the hips leans and waddles about the hip line.
    // A trip topples the whole figure forward onto its gut.
    fn point(p: Pose, a: V, grounded: bool, lean_pose: Lean) V {
        var x = a.x;
        var y = a.y;
        var z = a.z;
        if (!grounded) {
            const h = y - hip_y;
            y = hip_y + h * lean_pose.tilt_cos - z * lean_pose.tilt_sin;
            z = z * lean_pose.tilt_cos + h * lean_pose.tilt_sin;
            const lift = y - hip_y;
            const across = x;
            x = across * lean_pose.sway_cos - lift * lean_pose.sway_sin;
            y = hip_y + across * lean_pose.sway_sin + lift * lean_pose.sway_cos;
            y += lean_pose.lift;
        }
        if (lean_pose.fall_sin != 0) {
            const upright = y;
            y = upright * lean_pose.fall_cos - z * lean_pose.fall_sin + 0.27 * lean_pose.fall_sin;
            z = z * lean_pose.fall_cos + upright * lean_pose.fall_sin;
        }
        return melee.worldPoint(p.pos, p.face, 0, v(-x, y, z));
    }

    // Both hands share one grip, held low in front of the gut and swung over the shoulder.
    fn grip(p: Pose) V {
        const rest = v(0.08, 0.62, 0.36);
        const raised = v(0.06, 1.42, -0.02);
        const chopped = v(0, 0.6, 0.48);
        const thrust = v(0.1, 0.7, 0.5);
        return vm.vector3Lerp(vm.vector3Lerp(vm.vector3Lerp(rest, raised, p.raise), chopped, p.chop), thrust, p.lunge);
    }

    fn swordAxis(p: Pose) V {
        const rest = v(-0.8, 0.1, 0.6);
        const raised = v(0.05, 0.55, -0.85);
        const chopped = v(-0.05, -0.47, 0.88);
        const thrust = v(0, 0.05, 1);
        return vm.vector3Normalize(vm.vector3Lerp(vm.vector3Lerp(vm.vector3Lerp(rest, raised, p.raise), chopped, p.chop), thrust, p.lunge));
    }

    fn tip(p: Pose) V {
        return along(p.grip(), p.swordAxis(), 0.1 + blade_length);
    }
};

const along = paper.along;
const ring = paper.ring;
const section = paper.section;

const Paper = struct {
    pose: *const Pose,
    lean: Pose.Lean,
    flash: bool,
    band: u8 = 0,
    grounded: bool = false,
    sink: paper.Sink = .immediate,

    fn painted(p: Paper, part: wardrobe.Part) Paper {
        var q = p;
        q.band = if (p.flash) 0 else part.band();
        return q;
    }
    fn plain(p: Paper) Paper {
        var q = p;
        q.band = 0;
        return q;
    }
    fn planted(p: Paper) Paper {
        var q = p;
        q.grounded = true;
        return q;
    }

    fn vertex(p: Paper, a: V) void {
        p.sink.vertex(paper.uv(p.band, a), p.pose.point(a, p.grounded, p.lean));
    }

    pub fn tri(p: Paper, a: V, b: V, c: V, color: u24) void {
        p.sink.color(if (p.flash) paper.flash_color else color);
        p.vertex(a);
        p.vertex(b);
        p.vertex(c);
    }

    const quad = paper.quad;
    const join = paper.join;
    const fan = paper.fan;

    fn rod(p: Paper, a: V, b: V, r0: f32, r1: f32, color: u24) void {
        paper.rod(p, 6, a, b, r0, r1, color);
    }
};

// Short rigid stumps: each swings whole from the hip with no knee.
fn legs(p: Paper) void {
    const ground = p.planted();
    const cloth = ground.painted(.trousers);
    for ([_]f32{ -1, 1 }) |side| {
        const phase = p.pose.stride + (if (side > 0) @as(f32, 0) else std.math.pi);
        const swing = 0.38 * @sin(phase);
        const lift = 0.04 * @max(0, @cos(phase));
        const hip = v(side * 0.16, hip_y, 0);
        const foot = v(side * 0.17, lift, 0.2 * @sin(swing));
        const ankle = vm.vector3Add(foot, v(0, 0.08, 0));
        cloth.rod(hip, vm.vector3Add(ankle, v(0, 0.03, 0)), 0.135, 0.125, trousers);
        const hem = ring(6, vm.vector3Add(ankle, v(0, 0.035, 0)), 0.13, 0.13);
        const low = ring(6, ankle, 0.132, 0.132);
        cloth.join(&low, &hem, cuff);
        cloth.fan(ankle, &low, cuff);
        const top = ring(6, vm.vector3Add(ankle, v(0, -0.005, 0.02)), 0.1, 0.115);
        const sole = ring(6, vm.vector3Add(foot, v(0, 0.004, 0.035)), 0.105, 0.13);
        ground.plain().join(&sole, &top, hoof);
        ground.plain().fan(vm.vector3Add(foot, v(0, 0.002, 0.035)), &sole, hoof);
    }
}

// Head and body are one squat column; the brow line juts slightly ahead of the gut.
fn body(p: Paper) void {
    const cloth = p.painted(.trousers);
    const skin = p.painted(.hide);
    const seat = ring(10, v(0, 0.22, -0.01), 0.3, 0.25);
    const waist = ring(10, v(0, 0.46, 0.01), 0.335, 0.28);
    cloth.fan(v(0, 0.2, -0.01), &seat, cuff);
    cloth.join(&seat, &waist, trousers);
    const levels = [_][4]f32{
        .{ 0.46, 0.335, 0.28, 0.01 },
        .{ 0.66, 0.345, 0.3, 0.03 },
        .{ 0.88, 0.33, 0.285, 0.035 },
        .{ 1.06, 0.31, 0.27, 0.045 },
        .{ 1.18, 0.27, 0.24, 0.04 },
        .{ 1.25, 0.19, 0.17, 0.03 },
    };
    var below = ring(10, v(0, levels[0][0], levels[0][3]), levels[0][1], levels[0][2]);
    for (levels[1..], 1..) |level, i| {
        const above = ring(10, v(0, level[0], level[3]), level[1], level[2]);
        skin.join(&below, &above, if (i == 1) shade else hide);
        below = above;
    }
    skin.fan(v(0, 1.28, 0.03), &below, hide);
}

fn face(p: Paper) void {
    const skin = p.painted(.hide);
    const ink = p.plain();
    const across = v(1, 0, 0);
    const up = v(0, 1, 0);
    const root = section(10, v(0, 0.93, 0.25), across, up, 0.145, 0.082);
    const front = section(10, v(0, 0.935, 0.365), across, up, 0.138, 0.076);
    skin.join(&root, &front, snout);
    skin.fan(v(0, 0.935, 0.37), &front, snout);
    for ([_]f32{ -1, 1 }) |side| {
        const n = v(side * 0.05, 0.935, 0.373);
        ink.tri(vm.vector3Add(n, v(-0.014, 0.014, 0)), vm.vector3Add(n, v(0.014, 0.014, 0)), vm.vector3Add(n, v(0, -0.02, 0)), nostril);

        // Heavy brow ridge sloping down toward the snout, with a slit glare beneath it.
        const inner = v(side * 0.04, 1.025, 0.33);
        const outer = v(side * 0.185, 1.105, 0.3);
        const drop = v(0, -0.032, 0);
        const jut = v(0, 0, 0.03);
        ink.quad(inner, outer, vm.vector3Add(outer, drop), vm.vector3Add(inner, drop), brow_ink);
        ink.quad(vm.vector3Subtract(inner, jut), vm.vector3Subtract(outer, jut), outer, inner, brow_ink);
        const lid = vm.vector3Lerp(inner, outer, 0.5);
        const e = vm.vector3Add(lid, v(0, -0.05, -0.012));
        ink.quad(vm.vector3Add(e, v(-side * 0.03, 0.006, 0)), vm.vector3Add(e, v(side * 0.03, 0.014, 0)), vm.vector3Add(e, v(side * 0.03, -0.004, 0)), vm.vector3Add(e, v(-side * 0.03, -0.01, 0)), eye);

        const a = v(side * 0.09, 1.25, 0.03);
        const b = v(side * 0.25, 1.17, 0.02);
        const back = v(side * 0.17, 1.21, -0.07);
        const top = v(side * 0.27, 1.43, 0.05);
        skin.tri(a, b, top, hide);
        skin.tri(b, back, top, shade);
        skin.tri(back, a, top, shade);
        const ia = vm.vector3Lerp(a, b, 0.22);
        const ib = vm.vector3Lerp(a, b, 0.78);
        const it = vm.vector3Lerp(vm.vector3Lerp(a, b, 0.5), top, 0.72);
        const lift = v(0, 0, 0.008);
        skin.tri(vm.vector3Add(ia, lift), vm.vector3Add(ib, lift), vm.vector3Add(it, lift), inner_ear);
    }
}

// Straight stubby arms with no elbow, both trotters closed on the grip.
fn arms(p: Paper, glint: bool) void {
    const skin = p.painted(.hide);
    const ink = p.plain();
    const pose = p.pose;
    const g = pose.grip();
    const axis = pose.swordAxis();
    const hands = [_]V{ along(g, axis, 0.045), along(g, axis, -0.07) };
    for ([_]f32{ 1, -1 }, hands) |side, hand| {
        const shoulder = v(side * 0.3, 0.84, 0.05);
        skin.rod(shoulder, hand, 0.09, 0.078, hide);
        ink.rod(along(hand, axis, -0.035), along(hand, axis, 0.035), 0.072, 0.072, hoof);
    }

    const pommel = along(g, axis, -0.13);
    ink.rod(along(pommel, axis, -0.025), pommel, 0.03, 0.03, wrap_dark);
    for (0..5) |k| {
        const from = along(pommel, axis, 0.046 * @as(f32, @floatFromInt(k)));
        ink.rod(from, along(from, axis, 0.046), 0.024, 0.024, if (k % 2 == 0) wrap_dark else wrap_light);
    }
    const collar = along(g, axis, 0.1);
    ink.rod(along(collar, axis, -0.02), collar, 0.042, 0.042, wrap_dark);

    const edge_dir = if (@abs(vm.vector3DotProduct(axis, v(1, 0, 0))) < 0.95) vm.vector3Normalize(vm.vector3CrossProduct(axis, v(1, 0, 0))) else v(0, 1, 0);
    const flat = vm.vector3CrossProduct(axis, edge_dir);
    const base_back = along(collar, edge_dir, -0.045);
    const base_edge = along(collar, edge_dir, 0.055);
    const shoulder_point = along(collar, axis, blade_length * 0.82);
    const mid_back = along(shoulder_point, edge_dir, -0.04);
    const mid_edge = along(shoulder_point, edge_dir, 0.048);
    const point = along(along(collar, axis, blade_length), edge_dir, -0.03);
    const metal: u24 = if (glint) tell_glow else blade;
    for ([_]f32{ -1, 1 }) |side| {
        const t = vm.vector3Scale(flat, side * 0.007);
        const bb = vm.vector3Add(base_back, t);
        const be = vm.vector3Add(base_edge, t);
        const mb = vm.vector3Add(mid_back, t);
        const me = vm.vector3Add(mid_edge, t);
        const pt = vm.vector3Add(point, t);
        ink.quad(bb, mb, me, be, metal);
        ink.tri(mb, pt, me, metal);
    }
    const t = vm.vector3Scale(flat, 0.007);
    ink.quad(vm.vector3Subtract(base_edge, t), vm.vector3Add(base_edge, t), vm.vector3Add(mid_edge, t), vm.vector3Subtract(mid_edge, t), edge_glint);
    ink.quad(vm.vector3Subtract(mid_edge, t), vm.vector3Add(mid_edge, t), vm.vector3Add(point, t), vm.vector3Subtract(point, t), edge_glint);
    ink.quad(vm.vector3Subtract(base_back, t), vm.vector3Add(base_back, t), vm.vector3Add(mid_back, t), vm.vector3Subtract(mid_back, t), metal);
    ink.quad(vm.vector3Subtract(mid_back, t), vm.vector3Add(mid_back, t), vm.vector3Add(point, t), vm.vector3Subtract(point, t), metal);
}

fn tail(p: Paper) void {
    const skin = p.painted(.hide);
    var previous = v(0, 0.48, -0.27);
    for (1..9) |k| {
        const step: f32 = @floatFromInt(k);
        const a = step * 1.2;
        const radius = 0.06 - 0.0045 * step;
        const next = v(radius * @cos(a) - 0.01 * step, 0.5 + radius * @sin(a) + 0.008 * step, -0.28 - 0.016 * step);
        skin.rod(previous, next, 0.02, 0.017, shade);
        previous = next;
    }
}

pub fn draw(pose: Pose, texture: u32, flash: bool, glint: bool) void {
    paper.begin(texture);
    defer paper.end();
    emit(.{ .pose = &pose, .lean = pose.lean(), .flash = flash }, glint);
}

pub fn build(pose: Pose, flash: bool, glint: bool, mesh: *paper.Mesh) !void {
    mesh.clear();
    emit(.{ .pose = &pose, .lean = pose.lean(), .flash = flash, .sink = .{ .record = mesh } }, glint);
    try mesh.upload();
}

fn emit(p: Paper, glint: bool) void {
    legs(p);
    body(p);
    face(p);
    arms(p, glint and !p.flash);
    tail(p);
}

test "stumpy legs stay planted while the column leans and the sword swings inside the bounds" {
    var pose = Pose{ .pos = v(2, 0, -1), .face = v(0, 0, 1) };
    for (0..16) |i| {
        pose.stride = @as(f32, @floatFromInt(i)) * 0.4;
        pose.tilt = 0.3;
        const foot = pose.point(v(0.17, 0, 0.1), true, pose.lean());
        try std.testing.expectApproxEqAbs(@as(f32, 0), foot.y, 1e-6);
        const tipped = pose.point(v(0, 1.25, 0), false, pose.lean());
        try std.testing.expect(tipped.z > pose.pos.z + 0.2);
    }
    pose = .{ .pos = v(0, 0, 0), .face = v(1, 0, 0) };
    try std.testing.expectApproxEqAbs(@as(f32, 1), pose.point(v(1, hip_y, 0), false, pose.lean()).z, 1e-5);
    for ([_][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 } }) |swing| {
        pose.raise = swing[0];
        pose.chop = swing[1];
        const lean_pose = pose.lean();
        const end = pose.point(pose.tip(), false, lean_pose);
        try std.testing.expect(end.y > 0.05 and vm.vector3Distance(end, pose.center()) < Pose.radius);
        const pommel = pose.point(along(pose.grip(), pose.swordAxis(), -0.155), false, lean_pose);
        try std.testing.expect(vm.vector3Distance(pommel, pose.center()) < Pose.radius);
    }
    pose.raise = 1;
    pose.chop = 0;
    try std.testing.expect(pose.point(pose.tip(), false, pose.lean()).y > 1.6);
}

test "a tripped pib lies on its gut ahead of its feet and stays inside its bounds" {
    var pose = Pose{ .pos = v(0, 0, 0), .face = v(0, 0, 1), .fall = 1, .lunge = 1 };
    const lean_pose = pose.lean();
    const crown = pose.point(v(0, 1.28, 0.03), false, lean_pose);
    try std.testing.expect(crown.y < 0.45 and crown.z > 1.1);
    for ([_]V{ v(0, 0.66, 0.33), v(0, 1.06, -0.24), v(0.17, 0, 0.1) }) |a| {
        const p = pose.point(a, a.y == 0, lean_pose);
        try std.testing.expect(p.y > -0.05 and vm.vector3Distance(p, pose.center()) < Pose.radius);
    }
    try std.testing.expect(vm.vector3Distance(pose.point(pose.tip(), false, lean_pose), pose.center()) < Pose.radius);
    pose.fall = 0;
    try std.testing.expectEqual(v(0, 1.28, 0.03), pose.point(v(0, 1.28, 0.03), false, pose.lean()));
}
