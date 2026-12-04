const arena = @import("arena.zig");
const std = @import("std");
const rl = @import("raylib");
const hud = @import("hud.zig");
const world = @import("world.zig");
const wardrobe = @import("wardrobe.zig");
const editor = @import("editor.zig");
const editor_tool = @import("editor_tool.zig");
const editor_input = @import("editor_input.zig");
const editor_look = @import("editor_look.zig");
const controls = @import("controls.zig");
const Placement = world.Placement;
const Kind = world.Kind;
const Model = wardrobe.Model;
const Field = editor.Field;
const terrain = @import("terrain.zig");

const Setting = enum {
    floor_w,
    floor_d,
    level,
    brush,

    fn label(s: Setting) [:0]const u8 {
        return switch (s) {
            .floor_w => "Floor width",
            .floor_d => "Floor depth",
            .level => "Ground level",
            .brush => "Brush radius",
        };
    }

    fn range(s: Setting) [3]f32 {
        return switch (s) {
            .floor_w, .floor_d => .{ world.min_floor, world.max_floor, 1 },
            .level => .{ terrain.min_level, terrain.max_level, 1 },
            .brush => .{ 0.25, 4, 0.25 },
        };
    }
};

const Gauge = union(enum) {
    field: Field,
    setting: Setting,

    fn label(g: Gauge, kind: ?world.Kind) [:0]const u8 {
        return switch (g) {
            .field => |f| f.label(kind),
            .setting => |s| s.label(),
        };
    }

    fn range(g: Gauge, kind: ?world.Kind) [3]f32 {
        return switch (g) {
            .field => |f| f.range(kind),
            .setting => |s| s.range(),
        };
    }

    fn index(g: Gauge, gauges: []const Gauge) ?usize {
        for (gauges, 0..) |other, i| if (std.meta.eql(g, other)) return i;
        return null;
    }
};

const Gauges = std.BoundedArray(Gauge, std.enums.values(Field).len + std.enums.values(Setting).len);

fn settings(list: []const Setting) Gauges {
    var out = Gauges{};
    for (list) |s| out.appendAssumeCapacity(.{ .setting = s });
    return out;
}
const jitter = @import("jitter.zig");
const gen = @import("generation.zig");

const v2 = rl.Vector2.init;
const gpa = std.heap.page_allocator;

const ui = @import("editor_ui.zig");
const Size = ui.Size;
const text = ui.text;
const button = ui.button;
const rail = ui.rail;
const inspector = ui.inspector;
const rail_x = ui.rail_x;
const rail_w = ui.rail_w;
const inspector_w = ui.inspector_w;
const inspectorX = ui.inspectorX;
const forest = ui.forest;
const tile = ui.tile;
const moss_ink = ui.moss_ink;
const pale = ui.pale;
const pen = ui.pen;
const rule = ui.rule;
const row_fill = ui.row_fill;
const confirm = ui.confirm;
const muted = ui.muted;
const warn = ui.warn;

fn armedLabel(armed: editor.Armed) ?[:0]const u8 {
    return switch (armed) {
        .kind => |kind| editor.kindLabel(kind),
        .cover => |cover| wardrobe.Part.ofCover(cover).name(),
        .start => "Hero start",
        .floor => "Floor tile",
        .ground => "Ground",
        .water => "Water",
        .none => null,
    };
}

pub const Entry = struct {
    armed: editor.Armed,
    model: Model,
    indent: bool = false,

    fn text(entry: Entry) [:0]const u8 {
        return armedLabel(entry.armed) orelse entry.model.name();
    }

    fn place(kind: Kind) Entry {
        return .{ .armed = .{ .kind = kind }, .model = Model.of(kind) };
    }

    fn nested(kind: Kind) Entry {
        var entry = place(kind);
        entry.indent = true;
        return entry;
    }
};

const Cover = terrain.Cover;

fn shapeButton(view: hud.View, shape: editor.Brush.Shape, gauges: usize) rl.Rectangle {
    const row = extraButton(view, 0, gauges);
    return ui.cell(row, 3, std.enums.values(editor.Brush.Shape).len, @intFromEnum(shape));
}

const paint_columns = 2;
const paint_row_pitch = 38;
const cover_grid_y = 245;
const cover_rows = (std.enums.values(Cover).len + paint_columns - 1) / paint_columns;
const border_grid_y = cover_grid_y + (cover_rows + 1) * paint_row_pitch;
const borders = std.enums.values(terrain.Border)[1..];

fn paintButton(view: hud.View, top: f32, i: usize) rl.Rectangle {
    const row = rl.Rectangle.init(inspectorX(view), top + paint_row_pitch * @as(f32, @floatFromInt(i / paint_columns)), inspector_w, 34);
    return ui.cell(row, 4, paint_columns, i % paint_columns);
}

fn coverButton(view: hud.View, cover: Cover) rl.Rectangle {
    return paintButton(view, cover_grid_y, @intCast(@intFromEnum(cover)));
}

fn borderButton(view: hud.View, i: usize) rl.Rectangle {
    return paintButton(view, border_grid_y, i);
}

fn borderSample(x: f32, y: f32, border: terrain.Border) void {
    const heights: [8]u8 = switch (border) {
        .inherit => unreachable,
        .blend, .straight => .{ 3, 4, 5, 6, 7, 8, 9, 10 },
        .natural => .{ 3, 3, 6, 7, 6, 9, 10, 9 },
        .frayed => .{ 4, 8, 3, 9, 5, 12, 6, 11 },
        .jagged => .{ 3, 5, 7, 3, 6, 9, 12, 7 },
        .tiled => .{ 3, 3, 3, 7, 7, 7, 11, 11 },
        .scallop => .{ 6, 3, 3, 6, 9, 6, 6, 9 },
        .speckle => .{ 4, 5, 3, 6, 8, 6, 10, 9 },
    };
    hud.rect(x, y, 24, 17, ui.moss_ink);
    for (heights, 0..) |height, i| {
        const left = x + 3 * @as(f32, @floatFromInt(i));
        const h: f32 = @floatFromInt(height);
        hud.rect(left, y + h, 3, 17 - h, ui.chosen);
        if (border == .blend) hud.rect(left, y + h - 2, 3, 4, ui.confirm);
        if (border == .speckle and i % 2 == 0) hud.rect(left, y + h - 3, 2, 2, ui.chosen);
    }
}

pub const palette = [_]Entry{
    .{ .armed = .start, .model = .hero },
    .place(.pib),
    .place(.slime),
    .place(.bloat),
    .place(.golem),
    .place(.bird),
    .place(.tree),
    .nested(.bush),
    .place(.snag),
    .place(.grass),
    .{ .armed = .none, .model = .ruins },
    .nested(.arch),
    .nested(.pier),
    .nested(.wall),
    .nested(.gate),
    .place(.brazier),
    .nested(.standing_torch),
    .nested(.wall_torch),
    .{ .armed = .floor, .model = .floor },
    .{ .armed = .{ .cover = .base }, .model = .floor },
    .{ .armed = .ground, .model = .floor, .indent = true },
    .{ .armed = .water, .model = .floor, .indent = true },
    .nested(.ramp),
    .nested(.ladder),
    .place(.chest),
    .place(.cracked_soul),
};

test "each rail menu lists its own entries in order above the file buttons" {
    const view = ui.view(hud.View.reference);
    for (std.enums.values(Group)) |g| {
        var below: f32 = palette_top;
        for (palette, 0..) |entry, i| {
            const box = paletteRow(g, i) orelse {
                try std.testing.expect(entry.model.group() != g);
                continue;
            };
            try std.testing.expectEqual(below, box.y);
            below = box.y + palette_pitch;
        }
        try std.testing.expect(below < fileButton(view, .new).y);
        try std.testing.expectEqual(g, firstOf(g).model.group());
    }
}

test "the palette places every kind once" {
    for (std.enums.values(Kind)) |kind| {
        var n: usize = 0;
        for (palette) |entry| n += @intFromBool(std.meta.eql(entry.armed, editor.Armed{ .kind = kind }));
        try std.testing.expectEqual(@as(usize, 1), n);
    }
}

const Group = Model.Group;
const game_view_button = rl.Rectangle.init(rail_x, 78, rail_w, 38);
const group_top = 126;
const palette_pitch = 26;
const group_columns = 2;
const group_rows = (std.enums.values(Group).len + group_columns - 1) / group_columns;
const group_pitch = palette_pitch + ui.tab_gap;
const palette_top = group_top + group_rows * group_pitch + 4;

fn groupTab(g: Group) rl.Rectangle {
    const i = @intFromEnum(g);
    const row = rl.Rectangle.init(rail_x, group_top + group_pitch * @as(f32, @floatFromInt(i / group_columns)), rail_w, palette_pitch);
    return ui.cell(row, ui.tab_gap, group_columns, i % group_columns);
}

fn paletteRow(group: Group, i: usize) ?rl.Rectangle {
    if (palette[i].model.group() != group) return null;
    var row: f32 = 0;
    for (palette[0..i]) |entry| row += @floatFromInt(@intFromBool(entry.model.group() == group));
    const indent: f32 = if (palette[i].indent) 18 else 0;
    return rl.Rectangle.init(rail_x + indent, palette_top + palette_pitch * row, rail_w - indent, 24);
}

fn firstOf(group: Group) Entry {
    for (palette) |entry| if (entry.model.group() == group) return entry;
    unreachable;
}

fn fileButton(view: hud.View, action: FileAction) rl.Rectangle {
    return ui.cell(rl.Rectangle.init(rail_x, view.h - 104, rail_w, 36), 4, std.enums.values(FileAction).len, @intFromEnum(action));
}

const group_edits = std.enums.values(editor.Editor.GroupEdit);
const group_labels = std.EnumArray(editor.Editor.GroupEdit, [:0]const u8).init(.{
    .move_x = "Move X",
    .move_z = "Move Z",
    .rotate = "Rotate",
    .scale = "Scale",
});

fn groupRow(view: hud.View, i: usize) rl.Rectangle {
    return rl.Rectangle.init(rail_x, view.h - 254 + 34 * @as(f32, @floatFromInt(i)), rail_w, 30);
}

fn groupStep(row: rl.Rectangle, plus: bool) rl.Rectangle {
    return rl.Rectangle.init(row.x + row.width - (if (plus) @as(f32, 33) else 70), row.y, 33, row.height);
}

fn backButton(view: hud.View) rl.Rectangle {
    return rl.Rectangle.init(rail_x, ui.footerY(view), rail_w, 33);
}

pub const Tab = enum { object, look };

fn tabButton(view: hud.View, t: Tab) rl.Rectangle {
    return ui.cell(rl.Rectangle.init(inspectorX(view), 16, inspector_w - ui.tab_gap, 33), ui.tab_gap, std.enums.values(Tab).len, @intFromEnum(t));
}

const Unselected = struct {
    heading: [:0]const u8 = "Nothing selected",
    settings: []const Setting = &.{},
    hint: [2][:0]const u8 = .{ "Pick a kind on the left to place,", "or click an object to select it." },
};

fn unselected(armed: editor.Armed) Unselected {
    return switch (armed) {
        .floor => .{ .heading = "Floor", .settings = &floor_settings },
        .ground => .{ .heading = armedLabel(armed).?, .settings = &.{ .level, .brush } },
        .water => .{ .heading = armedLabel(armed).?, .hint = .{ "Click a basin to fill it to its rim,", "Shift+click water to drain it." } },
        .cover => .{ .heading = "Terrain brush", .settings = &.{.brush} },
        .none, .kind, .start => .{},
    };
}

pub fn gaugesFor(e: *const editor.Editor) Gauges {
    const lead = e.lead() orelse return settings(unselected(e.armed).settings);
    var out = Gauges{};
    for (e.editable(lead)) |f| out.appendAssumeCapacity(.{ .field = f });
    return out;
}

const gauge_text = ui.RowText{ .label_x = 4, .label_size = Size.body, .value_inset = 6, .value_y = 1 };

fn gaugeRow(view: hud.View, i: usize) rl.Rectangle {
    return rl.Rectangle.init(inspectorX(view), 104 + 54 * @as(f32, @floatFromInt(i)), inspector_w, 50);
}

fn gaugeTrack(view: hud.View, i: usize) rl.Rectangle {
    const row = gaugeRow(view, i);
    return rl.Rectangle.init(row.x + 32, row.y + 30, row.width - 64, 12);
}

fn gaugeStep(view: hud.View, i: usize, plus: bool) rl.Rectangle {
    const row = gaugeRow(view, i);
    return rl.Rectangle.init(if (plus) row.x + row.width - 26 else row.x, row.y + 24, 26, 24);
}

fn extraButton(view: hud.View, i: usize, count: usize) rl.Rectangle {
    return rl.Rectangle.init(inspectorX(view), gaugeRow(view, count).y + 6 + 40 * @as(f32, @floatFromInt(i)), inspector_w, 34);
}

fn styleModel(e: *const editor.Editor) ?gen.Style.Model {
    return (e.leadKind() orelse return null).styled();
}

fn holdsItem(e: *const editor.Editor) bool {
    return (e.leadKind() orelse return false).holdsItem();
}

fn styleRow(view: hud.View, i: usize, fields: usize, extras: usize) rl.Rectangle {
    return rl.Rectangle.init(inspectorX(view), extraButton(view, extras, fields).y + 30 + 39 * @as(f32, @floatFromInt(i)), inspector_w, 36);
}

pub const Prompt = union(enum) {
    unsaved: Destination,
    new: NewMap,
    open: struct { names: [][]const u8, scroll: usize = 0 },
    menu: editor.Menu,

    pub const NewMap = struct {
        name: world.Name = .{},
        w: f32 = world.default_floor,
        d: f32 = world.default_floor,
        save_as: ?Save = null,

        fn floor(n: *NewMap, setting: Setting) *f32 {
            return if (setting == .floor_w) &n.w else &n.d;
        }
    };
};

const floor_settings = [_]Setting{ .floor_w, .floor_d };

const NewChoice = enum { create, cancel };

fn newButton(box: rl.Rectangle, choice: NewChoice) rl.Rectangle {
    return promptButton(box, @intFromEnum(choice), std.enums.values(NewChoice).len);
}

pub const Destination = enum { leave, new, open };
pub const Save = struct { then: ?Destination = null };
pub const Request = union(enum) { none, opened, save: Save, transition: Destination, discard: Destination, playtest, isolate };

pub const Panel = struct {
    paint_cover: Cover = .dirt,
    tab: Tab = .object,
    gauge: ?struct { gauge: Gauge, press_x: f32, started: bool } = null,
    prompt: ?Prompt = null,

    pub fn deinit(p: *Panel) void {
        p.closePrompt();
    }

    fn closePrompt(p: *Panel) void {
        if (p.prompt) |pr| if (pr == .open) {
            for (pr.open.names) |n| gpa.free(n);
            gpa.free(pr.open.names);
        };
        p.prompt = null;
    }

    pub fn overUi(p: *const Panel, view: hud.View, mouse: rl.Vector2) bool {
        return p.prompt != null or p.gauge != null or !ui.inViewport(view, view.toView(mouse).x);
    }

    pub fn chooseMap(p: *Panel, e: *editor.Editor, destination: Destination) void {
        p.prompt = switch (destination) {
            .new => .{ .new = .{} },
            .open => .{ .open = .{ .names = e.store.list(gpa) catch |err| return e.say("Could not list maps: {s}", .{@errorName(err)}) } },
            .leave => unreachable,
        };
    }

    pub fn update(p: *Panel, e: *editor.Editor, look: *editor_look.Look, draft: *wardrobe.Looks, menu: controls.MenuInput, size: rl.Vector2, pointer: rl.Vector2, dt: f32, area: *arena.Arena) !Request {
        const view = ui.view(size);
        const mouse = view.toView(pointer);
        const click = menu.mouse_pressed;
        if (click) try look.settle(e);
        if (p.prompt != null) return p.updatePrompt(e, view, editor_input.Input.sample(e.orbit.camera(), .{}, true, false, dt), area);
        if (p.gauge) |*g| {
            if (menu.mouse_down) {
                const gauges = gaugesFor(e);
                const i = g.gauge.index(gauges.constSlice()) orelse {
                    p.gauge = null;
                    try e.endGesture();
                    return .none;
                };
                const track = gaugeTrack(view, i);
                if (!g.started and editor_tool.dragged(mouse.x - g.press_x, 0)) g.started = true;
                if (g.started) setGauge(e, g.gauge, ui.valueAt(g.gauge.range(e.leadKind()), track, mouse.x));
            } else {
                p.gauge = null;
                try e.endGesture();
            }
            return .none;
        }
        if (click and !look.isolated and e.gesture == null and e.selection.items.len > 1) {
            for (group_edits, 0..) |action, i| for ([_]bool{ false, true }) |plus| {
                if (rl.checkCollisionPointRec(mouse, groupStep(groupRow(view, i), plus))) {
                    try e.transformGroup(action, plus);
                    return .none;
                }
            };
        }
        if (p.tab == .look and (!click or look.dragging())) return updateLook(e, look, draft, menu, mouse, view, dt, area);
        if (!click) return .none;
        if (rl.checkCollisionPointRec(mouse, game_view_button)) {
            look.setIsolated(false);
            e.resetGameView(size.x / size.y);
            return .none;
        }
        for (std.enums.values(Group)) |g| if (rl.checkCollisionPointRec(mouse, groupTab(g))) {
            if (g == look.model.group()) return .none;
            look.selectModel(firstOf(g).model);
            if (g == .ground) {
                p.selectPaint(e, look);
                return .none;
            }
            e.arm(.none);
            return .none;
        };
        for (palette, 0..) |entry, i| {
            if (!rl.checkCollisionPointRec(mouse, paletteRow(look.model.group(), i) orelse continue)) continue;
            if (entry.armed == .cover) {
                p.selectPaint(e, look);
                return .none;
            }
            if (look.isolated and entry.armed.drivesPanel()) {
                look.setIsolated(false);
                p.tab = .object;
            }
            e.arm(entry.armed);
            look.selectModel(entry.model);
            return .none;
        }
        for (std.enums.values(FileAction)) |action| if (rl.checkCollisionPointRec(mouse, fileButton(view, action))) switch (action) {
            .new => return .{ .transition = .new },
            .open => return .{ .transition = .open },
            .save => return .{ .save = .{} },
        };
        if (rl.checkCollisionPointRec(mouse, backButton(view))) return .{ .transition = .leave };
        for (std.enums.values(Tab)) |t| if (rl.checkCollisionPointRec(mouse, tabButton(view, t))) {
            if (t == .object) look.setIsolated(false);
            p.tab = t;
            return .none;
        };
        if (p.tab == .look) return updateLook(e, look, draft, menu, mouse, view, dt, area);
        const gauges = gaugesFor(e);
        const fields = gauges.constSlice();
        if (e.lead() == null and (e.armed == .ground or e.armed == .cover)) {
            for (std.enums.values(editor.Brush.Shape)) |shape| if (rl.checkCollisionPointRec(mouse, shapeButton(view, shape, fields.len))) {
                e.brush.shape = shape;
                return .none;
            };
            if (e.armed == .cover) for (std.enums.values(Cover)) |cover| {
                if (rl.checkCollisionPointRec(mouse, coverButton(view, cover))) {
                    p.paint_cover = cover;
                    p.selectPaint(e, look);
                    return .none;
                }
            };
            if (e.armed == .cover) for (borders, 0..) |border, i| {
                if (rl.checkCollisionPointRec(mouse, borderButton(view, i))) {
                    e.brush.border = border;
                    return .none;
                }
            };
        }
        for (fields, 0..) |gauge, i| {
            for ([_]bool{ false, true }) |plus| if (rl.checkCollisionPointRec(mouse, gaugeStep(view, i, plus))) {
                try e.beginGesture();
                const r = gauge.range(e.leadKind());
                setGauge(e, gauge, gaugeValue(e, gauge) + (if (plus) r[2] else -r[2]));
                try e.endGesture();
                return .none;
            };
            if (rl.checkCollisionPointRec(mouse, gaugeRow(view, i))) {
                try e.beginGesture();
                const track = gaugeTrack(view, i);
                const jump = gauge == .setting and gauge.setting == .brush and rl.checkCollisionPointRec(mouse, track);
                if (jump) setGauge(e, gauge, ui.valueAt(gauge.range(null), track, mouse.x));
                p.gauge = .{ .gauge = gauge, .press_x = mouse.x, .started = jump };
                return .none;
            }
        }
        const extras = extrasFor(e);
        for (extras, 0..) |extra, i| if (rl.checkCollisionPointRec(mouse, extraButton(view, i, fields.len))) {
            try e.perform(extra, null);
            return .none;
        };
        if (styleModel(e)) |model| for (0..gen.Style.rows(model).len) |i| {
            const box = styleRow(view, i, fields.len, extras.len);
            if (rl.checkCollisionPointRec(mouse, box)) {
                try e.stepStyle(i, ui.choiceForward(box, mouse));
                return .none;
            }
        };
        if (holdsItem(e)) {
            const box = styleRow(view, 0, fields.len, extras.len);
            if (rl.checkCollisionPointRec(mouse, box)) try e.stepItem(ui.choiceForward(box, mouse));
        }
        return .none;
    }

    fn updateLook(e: *editor.Editor, look: *editor_look.Look, draft: *wardrobe.Looks, menu: controls.MenuInput, mouse: rl.Vector2, view: hud.View, dt: f32, area: *arena.Arena) !Request {
        if (menu.mouse_pressed and !look.dragging() and rl.checkCollisionPointRec(mouse, editor_look.defaultsButton(view))) {
            if (!look.isolated) return if (look.model.parts().len > 0) .isolate else .none;
            look.setIsolated(false);
            return .none;
        }
        if (look.isolated) look.update(draft, menu, mouse, view, dt) else try look.updateObject(e, draft.*, menu, mouse, view, dt, area);
        return .none;
    }

    fn updatePrompt(p: *Panel, e: *editor.Editor, view: hud.View, in: editor_input.Input, area: *arena.Arena) !Request {
        if (in.escape or (p.prompt.? == .menu and in.look_pressed)) {
            p.closePrompt();
            return .none;
        }
        const box = promptBox(view);
        const mouse = view.toView(in.mouse);
        const click = in.pressed;
        switch (p.prompt.?) {
            .unsaved => |destination| {
                if (!click) return .none;
                for (std.enums.values(LeaveChoice), 0..) |choice, i| if (rl.checkCollisionPointRec(mouse, promptButton(box, i, leave_choices))) {
                    p.closePrompt();
                    return switch (choice) {
                        .save => .{ .save = .{ .then = destination } },
                        .discard => .{ .discard = destination },
                        .cancel => .none,
                    };
                };
            },
            .new => |*n| {
                for (in.typed.constSlice()) |c| {
                    const ok = std.ascii.isAlphanumeric(c) or c == '_' or c == '-';
                    if (ok and n.name.len < n.name.capacity()) n.name.appendAssumeCapacity(std.ascii.toLower(c));
                }
                if (in.backspace and n.name.len > 0) n.name.len -= 1;
                for (floor_settings, 0..) |setting, i| {
                    const track = promptTrack(box, i);
                    if (in.down and rl.checkCollisionPointRec(mouse, rl.Rectangle.init(track.x - 6, track.y - 10, track.width + 12, track.height + 20))) {
                        n.floor(setting).* = ui.valueAt(setting.range(), track, mouse.x);
                    }
                }
                const create = in.enter or (click and rl.checkCollisionPointRec(mouse, newButton(box, .create)));
                if (create and n.name.len > 0) {
                    const save_as = n.save_as;
                    if (save_as != null) {
                        if (!e.fitsFloor(n.w, n.d)) return .none;
                        e.rename(n.name.constSlice());
                        try e.beginGesture();
                        e.setFloor(n.w, n.d);
                        try e.endGesture();
                    } else e.newMap(n.name.constSlice(), n.w, n.d);
                    p.closePrompt();
                    return if (save_as) |save| .{ .save = save } else .none;
                }
                if (click and rl.checkCollisionPointRec(mouse, newButton(box, .cancel))) p.closePrompt();
            },
            .open => |*o| {
                if (in.wheel < 0 and o.scroll + open_rows < o.names.len) o.scroll += 1;
                if (in.wheel > 0 and o.scroll > 0) o.scroll -= 1;
                if (!click) return .none;
                for (o.names[o.scroll..@min(o.names.len, o.scroll + open_rows)], 0..) |name, i| {
                    if (!rl.checkCollisionPointRec(mouse, listRow(box, i))) continue;
                    e.open(name, area) catch |err| {
                        e.say("Could not open {s}: {s}", .{ name, @errorName(err) });
                        p.closePrompt();
                        return .none;
                    };
                    p.closePrompt();
                    return .opened;
                }
                if (rl.checkCollisionPointRec(mouse, openCancel(box))) p.closePrompt();
            },
            .menu => |m| {
                if (!click) return .none;
                p.closePrompt();
                for (m.actions.constSlice(), 0..) |action, i| if (rl.checkCollisionPointRec(mouse, menuRow(view, m, i))) {
                    try e.perform(action, m.at);
                    return .none;
                };
            },
        }
        return .none;
    }

    pub fn draw(p: *const Panel, e: *const editor.Editor, tool: *const editor_tool.Tool, look: *const editor_look.Look, draft: wardrobe.Looks, font: rl.Font, pad: bool) void {
        const view = ui.begin();
        defer rl.endMode2D();
        hud.rect(0, 0, rail, view.h, forest);
        text(font, "Map Editor", rail_x, 14, Size.title, pale);
        var buf: [world.name_capacity + editor.message_capacity]u8 = undefined;
        const title = std.fmt.bufPrintZ(&buf, "{s}{s}", .{ if (e.name.len > 0) e.name.constSlice() else "untitled", if (e.dirty) "  *" else "" }) catch unreachable;
        text(font, title, rail_x, 50, Size.body, muted);
        button(font, game_view_button, "Reset to Game View", ui.chosen, forest, Size.button);
        for (std.enums.values(Group)) |g| {
            const on = g == look.model.group();
            button(font, groupTab(g), ui.tagTitle(g), if (on) pale else tile, if (on) forest else pale, Size.small);
        }
        for (palette, 0..) |entry, i| {
            const box = paletteRow(look.model.group(), i) orelse continue;
            const armed = if (entry.armed == .cover) e.armed == .cover else std.meta.eql(e.armed, entry.armed) and entry.armed != .none;
            rl.drawRectangleRec(box, if (armed) pale else tile);
            const label = switch (entry.armed) {
                .floor => "Floor dimensions",
                .cover => "Paint terrain",
                .ground => "Sculpt height",
                else => entry.text(),
            };
            text(font, label, box.x + 10, box.y + 3, Size.small, if (armed) forest else if (entry.armed == .none) muted else pale);
            if (entry.armed != .none) ui.hoverOutline(box);
        }
        if (!look.isolated and e.selection.items.len > 1) {
            text(font, "Group transform", rail_x, groupRow(view, 0).y - 30, Size.section, pale);
            for (group_edits, 0..) |action, i| {
                const row = groupRow(view, i);
                text(font, group_labels.get(action), row.x, row.y + 4, Size.body, pale);
                for ([_]bool{ false, true }) |plus| button(font, groupStep(row, plus), if (plus) "+" else "-", tile, pale, Size.button);
            }
        }
        for (std.enums.values(FileAction)) |action| button(font, fileButton(view, action), ui.tagTitle(action),if (action == .save) confirm else tile, if (action == .save) forest else pale, Size.button);
        button(font, backButton(view), "Back", tile, pale, Size.body);
        if (e.message_time > 0) text(font, nullTerminated(&buf, e.message.constSlice()), rail + 14, view.h - 34, Size.body, pale);
        if (e.armed == .cover) {
            text(font, "Drag to paint    Shift+drag to restore moss", rail + 14, 12, Size.body, pale);
        } else {
            text(font, key_hints[0], rail + 14, 12, Size.hint, pale);
            text(font, key_hints[1], rail + 14, 30, Size.hint, pale);
        }
        if (tool.box) |b| {
            const from = view.toView(b.from);
            const to = view.toView(b.to);
            const r = rl.Rectangle.init(@min(from.x, to.x), @min(from.y, to.y), @abs(to.x - from.x), @abs(to.y - from.y));
            rl.drawRectangleRec(r, hud.withAlpha(ui.chosen, 40));
            rl.drawRectangleLinesEx(r, 1, hud.withAlpha(ui.chosen, 200));
        }

        drawInspector(font, view, p.tab);
        if (p.tab == .object) p.drawObject(e, draft, font, view) else if (look.isolated) look.draw(draft, font, view, pad) else look.drawObject(e, draft, font, view);
        if (p.prompt) |pr| drawPrompt(pr, e, font, view);
    }

    fn selectPaint(p: *Panel, e: *editor.Editor, look: *editor_look.Look) void {
        e.arm(.{ .cover = p.paint_cover });
        look.setIsolated(false);
        look.selectModel(.floor);
        look.selectSlot(wardrobe.Part.ofCover(p.paint_cover));
        p.tab = .object;
    }

    fn drawObject(p: *const Panel, e: *const editor.Editor, draft: wardrobe.Looks, font: rl.Font, view: hud.View) void {
        _ = p;
        const x = inspectorX(view);
        var buf: [64]u8 = undefined;
        const empty = unselected(e.armed);
        const heading: [:0]const u8 = if (e.lead() == null)
            empty.heading
        else if (e.selection.items.len > 1)
            std.fmt.bufPrintZ(&buf, "{d} selected", .{e.selection.items.len}) catch unreachable
        else if (e.lead() == editor.start_id)
            armedLabel(.start).?
        else if (e.firstPlacement()) |first|
            editor.kindLabel(first.kind)
        else
            "";
        text(font, heading, x, 62, Size.heading, pen);
        const gauges = gaugesFor(e);
        const fields = gauges.constSlice();
        if (fields.len == 0) {
            if (e.leadKind() == .cracked_soul) {
                var reward: [40]u8 = undefined;
                text(font, std.fmt.bufPrintZ(&reward, "Grants {d} souls", .{@import("game.zig").cracked_soul_value}) catch unreachable, x, 110, Size.body, pen);
                return;
            }
            const hint = if (e.lead() == null) empty.hint else (Unselected{}).hint;
            ui.lines(font, hint, x, 110, Size.small, moss_ink);
            return;
        }
        for (fields, 0..) |gauge, i| {
            const row = gaugeRow(view, i);
            const value = gaugeValue(e, gauge);
            const r = gauge.range(e.leadKind());
            ui.rowText(font, row, gauge.label(e.leadKind()), ui.valueText(&buf, r[2], value), gauge_text);
            for ([_]bool{ false, true }) |plus| button(font, gaugeStep(view, i, plus), if (plus) "+" else "-", row_fill, pen, Size.button);
            ui.gauge(gaugeTrack(view, i), ui.toFraction(r[0], r[1], value), moss_ink);
        }
        const extras = extrasFor(e);
        if (e.lead() == null and (e.armed == .cover or e.armed == .ground)) {
            for (std.enums.values(editor.Brush.Shape)) |shape| {
                ui.toggleButton(font, shapeButton(view, shape, fields.len), ui.tagTitle(shape), e.brush.shape == shape, Size.small);
            }
            if (e.armed == .cover) {
                text(font, "Terrain material", x, cover_grid_y - 33, Size.section, pen);
                for (std.enums.values(Cover)) |cover| {
                    const box = coverButton(view, cover);
                    const part = wardrobe.Part.ofCover(cover);
                    const active = cover == e.armed.cover;
                    rl.drawRectangleRec(box, if (active) forest else row_fill);
                    hud.rect(box.x + 5, box.y + 7, 16, 20, wardrobe.materialOf(draft, part).colorChip());
                    text(font, part.name(), box.x + 25, box.y + 8, Size.tab, if (active) pale else pen);
                    ui.hoverOutline(box);
                }
                text(font, "Stroke border", x, border_grid_y - 31, Size.section, pen);
                for (borders, 0..) |border, i| {
                    const box = borderButton(view, i);
                    const active = border == e.brush.border;
                    rl.drawRectangleRec(box, if (active) forest else row_fill);
                    borderSample(box.x + 6, box.y + 8, border);
                    text(font, ui.tagTitle(border), box.x + 36, box.y + 8, Size.small, if (active) pale else pen);
                    ui.hoverOutline(box);
                }
            }
            return;
        }
        for (extras, 0..) |extra, i| button(font, extraButton(view, i, fields.len), extra.label(), row_fill, pen, Size.body);
        if (holdsItem(e)) {
            const box = styleRow(view, 0, fields.len, extras.len);
            text(font, "Contents", x, box.y - 26, Size.body, pen);
            ui.choiceRow(font, box, "Item", e.firstPlacement().?.item.name(), ui.rowColors(false));
        }
        const model = styleModel(e) orelse return;
        const style = e.firstPlacement().?.style;
        const rows = gen.Style.rows(model);
        text(font, "Generator", x, styleRow(view, 0, fields.len, extras.len).y - 26, Size.body, pen);
        for (rows, 0..) |row, i| {
            var label: [40]u8 = undefined;
            var option: [40]u8 = undefined;
            const shown = gen.Style.shown(style, draft.generators, model, i, &option);
            ui.choiceRow(font, styleRow(view, i, fields.len, extras.len), gen.display(row, &label), shown.label, ui.rowColors(shown.set));
        }
        const below = styleRow(view, rows.len, fields.len, extras.len).y;
        text(font, "Highlighted rows belong to this plant;", x, below, Size.small, moss_ink);
        text(font, "the rest follow the Look tab.", x, below + 20, Size.small, moss_ink);
    }
};

const FileAction = enum { new, open, save };

const LeaveChoice = enum { save, discard, cancel };
const leave_choices = std.enums.values(LeaveChoice).len;

const open_rows = rows: {
    const box = rl.Rectangle.init(0, 0, prompt_w, prompt_h);
    var n: usize = 0;
    while (listRow(box, n).y + listRow(box, n).height <= openCancel(box).y) n += 1;
    break :rows n;
};

test "the open list's rows end above its Cancel button" {
    const view = ui.view(hud.View.reference);
    const box = promptBox(view);
    const last = listRow(box, open_rows - 1);
    try std.testing.expect(last.y + last.height <= openCancel(box).y);
    const next = listRow(box, open_rows);
    try std.testing.expect(next.y + next.height > openCancel(box).y);
    for ([_]usize{ 1, 2, 3 }) |count| {
        const row = rl.Rectangle.init(box.x + prompt_inset, box.y, box.width - 2 * prompt_inset, 38);
        const end = promptButton(box, count - 1, count);
        try std.testing.expectApproxEqAbs(row.x + row.width, end.x + end.width, 0.001);
        try std.testing.expectEqual(row.x, promptButton(box, 0, count).x);
    }
}

fn pixels(view: hud.View, x: f32, y: f32) rl.Vector2 {
    return v2(x * view.scale, y * view.scale);
}

fn inside(view: hud.View, box: rl.Rectangle) rl.Vector2 {
    return pixels(view, box.x + 1, box.y + 1);
}

fn clickAt(view: hud.View, box: rl.Rectangle) editor_input.Input {
    const camera = (editor.Orbit{}).camera();
    return .{ .camera = camera, .ray = .{ .position = camera.position, .direction = .{ .x = 0, .y = -1, .z = 0 } }, .mouse = inside(view, box), .pressed = true };
}

test "leaving Look during a held adjustment banks one undoable object edit" {
    const area = try arena.testArena();
    defer area.destroy();
    var e = editor.Editor{};
    defer e.deinit();
    const tree = try e.place(.{ .kind = .tree, .x = 0, .z = 0 });
    e.select(tree, false);
    var panel = Panel{ .tab = .look };
    var look = editor_look.Look{};
    look.selectModel(.tree);
    look.tuning = true;
    var draft = wardrobe.Looks{};
    const size = v2(1280, 720);
    const view = ui.view(size);
    _ = try panel.update(&e, &look, &draft, .{ .right = true, .right_held = true }, size, v2(0, 0), 0, area);
    try std.testing.expect(e.gesture != null);
    _ = try panel.update(&e, &look, &draft, .{ .mouse_pressed = true, .right_held = true }, size, clickAt(view, tabButton(view, .object)).mouse, 0, area);
    try std.testing.expect(panel.tab == .object and e.gesture == null);
    try std.testing.expect(!e.map.get(tree).?.tailoring.empty());
    _ = try e.undo();
    try std.testing.expect(e.map.get(tree).?.tailoring.empty());
}

test "cancel and a failed replacement leave the current map intact" {
    const area = try arena.testArena();
    defer area.destroy();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath(@import("map_files.zig").dir_name);
    try tmp.dir.writeFile(.{ .sub_path = std.fmt.comptimePrint(@import("map_files.zig").path_format, .{"test_bad_open"}), .data = "invalid" });
    var e = editor.Editor.init(tmp.dir);
    defer e.deinit();
    e.newMap("test_keep_me", 42, 44);
    var p = Panel{};
    defer p.deinit();
    const view = ui.view(v2(1280, 720));
    const box = promptBox(view);
    p.prompt = .{ .unsaved = .open };
    const cancel = promptButton(box, @intFromEnum(LeaveChoice.cancel), leave_choices);
    try std.testing.expect((try p.updatePrompt(&e, view, clickAt(view, cancel), area)) == .none);
    try std.testing.expect(p.prompt == null and e.dirty);

    p.chooseMap(&e, .open);
    var open = &p.prompt.?.open;
    const index = for (open.names, 0..) |name, i| {
        if (std.mem.eql(u8, name, "test_bad_open")) break i;
    } else return error.MissingTestMap;
    open.scroll = index;
    try std.testing.expect((try p.updatePrompt(&e, view, clickAt(view, listRow(box, 0)), area)) == .none);
    try std.testing.expect(e.dirty and e.map.floor_w == 42);
    try std.testing.expectEqualStrings("test_keep_me", e.name.constSlice());
    var over_cap = world.World{};
    defer over_cap.deinit();
    for (0..arena.max_braziers + 1) |_| _ = try over_cap.add(.{ .kind = .brazier, .x = 0, .z = 0 });
    try e.store.save(&over_cap, "test_over_cap");
    try std.testing.expectError(error.TooManyBraziers, e.open("test_over_cap", area));
    try std.testing.expect(e.dirty and e.map.floor_w == 42);
    try std.testing.expectEqualStrings("test_keep_me", e.name.constSlice());
}

const key_hints = blk: {
    const k = editor_input.keys;
    break :blk [2][:0]const u8{
        "Click place   Shift+click add   " ++ k.delete.hint() ++ " delete   " ++ k.copy.hint() ++ " copy   " ++ k.paste.hint() ++ " paste   " ++ k.duplicate.hint() ++ " duplicate   " ++ k.reroll.hint() ++ " re-roll   " ++
            k.undo.hint() ++ " undo   " ++ k.redo.hint() ++ " redo   " ++ k.playtest.hint() ++ " playtest   " ++ k.preview.hint() ++ " preview",
        "Wheel yaw   Shift scale   Alt lean   Ctrl lean dir   RMB drag look, click menu   WASD/arrows pan   " ++ k.focus.hint() ++ " focus   " ++ k.save.hint() ++ " save",
    };
};
fn drawInspector(font: rl.Font, view: hud.View, active: Tab) void {
    hud.rect(view.w - inspector, 0, inspector, view.h, pale);
    hud.rect(view.w - inspector, 0, 1, view.h, rule);
    for (std.enums.values(Tab)) |t| ui.toggleButton(font, tabButton(view, t), ui.tagTitle(t), active == t, Size.button);
}

pub fn drawLook(look: *const editor_look.Look, draft: wardrobe.Looks, font: rl.Font) void {
    const view = ui.begin();
    defer rl.endMode2D();
    drawInspector(font, view, .look);
    look.draw(draft, font, view, false);
}

test "Reset to Game View restores gameplay framing at the edited spot from either tab" {
    const area = try arena.testArena();
    defer area.destroy();
    var e = editor.Editor{};
    defer e.deinit();
    e.paint(3, 4, false);
    var look = editor_look.Look{};
    var draft = wardrobe.Looks{};
    for ([_]Tab{ .object, .look }, [_]rl.Vector2{ v2(1280, 720), v2(768, 900) }) |tab, size| {
        var panel = Panel{ .tab = tab };
        look.isolated = tab == .look;
        e.orbit = .{ .target = .init(3, -7, 4), .yaw = 1, .pitch = -0.3, .dist = 65 };
        const at = inside(ui.view(size), game_view_button);
        try std.testing.expect(panel.overUi(ui.view(size), at));
        _ = try panel.update(&e, &look, &draft, .{ .mouse_pressed = true }, size, at, 0, area);
        const sim = @import("game.zig");
        try std.testing.expect(!look.isolated);
        try std.testing.expectEqual((editor.Orbit{}).yaw, e.orbit.yaw);
        try std.testing.expectEqual((editor.Orbit{}).pitch, e.orbit.pitch);
        try std.testing.expectEqual(rl.Vector3.init(3, @import("terrain.zig").step + sim.focus_y, 4), e.orbit.target);
        try std.testing.expectApproxEqAbs(sim.playViewHeight(size.x / size.y), e.orbit.camera().fovy, 0.0001);
    }
}

test "terrain palette selects materials and paints each brush footprint" {
    const area = try arena.testArena();
    defer area.destroy();
    var e = editor.Editor{};
    defer e.deinit();
    var panel = Panel{ .tab = .look };
    var look = editor_look.Look{};
    var draft = wardrobe.Looks{};
    const size = hud.View.reference;
    const view = ui.view(size);
    const click = controls.MenuInput{ .mouse_pressed = true };
    for ([_]rl.Rectangle{ groupTab(.ground), coverButton(view, .red_clay) }) |box| {
        _ = try panel.update(&e, &look, &draft, click, size, inside(view, box), 0, area);
    }
    try std.testing.expectEqual(Tab.object, panel.tab);
    try std.testing.expectEqual(Cover.red_clay, e.armed.cover);
    const border = borderButton(view, @intFromEnum(terrain.Border.jagged) - 1);
    _ = try panel.update(&e, &look, &draft, click, size, inside(view, border), 0, area);
    e.brush.radius = 1.5;
    for (std.enums.values(editor.Brush.Shape), [_]usize{ 29, 49, 25 }) |shape, expected| {
        const box = shapeButton(view, shape, 1);
        _ = try panel.update(&e, &look, &draft, click, size, inside(view, box), 0, area);
        e.paint(0.25, 0.25, false);
        try std.testing.expectEqual(terrain.Border.jagged, e.groundNow().cells[terrain.cellAt(0.25, 0.25).?].border);
        try std.testing.expectEqual(expected, std.mem.count(Cover, &e.map.terrain.cover, &.{.red_clay}));
        e.paint(0.25, 0.25, true);
    }
    for (palette, 0..) |entry, i| {
        if (!entry.armed.drivesPanel()) continue;
        panel.tab = .look;
        look.setIsolated(true);
        const row = paletteRow(.ground, i).?;
        _ = try panel.update(&e, &look, &draft, click, size, clickAt(view, row).mouse, 0, area);
        try std.testing.expect(panel.tab == .object and !look.isolated);
    }
}

test "the group rotation button orbits both props in one undo step" {
    const area = try arena.testArena();
    defer area.destroy();
    var e = editor.Editor{};
    defer e.deinit();
    const a = try e.place(.{ .kind = .bush, .x = -1, .z = 0 });
    const b = try e.place(.{ .kind = .tree, .x = 1, .z = 0 });
    e.select(a, false);
    e.select(b, true);
    var panel = Panel{};
    var look = editor_look.Look{};
    var draft = wardrobe.Looks{};
    const size = hud.View.reference;
    const view = ui.view(size);
    const box = groupStep(groupRow(view, @intFromEnum(editor.Editor.GroupEdit.rotate)), true);
    const mouse = inside(view, box);
    _ = try panel.update(&e, &look, &draft, .{ .mouse_pressed = true }, size, mouse, 0, area);
    try std.testing.expect(e.map.at(a).?.z > 0 and e.map.at(b).?.z < 0);
    _ = try e.undo();
    try std.testing.expectEqual(@as(f32, 0), e.map.at(a).?.z);
    try std.testing.expectEqual(@as(f32, 0), e.map.at(b).?.yaw);
}

test "New seed on a tree-led selection leaves a ramp in it unseeded" {
    const area = try arena.testArena();
    defer area.destroy();
    var e = editor.Editor{};
    defer e.deinit();
    const tree = try e.place(.{ .kind = .tree, .x = 0, .z = 0, .seed = 1 });
    const ramp = try e.place(.{ .kind = .ramp, .x = 6, .z = 0, .shape = jitter.defaultShape(.ramp) });
    e.select(tree, true);
    e.select(ramp, true);
    var panel = Panel{};
    var look = editor_look.Look{};
    var draft = wardrobe.Looks{};
    const size = hud.View.reference;
    const view = ui.view(size);
    const b = extraButton(view, std.mem.indexOfScalar(editor.Action, extrasFor(&e), .new_seed).?, gaugesFor(&e).len);
    _ = try panel.update(&e, &look, &draft, .{ .mouse_pressed = true }, size, inside(view, b), 0, area);
    try std.testing.expect(e.map.at(tree).?.seed != 1);
    try std.testing.expectEqual(@as(u64, 0), e.map.at(ramp).?.seed);
}

test "clicking a tree's generator row steps it forward from the right half and back from the left" {
    const area = try arena.testArena();
    defer area.destroy();
    var e = editor.Editor{};
    defer e.deinit();
    const tree = try e.place(.{ .kind = .tree, .x = 0, .z = 0, .seed = 1 });
    e.select(tree, false);
    var panel = Panel{};
    var look = editor_look.Look{};
    var draft = wardrobe.Looks{};
    const size = hud.View.reference;
    const view = ui.view(size);
    const rows = gen.Style.rows(.tree);
    const last = styleRow(view, rows.len, gaugesFor(&e).len, extrasFor(&e).len);
    try std.testing.expect(last.y + 40 <= view.h);
    const crown = std.meta.fieldIndex(gen.Override(gen.Tree), "crown").?;
    const box = styleRow(view, crown, gaugesFor(&e).len, extrasFor(&e).len);
    for ([_]f32{ box.x + box.width - 4, box.x + 4, box.x + 4 }, [_]?gen.Style{ .{ .tree = .{ .crown = .natural } }, null, .{ .tree = .{ .crown = .weeping } } }) |x, want| {
        _ = try panel.update(&e, &look, &draft, .{ .mouse_pressed = true }, size, pixels(view, x, box.y + 10), 0, area);
        try std.testing.expectEqual(want, e.map.at(tree).?.style);
    }
}

test "clicking a chest's item row steps its contents and undo restores them" {
    const area = try arena.testArena();
    defer area.destroy();
    var e = editor.Editor{};
    defer e.deinit();
    const chest = try e.place(.{ .kind = .chest, .x = 0, .z = 0 });
    e.select(chest, false);
    var panel = Panel{};
    var look = editor_look.Look{};
    var draft = wardrobe.Looks{};
    const size = hud.View.reference;
    const view = ui.view(size);
    const box = styleRow(view, 0, gaugesFor(&e).len, extrasFor(&e).len);
    _ = try panel.update(&e, &look, &draft, .{ .mouse_pressed = true }, size, pixels(view, box.x + box.width - 4, box.y + 10), 0, area);
    try std.testing.expectEqual(world.Item.flask, e.map.at(chest).?.item);
    _ = try e.undo();
    try std.testing.expectEqual(world.Item.cracked_soul, e.map.at(chest).?.item);
}

test "every palette group tab fits the rail above the first palette row" {
    for (std.enums.values(Group)) |g| {
        const tab = groupTab(g);
        try std.testing.expect(tab.x >= rail_x and tab.x + tab.width <= rail_x + rail_w + 0.001);
        try std.testing.expect(tab.y + tab.height <= palette_top);
    }
}

fn extrasFor(e: *const editor.Editor) []const editor.Action {
    return editor.extras(e.leadKind() orelse return &.{});
}

fn gaugeValue(e: *const editor.Editor, gauge: Gauge) f32 {
    return switch (gauge) {
        .setting => |s| switch (s) {
            .floor_w => e.map.floor_w,
            .floor_d => e.map.floor_d,
            .level => @floatFromInt(e.brush.level),
            .brush => e.brush.radius,
        },
        .field => |f| if (e.lead() == editor.start_id) e.map.start.yaw else f.get(e.firstPlacement() orelse return 0),
    };
}

fn setGauge(e: *editor.Editor, gauge: Gauge, value: f32) void {
    switch (gauge) {
        .setting => |s| {
            const r = s.range();
            const clamped = std.math.clamp(value, r[0], r[1]);
            switch (s) {
                .floor_w => e.setFloor(value, e.map.floor_d),
                .floor_d => e.setFloor(e.map.floor_w, value),
                .level => e.brush.level = @intFromFloat(clamped),
                .brush => e.brush.radius = clamped,
            }
        },
        .field => |f| setField(e, f, value),
    }
}

// With several objects selected, every one shifts by the change made to the first.
fn setField(e: *editor.Editor, field: Field, value: f32) void {
    const delta = value - gaugeValue(e, .{ .field = field });
    if (delta == 0) return;
    const Shift = struct {
        field: Field,
        delta: f32,
        fn apply(s: @This(), p: *Placement, fields: []const Field) void {
            if (editor.listed(fields, s.field)) s.field.shift(p, s.delta);
        }
    };
    e.editFields(Shift{ .field = field, .delta = delta }, Shift.apply);
}

fn nullTerminated(buf: []u8, s: []const u8) [:0]const u8 {
    const n = @min(s.len, buf.len - 1);
    @memcpy(buf[0..n], s[0..n]);
    buf[n] = 0;
    return buf[0..n :0];
}

const prompt_w: f32 = 420;
const prompt_h: f32 = 340;

const prompt_inset: f32 = 20;

fn promptBox(view: hud.View) rl.Rectangle {
    return rl.Rectangle.init(view.w / 2 - prompt_w / 2, view.h / 2 - prompt_h / 2, prompt_w, prompt_h);
}

fn promptButton(box: rl.Rectangle, i: usize, count: usize) rl.Rectangle {
    return ui.cell(rl.Rectangle.init(box.x + prompt_inset, box.y + box.height - 56, box.width - 2 * prompt_inset, 38), 10, count, i);
}

fn promptTrack(box: rl.Rectangle, i: usize) rl.Rectangle {
    return rl.Rectangle.init(box.x + 30, box.y + 160 + 66 * @as(f32, @floatFromInt(i)), box.width - 60, 10);
}

fn listRow(box: rl.Rectangle, i: usize) rl.Rectangle {
    return rl.Rectangle.init(box.x + prompt_inset, box.y + 56 + 28 * @as(f32, @floatFromInt(i)), box.width - 2 * prompt_inset, 25);
}

const menu_row_w: f32 = 220;
const menu_row_h: f32 = 30;

fn menuRow(view: hud.View, m: editor.Menu, i: usize) rl.Rectangle {
    const at = view.toView(m.screen);
    const rows: f32 = @floatFromInt(m.actions.len);
    const x = std.math.clamp(at.x, 0, view.w - menu_row_w);
    const y = std.math.clamp(at.y, 0, view.h - rows * menu_row_h);
    return rl.Rectangle.init(x, y + menu_row_h * @as(f32, @floatFromInt(i)), menu_row_w, menu_row_h);
}

fn drawMenu(m: editor.Menu, font: rl.Font, view: hud.View) void {
    for (m.actions.constSlice(), 0..) |action, i| {
        const row = menuRow(view, m, i);
        rl.drawRectangleRec(row, pale);
        text(font, action.label(), row.x + 10, row.y + 4, Size.body, pen);
        if (action.hint()) |h| ui.textRight(font, h, row, 10, row.y + 4, Size.body, moss_ink);
        ui.hoverOutline(row);
    }
    const first = menuRow(view, m, 0);
    rl.drawRectangleLinesEx(rl.Rectangle.init(first.x, first.y, menu_row_w, menu_row_h * @as(f32, @floatFromInt(m.actions.len))), 1, pen);
}

fn drawPrompt(pr: Prompt, e: *const editor.Editor, font: rl.Font, view: hud.View) void {
    if (pr == .menu) return drawMenu(pr.menu, font, view);
    hud.rect(0, 0, view.w, view.h, hud.scrim);
    const box = promptBox(view);
    rl.drawRectangleRec(box, pale);
    rl.drawRectangleLinesEx(box, 2, pen);
    var buf: [world.name_capacity + 32]u8 = undefined;
    switch (pr) {
        .unsaved => |destination| {
            text(font, "Unsaved changes", box.x + prompt_inset, box.y + 18, Size.title, pen);
            text(font, switch (destination) {
                .leave => "Save the map and models before leaving?",
                .open => "Save the current map before opening another?",
                .new => "Save the current map before creating another?",
            }, box.x + prompt_inset, box.y + 70, Size.body, moss_ink);
            for (std.enums.values(LeaveChoice), 0..) |choice, i| button(font, promptButton(box, i, leave_choices), ui.tagTitle(choice), switch (choice) {
                .save => confirm,
                .discard => warn,
                .cancel => rule,
            }, if (choice == .discard) pale else pen, Size.button);
        },
        .new => |n| {
            text(font, if (n.save_as == null) "New map" else "Save map as", box.x + prompt_inset, box.y + 18, Size.title, pen);
            text(font, "Name (type it)", box.x + prompt_inset, box.y + 62, Size.small, moss_ink);
            const shown = std.fmt.bufPrintZ(&buf, "{s}_", .{n.name.constSlice()}) catch unreachable;
            rl.drawRectangleRec(rl.Rectangle.init(box.x + prompt_inset, box.y + 84, box.width - 2 * prompt_inset, 34), row_fill);
            text(font, shown, box.x + prompt_inset + 8, box.y + 90, Size.value, pen);
            var floors = n;
            for (floor_settings, 0..) |setting, i| {
                const track = promptTrack(box, i);
                const value = floors.floor(setting).*;
                const r = setting.range();
                var number: [32]u8 = undefined;
                const label = std.fmt.bufPrintZ(&buf, "{s}: {s} m", .{ setting.label(), ui.valueText(&number, r[2], value) }) catch unreachable;
                text(font, label, track.x, track.y - 26, Size.body, pen);
                ui.gauge(track, ui.toFraction(r[0], r[1], value), moss_ink);
            }
            const fits = n.save_as == null or e.fitsFloor(n.w, n.d);
            if (!fits) text(font, "An object or the hero start is outside this floor.", box.x + prompt_inset, box.y + 251, Size.caption, warn);
            button(font, newButton(box, .create), if (n.save_as == null) "Create" else "Save", if (n.name.len > 0 and fits) confirm else rule, pen, Size.button);
            button(font, newButton(box, .cancel), "Cancel", rule, pen, Size.button);
        },
        .open => |o| {
            text(font, "Open map", box.x + prompt_inset, box.y + 18, Size.title, pen);
            for (o.names[o.scroll..@min(o.names.len, o.scroll + open_rows)], 0..) |name, i| {
                const row = listRow(box, i);
                rl.drawRectangleRec(row, row_fill);
                text(font, nullTerminated(&buf, name), row.x + 8, row.y + 3, Size.body, pen);
                ui.hoverOutline(row);
            }
            if (o.names.len == 0) text(font, "No maps yet. Make one with New.", box.x + prompt_inset, box.y + 60, Size.body, moss_ink);
            button(font, openCancel(box), "Cancel", rule, pen, Size.button);
        },
        .menu => unreachable,
    }
}

fn openCancel(box: rl.Rectangle) rl.Rectangle {
    return promptButton(box, 0, 1);
}

test "the map's Look tab edits the selection's own look, and its defaults button opens and leaves the viewer" {
    const area = try arena.testArena();
    defer area.destroy();
    var e = editor.Editor{};
    defer e.deinit();
    const tree = try e.place(.{ .kind = .tree, .x = 0, .z = 0 });
    e.select(tree, false);
    var panel = Panel{ .tab = .look };
    var look = editor_look.Look{};
    look.selectModel(.tree);
    look.selectSlot(.leaves);
    var draft = wardrobe.Looks{};
    const size = hud.View.reference;
    const view = ui.view(size);
    const release = controls.MenuInput{ .mouse_pressed = true, .mouse_released = true };
    const red = editor_look.sliderTrack(view, .red);
    _ = try panel.update(&e, &look, &draft, release, size, pixels(view, red.x + red.width, red.y), 0, area);
    try std.testing.expectEqual(wardrobe.Looks{}, draft);
    const own = e.map.at(tree).?.tailoring.of(.leaves);
    try std.testing.expect(own.set.count() == 1 and own.set.contains(.red) and own.values.red == 255);
    try std.testing.expect(e.gesture == null);

    const b = editor_look.defaultsButton(view);
    try std.testing.expectEqual(Request.isolate, try panel.update(&e, &look, &draft, .{ .mouse_pressed = true }, size, inside(view, b), 0, area));
    look.isolated = true;
    const green = editor_look.sliderTrack(view, .green);
    const green_end = pixels(view, green.x + green.width, green.y);
    _ = try panel.update(&e, &look, &draft, .{ .mouse_pressed = true, .mouse_down = true }, size, green_end, 0, area);
    try std.testing.expectEqual(@as(u8, 255), draft.leaves.green);
    try std.testing.expect(look.dragging());
    look.setIsolated(false);
    _ = try panel.update(&e, &look, &draft, .{ .mouse_down = true }, size, green_end, 0, area);
    try std.testing.expectEqual(own, e.map.at(tree).?.tailoring.of(.leaves));
    look.setIsolated(true);
    const object = clickAt(view, tabButton(view, .object)).mouse;
    _ = try panel.update(&e, &look, &draft, release, size, object, 0, area);
    try std.testing.expect(panel.tab == .object and !look.isolated);
    try std.testing.expectEqual(tree, e.lead().?);
    panel.tab = .look;
    look.isolated = true;
    _ = try panel.update(&e, &look, &draft, .{ .mouse_pressed = true }, size, inside(view, b), 0, area);
    try std.testing.expect(!look.isolated);
    for ([_]wardrobe.Model{ .cracked_soul, .chest }) |model| {
        look.selectModel(model);
        const pointer = inside(view, b);
        try std.testing.expectEqual(Request.none, try panel.update(&e, &look, &draft, release, size, pointer, 0, area));
        look.isolated = true;
        try std.testing.expectEqual(Request.none, try panel.update(&e, &look, &draft, release, size, pointer, 0, area));
        try std.testing.expect(!look.isolated);
    }
}
