const std = @import("std");
const rl = @import("raylib");
const game = @import("game.zig");
const arena = @import("arena.zig");
const hero_model = @import("hero.zig");
const paper = @import("paper.zig");
const pib = @import("pib.zig");
const slime = @import("slime.zig");
const bloat_model = @import("bloat.zig");
const golem = @import("golem.zig");
const melee = @import("melee.zig");
const Stroke = melee.Stroke;
const wardrobe = @import("wardrobe.zig");
const Part = wardrobe.Part;
const V = game.V;
const v = game.v;
const Color = rl.Color;
const particleColor = @import("fx.zig").particleColor;
const tau: f32 = std.math.tau;

fn rgb(hex: u24) Color {
    return wardrobe.hexColor(hex, 255);
}
pub fn tint(color: Color, factor: f32) Color {
    return .{ .r = @intFromFloat(@min(255, @as(f32, @floatFromInt(color.r)) * factor)), .g = @intFromFloat(@min(255, @as(f32, @floatFromInt(color.g)) * factor)), .b = @intFromFloat(@min(255, @as(f32, @floatFromInt(color.b)) * factor)), .a = color.a };
}
fn f(i: anytype) f32 {
    return @floatFromInt(i);
}
fn ring(c: V, radius: f32, angle: f32) V {
    return v(c.x + @cos(angle) * radius, c.y, c.z + @sin(angle) * radius);
}
fn height(p: V, y: f32) V {
    return v(p.x, y, p.z);
}
// While set, triangles land here with `sink_uv` instead of in rlgl's batch; only the main thread bakes.
var sink: ?*std.ArrayListUnmanaged(StoneVertex) = null;
var sink_uv = rl.Vector2.init(0, 0);
var sink_failed = false;

const Pen = struct {
    pub fn tri(_: Pen, a: V, b: V, c: V, color: Color) void {
        if (sink) |list| {
            paper.appendTri(list, a, b, c, color, sink_uv) catch {
                sink_failed = true;
            };
        } else rl.drawTriangle3D(a, b, c, color);
    }
};
const pen = Pen{};

fn tri(a: V, b: V, c: V, color: Color) void {
    pen.tri(a, b, c, color);
}

fn texCoord(u: f32, w: f32) void {
    if (sink != null) sink_uv = rl.Vector2.init(u, w) else rl.gl.rlTexCoord2f(u, w);
}
fn quad(a: V, b: V, c: V, d: V, color: Color) void {
    paper.quad(pen, a, b, c, d, color);
}

// The six lamp views look along unit world axes with a square 90-degree lens.
pub const LampFace = struct {
    origin: V,
    direction: V,
    near: f32,
    far: f32,

    pub fn sees(face: LampFace, center: V, radius: f32) bool {
        const delta = rl.math.vector3Subtract(center, face.origin);
        const depth = rl.math.vector3DotProduct(delta, face.direction);
        if (depth + radius < face.near or depth - radius > face.far) return false;
        const side = rl.math.vector3Subtract(delta, rl.math.vector3Scale(face.direction, depth));
        return @max(@abs(side.x), @abs(side.y), @abs(side.z)) <= depth + std.math.sqrt2 * radius;
    }
};

pub fn variationSample(seed: u64) [2]u8 {
    return .{ @truncate(seed >> 8), @truncate(seed >> 16) };
}


// Negative U tags stone. Keep its fog sample one cell inside the masonry face.
// The fraction carries the fog point; whole steps carry the ruin's variation sample. The surface shader unpacks it.
pub const stone_uv_step: f32 = 2;

fn stoneUV(x: f32, z: f32, box: arena.Block, sample: [2]u8) rl.Vector2 {
    const fog = @import("vision.zig");
    const w = @max(0, box.w - fog.cell_size);
    const d = @max(0, box.d - fog.cell_size);
    const l = box.local(x, z);
    const at = box.world(std.math.clamp(l.x, -w, w), std.math.clamp(l.y, -d, d));
    const steps_u: f32 = @floatFromInt(@as(u16, sample[0]) + 1);
    const steps_v: f32 = @floatFromInt(sample[1]);
    return rl.Vector2.init(at.x / fog.span - 0.5 - stone_uv_step * steps_u, at.y / fog.span + 0.5 + stone_uv_step * steps_v);
}

// `stone_uv_glsl` is the shader's copy of this decoder.
fn unpackStone(uv: rl.Vector2) struct { fog: rl.Vector2, variant: [2]f32 } {
    const variant = [2]f32{ @floor((-uv.x - stone_uv_step + 0.5) / stone_uv_step), @floor((uv.y + 0.5) / stone_uv_step) };
    return .{ .fog = .init(uv.x + stone_uv_step * (variant[0] + 1), uv.y - stone_uv_step * variant[1]), .variant = variant };
}

pub const stone_uv_glsl = std.fmt.comptimePrint(
    \\const float stoneStep = {d};
    \\bool stoneTagged(vec2 uv) {{ return uv.x < 0.0; }}
    \\vec2 stoneVariant(vec2 uv) {{ return floor((vec2(-uv.x - stoneStep, uv.y) + 0.5) / stoneStep); }}
    \\vec2 stoneFog(vec2 uv, vec2 variant) {{ return vec2(uv.x + stoneStep * (variant.x + 1.0), uv.y - stoneStep * variant.y); }}
    \\vec2 stoneMapUV(vec2 fog) {{ return vec2(1.0 + fog.x, fog.y); }}
    \\vec2 stoneSampleOf(vec2 variant) {{ return variant / {d:.1}; }}
    \\
, .{ stone_uv_step, @as(f32, std.math.maxInt(u8)) });

test "a stone's fog point and variation sample pack into one UV and unpack as the shader does" {
    const fog = @import("vision.zig");
    for ([_]f32{ -35, -31, 31, 35 }) |x| {
        const box = arena.Block{ .x = x, .z = -x, .w = 0.5, .d = 0.5, .top = 2 };
        for ([_][2]u8{ .{ 0, 0 }, .{ 255, 255 }, .{ 17, 200 } }) |sample| {
            const uv = stoneUV(x, -x, box, sample);
            try std.testing.expect(uv.x < 0);
            const unpacked = unpackStone(uv);
            try std.testing.expectEqual([2]f32{ @floatFromInt(sample[0]), @floatFromInt(sample[1]) }, unpacked.variant);
            try std.testing.expectEqual(wardrobe.unit(sample[0]), unpacked.variant[0] / std.math.maxInt(u8));
            try std.testing.expectApproxEqAbs(x / fog.span - 0.5, unpacked.fog.x, 0.0002);
            try std.testing.expectApproxEqAbs(-x / fog.span + 0.5, unpacked.fog.y, 0.0002);
        }
    }
}

fn gateBlock(face: ?LampFace, box: arena.Block, color: Color, sample: [2]u8, fitting: wardrobe.Fitting) void {
    const half_y = (box.top - box.bottom) * 0.5;
    const mid_y = box.bottom + half_y;
    if (face) |view| if (!view.sees(height(v(box.x, 0, box.z), mid_y), rl.math.vector3Length(v(box.w, half_y, box.d)))) return;
    const corners = [_][3]f32{ .{ -1,-1,-1 }, .{ 1,-1,-1 }, .{ 1,1,-1 }, .{ -1,1,-1 },
        .{ -1,-1,1 }, .{ 1,-1,1 }, .{ 1,1,1 }, .{ -1,1,1 } };
    const faces = [_][4]usize{ .{ 0,3,2,1 }, .{ 4,5,6,7 }, .{ 0,4,7,3 }, .{ 1,2,6,5 }, .{ 3,7,6,2 }, .{ 0,1,5,4 } };
    rl.gl.rlBegin(rl.gl.rl_quads);
    rl.gl.rlColor4ub(color.r, color.g, color.b, fitting.stoneAlpha());
    for (faces) |indices| {
        for (indices) |i| {
            const sign = corners[i];
            const corner = box.world(sign[0] * box.w, sign[2] * box.d);
            const uv = stoneUV(corner.x, corner.y, box, sample);
            rl.gl.rlTexCoord2f(uv.x, uv.y);
            rl.gl.rlVertex3f(corner.x, mid_y + sign[1] * half_y, corner.y);
        }
    }
    rl.gl.rlTexCoord2f(0, 0);
    rl.gl.rlEnd();
}

pub fn gate(face: ?LampFace, at: arena.Gate) void {
    const stone = rgb(0x979d95);
    for (at.pillars() ++ [_]arena.Block{at.lintel()}) |box| gateBlock(face, box, stone, variationSample(at.seed), at.fitting);
}

fn brazierIn(face: ?LampFace, bowl: arena.Brazier, sample: [2]u8) void {
    const lip = arena.brazier_lip_y;
    if (face) |view| {
        const half = (lip - arena.floor_y) * 0.5;
        const radius = @max(arena.brazier_base_radius, arena.brazier_radius);
        if (!view.sees(bowl.world(v(0, arena.floor_y + half, 0)), bowl.scale * @sqrt(radius * radius + half * half))) return;
    }
    var low: [arena.brazier_sides]V = undefined;
    var high: [arena.brazier_sides]V = undefined;
    for (&low, &high, 0..) |*foot, *rim, i| {
        const a = tau * f(i) / arena.brazier_sides;
        foot.* = bowl.world(ring(v(0, arena.floor_y, 0), arena.brazier_base_radius, a));
        rim.* = bowl.world(ring(v(0, lip, 0), arena.brazier_radius, a));
    }
    const uv = bowl.fitting.sampledUV(.bowl, sample);
    texCoord(uv.x, uv.y);
    paper.strip(pen, &low, &high, bowl.world(v(0, lip, 0)), Part.bowl.color());
    texCoord(0, 0);
}

fn gateway(face: ?LampFace, scene: Props) void {
    for (scene.gates) |at| gate(face, at);
    for (scene.braziers) |b| brazierIn(face, b, variationSample(b.seed));
}

const StoneVertex = @import("grove.zig").Vertex;
const Ashlar = struct {
    buffer: *std.ArrayListUnmanaged(StoneVertex),
    foot: ?arena.Block,
    sample: [2]u8,
    fitting: wardrobe.Fitting,

    fn vertex(s: Ashlar, a: V, c: Color) void {
        const uv = if (s.foot) |foot| stoneUV(a.x, a.z, foot, s.sample) else s.fitting.sampledUV(.stone, s.sample);
        s.buffer.appendAssumeCapacity(.{ .p = a, .c = .{ .r = c.r, .g = c.g, .b = c.b, .a = if (s.foot != null) s.fitting.stoneAlpha() else c.a }, .uv = uv });
    }

    fn triangle(s: Ashlar, a: V, b: V, c: V, pigment: Color) void {
        s.vertex(a, pigment);
        s.vertex(b, pigment);
        s.vertex(c, pigment);
    }

    // Split a face around a hairline fracture so it stays flush with the stone at any distance.
    fn fissure(s: Ashlar, tip: V, left: V, right: V, pigment: Color) void {
        const mix = rl.math.vector3Lerp;
        const mouth = mix(left, right, 0.37);
        const shoulder = mix(left, right, 0.405);
        const bend = mix(tip, mix(left, right, 0.62), 0.48);
        const lip = mix(bend, right, 0.022);
        const dark = tint(pigment, 0.60);
        s.triangle(tip, left, bend, pigment);
        s.triangle(left, mouth, bend, pigment);
        s.triangle(tip, bend, lip, dark);
        s.triangle(bend, mouth, shoulder, dark);
        s.triangle(bend, shoulder, lip, dark);
        s.triangle(tip, lip, right, pigment);
        s.triangle(lip, shoulder, right, pigment);
    }

    fn face(s: Ashlar, corners: [4]V, pigment: Color, seed: usize) void {
        const mix = rl.math.vector3Lerp;
        const center = mix(mix(corners[0], corners[2], 0.5), mix(corners[1], corners[3], 0.5), 0.5);
        var rim: [8]V = undefined;
        for (corners, 0..) |a, i| {
            const next = corners[(i + 1) % 4];
            const chip = if ((seed + i) % 5 == 0) @as(f32, 0.18) else 0.052;
            rim[2 * i] = mix(mix(a, next, chip), center, 0.030);
            rim[2 * i + 1] = mix(mix(next, a, 0.06), center, 0.030);
        }
        for (corners, 0..) |a, i| {
            const next = corners[(i + 1) % 4];
            const left = rim[2 * i];
            const right = rim[2 * i + 1];
            const after = rim[(2 * i + 2) % 8];
            const lip = tint(pigment, if (a.y + next.y > 2 * center.y) 1.10 else 0.67);
            s.triangle(a, next, right, lip);
            s.triangle(a, right, left, lip);
            s.triangle(next, after, right, tint(pigment, 0.79));
            if (i == seed % 4 and seed % 3 == 1)
                s.fissure(center, left, right, pigment)
            else
                s.triangle(center, left, right, pigment);
            s.triangle(center, right, after, pigment);
        }
    }
};

// Six faces, four corners with five triangles each, plus a six-triangle fracture per face.
const max_face_vertices = (4 * 5 + 6) * 3;
pub const max_stone_vertices = 6 * max_face_vertices;

test "a stone face emits at most max_face_vertices, and a fractured one exactly that" {
    var buffer = std.ArrayListUnmanaged(StoneVertex){};
    defer buffer.deinit(std.testing.allocator);
    const s = Ashlar{ .buffer = &buffer, .foot = .{ .x = 0, .z = 0, .w = 1, .d = 1, .top = 1 }, .sample = wardrobe.neutral_sample, .fitting = .{} };
    var most: usize = 0;
    for (0..12) |seed| {
        buffer.clearRetainingCapacity();
        try buffer.ensureTotalCapacity(std.testing.allocator, max_face_vertices);
        s.face(.{ v(0, 0, 0), v(1, 0, 0), v(1, 1, 0), v(0, 1, 0) }, .gray, seed);
        most = @max(most, buffer.items.len);
    }
    try std.testing.expectEqual(max_face_vertices, most);
}

pub fn ruin(fabric: *const arena.masonry.Fabric, buffer: *std.ArrayListUnmanaged(StoneVertex), sample: [2]u8, fitting: wardrobe.Fitting, space: enum { world, preview }) !void {
    try buffer.ensureUnusedCapacity(std.heap.page_allocator, fabric.count * max_stone_vertices);
    for (fabric.stones[0..fabric.count], 0..) |stone, index| {
        const s = Ashlar{ .buffer = buffer, .foot = if (space == .world) stone.footprint(std.math.inf(f32)).? else null, .sample = sample, .fitting = fitting };
        const pigment = rgb(arena.masonry.tones[stone.tone]);
        var front: [4]V = undefined;
        var back: [4]V = undefined;
        for (stone.profile, 0..) |q, i| {
            front[i] = stone.vertex(q, 1);
            back[3 - i] = stone.vertex(q, -1);
        }
        s.face(front, pigment, index);
        s.face(back, pigment, index + 1);
        for (0..4) |i| {
            const j = (i + 1) % 4;
            s.face(.{ front[j], front[i], back[3 - i], back[3 - j] }, pigment, index + i);
        }
    }
}

pub const preview_ruins = [_]arena.Site{
    .{ .x = -0.81, .z = 0, .w = 1.68, .d = 0.46, .top = 3.03, .kind = .arch, .missing = 4 },
    .{ .x = 1.83, .z = 0, .w = 0.64, .d = 0.61, .top = 1.77, .kind = .pier, .mirror = true },
};

fn previewRuinVertices(list: *std.ArrayListUnmanaged(StoneVertex)) !void {
    for (preview_ruins) |site| {
        const fabric = arena.masonry.Fabric.build(site);
        try ruin(&fabric, list, wardrobe.neutral_sample, .{}, .preview);
    }
}

pub fn previewRuin() !paper.VertexArray {
    var list = std.ArrayListUnmanaged(StoneVertex){};
    defer list.deinit(std.heap.page_allocator);
    try previewRuinVertices(&list);
    return paper.loadVertexArray(list.items.ptr, list.items.len, false);
}

test "every isolated ruin triangle carries the preview stone material" {
    var list = std.ArrayListUnmanaged(StoneVertex){};
    defer list.deinit(std.heap.page_allocator);
    try previewRuinVertices(&list);
    try std.testing.expect(list.items.len > 0);
    try std.testing.expectEqual(@as(usize, 0), list.items.len % 3);
    const uv = (wardrobe.Fitting{}).sampledUV(.stone, wardrobe.neutral_sample);
    for (list.items) |vertex| try std.testing.expectEqual(uv, vertex.uv);
}

pub fn brazier(p: V) void {
    brazierIn(null, arena.brazierOf(.{ .kind = .brazier, .x = p.x, .z = p.z, .lift = p.y - arena.brazier_y }), wardrobe.neutral_sample);
}

test "a posed brazier draws its rim around the placed fire" {
    const bowl = arena.brazierOf(.{ .kind = .brazier, .x = 3, .z = -1, .scale = 2, .yaw = 90, .lean = 15, .lean_dir = 45, .lift = 0.5 });
    var list = std.ArrayListUnmanaged(StoneVertex){};
    defer list.deinit(std.heap.page_allocator);
    sink = &list;
    defer sink = null;
    brazierIn(null, bowl, wardrobe.neutral_sample);
    try std.testing.expectEqual(arena.brazier_sides * 9, list.items.len);
    const foot = list.items[0].p;
    const rim = list.items[1].p;
    const cap = list.items[6].p;
    try std.testing.expectApproxEqAbs(arena.brazier_base_radius * bowl.scale, rl.math.vector3Distance(foot, bowl.foot), 0.00001);
    try std.testing.expectApproxEqAbs(arena.brazier_radius * bowl.scale, rl.math.vector3Distance(rim, cap), 0.00001);
    try std.testing.expectApproxEqAbs(arena.brazier_lip_drop * bowl.scale, rl.math.vector3Distance(cap, bowl.pos), 0.00001);
}

// A raised plot on its four cliff faces, its top a strip of each ground cover.
pub fn previewFloor() void {
    const h = 1.5;
    const drop = terrain.step / 2;
    const covers = std.enums.values(terrain.Cover);
    const strip = 2 * h / @as(f32, @floatFromInt(covers.len));
    for (covers, 0..) |cover, i| {
        const part = Part.ofCover(cover);
        const x0 = -h + strip * @as(f32, @floatFromInt(i));
        rl.gl.rlTexCoord2f(part.texCoord(), 0);
        quad(v(x0, 0, -h), v(x0, 0, h), v(x0 + strip, 0, h), v(x0 + strip, 0, -h), part.color());
    }
    rl.gl.rlTexCoord2f(Part.cliff.texCoord(), 0);
    for ([_]f32{ -1, 1 }) |s| {
        facing(v(s * h, 0, -h), v(s * h, 0, h), v(s * h, -drop, h), v(s * h, -drop, -h), v(s, 0, 0), Part.cliff.color());
        facing(v(-h, 0, s * h), v(h, 0, s * h), v(h, -drop, s * h), v(-h, -drop, s * h), v(0, 0, s), Part.cliff.color());
    }
    rl.gl.rlTexCoord2f(0, 0);
}

pub const Props = struct {
    gates: []const arena.Gate,
    braziers: []const arena.Brazier,
    ground: *const terrain.Ground,
    // The editor draws every visible item in its baked batches.
    cull: bool = true,

    pub fn loaded(area: *arena.Arena) Props {
        return .{ .gates = area.gates(), .braziers = area.braziers(), .ground = area.groundMap() };
    }
};

const terrain = arena.terrain;
// The surface shader reads these V tags as ground cover, exposed soil, ground fixtures and water.
pub const ground_tag: f32 = -2;
pub const cliff_tag: f32 = -4;
pub const plain_tag: f32 = -6;
pub const water_tag: f32 = -8;
pub const land_tag_tolerance: f32 = (ground_tag - cliff_tag) / 2;
comptime {
    const tags = [_]f32{ ground_tag, cliff_tag, plain_tag, water_tag };
    for (tags[0 .. tags.len - 1], tags[1..]) |above, below| std.debug.assert(above - below == 2 * land_tag_tolerance);
    std.debug.assert(ground_tag + land_tag_tolerance < 0);
}
const ground_color = 0xa5a99c;
const cliff_color = Part.cliff.pigment();
const water_color = 0x36576a;
const ladder_color = 0x6e5539;

fn facing(a: V, b: V, c: V, d: V, toward: V, color: Color) void {
    const n = rl.math.vector3CrossProduct(rl.math.vector3Subtract(b, a), rl.math.vector3Subtract(c, a));
    if (rl.math.vector3DotProduct(n, toward) >= 0) quad(a, b, c, d, color) else quad(d, c, b, a, color);
}

fn slab(center: V, size: V, color: Color) void {
    const h = rl.math.vector3Scale(size, 0.5);
    for ([_]f32{ -1, 1 }) |s| {
        const x = center.x + s * h.x;
        facing(v(x, center.y - h.y, center.z - h.z), v(x, center.y + h.y, center.z - h.z), v(x, center.y + h.y, center.z + h.z), v(x, center.y - h.y, center.z + h.z), v(s, 0, 0), color);
        const y = center.y + s * h.y;
        facing(v(center.x - h.x, y, center.z - h.z), v(center.x + h.x, y, center.z - h.z), v(center.x + h.x, y, center.z + h.z), v(center.x - h.x, y, center.z + h.z), v(0, s, 0), color);
        const z = center.z + s * h.z;
        facing(v(center.x - h.x, center.y - h.y, z), v(center.x + h.x, center.y - h.y, z), v(center.x + h.x, center.y + h.y, z), v(center.x - h.x, center.y + h.y, z), v(0, 0, s), color);
    }
}

const cellEdge = terrain.cellEdge;

const Window = terrain.Window;

fn floorWindow(scene: Props) Window {
    return .floor(scene.ground.hx, scene.ground.hz);
}

fn planePoint(p: terrain.Point, y: f32) V {
    return v(p[0], y, p[1]);
}

fn curvedCell(g: *const terrain.Ground, c: usize, sheet: Sheet) void {
    const m = terrain.center(c);
    const k = g.cells[c];
    const color = rgb(if (sheet == .water) water_color else ground_color);
    const cy = arena.floor_y + (if (sheet == .water) k.water else k.y);
    var rim: [12]V = undefined;
    var len: usize = 0;
    for (0..terrain.turns.len) |n| {
        const corner = planePoint(terrain.cornerOf(c, n), 0);
        const b = g.bend(c, n) orelse {
            rim[len] = corner;
            len += 1;
            continue;
        };
        const outer = g.cells[b.outside];
        const oy = arena.floor_y + (if (sheet == .water) outer.water else outer.y);
        for (b.points(n), 0..) |point, i| {
            const p = planePoint(point, 0);
            if (i != 0 and (sheet == .tops or outer.wet))
                tri(height(corner, oy), height(p, oy), height(rim[len - 1], oy), color);
            rim[len] = p;
            len += 1;
        }
    }
    if (sheet == .tops or k.wet) for (rim[0..len], 0..) |p, i| {
        const q = rim[(i + 1) % len];
        if (p.x != q.x or p.z != q.z) tri(v(m[0], cy, m[1]), height(p, cy), height(q, cy), color);
    };
}

// One row's cells in the runs a sheet draws as one flat quad; curved cells are drawn as the walk passes them.
const Runs = struct {
    g: *const terrain.Ground,
    sheet: Sheet,
    j: usize,
    i: usize,
    last: usize,

    // The first and last column of the next run; a sloped top is a run of its own.
    fn next(r: *Runs) ?[2]usize {
        while (r.i <= r.last) {
            const first = r.i;
            const c = terrain.index(first, r.j);
            const k = r.g.cells[c];
            r.i += 1;
            if (r.g.corners[c] != 0) {
                curvedCell(r.g, c, r.sheet);
                continue;
            }
            switch (r.sheet) {
                .water => if (!k.wet) continue,
                else => if (k.sloped()) return .{ first, first },
            }
            while (r.i <= r.last) : (r.i += 1) {
                const n = terrain.index(r.i, r.j);
                if (r.g.corners[n] != 0 or !joins(r.sheet, k, r.g.cells[n])) break;
            }
            return .{ first, r.i - 1 };
        }
        return null;
    }

    fn joins(sheet: Sheet, k: terrain.Cell, n: terrain.Cell) bool {
        return switch (sheet) {
            .water => n.wet and n.water == k.water,
            else => !n.sloped() and n.y == k.y,
        };
    }
};

// Ground tops, basin floors included, and the floor's skirt.
fn emitTops(scene: Props) void {
    const g = scene.ground;
    const hx = g.hx;
    const hz = g.hz;
    const fy = arena.floor_y;
    const moss = rgb(ground_color);
    const cliff = rgb(cliff_color);
    const win = floorWindow(scene);
    texCoord(0, ground_tag);
    if (g.flat) {
        quad(v(-hx, fy, -hz), v(-hx, fy, hz), v(hx, fy, hz), v(hx, fy, -hz), moss);
    } else for (win.j0..win.j1 + 1) |j| {
        const z0 = @max(-hz, cellEdge(j));
        const z1 = @min(hz, cellEdge(j + 1));
        var runs = Runs{ .g = g, .sheet = .tops, .j = j, .i = win.i0, .last = win.i1 };
        while (runs.next()) |run| {
            const c = terrain.index(run[0], j);
            const k = g.cells[c];
            const x0 = @max(-hx, cellEdge(run[0]));
            const x1 = @min(hx, cellEdge(run[1] + 1));
            if (k.sloped()) {
                facing(v(x0, fy + k.at(c, x0, z0), z0), v(x0, fy + k.at(c, x0, z1), z1), v(x1, fy + k.at(c, x1, z1), z1), v(x1, fy + k.at(c, x1, z0), z0), v(0, 1, 0), moss);
            } else quad(v(x0, fy + k.y, z0), v(x0, fy + k.y, z1), v(x1, fy + k.y, z1), v(x1, fy + k.y, z0), moss);
        }
    }
    const inset = arena.plinth_inset;
    const bottom = arena.base_y + g.lowest;
    texCoord(0, cliff_tag);
    for ([_]bool{ false, true }) |far| {
        const j = if (far) win.j1 else win.j0;
        const z = if (far) hz else -hz;
        for (win.i0..win.i1 + 1) |i| {
            const c = terrain.index(i, j);
            const x0 = @max(-hx, cellEdge(i));
            const x1 = @min(hx, cellEdge(i + 1));
            const bz = z - std.math.sign(z) * inset;
            facing(v(x0, fy + g.cells[c].at(c, x0, z), z), v(x1, fy + g.cells[c].at(c, x1, z), z), v(std.math.clamp(x1, -hx + inset, hx - inset), bottom, bz), v(std.math.clamp(x0, -hx + inset, hx - inset), bottom, bz), v(0, 0, std.math.sign(z)), cliff);
        }
        const i = if (far) win.i1 else win.i0;
        const x = if (far) hx else -hx;
        for (win.j0..win.j1 + 1) |row| {
            const c = terrain.index(i, row);
            const z0 = @max(-hz, cellEdge(row));
            const z1 = @min(hz, cellEdge(row + 1));
            const bx = x - std.math.sign(x) * inset;
            facing(v(x, fy + g.cells[c].at(c, x, z0), z0), v(x, fy + g.cells[c].at(c, x, z1), z1), v(bx, bottom, std.math.clamp(z1, -hz + inset, hz - inset)), v(bx, bottom, std.math.clamp(z0, -hz + inset, hz - inset)), v(std.math.sign(x), 0, 0), cliff);
        }
    }
}

// Each pond's surface, in runs of wet cells at one level; drawn over the basin floor after the opaque ground.
fn emitWater(scene: Props) void {
    const g = scene.ground;
    if (g.flat) return;
    const fy = arena.floor_y;
    const color = rgb(water_color);
    const win = floorWindow(scene);
    texCoord(0, water_tag);
    for (win.j0..win.j1 + 1) |j| {
        const z0 = @max(-g.hz, cellEdge(j));
        const z1 = @min(g.hz, cellEdge(j + 1));
        var runs = Runs{ .g = g, .sheet = .water, .j = j, .i = win.i0, .last = win.i1 };
        while (runs.next()) |run| {
            const x0 = @max(-g.hx, cellEdge(run[0]));
            const x1 = @min(g.hx, cellEdge(run[1] + 1));
            const y = fy + g.cells[terrain.index(run[0], j)].water;
            quad(v(x0, y, z0), v(x0, y, z1), v(x1, y, z1), v(x1, y, z0), color);
        }
    }
}

// Cliff faces on the east and south edges of the cells in `tile`, against neighbours anywhere on the floor.
fn emitWalls(scene: Props, tile: Window) void {
    const g = scene.ground;
    const hx = g.hx;
    const hz = g.hz;
    const fy = arena.floor_y;
    const cliff = rgb(cliff_color);
    const floor = floorWindow(scene);
    for (tile.j0..tile.j1 + 1) |j| for (tile.i0..tile.i1 + 1) |i| {
        const a = terrain.index(i, j);
        const ka = g.cells[a];
        if (g.corners[a] != 0) for (0..terrain.turns.len) |corner| {
            const bend = g.bend(a, corner) orelse continue;
            const other = g.cells[bend.outside];
            if (ka.y == other.y) continue;
            texCoord(0, cliff_tag);
            const points = bend.points(corner);
            const sign: f32 = if (ka.y > other.y) 1 else -1;
            const toward = v(sign * bend.sign[0], 0, sign * bend.sign[1]);
            for (points[0..2], points[1..3]) |p, q| {
                facing(planePoint(p, fy + ka.y), planePoint(q, fy + ka.y), planePoint(q, fy + other.y), planePoint(p, fy + other.y), toward, cliff);
            }
        };
        for ([_]bool{ true, false }) |east| {
            if (if (east) i == floor.i1 else j == floor.j1) continue;
            const b = if (east) terrain.index(i + 1, j) else terrain.index(i, j + 1);
            var ends: [2][2]f32 = if (east)
                .{ .{ cellEdge(i + 1), @max(-hz, cellEdge(j)) }, .{ cellEdge(i + 1), @min(hz, cellEdge(j + 1)) } }
            else
                .{ .{ @max(-hx, cellEdge(i)), cellEdge(j + 1) }, .{ @min(hx, cellEdge(i + 1)), cellEdge(j + 1) } };
            const out = if (east) v(1, 0, 0) else v(0, 0, 1);
            const kb = g.cells[b];
            if (!ka.sloped() and !kb.sloped() and ka.y == kb.y) continue;
            const ac: [2]usize = if (east) .{ 3, 2 } else .{ 1, 2 };
            const bc: [2]usize = if (east) .{ 0, 1 } else .{ 0, 3 };
            const along: usize = if (east) 1 else 0;
            for (0..2) |end| {
                const bend = g.bend(a, ac[end]) orelse g.bend(b, bc[end]) orelse continue;
                ends[end][along] += if (end == 0) bend.profile.cut[along] else -bend.profile.cut[along];
            }
            if (ends[0][along] >= ends[1][along]) continue;
            var ya: [2]f32 = undefined;
            var yb: [2]f32 = undefined;
            for (ends, 0..) |p, n| {
                ya[n] = ka.at(a, p[0], p[1]);
                yb[n] = kb.at(b, p[0], p[1]);
            }
            const p0 = ends[0];
            const p1 = ends[1];
            if (@max(@abs(ya[0] - yb[0]), @abs(ya[1] - yb[1])) > 0.0001) {
                const toward = if (ya[0] + ya[1] > yb[0] + yb[1]) out else rl.math.vector3Negate(out);
                texCoord(0, cliff_tag);
                facing(v(p0[0], fy + ya[0], p0[1]), v(p1[0], fy + ya[1], p1[1]), v(p1[0], fy + yb[1], p1[1]), v(p0[0], fy + yb[0], p0[1]), toward, cliff);
            }
        }
    };
}

fn emitLadder(l: terrain.Ladder) void {
    const fy = arena.floor_y;
    const wood = rgb(ladder_color);
    texCoord(0, plain_tag);
    const across = v(-l.dz, 0, l.dx);
    const at = l.back(0.07);
    const low = fy + l.low;
    const high = fy + @max(l.high, l.low + 0.6) + 0.35;
    const rail = v(@abs(across.x) * 0.06 + @abs(l.dx) * 0.06, high - low, @abs(across.z) * 0.06 + @abs(l.dz) * 0.06);
    for ([_]f32{ -0.27, 0.27 }) |s| slab(v(at[0] + across.x * s, (low + high) / 2, at[1] + across.z * s), rail, wood);
    var y = low + 0.28;
    while (y < high - 0.1) : (y += 0.3) slab(v(at[0], y, at[1]), v(@abs(across.x) * 0.54 + @abs(l.dx) * 0.04, 0.05, @abs(across.z) * 0.54 + @abs(l.dz) * 0.04), wood);
}

const grove_mesh = @import("grove.zig");
// Cells per side of one culled run of wall faces.
const wall_tile = 8;

// Tops and skirt in one item; walls by tile and each ladder as items the lamp faces cull; ponds in one item.
const Sheet = enum { tops, walls, water };

// The ground as uploaded batches, rebuilt only when the ground or the floor changes.
const GroundMesh = struct {
    serial: u64 = 0,
    sheets: std.EnumArray(Sheet, grove_mesh.Batch) = .initFill(.{ .vertices = &.{}, .items = &.{} }),

    fn sheet(m: *const GroundMesh, s: Sheet) *const grove_mesh.Batch {
        return m.sheets.getPtrConst(s);
    }

    fn release(m: *GroundMesh) void {
        for (&m.sheets.values) |batch| batch.deinit();
        m.* = .{};
    }
};

var ground_mesh: GroundMesh = .{};

pub fn releaseGround() void {
    ground_mesh.release();
}

fn closeItem(list: []const StoneVertex, first: usize) ?grove_mesh.Item {
    if (list.len == first) return null;
    return grove_mesh.itemOver(list, first, list.len - first);
}

fn emitWallTiles(scene: Props, list: *std.ArrayListUnmanaged(StoneVertex), items: *std.ArrayListUnmanaged(grove_mesh.Item)) !void {
    const floor = floorWindow(scene);
    var j = floor.j0;
    while (j <= floor.j1) : (j += wall_tile) {
        var i = floor.i0;
        while (i <= floor.i1) : (i += wall_tile) {
            const first = list.items.len;
            emitWalls(scene, .{ .i0 = i, .i1 = @min(i + wall_tile - 1, floor.i1), .j0 = j, .j1 = @min(j + wall_tile - 1, floor.j1) });
            if (closeItem(list.items, first)) |item| try items.append(std.heap.page_allocator, item);
        }
    }
}

fn bakeBatch(scene: Props, sheet: Sheet) !grove_mesh.Batch {
    const gpa = std.heap.page_allocator;
    var list = std.ArrayListUnmanaged(StoneVertex){};
    defer list.deinit(gpa);
    var items = std.ArrayListUnmanaged(grove_mesh.Item){};
    defer items.deinit(gpa);
    sink = &list;
    sink_failed = false;
    defer sink = null;
    switch (sheet) {
        .tops, .water => {
            if (sheet == .tops) emitTops(scene) else emitWater(scene);
            if (closeItem(list.items, 0)) |item| try items.append(gpa, item);
        },
        .walls => {
            if (!scene.ground.flat) try emitWallTiles(scene, &list, &items);
            for (scene.ground.ladders.constSlice()) |l| {
                const first = list.items.len;
                emitLadder(l);
                if (closeItem(list.items, first)) |item| try items.append(gpa, item);
            }
        },
    }
    if (sink_failed) return error.OutOfMemory;
    var batch = grove_mesh.Batch{ .vertices = try list.toOwnedSlice(gpa), .items = &.{} };
    errdefer batch.deinit();
    batch.items = try items.toOwnedSlice(gpa);
    try batch.upload();
    return batch;
}

// Before a frame draws: rebuilds the terrain sheets for a changed ground.
pub fn bakeGround(scene: Props) !void {
    if (ground_mesh.serial == scene.ground.serial) return;
    var next = GroundMesh{ .serial = scene.ground.serial };
    errdefer next.release();
    for (std.enums.values(Sheet)) |sheet| next.sheets.set(sheet, try bakeBatch(scene, sheet));
    ground_mesh.release();
    ground_mesh = next;
}

fn groundMesh(scene: Props) ?*const GroundMesh {
    return if (ground_mesh.serial == scene.ground.serial) &ground_mesh else null;
}

// `near` draws only the walls and ladders one lamp face sees: they are what cast the lantern's shadows, and the
// tops would shadow themselves. Water casts no shadow; `water` draws it in the view pass alone.
pub fn ground(scene: Props, near: ?LampFace, shader: rl.Shader) void {
    const mesh = groundMesh(scene) orelse return;
    if (near) |face| {
        if (mesh.sheet(.walls).items.len == 0) return;
        grove_mesh.drawBatches(shader, .{ .lamp = face }, &.{mesh.sheet(.walls)});
    } else grove_mesh.drawBatches(shader, null, &.{ mesh.sheet(.tops), mesh.sheet(.walls) });
}

// Translucent, so it goes after every opaque surface it covers.
pub fn water(scene: Props, shader: rl.Shader) void {
    if (scene.ground.flat) return;
    const mesh = groundMesh(scene) orelse return;
    grove_mesh.drawBatches(shader, null, &.{mesh.sheet(.water)});
}

test "the fixture pond and its bed meet all four faceted banks" {
    const maps = @import("world.zig");
    var w = try maps.loadBundled(maps.terrain_fixture);
    defer w.deinit();
    const g = try std.testing.allocator.create(terrain.Ground);
    defer std.testing.allocator.destroy(g);
    g.build(&w);
    const scene = Props{ .gates = &.{}, .braziers = &.{}, .ground = g };
    const gpa = std.heap.page_allocator;
    var wet_area: f32 = 0;
    for (g.cells) |k| {
        if (k.wet) wet_area += terrain.cell * terrain.cell;
    }
    var pond_area = wet_area;
    var bends: usize = 0;
    for (g.cells, 0..) |k, c| {
        if (!k.wet) continue;
        for (0..terrain.turns.len) |n| if (g.bend(c, n)) |b| {
            const p = b.profile;
            pond_area -= 0.5 * (p.cut[0] * p.knee[1] + p.cut[1] * p.knee[0]);
            bends += 1;
        };
    }
    try std.testing.expectEqual(@as(usize, 4), bends);
    try std.testing.expect(wet_area > 0);
    for ([_]Sheet{ .tops, .water }) |sheet| {
        var list = std.ArrayListUnmanaged(StoneVertex){};
        defer list.deinit(gpa);
        sink = &list;
        if (sheet == .tops) emitTops(scene) else emitWater(scene);
        sink = null;
        var area: f32 = 0;
        for (std.mem.bytesAsSlice([3]StoneVertex, std.mem.sliceAsBytes(list.items))) |t| {
            const c = rl.math.vector3Scale(rl.math.vector3Add(rl.math.vector3Add(t[0].p, t[1].p), t[2].p), 1.0 / 3.0);
            if (sheet == .water) {
                try std.testing.expect(g.wet(c.x, c.z));
                try std.testing.expectApproxEqAbs(arena.floor_y + g.top(c.x, c.z), c.y, 0.0001);
                try std.testing.expectEqual(water_tag, t[0].uv.y);
            } else if (t[0].uv.y == ground_tag) {
                try std.testing.expectApproxEqAbs(arena.floor_y + g.rise(c.x, c.z), c.y, 0.0001);
                if (!g.wet(c.x, c.z)) continue;
            } else continue;
            const normal = rl.math.vector3CrossProduct(rl.math.vector3Subtract(t[1].p, t[0].p), rl.math.vector3Subtract(t[2].p, t[0].p));
            try std.testing.expect(normal.y > 0);
            area += 0.5 * normal.y;
        }
        try std.testing.expectApproxEqAbs(pond_area, area, 0.001);
    }
}

test "the island, inlet and narrow channel have a wall precisely between wet and dry ground" {
    const maps = @import("world.zig");
    var w = try maps.loadBundled(maps.shore_fixture);
    defer w.deinit();
    const g = try std.testing.allocator.create(terrain.Ground);
    defer std.testing.allocator.destroy(g);
    g.build(&w);
    const scene = Props{ .gates = &.{}, .braziers = &.{}, .ground = g };
    var list = std.ArrayListUnmanaged(StoneVertex){};
    defer list.deinit(std.heap.page_allocator);
    sink = &list;
    emitWalls(scene, floorWindow(scene));
    sink = null;
    var diagonal_faces: usize = 0;
    for (std.mem.bytesAsSlice([3]StoneVertex, std.mem.sliceAsBytes(list.items))) |t| {
        const a = t[0].p;
        const b = t[1].p;
        const c = t[2].p;
        const normal = rl.math.vector3Normalize(rl.math.vector3CrossProduct(rl.math.vector3Subtract(b, a), rl.math.vector3Subtract(c, a)));
        const x = (a.x + b.x + c.x) / 3;
        const z = (a.z + b.z + c.z) / 3;
        try std.testing.expect(g.wet(x + 0.002 * normal.x, z + 0.002 * normal.z));
        try std.testing.expect(!g.wet(x - 0.002 * normal.x, z - 0.002 * normal.z));
        if (@abs(normal.x) > 0.2 and @abs(normal.z) > 0.2) diagonal_faces += 1;
    }
    try std.testing.expect(diagonal_faces > 30);
}

test "walls baked tile by tile are the faces one pass over the whole floor emits" {
    const maps = @import("world.zig");
    var w = try maps.loadBundled(maps.terrain_fixture);
    defer w.deinit();
    const g = try std.testing.allocator.create(terrain.Ground);
    defer std.testing.allocator.destroy(g);
    g.build(&w);
    const scene = Props{ .gates = &.{}, .braziers = &.{}, .ground = g };
    const gpa = std.heap.page_allocator;
    var whole = std.ArrayListUnmanaged(StoneVertex){};
    defer whole.deinit(gpa);
    sink = &whole;
    emitWalls(scene, floorWindow(scene));
    sink = null;
    var tiled = std.ArrayListUnmanaged(StoneVertex){};
    defer tiled.deinit(gpa);
    var items = std.ArrayListUnmanaged(grove_mesh.Item){};
    defer items.deinit(gpa);
    sink = &tiled;
    try emitWallTiles(scene, &tiled, &items);
    sink = null;
    try std.testing.expect(items.items.len > 1);
    try std.testing.expect(whole.items.len > 0);
    const Order = struct {
        fn less(_: void, a: [3]StoneVertex, b: [3]StoneVertex) bool {
            return std.mem.order(u8, std.mem.asBytes(&a), std.mem.asBytes(&b)) == .lt;
        }
    };
    const a = std.mem.bytesAsSlice([3]StoneVertex, std.mem.sliceAsBytes(whole.items));
    const b = std.mem.bytesAsSlice([3]StoneVertex, std.mem.sliceAsBytes(tiled.items));
    std.mem.sort([3]StoneVertex, @constCast(a), {}, Order.less);
    std.mem.sort([3]StoneVertex, @constCast(b), {}, Order.less);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(a), std.mem.sliceAsBytes(b));
}

pub const Pass = enum { view, sun };

pub fn world(grove: *const grove_mesh.Mesh, pass: Pass, shader: rl.Shader, scene: Props) void {
    // Raylib's untextured triangles inherit the last UV, including during shadow passes.
    rl.gl.rlTexCoord2f(0, 0);
    ground(scene, null, shader);
    gateway(null, scene);
    const projection = rl.gl.rlGetMatrixProjection();
    const view: grove_mesh.View = if (scene.cull and projection.m15 == 1)
        .{ .ortho = .init(rl.math.matrixMultiply(rl.gl.rlGetMatrixModelview(), projection)) }
    else
        .all;
    grove.draw(shader, view, pass == .sun);
}

const Body = struct {
    pos: V,
    face: V,
    tilt: f32 = 0,
    bob: f32 = 0,

    fn pt(b: Body, local: V) V {
        return melee.bodyPoint(b.pos, b.face, b.tilt, b.bob, local);
    }
};

fn rollLanding(t: f32) f32 {
    return melee.ease(t, game.roll_turn_start, game.roll_exit_end);
}

fn heroBody(g: *const game.Game, t: f32, stroke: Stroke) Body {
    var b: Body = .{ .pos = g.pos, .face = g.face };
    if (g.state == .dead) {
        b.tilt = 0.384 * g.slump() + 0.349 * melee.ease(g.fallProgress(), 0.5, 0.85);
        b.bob = -0.51 * g.slump();
    } else if (g.action == .roll) {
        const landing = rollLanding(t);
        const shoulder_contact = melee.window(t, 0.10, 0.20, 0.24, 0.34);
        b.tilt = hero_model.rollPitch(t) + landing * g.motion.runLean();
        b.bob = 0.28 * melee.arch(t) * (1 - landing) + 0.034 * shoulder_contact + landing * g.motion.bob();
    } else if (g.action == .stagger) {
        const recoil = g.staggerArc();
        b.tilt = -0.21 * recoil;
        b.bob = -0.09 * recoil;
    } else if (g.action == .idle) {
        b.tilt = g.motion.runLean() + 0.10 * g.motion.guard;
        b.bob = g.motion.bob();
    } else {
        b.tilt = stroke.tilt;
        b.bob = -stroke.dip;
    }
    return b;
}

fn seen(b: paper.Bounds, face: LampFace) bool {
    return face.sees(b.center, b.radius);
}

const Pose = struct {
    body: Body,
    stroke: Stroke,

    pub fn bounds(p: Pose) paper.Bounds {
        // Center beside the pitch pivot. The entire hand is within 0.8 m of
        // it; hilt plus blade add 0.17 m plus reach under any pitch or roll.
        const b = p.body;
        return .{ .center = height(b.pos, b.pos.y + b.bob + 0.80), .radius = 1.02 + p.stroke.reach };
    }

    fn inView(p: Pose, face: LampFace) bool {
        return seen(p.bounds(), face);
    }
};

fn heroStroke(g: *const game.Game, t: f32) Stroke {
    const swing = g.motion.armSwing();
    const run = g.motion.run();
    var carry = melee.carry;
    carry.hand = rl.math.vector3Add(carry.grip(), v(0, 0.055 * run, (0.048 + 0.085 * run) * swing));
    carry.pitch += (0.085 + 0.16 * run) * swing + (0.36 + 0.45 * run) * g.motion.moving;
    if (g.state == .dead) return melee.blend(carry, melee.heroPose(v(0.45, 0.82, 0.16), 1.65, -0.08, 0.28), g.slump());
    if (g.action == .stagger) return melee.blend(carry, melee.heroPose(v(0.57, 0.91, 0.24), 1.07, 0.32, 0.19), g.staggerArc());
    if (g.action == .roll) {
        const sweep = melee.ease(t, 0, 0.11) * (1 - rollLanding(t));
        return melee.blend(carry, melee.heroPose(v(0.46, 0.96, 0.16), 1.92, -0.13, 0.30), sweep);
    }
    const ready = melee.blend(carry, melee.heroPose(v(0.41, 0.75, -0.10), 1.76, -0.34, 0.18), g.motion.guard);
    const attack = switch (g.action) {
        .heavy => melee.heavy(t),
        .swing => melee.light(t, g.cut),
        else => return ready,
    };
    var posed = attack;
    const entry = 1 - melee.ease(t, 0, 0.12);
    posed.hand = rl.math.vector3Add(attack.grip(), rl.math.vector3Scale(rl.math.vector3Subtract(ready.grip(), melee.carry.grip()), entry));
    posed.pitch += (ready.pitch - melee.carry.pitch) * entry;
    posed.yaw += (ready.yaw - melee.carry.yaw) * entry;
    posed.roll += (ready.roll - melee.carry.roll) * entry;
    return posed;
}

fn slimePose(foe: game.Foe, time: f32) slime.Pose {
    var pose = slime.Pose{ .pos = foe.pos, .face = foe.face, .size = foe.tune().size, .clock = time, .fitting = foe.fitting };
    const t = foe.attackProgress();
    switch (foe.state) {
        .chase => {
            pose.hop = foe.hop();
            pose.stretch = 1 + 0.2 * @sin(foe.stride);
            pose.lean = 0.14 * pose.hop;
        },
        .idle => pose.stretch = 1 + 0.045 * @sin(time * 2.6 + foe.pos.x),
        .windup => {
            const swell = melee.ease(t, 0, 0.8);
            const throw = melee.ease(t, 0.85, 1);
            pose.stretch = 1 + 0.3 * swell - 0.62 * throw;
            pose.lean = -0.2 * swell + 0.55 * throw;
            pose.reach = 1 - 0.1 * swell + 0.75 * throw;
        },
        .recover => {
            const k = foe.recoverProgress();
            const settle = k * k;
            pose.stretch = 1 - 0.32 * settle;
            pose.lean = 0.35 * settle;
            pose.reach = 1 + 0.65 * settle;
            pose.jiggle = 0.4 * k;
        },
        .stagger, .parried => {
            pose.stretch = 0.88;
            pose.jiggle = 1;
        },
        .crouch, .dash, .fallen => {},
    }
    pose.jiggle = @max(pose.jiggle, foe.flashLevel());
    return pose;
}

const pib_shiver_roll: f32 = 0.02;
const pib_shiver_pitch: f32 = 0.01;
const pib_shiver_rate: f32 = 30;

fn pibShiver(pose: *pib.Pose, timer: f32, weight: f32) void {
    pose.shiver = weight * pib_shiver_roll * @sin(timer * pib_shiver_rate);
    pose.tilt += weight * pib_shiver_pitch * @cos(timer * pib_shiver_rate * 1.3);
}

fn pibPose(foe: game.Foe, area: *arena.Arena) pib.Pose {
    var pose = pib.Pose{ .pos = foe.pos, .face = foe.face, .stride = foe.stride, .climb = arena.Climb.pose(foe.climb, area), .fitting = foe.fitting };
    const t = foe.attackProgress();
    switch (foe.state) {
        .windup => {
            const heave = melee.ease(t, 0, 0.55);
            const cock = melee.ease(t, 0.55, 0.84);
            const fall = std.math.clamp((t - 0.84) / 0.16, 0, 1);
            const slam = fall * fall;
            pose.raise = (heave + 0.12 * cock) * (1 - slam);
            pose.chop = slam;
            pose.tilt = -0.2 * heave - 0.06 * cock + 0.32 * slam;
            pose.drop = 0.03 * heave * (1 - slam) + 0.08 * slam;
        },
        .recover => {
            const lift = melee.ease(1 - foe.recoverProgress(), 0.35, 1);
            pose.chop = 1 - lift;
            pose.tilt = 0.06 * (1 - lift);
            pose.drop = 0.08 * (1 - lift);
        },
        .crouch => {
            const set = melee.ease(t, 0, 0.6);
            pose.lunge = set;
            pose.tilt = 0.3 * set;
            pose.drop = 0.08 * set;
            pibShiver(&pose, foe.timer, set);
        },
        .dash => {
            pose.lunge = 1;
            pose.tilt = 0.38;
            pose.drop = 0.05;
            pibShiver(&pose, foe.timer, 1);
        },
        .fallen => {
            pose.lunge = 1;
            pose.fall = foe.fallProgress();
        },
        .stagger, .parried => {
            pose.tilt = -0.32;
            pose.raise = 0.35;
        },
        .idle, .chase => {},
    }
    return pose;
}

test "a pib shivers through its lunge and stands still when idle" {
    const area = try arena.testArena();
    defer area.destroy();
    var foe = game.Foe.spawn(.pib, v(0, 0, 0));
    foe.state = .dash;
    var low: f32 = 0;
    var high: f32 = 0;
    for (0..40) |i| {
        foe.timer = @as(f32, @floatFromInt(i)) * game.tick;
        const pose = pibPose(foe, area);
        low = @min(low, pose.shiver);
        high = @max(high, pose.shiver);
        try std.testing.expect(@abs(pose.tilt - 0.38) <= pib_shiver_pitch + 1e-6);
    }
    try std.testing.expect(high - low > 1.5 * pib_shiver_roll);
    foe.state = .idle;
    try std.testing.expectEqual(@as(f32, 0), pibPose(foe, area).shiver);
}

pub const FoePose = union(game.FoeFamily) {
    pib: pib.Pose,
    slime: slime.Pose,
    bloat: bloat_model.Pose,
    golem: golem.Pose,

    pub fn bounds(p: FoePose) paper.Bounds {
        return switch (p) {
            inline else => |q| q.bounds(),
        };
    }

    fn inView(p: FoePose, face: LampFace) bool {
        return seen(p.bounds(), face);
    }

    fn hasMembrane(p: FoePose) bool {
        return p == .slime or p == .bloat;
    }

    pub fn build(p: FoePose, flash: bool, tell: bool, body: *paper.Mesh, membrane: *paper.Mesh) !void {
        switch (p) {
            .bloat => |pose| try bloat_model.build(pose, body, membrane),
            .pib => |pose| try pib.build(pose, flash, tell, body),
            .golem => |pose| try golem.build(pose, flash, tell, body),
            .slime => |pose| {
                try slime.buildCore(pose, flash, tell, body);
                try slime.buildMembrane(pose, flash, membrane);
            },
        }
    }
};

pub fn solidShadows(shader: rl.Shader, opacity: i32) void {
    const full: f32 = 1;
    rl.setShaderValue(shader, opacity, &full, .float);
}

const BirdPose = @import("bird.zig").Pose;
const placed_bird_slots = game.flock_capacity;
const bird_slots = placed_bird_slots + @import("weather.zig").flyover_slots;

pub const Actors = struct {
    birds: [bird_slots]?BirdPose = @splat(null),
    hero: Pose,
    rig: hero_model.Rig,
    foes: [game.foe_slots]?FoePose,
    visibility: [game.foe_slots]f32,

    pub fn init(g: *const game.Game, area: *arena.Arena) Actors {
        return withTerrainFade(g, null, area);
    }

    pub fn withTerrainFade(g: *const game.Game, fade: ?*const @import("vision.zig").TerrainFade, area: *arena.Arena) Actors {
        const stroke = heroStroke(g, g.actionProgress());
        const body = heroBody(g, g.actionProgress(), stroke);
        var result = Actors{ .hero = .{ .body = body, .stroke = stroke }, .rig = hero_model.Rig.init(g, body.tilt, body.bob, stroke, area), .foes = undefined, .visibility = undefined };
        for (&result.foes, &result.visibility, g.foes) |*pose, *opacity, foe| {
            opacity.* = if (foe.hp == 0) 0 else if (fade) |mask| mask.opacity(foe.pos) else g.vision.visibility(g.pos, foe.pos, area);
            pose.* = if (opacity.* == 0) null else switch (foe.family()) {
                .slime => .{ .slime = slimePose(foe, g.time) },
                .pib => .{ .pib = pibPose(foe, area) },
                .bloat => .{ .bloat = .{ .pos = foe.pos, .face = foe.face, .phase = 2.6 * g.time + 0.4 * foe.stride, .swell = foe.attackProgress(), .fitting = foe.fitting } },
                .golem => .{ .golem = golem.of(foe, g.time) },
            };
        }
        for (g.birds.constSlice(), 0..) |bird, i| {
            const pose = bird.pose(g.time) orelse continue;
            if (g.vision.everything or g.vision.canSee(g.pos, pose.pos, area)) result.birds[i] = pose;
        }
        result.birds[placed_bird_slots..].* = @import("weather.zig").flyover(g.weather);
        return result;
    }

    pub fn lantern(a: *const Actors) V {
        return a.rig.lampCenter();
    }

    pub fn castShadows(a: *const Actors, figures: *const Figures, face: ?LampFace, shader: rl.Shader, opacity: i32) void {
        solidShadows(shader, opacity);
        figures.birds.draw(shader, rl.gl.rlGetTextureIdDefault());
        if (face == null or a.hero.inView(face.?)) figures.hero.draw(shader, rl.gl.rlGetTextureIdDefault());
        for (a.foes, 0..) |optional, i| {
            const pose = optional orelse continue;
            if (face) |view| if (!pose.inView(view)) continue;
            rl.gl.rlDrawRenderBatchActive();
            rl.setShaderValue(shader, opacity, &a.visibility[i], .float);
            a.drawFoe(i, figures, shader, rl.gl.rlGetTextureIdDefault());
            if (pose.hasMembrane()) {
                const thin = 0.5 * a.visibility[i];
                rl.gl.rlDrawRenderBatchActive();
                rl.setShaderValue(shader, opacity, &thin, .float);
                figures.membranes[i].draw(shader, rl.gl.rlGetTextureIdDefault());
                rl.gl.rlDrawRenderBatchActive();
                solidShadows(shader, opacity);
            }
        }
        rl.gl.rlDrawRenderBatchActive();
        solidShadows(shader, opacity);
    }

    fn look(g: *const game.Game, i: usize) struct { flash: bool, tell: bool } {
        const foe = g.foes[i];
        return .{ .flash = foe.flashing(), .tell = foe.state == .crouch or (foe.state == .windup and foe.attackProgress() > 0.26) };
    }

    pub fn drawFoe(a: *const Actors, i: usize, figures: *const Figures, shader: rl.Shader, texture: u32) void {
        std.debug.assert(a.foes[i] != null);
        figures.foes[i].draw(shader, texture);
    }

    // Translucent gel goes after every opaque surface, without writing depth.
    pub fn drawMembrane(a: *const Actors, i: usize, figures: *const Figures, shader: rl.Shader, texture: u32) void {
        if (a.foes[i]) |pose| if (pose.hasMembrane()) figures.membranes[i].draw(shader, texture);
    }

    pub fn castLamp(a: *const Actors, grove: *const @import("grove.zig").Mesh, figures: *const Figures, face: LampFace, shader: rl.Shader, opacity: i32, scene: Props) void {
        ground(scene, face, shader);
        gateway(face, scene);
        grove.draw(shader, .{ .lamp = face }, true);
        a.castShadows(figures, face, shader, opacity);
    }
};

pub const Figures = struct {
    birds: paper.Mesh = .{},
    bird_poses: [bird_slots]?BirdPose = @splat(null),
    hero: paper.Mesh = .{},
    foes: [game.foe_slots]paper.Mesh = @splat(.{}),
    membranes: [game.foe_slots]paper.Mesh = @splat(.{}),
    built: Built = .{},

    const Hero = struct { rig: hero_model.Rig, flash: bool };
    const Foe = struct { pose: FoePose, flash: bool, tell: bool };
    const Built = struct {
        hero: ?Hero = null,
        foes: [game.foe_slots]?Foe = @splat(null),

        fn update(cache: *Built, models: anytype, a: *const Actors, g: *const game.Game) !void {
            const hero = Hero{ .rig = a.rig, .flash = g.flashing() };
            if (cache.hero == null or !std.meta.eql(cache.hero.?, hero)) {
                cache.hero = null;
                try models.buildHero(&hero);
                cache.hero = hero;
            }
            for (a.foes, &cache.foes, 0..) |optional, *last, i| {
                const pose = optional orelse continue;
                const look = Actors.look(g, i);
                const foe = Foe{ .pose = pose, .flash = pose != .bloat and look.flash, .tell = pose != .bloat and look.tell };
                if (last.*) |previous| if (std.meta.eql(previous, foe)) continue;
                last.* = null;
                try models.buildFoe(i, foe);
                last.* = foe;
            }
        }
    };

    pub fn build(figures: *Figures, a: *const Actors, g: *const game.Game) !void {
        if (!std.meta.eql(figures.bird_poses, a.birds)) {
            const mesh = figures.birds.start();
            @import("bird.zig").appendFlock(&a.birds, mesh);
            try mesh.upload();
            figures.bird_poses = a.birds;
        }
        try figures.built.update(figures, a, g);
    }

    fn buildHero(figures: *Figures, hero: *const Hero) !void {
        try hero_model.build(&hero.rig, hero.flash, &figures.hero);
    }

    fn buildFoe(figures: *Figures, i: usize, foe: Foe) !void {
        try foe.pose.build(foe.flash, foe.tell, &figures.foes[i], &figures.membranes[i]);
    }

    pub fn deinit(figures: *Figures) void {
        figures.birds.deinit();
        figures.hero.deinit();
        for (&figures.foes) |*mesh| mesh.deinit();
        for (&figures.membranes) |*mesh| mesh.deinit();
    }
};

test "figure uploads follow individual poses and retry only unfinished meshes" {
    const area = try arena.testArena();
    defer area.destroy();
    const Uploads = struct {
        hero: usize = 0,
        foes: [2]usize = .{ 0, 0 },
        fail: bool = false,

        fn buildHero(u: *@This(), _: *const Figures.Hero) !void {
            u.hero += 1;
        }

        fn buildFoe(u: *@This(), i: usize, _: Figures.Foe) !void {
            u.foes[i] += 1;
            if (u.fail and i == 1) return error.UploadFailed;
        }
    };
    var g = game.Game.with(.{}, area);
    g.clearFoes();
    g.vision.revealAll();
    for (g.foes[0..2], 0..) |*foe, i| foe.* = .spawn(.pib, v(@floatFromInt(i), 0, 2));
    var actors = Actors.init(&g, area);
    var uploads = Uploads{};
    var cache = Figures.Built{};
    try cache.update(&uploads, &actors, &g);
    actors.rig.breath += 1;
    actors.visibility[0] = 0.5;
    try cache.update(&uploads, &actors, &g);
    try std.testing.expectEqual(@as(usize, 2), uploads.hero);
    try std.testing.expectEqual([2]usize{ 1, 1 }, uploads.foes);

    g.foes[0].flash = 1;
    actors.foes[1].?.pib.pos.z += 1;
    uploads.fail = true;
    try std.testing.expectError(error.UploadFailed, cache.update(&uploads, &actors, &g));
    try std.testing.expect(cache.foes[1] == null);
    uploads.fail = false;
    try cache.update(&uploads, &actors, &g);
    try std.testing.expectEqual([2]usize{ 2, 3 }, uploads.foes);

    actors.foes[0] = null;
    try cache.update(&uploads, &actors, &g);
    g.foes[0] = .spawn(.slime, v(0, 0, 2));
    actors = Actors.init(&g, area);
    try cache.update(&uploads, &actors, &g);
    try std.testing.expectEqual([2]usize{ 3, 4 }, uploads.foes);
}

test "lamp face culling keeps straddling geometry, rolled swords and fallen figures" {
    const area = try arena.testArena();
    defer area.destroy();
    const view = LampFace{ .origin = v(0, 0, 0), .direction = v(0, 0, 1), .near = 0.24, .far = 8 };
    try std.testing.expect(view.sees(v(4.6, 0, 4), 0.5));
    try std.testing.expect(!view.sees(v(4.8, 0, 4), 0.5));
    try std.testing.expect(view.sees(v(0, 0, 8.3), 0.31));
    try std.testing.expect(!view.sees(v(0, 0, -1), 0.30));
    var g = game.Game.fresh(area);
    for ([_]game.Action{ .swing, .heavy, .roll, .stagger }) |action| {
        g.action = action;
        g.duration = 1;
        for (0..25) |i| {
            g.timer = 1 - f(i) / 24;
            g.pos = v(0, 0, 0);
            var hero = Actors.init(&g, area).hero;
            const tip = hero.body.pt(hero.stroke.localEdge(1));
            g.pos = v(4 - tip.x, 0, 4 - tip.z);
            hero = Actors.init(&g, area).hero;
            try std.testing.expect(hero.inView(view));
        }
    }
    g.state = .dead;
    const fallen = Actors.init(&g, area).hero;
    const hand = fallen.body.pt(fallen.stroke.grip());
    const from_hand = LampFace{ .origin = height(hand, hand.y + 0.4), .direction = v(0, -1, 0), .near = 0.24, .far = 8 };
    try std.testing.expect(fallen.inView(from_hand));
}

fn fireClock(time: f32, index: usize) f32 {
    return time + f(index) * 1.8;
}

fn fire(center: V, time: f32, index: usize) void {
    const clock = fireClock(time, index);
    const flicker = @sin(clock * 6.1) * 0.06 + @sin(clock * 13.3) * 0.03;
    const low = height(center, center.y - 0.035);
    const tip = v(center.x + 0.10 + flicker, center.y + 0.62 + flicker, center.z + 0.07);
    var rim: [5]V = undefined;
    for (&rim, 0..) |*p, i| p.* = ring(low, 0.25, clock * 0.15 + tau * f(i) / rim.len);
    for (rim, 0..) |p, i| tri(p, tip, rim[(i + 1) % rim.len], rgb(0xff7831));
}

fn fireMotes(center: V, clock: f32) void {
    for (0..2) |j| {
        const t = @mod(clock * 0.69 + 0.5 * f(j), 1);
        const x = center.x + 0.22 * t + 0.12 * @sin(t * 6);
        const z = center.z + 0.12 * @cos(t * 6 + f(j));
        const y = center.y + 0.31 + 1.22 * t;
        const size = (1 - t) * 0.043 + 0.016;
        rl.drawCube(v(x, y, z), size, size * 1.7, size, particleColor(rgb(0xffaa42), 1 - t));
    }
}

const Layer = struct {
    points: [4]V,
    color: Color,
    depth: f32,
    vapor: bool = false,

    fn init(points: [4]V, color: Color, forward: V) Layer {
        var depth: f32 = 0;
        for (points) |p| depth += rl.math.vector3DotProduct(p, forward);
        return .{ .points = points, .color = color, .depth = depth * 0.25 };
    }
    fn backFirst(_: void, a: Layer, b: Layer) bool {
        return a.depth > b.depth;
    }
};

const trail_segments = 8;

fn appendSwoosh(g: *const game.Game, forward: V, layers: *std.ArrayListUnmanaged(Layer), space: enum { world, preview }) void {
    if (g.action.strike() == null) return;
    const t = g.actionProgress();
    const start = if (g.action == .heavy) melee.heavy_start else melee.light_start;
    const end = if (g.action == .heavy) melee.heavy_end else melee.light_end;
    if (t > start and t < end) {
        var front = heroStroke(g, t);
        var body = heroBody(g, t, front);
        for (0..trail_segments) |i| {
            const age = f(i + 1) / trail_segments;
            const earlier = @max(start, t - age * game.trail_fraction);
            const back = heroStroke(g, earlier);
            var back_body = heroBody(g, earlier, back);
            if (space == .world) back_body.pos = g.attackRootAt(earlier);
            const tail = f(i) / trail_segments;
            const opacity = melee.window(t, start, start + 0.025, end - 0.038, end);
            var glint = rgb(0xf5e9ca);
            glint.a = @intFromFloat(145 * (1 - tail) * opacity);
            layers.appendAssumeCapacity(Layer.init(.{
                body.pt(front.localEdge(0.82 + 0.16 * tail)),  body.pt(front.localEdge(1)),
                back_body.pt(back.localEdge(1)), back_body.pt(back.localEdge(0.82 + 0.16 * age)),
            }, glint, forward));
            front = back;
            body = back_body;
        }
    }
}

pub fn previewSwoosh(g: *const game.Game, camera: rl.Camera3D) void {
    var buffer: [trail_segments]Layer = undefined;
    var layers = std.ArrayListUnmanaged(Layer).initBuffer(&buffer);
    const forward = @import("render_target.zig").cameraForward(camera);
    appendSwoosh(g, forward, &layers, .preview);
    std.sort.block(Layer, layers.items, {}, Layer.backFirst);
    paintLayers(layers.items);
}

fn paintLayers(layers: []const Layer) void {
    const vapor_rim = comptime rim: {
        var directions: [9]rl.Vector2 = undefined;
        for (&directions, 0..) |*d, k| {
            const a = tau * f(k) / (directions.len - 1);
            d.* = .{ .x = @cos(a), .y = @sin(a) };
        }
        break :rim directions;
    };
    for (layers) |layer| {
        const p = layer.points;
        if (layer.vapor) {
            const gl = rl.gl;
            const center = rl.math.vector3Scale(rl.math.vector3Add(p[0], p[2]), 0.5);
            const up = rl.math.vector3Subtract(p[0], center);
            const right = rl.math.vector3Subtract(p[1], center);
            const c = layer.color;
            gl.rlBegin(gl.rl_triangles);
            for (0..vapor_rim.len - 1) |j| {
                gl.rlColor4ub(c.r, c.g, c.b, c.a);
                gl.rlVertex3f(center.x, center.y, center.z);
                gl.rlColor4ub(c.r, c.g, c.b, 0);
                for (vapor_rim[j..][0..2]) |d| {
                    const at = rl.math.vector3Add(center, rl.math.vector3Add(rl.math.vector3Scale(right, d.x), rl.math.vector3Scale(up, d.y)));
                    gl.rlVertex3f(at.x, at.y, at.z);
                }
            }
            gl.rlEnd();
            continue;
        }
        quad(p[0], p[1], p[2], p[3], layer.color);
    }
}

pub const EffectLayers = struct {
    const puffs_per_fire = 3;
    const wisps = 28;
    buffer: [arena.max_drawn_braziers * puffs_per_fire + trail_segments + game.gas_slots * wisps]Layer = undefined,
    count: usize = 0,

    pub fn prepare(effects: *EffectLayers, g: *const game.Game, camera: rl.Camera3D, braziers: []const arena.Brazier) void {
        var layers = std.ArrayListUnmanaged(Layer).initBuffer(&effects.buffer);
        const forward = @import("render_target.zig").cameraForward(camera);
        const right = rl.math.vector3Normalize(rl.math.vector3CrossProduct(forward, camera.up));
        const up = rl.math.vector3CrossProduct(right, forward);
        for (g.gas) |cloud| {
            if (cloud.remaining == 0) continue;
            const age = cloud.age();
            const spread = cloud.radius();
            const fade = @min(1, f(cloud.remaining) * game.tick / 0.65);
            for (0..wisps) |i| {
                const a = f(i) * paper.golden_angle + 0.18 * age;
                const r = spread * 0.83 * @sqrt((f(i) + 0.5) / wisps);
                const cycle = 0.5 + 0.5 * @sin(2.1 * age + 1.4 * f(i));
                const p = v(cloud.pos.x + r * @cos(a), cloud.pos.y + 0.27 + 0.54 * cycle, cloud.pos.z + r * @sin(a));
                const size = spread * (0.27 + 0.14 * cycle);
                const dx = rl.math.vector3Scale(right, size);
                const dy = rl.math.vector3Scale(up, size * 0.76);
                var color = particleColor(rgb(if (i % 3 == 0) 0xedb8e8 else 0xc56cd4), f(cloud.remaining) / f(game.GasCloud.lifetime));
                color.a = @intFromFloat(f(color.a) / 255 * (164 + 52 * cycle) * fade);
                var puff = Layer.init(.{ rl.math.vector3Add(p, dy), rl.math.vector3Add(p, dx), rl.math.vector3Subtract(p, dy), rl.math.vector3Subtract(p, dx) }, color, forward);
                puff.vapor = true;
                layers.appendAssumeCapacity(puff);
            }
        }
        for (braziers, 0..) |bowl, i| {
            const center = bowl.pos;
            const clock = fireClock(g.time, i);
            for (0..puffs_per_fire) |j| {
                const t = @mod(clock * 0.35 + f(j) / puffs_per_fire, 1);
                const p = v(center.x + 0.53 * t + 0.12 * @sin(t * 9 + f(j)), center.y + 0.43 + 1.92 * t, center.z - 0.23 * t + 0.10 * @cos(t * 6 + f(j)));
                const radius = 0.11 + 0.26 * t;
                const width = rl.math.vector3Scale(right, radius);
                const rise = rl.math.vector3Scale(up, radius * 0.67);
                var color = particleColor(rgb(0x69675f), 1 - t);
                color.a = @intFromFloat(f(color.a) / 255 * 68 * melee.arch(t));
                layers.appendAssumeCapacity(Layer.init(.{
                    rl.math.vector3Add(p, rise),      rl.math.vector3Add(p, width),
                    rl.math.vector3Subtract(p, rise), rl.math.vector3Subtract(p, width),
                }, color, forward));
            }
        }
        appendSwoosh(g, forward, &layers, .world);
        std.sort.block(Layer, layers.items, {}, Layer.backFirst);
        effects.count = layers.items.len;
    }

    pub fn draw(effects: *const EffectLayers, g: *const game.Game, braziers: []const arena.Brazier, area: *arena.Arena) void {
        drawStains(g);
        drawParticles(g, area);
        for (braziers, 0..) |bowl, i| fireMotes(bowl.pos, fireClock(g.time, i));
        paintLayers(effects.buffer[0..effects.count]);
    }
};

fn drawStains(g: *const game.Game) void {
    for (g.fx.stains) |s| {
        if (s.life <= 0) continue;
        const p = s.pos;
        var color = tint(rgb(switch (s.fluid) { .goo => 0x4f8f7a, .ichor => 0x865784, .blood => 0x73332f, .mud => 0x4a3a2b }), 0.77 + 0.23 * s.shade);
        color.a = @intFromFloat(255 * s.opacity());
        for (0..6) |i| {
            const a = tau * f(i) / 6;
            const e = tau * f(i + 1) / 6;
            const l = v(@cos(a) * s.size * s.stretch, 0, @sin(a) * s.size);
            const r = v(@cos(e) * s.size * s.stretch, 0, @sin(e) * s.size);
            const c = @cos(s.angle);
            const k = @sin(s.angle);
            tri(p, v(p.x + r.x * k - r.z * c, p.y, p.z + r.x * c + r.z * k), v(p.x + l.x * k - l.z * c, p.y, p.z + l.x * c + l.z * k), color);
        }
    }
}

pub fn drawFlames(time: f32, braziers: []const arena.Brazier) void {
    for (braziers, 0..) |bowl, i| fire(bowl.pos, time, i);
}

fn drawParticles(g: *const game.Game, area: *arena.Arena) void {
    for (g.fx.particles) |p| {
        if (p.life <= 0) continue;
        const base = switch (p.kind) {
            .blood => rgb(0xab3533),
            .spark => rgb(0xffc563),
            .dust => rgb(0xb3a18c),
            .ember => rgb(0xff8f3b),
            .heal => rgb(0xb7e2a8),
            .goo => rgb(0x7fcdb1),
            .ichor => rgb(0xd397c4),
            .mud => rgb(0x6b5641),
            .spore => if (@mod(p.life * 9 + p.pos.x * 3, 2) < 1) rgb(0xd6a4c6) else rgb(0xc28cae),
            .bubble => rgb(0x9fe07a),
        };
        const age = p.life / p.max_life;
        const color = particleColor(base, p.visualLife(area));
        const s = p.size * (0.60 + 0.40 * age);
        switch (p.kind) {
            .ichor => rl.drawCylinderEx(p.pos, height(p.pos, p.pos.y + 2.3 * s), s, 0, 6, color),
            .spark, .blood, .goo, .mud => {
                const thick = p.kind == .goo or p.kind == .mud;
                const end = rl.math.vector3Subtract(p.pos, rl.math.vector3Scale(p.velocity, if (thick) 0.04 else 0.025));
                rl.drawCylinderEx(p.pos, end, s * (if (thick) @as(f32, 0.8) else 0.55), 0, if (thick) 5 else 3, color);
            },
            .bubble => rl.drawCube(p.pos, p.size * (1.4 - age), p.size * (1.4 - age), p.size * (1.4 - age), color),
            else => rl.drawCube(p.pos, s, s * 1.23, s, color),
        }
    }
}

test "particle highlights cool and fade through the tail of a brief burst" {
    const base = rgb(0xab3533);
    const start = particleColor(base, 1);
    const mid = particleColor(base, 0.5);
    const tail = particleColor(base, 0.02 / 0.14);
    try std.testing.expect(start.r > mid.r and mid.r > tail.r);
    try std.testing.expect(f(tail.b) / f(tail.r) > f(base.b) / f(base.r));
    try std.testing.expect(start.a == 255 and tail.a > 0 and tail.a < mid.a);
    try std.testing.expectEqual(@as(u8, 0), particleColor(base, 0).a);
}

test "the swing trail follows actual travel including a lunge stopped by the rim" {
    const area = try arena.testArena();
    defer area.destroy();
    for ([_]bool{ false, true }) |blocked| {
        const edge = area.halfX() - arena.actor_radius;
        var g = game.Game.with(.{ .pos = v(if (blocked) edge - 0.30 else 0, 0, 0), .face = v(1, 0, 0) }, area);
        g.clearFoes();
        var samples: [64]V = undefined;
        samples[0] = g.pos;
        var i: usize = 0;
        while (i == 0 or g.actionProgress() < 0.57) {
            g.update(.{ .heavy = i == 0, .aim = g.face }, area);
            i += 1;
            samples[i] = g.pos;
        }
        if (blocked) try std.testing.expectApproxEqAbs(edge, g.pos.x, 1e-4);
        const t = g.actionProgress() - game.trail_fraction;
        const tick_sample = @as(f32, @floatFromInt(i)) - game.trail_fraction * g.duration / game.tick;
        const index: usize = @intFromFloat(tick_sample);
        const expected = rl.math.vector3Lerp(samples[index], samples[index + 1], tick_sample - @floor(tick_sample));
        try std.testing.expect(game.distXZ(g.pos, expected) > 0.10);
        const blade = heroStroke(&g, t);
        var body = heroBody(&g, t, blade);
        var buffer: [trail_segments]Layer = undefined;
        var layers = std.ArrayListUnmanaged(Layer).initBuffer(&buffer);
        appendSwoosh(&g, g.face, &layers, .preview);
        try std.testing.expect(rl.math.vector3Distance(body.pt(blade.localEdge(1)), layers.items[trail_segments - 1].points[2]) < 1e-4);
        layers.clearRetainingCapacity();
        appendSwoosh(&g, g.face, &layers, .world);
        body.pos = expected;
        try std.testing.expect(rl.math.vector3Distance(body.pt(blade.localEdge(1)), layers.items[trail_segments - 1].points[2]) < 1e-4);
    }
}

test "the textured heavy blade agrees with gameplay contact geometry through impact" {
    const area = try arena.testArena();
    defer area.destroy();
    var g = game.Game.with(.{ .face = v(0.6, 0, 0.8), .action = .heavy, .duration = 1 }, area);
    for ([_]f32{ 0.47, 0.58, 0.72 }) |t| {
        g.timer = 1 - t;
        const actors = Actors.init(&g, area);
        const rig = actors.rig;
        const tip = rig.point(rig.bladePoint(1));
        const contact = melee.CuttingEdge.init(g.pos, g.face, t);
        try std.testing.expect(rl.math.vector3Distance(tip, contact.to) < 0.0001);
    }
}
