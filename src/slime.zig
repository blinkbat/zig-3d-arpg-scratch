const std = @import("std");
const rl = @import("raylib");
const wardrobe = @import("wardrobe.zig");
const paper = @import("paper.zig");
const melee = @import("melee.zig");
const V = rl.Vector3;
const v = V.init;
const vm = rl.math;
const tau: f32 = std.math.tau;

const gel = wardrobe.Part.gel.pigment();
const gel_shade = 0x5d8c7a;
const gel_glow = 0xb3e6d4;
const vein = wardrobe.Part.veins.pigment();
const vein_deep = 0xa86e95;
const sclera = 0xd9dcae;
const iris = 0x17352a;
const iris_tell = 0xc8562f;
const glint = 0xf4f6ee;
const membrane_alpha: u8 = 125;
const rows = 7;
const segments = 14;

pub const Pose = struct {
    pos: V,
    face: V,
    size: f32 = 1,
    hop: f32 = 0,
    stretch: f32 = 1,
    lean: f32 = 0,
    reach: f32 = 1,
    jiggle: f32 = 0,
    clock: f32 = 0,
    fitting: @import("wardrobe.zig").Fitting = .{},

    fn bodyRadius(p: Pose) f32 {
        return 0.46 * p.size;
    }
    fn height(p: Pose) f32 {
        return 0.7 * p.size;
    }

    fn lift(p: Pose) f32 {
        return p.hop * 0.22 * p.size;
    }

    pub fn bounds(p: Pose) paper.Bounds {
        return .{ .center = v(p.pos.x, p.pos.y + p.height() * 0.5 + p.lift(), p.pos.z), .radius = 1.15 * p.size + 0.3 };
    }

    // Rest-pose body coordinates in meters deform with the squash, lean and jiggle.
    fn point(p: Pose, a: V) V {
        const h = p.height();
        const up = std.math.clamp(a.y / h, 0, 1.2);
        const wobble = if (p.jiggle == 0) 0 else p.jiggle * 0.09 * @sin(p.clock * 31 + up * 4.5 + a.x * 6);
        const across = (1 + wobble) / @sqrt(@max(0.3, p.stretch));
        const x = a.x * across;
        const z = a.z * across * p.reach + p.lean * h * up * up;
        const y = a.y * p.stretch * (1 - wobble) + p.lift();
        return melee.bodyPoint(p.pos, p.face, 0, 0, v(x, y, z));
    }
};

fn hash(i: i32, j: i32) f32 {
    var h: u32 = @bitCast(i *% 374761393 +% j *% 668265263);
    h = (h ^ (h >> 13)) *% 1274126177;
    h ^= h >> 16;
    return @as(f32, @floatFromInt(h & 0xffff)) / 0xffff * 2 - 1;
}

// The gel shell stands well outside the veins and eye so it reads as a body they float in.
const gel_spread: f32 = 1.25;
const gel_rise: f32 = 1.15;
const lump_depth: f32 = 0.11;
const flank_bulge: f32 = 0.06;
const flank_phase: f32 = 2.2;
const eye_theta: f32 = 1.1;
const eye_phi: f32 = 1.5;
const eye_inset: f32 = 0.88;
const iris_lift: f32 = 0.055;
const vein_root_inset: f32 = 0.68;
const vein_inset: f32 = 0.7;
const vein_radius: f32 = 0.017;
const vein_steps = 7;
const vein_phi_root: f32 = 0.45;
const vein_phi_step: f32 = 0.18;
const vein_twig_phi: f32 = 0.2;

fn veinPhi(step: usize) f32 {
    return vein_phi_root + @as(f32, @floatFromInt(step)) * vein_phi_step;
}

fn veinInset(step: usize) f32 {
    return if (step == 0) vein_root_inset else vein_inset;
}

fn surface(p: Pose, ring: usize, segment: usize) V {
    const phi = std.math.pi * @as(f32, @floatFromInt(ring)) / rows;
    const theta = tau * @as(f32, @floatFromInt(segment % segments)) / segments;
    const lump = if (ring == 0 or ring == rows) 0 else lump_depth * hash(@intCast(ring), @intCast(segment % segments));
    var point = domePoint(p, phi, theta, lump, gel_spread);
    point.y *= gel_rise;
    return point;
}

fn surfaceAt(p: Pose, phi: f32, theta: f32, inset: f32) V {
    return domePoint(p, phi, theta, 0, inset);
}

fn domePoint(p: Pose, phi: f32, theta: f32, lump: f32, inset: f32) V {
    const r = p.bodyRadius() * std.math.pow(f32, @max(0, @sin(phi)), 0.55) * (1 + lump + flank_bulge * @cos(theta + flank_phase)) * inset;
    return v(r * @cos(theta), p.height() * (1 - @cos(phi)) * 0.5, r * @sin(theta));
}

const Map = struct {
    pose: *const Pose,

    pub const rod_sides = 5;

    pub fn point(m: Map, a: V) V {
        return m.pose.point(a);
    }
};

const Paper = paper.Figure(Map);

fn membrane(p: Paper) void {
    const skin = p.painted(.gel);
    var below: [segments]V = undefined;
    for (&below, 0..) |*point, k| point.* = surface(p.map.pose.*, 0, k);
    for (1..rows + 1) |ring| {
        var above: [segments]V = undefined;
        for (&above, 0..) |*point, k| point.* = surface(p.map.pose.*, ring, k);
        for (0..segments) |k| {
            const n = (k + 1) % segments;
            const side = @cos(tau * @as(f32, @floatFromInt(k)) / segments + 2.6);
            const color: u24 = if (ring >= rows - 1 and side < 0.2) gel_glow else if (side > 0.55 or ring == 1) gel_shade else gel;
            skin.quad(below[k], below[n], above[n], above[k], color);
        }
        below = above;
    }
}

fn veins(p: Paper) void {
    const ink = p.painted(.veins);
    const pose = p.map.pose.*;
    const r = vein_radius * pose.size;
    for (0..4) |strand| {
        const base = @as(f32, @floatFromInt(strand)) * 1.6 + 0.4;
        var previous = surfaceAt(pose, veinPhi(0), base, veinInset(0));
        for (1..vein_steps) |i| {
            const t: f32 = @floatFromInt(i);
            const point = surfaceAt(pose, veinPhi(i), base + 0.28 * @sin(t * 1.7 + @as(f32, @floatFromInt(strand))), veinInset(i));
            ink.rod(previous, point, r, r, if (i % 3 == 0) vein_deep else vein);
            if (i == 3) {
                const twig = surfaceAt(pose, veinPhi(i) + vein_twig_phi, base + 0.5, veinInset(i));
                ink.rod(point, twig, r * 0.8, r * 0.8, vein);
            }
            previous = point;
        }
    }
}

fn eye(p: Paper, tell: bool) void {
    const ink = p.plain();
    const size = p.map.pose.size;
    const center = surfaceAt(p.map.pose.*, eye_phi, eye_theta, eye_inset);
    const out = vm.vector3Normalize(v(@cos(eye_theta), 0.12, @sin(eye_theta)));
    const frame = paper.basis(out, v(0, 1, 0), null);
    const across = frame.x;
    const up = frame.y;
    const big = 0.15 * size;
    const rim = paper.section(12, center, across, vm.vector3Add(up, vm.vector3Scale(out, -0.2)), big, big * 0.95);
    const dome = vm.vector3Add(center, vm.vector3Scale(out, 0.05 * size));
    ink.fan(dome, &rim, sclera);
    const iris_center = vm.vector3Add(center, vm.vector3Scale(out, iris_lift * size));
    const pupil_rim = paper.section(10, iris_center, across, up, 0.55 * big, 0.6 * big);
    ink.fan(vm.vector3Add(iris_center, vm.vector3Scale(out, 0.006)), &pupil_rim, if (tell) iris_tell else iris);
    const shine = vm.vector3Add(vm.vector3Add(iris_center, vm.vector3Scale(out, 0.012)), vm.vector3Add(vm.vector3Scale(across, 0.2 * big), vm.vector3Scale(up, 0.25 * big)));
    const s = 0.16 * big;
    ink.quad(vm.vector3Add(shine, vm.vector3Scale(across, -s)), vm.vector3Add(shine, vm.vector3Scale(up, -s)), vm.vector3Add(shine, vm.vector3Scale(across, s)), vm.vector3Add(shine, vm.vector3Scale(up, s)), glint);
}

// Veins and the eye are opaque; the gel is drawn after them as a translucent shell.
pub fn buildCore(pose: Pose, flash: bool, tell: bool, mesh: *paper.Mesh) !void {
    const p = Paper{ .map = .{ .pose = &pose }, .flash = flash, .mesh = mesh.start(), .fitting = pose.fitting };
    veins(p);
    eye(p, tell);
    try mesh.upload();
}

pub fn buildMembrane(pose: Pose, flash: bool, mesh: *paper.Mesh) !void {
    membrane(.{ .map = .{ .pose = &pose }, .flash = flash, .alpha = membrane_alpha, .mesh = mesh.start(), .fitting = pose.fitting });
    try mesh.upload();
}

pub fn marks(size: f32) paper.Marks {
    return .{ .bar = 0.8 * size + 0.4, .lock = 0.4 * size };
}

test "the gel shell encloses the veins and eye through squash, stretch and a hop" {
    var pose = Pose{ .pos = v(1, 0, 2), .face = v(0, 0, 1), .size = 0.72 };
    for ([_][3]f32{ .{ 1, 0, 1 }, .{ 1.3, 0, 0.9 }, .{ 0.68, 0.35, 1.65 }, .{ 1.15, 1, 1 } }) |shape| {
        pose.stretch = shape[0];
        pose.lean = shape[1];
        pose.reach = shape[2];
        pose.hop = @max(0, shape[0] - 1);
        for (0..rows + 1) |ring| for (0..segments) |k| {
            const point = pose.point(surface(pose, ring, k));
            try std.testing.expect(point.y >= pose.pos.y + pose.lift() - 0.002);
            try std.testing.expect(pose.bounds().contains(point));
        };
    }
    pose = .{ .pos = v(0, 0, 0), .face = v(1, 0, 0) };
    const eye_spot = pose.point(surfaceAt(pose, eye_phi, eye_theta, 1));
    try std.testing.expect(eye_spot.x > 0.1);
}

test "every slime size keeps its eye and veins inside the gel at rest" {
    const game = @import("game.zig");
    var kind: ?game.FoeKind = .slime;
    while (kind) |k| : (kind = game.tuning(k).splits) {
        const size = game.tuning(k).size;
        const pose = Pose{ .pos = v(0, 0, 0), .face = v(0, 0, 1), .size = size };
        // The thinnest the shell gets anywhere: deepest lump on the narrow flank.
        const shell = struct {
            fn inner(p: Pose, phi: f32) f32 {
                return domePoint(p, phi, 0, -lump_depth, gel_spread).x / (1 + flank_bulge * @cos(flank_phase)) * (1 - flank_bulge);
            }
        }.inner;
        const eye_rim = surfaceAt(pose, eye_phi, eye_theta, eye_inset);
        const bulge = @sqrt(eye_rim.x * eye_rim.x + eye_rim.z * eye_rim.z) + iris_lift * size;
        try std.testing.expect(bulge < shell(pose, eye_phi));
        for (0..vein_steps) |i| {
            const phi = veinPhi(i);
            const strand = surfaceAt(pose, phi, 0, veinInset(i));
            try std.testing.expect(@abs(strand.x) + vein_radius * size < shell(pose, phi));
        }
    }
}
