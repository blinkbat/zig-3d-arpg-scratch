const std = @import("std");
const rl = @import("raylib");
const gl = rl.gl;

pub const depth_buffer_bit: i32 = 0x0100;
pub const color_buffer_bit: i32 = 0x4000;

pub const glsl_version = "#version 330\n";
pub const luma_weights = [3]f32{ 0.299, 0.587, 0.114 };
pub const luma_glsl = std.fmt.comptimePrint("float luma(vec3 c) {{ return dot(c, vec3({d}, {d}, {d})); }}\n", .{ luma_weights[0], luma_weights[1], luma_weights[2] });

pub fn luma(c: rl.Color) f32 {
    return (luma_weights[0] * @as(f32, @floatFromInt(c.r)) + luma_weights[1] * @as(f32, @floatFromInt(c.g)) + luma_weights[2] * @as(f32, @floatFromInt(c.b))) / 255.0;
}

pub fn glslArray(comptime T: []const u8, comptime name: []const u8, comptime size: []const u8, comptime elements: []const []const u8) []const u8 {
    var list: []const u8 = "";
    for (elements, 0..) |element, i| list = list ++ (if (i == 0) "" else ",") ++ element;
    return "const " ++ T ++ " " ++ name ++ "[" ++ size ++ "] = " ++ T ++ "[" ++ size ++ "](" ++ list ++ ");\n";
}

pub fn glsl(comptime body: []const u8) [:0]const u8 {
    return comptime blk: {
        const joined = glsl_version ++ body;
        var terminated: [joined.len:0]u8 = undefined;
        @memcpy(terminated[0..joined.len], joined);
        const final = terminated;
        break :blk &final;
    };
}

// raylib falls back to its default shader instead of failing.
pub fn loadShader(vertex: ?[:0]const u8, fragment: ?[:0]const u8, failure: anyerror) !rl.Shader {
    const shader = try rl.loadShaderFromMemory(vertex, fragment);
    if (shader.id == gl.rlGetShaderIdDefault()) return failure;
    return shader;
}

pub fn Locations(comptime E: type) type {
    return struct {
        ids: std.EnumArray(E, i32),

        const Self = @This();

        pub fn get(l: Self, key: E) i32 {
            return l.ids.get(key);
        }

        pub fn put(l: Self, shader: rl.Shader, key: E, value: anytype) void {
            const T = @TypeOf(value);
            if (T == rl.Matrix) return rl.setShaderValueMatrix(shader, l.get(key), value);
            if (T == bool) return l.put(shader, key, @as(i32, @intFromBool(value)));
            const kind: rl.ShaderUniformDataType = switch (T) {
                f32 => .float,
                i32 => .int,
                rl.Vector2 => .vec2,
                rl.Vector3 => .vec3,
                rl.Vector4 => .vec4,
                else => @compileError("no uniform type for " ++ @typeName(T)),
            };
            rl.setShaderValue(shader, l.get(key), &value, kind);
        }
    };
}

// A name the shader lacks or optimized away is -1, which raylib ignores when set.
pub fn locations(comptime E: type, shader: rl.Shader) Locations(E) {
    var found = std.EnumArray(E, i32).initUndefined();
    inline for (comptime std.enums.values(E)) |key| found.set(key, rl.getShaderLocation(shader, @tagName(key)));
    return .{ .ids = found };
}

pub fn requireLocations(comptime E: type, shader: rl.Shader) !Locations(E) {
    const found = locations(E, shader);
    for (found.ids.values) |id| if (id < 0) return error.UniformMissing;
    return found;
}

pub fn bindSamplers(comptime E: type, shader: rl.Shader) !void {
    const found = try requireLocations(E, shader);
    inline for (comptime std.enums.values(E)) |sampler| found.put(shader, sampler, @as(i32, @intFromEnum(sampler)));
}

pub fn activeViewProjection() rl.Matrix {
    return rl.math.matrixMultiply(gl.rlGetMatrixModelview(), gl.rlGetMatrixProjection());
}

pub fn cameraForward(camera: rl.Camera3D) rl.Vector3 {
    return rl.math.vector3Normalize(rl.math.vector3Subtract(camera.target, camera.position));
}

pub fn cameraBasis(camera: rl.Camera3D) struct { forward: rl.Vector3, right: rl.Vector3, up: rl.Vector3 } {
    const forward = cameraForward(camera);
    const right = rl.math.vector3Normalize(rl.math.vector3CrossProduct(forward, camera.up));
    return .{ .forward = forward, .right = right, .up = rl.math.vector3Normalize(rl.math.vector3CrossProduct(right, forward)) };
}

pub const OrthoProjection = struct {
    matrix: rl.Matrix,
    scale: rl.Vector2,

    pub fn init(matrix: rl.Matrix) OrthoProjection {
        const v = rl.Vector3.init;
        return .{ .matrix = matrix, .scale = rl.Vector2.init(
            rl.math.vector3Length(v(matrix.m0, matrix.m4, matrix.m8)),
            rl.math.vector3Length(v(matrix.m1, matrix.m5, matrix.m9)),
        ) };
    }

    pub fn sphere(p: OrthoProjection, at: rl.Vector3, radius: f32) struct { x: f32, y: f32, rx: f32, ry: f32 } {
        const m = p.matrix;
        return .{
            .x = at.x * m.m0 + at.y * m.m4 + at.z * m.m8 + m.m12,
            .y = at.x * m.m1 + at.y * m.m5 + at.z * m.m9 + m.m13,
            .rx = radius * p.scale.x,
            .ry = radius * p.scale.y,
        };
    }
};

pub fn windowPixels() rl.Vector2 {
    return .{ .x = @floatFromInt(@max(1, rl.getScreenWidth())), .y = @floatFromInt(@max(1, rl.getScreenHeight())) };
}

pub fn windowAspect() f32 {
    const p = windowPixels();
    return p.x / p.y;
}

pub fn blit(from: u32, to: u32, w: i32, h: i32, mask: i32) void {
    gl.rlBindFramebuffer(gl.rl_read_framebuffer, from);
    gl.rlBindFramebuffer(gl.rl_draw_framebuffer, to);
    gl.rlBlitFramebuffer(0, 0, w, h, 0, 0, w, h, mask);
    gl.rlBindFramebuffer(gl.rl_read_framebuffer, 0);
    gl.rlBindFramebuffer(gl.rl_draw_framebuffer, 0);
}

pub fn floatTexture(texels: *anyopaque, w: i32, h: i32) !rl.Texture2D {
    return rl.loadTextureFromImage(.{ .data = texels, .width = w, .height = h, .mipmaps = 1, .format = .uncompressed_r32g32b32a32 });
}

pub fn uploadFloat(texture: *?rl.Texture2D, texels: *anyopaque, w: i32, h: i32) !void {
    if (texture.*) |t| if (t.width == w and t.height == h) return rl.updateTexture(t, texels);
    const next = try floatTexture(texels, w, h);
    if (texture.*) |old| rl.unloadTexture(old);
    texture.* = next;
}

// Keeps `target` when it already has this size, otherwise replaces it; true when replaced.
pub fn ensure(target: *?rl.RenderTexture2D, w: i32, h: i32, color_layer: bool) !bool {
    if (target.*) |t| if (t.depth.width == w and t.depth.height == h) return false;
    const next = try depthTarget(w, h, color_layer);
    if (target.*) |old| rl.unloadRenderTexture(old);
    target.* = next;
    return true;
}

// The sampled depth texture replaces raylib's normal renderbuffer attachment.
pub fn depthTarget(w: i32, h: i32, color_layer: bool) !rl.RenderTexture2D {
    const fbo = gl.rlLoadFramebuffer();
    if (fbo == 0) return error.FramebufferFailed;
    errdefer gl.rlUnloadFramebuffer(fbo);
    const depth = gl.rlLoadTextureDepth(w, h, false);
    if (depth == 0) return error.TextureFailed;
    const tex = @intFromEnum(gl.rlFramebufferAttachTextureType.rl_attachment_texture2d);
    gl.rlFramebufferAttach(fbo, depth, @intFromEnum(gl.rlFramebufferAttachType.rl_attachment_depth), tex, 0);
    const format: rl.PixelFormat = if (color_layer) .uncompressed_r8g8b8a8 else .uncompressed_grayscale;
    var color: u32 = 0;
    errdefer if (color != 0) gl.rlUnloadTexture(color);
    if (color_layer or !gl.rlFramebufferComplete(fbo)) {
        color = gl.rlLoadTexture(null, w, h, @intFromEnum(format), 1);
        if (color == 0) return error.TextureFailed;
        gl.rlFramebufferAttach(fbo, color, @intFromEnum(gl.rlFramebufferAttachType.rl_attachment_color_channel0), tex, 0);
        if (!gl.rlFramebufferComplete(fbo)) return error.FramebufferFailed;
    }
    return .{
        .id = fbo,
        .texture = .{ .id = color, .width = w, .height = h, .mipmaps = 1, .format = format },
        .depth = .{ .id = depth, .width = w, .height = h, .mipmaps = 1, .format = format },
    };
}
