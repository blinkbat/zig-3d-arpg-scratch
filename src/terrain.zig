const std = @import("std");
const world = @import("world.zig");
const masonry = @import("masonry.zig");

pub const side = 128;
pub const count = side * side;
pub const cell: f32 = 0.5;
pub const half: f32 = cell * side / 2;
pub const step: f32 = 2.4;
// The tallest rise a walker takes in its stride; anything higher is a wall to climb.
pub const climb: f32 = 0.3;
pub const stride_reach: f32 = climb + 0.001;
pub const march_step: f32 = cell * 0.4;
pub const min_level: i8 = -4;
pub const max_level: i8 = 4;
pub const dry: i8 = std.math.minInt(i8);
pub const water_drop: f32 = 0.25;
pub const max_ramps = 64;
pub const max_ladders = 32;
pub const climb_speed: f32 = 1.7;
pub const gravity: f32 = 26;

// What grows on a cell's ground; the surface shader joins neighbouring cells' covers into ragged patches.
pub const Cover = enum(i8) {
    moss,
    loam,
    dirt,
    dark_dirt,
    light_grass,

    pub const base: Cover = .moss;
};

pub const Grid = struct {
    levels: [count]i8 = @splat(0),
    water: [count]i8 = @splat(dry),
    cover: [count]Cover = @splat(.base),

    pub const Layer = enum { levels, water, cover };

    pub fn get(g: *const Grid, layer: Layer, c: usize) i8 {
        return switch (layer) {
            .levels => g.levels[c],
            .water => g.water[c],
            .cover => @intFromEnum(g.cover[c]),
        };
    }

    pub fn set(g: *Grid, layer: Layer, c: usize, value: i8) void {
        switch (layer) {
            .levels => g.levels[c] = value,
            .water => g.water[c] = value,
            .cover => g.cover[c] = @enumFromInt(value),
        }
    }
};

pub fn levelRise(level: i8) f32 {
    return @as(f32, @floatFromInt(level)) * step;
}

pub fn waterRise(level: i8) f32 {
    return levelRise(level) - water_drop;
}

pub fn index(i: usize, j: usize) usize {
    return j * side + i;
}

pub fn firstCell(x: f32) f32 {
    return @floor(x / cell) + side / 2;
}

pub fn lastCell(x: f32) f32 {
    return @ceil(x / cell) - 1 + side / 2;
}

pub fn cellEdge(i: usize) f32 {
    return @as(f32, @floatFromInt(i)) * cell - half;
}

pub fn coord(x: f32) ?usize {
    const f = firstCell(x);
    if (!(f >= 0 and f < side)) return null;
    return @intFromFloat(f);
}

fn clampedCoord(x: f32) usize {
    return @intFromFloat(std.math.clamp(firstCell(x), 0, side - 1));
}

fn clampedLast(x: f32) usize {
    return @intFromFloat(std.math.clamp(lastCell(x), 0, side - 1));
}

pub fn cellAt(x: f32, z: f32) ?usize {
    return index(coord(x) orelse return null, coord(z) orelse return null);
}

fn floorCoord(x: f32, extent: f32) ?usize {
    if (x == extent) return @intFromFloat(lastCell(x));
    return coord(x);
}

pub fn floorCell(x: f32, z: f32, hx: f32, hz: f32) ?usize {
    return index(floorCoord(x, hx) orelse return null, floorCoord(z, hz) orelse return null);
}

pub fn center(c: usize) [2]f32 {
    return .{ (@as(f32, @floatFromInt(c % side)) + 0.5) * cell - half, (@as(f32, @floatFromInt(c / side)) + 0.5) * cell - half };
}

pub fn cornerOf(c: usize, n: usize) Point {
    return @as(Point, center(c)) + turnSign(n) * @as(Point, @splat(cell / 2));
}

fn turnSign(n: usize) Point {
    return .{ @floatFromInt(turns[n][0]), @floatFromInt(turns[n][1]) };
}

pub fn row(grid: anytype, j: usize) @TypeOf(grid[0..side]) {
    return grid[j * side ..][0..side];
}

pub const Axis = enum {
    x,
    z,

    pub fn nearest(dx: f32, dz: f32) Axis {
        return if (@abs(dx) >= @abs(dz)) .x else .z;
    }
};

// A ramp covers the cells whose centres fall inside its footprint and climbs along the grid axis nearest
// its run, from the ground just past one end to the ground just past the other.
pub const Ramp = struct {
    box: masonry.Block,
    axis: Axis,
    lo: f32,
    hi: f32,
    from: f32,
    to: f32,

    pub fn of(grid: *const Grid, p: world.Placement) ?Ramp {
        const box = masonry.Block{ .x = p.x, .z = p.z, .w = p.shape.w, .d = p.shape.d, .top = 0, .turn = .of(p.yaw) };
        const run = box.turn.apply(1, 0);
        var r = Ramp{ .box = box, .axis = .nearest(run.x, run.y), .lo = std.math.inf(f32), .hi = -std.math.inf(f32), .from = 0, .to = 0 };
        var it = r.cells();
        while (it.next()) |c| {
            const s = r.along(center(c));
            r.lo = @min(r.lo, s - cell / 2);
            r.hi = @max(r.hi, s + cell / 2);
        }
        if (r.hi < r.lo) return null;
        const across = if (r.axis == .x) p.z else p.x;
        r.from = gridRise(grid, r.point(r.lo - cell / 2, across));
        r.to = gridRise(grid, r.point(r.hi + cell / 2, across));
        return r;
    }

    fn along(r: Ramp, at: [2]f32) f32 {
        return if (r.axis == .x) at[0] else at[1];
    }

    fn point(r: Ramp, along_axis: f32, across: f32) [2]f32 {
        return if (r.axis == .x) .{ along_axis, across } else .{ across, along_axis };
    }

    pub fn covers(r: Ramp, c: usize) bool {
        const m = center(c);
        return r.box.contains(m[0], m[1]);
    }

    pub fn slope(r: Ramp) f32 {
        return (r.to - r.from) / (r.hi - r.lo);
    }

    pub fn rise(r: Ramp, at: [2]f32) f32 {
        return std.math.lerp(r.from, r.to, std.math.clamp((r.along(at) - r.lo) / (r.hi - r.lo), 0, 1));
    }

    pub fn cells(r: Ramp) Cells {
        const win = Window.around(r.box.x, r.box.z, r.box.extentX(), r.box.extentZ());
        return .{ .ramp = r, .win = win, .i = win.i0, .j = win.j0 };
    }

    pub const Cells = struct {
        ramp: Ramp,
        win: Window,
        i: usize,
        j: usize,

        pub fn next(it: *Cells) ?usize {
            while (it.j <= it.win.j1) {
                const c = index(it.i, it.j);
                if (it.i == it.win.i1) {
                    it.i = it.win.i0;
                    it.j += 1;
                } else it.i += 1;
                if (it.ramp.covers(c)) return c;
            }
            return null;
        }
    };
};

// The clamped, inclusive block of cells under a box of half extents (rx, rz).
pub const Window = struct {
    i0: usize,
    i1: usize,
    j0: usize,
    j1: usize,

    pub fn around(x: f32, z: f32, rx: f32, rz: f32) Window {
        return .{ .i0 = clampedCoord(x - rx), .i1 = clampedCoord(x + rx), .j0 = clampedCoord(z - rz), .j1 = clampedCoord(z + rz) };
    }

    // The cells a floor of half extents `hx` by `hz` covers, without the row past an edge on a cell boundary.
    pub fn floor(hx: f32, hz: f32) Window {
        return .{ .i0 = clampedCoord(-hx), .i1 = clampedLast(hx), .j0 = clampedCoord(-hz), .j1 = clampedLast(hz) };
    }
};

fn gridRise(grid: *const Grid, at: [2]f32) f32 {
    return levelRise(grid.levels[cellAt(at[0], at[1]) orelse return 0]);
}

pub fn neighbor(c: usize, di: isize, dj: isize) ?usize {
    const i = @as(isize, @intCast(c % side)) + di;
    const j = @as(isize, @intCast(c / side)) + dj;
    if (i < 0 or j < 0 or i >= side or j >= side) return null;
    return index(@intCast(i), @intCast(j));
}

pub const grid_steps = [_][2]isize{ .{ 1, 0 }, .{ -1, 0 }, .{ 0, 1 }, .{ 0, -1 } };

// The ladder snaps to the cell edge it faces: its foot cell holds (x, z) and its top is the neighbour it faces.
fn ladderCells(p: world.Placement, hx: f32, hz: f32) ?struct { foot: usize, top: usize, dx: f32, dz: f32 } {
    const foot = floorCell(p.x, p.z, hx, hz) orelse return null;
    const f = masonry.Turn.of(p.yaw).forward();
    const dx: f32, const dz: f32 = switch (Axis.nearest(f.x, f.y)) {
        .x => .{ std.math.sign(f.x), 0 },
        .z => .{ 0, std.math.sign(f.y) },
    };
    const top = neighbor(foot, @intFromFloat(dx), @intFromFloat(dz)) orelse return null;
    return .{ .foot = foot, .top = top, .dx = dx, .dz = dz };
}

// The yaw that faces the steepest rise beside (x, z), for ladders, or null on open ground.
pub fn facingUp(g: *const Ground, x: f32, z: f32) ?f32 {
    const here = floorCell(x, z, g.hx, g.hz) orelse return null;
    const m = center(here);
    var best: ?f32 = null;
    var score: f32 = climb;
    for (grid_steps) |step_ij| {
        const n = neighbor(here, step_ij[0], step_ij[1]) orelse continue;
        const d = [2]f32{ @floatFromInt(step_ij[0]), @floatFromInt(step_ij[1]) };
        const lift = g.cells[n].y - g.cells[here].y;
        // Nearer edges win ties, so the ladder faces the wall under the cursor.
        const near = 0.01 * ((x - m[0]) * d[0] + (z - m[1]) * d[1]);
        if (lift + near > score) {
            score = lift + near;
            best = masonry.Turn.yawFacing(d[0], d[1]);
        }
    }
    return best;
}

// The yaw whose run crosses the level change nearest (x, z), for ramps, or null on open ground.
pub fn rampYaw(g: *const Ground, x: f32, z: f32, reach: f32) ?f32 {
    const along_x = @abs(g.rise(x + reach, z) - g.rise(x - reach, z));
    const along_z = @abs(g.rise(x, z + reach) - g.rise(x, z - reach));
    if (@max(along_x, along_z) <= climb) return null;
    return if (along_x >= along_z) 0 else 90;
}

pub const Cell = struct {
    y: f32 = 0,
    gx: f32 = 0,
    gz: f32 = 0,
    water: f32 = -std.math.inf(f32),
    wet: bool = false,
    cover: Cover = .base,

    pub fn at(k: Cell, c: usize, x: f32, z: f32) f32 {
        const m = center(c);
        return k.y + k.gx * (x - m[0]) + k.gz * (z - m[1]);
    }

    pub fn sloped(k: Cell) bool {
        return k.gx != 0 or k.gz != 0;
    }

    pub fn low(k: Cell) f32 {
        return k.y - k.slopeRise(cell / 2);
    }

    fn slopeRise(k: Cell, reach: f32) f32 {
        return (@abs(k.gx) + @abs(k.gz)) * reach;
    }

    fn upperBound(k: Cell) f32 {
        return k.y + k.slopeRise(cell / 2);
    }
};

pub fn onFloor(c: usize, hx: f32, hz: f32) bool {
    const m = center(c);
    return @abs(m[0]) < hx and @abs(m[1]) < hz;
}

// The cells 4-connected to a start cell through those it takes, and whether water at `surface` there runs off:
// over the floor's edge, or into a neighbour it does not take whose ground lies below the surface.
const Spread = struct {
    seen: [count]bool,
    cells: [count]u16,
    len: usize,
    leaked: bool,

    fn run(s: *Spread, g: *const Ground, from: usize, surface: f32, only_body: bool) void {
        s.seen = @splat(false);
        s.seen[from] = true;
        s.cells[0] = @intCast(from);
        s.len = 1;
        s.leaked = false;
        var head: usize = 0;
        while (head < s.len) : (head += 1) {
            const c = s.cells[head];
            if (!onFloor(c, g.hx - cell / 2, g.hz - cell / 2)) s.leaked = true;
            for (grid_steps) |d| {
                const m = neighbor(c, d[0], d[1]) orelse {
                    s.leaked = true;
                    continue;
                };
                if (s.seen[m]) continue;
                const k = g.cells[m];
                const under = k.low() < surface;
                if (if (only_body) k.wet and k.water == surface else under) {
                    s.seen[m] = true;
                    s.cells[s.len] = @intCast(m);
                    s.len += 1;
                } else if (under) s.leaked = true;
            }
        }
    }

    fn body(s: *const Spread) []const u16 {
        return s.cells[0..s.len];
    }
};

pub const Ladder = struct {
    // The midpoint of the cell edge it leans on, and the unit direction into the wall.
    x: f32,
    z: f32,
    dx: f32,
    dz: f32,
    low: f32,
    high: f32,
    foot: u16,
    top: u16,

    pub fn usable(l: Ladder) bool {
        return l.high - l.low > climb;
    }

    pub fn back(l: Ladder, distance: f32) [2]f32 {
        return .{ l.x - l.dx * distance, l.z - l.dz * distance };
    }
};

pub const Rect = struct { x0: f32, x1: f32, z0: f32, z1: f32 };

// Corners run clockwise in the x/z plane from the low-x, low-z corner.
pub const turns = [4][2]isize{ .{ -1, -1 }, .{ -1, 1 }, .{ 1, 1 }, .{ 1, -1 } };

pub const Point = @Vector(2, f32);
const Arm = enum(u8) { tight, long, diagonal };
const arms = @typeInfo(Arm).@"enum".fields.len;
const variations = 3;

fn profileIndex(x: Arm, z: Arm, variation: usize) usize {
    return @as(usize, @intFromEnum(x)) + arms * @as(usize, @intFromEnum(z)) + arms * arms * variation;
}

pub const Profile = struct {
    cut: Point,
    knee: Point,

    fn make(x: Arm, z: Arm, variation: usize) Profile {
        const bevel = [variations]f32{ 0.34, 0.39, 0.36 };
        const long = [variations]f32{ 0.72, 0.84, 0.78 };
        const diagonal = x == .diagonal or z == .diagonal;
        const short = if (diagonal) cell / 2 else cell * bevel[variation];
        const cut = Point{ if (x == .long) cell * long[variation] else short, if (z == .long) cell * long[variations - 1 - variation] else short };
        var knee = cut * @as(Point, @splat(0.5));
        const t = [variations]f32{ 0.44, 0.5, 0.56 };
        if (x == .diagonal) {
            knee[1] = cut[0] * t[variation];
            knee[0] = cut[0] - knee[1];
        } else if (z == .diagonal) {
            knee[0] = cut[1] * t[variation];
            knee[1] = cut[1] - knee[0];
        }
        return .{ .cut = cut, .knee = knee };
    }

    fn clipped(p: Profile, q: Point) bool {
        return cross(p.knee - Point{ p.cut[0], 0 }, q - Point{ p.cut[0], 0 }) > 0 or
            cross(Point{ 0, p.cut[1] } - p.knee, q - p.knee) > 0;
    }
};

fn cross(a: Point, b: Point) f32 {
    return a[0] * b[1] - a[1] * b[0];
}

pub const profiles = blk: {
    var table: [arms * arms * variations]Profile = undefined;
    for (std.enums.values(Arm)) |x| for (std.enums.values(Arm)) |z| for (0..variations) |variation| {
        table[profileIndex(x, z, variation)] = Profile.make(x, z, variation);
    };
    break :blk table;
};

pub const corner_bits = @bitSizeOf(std.math.IntFittingRange(0, profiles.len));
pub const corner_mask = (1 << corner_bits) - 1;

pub const Bend = struct {
    corner: Point,
    sign: Point,
    profile: Profile,
    outside: usize,

    pub fn points(b: Bend, n: usize) [3]Point {
        const x = b.corner - b.sign * Point{ b.profile.cut[0], 0 };
        const z = b.corner - b.sign * Point{ 0, b.profile.cut[1] };
        return .{ if (n % 2 == 0) x else z, b.corner - b.sign * b.profile.knee, if (n % 2 == 0) z else x };
    }
};
var builds = std.atomic.Value(u64).init(0);

pub const Ground = struct {
    cells: [count]Cell,
    corners: [count]u32,
    ladders: std.BoundedArray(Ladder, max_ladders),
    flat: bool,
    lowest: f32,
    highest: f32,
    hx: f32,
    hz: f32,
    // Unique to each build, so a cache of anything drawn from a ground can tell when it is stale.
    serial: u64,

    pub fn build(g: *Ground, w: *const world.World) void {
        const grid = &w.terrain;
        g.serial = builds.fetchAdd(1, .monotonic) + 1;
        g.ladders = .{};
        g.hx = w.halfX();
        g.hz = w.halfZ();
        for (&g.cells, grid.levels, grid.water, grid.cover) |*k, level, water, cover| {
            k.* = .{ .y = levelRise(level), .water = if (water == dry) -std.math.inf(f32) else waterRise(water), .cover = cover };
        }
        for (w.placements.items) |p| {
            if (p.kind != .ramp) continue;
            const r = Ramp.of(grid, p) orelse continue;
            var it = r.cells();
            while (it.next()) |c| {
                const k = &g.cells[c];
                k.y = r.rise(center(c));
                k.gx = if (r.axis == .x) r.slope() else 0;
                k.gz = if (r.axis == .z) r.slope() else 0;
            }
        }
        for (&g.cells) |*k| k.wet = k.water > k.low();
        g.drainLeaks();
        g.flat = true;
        g.lowest = 0;
        g.highest = 0;
        for (&g.cells) |*k| {
            if (k.y != 0 or k.sloped() or k.wet) g.flat = false;
            g.lowest = @min(g.lowest, k.low());
            g.highest = @max(g.highest, k.upperBound());
        }
        for (w.placements.items) |p| {
            if (p.kind != .ladder) continue;
            const site = ladderCells(p, g.hx, g.hz) orelse continue;
            const m = center(site.foot);
            g.ladders.append(.{
                .x = m[0] + site.dx * cell / 2,
                .z = m[1] + site.dz * cell / 2,
                .dx = site.dx,
                .dz = site.dz,
                .low = g.cells[site.foot].y,
                .high = g.cells[site.top].y,
                .foot = @intCast(site.foot),
                .top = @intCast(site.top),
            }) catch break;
        }
        g.buildCorners();
    }

    fn sameSurface(a: Cell, b: Cell) bool {
        return !a.sloped() and !b.sloped() and a.y == b.y and a.wet == b.wet and (!a.wet or a.water == b.water);
    }

    fn arm(g: *const Ground, c: usize, dx: isize, dz: isize, across_x: isize, across_z: isize, outer: Cell) Arm {
        const ahead = neighbor(c, dx, dz) orelse return .tight;
        const across = neighbor(ahead, across_x, across_z) orelse return .tight;
        if (!sameSurface(g.cells[c], g.cells[ahead])) return .tight;
        if (sameSurface(g.cells[c], g.cells[across])) return .diagonal;
        return if (sameSurface(outer, g.cells[across])) .long else .tight;
    }

    fn buildCorners(g: *Ground) void {
        @memset(&g.corners, 0);
        if (g.flat) return;
        for (1..side) |j| for (1..side) |i| {
            if (@abs(cellEdge(i)) + cell > g.hx or @abs(cellEdge(j)) + cell > g.hz) continue;
            const around = [4]usize{ index(i, j), index(i, j - 1), index(i - 1, j - 1), index(i - 1, j) };
            const first = g.cells[around[0]];
            if (sameSurface(first, g.cells[around[1]]) and sameSurface(first, g.cells[around[2]]) and sameSurface(first, g.cells[around[3]])) continue;
            for (g.ladders.constSlice()) |l| {
                if (std.mem.indexOfScalar(usize, &around, l.foot) != null or std.mem.indexOfScalar(usize, &around, l.top) != null) break;
            } else for (around, turns, 0..) |c, d, n| {
                const core = g.cells[c];
                const outer = g.cells[around[(n + 1) % 4]];
                const diagonal = g.cells[around[(n + 2) % 4]];
                if (core.sloped() or sameSurface(core, outer) or !sameSurface(outer, g.cells[around[(n + 3) % 4]])) continue;
                if (!sameSurface(outer, diagonal)) {
                    if (!sameSurface(core, diagonal)) continue;
                    if (if (core.wet != outer.wet) !core.wet else core.y < outer.y) continue;
                }
                const x_arm = g.arm(c, -d[0], 0, 0, d[1], outer);
                const z_arm = g.arm(c, 0, -d[1], d[0], 0, outer);
                const variation = ((i * 73) ^ (j * 151) ^ (i * j)) % variations;
                const code: u32 = @intCast(1 + profileIndex(x_arm, z_arm, variation));
                g.corners[c] |= code << @intCast(n * corner_bits);
            }
        };
    }

    pub fn bend(g: *const Ground, c: usize, n: usize) ?Bend {
        const code = (g.corners[c] >> @intCast(n * corner_bits)) & corner_mask;
        if (code == 0) return null;
        return .{ .corner = cornerOf(c, n), .sign = turnSign(n), .profile = profiles[code - 1], .outside = neighbor(c, turns[n][0], 0).? };
    }

    pub fn surfaceCell(g: *const Ground, x: f32, z: f32) ?usize {
        const c = floorCell(x, z, g.hx, g.hz) orelse return null;
        if (g.corners[c] != 0) for (0..4) |n| {
            const b = g.bend(c, n) orelse continue;
            if (b.profile.clipped((b.corner - Point{ x, z }) * b.sign)) return b.outside;
        };
        return c;
    }

    // Water stands only where ground holds it on every side; a body that runs off dries whole.
    fn drainLeaks(g: *Ground) void {
        var done: [count]bool = @splat(false);
        var s: Spread = undefined;
        for (0..count) |c| {
            const k = g.cells[c];
            if (done[c] or !k.wet) continue;
            s.run(g, c, k.water, true);
            for (s.body()) |b| {
                done[b] = true;
                if (s.leaked) {
                    g.cells[b].wet = false;
                    g.cells[b].water = -std.math.inf(f32);
                }
            }
        }
    }

    // Fills the basin under `at` to the highest level its rim holds; false when none holds.
    pub fn fill(g: *const Ground, grid: *Grid, at: usize) bool {
        return g.fillAbove(grid, at, g.cells[at].y);
    }

    pub fn fillAt(g: *const Ground, grid: *Grid, x: f32, z: f32) bool {
        const c = g.surfaceCell(x, z) orelse return false;
        return g.fillAbove(grid, c, g.cells[c].at(c, x, z));
    }

    fn fillAbove(g: *const Ground, grid: *Grid, at: usize, height: f32) bool {
        var s: Spread = undefined;
        var best: ?i8 = null;
        var level = min_level;
        while (level <= max_level) : (level += 1) {
            const surface = waterRise(level);
            if (height >= surface) continue;
            s.run(g, at, surface, false);
            if (s.leaked) break;
            best = level;
        }
        const brim = best orelse return false;
        s.run(g, at, waterRise(brim), false);
        for (s.body()) |c| grid.water[c] = brim;
        return true;
    }

    pub fn drain(g: *const Ground, grid: *Grid, at: usize) bool {
        const k = g.cells[at];
        if (!k.wet) return false;
        var s: Spread = undefined;
        s.run(g, at, k.water, true);
        for (s.body()) |c| grid.water[c] = dry;
        return true;
    }

    const Sample = struct { k: Cell, y: f32 };

    fn sample(g: *const Ground, x: f32, z: f32) ?Sample {
        if (g.flat) return null;
        const c = g.surfaceCell(x, z) orelse return null;
        const k = g.cells[c];
        return .{ .k = k, .y = k.at(c, x, z) };
    }

    pub fn rise(g: *const Ground, x: f32, z: f32) f32 {
        return (g.sample(x, z) orelse return 0).y;
    }

    pub fn top(g: *const Ground, x: f32, z: f32) f32 {
        const s = g.sample(x, z) orelse return 0;
        return if (s.k.wet) @max(s.y, s.k.water) else s.y;
    }

    pub fn wet(g: *const Ground, x: f32, z: f32) bool {
        const s = g.sample(x, z) orelse return false;
        return s.k.wet and s.y < s.k.water;
    }

    // Its lift carries the ground under it, so geometry, gameplay and the editor all stand it there.
    pub fn seat(g: *const Ground, p: world.Placement) world.Placement {
        var out = p;
        out.lift += g.rise(p.x, p.z);
        return out;
    }

    fn clippedCell(k: Cell, c: usize, height: f32, comptime below: bool) ?Rect {
        const m = center(c);
        var r = Rect{ .x0 = m[0] - cell / 2, .x1 = m[0] + cell / 2, .z0 = m[1] - cell / 2, .z1 = m[1] + cell / 2 };
        if (!k.sloped()) return if (if (below) k.y < height else k.y > height) r else null;
        if (k.gx != 0) {
            const cut = m[0] + (height - k.y) / k.gx;
            if ((k.gx > 0) != below) r.x0 = @max(r.x0, cut) else r.x1 = @min(r.x1, cut);
        } else {
            const cut = m[1] + (height - k.y) / k.gz;
            if ((k.gz > 0) != below) r.z0 = @max(r.z0, cut) else r.z1 = @min(r.z1, cut);
        }
        return if (r.x0 < r.x1 and r.z0 < r.z1) r else null;
    }

    pub fn push(g: *const Ground, x: *f32, z: *f32, radius: f32, above: f32) bool {
        if (g.flat) return true;
        for (0..3) |_| {
            var touched = false;
            const win = Window.around(x.*, z.*, radius, radius);
            for (win.j0..win.j1 + 1) |j| for (win.i0..win.i1 + 1) |i| {
                if (g.contact(index(i, j), x, z, radius, above)) touched = true;
            };
            if (!touched) return true;
        }
        return false;
    }

    pub fn clear(g: *const Ground, x: f32, z: f32, radius: f32, above: f32) bool {
        if (g.flat) return true;
        const win = Window.around(x, z, radius, radius);
        for (win.j0..win.j1 + 1) |j| for (win.i0..win.i1 + 1) |i| {
            var px = x;
            var pz = z;
            if (g.contact(index(i, j), &px, &pz, radius, above)) return false;
        };
        return true;
    }

    fn contact(g: *const Ground, c: usize, x: *f32, z: *f32, radius: f32, above: f32) bool {
        const k = g.cells[c];
        if (k.wet and k.sloped()) {
            if (clippedCell(k, c, k.water, true)) |flooded| {
                if (pushOut(x, z, radius, flooded)) return true;
            }
        }
        const limit = if (k.wet and !k.sloped()) -std.math.inf(f32) else above;
        const rect = clippedCell(k, c, limit, false);
        if (g.corners[c] == 0) return pushOut(x, z, radius, rect orelse return false);
        var rim: std.BoundedArray(Point, 12) = .{};
        for (0..turns.len) |n| {
            if (g.bend(c, n)) |b| {
                const outer = g.cells[b.outside];
                if ((rect != null) != (outer.wet or outer.y > above)) {
                    const p = b.points(n);
                    if (rect != null) rim.appendSliceAssumeCapacity(&p) else if (polygonContact(x, z, radius, &.{ b.corner, p[2], p[1], p[0] })) return true;
                    continue;
                }
            }
            rim.appendAssumeCapacity(cornerOf(c, n));
        }
        return rect != null and polygonContact(x, z, radius, rim.constSlice());
    }

    // High ground hides itself and what lies past it: nothing on the line from `from` to `to` may stand
    // more than a stride above the ground under `from`.
    pub fn overlooks(g: *const Ground, from: [2]f32, to: [2]f32) bool {
        const height = g.occludableEye(from[0], from[1]) orelse return true;
        return g.clearAtHeight(from, to, height);
    }

    // Whether ground in cell `c` stands more than a stride above or below `height`.
    pub fn departs(g: *const Ground, c: usize, height: f32) bool {
        const k = g.cells[c];
        return k.low() < height - stride_reach or k.upperBound() > height + stride_reach;
    }

    pub fn clearAtHeight(g: *const Ground, from: [2]f32, to: [2]f32, height: f32) bool {
        var line = March.init(from, to);
        while (line.next()) |p| if (g.rise(p[0], p[1]) > height) return false;
        return true;
    }

    pub fn eye(g: *const Ground, x: f32, z: f32) f32 {
        return g.rise(x, z) + stride_reach;
    }

    pub fn occludableEye(g: *const Ground, x: f32, z: f32) ?f32 {
        const height = g.eye(x, z);
        return if (height < g.highest) height else null;
    }

    // A walker starting at `a.y` can follow the straight line to `b`: no rise past its stride and no water.
    pub fn direct(g: *const Ground, a: [3]f32, b: [2]f32) bool {
        if (g.flat) return true;
        var h = a[1];
        var line = March.init(.{ a[0], a[2] }, b);
        while (line.next()) |p| {
            const r: f32 = if (g.sample(p[0], p[1])) |s| height: {
                if (s.k.wet and s.y < s.k.water) return false;
                break :height s.y;
            } else 0;
            if (r > h + stride_reach) return false;
            h = r;
        }
        return true;
    }
};

// Samples a straight line every `march_step`, excluding its start and ending on `to`.
pub const March = struct {
    from: [2]f32,
    d: [2]f32,
    n: usize,
    k: usize = 0,

    pub fn init(from: [2]f32, to: [2]f32) March {
        const d = [2]f32{ to[0] - from[0], to[1] - from[1] };
        return .{ .from = from, .d = d, .n = @intFromFloat(@ceil(@sqrt(d[0] * d[0] + d[1] * d[1]) / march_step)) };
    }

    pub fn nextFraction(m: *March) ?f32 {
        if (m.k == m.n) return null;
        m.k += 1;
        return @as(f32, @floatFromInt(m.k)) / @as(f32, @floatFromInt(m.n));
    }

    pub fn next(m: *March) ?[2]f32 {
        const t = m.nextFraction() orelse return null;
        return .{ m.from[0] + m.d[0] * t, m.from[1] + m.d[1] * t };
    }
};

// Pushes a circle out of a polygon whose points run clockwise in the x/z plane, like `turns`.
pub fn polygonContact(x: *f32, z: *f32, radius: f32, points: []const Point) bool {
    const p = Point{ x.*, z.* };
    var nearest: f32 = std.math.inf(f32);
    var delta: Point = undefined;
    var outward: Point = undefined;
    var inside = false;
    var a = points[points.len - 1];
    for (points) |b| {
        const edge = b - a;
        const len2 = @reduce(.Add, edge * edge);
        if (len2 == 0) continue;
        const ap = p - a;
        if ((a[1] > z.*) != (b[1] > z.*) and x.* < a[0] + edge[0] * ap[1] / edge[1]) inside = !inside;
        const t = std.math.clamp(@reduce(.Add, ap * edge) / len2, 0, 1);
        const v = ap - edge * @as(Point, @splat(t));
        const d2 = @reduce(.Add, v * v);
        if (d2 < nearest) {
            nearest = d2;
            delta = v;
            outward = .{ -edge[1], edge[0] };
        }
        a = b;
    }
    if (!inside and nearest >= radius * radius) return false;
    const distance = @sqrt(nearest);
    const normal = if (distance > 0) delta / @as(Point, @splat(if (inside) -distance else distance)) else outward / @as(Point, @splat(@sqrt(@reduce(.Add, outward * outward))));
    const push = normal * @as(Point, @splat(if (inside) radius + distance else radius - distance));
    x.* += push[0];
    z.* += push[1];
    return true;
}

fn pushOut(x: *f32, z: *f32, radius: f32, r: Rect) bool {
    const qx = std.math.clamp(x.*, r.x0, r.x1);
    const qz = std.math.clamp(z.*, r.z0, r.z1);
    if (qx == x.* and qz == z.*) {
        const faces = [4]f32{ x.* - r.x0, r.x1 - x.*, z.* - r.z0, r.z1 - z.* };
        const i = std.mem.indexOfMin(f32, &faces);
        switch (i) {
            0 => x.* = r.x0 - radius,
            1 => x.* = r.x1 + radius,
            2 => z.* = r.z0 - radius,
            else => z.* = r.z1 + radius,
        }
        return true;
    }
    const ox = x.* - qx;
    const oz = z.* - qz;
    const d2 = ox * ox + oz * oz;
    if (d2 >= radius * radius) return false;
    const k = radius / @sqrt(d2);
    x.* = qx + ox * k;
    z.* = qz + oz * k;
    return true;
}

// Shortest walks to one goal cell over the floor: strides up to `climb`, any drop, and ladders for those
// that take them. `next` steps toward the goal and `via` names the ladder that step climbs.
// A search settles cells outward from the goal only as far as the queries so far have needed.
pub const Paths = struct {
    dist: [count]f32 = undefined,
    next: [count]u16 = undefined,
    via: [count]i8 = undefined,
    frontier: std.PriorityQueue(Item, void, Item.order) = .init(std.heap.page_allocator, {}),
    ground: *const Ground = undefined,
    ladders: bool = false,

    const Item = struct {
        c: u16,
        d: f32,

        fn order(_: void, a: Item, b: Item) std.math.Order {
            return std.math.order(a.d, b.d);
        }
    };

    fn open(g: *const Ground, c: usize) bool {
        return onFloor(c, g.hx, g.hz) and !g.cells[c].wet;
    }

    fn stride(g: *const Ground, a: usize, b: usize) bool {
        if (!open(g, b)) return false;
        const ma = center(a);
        const mb = center(b);
        const x = (ma[0] + mb[0]) / 2;
        const z = (ma[1] + mb[1]) / 2;
        return g.cells[b].at(b, x, z) <= g.cells[a].at(a, x, z) + stride_reach;
    }

    const grid_moves = 9;

    fn gridMove(k: usize) ?[2]isize {
        const di = @as(isize, @intCast(k % 3)) - 1;
        const dj = @as(isize, @intCast(k / 3)) - 1;
        return if (di == 0 and dj == 0) null else .{ di, dj };
    }

    fn rung(g: *const Ground, l: Ladder, c: usize) ?usize {
        if (!l.usable()) return null;
        const other = if (c == l.top) l.foot else if (c == l.foot) l.top else return null;
        return if (open(g, other)) other else null;
    }

    fn move(g: *const Ground, a: usize, di: isize, dj: isize) ?usize {
        const b = neighbor(a, di, dj) orelse return null;
        if (!stride(g, a, b)) return null;
        if (di != 0 and dj != 0) {
            if (move(g, a, di, 0) == null or move(g, a, 0, dj) == null) return null;
        }
        return b;
    }

    pub fn start(paths: *Paths, g: *const Ground, goal: usize, ladders: bool) void {
        paths.ground = g;
        paths.ladders = ladders;
        @memset(&paths.dist, std.math.inf(f32));
        @memset(&paths.via, -1);
        paths.dist[goal] = 0;
        paths.next[goal] = @intCast(goal);
        paths.frontier.clearRetainingCapacity();
        paths.frontier.add(.{ .c = @intCast(goal), .d = 0 }) catch {};
    }

    // Every cell is settled.
    pub fn build(paths: *Paths, g: *const Ground, goal: usize, ladders: bool) void {
        paths.start(g, goal, ladders);
        paths.settle(null);
    }

    // Settles `c` and every cell nearer the goal, so `dist`, `next` and `via` are final along its route.
    pub fn reach(paths: *Paths, c: usize) void {
        paths.settle(c);
    }

    fn settle(paths: *Paths, until: ?usize) void {
        const g = paths.ground;
        while (paths.frontier.peek()) |top| {
            if (until) |c| if (top.d >= paths.dist[c]) break;
            const item = paths.frontier.remove();
            const b: usize = item.c;
            if (item.d > paths.dist[b]) continue;
            for (0..grid_moves) |k| {
                const di, const dj = gridMove(k) orelse continue;
                const a = neighbor(b, di, dj) orelse continue;
                if (!open(g, a)) continue;
                if (move(g, a, -di, -dj) != b) continue;
                const cost: f32 = if (di != 0 and dj != 0) std.math.sqrt2 else 1;
                paths.relax(a, b, item.d + cost, -1);
            }
            if (!paths.ladders) continue;
            for (g.ladders.constSlice(), 0..) |l, n| {
                const a = rung(g, l, b) orelse continue;
                paths.relax(a, b, item.d + 2 + (l.high - l.low) / climb_speed, @intCast(n));
            }
        }
    }

    fn relax(paths: *Paths, a: usize, b: usize, d: f32, via: i8) void {
        if (d >= paths.dist[a]) return;
        paths.dist[a] = d;
        paths.next[a] = @intCast(b);
        paths.via[a] = via;
        paths.frontier.add(.{ .c = @intCast(a), .d = d }) catch {};
    }

    // After a `reach` that found no route the search has run dry, so these are all the cells that have none.
    pub fn stranded(paths: *const Paths) std.StaticBitSet(count) {
        var cells = std.StaticBitSet(count).initEmpty();
        for (paths.dist, 0..) |d, c| cells.setValue(c, std.math.isInf(d));
        return cells;
    }
};

// Regions of open cells that walk to one another both ways, over the same moves as `Paths`. A cell that
// has no route to one goal has none to any goal in that goal's region.
pub const Regions = struct {
    of: [count]u16 = undefined,
    rank: [count]u16 = undefined,
    low: [count]u16 = undefined,
    held: [count]u16 = undefined,
    calls: [count]Call = undefined,

    const Call = struct { c: u16, edge: u8 };
    pub const none = std.math.maxInt(u16);
    const grid_moves = Paths.grid_moves;

    fn edge(g: *const Ground, ladders: bool, a: usize, k: usize) ?usize {
        if (k < grid_moves) {
            const di, const dj = Paths.gridMove(k) orelse return null;
            return Paths.move(g, a, di, dj);
        }
        if (!ladders) return null;
        return Paths.rung(g, g.ladders.get(k - grid_moves), a);
    }

    // Tarjan's strongly connected components, iterative so the walk needs no call stack.
    pub fn build(r: *Regions, g: *const Ground, ladders: bool) void {
        @memset(&r.rank, 0);
        @memset(&r.of, none);
        const span = grid_moves + g.ladders.len;
        var next_rank: u16 = 1;
        var held: usize = 0;
        var regions: u16 = 0;
        for (0..count) |root| {
            if (r.rank[root] != 0 or !Paths.open(g, root)) continue;
            var top: usize = 0;
            r.enter(root, &next_rank, &held, &top);
            while (top > 0) {
                const call = &r.calls[top - 1];
                const a: usize = call.c;
                if (call.edge < span) {
                    const k = call.edge;
                    call.edge += 1;
                    const b = edge(g, ladders, a, k) orelse continue;
                    if (r.rank[b] == 0) {
                        r.enter(b, &next_rank, &held, &top);
                    } else if (r.of[b] == none) r.low[a] = @min(r.low[a], r.rank[b]);
                    continue;
                }
                top -= 1;
                if (top > 0) {
                    const parent = r.calls[top - 1].c;
                    r.low[parent] = @min(r.low[parent], r.low[a]);
                }
                if (r.low[a] != r.rank[a]) continue;
                while (true) {
                    held -= 1;
                    const m = r.held[held];
                    r.of[m] = regions;
                    if (m == a) break;
                }
                regions += 1;
            }
        }
    }

    fn enter(r: *Regions, c: usize, next_rank: *u16, held: *usize, top: *usize) void {
        r.rank[c] = next_rank.*;
        r.low[c] = next_rank.*;
        next_rank.* += 1;
        r.held[held.*] = @intCast(c);
        held.* += 1;
        r.calls[top.*] = .{ .c = @intCast(c), .edge = 0 };
        top.* += 1;
    }
};

const test_radius: f32 = 0.36;

fn testGround(w: *const world.World) *Ground {
    const g = std.testing.allocator.create(Ground) catch unreachable;
    g.build(w);
    return g;
}

fn paint(w: *world.World, x0: f32, x1: f32, z0: f32, z1: f32, level: i8) void {
    for (0..side) |j| for (0..side) |i| {
        const m = center(index(i, j));
        if (m[0] > x0 and m[0] < x1 and m[1] > z0 and m[1] < z1) w.terrain.levels[index(i, j)] = level;
    };
}

test "placements at each floor boundary stand on its visible terrain" {
    try std.testing.expectEqual(side - 1, coord(std.math.nextAfter(f32, half, 0)).?);
    try std.testing.expectEqual(side / 2 + 1, floorCoord(std.math.nextAfter(f32, cell, half), std.math.nextAfter(f32, cell, half)).?);
    for ([_]f32{ 8, 8.25, world.max_floor }) |extent| {
        var w = world.World{ .floor_w = extent, .floor_d = extent };
        const h = extent / 2;
        for ([_]f32{ -h, h }) |x| for ([_]f32{ -h, h }) |z| {
            const inside = cellAt(x - std.math.sign(x) * 0.01, z - std.math.sign(z) * 0.01).?;
            w.terrain.levels[inside] = 1;
        };
        const g = testGround(&w);
        defer std.testing.allocator.destroy(g);
        for ([_]f32{ -h, h }) |x| for ([_]f32{ -h, h }) |z| {
            try std.testing.expectEqual(step, g.seat(.{ .kind = .tree, .x = x, .z = z }).lift);
        };
        try std.testing.expectEqual(@as(f32, 0), g.rise(h + cell, h + cell));
    }
}

test "a beveled pond bank and cliff agree with point queries and body clearance on either side" {
    var w = world.World{};
    defer w.deinit();
    paint(&w, 0, 3, 0, 3, -1);
    const g = testGround(&w);
    defer std.testing.allocator.destroy(g);
    try std.testing.expect(g.fill(&w.terrain, cellAt(1, 1).?));
    g.build(&w);
    try std.testing.expect(!g.wet(0.08, 0.08));
    try std.testing.expect(g.wet(0.2, 0.2));
    const face = g.bend(cellAt(0, 0).?, 0).?.points(0);
    const edge = face[1] - face[0];
    const normal = Point{ -edge[1], edge[0] } / @as(Point, @splat(@sqrt(@reduce(.Add, edge * edge))));
    const mid = (face[0] + face[1]) * @as(Point, @splat(0.5));
    for ([_]f32{ 1, -1 }) |side_sign| {
        const above = if (side_sign > 0) climb else -step + climb;
        if (side_sign < 0) {
            try std.testing.expect(g.drain(&w.terrain, cellAt(1, 1).?));
            g.build(&w);
        }
        const start = mid + normal * @as(Point, @splat(side_sign * 0.02));
        try std.testing.expect(g.clear(start[0], start[1], 0.01, above));
        try std.testing.expect(!g.clear(start[0], start[1], 0.05, above));
        var x = start[0];
        var z = start[1];
        _ = g.push(&x, &z, 0.05, above);
        const want = mid + normal * @as(Point, @splat(side_sign * 0.05));
        try std.testing.expectApproxEqAbs(want[0], x, 0.0001);
        try std.testing.expectApproxEqAbs(want[1], z, 0.0001);
    }
}

test "two ponds that touch diagonally keep separate faceted banks and drain independently" {
    var w = world.World{};
    defer w.deinit();
    const a = cellAt(-0.25, -0.25).?;
    const b = cellAt(0.25, 0.25).?;
    for ([_]usize{ a, b }) |c| {
        w.terrain.levels[c] = -1;
        w.terrain.water[c] = 0;
    }
    const g = testGround(&w);
    defer std.testing.allocator.destroy(g);
    try std.testing.expect(g.wet(-0.25, -0.25) and g.wet(0.25, 0.25));
    try std.testing.expect(!g.wet(-0.02, -0.02) and !g.wet(0.02, 0.02));
    try std.testing.expect(g.clear(0, 0, 0.02, climb));
    try std.testing.expect(g.drain(&w.terrain, a));
    g.build(&w);
    try std.testing.expect(!g.wet(-0.25, -0.25) and g.wet(0.25, 0.25));
}

test "the terrain sight ceiling bounds ramp samples on both sides of a cell edge" {
    const ramp = Cell{ .y = 2.2, .gx = -0.8 };
    const edge = cellAt(0, 0).?;
    for ([_]f32{ -0.0000009, 0, 0.0000009 }) |x| {
        const c = cellAt(x, 0).?;
        try std.testing.expectEqual(if (x < 0) edge - 1 else edge, c);
        try std.testing.expect(ramp.at(c, x, 0) <= ramp.upperBound());
    }
}

test "a ramp across a one-step cliff climbs from the low ground to the high ground with no seam" {
    var w = world.World{};
    defer w.deinit();
    paint(&w, -32, 32, 2, 32, 1);
    _ = try w.add(.{ .kind = .ramp, .x = 0, .z = 2, .yaw = 90, .shape = .{ .w = 1.5, .d = 1 } });
    const g = testGround(&w);
    defer std.testing.allocator.destroy(g);
    try std.testing.expectEqual(@as(f32, 0), g.rise(0, 0.4));
    try std.testing.expectApproxEqAbs(@as(f32, 0), g.lowest, 0.0001);
    try std.testing.expectApproxEqAbs(step, g.highest, 0.0001);
    try std.testing.expect(g.occludableEye(0, 3.6) == null);
    try std.testing.expect(g.occludableEye(0, 2) != null);
    try std.testing.expect(!g.overlooks(.{ 0, 0.4 }, .{ 0, 3.6 }));
    try std.testing.expectApproxEqAbs(step, g.rise(0, 3.6), 0.0001);
    try std.testing.expectApproxEqAbs(step / 2, g.rise(0, 2), 0.0001);
    var last: f32 = 0;
    var z: f32 = 0;
    while (z < 4) : (z += 0.05) {
        const h = g.rise(0, z);
        try std.testing.expect(h >= last - 0.0001 and h - last < 0.05);
        last = h;
    }
    try std.testing.expectApproxEqAbs(step, g.rise(3, 3), 0.0001);
    try std.testing.expectEqual(@as(f32, 0), g.rise(3, 1));
}

test "a ramp emerges from water within a cell for picking, clearance and routing" {
    var w = world.World{};
    defer w.deinit();
    paint(&w, -4, 4, -3, 3, -1);
    _ = try w.add(.{ .kind = .ramp, .x = 4, .z = 0, .shape = .{ .w = 1.5, .d = 1 } });
    const g = testGround(&w);
    defer std.testing.allocator.destroy(g);
    const wet_x = 5.1;
    const dry_x = 5.35;
    try std.testing.expect(!g.fillAt(&w.terrain, dry_x, 0.25));
    try std.testing.expect(g.fillAt(&w.terrain, wet_x, 0.25));
    g.build(&w);
    const c = cellAt(dry_x, 0.25).?;
    try std.testing.expectEqual(c, cellAt(wet_x, 0.25).?);
    try std.testing.expect(g.wet(wet_x, 0.25) and !g.wet(dry_x, 0.25));
    try std.testing.expectEqual(waterRise(0), g.top(wet_x, 0.25));
    try std.testing.expectEqual(g.rise(dry_x, 0.25), g.top(dry_x, 0.25));
    try std.testing.expect(g.clear(dry_x, 0.25, 0.02, climb));
    try std.testing.expect(!g.clear(wet_x, 0.25, 0.02, climb));
    var x: f32 = wet_x;
    var z: f32 = 0.25;
    _ = g.push(&x, &z, 0.02, climb);
    try std.testing.expectApproxEqAbs(@as(f32, 5.1875 + 0.02), x, 0.0001);
    const m = center(c);
    try std.testing.expect(!g.clear(m[0], m[1], @import("arena.zig").actor_radius, climb));
    try std.testing.expect(!Paths.open(g, c));
    try std.testing.expect(Paths.move(g, c + 1, -1, 0) == null);
}

test "a body is walled off by the cliff, strides up the ramp and the flow field routes over it" {
    var w = world.World{};
    defer w.deinit();
    paint(&w, -32, 32, 2, 32, 1);
    _ = try w.add(.{ .kind = .ramp, .x = 6, .z = 2, .yaw = 90, .shape = .{ .w = 1.5, .d = 1 } });
    const g = testGround(&w);
    defer std.testing.allocator.destroy(g);
    var x: f32 = 0;
    var z: f32 = 1.9;
    _ = g.push(&x, &z, test_radius, climb);
    try std.testing.expectApproxEqAbs(2 - test_radius, z, 0.0001);
    try std.testing.expect(!g.direct(.{ 0, 0, 0 }, .{ 0, 5 }));
    try std.testing.expect(g.direct(.{ 6, 0, -2 }, .{ 6, 5 }));
    try std.testing.expect(g.direct(.{ 0, step, 5 }, .{ 0, 0 }));
    const paths = try std.testing.allocator.create(Paths);
    defer std.testing.allocator.destroy(paths);
    paths.* = .{};
    defer paths.frontier.deinit();
    const goal = cellAt(0, 5).?;
    paths.build(g, goal, false);
    var c = cellAt(0, 0).?;
    var crossed_at: ?f32 = null;
    for (0..200) |_| {
        if (c == goal) break;
        const n = paths.next[c];
        if (g.cells[n].y > 0.5 and crossed_at == null) crossed_at = center(n)[0];
        c = n;
    }
    try std.testing.expectEqual(goal, c);
    try std.testing.expect(@abs(crossed_at.? - 6) <= 1);
    const partial = try std.testing.allocator.create(Paths);
    defer std.testing.allocator.destroy(partial);
    partial.* = .{};
    defer partial.frontier.deinit();
    partial.start(g, goal, false);
    var walked = cellAt(0, 0).?;
    partial.reach(walked);
    try std.testing.expect(partial.frontier.count() > 0);
    while (walked != goal) : (walked = partial.next[walked]) {
        try std.testing.expectEqual(paths.dist[walked], partial.dist[walked]);
        try std.testing.expectEqual(paths.next[walked], partial.next[walked]);
    }
}

test "water blocks at any height and a ladder joins the foot of a cliff to its top for climbers only" {
    var w = world.World{};
    defer w.deinit();
    paint(&w, -32, 32, 2, 32, 1);
    paint(&w, -6, 6, -10, -4, -1);
    _ = try w.add(.{ .kind = .ladder, .x = 0.25, .z = 1.75, .yaw = 0 });
    const g = testGround(&w);
    defer std.testing.allocator.destroy(g);
    try std.testing.expect(g.fill(&w.terrain, cellAt(0, -6).?));
    g.build(&w);
    try std.testing.expect(g.wet(0, -6));
    try std.testing.expectApproxEqAbs(-water_drop, g.cells[cellAt(0, -6).?].water, 0.0001);
    var x: f32 = 0;
    var z: f32 = -3.9;
    _ = g.push(&x, &z, test_radius, 100);
    try std.testing.expectApproxEqAbs(-4 + test_radius, z, 0.0001);
    const l = g.ladders.get(0);
    try std.testing.expect(l.usable() and l.dz == 1 and l.z == 2);
    const paths = try std.testing.allocator.create(Paths);
    defer std.testing.allocator.destroy(paths);
    paths.* = .{};
    defer paths.frontier.deinit();
    const goal = cellAt(0, 5).?;
    paths.build(g, goal, false);
    try std.testing.expect(std.math.isInf(paths.dist[cellAt(0, 0).?]));
    paths.build(g, goal, true);
    try std.testing.expectEqual(@as(i8, 0), paths.via[l.foot]);
    try std.testing.expect(!std.math.isInf(paths.dist[cellAt(-5, 0).?]));
}

test "a pit is its own region and every goal in a region is reached from the same cells" {
    var w = world.World{};
    defer w.deinit();
    paint(&w, -2, 2, -2, 2, -1);
    const g = testGround(&w);
    defer std.testing.allocator.destroy(g);
    const r = try std.testing.allocator.create(Regions);
    defer std.testing.allocator.destroy(r);
    r.build(g, false);
    const pit = cellAt(0.25, 0.25).?;
    const rim = cellAt(4.25, 0.25).?;
    try std.testing.expect(r.of[pit] != r.of[rim]);
    try std.testing.expectEqual(r.of[rim], r.of[cellAt(-6.25, 3.75).?]);
    const a = try std.testing.allocator.create(Paths);
    defer std.testing.allocator.destroy(a);
    a.* = .{};
    defer a.frontier.deinit();
    const b = try std.testing.allocator.create(Paths);
    defer std.testing.allocator.destroy(b);
    b.* = .{};
    defer b.frontier.deinit();
    a.start(g, rim, false);
    a.reach(pit);
    try std.testing.expect(std.math.isInf(a.dist[pit]) and a.stranded().isSet(pit) and !a.stranded().isSet(rim));

    var prng = std.Random.DefaultPrng.init(0x5ca1ab1e);
    const rand = prng.random();
    for (0..12) |_| {
        var rough = world.World{};
        defer rough.deinit();
        for (0..10) |_| {
            const x = rand.float(f32) * 24 - 12;
            const z = rand.float(f32) * 24 - 12;
            const levels = [_]i8{ -1, 0, 1, 1 };
            paint(&rough, x, x + 1 + rand.float(f32) * 6, z, z + 1 + rand.float(f32) * 6, levels[rand.uintLessThan(usize, levels.len)]);
        }
        for (0..3) |_| {
            const yaw: f32 = 90 * @as(f32, @floatFromInt(rand.uintLessThan(u8, 4)));
            _ = try rough.add(.{ .kind = .ramp, .x = rand.float(f32) * 16 - 8, .z = rand.float(f32) * 16 - 8, .yaw = yaw, .shape = .{ .w = 1.5, .d = 1 } });
        }
        g.build(&rough);
        for ([_]bool{ false, true }) |ladders| {
            r.build(g, ladders);
            for (0..6) |_| {
                const first = cellAt(rand.float(f32) * 24 - 12, rand.float(f32) * 24 - 12).?;
                if (r.of[first] == Regions.none) continue;
                var second = first;
                for (0..count) |_| {
                    const c = rand.uintLessThan(usize, count);
                    if (c != first and r.of[c] == r.of[first]) {
                        second = c;
                        break;
                    }
                }
                a.build(g, first, ladders);
                b.build(g, second, ladders);
                try std.testing.expect(a.stranded().eql(b.stranded()));
            }
        }
    }
}

test "a ladder faces the yaw of its grid step" {
    for (grid_steps) |d| {
        const yaw = masonry.Turn.yawFacing(@floatFromInt(d[0]), @floatFromInt(d[1]));
        const f = masonry.Turn.of(yaw).forward();
        try std.testing.expectEqual(@as(f32, @floatFromInt(d[0])), f.x);
        try std.testing.expectEqual(@as(f32, @floatFromInt(d[1])), f.y);
    }
}

test "a fill rises to the highest level its rim holds and is refused where the basin opens off the floor" {
    var w = world.World{};
    defer w.deinit();
    paint(&w, -6, 6, -6, 6, 2);
    paint(&w, -4, 4, -4, 4, -1);
    paint(&w, 10, 32, -2, 2, -1);
    const g = testGround(&w);
    defer std.testing.allocator.destroy(g);
    try std.testing.expect(g.fill(&w.terrain, cellAt(0, 0).?));
    try std.testing.expectEqual(@as(i8, 2), w.terrain.water[cellAt(0, 0).?]);
    try std.testing.expectEqual(dry, w.terrain.water[cellAt(-5, 0).?]);
    try std.testing.expectEqual(dry, w.terrain.water[cellAt(-8, 0).?]);
    try std.testing.expect(!g.fill(&w.terrain, cellAt(15, 0).?));
    try std.testing.expectEqual(dry, w.terrain.water[cellAt(15, 0).?]);
    g.build(&w);
    try std.testing.expect(g.wet(0, 0) and !g.wet(-5, 0));
    try std.testing.expectApproxEqAbs(waterRise(2), g.top(0, 0), 0.0001);
    w.floor_w = 8;
    g.build(&w);
    try std.testing.expect(!g.wet(0, 0));
    try std.testing.expect(!g.fill(&w.terrain, cellAt(0, 0).?));
}

test "freestanding water dries, a drain empties one body, and cutting a rim drains its pond" {
    var w = world.World{};
    defer w.deinit();
    paint(&w, -6, -2, -2, 2, -1);
    paint(&w, 2, 6, -2, 2, -1);
    w.terrain.water[cellAt(-15, -15).?] = 1;
    const g = testGround(&w);
    defer std.testing.allocator.destroy(g);
    try std.testing.expect(!g.wet(-15, -15));
    try std.testing.expect(g.fill(&w.terrain, cellAt(-4, 0).?) and g.fill(&w.terrain, cellAt(4, 0).?));
    g.build(&w);
    try std.testing.expect(g.wet(-4, 0) and g.wet(4, 0));
    try std.testing.expect(g.drain(&w.terrain, cellAt(4, 0).?));
    try std.testing.expect(!g.drain(&w.terrain, cellAt(10, 0).?));
    g.build(&w);
    try std.testing.expect(g.wet(-4, 0) and !g.wet(4, 0));
    paint(&w, -10, -6, -0.5, 0.5, -1);
    g.build(&w);
    try std.testing.expect(!g.wet(-4, 0) and !g.wet(-3, 1));
}
