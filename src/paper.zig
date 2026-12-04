const std = @import("std");
const rl = @import("raylib");
const wardrobe = @import("wardrobe.zig");
const gl = rl.gl;
const V = rl.Vector3;
const file = @This();

pub fn uv(band: u8, point: V) rl.Vector2 {
    return .{ .x = wardrobe.bandOffset(band) + point.x * 1.15 + point.z * 0.63, .y = point.y * 1.15 - point.z * 0.89 };
}

pub const flash_color: u24 = 0xffc39e;
pub const tell_glow: u24 = 0xffa153;

pub fn tint(color: rl.Color, factor: f32) rl.Color {
    return .{ .r = @intFromFloat(@min(255, @as(f32, @floatFromInt(color.r)) * factor)), .g = @intFromFloat(@min(255, @as(f32, @floatFromInt(color.g)) * factor)), .b = @intFromFloat(@min(255, @as(f32, @floatFromInt(color.b)) * factor)), .a = color.a };
}

pub fn along(from: V, dir: V, d: f32) V {
    return rl.math.vector3Add(from, rl.math.vector3Scale(dir, d));
}

pub fn ring(comptime n: usize, center: V, rx: f32, rz: f32) [n]V {
    return section(n, center, V.init(1, 0, 0), V.init(0, 0, 1), rx, rz);
}

// The first point sits `start` radians round instead of half a step.
pub fn ringFrom(comptime n: usize, center: V, rx: f32, rz: f32, start: f32) [n]V {
    var contour: [n]V = undefined;
    for (&contour, 0..) |*point, i| {
        point.* = ellipsePoint(center, V.init(1, 0, 0), V.init(0, 0, 1), rx, rz, std.math.tau * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)) + start);
    }
    return contour;
}

pub fn section(comptime n: usize, center: V, x: V, y: V, width: f32, depth: f32) [n]V {
    var contour: [n]V = undefined;
    inline for (0..n) |i| {
        const a = (@as(f32, @floatFromInt(i)) + 0.5) * std.math.tau / @as(f32, @floatFromInt(n));
        contour[i] = ellipsePoint(center, x, y, width, depth, a);
    }
    return contour;
}

// What a lid closing from the top covers of a `section`: nothing at `shut` 0, all of it at 1. Fan it from `center`.
pub fn lid(comptime n: usize, center: V, x: V, y: V, width: f32, depth: f32, shut: f32) struct { center: V, edge: [n]V } {
    const line = depth * (1 - 2 * shut);
    var edge: [n]V = undefined;
    inline for (0..n) |i| {
        const a = (@as(f32, @floatFromInt(i)) + 0.5) * std.math.tau / @as(f32, @floatFromInt(n));
        edge[i] = along(along(center, x, width * @cos(a)), y, @max(depth * @sin(a), line));
    }
    return .{ .center = along(center, y, (line + depth) / 2), .edge = edge };
}

inline fn ellipsePoint(center: V, x: V, y: V, width: f32, depth: f32, a: f32) V {
    return along(along(center, x, width * @cos(a)), y, depth * @sin(a));
}

pub const Basis = struct { x: V, y: V };

pub const Frame = struct {
    origin: V = V.init(0, 0, 0),
    x: V,
    y: V,
    z: V,

    pub fn at(f: Frame, origin: V) Frame {
        var out = f;
        out.origin = origin;
        return out;
    }

    pub fn point(f: Frame, a: V) V {
        return along(along(along(f.origin, f.x, a.x), f.y, a.y), f.z, a.z);
    }
};

pub fn basis(axis: V, ref: V, limit: ?f32) Basis {
    const up = if (limit) |most| (if (@abs(rl.math.vector3DotProduct(axis, ref)) < most) ref else V.init(ref.y, ref.z, ref.x)) else ref;
    const x = rl.math.vector3Normalize(rl.math.vector3CrossProduct(up, axis));
    return .{ .x = x, .y = rl.math.vector3CrossProduct(axis, x) };
}

// The middle joint of a two-bone limb from `root` toward `aim`, `span` apart, bowed toward `out`.
pub fn bendPoint(root: V, aim: V, span: f32, upper: f32, lower: f32, out: V) V {
    const projected = (span * span + upper * upper - lower * lower) / (2 * span);
    return along(along(root, aim, projected), out, @sqrt(@max(0, upper * upper - projected * projected)));
}

pub fn orthogonal(ref: V, axis: V) V {
    return rl.math.vector3Normalize(along(ref, axis, -rl.math.vector3DotProduct(ref, axis)));
}

pub const TwoBone = struct { middle: V, end: V };

// A two-bone limb from `root` reaching for `target`, bowed toward `pole`; out of reach it straightens toward it.
pub fn twoBone(root: V, target: V, upper: f32, lower: f32, pole: V) TwoBone {
    const line = rl.math.vector3Subtract(target, root);
    const aim = rl.math.vector3Normalize(line);
    const span = @min(rl.math.vector3Length(line), upper + lower);
    return .{ .middle = bendPoint(root, aim, span, upper, lower, orthogonal(pole, aim)), .end = along(root, aim, span) };
}

pub const golden_angle: f32 = 2.39996;

pub const Bounds = struct {
    center: V,
    radius: f32,

    pub fn contains(b: Bounds, point: V) bool {
        return rl.math.vector3Distance(point, b.center) < b.radius;
    }
};

pub const Marks = struct { bar: f32, lock: f32 };

// Shape helpers over any writer `p` that has `tri(a, b, c, color)`.
fn Pigment(comptime P: type) type {
    const Writer = switch (@typeInfo(P)) {
        .pointer => |info| info.child,
        else => P,
    };
    return @typeInfo(@TypeOf(Writer.tri)).@"fn".params[4].type.?;
}

pub fn quad(p: anytype, a: V, b: V, c: V, d: V, color: Pigment(@TypeOf(p))) void {
    p.tri(a, b, c, color);
    p.tri(a, c, d, color);
}

pub fn join(p: anytype, a: []const V, b: []const V, color: Pigment(@TypeOf(p))) void {
    std.debug.assert(a.len == b.len);
    for (a, 0..) |point, i| {
        const j = (i + 1) % a.len;
        quad(p, point, a[j], b[j], b[i], color);
    }
}

// The opposite winding to `join`: rings running counterclockwise seen from below face out. `cap` closes the top.
pub fn strip(p: anytype, low: []const V, high: []const V, cap: ?V, color: Pigment(@TypeOf(p))) void {
    std.debug.assert(low.len == high.len);
    for (low, high, 0..) |l, h, i| {
        const j = (i + 1) % low.len;
        quad(p, l, h, high[j], low[j], color);
        if (cap) |top| p.tri(top, high[j], h, color);
    }
}

pub fn fan(p: anytype, center: V, edge: []const V, color: Pigment(@TypeOf(p))) void {
    for (edge, 0..) |a, i| p.tri(center, a, edge[(i + 1) % edge.len], color);
}

pub fn appendTri(list: *std.ArrayListUnmanaged(Vertex), a: V, b: V, c: V, color: rl.Color, t: rl.Vector2) error{OutOfMemory}!void {
    try list.appendSlice(std.heap.page_allocator, &.{ .{ .p = a, .c = color, .uv = t }, .{ .p = b, .c = color, .uv = t }, .{ .p = c, .c = color, .uv = t } });
}

pub fn rod(p: anytype, comptime sides: usize, a: V, b: V, r0: f32, r1: f32, color: u24) void {
    const axis = rl.math.vector3Normalize(rl.math.vector3Subtract(b, a));
    const frame = basis(axis, V.init(0, 1, 0), 0.85);
    const low = section(sides, a, frame.x, frame.y, r0, r0);
    const high = section(sides, b, frame.x, frame.y, r1, r1);
    join(p, &low, &high, color);
    fan(p, a, &low, color);
    fan(p, b, &high, color);
}

// A model's writer: `Map.point` poses rest points, `Map.uv` optionally overrides `uv`, and `Map.rod_sides` sizes rods.
pub fn Figure(comptime Map: type) type {
    return struct {
        map: Map,
        mesh: *Mesh,
        flash: bool = false,
        band: u8 = 0,
        alpha: u8 = 255,
        fitting: wardrobe.Fitting = .{},

        const Self = @This();

        pub fn painted(p: Self, part: wardrobe.Part) Self {
            return p.banded(p.fitting.band(part));
        }

        pub fn banded(p: Self, band: u8) Self {
            var q = p;
            q.band = if (p.flash) 0 else band;
            return q;
        }

        pub fn plain(p: Self) Self {
            var q = p;
            q.band = 0;
            return q;
        }

        pub fn vertex(p: Self, a: V) void {
            p.mesh.vertex(if (@hasDecl(Map, "uv")) p.map.uv(p.band, a) else uv(p.band, a), p.map.point(a));
        }

        pub fn tri(p: Self, a: V, b: V, c: V, color: u24) void {
            p.mesh.tint(if (p.flash) flash_color else color, p.alpha);
            p.vertex(a);
            p.vertex(b);
            p.vertex(c);
        }

        pub const quad = file.quad;
        pub const join = file.join;
        pub const fan = file.fan;

        pub fn rod(p: Self, a: V, b: V, r0: f32, r1: f32, color: u24) void {
            file.rod(p, Map.rod_sides, a, b, r0, r1, color);
        }
    };
}

// `anchor` is the plant's foot (x, z) and how much of this vertex's fog it takes from there.
pub const Vertex = extern struct { p: V, c: rl.Color, uv: rl.Vector2, anchor: [3]f32 = .{ 0, 0, 0 } };

fn bindVertexLayout() void {
    gl.rlSetVertexAttribute(gl.rl_default_shader_attrib_location_texcoord2, 3, gl.rl_float, false, @sizeOf(Vertex), @offsetOf(Vertex, "anchor"));
    gl.rlEnableVertexAttribute(gl.rl_default_shader_attrib_location_texcoord2);
    gl.rlSetVertexAttribute(gl.rl_default_shader_attrib_location_position, 3, gl.rl_float, false, @sizeOf(Vertex), @offsetOf(Vertex, "p"));
    gl.rlEnableVertexAttribute(gl.rl_default_shader_attrib_location_position);
    gl.rlSetVertexAttribute(gl.rl_default_shader_attrib_location_texcoord, 2, gl.rl_float, false, @sizeOf(Vertex), @offsetOf(Vertex, "uv"));
    gl.rlEnableVertexAttribute(gl.rl_default_shader_attrib_location_texcoord);
    gl.rlSetVertexAttribute(gl.rl_default_shader_attrib_location_color, 4, gl.rl_unsigned_byte, true, @sizeOf(Vertex), @offsetOf(Vertex, "c"));
    gl.rlEnableVertexAttribute(gl.rl_default_shader_attrib_location_color);
}

pub const VertexArray = struct {
    vao: u32,
    vbo: u32,
    count: usize,

    pub fn deinit(array: VertexArray) void {
        gl.rlUnloadVertexArray(array.vao);
        gl.rlUnloadVertexBuffer(array.vbo);
    }

    pub fn drawRuns(array: VertexArray, runs: anytype) void {
        _ = gl.rlEnableVertexArray(array.vao);
        defer gl.rlDisableVertexArray();
        while (runs.next()) |run| {
            std.debug.assert(run.first + run.count <= array.count);
            gl.rlDrawVertexArray(@intCast(run.first), @intCast(run.count));
        }
    }

    pub fn drawRange(array: VertexArray, shader: rl.Shader, texture: u32, first: usize, count: usize) void {
        _ = beginVertexArrays(shader, texture);
        defer endVertexArrays();
        var one = Run.Once{ .run = .{ .first = first, .count = count } };
        array.drawRuns(&one);
    }
};

pub const Run = struct {
    first: usize,
    count: usize,

    pub const Once = struct {
        run: ?Run,

        pub fn next(o: *Once) ?Run {
            defer o.run = null;
            return o.run;
        }
    };
};

pub fn loadVertexArray(vertices: [*]const Vertex, count: usize, dynamic: bool) !VertexArray {
    const vao = gl.rlLoadVertexArray();
    if (vao == 0) return error.VertexArrayFailed;
    errdefer gl.rlUnloadVertexArray(vao);
    if (!gl.rlEnableVertexArray(vao)) return error.VertexArrayFailed;
    defer gl.rlDisableVertexArray();
    const vbo = gl.rlLoadVertexBuffer(vertices, @intCast(count * @sizeOf(Vertex)), dynamic);
    if (vbo == 0) return error.VertexBufferFailed;
    defer gl.rlDisableVertexBuffer();
    bindVertexLayout();
    return .{ .vao = vao, .vbo = vbo, .count = count };
}

// Direct VAO draws share the scene depth and uniforms with the surrounding rlgl batch.
pub fn beginVertexArrays(shader: rl.Shader, texture: u32) rl.Matrix {
    gl.rlDrawRenderBatchActive();
    gl.rlEnableShader(shader.id);
    const mvp = @import("render_target.zig").activeViewProjection();
    gl.rlSetUniformMatrix(shader.locs[@intFromEnum(rl.ShaderLocationIndex.matrix_mvp)], mvp);
    gl.rlActiveTextureSlot(0);
    gl.rlEnableTexture(texture);
    return mvp;
}

pub fn endVertexArrays() void {
    gl.rlDisableTexture();
    gl.rlDisableShader();
}

pub fn translucent(comptime draw: anytype, args: anytype) void {
    gl.rlDrawRenderBatchActive();
    gl.rlDisableDepthMask();
    @call(.auto, draw, args);
    gl.rlDrawRenderBatchActive();
    gl.rlEnableDepthMask();
}

threadlocal var rest_build: Mesh = .{};

// Where a figure is built again at its rest pose, vertex for vertex, before `drape`.
pub fn restLayout() *Mesh {
    return rest_build.start();
}

// Lays the texture out on the rest build, so it stays painted on every part however the posed build moves.
pub fn drape(mesh: *Mesh) void {
    mesh.out_of_memory = mesh.out_of_memory or rest_build.out_of_memory;
    if (mesh.out_of_memory) return;
    const rest = rest_build.vertices.items;
    std.debug.assert(rest.len == mesh.vertices.items.len);
    for (mesh.vertices.items, rest) |*posed, still| posed.uv = still.uv;
}

test "an incomplete rest pose fails the figure upload" {
    var mesh = Mesh{};
    restLayout().out_of_memory = true;
    defer _ = restLayout();
    drape(&mesh);
    try std.testing.expectError(error.OutOfMemory, mesh.upload());
}

pub fn expectPaintedOn(rest: []const Vertex, posed: []const Vertex) !void {
    try std.testing.expectEqual(rest.len, posed.len);
    var moved: usize = 0;
    for (rest, posed) |a, b| {
        try std.testing.expectEqual(a.uv, b.uv);
        moved += @intFromBool(rl.math.vector3Distance(a.p, b.p) > 0.02);
    }
    try std.testing.expect(moved > rest.len / 10);
}

// Built once per frame and replayed by every shadow and view pass.
pub const Mesh = struct {
    pub const LayoutKey = struct {
        shape: enum { hero, pib, golem, bloat_core, bloat_membrane, flock },
        fitting: wardrobe.Fitting = .{},
        flash: bool = false,
    };

    vertices: std.ArrayListUnmanaged(Vertex) = .{},
    rest_uvs: std.ArrayListUnmanaged(rl.Vector2) = .{},
    layout_key: ?LayoutKey = null,
    pen: rl.Color = .white,
    array: ?VertexArray = null,
    uploaded: usize = 0,
    out_of_memory: bool = false,

    pub fn start(m: *Mesh) *Mesh {
        m.vertices.clearRetainingCapacity();
        m.out_of_memory = false;
        return m;
    }

    pub fn tint(m: *Mesh, c: u24, alpha: u8) void {
        m.pen = wardrobe.hexColor(c, alpha);
    }

    pub fn drapeCached(m: *Mesh, key: LayoutKey) bool {
        if (m.out_of_memory) return true;
        const cached = m.layout_key orelse return false;
        if (!std.meta.eql(key, cached) or m.rest_uvs.items.len != m.vertices.items.len) return false;
        for (m.vertices.items, m.rest_uvs.items) |*posed, cached_uv| posed.uv = cached_uv;
        return true;
    }

    pub fn cacheDrape(m: *Mesh, key: LayoutKey) void {
        drape(m);
        if (m.out_of_memory) return;
        m.rest_uvs.resize(std.heap.page_allocator, m.vertices.items.len) catch {
            m.layout_key = null;
            return;
        };
        for (m.rest_uvs.items, m.vertices.items) |*cached_uv, posed| cached_uv.* = posed.uv;
        m.layout_key = key;
    }

    pub fn vertex(m: *Mesh, t: rl.Vector2, p: V) void {
        m.vertices.append(std.heap.page_allocator, .{ .p = p, .c = m.pen, .uv = t }) catch {
            m.out_of_memory = true;
        };
    }

    pub fn upload(m: *Mesh) !void {
        if (m.out_of_memory) return error.OutOfMemory;
        const count = m.vertices.items.len;
        m.uploaded = 0;
        if (count == 0) return;
        if (m.array == null or count > m.array.?.count) {
            const capacity = count + count / 2;
            try m.vertices.ensureTotalCapacity(std.heap.page_allocator, capacity);
            if (m.array) |array| array.deinit();
            m.array = null;
            m.array = try loadVertexArray(m.vertices.items.ptr, capacity, true);
        } else gl.rlUpdateVertexBuffer(m.array.?.vbo, m.vertices.items.ptr, @intCast(count * @sizeOf(Vertex)), 0);
        m.uploaded = count;
    }

    pub fn deinit(m: *Mesh) void {
        if (m.array) |array| array.deinit();
        m.rest_uvs.deinit(std.heap.page_allocator);
        m.vertices.deinit(std.heap.page_allocator);
    }

    pub fn draw(m: *const Mesh, shader: rl.Shader, texture: u32) void {
        if (m.uploaded == 0) return;
        m.array.?.drawRange(shader, texture, 0, m.uploaded);
    }
};
