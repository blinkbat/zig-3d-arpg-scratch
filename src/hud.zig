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
const shadow = col(9, 12, 16, 197);

pub fn rect(x: f32, y: f32, w: f32, h: f32, c: rl.Color) void {
    rl.drawRectangleRec(.{ .x = x, .y = y, .width = w, .height = h }, c);
}
fn rule(x: f32, y: f32, end: f32, c: rl.Color) void {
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
fn bar(x: f32, y: f32, w: f32, h: f32, amount: f32, color: rl.Color) void {
    rect(x - 1, y - 1, w + 2, h + 2, ink);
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
        return fromPixels(v2(@floatFromInt(rl.getScreenWidth()), @floatFromInt(rl.getScreenHeight())));
    }
    pub fn toView(view: View, pixels: rl.Vector2) rl.Vector2 {
        return v2(pixels.x / view.scale, pixels.y / view.scale);
    }
    fn project(view: View, settings: *const Settings, camera: rl.Camera3D, world: rl.Vector3) rl.Vector2 {
        return view.toView(settings.curveProjection(rl.getWorldToScreen(world, camera), view.w * view.scale, view.h * view.scale));
    }
    pub fn begin() View {
        const view = screen();
        rl.beginMode2D(.{ .target = v2(0, 0), .offset = v2(0, 0), .rotation = 0, .zoom = view.scale });
        return view;
    }
};

const stamina_bar = rl.Rectangle{ .x = 25, .y = 44, .width = 150, .height = 7 };

const bloat = @import("bloat.zig");

// Health bar just above the body, lock marker on its middle.
fn markHeights(f: sim.Foe) struct { bar: f32, lock: f32 } {
    return switch (f.kind) {
        .pib => .{ .bar = 1.65, .lock = 0.85 },
        .slime, .slime_half, .slime_quarter => .{ .bar = 0.8 * f.tune().size + 0.4, .lock = 0.4 * f.tune().size },
        .bloat => .{ .bar = bloat.lift + 2.0 * bloat.scale, .lock = bloat.lift + 1.18 * bloat.scale },
    };
}

pub fn draw(font: rl.Font, g: *const sim.Game, pad: bool, camera: rl.Camera3D, settings: *const Settings) void {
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
        rl.drawRectangleLinesEx(.{ .x = sb.x - 1, .y = sb.y - 1, .width = sb.width + 2, .height = sb.height + 2 }, 2, amber);
        rl.drawRectangleRec(sb, col(234, 146, 74, @intFromFloat(80 * fade)));
    }
    var buf: [64]u8 = undefined;
    const fps = rl.getFPS();
    const perf = std.fmt.bufPrintZ(&buf, "{d} fps   {d:.1} ms", .{ fps, 1000 / @as(f32, @floatFromInt(@max(1, fps))) }) catch unreachable;
    right(font, perf, w - 20, 16, 15, 0, col(194, 190, 179, 200));
    const charges = std.fmt.bufPrintZ(&buf, "[{s}]  Flask   {d}", .{ bindings.heal.hint(pad), g.flasks }) catch unreachable;
    label(font, charges, 24, h - 44, 20, 0, ivory);
    const souls = std.fmt.bufPrintZ(&buf, "Souls   {d}", .{g.souls}) catch unreachable;
    right(font, souls, w - 25, h - 44, 20, 0, gild);
    if (g.state == .playing) {
        const prompt = std.fmt.bufPrintZ(&buf, "{s}   Pause", .{bindings.pause.hint(pad)}) catch unreachable;
        center(font, prompt, w / 2, h - 36, 16, 0.3, ivory);
    }

    if (g.state == .playing) {
        for (g.foes, 0..) |f, i| {
            const locked = g.target == i;
            const visibility = if (f.hp == 0) 0 else g.vision.visibility(g.pos, f.pos);
            if (visibility == 0 or (!locked and f.hp == f.max_hp and f.state != .stagger and f.state != .parried and f.state != .fallen)) continue;
            const marks = markHeights(f);
            const top = view.project(settings, camera, sim.v(f.pos.x, marks.bar, f.pos.z));
            const x = top.x - 19;
            const y = top.y;
            if (locked) {
                const center_pt = view.project(settings, camera, sim.v(f.pos.x, marks.lock, f.pos.z));
                rl.drawCircleGradient(@intFromFloat(@round(center_pt.x)), @intFromFloat(@round(center_pt.y)), 9,
                    rl.Color.white.fade(0.48 * visibility), rl.Color.white.fade(0));
                rl.drawCircleV(center_pt, 3.1, rl.Color.white.fade(visibility));
            }
            rect(x, y, 38, 4, ink.fade(visibility));
            rect(x + 1, y + 1, 36 * @as(f32, @floatFromInt(f.hp)) / @as(f32, @floatFromInt(f.max_hp)), 2, (if (f.state == .parried) gild else col(206, 100, 77, 255)).fade(visibility));
        }
        if (g.feedback_time > 0) {
            const s: [:0]const u8 = switch (g.feedback) {
                .parry => "PARRY",
                .riposte => "RIPOSTE",
                .break_guard => "GUARD BROKEN",
                else => "",
            };
            if (s.len > 0) {
                const p = view.project(settings, camera, sim.v(g.pos.x, 2.5, g.pos.z));
                center(font, s, p.x, p.y - 10, 20, 2, gild);
            }
        }
    }
    if (g.state != .playing) {
        rect(0, h / 2 - 58, w, 116, col(16, 17, 19, 224));
        const died = g.state == .dead;
        center(font, if (died) "YOU DIED" else "COURT CLEARED", w / 2, h / 2 - 45, 54, 5, if (died) col(205, 83, 65, 255) else gild);
        const retry = std.fmt.bufPrintZ(&buf, "{s}   /   Fight again", .{bindings.restart.hint(pad)}) catch unreachable;
        center(font, retry, w / 2, h / 2 + 18, 20, 0.5, ivory);
    }
}

pub fn backButton(w: f32, h: f32) rl.Rectangle {
    return .{ .x = w / 2 + 42, .y = h / 2 + 171, .width = 170, .height = 34 };
}
pub fn controlsPanel(font: rl.Font, w: f32, h: f32, pad: bool, phase: f32) void {
    rect(0, 0, w, h, col(10, 13, 16, 154));
    const x = w / 2 - 239;
    const y = h / 2 - 221;
    rect(x, y, 478, 442, bronze);
    rect(x + 1, y + 1, 476, 440, ink);
    label(font, "Controls", x + 26, y + 15, 34, 0.4, ivory);
    rule(x + 26, y + 60, x + 452, bronze);
    var move_buf: [48]u8 = undefined;
    const move_hint = if (pad) std.fmt.bufPrintZ(&move_buf, "Left stick  /  Hold {s} to run", .{bindings.roll.hint(true)}) catch unreachable else "WASD / Arrows  /  Shift to run";
    bindingRow(font, x, y + 71, "Move", move_hint);
    bindingRow(font, x, y + 101, "Aim", if (pad) "Right stick" else "Point during mouse actions");
    for ([_]@import("controls.zig").Binding{ bindings.attack, bindings.heavy, bindings.guard, bindings.roll, bindings.heal, bindings.advance }, 0..) |b, i| {
        const row = y + 131 + @as(f32, @floatFromInt(i)) * 30;
        bindingRow(font, x, row, b.name, b.hint(pad));
    }
    rule(x + 26, y + 319, x + 452, bronze);
    bindingRow(font, x, y + 330, bindings.lock.name, bindings.lock.hint(pad));
    bindingRow(font, x, y + 358, "Switch target", if (pad) "Flick right stick / D-pad" else "Z / C or mouse wheel");
    const hour: u32 = @intFromFloat(@mod(phase * 24 + 6, 24));
    var buf: [24]u8 = undefined;
    label(font, std.fmt.bufPrintZ(&buf, "Hour   {d:0>2}", .{hour}) catch unreachable, x + 26, y + 401, 17, 0, gild);
    const back = backButton(w, h);
    rl.drawRectangleRec(back, col(46, 44, 41, 255));
    var back_buf: [24]u8 = undefined;
    const back_label = std.fmt.bufPrintZ(&back_buf, "{s}   /   {s}", .{ bindings.back.hint(pad), bindings.back.name }) catch unreachable;
    center(font, back_label, back.x + back.width / 2, back.y + 5, 19, 0, ivory);
}

fn bindingRow(font: rl.Font, x: f32, y: f32, name: [:0]const u8, hint: [:0]const u8) void {
    label(font, name, x + 26, y, 20, 0, ivory);
    right(font, hint, x + 452, y, 19, 0, gild);
}
