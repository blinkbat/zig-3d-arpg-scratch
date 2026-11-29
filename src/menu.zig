const std = @import("std");
const rl = @import("raylib");
const hud = @import("hud.zig");
const MenuInput = @import("controls.zig").MenuInput;
const bindings = @import("controls.zig").bindings;
const retro = @import("retro.zig");
const Filter = retro.Filter;

pub const Screen = enum { title, playing, paused, controls, filters, model };
pub const Row = enum { start, filter, controls, model, quit };
const rows = std.enums.values(Row);
const v2 = rl.Vector2.init;

fn modelBack(view: hud.View) rl.Rectangle {
    return rl.Rectangle.init(view.w - 138, view.h - 59, 110, 34);
}
fn modelClip(view: hud.View) rl.Rectangle {
    return rl.Rectangle.init(view.w / 2 - 135, view.h - 60, 270, 36);
}
const wardrobe = @import("wardrobe.zig");
const Pattern = wardrobe.Pattern;
const Slot = wardrobe.Part;
const Slider = wardrobe.Slider;
const Model = wardrobe.Model;
const gen = @import("generation.zig");
const shoot_button = rl.Rectangle.init(28, 164, 218, 38);

fn generatorTab(model: Model) rl.Rectangle {
    var tab = partButton(model.parts().len);
    tab.width = 100;
    return tab;
}

fn generatorRow(view: hud.View, i: usize) rl.Rectangle {
    return rl.Rectangle.init(view.w - 242, 61 + 57 * @as(f32, @floatFromInt(i)), 214, 52);
}
const model_picker = rl.Rectangle.init(28, 68, 218, 34);

fn nextSlot(model: Model, slot: Slot) Slot {
    const slots = model.parts();
    const i = std.mem.indexOfScalar(Slot, slots, slot) orelse 0;
    return slots[(i + 1) % slots.len];
}
const patterns = std.enums.values(Pattern);

fn partButton(index: usize) rl.Rectangle {
    return rl.Rectangle.init(28 + 74 * @as(f32, @floatFromInt(index)), 110, 70, 34);
}

fn swatchButton(pattern: Pattern) rl.Rectangle {
    return rl.Rectangle.init(28, 159 + 48 * @as(f32, @floatFromInt(@intFromEnum(pattern))), 218, 44);
}

fn finishRow(view: hud.View, slider: Slider) rl.Rectangle {
    const i: f32 = @floatFromInt(@intFromEnum(slider));
    return rl.Rectangle.init(view.w - 242, 91 + i * 58 + (if (slider.isColor()) @as(f32, 24) else 0), 212, 50);
}

fn finishTrack(view: hud.View, slider: Slider) rl.Rectangle {
    const b = finishRow(view, slider);
    return rl.Rectangle.init(b.x + 8, b.y + 36, b.width - 16, 5);
}

const save_button = blk: {
    const last = swatchButton(patterns[patterns.len - 1]);
    break :blk rl.Rectangle.init(last.x, last.y + last.height + 22, last.width, 38);
};

const EditorHints = struct {
    adjust: [:0]const u8,
    orbit: [:0]const u8,
    save: [:0]const u8,
    selection: [:0]const u8,

    fn init(comptime pad: bool) EditorHints {
        return .{
            .adjust = bindings.tune.hint(pad) ++ "   " ++ bindings.tune.name,
            .orbit = bindings.tune.hint(pad) ++ "   Return to orbit",
            .save = bindings.save.hint(pad) ++ "    " ++ bindings.save.name,
            .selection = bindings.model.hint(pad) ++ "  " ++ bindings.model.name ++ "     " ++ bindings.part.hint(pad) ++ "  " ++ bindings.part.name ++ "     " ++ bindings.pattern.hint(pad) ++ "  " ++ bindings.pattern.name,
        };
    }
};

const Clip = @import("hero_view.zig").Clip;
const effects = std.enums.values(retro.Effect);
const presets = [_]Filter{ .ps1, .crt, .vhs, .game_boy, .default };
const reset_row = effects.len + presets.len;
const off_row = reset_row + 1;
const back_row = off_row + 1;
const filter_rows = back_row + 1;

const PresetArrows = struct {
    previous_inset: f32,
    next_inset: f32,
    previous_padding: f32,
    previous_width: f32,

    fn previousHit(a: PresetArrows, right: f32, x: f32) bool {
        const start = right - a.previous_inset - a.previous_padding;
        return x >= start and x < start + a.previous_width;
    }
};

const FilterPanel = struct {
    x: f32,
    y: f32,
    const width = 620;
    const row_pitch = @min(26, @divFloor(720 - 122, filter_rows));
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
};

const Repeat = struct {
    dir: i8 = 0,
    wait: f32 = 0,

    fn step(r: *Repeat, minus: bool, plus: bool, minus_held: bool, plus_held: bool, dt: f32) i8 {
        if (plus != minus) {
            r.dir = if (plus) 1 else -1;
            r.wait = 0.35;
            return r.dir;
        }
        const held: i8 = @as(i8, @intFromBool(plus_held)) - @as(i8, @intFromBool(minus_held));
        if (held != r.dir or held == 0) {
            r.dir = 0;
            return 0;
        }
        r.wait -= std.math.clamp(dt, 0, 0.1);
        if (r.wait > 0) return 0;
        r.wait += 0.09;
        return r.dir;
    }
};

const Layout = struct {
    x: f32,
    y: f32,
    const width = 342;
    const arrows = PresetArrows{ .previous_inset = 132, .next_inset = 23, .previous_padding = 9, .previous_width = 33 };
    const height = 399;
    fn init(view: hud.View) Layout {
        return .{ .x = 54, .y = (view.h - height) / 2 };
    }
    fn row(l: Layout, r: Row) rl.Rectangle {
        const i: f32 = @floatFromInt(@intFromEnum(r));
        return .{ .x = l.x + 19, .y = l.y + 91 + i * 49, .width = width - 38, .height = 44 };
    }
};

fn cycle(comptime T: type, current: T, forward: bool) T {
    const values = std.enums.values(T);
    const i: usize = @intFromEnum(current);
    return values[(i + (if (forward) @as(usize, 1) else values.len - 1)) % values.len];
}

pub const State = struct {
    screen: Screen = .title,
    filter: retro.Settings = retro.Settings.fromPreset(.default),
    selected: Row = .start,
    return_to: Screen = .title,
    filters_from: Screen = .title,
    model_from: Screen = .title,
    orbit: @import("hero_view.zig").Orbit = .{},
    clip: Clip = .idle,
    looks: wardrobe.Looks = .{},
    store: ?*wardrobe.Store = null,
    draft_looks: wardrobe.Looks = .{},
    model: Model = .hero,
    slot: Slot = .coat,
    generating: bool = false,
    generator_row: usize = 0,
    shoot_detail: bool = false,
    tuning: bool = false,
    finish_slider: Slider = .smoothness,
    finish_drag: ?Slider = null,
    finish_repeat: Repeat = .{},
    save_status: enum { idle, saved, failed } = .idle,
    orbit_pointer: ?rl.Vector2 = null,
    filter_row: usize = 0,
    drag: ?usize = null,
    vertical: Repeat = .{},
    dial_dir: i8 = 0,
    dial_held: f32 = 0,

    pub fn cancelInteraction(s: *State) void {
        s.drag = null;
        s.orbit_pointer = null;
        s.finish_drag = null;
        s.finish_repeat = .{};
        s.vertical = .{};
        s.dial_dir = 0;
        s.dial_held = 0;
    }

    fn showControls(s: *State) void {
        s.return_to = s.screen;
        s.screen = .controls;
    }

    fn selectSlot(s: *State, slot: Slot) void {
        s.cancelInteraction();
        s.slot = slot;
        if (s.generating) s.tuning = false;
        s.generating = false;
        s.shoot_detail = false;
    }

    pub fn selectModel(s: *State, model: Model) void {
        s.model = model;
        s.selectSlot(if (model == .hero) .coat else model.parts()[0]);
        s.orbit = .{ .pitch = switch (model) {
            .floor => 0.84,
            .ruins, .brazier, .grass => 0.32,
            else => 0.12,
        } };
    }

    pub fn selectGenerator(s: *State) void {
        s.cancelInteraction();
        s.generating = true;
        s.tuning = true;
        s.generator_row = 0;
    }

    fn editGenerator(s: *State, input: MenuInput, mouse: rl.Vector2, view: hud.View, dt: f32) bool {
        const kind = s.model.generator().?;
        const fields = gen.rows(kind);
        if (kind == .tree and (input.confirm or (input.mouse_pressed and rl.checkCollisionPointRec(mouse, shoot_button)))) {
            s.shoot_detail = !s.shoot_detail;
            if (s.shoot_detail) s.orbit.pitch = 0.72;
            return true;
        }
        if (input.mouse_pressed) for (0..fields.len) |i| {
            const box = generatorRow(view, i);
            if (rl.checkCollisionPointRec(mouse, box)) {
                s.generator_row = i;
                s.draft_looks.generators.step(kind, i, mouse.x >= box.x + box.width / 2);
                s.save_status = .idle;
                s.cancelInteraction();
                return true;
            }
        };
        if (!s.tuning) return false;
        const row = s.vertical.step(input.up, input.down, input.up_held, input.down_held, dt);
        if (row != 0) s.generator_row = (s.generator_row + (if (row > 0) @as(usize, 1) else fields.len - 1)) % fields.len;
        const dir = s.finish_repeat.step(input.left, input.right, input.left_held, input.right_held, dt);
        if (dir != 0) {
            s.draft_looks.generators.step(kind, s.generator_row, dir > 0);
            s.save_status = .idle;
        }
        return input.up or input.down or input.left or input.right or input.up_held or input.down_held or input.left_held or input.right_held;
    }

    fn saveMessage(s: *const State) [:0]const u8 {
        if (s.save_status == .failed) return "Save failed. Try again.";
        if (!std.meta.eql(s.looks, s.draft_looks)) return "Unsaved changes";
        if (s.save_status != .saved) return "";
        return switch (s.store.?.publisher.state.load(.acquire)) {
            .local => "Saved",
            .publishing => "Saved. Pushing...",
            .pushed => "Saved and pushed",
            .commit_failed => "Saved locally. Commit failed.",
            .push_failed => "Saved locally. Push failed.",
            .other_commits => "Saved. Push pending commits.",
        };
    }

    fn saveChanges(s: *State) void {
        s.store.?.save(s.draft_looks) catch {
            s.save_status = .failed;
            return;
        };
        s.looks = s.draft_looks;
        s.save_status = .saved;
    }

    pub fn update(s: *State, input: MenuInput, pad: bool, pointer: rl.Vector2, size: rl.Vector2, dt: f32) bool {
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
        const mouse = v2(pointer.x / view.scale, pointer.y / view.scale);
        if (s.screen == .model) {
            if (input.back or input.pause or (input.mouse_pressed and rl.checkCollisionPointRec(mouse, modelBack(view)))) {
                s.screen = s.model_from;
                s.cancelInteraction();
                return false;
            }
            const click = input.mouse_pressed;
            if (input.save or (click and rl.checkCollisionPointRec(mouse, save_button))) {
                s.saveChanges();
                return false;
            }
            if (input.tune) {
                s.tuning = !s.tuning;
                s.cancelInteraction();
            }
            const pick = click and rl.checkCollisionPointRec(mouse, model_picker);
            if (input.model or pick) {
                s.selectModel(cycle(Model, s.model, !pick or mouse.x >= model_picker.x + model_picker.width / 2));
                return false;
            }
            const slots = s.model.parts();
            if (s.model.generator() != null and click and rl.checkCollisionPointRec(mouse, generatorTab(s.model))) {
                s.selectGenerator();
                return false;
            }
            if (input.part) {
                if (s.generating) s.selectSlot(slots[0]) else if (s.model.generator() != null and s.slot == slots[slots.len - 1])
                    s.selectGenerator()
                else s.selectSlot(nextSlot(s.model, s.slot));
                return false;
            }
            for (s.model.parts(), 0..) |slot, index| {
                if (click and rl.checkCollisionPointRec(mouse, partButton(index))) {
                    s.selectSlot(slot);
                    return false;
                }
            }
            if (s.generating) {
                if (s.editGenerator(input, mouse, view, dt)) return false;
            } else if (s.editMaterial(input, mouse, view, dt)) return false;
            const dx = @as(i8, @intFromBool(input.right_held or input.right)) - @as(i8, @intFromBool(input.left_held or input.left));
            const dy = @as(i8, @intFromBool(input.up_held or input.up)) - @as(i8, @intFromBool(input.down_held or input.down));
            s.orbit.turn(@as(f32, @floatFromInt(dx)) * dt * 2, @as(f32, @floatFromInt(dy)) * dt * 1.5);
            if (input.mouse_pressed) s.orbit_pointer = mouse;
            if (s.orbit_pointer) |prev| {
                if (input.mouse_down or input.mouse_released) s.orbit.turn((prev.x - mouse.x) * 0.009, (mouse.y - prev.y) * 0.009);
                s.orbit_pointer = if (input.mouse_down) mouse else null;
            }
            return false;
        }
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
            .model => {
                s.draft_looks = s.looks;
                s.selectModel(.hero);
                s.tuning = false;
                s.finish_slider = .smoothness;
                s.save_status = .idle;
                s.model_from = s.screen;
                s.screen = .model;
                s.clip = .idle;
                s.cancelInteraction();
            },
            .quit => return true,
            .filter => {
                const row = layout.row(.filter);
                const right = row.x + row.width;
                const left_arrow = clicked and Layout.arrows.previousHit(right, mouse.x);
                const right_arrow = clicked and mouse.x >= right - Layout.arrows.next_inset - 8;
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

    fn editMaterial(s: *State, input: MenuInput, mouse: rl.Vector2, view: hud.View, dt: f32) bool {
        const click = input.mouse_pressed;
        const selected_pattern = &wardrobe.material(&s.draft_looks, s.slot).pattern;
        for (patterns) |pattern| {
            if (click and rl.checkCollisionPointRec(mouse, swatchButton(pattern))) {
                selected_pattern.* = pattern;
                s.save_status = .idle;
                return true;
            }
        }
        if (input.pattern) {
            selected_pattern.* = cycle(Pattern, selected_pattern.*, true);
            s.save_status = .idle;
        }
        if (s.model == .hero and (input.confirm or (click and rl.checkCollisionPointRec(mouse, modelClip(view))))) {
            s.clip = cycle(Clip, s.clip, true);
            s.orbit_pointer = null;
            return true;
        }
        return s.editFinish(input, mouse, view, dt);
    }

    fn editFinish(s: *State, input: MenuInput, mouse: rl.Vector2, view: hud.View, dt: f32) bool {
        if (input.mouse_pressed) {
            s.tuning = false;
            for (std.enums.values(Slider)) |slider| {
                if (!rl.checkCollisionPointRec(mouse, finishRow(view, slider))) continue;
                s.tuning = true;
                s.finish_slider = slider;
                s.finish_drag = slider;
                s.orbit_pointer = null;
                break;
            }
        }
        if (s.finish_drag) |slider| {
            if (input.mouse_pressed or input.mouse_down or input.mouse_released) {
                const track = finishTrack(view, slider);
                wardrobe.material(&s.draft_looks, s.slot).channel(slider).* =@intFromFloat(@round(255 * std.math.clamp((mouse.x - track.x) / track.width, 0, 1)));
                s.save_status = .idle;
            }
            if (!input.mouse_down or input.mouse_released) s.finish_drag = null;
            return true;
        }
        if (!s.tuning) return false;
        const move = s.vertical.step(input.up, input.down, input.up_held, input.down_held, dt);
        if (move != 0) s.finish_slider = cycle(Slider, s.finish_slider, move > 0);
        const dir = s.finish_repeat.step(input.left, input.right, input.left_held, input.right_held, dt);
        if (dir != 0) {
            const value = wardrobe.material(&s.draft_looks, s.slot).channel(s.finish_slider);
            value.* = @intCast(std.math.clamp(@as(i16, value.*) + @as(i16, dir) * (if (s.finish_slider.isColor()) @as(i16, 1) else 3), 0, 255));
            s.save_status = .idle;
        }
        return true;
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
                if (i != s.filter_row) {
                    s.dial_dir = 0;
                    s.dial_held = 0;
                }
                s.filter_row = i;
                clicked = input.mouse_pressed;
                if (clicked and FilterPanel.effect(i) != null and rl.checkCollisionPointRec(mouse, p.track(i))) s.drag = i;
                break;
            }
        }
        if (s.drag) |i| {
            const track = p.track(i);
            s.filter.set(effects[i], (mouse.x - track.x) / track.width);
            if (input.mouse_released) s.drag = null;
            return;
        }
        const vertical = s.vertical.step(input.up, input.down, input.up_held, input.down_held, dt);
        if (vertical != 0) {
            s.filter_row = (s.filter_row + (if (vertical > 0) @as(usize, 1) else filter_rows - 1)) % filter_rows;
            s.dial_dir = 0;
            s.dial_held = 0;
        }
        const press = @as(i8, @intFromBool(input.right)) - @as(i8, @intFromBool(input.left));
        const held = @as(i8, @intFromBool(input.right_held)) - @as(i8, @intFromBool(input.left_held));
        if (FilterPanel.effect(s.filter_row)) |e| {
            var delta: f32 = 0;
            if (press != 0) {
                s.dial_dir = press;
                s.dial_held = 0;
                delta = @as(f32, @floatFromInt(press)) * (if (input.coarse) @as(f32, 0.10) else 0.01);
            } else if (held != 0 and held == s.dial_dir) {
                const before = s.dial_held;
                s.dial_held += dt;
                delta = @as(f32, @floatFromInt(held)) * 0.25 * (@max(0, s.dial_held - 0.35) - @max(0, before - 0.35));
            } else {
                s.dial_dir = 0;
                s.dial_held = 0;
            }
            if (delta != 0) s.filter.set(e, s.filter.value(e) + delta);
            return;
        }
        if (!clicked and !input.confirm) return;
        if (s.filter_row < reset_row) {
            s.filter.selectPreset(presets[s.filter_row - effects.len]);
        } else if (s.filter_row == reset_row) {
            s.filter.selectPreset(.default);
        } else if (s.filter_row == off_row) {
            s.filter.selectPreset(.original);
        } else {
            s.screen = s.filters_from;
            s.cancelInteraction();
        }
    }

    pub fn draw(s: *const State, font: rl.Font, pad: bool, phase: f32) void {
        if (s.screen == .playing) return;
        const view = hud.View.begin();
        defer rl.endMode2D();
        if (s.screen == .model) {
            const pen = rl.Color.init(61, 50, 48, 255);
            const back = modelBack(view);
            rl.drawTextEx(font, "Model Editor", v2(27, 20), 34, 0, pen);
            rl.drawRectangleRec(model_picker, rl.Color.init(189, 177, 154, 255));
            const label = s.model.name();
            const center = model_picker.x + model_picker.width / 2;
            rl.drawTextEx(font, "<", v2(model_picker.x + 9, model_picker.y + 4), 22, 0, pen);
            rl.drawTextEx(font, label, v2(center - rl.measureTextEx(font, label, 23, 0).x / 2, model_picker.y + 4), 23, 0, pen);
            rl.drawTextEx(font, ">", v2(model_picker.x + model_picker.width - 21, model_picker.y + 4), 22, 0, pen);
            for (s.model.parts(), 0..) |slot, index| {
                const tab = partButton(index);
                rl.drawRectangleRec(tab, if (!s.generating and s.slot == slot) pen else rl.Color.init(189, 177, 154, 255));
                rl.drawTextEx(font, slot.name(), v2(tab.x + 10, tab.y + 5), 21, 0, if (!s.generating and s.slot == slot) hud.ivory else pen);
            }
            if (s.model.generator() != null) {
                const tab = generatorTab(s.model);
                rl.drawRectangleRec(tab, if (s.generating) pen else rl.Color.init(189, 177, 154, 255));
                rl.drawTextEx(font, "Generator", v2(tab.x + 8, tab.y + 5), 21, 0, if (s.generating) hud.ivory else pen);
            }
            const hints = if (pad) comptime EditorHints.init(true) else comptime EditorHints.init(false);
            if (s.generating) s.drawGenerator(font, view, pen, pad) else s.drawMaterial(font, view, pen, hints);
            rl.drawRectangleRec(save_button, pen);
            rl.drawTextEx(font, hints.save, v2(save_button.x + 14, save_button.y + 6), 23, 0, hud.ivory);
            rl.drawTextEx(font, s.saveMessage(), v2(save_button.x + 1, save_button.y + save_button.height + 7), 20, 0, pen);
            rl.drawTextEx(font, if (s.generating) (if (pad) "RT  Model     RB  Part" else "M  Model     Tab  Part") else hints.selection, v2(28, view.h - 79), 20, 0, pen);
            rl.drawTextEx(font, if (s.tuning) "Drag model to orbit" else if (pad) "D-pad or stick   Rotate / tilt" else "Drag or arrows   Rotate / tilt", v2(28, view.h - 51), 20, 0, pen);
            if (s.model == .hero) {
                const choose = modelClip(view);
                rl.drawRectangleRec(choose, pen);
                var clip_text: [50]u8 = undefined;
                const name = std.fmt.bufPrintZ(&clip_text, "{s}    {s}  >", .{ if (pad) "A" else "Enter", s.clip.name() }) catch unreachable;
                rl.drawTextEx(font, name, v2(choose.x + 17, choose.y + 5), 22, 0, hud.ivory);
            }
            rl.drawRectangleRec(back, pen);
            rl.drawTextEx(font, if (pad) "B   Back" else "Esc   Back", v2(back.x + 17, back.y + 5), 20, 0, hud.ivory);
            return;
        }
        if (s.screen == .controls) {
            hud.controlsPanel(font, view.w, view.h, pad, phase);
            return;
        }
        if (s.screen == .filters) {
            s.drawFilters(font, view, pad);
            return;
        }

        const box = Layout.init(view);
        hud.rect(0, 0, view.w, view.h, rl.Color.init(11, 16, 19, 99));
        hud.rect(box.x, box.y, Layout.width, Layout.height, hud.ink);
        hud.label(font, if (s.screen == .title) "Cinder Court" else "Paused", box.x + 29, box.y + 20, 43, 0, hud.ivory);
        hud.rect(box.x + 29, box.y + 76, Layout.width - 58, 1, hud.bronze);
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
                .model => "Model Editor",
                .quit => "Quit",
            };
            hud.label(font, text, bounds.x + 13, bounds.y + 7, 26, 0, if (selected) hud.ivory else rl.Color.init(194, 190, 179, 255));
            if (r == .filter) {
                const right = bounds.x + bounds.width;
                hud.label(font, "<", right - Layout.arrows.previous_inset, bounds.y + 11, 19, 0, hud.gild);
                hud.right(font, s.filter.preset.displayName(), right - 38, bounds.y + 9, 22, 0, hud.gild);
                hud.label(font, ">", right - Layout.arrows.next_inset, bounds.y + 11, 19, 0, hud.gild);
            }
        }
        hud.label(font, if (pad) "D-pad   Move     A   Select" else "Arrows   Move     Enter   Select", box.x + 29, box.y + Layout.height - 40, 17, 0, hud.gild);
    }

    fn drawGenerator(s: *const State, font: rl.Font, view: hud.View, pen: rl.Color, pad: bool) void {
        const kind = s.model.generator().?;
        for (gen.rows(kind), 0..) |field, i| {
            const box = generatorRow(view, i);
            const active = s.tuning and s.generator_row == i;
            const ink = if (active) hud.ivory else pen;
            rl.drawRectangleRec(box, if (active) pen else rl.Color.init(208, 196, 175, 255));
            var label: [40]u8 = undefined;
            rl.drawTextEx(font, gen.display(field, &label), v2(box.x + 9, box.y + 2), 17, 0, ink);
            const option = s.draft_looks.generators.value(kind, i, &label);
            const x = box.x + (box.width - rl.measureTextEx(font, option, 22, 0).x) / 2;
            rl.drawTextEx(font, option, v2(x, box.y + 23), 22, 0, ink);
            rl.drawTextEx(font, "<", v2(box.x + 10, box.y + 23), 20, 0, ink);
            rl.drawTextEx(font, ">", v2(box.x + box.width - 21, box.y + 23), 20, 0, ink);
        }
        const note_y: f32 = if (kind == .tree) 240 else 169;
        rl.drawTextEx(font, s.draft_looks.generators.description(kind, s.generator_row), v2(28, note_y), 19, 0, pen);
        const end = generatorRow(view, gen.rows(kind).len);
        const mode = if (pad) (if (s.tuning) "LB   Orbit" else "LB   Adjust rules") else (if (s.tuning) "G   Orbit" else "G   Adjust rules");
        rl.drawTextEx(font, mode, v2(end.x, end.y + 5), 19, 0, pen);
        if (s.tuning) rl.drawTextEx(font, "Up / down   Select\nLeft / right   Change", v2(end.x, end.y + 34), 18, 0, pen);
        if (kind == .tree) {
            rl.drawRectangleRec(shoot_button, pen);
            const toggle: [:0]const u8 = if (s.shoot_detail) "View whole tree" else "Inspect leaf spray";
            rl.drawTextEx(font, toggle, v2(shoot_button.x + 12, shoot_button.y + 6), 23, 0, hud.ivory);
            rl.drawTextEx(font, if (pad) "A   Switch view" else "Enter   Switch view", v2(29, shoot_button.y + 45), 18, 0, pen);
        }
    }

    fn drawMaterial(s: *const State, font: rl.Font, view: hud.View, pen: rl.Color, hints: EditorHints) void {
        var finish = wardrobe.materialOf(s.draft_looks, s.slot);
        const active = finish.pattern;
        for (patterns) |pattern| {
            const box = swatchButton(pattern);
            const selected = pattern == active;
            rl.drawRectangleRec(box, if (selected) pen else rl.Color.init(208, 196, 175, 255));
            for (0..wardrobe.tile_side) |y| {
                for (0..wardrobe.tile_side) |x| {
                    const color = finish.swatch(pattern.pixel(x, y));
                    hud.rect(box.x + 6 + 4 * @as(f32, @floatFromInt(x)), box.y + 6 + 4 * @as(f32, @floatFromInt(y)), 4, 4, color);
                }
            }
            rl.drawTextEx(font, pattern.name(), v2(box.x + 48, box.y + 9), 23, 0, if (selected) hud.ivory else pen);
        }
        const right_x = finishRow(view, .smoothness).x;
        rl.drawTextEx(font, "Texture", v2(right_x + 8, 58), 25, 0, pen);
        rl.drawTextEx(font, "Dye", v2(right_x + 8, 258), 25, 0, pen);
        hud.rect(right_x + 57, 263, 31, 16, rl.Color.init(finish.red, finish.green, finish.blue, 255));
        for (std.enums.values(Slider)) |slider| {
            const box = finishRow(view, slider);
            const track = finishTrack(view, slider);
            const selected = s.tuning and s.finish_slider == slider;
            const value = finish.channel(slider).*;
            const ink_color = if (selected) hud.ivory else pen;
            if (selected) rl.drawRectangleRec(box, pen);
            rl.drawTextEx(font, slider.name(), v2(box.x + 8, box.y + 3), 21, 0, ink_color);
            var number: [12]u8 = undefined;
            const val = if (slider.isColor()) std.fmt.bufPrintZ(&number, "{d}", .{value}) catch unreachable else std.fmt.bufPrintZ(&number, "{d}%", .{@divTrunc(@as(u16, value) * 100 + 127, 255)}) catch unreachable;
            rl.drawTextEx(font, val, v2(box.x + box.width - 8 - rl.measureTextEx(font, val, 19, 0).x, box.y + 5), 19, 0, ink_color);
            rl.drawRectangleRec(track, rl.Color.init(166, 153, 133, 255));
            const end = track.width * wardrobe.unit(value);
            const color = switch (slider) {
                .red => rl.Color.init(166, 76, 60, 255), .green => rl.Color.init(99, 119, 70, 255),
                .blue => rl.Color.init(81, 102, 139, 255), else => ink_color,
            };
            hud.rect(track.x, track.y, end, track.height, color);
            hud.rect(track.x + end - 3, track.y - 4, 6, track.height + 8, ink_color);
        }
        rl.drawTextEx(font, if (s.tuning) hints.orbit else hints.adjust, v2(right_x + 8, 475), 19, 0, pen);
        if (s.tuning) rl.drawTextEx(font, "Up / down   Select\nLeft / right   Adjust", v2(right_x + 8, 505), 18, 0, pen);
    }

    fn drawFilters(s: *const State, font: rl.Font, view: hud.View, pad: bool) void {
        const p = FilterPanel.init(view);
        const width = FilterPanel.width;
        const height = FilterPanel.height;
        const dark = rl.Color.init(24, 22, 21, 250);
        const dim = rl.Color.init(188, 177, 155, 255);
        hud.rect(0, 0, view.w, view.h, rl.Color.init(10, 9, 8, 120));
        hud.rect(p.x - 2, p.y - 2, width + 4, height + 4, hud.bronze);
        hud.rect(p.x, p.y, width, height, dark);
        rl.drawRectangleLinesEx(.{ .x = p.x + 5, .y = p.y + 5, .width = width - 10, .height = height - 10 }, 1, rl.Color.init(86, 70, 51, 255));
        hud.center(font, "Retro Filters", p.x + width / 2, p.y + 12, 32, 0.7, hud.ivory);
        hud.rect(p.x + 35, p.y + 50, width - 70, 1, hud.bronze);
        for (0..filter_rows) |i| {
            const b = p.row(i);
            const selected = i == s.filter_row;
            if (selected) {
                rl.drawRectangleRec(b, rl.Color.init(64, 53, 36, 245));
                hud.rect(b.x, b.y, b.width, 1, hud.bronze);
                hud.rect(b.x, b.y + b.height - 1, b.width, 1, hud.bronze);
                hud.label(font, ">", b.x + 4, b.y + 1, 19, 0, hud.gild);
            }
            var buf: [60]u8 = undefined;
            const name: [:0]const u8 = if (FilterPanel.effect(i)) |e| blk: {
                const strength = s.filter.value(e);
                const track = p.track(i);
                const y = track.y + 7;
                hud.rect(track.x, y, track.width, 10, hud.bronze);
                hud.rect(track.x + 1, y + 1, track.width - 2, 8, dark);
                hud.rect(track.x + 1, y + 1, (track.width - 2) * strength, 8, hud.bronze);
                hud.rect(track.x + 1, y + 1, (track.width - 2) * strength, 1, hud.gild);
                if (selected) {
                    hud.label(font, "<", track.x - 18, y - 7, 18, 0, hud.gild);
                    hud.label(font, ">", track.x + track.width + 6, y - 7, 18, 0, hud.gild);
                }
                break :blk if (strength == 0) std.fmt.bufPrintZ(&buf, "{s}   Off", .{e.displayName()}) catch unreachable else std.fmt.bufPrintZ(&buf, "{s}   {d:.1}%", .{ e.displayName(), strength * 100 }) catch unreachable;
            } else if (i < reset_row) std.fmt.bufPrintZ(&buf, "Preset   {s}", .{presets[i - effects.len].displayName()}) catch unreachable else if (i == reset_row) "Reset to Default" else if (i == off_row) "All Off" else "Close";
            hud.label(font, name, b.x + 23, b.y + 1, 20, 0, if (selected) hud.ivory else dim);
        }
        hud.rect(p.x + 35, p.y + height - 35, width - 70, 1, hud.bronze);
        hud.center(font, if (pad) "D-pad   Adjust      LB   10% steps      B   Close" else "Left / Right   Adjust      Shift   10% steps      Esc   Close", p.x + width / 2, p.y + height - 30, 16, 0, hud.gild);
    }
};

test "Cinder startup and reset restore the selected filter mix" {
    var s = State{};
    const startup = s.filter;
    const expected = retro.Settings.fromPreset(.default);
    try std.testing.expectEqual(expected, startup);
    for (effects) |effect| {
        const percent: f32 = switch (effect) {
            .scanlines => 30, .pixelate, .chroma => 20, .dither => 15,
            .cga, .palette, .curve => 5, .sepia => 3, .gameboy => 2,
            .posterize, .mono, .amber, .edges, .vhs, .grain, .depth_blur, .bloom, .vignette => 0,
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
    const left = v2((r.x + r.width - 123) * view.scale, (r.y + 20) * view.scale);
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

test "orbit, select a clip and return to either menu" {
    const pointer = v2(0, 0);
    const size = v2(1280, 720);
    for ([_]Screen{ .paused, .title }) |parent| {
        var menu = State{ .screen = parent, .selected = .model };
        _ = menu.update(.{ .confirm = true }, true, pointer, size, 0.03);
        try std.testing.expectEqual(.model, menu.screen);
        const yaw = menu.orbit.yaw;
        _ = menu.update(.{ .right_held = true }, true, pointer, size, 0.1);
        try std.testing.expect(menu.orbit.yaw != yaw);
        _ = menu.update(.{ .confirm = true }, true, pointer, size, 0.03);
        try std.testing.expectEqual(.walk, menu.clip);
        _ = menu.update(.{ .back = true }, true, pointer, size, 0.03);
        try std.testing.expectEqual(parent, menu.screen);
    }
}

test "preview isolates per-part dye and surface edits until Save" {
    const size = v2(1000, 720);
    const mouse = v2(0, 0);
    var s = State{ .selected = .model };
    _ = s.update(.{ .confirm = true }, false, mouse, size, 0.01);
    _ = s.update(.{ .tune = true, .right = true }, false, mouse, size, 0.01);
    try std.testing.expect(s.draft_looks.coat.smoothness > 0);
    const track = finishTrack(hud.View.fromPixels(size), .red);
    _ = s.update(.{ .mouse_pressed = true, .mouse_down = true }, false, v2(track.x, track.y), size, 0.01);
    _ = s.update(.{ .mouse_released = true }, false, v2(track.x + track.width, track.y + 100), size, 0.01);
    try std.testing.expectEqual(@as(u8, 255), s.draft_looks.coat.red);
    try std.testing.expectEqual(@as(u8, 176), s.draft_looks.hat.red);
    try std.testing.expectEqual(@as(u8, 154), s.looks.coat.red);
    const cape = s.draft_looks.cape;
    const start = v2(track.x, track.y);
    _ = s.update(.{ .mouse_pressed = true, .mouse_down = true }, false, start, size, 0.01);
    _ = s.update(.{ .part = true, .mouse_down = true }, false, start, size, 0.01);
    try std.testing.expectEqual(.cape, s.slot);
    try std.testing.expectEqual(cape, s.draft_looks.cape);
    _ = s.update(.{ .back = true }, false, mouse, size, 0.01);
    _ = s.update(.{ .confirm = true }, false, mouse, size, 0.01);
    try std.testing.expectEqual(s.looks, s.draft_looks);
}

test "model picker scopes part cycling and saves edits across models" {
    const size = v2(1000, 720);
    const pointer = v2(0, 0);
    var s = State{ .selected = .model };
    _ = s.update(.{ .confirm = true }, false, pointer, size, 0);
    var expected = s.looks;
    for (std.enums.values(Model)) |model| {
        try std.testing.expectEqual(model, s.model);
        const first = s.slot;
        for (0..model.parts().len) |_| {
            const part = s.slot;
            try std.testing.expect(std.mem.indexOfScalar(Slot, model.parts(), part) != null);
            _ = s.update(.{ .pattern = true }, false, pointer, size, 0);
            const m = wardrobe.material(&expected, part);
            m.pattern = cycle(Pattern, m.pattern, true);
            _ = s.update(.{ .part = true }, false, pointer, size, 0);
        }
        if (s.generating) _ = s.update(.{ .part = true }, false, pointer, size, 0);
        try std.testing.expectEqual(first, s.slot);
        if (model != .hero) {
            _ = s.update(.{ .confirm = true }, true, pointer, size, 0);
            try std.testing.expectEqual(.idle, s.clip);
        }
        _ = s.update(.{ .model = true }, true, pointer, size, 0);
    }
    try std.testing.expectEqual(Model.hero, s.model);
    const previous = v2(model_picker.x + 8, model_picker.y + 10);
    _ = s.update(.{ .mouse_pressed = true }, false, previous, size, 0);
    try std.testing.expectEqual(Model.floor, s.model);
    try std.testing.expectEqual(wardrobe.Looks{}, s.looks);
    try std.testing.expectEqual(expected, s.draft_looks);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("src/assets");
    var store = wardrobe.Store{ .root = tmp.dir };
    s.store = &store;
    _ = s.update(.{ .save = true }, false, v2(0, 0), size, 0);
    try std.testing.expectEqual(.saved, s.save_status);
    try std.testing.expectEqual(expected, s.looks);
    try std.testing.expectEqual(expected, try store.load());
}

test "generator tabs edit the draft, inspect a shoot, and persist model recipes together" {
    var s = State{ .screen = .model };
    const size = v2(1000, 720);
    const mouse = v2(0, 0);
    for ([_]Model{ .tree, .snag, .grass }) |model| {
        s.selectModel(model);
        const tab = generatorTab(model);
        _ = s.update(.{ .mouse_pressed = true }, false, v2(tab.x + 2, tab.y + 2), size, 0);
        try std.testing.expect(s.generating and s.tuning);
        const kind = model.generator().?;
        for (gen.rows(kind), 0..) |_, i| {
            _ = s.update(.{ .right = true }, true, mouse, size, 0);
            try std.testing.expectEqual(i, s.generator_row);
            _ = s.update(.{ .down = true }, true, mouse, size, 0);
        }
        _ = s.update(.{ .confirm = true }, true, mouse, size, 0);
        try std.testing.expectEqual(model == .tree, s.shoot_detail);
        try std.testing.expect(!s.draft_looks.generators.matches(s.looks.generators, kind));
    }
    const expected = s.draft_looks;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("src/assets");
    var store = wardrobe.Store{ .root = tmp.dir };
    s.store = &store;
    _ = s.update(.{ .save = true }, false, v2(0, 0), size, 0);
    try std.testing.expectEqual(expected, try store.load());
    _ = s.update(.{ .right = true }, true, mouse, size, 0);
    _ = s.update(.{ .back = true }, true, mouse, size, 0);
    s.selected = .model;
    _ = s.update(.{ .confirm = true }, true, mouse, size, 0);
    try std.testing.expectEqual(expected, s.draft_looks);
}
