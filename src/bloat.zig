const std = @import("std");
const rl = @import("raylib");
const paper = @import("paper.zig");
const Part = @import("wardrobe.zig").Part;
const V = rl.Vector3;
const v = V.init;
const vm = rl.math;
const tau = std.math.tau;

// The authored figure is shrunk and hung higher so the tendrils trail well clear of the floor.
pub const scale: f32 = 0.78;
pub const lift: f32 = 0.45;
const sac_center_y: f32 = 1.33;
const sac_radii = v(0.63, 0.64, 0.58);
const eye_y: f32 = 0.89;
// Underside of the gas sac, where drips fall from.
pub const drip_height: f32 = lift + (sac_center_y - sac_radii.y) * scale;
const tendril_count = 5;
const tendril_sides = 5;
const tendril_rings = 7;

pub const Pose = struct {
    pos: V,
    face: V = v(0, 0, 1),
    phase: f32 = 0,
    swell: f32 = 0,

    fn bob(p: Pose) f32 {
        return lift + 0.07 * scale * @sin(p.phase);
    }

    pub fn center(p: Pose) V {
        return v(p.pos.x, p.pos.y + lift + 1.06 * scale, p.pos.z);
    }
    pub const radius: f32 = 1.28 * scale;
};

const Figure = struct {
    pose: Pose,
    sink: paper.Sink,
    bob: f32,
    flash: bool = false,
    band: u8 = 0,

    fn init(pose: Pose, sink: paper.Sink) Figure {
        return .{ .pose = pose, .sink = sink, .bob = pose.bob() };
    }

    fn world(s: Figure, a: V) V {
        return @import("melee.zig").worldPoint(s.pose.pos, s.pose.face, s.bob, vm.vector3Scale(a, scale));
    }

    pub fn vertex(s: Figure, a: V) void {
        s.sink.vertex(paper.uv(s.band, a), s.world(a));
    }

    const painted = paper.painted;
    pub const tri = paper.tri;

    fn lobe(s: Figure, center: V, size: V, color: u24) void {
        const sides = 9;
        const bands = 5;
        var previous: [sides]V = @splat(v(center.x, center.y - size.y, center.z));
        for (1..bands + 1) |row| {
            const phi = @as(f32, @floatFromInt(row)) * std.math.pi / bands;
            var ring: [sides]V = undefined;
            for (&ring, 0..) |*point, i| {
                const a = tau * @as(f32, @floatFromInt(i)) / sides + 0.22;
                point.* = v(center.x + size.x * @sin(phi) * @cos(a), center.y - size.y * @cos(phi), center.z + size.z * @sin(phi) * @sin(a));
            }
            for (0..sides) |i| {
                const j = (i + 1) % sides;
                if (row != 1) s.tri(previous[i], ring[i], previous[j], color);
                if (row != bands) s.tri(previous[j], ring[i], ring[j], color);
            }
            previous = ring;
        }
    }

    fn tendril(s: Figure, angle: f32, index: usize) void {
        var last: [tendril_sides]V = undefined;
        for (0..tendril_rings) |j| {
            const t = @as(f32, @floatFromInt(j)) / (tendril_rings - 1);
            const bend = angle + 1.55 * t + 0.48 * @sin(s.pose.phase + angle + 6 * t);
            const drift = 0.15 + 0.19 * @sin(t * 4.5);
            const center = v(0.16 * @cos(angle) + drift * @cos(bend), 0.91 - (0.77 + 0.08 * @sin(angle)) * t, 0.16 * @sin(angle) + drift * @sin(bend));
            var ring: [tendril_sides]V = undefined;
            for (&ring, 0..) |*p, k| {
                const a = tau * @as(f32, @floatFromInt(k)) / tendril_sides;
                const width = 0.069 * (1 - t) + 0.005;
                p.* = v(center.x + width * @cos(a), center.y, center.z + width * @sin(a));
            }
            if (j > 0) for (0..tendril_sides) |k| {
                const n = (k + 1) % tendril_sides;
                const ink: u24 = if (index % 2 == 0) Part.tendrils.pigment() else 0x45283e;
                s.tri(last[k], last[n], ring[k], ink);
                s.tri(last[n], ring[n], ring[k], ink);
            };
            last = ring;
        }
    }

    fn core(s: Figure) void {
        const tendrils = s.painted(.tendrils);
        for (0..tendril_count) |i| tendrils.tendril(tau * @as(f32, @floatFromInt(i)) / tendril_count, i);
        tendrils.lobe(v(-0.11, 1.14, 0.02), v(0.22, 0.29, 0.19), 0x6b385f);
        tendrils.lobe(v(0.16, 1.34, -0.08), v(0.16, 0.20, 0.15), 0x915674);
        tendrils.lobe(v(0, 0.88, 0.34), v(0.19, 0.17, 0.13), 0x352039);
        const eye = s.painted(.bloat_eye);
        eye.lobe(v(0, eye_y, 0.43), v(0.13, 0.12, 0.095), Part.bloat_eye.pigment());
        eye.lobe(v(-0.025, 0.92, 0.50), v(0.045, 0.043, 0.027), 0xeaffdf);
    }

    fn membrane(s: Figure) void {
        const breath = 1 + 0.027 * @sin(s.pose.phase) + 0.22 * s.pose.swell;
        for (0..rows) |j| for (0..columns) |k| {
            const n = (k + 1) % columns;
            const a = surface[j][k];
            const b = surface[j + 1][k];
            const c = surface[j][n];
            const d = surface[j + 1][n];
            if (j != 0) for ([_]SkinPoint{ a, b, c }) |point| s.skinVertex(point, breath);
            if (j + 1 != rows) for ([_]SkinPoint{ c, b, d }) |point| s.skinVertex(point, breath);
        };
        // Light scattered just around the eye stays visible in the unfiltered view.
        const eye = v(0, eye_y, 0.525);
        for (0..16) |k| {
            s.sink.tint(Part.bloat_eye.pigment(), 94);
            s.sink.vertex(paper.uv(Part.bloat_eye.band(), eye), s.world(eye));
            s.sink.tint(Part.bloat_eye.pigment(), 0);
            for (k..k + 2) |i| {
                const a = tau * @as(f32, @floatFromInt(i)) / 16;
                const p = v(eye.x + 0.23 * @cos(a), eye.y + 0.20 * @sin(a), eye.z - 0.06);
                s.sink.vertex(paper.uv(Part.bloat_eye.band(), p), s.world(p));
            }
        }
    }

    fn skinVertex(s: Figure, point: SkinPoint, breath: f32) void {
        const at = vm.vector3Add(v(0, sac_center_y, 0), vm.vector3Scale(point.offset, breath));
        s.sink.tint(point.color, 180);
        s.sink.vertex(paper.uv(Part.sac.band(), at), s.world(at));
    }
};

const rows = 17;
const columns = 32;
const SkinPoint = struct { offset: V, color: u24 };

// Trace the outer surface of the overlapping blisters once so each view ray
// blends a single skin and can see the dark organs and the court through it.
const surface = blk: {
    @setEvalBranchQuota(900_000);
    var grid: [rows + 1][columns]SkinPoint = undefined;
    for (0..rows + 1) |j| for (0..columns) |k| {
        const phi = std.math.pi * @as(f32, @floatFromInt(j)) / rows;
        const a = tau * @as(f32, @floatFromInt(k)) / columns;
        const ray = v(@sin(phi) * @cos(a), -@cos(phi), @sin(phi) * @sin(a));
        var extent = 1 / @sqrt(ray.x * ray.x / (sac_radii.x * sac_radii.x) + ray.y * ray.y / (sac_radii.y * sac_radii.y) + ray.z * ray.z / (sac_radii.z * sac_radii.z));
        var color = Part.sac.pigment();
        for (0..9) |i| {
            const angle = @as(f32, @floatFromInt(i)) * paper.golden_angle;
            const y = -0.58 + @as(f32, @floatFromInt(i)) * 0.17;
            const r = @sqrt(1 - y * y);
            const center = v(0.48 * r * @cos(angle), 0.53 * y, 0.45 * r * @sin(angle));
            const radius: f32 = if (i % 3 == 0) 0.31 else 0.24;
            const along = ray.x * center.x + ray.y * center.y + ray.z * center.z;
            const disc = along * along + radius * radius - (center.x * center.x + center.y * center.y + center.z * center.z);
            if (disc <= 0 or along + @sqrt(disc) <= extent) continue;
            extent = along + @sqrt(disc);
            color = switch (i % 3) {
                0 => 0xb17da1,
                1 => 0x985f89,
                else => 0xbf91b2,
            };
        }
        grid[j][k] = .{ .offset = v(ray.x * extent, ray.y * extent, ray.z * extent), .color = color };
    };
    break :blk grid;
};

pub fn preview(texture: u32) void {
    const figure = Figure.init(.{ .pos = v(0, 0, 0) }, .immediate);
    paper.begin(texture);
    figure.core();
    paper.end();
    rl.gl.rlDrawRenderBatchActive();
    rl.gl.rlDisableDepthMask();
    paper.begin(texture);
    figure.membrane();
    paper.end();
    rl.gl.rlDrawRenderBatchActive();
    rl.gl.rlEnableDepthMask();
}

pub fn build(pose: Pose, core: *paper.Mesh, shell: *paper.Mesh) !void {
    Figure.init(pose, core.start()).core();
    try core.upload();
    Figure.init(pose, shell.start()).membrane();
    try shell.upload();
}
