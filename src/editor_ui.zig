const std = @import("std");
const rl = @import("raylib");
const hud = @import("hud.zig");
const gen = @import("generation.zig");
const v2 = rl.Vector2.init;
const col = rl.Color.init;

pub const zoom: f32 = 0.75;

pub fn view(size: rl.Vector2) hud.View {
    return hud.View.fromPixels(size).zoomed(zoom);
}

pub fn screen() hud.View {
    return hud.View.screen().zoomed(zoom);
}

pub fn begin() hud.View {
    return screen().enter();
}

pub const rail: f32 = 242;
pub const inspector: f32 = 270;
pub const rail_x: f32 = 16;
pub const rail_w = rail - 2 * rail_x - 1;
pub const inspector_w = inspector - 2 * rail_x - 1;

pub fn inspectorX(v: hud.View) f32 {
    return v.w - inspector + rail_x;
}

pub fn inViewport(v: hud.View, x: f32) bool {
    return x > rail and x < v.w - inspector;
}

pub const tab_gap: f32 = 2;

pub fn footerY(v: hud.View) f32 {
    return v.h - 58;
}

pub fn cell(row: rl.Rectangle, gap: f32, count: usize, i: usize) rl.Rectangle {
    const n: f32 = @floatFromInt(count);
    const w = (row.width - gap * (n - 1)) / n;
    return rl.Rectangle.init(row.x + @as(f32, @floatFromInt(i)) * (w + gap), row.y, w, row.height);
}

pub fn tagTitle(value: anytype) [:0]const u8 {
    return switch (value) {
        inline else => |tag| comptime blk: {
            @setEvalBranchQuota(10_000);
            const name = @tagName(tag);
            var buf: [name.len + 1]u8 = undefined;
            const shown = gen.display(name, &buf);
            var out: [shown.len:0]u8 = undefined;
            @memcpy(&out, shown);
            const final = out;
            break :blk &final;
        },
    };
}

pub const forest = col(36, 47, 43, 255);
pub const tile = col(52, 65, 58, 255);
pub const moss_ink = col(75, 96, 73, 255);
pub const pale = col(246, 240, 223, 255);
pub const pen = col(48, 53, 44, 255);
pub const rule = col(191, 184, 163, 255);
pub const row_fill = col(231, 226, 208, 255);
pub const active_row = col(224, 229, 207, 255);
pub const soft_fill = col(228, 222, 202, 255);
pub const confirm = col(210, 222, 167, 255);
pub const chosen = col(240, 206, 120, 255);
pub const muted = col(187, 199, 180, 255);
pub const warn = col(196, 84, 62, 255);
pub const water_blue = col(120, 190, 240, 255);
pub const ghost_white = col(255, 255, 255, 220);
pub const refused = col(230, 60, 50, 255);
pub const hover_ring = col(220, 220, 220, 160);
pub const floor_edge = col(90, 96, 84, 255);
pub const channel_red = col(169, 82, 68, 255);
pub const channel_blue = col(79, 106, 144, 255);
const hover_trim = col(160, 145, 93, 255);

pub const Size = struct {
    pub const title: f32 = 30;
    pub const heading: f32 = 27;
    pub const section: f32 = 23;
    pub const value: f32 = 21;
    pub const button: f32 = 20;
    pub const body: f32 = 19;
    pub const small: f32 = 18;
    pub const caption: f32 = 17;
    pub const tab: f32 = 16;
    pub const hint: f32 = 15;
};

pub fn text(font: rl.Font, s: [:0]const u8, x: f32, y: f32, size: f32, color: rl.Color) void {
    rl.drawTextEx(font, s, v2(x, y), size, 0, color);
}

pub fn lines(font: rl.Font, rows: [2][:0]const u8, x: f32, y: f32, size: f32, color: rl.Color) void {
    for (rows, 0..) |s, i| text(font, s, x, y + 22 * @as(f32, @floatFromInt(i)), size, color);
}

pub fn centeredX(font: rl.Font, box: rl.Rectangle, s: [:0]const u8, size: f32) f32 {
    return box.x + (box.width - hud.width(font, s, size, 0)) / 2;
}

pub fn textRight(font: rl.Font, s: [:0]const u8, box: rl.Rectangle, inset: f32, y: f32, size: f32, color: rl.Color) void {
    text(font, s, box.x + box.width - inset - hud.width(font, s, size, 0), y, size, color);
}

pub fn hovered(box: rl.Rectangle) bool {
    return rl.checkCollisionPointRec(screen().toView(rl.getMousePosition()), box);
}

pub fn hoverOutline(box: rl.Rectangle) void {
    if (hovered(box)) rl.drawRectangleLinesEx(box, 2, hover_trim);
}

pub fn button(font: rl.Font, box: rl.Rectangle, label: [:0]const u8, fill: rl.Color, ink: rl.Color, size: f32) void {
    rl.drawRectangleRec(box, fill);
    text(font, label, centeredX(font, box, label, size), box.y + (box.height - size) / 2, size, ink);
    hoverOutline(box);
}

pub fn toggleButton(font: rl.Font, box: rl.Rectangle, label: [:0]const u8, on: bool, size: f32) void {
    button(font, box, label, if (on) forest else rule, if (on) pale else pen, size);
}

pub const RowColors = struct { fill: rl.Color, ink: rl.Color };

pub fn rowColors(active: bool) RowColors {
    return if (active) .{ .fill = moss_ink, .ink = pale } else .{ .fill = row_fill, .ink = pen };
}

pub fn choiceRect(v: hud.View, top: f32, i: usize) rl.Rectangle {
    return rl.Rectangle.init(inspectorX(v), top + choice_pitch * @as(f32, @floatFromInt(i)), inspector_w, choice_height);
}

const choice_pitch = 55;
const choice_height = 50;

pub fn choiceRow(font: rl.Font, box: rl.Rectangle, label: [:0]const u8, option: [:0]const u8, colors: RowColors) void {
    rl.drawRectangleRec(box, colors.fill);
    if (box.height < choice_height) {
        text(font, label, box.x + 6, box.y + 8, Size.caption, colors.ink);
        text(font, option, box.x + box.width - 8 - hud.width(font, option, Size.value, 0), box.y + 6, Size.value, colors.ink);
        hoverOutline(box);
        return;
    }
    text(font, label, box.x + 8, box.y + 3, Size.caption, colors.ink);
    text(font, option, centeredX(font, box, option, Size.section), box.y + 22, Size.section, colors.ink);
    text(font, "<", box.x + 9, box.y + 22, Size.value, colors.ink);
    text(font, ">", box.x + box.width - 20, box.y + 22, Size.value, colors.ink);
    hoverOutline(box);
}

pub fn choiceForward(box: rl.Rectangle, mouse: rl.Vector2) bool {
    return mouse.x >= box.x + box.width / 2;
}

pub const RowText = struct { label_x: f32, label_size: f32, value_inset: f32, value_y: f32 };

pub fn rowText(font: rl.Font, row: rl.Rectangle, label: [:0]const u8, value: [:0]const u8, style: RowText) void {
    text(font, label, row.x + style.label_x, row.y + 1, style.label_size, pen);
    textRight(font, value, row, style.value_inset, row.y + style.value_y, Size.body, pen);
}

pub fn valueAt(range: [3]f32, track: rl.Rectangle, x: f32) f32 {
    return @round(fromFraction(range[0], range[1], hud.trackFraction(track, x)) / range[2]) * range[2];
}

pub fn valueText(buf: []u8, step: f32, value: f32) [:0]const u8 {
    return (if (step >= 1) std.fmt.bufPrintZ(buf, "{d:.0}", .{value}) else std.fmt.bufPrintZ(buf, "{d:.2}", .{value})) catch unreachable;
}

pub fn fromFraction(lo: f32, hi: f32, t: f32) f32 {
    return lo + t * (hi - lo);
}

pub fn toFraction(lo: f32, hi: f32, value: f32) f32 {
    return std.math.clamp((value - lo) / (hi - lo), 0, 1);
}

pub fn knob(track: rl.Rectangle, t: f32) void {
    hud.rect(track.x + track.width * t - 3, track.y - 5, 6, track.height + 10, pen);
}

pub fn gauge(track: rl.Rectangle, t: f32, fill: rl.Color) void {
    rl.drawRectangleRec(track, rule);
    hud.rect(track.x, track.y, track.width * t, track.height, fill);
    knob(track, t);
}
