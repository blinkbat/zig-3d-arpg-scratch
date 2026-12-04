const std = @import("std");
const rl = @import("raylib");
const arena = @import("arena.zig");
const terrain = arena.terrain;
const grove_mesh = @import("grove.zig");
const canvas = @import("canvas.zig");
const Part = @import("wardrobe.zig").Part;
const StoneVertex = grove_mesh.Vertex;
const V = rl.Vector3;
const v = V.init;
const Color = rl.Color;
const rgb = canvas.rgb;
const height = canvas.height;
const tri = canvas.tri;
const texCoord = canvas.texCoord;
const quad = canvas.quad;

pub fn previewFloor() void {
    const h = 1.5;
    const drop = terrain.step / 2;
    const covers = std.enums.values(terrain.Cover);
    const strip = 2 * h / @as(f32, @floatFromInt(covers.len));
    for (covers, 0..) |cover, i| {
        const part = Part.ofCover(cover);
        const x0 = -h + strip * @as(f32, @floatFromInt(i));
        rl.gl.rlTexCoord2f(part.texCoord(), 0);
        quad(v(x0, 0, -h), v(x0, 0, h), v(x0 + strip, 0, h), v(x0 + strip, 0, -h), part.color());
    }
    rl.gl.rlTexCoord2f(Part.cliff.texCoord(), 0);
    for ([_]f32{ -1, 1 }) |s| {
        facing(v(s * h, 0, -h), v(s * h, 0, h), v(s * h, -drop, h), v(s * h, -drop, -h), v(s, 0, 0), Part.cliff.color());
        facing(v(-h, 0, s * h), v(h, 0, s * h), v(h, -drop, s * h), v(-h, -drop, s * h), v(0, 0, s), Part.cliff.color());
    }
    rl.gl.rlTexCoord2f(0, 0);
}

// The surface shader reads these V tags as ground cover, exposed soil, ground fixtures and water.
pub const ground_tag: f32 = -2;
pub const cliff_tag: f32 = -4;
pub const plain_tag: f32 = -6;
pub const water_tag: f32 = -8;
pub const land_tag_tolerance: f32 = (ground_tag - cliff_tag) / 2;
comptime {
    const tags = [_]f32{ ground_tag, cliff_tag, plain_tag, water_tag };
    for (tags[0 .. tags.len - 1], tags[1..]) |above, below| std.debug.assert(above - below == 2 * land_tag_tolerance);
    std.debug.assert(ground_tag + land_tag_tolerance < 0);
}
const ground_color = 0xa5a99c;
const cliff_color = Part.cliff.pigment();
const water_color = 0x36576a;
const ladder_color = 0x6e5539;
const base_y: f32 = -1.26;
const plinth_inset: f32 = 0.64;

fn facing(a: V, b: V, c: V, d: V, toward: V, color: Color) void {
    const n = rl.math.vector3CrossProduct(rl.math.vector3Subtract(b, a), rl.math.vector3Subtract(c, a));
    if (rl.math.vector3DotProduct(n, toward) >= 0) quad(a, b, c, d, color) else quad(d, c, b, a, color);
}

fn slab(center: V, size: V, color: Color) void {
    const h = rl.math.vector3Scale(size, 0.5);
    for ([_]f32{ -1, 1 }) |s| {
        const x = center.x + s * h.x;
        facing(v(x, center.y - h.y, center.z - h.z), v(x, center.y + h.y, center.z - h.z), v(x, center.y + h.y, center.z + h.z), v(x, center.y - h.y, center.z + h.z), v(s, 0, 0), color);
        const y = center.y + s * h.y;
        facing(v(center.x - h.x, y, center.z - h.z), v(center.x + h.x, y, center.z - h.z), v(center.x + h.x, y, center.z + h.z), v(center.x - h.x, y, center.z + h.z), v(0, s, 0), color);
        const z = center.z + s * h.z;
        facing(v(center.x - h.x, center.y - h.y, z), v(center.x + h.x, center.y - h.y, z), v(center.x + h.x, center.y + h.y, z), v(center.x - h.x, center.y + h.y, z), v(0, 0, s), color);
    }
}

const cellEdge = terrain.cellEdge;

const Window = terrain.Window;

fn floorWindow(g: *const terrain.Ground) Window {
    return .floor(g.hx, g.hz);
}

fn planePoint(p: terrain.Point, y: f32) V {
    return v(p[0], y, p[1]);
}

fn curvedCell(g: *const terrain.Ground, c: usize, sheet: Sheet) void {
    const m = terrain.center(c);
    const k = g.cells[c];
    const color = rgb(if (sheet == .water) water_color else ground_color);
    const cy = arena.floor_y + (if (sheet == .water) k.water else k.y);
    var rim: [terrain.max_rim_points]V = undefined;
    var len: usize = 0;
    for (0..terrain.turns.len) |n| {
        const corner = planePoint(terrain.cornerOf(c, n), 0);
        const b = g.bend(c, n) orelse {
            rim[len] = corner;
            len += 1;
            continue;
        };
        const outer = g.cells[b.outside];
        const oy = arena.floor_y + (if (sheet == .water) outer.water else outer.y);
        for (b.points(n), 0..) |point, i| {
            const p = planePoint(point, 0);
            if (i != 0 and (sheet == .tops or outer.wet))
                tri(height(corner, oy), height(p, oy), height(rim[len - 1], oy), color);
            rim[len] = p;
            len += 1;
        }
    }
    if (sheet == .tops or k.wet) for (rim[0..len], 0..) |p, i| {
        const q = rim[(i + 1) % len];
        if (p.x != q.x or p.z != q.z) tri(v(m[0], cy, m[1]), height(p, cy), height(q, cy), color);
    };
}

// One row's cells in the runs a sheet draws as one flat quad; curved cells are drawn as the walk passes them.
const Runs = struct {
    g: *const terrain.Ground,
    sheet: Sheet,
    j: usize,
    i: usize,
    last: usize,

    // The first and last column of the next run; a sloped top is a run of its own.
    fn next(r: *Runs) ?[2]usize {
        while (r.i <= r.last) {
            const first = r.i;
            const c = terrain.index(first, r.j);
            const k = r.g.cells[c];
            r.i += 1;
            if (r.g.corners[c] != 0) {
                curvedCell(r.g, c, r.sheet);
                continue;
            }
            switch (r.sheet) {
                .water => if (!k.wet) continue,
                else => if (k.sloped()) return .{ first, first },
            }
            while (r.i <= r.last) : (r.i += 1) {
                const n = terrain.index(r.i, r.j);
                if (r.g.corners[n] != 0 or !joins(r.sheet, k, r.g.cells[n])) break;
            }
            return .{ first, r.i - 1 };
        }
        return null;
    }

    fn joins(sheet: Sheet, k: terrain.Cell, n: terrain.Cell) bool {
        return switch (sheet) {
            .water => n.wet and n.water == k.water,
            else => !n.sloped() and n.y == k.y,
        };
    }
};

fn emitTops(g: *const terrain.Ground) void {
    const hx = g.hx;
    const hz = g.hz;
    const fy = arena.floor_y;
    const moss = rgb(ground_color);
    const cliff = rgb(cliff_color);
    const win = floorWindow(g);
    texCoord(0, ground_tag);
    if (g.flat) {
        quad(v(-hx, fy, -hz), v(-hx, fy, hz), v(hx, fy, hz), v(hx, fy, -hz), moss);
    } else for (win.j0..win.j1 + 1) |j| {
        const z0, const z1 = terrain.cellSpan(j, j + 1, hz);
        var runs = Runs{ .g = g, .sheet = .tops, .j = j, .i = win.i0, .last = win.i1 };
        while (runs.next()) |run| {
            const c = terrain.index(run[0], j);
            const k = g.cells[c];
            const x0, const x1 = terrain.cellSpan(run[0], run[1] + 1, hx);
            if (k.sloped()) {
                facing(v(x0, fy + k.at(c, x0, z0), z0), v(x0, fy + k.at(c, x0, z1), z1), v(x1, fy + k.at(c, x1, z1), z1), v(x1, fy + k.at(c, x1, z0), z0), v(0, 1, 0), moss);
            } else quad(v(x0, fy + k.y, z0), v(x0, fy + k.y, z1), v(x1, fy + k.y, z1), v(x1, fy + k.y, z0), moss);
        }
    }
    const inset = plinth_inset;
    const bottom = base_y + g.lowest;
    texCoord(0, cliff_tag);
    for ([_]bool{ false, true }) |far| {
        const j = if (far) win.j1 else win.j0;
        const z = if (far) hz else -hz;
        for (win.i0..win.i1 + 1) |i| {
            const c = terrain.index(i, j);
            const x0, const x1 = terrain.cellSpan(i, i + 1, hx);
            const bz = z - std.math.sign(z) * inset;
            facing(v(x0, fy + g.cells[c].at(c, x0, z), z), v(x1, fy + g.cells[c].at(c, x1, z), z), v(std.math.clamp(x1, -hx + inset, hx - inset), bottom, bz), v(std.math.clamp(x0, -hx + inset, hx - inset), bottom, bz), v(0, 0, std.math.sign(z)), cliff);
        }
        const i = if (far) win.i1 else win.i0;
        const x = if (far) hx else -hx;
        for (win.j0..win.j1 + 1) |row| {
            const c = terrain.index(i, row);
            const z0, const z1 = terrain.cellSpan(row, row + 1, hz);
            const bx = x - std.math.sign(x) * inset;
            facing(v(x, fy + g.cells[c].at(c, x, z0), z0), v(x, fy + g.cells[c].at(c, x, z1), z1), v(bx, bottom, std.math.clamp(z1, -hz + inset, hz - inset)), v(bx, bottom, std.math.clamp(z0, -hz + inset, hz - inset)), v(std.math.sign(x), 0, 0), cliff);
        }
    }
}

// Each pond's surface, in runs of wet cells at one level; drawn over the basin floor after the opaque ground.
fn emitWater(g: *const terrain.Ground) void {
    if (g.flat) return;
    const fy = arena.floor_y;
    const color = rgb(water_color);
    const win = floorWindow(g);
    texCoord(0, water_tag);
    for (win.j0..win.j1 + 1) |j| {
        const z0, const z1 = terrain.cellSpan(j, j + 1, g.hz);
        var runs = Runs{ .g = g, .sheet = .water, .j = j, .i = win.i0, .last = win.i1 };
        while (runs.next()) |run| {
            const x0, const x1 = terrain.cellSpan(run[0], run[1] + 1, g.hx);
            const y = fy + g.cells[terrain.index(run[0], j)].water;
            quad(v(x0, y, z0), v(x0, y, z1), v(x1, y, z1), v(x1, y, z0), color);
        }
    }
}

// Cliff faces on the east and south edges of the cells in `tile`, against neighbours anywhere on the floor.
fn emitWalls(g: *const terrain.Ground, tile: Window) void {
    const hx = g.hx;
    const hz = g.hz;
    const fy = arena.floor_y;
    const cliff = rgb(cliff_color);
    const floor = floorWindow(g);
    for (tile.j0..tile.j1 + 1) |j| for (tile.i0..tile.i1 + 1) |i| {
        const a = terrain.index(i, j);
        const ka = g.cells[a];
        if (g.corners[a] != 0) for (0..terrain.turns.len) |corner| {
            const bend = g.bend(a, corner) orelse continue;
            const other = g.cells[bend.outside];
            if (ka.y == other.y) continue;
            texCoord(0, cliff_tag);
            const points = bend.points(corner);
            const sign: f32 = if (ka.y > other.y) 1 else -1;
            const toward = v(sign * bend.sign[0], 0, sign * bend.sign[1]);
            for (points[0..2], points[1..3]) |p, q| {
                facing(planePoint(p, fy + ka.y), planePoint(q, fy + ka.y), planePoint(q, fy + other.y), planePoint(p, fy + other.y), toward, cliff);
            }
        };
        for ([_]bool{ true, false }) |east| {
            if (if (east) i == floor.i1 else j == floor.j1) continue;
            const b = if (east) terrain.index(i + 1, j) else terrain.index(i, j + 1);
            var ends: [2][2]f32 = if (east)
                .{ .{ cellEdge(i + 1), @max(-hz, cellEdge(j)) }, .{ cellEdge(i + 1), @min(hz, cellEdge(j + 1)) } }
            else
                .{ .{ @max(-hx, cellEdge(i)), cellEdge(j + 1) }, .{ @min(hx, cellEdge(i + 1)), cellEdge(j + 1) } };
            const out = if (east) v(1, 0, 0) else v(0, 0, 1);
            const kb = g.cells[b];
            if (!ka.sloped() and !kb.sloped() and ka.y == kb.y) continue;
            const ac: [2]usize = if (east) .{ 3, 2 } else .{ 1, 2 };
            const bc: [2]usize = if (east) .{ 0, 1 } else .{ 0, 3 };
            const along: usize = if (east) 1 else 0;
            for (0..2) |end| {
                const bend = g.bend(a, ac[end]) orelse g.bend(b, bc[end]) orelse continue;
                ends[end][along] += if (end == 0) bend.profile.cut[along] else -bend.profile.cut[along];
            }
            if (ends[0][along] >= ends[1][along]) continue;
            var ya: [2]f32 = undefined;
            var yb: [2]f32 = undefined;
            for (ends, 0..) |p, n| {
                ya[n] = ka.at(a, p[0], p[1]);
                yb[n] = kb.at(b, p[0], p[1]);
            }
            const p0 = ends[0];
            const p1 = ends[1];
            if (@max(@abs(ya[0] - yb[0]), @abs(ya[1] - yb[1])) > 0.0001) {
                const toward = if (ya[0] + ya[1] > yb[0] + yb[1]) out else rl.math.vector3Negate(out);
                texCoord(0, cliff_tag);
                facing(v(p0[0], fy + ya[0], p0[1]), v(p1[0], fy + ya[1], p1[1]), v(p1[0], fy + yb[1], p1[1]), v(p0[0], fy + yb[0], p0[1]), toward, cliff);
            }
        }
    };
}

fn emitLadder(l: terrain.Ladder) void {
    const fy = arena.floor_y;
    const wood = rgb(ladder_color);
    texCoord(0, plain_tag);
    const across = v(-l.dz, 0, l.dx);
    const at = l.back(0.07);
    const low = fy + l.low;
    const high = fy + @max(l.high, l.low + 0.6) + 0.35;
    const rail = v(@abs(across.x) * 0.06 + @abs(l.dx) * 0.06, high - low, @abs(across.z) * 0.06 + @abs(l.dz) * 0.06);
    for ([_]f32{ -0.27, 0.27 }) |s| slab(v(at[0] + across.x * s, (low + high) / 2, at[1] + across.z * s), rail, wood);
    var y = low + terrain.Ladder.first_rung;
    while (y < high - 0.1) : (y += terrain.Ladder.rung_spacing) slab(v(at[0], y, at[1]), v(@abs(across.x) * 0.54 + @abs(l.dx) * 0.04, terrain.Ladder.rung_thickness, @abs(across.z) * 0.54 + @abs(l.dz) * 0.04), wood);
}

// Cells per side of one culled run of wall faces.
const wall_tile = 8;

// Tops and skirt in one item; walls by tile and each ladder as items the lamp faces cull; ponds in one item.
const Sheet = enum { tops, walls, water };

const GroundMesh = struct {
    serial: u64 = 0,
    sheets: std.EnumArray(Sheet, grove_mesh.Batch) = .initFill(.{ .vertices = &.{}, .items = &.{} }),

    fn sheet(m: *const GroundMesh, s: Sheet) *const grove_mesh.Batch {
        return m.sheets.getPtrConst(s);
    }

    fn release(m: *GroundMesh) void {
        for (&m.sheets.values) |batch| batch.deinit();
        m.* = .{};
    }
};

var ground_mesh: GroundMesh = .{};

pub fn releaseGround() void {
    ground_mesh.release();
}

fn closeItem(list: []const StoneVertex, first: usize) ?grove_mesh.Item {
    if (list.len == first) return null;
    return grove_mesh.itemOver(list, first, list.len - first);
}

fn emitWallTiles(g: *const terrain.Ground, list: *std.ArrayListUnmanaged(StoneVertex), items: *std.ArrayListUnmanaged(grove_mesh.Item)) !void {
    const floor = floorWindow(g);
    var j = floor.j0;
    while (j <= floor.j1) : (j += wall_tile) {
        var i = floor.i0;
        while (i <= floor.i1) : (i += wall_tile) {
            const first = list.items.len;
            emitWalls(g, .{ .i0 = i, .i1 = @min(i + wall_tile - 1, floor.i1), .j0 = j, .j1 = @min(j + wall_tile - 1, floor.j1) });
            if (closeItem(list.items, first)) |item| try items.append(std.heap.page_allocator, item);
        }
    }
}

fn bakeBatch(g: *const terrain.Ground, sheet: Sheet) !grove_mesh.Batch {
    const gpa = std.heap.page_allocator;
    var list = std.ArrayListUnmanaged(StoneVertex){};
    defer list.deinit(gpa);
    var items = std.ArrayListUnmanaged(grove_mesh.Item){};
    defer items.deinit(gpa);
    canvas.sink = &list;
    canvas.sink_failed = false;
    defer canvas.sink = null;
    switch (sheet) {
        .tops, .water => {
            if (sheet == .tops) emitTops(g) else emitWater(g);
            if (closeItem(list.items, 0)) |item| try items.append(gpa, item);
        },
        .walls => {
            if (!g.flat) try emitWallTiles(g, &list, &items);
            for (g.ladders.constSlice()) |l| {
                const first = list.items.len;
                emitLadder(l);
                if (closeItem(list.items, first)) |item| try items.append(gpa, item);
            }
        },
    }
    if (canvas.sink_failed) return error.OutOfMemory;
    var batch = grove_mesh.Batch{ .vertices = try list.toOwnedSlice(gpa), .items = &.{} };
    errdefer batch.deinit();
    batch.items = try items.toOwnedSlice(gpa);
    try batch.upload();
    return batch;
}

pub fn bakeGround(g: *const terrain.Ground) !void {
    if (ground_mesh.serial == g.serial) return;
    var next = GroundMesh{ .serial = g.serial };
    errdefer next.release();
    for (std.enums.values(Sheet)) |sheet| next.sheets.set(sheet, try bakeBatch(g, sheet));
    ground_mesh.release();
    ground_mesh = next;
}

fn groundMesh(g: *const terrain.Ground) ?*const GroundMesh {
    return if (ground_mesh.serial == g.serial) &ground_mesh else null;
}

// A lamp face draws only the walls and ladders it sees: they are what cast the lantern's shadows, and the
// tops would shadow themselves. Water casts no shadow; `water` draws it in the view pass alone.
pub fn ground(g: *const terrain.Ground, view: grove_mesh.View, shader: rl.Shader) void {
    const mesh = groundMesh(g) orelse return;
    switch (view) {
        .all => grove_mesh.drawBatches(shader, null, &.{ mesh.sheet(.tops), mesh.sheet(.walls) }),
        .ortho => grove_mesh.drawBatches(shader, view, &.{ mesh.sheet(.tops), mesh.sheet(.walls) }),
        .lamp => if (mesh.sheet(.walls).items.len != 0) grove_mesh.drawBatches(shader, view, &.{mesh.sheet(.walls)}),
    }
}

pub fn water(g: *const terrain.Ground, shader: rl.Shader) void {
    if (g.flat) return;
    const mesh = groundMesh(g) orelse return;
    grove_mesh.drawBatches(shader, null, &.{mesh.sheet(.water)});
}

test "the fixture pond and its bed meet all four faceted banks" {
    const maps = @import("world.zig");
    var w = try maps.loadBundled(maps.terrain_fixture);
    defer w.deinit();
    const g = try std.testing.allocator.create(terrain.Ground);
    defer std.testing.allocator.destroy(g);
    g.build(&w);
    const gpa = std.heap.page_allocator;
    var wet_area: f32 = 0;
    for (g.cells) |k| {
        if (k.wet) wet_area += terrain.cell * terrain.cell;
    }
    var pond_area = wet_area;
    var bends: usize = 0;
    for (g.cells, 0..) |k, c| {
        if (!k.wet) continue;
        for (0..terrain.turns.len) |n| if (g.bend(c, n)) |b| {
            const p = b.profile;
            pond_area -= 0.5 * (p.cut[0] * p.knee[1] + p.cut[1] * p.knee[0]);
            bends += 1;
        };
    }
    try std.testing.expectEqual(@as(usize, 4), bends);
    try std.testing.expect(wet_area > 0);
    for ([_]Sheet{ .tops, .water }) |sheet| {
        var list = std.ArrayListUnmanaged(StoneVertex){};
        defer list.deinit(gpa);
        canvas.sink = &list;
        if (sheet == .tops) emitTops(g) else emitWater(g);
        canvas.sink = null;
        var area: f32 = 0;
        for (std.mem.bytesAsSlice([3]StoneVertex, std.mem.sliceAsBytes(list.items))) |t| {
            const c = rl.math.vector3Scale(rl.math.vector3Add(rl.math.vector3Add(t[0].p, t[1].p), t[2].p), 1.0 / 3.0);
            if (sheet == .water) {
                try std.testing.expect(g.wet(c.x, c.z));
                try std.testing.expectApproxEqAbs(arena.floor_y + g.top(c.x, c.z), c.y, 0.0001);
                try std.testing.expectEqual(water_tag, t[0].uv.y);
            } else if (t[0].uv.y == ground_tag) {
                try std.testing.expectApproxEqAbs(arena.floor_y + g.rise(c.x, c.z), c.y, 0.0001);
                if (!g.wet(c.x, c.z)) continue;
            } else continue;
            const normal = rl.math.vector3CrossProduct(rl.math.vector3Subtract(t[1].p, t[0].p), rl.math.vector3Subtract(t[2].p, t[0].p));
            try std.testing.expect(normal.y > 0);
            area += 0.5 * normal.y;
        }
        try std.testing.expectApproxEqAbs(pond_area, area, 0.001);
    }
}

test "the island, inlet and narrow channel have a wall precisely between wet and dry ground" {
    const maps = @import("world.zig");
    var w = try maps.loadBundled(maps.shore_fixture);
    defer w.deinit();
    const g = try std.testing.allocator.create(terrain.Ground);
    defer std.testing.allocator.destroy(g);
    g.build(&w);
    var list = std.ArrayListUnmanaged(StoneVertex){};
    defer list.deinit(std.heap.page_allocator);
    canvas.sink = &list;
    emitWalls(g, floorWindow(g));
    canvas.sink = null;
    var diagonal_faces: usize = 0;
    for (std.mem.bytesAsSlice([3]StoneVertex, std.mem.sliceAsBytes(list.items))) |t| {
        const a = t[0].p;
        const b = t[1].p;
        const c = t[2].p;
        const normal = rl.math.vector3Normalize(rl.math.vector3CrossProduct(rl.math.vector3Subtract(b, a), rl.math.vector3Subtract(c, a)));
        const x = (a.x + b.x + c.x) / 3;
        const z = (a.z + b.z + c.z) / 3;
        try std.testing.expect(g.wet(x + 0.002 * normal.x, z + 0.002 * normal.z));
        try std.testing.expect(!g.wet(x - 0.002 * normal.x, z - 0.002 * normal.z));
        if (@abs(normal.x) > 0.2 and @abs(normal.z) > 0.2) diagonal_faces += 1;
    }
    try std.testing.expect(diagonal_faces > 30);
}

test "walls baked tile by tile are the faces one pass over the whole floor emits" {
    const maps = @import("world.zig");
    var w = try maps.loadBundled(maps.terrain_fixture);
    defer w.deinit();
    const g = try std.testing.allocator.create(terrain.Ground);
    defer std.testing.allocator.destroy(g);
    g.build(&w);
    const gpa = std.heap.page_allocator;
    var whole = std.ArrayListUnmanaged(StoneVertex){};
    defer whole.deinit(gpa);
    canvas.sink = &whole;
    emitWalls(g, floorWindow(g));
    canvas.sink = null;
    var tiled = std.ArrayListUnmanaged(StoneVertex){};
    defer tiled.deinit(gpa);
    var items = std.ArrayListUnmanaged(grove_mesh.Item){};
    defer items.deinit(gpa);
    canvas.sink = &tiled;
    try emitWallTiles(g, &tiled, &items);
    canvas.sink = null;
    try std.testing.expect(items.items.len > 1);
    try std.testing.expect(whole.items.len > 0);
    const Order = struct {
        fn less(_: void, a: [3]StoneVertex, b: [3]StoneVertex) bool {
            return std.mem.order(u8, std.mem.asBytes(&a), std.mem.asBytes(&b)) == .lt;
        }
    };
    const a = std.mem.bytesAsSlice([3]StoneVertex, std.mem.sliceAsBytes(whole.items));
    const b = std.mem.bytesAsSlice([3]StoneVertex, std.mem.sliceAsBytes(tiled.items));
    std.mem.sort([3]StoneVertex, @constCast(a), {}, Order.less);
    std.mem.sort([3]StoneVertex, @constCast(b), {}, Order.less);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(a), std.mem.sliceAsBytes(b));
}
