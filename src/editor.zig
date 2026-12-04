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
const chest_model = @import("chest.zig");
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
pub const CellEdit = struct { index: terrain.CellId, layer: terrain.Grid.Layer, before: i8, after: i8 };

const Stroke = struct {
    before: *terrain.Grid,
    rows: std.EnumArray(terrain.Grid.Layer, std.StaticBitSet(terrain.side)) = .initFill(.initEmpty()),

    fn remember(s: *Stroke, grid: *const terrain.Grid, layer: terrain.Grid.Layer, j: usize) void {
        const rows = s.rows.getPtr(layer);
        if (rows.isSet(j)) return;
        switch (layer) {
            inline else => |l| @memcpy(terrain.row(&@field(s.before, @tagName(l)), j), terrain.row(&@field(grid, @tagName(l)), j)),
        }
        rows.set(j);
    }
};

pub const Entry = struct {
    before: []Record = &.{},
    after: []Record = &.{},
    header_before: ?Header = null,
    header_after: ?Header = null,
    looks: ?LookChange = null,
    terrain: ?[]CellEdit = null,
    before_revision: u64 = 0,
    after_revision: u64 = 0,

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
    map_revision: u64 = 0,
    latest_revision: u64 = 0,
    saved_revision: ?u64 = 0,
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
        var entry = e;
        if (e.touchesMap()) {
            entry.before_revision = h.map_revision;
            entry.after_revision = h.latest_revision + 1;
        }
        try h.entries.append(gpa, entry);
        if (e.touchesMap()) {
            h.latest_revision = entry.after_revision;
            h.map_revision = entry.after_revision;
        }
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

    pub fn drivesPanel(a: Armed) bool {
        return a == .floor or a.paints();
    }
};

pub const Brush = struct {
    pub const Shape = enum {
        round, square, diamond,

        pub fn polygonDistance(shape: Shape, dx: f32, dz: f32) ?f32 {
            return switch (shape) {
                .round => null,
                .square => @max(@abs(dx), @abs(dz)),
                .diamond => @abs(dx) + @abs(dz),
            };
        }

        pub fn contains(shape: Shape, dx: f32, dz: f32, radius: f32) bool {
            if (shape.polygonDistance(dx, dz)) |distance| return distance <= radius;
            return dx * dx + dz * dz <= radius * radius;
        }
    };

    shape: Shape = .round,
    border: terrain.Border = .natural,
    level: i8 = 1,
    radius: f32 = 0.75,
};

pub const Orbit = struct {
    target: V = v(0, 0, 0),
    yaw: f32 = std.math.atan2(-sim.view_offset.x, -sim.view_offset.z),
    pitch: f32 = -std.math.atan2(sim.view_offset.y, arena.lengthXZ(sim.view_offset)),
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

    pub fn pan(o: *Orbit, right: f32, forward: f32, dt: f32) void {
        const step = o.dist * 1.2 * dt;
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
    saved: ?struct { records: []Record, header: Header } = null,

    fn headerMoved(g: Gesture, e: *const Editor) bool {
        return !std.meta.eql(g.header_before, e.header());
    }

    fn differs(g: Gesture, e: *const Editor) bool {
        return g.headerMoved(e) or !recordsMatch(g.before, e);
    }

    fn recordsMatch(records: []const Record, e: *const Editor) bool {
        for (records) |r| if (!std.meta.eql(r.placement, e.map.at(r.id))) return false;
        return true;
    }

    fn freeSaved(g: Gesture) void {
        if (g.saved) |s| gpa.free(s.records);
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
        };
    }

    fn bounded(kind: ?Kind, field: world.Field, step: f32) [3]f32 {
        const r = world.limits(kind.?, field).?;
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
        return switch (f) {
            .yaw => p.yaw,
            .scale => p.scale,
            .seed => @floatFromInt(p.seed % seed_span),
            else => world.numberOf(p, f.saved().?),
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
            if (f == .mirror or f == .item) continue;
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
    clipboard: std.ArrayListUnmanaged(Placement) = .{},
    armed: Armed = .none,
    ghost: ?Placement = null,
    ghost_rolled_yaw: f32 = 0,
    ghost_cursor: [2]f32 = .{ 0, 0 },
    ghost_ground_serial: u64 = 0,
    ghost_state: jitter.Refusal = .ok,
    ghost_needs_check: bool = true,
    prng: std.Random.DefaultPrng = std.Random.DefaultPrng.init(0x5eed),
    orbit: Orbit = .{},
    gesture: ?Gesture = null,
    gesture_serial: u32 = 0,
    // Ids whose geometry or transform changed since the view last looked; the view keeps them live until its next bake.
    changes: std.AutoArrayHashMapUnmanaged(u32, world.Kind) = .{},
    placement_serial: u64 = 0,
    cuts_serial: u64 = 0,
    floor_changed: bool = false,
    message: std.BoundedArray(u8, message_capacity) = .{},
    message_time: f32 = 0,
    brush: Brush = .{},
    ground: terrain.Ground = undefined,
    ground_stale: bool = true,
    stroke: ?Stroke = null,
    stroke_buffer: ?*terrain.Grid = null,
    // Bumped whenever `reset` swaps in another map, so the view drops everything it built from the last one.
    map_serial: u32 = 0,

    pub fn init(store_root: ?std.fs.Dir) Editor {
        return .{ .store = .{ .root = store_root } };
    }

    pub fn deinit(e: *Editor) void {
        e.map.deinit();
        e.history.deinit();
        e.selection.deinit(gpa);
        e.clipboard.deinit(gpa);
        e.changes.deinit(gpa);
        e.dropPending();
    }

    fn dropPending(e: *Editor) void {
        if (e.gesture) |g| {
            gpa.free(g.before);
            g.freeSaved();
        }
        e.gesture = null;
        e.stroke = null;
        if (e.stroke_buffer) |buffer| gpa.destroy(buffer);
        e.stroke_buffer = null;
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
        if (p.kind == .wall_torch) {
            const torch = arena.brazierOf(e.seated(p));
            return .{ .center = torch.world(v(0, 1.06, 0.18)), .radius = 0.36 * s };
        }
        const size: [2]f32 = switch (p.kind) {
            .bush => .{ 1.25 * s, 0.8 * s },
            .tree => .{ 4.6 * s, 1.9 * s },
            .snag => .{ 4.0 * s, 1.4 * s },
            .grass => .{ 0.5 * s, 0.35 * s },
            .cracked_soul => .{ 1.1, 0.36 },
            .chest => .{ chest_model.height, chest_model.half_width },
            .bird => .{ 0.64 * s, 0.54 * s },
            .arch, .pier, .wall => .{ p.shape.top, @max(p.shape.w, p.shape.top / 2) },
            .standing_torch => .{ 1.25 * s, 0.16 * s },
            .wall_torch => unreachable,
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
            e.ground.buildSurface(&e.map);
            e.ground_stale = false;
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
        e.cuts_serial +%= 1;
        e.touchGeometry(id, kind);
    }

    fn touchGeometry(e: *Editor, id: u32, kind: world.Kind) void {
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

    pub fn arm(e: *Editor, armed: Armed) void {
        e.armed = armed;
        e.ghost = null;
        if (armed.drivesPanel()) e.deselect();
    }

    fn snapshot(e: *Editor, ids: []const u32) ![]Record {
        const records = try gpa.alloc(Record, ids.len);
        for (ids, records) |id, *r| r.* = e.record(id);
        return records;
    }

    fn record(e: *const Editor, id: u32) Record {
        const index = e.map.indexOf(id);
        return .{ .id = id, .index = @intCast(index orelse 0), .placement = if (index) |i| e.map.placements.items[i] else null };
    }

    fn resnapshot(e: *const Editor, original: []const Record) ![]Record {
        const records = try gpa.alloc(Record, original.len);
        for (original, records) |old, *r| r.* = e.record(old.id);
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
        if (!g.stranded_water) return edits;
        var list = std.ArrayListUnmanaged(CellEdit){};
        defer list.deinit(gpa);
        if (edits) |t| try list.appendSlice(gpa, t);
        const kept = list.items.len;
        for (&e.map.terrain.water, g.cells, 0..) |*w, k, c| {
            if (w.* == terrain.dry or k.wet) continue;
            try list.append(gpa, .{ .index = @intCast(c), .layer = .water, .before = w.*, .after = terrain.dry });
        }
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
        if (entry.touchesMap()) {
            e.history.map_revision = if (forward) entry.after_revision else entry.before_revision;
            e.dirty = e.history.saved_revision != e.history.map_revision;
        }
        const looks = entry.looks orelse return null;
        return if (forward) looks else .{ .before = looks.after, .after = looks.before };
    }

    // Undo walks the edits backwards, so a cell edited twice in one step ends where it began.
    fn setTerrain(e: *Editor, edits: []const CellEdit, after: bool) void {
        for (0..edits.len) |n| {
            const edit = edits[if (after) n else edits.len - 1 - n];
            e.setCell(edit.layer, edit.index, if (after) edit.after else edit.before);
        }
    }

    fn setCell(e: *Editor, layer: terrain.Grid.Layer, c: usize, value: i8) void {
        if (e.stroke) |*s| s.remember(&e.map.terrain, layer, c / terrain.side);
        e.map.terrain.set(layer, c, value);
        if (layer != .cover and layer != .border) {
            e.ground_stale = true;
        } else if (!e.ground_stale) e.ground.setCover(c, e.map.terrain.cover[c], e.map.terrain.border[c]);
    }

    pub fn beginStroke(e: *Editor) !void {
        try e.endStroke();
        if (e.stroke_buffer == null) e.stroke_buffer = try gpa.create(terrain.Grid);
        e.stroke = .{ .before = e.stroke_buffer.? };
    }

    pub fn pour(e: *Editor, x: f32, z: f32, drain: bool) !void {
        if (!e.map.floor().contains(x, z)) return;
        if (drain and !e.groundNow().wet(x, z)) return;
        try e.beginStroke();
        e.stroke.?.before.water = e.map.terrain.water;
        e.stroke.?.rows.set(.water, .initFull());
        const g = e.groundNow();
        if (if (drain) g.drain(&e.map.terrain, g.surfaceCell(x, z).?) else g.fillAt(&e.map.terrain, x, z)) {
            e.ground_stale = true;
        } else if (!drain) e.say("Refused: no basin here holds water", .{});
        try e.endStroke();
    }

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
        var cells = win.cells();
        while (cells.next()) |c| {
            const m = terrain.center(c);
            if (!terrain.onFloor(c, e.map.halfX() + terrain.cell / 2, e.map.halfZ() + terrain.cell / 2)) continue;
            const dx = m[0] - x;
            const dz = m[1] - z;
            if (c != under and !e.brush.shape.contains(dx, dz, e.brush.radius)) continue;
            if (grid.get(layer, c) != value) e.setCell(layer, c, value);
            if (cover != null) {
                const border: terrain.Border = if (erase) .inherit else e.brush.border;
                if (grid.border[c] != border) e.setCell(.border, c, @intFromEnum(border));
            }
        }
    }

    pub fn endStroke(e: *Editor) !void {
        const stroke = e.stroke orelse return;
        var edits = std.ArrayListUnmanaged(CellEdit){};
        defer edits.deinit(gpa);
        inline for (comptime std.enums.values(terrain.Grid.Layer)) |layer| {
            var rows = stroke.rows.getPtrConst(layer).iterator(.{});
            while (rows.next()) |j| {
                const old = terrain.row(&@field(stroke.before, @tagName(layer)), j);
                const new = terrain.row(&@field(e.map.terrain, @tagName(layer)), j);
                if (std.mem.eql(@TypeOf(old[0]), old, new)) continue;
                for (old, new, 0..) |b, a, i| {
                    if (b == a) continue;
                    const c = terrain.index(i, j);
                    try edits.append(gpa, .{ .index = @intCast(c), .layer = layer, .before = stroke.before.get(layer, c), .after = e.map.terrain.get(layer, c) });
                }
            }
        }
        const changes = try edits.toOwnedSlice(gpa);
        e.stroke = null;
        if (changes.len == 0) return;
        try e.commit(.{ .terrain = changes });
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

    pub fn copySelection(e: *Editor) !void {
        try e.clipboard.ensureTotalCapacity(gpa, e.selection.items.len);
        e.clipboard.clearRetainingCapacity();
        var center = v(0, 0, 0);
        for (e.selection.items) |id| {
            const p = e.map.at(id) orelse continue;
            e.clipboard.appendAssumeCapacity(p);
            center.x += p.x;
            center.z += p.z;
        }
        if (e.clipboard.items.len == 0) return;
        const count: f32 = @floatFromInt(e.clipboard.items.len);
        for (e.clipboard.items) |*p| {
            p.id = world.unplaced_id;
            p.x -= center.x / count;
            p.z -= center.z / count;
        }
        e.say("Copied {d}", .{e.clipboard.items.len});
    }

    pub fn pasteAt(e: *Editor, at: V) !void {
        if (e.clipboard.items.len == 0) return;
        const ids = try gpa.alloc(u32, e.clipboard.items.len);
        defer gpa.free(ids);
        try e.selection.ensureTotalCapacity(gpa, ids.len);
        const first = e.map.placements.items.len;
        const next_id = e.map.next_id;
        var committed = false;
        defer if (!committed) {
            e.map.placements.shrinkRetainingCapacity(first);
            e.map.next_id = next_id;
        };
        for (e.clipboard.items, 0..) |source, i| {
            var p = source;
            p.x += at.x;
            p.z += at.z;
            if (!e.map.floor().contains(p.x, p.z)) return e.say("Paste would cross the map edge", .{});
            const refusal = jitter.check(&e.map, p, ids[0..i]);
            if (refusal != .ok) return e.refuse(refusal, p.kind);
            ids[i] = try e.map.add(p);
        }
        var cuts = wardrobe.Cuts{};
        cuts.sync(e.map.placements.items) catch return e.say("Too many distinct object looks", .{});
        for (e.map.placements.items[first..]) |p| e.touch(p.id, p.kind);
        try e.commit(try appearing(try e.snapshot(ids)));
        committed = true;
        e.deselect();
        e.selection.appendSliceAssumeCapacity(ids);
        e.arm(.none);
    }

    pub const GroupEdit = enum { move_x, move_z, rotate, scale };

    pub fn transformGroup(e: *Editor, action: GroupEdit, positive: bool) !void {
        if (e.selection.items.len < 2) return;
        const center = e.selectionCenter() orelse return;
        const sign: f32 = if (positive) 1 else -1;
        const angle = if (action == .rotate) sign * 15 else 0;
        const turn = arena.masonry.Turn.of(angle);
        const scale: f32 = if (action != .scale) 1 else if (positive) 1.1 else 1.0 / 1.1;
        try e.beginGesture();
        for (e.selection.items) |id| {
            const old = if (id == start_id) e.startStandIn() else e.map.at(id).?;
            const offset = turn.apply(old.x - center.x, old.z - center.z);
            const x = center.x + offset.x * scale + (if (action == .move_x) sign * 0.5 else 0);
            const z = center.z + offset.y * scale + (if (action == .move_z) sign * 0.5 else 0);
            if (!e.map.floor().contains(x, z)) {
                try e.cancelGesture();
                return e.say("Group would cross the map edge", .{});
            }
            if (id == start_id) {
                e.moveStart(x, z);
                e.map.start.yaw = @mod(e.map.start.yaw + angle, 360);
                continue;
            }
            const p = e.map.get(id).?;
            p.x = x;
            p.z = z;
            if (p.kind.turns()) p.yaw += angle;
            if (listed(kindFields(p.kind), .lean_dir)) p.lean_dir += angle;
            if (p.kind.resizable()) p.scale *= scale;
            if (p.kind.ruin() or p.kind == .ramp) {
                p.shape.w *= scale;
                p.shape.d *= scale;
                if (p.kind.ruin()) p.shape.top *= scale;
            }
            if (!world.accepted(p.*)) {
                try e.cancelGesture();
                return e.say("Group scale exceeds an object's size limits", .{});
            }
            world.clampFields(p);
            e.touchGeometry(id, p.kind);
            const refusal = jitter.check(&e.map, p.*, e.selection.items);
            if (refusal != .ok) {
                const kind = p.kind;
                try e.cancelGesture();
                return e.refuse(refusal, kind);
            }
        }
        try e.endGesture();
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

    // A gesture banks the selection it began with, so an edit to any other selection needs a gesture of its own.
    pub fn continuesGesture(e: *const Editor, serial: u32) bool {
        const g = e.gesture orelse return false;
        if (e.gesture_serial != serial or g.before.len != e.selection.items.len) return false;
        for (g.before, e.selection.items) |r, id| if (r.id != id) return false;
        return true;
    }

    pub fn endGesture(e: *Editor) !void {
        const g = e.gesture orelse return;
        if (!g.differs(e)) {
            e.gesture = null;
            gpa.free(g.before);
            e.dirty = e.dirty or g.saved != null;
            g.freeSaved();
            return;
        }
        const after = try e.resnapshot(g.before);
        e.gesture = null;
        defer g.freeSaved();
        const header_moved = g.headerMoved(e);
        try e.commit(.{
            .before = g.before,
            .after = after,
            .header_before = if (header_moved) g.header_before else null,
            .header_after = if (header_moved) e.header() else null,
        });
        if (g.saved) |saved| {
            const entry = e.history.entries.items[e.history.cursor - 1];
            if (entry.terrain == null and std.meta.eql(saved.header, e.header()) and Gesture.recordsMatch(saved.records, e)) {
                e.history.saved_revision = e.history.map_revision;
                e.dirty = false;
            }
        }
    }

    pub fn cancelGesture(e: *Editor) !void {
        const g = e.gesture orelse return;
        e.gesture = null;
        defer gpa.free(g.before);
        defer g.freeSaved();
        try e.applyRecords(g.before);
        e.setHeader(g.header_before);
        e.dirty = e.dirty or g.saved != null;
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

    pub fn stepItem(e: *Editor, forward: bool) !void {
        const first = e.firstPlacement() orelse return;
        if (!first.kind.holdsItem()) return;
        const next = controls.stepIn(world.Item, std.enums.values(world.Item), first.item, forward);
        try e.beginGesture();
        for (e.selection.items) |id| if (e.map.get(id)) |p| {
            if (!p.kind.holdsItem()) continue;
            p.item = next;
            e.touch(id, p.kind);
        };
        try e.endGesture();
    }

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

    fn selectionCenter(e: *const Editor) ?V {
        var sum = v(0, 0, 0);
        var n: f32 = 0;
        for (e.selection.items) |id| {
            const at = if (id == start_id) e.startPosition() else if (e.map.at(id)) |p| e.groundPoint(p) else continue;
            sum = rl.math.vector3Add(sum, at);
            n += 1;
        }
        return if (n > 0) rl.math.vector3Scale(sum, 1 / n) else null;
    }

    pub fn focus(e: *Editor) void {
        e.orbit.target = e.selectionCenter() orelse e.startPosition();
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

    pub fn startMarker(e: *const Editor) V {
        return e.overlayPoint(e.map.start.x, e.map.start.z);
    }

    pub fn overlayPoint(e: *const Editor, x: f32, z: f32) V {
        return v(x, arena.floor_y + 0.02 + e.topAt(x, z), z);
    }

    // The hero start edited through the placement paths; only its position and yaw are read back.
    fn startStandIn(e: *const Editor) Placement {
        return .{ .kind = .pib, .x = e.map.start.x, .z = e.map.start.z, .yaw = e.map.start.yaw };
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

    pub fn editFields(e: *Editor, context: anytype, comptime edit: fn (@TypeOf(context), *Placement, []const Field) void) void {
        for (e.selection.items) |id| {
            if (id == start_id) {
                var marker = e.startStandIn();
                edit(context, &marker, &start_fields);
                e.moveStart(marker.x, marker.z);
                e.map.start.yaw = @mod(marker.yaw, 360);
                continue;
            }
            const p = e.map.get(id) orelse continue;
            const old_kind = p.kind;
            const old_tailoring = p.tailoring;
            edit(context, p, kindFields(p.kind));
            e.map.floor().clamp(&p.x, &p.z);
            world.clampFields(p);
            if (p.kind != old_kind or !std.meta.eql(old_tailoring, p.tailoring)) {
                e.touch(id, p.kind);
            } else e.touchGeometry(id, p.kind);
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
        const cursor = [2]f32{ px, pz };
        const ground_serial = if (kind.landform() or kind == .wall_torch) e.groundNow().serial else 0;
        if (!fresh and !e.ghost_needs_check and std.meta.eql(cursor, e.ghost_cursor) and ground_serial == e.ghost_ground_serial) return;
        e.ghost_cursor = cursor;
        e.ghost_ground_serial = ground_serial;
        if (fresh) {
            e.ghost = jitter.roll(kind, e.prng.random(), px, pz);
            e.ghost_rolled_yaw = e.ghost.?.yaw;
        }
        const g = &e.ghost.?;
        const old_x = g.x;
        const old_z = g.z;
        const old_yaw = g.yaw;
        g.x = px;
        g.z = pz;
        g.yaw = e.ghost_rolled_yaw;
        if (kind.landform()) e.orient(g);
        if (kind == .wall_torch) {
            g.lift = 0;
            e.snapWallTorch(g);
        }
        if (fresh or old_x != g.x or old_z != g.z or old_yaw != g.yaw or e.ghost_needs_check) {
            e.ghost_state = jitter.check(&e.map, g.*, &.{});
            e.ghost_needs_check = false;
        }
    }

    fn snapWallTorch(e: *Editor, g: *Placement) void {
        var nearest: f32 = 0.65 * 0.65;
        const x = g.x;
        const z = g.z;
        for (e.map.placements.items) |wall| {
            if (wall.kind != .wall and wall.kind != .pier) continue;
            const box = arena.siteOf(wall).bounds();
            const local = box.local(x, z);
            const end = @abs(local.x) - box.w > @abs(local.y) - box.d;
            const sx: f32 = if (local.x >= 0) 1 else -1;
            const sz: f32 = if (local.y >= 0) 1 else -1;
            const mount = box.world(if (end) sx * box.w else std.math.clamp(local.x, -box.w, box.w), if (end) std.math.clamp(local.y, -box.d, box.d) else sz * box.d);
            if (!e.map.floor().contains(mount.x, mount.y)) continue;
            const distance = (mount.x - x) * (mount.x - x) + (mount.y - z) * (mount.y - z);
            if (distance > nearest) continue;
            const ground = e.groundNow();
            const mount_lift = ground.seat(wall).lift - ground.rise(mount.x, mount.y) + @min(0, wall.shape.top - 1.15);
            if (@abs(mount_lift) > world.max_lift) continue;
            nearest = distance;
            g.x = mount.x;
            g.z = mount.y;
            const normal = box.turn.apply(if (end) sx else 0, if (end) 0 else sz);
            g.yaw = arena.masonry.Turn.yawFacing(normal.x, normal.y);
            g.lift = mount_lift;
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
        e.ghost = null;
        e.rollGhost(g.x, g.z);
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
        e.cuts_serial +%= 1;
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
        if (e.gesture) |*g| {
            g.freeSaved();
            g.saved = null;
        }
        e.history.saved_revision = null;
        e.dirty = true;
    }

    pub fn newMap(e: *Editor, name: []const u8, w: f32, d: f32) void {
        var map = World{};
        map.setName(name);
        map.floor_w = world.clampFloor(w);
        map.floor_d = world.clampFloor(d);
        e.reset(map, name);
        e.history.saved_revision = null;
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
        const pending = if (e.gesture) |g| if (g.differs(e)) try e.resnapshot(g.before) else null else null;
        errdefer if (pending) |records| gpa.free(records);
        try e.store.save(&e.map, e.name.constSlice());
        if (e.gesture) |*g| {
            g.freeSaved();
            g.saved = if (pending) |records| .{ .records = records, .header = e.header() } else null;
        }
        e.history.saved_revision = if (pending == null) e.history.map_revision else null;
        e.dirty = false;
    }
};

// One frame of mouse and keyboard, sampled by the caller so the editor's rules stay testable.
pub const Input = struct {
    camera: rl.Camera3D,
    filter: @import("retro.zig").Settings = .{},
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
    copy: bool = false,
    paste: bool = false,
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

    pub fn sample(camera: rl.Camera3D, filter: @import("retro.zig").Settings, over_ui: bool, arrows_taken: bool, dt: f32) Input {
        const mouse = rl.getMousePosition();
        const size = @import("render_target.zig").windowPixels();
        const ctrl = rl.isKeyDown(.left_control) or rl.isKeyDown(.right_control);
        const shift = rl.isKeyDown(.left_shift) or rl.isKeyDown(.right_shift);
        const dirs = controls.direction_keys;
        const first: usize = if (arrows_taken) 1 else 0;
        return .{
            .camera = camera,
            .filter = filter,
            .ray = rl.getScreenToWorldRay(filter.curvePointer(mouse, size.x, size.y), camera),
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
            .copy = keys.copy.pressed(ctrl),
            .paste = keys.paste.pressed(ctrl),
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
    pub const copy = Chord{ .key = .c, .ctrl = true };
    pub const paste = Chord{ .key = .v, .ctrl = true };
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
            inline else => |t| if (@hasDecl(keys, @tagName(t))) comptime @field(keys, @tagName(t)).hint() else null,
        };
    }
};

pub fn kindLabel(kind: Kind) [:0]const u8 {
    if (kind == .bush) return "Bush";
    return if (world.sameTag(wardrobe.Model, kind)) |model| model.name() else ui.tagTitle(kind);
}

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
    var back = try world.readFile(tmp.dir, std.fmt.comptimePrint(@import("map_files.zig").path_format, .{"test_place"}));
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
    terrain.paint(&e.map, -2, 2, -2, 2, -1);
    _ = try e.map.add(.{ .kind = .ramp, .x = 2, .z = 0, .shape = jitter.defaultShape(.ramp) });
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

test "a gesture that ends where it began after a mid-gesture save leaves the map dirty" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var e = Editor.init(tmp.dir);
    defer e.deinit();
    e.newMap("test_saved_gesture", 30, 30);
    try e.beginGesture();
    e.setFloor(40, 30);
    try e.save();
    e.setFloor(30, 30);
    try e.endGesture();
    try testing.expect(e.dirty);
}

test "undo and redo track the saved map through look changes and branched history" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var e = Editor.init(tmp.dir);
    defer e.deinit();
    e.newMap("test_checkpoint", 30, 30);
    _ = try e.place(.{ .kind = .tree, .x = 1, .z = 2 });
    _ = try e.undo();
    try testing.expect(e.dirty);
    _ = try e.redo();
    try e.save();
    var changed = wardrobe.Looks{};
    changed.leaves.red = 17;
    e.changeLooks(.{}, changed);
    try e.bankLooks();
    _ = try e.place(.{ .kind = .bird, .x = 0, .z = 0 });
    _ = try e.undo();
    try testing.expect(!e.dirty);
    try testing.expect(try e.undo() != null);
    try testing.expect(!e.dirty);
    _ = try e.undo();
    try testing.expect(e.dirty);
    _ = try e.redo();
    try testing.expect(!e.dirty);
    _ = try e.undo();
    _ = try e.place(.{ .kind = .chest, .x = 0, .z = 0 });
    _ = try e.undo();
    _ = try e.redo();
    try testing.expect(e.dirty);
    try e.save();
    e.rename("test_renamed");
    _ = try e.undo();
    _ = try e.redo();
    try testing.expect(e.dirty);
}

test "a mid-gesture save becomes a clean redo point when the gesture ends at the saved position" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var e = Editor.init(tmp.dir);
    defer e.deinit();
    e.newMap("test_gesture_checkpoint", 30, 30);
    const tree = try e.place(.{ .kind = .tree, .x = 0, .z = 0 });
    e.select(tree, false);
    try e.beginGesture();
    e.map.get(tree).?.x = 2;
    try e.save();
    e.map.get(tree).?.x = 3;
    e.map.get(tree).?.x = 2;
    try e.endGesture();
    try testing.expect(!e.dirty);
    _ = try e.undo();
    try testing.expect(e.dirty);
    _ = try e.redo();
    try testing.expect(!e.dirty);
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
    const serial = e.groundNow().serial;
    e.rollGhost(0, 0);
    _ = (try e.placeGhost()).?;
    try testing.expectEqual(jitter.Refusal.overlap, e.ghost_state);
    _ = try e.undo();
    e.rollGhost(0, 0);
    try testing.expectEqual(jitter.Refusal.ok, e.ghost_state);
    _ = try e.redo();
    e.rollGhost(0, 0);
    try testing.expectEqual(jitter.Refusal.overlap, e.ghost_state);
    try testing.expectEqual(serial, e.groundNow().serial);
    _ = try e.place(.{ .kind = .ladder, .x = 2, .z = 0 });
    _ = e.groundNow();
    _ = try e.undo();
    try testing.expect(e.ground_stale);
    _ = e.groundNow();
    _ = try e.redo();
    try testing.expect(e.ground_stale);
}

test "group paste preserves recipes and spacing, refuses a partial paste, and rotates about the center" {
    var e = Editor{};
    defer e.deinit();
    const left = try e.place(.{ .kind = .bush, .x = -2, .z = 0, .seed = 37, .style = .{ .tree = .{ .bough_height = .low } } });
    const right = try e.place(.{ .kind = .cracked_soul, .x = 2, .z = 0 });
    e.select(left, false);
    e.select(right, true);
    try e.copySelection();
    try e.pasteAt(v(e.map.halfX(), 0, 6));
    try testing.expectEqual(@as(usize, 2), e.map.placements.items.len);
    try e.pasteAt(v(0, 0, 6));
    const copies = [2]u32{ e.selection.items[0], e.selection.items[1] };
    try testing.expect(copies[0] != left and copies[1] != right);
    const bush = e.map.at(copies[0]).?;
    try testing.expectEqual(@as(u64, 37), bush.seed);
    try testing.expectEqual(e.map.at(left).?.style, bush.style);
    try testing.expectEqual(@as(f32, 6), bush.z);
    try e.transformGroup(.rotate, true);
    const a = e.map.at(copies[0]).?;
    const b = e.map.at(copies[1]).?;
    try testing.expectApproxEqAbs(@as(f32, 12), a.z + b.z, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 4), sim.distXZ(v(a.x, 0, a.z), v(b.x, 0, b.z)), 0.0001);
    try testing.expect(a.z > 6 and a.yaw == 15);
    _ = try e.undo();
    try testing.expectEqual(bush, e.map.at(copies[0]).?);
    _ = try e.undo();
    try testing.expectEqual(@as(usize, 2), e.map.placements.items.len);
    _ = try e.redo();
    try testing.expectEqual(bush, e.map.at(copies[0]).?);
    e.select(copies[0], false);
    e.select(copies[1], true);
    try e.transformGroup(.move_x, true);
    try testing.expectEqual(bush.x + 0.5, e.map.at(copies[0]).?.x);
    try e.transformGroup(.scale, true);
    try testing.expectApproxEqAbs(@as(f32, 4.4), e.map.at(copies[1]).?.x - e.map.at(copies[0]).?.x, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 1.1), e.map.at(copies[0]).?.scale, 0.0001);
    e.select(copies[0], false);
    try e.copySelection();
    try e.deleteSelection();
    try e.pasteAt(v(-5, 0, -3));
    try testing.expectEqual(@as(usize, 1), e.selection.items.len);
    const single = e.map.at(e.selection.items[0]).?;
    try testing.expectEqual(@as(f32, -5), single.x);
    try testing.expectEqual(@as(f32, -3), single.z);
    try testing.expectEqual(bush.style, single.style);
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

test "camera pan travels the same distance over one second at different frame rates" {
    for ([_]usize{ 30, 60, 120 }) |fps| {
        var orbit = Orbit{ .yaw = 0, .dist = 10 };
        const dt = 1 / @as(f32, @floatFromInt(fps));
        for (0..fps) |_| orbit.pan(1, 1, dt);
        try testing.expectApproxEqAbs(@as(f32, -12), orbit.target.x, 0.0001);
        try testing.expectApproxEqAbs(@as(f32, 12), orbit.target.z, 0.0001);
    }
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

test "a brush remembers only edited rows and retains their first values" {
    var e = Editor{};
    defer e.deinit();
    e.arm(.{ .cover = .dirt });
    e.brush.radius = 0.25;
    const cell = terrain.cellAt(0.25, 0.25).?;
    e.map.terrain.cover[cell] = .loam;
    try e.beginStroke();
    e.paint(0.25, 0.25, false);
    e.paint(0.25, 0.25, true);
    e.paint(0.25, 0.25, false);
    const rows = &e.stroke.?.rows;
    try testing.expectEqual(@as(usize, 1), rows.get(.cover).count());
    try testing.expectEqual(@as(usize, 1), rows.get(.border).count());
    try testing.expectEqual(@as(usize, 0), rows.get(.levels).count() + rows.get(.water).count());
    try e.endStroke();
    _ = try e.undo();
    try testing.expectEqual(terrain.Cover.loam, e.map.terrain.cover[cell]);
    try testing.expectEqual(terrain.Border.inherit, e.map.terrain.border[cell]);
    _ = try e.redo();
    try testing.expectEqual(terrain.Cover.dirt, e.map.terrain.cover[cell]);
    try testing.expectEqual(e.brush.border, e.map.terrain.border[cell]);
    const buffer = e.stroke_buffer.?;
    try e.beginStroke();
    try testing.expect(e.stroke.?.before == buffer);
    try testing.expectEqual(@as(usize, 0), e.stroke.?.rows.get(.cover).count());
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

test "a map edit drains leaked and buried water together and undo restores both" {
    var e = Editor{};
    defer e.deinit();
    const buried = terrain.cellAt(0.25, 0.25).?;
    const leaked = terrain.cellAt(2.25, 0.25).?;
    const pond = terrain.cellAt(4.25, 0.25).?;
    e.map.terrain.water[buried] = 0;
    e.map.terrain.water[leaked] = 1;
    e.map.terrain.levels[pond] = -1;
    e.map.terrain.water[pond] = 0;
    try testing.expect(e.groundNow().stranded_water);
    _ = try e.place(.{ .kind = .grass, .x = 0, .z = 0 });
    try testing.expect(!e.groundNow().stranded_water);
    try testing.expectEqual(terrain.dry, e.map.terrain.water[buried]);
    try testing.expectEqual(terrain.dry, e.map.terrain.water[leaked]);
    try testing.expectEqual(@as(i8, 0), e.map.terrain.water[pond]);
    _ = try e.undo();
    try testing.expect(e.groundNow().stranded_water);
    try testing.expectEqual(@as(i8, 0), e.map.terrain.water[buried]);
    try testing.expectEqual(@as(i8, 1), e.map.terrain.water[leaked]);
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

test "a wall torch snaps outward on a rotated wall and both torch lights survive a map round trip" {
    var e = Editor{};
    defer e.deinit();
    const wall = Placement{ .kind = .wall, .x = 2, .z = 3, .yaw = 90, .shape = .{ .w = 1.6, .d = 0.4, .top = 2 } };
    _ = try e.place(wall);
    const box = arena.siteOf(wall).bounds();
    const at = box.world(0.5, box.d + 0.15);
    e.arm(.{ .kind = .wall_torch });
    e.rollGhost(at.x, at.y);
    const mount = e.ghost.?;
    const next = arena.brazierOf(mount);
    try testing.expectEqual(jitter.Refusal.ok, e.ghost_state);
    try testing.expectApproxEqAbs(box.d, box.local(mount.x, mount.z).y, 0.0001);
    try testing.expect(box.local(next.pos.x, next.pos.z).y > box.d + 0.25);
    _ = try e.place(mount);
    _ = try e.place(.{ .kind = .standing_torch, .x = -2, .z = -2 });
    const saved = try e.map.text();
    defer gpa.free(saved);
    var loaded = try world.parse(saved);
    defer loaded.deinit();
    const area = try arena.testArena();
    defer area.destroy();
    try area.load(&loaded);
    try testing.expectEqual(@as(usize, 2), area.braziers().len);
    try testing.expectEqual(Kind.wall_torch, area.braziers()[0].kind);
    try testing.expectEqual(Kind.standing_torch, area.braziers()[1].kind);
}

test "wall torch snapping stays on the floor and releases the wall's pose" {
    var e = Editor{};
    defer e.deinit();
    e.map.floor_d = world.max_floor;
    const edge = e.map.halfZ();
    _ = try e.place(.{ .kind = .wall, .x = 0, .z = edge - 0.1, .lift = 0.75, .shape = .{ .w = 1.6, .d = 0.4, .top = 2 } });
    e.arm(.{ .kind = .wall_torch });
    e.rollGhost(0, 0);
    const free_yaw = e.ghost.?.yaw;
    e.rollGhost(0, edge - 0.6);
    try testing.expectEqual(@as(f32, 0.75), e.ghost.?.lift);
    e.rollGhost(0, edge);
    try testing.expectEqual(edge, e.ghost.?.z);
    try testing.expectEqual(@as(f32, 0), e.ghost.?.lift);
    try testing.expectEqual(free_yaw, e.ghost.?.yaw);
    try testing.expect(world.accepted(e.ghost.?));
}

test "a wall torch matches a wall on a ramp and skips an unreachable mount across a step" {
    var e = Editor{};
    defer e.deinit();
    const wall = Placement{ .kind = .wall, .x = 1.25, .z = 2.25, .lift = -0.9, .shape = .{ .w = 1.6, .d = 0.5, .top = 2 } };
    e.map.terrain.levels[terrain.cellAt(wall.x, wall.z).?] = 1;
    _ = try e.place(wall);
    e.arm(.{ .kind = .wall_torch });
    e.rollGhost(1.25, 2.85);
    try testing.expectEqual(@as(f32, 2.85), e.ghost.?.z);
    try testing.expectEqual(@as(f32, 0), e.ghost.?.lift);
    try testing.expectEqual(terrain.step, e.riseAt(wall.x, wall.z));
    const under_wall = terrain.cellAt(wall.x, wall.z).?;
    e.setCell(.levels, under_wall, 0);
    e.rollGhost(1.25, 2.85);
    try testing.expectEqual(@as(f32, 2.75), e.ghost.?.z);
    try testing.expectEqual(wall.lift, e.ghost.?.lift);
    e.setCell(.levels, under_wall, 1);
    e.map.terrain.levels[terrain.cellAt(wall.x, 4).?] = 1;
    _ = try e.place(.{ .kind = .ramp, .x = wall.x, .z = wall.z, .yaw = 90, .shape = .{ .w = 1.5, .d = 1 } });
    e.rollGhost(wall.x, 1.65);
    const torch = e.ghost.?;
    try testing.expectEqual(@as(f32, 1.75), torch.z);
    try testing.expect(e.riseAt(wall.x, wall.z) > e.riseAt(torch.x, torch.z));
    try testing.expectApproxEqAbs(e.seated(wall).lift, e.seated(torch).lift, 0.0001);
    try testing.expect(world.accepted(torch));
}

test "restyling a dirt border without changing its cover supports undo and redo" {
    var e = Editor{};
    defer e.deinit();
    e.armed = .{ .cover = .dirt };
    const c = terrain.cellAt(0.25, 0.25).?;
    for ([_]terrain.Border{ .straight, .frayed }) |border| {
        e.brush.border = border;
        try e.beginStroke();
        e.paint(0.25, 0.25, false);
        try e.endStroke();
    }
    _ = try e.undo();
    try testing.expectEqual(terrain.Border.straight, e.groundNow().cells[c].border);
    _ = try e.redo();
    try testing.expectEqual(terrain.Border.frayed, e.groundNow().cells[c].border);
    try testing.expectEqual(terrain.Cover.dirt, e.groundNow().cells[c].cover);
}

test "cover updates accumulate dirty rows until upload and survive a pending ground rebuild" {
    var e = Editor{};
    defer e.deinit();
    const serial = e.groundNow().serial;
    const first = terrain.cellAt(0, 0).?;
    const last = terrain.cellAt(0, 3).?;
    e.setCell(.cover, last, @intFromEnum(terrain.Cover.loam));
    const version = e.ground.cover_version;
    e.setCell(.cover, first, @intFromEnum(terrain.Cover.dirt));
    const both = e.ground.coverRowsSince(0).?;
    try testing.expectEqual(first / terrain.side, both.first);
    try testing.expectEqual(last / terrain.side + 1, both.end);
    const recent = e.ground.coverRowsSince(version).?;
    try testing.expectEqual(first / terrain.side, recent.first);
    try testing.expectEqual(first / terrain.side + 1, recent.end);
    try testing.expect(e.ground.coverRowsSince(e.ground.cover_version) == null);
    try testing.expectEqual(serial, e.groundNow().serial);
    e.setCell(.levels, first, 1);
    e.setCell(.cover, last, @intFromEnum(terrain.Cover.sand));
    const rebuilt = e.groundNow();
    try testing.expect(rebuilt.serial != serial and rebuilt.cover_version == 0);
    try testing.expectEqual(terrain.levelRise(1), rebuilt.cells[first].y);
    try testing.expectEqual(terrain.Cover.dirt, rebuilt.cells[first].cover);
    try testing.expectEqual(terrain.Cover.sand, rebuilt.cells[last].cover);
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
