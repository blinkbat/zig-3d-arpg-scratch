const arena = @import("arena.zig");
const calc = @import("calc.zig");
const std = @import("std");
const rl = @import("raylib");
const hud = @import("hud.zig");
const controls = @import("controls.zig");
const hero_view = @import("hero_view.zig");
const wardrobe = @import("wardrobe.zig");
const gen = @import("generation.zig");
const editor = @import("editor.zig");
const editor_input = @import("editor_input.zig");
const MenuInput = controls.MenuInput;
const bindings = controls.bindings;
const Pattern = wardrobe.Pattern;
const Part = wardrobe.Part;
const Slider = wardrobe.Slider;
const Model = wardrobe.Model;
const Looks = wardrobe.Looks;
const toByte = calc.toByte;
const patterns = std.enums.values(Pattern);
const v2 = rl.Vector2.init;
const ui = @import("editor_ui.zig");
const world = @import("world.zig");
const Size = ui.Size;
const inspector_w = ui.inspector_w;
const inspectorX = ui.inspectorX;
const forest = ui.forest;
const tile = ui.tile;
const moss_ink = ui.moss_ink;
const pale = ui.pale;
const pen = ui.pen;
const rule = ui.rule;
const row_fill = ui.row_fill;
const button = ui.button;
const hoverOutline = ui.hoverOutline;
const text = ui.text;
const top: f32 = 72;

pub const Panel = enum {
    color,
    texture,
    variation,
    strata,

    fn available(part: Part) []const Panel {
        if (part.varied()) return &.{ .color, .texture, .variation };
        return if (part.layered()) &.{ .color, .texture, .strata } else &.{ .color, .texture };
    }

    pub fn sliders(p: Panel) []const Slider {
        return switch (p) {
            .color => &(wardrobe.grade_sliders ++ wardrobe.rgb_sliders),
            .texture => &wardrobe.texture_sliders,
            .variation => &wardrobe.variation_sliders,
            .strata => &wardrobe.strata_sliders,
        };
    }
};

fn variationHeading(model: Model) ?[:0]const u8 {
    return switch (model) {
        .grass => "Across tufts",
        .snag => "Across snags",
        .ruins => "Across ruins",
        .brazier => "Across braziers",
        .tree => "Across trees",
        .hero, .pib, .slime, .bloat, .golem, .bird, .floor, .cracked_soul, .chest => null,
    };
}

test "every model with a varied part has a Variation heading" {
    for (std.enums.values(Model)) |model| {
        var varied = false;
        for (model.parts()) |part| varied = varied or part.varied();
        try testing.expectEqual(varied, variationHeading(model) != null);
    }
}

pub const leaf_spray_pitch: f32 = 0.72;

fn defaultSlot(model: Model) Part {
    return if (model == .hero) .coat else model.parts()[0];
}

const SliderGroup = struct {
    sliders: []const Slider,
    first: f32,
    pitch: f32,

    fn row(g: SliderGroup, i: usize) f32 {
        return g.first + @as(f32, @floatFromInt(i)) * g.pitch;
    }

    fn end(g: SliderGroup) f32 {
        return g.row(g.sliders.len);
    }
};
const heading_y = top + 132;
const grade_group = SliderGroup{ .sliders = &wardrobe.grade_sliders, .first = heading_y + 29, .pitch = 47 };
const dye_heading_y = grade_group.end() + 8;
const rgb_group = SliderGroup{ .sliders = &wardrobe.rgb_sliders, .first = dye_heading_y + 33, .pitch = 45 };
const swatch_top = heading_y + 30;
const swatch_pitch = 42;
const swatch_columns = 2;
const surface_heading_y = swatch_top + swatch_pitch * ((patterns.len + swatch_columns - 1) / swatch_columns) + 10;
const texture_group = SliderGroup{ .sliders = Panel.texture.sliders(), .first = surface_heading_y + 31, .pitch = 51 };
const variation_group = SliderGroup{ .sliders = Panel.variation.sliders(), .first = heading_y + 34, .pitch = 54 };
const chips_heading_y = variation_group.end() + 16;
const strata_group = SliderGroup{ .sliders = Panel.strata.sliders(), .first = variation_group.first, .pitch = variation_group.pitch };

// The Generator tab follows the parts only in the viewer; on the map each object's generator is on the Object tab.
fn tabCount(model: Model, isolated: bool) usize {
    return model.parts().len + @intFromBool(isolated and model.generator() != null);
}

const caption_y = top + 22;

fn heading(font: rl.Font, x: f32, caption: [:0]const u8, title: [:0]const u8) void {
    text(font, caption, x, caption_y, Size.caption, moss_ink);
    text(font, title, x, caption_y + 16, Size.heading, pen);
}

pub fn partButton(view: hud.View, model: Model, isolated: bool, index: usize) rl.Rectangle {
    return ui.cell(rl.Rectangle.init(inspectorX(view), 56, inspector_w - ui.tab_gap, 28), ui.tab_gap, tabCount(model, isolated), index);
}

pub fn generatorTab(view: hud.View, model: Model) rl.Rectangle {
    return partButton(view, model, true, model.parts().len);
}

pub fn defaultsButton(view: hud.View) rl.Rectangle {
    return rl.Rectangle.init(inspectorX(view), view.h - 92, inspector_w, 44);
}

fn clearButton(view: hud.View) rl.Rectangle {
    return rl.Rectangle.init(inspectorX(view), view.h - 136, inspector_w, 31);
}

pub fn panelButton(view: hud.View, p: Panel, part: Part) rl.Rectangle {
    const panels = Panel.available(part);
    const pitch = @ceil(inspector_w / @as(f32, @floatFromInt(panels.len)));
    const span = pitch * @as(f32, @floatFromInt(panels.len)) - ui.tab_gap;
    return ui.cell(rl.Rectangle.init(inspectorX(view), 86 + top, span, 33), ui.tab_gap, panels.len, std.mem.indexOfScalar(Panel, panels, p).?);
}

pub fn generatorRow(view: hud.View, i: usize) rl.Rectangle {
    return ui.choiceRect(view, 89 + top, i);
}

fn swatchButton(view: hud.View, pattern: Pattern) rl.Rectangle {
    const i = @intFromEnum(pattern);
    const row = rl.Rectangle.init(inspectorX(view), swatch_top + swatch_pitch * @as(f32, @floatFromInt(i / swatch_columns)), inspector_w, 37);
    return ui.cell(row, 3, swatch_columns, i % swatch_columns);
}

const slider_text = ui.RowText{ .label_x = 8, .label_size = Size.button, .value_inset = 8, .value_y = 2 };

fn sliderRow(view: hud.View, slider: Slider) rl.Rectangle {
    const y = for ([_]SliderGroup{ grade_group, rgb_group, texture_group, variation_group, strata_group }) |group| {
        if (std.mem.indexOfScalar(Slider, group.sliders, slider)) |i| break group.row(i);
    } else unreachable;
    return rl.Rectangle.init(inspectorX(view), y, inspector_w, 42);
}

pub fn sliderTrack(view: hud.View, slider: Slider) rl.Rectangle {
    const b = sliderRow(view, slider);
    return rl.Rectangle.init(b.x + 8, b.y + 31, b.width - 16, 5);
}

fn resetButton(view: hud.View) rl.Rectangle {
    return rl.Rectangle.init(inspectorX(view), rgb_group.end() + 26, inspector_w, 31);
}

pub fn previewAction(view: hud.View) rl.Rectangle {
    return rl.Rectangle.init(inspectorX(view) - 260, ui.footerY(view), 240, 35);
}

fn ownMark(x: f32, y: f32, height: f32) void {
    hud.rect(x - 10, y + 4, 4, height - 8, forest);
}

const Repeat = controls.Repeat;

pub const Clip = hero_view.Clip;

pub const Look = struct {
    model: Model = .hero,
    slot: Part = defaultSlot(.hero),
    generating: bool = false,
    generator_row: usize = 0,
    shoot_detail: bool = false,
    tuning: bool = false,
    panel: Panel = .color,
    active_slider: Slider = .hue,
    slider_drag: ?Slider = null,
    slider_repeat: Repeat = .{},
    vertical: Repeat = .{},
    orbit: hero_view.Orbit = .{},
    orbit_pointer: ?rl.Vector2 = null,
    clip: Clip = .idle,
    isolated: bool = false,
    // The editor gesture this tab's own-look edits opened; it ends when the edit settles.
    tailor_gesture: ?u32 = null,

    pub fn cancelInteraction(l: *Look) void {
        l.orbit_pointer = null;
        l.slider_drag = null;
        l.slider_repeat = .{};
        l.vertical = .{};
    }

    pub fn setIsolated(l: *Look, isolated: bool) void {
        l.cancelInteraction();
        l.isolated = isolated;
    }

    pub fn selectSlot(l: *Look, slot: Part) void {
        l.cancelInteraction();
        l.slot = slot;
        if (std.mem.indexOfScalar(Panel, Panel.available(slot), l.panel) == null) l.selectPanel(.color);
        if (l.generating) l.tuning = false;
        l.generating = false;
        l.shoot_detail = false;
    }

    pub fn selectModel(l: *Look, model: Model) void {
        if (model == l.model) return;
        l.model = model;
        if (model.parts().len != 0) l.selectSlot(defaultSlot(model)) else {
            l.cancelInteraction();
            l.generating = false;
            l.tuning = false;
        }
        l.orbit = .{ .pitch = hero_view.framing(model).pitch };
    }

    pub fn selectPanel(l: *Look, panel: Panel) void {
        l.panel = panel;
        l.active_slider = panel.sliders()[0];
        l.cancelInteraction();
    }

    pub fn selectGenerator(l: *Look) void {
        l.cancelInteraction();
        l.generating = true;
        l.tuning = true;
        l.generator_row = 0;
    }

    pub fn dragging(l: *const Look) bool {
        return l.slider_drag != null;
    }

    fn offersPreviewAction(l: *const Look) bool {
        return l.isolated and (l.model == .hero or (l.generating and l.model == .tree));
    }

    fn toggleTuning(l: *Look, input: MenuInput) void {
        if (!input.tune) return;
        l.tuning = !l.tuning;
        l.cancelInteraction();
    }

    fn clickedPart(l: *const Look, click: bool, mouse: rl.Vector2, view: hud.View, isolated: bool) ?Part {
        if (!click) return null;
        for (l.model.parts(), 0..) |slot, index| {
            if (rl.checkCollisionPointRec(mouse, partButton(view, l.model, isolated, index))) return slot;
        }
        return null;
    }

    pub fn update(l: *Look, draft: *Looks, input: MenuInput, mouse: rl.Vector2, view: hud.View, dt: f32) void {
        const click = input.mouse_pressed;
        l.toggleTuning(input);
        if (input.model) return l.selectModel(controls.cycle(Model, l.model, true));
        const slots = l.model.parts();
        if (slots.len == 0) return;
        if (l.model.generator() != null and click and rl.checkCollisionPointRec(mouse, generatorTab(view, l.model))) return l.selectGenerator();
        if (input.part) {
            if (l.generating) l.selectSlot(slots[0]) else if (l.model.generator() != null and l.slot == slots[slots.len - 1])
                l.selectGenerator()
            else
                l.selectSlot(controls.stepIn(Part, slots, l.slot, true));
            return;
        }
        if (l.clickedPart(click, mouse, view, true)) |slot| return l.selectSlot(slot);
        if (l.offersPreviewAction() and (input.confirm or (click and rl.checkCollisionPointRec(mouse, previewAction(view))))) {
            if (l.model == .hero) {
                l.clip = controls.cycle(Clip, l.clip, true);
            } else {
                l.shoot_detail = !l.shoot_detail;
                if (l.shoot_detail) l.orbit.pitch = leaf_spray_pitch;
            }
            return;
        }
        if (l.generating) l.editGenerator(draft, input, mouse, view, dt) else l.editMaterial(draft, input, mouse, view, dt);
    }

    pub fn orbitIsolated(l: *Look, input: MenuInput, mouse: rl.Vector2, view: hud.View, dt: f32) void {
        if (!l.tuning) {
            const dx = controls.axisStep(input.right_held or input.right, input.left_held or input.left);
            const dy = controls.axisStep(input.up_held or input.up, input.down_held or input.down);
            l.orbit.turn(@as(f32, @floatFromInt(dx)) * dt * 2, @as(f32, @floatFromInt(dy)) * dt * 1.5);
        }
        if (input.mouse_pressed and ui.inViewport(view, mouse.x)) l.orbit_pointer = mouse;
        if (l.orbit_pointer) |prev| {
            if (input.mouse_down or input.mouse_released) l.orbit.turn((prev.x - mouse.x) * 0.009, (mouse.y - prev.y) * 0.009);
            l.orbit_pointer = if (input.mouse_down) mouse else null;
        }
    }

    fn editGenerator(l: *Look, draft: *Looks, input: MenuInput, mouse: rl.Vector2, view: hud.View, dt: f32) void {
        const kind = l.model.generator().?;
        const fields = gen.rows(kind);
        if (input.mouse_pressed) for (0..fields.len) |i| {
            const box = generatorRow(view, i);
            if (rl.checkCollisionPointRec(mouse, box)) {
                l.generator_row = i;
                draft.generators.step(kind, i, ui.choiceForward(box, mouse));
                l.cancelInteraction();
                return;
            }
        };
        if (!l.tuning) return;
        const row = l.vertical.step(input.up, input.down, input.up_held, input.down_held, dt);
        if (row != 0) l.generator_row = controls.wrapStep(l.generator_row, fields.len, row > 0);
        const dir = l.slider_repeat.step(input.left, input.right, input.left_held, input.right_held, dt);
        if (dir != 0) draft.generators.step(kind, l.generator_row, dir > 0);
    }

    fn editMaterial(l: *Look, draft: *Looks, input: MenuInput, mouse: rl.Vector2, view: hud.View, dt: f32) void {
        const click = input.mouse_pressed;
        if (input.panel) return l.selectPanel(controls.stepIn(Panel, Panel.available(l.slot), l.panel, true));
        if (click) for (Panel.available(l.slot)) |p| {
            if (rl.checkCollisionPointRec(mouse, panelButton(view, p, l.slot))) return l.selectPanel(p);
        };
        const m = wardrobe.material(draft, l.slot);
        if (l.panel == .color and click and rl.checkCollisionPointRec(mouse, resetButton(view))) {
            m.resetGrade();
            l.cancelInteraction();
            return;
        }
        if (l.panel == .texture and click) for (patterns) |pattern| {
            if (rl.checkCollisionPointRec(mouse, swatchButton(view, pattern))) {
                m.pattern = pattern;
                return;
            }
        };
        if (input.pattern) {
            l.selectPanel(.texture);
            m.pattern = controls.cycle(Pattern, m.pattern, true);
        }
        l.editSliders(draft, input, mouse, view, dt);
    }

    fn editSliders(l: *Look, draft: *Looks, input: MenuInput, mouse: rl.Vector2, view: hud.View, dt: f32) void {
        if (input.mouse_pressed) {
            l.tuning = false;
            for (l.panel.sliders()) |slider| {
                if (!rl.checkCollisionPointRec(mouse, sliderRow(view, slider))) continue;
                l.tuning = true;
                l.active_slider = slider;
                l.slider_drag = slider;
                l.orbit_pointer = null;
                break;
            }
        }
        if (l.slider_drag) |slider| {
            if (input.mouse_pressed or input.mouse_down or input.mouse_released) {
                const track = sliderTrack(view, slider);
                wardrobe.setChannel(draft, l.slot, slider, toByte(hud.trackFraction(track, mouse.x)));
            }
            if (!input.mouse_down or input.mouse_released) l.slider_drag = null;
            return;
        }
        if (!l.tuning) return;
        const move = l.vertical.step(input.up, input.down, input.up_held, input.down_held, dt);
        if (move != 0) l.active_slider = controls.stepIn(Slider, l.panel.sliders(), l.active_slider, move > 0);
        const dir = l.slider_repeat.step(input.left, input.right, input.left_held, input.right_held, dt);
        if (dir != 0) {
            const value = wardrobe.valueOf(draft.*, l.slot, l.active_slider);
            const step: i16 = if (l.active_slider.isRgb()) 1 else 3;
            const next: u8 = @intCast(std.math.clamp(@as(i16, value) + dir * step, 0, 255));
            const neutral = wardrobe.neutral;
            const crosses_zero = (value < neutral and next > neutral) or (value > neutral and next < neutral);
            wardrobe.setChannel(draft, l.slot, l.active_slider, if (l.panel != .texture and crosses_zero) neutral else next);
        }
    }

    fn wearer(l: *const Look, e: *const editor.Editor) ?world.Placement {
        const p = e.firstPlacement() orelse return null;
        return if (editor.Editor.tailoredAs(p.kind, l.model)) p else null;
    }

    const Selection = struct { wearers: usize = 0, owns_slot: bool = false };

    fn selection(l: *const Look, e: *const editor.Editor) Selection {
        var result = Selection{};
        for (e.selection.items) |id| {
            const p = e.map.at(id) orelse continue;
            if (!editor.Editor.tailoredAs(p.kind, l.model)) continue;
            result.wearers += 1;
            result.owns_slot = result.owns_slot or !p.tailoring.of(l.slot).empty();
        }
        return result;
    }

    pub fn updateObject(l: *Look, e: *editor.Editor, defaults: Looks, input: MenuInput, mouse: rl.Vector2, view: hud.View, dt: f32, area: *arena.Arena) !void {
        try l.editObject(e, defaults, input, mouse, view, dt, area);
        const stepping = l.tuning and (input.left_held or input.right_held);
        if (!l.dragging() and !stepping) try l.settle(e);
    }

    pub fn settle(l: *Look, e: *editor.Editor) !void {
        const serial = l.tailor_gesture orelse return;
        l.tailor_gesture = null;
        if (e.gesture != null and e.gesture_serial == serial) try e.endGesture();
    }

    fn editObject(l: *Look, e: *editor.Editor, defaults: Looks, input: MenuInput, mouse: rl.Vector2, view: hud.View, dt: f32, area: *arena.Arena) !void {
        const p = l.wearer(e) orelse return;
        if (l.generating) l.selectSlot(defaultSlot(l.model));
        l.toggleTuning(input);
        const click = input.mouse_pressed;
        if (input.part) return l.selectSlot(controls.stepIn(Part, l.model.parts(), l.slot, true));
        if (l.clickedPart(click, mouse, view, false)) |slot| return l.selectSlot(slot);
        if (click and rl.checkCollisionPointRec(mouse, clearButton(view)) and l.selection(e).owns_slot) {
            l.cancelInteraction();
            return e.untailor(l.slot);
        }
        var worn = p.tailoring.over(defaults, l.model);
        const before = wardrobe.materialOf(worn, l.slot);
        l.editMaterial(&worn, input, mouse, view, dt);
        const after = wardrobe.materialOf(worn, l.slot);
        if (std.meta.eql(before, after)) return;
        const own = if (l.tailor_gesture) |serial| e.continuesGesture(serial) else false;
        if (!own) try e.beginGesture();
        if (try e.tailor(l.slot, before, after, area)) {
            l.tailor_gesture = e.gesture_serial;
        } else {
            l.tailor_gesture = null;
            l.cancelInteraction();
        }
    }

    fn drawParts(l: *const Look, looks: Looks, font: rl.Font, view: hud.View, defaults: bool) void {
        for (l.model.parts(), 0..) |slot, i| {
            const box = partButton(view, l.model, defaults, i);
            const selected = !l.generating and l.slot == slot;
            rl.drawRectangleRec(box, if (selected) forest else tile);
            const labeled = 24 + hud.width(font, slot.name(), Size.tab, 0) <= box.width;
            hud.rect(if (labeled) box.x + 4 else box.x + (box.width - 12) / 2, box.y + 8, 12, 12, wardrobe.materialOf(looks, slot).colorChip());
            if (labeled) text(font, slot.name(), box.x + 20, box.y + 6, Size.tab, pale);
            hoverOutline(box);
        }
        if (defaults and l.model.generator() != null) button(font, generatorTab(view, l.model), "Generator", if (l.generating) forest else tile, pale, Size.tab);
    }

    fn drawFooter(font: rl.Font, view: hud.View, label: [:0]const u8, hint: [:0]const u8) void {
        const box = defaultsButton(view);
        const size = if (hud.width(font, label, Size.button, 0) + 16 <= box.width) Size.button else Size.small;
        button(font, box, label, ui.chosen, forest, size);
        const ix = inspectorX(view);
        hud.rule(ix, view.h - 40, ix + inspector_w, rule);
        text(font, hint, ix, view.h - 32, Size.caption, moss_ink);
    }

    fn drawBackFooter(font: rl.Font, view: hud.View) void {
        drawFooter(font, view, "Back to the map", comptime editor_input.keys.isolate.keyName() ++ " or Esc also returns");
    }

    pub fn drawObject(l: *const Look, e: *const editor.Editor, defaults: Looks, font: rl.Font, view: hud.View) void {
        const ix = inspectorX(view);
        if (l.model.parts().len == 0) return heading(font, ix, "Item", l.model.name());
        var label_buf: [64]u8 = undefined;
        drawFooter(font, view, std.fmt.bufPrintZ(&label_buf, "Edit {s} defaults", .{l.model.name()}) catch unreachable, comptime editor_input.keys.isolate.keyName() ++ " also opens the defaults");
        const p = l.wearer(e) orelse {
            heading(font, ix, "Own look", l.model.name());
            const hint: [2][:0]const u8 = if (l.model.tailored())
                .{ "Select one to give it its own look;", "the rest wear the defaults." }
            else
                .{ "This model has a single look;", "edit it with the defaults below." };
            ui.lines(font, hint, ix, 160, Size.small, moss_ink);
            return;
        };
        const worn = p.tailoring.over(defaults, l.model);
        l.drawParts(worn, font, view, false);
        var caption_buf: [64]u8 = undefined;
        const selected = l.selection(e);
        const caption = if (selected.wearers > 1)
            std.fmt.bufPrintZ(&caption_buf, "Own look of {d} objects", .{selected.wearers}) catch unreachable
        else
            std.fmt.bufPrintZ(&caption_buf, "Own look of this {s}", .{editor.kindLabel(p.kind)}) catch unreachable;
        var title_buf: [48]u8 = undefined;
        heading(font, ix, caption, std.fmt.bufPrintZ(&title_buf, "{s} material", .{l.slot.name()}) catch unreachable);
        l.drawMaterial(worn, font, view, p.tailoring.of(l.slot));
        if (selected.owns_slot) {
            var clear_buf: [48]u8 = undefined;
            button(font, clearButton(view), std.fmt.bufPrintZ(&clear_buf, "Use the default {s}", .{l.slot.name()}) catch unreachable, ui.soft_fill, pen, Size.small);
        }
    }

    pub fn draw(l: *const Look, draft: Looks, font: rl.Font, view: hud.View, pad: bool) void {
        if (l.model.parts().len == 0) {
            heading(font, inspectorX(view), "Item", l.model.name());
            drawBackFooter(font, view);
            return;
        }
        l.drawParts(draft, font, view, true);
        const ix = inspectorX(view);
        var title_buf: [48]u8 = undefined;
        const title = if (l.generating) "Generator" else std.fmt.bufPrintZ(&title_buf, "{s} material", .{l.slot.name()}) catch unreachable;
        var caption_buf: [48]u8 = undefined;
        heading(font, ix, std.fmt.bufPrintZ(&caption_buf, "{s} defaults", .{l.model.name()}) catch unreachable, title);
        if (l.generating) l.drawGenerator(draft, font, view) else l.drawMaterial(draft, font, view, .{});
        drawBackFooter(font, view);
        if (l.offersPreviewAction()) {
            var buf: [64]u8 = undefined;
            const action = if (l.model == .hero) l.clip.name() else if (l.shoot_detail) "View whole tree" else "Inspect leaf spray";
            const label = std.fmt.bufPrintZ(&buf, "{s}   {s}  >", .{ bindings.confirm.hint(pad), action }) catch unreachable;
            button(font, previewAction(view), label, forest, pale, Size.button);
        }
    }

    fn drawGenerator(l: *const Look, draft: Looks, font: rl.Font, view: hud.View) void {
        const kind = l.model.generator().?;
        for (gen.rows(kind), 0..) |field, i| {
            var label: [40]u8 = undefined;
            var option: [40]u8 = undefined;
            ui.choiceRow(font, generatorRow(view, i), gen.display(field, &label), draft.generators.value(kind, i, &option), ui.rowColors(l.generator_row == i));
        }
        const end = generatorRow(view, gen.rows(kind).len);
        text(font, draft.generators.description(kind, l.generator_row), end.x, end.y + 6, Size.small, moss_ink);
    }

    fn drawMaterial(l: *const Look, draft: Looks, font: rl.Font, view: hud.View, own: wardrobe.Tailor) void {
        var material = wardrobe.materialOf(draft, l.slot);
        const x = inspectorX(view);
        const panels = Panel.available(l.slot);
        for (panels) |p| ui.toggleButton(font, panelButton(view, p, l.slot), ui.tagTitle(p), p == l.panel, if (panels.len > 2) Size.caption else Size.value);
        if (l.panel == .color) {
            text(font, "Adjustments", x, heading_y, Size.section, pen);
            text(font, "Base dye", x, dye_heading_y, Size.section, pen);
            hud.rect(x + 200, dye_heading_y + 2, 33, 20, material.dye());
            button(font, resetButton(view), "Reset adjustments", ui.soft_fill, pen, Size.small);
        } else if (l.panel == .strata) {
            text(font, "Soil bands", x, heading_y, Size.section, pen);
        } else if (l.panel == .variation) {
            text(font, variationHeading(l.model).?, x, heading_y, Size.section, pen);
            text(font, "Generated colors", x, chips_heading_y, Size.section, pen);
            const chip_rows = 5;
            const chip_columns = 13;
            for (0..chip_rows) |row| for (0..chip_columns) |col| {
                const h = @as(f32, @floatFromInt(col));
                const v = @as(f32, @floatFromInt(row));
                hud.rect(x + 18 * h, chips_heading_y + 36 + 10 * v, 18, 10, material.variantChip(h / (chip_columns - 1), 1 - v / (chip_rows - 1)));
            };
        } else {
            text(font, "Pattern", x, heading_y, Size.section, pen);
            if (own.set.contains(.pattern)) ownMark(x, heading_y, 22);
            const inks = material.inks(l.slot);
            for (patterns) |p| {
                const box = swatchButton(view, p);
                const colors = ui.rowColors(p == material.pattern);
                rl.drawRectangleRec(box, colors.fill);
                for (0..wardrobe.tile_side) |py| for (0..wardrobe.tile_side) |px| {
                    hud.rect(box.x + 5 + 2 * @as(f32, @floatFromInt(px)), box.y + 10 + 2 * @as(f32, @floatFromInt(py)), 2, 2, inks[p.pixel(px, py)]);
                };
                text(font, p.name(), box.x + 26, box.y + 9, Size.tab, colors.ink);
                hoverOutline(box);
            }
            text(font, "Surface", x, surface_heading_y, Size.section, pen);
        }
        for (l.panel.sliders()) |slider| {
            const box = sliderRow(view, slider);
            const track = sliderTrack(view, slider);
            const active = l.tuning and l.active_slider == slider;
            if (active) rl.drawRectangleRec(box, ui.active_row);
            if (own.owns(slider)) ownMark(box.x, box.y, box.height);
            const value = wardrobe.valueOf(draft, l.slot, slider);
            var buf: [18]u8 = undefined;
            ui.rowText(font, box, slider.name(), slider.valueText(value, &buf), slider_text);
            const t = wardrobe.unit(value);
            if (!slider.isGrade()) {
                ui.gauge(track, t, switch (slider) {
                    .red => ui.channel_red,
                    .blue => ui.channel_blue,
                    else => moss_ink,
                });
                continue;
            }
            const bands = 36;
            var sample = material;
            for (0..bands) |i| {
                const u = @as(f32, @floatFromInt(i)) / (bands - 1);
                sample.channel(slider).* = toByte(u);
                hud.rect(track.x + @as(f32, @floatFromInt(i)) * track.width / bands, track.y, track.width / bands + 0.5, track.height, sample.colorChip());
            }
            hud.rect(track.x + track.width * wardrobe.unit(wardrobe.neutral), track.y - 2, 1, 9, pen);
            ui.knob(track, t);
        }
    }
};

const testing = std.testing;

test "the Look tab edits the selected part and generator rows of the draft only" {
    const size = hud.View.reference;
    const view = ui.view(size);
    var l = Look{};
    var draft = Looks{};
    l.selectModel(.tree);
    l.selectSlot(.leaves);
    const original = draft.leaves;
    for ([_]Slider{ .hue, .saturation, .contrast, .brightness, .red }) |slider| {
        const track = sliderTrack(view, slider);
        l.update(&draft, .{ .mouse_pressed = true, .mouse_released = true }, v2(track.x + track.width, track.y), view, 0);
        try testing.expectEqual(@as(u8, 255), draft.leaves.channel(slider).*);
    }
    const reset = resetButton(view);
    l.update(&draft, .{ .mouse_pressed = true }, v2(reset.x + 2, reset.y + 2), view, 0);
    var expected = original;
    expected.red = 255;
    try testing.expectEqual(expected, draft.leaves);
    try testing.expectEqual((Looks{}).bark, draft.bark);
    const tab = generatorTab(view, .tree);
    l.update(&draft, .{ .mouse_pressed = true }, v2(tab.x + 2, tab.y + 2), view, 0);
    try testing.expect(l.generating and l.tuning);
    for (gen.rows(.tree), 0..) |_, i| {
        l.update(&draft, .{ .right = true }, v2(0, 0), view, 0);
        try testing.expectEqual(i, l.generator_row);
        l.update(&draft, .{ .down = true }, v2(0, 0), view, 0);
    }
    try testing.expect(!draft.generators.matches((Looks{}).generators, .tree));
}

test "variation edits reach neutral in either direction" {
    var l = Look{};
    var draft = Looks{};
    l.selectModel(.tree);
    l.selectSlot(.leaves);
    l.selectPanel(.variation);
    l.tuning = true;
    const view = ui.view(hud.View.reference);
    for (l.panel.sliders()) |slider| {
        l.active_slider = slider;
        const lower = slider == .hue_low or slider == .value_low;
        draft.leaves.hue_low = 0;
        draft.leaves.hue_high = 255;
        draft.leaves.value_low = 0;
        draft.leaves.value_high = 255;
        for (0..43) |_| l.update(&draft, .{ .right = lower, .left = !lower }, v2(0, 0), view, 0);
        try testing.expectEqual(@as(u8, 128), draft.leaves.channel(slider).*);
    }
}

test "isolate cycles the hero's clip and inspects the tree's leaf spray" {
    var l = Look{ .isolated = true };
    var draft = Looks{};
    const view = ui.view(hud.View.reference);
    l.update(&draft, .{ .confirm = true }, v2(0, 0), view, 0);
    try testing.expectEqual(Clip.walk, l.clip);
    l.selectModel(.tree);
    l.selectGenerator();
    l.update(&draft, .{ .confirm = true }, v2(0, 0), view, 0);
    try testing.expect(l.shoot_detail);
}

test "a cliff's Strata panel edits the soil bands and only a layered part offers it" {
    var l = Look{};
    var draft = Looks{};
    l.selectModel(.floor);
    l.selectSlot(.cliff);
    try testing.expect(std.mem.indexOfScalar(Panel, Panel.available(.cliff), .strata) != null);
    try testing.expect(std.mem.indexOfScalar(Panel, Panel.available(.moss), .strata) == null);
    l.selectPanel(.strata);
    const view = ui.view(hud.View.reference);
    const track = sliderTrack(view, .banding);
    l.update(&draft, .{ .mouse_pressed = true, .mouse_released = true }, v2(track.x, track.y), view, 0);
    try testing.expectEqual(@as(u8, 0), draft.strata.banding);
    try testing.expectEqual((Looks{}).cliff, draft.cliff);
}
