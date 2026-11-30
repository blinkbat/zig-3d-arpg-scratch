const std = @import("std");
const rl = @import("raylib");
const hud = @import("hud.zig");
const controls = @import("controls.zig");
const hero_view = @import("hero_view.zig");
const MenuInput = controls.MenuInput;
const bindings = controls.bindings;
const retro = @import("retro.zig");
const Filter = retro.Filter;

pub const Screen = enum { title, playing, paused, controls, filters, model };
pub const Row = enum { start, filter, controls, model, quit };
const rows = std.enums.values(Row);
const v2 = rl.Vector2.init;

const wardrobe = @import("wardrobe.zig");
const Pattern = wardrobe.Pattern;
const Part = wardrobe.Part;
const Slider = wardrobe.Slider;
const Model = wardrobe.Model;
const gen = @import("generation.zig");
const cycle = gen.cycle;
const patterns = std.enums.values(Pattern);
const rail: f32 = 242;
const inspector: f32 = 270;
const rail_x: f32 = 16;
const rail_w: f32 = 209;
const inspector_w: f32 = 237;
const forest = rl.Color.init(36, 47, 43, 255);
const moss_ink = rl.Color.init(75, 96, 73, 255);
const pale = rl.Color.init(246, 240, 223, 255);
const muted = rl.Color.init(187, 199, 180, 255);
const pen = rl.Color.init(48, 53, 44, 255);
const rule = rl.Color.init(191, 184, 163, 255);
const row_fill = rl.Color.init(231, 226, 208, 255);

fn inspectorX(view: hud.View) f32 {
    return view.w - inspector + rail_x;
}

const Panel = enum {
    color, texture, variation,

    fn available(part: Part) []const Panel {
        return if (part.procedural()) &.{.color,.texture,.variation} else &.{.color,.texture};
    }

    fn sliders(p: Panel) []const Slider {
        return switch (p) {
            .color => &(wardrobe.grade_sliders ++ wardrobe.rgb_sliders),
            .texture => &.{ .smoothness, .variance, .size },
            .variation => &.{ .hue_low, .hue_high, .value_low, .value_high },
        };
    }
};

// Each block of sliders stacks from its own top edge at its own pitch.
const SliderGroup = struct { sliders: []const Slider, top: f32, pitch: f32 };
const slider_groups = [_]SliderGroup{
    .{ .sliders = &wardrobe.grade_sliders, .top = 161, .pitch = 47 },
    .{ .sliders = &wardrobe.rgb_sliders, .top = 390, .pitch = 45 },
    .{ .sliders = Panel.texture.sliders(), .top = 371, .pitch = 51 },
    .{ .sliders = Panel.variation.sliders(), .top = 166, .pitch = 54 },
};

fn modelButton(model: Model) rl.Rectangle {
    const i: usize = @intFromEnum(model);
    return rl.Rectangle.init(rail_x + 107 * @as(f32, @floatFromInt(i % 2)), 97 + 40 * @as(f32, @floatFromInt(i / 2)), 102, 35);
}

const models_bottom = blk: {
    const last = modelButton(@enumFromInt(std.meta.fields(Model).len - 1));
    break :blk last.y + last.height;
};

fn partButton(index: usize) rl.Rectangle {
    return rl.Rectangle.init(rail_x, models_bottom + 50 + 37 * @as(f32, @floatFromInt(index)), rail_w, 33);
}

fn generatorTab(model: Model) rl.Rectangle {
    var box = partButton(model.parts().len);
    box.y += 10;
    return box;
}

fn modelBack(view: hud.View) rl.Rectangle {
    return rl.Rectangle.init(rail_x, view.h - 52, rail_w, 33);
}

fn saveButton(view: hud.View) rl.Rectangle {
    return rl.Rectangle.init(rail_x, view.h - 101, rail_w, 41);
}

// Below the generator tab of the longest part list.
const preview_action = blk: {
    var most: usize = 0;
    for (std.enums.values(Model)) |model| most = @max(most, model.parts().len);
    var tab = partButton(most);
    tab.y += 10;
    break :blk rl.Rectangle.init(rail_x, tab.y + tab.height + 4, rail_w, 35);
};
fn panelButton(view: hud.View, p: Panel, part: Part) rl.Rectangle {
    const width = @ceil(inspector_w / @as(f32, @floatFromInt(Panel.available(part).len)));
    return rl.Rectangle.init(inspectorX(view) + @as(f32, @floatFromInt(@intFromEnum(p))) * width, 86, width - 2, 33);
}

fn generatorRow(view: hud.View, i: usize) rl.Rectangle {
    return rl.Rectangle.init(inspectorX(view), 89 + 55 * @as(f32, @floatFromInt(i)), inspector_w, 50);
}

fn swatchButton(view: hud.View, pattern: Pattern) rl.Rectangle {
    return rl.Rectangle.init(inspectorX(view), 162 + 42 * @as(f32, @floatFromInt(@intFromEnum(pattern))), inspector_w, 37);
}

fn sliderRow(view: hud.View, slider: Slider) rl.Rectangle {
    const y = for (slider_groups) |group| {
        if (std.mem.indexOfScalar(Slider, group.sliders, slider)) |i| break group.top + @as(f32, @floatFromInt(i)) * group.pitch;
    } else unreachable;
    return rl.Rectangle.init(inspectorX(view), y, inspector_w, 42);
}

fn sliderTrack(view: hud.View, slider: Slider) rl.Rectangle {
    const b = sliderRow(view, slider);
    return rl.Rectangle.init(b.x + 8, b.y + 31, b.width - 16, 5);
}

fn resetButton(view: hud.View) rl.Rectangle {
    return rl.Rectangle.init(inspectorX(view), 551, inspector_w, 31);
}

fn hoverOutline(box: rl.Rectangle) void {
    if (rl.checkCollisionPointRec(hud.View.screen().toView(rl.getMousePosition()), box))
        rl.drawRectangleLinesEx(box, 2, rl.Color.init(160, 145, 93, 255));
}

fn centeredX(font: rl.Font, box: rl.Rectangle, label: [:0]const u8, size: f32) f32 {
    return box.x + (box.width - hud.width(font, label, size, 0)) / 2;
}

fn button(font: rl.Font, box: rl.Rectangle, label: [:0]const u8, fill: rl.Color, ink: rl.Color, size: f32) void {
    rl.drawRectangleRec(box, fill);
    rl.drawTextEx(font, label, v2(centeredX(font, box, label, size), box.y + (box.height - size)/2), size, 0, ink);
    hoverOutline(box);
}

fn boundLabel(comptime binding: controls.Binding, pad: bool, comptime action: [:0]const u8) [:0]const u8 {
    const gamepad = comptime binding.hint(true) ++ "   " ++ action;
    const keyboard = comptime binding.hint(false) ++ "   " ++ action;
    return if (pad) gamepad else keyboard;
}

const Clip = hero_view.Clip;
const effects = std.enums.values(retro.Effect);
const presets = [_]Filter{ .ps1, .crt, .vhs, .game_boy, .default };
const reset_row = effects.len + presets.len;
const off_row = reset_row + 1;
const back_row = off_row + 1;
const filter_rows = back_row + 1;
const repeat_delay: f32 = 0.35;

const FilterEntry = union(enum) { effect: retro.Effect, preset: Filter, reset, off, close };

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

const Repeat = struct {
    dir: i8 = 0,
    wait: f32 = 0,

    fn step(r: *Repeat, minus: bool, plus: bool, minus_held: bool, plus_held: bool, dt: f32) i8 {
        if (plus != minus) {
            r.dir = if (plus) 1 else -1;
            r.wait = repeat_delay;
            return r.dir;
        }
        const held = controls.axisStep(plus_held, minus_held);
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

pub const State = struct {
    screen: Screen = .title,
    filter: retro.Settings = retro.Settings.fromPreset(.default),
    selected: Row = .start,
    return_to: Screen = .title,
    filters_from: Screen = .title,
    model_from: Screen = .title,
    orbit: hero_view.Orbit = .{},
    clip: Clip = .idle,
    looks: wardrobe.Looks = .{},
    store: ?*wardrobe.Store = null,
    draft_looks: wardrobe.Looks = .{},
    model: Model = .hero,
    slot: Part = .coat,
    generating: bool = false,
    generator_row: usize = 0,
    shoot_detail: bool = false,
    tuning: bool = false,
    panel: Panel = .color,
    active_slider: Slider = .hue,
    slider_drag: ?Slider = null,
    slider_repeat: Repeat = .{},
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
        s.slider_drag = null;
        s.slider_repeat = .{};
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

    fn selectSlot(s: *State, slot: Part) void {
        s.cancelInteraction();
        s.slot = slot;
        if (std.mem.indexOfScalar(Panel, Panel.available(slot), s.panel) == null) s.selectPanel(.color);
        if (s.generating) s.tuning = false;
        s.generating = false;
        s.shoot_detail = false;
    }

    pub fn selectModel(s: *State, model: Model) void {
        s.model = model;
        s.selectSlot(if (model == .hero) .coat else model.parts()[0]);
        s.orbit = .{ .pitch = hero_view.framing(model).pitch };
    }

    pub fn selectPanel(s: *State, panel: Panel) void {
        s.panel = panel;
        s.active_slider = panel.sliders()[0];
        s.cancelInteraction();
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
        if (kind == .tree and (input.confirm or (input.mouse_pressed and rl.checkCollisionPointRec(mouse, preview_action)))) {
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
        if (row != 0) s.generator_row = gen.wrapStep(s.generator_row, fields.len, row > 0);
        const dir = s.slider_repeat.step(input.left, input.right, input.left_held, input.right_held, dt);
        if (dir != 0) {
            s.draft_looks.generators.step(kind, s.generator_row, dir > 0);
            s.save_status = .idle;
        }
        return input.up or input.down or input.left or input.right or input.up_held or input.down_held or input.left_held or input.right_held;
    }

    fn saveMessage(s: *const State) [:0]const u8 {
        if (s.save_status == .failed) return "Save failed. Try again.";
        if (!std.meta.eql(s.looks, s.draft_looks)) return "Unsaved changes";
        return if (s.save_status == .saved) "Saved" else "";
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
        const mouse = view.toView(pointer);
        if (s.screen == .model) {
            if (input.back or input.pause or (input.mouse_pressed and rl.checkCollisionPointRec(mouse, modelBack(view)))) {
                s.screen = s.model_from;
                s.cancelInteraction();
                return false;
            }
            const click = input.mouse_pressed;
            if (input.save or (click and rl.checkCollisionPointRec(mouse, saveButton(view)))) {
                s.saveChanges();
                return false;
            }
            if (input.tune) {
                s.tuning = !s.tuning;
                s.cancelInteraction();
            }
            if (input.model) {
                s.selectModel(cycle(Model, s.model, true));
                return false;
            }
            if (click) for (std.enums.values(Model)) |model| {
                if (rl.checkCollisionPointRec(mouse, modelButton(model))) {
                    s.selectModel(model);
                    return false;
                }
            };
            const slots = s.model.parts();
            if (s.model.generator() != null and click and rl.checkCollisionPointRec(mouse, generatorTab(s.model))) {
                s.selectGenerator();
                return false;
            }
            if (input.part) {
                if (s.generating) s.selectSlot(slots[0]) else if (s.model.generator() != null and s.slot == slots[slots.len - 1])
                    s.selectGenerator()
                else s.selectSlot(gen.stepIn(Part, slots, s.slot, true));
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
            const dx = controls.axisStep(input.right_held or input.right, input.left_held or input.left);
            const dy = controls.axisStep(input.up_held or input.up, input.down_held or input.down);
            s.orbit.turn(@as(f32, @floatFromInt(dx)) * dt * 2, @as(f32, @floatFromInt(dy)) * dt * 1.5);
            if (input.mouse_pressed and mouse.x > rail and mouse.x < view.w - inspector) s.orbit_pointer = mouse;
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
                s.selectPanel(.color);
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
        if (input.panel) {
            s.selectPanel(gen.stepIn(Panel, Panel.available(s.slot), s.panel, true));
            return true;
        }
        if (click) for (Panel.available(s.slot)) |p| {
            if (rl.checkCollisionPointRec(mouse, panelButton(view, p, s.slot))) {
                s.selectPanel(p);
                return true;
            }
        };
        const m = wardrobe.material(&s.draft_looks, s.slot);
        if (s.panel == .color and (input.reset_color or (click and rl.checkCollisionPointRec(mouse, resetButton(view))))) {
            m.resetGrade();
            s.save_status = .idle;
            s.cancelInteraction();
            return true;
        }
        if (s.panel == .texture and click) for (patterns) |pattern| {
            if (rl.checkCollisionPointRec(mouse, swatchButton(view, pattern))) {
                m.pattern = pattern;
                s.save_status = .idle;
                return true;
            }
        };
        if (input.pattern) {
            s.selectPanel(.texture);
            m.pattern = cycle(Pattern, m.pattern, true);
            s.save_status = .idle;
        }
        if (s.model == .hero and (input.confirm or (click and rl.checkCollisionPointRec(mouse, preview_action)))) {
            s.clip = cycle(Clip, s.clip, true);
            s.orbit_pointer = null;
            return true;
        }
        return s.editSliders(input, mouse, view, dt);
    }

    fn editSliders(s: *State, input: MenuInput, mouse: rl.Vector2, view: hud.View, dt: f32) bool {
        if (input.mouse_pressed) {
            s.tuning = false;
            for (s.panel.sliders()) |slider| {
                if (!rl.checkCollisionPointRec(mouse, sliderRow(view, slider))) continue;
                s.tuning = true;
                s.active_slider = slider;
                s.slider_drag = slider;
                s.orbit_pointer = null;
                break;
            }
        }
        if (s.slider_drag) |slider| {
            if (input.mouse_pressed or input.mouse_down or input.mouse_released) {
                const track = sliderTrack(view, slider);
                wardrobe.material(&s.draft_looks, s.slot).setChannel(slider, @intFromFloat(@round(255 * std.math.clamp((mouse.x - track.x) / track.width, 0, 1))));
                s.save_status = .idle;
            }
            if (!input.mouse_down or input.mouse_released) s.slider_drag = null;
            return true;
        }
        if (!s.tuning) return false;
        const move = s.vertical.step(input.up, input.down, input.up_held, input.down_held, dt);
        if (move != 0) {
            s.active_slider = gen.stepIn(Slider, s.panel.sliders(), s.active_slider, move > 0);
        }
        const dir = s.slider_repeat.step(input.left, input.right, input.left_held, input.right_held, dt);
        if (dir != 0) {
            const m = wardrobe.material(&s.draft_looks, s.slot);
            const value = m.channel(s.active_slider).*;
            const step: i16 = if (s.active_slider.isRgb()) 1 else 3;
            const next: u8 = @intCast(std.math.clamp(@as(i16, value) + dir * step, 0, 255));
            const neutral = wardrobe.neutral;
            const crosses_zero = (value < neutral and next > neutral) or (value > neutral and next < neutral);
            m.setChannel(s.active_slider, if (s.panel != .texture and crosses_zero) neutral else next);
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
                if (i != s.filter_row) s.resetDial();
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
            s.filter_row = gen.wrapStep(s.filter_row, filter_rows, vertical > 0);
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
                delta = @as(f32, @floatFromInt(press)) * (if (input.coarse) @as(f32, 0.10) else 0.01);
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
        if (s.screen == .playing) return;
        const view = hud.View.begin();
        defer rl.endMode2D();
        if (s.screen == .model) {
            s.drawEditor(font, view, pad);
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
        hud.label(font, if (pad) titleHint(true) else titleHint(false), box.x + 29, box.y + Layout.height - 40, 17, 0, hud.gild);
    }

    fn titleHint(comptime pad: bool) [:0]const u8 {
        return comptime (if (pad) "D-pad" else "Arrows") ++ "   Move     " ++ bindings.confirm.hint(pad) ++ "   Select";
    }

    fn filterHint(comptime pad: bool) [:0]const u8 {
        return comptime (if (pad) "D-pad" else "Left / Right") ++ "   Adjust      " ++ bindings.coarse.hint(pad) ++ "   10% steps      " ++ bindings.back.hint(pad) ++ "   Close";
    }

    fn drawEditor(s: *const State, font: rl.Font, view: hud.View, pad: bool) void {
        const tile = rl.Color.init(52, 65, 58, 255);
        hud.rect(0, 0, rail, view.h, forest);
        hud.rect(view.w - inspector, 0, inspector, view.h, pale);
        hud.rect(view.w - inspector, 0, 1, view.h, rule);
        rl.drawTextEx(font, "Model Editor", v2(rail_x, 16), 32, 0, pale);
        hud.rect(rail_x, 59, rail_w, 1, moss_ink);
        rl.drawTextEx(font, "Models", v2(rail_x, 69), 22, 0, pale);
        rl.drawTextEx(font, bindings.model.hint(pad), v2(200, 72), 17, 0, muted);
        for (std.enums.values(Model)) |model| {
            const selected = model == s.model;
            const box = modelButton(model);
            button(font, box, if (model == .bloat) "Bloat" else model.name(), if (selected) pale else tile, if (selected) forest else pale, 20);
        }
        hud.rect(rail_x, models_bottom + 14, rail_w, 1, moss_ink);
        rl.drawTextEx(font, "Parts", v2(rail_x, models_bottom + 22), 22, 0, pale);
        rl.drawTextEx(font, bindings.part.hint(pad), v2(194, models_bottom + 26), 17, 0, muted);
        for (s.model.parts(), 0..) |slot, i| {
            const box = partButton(i);
            const selected = !s.generating and s.slot == slot;
            rl.drawRectangleRec(box, if (selected) pale else tile);
            hud.rect(box.x + 9, box.y + 8, 17, 17, wardrobe.materialOf(s.draft_looks, slot).colorChip());
            rl.drawTextEx(font, slot.name(), v2(box.x + 36, box.y + 5), 21, 0, if (selected) forest else pale);
            hoverOutline(box);
        }
        if (s.model.generator() != null) {
            button(font, generatorTab(s.model), "Generator", if (s.generating) pale else tile, if (s.generating) forest else pale, 21);
        }

        const ix = inspectorX(view);
        rl.drawTextEx(font, s.model.name(), v2(ix, 18), 18, 0, moss_ink);
        var title_buf: [48]u8 = undefined;
        const title = if (s.generating) "Generator" else std.fmt.bufPrintZ(&title_buf, "{s} material", .{s.slot.name()}) catch unreachable;
        rl.drawTextEx(font, title, v2(ix, 39), 29, 0, pen);
        if (s.generating) s.drawGenerator(font, view) else s.drawMaterial(font, view, pad);
        const toggle = if (s.tuning) boundLabel(bindings.tune, pad, "Orbit") else boundLabel(bindings.tune, pad, "Adjust");
        hud.rect(ix, view.h - 85, inspector_w, 1, rule);
        rl.drawTextEx(font, toggle, v2(ix, view.h - 72), 20, 0, pen);
        rl.drawTextEx(font, if (s.tuning) "Up/down select   Left/right edit" else if (pad) "D-pad or stick to rotate" else "Drag the preview to rotate", v2(ix, view.h - 44), 17, 0, moss_ink);
        rl.drawTextEx(font, s.saveMessage(), v2(rail_x, view.h - 129), 17, 0, pale);
        const save = boundLabel(bindings.save, pad, bindings.save.name);
        button(font, saveButton(view), save, rl.Color.init(210, 222, 167, 255), forest, 23);
        button(font, modelBack(view), boundLabel(bindings.back, pad, bindings.back.name), tile, pale, 19);
        if (s.model == .hero or (s.generating and s.model == .tree)) {
            var buf: [64]u8 = undefined;
            const action = if (s.model == .hero) s.clip.name() else if (s.shoot_detail) "View whole tree" else "Inspect leaf spray";
            const label = std.fmt.bufPrintZ(&buf, "{s}   {s}  >", .{ bindings.confirm.hint(pad), action }) catch unreachable;
            button(font, preview_action, label, forest, pale, 20);
        }
    }

    fn drawGenerator(s: *const State, font: rl.Font, view: hud.View) void {
        const kind = s.model.generator().?;
        for (gen.rows(kind), 0..) |field, i| {
            const box = generatorRow(view, i);
            const active = s.generator_row == i;
            const ink = if (active) pale else pen;
            rl.drawRectangleRec(box, if (active) moss_ink else row_fill);
            var label: [40]u8 = undefined;
            rl.drawTextEx(font, gen.display(field, &label), v2(box.x + 8, box.y + 3), 17, 0, ink);
            const option = s.draft_looks.generators.value(kind, i, &label);
            rl.drawTextEx(font, option, v2(centeredX(font, box, option, 23), box.y + 22), 23, 0, ink);
            rl.drawTextEx(font, "<", v2(box.x + 9, box.y + 22), 21, 0, ink);
            rl.drawTextEx(font, ">", v2(box.x + box.width - 20, box.y + 22), 21, 0, ink);
            hoverOutline(box);
        }
        const end = generatorRow(view, gen.rows(kind).len);
        rl.drawTextEx(font, s.draft_looks.generators.description(kind, s.generator_row), v2(end.x, end.y + 6), 18, 0, moss_ink);
    }

    fn drawMaterial(s: *const State, font: rl.Font, view: hud.View, pad: bool) void {
        var material = wardrobe.materialOf(s.draft_looks, s.slot);
        const x = inspectorX(view);
        const panels = Panel.available(s.slot);
        for (panels) |p| {
            const selected = p == s.panel;
            button(font, panelButton(view, p, s.slot), switch(p){.color => "Color", .texture => "Texture", .variation => "Variation"}, if (selected) forest else rule, if (selected) pale else pen, if (panels.len > 2) 17 else 21);
        }
        if (s.panel == .color) {
            rl.drawTextEx(font, "Adjustments", v2(x, 132), 23, 0, pen);
            rl.drawTextEx(font, "Base dye", v2(x, 357), 23, 0, pen);
            hud.rect(x + 200, 359, 33, 20, rl.Color.init(material.red, material.green, material.blue, 255));
            hud.rect(x + 202, 43, 31, 23, material.colorChip());
            button(font, resetButton(view), boundLabel(bindings.reset_color, pad, bindings.reset_color.name), rl.Color.init(228, 222, 202, 255), pen, 18);
        } else if (s.panel == .variation) {
            const label: [:0]const u8 = switch (s.model.generator().?) { .grass => "Across tufts", .snag => "Across snags", .tree => "Across trees" };
            rl.drawTextEx(font, label, v2(x, 132), 23, 0, pen);
            rl.drawTextEx(font, "Generated colors", v2(x, 398), 22, 0, pen);
            for (0..5) |row| for (0..13) |col| {
                const h = @as(f32,@floatFromInt(col));
                const v = @as(f32,@floatFromInt(row));
                hud.rect(x + 18*h, 434 + 10*v, 18, 10, material.variantChip(h/12, 1 - v/4));
            };
        } else {
            rl.drawTextEx(font, "Pattern", v2(x, 132), 23, 0, pen);
            rl.drawTextEx(font, bindings.pattern.hint(pad), v2(x + 211, 136), 17, 0, moss_ink);
            const inks = material.inks(s.slot);
            for (patterns) |p| {
                const box = swatchButton(view, p);
                const selected = p == material.pattern;
                rl.drawRectangleRec(box, if (selected) moss_ink else row_fill);
                for (0..wardrobe.tile_side) |py| for (0..wardrobe.tile_side) |px| {
                    hud.rect(box.x + 7 + 3 * @as(f32, @floatFromInt(px)), box.y + 6 + 3 * @as(f32, @floatFromInt(py)), 3, 3, inks[p.pixel(px, py)]);
                };
                rl.drawTextEx(font, p.name(), v2(box.x + 43, box.y + 7), 21, 0, if (selected) pale else pen);
                hoverOutline(box);
            }
            rl.drawTextEx(font, "Surface", v2(x, 340), 23, 0, pen);
        }

        for (s.panel.sliders()) |slider| {
            const box = sliderRow(view, slider);
            const track = sliderTrack(view, slider);
            const active = s.tuning and s.active_slider == slider;
            if (active) rl.drawRectangleRec(box, rl.Color.init(224, 229, 207, 255));
            const value = material.channel(slider).*;
            rl.drawTextEx(font, slider.name(), v2(box.x + 8, box.y + 1), 20, 0, pen);
            var buf: [18]u8 = undefined;
            const number = slider.valueText(value, &buf);
            rl.drawTextEx(font, number, v2(box.x + box.width - 8 - rl.measureTextEx(font, number, 19, 0).x, box.y + 2), 19, 0, pen);
            const end = track.width * wardrobe.unit(value);
            rl.drawRectangleRec(track, rule);
            const color = switch (slider) {
                .red => rl.Color.init(169, 82, 68, 255), .green => moss_ink, .blue => rl.Color.init(79, 106, 144, 255), else => moss_ink,
            };
            if (slider.isGrade()) {
                const bands = 36;
                var sample = material;
                for (0..bands) |i| {
                    const u = @as(f32, @floatFromInt(i)) / (bands - 1);
                    sample.channel(slider).* = @intFromFloat(@round(255*u));
                    hud.rect(track.x + @as(f32, @floatFromInt(i)) * track.width / bands, track.y,
                        track.width / bands + 0.5, track.height, sample.colorChip());
                }
            } else hud.rect(track.x, track.y, end, track.height, color);
            if (slider.isGrade())
                hud.rect(track.x + track.width * wardrobe.unit(wardrobe.neutral), track.y - 2, 1, 9, pen);
            hud.rect(track.x + end - 3, track.y - 4, 6, 13, pen);
        }
        rl.drawTextEx(font, boundLabel(bindings.panel, pad, bindings.panel.name), v2(x, 595), 17, 0, moss_ink);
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
            const name: [:0]const u8 = switch (FilterPanel.entry(i)) {
                .effect => |e| blk: {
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
                },
                .preset => |preset| std.fmt.bufPrintZ(&buf, "Preset   {s}", .{preset.displayName()}) catch unreachable,
                .reset => "Reset to Default",
                .off => "All Off",
                .close => "Close",
            };
            hud.label(font, name, b.x + 23, b.y + 1, 20, 0, if (selected) hud.ivory else dim);
        }
        hud.rect(p.x + 35, p.y + height - 35, width - 70, 1, hud.bronze);
        hud.center(font, if (pad) filterHint(true) else filterHint(false), p.x + width / 2, p.y + height - 30, 16, 0, hud.gild);
    }
};

test "Cinder startup and reset restore the selected filter mix" {
    var s = State{};
    const startup = s.filter;
    const expected = retro.Settings.fromPreset(.default);
    try std.testing.expectEqual(expected, startup);
    for (effects) |effect| {
        const percent: f32 = switch (effect) {
            .bloom => 50, .scanlines, .vignette => 30, .pixelate, .chroma, .depth_blur => 20, .dither => 15,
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
    try std.testing.expect(s.draft_looks.coat.hue > 128);
    const track = sliderTrack(hud.View.fromPixels(size), .red);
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
            try std.testing.expect(std.mem.indexOfScalar(Part, model.parts(), part) != null);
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
    const floor = modelButton(.floor);
    const previous = v2(floor.x + 8, floor.y + 10);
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

test "color controls edit the selected part and reset independently of dye and texture" {
    const size = v2(1000, 720);
    const view = hud.View.fromPixels(size);
    var s = State{ .screen = .model };
    s.selectModel(.tree);
    _ = s.update(.{ .part = true }, false, v2(0,0), size, 0);
    try std.testing.expectEqual(Part.leaves, s.slot);
    const original = s.draft_looks.leaves;
    for ([_]Slider{ .hue, .saturation, .contrast, .brightness, .red }) |slider| {
        const track = sliderTrack(view, slider);
        _ = s.update(.{ .mouse_pressed = true, .mouse_released = true }, false, v2(track.x + track.width, track.y), size, 0);
        try std.testing.expectEqual(@as(u8, 255), s.draft_looks.leaves.channel(slider).*);
    }
    _ = s.update(.{ .reset_color = true }, true, v2(0,0), size, 0);
    var expected = original;
    expected.red = 255;
    try std.testing.expectEqual(expected, s.draft_looks.leaves);
    try std.testing.expectEqual(s.looks.bark, s.draft_looks.bark);
    _ = s.update(.{ .panel = true }, true, v2(0,0), size, 0);
    try std.testing.expectEqual(Panel.texture, s.panel);
    _ = s.update(.{ .right = true }, true, v2(0,0), size, 0);
    try std.testing.expect(s.draft_looks.leaves.smoothness > original.smoothness);
}

test "plant variation ranges edit and save independently for the selected part" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("src/assets");
    var store = wardrobe.Store{ .root = tmp.dir };
    var s = State{ .store = &store, .screen = .model };
    s.selectModel(.tree);
    s.selectSlot(.leaves);
    const size = v2(1000, 720);
    const view = hud.View.fromPixels(size);
    const tab = panelButton(view, .variation, s.slot);
    _ = s.update(.{ .mouse_pressed = true }, false, v2(tab.x + 4, tab.y + 4), size, 0);
    try std.testing.expectEqual(Panel.variation, s.panel);
    for (s.panel.sliders(), [_]u8{ 103, 134, 112, 150 }) |slider, value| {
        const track = sliderTrack(view, slider);
        const pos = v2(track.x + track.width * wardrobe.unit(value), track.y);
        _ = s.update(.{ .mouse_pressed = true, .mouse_released = true }, false, pos, size, 0);
        try std.testing.expectEqual(value, s.draft_looks.leaves.channel(slider).*);
    }
    _ = s.update(.{ .save = true }, true, v2(0, 0), size, 0);
    const saved = try store.load();
    try std.testing.expectEqual(s.draft_looks.leaves, saved.leaves);
    try std.testing.expectEqual((wardrobe.Looks{}).bark, saved.bark);
    s.selectModel(.hero);
    try std.testing.expectEqual(Panel.color, s.panel);
}

test "directional variation edits reach neutral in either direction" {
    var s = State{ .screen = .model };
    s.selectModel(.tree);
    s.selectSlot(.leaves);
    s.selectPanel(.variation);
    s.tuning = true;
    const pos = v2(0, 0);
    const size = v2(1000, 720);
    for (s.panel.sliders()) |slider| {
        s.active_slider = slider;
        const lower = slider == .hue_low or slider == .value_low;
        s.draft_looks.leaves.hue_low = 0;
        s.draft_looks.leaves.hue_high = 255;
        s.draft_looks.leaves.value_low = 0;
        s.draft_looks.leaves.value_high = 255;
        for (0..43) |_| {
            _ = s.update(.{ .right = lower, .left = !lower }, true, pos, size, 0);
        }
        try std.testing.expectEqual(@as(u8, 128), s.draft_looks.leaves.channel(slider).*);
    }
}
