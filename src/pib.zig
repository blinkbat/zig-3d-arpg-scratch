const std = @import("std");
const rl = @import("raylib");
const wardrobe = @import("wardrobe.zig");
const paper = @import("paper.zig");
const melee = @import("melee.zig");
const Ladder = @import("terrain.zig").Ladder;
const V = rl.Vector3;
const v = V.init;
const vm = rl.math;
const Rotation = melee.Rotation;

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
const tell_glow = paper.tell_glow;
const wrap_dark = 0x2b2423;
const wrap_light = 0x6b5b4e;
const hip_y: f32 = 0.28;
const blade_length: f32 = 0.62;
const collar_offset: f32 = 0.1;
const pommel_offset: f32 = -0.13;
const pommel_cap: f32 = 0.025;
const grip_wraps = 5;
const column_sides = 10;
const leg_sides = 6;
const crown = v(0, 1.28, 0.03);

pub const marks = paper.Marks{ .bar = 1.65, .lock = 0.85 };

pub const Pose = struct {
    pos: V,
    face: V,
    stride: f32 = 0,
    climb: @import("arena.zig").Climb.Pose = .{},
    tilt: f32 = 0,
    raise: f32 = 0,
    chop: f32 = 0,
    lunge: f32 = 0,
    drop: f32 = 0,
    fall: f32 = 0,
    shiver: f32 = 0,
    fitting: @import("wardrobe.zig").Fitting = .{},

    pub fn bounds(p: Pose) paper.Bounds {
        const forward = 0.6 * p.fall;
        return .{ .center = v(p.pos.x + p.face.x * forward, p.pos.y + 0.7 - 0.4 * p.fall, p.pos.z + p.face.z * forward), .radius = 1.5 };
    }

    const Lean = struct { tilt: Rotation, sway: Rotation, lift: f32, fall: Rotation };

    fn lean(p: Pose) Lean {
        const stride = @sin(p.stride) * (1 - p.climb.weight);
        return .{ .tilt = .of(p.tilt), .sway = .of(0.08 * stride + p.shiver), .lift = 0.025 * @abs(stride) - p.drop, .fall = .of(1.48 * p.fall) };
    }

    fn point(p: Pose, a: V, grounded: bool, lean_pose: Lean) V {
        var q = a;
        if (!grounded) {
            q = lean_pose.sway.rollAbout(lean_pose.tilt.pitchAbout(q, hip_y), hip_y);
            q.y += lean_pose.lift;
        }
        if (lean_pose.fall.s != 0) {
            q = lean_pose.fall.pitchAbout(q, 0);
            q.y += 0.27 * lean_pose.fall.s;
        }
        return melee.bodyPoint(p.pos, p.face, 0, 0, q);
    }

    fn grip(p: Pose) V {
        const rest = v(0.08, 0.62, 0.36);
        const raised = v(0.06, 1.42, -0.02);
        const chopped = v(0, 0.6, 0.48);
        const thrust = v(0.1, 0.7, 0.5);
        const hand = vm.vector3Lerp(vm.vector3Lerp(vm.vector3Lerp(rest, raised, p.raise), chopped, p.chop), thrust, p.lunge);
        return vm.vector3Lerp(hand, v(0.32, 0.68 + 0.15 * p.climb.rungOffset(-1), 0.21), p.climb.weight);
    }

    fn swordAxis(p: Pose) V {
        const rest = v(-0.8, 0.1, 0.6);
        const raised = v(0.05, 0.55, -0.85);
        const chopped = v(-0.05, -0.47, 0.88);
        const thrust = v(0, 0.05, 1);
        const axis = vm.vector3Lerp(vm.vector3Lerp(vm.vector3Lerp(rest, raised, p.raise), chopped, p.chop), thrust, p.lunge);
        return vm.vector3Normalize(vm.vector3Lerp(axis, v(0.24, 0.97, 0), p.climb.weight));
    }

    fn tip(p: Pose) V {
        return along(p.grip(), p.swordAxis(), collar_offset + blade_length);
    }
};

const along = paper.along;
const ring = paper.ring;
const section = paper.section;

const Map = struct {
    pose: *const Pose,
    lean: Pose.Lean,
    grounded: bool = false,

    pub const rod_sides = 6;

    pub fn point(m: Map, a: V) V {
        return m.pose.point(a, m.grounded, m.lean);
    }
};

const Paper = paper.Figure(Map);

fn planted(p: Paper) Paper {
    var q = p;
    q.map.grounded = true;
    return q;
}

fn legs(p: Paper) void {
    const ground = planted(p);
    const cloth = ground.painted(.trousers);
    for ([_]f32{ -1, 1 }) |side| {
        const phase = p.map.pose.stride + (if (side > 0) @as(f32, 0) else std.math.pi);
        const swing = 0.38 * @sin(phase);
        const lift = 0.04 * @max(0, @cos(phase));
        const hip = v(side * 0.16, hip_y, 0);
        const climb = p.map.pose.climb;
        const foot = vm.vector3Lerp(v(side * 0.17, lift, 0.2 * @sin(swing)), v(side * 0.17, climb.rungOffset(side) - Ladder.rung_spacing, 0.21), climb.weight);
        const ankle = vm.vector3Add(foot, v(0, 0.08, 0));
        cloth.rod(hip, vm.vector3Add(ankle, v(0, 0.03, 0)), 0.135, 0.125, trousers);
        const hem = ring(leg_sides, vm.vector3Add(ankle, v(0, 0.035, 0)), 0.13, 0.13);
        const low = ring(leg_sides, ankle, 0.132, 0.132);
        cloth.join(&low, &hem, cuff);
        cloth.fan(ankle, &low, cuff);
        const top = ring(leg_sides, vm.vector3Add(ankle, v(0, -0.005, 0.02)), 0.1, 0.115);
        const sole = ring(leg_sides, vm.vector3Add(foot, v(0, 0.004, 0.035)), 0.105, 0.13);
        ground.plain().join(&sole, &top, hoof);
        ground.plain().fan(vm.vector3Add(foot, v(0, 0.002, 0.035)), &sole, hoof);
    }
}

fn body(p: Paper) void {
    const cloth = p.painted(.trousers);
    const skin = p.painted(.hide);
    const seat = ring(column_sides, v(0, 0.22, -0.01), 0.3, 0.25);
    const waist = ring(column_sides, v(0, 0.46, 0.01), 0.335, 0.28);
    cloth.fan(v(0, 0.2, -0.01), &seat, cuff);
    cloth.join(&seat, &waist, trousers);
    const levels = [_][4]f32{
        .{ 0.66, 0.345, 0.3, 0.03 },
        .{ 0.88, 0.33, 0.285, 0.035 },
        .{ 1.06, 0.31, 0.27, 0.045 },
        .{ 1.18, 0.27, 0.24, 0.04 },
        .{ 1.25, 0.19, 0.17, 0.03 },
    };
    var below = waist;
    for (levels, 0..) |level, i| {
        const above = ring(column_sides, v(0, level[0], level[3]), level[1], level[2]);
        skin.join(&below, &above, if (i == 0) shade else hide);
        below = above;
    }
    skin.fan(crown, &below, hide);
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

fn arms(p: Paper, glint: bool) void {
    const skin = p.painted(.hide);
    const ink = p.plain();
    const pose = p.map.pose;
    const g = pose.grip();
    const axis = pose.swordAxis();
    const free = vm.vector3Lerp(along(g, axis, -0.07), v(-0.23, 3 * Ladder.rung_spacing + pose.climb.rungOffset(1), 0.31), pose.climb.weight);
    const hands = [_]V{ along(g, axis, 0.045), free };
    for ([_]f32{ 1, -1 }, hands) |side, hand| {
        const shoulder = v(side * 0.3, 0.84, 0.05);
        skin.rod(shoulder, hand, 0.09, 0.078, hide);
        ink.rod(along(hand, axis, -0.035), along(hand, axis, 0.035), 0.072, 0.072, hoof);
    }

    const pommel = along(g, axis, pommel_offset);
    ink.rod(along(pommel, axis, -pommel_cap), pommel, 0.03, 0.03, wrap_dark);
    const wrap = (collar_offset - pommel_offset) / grip_wraps;
    for (0..grip_wraps) |k| {
        const from = along(pommel, axis, wrap * @as(f32, @floatFromInt(k)));
        ink.rod(from, along(from, axis, wrap), 0.024, 0.024, if (k % 2 == 0) wrap_dark else wrap_light);
    }
    const collar = along(g, axis, collar_offset);
    ink.rod(along(collar, axis, -0.02), collar, 0.042, 0.042, wrap_dark);

    const frame = paper.basis(axis, v(-1, 0, 0), 0.95);
    const edge_dir = frame.x;
    const flat = frame.y;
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
    edgeQuad(ink, base_edge, mid_edge, t, edge_glint);
    edgeQuad(ink, mid_edge, point, t, edge_glint);
    edgeQuad(ink, base_back, mid_back, t, metal);
    edgeQuad(ink, mid_back, point, t, metal);
}

fn edgeQuad(p: Paper, from: V, to: V, half: V, color: u24) void {
    p.quad(vm.vector3Subtract(from, half), vm.vector3Add(from, half), vm.vector3Add(to, half), vm.vector3Subtract(to, half), color);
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

fn dress(pose: Pose, flash: bool, glint: bool, mesh: *paper.Mesh) void {
    emit(.{ .map = .{ .pose = &pose, .lean = pose.lean() }, .flash = flash, .mesh = mesh.start(), .fitting = pose.fitting }, glint);
    const key = paper.Mesh.LayoutKey{ .shape = .pib, .flash = flash, .fitting = pose.fitting };
    if (mesh.drapeCached(key)) return;
    const rest = Pose{ .pos = pose.pos, .face = pose.face };
    emit(.{ .map = .{ .pose = &rest, .lean = rest.lean() }, .flash = flash, .mesh = paper.restLayout(), .fitting = pose.fitting }, glint);
    mesh.cacheDrape(key);
}

pub fn build(pose: Pose, flash: bool, glint: bool, mesh: *paper.Mesh) !void {
    dress(pose, flash, glint, mesh);
    try mesh.upload();
}

test "texture rides with the pib's legs, arms and sword instead of sliding over them" {
    var still = paper.Mesh{};
    defer still.deinit();
    var moving = paper.Mesh{};
    defer moving.deinit();
    const rest = Pose{ .pos = v(0, 0, 0), .face = v(0, 0, 1) };
    dress(rest, false, false, &still);
    const pose = Pose{ .pos = rest.pos, .face = rest.face, .stride = 1.3, .raise = 0.6, .chop = 0.3, .tilt = 0.2 };
    dress(pose, false, true, &moving);
    try paper.expectPaintedOn(still.vertices.items, moving.vertices.items);
    dress(pose, false, true, &still);
    try std.testing.expectEqualSlices(paper.Vertex, moving.vertices.items, still.vertices.items);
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
        try std.testing.expect(end.y > 0.05 and pose.bounds().contains(end));
        const pommel = pose.point(along(pose.grip(), pose.swordAxis(), pommel_offset - pommel_cap), false, lean_pose);
        try std.testing.expect(pose.bounds().contains(pommel));
    }
    pose.raise = 1;
    pose.chop = 0;
    try std.testing.expect(pose.point(pose.tip(), false, pose.lean()).y > 1.6);
}

test "a tripped pib lies on its gut ahead of its feet and stays inside its bounds" {
    var pose = Pose{ .pos = v(0, 0, 0), .face = v(0, 0, 1), .fall = 1, .lunge = 1 };
    const lean_pose = pose.lean();
    const top = pose.point(crown, false, lean_pose);
    try std.testing.expect(top.y < 0.45 and top.z > 1.1);
    for ([_]V{ v(0, 0.66, 0.33), v(0, 1.06, -0.24), v(0.17, 0, 0.1) }) |a| {
        const p = pose.point(a, a.y == 0, lean_pose);
        try std.testing.expect(p.y > -0.05 and pose.bounds().contains(p));
    }
    try std.testing.expect(pose.bounds().contains(pose.point(pose.tip(), false, lean_pose)));
    pose.fall = 0;
    try std.testing.expectEqual(crown, pose.point(crown, false, pose.lean()));
}
