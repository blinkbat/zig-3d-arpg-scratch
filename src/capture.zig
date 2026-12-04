const std = @import("std");
const rl = @import("raylib");

pub const dir = "shots";

pub fn squareView() rl.Rectangle {
    const width = rl.getScreenWidth();
    const height = rl.getScreenHeight();
    const side = @min(width, height);
    const span: f32 = @floatFromInt(side);
    return rl.Rectangle.init(@floatFromInt(@divTrunc(width - side, 2)), @floatFromInt(@divTrunc(height - side, 2)), span, span);
}

pub fn prepare() !void {
    try std.fs.cwd().makePath(dir);
}

pub fn readScreen() !rl.Image {
    rl.gl.rlDrawRenderBatchActive();
    return rl.loadImageFromScreen();
}

pub fn renderTarget(target: rl.RenderTexture2D, camera: rl.Camera3D, scene: anytype) !rl.Image {
    rl.beginTextureMode(target);
    rl.clearBackground(.black);
    rl.beginMode3D(camera);
    rl.gl.rlDisableBackfaceCulling();
    scene.draw();
    rl.gl.rlEnableBackfaceCulling();
    rl.endMode3D();
    rl.endTextureMode();
    return rl.loadImageFromTexture(target.texture);
}

pub fn saveImage(image: rl.Image, name: []const u8) !void {
    var path: [std.fs.max_path_bytes]u8 = undefined;
    if (!rl.exportImage(image, try std.fmt.bufPrintZ(&path, "{s}/{s}", .{ dir, name }))) return error.CaptureFailed;
}

pub fn saveScreen(comptime name: []const u8) !void {
    const image = try readScreen();
    defer rl.unloadImage(image);
    try saveImage(image, name);
}

pub const Sheet = struct {
    image: rl.Image,
    columns: usize,
    cell: rl.Vector2,

    pub fn init(count: usize, columns: usize, cell_width: i32, cell_height: i32) Sheet {
        const rows: i32 = @intCast((count + columns - 1) / columns);
        return .{
            .image = rl.genImageColor(cell_width * @as(i32, @intCast(columns)), cell_height * rows, .blank),
            .columns = columns,
            .cell = .{ .x = @floatFromInt(cell_width), .y = @floatFromInt(cell_height) },
        };
    }

    pub fn thumbnails(count: usize) Sheet {
        return init(count, 2, @divTrunc(rl.getScreenWidth(), 2), @divTrunc(rl.getScreenHeight(), 2));
    }

    pub fn deinit(s: Sheet) void {
        rl.unloadImage(s.image);
    }

    pub fn addScreen(s: *Sheet, source: ?rl.Rectangle, index: usize) !void {
        const frame = try readScreen();
        defer rl.unloadImage(frame);
        const from = source orelse rl.Rectangle.init(0, 0, @floatFromInt(frame.width), @floatFromInt(frame.height));
        const x = @as(f32, @floatFromInt(index % s.columns)) * s.cell.x;
        const y = @as(f32, @floatFromInt(index / s.columns)) * s.cell.y;
        rl.imageDraw(&s.image, frame, from, rl.Rectangle.init(x, y, s.cell.x, s.cell.y), .white);
    }

    pub fn save(s: Sheet, comptime name: []const u8) !void {
        try saveImage(s.image, name);
    }
};
