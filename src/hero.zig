const arena = @import("arena.zig");
const calc = @import("calc.zig");
const std = @import("std");
const rl = @import("raylib");
const V = rl.Vector3;
const v = V.init;

const wardrobe = @import("wardrobe.zig");
const paper = @import("paper.zig");

const ink = 0x443838;
const plum = wardrobe.Part.coat.pigment();
const lavender = wardrobe.Part.hat.pigment();
const moss = wardrobe.Part.cape.pigment();
const leaf = 0x94a378;
const leather = 0x675548;
const undershirt = 0x896449;
const skin = 0xc5a27b;

const add = rl.math.vector3Add;
const difference = rl.math.vector3Subtract;
const along = paper.along;
const ring = paper.ring;
const section = paper.section;

const sim = @import("game.zig");
const melee = @import("melee.zig");
const motion = @import("hero_motion.zig");
const Folds = motion.Folds;
const hem_row = motion.fold_rows - 1;
const Joint = struct { hip: V, knee: V, ankle: V, pitch: f32 };
const toe_length: f32 = 0.27;
const heel_length: f32 = 0.144;
const sole_drop: f32 = 0.135;
const hip_y: f32 = 0.84;
const hip_x: f32 = 0.14;
const knee_out = motion.knee_out;
const ankle_out = motion.ankle_out;
const ankle_fore: f32 = 0.033;
const head_pivot_y: f32 = 1.25;
const blade_half_width: f32 = 0.09;
const blade_back: f32 = -0.087;
const ridge_offset: f32 = 0.023;
const ridge_height: f32 = 0.018;
const bevel_fraction: f32 = 0.75;
const bevel_outer: f32 = 0.088;
const bevel_inner: f32 = -0.078;
const bevel_ridge_offset: f32 = 0.021;
const bevel_ridge_height: f32 = 0.016;

const Rotation = melee.Rotation;

const Frame = paper.Frame;

const bendPoint = paper.bendPoint;

const RollFlip = struct {
    const tuck_degrees: f32 = 85;
    const spin_degrees: f32 = 158;
    const land_degrees: f32 = 360 - tuck_degrees - spin_degrees;
    const end: f32 = 0.80;
};

pub const Rig = struct {
    frame: Frame,
    legs: [2]Joint,
    folds: Folds,
    grip: V,
    hand: V,
    axis: V,
    reach: f32,
    edge: V,
    shield_yaw: f32,
    shield_pitch: f32,
    lamp: Frame,
    bend: Rotation,
    twist: Rotation,
    head: Rotation,
    look: Rotation,
    breath: f32,

    pub fn init(g: *const sim.Game, tilt: f32, bob: f32, stroke: melee.Stroke, area: *arena.Arena) Rig {
        const t = g.actionProgress();
        const tuck = if (g.action == .roll) melee.window(t, 0, 0.19, 0.43, 0.86) else 0;
        const c = @cos(tilt);
        const s = @sin(tilt);
        const f = g.face;
        const m = &g.motion;
        const climb = arena.Climb.pose(g.climb, area);
        const swing = m.armSwing();
        const run = m.run();
        const striking = g.action.strike() != null;
        const parrying = g.action == .parry;
        const parry = if (parrying) melee.window(t, 0, sim.parry_open, sim.parry_close, 1) else 0;
        const guard = @max(m.guard, parry);
        const impact = m.reaction_age;
        const u = std.math.clamp(impact / motion.reaction_time, 0, 1);
        const w = calc.ramp(u, 0.33, 1);
        const recoil = calc.ease(u, 0, 0.33) * (1 - w) * (1 - w) * @cos(std.math.tau * 0.75 * w) * guard;
        const block = if (m.reaction == .block) recoil else 0;
        const sweep = if (parrying) (2 * calc.ease(t, sim.parry_open, sim.parry_close) - calc.ease(t, 0, sim.parry_open)) * parry else 0;
        const hurt = g.staggerArc();
        const fall = g.slump();
        const bend = if (striking) stroke.bend else 0.76 * tuck + std.math.lerp(0.052 * m.forward, 0.419, run) * m.moving + 0.07 * guard - 0.15 * block - 0.22 * hurt + 0.977 * fall;
        const landing_roll = g.action == .roll and t >= RollFlip.end;
        const gait_blend: f32 = if (landing_roll) calc.ease(t, RollFlip.end, sim.roll_exit_end) else if (g.action == .idle and g.state == .playing and !g.guard) 1 else 0;
        const upright_tilt = if (landing_roll) tilt - std.math.tau else tilt;
        const lift = if (g.action == .heavy) melee.window(t, 0.015, 0.29, 0.42, 0.62) else 0;
        const slash = if (g.action == .swing) melee.window(t, 0.03, 0.26, 0.32, 0.55) else 0;
        const head_pitch = 0.45 * fall - 0.39 * lift - gait_blend * @max(0, upright_tilt + bend - 0.075);
        const look = 0.98 * lift - 0.22 * slash;
        const twist: f32 = switch (g.action) {
            .swing, .heavy => stroke.twist,
            .roll => -0.28 * tuck,
            else => 0.061 * @sin(m.gait * std.math.tau) * m.moving * (1 - 0.8 * @abs(m.lateral)) + 0.33 * guard - 0.18 * block - 0.60 * sweep + 0.21 * fall,
        };
        const off_ready = add(ready_hand, v(0, 0.16 * run + 0.13 * hurt, -(0.08 + 0.15 * run) * swing));
        const off_block = v(-0.115 - 0.29 * sweep, 1.075 + 0.065 * block + 0.07 * parry, 0.405 - 0.12 * block + 0.075 * parry);
        const shield_hand = rl.math.vector3Lerp(off_ready, off_block, guard);
        const brace = if (striking) stroke.brace else guard * 0.50;
        const sx = @sin(m.lamp_side.value);
        const cx = @cos(m.lamp_side.value);
        const sz = @sin(m.lamp_fore.value);
        const cz = @cos(m.lamp_fore.value);
        var r = Rig{
            .frame = .{
                .origin = melee.worldPoint(g.pos, f, bob, melee.posePoint(v(0, 0, 0), tilt)),
                .x = v(-f.z, 0, f.x),
                .y = v(s * f.x, c, s * f.z),
                .z = v(c * f.x, -s, c * f.z),
            },
            .legs = undefined,
            .folds = m.folds(),
            .edge = stroke.edgeDirection(),
            .shield_yaw = std.math.lerp(ready_shield_yaw, -0.17, guard) - 0.64 * sweep,
            .shield_pitch = std.math.lerp(ready_shield_pitch, 0.18, guard) + 0.27 * block - 0.62 * fall,
            .lamp = .{ .origin = undefined, .x = v(cx, sx, 0), .y = v(-sx * cz, cx * cz, -sz), .z = v(-sx * sz, cx * sz, cz) },
            .bend = .of(bend),
            .twist = .of(twist),
            .head = .of(head_pitch),
            .look = .of(look),
            .breath = 0.009 * m.breath * (1 - m.moving),
            .grip = stroke.grip(),
            .hand = add(shield_hand, v(-0.07 * brace + 0.08 * tuck, -0.055 * brace + 0.13 * tuck + 0.10 * fall, -0.09 * brace + 0.11 * tuck)),
            .axis = stroke.axis(),
            .reach = stroke.reach,
        };
        r.lamp.origin = r.torso(hook);
        if (climb.weight > 0) {
            const carry = melee.blend(stroke, melee.heroPose(v(0.38, 0.89 + 0.18 * climb.rungOffset(-1), 0.19), 1.52, 0.92, 0), climb.weight);
            r.grip = carry.grip();
            r.axis = carry.axis();
            r.edge = carry.edgeDirection();
            r.hand = rl.math.vector3Lerp(r.hand, v(-0.25, 3 * arena.terrain.Ladder.rung_spacing + climb.rungOffset(1), 0.31), climb.weight);
        }
        if (g.action == .roll) {
            const bank = 0.46 * melee.window(t, 0, 0.19, 0.44, 0.79);
            const body = &r.frame;
            const old_y = body.y;
            body.y = along(rl.math.vector3Scale(old_y, @cos(bank)), body.x, -@sin(bank));
            body.x = along(rl.math.vector3Scale(body.x, @cos(bank)), old_y, @sin(bank));
            body.origin = along(body.origin, difference(old_y, body.y), melee.pitch_pivot_y);
            r.hand = add(r.hand, v(-0.05 * tuck, 0.025 * tuck, 0.13 * tuck));
            r.shield_pitch -= 0.30 * tuck;
        }
        if (striking) {
            var hand = r.hand;
            hand.y += 0.075 * lift + 0.045 * slash;
            hand.x -= 0.055 * lift;
            if (g.action == .swing) hand.z -= 0.19 * melee.window(t, melee.light_start, 0.51, melee.light_recover, 1);
            r.hand = r.chest(hand);
            r.shield_yaw += stroke.twist;
            r.shield_pitch -= 0.22 * lift + 0.16 * slash;
        }
        for (&r.legs, [_]f32{ -1, 1 }, 0..) |*leg, side, i| {
            const phase = m.gait + @as(f32, @floatFromInt(i)) * 0.5;
            const ph = if (m.forward >= 0) phase else -phase;
            const angles = motion.stride(ph, run);
            const hip_angle = angles.hip;
            const knee_angle = angles.knee;
            const foot_angle = angles.foot;
            const sagittal = m.moving * @abs(m.forward);
            const strafe = motion.strafeFoot(phase);
            const lateral = @abs(m.lateral) * m.moving;
            const cross = strafe.offset * m.lateral * m.moving;
            const side_lift = motion.strafe_clear * strafe.arc * lateral;
            const flex = sagittal * hip_angle + motion.strafeFlex(strafe, side * m.lateral < 0) * lateral + tuck * (1.15 - side * 0.49) + brace * (0.18 - side * 0.20) + (1.134 - side * 0.087) * fall;
            const shin = flex - (sagittal * knee_angle + (1.57 + side * 0.15) * tuck + brace * 0.24 + (1.833 - side * 0.087) * fall);
            const hip = v(side * hip_x, hip_y, 0);
            const thigh = motion.Motion.thigh_length;
            const shin_length = motion.Motion.shin_length;
            const knee = add(hip, v(side * knee_out + 0.5 * cross, -thigh * @cos(flex), thigh * @sin(flex)));
            const ankle = add(knee, v(side * ankle_out + 0.5 * cross, -shin_length * @cos(shin), shin_length * @sin(shin) + side * ankle_fore));
            const ankle_pitch = foot_angle + std.math.lerp(shin, 0.18 * shin + upright_tilt, gait_blend);
            leg.* = .{ .hip = hip, .knee = knee, .ankle = ankle, .pitch = sagittal * ankle_pitch + 0.65 * tuck };
            if (g.action != .roll or landing_roll) {
                const pitch = leg.pitch - tilt;
                const sole = sole_drop * @cos(pitch) + @max(heel_length * @sin(pitch), -toe_length * @sin(pitch));
                const walk_height = @max(sole, r.point(ankle).y - g.pos.y);
                const goal = g.pos.y + std.math.lerp(sole + side_lift, walk_height, sagittal);
                const plant = if (landing_roll) gait_blend else 1;
                const dy = (goal - r.point(ankle).y) * plant;
                leg.ankle.y += dy * c;
                leg.ankle.z -= dy * s;
                leg.ankle = rl.math.vector3Lerp(leg.ankle, v(side * 0.15, sole_drop + climb.rungOffset(side), 0.12), climb.weight);
                leg.pitch *= 1 - climb.weight;
                const solved = paper.twoBone(hip, leg.ankle, thigh, shin_length, v(0, 0, 1));
                leg.knee = solved.middle;
                leg.ankle = solved.end;
            }
        }
        return r;
    }

    const ready_hand = v(-0.405, 0.855, 0.155);
    const ready_shield_yaw: f32 = -0.95;
    const ready_shield_pitch: f32 = 0.08;

    // The hero standing still with the sword at carry: where its texture is laid out.
    fn resting(r: Rig) Rig {
        var rest = r;
        for (&rest.legs, [_]f32{ -1, 1 }) |*leg, side| {
            const hip = v(side * hip_x, hip_y, 0);
            const knee = add(hip, v(side * knee_out, -motion.Motion.thigh_length, 0));
            leg.* = .{ .hip = hip, .knee = knee, .ankle = add(knee, v(side * ankle_out, -motion.Motion.shin_length, side * ankle_fore)), .pitch = 0 };
        }
        rest.folds = @splat(@splat(v(0, 0, 0)));
        rest.grip = melee.carry.grip();
        rest.axis = melee.carry.axis();
        rest.edge = melee.carry.edgeDirection();
        rest.reach = melee.carry.reach;
        rest.hand = ready_hand;
        rest.shield_yaw = ready_shield_yaw;
        rest.shield_pitch = ready_shield_pitch;
        rest.bend = .{};
        rest.twist = .{};
        rest.breath = 0;
        return rest;
    }

    fn headLocal(r: *const Rig, a: V) V {
        return r.head.pitchAbout(r.look.yaw(a), head_pivot_y);
    }

    fn chest(r: *const Rig, a: V) V {
        var p = r.twist.yaw(r.bend.pitchAbout(a, melee.chest_pivot.y));
        p.y += r.breath;
        return p;
    }

    fn torso(r: *const Rig, a: V) V {
        return rl.math.vector3Lerp(a, r.chest(a), calc.ramp(a.y, 0.70, 1.10));
    }

    const hook = v(0.244, 0.946, 0.222);
    const lamp_drop: f32 = 0.172;
    pub fn lampCenter(r: *const Rig) V {
        return r.point(r.lamp.point(v(0, -lamp_drop, 0)));
    }

    pub fn point(r: *const Rig, a: V) V {
        return r.frame.point(a);
    }

    pub fn bladePoint(r: *const Rig, fraction: f32) V {
        const base = along(r.grip, r.axis, melee.blade_base_offset);
        return along(base, r.axis, fraction * r.reach);
    }
};

pub fn rollPitch(t: f32) f32 {
    return std.math.degreesToRadians(RollFlip.tuck_degrees * (1 - std.math.pow(f32, 1 - @min(1, t / 0.32), 2)) + RollFlip.spin_degrees * calc.ease(t, 0.06, 0.48) + RollFlip.land_degrees * calc.ease(t, 0.37, RollFlip.end));
}

const Map = struct {
    rig: *const Rig,
    upper: bool = false,
    on_head: bool = false,
    on_lamp: bool = false,

    pub const rod_sides = 6;

    pub fn point(m: Map, a: V) V {
        const local = if (m.on_head) m.rig.headLocal(a) else a;
        return m.rig.point(if (m.on_lamp) m.rig.lamp.point(a) else if (m.upper) m.rig.torso(local) else a);
    }

    pub fn uv(m: Map, band: u8, a: V) rl.Vector2 {
        if (band != wardrobe.steel_band) return paper.uv(band, a);
        const local = difference(a, m.rig.grip);
        return .init(wardrobe.bandOffset(wardrobe.steel_band) + rl.math.vector3DotProduct(local, m.rig.edge), rl.math.vector3DotProduct(local, m.rig.axis));
    }
};

const Paper = paper.Figure(Map);

// Edge 2–3 runs across the front of the brim on the shield-hand side.
fn brimWithNotch(edge: [8]V, tip: V) [11]V {
    const a = edge[2];
    const span = difference(edge[3], a);
    return edge[0..3].* ++ [_]V{ along(a, span, 0.31), tip, along(a, span, 0.63) } ++ edge[3..].*;
}

fn hat(p: anytype, color: u24) void {
    const center = v(-0.015, 1.55, 0.015);
    var outer = ring(8, center, 0.55, 0.35);
    var under = outer;
    for (&outer, &under) |*top, *bottom| {
        top.y += 0.056 * top.x - 0.10 * top.z + 0.052 * top.x * top.x;
        bottom.y = top.y - 0.026;
    }
    const foot = ring(8, v(-0.01, 1.60, 0.005), 0.276, 0.234);
    const rim_mid = rl.math.vector3Lerp(outer[2], outer[3], 0.50);
    const foot_mid = rl.math.vector3Lerp(foot[2], foot[3], 0.50);
    const tip = rl.math.vector3Lerp(rim_mid, foot_mid, 0.49);
    const rim = brimWithNotch(outer, tip);
    const underside = brimWithNotch(under, v(tip.x, tip.y - 0.026, tip.z));
    const inner_edge = brimWithNotch(foot, foot_mid);
    p.fan(v(0, 1.555, 0), &underside, 0x68566d);
    p.join(&underside, &rim, ink);
    p.join(&rim, &inner_edge, color);
    const band = ring(8, v(-0.006, 1.627, 0.008), 0.27, 0.23);
    p.join(&foot, &band, 0x69576e);
    const shoulder = ring(8, v(0.013, 1.73, -0.003), 0.233, 0.198);
    const crown = ring(8, v(0.067, 1.835, -0.016), 0.15, 0.136);
    p.join(&band, &shoulder, color);
    p.join(&shoulder, &crown, color);
    p.fan(v(0.088, 1.865, -0.015), &crown, color);
}

fn head(p: Paper) void {
    const chin = ring(7, v(0, 1.245, 0.043), 0.143, 0.14);
    const cheeks = ring(7, v(0, 1.325, 0.034), 0.235, 0.196);
    const temple = ring(7, v(0, 1.535, 0.018), 0.253, 0.217);
    p.join(&chin, &cheeks, skin);
    p.join(&cheeks, &temple, skin);
    p.fan(v(0, 1.232, 0.043), &chin, leather);
    var hairline = ring(7, v(0, 0, 0.018), 0.254, 0.224);
    for (&hairline) |*a| a.y = 1.385 + 0.50 * a.z;
    const roots = ring(7, v(0, 1.56, 0.018), 0.258, 0.224);
    p.join(&hairline, &roots, 0x665340);
    for (hairline, 0..) |a, i| {
        const b = hairline[(i + 1) % hairline.len];
        const tip = v(a.x * 0.34 + b.x * 0.66, (a.y + b.y) * 0.5 - 0.054, a.z * 0.34 + b.z * 0.66);
        p.tri(a, b, tip, if (i % 3 == 0) 0x493d35 else 0x705b46);
    }
    const mouth = v(0.002, 1.35, 0.238);
    p.tri(v(-0.071, 1.338, 0.222), mouth, v(0, 1.336, 0.239), ink);
    p.tri(mouth, v(0.062, 1.339, 0.225), v(0, 1.336, 0.239), ink);
}

fn patchedCapePanel(p: Paper, panel: [4]V, color: u24) void {
    const lerp = rl.math.vector3Lerp;
    // Coordinates run across the fold and down toward the hem.
    const corners = [_][2]f32{ .{ 0.25, 0.43 }, .{ 0.68, 0.39 }, .{ 0.72, 0.66 }, .{ 0.29, 0.72 } };
    var patch: [4]V = undefined;
    var inset: [4]V = undefined;
    for (&patch, corners) |*point, uv| {
        point.* = lerp(lerp(panel[0], panel[1], uv[0]), lerp(panel[3], panel[2], uv[0]), uv[1]);
    }
    const center = lerp(lerp(patch[0], patch[2], 0.5), lerp(patch[1], patch[3], 0.5), 0.5);
    for (&inset, patch) |*point, corner| point.* = lerp(corner, center, 0.12);
    p.join(&panel, &patch, color);
    for (patch, 0..) |a, i| {
        const j = (i + 1) % patch.len;
        var outer = a;
        var inner = inset[i];
        for ([_]f32{ 0.18, 0.34, 0.65, 0.81, 1 }, 0..) |t, segment| {
            const next_outer = lerp(a, patch[j], t);
            const next_inner = lerp(inset[i], inset[j], t);
            p.quad(outer, next_outer, next_inner, inner, if (segment % 2 == 1) 0xd5c494 else 0x706e52);
            outer = next_outer;
            inner = next_inner;
        }
    }
    p.quad(inset[0], inset[1], inset[2], inset[3], 0xb2a277);
}

fn clothes(body: Paper) void {
    var p = body;
    const waist = ring(8, v(0, 0.885, 0), 0.245, 0.154);
    var hips = ring(8, v(0, 0.53, -0.009), 0.245, 0.157);
    for (&hips) |*a| a.y += 0.075 * a.x - 0.13 * a.z;
    p.join(&hips, &waist, undershirt);
    p.fan(v(0, 0.52, -0.009), &hips, 0x674a39);
    const inner = ring(8, v(0, 1.09, 0), 0.26, 0.167);
    p.join(&waist, &inner, undershirt);
    var neck: [12]V = undefined;
    var upper: [12]V = undefined;
    var skirt: [12]V = undefined;
    const levels = [_]f32{ 0.925, 0.57, 0.415, 0.52, 0.52, 0.50, 0.49, 0.50, 0.52, 0.52, 0.415, 0.57 };
    for (&upper, &skirt, levels, 0..) |*a, *b, y, i| {
        const angle = @as(f32, @floatFromInt(i)) * std.math.tau / 12;
        const side = @sin(angle);
        const depth = @cos(angle);
        neck[i] = v(0.168 * side, 1.27, 0.135 * depth);
        a.* = v(0.33 * side, melee.shoulder_y, 0.20 * depth);
        const loose = p.map.rig.folds[hem_row][if (side < 0) @as(usize, 0) else motion.fold_columns - 1];
        b.* = along(v(0.337 * side, y, 0.211 * depth + 0.052 * @max(0, depth)), loose, (melee.shoulder_y - y) * 0.16);
    }
    p = body.painted(.coat);
    p.join(&skirt, &upper, plum);
    p.join(&upper, &neck, plum);
    p = body.painted(.cape);
    const seam = [motion.fold_columns]V{ v(-0.315, 1.13, -0.104), v(-0.147, 1.245, -0.189), v(0.06, 1.255, -0.19), v(0.302, 1.15, -0.105) };
    var fold = [motion.fold_columns]V{ v(-0.346, 0.83, -0.216), v(-0.134, 0.85, -0.281), v(0.073, 0.87, -0.295), v(0.322, 0.78, -0.239) };
    var hem = [motion.fold_columns]V{ v(-0.358, 0.53, -0.262), v(-0.153, 0.631, -0.323), v(0.101, 0.408, -0.348), v(0.394, 0.245, -0.34) };
    for (&fold, &hem, p.map.rig.folds[0], p.map.rig.folds[hem_row]) |*a, *b, top, bottom| {
        a.* = add(a.*, top);
        b.* = add(b.*, bottom);
    }
    for (0..motion.fold_columns - 1) |i| {
        const col = if (i == 0) @as(u24, 0x81926a) else moss;
        p.quad(seam[i], seam[i + 1], fold[i + 1], fold[i], col);
        if (i == 2) {
            patchedCapePanel(p, .{ fold[i], fold[i + 1], hem[i + 1], hem[i] }, col);
        } else p.quad(fold[i], fold[i + 1], hem[i + 1], hem[i], col);
    }
    p.tri(seam[0], fold[0], v(-0.19, 1.23, 0.135), moss);
    const last = motion.fold_columns - 1;
    p.tri(seam[last], v(0.19, 1.23, 0.135), fold[last], moss);
    const collar = ring(10, v(0, 1.277, 0.015), 0.204, 0.188);
    var cowl = ring(10, v(0, 1.176, 0.015), 0.358, 0.257);
    for (&cowl) |*a| a.y -= 0.42 * @max(a.z, 0);
    p.join(&cowl, &collar, leaf);
    p.fan(v(0, 1.275, 0.015), &collar, leaf);
}

fn bootRim(leg: Joint, height: f32) [5]V {
    const profile = [_][2]f32{ .{ 0.13, 0.14 }, .{ 0, toe_length }, .{ -0.13, 0.14 }, .{ -0.095, -heel_length }, .{ 0.095, -heel_length } };
    var rim: [5]V = undefined;
    const c = @cos(leg.pitch);
    const s = @sin(leg.pitch);
    for (&rim, profile) |*p, xz| {
        p.* = v(leg.ankle.x + xz[0], @max(0.014, leg.ankle.y + height * c + xz[1] * s), leg.ankle.z + xz[1] * c - height * s);
    }
    return rim;
}

fn boots(p: Paper) void {
    for ([_]f32{ -1, 1 }, p.map.rig.legs) |s, leg| {
        const sole = bootRim(leg, -sole_drop);
        const upper = bootRim(leg, -0.080);
        const foot = rl.math.vector3Lerp(sole[1], rl.math.vector3Lerp(sole[3], sole[4], 0.5), 0.5);
        const ankle = ring(5, leg.ankle, 0.105, 0.107);
        const knee = ring(5, leg.knee, 0.121, 0.12);
        const hip = ring(5, leg.hip, 0.132, 0.139);
        p.join(&sole, &upper, ink);
        p.fan(foot, &sole, ink);
        p.join(&upper, &ankle, leather);
        p.join(&ankle, &knee, 0x746455);
        p.join(&knee, &hip, leather);
        p.fan(v(s * 0.128, hip_y, -0.008), &hip, leather);
    }
}

const Arm = struct {
    shoulder: V,
    elbow: V,
    wrist: V,
    hinge: V,

    fn solve(shoulder: V, hand: V, grip_axis: V, side: f32) Arm {
        const toward = rl.math.vector3Normalize(difference(shoulder, hand));
        const back = rl.math.vector3Normalize(along(toward, grip_axis, -0.8 * rl.math.vector3DotProduct(toward, grip_axis)));
        const wrist = along(hand, back, 0.082);
        const line = difference(wrist, shoulder);
        const distance = rl.math.vector3Length(line);
        const aim = rl.math.vector3Scale(line, 1 / distance);
        const pole = v(0.58 * side, -0.80, -0.68);
        const out = paper.orthogonal(pole, aim);
        const elbow = bendPoint(shoulder, aim, distance, melee.upper_arm_length, melee.forearm_length, out);
        return .{ .shoulder = shoulder, .elbow = elbow, .wrist = wrist, .hinge = rl.math.vector3Normalize(rl.math.vector3CrossProduct(aim, out)) };
    }
};

fn armAndGlove(p: Paper, hand: V, axis: V, side: f32) void {
    const sleeve = p.painted(.coat);
    const arm = Arm.solve(p.map.rig.torso(melee.shoulderSocket(side)), hand, axis, side);
    const upper = rl.math.vector3Normalize(difference(arm.elbow, arm.shoulder));
    const lower = rl.math.vector3Normalize(difference(arm.wrist, arm.elbow));
    const bend = rl.math.vector3Normalize(add(upper, lower));
    const top = section(4, arm.shoulder, arm.hinge, rl.math.vector3CrossProduct(upper, arm.hinge), 0.115, 0.122);
    const elbow = section(4, arm.elbow, arm.hinge, rl.math.vector3CrossProduct(bend, arm.hinge), 0.086, 0.092);
    const fore = rl.math.vector3CrossProduct(lower, arm.hinge);
    const cuff = section(4, rl.math.vector3Lerp(arm.elbow, arm.wrist, 0.56), arm.hinge, fore, 0.084, 0.080);
    const seam = section(4, rl.math.vector3Lerp(arm.elbow, arm.wrist, 0.63), arm.hinge, fore, 0.079, 0.076);
    const wrist = section(4, arm.wrist, arm.hinge, fore, 0.057, 0.061);
    sleeve.fan(arm.shoulder, &top, plum);
    sleeve.join(&top, &elbow, plum);
    sleeve.join(&elbow, &cuff, plum);
    sleeve.join(&cuff, &seam, 0x76627d);
    p.join(&seam, &wrist, leather);

    const palm = section(4, hand, arm.hinge, fore, 0.112, 0.109);
    const knuckles = section(4, along(hand, lower, 0.069), arm.hinge, fore, 0.092, 0.087);
    p.join(&wrist, &palm, leather);
    p.join(&palm, &knuckles, leather);
    p.quad(knuckles[0], knuckles[1], knuckles[2], knuckles[3], 0x79634e);
}

const Shield = struct {
    normal: V,
    right: V,
    up: V,
    handle: V,
    const offset: f32 = 0.125;
    const rx: f32 = 0.315;
    const ry: f32 = 0.329;

    fn init(r: *const Rig) Shield {
        const x = @sin(r.shield_yaw);
        const z = @cos(r.shield_yaw);
        const s = @sin(r.shield_pitch);
        const c = @cos(r.shield_pitch);
        const right = v(z, 0, -x);
        const up = v(-x * s, c, -z * s);
        return .{ .normal = v(x * c, s, z * c), .right = right, .up = up, .handle = rl.math.vector3Normalize(along(up, right, 0.28)) };
    }
};

fn buckler(p: Paper, hand: V, frame: Shield) void {
    const n = frame.normal;
    const center = along(hand, n, Shield.offset);
    const back = section(12, along(center, n, -0.032), frame.right, frame.up, 0.313, 0.327);
    const rim = section(12, center, frame.right, frame.up, Shield.rx, Shield.ry);
    const face = section(12, along(center, n, 0.011), frame.right, frame.up, 0.295, 0.308);
    p.fan(along(center, n, -0.032), &back, 0x926b48);
    p.join(&back, &rim, ink);
    p.join(&rim, &face, 0x805c41);
    p.fan(along(center, n, 0.031), &face, 0xbd8a57);
    const boss = section(8, along(center, n, 0.032), frame.right, frame.up, 0.061, 0.063);
    p.fan(along(center, n, 0.056), &boss, 0x897155);
    for ([_]f32{ -1, 1 }) |sign| {
        const end = along(hand, frame.handle, 0.118 * sign);
        p.rod(end, along(end, n, 0.096), 0.019, 0.019, 0x62513f);
    }
    p.rod(along(hand, frame.handle, -0.121), along(hand, frame.handle, 0.121), 0.028, 0.028, 0x594533);
}

fn blade(p: Paper) void {
    const hand = p.map.rig.grip;
    const axis = p.map.rig.axis;
    const across = p.map.rig.edge;
    const normal = rl.math.vector3CrossProduct(across, axis);
    const base = p.map.rig.bladePoint(0);
    const bevel = p.map.rig.bladePoint(bevel_fraction);
    const tip = p.map.rig.bladePoint(1);
    const left = along(base, across, blade_back);
    const right = along(base, across, blade_half_width);
    const outer = along(bevel, across, bevel_outer);
    const inner = along(bevel, across, bevel_inner);
    const steel = p.banded(wardrobe.steel_band);
    for ([_]f32{ -1, 1 }) |side| {
        const ridge = along(along(base, across, ridge_offset), normal, side * ridge_height);
        const ridge_end = along(along(bevel, across, bevel_ridge_offset), normal, side * bevel_ridge_height);
        steel.quad(left, ridge, ridge_end, inner, 0xf0e9d6);
        steel.quad(ridge, right, outer, ridge_end, 0x91b3ac);
        steel.tri(inner, ridge_end, tip, 0xe8e8d6);
        steel.tri(ridge_end, outer, tip, 0x819e95);
    }
    const pommel = along(hand, axis, -0.112);
    p.rod(pommel, base, 0.033, 0.033, 0x624b39);
    p.rod(along(pommel, axis, -0.018), along(pommel, axis, 0.014), 0.044, 0.044, 0x88725c);
    const lip = [_]V{ along(along(base, across, -0.155), axis, -0.038), along(base, across, -0.152), along(base, across, 0.148), along(along(base, across, 0.154), axis, -0.044) };
    var front = lip;
    var back = lip;
    for (&front, &back) |*a, *b| {
        a.* = along(a.*, normal, 0.029);
        b.* = along(b.*, normal, -0.029);
    }
    p.quad(front[0], front[1], front[2], front[3], ink);
    p.quad(back[0], back[1], back[2], back[3], ink);
    p.join(&front, &back, 0x6b5749);
}

fn beltLantern(body: Paper) void {
    var tab = body;
    tab.map.upper = true;
    const pin = Rig.hook;
    const tangent = v(0.021, 0, -0.013);
    const anchor = add(pin, v(-0.031, 0.048, -0.067));
    tab.quad(along(anchor, tangent, -1), along(anchor, tangent, 1), along(pin, tangent, 1), along(pin, tangent, -1), 0x614338);
    var p = body;
    p.map.on_lamp = true;
    p.flash = false;
    const metal: u24 = 0x4f443c;
    const brass: u24 = 0x8c704c;
    const rim = section(8, v(0, -0.029, 0), v(1, 0, 0), v(0, 1, 0), 0.032, 0.040);
    const hole = section(8, v(0, -0.029, 0.002), v(1, 0, 0), v(0, 1, 0), 0.020, 0.027);
    p.join(&rim, &hole, brass);
    const neck = ring(6, v(0, -0.077, 0), 0.026, 0.026);
    const crown = ring(6, v(0, -0.106, 0), 0.086, 0.086);
    const ledge = ring(6, v(0, -0.119, 0), 0.085, 0.085);
    const top = ring(6, v(0, -0.123, 0), 0.073, 0.073);
    const bottom = ring(6, v(0, -0.219, 0), 0.060, 0.060);
    const foot = ring(6, v(0, -0.227, 0), 0.068, 0.068);
    const base = ring(6, v(0, -0.247, 0), 0.047, 0.047);
    p.fan(v(0, -0.06, 0), &neck, brass);
    p.join(&neck, &crown, metal);
    p.join(&crown, &ledge, brass);
    p.join(&ledge, &top, metal);
    for (top, 0..) |a, i| {
        const j = (i + 1) % top.len;
        const b = top[j];
        const c = bottom[j];
        const d = bottom[i];
        const lx = rl.math.vector3Lerp(d, c, 0.13);
        const rx = rl.math.vector3Lerp(d, c, 0.87);
        const tl = rl.math.vector3Lerp(a, b, 0.13);
        const tr = rl.math.vector3Lerp(a, b, 0.87);
        const l = rl.math.vector3Lerp(lx, tl, 0.82);
        const r = rl.math.vector3Lerp(rx, tr, 0.82);
        const apex = rl.math.vector3Lerp(tl, tr, 0.50);
        p.quad(d, lx, tl, a, metal);
        p.quad(rx, c, b, tr, metal);
        p.tri(tl, apex, l, metal);
        p.tri(apex, tr, r, metal);
        p.quad(lx, rx, r, l, 0xffc46a);
        p.tri(l, r, apex, 0xf3ab4e);
    }
    p.join(&bottom, &foot, brass);
    p.join(&foot, &base, metal);
    p.fan(v(0, -0.252, 0), &base, metal);
}

pub fn loadPaper() !rl.Texture2D {
    const image = try rl.loadImageFromMemory(".png", @embedFile("assets/hero-paper.png"));
    defer rl.unloadImage(image);
    var texture = try rl.loadTextureFromImage(image);
    rl.genTextureMipmaps(&texture);
    rl.setTextureFilter(texture, .trilinear);
    rl.setTextureWrap(texture, .repeat);
    return texture;
}

fn dress(rig: *const Rig, flash: bool, mesh: *paper.Mesh) void {
    emit(.{ .map = .{ .rig = rig }, .flash = flash, .mesh = mesh.start() });
    const key = paper.Mesh.LayoutKey{ .shape = .hero, .flash = flash };
    if (mesh.drapeCached(key)) return;
    const rest = rig.resting();
    emit(.{ .map = .{ .rig = &rest }, .flash = flash, .mesh = paper.restLayout() });
    mesh.cacheDrape(key);
}

pub fn build(rig: *const Rig, flash: bool, mesh: *paper.Mesh) !void {
    dress(rig, flash, mesh);
    try mesh.upload();
}

fn emit(p: Paper) void {
    const rig = p.map.rig;
    const grip = rig.grip;
    const hand = rig.hand;
    boots(p);
    var upper = p;
    upper.map.upper = true;
    clothes(upper);
    const shield = Shield.init(rig);
    armAndGlove(p, grip, rig.axis, 1);
    armAndGlove(p, hand, shield.handle, -1);
    upper.map.on_head = true;
    head(upper);
    hat(upper.painted(.hat), lavender);
    beltLantern(p);
    buckler(p, hand, shield);
    blade(p);
}

test "texture rides with the hero's legs, arms, cape and sword instead of sliding over them" {
    const area = try arena.testArena();
    defer area.destroy();
    const art = @import("art.zig");
    var g = sim.Game.with(.{ .pos = sim.zero, .face = v(0, 0, 1) }, area);
    g.clearFoes();
    var still = paper.Mesh{};
    defer still.deinit();
    var moving = paper.Mesh{};
    defer moving.deinit();
    dress(&art.Actors.init(&g, area).rig, false, &still);
    for (0..40) |_| g.update(.{ .move = v(1, 0, 0.4), .aim = v(0, 0, 1) }, area);
    g.update(.{ .attack = true, .aim = v(0, 0, 1) }, area);
    for (0..12) |_| g.update(.{ .move = v(1, 0, 0.4) }, area);
    const pose = art.Actors.init(&g, area).rig;
    dress(&pose, false, &moving);
    try paper.expectPaintedOn(still.vertices.items, moving.vertices.items);
    dress(&pose, false, &still);
    try std.testing.expectEqualSlices(paper.Vertex, moving.vertices.items, still.vertices.items);
}

test "hip lantern stays suspended at fixed length as the hero moves and guards" {
    const area = try arena.testArena();
    defer area.destroy();
    var g = sim.Game.fresh(area);
    for (0..36) |_| g.update(.{ .guard = true, .move = v(1, 0, 0) }, area);
    const r = Rig.init(&g, 0.19, 0.03, .{ .yaw = 0.4, .pitch = 0.6, .reach = 1 }, area);
    const pin = r.point(r.torso(Rig.hook));
    try std.testing.expectApproxEqAbs(Rig.lamp_drop, rl.math.vector3Distance(pin, r.lampCenter()), 0.00001);
    var same = r;
    same.hand = v(0.22, 1.25, 0.3);
    try std.testing.expectEqual(r.lampCenter(), same.lampCenter());
}

test "a sidestep grapevines: planted feet hold, the crossing leg passes in front and its partner behind" {
    const area = try arena.testArena();
    defer area.destroy();
    for ([_]f32{ -1, 1 }) |dir| for ([_]bool{ false, true }) |guard| {
        var g = sim.Game.with(.{ .pos = sim.zero, .face = v(0, 0, 1) }, area);
        const speed = if (guard) motion.guard_speed else motion.walk_speed;
        const delta = v(dir * speed * sim.tick, 0, 0);
        const ticks = 120;
        var cycles: f32 = 0;
        var last_plant: [2]?V = .{ null, null };
        var planted_ticks: usize = 0;
        var crossed = false;
        var opened = false;
        var lift: f32 = 0;
        var front: f32 = -1;
        var back: f32 = 1;
        for (0..ticks * 2) |i| {
            const before = g.motion.gait;
            g.pos = add(g.pos, delta);
            g.motion.step(delta, g.face, g.face, true, guard, 0, @as(f32, @floatFromInt(i)) * sim.tick, sim.tick);
            if (i < ticks) continue;
            cycles += @mod(g.motion.gait - before, 1);
            const r = @import("art.zig").Actors.init(&g, area).rig;
            const gap = r.legs[1].ankle.x - r.legs[0].ankle.x;
            if (gap > 2 * hip_x) opened = true;
            if (gap < -0.05) crossed = true;
            for (r.legs, [_]f32{ -1, 1 }, 0..) |leg, side, k| {
                if (motion.strafeFoot(g.motion.gait + @as(f32, @floatFromInt(k)) * 0.5).arc < 0.97) continue;
                const fore = leg.ankle.z - side * ankle_fore;
                if (side * g.motion.lateral < 0) front = @max(front, fore) else back = @min(back, fore);
            }
            for (r.legs, &last_plant) |leg, *previous| {
                var clearance = std.math.inf(f32);
                for (bootRim(leg, -sole_drop)) |p| clearance = @min(clearance, r.point(p).y - g.pos.y);
                try std.testing.expect(clearance >= -0.003);
                lift = @max(lift, clearance);
                const foot = r.point(leg.ankle);
                if (@abs(clearance) < 0.0001) {
                    if (previous.*) |before_foot| {
                        try std.testing.expectApproxEqAbs(before_foot.x, foot.x, 0.002);
                        planted_ticks += 1;
                    }
                    previous.* = foot;
                } else previous.* = null;
            }
        }
        try std.testing.expectApproxEqAbs(speed * ticks * sim.tick / motion.strafe_cycle, cycles, 0.015);
        try std.testing.expect(crossed and opened);
        const scale = motion.Motion.leg_length / 0.884;
        try std.testing.expect(front > 0.05 * scale and back < -0.05 * scale and front - back > 0.25 * scale);
        try std.testing.expect(lift > 0.8 * motion.strafe_clear);
        try std.testing.expect(@as(f32, @floatFromInt(planted_ticks)) > 0.8 * 2 * ticks * motion.strafe_stance);
    };
}

test "directional gait keeps both leg segments rigid and the carried sword above ground" {
    const area = try arena.testArena();
    defer area.destroy();
    const art = @import("art.zig");
    for ([_]V{ v(0, 0, 0.46), v(0, 0, 1), v(0, 0, -1), v(1, 0, 0), v(-0.7, 0, 0.7) }) |move| {
        var g = sim.Game.with(.{ .pos = sim.zero, .face = v(0, 0, 1) }, area);
        g.clearFoes();
        for (0..120) |_| {
            g.update(.{ .move = move, .aim = v(0, 0, 1) }, area);
            const r = art.Actors.init(&g, area).rig;
            for (r.legs) |leg| {
                try std.testing.expectApproxEqAbs(motion.Motion.thigh_length, rl.math.vector3Distance(leg.hip, leg.knee), 0.0001);
                try std.testing.expectApproxEqAbs(motion.Motion.shin_length, rl.math.vector3Distance(leg.knee, leg.ankle), 0.0001);
            }
            try std.testing.expect(r.point(r.bladePoint(1)).y > g.pos.y);
        }
    }
}

test "arms keep their bone lengths and the blade clears the floor and buckler during combat" {
    const area = try arena.testArena();
    defer area.destroy();
    const art = @import("art.zig");
    for ([_]sim.Action{ .idle, .swing, .heavy, .roll }) |action| {
        var g = sim.Game.with(.{ .pos = sim.zero, .face = v(0, 0, 1), .action = action, .duration = 1 }, area);
        for (0..101) |i| {
            const t = @as(f32, @floatFromInt(i)) / 100;
            g.timer = 1 - t;
            g.motion.guard = if (action == .idle) t else 0;
            const actors = art.Actors.init(&g, area);
            const rig = &actors.rig;
            const shield = Shield.init(rig);
            for ([_]f32{ 1, -1 }, [_]V{ rig.grip, rig.hand }, [_]V{ rig.axis, shield.handle }) |side, hand, axis| {
                const arm = Arm.solve(rig.torso(melee.shoulderSocket(side)), hand, axis, side);
                try std.testing.expectApproxEqAbs(melee.upper_arm_length, rl.math.vector3Distance(arm.shoulder, arm.elbow), 0.003);
                try std.testing.expectApproxEqAbs(melee.forearm_length, rl.math.vector3Distance(arm.elbow, arm.wrist), 0.003);
            }
            try std.testing.expectApproxEqAbs(@as(f32, 0), rl.math.vector3DotProduct(rig.axis, rig.edge), 1e-5);
            const center = along(rig.hand, shield.normal, Shield.offset);
            for (0..25) |j| {
                const fraction = @as(f32, @floatFromInt(j)) / 24;
                const spine = rig.bladePoint(fraction);
                for ([_]f32{ -1, 0, 1 }) |edge| {
                    const p = along(spine, rig.edge, edge * blade_half_width * @min(1, (1 - fraction) / (1 - bevel_fraction)));
                    if (rig.point(p).y < 0) {
                        std.debug.print("floor contact {s} t={d:.2} height={d:.3}\n", .{ @tagName(action), t, rig.point(p).y });
                        return error.SwordTouchesFloor;
                    }
                    const delta = difference(p, center);
                    const x = rl.math.vector3DotProduct(delta, shield.right) / Shield.rx;
                    const y = rl.math.vector3DotProduct(delta, shield.up) / Shield.ry;
                    if (@abs(rl.math.vector3DotProduct(delta, shield.normal)) <= 0.045 and x * x + y * y <= 1) {
                        std.debug.print("shield contact {s} t={d:.2} p={any} hand={any}\n", .{ @tagName(action), t, p, rig.hand });
                        return error.SwordTouchesShield;
                    }
                }
            }
        }
    }
}

test "both toes point forward through walk and run" {
    const area = try arena.testArena();
    defer area.destroy();
    const art = @import("art.zig");
    for ([_]bool{ false, true }) |running| {
        var g = sim.Game.with(.{ .face = v(1, 0, 0) }, area);
        for (0..180) |_| {
            g.update(.{ .move = v(1, 0, 0), .run = running }, area);
            const r = art.Actors.init(&g, area).rig;
            for (r.legs) |leg| {
                const sole = bootRim(leg, -sole_drop);
                const heel = r.point(rl.math.vector3Lerp(sole[3], sole[4], 0.5));
                const toe = r.point(sole[1]);
                try std.testing.expect(rl.math.vector3DotProduct(sim.dirXZ(heel, toe), g.face) > 0.999);
            }
        }
    }
}

test "the heavy swing clears the hat through the lift and follow-through" {
    const area = try arena.testArena();
    defer area.destroy();
    const Probe = struct {
        rig: *const Rig,
        hit: bool = false,

        fn face(p: *@This(), a: V, b: V, c: V) void {
            const r = p.rig;
            const va = r.torso(r.headLocal(a));
            const vb = r.torso(r.headLocal(b));
            const vc = r.torso(r.headLocal(c));
            const base = r.bladePoint(0);
            const bevel = r.bladePoint(bevel_fraction);
            const tip = r.bladePoint(1);
            const normal = rl.math.vector3CrossProduct(r.edge, r.axis);
            for (
                [_]f32{ blade_back, blade_back / 2, ridge_offset, ridge_offset, blade_half_width / 2, blade_half_width },
                [_]f32{ 0, 0, -ridge_height, ridge_height, 0, 0 },
                [_]f32{ bevel_inner, bevel_inner / 2, bevel_ridge_offset, bevel_ridge_offset, bevel_outer / 2, bevel_outer },
                [_]f32{ 0, 0, -bevel_ridge_height, bevel_ridge_height, 0, 0 },
            ) |offset, ridge, bevel_offset, bevel_ridge| {
                const root = along(along(base, r.edge, offset), normal, ridge);
                const mid = along(along(bevel, r.edge, bevel_offset), normal, bevel_ridge);
                for ([_]V{ root, mid }, [_]V{ mid, tip }) |from, to| {
                    const ray = rl.Ray{ .position = from, .direction = rl.math.vector3Normalize(difference(to, from)) };
                    const hit = rl.getRayCollisionTriangle(ray, va, vb, vc);
                    if (hit.hit and hit.distance <= rl.math.vector3Distance(from, to)) p.hit = true;
                }
            }
        }
        pub fn tri(p: *@This(), a: V, b: V, c: V, _: u24) void {
            p.face(a, b, c);
        }
        const fan = paper.fan;
        const join = paper.join;
    };
    var g = sim.Game.with(.{ .action = .heavy, .duration = 1 }, area);
    for (0..201) |i| {
        g.timer = 1 - @as(f32, @floatFromInt(i)) / 200;
        const r = @import("art.zig").Actors.init(&g, area).rig;
        var probe = Probe{ .rig = &r };
        hat(&probe, plum);
        if (probe.hit) {
            std.debug.print("hat contact at heavy phase {d:.3}\n", .{g.actionProgress()});
            return error.SwordTouchesHat;
        }
    }
}

test "the hat clears the ground during a roll out of a guarded strafe" {
    const area = try arena.testArena();
    defer area.destroy();
    const FloorProbe = struct {
        rig: *const Rig,
        min_y: f32 = std.math.inf(f32),

        fn vertices(p: *@This(), points: []const V) void {
            for (points) |point| {
                const posed = p.rig.torso(p.rig.headLocal(point));
                p.min_y = @min(p.min_y, p.rig.point(posed).y);
            }
        }
        pub fn tri(p: *@This(), a: V, b: V, c: V, _: u24) void {
            p.vertices(&.{ a, b, c });
        }
        const fan = paper.fan;
        const join = paper.join;
    };
    var g = sim.Game.with(.{ .pos = sim.zero, .face = v(0, 0, 1) }, area);
    g.clearFoes();
    for (0..68) |_| g.update(.{ .guard = true, .move = v(1, 0, 0), .aim = v(0, 0, 1) }, area);
    g.update(.{ .roll = true, .move = v(1, 0, 0) }, area);
    while (g.action == .roll) {
        const r = @import("art.zig").Actors.init(&g, area).rig;
        var probe = FloorProbe{ .rig = &r };
        hat(&probe, plum);
        try std.testing.expect(probe.min_y >= arena.floor_y);
        g.update(.{ .move = v(1, 0, 0), .aim = v(0, 0, 1) }, area);
    }
}
