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

    fn radius_(p: Pose) f32 {
        return 0.46 * p.size;
    }
    fn height(p: Pose) f32 {
        return 0.7 * p.size;
    }

    fn lift(p: Pose) f32 {
        return p.hop * 0.22 * p.size;
    }

    pub fn center(p: Pose) V {
        return v(p.pos.x, p.pos.y + p.height() * 0.5 + p.lift(), p.pos.z);
    }
    pub fn radius(p: Pose) f32 {
        return 1.15 * p.size + 0.3;
    }

    // Rest-pose body coordinates in meters deform with the squash, lean and jiggle.
    fn point(p: Pose, a: V) V {
        const h = p.height();
        const up = std.math.clamp(a.y / h, 0, 1.2);
        const wobble = p.jiggle * 0.09 * @sin(p.clock * 31 + up * 4.5 + a.x * 6);
        const across = (1 + wobble) / @sqrt(@max(0.3, p.stretch));
        const x = a.x * across;
        const z = a.z * across * p.reach + p.lean * h * up * up;
        const y = a.y * p.stretch * (1 - wobble) + p.lift();
        return melee.worldPoint(p.pos, p.face, 0, v(-x, y, z));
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

// A lumpy dome: flat underside, bulging flanks, a soft crown.
fn surface(p: Pose, ring: usize, segment: usize) V {
    const phi = std.math.pi * @as(f32, @floatFromInt(ring)) / rows;
    const theta = tau * @as(f32, @floatFromInt(segment % segments)) / segments;
    const lump = if (ring == 0 or ring == rows) 0 else 0.11 * hash(@intCast(ring), @intCast(segment % segments));
    var point = domePoint(p, phi, theta, lump, gel_spread);
    point.y *= gel_rise;
    return point;
}

fn surfaceAt(p: Pose, phi: f32, theta: f32, inset: f32) V {
    return domePoint(p, phi, theta, 0, inset);
}

fn domePoint(p: Pose, phi: f32, theta: f32, lump: f32, inset: f32) V {
    const r = p.radius_() * std.math.pow(f32, @max(0, @sin(phi)), 0.55) * (1 + lump + 0.06 * @cos(theta + 2.2)) * inset;
    return v(r * @cos(theta), p.height() * (1 - @cos(phi)) * 0.5, r * @sin(theta));
}

const Paper = struct {
    pose: *const Pose,
    flash: bool,
    band: u8 = 0,
    alpha: u8 = 255,
    sink: paper.Sink,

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

    fn vertex(p: Paper, a: V) void {
        p.sink.vertex(paper.uv(p.band, a), p.pose.point(a));
    }
    pub fn tri(p: Paper, a: V, b: V, c: V, color: u24) void {
        p.sink.tint(if (p.flash) paper.flash_color else color, p.alpha);
        p.vertex(a);
        p.vertex(b);
        p.vertex(c);
    }
    const quad = paper.quad;
    const fan = paper.fan;
    fn rod(p: Paper, a: V, b: V, r: f32, color: u24) void {
        paper.rod(p, 5, a, b, r, r, color);
    }
};

fn membrane(p: Paper) void {
    const skin = p.painted(.gel);
    var below: [segments]V = undefined;
    for (&below, 0..) |*point, k| point.* = surface(p.pose.*, 0, k);
    for (1..rows + 1) |ring| {
        var above: [segments]V = undefined;
        for (&above, 0..) |*point, k| point.* = surface(p.pose.*, ring, k);
        for (0..segments) |k| {
            const n = (k + 1) % segments;
            // The far flank stays in shadow; a pale crown catches light like the reference highlight.
            const side = @cos(tau * @as(f32, @floatFromInt(k)) / segments + 2.6);
            const color: u24 = if (ring >= rows - 1 and side < 0.2) gel_glow else if (side > 0.55 or ring == 1) gel_shade else gel;
            skin.quad(below[k], below[n], above[n], above[k], color);
        }
        below = above;
    }
    var floor: [segments]V = undefined;
    for (&floor, 0..) |*point, k| point.* = surface(p.pose.*, 1, k);
    skin.fan(v(0, 0.01, 0), &floor, gel_shade);
}

fn veins(p: Paper) void {
    const ink = p.painted(.veins);
    const r = 0.022 * p.pose.size;
    for (0..4) |strand| {
        const base = @as(f32, @floatFromInt(strand)) * 1.6 + 0.4;
        var previous = surfaceAt(p.pose.*, 0.5, base, 0.9);
        for (1..7) |i| {
            const t: f32 = @floatFromInt(i);
            const point = surfaceAt(p.pose.*, 0.5 + t * 0.32, base + 0.28 * @sin(t * 1.7 + @as(f32, @floatFromInt(strand))), 0.92);
            ink.rod(previous, point, r, if (i % 3 == 0) vein_deep else vein);
            if (i == 3) {
                const twig = surfaceAt(p.pose.*, 0.5 + t * 0.32 + 0.35, base + 0.5, 0.92);
                ink.rod(point, twig, r * 0.8, vein);
            }
            previous = point;
        }
    }
}

fn eye(p: Paper, tell: bool) void {
    const ink = p.plain();
    const theta: f32 = 1.1;
    const center = surfaceAt(p.pose.*, 1.5, theta, 0.88);
    const out = vm.vector3Normalize(v(@cos(theta), 0.12, @sin(theta)));
    const across = vm.vector3Normalize(vm.vector3CrossProduct(v(0, 1, 0), out));
    const up = vm.vector3CrossProduct(out, across);
    const big = 0.15 * p.pose.size;
    var rim: [12]V = undefined;
    var pupil_rim: [10]V = undefined;
    for (&rim, 0..) |*point, k| {
        const a = tau * @as(f32, @floatFromInt(k)) / 12;
        point.* = vm.vector3Add(vm.vector3Add(center, vm.vector3Scale(across, big * @cos(a))), vm.vector3Scale(vm.vector3Add(up, vm.vector3Scale(out, -0.2)), big * 0.95 * @sin(a)));
    }
    const dome = vm.vector3Add(center, vm.vector3Scale(out, 0.05 * p.pose.size));
    ink.fan(dome, &rim, sclera);
    const iris_center = vm.vector3Add(center, vm.vector3Scale(out, 0.055 * p.pose.size));
    for (&pupil_rim, 0..) |*point, k| {
        const a = tau * @as(f32, @floatFromInt(k)) / 10;
        point.* = vm.vector3Add(vm.vector3Add(iris_center, vm.vector3Scale(across, 0.55 * big * @cos(a))), vm.vector3Scale(up, 0.6 * big * @sin(a)));
    }
    ink.fan(vm.vector3Add(iris_center, vm.vector3Scale(out, 0.006)), &pupil_rim, if (tell) iris_tell else iris);
    const shine = vm.vector3Add(vm.vector3Add(iris_center, vm.vector3Scale(out, 0.012)), vm.vector3Add(vm.vector3Scale(across, 0.2 * big), vm.vector3Scale(up, 0.25 * big)));
    const s = 0.16 * big;
    ink.quad(vm.vector3Add(shine, vm.vector3Scale(across, -s)), vm.vector3Add(shine, vm.vector3Scale(up, -s)), vm.vector3Add(shine, vm.vector3Scale(across, s)), vm.vector3Add(shine, vm.vector3Scale(up, s)), glint);
}

// Veins and the eye are opaque; the gel is drawn after them as a translucent shell.
pub fn buildCore(pose: Pose, flash: bool, tell: bool, mesh: *paper.Mesh) !void {
    mesh.clear();
    const p = Paper{ .pose = &pose, .flash = flash, .sink = .{ .record = mesh } };
    veins(p);
    eye(p, tell);
    try mesh.upload();
}

pub fn buildMembrane(pose: Pose, flash: bool, mesh: *paper.Mesh) !void {
    mesh.clear();
    membrane(.{ .pose = &pose, .flash = flash, .alpha = membrane_alpha, .sink = .{ .record = mesh } });
    try mesh.upload();
}

pub fn draw(pose: Pose, texture: u32) void {
    paper.begin(texture);
    defer paper.end();
    const p = Paper{ .pose = &pose, .flash = false, .sink = .immediate };
    veins(p);
    eye(p, false);
    var shell = p;
    shell.alpha = membrane_alpha;
    membrane(shell);
}

test "the gel shell encloses the veins and eye through squash, stretch and a hop" {
    var pose = Pose{ .pos = v(1, 0, 2), .face = v(0, 0, 1), .size = 0.72 };
    for ([_][3]f32{ .{ 1, 0, 1 }, .{ 1.3, 0, 0.9 }, .{ 0.7, 0.4, 1.4 }, .{ 1.15, 1, 1 } }) |shape| {
        pose.stretch = shape[0];
        pose.lean = shape[1];
        pose.reach = shape[2];
        pose.hop = @max(0, shape[0] - 1);
        for (0..rows + 1) |ring| for (0..segments) |k| {
            const point = pose.point(surface(pose, ring, k));
            try std.testing.expect(point.y >= pose.pos.y + pose.lift() - 0.002);
            try std.testing.expect(vm.vector3Distance(point, pose.center()) < pose.radius());
        };
    }
    pose = .{ .pos = v(0, 0, 0), .face = v(1, 0, 0) };
    const eye_spot = pose.point(surfaceAt(pose, 1.5, 1.1, 1));
    try std.testing.expect(eye_spot.x > 0.1);
}

test "every slime size keeps its eye and veins inside the gel at rest" {
    for ([_]f32{ 1, 0.72, 0.5 }) |size| {
        const pose = Pose{ .pos = v(0, 0, 0), .face = v(0, 0, 1), .size = size };
        // The thinnest the shell gets anywhere: deepest lump on the narrow flank.
        const shell = struct {
            fn inner(p: Pose, phi: f32) f32 {
                return domePoint(p, phi, 0, -0.11, gel_spread).x / (1 + 0.06 * @cos(@as(f32, 2.2))) * (1 - 0.06);
            }
        }.inner;
        const eye_rim = surfaceAt(pose, 1.5, 1.1, 0.88);
        const bulge = @sqrt(eye_rim.x * eye_rim.x + eye_rim.z * eye_rim.z) + 0.055 * size;
        try std.testing.expect(bulge < shell(pose, 1.5));
        for (0..7) |i| {
            const phi = 0.5 + @as(f32, @floatFromInt(i)) * 0.32;
            const strand = surfaceAt(pose, phi, 0, 0.92);
            try std.testing.expect(@abs(strand.x) + 0.022 * size < shell(pose, phi));
            try std.testing.expect(strand.y < pose.height() * gel_rise * (1 - @cos(phi)) * 0.5 + 0.001 or phi > 2);
        }
    }
}
