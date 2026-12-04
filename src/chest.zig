const std = @import("std");
const rl = @import("raylib");
const paper = @import("paper.zig");
const masonry = @import("masonry.zig");
const V = rl.Vector3;
const v = V.init;

pub const half_width: f32 = 0.46;
pub const half_depth: f32 = 0.3;
pub const body_height: f32 = 0.44;
const dome: f32 = 0.8 * half_depth;
const proud: f32 = 0.004;
pub const height = body_height + dome + proud;
pub const open_time: f32 = 0.8;
const open_angle: f32 = 1.9;

const wood = 0xa87c50;
const seam = 0x6b2f2b;
const gold = 0xf1e28a;
const hollow = 0x2e1e18;
const seam_half: f32 = 0.017;
const dome_facets = 4;

pub fn lidAt(since: f32) f32 {
    return @import("calc.zig").ease(since, 0, open_time);
}

pub const Pose = struct {
    pos: V,
    turn: masonry.Turn = .{},
    open: f32 = 0,

    const Map = struct {
        pose: Pose,
        pub const rod_sides = 4;

        pub fn point(m: Map, a: V) V {
            const o = m.pose.turn.apply(a.x, a.z);
            return v(m.pose.pos.x + o.x, m.pose.pos.y + a.y, m.pose.pos.z + o.y);
        }

        // Every vertex carries the ground-fixture tag, so the terrain pass shades the chest by its own colors.
        pub fn uv(_: Map, _: u8, _: V) rl.Vector2 {
            return .{ .x = 0, .y = @import("ground_art.zig").plain_tag };
        }
    };
    const Pen = paper.Figure(Map);

    fn hinged(s: Pose, a: V) V {
        const angle = s.open * open_angle;
        const y = a.y - body_height;
        const z = a.z + half_depth;
        return v(a.x, body_height + y * @cos(angle) + z * @sin(angle), -half_depth - y * @sin(angle) + z * @cos(angle));
    }

    fn lidQuad(s: Pose, p: Pen, a: V, b: V, c: V, d: V, color: u24) void {
        p.quad(s.hinged(a), s.hinged(b), s.hinged(c), s.hinged(d), color);
    }

    fn profile(k: usize) [2]f32 {
        const angle = std.math.pi * @as(f32, @floatFromInt(k)) / dome_facets;
        return .{ half_depth * @cos(angle), body_height + dome * @sin(angle) };
    }

    pub fn append(s: Pose, mesh: *paper.Mesh) void {
        const p = Pen{ .mesh = mesh, .map = .{ .pose = s } };
        const w = half_width;
        const d = half_depth;
        const h = body_height;
        p.quad(v(-w, 0, d), v(w, 0, d), v(w, h, d), v(-w, h, d), wood);
        p.quad(v(-w, 0, -d), v(-w, h, -d), v(w, h, -d), v(w, 0, -d), wood);
        for ([_]f32{ -1, 1 }) |side| p.quad(v(side * w, 0, -d), v(side * w, 0, d), v(side * w, h, d), v(side * w, h, -d), wood);
        p.quad(v(-w, 0.08, -d), v(w, 0.08, -d), v(w, 0.08, d), v(-w, 0.08, d), hollow);
        for ([_]f32{ 0.15, 0.3 }) |y| {
            p.quad(v(-w, y - seam_half, d + proud), v(w, y - seam_half, d + proud), v(w, y + seam_half, d + proud), v(-w, y + seam_half, d + proud), seam);
            for ([_]f32{ -1, 1 }) |side| {
                const x = side * (w + proud);
                p.quad(v(x, y - seam_half, -d), v(x, y - seam_half, d), v(x, y + seam_half, d), v(x, y + seam_half, -d), seam);
            }
        }
        const latch = 0.06;
        p.quad(v(-latch, h - 0.12, d + 2 * proud), v(latch, h - 0.12, d + 2 * proud), v(latch, h, d + 2 * proud), v(-latch, h, d + 2 * proud), gold);
        p.quad(v(-0.028, h - 0.09, d + 3 * proud), v(0.028, h - 0.09, d + 3 * proud), v(0.028, h - 0.045, d + 3 * proud), v(-0.028, h - 0.045, d + 3 * proud), seam);

        for (0..dome_facets) |k| {
            const a = profile(k);
            const b = profile(k + 1);
            s.lidQuad(p, v(-w, a[1], a[0]), v(w, a[1], a[0]), v(w, b[1], b[0]), v(-w, b[1], b[0]), wood);
            for ([_]f32{ -1, 1 }) |side| p.tri(s.hinged(v(side * w, h, 0)), s.hinged(v(side * w, a[1], a[0])), s.hinged(v(side * w, b[1], b[0])), wood);
        }
        for (1..dome_facets) |k| {
            const c = profile(k);
            const angle = std.math.pi * @as(f32, @floatFromInt(k)) / dome_facets;
            const out = v(0, @sin(angle) * proud, @cos(angle) * proud);
            const along = v(0, @cos(angle) * seam_half, -@sin(angle) * seam_half);
            const mid = v(0, c[1], c[0]).add(out);
            s.lidQuad(p, v(-w, mid.y - along.y, mid.z - along.z), v(w, mid.y - along.y, mid.z - along.z), v(w, mid.y + along.y, mid.z + along.z), v(-w, mid.y + along.y, mid.z + along.z), seam);
        }
        const band = 0.07;
        const lip = 0.012;
        s.lidQuad(p, v(-w - lip, h, d + lip), v(w + lip, h, d + lip), v(w + lip, h + band, d + lip), v(-w - lip, h + band, d + lip), gold);
        for ([_]f32{ -1, 1 }) |side| {
            const x = side * (w + lip);
            s.lidQuad(p, v(x, h, -d - lip), v(x, h, d + lip), v(x, h + band, d + lip), v(x, h + band, -d - lip), gold);
        }
        s.lidQuad(p, v(-0.07, h, d + lip + proud), v(0.07, h, d + lip + proud), v(0.07, h + 0.075, d + lip + proud), v(-0.07, h + 0.075, d + lip + proud), gold);
    }
};

pub fn appendAll(poses: []const ?Pose, mesh: *paper.Mesh) void {
    for (poses) |optional| if (optional) |pose| pose.append(mesh);
}

test "the lid eases from shut to fully open over the open time and lifts its front edge over the hinge" {
    try std.testing.expectEqual(@as(f32, 0), lidAt(-1));
    try std.testing.expectEqual(@as(f32, 0.5), lidAt(open_time / 2));
    try std.testing.expectEqual(@as(f32, 1), lidAt(open_time * 2));
    const shut = Pose{ .pos = v(0, 0, 0) };
    const front = v(0, body_height, half_depth);
    try std.testing.expectEqual(front, shut.hinged(front));
    const open = Pose{ .pos = v(0, 0, 0), .open = 1 };
    const raised = open.hinged(front);
    try std.testing.expect(raised.y > height and raised.z < 0);
    for (0..dome_facets + 1) |k| try std.testing.expect(Pose.profile(k)[1] <= height + 1e-6);
}

test "a chest's mesh is turned and placed by its pose" {
    var mesh = paper.Mesh{};
    defer mesh.deinit();
    const pose = Pose{ .pos = v(3, 1, -2), .turn = .of(90) };
    pose.append(mesh.start());
    var lo = v(std.math.inf(f32), std.math.inf(f32), std.math.inf(f32));
    var hi = v(-std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32));
    for (mesh.vertices.items) |vertex| {
        lo = rl.math.vector3Min(lo, vertex.p);
        hi = rl.math.vector3Max(hi, vertex.p);
        try std.testing.expectEqual(@as(f32, @import("ground_art.zig").plain_tag), vertex.uv.y);
    }
    try std.testing.expectApproxEqAbs(@as(f32, 1), lo.y, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1 + height), hi.y, 1e-5);
    try std.testing.expect(hi.x - lo.x < 2 * half_depth + 0.05 and hi.z - lo.z > 2 * half_width);
}
