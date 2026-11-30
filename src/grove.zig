const std = @import("std");
const rl = @import("raylib");
const arena = @import("arena.zig");
const LampFace = @import("art.zig").LampFace;
const V = rl.Vector3;
const v = V.init;
const Color = rl.Color;
const Random = std.Random;
const tau: f32 = std.math.tau;
const vec = rl.math;

const gen = @import("generation.zig");
const wardrobe = @import("wardrobe.zig");
const Part = wardrobe.Part;
const gl = rl.gl;
const Vertex = extern struct { p: V, c: Color, uv: rl.Vector2 };
const Item = struct { center: V, radius: f32, first: u32, count: u32 };
pub const patch_size: f32 = 4;

const View = union(enum) {
    circle: struct { focus: V, reach: f32 },
    lamp: LampFace,

    fn sees(view: View, item: Item) bool {
        return switch (view) {
            .circle => |c| arena.distSquaredXZ(item.center, c.focus) < (c.reach + item.radius) * (c.reach + item.radius),
            .lamp => |face| face.sees(item.center, item.radius),
        };
    }
};

const Batch = struct {
    vertices: []Vertex,
    items: []Item,
    vao: u32 = 0,
    vbo: u32 = 0,

    fn upload(batch: *Batch) !void {
        if (batch.vertices.len == 0) return;
        batch.vao = gl.rlLoadVertexArray();
        if (batch.vao == 0 or !gl.rlEnableVertexArray(batch.vao)) return error.GroveVertexArrayFailed;
        defer gl.rlDisableVertexArray();
        batch.vbo = gl.rlLoadVertexBuffer(batch.vertices.ptr, @intCast(batch.vertices.len * @sizeOf(Vertex)), false);
        if (batch.vbo == 0) return error.GroveVertexBufferFailed;
        defer gl.rlDisableVertexBuffer();
        gl.rlSetVertexAttribute(gl.rl_default_shader_attrib_location_position, 3, gl.rl_float, false, @sizeOf(Vertex), @offsetOf(Vertex, "p"));
        gl.rlEnableVertexAttribute(gl.rl_default_shader_attrib_location_position);
        gl.rlSetVertexAttribute(gl.rl_default_shader_attrib_location_texcoord, 2, gl.rl_float, false, @sizeOf(Vertex), @offsetOf(Vertex, "uv"));
        gl.rlEnableVertexAttribute(gl.rl_default_shader_attrib_location_texcoord);
        gl.rlSetVertexAttribute(gl.rl_default_shader_attrib_location_color, 4, gl.rl_unsigned_byte, true, @sizeOf(Vertex), @offsetOf(Vertex, "c"));
        gl.rlEnableVertexAttribute(gl.rl_default_shader_attrib_location_color);
        std.heap.page_allocator.free(batch.vertices);
        batch.vertices = &.{};
    }

    fn deinit(batch: Batch) void {
        if (batch.vao != 0) gl.rlUnloadVertexArray(batch.vao);
        if (batch.vbo != 0) gl.rlUnloadVertexBuffer(batch.vbo);
        std.heap.page_allocator.free(batch.vertices);
        std.heap.page_allocator.free(batch.items);
    }

    fn draw(batch: Batch, view: View) void {
        if (batch.vao == 0) return;
        _ = gl.rlEnableVertexArray(batch.vao);
        var first: u32 = 0;
        var count: u32 = 0;
        for (batch.items) |item| {
            if (view.sees(item)) {
                if (count == 0) first = item.first;
                count += item.count;
            } else if (count != 0) {
                gl.rlDrawVertexArray(@intCast(first), @intCast(count));
                count = 0;
            }
        }
        if (count != 0) gl.rlDrawVertexArray(@intCast(first), @intCast(count));
        gl.rlDisableVertexArray();
    }
};

pub const Mesh = struct {
    trees: Batch,
    grass: Batch,
    recipes: gen.Recipes = .{},

    fn buildTrees(recipes: gen.Recipes) !Batch {
        const gpa = std.heap.page_allocator;
        var b = Builder{ .recipes = recipes };
        defer b.list.deinit(gpa);
        const items = try gpa.alloc(Item, arena.trees.len);
        errdefer gpa.free(items);
        for (arena.trees, items) |t, *item| {
            const first = b.list.items.len;
            try b.tree(t);
            item.* = b.close(first);
        }
        return .{ .vertices = try b.list.toOwnedSlice(gpa), .items = items };
    }

    fn buildGrass(style: gen.Grass) !Batch {
        const gpa = std.heap.page_allocator;
        var b = Builder{ .recipes = .{ .grass = style } };
        defer b.list.deinit(gpa);
        var patches = std.ArrayListUnmanaged(Item){};
        defer patches.deinit(gpa);
        const cells: i32 = @intFromFloat(@ceil(arena.apothem / patch_size));
        var cz = -cells;
        while (cz < cells) : (cz += 1) {
            var cx = -cells;
            while (cx < cells) : (cx += 1) {
                const first = b.list.items.len;
                try meadow(&b, cx, cz);
                if (b.list.items.len > first) try patches.append(gpa, b.close(first));
            }
        }
        const items = try patches.toOwnedSlice(gpa);
        errdefer gpa.free(items);
        return .{ .vertices = try b.list.toOwnedSlice(gpa), .items = items };
    }

    fn generate(recipes: gen.Recipes) !Mesh {
        const trees = try buildTrees(recipes);
        errdefer trees.deinit();
        return .{ .trees = trees, .grass = try buildGrass(recipes.grass), .recipes = recipes };
    }

    pub fn init(recipes: gen.Recipes) !Mesh {
        var mesh = try generate(recipes);
        errdefer mesh.deinit();
        try mesh.trees.upload();
        try mesh.grass.upload();
        return mesh;
    }

    pub fn apply(m: *Mesh, recipes: gen.Recipes) !bool {
        if (std.meta.eql(m.recipes, recipes)) return false;
        var trees = if (!recipes.matches(m.recipes, .tree) or !recipes.matches(m.recipes, .snag)) try buildTrees(recipes) else null;
        errdefer if (trees) |batch| batch.deinit();
        if (trees) |*batch| try batch.upload();
        if (!recipes.matches(m.recipes, .grass)) {
            var grass = try buildGrass(recipes.grass);
            errdefer grass.deinit();
            try grass.upload();
            m.grass.deinit();
            m.grass = grass;
        }
        if (trees) |batch| {
            m.trees.deinit();
            m.trees = batch;
        }
        m.recipes = recipes;
        return true;
    }

    pub fn deinit(m: *Mesh) void {
        m.trees.deinit();
        m.grass.deinit();
    }

    pub fn draw(m: *const Mesh, shader: rl.Shader, view: View, grass: bool) void {
        // Direct VAO draws share the scene depth and uniforms with the surrounding rlgl batch.
        gl.rlDrawRenderBatchActive();
        gl.rlEnableShader(shader.id);
        defer gl.rlDisableShader();
        const mvp = vec.matrixMultiply(gl.rlGetMatrixModelview(), gl.rlGetMatrixProjection());
        gl.rlSetUniformMatrix(shader.locs[@intFromEnum(rl.ShaderLocationIndex.matrix_mvp)], mvp);
        gl.rlActiveTextureSlot(0);
        gl.rlEnableTexture(gl.rlGetTextureIdDefault());
        defer gl.rlDisableTexture();
        m.trees.draw(view);
        if (grass) m.grass.draw(view);
    }
};

fn emit(vertices: []const Vertex) void {
    rl.gl.rlBegin(rl.gl.rl_triangles);
    for (vertices) |vertex| {
        rl.gl.rlTexCoord2f(vertex.uv.x, vertex.uv.y);
        rl.gl.rlColor4ub(vertex.c.r, vertex.c.g, vertex.c.b, vertex.c.a);
        rl.gl.rlVertex3f(vertex.p.x, vertex.p.y, vertex.p.z);
    }
    rl.gl.rlTexCoord2f(0, 0);
    rl.gl.rlEnd();
}

pub const Specimen = struct {
    kind: gen.Kind,
    vertices: []Vertex,

    recipes: gen.Recipes,
    shoot: ?Item,
    bounds: Item,

    pub fn init(kind: gen.Kind, recipes: gen.Recipes) !Specimen {
        var b = Builder{ .recipes = recipes };
        const gpa = std.heap.page_allocator;
        errdefer b.list.deinit(gpa);
        switch (kind) {
            .tree, .snag => {
                var t = if (kind == .snag) arena.snags[0] else arena.trees[0];
                t.x = 0;
                t.z = 0;
                try b.tree(t);
            },
            .grass => {
                var prng = Random.DefaultPrng.init(42);
                for ([_]V{ v(-0.32, 0, 0.08), v(0.12, 0, -0.19), v(0.31, 0, 0.12), v(-0.02, 0, 0.23) }, 0..) |p, i| {
                    b.sample = .{ @intCast(i * 85), @intCast((3 - i) * 85) };
                    try tuft(&b, &prng, p, rgb(Part.blades.pigment()));
                }
            },
        }
        const bounds = b.close(0);
        return .{ .kind = kind, .recipes = recipes, .bounds = bounds, .shoot = b.detail, .vertices = try b.list.toOwnedSlice(gpa) };
    }

    pub fn deinit(s: Specimen) void {
        std.heap.page_allocator.free(s.vertices);
    }

    pub fn draw(s: Specimen, detail: bool) void {
        if (detail) {
            const shoot = s.shoot.?;
            emit(s.vertices[shoot.first..][0..shoot.count]);
        } else emit(s.vertices);
    }
};

const Builder = struct {
    part: Part = .bark,
    recipes: gen.Recipes = .{},
    shoot_seed: u64 = 0,
    sample: [2]u8 = .{128,128},
    leaf_sample: [2]u8 = .{128,128},
    detail: ?Item = null,
    list: std.ArrayListUnmanaged(Vertex) = .{},

    fn tree(b: *Builder, t: arena.Tree) !void {
        const variation = if (t.snag) b.recipes.snag.seed_variation else b.recipes.tree.seed_variation;
        const seed = t.seed ^ (@as(u64, variation) *% 0x9e3779b97f4a7c15);
        var prng = Random.DefaultPrng.init(seed);
        b.shoot_seed = seed;
        b.detail = null;
        b.part = if (t.snag) .wood else .bark;
        if (t.snag) try snag(b, t, prng.random()) else try leafy(b, t, prng.random());
    }

    fn tri(b: *Builder, p: V, q: V, r: V, c: Color) !void {
        const sample = if (b.part == .leaves) b.leaf_sample else b.sample;
        const uv = rl.Vector2.init(b.part.texCoord() + wardrobe.unit(sample[0]), wardrobe.unit(sample[1]));
        try b.list.appendSlice(std.heap.page_allocator, &.{ .{ .p = p, .c = c, .uv = uv }, .{ .p = q, .c = c, .uv = uv }, .{ .p = r, .c = c, .uv = uv } });
    }

    fn quad(b: *Builder, p: V, q: V, r: V, s: V, c: Color) !void {
        try b.tri(p, q, r, c);
        try b.tri(p, r, s, c);
    }

    fn close(b: *const Builder, first: usize) Item {
        const items = b.list.items[first..];
        var lo = items[0].p;
        var hi = items[0].p;
        for (items) |vertex| {
            lo = vec.vector3Min(lo, vertex.p);
            hi = vec.vector3Max(hi, vertex.p);
        }
        return .{ .center = vec.vector3Lerp(lo, hi, 0.5), .radius = 0.5 * vec.vector3Distance(lo, hi), .first = @intCast(first), .count = @intCast(items.len) };
    }
};

fn rgb(hex: u24) Color {
    return .{ .r = @truncate(hex >> 16), .g = @truncate(hex >> 8), .b = @truncate(hex), .a = 255 };
}

fn mix(a: Color, b: Color, t: f32) Color {
    const lerp = struct {
        fn channel(x: u8, y: u8, k: f32) u8 {
            return @intFromFloat(std.math.clamp(std.math.lerp(@as(f32, @floatFromInt(x)), @as(f32, @floatFromInt(y)), k), 0, 255));
        }
    }.channel;
    return .{ .r = lerp(a.r, b.r, t), .g = lerp(a.g, b.g, t), .b = lerp(a.b, b.b, t), .a = 255 };
}

fn shade(c: Color, k: f32) Color {
    return mix(.{ .r = 0, .g = 0, .b = 0, .a = 255 }, c, k);
}

fn between(r: Random, lo: f32, hi: f32) f32 {
    return lo + r.float(f32) * (hi - lo);
}

fn heading(azimuth: f32, elevation: f32) V {
    return v(@cos(elevation) * @cos(azimuth), @sin(elevation), @cos(elevation) * @sin(azimuth));
}

fn elevationOf(d: V) f32 {
    return std.math.asin(std.math.clamp(d.y, -1, 1));
}

fn azimuthOf(d: V) f32 {
    return std.math.atan2(d.z, d.x);
}

const max_nodes = 8;
const Node = struct { p: V, r: f32 };
const Limb = struct {
    nodes: [max_nodes]Node = undefined,
    len: usize = 0,

    fn add(l: *Limb, p: V, r: f32) void {
        l.nodes[l.len] = .{ .p = p, .r = r };
        l.len += 1;
    }
    fn tip(l: *const Limb) V {
        return l.nodes[l.len - 1].p;
    }
    fn direction(l: *const Limb, i: usize) V {
        const a = l.nodes[if (i == 0) 0 else i - 1].p;
        const b = l.nodes[@min(i + 1, l.len - 1)].p;
        return vec.vector3Normalize(vec.vector3Subtract(b, a));
    }
};

// Rings are carried along the limb so consecutive bands never twist.
fn tube(b: *Builder, limb: *const Limb, sides: usize, color: Color, pointed: bool) !void {
    var previous: [8]V = undefined;
    var axis = limb.direction(0);
    var u = vec.vector3Normalize(vec.vector3CrossProduct(axis, if (@abs(axis.y) < 0.9) v(0, 1, 0) else v(1, 0, 0)));
    const last = if (pointed) limb.len - 1 else limb.len;
    for (0..last) |i| {
        axis = limb.direction(i);
        u = vec.vector3Subtract(u, vec.vector3Scale(axis, vec.vector3DotProduct(u, axis)));
        if (vec.vector3Length(u) < 1e-4) u = vec.vector3CrossProduct(axis, v(1, 0, 0));
        u = vec.vector3Normalize(u);
        const w = vec.vector3CrossProduct(axis, u);
        var ring: [8]V = undefined;
        const node = limb.nodes[i];
        for (ring[0..sides], 0..) |*p, k| {
            const a = tau * @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(sides));
            p.* = vec.vector3Add(node.p, vec.vector3Add(vec.vector3Scale(u, @cos(a) * node.r), vec.vector3Scale(w, @sin(a) * node.r)));
        }
        const tone = shade(color, 0.92 + 0.08 * @as(f32, @floatFromInt(i % 2)));
        if (i > 0) for (0..sides) |k| {
            const n = (k + 1) % sides;
            try b.quad(previous[k], previous[n], ring[n], ring[k], tone);
        };
        previous = ring;
    }
    for (0..sides) |k| try b.tri(previous[k], previous[(k + 1) % sides], limb.tip(), color);
}

fn grow(r: Random, from: V, start: V, length: f32, segments: usize, r0: f32, r1: f32, bend: f32, kink: f32, rise: f32) Limb {
    var limb = Limb{};
    limb.add(from, r0);
    var azimuth = azimuthOf(start);
    var elevation = elevationOf(start);
    var p = from;
    const step = length / @as(f32, @floatFromInt(segments));
    for (1..segments + 1) |i| {
        const zig = if (i % 2 == 0) @as(f32, 1) else -1;
        azimuth += between(r, -bend, bend) + zig * kink;
        elevation = std.math.clamp(elevation + rise + between(r, -bend, bend) * 0.6, -0.6, 1.45);
        p = vec.vector3Add(p, vec.vector3Scale(heading(azimuth, elevation), step * between(r, 0.8, 1.2)));
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(segments));
        limb.add(p, std.math.lerp(r0, r1, t));
    }
    return limb;
}

fn sampleByte(value: f32) u8 {
    return @intFromFloat(@round(255 * value));
}

fn lump(comptime build_mesh: bool, b: *Builder, r: Random, center: V, radius: f32, height: f32, color: Color) !void {
    const sides = 6;
    const phase = r.float(f32) * tau;
    var rings: [3][sides]V = undefined;
    const levels = [3][2]f32{ .{ 0.82, 0 }, .{ 1.0, 0.32 }, .{ 0.62, 0.74 } };
    for (&rings, levels) |*ring, level| {
        for (ring, 0..) |*p, k| {
            const wobble = radius * level[0] * between(r, 0.84, 1.14);
            const jitter = between(r, -0.04, 0.04);
            if (build_mesh) {
                const a = phase + tau * @as(f32, @floatFromInt(k)) / sides;
                p.* = v(center.x + @cos(a) * wobble, center.y + height * level[1] + jitter * height, center.z + @sin(a) * wobble);
            }
        }
    }
    const top = v(center.x + between(r, -0.15, 0.15) * radius, center.y + height, center.z + between(r, -0.15, 0.15) * radius);
    if (!build_mesh) return;
    const bottom = v(center.x, center.y - 0.02, center.z);
    for (0..sides) |k| {
        const n = (k + 1) % sides;
        try b.tri(bottom, rings[0][n], rings[0][k], shade(color, 0.8));
        try b.quad(rings[0][k], rings[0][n], rings[1][n], rings[1][k], shade(color, 0.94));
        try b.quad(rings[1][k], rings[1][n], rings[2][n], rings[2][k], color);
        try b.tri(rings[2][k], rings[2][n], top, mix(color, rgb(0xffffff), 0.06));
    }
}

fn pad(comptime build_mesh: bool, b: *Builder, r: Random, at: V, size: f32, leaves: Color) !void {
    b.part = .leaves;
    defer b.part = .bark;
    const count = 2 + r.uintLessThan(u32, 2);
    for (0..count) |i| {
        const angle = r.float(f32) * tau;
        const offset = if (i == 0) 0 else size * between(r, 0.3, 0.55);
        const radius = size * between(r, 0.55, 0.82);
        const height = radius * between(r, 0.38, 0.52);
        const jitter = between(r, -0.08, 0.1);
        const tint = between(r, 0.9, 1.07);
        const center = if (build_mesh) v(at.x + @cos(angle) * offset, at.y - 0.18 * height + (if (i == 0) 0 else jitter), at.z + @sin(angle) * offset) else at;
        try lump(build_mesh, b, r, center, radius, height, if (build_mesh) shade(leaves, tint) else leaves);
    }
}

// Width along the midrib, from the petiole to the tip.
const Profile = struct { along: f32, width: f32 };
fn leaf(b: *Builder, at: V, angle: f32, length: f32, lift: f32, color: Color, r: Random) !void {
    const shape = b.recipes.tree.leaf_shape;
    if (shape == .pads) {
        const center = vec.vector3Add(at, vec.vector3Scale(heading(angle, lift), length * 0.43));
        return lump(true, b, r, center, length * 0.47, length * 0.20, color);
    }
    const outline: []const Profile = switch (shape) {
        .oval => &.{ .{ .along = 0.18, .width = 0.21 }, .{ .along = 0.47, .width = 0.33 }, .{ .along = 0.77, .width = 0.23 } },
        .lance => &.{ .{ .along = 0.22, .width = 0.13 }, .{ .along = 0.55, .width = 0.11 }, .{ .along = 0.82, .width = 0.05 } },
        .lobed => &.{ .{ .along = 0.17, .width = 0.23 }, .{ .along = 0.28, .width = 0.10 }, .{ .along = 0.39, .width = 0.34 }, .{ .along = 0.49, .width = 0.15 }, .{ .along = 0.61, .width = 0.30 }, .{ .along = 0.71, .width = 0.12 }, .{ .along = 0.81, .width = 0.19 } },
        .fan => &.{ .{ .along = 0.23, .width = 0.055 }, .{ .along = 0.60, .width = 0.34 }, .{ .along = 0.86, .width = 0.48 }, .{ .along = 0.97, .width = 0.31 } },
        .pads => unreachable,
    };
    const axis = vec.vector3Scale(heading(angle, lift), length);
    const side = v(-@sin(angle) * length, 0, @cos(angle) * length);
    var left = at;
    var right = at;
    var ridge = at;
    const light = mix(color, rgb(0xffffff), 0.08);
    for (outline, 0..) |point, i| {
        var mid = vec.vector3Add(at, vec.vector3Scale(axis, point.along));
        mid.y += length * 0.14 * @sin(std.math.pi * point.along);
        const wing = vec.vector3Scale(side, point.width);
        const l = vec.vector3Subtract(mid, wing);
        const h = vec.vector3Add(mid, wing);
        mid.y += 0.19 * point.width * length;
        if (i == 0) {
            try b.tri(at, l, mid, color);
            try b.tri(at, mid, h, light);
        } else {
            try b.quad(left, l, mid, ridge, color);
            try b.quad(ridge, mid, h, right, light);
        }
        left = l;
        right = h;
        ridge = mid;
    }
    const tip = vec.vector3Add(at, axis);
    try b.tri(left, tip, ridge, color);
    try b.tri(ridge, tip, right, light);
}

fn foliage(b: *Builder, r: Random, at: V, direction: V, base_size: f32, leaves: Color) !void {
    const style = b.recipes.tree;
    const size = base_size * switch (style.leaf_size) {
        .small => @as(f32, 0.65),
        .medium => 1,
        .large => 1.45,
    };
    if (style.leaf_shape == .pads and style.arrangement == .tip_cluster and style.fullness == .natural)
        return pad(true, b, r, at, size, leaves);
    // Advance the original pad's random stream so leaf edits cannot move later limbs.
    try pad(false, b, r, at, size, leaves);
    b.shoot_seed +%= 0x9e3779b97f4a7c15;
    var prng = Random.DefaultPrng.init(b.shoot_seed);
    const rng = prng.random();
    const angle = if (@abs(direction.y) > 0.9) rng.float(f32) * tau else azimuthOf(direction);
    const axis = vec.vector3Scale(heading(angle, 0.24), base_size * 1.2);
    const clustered = style.arrangement == .tip_cluster;
    const nodes: usize = switch (style.fullness) {
        .sparse => 2,
        .natural => 4,
        .dense => 6,
    };
    const per_node: usize = switch (style.arrangement) {
        .opposite => 2,
        .whorled => 3,
        else => 1,
    };
    if (!clustered) {
        var stem = Limb{};
        stem.add(at, base_size * 0.04);
        stem.add(vec.vector3Add(at, axis), base_size * 0.012);
        try tube(b, &stem, 3, rgb(Part.bark.pigment()), false);
    }
    b.part = .leaves;
    defer b.part = .bark;
    for (0..nodes) |i| {
        const u = @as(f32, @floatFromInt(i + 1)) / @as(f32, @floatFromInt(nodes));
        const base = if (clustered) at else vec.vector3Add(at, vec.vector3Scale(axis, u));
        for (0..per_node) |j| {
            const yaw = angle + switch (style.arrangement) {
                .tip_cluster => tau * u,
                .alternate => if (i % 2 == 0) @as(f32, 1) else -1,
                .opposite => if (j == 0) @as(f32, 1.15) else -1.15,
                .whorled => tau * @as(f32, @floatFromInt(j)) / 3 + @as(f32, @floatFromInt(i)) * 0.57,
            } + between(rng, -0.12, 0.12);
            const lift = between(rng, 0.02, 0.44) - (if (style.crown == .weeping) @as(f32, 0.65) else 0);
            const length = size * between(rng, 0.9, 1.25) * (if (clustered) @as(f32, 1.45) else 1.05 - 0.32 * u);
            try leaf(b, base, yaw, length, lift, shade(leaves, between(rng, 0.86, 1.08)), rng);
        }
    }
}

fn shapeLimb(limb: *Limb, spread: f32, rise: f32) void {
    const root = limb.nodes[0].p;
    for (limb.nodes[1..limb.len], 1..) |*node, i| {
        const dx = node.p.x - root.x;
        const dz = node.p.z - root.z;
        node.p.x = root.x + dx * spread;
        node.p.z = root.z + dz * spread;
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(limb.len - 1));
        node.p.y += rise * t * @sqrt(dx * dx + dz * dz);
    }
}

fn crownLimb(limb: *Limb, style: gen.Tree) void {
    switch (style.crown) {
        .natural => {},
        .spreading => shapeLimb(limb, 1.42, -0.23),
        .upright => shapeLimb(limb, 0.56, 0.92),
        .weeping => shapeLimb(limb, 1.08, -1.12),
    }
}

fn leafy(b: *Builder, t: arena.Tree, r: Random) !void {
    const s = t.scale;
    b.sample = .{ sampleByte(r.float(f32)), @truncate(b.shoot_seed >> 8) };
    b.leaf_sample = .{ sampleByte(r.float(f32)), r.int(u8) };
    const bark = rgb(Part.bark.pigment());
    const leaves = rgb(Part.leaves.pigment());
    const lean = r.float(f32) * tau;
    const base = v(t.x, arena.floor_y - 0.06, t.z);
    var trunk = Limb{};
    trunk.add(base, t.radius * 1.3);
    const segments = 6;
    const length = between(r, 3.0, 3.8) * s;
    var azimuth = lean;
    var tilt = between(r, 0.1, 0.3);
    var p = vec.vector3Add(base, v(0, 0.22 * s, 0));
    trunk.add(p, t.radius);
    for (2..segments + 1) |i| {
        azimuth += between(r, -0.5, 0.5);
        tilt = std.math.clamp(tilt + between(r, -0.18, 0.12) - 0.05, -0.15, 0.4);
        p = vec.vector3Add(p, vec.vector3Scale(heading(azimuth, std.math.pi / 2.0 - tilt), length / segments));
        const k = @as(f32, @floatFromInt(i)) / segments;
        trunk.add(p, t.radius * std.math.lerp(1.0, 0.32, k));
    }
    const style = b.recipes.tree;
    for (trunk.nodes[0..trunk.len]) |*node| {
        const y = node.p.y - base.y;
        switch (style.trunk) {
            .bent => {},
            .straight => {
                node.p.x = base.x;
                node.p.z = base.z;
            },
            .windswept => {
                node.p.x += @cos(lean) * y * y * 0.12;
                node.p.z += @sin(lean) * y * y * 0.12;
            },
        }
    }
    try tube(b, &trunk, 6, bark, false);
    try foliage(b, r, trunk.tip(), trunk.direction(trunk.len - 1), between(r, 0.72, 0.88) * s, leaves);
    var spin = r.float(f32) * tau;
    for (2..segments) |i| {
        const forks: usize = switch (style.branching) {
            .spiral => if (i == segments - 1) 1 else 1 + r.uintLessThan(usize, 2),
            .opposite_pairs => 2,
            .whorled => 3,
        };
        for (0..forks) |j| {
            if (style.branching == .spiral) spin += 2.39996 + between(r, -0.3, 0.3) else spin = lean + @as(f32, @floatFromInt(i)) * 1.45 + tau * @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(forks));
            const node = trunk.nodes[i];
            const reach = between(r, 1.3, 2.0) * s * (1.25 - 0.1 * @as(f32, @floatFromInt(i)));
            var branch = grow(r, node.p, heading(spin, between(r, 0.15, 0.45)), reach, 3, node.r * 0.55, 0.035 * s, 0.25, 0, 0.16);
            crownLimb(&branch, style);
            try tube(b, &branch, 4, bark, false);
            const first = b.list.items.len;
            try foliage(b, r, branch.tip(), branch.direction(branch.len - 1), between(r, 0.55, 0.75) * s, leaves);
            if (b.detail == null) b.detail = b.close(first);
            if (r.float(f32) < 0.45) {
                const mid = branch.nodes[1];
                var twig = grow(r, mid.p, heading(spin + between(r, 0.6, 1.1) * (if (r.boolean()) @as(f32, 1) else -1), 0.45), reach * 0.55, 2, mid.r * 0.6, 0.025 * s, 0.25, 0, 0.2);
                crownLimb(&twig, style);
                try tube(b, &twig, 3, bark, false);
                try foliage(b, r, twig.tip(), twig.direction(twig.len - 1), between(r, 0.4, 0.55) * s, leaves);
            }
        }
    }
}

fn snag(b: *Builder, t: arena.Tree, r: Random) !void {
    const s = t.scale;
    b.sample = .{ sampleByte(r.float(f32)), @truncate(b.shoot_seed >> 8) };
    const wood = rgb(Part.wood.pigment());
    const base = v(t.x, arena.floor_y - 0.06, t.z);
    var trunk = Limb{};
    trunk.add(base, t.radius * 1.45);
    const segments = 5;
    const length = between(r, 3.2, 4.2) * s;
    var azimuth = r.float(f32) * tau;
    var tilt = between(r, 0.12, 0.3);
    var p = vec.vector3Add(base, v(0, 0.3 * s, 0));
    trunk.add(p, t.radius);
    for (2..segments + 1) |i| {
        azimuth += between(r, -0.9, 0.9);
        tilt = std.math.clamp(tilt + between(r, -0.25, 0.2), 0, 0.42);
        p = vec.vector3Add(p, vec.vector3Scale(heading(azimuth, std.math.pi / 2.0 - tilt), length / segments));
        const k = @as(f32, @floatFromInt(i)) / segments;
        trunk.add(p, t.radius * std.math.lerp(0.95, 0.4, k));
    }
    const style = b.recipes.snag;
    for (trunk.nodes[0..trunk.len]) |*node| switch (style.trunk) {
        .twisted => {},
        .straight => {
            node.p.x = base.x;
            node.p.z = base.z;
        },
        .leaning => {
            node.p.x += @cos(azimuth) * (node.p.y - base.y) * 0.38;
            node.p.z += @sin(azimuth) * (node.p.y - base.y) * 0.38;
        },
    };
    try tube(b, &trunk, 6, wood, false);
    const roots = 3 + r.uintLessThan(usize, 3);
    var spin = r.float(f32) * tau;
    for (0..roots) |_| {
        spin += tau / @as(f32, @floatFromInt(roots)) + between(r, -0.4, 0.4);
        const from = v(t.x + @cos(spin) * t.radius * 0.6, arena.floor_y + 0.3 * s, t.z + @sin(spin) * t.radius * 0.6);
        var root = Limb{};
        root.add(from, t.radius * 0.45);
        const reach = between(r, 0.5, 0.95) * s;
        var bend = spin;
        for (1..4) |k| {
            bend += between(r, -0.6, 0.6);
            const along = reach * @as(f32, @floatFromInt(k)) / 3;
            const lift = if (k == 3) 0.015 else between(r, 0.03, 0.12) * s * @as(f32, @floatFromInt(3 - k));
            root.add(v(from.x + @cos(bend) * along, arena.floor_y + lift, from.z + @sin(bend) * along), t.radius * std.math.lerp(0.45, 0.04, @as(f32, @floatFromInt(k)) / 3));
        }
        for (root.nodes[0..root.len]) |*node| switch (style.roots) {
            .natural => {},
            .buttressed => {
                node.r *= 1.8;
                node.p.y += node.r * 1.3;
            },
            .shallow => {
                node.r *= 0.72;
                node.p.y = std.math.lerp(arena.floor_y, node.p.y, 0.55);
            },
        };
        try tube(b, &root, 4, shade(wood, 0.9), true);
    }
    const crown = trunk.nodes[segments];
    const prongs: usize = switch (style.crown) {
        .split => 2 + r.uintLessThan(usize, 2),
        .splintered => 6,
        .single_spike => 1,
    };
    for (0..prongs) |_| {
        spin += tau / @as(f32, @floatFromInt(prongs)) + between(r, -0.5, 0.5);
        const prong = grow(r, crown.p, heading(spin, between(r, 0.95, 1.3)), between(r, 0.6, 1.1) * s, 4, crown.r * 0.8, 0.012, 0.3, 0.35, 0.02);
        try tube(b, &prong, 4, wood, true);
    }
    for (1..segments) |i| {
        const forks = 1 + r.uintLessThan(usize, 2);
        for (0..forks) |_| {
            spin += 2.39996 + between(r, -0.4, 0.4);
            const node = trunk.nodes[i];
            const reach = between(r, 0.9, 1.6) * s * (1.2 - 0.1 * @as(f32, @floatFromInt(i)));
            var branch = grow(r, node.p, heading(spin, between(r, 0.05, 0.45)), reach, 5, node.r * 0.5, 0.012, 0.25, 0.45, 0.17);
            switch (style.limbs) {
                .jagged => {},
                .reaching => shapeLimb(&branch, 1.15, 0.85),
                .drooping => shapeLimb(&branch, 1.15, -0.9),
            }
            try tube(b, &branch, 4, wood, true);
            if (r.float(f32) < 0.6) {
                const mid = branch.nodes[2];
                const twig = grow(r, mid.p, heading(spin + between(r, 0.5, 1.0) * (if (r.boolean()) @as(f32, 1) else -1), 0.7), reach * 0.45, 3, mid.r * 0.7, 0.01, 0.3, 0.4, 0.15);
                try tube(b, &twig, 3, wood, true);
            }
        }
    }
}

fn hash(x: i32, z: i32, salt: u32) f32 {
    var h: u32 = @bitCast(x *% 374761393 +% z *% 668265263);
    h = (h ^ salt ^ (h >> 13)) *% 1274126177;
    h ^= h >> 16;
    return @as(f32, @floatFromInt(h & 0xffffff)) / 0xffffff;
}

fn noise(x: f32, z: f32, salt: u32) f32 {
    const ix: i32 = @intFromFloat(@floor(x));
    const iz: i32 = @intFromFloat(@floor(z));
    const fx = x - @floor(x);
    const fz = z - @floor(z);
    const sx = fx * fx * (3 - 2 * fx);
    const sz = fz * fz * (3 - 2 * fz);
    const a = std.math.lerp(hash(ix, iz, salt), hash(ix + 1, iz, salt), sx);
    const c = std.math.lerp(hash(ix, iz + 1, salt), hash(ix + 1, iz + 1, salt), sx);
    return std.math.lerp(a, c, sz);
}

fn tuftClear(p: V) bool {
    if (arena.floorClearance(p) < 0.3) return false;
    for (arena.blocks) |box| if (@abs(p.x - box.x) < box.w + 0.12 and @abs(p.z - box.z) < box.d + 0.12) return false;
    for (arena.braziers) |bowl| if (arena.distXZ(p, bowl) < arena.brazier_radius + 0.15) return false;
    for (arena.trees) |t| if (arena.distXZ(p, v(t.x, 0, t.z)) < t.radius * (if (t.snag) @as(f32, 1.6) else 1.4) + 0.08) return false;
    return true;
}

fn meadow(b: *Builder, cx: i32, cz: i32) !void {
    const sub = 4;
    var prng = Random.DefaultPrng.init(@as(u64, @as(u32, @bitCast(cx))) << 32 | @as(u32, @bitCast(cz)));
    const r = prng.random();
    for (0..sub) |j| for (0..sub) |i| {
        const x = (@as(f32, @floatFromInt(cx)) + (@as(f32, @floatFromInt(i)) + r.float(f32)) / sub) * patch_size;
        const z = (@as(f32, @floatFromInt(cz)) + (@as(f32, @floatFromInt(j)) + r.float(f32)) / sub) * patch_size;
        const density = noise(x / 5.5, z / 5.5, 0x9e37);
        const chance = 0.1 + 0.85 * std.math.clamp((density - 0.35) / 0.4, 0, 1);
        if (r.float(f32) >= chance) continue;
        const at = v(x, arena.floor_y, z);
        if (!tuftClear(at)) continue;
        const dry = std.math.clamp((noise(x / 9, z / 9, 0x51ed) - 0.55) / 0.3, 0, 1);
        b.sample = .{ sampleByte(r.float(f32)), sampleByte(dry) };
        try tuft(b, &prng, at, rgb(Part.blades.pigment()));
    };
}

fn tuft(b: *Builder, layout_rng: *Random.DefaultPrng, at: V, color: Color) !void {
    const style = b.recipes.grass;
    if (std.meta.eql(style, gen.Grass{})) return grassBlades(true, b, layout_rng.random(), at, color, style);
    var variant = layout_rng.*;
    // Keep meadow placement on its original random stream even when blade counts change.
    try grassBlades(false, b, layout_rng.random(), at, color, .{});
    if (style.seed_variation != 0) variant = Random.DefaultPrng.init(variant.random().int(u64) ^ style.seed_variation);
    try grassBlades(true, b, variant.random(), at, color, style);
}

fn grassBlades(comptime build_mesh: bool, b: *Builder, r: Random, at: V, color: Color, style: gen.Grass) !void {
    b.part = .blades;
    const big = switch (style.tuft) {
        .mixed => r.float(f32) < 0.32,
        .sprigs => false,
        .clumps => true,
    };
    const blades: usize = if (big) 5 + r.uintLessThan(usize, 4) else 2 + r.uintLessThan(usize, 3);
    const tall = if (big) between(r, 0.4, 0.72) else between(r, 0.16, 0.34);
    const fan = r.float(f32) * tau;
    const spread: f32 = switch (style.arrangement) {
        .fan => if (big) tau * 0.9 else between(r, 1.2, 1.9),
        .radial => tau * 0.9,
        .swept => 0.6,
    };
    const width = tall * between(r, 0.1, 0.14) * switch (style.blade) {
        .tapered => @as(f32, 1),
        .broad => 1.8,
        .needle => 0.38,
    };
    for (0..blades) |k| {
        const u = if (blades == 1) 0.5 else @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(blades - 1));
        const offcenter = @abs(u - 0.5) * 2;
        const azimuth = fan + spread * (u - 0.5) + between(r, -0.2, 0.2);
        var lean = (if (big) std.math.lerp(0.12, 0.85, offcenter) else std.math.lerp(0.2, 0.75, offcenter)) + between(r, -0.08, 0.08);
        switch (style.bend) {
            .natural => {},
            .upright => lean *= 0.32,
            .arching => lean += 0.55,
        }
        const length = tall * std.math.lerp(1.0, 0.6, offcenter) * between(r, 0.85, 1.1);
        const root_offset = between(r, 0.01, 0.05);
        const tint = between(r, 0.92, 1.05);
        if (!build_mesh) continue;
        const out = v(@cos(azimuth), 0, @sin(azimuth));
        const side = v(-out.z * width, 0, out.x * width);
        const dir = v(out.x * @sin(lean), @cos(lean), out.z * @sin(lean));
        const root = vec.vector3Add(at, vec.vector3Scale(out, root_offset));
        const mid = vec.vector3Add(vec.vector3Add(root, vec.vector3Scale(dir, length * 0.5)), vec.vector3Scale(out, 0.06 * length));
        const tip = vec.vector3Add(vec.vector3Add(root, vec.vector3Scale(dir, length)), v(out.x * 0.22 * length, -0.06 * length, out.z * 0.22 * length));
        const narrow = vec.vector3Scale(side, 0.6);
        const blade = shade(color, tint);
        try b.quad(vec.vector3Subtract(root, side), vec.vector3Add(root, side), vec.vector3Add(mid, narrow), vec.vector3Subtract(mid, narrow), shade(blade, 0.86));
        try b.tri(vec.vector3Subtract(mid, narrow), vec.vector3Add(mid, narrow), tip, blade);
    }
}

test "every tree and snag has geometry around its trunk and every tuft stays on open floor" {
    const recipes = gen.Recipes{ .tree = .{ .leaf_shape = .oval } };
    var mesh = try Mesh.generate(recipes);
    defer mesh.deinit();
    try std.testing.expect(!try mesh.apply(recipes));
    const preview = try Specimen.init(.tree, recipes);
    defer preview.deinit();
    try std.testing.expectEqual(preview.vertices.len, mesh.trees.items[0].count);
    for (arena.trees, mesh.trees.items) |t, item| {
        try std.testing.expect(item.count > 0 and item.count % 3 == 0);
        try std.testing.expect(arena.distXZ(item.center, v(t.x, 0, t.z)) < item.radius);
        var top: f32 = 0;
        for (mesh.trees.vertices[item.first..][0..item.count]) |vertex| top = @max(top, vertex.p.y);
        try std.testing.expect(top > (if (t.snag) @as(f32, 2.6) else 2.5) * t.scale);
    }
    try std.testing.expect(mesh.grass.items.len > 60);
    for (mesh.grass.items) |item| {
        try std.testing.expect(item.count % 3 == 0);
        for (mesh.grass.vertices[item.first..][0..item.count]) |vertex| {
            try std.testing.expect(vertex.p.y < 0.7);
            if (vertex.p.y <= arena.floor_y) try std.testing.expect(arena.floorClearance(vertex.p) > 0.1);
        }
    }
}

test "plant specimens tag whole triangles and include every editable part" {
    for (std.enums.values(wardrobe.Model)) |model| {
        const kind = model.generator() orelse continue;
        const plant = try Specimen.init(kind, .{});
        defer plant.deinit();
        var found = std.EnumSet(Part).initEmpty();
        var triangles = std.mem.window(Vertex, plant.vertices, 3, 3);
        while (triangles.next()) |tri| {
            try std.testing.expectEqual(@as(usize, 3), tri.len);
            try std.testing.expectEqual(tri[0].uv, tri[1].uv);
            try std.testing.expectEqual(tri[1].uv, tri[2].uv);
            for (model.parts()) |p| {
                if (tri[0].uv.x >= p.texCoord() and tri[0].uv.x <= p.texCoord() + 1) {
                    found.insert(p);
                    break;
                }
            } else return error.UnexpectedPlantMaterial;
        }
        try std.testing.expectEqual(model.parts().len, found.count());
    }
}

test "generator rules change model geometry reproducibly" {
    for (std.enums.values(gen.Kind)) |kind| {
        const base = try Specimen.init(kind, .{});
        defer base.deinit();
        for (gen.rows(kind), 0..) |_, i| {
            var recipes = gen.Recipes{};
            recipes.step(kind, i, true);
            const edited = try Specimen.init(kind, recipes);
            defer edited.deinit();
            const repeat = try Specimen.init(kind, recipes);
            defer repeat.deinit();
            const changed = base.vertices.len != edited.vertices.len or changed: {
                for (base.vertices, edited.vertices) |a, b| if (!std.meta.eql(a, b)) break :changed true;
                break :changed false;
            };
            try std.testing.expect(changed);
            try std.testing.expectEqualSlices(Vertex, edited.vertices, repeat.vertices);
        }
    }
}
