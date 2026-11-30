const std = @import("std");
const rl = @import("raylib");
const V = rl.Vector3;
const v = V.init;
const gl = rl.gl;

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

fn add(a: V, b: V) V {
    return v(a.x + b.x, a.y + b.y, a.z + b.z);
}

fn difference(a: V, b: V) V {
    return v(a.x - b.x, a.y - b.y, a.z - b.z);
}

const along = paper.along;
const ring = paper.ring;
const section = paper.section;

const sim = @import("game.zig");
const melee = @import("melee.zig");
const motion = @import("hero_motion.zig");
const Folds = motion.Folds;
const Joint = struct { hip: V, knee: V, ankle: V, pitch: f32 };
const toe_length: f32 = 0.27;
const heel_length: f32 = 0.144;
const sole_drop: f32 = 0.135;

fn sample(keys: [8]f32, phase: f32) f32 {
    const u = @mod(phase, 1) * 8;
    const index: usize = @intFromFloat(u);
    return std.math.degreesToRadians(std.math.lerp(keys[index], keys[(index + 1) % 8], u - @floor(u)));
}

pub const Rig = struct {
    origin: V,
    x: V,
    y: V,
    z: V,
    legs: [2]Joint,
    folds: Folds,
    grip: V,
    hand: V,
    axis: V,
    reach: f32,
    edge: V,
    shield_yaw: f32,
    shield_pitch: f32,
    lamp_x: V,
    lamp_y: V,
    lamp_z: V,
    bend_sin: f32,
    bend_cos: f32,
    twist_sin: f32,
    twist_cos: f32,
    head_sin: f32,
    head_cos: f32,
    look_sin: f32,
    look_cos: f32,
    breath: f32,

    pub fn init(g: *const sim.Game, tilt: f32, bob: f32, stroke: melee.Stroke) Rig {
        const t = g.actionProgress();
        const tuck = if (g.action == .roll) melee.ease(t, 0, 0.19) * (1 - melee.ease(t, 0.43, 0.86)) else 0;
        const c = @cos(tilt);
        const s = @sin(tilt);
        const f = g.face;
        const m = &g.motion;
        const swing = m.armSwing();
        const run = m.run();
        const striking = g.action == .heavy or g.action == .swing;
        const guard = m.guard;
        const impact = m.reaction_age;
        const u = std.math.clamp(impact / motion.reaction_time, 0, 1);
        const w = std.math.clamp((u - 0.33) / 0.67, 0, 1);
        const recoil = melee.ease(u, 0, 0.33) * (1 - w) * (1 - w) * @cos(std.math.tau * 0.75 * w) * guard;
        const block = if (m.reaction == .block) recoil else 0;
        const parry = if (m.reaction == .parry) recoil else 0;
        const sweep = if (m.reaction == .parry) (2 * melee.ease(u, 0.17, 0.49) - melee.ease(u, 0, 0.17)) * (1 - melee.ease(u, 0.49, 1)) * guard else 0;
        const hurt = if (g.action == .stagger) @sin(t * std.math.pi) else 0;
        const fall = melee.ease(g.fallProgress(), 0, 0.5);
        const bend = if (striking) stroke.bend else 0.76 * tuck + std.math.lerp(0.052 * m.forward, 0.419, run) * m.moving + 0.07 * guard - 0.15 * block - 0.22 * hurt + 0.977 * fall;
        const landing_roll = g.action == .roll and t >= 0.80;
        const gait_blend: f32 = if (landing_roll) melee.ease(t, 0.80, 0.96) else if (g.action == .idle and g.state == .playing and !g.guard) 1 else 0;
        const upright_tilt = if (landing_roll) tilt - std.math.tau else tilt;
        const lift = if (g.action == .heavy) melee.ease(t, 0.015, 0.29) * (1 - melee.ease(t, 0.42, 0.62)) else 0;
        const slash = if (g.action == .swing) melee.ease(t, 0.03, 0.26) * (1 - melee.ease(t, 0.32, 0.55)) else 0;
        const head_pitch = 0.45 * fall - 0.39 * lift - gait_blend * @max(0, upright_tilt + bend - 0.075);
        const look = 0.98 * lift - 0.22 * slash;
        const twist: f32 = switch (g.action) {
            .swing, .heavy => stroke.twist,
            .roll => -0.28 * tuck,
            else => 0.061 * @sin(m.gait * std.math.tau) * m.moving + 0.33 * guard - 0.18 * block - 0.60 * sweep + 0.21 * fall,
        };
        const off_ready = v(-0.405, 0.855 + 0.16 * run + 0.13 * hurt, 0.155 - (0.08 + 0.15 * run) * swing);
        const off_block = v(-0.115 - 0.14 * parry, 1.075 + 0.065 * block + 0.07 * parry, 0.405 - 0.12 * block + 0.075 * parry);
        const shield_hand = rl.math.vector3Lerp(off_ready, off_block, guard);
        const brace = if (striking) stroke.brace else guard * 0.50;
        const sx = @sin(m.lamp_side.value);
        const cx = @cos(m.lamp_side.value);
        const sz = @sin(m.lamp_fore.value);
        const cz = @cos(m.lamp_fore.value);
        var r = Rig{
            .origin = melee.worldPoint(g.pos, f, bob, melee.posePoint(v(0, 0, 0), tilt)),
            .x = v(-f.z, 0, f.x),
            .y = v(s * f.x, c, s * f.z),
            .z = v(c * f.x, -s, c * f.z),
            .legs = undefined,
            .folds = m.folds(),
            .edge = stroke.edgeDirection(),
            .shield_yaw = std.math.lerp(@as(f32, -0.95), -0.17, guard) - 0.64 * sweep,
            .shield_pitch = std.math.lerp(@as(f32, 0.08), 0.18, guard) + 0.27 * block - 0.62 * fall,
            .lamp_x = v(cx, sx, 0),
            .lamp_y = v(-sx * cz, cx * cz, -sz),
            .lamp_z = v(-sx * sz, cx * sz, cz),
            .bend_sin = @sin(bend),
            .bend_cos = @cos(bend),
            .twist_sin = @sin(twist),
            .twist_cos = @cos(twist),
            .head_sin = @sin(head_pitch),
            .head_cos = @cos(head_pitch),
            .look_sin = @sin(look),
            .look_cos = @cos(look),
            .breath = 0.009 * m.breath * (1 - m.moving),
            .grip = stroke.grip(),
            .hand = add(shield_hand, v(-0.07 * brace + 0.08 * tuck, -0.055 * brace + 0.13 * tuck + 0.10 * fall, -0.09 * brace + 0.11 * tuck)),
            .axis = stroke.axis(),
            .reach = stroke.reach,
        };
        if (g.action == .roll) {
            const bank = 0.46 * melee.ease(t, 0, 0.19) * (1 - melee.ease(t, 0.44, 0.79));
            const old_y = r.y;
            r.y = along(rl.math.vector3Scale(old_y, @cos(bank)), r.x, -@sin(bank));
            r.x = along(rl.math.vector3Scale(r.x, @cos(bank)), old_y, @sin(bank));
            r.origin = along(r.origin, difference(old_y, r.y), melee.pitch_pivot_y);
            r.hand = add(r.hand, v(-0.05 * tuck, 0.025 * tuck, 0.13 * tuck));
            r.shield_pitch -= 0.30 * tuck;
        }
        if (striking) {
            var hand = r.hand;
            hand.y += 0.075 * lift + 0.045 * slash;
            hand.x -= 0.055 * lift;
            if (g.action == .swing) hand.z -= 0.19 * melee.ease(t, melee.light_start, 0.51) * (1 - melee.ease(t, 0.62, 1));
            r.hand = r.chest(hand);
            r.shield_yaw += stroke.twist;
            r.shield_pitch -= 0.22 * lift + 0.16 * slash;
        }
        for (&r.legs, [_]f32{ -1, 1 }, 0..) |*leg, side, i| {
            const phase = m.gait + @as(f32, @floatFromInt(i)) * 0.5;
            const ph = if (m.forward >= 0) phase else -phase;
            const hip_angle = std.math.lerp(sample(.{ 25, 13, 3, -5, -10, -3, 12, 22 }, ph), sample(.{ 42, 25, 8, -8, 5, 35, 60, 55 }, ph), run);
            const knee_angle = std.math.lerp(sample(.{ 5, 18, 10, 4, 10, 38, 62, 30 }, ph), sample(.{ 26, 48, 40, 28, 62, 98, 80, 44 }, ph), run);
            const foot_angle = std.math.lerp(sample(.{ -2, -6, 2, 9, 6, -14, -6, -1 }, ph), sample(.{ -3, 10, 22, 2, -18, -6, 0, -2 }, ph), run);
            const sagittal = m.moving * @abs(m.forward);
            const q = @mod(phase, 1);
            const stance = motion.Motion.stance;
            const flight = @max(0, (q - stance) / (1 - stance));
            const arc = @sin(std.math.pi * flight);
            const sweep_x = if (q < stance) 1 - 2 * q / stance else -1 + 2 * melee.ease(flight, 0, 1) - 2 * (1 - stance) / stance * flight * (1 - flight) * (1 - flight);
            const cross = sweep_x * motion.Motion.strafe_reach * m.lateral * m.moving;
            const landing = if (q < stance) 0.122 * sweep_x else 0;
            const passing = if (side * m.lateral < 0) 0.663 * arc + landing else -0.175 * arc;
            const flex = sagittal * hip_angle + passing * @abs(m.lateral) * m.moving + tuck * (1.15 - side * 0.49) + brace * (0.18 - side * 0.20) + (1.134 - side * 0.087) * fall;
            const shin = flex - (sagittal * knee_angle + (1.57 + side * 0.15) * tuck + brace * 0.24 + (1.833 - side * 0.087) * fall);
            const hip = v(side * 0.14, 0.84, 0);
            const thigh = motion.Motion.thigh_length;
            const shin_length = motion.Motion.shin_length;
            const knee = add(hip, v(side * 0.015 + 0.5 * cross, -thigh * @cos(flex), thigh * @sin(flex)));
            const ankle = add(knee, v(side * 0.023 + 0.5 * cross, -shin_length * @cos(shin), shin_length * @sin(shin) + side * 0.033));
            const ankle_pitch = foot_angle + std.math.lerp(shin, 0.18 * shin + upright_tilt, gait_blend);
            leg.* = .{ .hip = hip, .knee = knee, .ankle = ankle, .pitch = sagittal * ankle_pitch + 0.65 * tuck };
            if (g.action != .roll or landing_roll) {
                const pitch = leg.pitch - tilt;
                const sole = sole_drop * @cos(pitch) + @max(heel_length * @sin(pitch), -toe_length * @sin(pitch));
                const walk_height = @max(sole, r.point(ankle).y - g.pos.y);
                const goal = g.pos.y + std.math.lerp(sole + arc * 0.052 * @abs(m.lateral) * m.moving, walk_height, sagittal);
                const plant = if (landing_roll) gait_blend else 1;
                const dy = (goal - r.point(ankle).y) * plant;
                leg.ankle.y += dy * c;
                leg.ankle.z -= dy * s;
                const line = difference(leg.ankle, hip);
                const aim = rl.math.vector3Normalize(line);
                const span = @min(rl.math.vector3Length(line), motion.Motion.leg_length);
                const along_leg = (span * span + thigh * thigh - shin_length * shin_length) / (2 * span);
                const pole = rl.math.vector3Normalize(along(v(0, 0, 1), aim, -aim.z));
                leg.knee = along(along(hip, aim, along_leg), pole, @sqrt(@max(0, thigh * thigh - along_leg * along_leg)));
                leg.ankle = along(hip, aim, span);
            }
        }
        return r;
    }

    fn headLocal(r: *const Rig, a: V) V {
        const h = a.y - 1.25;
        const x = a.x * r.look_cos + a.z * r.look_sin;
        const z = a.z * r.look_cos - a.x * r.look_sin;
        return v(x, 1.25 + h * r.head_cos - z * r.head_sin, h * r.head_sin + z * r.head_cos);
    }

    fn chest(r: *const Rig, a: V) V {
        const h = a.y - melee.chest_pivot.y;
        const z = h * r.bend_sin + a.z * r.bend_cos;
        return v(a.x * r.twist_cos + z * r.twist_sin, melee.chest_pivot.y + h * r.bend_cos - a.z * r.bend_sin + r.breath, z * r.twist_cos - a.x * r.twist_sin);
    }

    fn torso(r: *const Rig, a: V) V {
        return along(a, difference(r.chest(a), a), std.math.clamp((a.y - 0.70) / 0.40, 0, 1));
    }

    const hook = v(0.244, 0.946, 0.222);
    fn lampLocal(r: *const Rig, a: V) V {
        return along(along(along(r.torso(hook), r.lamp_x, a.x), r.lamp_y, a.y), r.lamp_z, a.z);
    }
    pub fn lampCenter(r: *const Rig) V {
        return r.point(r.lampLocal(v(0, -0.172, 0)));
    }

    pub fn point(r: *const Rig, a: V) V {
        return along(along(along(r.origin, r.x, a.x), r.y, a.y), r.z, a.z);
    }

    pub fn bladePoint(r: *const Rig, fraction: f32) V {
        const base = along(r.grip, r.axis, melee.blade_base_offset);
        return along(base, r.axis, fraction * r.reach);
    }
};

pub fn rollPitch(t: f32) f32 {
    return std.math.degreesToRadians(85 * (1 - std.math.pow(f32, 1 - @min(1, t / 0.32), 2)) + 158 * melee.ease(t, 0.06, 0.48) + 117 * melee.ease(t, 0.37, 0.80));
}

const Paper = struct {
    rig: *const Rig,
    flash: bool,
    sink: paper.Sink = .immediate,
    upper: bool = false,
    on_head: bool = false,
    on_lamp: bool = false,
    band: u8 = 0,

    fn cloth(p: Paper, part: wardrobe.Part) Paper {
        var painted = p;
        painted.band = if (p.flash) 0 else part.band();
        return painted;
    }

    fn vertex(p: Paper, a: V) void {
        const t = if (p.band == wardrobe.steel_band) blk: {
            const local = difference(a, p.rig.grip);
            break :blk rl.Vector2.init(wardrobe.steel_band * wardrobe.band_stride + rl.math.vector3DotProduct(local, p.rig.edge), rl.math.vector3DotProduct(local, p.rig.axis));
        } else paper.uv(p.band, a);
        const local = if (p.on_head) p.rig.headLocal(a) else a;
        p.sink.vertex(t, p.rig.point(if (p.on_lamp) p.rig.lampLocal(a) else if (p.upper) p.rig.torso(local) else a));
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
};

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
    // A scalloped fringe shades the eyes and drops into a dark bob at the nape.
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
    // Shared edge loops close the back and both side seams. A front vent exposes the brown layer.
    var upper: [12]V = undefined;
    var skirt: [12]V = undefined;
    const levels = [_]f32{ 0.925, 0.57, 0.415, 0.52, 0.52, 0.50, 0.49, 0.50, 0.52, 0.52, 0.415, 0.57 };
    for (&upper, &skirt, levels, 0..) |*a, *b, y, i| {
        const angle = @as(f32, @floatFromInt(i)) * std.math.tau / 12;
        const side = @sin(angle);
        const depth = @cos(angle);
        neck[i] = v(0.168 * side, 1.27, 0.135 * depth);
        a.* = v(0.33 * side, 1.14, 0.20 * depth);
        const loose = p.rig.folds[1][if (side < 0) @as(usize, 0) else 3];
        b.* = along(v(0.337 * side, y, 0.211 * depth + 0.052 * @max(0, depth)), loose, (1.14 - y) * 0.16);
    }
    p = body.cloth(.coat);
    p.join(&skirt, &upper, plum);
    p.join(&upper, &neck, plum);
    p = body.cloth(.cape);
    const seam = [_]V{ v(-0.315, 1.13, -0.104), v(-0.147, 1.245, -0.189), v(0.06, 1.255, -0.19), v(0.302, 1.15, -0.105) };
    var fold = [_]V{ v(-0.346, 0.83, -0.216), v(-0.134, 0.85, -0.281), v(0.073, 0.87, -0.295), v(0.322, 0.78, -0.239) };
    var hem = [_]V{ v(-0.358, 0.53, -0.262), v(-0.153, 0.631, -0.323), v(0.101, 0.408, -0.348), v(0.394, 0.245, -0.34) };
    for (&fold, &hem, 0..) |*a, *b, i| {
        a.* = add(a.*, p.rig.folds[0][i]);
        b.* = add(b.*, p.rig.folds[1][i]);
    }
    for (0..3) |i| {
        const col = if (i == 0) @as(u24, 0x81926a) else moss;
        p.quad(seam[i], seam[i + 1], fold[i + 1], fold[i], col);
        if (i == 2) {
            patchedCapePanel(p, .{ fold[i], fold[i + 1], hem[i + 1], hem[i] }, col);
        } else p.quad(fold[i], fold[i + 1], hem[i + 1], hem[i], col);
    }
    p.tri(seam[0], fold[0], v(-0.19, 1.23, 0.135), moss);
    p.tri(seam[3], v(0.19, 1.23, 0.135), fold[3], moss);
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
    for ([_]f32{ -1, 1 }, p.rig.legs) |s, leg| {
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
        p.fan(v(s * 0.128, 0.84, -0.008), &hip, leather);
    }
}

fn rod(p: Paper, a: V, b: V, radius: f32, color: u24) void {
    paper.rod(p, 6, a, b, radius, radius, color);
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
        const out = rl.math.vector3Normalize(along(pole, aim, -rl.math.vector3DotProduct(pole, aim)));
        const upper = melee.upper_arm_length;
        const lower = melee.forearm_length;
        const projected = (distance * distance + upper * upper - lower * lower) / (2 * distance);
        const elbow = along(along(shoulder, aim, projected), out, @sqrt(@max(0, upper * upper - projected * projected)));
        return .{ .shoulder = shoulder, .elbow = elbow, .wrist = wrist, .hinge = rl.math.vector3Normalize(rl.math.vector3CrossProduct(aim, out)) };
    }
};

fn armAndGlove(p: Paper, hand: V, axis: V, side: f32) void {
    const sleeve = p.cloth(.coat);
    const arm = Arm.solve(p.rig.torso(melee.shoulderSocket(side)), hand, axis, side);
    const upper = rl.math.vector3Normalize(difference(arm.elbow, arm.shoulder));
    const lower = rl.math.vector3Normalize(difference(arm.wrist, arm.elbow));
    const bend = rl.math.vector3Normalize(add(upper, lower));
    const top = section(4, arm.shoulder, arm.hinge, rl.math.vector3CrossProduct(upper, arm.hinge), 0.115, 0.122);
    const elbow = section(4, arm.elbow, arm.hinge, rl.math.vector3CrossProduct(bend, arm.hinge), 0.086, 0.092);
    const fore = rl.math.vector3CrossProduct(lower, arm.hinge);
    const cuff = section(4, along(arm.elbow, difference(arm.wrist, arm.elbow), 0.56), arm.hinge, fore, 0.084, 0.080);
    const seam = section(4, along(arm.elbow, difference(arm.wrist, arm.elbow), 0.63), arm.hinge, fore, 0.079, 0.076);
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
    const center = along(hand, n, 0.125);
    const back = section(12, along(center, n, -0.032), frame.right, frame.up, 0.313, 0.327);
    const rim = section(12, center, frame.right, frame.up, 0.315, 0.329);
    const face = section(12, along(center, n, 0.011), frame.right, frame.up, 0.295, 0.308);
    p.fan(along(center, n, -0.032), &back, 0x926b48);
    p.join(&back, &rim, ink);
    p.join(&rim, &face, 0x805c41);
    p.fan(along(center, n, 0.031), &face, 0xbd8a57);
    const boss = section(8, along(center, n, 0.032), frame.right, frame.up, 0.061, 0.063);
    p.fan(along(center, n, 0.056), &boss, 0x897155);
    for ([_]f32{ -1, 1 }) |sign| {
        const end = along(hand, frame.handle, 0.118 * sign);
        rod(p, end, along(end, n, 0.096), 0.019, 0x62513f);
    }
    rod(p, along(hand, frame.handle, -0.121), along(hand, frame.handle, 0.121), 0.028, 0x594533);
}

fn blade(p: Paper) void {
    const hand = p.rig.grip;
    const axis = p.rig.axis;
    const across = p.rig.edge;
    const normal = rl.math.vector3CrossProduct(across, axis);
    const base = p.rig.bladePoint(0);
    const bevel = p.rig.bladePoint(0.75);
    const tip = p.rig.bladePoint(1);
    const left = along(base, across, -0.087);
    const right = along(base, across, 0.09);
    const outer = along(bevel, across, 0.088);
    const inner = along(bevel, across, -0.078);
    var steel = p;
    steel.band = if (p.flash) 0 else wardrobe.steel_band;
    for ([_]f32{ -1, 1 }) |side| {
        const ridge = along(along(base, across, 0.023), normal, side * 0.018);
        const ridge_end = along(along(bevel, across, 0.021), normal, side * 0.016);
        steel.quad(left, ridge, ridge_end, inner, 0xf0e9d6);
        steel.quad(ridge, right, outer, ridge_end, 0x91b3ac);
        steel.tri(inner, ridge_end, tip, 0xe8e8d6);
        steel.tri(ridge_end, outer, tip, 0x819e95);
    }
    const pommel = along(hand, axis, -0.112);
    rod(p, pommel, base, 0.033, 0x624b39);
    rod(p, along(pommel, axis, -0.018), along(pommel, axis, 0.014), 0.044, 0x88725c);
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
    tab.upper = true;
    const pin = Rig.hook;
    const tangent = v(0.021, 0, -0.013);
    const anchor = add(pin, v(-0.031, 0.048, -0.067));
    tab.quad(along(anchor, tangent, -1), along(anchor, tangent, 1), along(pin, tangent, 1), along(pin, tangent, -1), 0x614338);
    var p = body;
    p.on_lamp = true;
    p.flash = false;
    const metal: u24 = 0x4f443c;
    const brass: u24 = 0x8c704c;
    var rim: [8]V = undefined;
    var hole: [8]V = undefined;
    inline for (0..8) |i| {
        const u = @as(f32, @floatFromInt(i)) * std.math.tau / 8;
        rim[i] = v(0.032 * @cos(u), -0.029 + 0.040 * @sin(u), 0);
        hole[i] = v(0.020 * @cos(u), -0.029 + 0.027 * @sin(u), 0.002);
    }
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
        const lx = along(d, difference(c, d), 0.13);
        const rx = along(d, difference(c, d), 0.87);
        const tl = along(a, difference(b, a), 0.13);
        const tr = along(a, difference(b, a), 0.87);
        const l = along(lx, difference(tl, lx), 0.82);
        const r = along(rx, difference(tr, rx), 0.82);
        const apex = along(tl, difference(tr, tl), 0.50);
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

pub fn draw(rig: *const Rig, texture: u32, flash: bool) void {
    paper.begin(texture);
    defer paper.end();
    emit(.{ .rig = rig, .flash = flash });
}

pub fn build(rig: *const Rig, flash: bool, mesh: *paper.Mesh) !void {
    mesh.clear();
    emit(.{ .rig = rig, .flash = flash, .sink = .{ .record = mesh } });
    try mesh.upload();
}

fn emit(p: Paper) void {
    const rig = p.rig;
    const grip = rig.grip;
    const hand = rig.hand;
    boots(p);
    var upper = p;
    upper.upper = true;
    clothes(upper);
    const shield = Shield.init(rig);
    armAndGlove(p, grip, rig.axis, 1);
    armAndGlove(p, hand, shield.handle, -1);
    upper.on_head = true;
    head(upper);
    hat(upper.cloth(.hat), lavender);
    beltLantern(p);
    buckler(p, hand, shield);
    blade(p);
}

test "hip lantern stays suspended at fixed length as the hero moves and guards" {
    var g = sim.Game{};
    for (0..36) |_| g.update(.{ .guard = true, .move = v(1, 0, 0) });
    const r = Rig.init(&g, 0.19, 0.03, .{ .yaw = 0.4, .pitch = 0.6, .reach = 1 });
    const pin = r.point(r.torso(Rig.hook));
    try std.testing.expectApproxEqAbs(@as(f32, 0.172), rl.math.vector3Distance(pin, r.lampCenter()), 0.00001);
    var same = r;
    same.hand = v(0.22, 1.25, 0.3);
    try std.testing.expectEqual(r.lampCenter(), same.lampCenter());
}

test "directional gait keeps both leg segments rigid and the carried sword above ground" {
    const art = @import("art.zig");
    for ([_]V{ v(0, 0, 0.46), v(0, 0, 1), v(0, 0, -1), v(1, 0, 0), v(-0.7, 0, 0.7) }) |move| {
        var g = sim.Game{ .pos = sim.zero, .face = v(0, 0, 1) };
        for (&g.foes) |*foe| foe.hp = 0;
        for (0..120) |_| {
            g.update(.{ .move = move, .aim = v(0, 0, 1) });
            const r = art.Actors.init(&g).rig;
            for (r.legs) |leg| {
                try std.testing.expectApproxEqAbs(@as(f32, 0.345), rl.math.vector3Distance(leg.hip, leg.knee), 0.0001);
                try std.testing.expectApproxEqAbs(@as(f32, 0.339), rl.math.vector3Distance(leg.knee, leg.ankle), 0.0001);
            }
            try std.testing.expect(r.point(r.bladePoint(1)).y > g.pos.y);
        }
    }
}

test "arms keep their bone lengths and the blade clears the floor and buckler during combat" {
    const art = @import("art.zig");
    for ([_]sim.Action{ .idle, .swing, .heavy, .roll }) |action| {
        var g = sim.Game{ .pos = sim.zero, .face = v(0, 0, 1), .action = action, .duration = 1 };
        for (0..101) |i| {
            const t = @as(f32, @floatFromInt(i)) / 100;
            g.timer = 1 - t;
            g.motion.guard = if (action == .idle) t else 0;
            const actors = art.Actors.init(&g);
            const rig = &actors.rig;
            const shield = Shield.init(rig);
            for ([_]f32{ 1, -1 }, [_]V{ rig.grip, rig.hand }, [_]V{ rig.axis, shield.handle }) |side, hand, axis| {
                const arm = Arm.solve(rig.torso(melee.shoulderSocket(side)), hand, axis, side);
                try std.testing.expectApproxEqAbs(@as(f32, 0.261), rl.math.vector3Distance(arm.shoulder, arm.elbow), 0.003);
                try std.testing.expectApproxEqAbs(@as(f32, 0.249), rl.math.vector3Distance(arm.elbow, arm.wrist), 0.003);
            }
            try std.testing.expectApproxEqAbs(@as(f32, 0), rl.math.vector3DotProduct(rig.axis, rig.edge), 1e-5);
            const center = along(rig.hand, shield.normal, 0.125);
            for (0..25) |j| {
                const fraction = @as(f32, @floatFromInt(j)) / 24;
                const spine = rig.bladePoint(fraction);
                for ([_]f32{ -1, 0, 1 }) |edge| {
                    const p = along(spine, rig.edge, edge * 0.09 * @min(1, 4 * (1 - fraction)));
                    if (rig.point(p).y < 0) {
                        std.debug.print("floor contact {s} t={d:.2} height={d:.3}\n", .{ @tagName(action), t, rig.point(p).y });
                        return error.SwordTouchesFloor;
                    }
                    const delta = difference(p, center);
                    const x = rl.math.vector3DotProduct(delta, shield.right) / 0.315;
                    const y = rl.math.vector3DotProduct(delta, shield.up) / 0.329;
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
    const art = @import("art.zig");
    for ([_]bool{ false, true }) |running| {
        var g = sim.Game{ .face = v(1, 0, 0) };
        for (0..180) |_| {
            g.update(.{ .move = v(1, 0, 0), .run = running });
            const r = art.Actors.init(&g).rig;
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
    const Probe = struct {
        rig: *const Rig,
        hit: bool = false,

        fn face(p: *@This(), a: V, b: V, c: V) void {
            const r = p.rig;
            const va = r.torso(r.headLocal(a));
            const vb = r.torso(r.headLocal(b));
            const vc = r.torso(r.headLocal(c));
            const base = r.bladePoint(0);
            const bevel = r.bladePoint(0.75);
            const tip = r.bladePoint(1);
            const normal = rl.math.vector3CrossProduct(r.edge, r.axis);
            for ([_]f32{ -0.09, -0.045, 0.023, 0.023, 0.045, 0.09 }, [_]f32{ 0, 0, -0.018, 0.018, 0, 0 }) |offset, ridge| {
                const root = along(along(base, r.edge, offset), normal, ridge);
                const mid = along(along(bevel, r.edge, offset * 0.96), normal, ridge * 0.9);
                for ([_]V{ root, mid }, [_]V{ mid, tip }) |from, to| {
                    const ray = rl.Ray{ .position = from, .direction = rl.math.vector3Normalize(difference(to, from)) };
                    const hit = rl.getRayCollisionTriangle(ray, va, vb, vc);
                    if (hit.hit and hit.distance <= rl.math.vector3Distance(from, to)) p.hit = true;
                }
            }
        }
        fn fan(p: *@This(), center: V, edge: []const V, _: u24) void {
            for (edge, 0..) |a, i| p.face(center, a, edge[(i + 1) % edge.len]);
        }
        fn join(p: *@This(), a: []const V, b: []const V, _: u24) void {
            for (a, 0..) |vertex, i| {
                const j = (i + 1) % a.len;
                p.face(vertex, a[j], b[j]);
                p.face(vertex, b[j], b[i]);
            }
        }
    };
    var g = sim.Game{ .action = .heavy, .duration = 1 };
    for (0..201) |i| {
        g.timer = 1 - @as(f32, @floatFromInt(i)) / 200;
        const r = @import("art.zig").Actors.init(&g).rig;
        var probe = Probe{ .rig = &r };
        hat(&probe, plum);
        if (probe.hit) {
            std.debug.print("hat contact at heavy phase {d:.3}\n", .{g.actionProgress()});
            return error.SwordTouchesHat;
        }
    }
}

test "the hat clears the court during a roll out of a guarded strafe" {
    const FloorProbe = struct {
        rig: *const Rig,
        min_y: f32 = std.math.inf(f32),

        fn vertices(p: *@This(), points: []const V) void {
            for (points) |point| {
                const posed = p.rig.torso(p.rig.headLocal(point));
                p.min_y = @min(p.min_y, p.rig.point(posed).y);
            }
        }
        fn fan(p: *@This(), center: V, edge: []const V, _: u24) void {
            p.vertices(&.{center});
            p.vertices(edge);
        }
        fn join(p: *@This(), a: []const V, b: []const V, _: u24) void {
            p.vertices(a);
            p.vertices(b);
        }
    };
    var g = sim.Game{ .pos = sim.zero, .face = v(0, 0, 1) };
    for (&g.foes) |*foe| foe.hp = 0;
    for (0..68) |_| g.update(.{ .guard = true, .move = v(1, 0, 0), .aim = v(0, 0, 1) });
    g.update(.{ .roll = true, .move = v(1, 0, 0) });
    while (g.action == .roll) {
        const r = @import("art.zig").Actors.init(&g).rig;
        var probe = FloorProbe{ .rig = &r };
        hat(&probe, plum);
        try std.testing.expect(probe.min_y >= @import("arena.zig").floor_y);
        g.update(.{ .move = v(1, 0, 0), .aim = v(0, 0, 1) });
    }
}
