const std = @import("std");
const rl = @import("raylib");
const sim = @import("game.zig");
const Settings = @import("retro.zig").Settings;
const bindings = @import("controls.zig").bindings;
const v2 = rl.Vector2.init;
const col = rl.Color.init;
pub const ink = col(19, 21, 24, 247);
pub const bronze = col(129, 105, 71, 255);
pub const gild = col(218, 186, 127, 255);
pub const ivory = col(242, 231, 208, 255);
pub const dim = col(194, 190, 179, 255);
pub const scrim = col(10, 13, 16, 154);

pub fn withAlpha(c: rl.Color, alpha: u8) rl.Color {
    return col(c.r, c.g, c.b, alpha);
}
const shadow = col(9, 12, 16, 197);

pub fn rect(x: f32, y: f32, w: f32, h: f32, c: rl.Color) void {
    rl.drawRectangleRec(.{ .x = x, .y = y, .width = w, .height = h }, c);
}
pub fn rule(x: f32, y: f32, end: f32, c: rl.Color) void {
    rect(x, y, end - x, 1, c);
}
pub fn label(font: rl.Font, s: [:0]const u8, x: f32, y: f32, size: f32, spacing: f32, c: rl.Color) void {
    rl.drawTextEx(font, s, v2(x + 1, y + 2), size, spacing, shadow);
    rl.drawTextEx(font, s, v2(x, y), size, spacing, c);
}
pub fn width(font: rl.Font, s: [:0]const u8, size: f32, spacing: f32) f32 {
    return rl.measureTextEx(font, s, size, spacing).x;
}
pub fn right(font: rl.Font, s: [:0]const u8, x: f32, y: f32, size: f32, spacing: f32, c: rl.Color) void {
    label(font, s, x - width(font, s, size, spacing), y, size, spacing, c);
}
pub fn center(font: rl.Font, s: [:0]const u8, x: f32, y: f32, size: f32, spacing: f32, c: rl.Color) void {
    label(font, s, x - width(font, s, size, spacing) * 0.5, y, size, spacing, c);
}
fn outset(r: rl.Rectangle, by: f32) rl.Rectangle {
    return .{ .x = r.x - by, .y = r.y - by, .width = r.width + 2 * by, .height = r.height + 2 * by };
}
pub fn framed(r: rl.Rectangle, border: rl.Color, fill: rl.Color, thickness: f32) void {
    rl.drawRectangleRec(r, border);
    rl.drawRectangleRec(outset(r, -thickness), fill);
}
pub fn trackFraction(track: rl.Rectangle, x: f32) f32 {
    return std.math.clamp((x - track.x) / track.width, 0, 1);
}
fn bar(x: f32, y: f32, w: f32, h: f32, amount: f32, color: rl.Color) void {
    rl.drawRectangleRec(outset(.{ .x = x, .y = y, .width = w, .height = h }, 1), ink);
    rect(x, y, w * std.math.clamp(amount, 0, 1), h, color);
}

pub const View = struct {
    w: f32,
    h: f32,
    scale: f32,
    pub const reference_w: f32 = 1000;
    pub const reference_h: f32 = 720;

    pub fn fromPixels(size: rl.Vector2) View {
        const scale = @min(@max(1, size.y) / reference_h, @max(1, size.x) / reference_w);
        return .{ .w = size.x / scale, .h = size.y / scale, .scale = scale };
    }
    pub fn screen() View {
        return fromPixels(@import("render_target.zig").windowPixels());
    }
    pub fn toView(view: View, pixels: rl.Vector2) rl.Vector2 {
        return v2(pixels.x / view.scale, pixels.y / view.scale);
    }
    fn project(view: View, settings: *const Settings, camera: rl.Camera3D, world: rl.Vector3) rl.Vector2 {
        return view.toView(settings.curveProjection(rl.getWorldToScreen(world, camera), view.w * view.scale, view.h * view.scale));
    }
    // The same screen drawn at `k` times the size: fewer view units across, each one more pixels.
    pub fn zoomed(view: View, k: f32) View {
        return .{ .w = view.w / k, .h = view.h / k, .scale = view.scale * k };
    }
    pub fn enter(view: View) View {
        rl.beginMode2D(.{ .target = v2(0, 0), .offset = v2(0, 0), .rotation = 0, .zoom = view.scale });
        return view;
    }
    pub fn begin() View {
        return screen().enter();
    }
};

const stamina_bar = rl.Rectangle{ .x = 25, .y = 44, .width = 150, .height = 7 };
const option_gap = "   /   ";
const foe_bar = struct {
    const width: f32 = 38;
    const height: f32 = 4;
    const border: f32 = 1;
};

fn markHeights(f: sim.Foe) @import("paper.zig").Marks {
    return switch (f.family()) {
        .pib => @import("pib.zig").marks,
        .slime => @import("slime.zig").marks(f.tune().size),
        .bloat => @import("bloat.zig").marks,
        .golem => @import("golem.zig").marks,
    };
}

pub fn draw(font: rl.Font, g: *const sim.Game, pad: bool, camera: rl.Camera3D, settings: *const Settings, foe_visibility: *const [sim.foe_slots]f32) void {
    const view = View.begin();
    defer rl.endMode2D();
    const w = view.w;
    const h = view.h;
    bar(25, 27, 194, 10, @as(f32, @floatFromInt(g.hp)) / @as(f32, sim.max_hp), if (g.poisoned()) col(118, 166, 84, 255) else col(179, 72, 66, 255));
    const sb = stamina_bar;
    bar(sb.x, sb.y, sb.width, sb.height, g.stamina / sim.max_stamina, col(124, 152, 104, 255));
    if (g.stamina_flash > 0) {
        const fade = std.math.clamp(g.stamina_flash / sim.stamina_flash_time, 0, 1);
        const amber = col(246, 179, 92, @intFromFloat(235 * fade));
        rl.drawRectangleLinesEx(outset(sb, 1), 2, amber);
        rl.drawRectangleRec(sb, col(234, 146, 74, @intFromFloat(80 * fade)));
    }
    var buf: [64]u8 = undefined;
    const fps = rl.getFPS();
    const perf = std.fmt.bufPrintZ(&buf, "{d} fps   {d:.1} ms", .{ fps, 1000 / @as(f32, @floatFromInt(@max(1, fps))) }) catch unreachable;
    right(font, perf, w - 20, 16, 15, 0, withAlpha(dim, 200));
    const charges = std.fmt.bufPrintZ(&buf, "[{s}]  Flask   {d}", .{ bindings.heal.hint(pad), g.flasks }) catch unreachable;
    label(font, charges, 24, h - 44, 20, 0, ivory);
    const souls = std.fmt.bufPrintZ(&buf, "Souls   {d}", .{g.souls}) catch unreachable;
    right(font, souls, w - 25, h - 44, 20, 0, gild);
    if (g.state == .playing) {
        center(font, bindings.pause.prompt("   ", pad), w / 2, h - 36, 16, 0.3, ivory);
    }

    if (g.state == .playing) {
        for (g.foes, foe_visibility, 0..) |f, visibility, i| {
            const locked = g.target == i;
            if (visibility == 0 or (!locked and f.hp == f.max_hp and !f.state.disrupted())) continue;
            const marks = markHeights(f);
            const top = view.project(settings, camera, sim.v(f.pos.x, f.pos.y + marks.bar, f.pos.z));
            const x = top.x - foe_bar.width / 2;
            const y = top.y;
            if (locked) {
                const center_pt = view.project(settings, camera, sim.v(f.pos.x, f.pos.y + marks.lock, f.pos.z));
                rl.drawCircleGradient(@intFromFloat(@round(center_pt.x)), @intFromFloat(@round(center_pt.y)), 9,
                    rl.Color.white.fade(0.48 * visibility), rl.Color.white.fade(0));
                rl.drawCircleV(center_pt, 3.1, rl.Color.white.fade(visibility));
            }
            const b = foe_bar.border;
            rect(x, y, foe_bar.width, foe_bar.height, ink.fade(visibility));
            rect(x + b, y + b, (foe_bar.width - 2 * b) * @as(f32, @floatFromInt(f.hp)) / @as(f32, @floatFromInt(f.max_hp)), foe_bar.height - 2 * b, (if (f.state == .parried) gild else col(206, 100, 77, 255)).fade(visibility));
        }
        if (g.feedback_time > 0) if (g.feedback.banner()) |s| {
            const p = view.project(settings, camera, sim.v(g.pos.x, g.pos.y + 2.5, g.pos.z));
            center(font, s, p.x, p.y - 10, 20, 2, gild);
        };
    }
    if (g.state == .dead) {
        rect(0, h / 2 - 58, w, 116, col(16, 17, 19, 224));
        center(font, "YOU DIED", w / 2, h / 2 - 45, 54, 5, col(205, 83, 65, 255));
        center(font, bindings.restart.prompt(option_gap, pad), w / 2, h / 2 + 18, 20, 0.5, ivory);
    }
}

const panel_inset: f32 = 26;
const rule_gap: f32 = 11;
const row_step: f32 = 30;
const listed = [_]@import("controls.zig").Binding{ bindings.attack, bindings.heavy, bindings.guard, bindings.parry, bindings.roll, bindings.heal, bindings.advance };
const controls_size = v2(478, 262 + listed.len * row_step);
const panel_right = controls_size.x - panel_inset;

pub fn backButton(w: f32, h: f32) rl.Rectangle {
    const size = v2(170, 34);
    return .{ .x = (w + controls_size.x) / 2 - panel_inset - 1 - size.x, .y = (h + controls_size.y) / 2 - 16 - size.y, .width = size.x, .height = size.y };
}
pub fn controlsPanel(font: rl.Font, w: f32, h: f32, pad: bool, phase: f32) void {
    rect(0, 0, w, h, scrim);
    const x = (w - controls_size.x) / 2;
    const y = (h - controls_size.y) / 2;
    framed(.{ .x = x, .y = y, .width = controls_size.x, .height = controls_size.y }, bronze, ink, 1);
    label(font, "Controls", x + panel_inset, y + 15, 34, 0.4, ivory);
    var row: f32 = 60;
    rule(x + panel_inset, y + row, x + panel_right, bronze);
    row += rule_gap;
    bindingRow(font, x, y + row, "Move", bindings.move.hint(pad));
    row += row_step;
    bindingRow(font, x, y + row, "Aim", if (pad) "Right stick" else "Point during mouse actions");
    row += row_step;
    for (listed) |b| {
        bindingRow(font, x, y + row, b.name, b.hint(pad));
        row += row_step;
    }
    row += 8;
    rule(x + panel_inset, y + row, x + panel_right, bronze);
    row += rule_gap;
    bindingRow(font, x, y + row, bindings.lock.name, bindings.lock.hint(pad));
    row += 28;
    bindingRow(font, x, y + row, "Switch target", bindings.target.hint(pad));
    row += 43;
    const hour: u32 = @intFromFloat(@mod(phase * 24 + 6, 24));
    var buf: [24]u8 = undefined;
    label(font, std.fmt.bufPrintZ(&buf, "Hour   {d:0>2}", .{hour}) catch unreachable, x + panel_inset, y + row, 17, 0, gild);
    const back = backButton(w, h);
    rl.drawRectangleRec(back, col(46, 44, 41, 255));
    center(font, bindings.back.prompt(option_gap, pad), back.x + back.width / 2, back.y + 5, 19, 0, ivory);
}

fn bindingRow(font: rl.Font, x: f32, y: f32, name: [:0]const u8, hint: [:0]const u8) void {
    label(font, name, x + panel_inset, y, 20, 0, ivory);
    right(font, hint, x + panel_right, y, 19, 0, gild);
}
