const std = @import("std");
const rl = @import("raylib");
const arena = @import("arena.zig");
const calc = @import("calc.zig");
const terrain = arena.terrain;
const V = rl.Vector3;

pub const side = 2 * @as(comptime_int, @intFromFloat(@ceil(@import("world.zig").max_floor / 2 / cell_size))) + 4;
pub const cell_size = 0.125;
pub const span: f32 = side * cell_size;
pub const day_radius: f32 = 13;
pub const fire_reach: f32 = 4.5;
pub const falloff_fraction: f32 = 0.5;
// Unexplored floor keeps a faint local fog color out to this multiple of the sight reach.
pub const murk_reach: f32 = 1.22;
const lantern_radius: f32 = 5.5;
const Cell = struct { x: i32, z: i32 };

pub const Pixels = [side * side]rl.Color;
pub const RowVersions = [side]u64;
pub const PixelRect = struct { x0: usize = 0, x1: usize = side, y0: usize, y1: usize };

pub const TerrainFade = struct {
    pixels: Pixels = undefined,
    versions: RowVersions = undefined,
    pending: [side]bool = @splat(false),
    source: ?*const Vision = null,
    map: u64 = 0,
    time: f32 = 0,
    const seconds: f32 = 0.22;

    pub fn update(f: *TerrainFade, fog: *const Vision, time: f32, map: u64) ?PixelRect {
        if (f.source != fog or f.map != map or time < f.time) {
            f.pixels = fog.pixels;
            f.versions = fog.row_versions;
            @memset(&f.pending, false);
            f.source = fog;
            f.map = map;
            f.time = time;
            return .{ .y0 = 0, .y1 = side };
        }
        const same_tick = time == f.time;
        const advance: u8 = @intFromFloat(@min(255, @floor(time * (255 / seconds)) - @floor(f.time * (255 / seconds))));
        f.time = time;
        var dirty = PixelRect{ .x0 = side, .x1 = 0, .y0 = side, .y1 = 0 };
        for (&f.versions, fog.row_versions, &f.pending, 0..) |*version, target_version, *pending, row| {
            const changed = version.* != target_version;
            if (!changed and (!pending.* or same_tick)) continue;
            version.* = target_version;
            pending.* = false;
            const delta: @Vector(4, u8) = @splat(if (same_tick) 255 else advance);
            const start = row * side;
            const row_end = start + side;
            var index = start;
            while (index < row_end) {
                const limit = @min(index + 64, row_end);
                const pixels = f.pixels[index..limit];
                const targets = fog.pixels[index..limit];
                const column = index - start;
                index = limit;
                if (std.mem.eql(u8, std.mem.sliceAsBytes(pixels), std.mem.sliceAsBytes(targets))) continue;
                if (!same_tick and advance == 0) {
                    pending.* = true;
                    break;
                }
                dirty.x0 = @min(dirty.x0, column);
                dirty.x1 = @max(dirty.x1, limit - start);
                dirty.y0 = @min(dirty.y0, row);
                dirty.y1 = row + 1;
                for (pixels, targets) |*pixel, target| {
                    const current: @Vector(4, u8) = @bitCast(pixel.*);
                    const goal: @Vector(4, u8) = @bitCast(target);
                    const next = @min(@max(goal, current -| delta), current +| delta);
                    pixel.* = @bitCast(next);
                    pending.* = pending.* or @reduce(.Or, next != goal);
                }
            }
        }
        return if (dirty.y0 < dirty.y1) dirty else null;
    }

    pub fn opacity(f: *const TerrainFade, pos: V) f32 {
        if (pixelIndex(pos) == null) return 0;
        const u = std.math.clamp((pos.x + span / 2) / cell_size - 0.5, 0, side - 1);
        const w = std.math.clamp((pos.z + span / 2) / cell_size - 0.5, 0, side - 1);
        const i: usize = @intFromFloat(u);
        const j: usize = @intFromFloat(w);
        const right: usize = @min(i + 1, side - 1);
        const far: usize = @min(j + 1, side - 1);
        const live = object_channels.live;
        const a = std.math.lerp(@as(f32, @floatFromInt(@field(f.pixels[j * side + i], live))), @as(f32, @floatFromInt(@field(f.pixels[j * side + right], live))), u - @floor(u));
        const b = std.math.lerp(@as(f32, @floatFromInt(@field(f.pixels[far * side + i], live))), @as(f32, @floatFromInt(@field(f.pixels[far * side + right], live))), u - @floor(u));
        return std.math.lerp(a, b, w - @floor(w)) / 255;
    }
};

// Games and capture fixtures can be copied, reset, and rendered out of order.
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

    fn swept(a: f32, b: f32, radius: f32) CellRange {
        return cover(@min(a, b) - radius, @max(a, b) + radius);
    }
};

// Columns of a row that either the previous or the current sight circle can reach.
fn circleSpan(a: V, b: V, z: f32, radius: f32) ?CellRange {
    var lo: f32 = std.math.inf(f32);
    var hi: f32 = -std.math.inf(f32);
    for ([_]V{ a, b }) |c| {
        const dz = z - c.z;
        const half2 = radius * radius - dz * dz;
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

fn pixelIndex(p: V) ?usize {
    const c = cell(p);
    if (c.x < 0 or c.z < 0 or c.x >= side or c.z >= side) return null;
    return @intCast(c.z * side + c.x);
}

pub fn cellCenter(index: usize) f32 {
    return (@as(f32, @floatFromInt(index)) + 0.5) * cell_size - span / 2;
}

const daylight_slope: f32 = 1.65;
const dusk_elevation = -0.5 / daylight_slope;

pub fn daylight(elevation: f32) f32 {
    return std.math.clamp(0.5 + elevation * daylight_slope, 0, 1);
}

pub fn sightReach(phase: f32) f32 {
    const climb = calc.ramp(sunElevation(phase), dusk_elevation, 1);
    return std.math.lerp(lantern_radius, day_radius, calc.ease(climb, 0, 1));
}

pub const noon: f32 = 0.25;
pub const midnight: f32 = 0.75;
pub const six_hours: f32 = 0.25;

pub fn hourOf(phase: f32) f32 {
    return @mod((phase - noon) * 24 + 12, 24);
}

pub fn sunElevation(phase: f32) f32 {
    return @sin(phase * std.math.tau);
}

fn falloff(distance: f32, reach: f32) f32 {
    return calc.ease(reach - distance, 0, reach * falloff_fraction);
}

pub const Channels = struct { explored: []const u8, live: []const u8 };
pub const ground_channels = Channels{ .explored = "r", .live = "g" };
pub const object_channels = Channels{ .explored = "b", .live = "a" };

const Sight = struct {
    ground: u8 = 0,
    object: u8 = 0,

    fn record(s: Sight, pixel: *rl.Color) void {
        inline for (.{ ground_channels, object_channels }, .{ s.ground, s.object }) |channels, seen| {
            @field(pixel, channels.live) = seen;
            @field(pixel, channels.explored) = @max(@field(pixel, channels.explored), seen);
        }
    }
};

const Grid = struct {
    geometry: *const arena.visibility.EyeSection,
    column_blocks: *const arena.SightBlocks,
    row_blocks: *const arena.SightBlocks,
    mask: *arena.SightBlocks,
    terrain_eye: ?f32,
    column: usize,
    fires: *const FireLines,

    fn coverage(g: Grid, origin: V, at: V) arena.Coverage {
        g.mask.intersect(g.column_blocks, g.row_blocks);
        return g.geometry.gridSightCoverage(origin, at, g.mask);
    }
};

const fire_columns = 2 * @as(usize, @intFromFloat(@ceil(fire_reach / cell_size))) + 2;
var scratch_fire_columns: [arena.max_braziers][fire_columns]arena.SightBlocks = undefined;

const FireLines = struct {
    geometry: [arena.max_braziers]arena.visibility.EyeSection = undefined,
    first_column: [arena.max_braziers]usize = undefined,
    end_column: [arena.max_braziers]usize = @splat(0),
    row: [arena.max_braziers]?arena.SightBlocks = @splat(null),

    fn prepareColumns(lines: *FireLines, columns: CellRange, rows: CellRange, geometry: arena.visibility.Geometry, braziers: []const arena.Brazier) void {
        for (braziers, 0..) |brazier, i| {
            const fire = brazier.pos;
            lines.geometry[i] = geometry.atEye(geometry.sightEye(fire), .{ .brazier = i });
            const near = CellRange.cover(fire.x - fire_reach, fire.x + fire_reach);
            lines.first_column[i] = @max(near.start, columns.start);
            const near_rows = CellRange.cover(fire.z - fire_reach, fire.z + fire_reach);
            if (near_rows.end <= rows.start or near_rows.start >= rows.end) {
                lines.end_column[i] = lines.first_column[i];
                continue;
            }
            lines.end_column[i] = @min(near.end, columns.end, lines.first_column[i] + fire_columns);
            for (lines.first_column[i]..@max(lines.first_column[i], lines.end_column[i])) |x| {
                scratch_fire_columns[i][x - lines.first_column[i]] = lines.geometry[i].sightBlocks(.x, fire.x, cellCenter(x));
            }
        }
    }

    fn prepareRow(lines: *FireLines, world_z: f32, braziers: []const arena.Brazier) void {
        for (braziers, 0..) |brazier, i| {
            const fire = brazier.pos;
            lines.row[i] = if (lines.first_column[i] < lines.end_column[i] and @abs(world_z - fire.z) < fire_reach) lines.geometry[i].sightBlocks(.z, fire.z, world_z) else null;
        }
    }

    fn coverage(lines: *const FireLines, i: usize, fire: V, at: V, x: usize) arena.Coverage {
        const geometry = lines.geometry[i];
        const row = if (lines.row[i]) |*r| r else return geometry.transmission(fire, at);
        if (x < lines.first_column[i] or x >= lines.end_column[i]) return geometry.transmission(fire, at);
        var mask: arena.SightBlocks = undefined;
        mask.intersect(&scratch_fire_columns[i][x - lines.first_column[i]], row);
        return geometry.gridSightCoverage(fire, at, &mask);
    }
};

const ray_count = 1024;
const angular_scale = @as(f32, ray_count) / (2.0 * std.math.pi);
const cliff_taps = 8;
var cliff_ranges: [ray_count]f32 = undefined;
var overlooked_from: [2]f32 = .{ std.math.nan(f32), 0 };
var overlooked_map: u64 = 0;
var nearby_cliffs: bool = false;

fn sampleCliffRange(origin: [2]f32, height: f32, index: i32, distance: f32, area: *arena.Arena) f32 {
    const slot: usize = @intCast(@mod(index, ray_count));
    const range = &cliff_ranges[slot];
    if (range.* < 0) {
        const angle = @as(f32, @floatFromInt(slot)) / angular_scale;
        const dx = @cos(angle);
        const dz = @sin(angle);
        const ground = area.groundMap();
        var near: f32 = 0;
        range.* = day_radius + terrain.cell;
        while (near < day_radius) : (near += cell_size) {
            var far = near + cell_size;
            if (ground.rise(origin[0] + dx * far, origin[1] + dz * far) <= height) continue;
            for (0..4) |_| {
                const mid = (near + far) * 0.5;
                if (ground.rise(origin[0] + dx * mid, origin[1] + dz * mid) > height) far = mid else near = mid;
            }
            range.* = (near + far) * 0.5;
            break;
        }
    }
    return 1 - calc.ease(distance - range.*, 0, terrain.cell);
}

fn terrainCoverage(origin: V, at: V, height: f32, area: *arena.Arena) f32 {
    const from = [2]f32{ origin.x, origin.z };
    if (!std.meta.eql(overlooked_from, from) or overlooked_map != area.groundMap().serial) {
        nearby_cliffs = area.groundMap().mayRiseAbove(from[0], from[1], day_radius + cell_size, height);
        if (nearby_cliffs) @memset(&cliff_ranges, -1);
        overlooked_from = from;
        overlooked_map = area.groundMap().serial;
    }
    if (!nearby_cliffs) return 1;
    const distance = calc.distXZ(at, origin);
    const ray = std.math.atan2(at.z - origin.z, at.x - origin.x) * angular_scale;
    const base: i32 = @intFromFloat(@floor(ray));
    const fraction = ray - @floor(ray);
    var coverage: f32 = 0;
    const half = cliff_taps / 2;
    for (0..cliff_taps) |i| {
        const offset = @as(i32, @intCast(i)) - (half - 1);
        const weight = @max(0, half - @abs(@as(f32, @floatFromInt(offset)) - fraction));
        coverage += weight * sampleCliffRange(from, height, base + offset, distance, area);
    }
    return coverage / (half * half);
}

fn sight(origin: V, at: V, reach: f32, grid: ?Grid, area: *arena.Arena) Sight {
    const d2 = calc.distSquaredXZ(origin, at);
    if (d2 >= day_radius * day_radius) return .{};
    const eye = if (grid) |g| g.terrain_eye else area.groundMap().occludableEye(origin.x, origin.z);
    const exposure: f32 = if (eye) |height| exposure: {
        if (d2 >= reach * reach) {
            for (area.braziers()) |brazier| {
                if (calc.distSquaredXZ(brazier.pos, at) < fire_reach * fire_reach) break;
            } else return .{};
        }
        const coverage = terrainCoverage(origin, at, height, area);
        if (grid != null) break :exposure coverage;
        break :exposure @floatFromInt(@intFromBool(coverage >= 0.5 and area.groundMap().rise(at.x, at.z) <= height));
    } else 1;
    if (exposure <= 0) return .{};
    const inner = reach * (1 - falloff_fraction);
    const local = if (d2 <= inner * inner) 1 else falloff(@sqrt(d2), reach);
    var ground_light = local;
    var object_light = local;
    if (local < 1 and reach < day_radius) {
        const limit = falloff(@sqrt(d2), day_radius);
        for (area.braziers(), 0..) |brazier, i| {
            const fire = brazier.pos;
            const fire_d2 = calc.distSquaredXZ(fire, at);
            if (fire_d2 >= fire_reach * fire_reach) continue;
            const power = limit * falloff(@sqrt(fire_d2), fire_reach);
            const lamp = if (grid) |g| g.fires.coverage(i, fire, at, g.column) else area.sight().sightTransmissionFrom(fire, at, .{ .brazier = i });
            ground_light = @max(ground_light, power * lamp.ground);
            object_light = @max(object_light, power * lamp.object);
        }
    }
    if (object_light <= 0 and ground_light <= 0) return .{};
    const cover = if (grid) |g| g.coverage(origin, at) else area.sight().sightTransmission(origin, at);
    return .{
        .ground = calc.toByte(ground_light * cover.ground * exposure),
        .object = calc.toByte(object_light * cover.object * exposure),
    };
}

// Sight is revealed from the main thread only.
var next_version = std.atomic.Value(u64).init(1);

var scratch_columns: [side]arena.SightBlocks = undefined;

pub const Vision = struct {
    pixels: Pixels = @splat(.blank),
    row_versions: RowVersions = @splat(0),
    observer: ?V = null,
    reach: f32 = day_radius,
    revealed_reach: f32 = day_radius,
    revealed_radius: f32 = 0,
    everything: bool = false,

    pub fn fillRows(self: *Vision, first: usize, end: usize, color: rl.Color) void {
        @memset(self.pixels[first * side .. end * side], color);
        @memset(self.row_versions[first..end], next_version.fetchAdd(1, .monotonic));
    }

    pub fn setPhase(self: *Vision, phase: f32, dt: ?f32) void {
        const reach = sightReach(phase);
        const next = if (dt) |elapsed| std.math.lerp(self.reach, reach, 1 - @exp(-5 * elapsed)) else reach;
        self.reach = if (@abs(next - reach) < 0.0001) reach else next;
    }

    // A reach drift under a centimeter during dawn or dusk does not re-sample the footprint.
    const reach_tolerance: f32 = 0.01;

    // Record intermediate positions when several simulation ticks precede one draw.
    pub fn track(self: *Vision, pos: V, area: *arena.Arena) void {
        if (self.observer) |last| {
            if (calc.distSquaredXZ(last, pos) < cell_size * cell_size and @abs(self.revealed_reach - self.reach) < reach_tolerance) return;
        }
        self.reveal(pos, area);
    }

    pub fn reveal(self: *Vision, pos: V, area: *arena.Arena) void {
        const last = self.observer orelse pos;
        if (self.observer != null and last.x == pos.x and last.z == pos.z and @abs(self.revealed_reach - self.reach) < reach_tolerance) return;
        self.observer = pos;
        self.revealed_reach = self.reach;
        var radius = self.reach;
        if (radius < day_radius) {
            const limit = day_radius + fire_reach;
            for (area.braziers()) |b| {
                if (calc.distSquaredXZ(b.pos, pos) <= limit * limit) {
                    radius = day_radius;
                    break;
                }
            }
        }
        const swept_radius = @max(radius, self.revealed_radius);
        self.revealed_radius = radius;
        // Only the previous and current sight footprints can change live visibility.
        const columns = CellRange.swept(last.x, pos.x, swept_radius);
        const rows = CellRange.swept(last.z, pos.z, swept_radius);
        const version = next_version.fetchAdd(1, .monotonic);
        // Rays to a column share the same X bounds, and rays to a row share the same Z bounds.
        const column_blocks = &scratch_columns;
        const terrain_eye = area.groundMap().occludableEye(pos.x, pos.z);
        const scene = area.sight();
        const source_eye = if (terrain_eye) |height| arena.floor_y + height else scene.sightEye(pos);
        const geometry = scene.atEye(source_eye, .observer);
        for (columns.start..columns.end) |x| column_blocks[x] = geometry.sightBlocks(.x, pos.x, cellCenter(x));
        const night = self.reach < day_radius and radius == day_radius;
        var fires = FireLines{};
        if (night) fires.prepareColumns(columns, rows, scene, area.braziers());
        var mask: arena.SightBlocks = undefined;
        for (rows.start..rows.end) |z| {
            const world_z = cellCenter(z);
            const span_x = circleSpan(last, pos, world_z, swept_radius) orelse continue;
            const row_blocks = geometry.sightBlocks(.z, pos.z, world_z);
            if (night) fires.prepareRow(world_z, area.braziers());
            var changed = false;
            for (@max(columns.start, span_x.start)..@min(columns.end, span_x.end)) |x| {
                const pixel = &self.pixels[z * side + x];
                const previous: u32 = @bitCast(pixel.*);
                const point = V.init(cellCenter(x), 0, world_z);
                sight(pos, point, self.reach, .{ .geometry = &geometry, .column_blocks = &column_blocks[x], .row_blocks = &row_blocks, .mask = &mask, .terrain_eye = terrain_eye, .column = x, .fires = &fires }, area).record(pixel);
                changed = (@as(u32, @bitCast(pixel.*)) != previous) or changed;
            }
            if (changed) self.row_versions[z] = version;
        }
    }

    pub fn canSee(self: *const Vision, pos: V, target: V, area: *arena.Arena) bool {
        return self.visibility(pos, target, area) > 0;
    }

    pub fn revealAll(self: *Vision) void {
        self.everything = true;
        self.fillRows(0, side, .white);
    }

    pub fn visibility(self: *const Vision, pos: V, target: V, area: *arena.Arena) f32 {
        if (self.everything) return 1;
        if (pixelIndex(target) == null) return 0;
        return @as(f32, @floatFromInt(sight(pos, target, self.reach, null, area).object)) / 255;
    }

    pub fn groundVisibility(self: *const Vision, target: V) f32 {
        if (self.everything) return 1;
        const i = pixelIndex(target) orelse return 0;
        return @as(f32, @floatFromInt(@field(self.pixels[i], ground_channels.live))) / 255;
    }
};

test "changed fog rows follow copied games, resets and alternating captures" {
    const area = try arena.testArena();
    defer area.destroy();
    var fog = Vision{};
    var uploaded = fog.row_versions;
    try std.testing.expect(changedRows(&uploaded, &fog.row_versions) == null);
    fog.reveal(V.init(0, 0, 0), area);
    const initial = changedRows(&uploaded, &fog.row_versions).?;
    try std.testing.expect(initial.first > 0 and initial.end < side);
    uploaded = fog.row_versions;
    fog.reveal(V.init(0, 0, 0), area);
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

test "a cliff shadow fades in and out and finishes while the observer stands still" {
    var fog = Vision{};
    const fade = try std.testing.allocator.create(TerrainFade);
    defer std.testing.allocator.destroy(fade);
    fade.* = .{};
    const mid = side / 2;
    const p = V.init(cellCenter(mid), 0, cellCenter(mid));
    _ = fade.update(&fog, 0, 1);
    fog.fillRows(mid, mid + 1, .white);
    _ = fade.update(&fog, 0.11, 1);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), fade.opacity(p), 0.01);
    _ = fade.update(&fog, 0.23, 1);
    try std.testing.expectEqual(@as(f32, 1), fade.opacity(p));
    fog.fillRows(mid, mid + 1, .blank);
    _ = fade.update(&fog, 0.34, 1);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), fade.opacity(p), 0.01);
    _ = fade.update(&fog, 0.46, 1);
    try std.testing.expectEqual(@as(f32, 0), fade.opacity(p));
    try std.testing.expect(fade.update(&fog, 0.47, 1) == null);
}

test "terrain fade updates isolated pixels through the last column" {
    var fog = Vision{};
    const fade = try std.testing.allocator.create(TerrainFade);
    defer std.testing.allocator.destroy(fade);
    fade.* = .{};
    _ = fade.update(&fog, 0, 1);
    const last = 2 * side - 1;
    fog.pixels[last] = .white;
    fog.row_versions[1] += 1;
    try std.testing.expect(fade.update(&fog, 0.0001, 1) == null);
    const changed = fade.update(&fog, 0.05, 1).?;
    try std.testing.expectEqual(PixelRect{ .x0 = (side - 1) / 64 * 64, .x1 = side, .y0 = 1, .y1 = 2 }, changed);
    try std.testing.expect(fade.pixels[last].r > 0 and fade.pixels[last].r < 255);
    try std.testing.expect(fade.update(&fog, 0.05, 1) == null);
    fog.pixels[last - 1] = .white;
    fog.row_versions[1] += 1;
    _ = fade.update(&fog, 0.05, 1);
    try std.testing.expectEqualSlices(rl.Color, fog.pixels[side .. 2 * side], fade.pixels[side .. 2 * side]);
    try std.testing.expect(fade.update(&fog, 0.1, 1) == null);
}

test "walking updates a bounded fog rectangle with the full source row stride" {
    const area = try arena.Arena.create();
    defer area.destroy();
    const maps = @import("world.zig");
    var map = try maps.loadBundled(maps.terrain_fixture);
    defer map.deinit();
    try area.load(&map);
    const sim = @import("game.zig");
    var g = sim.Game.fresh(area);
    g.clearFoes();
    const serial = area.groundMap().serial;
    var fade = TerrainFade{};
    g.vision.reveal(g.pos, area);
    _ = fade.update(&g.vision, g.time, serial);
    var uploaded = fade.pixels;
    var rows_total: usize = 0;
    var rects_total: usize = 0;
    for (0..24) |_| {
        for (0..2) |_| g.update(.{ .move = sim.v(1, 0, 0) }, area);
        g.vision.reveal(g.pos, area);
        const r = fade.update(&g.vision, g.time, serial) orelse continue;
        const height = r.y1 - r.y0;
        rows_total += height * side;
        rects_total += height * (r.x1 - r.x0);
        for (r.y0..r.y1) |y| {
            const left = y * side + r.x0;
            const right = y * side + r.x1;
            @memcpy(uploaded[left..right], fade.pixels[left..right]);
        }
    }
    try std.testing.expect(rects_total > 0 and rects_total < rows_total / 2);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&fade.pixels), std.mem.asBytes(&uploaded));
}

test "sight reveals the first pillar, hides ground behind it, and remembers exploration until reset" {
    const area = try arena.testArena();
    defer area.destroy();
    var fog = Vision{};
    const gate = area.gates()[0];
    const near = V.init(gate.x + arena.pillar_x, 0, gate.z + 1.5);
    const behind = V.init(gate.x + arena.pillar_x, 0, gate.z - 0.65);
    const post = V.init(gate.x + arena.pillar_x, 0, gate.z);
    fog.reveal(near, area);
    try std.testing.expect(fog.canSee(near, post, area) and !fog.canSee(near, behind, area));
    const i = pixelIndex(behind).?;
    try std.testing.expectEqual(@as(u8, 0), fog.pixels[i].r);
    const around = V.init(gate.x, 0, gate.z - 0.55);
    fog.reveal(around, area);
    try std.testing.expect(fog.canSee(around, behind, area));
    const remembered = fog.pixels[i].r;
    try std.testing.expect(remembered > 0);
    fog.reveal(near, area);
    try std.testing.expectEqual(remembered, fog.pixels[i].r);
    try std.testing.expect(!fog.canSee(near, behind, area));
    fog = .{};
    fog.reveal(near, area);
    try std.testing.expectEqual(@as(u8, 0), fog.pixels[i].r);
}

test "cliff visibility tapers across the lip while elevated targets stay hidden" {
    const area = try arena.testArena();
    defer area.destroy();
    const maps = @import("world.zig");
    var w = maps.World{};
    for (0..terrain.side) |j| @memset(terrain.row(&w.terrain.levels, j)[terrain.side / 2 ..], 1);
    try area.loadEditor(&w);
    const origin = V.init(-1, 0, 0.25);
    var fog = Vision{};
    fog.reveal(origin, area);
    var previous: u8 = 255;
    for (0..4) |i| {
        const p = V.init((@as(f32, @floatFromInt(i)) + 0.5) * cell_size, terrain.step, 0.25);
        const light = fog.pixels[pixelIndex(p).?].g;
        try std.testing.expect(light > 0 and light < previous);
        try std.testing.expect(!fog.canSee(origin, p, area));
        previous = light;
    }
}

test "an angled cliff shadow keeps its coverage along the ray beyond the bank" {
    const area = try arena.testArena();
    defer area.destroy();
    const maps = @import("world.zig");
    var w = maps.World{};
    for (0..3) |j| for (0..3) |i| {
        w.terrain.levels[terrain.index(terrain.side / 2 + i, terrain.side / 2 + j)] = 1;
    };
    try area.loadEditor(&w);
    const origin = V.init(-2, 0, -1);
    const height = area.groundMap().eye(origin.x, origin.z);
    var partial: usize = 0;
    for (0..300) |i| {
        const angle = 0.4 + @as(f32, @floatFromInt(i)) * 0.002;
        const direction = V.init(@cos(angle), 0, @sin(angle));
        const near = terrainCoverage(origin, origin.add(direction.scale(5)), height, area);
        const far = terrainCoverage(origin, origin.add(direction.scale(8)), height, area);
        try std.testing.expectApproxEqAbs(near, far, 0.001);
        if (near > 0.05 and near < 0.95) partial += 1;
    }
    try std.testing.expect(partial >= 8);
}

test "terrain screens targets on the inclusive maximum floor edge" {
    const area = try arena.testArena();
    defer area.destroy();
    const maps = @import("world.zig");
    var w = maps.World{ .floor_w = maps.max_floor, .floor_d = maps.max_floor };
    defer w.deinit();
    const h = w.halfX();
    w.terrain.levels[terrain.cellAt(h - terrain.cell / 2, 0.25).?] = 1;
    try area.loadEditor(&w);
    const fog = Vision{};
    const origin = V.init(h - 2, 0, 0.25);
    try std.testing.expect(!fog.canSee(origin, V.init(h, terrain.step, 0.25), area));
    try std.testing.expect(fog.canSee(V.init(h - 2, 0, 2), V.init(h, 0, 2), area));
}

test "the sight pool widens from the lantern at dusk to its peak at noon" {
    try std.testing.expectEqual(lantern_radius, sightReach(midnight));
    try std.testing.expectEqual(day_radius, sightReach(noon));
    var previous = sightReach(0);
    for (1..26) |i| {
        const reach = sightReach(@as(f32, @floatFromInt(i)) / 100);
        try std.testing.expect(reach > previous);
        previous = reach;
    }
}

test "night lantern and brazier pools reveal a smaller area while daylight exploration persists" {
    const area = try arena.testArena();
    defer area.destroy();
    var fog = Vision{};
    const origin = V.init(0, 0, -0.8);
    const far = V.init(0, 0, 6);
    fog.setPhase(noon, null);
    fog.reveal(origin, area);
    try std.testing.expect(fog.canSee(origin, far, area));
    const i = pixelIndex(far).?;
    const explored = fog.pixels[i].r;
    fog.setPhase(midnight, 1.0 / 60.0);
    try std.testing.expect(fog.reach < day_radius and fog.reach > lantern_radius);
    fog.setPhase(midnight, null);
    fog.reveal(origin, area);
    try std.testing.expect(fog.canSee(origin, V.init(5.2, 0, -0.8), area) and !fog.canSee(origin, far, area));
    try std.testing.expect(fog.canSee(origin, area.braziers()[0].pos, area));
    try std.testing.expectEqual(explored, fog.pixels[i].r);
    try std.testing.expectEqual(@as(u8, 0), fog.pixels[i].g);
}

test "slow movement changes visibility within a single map cell" {
    const area = try arena.testArena();
    defer area.destroy();
    var fog = Vision{};
    const target = V.init(8.4, 0, 0);
    const i = pixelIndex(target).?;
    fog.reveal(V.init(0.01, 0, 0), area);
    const first = fog.pixels[i].g;
    fog.reveal(V.init(0.09, 0, 0), area);
    try std.testing.expect(first > 0 and fog.pixels[i].g > first and fog.pixels[i].g < 255);
}

test "a brazier outside the revealed rows or columns prepares no sight masks" {
    const area = try arena.testArena();
    defer area.destroy();
    const brazier = area.braziers()[0];
    const fire = brazier.pos;
    const col = CellRange.cover(fire.x, fire.x);
    const row = CellRange.cover(fire.z, fire.z);
    const far = CellRange.cover(fire_reach + @max(fire.x, fire.z) + 1, fire_reach + @max(fire.x, fire.z) + 2);
    var lines = FireLines{};
    for ([_]CellRange{ col, far, col }, [_]CellRange{ far, row, row }, [_]bool{ false, false, true }) |cols, rows, active| {
        lines.prepareColumns(cols, rows, area.sight(), &.{brazier});
        lines.prepareRow(fire.z, &.{brazier});
        try std.testing.expectEqual(active, lines.first_column[0] < lines.end_column[0]);
        try std.testing.expectEqual(active, lines.row[0] != null);
    }
}

test "night brazier pools revealed with per-column masks match the unmasked sight lines" {
    const area = try arena.testArena();
    defer area.destroy();
    var fog = Vision{};
    fog.setPhase(midnight, null);
    var reference: Pixels = @splat(.blank);
    var lit: usize = 0;
    for (area.braziers()) |brazier| {
        const fire = brazier.pos;
        const pos = V.init(fire.x + 4.5, 0, fire.z + 1);
        fog.reveal(pos, area);
        for (&reference, 0..) |*pixel, i| {
            const at = V.init(cellCenter(i % side), 0, cellCenter(i / side));
            if (calc.distSquaredXZ(fire, at) < fire_reach * fire_reach and calc.distSquaredXZ(pos, at) > fog.reach * fog.reach) lit += @intFromBool(sight(pos, at, fog.reach, null, area).ground > 0);
            sight(pos, at, fog.reach, null, area).record(pixel);
        }
        try std.testing.expectEqualSlices(u8, std.mem.asBytes(&reference), std.mem.asBytes(&fog.pixels));
    }
    try std.testing.expect(lit > 0);
}

test "a dark point between night lights needs no cliff rays" {
    const area = try arena.Arena.create();
    defer area.destroy();
    var w = @import("world.zig").World{};
    defer w.deinit();
    w.terrain.levels[terrain.cellAt(0.25, 3.25).?] = 2;
    _ = try w.add(.{ .kind = .brazier, .x = 10, .z = 0 });
    try area.loadEditor(&w);
    const origin = V.init(0, 0, 0);
    try std.testing.expect(area.groundMap().occludableEye(0, 0) != null);
    const cached_map = overlooked_map;
    try std.testing.expectEqual(Sight{}, sight(origin, V.init(6, 0, 6), lantern_radius, null, area));
    try std.testing.expectEqual(cached_map, overlooked_map);
    try std.testing.expect(sight(origin, V.init(9, 0, 0), lantern_radius, null, area).ground > 0);
    try std.testing.expectEqual(area.groundMap().serial, overlooked_map);
}

test "bounded fog updates match the whole grid across teleports, map edges and light changes" {
    const area = try arena.testArena();
    defer area.destroy();
    var fog = Vision{};
    var reference: Pixels = @splat(.blank);
    const steps = [_]struct { pos: V, phase: f32 }{
        .{ .pos = V.init(-26.5, 0, 0), .phase = noon },
        .{ .pos = V.init(-26.475, 0, 0.25), .phase = noon },
        .{ .pos = V.init(26.5, 0, 0), .phase = midnight },
        .{ .pos = area.braziers()[0].pos, .phase = midnight },
        .{ .pos = V.init(26.5, 0, 0), .phase = midnight },
        .{ .pos = V.init(26.5, 0, 0), .phase = noon },
        .{ .pos = V.init(0, 0, 26.5), .phase = noon },
        .{ .pos = V.init(0, 0, -26.5), .phase = midnight },
    };
    for (steps) |step| {
        fog.setPhase(step.phase, null);
        fog.reveal(step.pos, area);
        for (&reference, 0..) |*pixel, i| {
            sight(step.pos, V.init(cellCenter(i % side), 0, cellCenter(i / side)), fog.reach, null, area).record(pixel);
        }
        try std.testing.expectEqualSlices(u8, std.mem.asBytes(&reference), std.mem.asBytes(&fog.pixels));
    }
}

test "elevated sight meets upper wall courses and gate lintels at the source eye" {
    const area = try arena.Arena.create();
    defer area.destroy();
    var w = @import("world.zig").World{};
    defer w.deinit();
    _ = try w.add(.{ .kind = .wall, .x = 0, .z = 0, .shape = .{ .w = 2, .d = 0.45, .top = 5 } });
    _ = try w.add(.{ .kind = .gate, .x = 5, .z = 0 });
    var ledge = terrain.Window.around(2, -2.5, 5, 1).cells();
    while (ledge.next()) |c| w.terrain.levels[c] = 1;
    try area.loadEditor(&w);
    for ([_]f32{ -1.3, 1.8, 5 }, [_]bool{ false, true, false }) |x, clear| {
        const start = V.init(x, 0, -2);
        const target = V.init(x, 0, 2);
        try std.testing.expectEqual(clear, area.sight().sightTransmission(start, target).object > 0.5);
        var fog = Vision{};
        fog.reveal(start, area);
        try std.testing.expectEqual(clear, @field(fog.pixels[pixelIndex(target).?], object_channels.live) > 127);
    }
    try std.testing.expectEqual(@as(f32, 1), area.sight().sightTransmission(V.init(5, 0, -1), V.init(5, 0, 2)).object);
}

test "clear local terrain agrees with every horizon ray despite a distant cliff" {
    const area = try arena.Arena.create();
    defer area.destroy();
    const extent = @import("world.zig").max_floor;
    var w = @import("world.zig").World{ .floor_w = extent, .floor_d = extent };
    defer w.deinit();
    w.terrain.levels[terrain.cellAt(0, 0).?] = 1;
    try area.loadEditor(&w);
    const origin = V.init(40, 0, 40);
    const target = origin.add(V.init(day_radius, 0, 0));
    const eye = area.groundMap().occludableEye(origin.x, origin.z).?;
    try std.testing.expectEqual(@as(f32, 1), terrainCoverage(origin, target, eye, area));
    try std.testing.expect(!nearby_cliffs);
    @memset(&cliff_ranges, -1);
    for (0..ray_count) |i| try std.testing.expectEqual(@as(f32, 1), sampleCliffRange(.{ origin.x, origin.z }, eye, @intCast(i), day_radius, area));
    w.terrain.levels[terrain.cellAt(target.x - terrain.cell / 2, target.z).?] = 1;
    try area.loadEditor(&w);
    _ = terrainCoverage(origin, target, eye, area);
    try std.testing.expect(nearby_cliffs);
}

test "alternating arenas at one generation invalidate cliff rays and terrain fades" {
    const flat = try arena.Arena.create();
    defer flat.destroy();
    const raised = try arena.Arena.create();
    defer raised.destroy();
    var w = @import("world.zig").World{};
    try flat.loadEditor(&w);
    for (0..terrain.side) |j| @memset(terrain.row(&w.terrain.levels, j)[terrain.side / 2 ..], 1);
    try raised.loadEditor(&w);
    try std.testing.expectEqual(flat.version(), raised.version());
    const origin = V.init(-1, 0, 0.25);
    const target = V.init(4, 0, 0.25);
    var fog = Vision{};
    var fade = TerrainFade{};
    for ([_]*arena.Arena{ flat, raised, flat }) |active| {
        const eye = active.groundMap().eye(origin.x, origin.z);
        try std.testing.expectEqual(@as(f32, if (active == flat) 1 else 0), terrainCoverage(origin, target, eye, active));
        try std.testing.expectEqual(PixelRect{ .y0 = 0, .y1 = side }, fade.update(&fog, 0, active.groundMap().serial).?);
        try std.testing.expect(fade.update(&fog, 0, active.groundMap().serial) == null);
    }
}
