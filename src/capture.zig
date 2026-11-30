const std = @import("std");
const rl = @import("raylib");

pub const dir = "shots";

pub fn prepare() !void {
    try std.fs.cwd().makePath(dir);
}

pub fn readScreen() !rl.Image {
    rl.gl.rlDrawRenderBatchActive();
    return rl.loadImageFromScreen();
}

pub fn saveImage(image: rl.Image, comptime name: []const u8) !void {
    if (!rl.exportImage(image, dir ++ "/" ++ name)) return error.CaptureFailed;
}

pub fn saveScreen(comptime name: []const u8) !void {
    const image = try readScreen();
    defer rl.unloadImage(image);
    try saveImage(image, name);
}

pub fn imageHash(image: rl.Image) !u64 {
    const pixels = try rl.loadImageColors(image);
    defer rl.unloadImageColors(pixels);
    return std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(pixels));
}

pub fn screenHash() !u64 {
    const frame = try readScreen();
    defer rl.unloadImage(frame);
    return imageHash(frame);
}

// A grid of equal cells, each holding one captured frame scaled to fit.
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

    // Two columns of half-size screens.
    pub fn thumbnails(count: usize) Sheet {
        return init(count, 2, @divTrunc(rl.getScreenWidth(), 2), @divTrunc(rl.getScreenHeight(), 2));
    }

    pub fn deinit(s: Sheet) void {
        rl.unloadImage(s.image);
    }

    pub fn add(s: *Sheet, frame: rl.Image, source: rl.Rectangle, index: usize) void {
        const x = @as(f32, @floatFromInt(index % s.columns)) * s.cell.x;
        const y = @as(f32, @floatFromInt(index / s.columns)) * s.cell.y;
        rl.imageDraw(&s.image, frame, source, rl.Rectangle.init(x, y, s.cell.x, s.cell.y), .white);
    }

    pub fn addWhole(s: *Sheet, frame: rl.Image, index: usize) void {
        s.add(frame, rl.Rectangle.init(0, 0, @floatFromInt(frame.width), @floatFromInt(frame.height)), index);
    }

    pub fn save(s: Sheet, comptime name: []const u8) !void {
        try saveImage(s.image, name);
    }
};
