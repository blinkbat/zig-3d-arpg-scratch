const rl = @import("raylib");

pub fn readScreen() !rl.Image {
    rl.gl.rlDrawRenderBatchActive();
    return rl.loadImageFromScreen();
}

pub fn saveScreen(path: [:0]const u8) !void {
    const image = try readScreen();
    defer rl.unloadImage(image);
    if (!rl.exportImage(image, path)) return error.CaptureFailed;
}
