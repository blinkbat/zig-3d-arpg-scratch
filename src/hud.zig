const std = @import("std");
const rl = @import("raylib");
const sim = @import("game.zig");
const vision = @import("vision.zig");
const Settings = @import("retro.zig").Settings;
const controls = @import("controls.zig");
const bindings = controls.bindings;
const art = @import("hud_art.zig");
pub const init = art.init;
pub const deinit = art.deinit;
const v2 = rl.Vector2.init;
const col = rl.Color.init;
pub const ink = col(19, 21, 24, 247);
pub const bronze = art.bronze;
pub const gild = art.gild;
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
pub const View = struct {
    w: f32,
    h: f32,
    scale: f32,
    pub const reference_w: f32 = 1000;
    pub const reference_h: f32 = 720;
    pub const reference = v2(reference_w, reference_h);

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
        return view.toView(settings.projectWorld(world, camera, v2(view.w * view.scale, view.h * view.scale)));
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

const health_bar = rl.Rectangle.init(86, 24, 268, 15);
const stamina_bar = rl.Rectangle.init(86, 49, 232, 11);
const parchment = col(216, 205, 180, 255);
const blood = col(158, 36, 28, 255);
const endurance = col(112, 136, 58, 255);
const panel_fill = col(25, 22, 20, 225);
const option_gap = "   /   ";
const foe_bar = struct {
    const width: f32 = 54;
    const height: f32 = 5;
    const border: f32 = 1;
};

fn meter(r: rl.Rectangle, fraction: f32, color: rl.Color, chip: f32) void {
    rl.drawRectangleRec(outset(r, 4), panel_fill);
    const end = r.width * std.math.clamp(fraction, 0, 1);
    if (chip * r.width > end) rect(r.x + end, r.y, chip * r.width - end, r.height, col(180, 98, 58, 226));
    rect(r.x, r.y, end, r.height, color);
    rect(r.x, r.y + r.height * 0.70, end, r.height * 0.30, rl.colorLerp(color, .black, 0.35));
    rect(r.x, r.y, end, 1, rl.colorLerp(color, .white, 0.30));
    if (end >= 2 and end < r.width) rect(r.x + end - 2, r.y, 2, r.height, withAlpha(parchment, 100));
    rl.drawRectangleLinesEx(outset(r, 4), 1, bronze);
}

const Chip = struct {
    game: ?*const sim.Game = null,
    time: f32 = 0,
    last: f32 = 0,
    value: f32 = 0,
    hold_until: f32 = 0,

    fn update(c: *Chip, g: *const sim.Game, hp: f32) f32 {
        if (c.game != g or g.time < c.time or hp > c.last) {
            c.* = .{ .game = g, .time = g.time, .last = hp, .value = hp };
        }
        if (hp < c.last) c.hold_until = g.time + 0.42;
        c.value = @max(hp, c.value - 0.55 * @max(0, g.time - @max(c.time, c.hold_until)));
        c.last = hp;
        c.time = g.time;
        return c.value;
    }
};
var health_chip = Chip{};

test "lost health holds for 0.42 seconds and resets on healing or restart" {
    var game: sim.Game = undefined;
    game.time = 1;
    var chip = Chip{};
    try std.testing.expectEqual(@as(f32, 1), chip.update(&game, 1));
    game.time = 2;
    try std.testing.expectEqual(@as(f32, 1), chip.update(&game, 0.5));
    game.time = 2.42;
    try std.testing.expectEqual(@as(f32, 1), chip.update(&game, 0.5));
    game.time += 0.2;
    try std.testing.expectApproxEqAbs(@as(f32, 0.89), chip.update(&game, 0.5), 0.0001);
    try std.testing.expectEqual(@as(f32, 0.7), chip.update(&game, 0.7));
    game.time = 0;
    try std.testing.expectEqual(@as(f32, 0.4), chip.update(&game, 0.4));
}

fn dayDial(phase: f32) void {
    const c = v2(51, 42);
    const hour = vision.hourOf(phase);
    const day = hour >= 6 and hour < 18;
    const sky = if (day) col(93, 126, 161, 245) else col(31, 40, 64, 245);
    rl.drawCircleV(c, 23, panel_fill);
    rl.drawCircleV(c, 21, col(39, 33, 27, 244));
    rl.drawCircleSector(c, 21, 180, 360, 32, sky);
    rl.drawLineEx(v2(c.x - 21, c.y), v2(c.x + 21, c.y), 1, bronze);
    rl.drawCircleLinesV(c, 21, gild);
    const angle = std.math.pi * (1 - @mod(hour - 6, 12) / 12);
    const at = v2(c.x + 15.5 * @cos(angle), c.y - 15.5 * @sin(angle));
    const light = if (day) col(244, 206, 118, 255) else col(206, 216, 234, 255);
    rl.drawCircleV(at, 6.5, withAlpha(light, 70));
    rl.drawCircleV(at, 3.6, light);
    if (!day) rl.drawCircleV(v2(at.x + 2.2, at.y - 1.4), 2.9, sky);
    const minutes: u32 = @intFromFloat(hour * 60);
    var buf: [8]u8 = undefined;
    const clock = std.fmt.bufPrintZ(&buf, "{d:0>2}:{d:0>2}", .{minutes / 60, minutes % 60}) catch unreachable;
    art.engraved(art.data, clock, c.x, c.y + 22, 16, 0, parchment);
}

fn equipment(font: rl.Font, g: *const sim.Game, pad: bool, h: f32) void {
    const size = art.equipmentSize();
    const y = h - 26 - size.y;
    for ([_]art.Icon{.shield, .sword, if (g.flasks > 0) .flask else .spent_flask}, [_]f32{30, 186, 108}, [_]f32{y - size.y, y - size.y, y}) |icon, x, top| {
        const r = rl.Rectangle.init(x, top, size.x, size.y);
        const flask = icon == .flask or icon == .spent_flask;
        rl.drawRectangleRec(r, panel_fill);
        art.icon(icon, x + size.x / 2, top + (if (flask) size.y / 3 else size.y / 2), 32);
        art.frame(r.x + r.width / 2, r.y + r.height / 2, true);
        if (flask) {
            var buf: [4]u8 = undefined;
            const count = std.fmt.bufPrintZ(&buf, "{d}", .{g.flasks}) catch unreachable;
            art.engraved(font, bindings.heal.hint(pad), x + 16, top + size.y - 24, 18, 0, parchment);
            art.engraved(art.data, count, x + 50, top + size.y - 26, 21, 0, if (g.flasks == 0) dim else ivory);
        }
    }
}

fn itemIcon(item: sim.Item) art.Icon {
    return switch (item) {
        .cracked_soul => .soul,
        .flask => .flask,
    };
}

fn itemGain(item: sim.Item) [:0]const u8 {
    return switch (item) {
        .cracked_soul => std.fmt.comptimePrint("+{d} souls", .{sim.cracked_soul_value}),
        .flask => "+1 flask",
    };
}

fn acquiredBanner(font: rl.Font, item: sim.Item, w: f32, h: f32) void {
    const r = rl.Rectangle.init(w / 2 - 190, h - 222, 380, 74);
    rl.drawRectangleRec(r, panel_fill);
    art.icon(itemIcon(item), r.x + 44, r.y + r.height / 2, 62);
    const text_x = r.x + 84 + (r.width - 100) / 2;
    art.engraved(font, item.name(), text_x, r.y + 11, 28, 0.6, ivory);
    art.engraved(art.data, itemGain(item), text_x, r.y + 44, 18, 0, parchment);
    art.frame(r.x + 44, r.y + r.height / 2, true);
}

fn playtestHint(comptime pad: bool) [:0]const u8 {
    return comptime "Playtest   " ++ bindings.pause.hint(pad) ++ " returns to the editor";
}

fn markHeights(f: sim.Foe) @import("paper.zig").Marks {
    return switch (f.family()) {
        .pib => @import("pib.zig").marks,
        .slime => @import("slime.zig").marks(f.tune().size),
        .bloat => @import("bloat.zig").marks,
        .golem => @import("golem.zig").marks,
    };
}

pub fn draw(font: rl.Font, g: *const sim.Game, phase: f32, pad: bool, camera: rl.Camera3D, settings: *const Settings, foe_visibility: *const [sim.foe_slots]f32, context: enum { play, playtest }, area: *@import("arena.zig").Arena) void {
    const pixels = @import("render_target.zig").windowPixels();
    const view = View{ .w = pixels.x, .h = pixels.y, .scale = 1 };
    _ = view.enter();
    defer rl.endMode2D();
    const w = view.w;
    const h = view.h;
    dayDial(phase);
    const hp = @as(f32, @floatFromInt(g.hp)) / @as(f32, sim.max_hp);
    meter(health_bar, hp, if (g.poisoned()) col(118, 166, 84, 255) else blood, health_chip.update(g, hp));
    const sb = stamina_bar;
    meter(sb, g.stamina / sim.max_stamina, endurance, 0);
    if (g.stamina_flash > 0) {
        const fade = std.math.clamp(g.stamina_flash / sim.stamina_flash_time, 0, 1);
        const amber = col(246, 179, 92, @intFromFloat(235 * fade));
        rl.drawRectangleLinesEx(outset(sb, 1), 2, amber);
        rl.drawRectangleRec(sb, col(234, 146, 74, @intFromFloat(80 * fade)));
    }
    var buf: [64]u8 = undefined;
    const fps = rl.getFPS();
    const perf = std.fmt.bufPrintZ(&buf, "{d} fps   {d:.1} ms", .{ fps, 1000 / @as(f32, @floatFromInt(@max(1, fps))) }) catch unreachable;
    right(art.data, perf, w - 30, 18, 16, 0, parchment);
    equipment(font, g, pad, h);
    const purse = rl.Rectangle.init(w - 152, h - 58, 122, 32);
    rl.drawRectangleRec(purse, panel_fill);
    art.frame(purse.x + 26, purse.y + 16, false);
    art.icon(.soul, purse.x + 26, purse.y + 16, 32);
    const souls = std.fmt.bufPrintZ(&buf, "{d}", .{g.souls}) catch unreachable;
    art.engraved(art.data, souls, purse.x + purse.width - 12 - width(art.data, souls, 21, 0) / 2, purse.y + 4, 21, 0, parchment);
    if (g.state == .playing and g.poisoned()) {
        const gas = g.gassed > 0;
        const fraction = if (gas) 1 else g.poison / sim.tuning(.slime).poison.?.duration;
        meter(rl.Rectangle.init(w / 2 - 72, h - 62, 144, 7), fraction, col(118, 151, 83, 255), 0);
        art.engraved(font, if (gas) "Poison gas" else "Poison", w / 2, h - 87, 19, 0.5, parchment);
    }
    if (context == .playtest or g.state == .playing) {
        const hint = switch (context) {
            .play => bindings.pause.prompt("   ", pad),
            .playtest => controls.byPad(pad, playtestHint),
        };
        art.engraved(font, hint, w / 2, h - 39, 19, 0.3, parchment);
    }

    if (g.state == .playing) {
        if (g.reachable(area)) |reach| {
            const action = switch (reach) {
                .item => "Pick up " ++ comptime sim.Item.cracked_soul.name(),
                .chest => "Open Chest",
            };
            art.engraved(font, std.fmt.bufPrintZ(&buf, "{s}   {s}", .{ bindings.interact.hint(pad), action }) catch unreachable, w / 2, h - 119, 23, 0.5, ivory);
        }
        if (g.notice()) |n| acquiredBanner(font, n.item, w, h);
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
            const filled = (foe_bar.width - 2 * b) * @as(f32, @floatFromInt(f.hp)) / @as(f32, @floatFromInt(f.max_hp));
            rect(x + b, y + b, filled, foe_bar.height - 2 * b, blood.fade(visibility));
            rect(x + b, y + b, filled, 1, col(204, 66, 52, 255).fade(visibility));
            if (f.state == .parried) rl.drawRectangleLinesEx(rl.Rectangle.init(x, y, foe_bar.width, foe_bar.height), 1, gild.fade(visibility));
        }
        if (g.feedback_time > 0) if (g.feedback.banner()) |s| {
            const p = view.project(settings, camera, sim.v(g.pos.x, g.pos.y + 2.5, g.pos.z));
            art.engraved(font, s, p.x, p.y - 10, 22, 2, gild);
        };
    }
    if (g.state == .dead) {
        rect(0, h / 2 - 58, w, 116, col(16, 17, 19, 224));
        art.engraved(font, "YOU DIED", w / 2, h / 2 - 50, 64, 5, col(205, 83, 65, 255));
        center(font, bindings.restart.prompt(option_gap, pad), w / 2, h / 2 + 18, 20, 0.5, ivory);
    }
}

const panel_inset: f32 = 26;
const rule_gap: f32 = 11;
const row_step: f32 = 30;
const listed = [_]@import("controls.zig").Binding{ bindings.attack, bindings.heavy, bindings.guard, bindings.parry, bindings.roll, bindings.heal, bindings.interact, bindings.advance };
const title_height: f32 = 60;
fn moveHint(pad: bool) [:0]const u8 {
    return bindings.move.hint(pad);
}
fn aimHint(pad: bool) [:0]const u8 {
    return if (pad) "Right stick" else "Point during mouse actions";
}
const unlisted = [_]struct { name: [:0]const u8, hint: *const fn (bool) [:0]const u8 }{
    .{ .name = "Move", .hint = moveHint },
    .{ .name = "Aim", .hint = aimHint },
};
const list_gap: f32 = 8;
const lock_step: f32 = 28;
const hour_step: f32 = 43;
const footer_height: f32 = 41;
const controls_size = v2(478, title_height + rule_gap + (unlisted.len + listed.len) * row_step + list_gap + rule_gap + lock_step + hour_step + footer_height);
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
    var row: f32 = title_height;
    rule(x + panel_inset, y + row, x + panel_right, bronze);
    row += rule_gap;
    for (unlisted) |u| {
        bindingRow(font, x, y + row, u.name, u.hint(pad));
        row += row_step;
    }
    for (listed) |b| {
        bindingRow(font, x, y + row, b.name, b.hint(pad));
        row += row_step;
    }
    row += list_gap;
    rule(x + panel_inset, y + row, x + panel_right, bronze);
    row += rule_gap;
    bindingRow(font, x, y + row, bindings.lock.name, bindings.lock.hint(pad));
    row += lock_step;
    bindingRow(font, x, y + row, "Switch target", bindings.target.hint(pad));
    row += hour_step;
    const hour: u32 = @intFromFloat(vision.hourOf(phase));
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
