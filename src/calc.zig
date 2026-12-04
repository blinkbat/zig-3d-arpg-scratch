const std = @import("std");
const V = @import("raylib").Vector3;
const v = V.init;

pub fn ramp(t: f32, lo: f32, hi: f32) f32 {
    return std.math.clamp((t - lo) / (hi - lo), 0, 1);
}

pub fn ease(t: f32, lo: f32, hi: f32) f32 {
    const u = ramp(t, lo, hi);
    return u * u * (3 - 2 * u);
}

pub fn toByte(unit: f32) u8 {
    return @intFromFloat(@round(255 * unit));
}

pub fn between(r: std.Random, lo: f32, hi: f32) f32 {
    return lo + r.float(f32) * (hi - lo);
}

pub fn distSquaredXZ(a: V, b: V) f32 {
    const dx = a.x - b.x;
    const dz = a.z - b.z;
    return dx * dx + dz * dz;
}

pub fn distXZ(a: V, b: V) f32 {
    return @sqrt(distSquaredXZ(a, b));
}

pub fn lengthXZ(p: V) f32 {
    return @sqrt(p.x * p.x + p.z * p.z);
}

pub fn dotXZ(a: V, b: V) f32 {
    return a.x * b.x + a.z * b.z;
}

pub fn angleXZ(from: V, to: V) f32 {
    return std.math.atan2(from.x * to.z - from.z * to.x, from.x * to.x + from.z * to.z);
}

pub fn closestPointXZ(a: V, b: V, point: V, lo: f32, hi: f32) V {
    const dx = b.x - a.x;
    const dz = b.z - a.z;
    const dot = (point.x - a.x) * dx + (point.z - a.z) * dz;
    const t = std.math.clamp(dot / @max(1e-12, dx * dx + dz * dz), lo, hi);
    return v(a.x + t * dx, a.y + t * (b.y - a.y), a.z + t * dz);
}
