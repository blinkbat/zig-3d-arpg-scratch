const std = @import("std");
const rl = @import("raylib");
const world = @import("world.zig");
const jitter = @import("jitter.zig");
const arena = @import("arena.zig");
const trunks = @import("trunks.zig");
const gen = @import("generation.zig");
const terrain = arena.terrain;
const wardrobe = @import("wardrobe.zig");
const sim = @import("game.zig");
const golem = @import("golem.zig");
const controls = @import("controls.zig");
const ui = @import("editor_ui.zig");
const World = world.World;
const Placement = world.Placement;
const Kind = world.Kind;
const V = rl.Vector3;
const v = V.init;
const gpa = std.heap.page_allocator;

// The start marker is selected and dragged like an object; never a placement's id.
pub const start_id: u32 = std.math.maxInt(u32);
pub const message_capacity = 96;

pub const Record = struct { id: u32, index: u32, placement: ?Placement };

// Pairs `present` with the same slots holding nothing, as the add of `present`; owns `present` even on failure.
fn appearing(present: []Record) !Entry {
    const empty = gpa.alloc(Record, present.len) catch |err| {
        gpa.free(present);
        return err;
    };
    for (present, empty) |r, *o| o.* = .{ .id = r.id, .index = r.index, .placement = null };
    return .{ .before = empty, .after = present };
}
pub const Header = struct { floor_w: f32, floor_d: f32, start: world.Start };
pub const SceneRevision = struct { placements: u64, ground: u64, start: world.Start };
pub const LookChange = struct { before: wardrobe.Looks, after: wardrobe.Looks };
pub const CellEdit = struct { index: u16, layer: terrain.Grid.Layer, before: i8, after: i8 };

pub const Entry = struct {
    before: []Record = &.{},
    after: []Record = &.{},
    header_before: ?Header = null,
    header_after: ?Header = null,
    looks: ?LookChange = null,
    terrain: ?[]CellEdit = null,

    fn touchesMap(e: Entry) bool {
        return e.before.len > 0 or e.after.len > 0 or e.header_before != null or e.header_after != null or e.terrain != null;
    }

    fn deinit(e: Entry) void {
        gpa.free(e.before);
        gpa.free(e.after);
        if (e.terrain) |t| gpa.free(t);
    }
};

pub const History = struct {
    entries: std.ArrayListUnmanaged(Entry) = .{},
    cursor: usize = 0,
    const limit = 512;

    pub fn deinit(h: *History) void {
        for (h.entries.items) |e| e.deinit();
        h.entries.deinit(gpa);
        h.* = .{};
    }

    fn push(h: *History, e: Entry) !void {
        for (h.entries.items[h.cursor..]) |old| old.deinit();
        h.entries.shrinkRetainingCapacity(h.cursor);
        if (h.entries.items.len == limit) {
            h.entries.items[0].deinit();
            _ = h.entries.orderedRemove(0);
        }
        try h.entries.append(gpa, e);
        h.cursor = h.entries.items.len;
    }
};

pub const Armed = union(enum) {
    none,
    kind: Kind,
    start,
    floor,
    ground,
    water,
    cover: terrain.Cover,

    pub fn paints(a: Armed) bool {
        return a == .ground or a == .water or a == .cover;
    }

    // The panel shows this mode's own settings rather than a selection's.
    pub fn drivesPanel(a: Armed) bool {
        return a == .floor or a.paints();
    }
};

pub const Brush = struct {
    level: i8 = 1,
    radius: f32 = 0.75,
};

pub const Orbit = struct {
    target: V = v(0, 0, 0),
    yaw: f32 = std.math.atan2(-sim.view_offset.x, -sim.view_offset.z),
    pitch: f32 = -std.math.atan2(sim.view_offset.y, @sqrt(sim.view_offset.x * sim.view_offset.x + sim.view_offset.z * sim.view_offset.z)),
    dist: f32 = play_dist,

    const play_dist = @sqrt(sim.view_offset.x * sim.view_offset.x + sim.view_offset.y * sim.view_offset.y + sim.view_offset.z * sim.view_offset.z);
    pub const min_pitch: f32 = -1.45;
    // Shallower than this, the orthographic near plane cuts the ground off the bottom of the view.
    pub const max_pitch: f32 = -0.3;

    pub fn eye(o: Orbit) V {
        const c = @cos(o.pitch);
        return v(o.target.x - o.dist * c * @sin(o.yaw), o.target.y - o.dist * @sin(o.pitch), o.target.z - o.dist * c * @cos(o.yaw));
    }

    pub fn camera(o: Orbit) rl.Camera3D {
        return .{ .position = o.eye(), .target = o.target, .up = v(0, 1, 0), .fovy = sim.view_height * o.dist / play_dist, .projection = .orthographic };
    }

    pub fn zoom(o: *Orbit, wheel: f32) void {
        o.dist = std.math.clamp(o.dist * (1 - 0.12 * wheel), 2, 120);
    }

    pub fn look(o: *Orbit, dx: f32, dy: f32) void {
        o.yaw -= dx * 0.008;
        o.pitch = std.math.clamp(o.pitch - dy * 0.008, min_pitch, max_pitch);
    }

    pub fn pan(o: *Orbit, right: f32, forward: f32) void {
        const step = o.dist * 0.02;
        const fx = @sin(o.yaw);
        const fz = @cos(o.yaw);
        o.target.x += (fx * forward - fz * right) * step;
        o.target.z += (fz * forward + fx * right) * step;
    }
};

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

pub const Gesture = struct {
    before: []Record,
    header_before: Header,
    saved_change: bool = false,

    fn headerMoved(g: Gesture, e: *const Editor) bool {
        return !std.meta.eql(g.header_before, e.header());
    }

    fn differs(g: Gesture, e: *const Editor) bool {
        if (g.headerMoved(e)) return true;
        for (g.before) |r| {
            if (!std.meta.eql(r.placement, e.map.at(r.id))) return true;
        }
        return false;
    }
};

pub const Field = enum {
    yaw,
    lean,
    lean_dir,
    scale,
    lift,
    seed,
    w,
    d,
    top,
    missing,
    floor_w,
    floor_d,
    level,
    brush,

    pub fn label(f: Field, kind: ?Kind) [:0]const u8 {
        if (kind != null and kind.? == .ramp) switch (f) {
            .w => return "Half run",
            .d => return "Half width",
            else => {},
        };
        return switch (f) {
            .yaw => "Yaw",
            .lean => "Lean",
            .lean_dir => "Lean direction",
            .scale => "Scale",
            .lift => "Lift",
            .seed => "Seed",
            .w => "Half length",
            .d => "Half thickness",
            .top => "Height",
            .missing => "Missing stones",
            .floor_w => "Floor width",
            .floor_d => "Floor depth",
            .level => "Ground level",
            .brush => "Brush radius",
        };
    }

    pub fn range(f: Field, kind: ?Kind) [3]f32 {
        return switch (f) {
            .yaw, .lean_dir => .{ 0, 360, 1 },
            .lean => bounded(kind, .lean, 0.5),
            .scale => .{ world.min_scale, world.max_scale, 0.01 },
            .lift => bounded(kind, .lift, 0.01),
            .seed => .{ 0, seed_span - 1, 1 },
            .w => bounded(kind, .w, 0.01),
            .d => bounded(kind, .d, 0.01),
            .top => bounded(kind, .top, 0.01),
            .missing => bounded(kind, .missing, 1),
            .floor_w, .floor_d => .{ world.min_floor, world.max_floor, 1 },
            .level => .{ terrain.min_level, terrain.max_level, 1 },
            .brush => .{ 0.25, 4, 0.25 },
        };
    }

    fn bounded(kind: ?Kind, field: world.Field, step: f32) [3]f32 {
        const r = world.limits(kind orelse .arch, field).?;
        return .{ r[0], r[1], step };
    }

    // The seed gauge edits the low 16 bits.
    const seed_span = 1 << 16;

    fn saved(f: Field) ?world.Field {
        return world.sameTag(world.Field, f);
    }

    fn float(f: Field, p: *Placement) ?*f32 {
        return switch (f) {
            .yaw => &p.yaw,
            .scale => &p.scale,
            else => world.floatOf(p, f.saved() orelse return null),
        };
    }

    pub fn get(f: Field, p: Placement) f32 {
        var copy = p;
        return switch (f) {
            .seed => @floatFromInt(p.seed % seed_span),
            .missing => @floatFromInt(p.shape.missing),
            else => f.float(&copy).?.*,
        };
    }

    // `Editor.editFields` wraps and clamps the float fields afterwards.
    pub fn shift(f: Field, p: *Placement, delta: f32) void {
        switch (f) {
            .seed => p.seed = (p.seed - p.seed % seed_span) + @as(u64, @intFromFloat(@mod(@as(f32, @floatFromInt(p.seed % seed_span)) + delta, seed_span))),
            .missing => {
                const r = f.range(p.kind);
                p.shape.missing = @intFromFloat(std.math.clamp(@as(f32, @floatFromInt(p.shape.missing)) + delta, r[0], r[1]));
            },
            else => f.float(p).?.* += delta,
        }
    }
};

pub fn listed(fields: []const Field, f: Field) bool {
    return std.mem.indexOfScalar(Field, fields, f) != null;
}

// Row order is the panel's; the set must match what the kind saves (`world.fieldsOf`) and bakes.
pub fn kindFields(kind: Kind) []const Field {
    return switch (kind) {
        inline else => |k| comptime ordered: {
            @setEvalBranchQuota(10_000);
            var shown = std.EnumSet(Field).initEmpty();
            if (k.turns()) shown.insert(.yaw);
            if (k.resizable()) shown.insert(.scale);
            for (world.fieldsOf(k)) |saved| {
                if (world.sameTag(Field, saved)) |field| shown.insert(field);
            }
            var rows: []const Field = &.{};
            for (std.enums.values(Field)) |field| {
                if (shown.contains(field)) rows = rows ++ .{field};
            }
            break :ordered rows;
        },
    };
}

pub const start_fields = [_]Field{.yaw};

test "each kind's gauges are exactly the fields it saves, turns and scales" {
    for (std.enums.values(Kind)) |kind| {
        const rows = kindFields(kind);
        try std.testing.expectEqual(kind.turns(), listed(rows, .yaw));
        try std.testing.expectEqual(kind.resizable(), listed(rows, .scale));
        var saved: usize = 0;
        for (world.fieldsOf(kind)) |f| {
            if (f == .mirror) continue;
            saved += 1;
            try std.testing.expect(listed(rows, std.meta.stringToEnum(Field, @tagName(f)).?));
        }
        try std.testing.expectEqual(rows.len, saved + @intFromBool(kind.turns()) + @intFromBool(kind.resizable()));
    }
}

pub const Editor = struct {
    map: World = .{},
    name: world.Name = .{},
    store: world.Store = .{ .root = null },
    dirty: bool = false,
    history: History = .{},
    pending_looks: ?LookChange = null,
    selection: std.ArrayListUnmanaged(u32) = .{},
    armed: Armed = .none,
    ghost: ?Placement = null,
    ghost_state: jitter.Refusal = .ok,
    ghost_needs_check: bool = true,
    prng: std.Random.DefaultPrng = std.Random.DefaultPrng.init(0x5eed),
    orbit: Orbit = .{},
    gesture: ?Gesture = null,
    gesture_serial: u32 = 0,
    // Ids whose geometry or transform changed since the view last looked; the view keeps them live until its next bake.
    changes: std.AutoArrayHashMapUnmanaged(u32, world.Kind) = .{},
    placement_serial: u64 = 0,
    floor_changed: bool = false,
    message: std.BoundedArray(u8, message_capacity) = .{},
    message_time: f32 = 0,
    brush: Brush = .{},
    ground: terrain.Ground = undefined,
    ground_stale: bool = true,
    ground_serial: u32 = 0,
    stroke: ?*terrain.Grid = null,
    // Bumped whenever `reset` swaps in another map, so the view drops everything it built from the last one.
    map_serial: u32 = 0,

    pub fn init(store_root: ?std.fs.Dir) Editor {
        return .{ .store = .{ .root = store_root } };
    }

    pub fn deinit(e: *Editor) void {
        e.map.deinit();
        e.history.deinit();
        e.selection.deinit(gpa);
        e.changes.deinit(gpa);
        e.dropPending();
    }

    fn dropPending(e: *Editor) void {
        if (e.gesture) |g| gpa.free(g.before);
        e.gesture = null;
        if (e.stroke) |s| gpa.destroy(s);
        e.stroke = null;
    }

    pub fn riseAt(e: *const Editor, x: f32, z: f32) f32 {
        return if (e.ground_stale) 0 else e.ground.rise(x, z);
    }

    pub fn topAt(e: *const Editor, x: f32, z: f32) f32 {
        return if (e.ground_stale) 0 else e.ground.top(x, z);
    }

    pub fn seated(e: *const Editor, p: Placement) Placement {
        return if (e.ground_stale) p else e.ground.seat(p);
    }

    pub fn lead(e: *const Editor) ?u32 {
        return if (e.selection.items.len > 0) e.selection.items[0] else null;
    }

    pub fn firstPlacement(e: *const Editor) ?Placement {
        return e.map.at(e.lead() orelse return null);
    }

    pub fn leadKind(e: *const Editor) ?world.Kind {
        return (e.firstPlacement() orelse return null).kind;
    }

    pub fn editable(e: *const Editor, id: u32) []const Field {
        if (id == start_id) return &start_fields;
        return kindFields((e.map.at(id) orelse return &.{}).kind);
    }

    pub fn groundPoint(e: *const Editor, p: Placement) V {
        return v(p.x, arena.floor_y + e.seated(p).lift, p.z);
    }

    pub fn bound(e: *const Editor, p: Placement) struct { center: V, radius: f32 } {
        const s = p.scale;
        const size: [2]f32 = switch (p.kind) {
            .tree => .{ 4.6 * s, 1.9 * s },
            .snag => .{ 4.0 * s, 1.4 * s },
            .grass => .{ 0.5 * s, 0.35 * s },
            .bird => .{ 0.64 * s, 0.54 * s },
            .arch, .pier, .wall => .{ p.shape.top, @max(p.shape.w, p.shape.top / 2) },
            .brazier => .{ 0.75 * s, 0.5 * s },
            .gate => .{ arena.lintel_y + 0.3, 2.0 },
            .ramp => .{ 0.6, @max(p.shape.w, p.shape.d) },
            .ladder => .{ 1.6, 0.45 },
            .golem => .{ golem.height, golem.scale },
            inline else => |k| if (comptime k.foe()) .{ 1.3, 0.65 } else @compileError("no pick bound for " ++ @tagName(k)),
        };
        const half = size[0] / 2;
        const tipped = trunks.Lean.degrees(p.lean, p.lean_dir).apply(v(0, half, 0));
        return .{ .center = rl.math.vector3Add(e.groundPoint(p), tipped), .radius = @max(size[1], half * 0.6) };
    }

    pub fn groundNow(e: *Editor) *const terrain.Ground {
        if (e.ground_stale) {
            e.ground.build(&e.map);
            e.ground_stale = false;
            e.ground_serial +%= 1;
        }
        return &e.ground;
    }

    pub fn say(e: *Editor, comptime fmt: []const u8, args: anytype) void {
        e.message = .{};
        const len = (std.fmt.bufPrint(&e.message.buffer, fmt, args) catch e.message.buffer[0..]).len;
        e.message.len = @intCast(len);
        e.message_time = 3;
    }

    fn refuse(e: *Editor, refusal: jitter.Refusal, kind: world.Kind) void {
        switch (refusal) {
            .ok => {},
            .overlap => e.say("Refused: it would sit inside another object", .{}),
            .full => e.say("Refused: the map holds no more {s}", .{kindLabel(kind)}),
        }
    }

    pub fn header(e: *const Editor) Header {
        return .{ .floor_w = e.map.floor_w, .floor_d = e.map.floor_d, .start = e.map.start };
    }

    fn setHeader(e: *Editor, h: Header) void {
        if (h.floor_w != e.map.floor_w or h.floor_d != e.map.floor_d) {
            e.ground_stale = true;
            e.floor_changed = true;
        }
        e.map.floor_w = h.floor_w;
        e.map.floor_d = h.floor_d;
        e.map.start = h.start;
    }

    fn touch(e: *Editor, id: u32, kind: world.Kind) void {
        e.placement_serial +%= 1;
        e.changes.put(gpa, id, kind) catch {};
        e.ghost_needs_check = true;
        if (kind.landform()) e.ground_stale = true;
    }

    pub fn sceneRevision(e: *const Editor) SceneRevision {
        return .{ .placements = e.placement_serial, .ground = e.ground.serial, .start = e.map.start };
    }

    pub fn selected(e: *const Editor, id: u32) bool {
        return std.mem.indexOfScalar(u32, e.selection.items, id) != null;
    }

    pub fn select(e: *Editor, id: u32, add: bool) void {
        if (!add) e.selection.clearRetainingCapacity();
        if (std.mem.indexOfScalar(u32, e.selection.items, id)) |i| {
            if (add) _ = e.selection.orderedRemove(i);
            return;
        }
        e.selection.append(gpa, id) catch {};
    }

    pub fn deselect(e: *Editor) void {
        e.selection.clearRetainingCapacity();
    }

    fn snapshot(e: *Editor, ids: []const u32) ![]Record {
        const records = try gpa.alloc(Record, ids.len);
        for (ids, records) |id, *r| {
            const index = e.map.indexOf(id);
            r.* = .{ .id = id, .index = @intCast(index orelse 0), .placement = if (index) |i| e.map.placements.items[i] else null };
        }
        return records;
    }

    fn applyRecords(e: *Editor, records: []const Record) !void {
        for (records) |r| {
            if (r.id == start_id) continue;
            const index = e.map.indexOf(r.id);
            if (r.placement) |p| {
                if (index) |i| {
                    e.map.placements.items[i] = p;
                } else {
                    try e.map.placements.insert(gpa, @min(r.index, e.map.placements.items.len), p);
                    e.map.next_id = @max(e.map.next_id, p.id + 1);
                }
                e.touch(r.id, p.kind);
            } else if (index) |i| {
                const removed = e.map.placements.orderedRemove(i);
                e.touch(r.id, removed.kind);
                if (std.mem.indexOfScalar(u32, e.selection.items, r.id)) |s| _ = e.selection.orderedRemove(s);
            }
        }
    }

    fn commit(e: *Editor, entry: Entry) !void {
        var full = entry;
        errdefer full.deinit();
        try e.bankLooks();
        if (entry.touchesMap()) full.terrain = try e.drainStranded(entry.terrain);
        try e.history.push(full);
        if (full.touchesMap()) e.dirty = true;
    }

    // Water the ground no longer holds dries in the same undo step as the change that broke its basin.
    fn drainStranded(e: *Editor, edits: ?[]CellEdit) !?[]CellEdit {
        const g = e.groundNow();
        var list = std.ArrayListUnmanaged(CellEdit){};
        defer list.deinit(gpa);
        if (edits) |t| try list.appendSlice(gpa, t);
        const kept = list.items.len;
        for (&e.map.terrain.water, g.cells, 0..) |*w, k, c| {
            if (w.* == terrain.dry or k.wet) continue;
            try list.append(gpa, .{ .index = @intCast(c), .layer = .water, .before = w.*, .after = terrain.dry });
        }
        if (list.items.len == kept) return edits;
        for (list.items[kept..]) |edit| e.map.terrain.water[edit.index] = terrain.dry;
        e.ground_stale = true;
        const out = try list.toOwnedSlice(gpa);
        if (edits) |t| gpa.free(t);
        return out;
    }

    pub fn undo(e: *Editor) !?LookChange {
        return e.step(false);
    }

    pub fn redo(e: *Editor) !?LookChange {
        return e.step(true);
    }

    fn step(e: *Editor, forward: bool) !?LookChange {
        try e.bankLooks();
        if (e.gesture != null or e.history.cursor == (if (forward) e.history.entries.items.len else 0)) return null;
        if (!forward) e.history.cursor -= 1;
        const entry = e.history.entries.items[e.history.cursor];
        if (forward) e.history.cursor += 1;
        try e.applyRecords(if (forward) entry.after else entry.before);
        if (if (forward) entry.header_after else entry.header_before) |h| e.setHeader(h);
        if (entry.terrain) |t| e.setTerrain(t, forward);
        if (entry.touchesMap()) e.dirty = true;
        const looks = entry.looks orelse return null;
        return if (forward) looks else .{ .before = looks.after, .after = looks.before };
    }

    // Undo walks the edits backwards, so a cell edited twice in one step ends where it began.
    fn setTerrain(e: *Editor, edits: []const CellEdit, after: bool) void {
        for (0..edits.len) |n| {
            const edit = edits[if (after) n else edits.len - 1 - n];
            e.map.terrain.set(edit.layer, edit.index, if (after) edit.after else edit.before);
        }
        e.ground_stale = true;
    }

    pub fn beginStroke(e: *Editor) !void {
        try e.endStroke();
        const before = try gpa.create(terrain.Grid);
        before.* = e.map.terrain;
        e.stroke = before;
    }

    pub fn pour(e: *Editor, x: f32, z: f32, drain: bool) !void {
        if (!e.map.floor().contains(x, z)) return;
        if (drain and !e.groundNow().wet(x, z)) return;
        try e.beginStroke();
        const g = e.groundNow();
        if (if (drain) g.drain(&e.map.terrain, g.surfaceCell(x, z).?) else g.fillAt(&e.map.terrain, x, z)) {
            e.ground_stale = true;
        } else if (!drain) e.say("Refused: no basin here holds water", .{});
        try e.endStroke();
    }

    // The Cover brush paints the armed cover, or the base cover when erasing; any other brush paints levels.
    pub fn paint(e: *Editor, x: f32, z: f32, erase: bool) void {
        e.paintWith(switch (e.armed) {
            .cover => |cover| cover,
            else => null,
        }, x, z, erase);
    }

    // Paints `cover`, or levels when it is null.
    fn paintWith(e: *Editor, cover: ?terrain.Cover, x: f32, z: f32, erase: bool) void {
        if (!e.map.floor().contains(x, z)) return;
        const layer: terrain.Grid.Layer, const value: i8 = if (cover) |c|
            .{ .cover, @intFromEnum(if (erase) terrain.Cover.base else c) }
        else
            .{ .levels, if (erase) 0 else e.brush.level };
        const grid = &e.map.terrain;
        const under = terrain.floorCell(x, z, e.map.halfX(), e.map.halfZ());
        const win = terrain.Window.around(x, z, e.brush.radius, e.brush.radius);
        for (win.j0..win.j1 + 1) |j| for (win.i0..win.i1 + 1) |i| {
            const c = terrain.index(i, j);
            const m = terrain.center(c);
            if (!terrain.onFloor(c, e.map.halfX() + terrain.cell / 2, e.map.halfZ() + terrain.cell / 2)) continue;
            const dx = m[0] - x;
            const dz = m[1] - z;
            if (c != under and dx * dx + dz * dz > e.brush.radius * e.brush.radius) continue;
            if (grid.get(layer, c) == value) continue;
            grid.set(layer, c, value);
            e.ground_stale = true;
        };
    }

    pub fn endStroke(e: *Editor) !void {
        const before = e.stroke orelse return;
        e.stroke = null;
        defer gpa.destroy(before);
        var edits = std.ArrayListUnmanaged(CellEdit){};
        defer edits.deinit(gpa);
        for (std.enums.values(terrain.Grid.Layer)) |layer| for (0..terrain.count) |c| {
            const b = before.get(layer, c);
            const a = e.map.terrain.get(layer, c);
            if (b != a) try edits.append(gpa, .{ .index = @intCast(c), .layer = layer, .before = b, .after = a });
        };
        if (edits.items.len == 0) return;
        try e.commit(.{ .terrain = try edits.toOwnedSlice(gpa) });
    }

    pub fn changeLooks(e: *Editor, before: wardrobe.Looks, after: wardrobe.Looks) void {
        const first = if (e.pending_looks) |change| change.before else before;
        e.pending_looks = if (std.meta.eql(first, after)) null else .{ .before = first, .after = after };
    }

    pub fn bankLooks(e: *Editor) !void {
        const change = e.pending_looks orelse return;
        try e.history.push(.{ .looks = change });
        e.pending_looks = null;
    }

    pub fn place(e: *Editor, p: Placement) !u32 {
        const id = try e.map.add(p);
        e.touch(id, p.kind);
        try e.commit(try appearing(try e.snapshot(&.{id})));
        return id;
    }

    pub fn deleteSelection(e: *Editor) !void {
        var ids = std.ArrayListUnmanaged(u32){};
        defer ids.deinit(gpa);
        for (e.selection.items) |id| if (id != start_id) try ids.append(gpa, id);
        if (ids.items.len == 0) return;
        const before = try e.snapshot(ids.items);
        // Undo re-inserts in ascending index order so every record lands where it was.
        std.mem.sort(Record, before, {}, struct {
            fn less(_: void, a: Record, b: Record) bool {
                return a.index < b.index;
            }
        }.less);
        const added = try appearing(before);
        const removal = Entry{ .before = added.after, .after = added.before };
        {
            errdefer removal.deinit();
            try e.applyRecords(removal.after);
        }
        try e.commit(removal);
    }

    pub fn duplicateSelection(e: *Editor) !void {
        var copies = std.ArrayListUnmanaged(u32){};
        defer copies.deinit(gpa);
        for (e.selection.items) |id| {
            const original = (e.map.get(id) orelse continue).*;
            if (jitter.full(&e.map, original.kind)) {
                e.refuse(.full, original.kind);
                continue;
            }
            const copy = try e.map.add(jitter.reroll(original, e.prng.random()));
            e.touch(copy, original.kind);
            try copies.append(gpa, copy);
        }
        if (copies.items.len == 0) return;
        try e.commit(try appearing(try e.snapshot(copies.items)));
        e.deselect();
        try e.selection.appendSlice(gpa, copies.items);
    }

    pub fn rerollSelection(e: *Editor) !void {
        if (e.selection.items.len == 0) return;
        try e.beginGesture();
        for (e.selection.items) |id| {
            const p = e.map.get(id) orelse continue;
            p.* = jitter.reroll(p.*, e.prng.random());
            e.touch(id, p.kind);
        }
        try e.endGesture();
    }

    pub fn beginGesture(e: *Editor) !void {
        if (e.gesture != null) try e.endGesture();
        e.gesture = .{ .before = try e.snapshot(e.selection.items), .header_before = e.header() };
        e.gesture_serial +%= 1;
    }

    pub fn endGesture(e: *Editor) !void {
        const g = e.gesture orelse return;
        if (!g.differs(e)) {
            e.gesture = null;
            gpa.free(g.before);
            return;
        }
        const ids = try gpa.alloc(u32, g.before.len);
        defer gpa.free(ids);
        for (g.before, ids) |r, *id| id.* = r.id;
        const after = try e.snapshot(ids);
        e.gesture = null;
        const header_moved = g.headerMoved(e);
        try e.commit(.{
            .before = g.before,
            .after = after,
            .header_before = if (header_moved) g.header_before else null,
            .header_after = if (header_moved) e.header() else null,
        });
    }

    pub fn cancelGesture(e: *Editor) !void {
        const g = e.gesture orelse return;
        e.gesture = null;
        defer gpa.free(g.before);
        try e.applyRecords(g.before);
        e.setHeader(g.header_before);
        e.dirty = e.dirty or g.saved_change;
    }

    pub fn menu(e: *Editor, screen: rl.Vector2, picked: ?u32, ground: ?V) ?Menu {
        if (picked) |id| {
            if (!e.selected(id)) e.select(id, false);
            var m = Menu{ .screen = screen, .at = null };
            if (id != start_id) {
                m.actions.appendSliceAssumeCapacity(&.{ .delete, .duplicate, .reroll });
                if (e.map.get(id)) |p| m.actions.appendSliceAssumeCapacity(extras(p.kind));
            }
            m.actions.appendAssumeCapacity(.focus);
            return m;
        }
        const at = ground orelse return null;
        var m = Menu{ .screen = screen, .at = at };
        const wet = e.groundNow().wet(at.x, at.z);
        m.actions.appendSliceAssumeCapacity(&.{ if (wet) .drain else .fill, .paint, .flatten, .start_here });
        return m;
    }

    pub fn perform(e: *Editor, action: Action, at: ?V) !void {
        switch (action) {
            .delete => try e.deleteSelection(),
            .duplicate => try e.duplicateSelection(),
            .reroll => try e.rerollSelection(),
            .new_seed, .mirror => {
                try e.beginGesture();
                for (e.selection.items) |id| if (e.map.get(id)) |p| {
                    if (std.mem.indexOfScalar(Action, extras(p.kind), action) == null) continue;
                    if (action == .new_seed) p.seed = jitter.newSeed(e.prng.random()) else p.shape.mirror = !p.shape.mirror;
                    e.touch(id, p.kind);
                };
                try e.endGesture();
            },
            .focus => e.focus(),
            .fill, .drain => if (at) |p| try e.pour(p.x, p.z, action == .drain),
            .paint, .flatten => if (at) |p| {
                try e.beginStroke();
                e.paintWith(null, p.x, p.z, action == .flatten);
                try e.endStroke();
            },
            .start_here => if (at) |p| try e.placeStart(p.x, p.z),
        }
    }

    // Steps a generator row on the lead, and gives every selected placement of the same generator the lead's new choice there.
    pub fn stepStyle(e: *Editor, row: usize, forward: bool) !void {
        const first = e.firstPlacement() orelse return;
        const model = first.kind.styled() orelse return;
        const next = gen.Style.stepped(first.style, model, row, forward);
        try e.beginGesture();
        for (e.selection.items) |id| if (e.map.get(id)) |p| {
            if (p.kind.styled() != model) continue;
            gen.Style.adopt(&p.style, next, model, row);
            e.touch(id, p.kind);
        };
        try e.endGesture();
    }

    pub fn tailoredAs(kind: world.Kind, model: wardrobe.Model) bool {
        return wardrobe.tailorable(kind) and wardrobe.Model.of(kind) == model;
    }

    fn wearsLeadModel(e: *const Editor, p: Placement) bool {
        return tailoredAs(p.kind, wardrobe.Model.of(e.leadKind() orelse return false));
    }

    // Every selected object of the lead's model takes the traits of `part` that `after` changes from `before`, inside
    // the open gesture or a new one. False, with the gesture undone, when the map would outgrow the shader's looks.
    pub fn tailor(e: *Editor, part: wardrobe.Part, before: wardrobe.Material, after: wardrobe.Material, area: *arena.Arena) !bool {
        if (e.gesture == null) try e.beginGesture();
        for (e.selection.items) |id| if (e.map.get(id)) |p| {
            if (!e.wearsLeadModel(p.*)) continue;
            p.tailoring.at(part).adopt(before, after);
            e.touch(id, p.kind);
        };
        var cuts = area.cuts().*;
        cuts.sync(e.map.placements.items) catch {
            try e.cancelGesture();
            e.say("Refused: the map holds {d} distinct object looks already", .{wardrobe.max_cuts});
            return false;
        };
        return true;
    }

    pub fn untailor(e: *Editor, part: wardrobe.Part) !void {
        try e.beginGesture();
        for (e.selection.items) |id| if (e.map.get(id)) |p| {
            if (!e.wearsLeadModel(p.*)) continue;
            p.tailoring.at(part).* = .{};
            e.touch(id, p.kind);
        };
        try e.endGesture();
    }

    pub fn placeStart(e: *Editor, x: f32, z: f32) !void {
        e.deselect();
        try e.selection.append(gpa, start_id);
        try e.beginGesture();
        e.moveStart(x, z);
        try e.endGesture();
    }

    pub fn focus(e: *Editor) void {
        var sum = v(0, 0, 0);
        var n: f32 = 0;
        for (e.selection.items) |id| {
            const at = if (id == start_id) e.startPosition() else if (e.map.get(id)) |p| e.groundPoint(p.*) else continue;
            sum = rl.math.vector3Add(sum, at);
            n += 1;
        }
        e.orbit.target = if (n > 0) rl.math.vector3Scale(sum, 1 / n) else e.startPosition();
    }

    pub fn resetGameView(e: *Editor, aspect: f32) void {
        const at = e.orbit.target;
        const ground = e.groundNow();
        var target = if (e.map.floor().contains(at.x, at.z)) v(at.x, ground.rise(at.x, at.z), at.z) else e.startPosition();
        target.y += sim.focus_y;
        e.orbit = .{ .target = target, .dist = Orbit.play_dist * sim.playViewHeight(aspect) / sim.view_height };
    }

    pub fn startPosition(e: *const Editor) V {
        return v(e.map.start.x, e.riseAt(e.map.start.x, e.map.start.z), e.map.start.z);
    }

    pub fn moveStart(e: *Editor, x: f32, z: f32) void {
        e.map.start.x = x;
        e.map.start.z = z;
        e.map.floor().clamp(&e.map.start.x, &e.map.start.z);
    }

    pub fn editSelection(e: *Editor, context: anytype, comptime edit: fn (@TypeOf(context), *Placement) void) void {
        const Whole = struct {
            fn apply(c: @TypeOf(context), p: *Placement, _: []const Field) void {
                edit(c, p);
            }
        };
        e.editFields(context, Whole.apply);
    }

    // Applies `edit` to every selected placement and to the start marker when it is selected, with the fields each may change.
    pub fn editFields(e: *Editor, context: anytype, comptime edit: fn (@TypeOf(context), *Placement, []const Field) void) void {
        for (e.selection.items) |id| {
            if (id == start_id) {
                var marker = Placement{ .kind = .pib, .x = e.map.start.x, .z = e.map.start.z, .yaw = e.map.start.yaw };
                edit(context, &marker, &start_fields);
                e.moveStart(marker.x, marker.z);
                e.map.start.yaw = @mod(marker.yaw, 360);
                continue;
            }
            const p = e.map.get(id) orelse continue;
            edit(context, p, kindFields(p.kind));
            e.map.floor().clamp(&p.x, &p.z);
            world.clampFields(p);
            e.touch(id, p.kind);
        }
    }

    pub fn rollGhost(e: *Editor, x: f32, z: f32) void {
        const kind = switch (e.armed) {
            .kind => |k| k,
            else => {
                e.ghost = null;
                return;
            },
        };
        var px = x;
        var pz = z;
        e.map.floor().clamp(&px, &pz);
        const fresh = e.ghost == null or e.ghost.?.kind != kind;
        if (fresh) e.ghost = jitter.roll(kind, e.prng.random(), px, pz);
        const g = &e.ghost.?;
        const moved = px != g.x or pz != g.z;
        g.x = px;
        g.z = pz;
        if (kind.landform()) e.orient(g);
        if (fresh or moved or e.ghost_needs_check) {
            e.ghost_state = jitter.check(&e.map, g.*, &.{});
            e.ghost_needs_check = false;
        }
    }

    fn orient(e: *Editor, g: *Placement) void {
        const ground = e.groundNow();
        const yaw = switch (g.kind) {
            .ladder => terrain.facingUp(ground, g.x, g.z),
            .ramp => terrain.rampYaw(ground, g.x, g.z, g.shape.w + terrain.cell),
            else => null,
        };
        if (yaw) |y| g.yaw = y;
    }

    pub fn placeGhost(e: *Editor) !?u32 {
        const g = e.ghost orelse return null;
        e.ghost_state = jitter.check(&e.map, g, &.{});
        if (e.ghost_state != .ok) return null;
        const id = try e.place(g);
        e.ghost = jitter.roll(g.kind, e.prng.random(), g.x, g.z);
        if (g.kind.landform()) e.orient(&e.ghost.?);
        e.ghost_state = jitter.check(&e.map, e.ghost.?, &.{});
        e.ghost_needs_check = false;
        return id;
    }

    pub fn fitsFloor(e: *const Editor, w: f32, d: f32) bool {
        const width = world.clampFloor(w);
        const depth = world.clampFloor(d);
        if (width >= e.map.floor_w and depth >= e.map.floor_d) return true;
        const floor = world.Floor.of(width, depth);
        if (!floor.contains(e.map.start.x, e.map.start.z)) return false;
        for (e.map.placements.items) |p| {
            if (!floor.contains(p.x, p.z)) return false;
        }
        return true;
    }

    pub fn setFloor(e: *Editor, w: f32, d: f32) void {
        if (!e.fitsFloor(w, d)) return e.say("Move the objects and hero start inside the smaller floor first", .{});
        e.setHeader(.{ .floor_w = world.clampFloor(w), .floor_d = world.clampFloor(d), .start = e.map.start });
    }

    pub fn reset(e: *Editor, map: World, name: []const u8) void {
        e.dropPending();
        e.map.deinit();
        e.map = map;
        e.map_serial +%= 1;
        e.ground_stale = true;
        e.setName(name);
        e.history.deinit();
        e.pending_looks = null;
        e.deselect();
        e.changes.clearRetainingCapacity();
        e.floor_changed = true;
        e.dirty = false;
        e.ghost = null;
        _ = e.groundNow();
        e.orbit.target = e.startPosition();
    }

    fn setName(e: *Editor, name: []const u8) void {
        e.name = world.boundedName(name);
    }

    pub fn rename(e: *Editor, name: []const u8) void {
        e.setName(name);
        e.map.setName(name);
        e.dirty = true;
    }

    pub fn newMap(e: *Editor, name: []const u8, w: f32, d: f32) void {
        var map = World{};
        map.setName(name);
        map.floor_w = world.clampFloor(w);
        map.floor_d = world.clampFloor(d);
        e.reset(map, name);
        e.dirty = true;
    }

    pub fn open(e: *Editor, name: []const u8, area: *arena.Arena) !void {
        var map = try e.store.load(name);
        errdefer map.deinit();
        try area.validateEditor(&map);
        e.reset(map, name);
    }

    pub fn save(e: *Editor) !void {
        if (e.name.len == 0) return error.UnnamedMap;
        try e.store.save(&e.map, e.name.constSlice());
        if (e.gesture) |*g| g.saved_change = g.differs(e);
        e.dirty = false;
    }
};

// One frame of mouse and keyboard, sampled by the caller so the editor's rules stay testable.
pub const Input = struct {
    camera: rl.Camera3D,
    ray: rl.Ray,
    mouse: rl.Vector2 = .{ .x = 0, .y = 0 },
    mouse_delta: rl.Vector2 = .{ .x = 0, .y = 0 },
    over_ui: bool = false,
    pressed: bool = false,
    down: bool = false,
    released: bool = false,
    look: bool = false,
    look_pressed: bool = false,
    look_released: bool = false,
    wheel: f32 = 0,
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    pan: rl.Vector2 = .{ .x = 0, .y = 0 },
    delete: bool = false,
    duplicate: bool = false,
    reroll: bool = false,
    undo: bool = false,
    redo: bool = false,
    save: bool = false,
    focus: bool = false,
    escape: bool = false,
    enter: bool = false,
    backspace: bool = false,
    typed: std.BoundedArray(u8, typed_capacity) = .{},
    playtest: bool = false,
    preview: bool = false,
    isolate: bool = false,
    dt: f32 = 0,

    const typed_capacity = 16;

    fn sampleTyped() std.BoundedArray(u8, typed_capacity) {
        var typed = std.BoundedArray(u8, typed_capacity){};
        var key = rl.getCharPressed();
        while (key > 0) : (key = rl.getCharPressed()) {
            if (key < 128) typed.append(@intCast(key)) catch {};
        }
        return typed;
    }

    pub fn sample(camera: rl.Camera3D, over_ui: bool, arrows_taken: bool, dt: f32) Input {
        const mouse = rl.getMousePosition();
        const ctrl = rl.isKeyDown(.left_control) or rl.isKeyDown(.right_control);
        const shift = rl.isKeyDown(.left_shift) or rl.isKeyDown(.right_shift);
        const dirs = controls.direction_keys;
        const first: usize = if (arrows_taken) 1 else 0;
        return .{
            .camera = camera,
            .ray = rl.getScreenToWorldRay(mouse, camera),
            .mouse = mouse,
            .mouse_delta = rl.getMouseDelta(),
            .over_ui = over_ui,
            .pressed = rl.isMouseButtonPressed(.left),
            .down = rl.isMouseButtonDown(.left),
            .released = rl.isMouseButtonReleased(.left),
            .look = rl.isMouseButtonDown(.right),
            .look_pressed = rl.isMouseButtonPressed(.right),
            .look_released = rl.isMouseButtonReleased(.right),
            .wheel = rl.getMouseWheelMove(),
            .shift = shift,
            .ctrl = ctrl,
            .alt = rl.isKeyDown(.left_alt) or rl.isKeyDown(.right_alt),
            .pan = if (ctrl) .{ .x = 0, .y = 0 } else .{
                .x = controls.keyAxis(dirs.right[first..], dirs.left[first..]),
                .y = controls.keyAxis(dirs.up[first..], dirs.down[first..]),
            },
            .delete = keys.delete.pressed(ctrl),
            .duplicate = keys.duplicate.pressed(ctrl),
            .reroll = keys.reroll.pressed(ctrl),
            .undo = keys.undo.pressed(ctrl) and !shift,
            .redo = keys.redo.pressed(ctrl) or (shift and keys.undo.pressed(ctrl)),
            .save = keys.save.pressed(ctrl),
            .focus = keys.focus.pressed(ctrl),
            .escape = rl.isKeyPressed(.escape),
            .enter = rl.isKeyPressed(.enter),
            .backspace = rl.isKeyPressed(.backspace),
            .typed = sampleTyped(),
            .playtest = keys.playtest.pressed(ctrl),
            .preview = keys.preview.pressed(ctrl),
            .isolate = keys.isolate.pressed(ctrl),
            .dt = dt,
        };
    }
};

pub const Chord = struct {
    key: rl.KeyboardKey,
    // Null: with or without Ctrl.
    ctrl: ?bool = false,

    fn pressed(c: Chord, ctrl: bool) bool {
        return (c.ctrl == null or c.ctrl.? == ctrl) and rl.isKeyPressed(c.key);
    }

    pub fn keyName(comptime c: Chord) [:0]const u8 {
        return comptime switch (c.key) {
            .delete => "Del",
            else => blk: {
                const tag = @tagName(c.key);
                var upper: [tag.len:0]u8 = undefined;
                for (tag, 0..) |ch, i| upper[i] = std.ascii.toUpper(ch);
                const final = upper;
                break :blk &final;
            },
        };
    }

    pub fn hint(comptime c: Chord) [:0]const u8 {
        return comptime (if (c.ctrl == true) "Ctrl+" else "") ++ c.keyName();
    }
};

pub const keys = struct {
    pub const delete = Chord{ .key = .delete, .ctrl = null };
    pub const duplicate = Chord{ .key = .d, .ctrl = true };
    pub const reroll = Chord{ .key = .r };
    pub const undo = Chord{ .key = .z, .ctrl = true };
    pub const redo = Chord{ .key = .y, .ctrl = true };
    pub const save = Chord{ .key = .s, .ctrl = true };
    pub const focus = Chord{ .key = .f };
    pub const playtest = Chord{ .key = .f5, .ctrl = null };
    pub const preview = Chord{ .key = .p };
    pub const isolate = Chord{ .key = .i };
};

pub const Request = union(enum) { none, save, leave, playtest, preview, isolate, looks: wardrobe.Looks, menu: Menu };

pub const Action = enum {
    delete,
    duplicate,
    reroll,
    new_seed,
    mirror,
    focus,
    fill,
    drain,
    paint,
    flatten,
    start_here,

    pub fn label(a: Action) [:0]const u8 {
        return switch (a) {
            .reroll => "Re-roll",
            .fill => "Fill basin",
            .drain => "Drain pond",
            .paint => "Paint ground",
            .flatten => "Flatten ground",
            .start_here => "Hero start here",
            .delete, .duplicate, .new_seed, .mirror, .focus => ui.tagTitle(a),
        };
    }

    pub fn hint(a: Action) ?[:0]const u8 {
        return switch (a) {
            .delete => keys.delete.hint(),
            .duplicate => keys.duplicate.hint(),
            .reroll => keys.reroll.hint(),
            .focus => keys.focus.hint(),
            else => null,
        };
    }
};

pub fn kindLabel(kind: Kind) [:0]const u8 {
    return if (world.sameTag(wardrobe.Model, kind)) |model| model.name() else ui.tagTitle(kind);
}

// The selection-wide edits beyond the shared ones that a kind offers.
pub fn extras(kind: Kind) []const Action {
    if (!kind.seeded()) return &.{};
    return if (kind.mirrors()) &.{ .new_seed, .mirror } else &.{.new_seed};
}

pub const Menu = struct {
    screen: rl.Vector2,
    // The ground under the click; null when the click picked an object.
    at: ?V,
    actions: std.BoundedArray(Action, std.enums.values(Action).len) = .{},
};

pub const drag_threshold: f32 = 4;

pub fn dragged(dx: f32, dy: f32) bool {
    return dx * dx + dy * dy >= drag_threshold * drag_threshold;
}
// Idle time after which a run of wheel ticks or look edits becomes one undo entry.
pub const settle_seconds: f32 = 0.4;

pub const Drag = struct {
    from: V,
    press: rl.Vector2,
    started: bool = false,
};

pub const BoxSelect = struct { from: rl.Vector2, to: rl.Vector2, add: bool };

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
            p.x = o.x + shift_x;
            p.z = o.z + shift_z;
            e.touch(o.id, p.kind);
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
        if (in.pan.x != 0 or in.pan.y != 0) e.orbit.pan(in.pan.x, in.pan.y);
        const hit = t.hitGround(in.ray, e.groundNow());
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
                if (t.wheel_mode != w.field or e.gesture == null or e.gesture_serial != t.wheel_serial) {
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
                if (hit) |h| e.paint(h.x, h.z, in.shift);
            } else try t.endPaint(e);
        } else if (t.box) |*b| {
            b.to = in.mouse;
            if (!in.down) {
                t.selectBox(e, b.*, in.camera);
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

        if (in.undo or in.redo) try t.endPaint(e);
        if (in.undo) {
            try t.endWheel(e);
            if (try e.undo()) |l| return .{ .looks = l.after };
        }
        if (in.redo) {
            try t.endWheel(e);
            if (try e.redo()) |l| return .{ .looks = l.after };
        }
        if (in.delete or in.duplicate or in.reroll) try t.endWheel(e);
        // Each is its own undo entry, so none may land inside an open drag or slider gesture.
        if (e.gesture == null) {
            if (in.delete) try e.deleteSelection();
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
                e.armed = .none;
                e.ghost = null;
            } else return .leave;
        }
        return .none;
    }

    fn selectBox(t: *Tool, e: *Editor, b: BoxSelect, camera: rl.Camera3D) void {
        _ = t;
        const x0 = @min(b.from.x, b.to.x);
        const x1 = @max(b.from.x, b.to.x);
        const y0 = @min(b.from.y, b.to.y);
        const y1 = @max(b.from.y, b.to.y);
        if (!b.add) e.deselect();
        if (!dragged(x1 - x0, 0) and !dragged(0, y1 - y0)) return;
        for (e.map.placements.items) |p| {
            const s = rl.getWorldToScreen(e.groundPoint(p), camera);
            if (s.x >= x0 and s.x <= x1 and s.y >= y0 and s.y <= y1 and !e.selected(p.id)) e.selection.append(gpa, p.id) catch {};
        }
    }

};

const testing = std.testing;

test "resizing the floor updates the ground bounds through undo and redo" {
    var e = Editor{};
    defer e.deinit();
    const old = e.groundNow().hx;
    try e.beginGesture();
    e.setFloor(16, 20);
    try e.endGesture();
    try testing.expectEqual(@as(f32, 8), e.groundNow().hx);
    _ = try e.undo();
    try testing.expectEqual(old, e.groundNow().hx);
    _ = try e.redo();
    try testing.expectEqual(@as(f32, 10), e.groundNow().hz);
}

test "focus follows a lifted placement on raised ground" {
    var e = Editor{};
    defer e.deinit();
    e.map.terrain.levels[terrain.cellAt(1.25, 2.25).?] = 1;
    const id = try e.place(.{ .kind = .tree, .x = 1.25, .z = 2.25, .lift = 0.4 });
    e.select(id, false);
    e.focus();
    try testing.expectApproxEqAbs(arena.floor_y + terrain.step + 0.4, e.orbit.target.y, 0.0001);
}

test "a smaller floor must include every placement and the hero start" {
    var e = Editor{};
    defer e.deinit();
    const before = e.header();
    const id = try e.place(.{ .kind = .tree, .x = -10, .z = 0 });
    const entries = e.history.entries.items.len;
    try e.beginGesture();
    e.setFloor(18, 18);
    try e.endGesture();
    try testing.expectEqual(entries, e.history.entries.items.len);
    try testing.expectEqual(before, e.header());
    e.map.get(id).?.x = -9;
    e.map.start.z = 10;
    e.setFloor(18, 18);
    try testing.expectEqual(before.floor_d, e.map.floor_d);
    e.setFloor(18, 20);
    try testing.expectEqual(@as(f32, 18), e.map.floor_w);
    try testing.expectEqual(@as(f32, 20), e.map.floor_d);
}

test "placing in a test map writes, reloads and round-trips every field" {
    const area = try arena.testArena();
    defer area.destroy();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var e = Editor.init(tmp.dir);
    defer e.deinit();
    e.newMap("test_place", 30, 24);
    e.armed = .{ .kind = .tree };
    e.rollGhost(3, 4);
    const tree = (try e.placeGhost()).?;
    e.armed = .{ .kind = .arch };
    e.rollGhost(-5, 2);
    _ = (try e.placeGhost()).?;
    e.armed = .{ .kind = .slime };
    e.rollGhost(8, -6);
    _ = (try e.placeGhost()).?;
    e.map.get(tree).?.lift = -0.05;
    e.map.start = .{ .x = 1, .z = 2, .yaw = 45 };
    try e.save();
    try testing.expect(!e.dirty);
    var back = try world.readFile(tmp.dir, "worlds/test_place.world");
    defer back.deinit();
    try testing.expectEqual(e.map.floor_w, back.floor_w);
    try testing.expectEqual(e.map.floor_d, back.floor_d);
    try testing.expectEqual(e.map.start, back.start);
    try testing.expectEqualStrings("test_place", back.name.constSlice());
    try testing.expectEqual(e.map.placements.items.len, back.placements.items.len);
    for (e.map.placements.items, back.placements.items) |a, b| try testing.expect(a.same(b));
    try e.open("test_place", area);
    try testing.expectEqual(@as(usize, 3), e.map.placements.items.len);
}

test "each gesture is one undo entry and undo restores deletes at their index" {
    var e = Editor{};
    defer e.deinit();
    const a = try e.place(.{ .kind = .tree, .x = 0, .z = 0 });
    const b = try e.place(.{ .kind = .tree, .x = 5, .z = 0 });
    const c = try e.place(.{ .kind = .tree, .x = 10, .z = 0 });
    e.select(b, false);
    try e.beginGesture();
    const Shift = struct {
        fn by(dx: f32, p: *Placement) void {
            p.x += dx;
        }
    };
    for (0..30) |_| e.editSelection(@as(f32, 0.1), Shift.by);
    try e.endGesture();
    try testing.expectEqual(@as(usize, 4), e.history.entries.items.len);
    try testing.expectApproxEqAbs(@as(f32, 8), e.map.get(b).?.x, 0.001);
    _ = try e.undo();
    try testing.expectEqual(@as(f32, 5), e.map.get(b).?.x);
    e.select(b, false);
    try e.deleteSelection();
    try testing.expect(e.map.get(b) == null);
    _ = try e.undo();
    try testing.expectEqual(b, e.map.placements.items[1].id);
    _ = try e.redo();
    try testing.expectEqual(@as(usize, 2), e.map.placements.items.len);
    _ = try e.undo();
    _ = try e.undo();
    try testing.expectEqual(@as(usize, 2), e.map.placements.items.len);
    try testing.expectEqual(a, e.map.placements.items[0].id);
    try testing.expectEqual(b, e.map.placements.items[1].id);
    try testing.expect(e.map.get(c) == null);
}

test "the right-click menu offers what lies under the cursor and each pick is one undo entry" {
    var e = Editor{};
    defer e.deinit();
    const arch = try e.place(.{ .kind = .arch, .x = 8, .z = 8, .shape = jitter.defaultShape(.arch) });
    const tree = try e.place(.{ .kind = .tree, .x = -8, .z = 8 });
    e.select(tree, false);
    const on_arch = e.menu(.{ .x = 0, .y = 0 }, arch, null).?;
    try testing.expectEqualSlices(Action, &.{ .delete, .duplicate, .reroll, .new_seed, .mirror, .focus }, on_arch.actions.constSlice());
    try testing.expect(e.selected(arch) and !e.selected(tree));
    try testing.expectEqualSlices(Action, &.{.focus}, e.menu(.{ .x = 0, .y = 0 }, start_id, null).?.actions.constSlice());
    for (0..terrain.side) |j| for (0..terrain.side) |i| {
        const m = terrain.center(terrain.index(i, j));
        if (@abs(m[0]) < 2 and @abs(m[1]) < 2) e.map.terrain.levels[terrain.index(i, j)] = -1;
    };
    _ = try e.map.add(.{ .kind = .ramp, .x = 2, .z = 0, .shape = .{ .w = 1.5, .d = 1 } });
    e.ground_stale = true;
    const dry_pit = e.menu(.{ .x = 0, .y = 0 }, null, v(0, 0, 0)).?;
    try testing.expectEqualSlices(Action, &.{ .fill, .paint, .flatten, .start_here }, dry_pit.actions.constSlice());
    const entries = e.history.entries.items.len;
    try e.pour(3.35, 0.25, false);
    try testing.expect(!e.groundNow().wet(0, 0));
    try e.perform(.fill, dry_pit.at);
    try testing.expect(e.groundNow().wet(0, 0));
    try testing.expect(e.groundNow().wet(3.1, 0.25) and !e.groundNow().wet(3.35, 0.25));
    try e.pour(3.35, 0.25, true);
    try testing.expect(e.groundNow().wet(0, 0));
    try testing.expectEqual(Action.drain, e.menu(.{ .x = 0, .y = 0 }, null, v(0, 0, 0)).?.actions.get(0));
    try e.perform(.drain, v(0, 0, 0));
    try testing.expect(!e.groundNow().wet(0, 0));
    try e.perform(.start_here, v(5, 0, -5));
    try testing.expectEqual(world.Start{ .x = 5, .z = -5 }, e.map.start);
    try testing.expectEqual(entries + 3, e.history.entries.items.len);
    try testing.expect(e.menu(.{ .x = 0, .y = 0 }, null, null) == null);
}

test "a refused ghost does not place and a cancelled drag leaves no entry" {
    var e = Editor{};
    defer e.deinit();
    e.armed = .{ .kind = .tree };
    e.rollGhost(0, 0);
    _ = (try e.placeGhost()).?;
    e.ghost.?.x = 0;
    e.ghost.?.z = 0;
    try testing.expect(try e.placeGhost() == null);
    try testing.expectEqual(jitter.Refusal.overlap, e.ghost_state);
    const id = e.map.placements.items[0].id;
    e.select(id, false);
    e.dirty = false;
    const entries = e.history.entries.items.len;
    try e.beginGesture();
    e.map.get(id).?.x = 4;
    try e.cancelGesture();
    try testing.expectEqual(@as(f32, 0), e.map.get(id).?.x);
    try testing.expectEqual(entries, e.history.entries.items.len);
    try testing.expect(!e.dirty);
}

test "cancelling restores a change written by a mid-gesture save" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var e = Editor.init(tmp.dir);
    defer e.deinit();
    e.newMap("test_saved_gesture", 30, 30);
    try e.beginGesture();
    e.setFloor(40, 30);
    try e.save();
    try e.cancelGesture();
    try testing.expect(e.dirty);
    try testing.expectEqual(@as(f32, 30), e.map.floor_w);
}

test "open centres the orbit at the hero's ground height" {
    var e = Editor{};
    defer e.deinit();
    var map = World{};
    map.terrain.levels[terrain.cellAt(0.25, 0.25).?] = 2;
    map.start.x = 0.25;
    map.start.z = 0.25;
    e.reset(map, "test_raised_start");
    try testing.expectEqual(terrain.levelRise(2), e.orbit.target.y);
}

test "an unsettled look edit precedes the next map action in history" {
    var e = Editor{};
    defer e.deinit();
    const id = try e.place(.{ .kind = .tree, .x = 0, .z = 0 });
    e.select(id, false);
    const before = wardrobe.Looks{};
    var after = before;
    after.coat.green ^= 1;
    e.changeLooks(before, after);
    try e.deleteSelection();
    try testing.expect((try e.undo()) == null);
    try testing.expect(e.map.at(id) != null);
    try testing.expectEqual(before, (try e.undo()).?.after);
}

test "undo updates a stationary ghost and rebuilds the ground only for landforms" {
    var e = Editor{};
    defer e.deinit();
    e.armed = .{ .kind = .tree };
    _ = e.groundNow();
    e.rollGhost(0, 0);
    const serial = e.ground_serial;
    _ = (try e.placeGhost()).?;
    try testing.expectEqual(jitter.Refusal.overlap, e.ghost_state);
    _ = try e.undo();
    e.rollGhost(0, 0);
    try testing.expectEqual(jitter.Refusal.ok, e.ghost_state);
    _ = try e.redo();
    e.rollGhost(0, 0);
    try testing.expectEqual(jitter.Refusal.overlap, e.ghost_state);
    _ = e.groundNow();
    try testing.expectEqual(serial, e.ground_serial);
    _ = try e.place(.{ .kind = .ladder, .x = 2, .z = 0 });
    _ = e.groundNow();
    _ = try e.undo();
    try testing.expect(e.ground_stale);
    _ = e.groundNow();
    _ = try e.redo();
    try testing.expect(e.ground_stale);
}

test "re-roll changes jitter as one entry and duplicates land in place with fresh seeds" {
    var e = Editor{};
    defer e.deinit();
    var tree = jitter.roll(.tree, e.prng.random(), 2, 2);
    tree.tailoring.at(.leaves).set.insert(.red);
    const id = try e.place(tree);
    e.select(id, false);
    const before = e.map.get(id).?.*;
    try e.rerollSelection();
    const after = e.map.get(id).?.*;
    try testing.expect(after.seed != before.seed and after.x == before.x and after.z == before.z);
    try testing.expectEqual(before.tailoring, after.tailoring);
    try testing.expectEqual(@as(usize, 2), e.history.entries.items.len);
    try e.duplicateSelection();
    try testing.expectEqual(@as(usize, 2), e.map.placements.items.len);
    const copy = e.map.get(e.selection.items[0]).?.*;
    try testing.expect(copy.id != id and copy.x == after.x and copy.seed != after.seed);
    try testing.expectEqual(after.tailoring, copy.tailoring);
}

test "a generator row step sets the lead's choice on each selected tree as one entry, keeps their other rows and survives a re-roll" {
    var e = Editor{};
    defer e.deinit();
    const crown = std.meta.fieldIndex(gen.Override(gen.Tree), "crown").?;
    const lead = try e.place(.{ .kind = .tree, .x = 0, .z = 0, .seed = 1 });
    const other = try e.place(.{ .kind = .tree, .x = 5, .z = 0, .seed = 2, .style = .{ .tree = .{ .fullness = .dense } } });
    const snag = try e.place(.{ .kind = .snag, .x = -5, .z = 0, .seed = 3 });
    for ([_]u32{ lead, other, snag }) |id| e.select(id, true);
    const entries = e.history.entries.items.len;
    try e.stepStyle(crown, true);
    try testing.expectEqual(entries + 1, e.history.entries.items.len);
    try testing.expectEqual(@as(?gen.Style, .{ .tree = .{ .crown = .natural } }), e.map.at(lead).?.style);
    try testing.expectEqual(@as(?gen.Style, .{ .tree = .{ .crown = .natural, .fullness = .dense } }), e.map.at(other).?.style);
    try testing.expectEqual(@as(?gen.Style, null), e.map.at(snag).?.style);
    try testing.expect(e.changes.contains(lead) and e.changes.contains(other));
    try e.rerollSelection();
    try testing.expectEqual(@as(?gen.Style, .{ .tree = .{ .crown = .natural } }), e.map.at(lead).?.style);
    _ = try e.undo();
    _ = try e.undo();
    try testing.expectEqual(@as(?gen.Style, null), e.map.at(lead).?.style);
    try testing.expectEqual(@as(?gen.Style, .{ .tree = .{ .fullness = .dense } }), e.map.at(other).?.style);
}

test "naming an unsaved map keeps its placements and a look-only edit leaves the map clean" {
    var e = Editor{};
    defer e.deinit();
    _ = try e.place(jitter.roll(.tree, e.prng.random(), 2, 2));
    e.rename("meadow");
    try testing.expectEqual(@as(usize, 1), e.map.placements.items.len);
    try testing.expectEqualStrings("meadow", e.map.name.constSlice());
    try testing.expectEqualStrings("meadow", e.name.constSlice());
    e.dirty = false;
    var after = wardrobe.Looks{};
    after.leaves.red = 17;
    e.changeLooks(.{}, after);
    try e.bankLooks();
    _ = try e.undo();
    _ = try e.redo();
    try testing.expect(!e.dirty);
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

test "an edit pulls every bounded field back to its load limits" {
    var e = Editor{};
    defer e.deinit();
    const ramp = try e.place(.{ .kind = .ramp, .x = 0, .z = 0, .shape = jitter.defaultShape(.ramp) });
    const tree = try e.place(.{ .kind = .tree, .x = 6, .z = 0 });
    for ([_]u32{ ramp, tree }) |id| e.select(id, true);
    const Push = struct {
        fn far(_: void, p: *Placement) void {
            p.lean += 1000;
            p.lift += 1000;
            p.shape.w += 1000;
        }
    };
    e.editSelection({}, Push.far);
    try testing.expectEqual(world.limits(.tree, .lean).?[1], e.map.get(tree).?.lean);
    try testing.expectEqual(world.limits(.tree, .lift).?[1], e.map.get(tree).?.lift);
    try testing.expectEqual(world.limits(.ramp, .w).?[1], e.map.get(ramp).?.shape.w);
}

test "duplicating at a cap is refused" {
    var e = Editor{};
    defer e.deinit();
    for (0..arena.max_braziers) |i| _ = try e.place(.{ .kind = .brazier, .x = @as(f32, @floatFromInt(i)) * 2, .z = 0 });
    e.select(e.map.placements.items[0].id, false);
    try e.duplicateSelection();
    try testing.expectEqual(@as(usize, arena.max_braziers), e.map.count(.brazier));
}

fn downAt(x: f32, z: f32) rl.Ray {
    return .{ .position = v(x, 10, z), .direction = v(0, -1, 0) };
}

fn frameAt(x: f32, z: f32, mouse: rl.Vector2) Input {
    return .{ .camera = (Orbit{}).camera(), .ray = downAt(x, z), .mouse = mouse, .dt = 1.0 / 60.0 };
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

test "undoing a Color slider gesture restores the looks exactly, on the same stack as map edits" {
    var e = Editor{};
    defer e.deinit();
    const before = wardrobe.Looks{};
    var after = before;
    after.leaves.red = 17;
    after.leaves.hue = 201;
    _ = try e.place(.{ .kind = .tree, .x = 1, .z = 1 });
    e.changeLooks(before, after);
    try e.bankLooks();
    e.changeLooks(after, after);
    try e.bankLooks();
    try testing.expectEqual(@as(usize, 2), e.history.entries.items.len);
    const undone = (try e.undo()).?;
    try testing.expectEqual(before, undone.after);
    try testing.expectEqual(@as(usize, 1), e.map.placements.items.len);
    const redone = (try e.redo()).?;
    try testing.expectEqual(after, redone.after);
    _ = try e.undo();
    try testing.expect(try e.undo() == null);
    try testing.expectEqual(@as(usize, 0), e.map.placements.items.len);
}

test "the orbit camera keeps its pitch inside the clamp and zooms by twelve percent a notch" {
    var o = Orbit{};
    o.look(0, -10000);
    try testing.expectEqual(Orbit.max_pitch, o.pitch);
    o.look(0, 10000);
    try testing.expectEqual(Orbit.min_pitch, o.pitch);
    const d = o.dist;
    o.zoom(1);
    try testing.expectApproxEqAbs(d * 0.88, o.dist, 0.0001);
    try testing.expect(o.eye().y > o.target.y);
    o.look(0, -10000);
    const c = o.camera();
    try testing.expect(o.dist * @sin(-o.pitch) > @cos(o.pitch) * c.fovy / 2);
}

test "a ground brush paints the visible part of an edge cell and skips cells beyond the floor" {
    var e = Editor{};
    defer e.deinit();
    e.setFloor(8.25, 8);
    try e.beginStroke();
    e.paint(4.2, 0, false);
    try e.endStroke();
    try testing.expect(!e.dirty);
    try e.beginStroke();
    e.paint(4.1, 3.9, false);
    try e.endStroke();
    try testing.expectEqual(e.brush.level, e.map.terrain.levels[terrain.cellAt(4.1, 3.9).?]);
    try testing.expectEqual(@as(i8, 0), e.map.terrain.levels[terrain.cellAt(4.6, 3.9).?]);
    try testing.expectEqual(@as(i8, 0), e.map.terrain.levels[terrain.cellAt(4.1, 4.1).?]);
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

test "the ground menu's Paint ground changes levels while a cover is armed" {
    var e = Editor{};
    defer e.deinit();
    e.armed = .{ .cover = .dirt };
    e.brush = .{ .level = 2, .radius = 0.25 };
    try e.perform(.paint, v(1.25, 0, 2.25));
    const c = terrain.cellAt(1.25, 2.25).?;
    try testing.expectEqual(@as(i8, 2), e.map.terrain.levels[c]);
    try testing.expectEqual(terrain.Cover.base, e.map.terrain.cover[c]);
}

test "a cover stroke paints only the cover layer as one undo entry and Shift paints the base cover back" {
    var e = Editor{};
    defer e.deinit();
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
}

test "an own look reaches the selected objects of the lead's model as one undo step" {
    const area = try arena.testArena();
    defer area.destroy();
    var e = Editor{};
    defer e.deinit();
    const a = try e.place(.{ .kind = .tree, .x = 0, .z = 0 });
    const b = try e.place(.{ .kind = .tree, .x = 6, .z = 0 });
    const snag = try e.place(.{ .kind = .snag, .x = -6, .z = 0 });
    e.select(a, false);
    e.select(b, true);
    e.select(snag, true);
    const before = (wardrobe.Looks{}).leaves;
    var after = before;
    for ([_]u8{ 9, 11 }) |red| {
        after.red = red;
        try std.testing.expect(try e.tailor(.leaves, before, after, area));
    }
    try e.endGesture();
    for ([_]u32{ a, b }) |id| {
        const own = e.map.at(id).?.tailoring.of(.leaves);
        try std.testing.expectEqual(@as(usize, 1), own.set.count());
        try std.testing.expectEqual(@as(u8, 11), own.over(before).red);
    }
    try std.testing.expect(e.map.at(snag).?.tailoring.empty());
    _ = try e.undo();
    for ([_]u32{ a, b }) |id| try std.testing.expect(e.map.at(id).?.tailoring.empty());
    _ = try e.redo();
    try std.testing.expect(!e.map.at(b).?.tailoring.empty());
    try e.untailor(.leaves);
    for ([_]u32{ a, b }) |id| try std.testing.expect(e.map.at(id).?.tailoring.empty());
}

test "an own look the shader has no room for is refused and leaves the map as it was" {
    const area = try arena.testArena();
    defer area.destroy();
    var e = Editor{};
    defer e.deinit();
    for (0..wardrobe.max_cuts) |i| {
        var p = Placement{ .kind = .grass, .x = 0, .z = 0 };
        const own = p.tailoring.at(.blades);
        own.set = .initMany(&.{ .red, .green });
        own.values.red = @intCast(i % 256);
        own.values.green = @intCast(i / 256);
        _ = try e.map.add(p);
    }
    const plain = try e.map.add(.{ .kind = .grass, .x = 1, .z = 0 });
    e.select(plain, false);
    const before = (wardrobe.Looks{}).blades;
    var after = before;
    after.blue +%= 1;
    try std.testing.expect(!try e.tailor(.blades, before, after, area));
    try std.testing.expect(e.map.at(plain).?.tailoring.empty() and e.gesture == null);
    try std.testing.expect(std.mem.startsWith(u8, e.message.constSlice(), "Refused"));
}