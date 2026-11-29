const rl = @import("raylib");
const gl = rl.gl;

// The sampled depth texture replaces raylib's normal renderbuffer attachment.
pub fn depthTarget(w: i32, h: i32, color_layer: bool) !rl.RenderTexture2D {
    const fbo = gl.rlLoadFramebuffer();
    if (fbo == 0) return error.ShadowFramebufferFailed;
    errdefer gl.rlUnloadFramebuffer(fbo);
    const depth = gl.rlLoadTextureDepth(w, h, false);
    if (depth == 0) return error.ShadowTextureFailed;
    const tex = @intFromEnum(gl.rlFramebufferAttachTextureType.rl_attachment_texture2d);
    gl.rlFramebufferAttach(fbo, depth, @intFromEnum(gl.rlFramebufferAttachType.rl_attachment_depth), tex, 0);
    const format: rl.PixelFormat = if (color_layer) .uncompressed_r8g8b8a8 else .uncompressed_grayscale;
    var color: u32 = 0;
    errdefer if (color != 0) gl.rlUnloadTexture(color);
    if (color_layer or !gl.rlFramebufferComplete(fbo)) {
        color = gl.rlLoadTexture(null, w, h, @intFromEnum(format), 1);
        if (color == 0) return error.ShadowTextureFailed;
        gl.rlFramebufferAttach(fbo, color, @intFromEnum(gl.rlFramebufferAttachType.rl_attachment_color_channel0), tex, 0);
        if (!gl.rlFramebufferComplete(fbo)) return error.ShadowFramebufferFailed;
    }
    return .{
        .id = fbo,
        .texture = .{ .id = color, .width = w, .height = h, .mipmaps = 1, .format = format },
        .depth = .{ .id = depth, .width = w, .height = h, .mipmaps = 1, .format = format },
    };
}
