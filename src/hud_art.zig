const std = @import("std");
const rl = @import("raylib");
const V = rl.Vector2;
const R = rl.Rectangle;
const C = rl.Color;
pub const bronze = C.init(129, 105, 71, 255);
pub const gild = C.init(218, 186, 127, 255);

var small: rl.Texture2D = undefined;
var large: rl.Texture2D = undefined;
pub var data: rl.Font = undefined;

fn texture(bytes: []const u8) !rl.Texture2D {
    const image = try rl.loadImageFromMemory(".png", bytes);
    defer rl.unloadImage(image);
    return rl.loadTextureFromImage(image);
}

pub fn init() !void {
    small = try texture(@embedFile("assets/hud-border-small.png"));
    errdefer rl.unloadTexture(small);
    large = try texture(@embedFile("assets/hud-border.png"));
    errdefer rl.unloadTexture(large);
    data = try loadFont(@embedFile("assets/SourceSans3-Regular.ttf"));
}

pub fn loadFont(bytes: []const u8) !rl.Font {
    var font = try rl.loadFontFromMemory(".ttf", bytes, 64, null);
    rl.genTextureMipmaps(&font.texture);
    rl.setTextureFilter(font.texture, .trilinear);
    return font;
}

pub fn deinit() void {
    rl.unloadFont(data);
    rl.unloadTexture(large);
    rl.unloadTexture(small);
}

pub const Icon = enum { shield, sword, flask, spent_flask, soul };

pub fn icon(which: Icon, cx: f32, cy: f32, span: f32) void {
    const glyph: [9]*const [9]u8 = switch (which) {
        .shield => .{ ".........", ".#######.", ".#######.", ".#######.", ".#######.", "..#####..", "...###...", "....#....", "........." },
        .sword => .{ ".......##", "......###", ".....###.", "....###..", ".#.###...", "..###....", "..####...", ".##..#...", "##......." },
        .flask, .spent_flask => .{ "...###...", "....#....", "...#.#...", "..#...#..", ".#.....#.", ".#.....#.", ".#.....#.", "..#...#..", "...###..." },
        .soul => .{ "....#....", "....#....", "...###...", "..#####..", "#########", "..#####..", "...###...", "....#....", "....#...." },
    };
    const step = @max(1, @floor(span / 12));
    const x = @round(cx - step * 4.5);
    const y = @round(cy - step * 4.5);
    const gold = if (which == .spent_flask) bronze else gild;
    for (glyph, 0..) |row, j| {
        for (row, 0..) |pixel, i| {
            if (pixel == '#') rl.drawRectangleRec(R.init(x + step * @as(f32, @floatFromInt(i)), y + step * @as(f32, @floatFromInt(j)), step, step), gold);
        }
    }
    if (which == .flask) rl.drawRectangleRec(R.init(x + 2 * step, y + 5 * step, 5 * step, 2 * step), gold);
}

pub fn equipmentSize() V {
    return V.init(@floatFromInt(large.width), @floatFromInt(large.height));
}

pub fn frame(cx: f32, cy: f32, ornate: bool) void {
    const tex = if (ornate) large else small;
    const w: f32 = @floatFromInt(tex.width);
    const h: f32 = @floatFromInt(tex.height);
    rl.drawTextureV(tex, V.init(@round(cx - w / 2), @round(cy - h / 2)), .white);
}

pub fn shadow(font: rl.Font, s: [:0]const u8, x: f32, y: f32, size: f32, spacing: f32, color: C, deep: bool) void {
    const offset = @max(1, @floor(size / 14)) + @as(f32, @floatFromInt(@intFromBool(deep)));
    rl.drawTextEx(font, s, V.init(x + offset, y + offset), size, spacing, C.init(0, 0, 0, @intCast(@as(u16, color.a) * 200 / 255)));
}

fn ink(color: C, t: f32) C {
    const height = std.math.clamp(t, 0, 1);
    const light = C.init(255, 255, 255, color.a);
    const dark = C.init(0, 0, 0, color.a);
    return if (height < 0.45) rl.colorLerp(color, light, 0.45 - height) else rl.colorLerp(color, dark, 0.35 * (height - 0.45) / 0.55);
}

pub fn engraved(font: rl.Font, s: [:0]const u8, cx: f32, y: f32, size: f32, spacing: f32, color: C) void {
    var x = cx - rl.measureTextEx(font, s, size, spacing).x / 2;
    shadow(font, s, x, y, size, spacing, color, true);
    const scale = size / @as(f32, @floatFromInt(font.baseSize));
    const tw: f32 = @floatFromInt(font.texture.width);
    const th: f32 = @floatFromInt(font.texture.height);
    const gl = rl.gl;
    gl.rlSetTexture(font.texture.id);
    gl.rlBegin(gl.rl_quads);
    for (s) |ch| {
        const i: usize = @intCast(rl.getGlyphIndex(font, ch));
        const glyph = font.glyphs[i];
        const src = font.recs[i];
        if (ch != ' ' and src.height > 0) {
            const left = x + @as(f32, @floatFromInt(glyph.offsetX)) * scale;
            const top = y + @as(f32, @floatFromInt(glyph.offsetY)) * scale;
            const bottom = top + src.height * scale;
            const rows = [3]f32{top, std.math.clamp(y + 0.45 * size, top, bottom), bottom};
            for (rows[0..2], rows[1..]) |a, b| {
                if (a == b) continue;
                for ([4]f32{0, 0, 1, 1}, [4]f32{a, b, b, a}) |edge, line| {
                    const c = ink(color, (line - y) / size);
                    gl.rlColor4ub(c.r, c.g, c.b, c.a);
                    gl.rlTexCoord2f((src.x + edge * src.width) / tw, (src.y + (line - top) / scale) / th);
                    gl.rlVertex2f(left + edge * src.width * scale, line);
                }
            }
        }
        x += spacing + scale * if (glyph.advanceX == 0) src.width else @as(f32, @floatFromInt(glyph.advanceX));
    }
    gl.rlEnd();
    gl.rlSetTexture(0);
}
