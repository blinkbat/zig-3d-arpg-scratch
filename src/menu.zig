const std = @import("std");
const rl = @import("raylib");
const hud = @import("hud.zig");
const controls = @import("controls.zig");
const MenuInput = controls.MenuInput;
const bindings = controls.bindings;
const retro = @import("retro.zig");
const Filter = retro.Filter;

pub const Screen = enum { title, playing, paused, controls, filters, map };
pub const Row = enum { start, filter, controls, editor, quit };
const rows = std.enums.values(Row);
const v2 = rl.Vector2.init;

const wardrobe = @import("wardrobe.zig");
const cycle = controls.cycle;

const effects = std.enums.values(retro.Effect);
const presets = [_]Filter{ .ps1, .crt, .vhs, .game_boy, .default };
// `.original` is the panel's All Off row; `.pixel` is reached only from the title row's arrows.
const unlisted_presets = [_]Filter{ .original, .pixel };

test "every filter is a panel preset or deliberately unlisted" {
    for (std.enums.values(Filter)) |f| {
        const listed = std.mem.indexOfScalar(Filter, &presets, f) != null;
        const unlisted = std.mem.indexOfScalar(Filter, &unlisted_presets, f) != null;
        try std.testing.expect(listed != unlisted);
    }
}
const reset_row = effects.len + presets.len;
const off_row = reset_row + 1;
const back_row = off_row + 1;
const filter_rows = back_row + 1;
const repeat_delay = controls.repeat_delay;
const coarse_step: f32 = 0.10;
const fine_step: f32 = 0.01;
const Repeat = controls.Repeat;

const FilterEntry = union(enum) { effect: retro.Effect, preset: Filter, reset, off, close };

const PresetArrows = struct {
    previous_inset: f32,
    next_inset: f32,
    previous_padding: f32,
    previous_width: f32,
    next_padding: f32,

    fn previousStart(a: PresetArrows, right: f32) f32 {
        return right - a.previous_inset - a.previous_padding;
    }

    fn previousHit(a: PresetArrows, right: f32, x: f32) bool {
        const start = a.previousStart(right);
        return x >= start and x < start + a.previous_width;
    }

    fn nextHit(a: PresetArrows, right: f32, x: f32) bool {
        return x >= right - a.next_inset - a.next_padding;
    }
};

const title_scrim = rl.Color.init(11, 16, 19, 99);
const filters_scrim = rl.Color.init(10, 9, 8, 120);
const filters_fill = rl.Color.init(24, 22, 21, 250);
const filters_ink = rl.Color.init(188, 177, 155, 255);

const FilterPanel = struct {
    x: f32,
    y: f32,
    const width = 620;
    const rule_inset = 35;
    const row_pitch = @min(26, @divFloor(@as(comptime_int, hud.View.reference_h) - 122, filter_rows));
    const height = 98 + row_pitch * filter_rows;
    fn init(view: hud.View) FilterPanel {
        return .{ .x = (view.w - width) / 2, .y = (view.h - height) / 2 };
    }
    fn row(p: FilterPanel, i: usize) rl.Rectangle {
        return .{ .x = p.x + 22, .y = p.y + 59 + row_pitch * @as(f32, @floatFromInt(i)), .width = width - 44, .height = row_pitch - 1 };
    }
    fn track(p: FilterPanel, i: usize) rl.Rectangle {
        const b = p.row(i);
        return .{ .x = p.x + width - 174, .y = b.y, .width = 130, .height = b.height };
    }
    fn effect(i: usize) ?retro.Effect {
        return if (i < effects.len) effects[i] else null;
    }
    fn entry(i: usize) FilterEntry {
        if (effect(i)) |e| return .{ .effect = e };
        if (i < reset_row) return .{ .preset = presets[i - effects.len] };
        if (i == reset_row) return .reset;
        if (i == off_row) return .off;
        return .close;
    }
};

const Layout = struct {
    x: f32,
    y: f32,
    const width = 342;
    const inset = 29;
    const arrows = PresetArrows{ .previous_inset = 132, .next_inset = 23, .previous_padding = 9, .previous_width = 33, .next_padding = 8 };
    const rows_top = 91;
    const row_pitch = 49;
    const height = rows_top + rows.len * row_pitch + 63;
    fn init(view: hud.View) Layout {
        return .{ .x = 54, .y = (view.h - height) / 2 };
    }
    fn row(l: Layout, r: Row) rl.Rectangle {
        const i: f32 = @floatFromInt(@intFromEnum(r));
        return .{ .x = l.x + 19, .y = l.y + rows_top + i * row_pitch, .width = width - 38, .height = 44 };
    }
};

pub const State = struct {
    screen: Screen = .title,
    filter: retro.Settings = retro.Settings.fromPreset(.default),
    selected: Row = .start,
    return_to: Screen = .title,
    filters_from: Screen = .title,
    map_from: Screen = .title,
    looks: wardrobe.Looks = .{},
    filter_row: usize = 0,
    drag: ?usize = null,
    vertical: Repeat = .{},
    dial_dir: i8 = 0,
    dial_held: f32 = 0,

    pub fn cancelInteraction(s: *State) void {
        s.drag = null;
        s.vertical = .{};
        s.resetDial();
    }

    fn resetDial(s: *State) void {
        s.dial_dir = 0;
        s.dial_held = 0;
    }

    fn showControls(s: *State) void {
        s.return_to = s.screen;
        s.screen = .controls;
    }

    pub fn update(s: *State, input: MenuInput, pad: bool, pointer: rl.Vector2, size: rl.Vector2, dt: f32) bool {
        if (s.screen == .map) return false;
        if (s.screen == .playing) {
            if (input.help) {
                s.showControls();
            } else if (input.pause) {
                s.screen = .paused;
                s.selected = .start;
            }
            return false;
        }

        const view = hud.View.fromPixels(size);
        const mouse = view.toView(pointer);
        if (s.screen == .controls) {
            const click_back = input.mouse_pressed and rl.checkCollisionPointRec(mouse, hud.backButton(view.w, view.h));
            if (input.back or input.pause or input.help or click_back) s.screen = s.return_to;
            return false;
        }
        if (input.help) {
            s.cancelInteraction();
            s.showControls();
            return false;
        }
        if (s.screen == .filters) {
            s.updateFilters(input, pad, mouse, view, dt);
            return false;
        }
        if (s.screen == .paused and (input.back or input.pause)) {
            s.screen = .playing;
            return false;
        }

        const layout = Layout.init(view);
        var clicked = false;
        if ((!pad and input.mouse_moved) or input.mouse_pressed) {
            for (rows) |r| {
                if (!rl.checkCollisionPointRec(mouse, layout.row(r))) continue;
                s.selected = r;
                clicked = input.mouse_pressed;
                break;
            }
        }
        if (!clicked and (input.down != input.up)) s.selected = cycle(Row, s.selected, input.down);
        if (s.selected == .filter and !clicked and (input.left != input.right)) {
            s.filter.selectPreset(cycle(Filter, s.filter.preset, input.right));
            return false;
        }
        if (!input.confirm and !clicked) return false;
        switch (s.selected) {
            .start => s.screen = .playing,
            .controls => s.showControls(),
            .editor => {
                s.map_from = s.screen;
                s.screen = .map;
                s.cancelInteraction();
            },
            .quit => return true,
            .filter => {
                const row = layout.row(.filter);
                const right = row.x + row.width;
                const left_arrow = clicked and Layout.arrows.previousHit(right, mouse.x);
                const right_arrow = clicked and Layout.arrows.nextHit(right, mouse.x);
                if (left_arrow or right_arrow) {
                    s.filter.selectPreset(cycle(Filter, s.filter.preset, right_arrow));
                } else {
                    s.filters_from = s.screen;
                    s.screen = .filters;
                    s.filter_row = 0;
                    s.cancelInteraction();
                }
            },
        }
        return false;
    }

    fn updateFilters(s: *State, input: MenuInput, pad: bool, mouse: rl.Vector2, view: hud.View, dt: f32) void {
        if (input.back or input.pause) {
            s.screen = s.filters_from;
            s.cancelInteraction();
            return;
        }
        const p = FilterPanel.init(view);
        if (!input.mouse_down and !input.mouse_pressed and !input.mouse_released) s.drag = null;
        var clicked = false;
        if (s.drag == null and ((!pad and input.mouse_moved) or input.mouse_pressed)) {
            for (0..filter_rows) |i| {
                if (!rl.checkCollisionPointRec(mouse, p.row(i))) continue;
                if (i != s.filter_row) s.resetDial();
                s.filter_row = i;
                clicked = input.mouse_pressed;
                if (clicked and FilterPanel.effect(i) != null and rl.checkCollisionPointRec(mouse, p.track(i))) s.drag = i;
                break;
            }
        }
        if (s.drag) |i| {
            const track = p.track(i);
            s.filter.set(effects[i], hud.trackFraction(track, mouse.x));
            if (input.mouse_released) s.drag = null;
            return;
        }
        const vertical = s.vertical.step(input.up, input.down, input.up_held, input.down_held, dt);
        if (vertical != 0) {
            s.filter_row = controls.wrapStep(s.filter_row, filter_rows, vertical > 0);
            s.resetDial();
        }
        const press = controls.axisStep(input.right, input.left);
        const held = controls.axisStep(input.right_held, input.left_held);
        const entry = FilterPanel.entry(s.filter_row);
        if (entry == .effect) {
            const e = entry.effect;
            var delta: f32 = 0;
            if (press != 0) {
                s.dial_dir = press;
                s.dial_held = 0;
                delta = @as(f32, @floatFromInt(press)) * (if (input.coarse) coarse_step else fine_step);
            } else if (held != 0 and held == s.dial_dir) {
                const before = s.dial_held;
                s.dial_held += dt;
                delta = @as(f32, @floatFromInt(held)) * 0.25 * (@max(0, s.dial_held - repeat_delay) - @max(0, before - repeat_delay));
            } else {
                s.resetDial();
            }
            if (delta != 0) s.filter.set(e, s.filter.value(e) + delta);
            return;
        }
        if (!clicked and !input.confirm) return;
        switch (entry) {
            .effect => unreachable,
            .preset => |preset| s.filter.selectPreset(preset),
            .reset => s.filter.selectPreset(.default),
            .off => s.filter.selectPreset(.original),
            .close => {
                s.screen = s.filters_from;
                s.cancelInteraction();
            },
        }
    }

    pub fn draw(s: *const State, font: rl.Font, pad: bool, phase: f32) void {
        if (s.screen == .playing or s.screen == .map) return;
        const view = hud.View.begin();
        defer rl.endMode2D();
        if (s.screen == .controls) {
            hud.controlsPanel(font, view.w, view.h, pad, phase);
            return;
        }
        if (s.screen == .filters) {
            s.drawFilters(font, view, pad);
            return;
        }

        const box = Layout.init(view);
        hud.rect(0, 0, view.w, view.h, title_scrim);
        hud.rect(box.x, box.y, Layout.width, Layout.height, hud.ink);
        hud.label(font, if (s.screen == .title) @import("world.zig").app_name else "Paused", box.x + Layout.inset, box.y + 20, 43, 0, hud.ivory);
        hud.rule(box.x + Layout.inset, box.y + 76, box.x + Layout.width - Layout.inset, hud.bronze);
        for (rows) |r| {
            const bounds = box.row(r);
            const selected = r == s.selected;
            if (selected) {
                rl.drawRectangleRec(bounds, rl.Color.init(51, 49, 43, 255));
                hud.rect(bounds.x, bounds.y, 3, bounds.height, hud.gild);
            }
            const text: [:0]const u8 = switch (r) {
                .start => if (s.screen == .title) "Play" else "Resume",
                .filter => "Retro Filters",
                .controls => "Controls",
                .editor => "Editor",
                .quit => "Quit",
            };
            hud.label(font, text, bounds.x + 13, bounds.y + 7, 26, 0, if (selected) hud.ivory else hud.dim);
            if (r == .filter) {
                const right = bounds.x + bounds.width;
                hud.label(font, "<", right - Layout.arrows.previous_inset, bounds.y + 11, 19, 0, hud.gild);
                hud.right(font, s.filter.preset.displayName(), right - 38, bounds.y + 9, 22, 0, hud.gild);
                hud.label(font, ">", right - Layout.arrows.next_inset, bounds.y + 11, 19, 0, hud.gild);
            }
        }
        hud.label(font, if (pad) titleHint(true) else titleHint(false), box.x + Layout.inset, box.y + Layout.height - 40, 17, 0, hud.gild);
    }

    fn titleHint(comptime pad: bool) [:0]const u8 {
        return comptime (if (pad) "D-pad" else "Arrows") ++ "   Move     " ++ bindings.confirm.hint(pad) ++ "   Select";
    }

    fn filterHint(comptime pad: bool) [:0]const u8 {
        return comptime (if (pad) "D-pad" else "Left / Right") ++ "   Adjust      " ++ bindings.coarse.hint(pad) ++ std.fmt.comptimePrint("   {d}% steps      ", .{@as(u32, @intFromFloat(@round(coarse_step * 100)))}) ++ bindings.back.hint(pad) ++ "   Close";
    }




    fn drawFilters(s: *const State, font: rl.Font, view: hud.View, pad: bool) void {
        const p = FilterPanel.init(view);
        const width = FilterPanel.width;
        const height = FilterPanel.height;
        hud.rect(0, 0, view.w, view.h, filters_scrim);
        hud.framed(.{ .x = p.x - 2, .y = p.y - 2, .width = width + 4, .height = height + 4 }, hud.bronze, filters_fill, 2);
        rl.drawRectangleLinesEx(.{ .x = p.x + 5, .y = p.y + 5, .width = width - 10, .height = height - 10 }, 1, rl.Color.init(86, 70, 51, 255));
        hud.center(font, "Retro Filters", p.x + width / 2, p.y + 12, 32, 0.7, hud.ivory);
        const rule_inset = FilterPanel.rule_inset;
        hud.rule(p.x + rule_inset, p.y + 50, p.x + width - rule_inset, hud.bronze);
        for (0..filter_rows) |i| {
            const b = p.row(i);
            const selected = i == s.filter_row;
            if (selected) {
                rl.drawRectangleRec(b, rl.Color.init(64, 53, 36, 245));
                hud.rule(b.x, b.y, b.x + b.width, hud.bronze);
                hud.rule(b.x, b.y + b.height - 1, b.x + b.width, hud.bronze);
                hud.label(font, ">", b.x + 4, b.y + 1, 19, 0, hud.gild);
            }
            var buf: [60]u8 = undefined;
            const name: [:0]const u8 = switch (FilterPanel.entry(i)) {
                .effect => |e| blk: {
                const strength = s.filter.value(e);
                const track = p.track(i);
                const y = track.y + 7;
                hud.framed(.{ .x = track.x, .y = y, .width = track.width, .height = 10 }, hud.bronze, filters_fill, 1);
                hud.rect(track.x + 1, y + 1, (track.width - 2) * strength, 8, hud.bronze);
                hud.rect(track.x + 1, y + 1, (track.width - 2) * strength, 1, hud.gild);
                if (selected) {
                    hud.label(font, "<", track.x - 18, y - 7, 18, 0, hud.gild);
                    hud.label(font, ">", track.x + track.width + 6, y - 7, 18, 0, hud.gild);
                }
                break :blk if (strength == 0) std.fmt.bufPrintZ(&buf, "{s}   Off", .{e.displayName()}) catch unreachable else std.fmt.bufPrintZ(&buf, "{s}   {d:.1}%", .{ e.displayName(), strength * 100 }) catch unreachable;
                },
                .preset => |preset| std.fmt.bufPrintZ(&buf, "Preset   {s}", .{preset.displayName()}) catch unreachable,
                .reset => "Reset to Default",
                .off => "All Off",
                .close => "Close",
            };
            hud.label(font, name, b.x + 23, b.y + 1, 20, 0, if (selected) hud.ivory else filters_ink);
        }
        hud.rule(p.x + rule_inset, p.y + height - 35, p.x + width - rule_inset, hud.bronze);
        hud.center(font, if (pad) filterHint(true) else filterHint(false), p.x + width / 2, p.y + height - 30, 16, 0, hud.gild);
    }
};

test "default startup and reset restore the selected filter mix" {
    var s = State{};
    const startup = s.filter;
    const expected = retro.Settings.fromPreset(.default);
    try std.testing.expectEqual(expected, startup);
    for (effects) |effect| {
        const percent: f32 = switch (effect) {
            .bloom => 50, .scanlines, .vignette, .bright_highlights => 30, .deep_shadows => 25, .pixelate, .chroma, .depth_blur => 20, .dither => 15,
            .edges => 10, .cga, .palette, .curve, .amber => 5, .sepia => 3, .gameboy => 2,
            .posterize, .mono, .vhs, .grain => 0,
        };
        try std.testing.expectApproxEqAbs(percent, startup.value(effect) * 100, 0.001);
    }
    s.screen = .filters;
    s.filter.selectPreset(.vhs);
    s.filter_row = reset_row;
    _ = s.update(.{ .confirm = true }, true, v2(0, 0), v2(1280, 720), 1.0 / 60.0);
    try std.testing.expectEqual(startup, s.filter);
}

test "title, pause, controls, and filter retain their context" {
    const last = Filter.original;
    const size = v2(1280, 720);
    const pos = v2(0, 0);
    var s = State{};
    _ = s.update(.{ .down = true }, true, pos, size, 1.0 / 60.0);
    _ = s.update(.{ .left = true }, true, pos, size, 1.0 / 60.0);
    try std.testing.expectEqual(last, s.filter.preset);
    _ = s.update(.{ .help = true }, false, pos, size, 1.0 / 60.0);
    _ = s.update(.{ .back = true }, true, pos, size, 1.0 / 60.0);
    try std.testing.expect(s.screen == .title and s.selected == .filter);
    _ = s.update(.{ .up = true }, false, pos, size, 1.0 / 60.0);
    _ = s.update(.{ .confirm = true }, false, pos, size, 1.0 / 60.0);
    _ = s.update(.{ .back = true }, true, pos, size, 1.0 / 60.0);
    try std.testing.expectEqual(.playing, s.screen);
    _ = s.update(.{ .help = true }, false, pos, size, 1.0 / 60.0);
    _ = s.update(.{ .pause = true }, false, pos, size, 1.0 / 60.0);
    try std.testing.expectEqual(.playing, s.screen);
    _ = s.update(.{ .pause = true }, true, pos, size, 1.0 / 60.0);
    try std.testing.expect(s.screen == .paused and s.selected == .start and s.filter.preset == last);
    _ = s.update(.{ .back = true }, true, pos, size, 1.0 / 60.0);
    try std.testing.expectEqual(.playing, s.screen);
}

test "pointer uses scaled row bounds, filter arrows, and an explicit quit row" {
    const size = v2(960, 540);
    const view = hud.View.fromPixels(size);
    const box = Layout.init(view);
    const r = box.row(.filter);
    const left = v2((Layout.arrows.previousStart(r.x + r.width) + Layout.arrows.previous_width / 2) * view.scale, (r.y + 20) * view.scale);
    var s = State{};
    _ = s.update(.{ .mouse_pressed = true }, false, left, size, 1.0 / 60.0);
    try std.testing.expect(s.selected == .filter and s.filter.preset == .original);
    _ = s.update(.{ .right = true }, false, left, size, 1.0 / 60.0);
    try std.testing.expectEqual(.default, s.filter.preset);
    try std.testing.expect(!s.update(.{ .mouse_pressed = true }, false, v2(0, 0), size, 1.0 / 60.0));
    const q = box.row(.quit);
    try std.testing.expect(s.update(.{ .mouse_pressed = true }, false, v2((q.x + 8) * view.scale, (q.y + 8) * view.scale), size, 1.0 / 60.0));
}

test "all effects are navigable and a held controller direction repeats after a delay" {
    const size = v2(760, 480);
    const mouse = v2(0, 0);
    var s = State{ .screen = .paused, .selected = .filter, .filter = .{} };
    _ = s.update(.{ .confirm = true }, true, mouse, size, 0.01);
    try std.testing.expect(s.screen == .filters and s.filters_from == .paused);
    for (effects) |e| {
        if (e != effects[0]) _ = s.update(.{ .down = true }, true, mouse, size, 0.01);
        try std.testing.expectEqual(e, FilterPanel.effect(s.filter_row).?);
        _ = s.update(.{ .right = true }, true, mouse, size, 0.01);
        try std.testing.expectApproxEqAbs(@as(f32, 0.01), s.filter.value(e), 1e-5);
    }
    const last = effects[effects.len - 1];
    _ = s.update(.{ .right_held = true }, true, mouse, size, 0.10);
    try std.testing.expectApproxEqAbs(@as(f32, 0.01), s.filter.value(last), 1e-5);
    for (0..3) |_| _ = s.update(.{ .right_held = true }, true, mouse, size, 0.10);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0225), s.filter.value(last), 1e-5);
    s.filter.set(last, 0.25);
    for (0..3) |_| _ = s.update(.{ .left = true, .coarse = true }, true, mouse, size, 0.01);
    try std.testing.expectEqual(@as(f32, 0), s.filter.value(last));
    _ = s.update(.{ .down = true }, true, mouse, size, 0.01);
    _ = s.update(.{ .confirm = true }, true, mouse, size, 0.01);
    try std.testing.expect(!s.filter.isCustom() and s.filter.preset == .ps1);
    s.filter_row = effects.len + std.mem.indexOfScalar(Filter, &presets, .default).?;
    _ = s.update(.{ .confirm = true }, true, mouse, size, 0.01);
    const startup = (State{}).filter;
    try std.testing.expectEqual(startup, s.filter);
    try std.testing.expectEqual(@as(f32, 0.30), s.filter.value(.scanlines));
    s.filter.set(.grain, 1);
    s.filter_row = reset_row;
    _ = s.update(.{ .confirm = true }, true, mouse, size, 0.01);
    try std.testing.expectEqual(startup, s.filter);
    s.filter_row = off_row;
    _ = s.update(.{ .confirm = true }, true, mouse, size, 0.01);
    try std.testing.expect(!s.filter.active());
    _ = s.update(.{ .back = true }, true, mouse, size, 0.01);
    try std.testing.expect(s.screen == .paused and s.selected == .filter);
}

test "drag retains its slider when the pointer passes over another row and stops on release" {
    const size = v2(760, 480);
    const view = hud.View.fromPixels(size);
    const panel = FilterPanel.init(view);
    const track = panel.track(0);
    const middle = v2((track.x + track.width / 2) * view.scale, (track.y + 5) * view.scale);
    const low = v2((track.x - 10) * view.scale, (panel.track(2).y + 5) * view.scale);
    var s = State{ .screen = .filters };
    _ = s.update(.{ .mouse_pressed = true, .mouse_down = true }, false, middle, size, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), s.filter.value(effects[0]), 1e-5);
    _ = s.update(.{ .mouse_moved = true, .mouse_down = true }, false, low, size, 0.01);
    try std.testing.expectEqual(@as(f32, 0), s.filter.value(effects[0]));
    try std.testing.expectEqual(@as(?usize, 0), s.drag);
    _ = s.update(.{}, false, low, size, 0.01);
    _ = s.update(.{ .mouse_moved = true }, false, middle, size, 0.01);
    try std.testing.expect(s.drag == null and s.filter.value(effects[0]) == 0);
    const back = panel.row(back_row);
    try std.testing.expect(back.y + back.height < view.h);
    try std.testing.expect(track.x + track.width < (view.w + FilterPanel.width) / 2);
}







