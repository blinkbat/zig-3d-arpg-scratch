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

const CellRange = struct {
    start: usize,
    end: usize,

    fn swept(a: f32, b: f32) CellRange {
        const first = @floor((@min(a, b) - day_radius + span / 2) / cell_size);
        const last = @floor((@max(a, b) + day_radius + span / 2) / cell_size);
        return .{ .start = @intFromFloat(std.math.clamp(first, 0, side)), .end = @intFromFloat(std.math.clamp(last + 1, 0, side)) };
    }
};

fn cell(p: V) Cell {
    return .{ .x = @intFromFloat(@floor((p.x + span / 2) / cell_size)), .z = @intFromFloat(@floor((p.z + span / 2) / cell_size)) };
}

fn cellCenter(index: usize) f32 {
    return (@as(f32, @floatFromInt(index)) + 0.5) * cell_size - span / 2;
}

pub fn daylight(elevation: f32) f32 {
    return std.math.clamp(0.5 + elevation * 1.65, 0, 1);
}

fn falloff(distance: f32, reach: f32) f32 {
    const t = std.math.clamp((reach - distance) / (reach * falloff_fraction), 0, 1);
    return t * t * (3 - 2 * t);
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
    const distance = @sqrt(d2);
    const local = falloff(distance, reach);
    var ground_light = local;
    var object_light = local;
    if (local < 1 and reach < day_radius) {
        const limit = falloff(distance, day_radius);
        for (arena.braziers) |fire| {
            const fire_d2 = arena.distSquaredXZ(fire, at);
            if (fire_d2 >= fire_reach * fire_reach) continue;
            const power = limit * falloff(@sqrt(fire_d2), fire_reach);
            const lamp = arena.sightCoverage(fire, at);
            ground_light = @max(ground_light, power * lamp.ground);
            object_light = @max(object_light, power * lamp.object);
        }
    }
    if (object_light <= 0) return .{};
    const cover = if (candidates) |mask| arena.gridSightCoverage(origin, at, mask) else arena.sightCoverage(origin, at);
    return .{
        .ground = @intFromFloat(@round(255 * ground_light * cover.ground)),
        .object = @intFromFloat(@round(255 * object_light * cover.object)),
    };
}

pub const Vision = struct {
    pixels: Pixels = @splat(.blank),
    observer: ?V = null,
    reach: f32 = day_radius,
    revealed_reach: f32 = day_radius,

    pub fn setPhase(self: *Vision, phase: f32, dt: ?f32) void {
        const sun = daylight(@sin(phase * std.math.tau));
        const reach = std.math.lerp(lantern_radius, day_radius, sun * sun * (3 - 2 * sun));
        const next = if (dt) |elapsed| std.math.lerp(self.reach, reach, 1 - @exp(-5 * elapsed)) else reach;
        self.reach = if (@abs(next - reach) < 0.0001) reach else next;
    }

    pub fn reveal(self: *Vision, pos: V) void {
        const last = self.observer orelse pos;
        if (self.observer != null and last.x == pos.x and last.z == pos.z and self.revealed_reach == self.reach) return;
        self.observer = pos;
        self.revealed_reach = self.reach;
        // Only the previous and current sight footprints can change live visibility.
        const columns = CellRange.swept(last.x, pos.x);
        const rows = CellRange.swept(last.z, pos.z);
        // Rays to a column share the same X bounds, and rays to a row share the same Z bounds.
        var column_blocks: [side]arena.SightBlocks = undefined;
        for (columns.start..columns.end) |x| column_blocks[x] = arena.sightBlocks(.x, pos.x, cellCenter(x));
        for (rows.start..rows.end) |z| {
            const world_z = cellCenter(z);
            const row_blocks = arena.sightBlocks(.z, pos.z, world_z);
            for (columns.start..columns.end) |x| {
                const pixel = &self.pixels[z * side + x];
                const point = V.init(cellCenter(x), 0, world_z);
                sight(pos, point, self.reach, column_blocks[x].intersectWith(row_blocks)).record(pixel);
            }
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
