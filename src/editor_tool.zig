const std = @import("std");
const rl = @import("raylib");
const world = @import("world.zig");
const jitter = @import("jitter.zig");
const arena = @import("arena.zig");
const terrain = arena.terrain;
const wardrobe = @import("wardrobe.zig");
const editor = @import("editor.zig");
const Editor = editor.Editor;
const Orbit = editor.Orbit;
const Field = editor.Field;
const Menu = editor.Menu;
const SceneRevision = editor.SceneRevision;
const listed = editor.listed;
const start_id = editor.start_id;
const settle_seconds = editor.settle_seconds;
const Input = @import("editor_input.zig").Input;
const Placement = world.Placement;
const V = rl.Vector3;
const v = V.init;
const gpa = std.heap.page_allocator;

pub fn rayHitsSphere(ray: rl.Ray, center: V, radius: f32) ?f32 {
    const o = rl.math.vector3Subtract(ray.position, center);
    const along = -rl.math.vector3DotProduct(o, ray.direction);
    if (along < 0) return null;
    const closest = rl.math.vector3Add(o, rl.math.vector3Scale(ray.direction, along));
    const miss = rl.math.vector3Length(closest);
    if (miss > radius) return null;
    return miss / radius;
}

fn rayAt(ray: rl.Ray, t: f32) V {
    return rl.math.vector3Add(ray.position, rl.math.vector3Scale(ray.direction, t));
}

fn rayToHeight(ray: rl.Ray, y: f32) f32 {
    return (y - ray.position.y) / ray.direction.y;
}

pub fn groundHit(ray: rl.Ray, ground: *const terrain.Ground) ?V {
    if (ray.direction.y > -0.0001) return null;
    const plane = rayToHeight(ray, arena.floor_y);
    if (ground.flat) return rayAt(ray, plane);
    const below = struct {
        fn at(g: *const terrain.Ground, p: V) bool {
            return p.y <= arena.floor_y + g.top(p.x, p.z);
        }
    }.at;
    var t = @max(0, rayToHeight(ray, arena.floor_y + terrain.levelRise(terrain.max_level)));
    const last = rayToHeight(ray, arena.floor_y + terrain.levelRise(terrain.min_level) - 1);
    var prev = t;
    while (t <= last) : (t += terrain.cell * 0.2) {
        if (below(ground, rayAt(ray, t))) {
            var lo = prev;
            var hi = t;
            for (0..10) |_| {
                const mid = (lo + hi) / 2;
                if (below(ground, rayAt(ray, mid))) hi = mid else lo = mid;
            }
            return rayAt(ray, hi);
        }
        prev = t;
    }
    return rayAt(ray, plane);
}

pub const Request = union(enum) { none, save, leave, playtest, preview, isolate, looks: wardrobe.Looks, menu: Menu };

pub const drag_threshold: f32 = 4;

pub fn dragged(dx: f32, dy: f32) bool {
    return dx * dx + dy * dy >= drag_threshold * drag_threshold;
}

pub const Drag = struct {
    from: V,
    press: rl.Vector2,
    started: bool = false,
};

pub const BoxSelect = struct {
    from: rl.Vector2,
    to: rl.Vector2,
    add: bool,

    fn contains(b: BoxSelect, at: V, in: Input, size: rl.Vector2) bool {
        const p = in.filter.projectWorld(at, in.camera, size);
        return p.x >= @min(b.from.x, b.to.x) and p.x <= @max(b.from.x, b.to.x) and
            p.y >= @min(b.from.y, b.to.y) and p.y <= @max(b.from.y, b.to.y);
    }
};

// The placement under the cursor: the sphere the ray passes closest to the centre of, relative to its size.
pub fn pick(e: *const Editor, ray: rl.Ray) ?u32 {
    var best: ?u32 = null;
    var score = std.math.inf(f32);
    for (e.map.placements.items) |p| {
        const b = e.bound(p);
        const s = rayHitsSphere(ray, b.center, b.radius) orelse continue;
        if (s < score) {
            score = s;
            best = p.id;
        }
    }
    const marker = v(e.map.start.x, arena.floor_y + e.startPosition().y + 0.9, e.map.start.z);
    if (rayHitsSphere(ray, marker, 0.7)) |s| if (s < score) {
        best = start_id;
    };
    return best;
}

pub const Wheel = struct {
    field: Field,
    amount: f32,

    fn edit(w: Wheel, p: *Placement, fields: []const Field) void {
        if (!listed(fields, w.field)) return;
        if (w.field == .scale) p.scale *= 1 + w.amount else w.field.shift(p, w.amount);
    }
};

pub fn wheelEdit(wheel: f32, shift: bool, alt: bool, ctrl: bool) Wheel {
    const fine = ctrl and (shift or alt);
    if (shift) return .{ .field = .scale, .amount = wheel * (if (fine) @as(f32, 0.005) else 0.04) };
    if (alt) return .{ .field = .lean, .amount = wheel * (if (fine) @as(f32, 0.1) else 0.5) };
    if (ctrl) return .{ .field = .lean_dir, .amount = wheel * 10 };
    return .{ .field = .yaw, .amount = wheel * 7.5 };
}

pub const Tool = struct {
    drag: ?Drag = null,
    box: ?BoxSelect = null,
    hover: ?u32 = null,
    wheel_idle: f32 = 0,
    wheel_mode: ?Field = null,
    wheel_serial: u32 = 0,
    originals: std.ArrayListUnmanaged(Placement) = .{},
    start_origin: world.Start = .{},
    painting: bool = false,
    cursor: ?V = null,
    right_press: ?rl.Vector2 = null,
    ground_hit: ?struct { ray: rl.Ray, serial: u64, point: ?V } = null,
    pick_hit: ?struct { ray: rl.Ray, revision: SceneRevision, id: ?u32 } = null,

    fn hitGround(t: *Tool, ray: rl.Ray, ground: *const terrain.Ground) ?V {
        if (t.ground_hit) |hit| {
            if (hit.serial == ground.serial and std.meta.eql(hit.ray, ray)) return hit.point;
        }
        const point = groundHit(ray, ground);
        t.ground_hit = .{ .ray = ray, .serial = ground.serial, .point = point };
        return point;
    }

    pub fn deinit(t: *Tool) void {
        t.originals.deinit(gpa);
    }

    fn pickAt(t: *Tool, e: *const Editor, ray: rl.Ray) ?u32 {
        const revision = e.sceneRevision();
        if (t.pick_hit) |hit| {
            if (std.meta.eql(revision, hit.revision) and std.meta.eql(ray, hit.ray)) return hit.id;
        }
        const id = pick(e, ray);
        t.pick_hit = .{ .ray = ray, .revision = revision, .id = id };
        return id;
    }

    fn endPaint(t: *Tool, e: *Editor) !void {
        if (!t.painting) return;
        t.painting = false;
        try e.endStroke();
    }

    pub fn endWheel(t: *Tool, e: *Editor) !void {
        if (t.wheel_mode == null) return;
        t.wheel_mode = null;
        if (e.gesture != null and e.gesture_serial == t.wheel_serial) try e.endGesture();
    }

    pub fn finishGesture(t: *Tool, e: *Editor) !void {
        try t.endWheel(e);
        try t.endPaint(e);
        if (t.drag) |d| if (d.started) try t.finishDrag(e);
        t.drag = null;
        t.box = null;
        t.right_press = null;
        try e.endGesture();
    }

    fn beginDrag(t: *Tool, e: *Editor) !void {
        try e.beginGesture();
        t.originals.clearRetainingCapacity();
        for (e.selection.items) |id| if (e.map.get(id)) |p| try t.originals.append(gpa, p.*);
        t.start_origin = e.map.start;
    }

    fn moveDrag(t: *Tool, e: *Editor, dx: f32, dz: f32) void {
        const moves_start = e.selected(start_id);
        const inf = std.math.inf(f32);
        var min_x = if (moves_start) t.start_origin.x else inf;
        var max_x = if (moves_start) t.start_origin.x else -inf;
        var min_z = if (moves_start) t.start_origin.z else inf;
        var max_z = if (moves_start) t.start_origin.z else -inf;
        for (t.originals.items) |o| {
            min_x = @min(min_x, o.x);
            max_x = @max(max_x, o.x);
            min_z = @min(min_z, o.z);
            max_z = @max(max_z, o.z);
        }
        const shift_x = dragShift(dx, min_x, max_x, e.map.halfX());
        const shift_z = dragShift(dz, min_z, max_z, e.map.halfZ());
        for (t.originals.items) |o| {
            const p = e.map.get(o.id) orelse continue;
            const x = o.x + shift_x;
            const z = o.z + shift_z;
            if (p.x == x and p.z == z) continue;
            p.x = x;
            p.z = z;
            e.touchGeometry(o.id, p.kind);
        }
        if (moves_start) {
            e.map.start.x = t.start_origin.x + shift_x;
            e.map.start.z = t.start_origin.z + shift_z;
        }
    }

    fn dragShift(delta: f32, low: f32, high: f32, half: f32) f32 {
        const lower = -half - low;
        const upper = half - high;
        return if (lower <= upper) std.math.clamp(delta, lower, upper) else 0;
    }

    fn finishDrag(t: *Tool, e: *Editor) !void {
        for (t.originals.items) |o| {
            const p = (e.map.get(o.id) orelse continue).*;
            const refusal = jitter.check(&e.map, p, e.selection.items);
            if (refusal != .ok) {
                try e.cancelGesture();
                e.refuse(refusal, p.kind);
                return;
            }
        }
        try e.endGesture();
    }

    pub fn update(t: *Tool, e: *Editor, in: Input) !Request {
        if (e.message_time > 0) e.message_time = @max(0, e.message_time - in.dt);
        if (in.look) e.orbit.look(in.mouse_delta.x, in.mouse_delta.y);
        if (in.pan.x != 0 or in.pan.y != 0) e.orbit.pan(in.pan.x, in.pan.y, in.dt);
        const hit = t.hitGround(in.ray, e.groundNow());
        const last_cursor = t.cursor;
        t.cursor = if (in.over_ui) null else hit;
        t.hover = if (in.over_ui) null else t.pickAt(e, in.ray);
        if (hit) |h| e.rollGhost(h.x, h.z) else e.ghost = null;

        if (t.wheel_mode != null) {
            t.wheel_idle += in.dt;
            if (t.wheel_idle > settle_seconds) try t.endWheel(e);
        }
        if (in.wheel != 0 and !in.over_ui) {
            const grabbed = if (t.hover) |id| e.selected(id) else false;
            if (grabbed and t.drag == null) {
                const w = wheelEdit(in.wheel, in.shift, in.alt, in.ctrl);
                if (t.wheel_mode != w.field or !e.continuesGesture(t.wheel_serial)) {
                    try t.endWheel(e);
                    try e.beginGesture();
                    t.wheel_mode = w.field;
                    t.wheel_serial = e.gesture_serial;
                }
                t.wheel_idle = 0;
                e.editFields(w, Wheel.edit);
            } else e.orbit.zoom(in.wheel);
        }

        if (t.drag) |*d| {
            if (in.down) {
                if (!d.started and dragged(in.mouse.x - d.press.x, in.mouse.y - d.press.y)) {
                    d.started = true;
                    try t.beginDrag(e);
                }
                if (d.started) if (hit) |h| t.moveDrag(e, h.x - d.from.x, h.z - d.from.z);
            } else {
                if (d.started) try t.finishDrag(e);
                t.drag = null;
            }
        } else if (t.painting) {
            if (in.down) {
                if (t.cursor) |h| {
                    if (last_cursor) |last| {
                        const dx = h.x - last.x;
                        const dz = h.z - last.z;
                        const steps: usize = @intFromFloat(@ceil(@max(@abs(dx), @abs(dz)) / (terrain.cell / 2)));
                        for (1..@max(1, steps)) |i| {
                            const fraction = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
                            e.paint(last.x + dx * fraction, last.z + dz * fraction, in.shift);
                        }
                    }
                    e.paint(h.x, h.z, in.shift);
                }
            } else try t.endPaint(e);
        } else if (t.box) |*b| {
            b.to = in.mouse;
            if (!in.down) {
                try selectBox(e, b.*, in, @import("render_target.zig").windowPixels());
                t.box = null;
            }
        } else if (in.pressed and !in.over_ui) {
            try t.endWheel(e);
            switch (e.armed) {
                .kind => |kind| if (e.ghost != null and (try e.placeGhost()) == null) e.refuse(e.ghost_state, kind),
                .ground, .cover => if (hit) |h| {
                    try e.beginStroke();
                    t.painting = true;
                    e.paint(h.x, h.z, in.shift);
                },
                .water => if (hit) |h| try e.pour(h.x, h.z, in.shift),
                .start => if (hit) |h| try e.placeStart(h.x, h.z),
                .none, .floor => if (t.hover) |id| {
                    if (in.shift) e.select(id, true) else if (!e.selected(id)) e.select(id, false);
                    if (e.selected(id)) if (hit) |h| {
                        t.drag = .{ .from = h, .press = in.mouse };
                    };
                } else {
                    t.box = .{ .from = in.mouse, .to = in.mouse, .add = in.shift };
                },
            }
        }

        if (in.undo or in.redo or in.delete or in.duplicate or in.copy or in.paste or in.reroll) {
            try t.endPaint(e);
            try t.endWheel(e);
        }
        if (in.undo) {
            if (try e.undo()) |l| return .{ .looks = l.after };
        }
        if (in.redo) {
            if (try e.redo()) |l| return .{ .looks = l.after };
        }
        // Each is its own undo entry, so none may land inside an open drag or slider gesture.
        if (e.gesture == null) {
            if (in.delete) try e.deleteSelection();
            if (in.copy) try e.copySelection();
            if (in.paste) if (t.cursor) |at| try e.pasteAt(at);
            if (in.duplicate) try e.duplicateSelection();
            if (in.reroll) try e.rerollSelection();
        }
        if (in.focus) e.focus();
        if (in.look_pressed) t.right_press = if (in.over_ui) null else in.mouse;
        if (in.look_released) if (t.right_press) |p| {
            t.right_press = null;
            const idle = t.drag == null and t.box == null and !t.painting;
            if (idle and !dragged(in.mouse.x - p.x, in.mouse.y - p.y)) {
                try t.endWheel(e);
                if (e.gesture == null) if (e.menu(in.mouse, t.hover, hit)) |m| return .{ .menu = m };
            }
        };
        if (in.save) return .save;
        if (in.playtest) return .playtest;
        if (in.preview) return .preview;
        if (in.isolate) return .isolate;
        if (in.escape) {
            if (t.drag) |d| {
                if (d.started) try e.cancelGesture();
                t.drag = null;
            } else if (t.box != null) {
                t.box = null;
            } else if (t.painting) {
                try t.endPaint(e);
            } else if (e.selection.items.len > 0) {
                e.deselect();
            } else if (e.armed != .none) {
                e.arm(.none);
            } else return .leave;
        }
        return .none;
    }

    fn selectBox(e: *Editor, b: BoxSelect, in: Input, size: rl.Vector2) !void {
        if (!b.add) e.deselect();
        const existing = e.selection.items.len;
        if (!dragged(b.to.x - b.from.x, 0) and !dragged(0, b.to.y - b.from.y)) return;
        for (e.map.placements.items) |p| {
            if (b.contains(e.groundPoint(p), in, size) and std.mem.indexOfScalar(u32, e.selection.items[0..existing], p.id) == null)
                try e.selection.append(gpa, p.id);
        }
        if (b.contains(e.startMarker(), in, size) and !e.selected(start_id)) try e.selection.append(gpa, start_id);
    }

};

const testing = std.testing;

fn frameAt(x: f32, z: f32, mouse: rl.Vector2) Input {
    return .{ .camera = (Orbit{}).camera(), .ray = downAt(x, z), .mouse = mouse, .dt = 1.0 / 60.0 };
}

fn downAt(x: f32, z: f32) rl.Ray {
    return .{ .position = v(x, 10, z), .direction = v(0, -1, 0) };
}

test "a selection box includes the hero start once across additive selections" {
    var e = Editor{};
    defer e.deinit();
    var in = frameAt(0, 0, .init(0, 0));
    in.camera = (Orbit{ .target = e.startMarker() }).camera();
    var box = BoxSelect{ .from = .init(410, 310), .to = .init(390, 290), .add = false };
    try Tool.selectBox(&e, box, in, .init(800, 600));
    box.add = true;
    try Tool.selectBox(&e, box, in, .init(800, 600));
    try testing.expectEqualSlices(u32, &.{start_id}, e.selection.items);
}

test "the wheel only edits what a kind saves and bakes" {
    var e = Editor{};
    defer e.deinit();
    const arch = try e.place(.{ .kind = .arch, .x = 0, .z = 0, .shape = .{ .w = 1.7, .d = 0.46, .top = 3 } });
    const gate = try e.place(.{ .kind = .gate, .x = 6, .z = 0 });
    const pib = try e.place(.{ .kind = .pib, .x = -6, .z = 0 });
    for ([_]u32{ arch, gate, pib, start_id }) |id| e.select(id, true);
    e.editFields(wheelEdit(3, true, false, false), Wheel.edit);
    e.editFields(wheelEdit(3, false, true, false), Wheel.edit);
    try testing.expectEqual(world.Start{}, e.map.start);
    e.editFields(wheelEdit(3, false, false, false), Wheel.edit);
    try testing.expect(e.map.start.yaw > 0);
    for ([_]u32{ arch, gate, pib }) |id| try testing.expectEqual(@as(f32, 1), e.map.get(id).?.scale);
    try testing.expectEqual(@as(f32, 0), e.map.get(gate).?.yaw);
    try testing.expectEqual(@as(f32, 0), e.map.get(gate).?.lean);
    try testing.expectEqual(@as(f32, 0), e.map.get(pib).?.lean);
    try testing.expect(e.map.get(arch).?.lean > 0 and e.map.get(pib).?.yaw > 0);
}

test "a held ramp drag invalidates ground only when the ramp moves" {
    var e = Editor{};
    defer e.deinit();
    var t = Tool{};
    defer t.deinit();
    const id = try e.place(.{ .kind = .ramp, .x = 0, .z = 0, .shape = jitter.defaultShape(.ramp) });
    e.select(id, false);
    try t.beginDrag(&e);
    t.moveDrag(&e, 1, 0);
    const built = e.groundNow().serial;
    const revision = e.placement_serial;
    t.moveDrag(&e, 1, 0);
    try testing.expectEqual(built, e.groundNow().serial);
    try testing.expectEqual(revision, e.placement_serial);
    t.moveDrag(&e, 1, 1);
    try testing.expect(e.groundNow().serial != built);
    try testing.expect(e.placement_serial != revision);
}

test "the cached ground hit follows both the ray and a terrain edit under a stationary cursor" {
    var e = Editor{};
    defer e.deinit();
    var t = Tool{};
    defer t.deinit();
    const ray = downAt(1.25, 2.25);
    const flat = t.hitGround(ray, e.groundNow()).?;
    try testing.expectEqual(flat, t.hitGround(ray, e.groundNow()).?);
    e.paint(1.25, 2.25, false);
    const raised = t.hitGround(ray, e.groundNow()).?;
    try testing.expectApproxEqAbs(terrain.step, raised.y - flat.y, 0.001);
    const moved = t.hitGround(downAt(6, 6), e.groundNow()).?;
    try testing.expectApproxEqAbs(flat.y, moved.y, 0.001);
    try testing.expectEqual(@as(f32, 6), moved.x);
}

test "a stationary pick follows placement edits, undo, the start marker and map replacement" {
    var e = Editor{};
    defer e.deinit();
    var t = Tool{};
    defer t.deinit();
    const ray = downAt(4, 2);
    _ = e.groundNow();
    try testing.expectEqual(null, t.pickAt(&e, ray));
    const id = try e.place(.{ .kind = .pib, .x = 4, .z = 2 });
    try testing.expectEqual(id, t.pickAt(&e, ray).?);
    e.select(id, false);
    try e.deleteSelection();
    try testing.expectEqual(null, t.pickAt(&e, ray));
    _ = try e.undo();
    try testing.expectEqual(id, t.pickAt(&e, ray).?);
    e.reset(.{}, "");
    try testing.expectEqual(null, t.pickAt(&e, ray));
    e.moveStart(4, 2);
    try testing.expectEqual(start_id, t.pickAt(&e, ray).?);
    try testing.expectEqual(null, t.pickAt(&e, downAt(8, 2)));
}

test "finishing an edit for a file command validates drags and banks paint and gauges" {
    var e = Editor{};
    defer e.deinit();
    var t = Tool{};
    defer t.deinit();
    const id = try e.place(.{ .kind = .tree, .x = 0, .z = 0 });
    _ = try e.place(.{ .kind = .tree, .x = 2, .z = 0 });
    var input = frameAt(0, 0, .{ .x = 10, .y = 10 });
    input.pressed = true;
    input.down = true;
    _ = try t.update(&e, input);
    input = frameAt(2, 0, .{ .x = 100, .y = 10 });
    input.down = true;
    _ = try t.update(&e, input);
    try t.finishGesture(&e);
    try testing.expectEqual(@as(f32, 0), e.map.get(id).?.x);
    try testing.expect(t.drag == null and e.gesture == null);
    e.dirty = false;
    try e.beginGesture();
    e.setFloor(30, 30);
    try t.finishGesture(&e);
    try testing.expect(e.dirty and e.gesture == null);
    e.dirty = false;
    try e.beginStroke();
    t.painting = true;
    e.paint(0, 0, false);
    try t.finishGesture(&e);
    try testing.expect(e.dirty and e.stroke == null and !t.painting);
}

test "dragging a group to the floor edge preserves its spacing and undoes as one move" {
    var e = Editor{};
    defer e.deinit();
    var t = Tool{};
    defer t.deinit();
    e.setFloor(8, 8);
    e.moveStart(-2, -3);
    const a = try e.place(.{ .kind = .tree, .x = 0, .z = 0 });
    const b = try e.place(.{ .kind = .tree, .x = 2, .z = 1 });
    e.select(a, false);
    e.select(b, true);
    e.select(start_id, true);
    try t.beginDrag(&e);
    t.moveDrag(&e, 6, -6);
    try t.finishDrag(&e);
    try testing.expectEqual(v(2, 0, -1), v(e.map.at(a).?.x, 0, e.map.at(a).?.z));
    try testing.expectEqual(v(4, 0, 0), v(e.map.at(b).?.x, 0, e.map.at(b).?.z));
    try testing.expectEqual(v(0, 0, -4), e.startPosition());
    _ = try e.undo();
    try testing.expectEqual(v(0, 0, 0), v(e.map.at(a).?.x, 0, e.map.at(a).?.z));
    try testing.expectEqual(v(2, 0, 1), v(e.map.at(b).?.x, 0, e.map.at(b).?.z));
    try testing.expectEqual(v(-2, 0, -3), e.startPosition());
}

test "a drag that ends refused snaps back, a clear one is one entry, and wheel ticks bank as one gesture" {
    var e = Editor{};
    defer e.deinit();
    var t = Tool{};
    defer t.deinit();
    const a = try e.place(.{ .kind = .tree, .x = 0, .z = 0 });
    _ = try e.place(.{ .kind = .tree, .x = 6, .z = 0 });
    const entries = e.history.entries.items.len;
    var in = frameAt(0, 0, .{ .x = 100, .y = 100 });
    in.pressed = true;
    in.down = true;
    _ = try t.update(&e, in);
    try testing.expect(e.selected(a));
    in = frameAt(3, 0, .{ .x = 140, .y = 100 });
    in.down = true;
    _ = try t.update(&e, in);
    in = frameAt(6, 0, .{ .x = 180, .y = 100 });
    in.down = true;
    _ = try t.update(&e, in);
    try testing.expectEqual(@as(f32, 6), e.map.get(a).?.x);
    _ = try t.update(&e, frameAt(6, 0, .{ .x = 180, .y = 100 }));
    try testing.expectEqual(@as(f32, 0), e.map.get(a).?.x);
    try testing.expectEqual(entries, e.history.entries.items.len);

    in = frameAt(0, 0, .{ .x = 100, .y = 100 });
    in.pressed = true;
    in.down = true;
    _ = try t.update(&e, in);
    in = frameAt(0, 3, .{ .x = 100, .y = 140 });
    in.down = true;
    _ = try t.update(&e, in);
    _ = try t.update(&e, frameAt(0, 3, .{ .x = 100, .y = 140 }));
    try testing.expectEqual(@as(f32, 3), e.map.get(a).?.z);
    try testing.expectEqual(entries + 1, e.history.entries.items.len);

    const yaw = e.map.get(a).?.yaw;
    for (0..4) |_| {
        in = frameAt(0, 3, .{ .x = 100, .y = 140 });
        in.wheel = 1;
        _ = try t.update(&e, in);
    }
    try testing.expectApproxEqAbs(@mod(yaw + 30, 360), e.map.get(a).?.yaw, 0.001);
    for (0..40) |_| _ = try t.update(&e, frameAt(0, 3, .{ .x = 100, .y = 140 }));
    try testing.expectEqual(entries + 2, e.history.entries.items.len);
}

test "a wheel run that outlives a selection change undoes each selection's turn" {
    var e = Editor{};
    defer e.deinit();
    var t = Tool{};
    defer t.deinit();
    const a = try e.place(.{ .kind = .tree, .x = 0, .z = 0 });
    const b = try e.place(.{ .kind = .tree, .x = 6, .z = 0 });
    e.select(a, false);
    var in = frameAt(0, 0, .{ .x = 100, .y = 100 });
    in.wheel = 1;
    _ = try t.update(&e, in);
    e.select(b, false);
    in = frameAt(6, 0, .{ .x = 100, .y = 100 });
    in.wheel = 1;
    _ = try t.update(&e, in);
    try t.finishGesture(&e);
    try testing.expect(e.map.at(a).?.yaw != 0 and e.map.at(b).?.yaw != 0);
    _ = try e.undo();
    try testing.expectEqual(@as(f32, 0), e.map.at(b).?.yaw);
    try testing.expect(e.map.at(a).?.yaw != 0);
    _ = try e.undo();
    try testing.expectEqual(@as(f32, 0), e.map.at(a).?.yaw);
}

test "a brush stroke is one undo entry and a ladder ghost turns to face the cliff beside it" {
    var e = Editor{};
    defer e.deinit();
    var t = Tool{};
    defer t.deinit();
    e.armed = .ground;
    e.brush = .{ .level = 1, .radius = 0.25 };
    var in = frameAt(0.25, 2.25, .{ .x = 100, .y = 100 });
    in.pressed = true;
    in.down = true;
    _ = try t.update(&e, in);
    for (1..8) |k| {
        in = frameAt(0.25 + 0.5 * @as(f32, @floatFromInt(k)), 2.25, .{ .x = 100, .y = 100 });
        in.down = true;
        _ = try t.update(&e, in);
    }
    _ = try t.update(&e, frameAt(4, 2.25, .{ .x = 100, .y = 100 }));
    try testing.expectEqual(@as(usize, 1), e.history.entries.items.len);
    try testing.expectEqual(terrain.step, e.groundNow().rise(2.25, 2.25));
    try testing.expectEqual(@as(f32, 0), e.groundNow().rise(2.25, 1.75));
    e.armed = .{ .kind = .ladder };
    e.rollGhost(2.25, 1.8);
    try testing.expectEqual(@as(f32, 0), e.ghost.?.yaw);
    e.rollGhost(4.25, 2.25);
    try testing.expectEqual(@as(f32, 270), e.ghost.?.yaw);
    _ = try e.undo();
    try testing.expectEqual(@as(f32, 0), e.groundNow().rise(2.25, 2.25));
    _ = try e.redo();
    try testing.expectEqual(terrain.step, e.groundNow().rise(2.25, 2.25));
}

test "pasting during a cover stroke banks the cover first and stops the held brush" {
    var e = Editor{};
    defer e.deinit();
    var tool = Tool{};
    defer tool.deinit();
    const original = try e.place(.{ .kind = .tree, .x = -4, .z = -4 });
    e.select(original, false);
    try e.copySelection();
    e.arm(.{ .cover = .dirt });
    const at = terrain.cellAt(2.25, 2.25).?;
    var in = frameAt(2.25, 2.25, .{ .x = 100, .y = 100 });
    in.pressed = true;
    in.down = true;
    _ = try tool.update(&e, in);
    in.pressed = false;
    in.paste = true;
    _ = try tool.update(&e, in);
    in.paste = false;
    _ = try tool.update(&e, in);
    try testing.expect(!tool.painting and e.stroke == null);
    try testing.expectEqual(@as(usize, 2), e.map.placements.items.len);
    try testing.expectEqual(@as(i8, 0), e.map.terrain.levels[at]);
    _ = try e.undo();
    try testing.expectEqual(@as(usize, 1), e.map.placements.items.len);
    try testing.expectEqual(terrain.Cover.dirt, e.map.terrain.cover[at]);
    _ = try e.undo();
    try testing.expectEqual(terrain.Cover.base, e.map.terrain.cover[at]);
}

test "a cover stroke paints only the cover layer as one undo entry and Shift paints the base cover back" {
    var e = Editor{};
    defer e.deinit();
    const serial = e.groundNow().serial;
    var t = Tool{};
    defer t.deinit();
    e.armed = .{ .cover = .dirt };
    e.brush = .{ .level = 3, .radius = 0.25 };
    var in = frameAt(0.25, 2.25, .{ .x = 100, .y = 100 });
    in.pressed = true;
    in.down = true;
    _ = try t.update(&e, in);
    in = frameAt(1.25, 2.25, .{ .x = 100, .y = 100 });
    in.down = true;
    _ = try t.update(&e, in);
    _ = try t.update(&e, frameAt(1.25, 2.25, .{ .x = 100, .y = 100 }));
    try testing.expectEqual(@as(usize, 1), e.history.entries.items.len);
    const painted = terrain.cellAt(1.25, 2.25).?;
    try testing.expectEqual(terrain.Cover.dirt, e.map.terrain.cover[terrain.cellAt(0.75, 2.25).?]);
    try testing.expectEqual(terrain.Cover.dirt, e.groundNow().cells[painted].cover);
    try testing.expectEqual(terrain.Cover.base, e.map.terrain.cover[terrain.cellAt(1.25, 2.75).?]);
    try testing.expect(std.mem.allEqual(i8, &e.map.terrain.levels, 0));
    in = frameAt(1.25, 2.25, .{ .x = 100, .y = 100 });
    in.pressed = true;
    in.down = true;
    in.shift = true;
    _ = try t.update(&e, in);
    _ = try t.update(&e, frameAt(1.25, 2.25, .{ .x = 100, .y = 100 }));
    try testing.expectEqual(terrain.Cover.base, e.map.terrain.cover[painted]);
    _ = try e.undo();
    try testing.expectEqual(terrain.Cover.dirt, e.map.terrain.cover[painted]);
    _ = try e.undo();
    try testing.expectEqual(terrain.Cover.base, e.groundNow().cells[painted].cover);
    _ = try e.redo();
    try testing.expectEqual(terrain.Cover.dirt, e.groundNow().cells[painted].cover);
    try testing.expectEqual(serial, e.ground.serial);
}
