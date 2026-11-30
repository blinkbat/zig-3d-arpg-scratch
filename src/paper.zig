const std = @import("std");
const rl = @import("raylib");
const wardrobe = @import("wardrobe.zig");
const gl = rl.gl;
const V = rl.Vector3;

pub fn begin(texture: u32) void {
    // Changing texture on a populated rlgl draw starts a new record in quad mode.
    if (texture != gl.rlGetTextureIdDefault()) gl.rlDrawRenderBatchActive();
    gl.rlBegin(gl.rl_triangles);
    gl.rlSetTexture(texture);
}

pub fn end() void {
    gl.rlTexCoord2f(0, 0);
    gl.rlEnd();
    gl.rlSetTexture(gl.rlGetTextureIdDefault());
}

pub fn uv(band: u8, point: V) rl.Vector2 {
    return .{ .x = wardrobe.bandOffset(band) + point.x * 1.15 + point.z * 0.63, .y = point.y * 1.15 - point.z * 0.89 };
}

pub const flash_color: u24 = 0xffc39e;

pub fn along(from: V, dir: V, d: f32) V {
    return rl.math.vector3Add(from, rl.math.vector3Scale(dir, d));
}

pub fn ring(comptime n: usize, center: V, rx: f32, rz: f32) [n]V {
    return section(n, center, V.init(1, 0, 0), V.init(0, 0, 1), rx, rz);
}

pub fn section(comptime n: usize, center: V, x: V, y: V, width: f32, depth: f32) [n]V {
    var contour: [n]V = undefined;
    inline for (0..n) |i| {
        const a = (@as(f32, @floatFromInt(i)) + 0.5) * std.math.tau / @as(f32, @floatFromInt(n));
        contour[i] = along(along(center, x, width * @cos(a)), y, depth * @sin(a));
    }
    return contour;
}

pub const golden_angle: f32 = 2.39996;

// Figure writers carry `flash`, `band` and `sink` and map rest points through `vertex`.
fn Writer(comptime P: type) type {
    return switch (@typeInfo(P)) {
        .pointer => |info| info.child,
        else => P,
    };
}

fn writer(p: anytype) Writer(@TypeOf(p)) {
    return if (@typeInfo(@TypeOf(p)) == .pointer) p.* else p;
}

pub fn painted(p: anytype, part: wardrobe.Part) Writer(@TypeOf(p)) {
    return banded(p, part.band());
}

pub fn banded(p: anytype, band: u8) Writer(@TypeOf(p)) {
    var q = writer(p);
    q.band = if (q.flash) 0 else band;
    return q;
}

pub fn plain(p: anytype) Writer(@TypeOf(p)) {
    var q = writer(p);
    q.band = 0;
    return q;
}

pub fn tri(p: anytype, a: V, b: V, c: V, color: u24) void {
    const alpha: u8 = if (@hasField(Writer(@TypeOf(p)), "alpha")) p.alpha else 255;
    p.sink.tint(if (p.flash) flash_color else color, alpha);
    p.vertex(a);
    p.vertex(b);
    p.vertex(c);
}

// Shape helpers over any figure writer `p` that has `tri(a, b, c, color)`.
pub fn quad(p: anytype, a: V, b: V, c: V, d: V, color: u24) void {
    p.tri(a, b, c, color);
    p.tri(a, c, d, color);
}

pub fn join(p: anytype, a: []const V, b: []const V, color: u24) void {
    std.debug.assert(a.len == b.len);
    for (a, 0..) |point, i| {
        const j = (i + 1) % a.len;
        quad(p, point, a[j], b[j], b[i], color);
    }
}

pub fn fan(p: anytype, center: V, edge: []const V, color: u24) void {
    for (edge, 0..) |a, i| p.tri(center, a, edge[(i + 1) % edge.len], color);
}

pub fn rod(p: anytype, comptime sides: usize, a: V, b: V, r0: f32, r1: f32, color: u24) void {
    const axis = rl.math.vector3Normalize(rl.math.vector3Subtract(b, a));
    const ref = if (@abs(axis.y) < 0.85) V.init(0, 1, 0) else V.init(1, 0, 0);
    const x = rl.math.vector3Normalize(rl.math.vector3CrossProduct(ref, axis));
    const y = rl.math.vector3CrossProduct(axis, x);
    const low = section(sides, a, x, y, r0, r0);
    const high = section(sides, b, x, y, r1, r1);
    join(p, &low, &high, color);
    fan(p, a, &low, color);
    fan(p, b, &high, color);
}

pub const Vertex = extern struct { p: V, c: rl.Color, uv: rl.Vector2 };

// Built once per frame and replayed by every shadow and view pass.
pub const Mesh = struct {
    vertices: std.ArrayListUnmanaged(Vertex) = .{},
    pen: rl.Color = .white,
    vao: u32 = 0,
    vbo: u32 = 0,
    capacity: usize = 0,
    uploaded: usize = 0,
    out_of_memory: bool = false,

    pub fn clear(m: *Mesh) void {
        m.vertices.clearRetainingCapacity();
        m.out_of_memory = false;
    }

    pub fn start(m: *Mesh) Sink {
        m.clear();
        return .{ .record = m };
    }

    pub fn upload(m: *Mesh) !void {
        if (m.out_of_memory) return error.OutOfMemory;
        const count = m.vertices.items.len;
        m.uploaded = count;
        if (count == 0) return;
        if (count > m.capacity) {
            m.release();
            errdefer m.release();
            m.capacity = count + count / 2;
            try m.vertices.ensureTotalCapacity(std.heap.page_allocator, m.capacity);
            m.vao = gl.rlLoadVertexArray();
            if (m.vao == 0 or !gl.rlEnableVertexArray(m.vao)) return error.PaperVertexArrayFailed;
            defer gl.rlDisableVertexArray();
            m.vbo = gl.rlLoadVertexBuffer(m.vertices.items.ptr, @intCast(m.capacity * @sizeOf(Vertex)), true);
            if (m.vbo == 0) return error.PaperVertexBufferFailed;
            defer gl.rlDisableVertexBuffer();
            gl.rlSetVertexAttribute(gl.rl_default_shader_attrib_location_position, 3, gl.rl_float, false, @sizeOf(Vertex), @offsetOf(Vertex, "p"));
            gl.rlEnableVertexAttribute(gl.rl_default_shader_attrib_location_position);
            gl.rlSetVertexAttribute(gl.rl_default_shader_attrib_location_texcoord, 2, gl.rl_float, false, @sizeOf(Vertex), @offsetOf(Vertex, "uv"));
            gl.rlEnableVertexAttribute(gl.rl_default_shader_attrib_location_texcoord);
            gl.rlSetVertexAttribute(gl.rl_default_shader_attrib_location_color, 4, gl.rl_unsigned_byte, true, @sizeOf(Vertex), @offsetOf(Vertex, "c"));
            gl.rlEnableVertexAttribute(gl.rl_default_shader_attrib_location_color);
        }
        gl.rlUpdateVertexBuffer(m.vbo, m.vertices.items.ptr, @intCast(count * @sizeOf(Vertex)), 0);
    }

    fn release(m: *Mesh) void {
        if (m.vao != 0) gl.rlUnloadVertexArray(m.vao);
        if (m.vbo != 0) gl.rlUnloadVertexBuffer(m.vbo);
        m.vao = 0;
        m.vbo = 0;
        m.capacity = 0;
    }

    pub fn deinit(m: *Mesh) void {
        m.release();
        m.vertices.deinit(std.heap.page_allocator);
    }

    pub fn draw(m: *const Mesh, shader: rl.Shader, texture: u32) void {
        if (m.uploaded == 0) return;
        // Direct VAO draws share the scene depth and uniforms with the surrounding rlgl batch.
        gl.rlDrawRenderBatchActive();
        gl.rlEnableShader(shader.id);
        defer gl.rlDisableShader();
        const mvp = rl.math.matrixMultiply(gl.rlGetMatrixModelview(), gl.rlGetMatrixProjection());
        gl.rlSetUniformMatrix(shader.locs[@intFromEnum(rl.ShaderLocationIndex.matrix_mvp)], mvp);
        gl.rlActiveTextureSlot(0);
        gl.rlEnableTexture(texture);
        defer gl.rlDisableTexture();
        _ = gl.rlEnableVertexArray(m.vao);
        gl.rlDrawVertexArray(0, @intCast(m.uploaded));
        gl.rlDisableVertexArray();
    }
};

pub const Sink = union(enum) {
    immediate,
    record: *Mesh,

    pub fn tint(s: Sink, c: u24, alpha: u8) void {
        const rgba = wardrobe.hexColor(c, alpha);
        switch (s) {
            .immediate => gl.rlColor4ub(rgba.r, rgba.g, rgba.b, rgba.a),
            .record => |m| m.pen = rgba,
        }
    }

    pub fn vertex(s: Sink, t: rl.Vector2, p: V) void {
        switch (s) {
            .immediate => {
                gl.rlTexCoord2f(t.x, t.y);
                gl.rlVertex3f(p.x, p.y, p.z);
            },
            .record => |m| m.vertices.append(std.heap.page_allocator, .{ .p = p, .c = m.pen, .uv = t }) catch {
                m.out_of_memory = true;
            },
        }
    }
};
