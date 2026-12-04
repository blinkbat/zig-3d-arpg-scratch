const std = @import("std");
const rl = @import("raylib");
const paper = @import("paper.zig");
const wardrobe = @import("wardrobe.zig");
const V = rl.Vector3;
const v = V.init;
const Color = rl.Color;

pub fn rgb(hex: u24) Color {
    return wardrobe.hexColor(hex, 255);
}
pub fn height(p: V, y: f32) V {
    return v(p.x, y, p.z);
}
// While set, triangles land here with `sink_uv` instead of in rlgl's batch; only the main thread bakes.
pub var sink: ?*std.ArrayListUnmanaged(paper.Vertex) = null;
var sink_uv = rl.Vector2.init(0, 0);
pub var sink_failed = false;

pub const Pen = struct {
    pub fn tri(_: Pen, a: V, b: V, c: V, color: Color) void {
        if (sink) |list| {
            paper.appendTri(list, a, b, c, color, sink_uv) catch {
                sink_failed = true;
            };
        } else rl.drawTriangle3D(a, b, c, color);
    }
};
pub const pen = Pen{};

pub fn tri(a: V, b: V, c: V, color: Color) void {
    pen.tri(a, b, c, color);
}

pub fn texCoord(u: f32, w: f32) void {
    if (sink != null) sink_uv = rl.Vector2.init(u, w) else rl.gl.rlTexCoord2f(u, w);
}
pub fn quad(a: V, b: V, c: V, d: V, color: Color) void {
    paper.quad(pen, a, b, c, d, color);
}
