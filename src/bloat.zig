const std = @import("std");
const rl = @import("raylib");
const paper = @import("paper.zig");
const melee = @import("melee.zig");
const Part = @import("wardrobe.zig").Part;
const V = rl.Vector3;
const v = V.init;
const vm = rl.math;
const tau = std.math.tau;

// The authored figure is shrunk and hung higher so the tendrils trail well clear of the floor.
pub const scale: f32 = 0.78;
pub const lift: f32 = 0.45;
const sac_center_y: f32 = 1.33;
pub const burst_height = lift + sac_center_y * scale;
const sac_radii = v(0.63, 0.64, 0.58);
const eye_y: f32 = 0.89;
pub const drip_height: f32 = lift + (sac_center_y - sac_radii.y) * scale;
const tendril_count = 5;
const tendril_sides = 5;
const tendril_rings = 7;

pub const Pose = struct {
    pos: V,
    face: V = v(0, 0, 1),
    phase: f32 = 0,
    swell: f32 = 0,
    fitting: @import("wardrobe.zig").Fitting = .{},

    fn bob(p: Pose) f32 {
        return lift + 0.07 * scale * @sin(p.phase);
    }

    pub fn bounds(p: Pose) paper.Bounds {
        return .{ .center = v(p.pos.x, p.pos.y + lift + 1.06 * scale, p.pos.z), .radius = (1.28 + 0.32 * p.swell) * scale };
    }
};

pub const marks = paper.Marks{ .bar = lift + 2.0 * scale, .lock = lift + 1.18 * scale };

const Map = struct {
    pose: Pose,
    bob: f32,

    pub fn point(m: Map, a: V) V {
        return melee.worldPoint(m.pose.pos, m.pose.face, m.bob, vm.vector3Scale(a, scale));
    }
};

const Paper = paper.Figure(Map);

fn start(pose: Pose, mesh: *paper.Mesh) Paper {
    return .{ .map = .{ .pose = pose, .bob = pose.bob() }, .mesh = mesh.start(), .fitting = pose.fitting };
}

fn lobe(p: Paper, center: V, size: V, color: u24) void {
    const sides = 9;
    const bands = 5;
    var previous: [sides]V = undefined;
    for (1..bands) |row| {
        const phi = @as(f32, @floatFromInt(row)) * std.math.pi / bands;
        const ring = paper.ringFrom(sides, v(center.x, center.y - size.y * @cos(phi), center.z), size.x * @sin(phi), size.z * @sin(phi), 0.22);
        if (row == 1) p.fan(v(center.x, center.y - size.y, center.z), &ring, color) else p.join(&ring, &previous, color);
        previous = ring;
    }
    std.mem.reverse(V, &previous);
    p.fan(v(center.x, center.y + size.y, center.z), &previous, color);
}

fn tendril(p: Paper, angle: f32, index: usize) void {
    var last: [tendril_sides]V = undefined;
    for (0..tendril_rings) |j| {
        const t = @as(f32, @floatFromInt(j)) / (tendril_rings - 1);
        const bend = angle + 1.55 * t + 0.48 * @sin(p.map.pose.phase + angle + 6 * t);
        const drift = 0.15 + 0.19 * @sin(t * 4.5) + 0.24 * t * p.map.pose.swell;
        const center = v(0.16 * @cos(angle) + drift * @cos(bend), 0.91 - (0.77 + 0.08 * @sin(angle)) * t, 0.16 * @sin(angle) + drift * @sin(bend));
        const width = 0.069 * (1 - t) + 0.005;
        const ring = paper.ringFrom(tendril_sides, center, width, width, 0);
        if (j > 0) {
            const ink: u24 = if (index % 2 == 0) Part.tendrils.pigment() else 0x45283e;
            p.join(&last, &ring, ink);
        }
        last = ring;
    }
}

fn core(p: Paper) void {
    const tendrils = p.painted(.tendrils);
    for (0..tendril_count) |i| tendril(tendrils, tau * @as(f32, @floatFromInt(i)) / tendril_count, i);
    lobe(tendrils, v(-0.11, 1.14, 0.02), v(0.22, 0.29, 0.19), 0x6b385f);
    lobe(tendrils, v(0.16, 1.34, -0.08), v(0.16, 0.20, 0.15), 0x915674);
    lobe(tendrils, v(0, 0.88, 0.34), v(0.19, 0.17, 0.13), 0x352039);
    const eye = p.painted(.bloat_eye);
    lobe(eye, v(0, eye_y, 0.43), v(0.13, 0.12, 0.095), Part.bloat_eye.pigment());
    lobe(eye, v(-0.025, 0.92, 0.50), v(0.045, 0.043, 0.027), 0xeaffdf);
}

const glow_segments = 16;

fn membrane(p: Paper) void {
    const skin = p.painted(.sac);
    const swell = p.map.pose.swell;
    const pressure = swell * swell;
    const breath = 1 + 0.027 * @sin(p.map.pose.phase) - 0.10 * @sin(tau * swell) +
        0.38 * pressure + 0.025 * pressure * @sin(38 * swell);
    for (0..rows) |j| for (0..columns) |k| {
        const n = (k + 1) % columns;
        const a = surface[j][k];
        const b = surface[j + 1][k];
        const c = surface[j][n];
        const d = surface[j + 1][n];
        if (j != 0) for ([_]SkinPoint{ a, b, c }) |point| skinVertex(skin, point, breath);
        if (j + 1 != rows) for ([_]SkinPoint{ c, b, d }) |point| skinVertex(skin, point, breath);
    };
    const glow = p.painted(.bloat_eye);
    const eye = v(0, eye_y, 0.525);
    for (0..glow_segments) |k| {
        glow.mesh.tint(Part.bloat_eye.pigment(), 94);
        glow.vertex(eye);
        glow.mesh.tint(Part.bloat_eye.pigment(), 0);
        for (k..k + 2) |i| {
            const a = tau * @as(f32, @floatFromInt(i)) / glow_segments;
            glow.vertex(v(eye.x + 0.23 * @cos(a), eye.y + 0.20 * @sin(a), eye.z - 0.06));
        }
    }
}

fn skinVertex(p: Paper, point: SkinPoint, breath: f32) void {
    p.mesh.tint(point.color, 180);
    p.vertex(vm.vector3Add(v(0, sac_center_y, 0), vm.vector3Scale(point.offset, breath)));
}

const rows = 17;
const columns = 32;
const SkinPoint = struct { offset: V, color: u24 };

// Trace the blisters' outer surface once so each view ray blends a single skin.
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

fn dress(pose: Pose, comptime part: fn (Paper) void, mesh: *paper.Mesh) void {
    part(start(pose, mesh));
    const key = paper.Mesh.LayoutKey{ .shape = if (part == core) .bloat_core else .bloat_membrane, .fitting = pose.fitting };
    if (mesh.drapeCached(key)) return;
    part(start(.{ .pos = pose.pos, .face = pose.face, .fitting = pose.fitting }, paper.restLayout()));
    mesh.cacheDrape(key);
}

pub fn build(pose: Pose, body: *paper.Mesh, shell: *paper.Mesh) !void {
    dress(pose, core, body);
    try body.upload();
    dress(pose, membrane, shell);
    try shell.upload();
}

test "texture rides with the bloat's swaying tendrils and breathing sac" {
    inline for (.{ core, membrane }) |part| {
        var still = paper.Mesh{};
        defer still.deinit();
        var moving = paper.Mesh{};
        defer moving.deinit();
        dress(.{ .pos = v(0, 0, 0) }, part, &still);
        const pose = Pose{ .pos = v(0, 0, 0), .phase = 2.2, .swell = 0.6 };
        dress(pose, part, &moving);
        try paper.expectPaintedOn(still.vertices.items, moving.vertices.items);
        dress(pose, part, &still);
        try std.testing.expectEqualSlices(paper.Vertex, moving.vertices.items, still.vertices.items);
    }
}
