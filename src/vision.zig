const std = @import("std");
const rl = @import("raylib");
const arena = @import("arena.zig");
const V = rl.Vector3;

pub const side = 2 * @as(comptime_int, @intFromFloat(@ceil(arena.top_radius / cell_size))) + 4;
pub const cell_size = 0.125;
pub const span: f32 = side * cell_size;
pub const day_radius: f32 = 9.5;
pub const fire_reach: f32 = 2.8;
pub const falloff_fraction: f32 = 0.24;
const lantern_radius: f32 = 5.5;
const Cell = struct { x: i32, z: i32 };
pub const Pixels = [side * side]rl.Color;
pub const RowVersions = [side]u64;

// Games and capture fixtures can be copied, reset, and rendered out of order.
var next_version = std.atomic.Value(u64).init(1);

pub fn changedRows(uploaded: *const RowVersions, current: *const RowVersions) ?struct { first: usize, end: usize } {
    const first = std.mem.indexOfDiff(u64, uploaded, current) orelse return null;
    var end: usize = side;
    while (uploaded[end - 1] == current[end - 1]) end -= 1;
    return .{ .first = first, .end = end };
}

fn cellIndex(world: f32) f32 {
    return @floor((world + span / 2) / cell_size);
}

const CellRange = struct {
    start: usize,
    end: usize,

    fn cover(lo: f32, hi: f32) CellRange {
        return .{ .start = @intFromFloat(std.math.clamp(cellIndex(lo), 0, side)), .end = @intFromFloat(std.math.clamp(cellIndex(hi) + 1, 0, side)) };
    }

    fn swept(a: f32, b: f32) CellRange {
        return cover(@min(a, b) - day_radius, @max(a, b) + day_radius);
    }
};

// Columns of a row that either the previous or the current sight circle can reach.
fn circleSpan(a: V, b: V, z: f32) ?CellRange {
    var lo: f32 = std.math.inf(f32);
    var hi: f32 = -std.math.inf(f32);
    for ([_]V{ a, b }) |c| {
        const dz = z - c.z;
        const half2 = day_radius * day_radius - dz * dz;
        if (half2 <= 0) continue;
        const half = @sqrt(half2);
        lo = @min(lo, c.x - half);
        hi = @max(hi, c.x + half);
    }
    if (lo > hi) return null;
    return CellRange.cover(lo, hi);
}

fn cell(p: V) Cell {
    return .{ .x = @intFromFloat(cellIndex(p.x)), .z = @intFromFloat(cellIndex(p.z)) };
}

pub fn cellCenter(index: usize) f32 {
    return (@as(f32, @floatFromInt(index)) + 0.5) * cell_size - span / 2;
}

pub fn daylight(elevation: f32) f32 {
    return std.math.clamp(0.5 + elevation * 1.65, 0, 1);
}

pub fn sunElevation(phase: f32) f32 {
    return @sin(phase * std.math.tau);
}

fn falloff(distance: f32, reach: f32) f32 {
    return arena.ease(reach - distance, 0, reach * falloff_fraction);
}

const Sight = struct {
    ground: u8 = 0,
    object: u8 = 0,

    fn record(s: Sight, pixel: *rl.Color) void {
        pixel.g = s.ground;
        pixel.r = @max(pixel.r, s.ground);
        pixel.a = s.object;
        pixel.b = @max(pixel.b, s.object);
    }
};

fn sight(origin: V, at: V, reach: f32, candidates: ?arena.SightBlocks) Sight {
    const d2 = arena.distSquaredXZ(origin, at);
    if (d2 >= day_radius * day_radius) return .{};
    const inner = reach * (1 - falloff_fraction);
    const local = if (d2 <= inner * inner) 1 else falloff(@sqrt(d2), reach);
    var ground_light = local;
    var object_light = local;
    if (local < 1 and reach < day_radius) {
        const limit = falloff(@sqrt(d2), day_radius);
        for (arena.braziers) |fire| {
            const fire_d2 = arena.distSquaredXZ(fire, at);
            if (fire_d2 >= fire_reach * fire_reach) continue;
            const power = limit * falloff(@sqrt(fire_d2), fire_reach);
            const lamp = arena.sightTransmission(fire, at);
            ground_light = @max(ground_light, power * lamp.ground);
            object_light = @max(object_light, power * lamp.object);
        }
    }
    if (object_light <= 0 and ground_light <= 0) return .{};
    const cover = if (candidates) |mask| arena.gridSightCoverage(origin, at, mask) else arena.sightTransmission(origin, at);
    return .{
        .ground = @intFromFloat(@round(255 * ground_light * cover.ground)),
        .object = @intFromFloat(@round(255 * object_light * cover.object)),
    };
}

pub const Vision = struct {
    pixels: Pixels = @splat(.blank),
    row_versions: RowVersions = @splat(0),
    observer: ?V = null,
    reach: f32 = day_radius,
    revealed_reach: f32 = day_radius,

    pub fn fillRows(self: *Vision, first: usize, end: usize, color: rl.Color) void {
        @memset(self.pixels[first * side .. end * side], color);
        @memset(self.row_versions[first..end], next_version.fetchAdd(1, .monotonic));
    }

    pub fn setPhase(self: *Vision, phase: f32, dt: ?f32) void {
        const reach = std.math.lerp(lantern_radius, day_radius, arena.ease(daylight(sunElevation(phase)), 0, 1));
        const next = if (dt) |elapsed| std.math.lerp(self.reach, reach, 1 - @exp(-5 * elapsed)) else reach;
        self.reach = if (@abs(next - reach) < 0.0001) reach else next;
    }

    // A reach drift under a centimeter during dawn or dusk does not re-sample the footprint.
    const reach_tolerance: f32 = 0.01;

    // Record intermediate positions when several simulation ticks precede one draw.
    pub fn track(self: *Vision, pos: V) void {
        if (self.observer) |last| {
            if (arena.distSquaredXZ(last, pos) < cell_size * cell_size and @abs(self.revealed_reach - self.reach) < reach_tolerance) return;
        }
        self.reveal(pos);
    }

    pub fn reveal(self: *Vision, pos: V) void {
        const last = self.observer orelse pos;
        if (self.observer != null and last.x == pos.x and last.z == pos.z and @abs(self.revealed_reach - self.reach) < reach_tolerance) return;
        self.observer = pos;
        self.revealed_reach = self.reach;
        // Only the previous and current sight footprints can change live visibility.
        const columns = CellRange.swept(last.x, pos.x);
        const rows = CellRange.swept(last.z, pos.z);
        const version = next_version.fetchAdd(1, .monotonic);
        // Rays to a column share the same X bounds, and rays to a row share the same Z bounds.
        var column_blocks: [side]arena.SightBlocks = undefined;
        for (columns.start..columns.end) |x| column_blocks[x] = arena.sightBlocks(.x, pos.x, cellCenter(x));
        for (rows.start..rows.end) |z| {
            const world_z = cellCenter(z);
            const span_x = circleSpan(last, pos, world_z) orelse continue;
            const row_blocks = arena.sightBlocks(.z, pos.z, world_z);
            var changed = false;
            for (@max(columns.start, span_x.start)..@min(columns.end, span_x.end)) |x| {
                const pixel = &self.pixels[z * side + x];
                const previous: u32 = @bitCast(pixel.*);
                const point = V.init(cellCenter(x), 0, world_z);
                sight(pos, point, self.reach, column_blocks[x].intersectWith(row_blocks)).record(pixel);
                changed = (@as(u32, @bitCast(pixel.*)) != previous) or changed;
            }
            if (changed) self.row_versions[z] = version;
        }
    }

    pub fn canSee(self: *const Vision, pos: V, target: V) bool {
        return self.visibility(pos, target) > 0;
    }

    pub fn visibility(self: *const Vision, pos: V, target: V) f32 {
        const c = cell(target);
        if (c.x < 0 or c.z < 0 or c.x >= side or c.z >= side) return 0;
        return @as(f32, @floatFromInt(sight(pos, target, self.reach, null).object)) / 255;
    }
};

test "changed fog rows follow copied games, resets and alternating captures" {
    var fog = Vision{};
    var uploaded = fog.row_versions;
    try std.testing.expect(changedRows(&uploaded, &fog.row_versions) == null);
    fog.reveal(V.init(0, 0, 0));
    const initial = changedRows(&uploaded, &fog.row_versions).?;
    try std.testing.expect(initial.first > 0 and initial.end < side);
    uploaded = fog.row_versions;
    fog.reveal(V.init(0, 0, 0));
    try std.testing.expect(changedRows(&uploaded, &fog.row_versions) == null);
    var copy = fog;
    copy.fillRows(2, 4, .white);
    const edited = changedRows(&uploaded, &copy.row_versions).?;
    try std.testing.expectEqual(@as(usize, 2), edited.first);
    try std.testing.expectEqual(@as(usize, 4), edited.end);
    uploaded = copy.row_versions;
    try std.testing.expectEqual(edited, changedRows(&uploaded, &fog.row_versions).?);
    fog = .{};
    const reset = changedRows(&uploaded, &fog.row_versions).?;
    try std.testing.expectEqual(edited.first, reset.first);
    try std.testing.expectEqual(initial.end, reset.end);
}

test "sight reveals the first pillar, hides ground behind it, and remembers exploration per encounter" {
    var fog = Vision{};
    const near = V.init(arena.pillar_x, 0, arena.gate_z + 1.5);
    const behind = V.init(arena.pillar_x, 0, arena.gate_z - 0.65);
    const post = V.init(arena.pillar_x, 0, arena.gate_z);
    fog.reveal(near);
    try std.testing.expect(fog.canSee(near, post) and !fog.canSee(near, behind));
    const c = cell(behind);
    const i: usize = @intCast(c.z * side + c.x);
    try std.testing.expectEqual(@as(u8, 0), fog.pixels[i].r);
    const around = V.init(0, 0, arena.gate_z - 0.55);
    fog.reveal(around);
    try std.testing.expect(fog.canSee(around, behind));
    const remembered = fog.pixels[i].r;
    try std.testing.expect(remembered > 0);
    fog.reveal(near);
    try std.testing.expectEqual(remembered, fog.pixels[i].r);
    try std.testing.expect(!fog.canSee(near, behind));
    fog = .{};
    fog.reveal(near);
    try std.testing.expectEqual(@as(u8, 0), fog.pixels[i].r);
}

test "night lantern and brazier pools reveal a smaller area while daylight exploration persists" {
    var fog = Vision{};
    const origin = V.init(0, 0, -0.8);
    const far = V.init(0, 0, 6);
    fog.setPhase(0.25, null);
    fog.reveal(origin);
    try std.testing.expect(fog.canSee(origin, far));
    const c = cell(far);
    const i: usize = @intCast(c.z * side + c.x);
    const explored = fog.pixels[i].r;
    fog.setPhase(0.75, 1.0 / 60.0);
    try std.testing.expect(fog.reach < day_radius and fog.reach > lantern_radius);
    fog.setPhase(0.75, null);
    fog.reveal(origin);
    try std.testing.expect(fog.canSee(origin, V.init(5.2, 0, -0.8)) and !fog.canSee(origin, far));
    try std.testing.expect(fog.canSee(origin, arena.braziers[0]));
    try std.testing.expectEqual(explored, fog.pixels[i].r);
    try std.testing.expectEqual(@as(u8, 0), fog.pixels[i].g);
}

test "slow movement changes visibility within a single map cell" {
    var fog = Vision{};
    const target = V.init(8.4, 0, 0);
    const c = cell(target);
    const i: usize = @intCast(c.z * side + c.x);
    fog.reveal(V.init(0.01, 0, 0));
    const first = fog.pixels[i].g;
    fog.reveal(V.init(0.09, 0, 0));
    try std.testing.expect(first > 0 and fog.pixels[i].g > first and fog.pixels[i].g < 255);
}

test "bounded fog updates match the whole grid across teleports, map edges and light changes" {
    var fog = Vision{};
    var reference: Pixels = @splat(.blank);
    const steps = [_]struct { pos: V, phase: f32 }{
        .{ .pos = V.init(-26.5, 0, 0), .phase = 0.25 },
        .{ .pos = V.init(-26.475, 0, 0.25), .phase = 0.25 },
        .{ .pos = V.init(26.5, 0, 0), .phase = 0.75 },
        .{ .pos = V.init(26.5, 0, 0), .phase = 0.25 },
        .{ .pos = V.init(0, 0, 26.5), .phase = 0.25 },
        .{ .pos = V.init(0, 0, -26.5), .phase = 0.75 },
    };
    for (steps) |step| {
        fog.setPhase(step.phase, null);
        fog.reveal(step.pos);
        for (&reference, 0..) |*pixel, i| {
            sight(step.pos, V.init(cellCenter(i % side), 0, cellCenter(i / side)), fog.reach, null).record(pixel);
        }
        try std.testing.expectEqualSlices(u8, std.mem.asBytes(&reference), std.mem.asBytes(&fog.pixels));
    }
}
