const std = @import("std");
const arena = @import("arena.zig");
const calc = @import("calc.zig");
const wood = @import("trunks.zig");
const Bits = @import("arena_bits.zig");
const V = @import("raylib").Vector3;
const v = V.init;
const Block = arena.Block;
const Tree = wood.Tree;
const floor_y = arena.floor_y;
const max_blocks = arena.max_sight_blocks;
const max_trees = arena.max_trees;
const ease = calc.ease;

pub const ground_feather: f32 = 0.13;
pub const sight_source_radius: f32 = 1.55;
pub const feather_ratio: f32 = 0.65;
pub const feather_cap: f32 = 0.32;

pub fn spansEye(bottom: f32, top: f32, eye: f32) bool {
    return bottom <= eye and eye < top;
}

fn transmission(occlusion: f32) f32 {
    return ease(1 - occlusion, 0, 1);
}

// Candidate sight blockers: blocks first, then trees. Only the words covering the loaded layout are touched.
pub const SightBlocks = struct {
    const capacity = max_blocks + max_trees;
    pub const max_words = Bits.wordsFor(capacity);
    masks: [max_words]u64,

    word_count: usize,

    pub fn initEmpty(n: usize) SightBlocks {
        var s: SightBlocks = undefined;
        s.word_count = Bits.wordsFor(n);
        @memset(s.masks[0..s.word_count], 0);
        return s;
    }

    pub fn intersect(out: *SightBlocks, a: *const SightBlocks, b: *const SightBlocks) void {
        std.debug.assert(a.word_count == b.word_count);
        out.word_count = a.word_count;
        for (out.masks[0..out.word_count], a.masks[0..a.word_count], b.masks[0..b.word_count]) |*o, x, y| o.* = x & y;
    }

    pub fn intersectWith(a: SightBlocks, b: SightBlocks) SightBlocks {
        var out: SightBlocks = undefined;
        out.intersect(&a, &b);
        return out;
    }

    fn iterator(s: *const SightBlocks) Bits.Iterator {
        return Bits.iterate(s.masks[0..s.word_count]);
    }
};

fn overlapsAxis(midpoint: f32, half: f32, center: f32, extent: f32) bool {
    return @abs(midpoint - center) < extent + @abs(half);
}

const SightLine = struct {
    end: V,
    hx: f32,
    hz: f32,
    mid_x: f32,
    mid_z: f32,
    half_length: f32,
    ground: f32 = 0,
    object: f32 = 0,

    fn init(a: V, b: V) SightLine {
        const hx = (b.x - a.x) * 0.5;
        const hz = (b.z - a.z) * 0.5;
        return .{ .end = b, .hx = hx, .hz = hz, .mid_x = a.x + hx, .mid_z = a.z + hz, .half_length = @sqrt(hx * hx + hz * hz) };
    }

    // Separating axes for a sight segment and a rectangular post, in the post's own frame.
    fn consider(line: *SightLine, box: Block) void {
        const w = box.w;
        const d = box.d;
        const m = box.local(line.mid_x, line.mid_z);
        const h = box.turn.undo(line.hx, line.hz);
        const e = box.local(line.end.x, line.end.z);
        const past_face = @max(@abs(e.x) - w, @abs(e.y) - d);
        const gap_x = @abs(m.x) - @abs(h.x) - w;
        const gap_z = @abs(m.y) - @abs(h.y) - d;
        const gap_normal = (@abs(h.y * m.x - h.x * m.y) - w * @abs(h.y) - d * @abs(h.x)) / line.half_length;
        const penetration = -@max(gap_x, gap_z, gap_normal);
        const feather = @min(feather_cap, @min(w, d) * feather_ratio);
        const extent = w * @abs(h.x) + d * @abs(h.y);
        line.record(penetration, feather, past_face, line.mid_x - box.x, line.mid_z - box.z, extent);
    }

    fn considerTree(line: *SightLine, t: Tree) void {
        const mx = line.mid_x - t.x;
        const mz = line.mid_z - t.z;
        const r = t.footRadius();
        var gap: f32 = -std.math.inf(f32);
        const past_face = wood.gauge(line.end.x - t.x, line.end.z - t.z) - r;
        for (wood.normals) |n| {
            gap = @max(gap, @abs(mx * n.x + mz * n.z) - @abs(line.hx * n.x + line.hz * n.z) - r);
        }
        const support = r * wood.support(line.hx, line.hz);
        gap = @max(gap, (@abs(line.hz * mx - line.hx * mz) - support) / line.half_length);
        const feather = @min(feather_cap, r * feather_ratio);
        line.record(-gap, feather, past_face, mx, mz, support);
    }

    fn record(line: *SightLine, penetration: f32, feather: f32, past_face: f32, mx: f32, mz: f32, axial_support: f32) void {
        // The penumbra starts at the back face and widens with the receiver's distance behind it.
        const extent = axial_support / line.half_length;
        const mid_offset = (mx * line.hx + mz * line.hz) / line.half_length;
        const behind = @max(0, line.half_length + mid_offset - extent);
        const in_front = @max(0, line.half_length - mid_offset - extent);
        const spread = @min(sight_source_radius, in_front) * @min(1, behind / (2 * line.half_length));
        const occlusion = (penetration + spread) / (@min(ground_feather, feather) + 2 * spread);
        line.ground = @max(line.ground, occlusion);
        if (past_face > 0) line.object = @max(line.object, penetration / feather);
    }

    fn coverage(line: SightLine) Coverage {
        return .{ .ground = transmission(line.ground), .object = transmission(line.object) };
    }
};

pub const Coverage = struct { ground: f32 = 1, object: f32 = 1 };

pub const SightSource = union(enum) {
    observer,
    brazier: usize,

    pub const count = 1 + arena.max_braziers;

    pub fn index(self: SightSource) usize {
        return switch (self) {
            .observer => 0,
            .brazier => |i| i + 1,
        };
    }
};

pub const Geometry = struct {
    area: *arena.Arena,
    trunk_tops: []const f32,

    pub fn atEye(self: Geometry, eye: f32, source: SightSource) EyeSection {
        return .{ .eye = eye, .blocks = self.area.sightBlocksAt(eye, source), .trees = self.area.trees(), .trunk_tops = self.trunk_tops };
    }

    pub fn sightEye(self: Geometry, a: V) f32 {
        return floor_y + self.area.groundMap().eye(a.x, a.z);
    }

    pub fn sightTransmission(self: Geometry, a: V, b: V) Coverage {
        return self.sightTransmissionFrom(a, b, .observer);
    }

    pub fn sightTransmissionFrom(self: Geometry, a: V, b: V, source: SightSource) Coverage {
        return self.atEye(self.sightEye(a), source).transmission(a, b);
    }

    pub fn sightCoverage(self: Geometry, a: V, b: V) f32 {
        if (!self.area.groundMap().overlooks(.{ a.x, a.z }, .{ b.x, b.z })) return 0;
        return self.sightTransmission(a, b).object;
    }
};

pub const EyeSection = struct {
    eye: f32,
    blocks: []const Block,
    trees: []const Tree,
    trunk_tops: []const f32,

    pub fn sightBlocks(self: EyeSection, comptime axis: arena.terrain.Axis, from: f32, to: f32) SightBlocks {
        const half = (to - from) * 0.5;
        const midpoint = from + half;
        const all = self.blocks;
        var candidates = SightBlocks.initEmpty(all.len + self.trees.len);
        for (all, 0..) |box, i| {
            if (axis == .x and !spansEye(box.bottom, box.top, self.eye)) continue;
            const center = if (axis == .x) box.x else box.z;
            const extent = if (axis == .x) box.extentX() else box.extentZ();
            if (overlapsAxis(midpoint, half, center, extent + sight_source_radius)) Bits.set(&candidates.masks, i);
        }
        const first_tree = self.blocks.len;
        for (self.trees, 0..) |tree, i| {
            if (axis == .x and !spansEye(floor_y + tree.lift, self.trunk_tops[i], self.eye)) continue;
            const center = if (axis == .x) tree.x else tree.z;
            if (overlapsAxis(midpoint, half, center, tree.footRadius() + sight_source_radius)) Bits.set(&candidates.masks, first_tree + i);
        }
        return candidates;
    }

    pub fn gridSightCoverage(self: EyeSection, a: V, b: V, candidates: *const SightBlocks) Coverage {
        var it = candidates.iterator();
        var i = it.next() orelse return .{};
        var line = SightLine.init(a, b);
        if (line.half_length < 0.001) return .{};
        const first_tree = self.blocks.len;
        while (true) {
            if (i < first_tree) line.consider(self.blocks[i]) else line.considerTree(self.trees[i - first_tree]);
            if (line.object >= 1 and line.ground >= 1) return .{ .ground = 0, .object = 0 };
            i = it.next() orelse break;
        }
        return line.coverage();
    }

    pub fn transmission(self: EyeSection, a: V, b: V) Coverage {
        const candidates = self.sightBlocks(.x, a.x, b.x).intersectWith(self.sightBlocks(.z, a.z, b.z));
        return self.gridSightCoverage(a, b, &candidates);
    }

};

test "sight masks retain only blockers at the eye's height" {
    const post = Block{ .x = 0, .z = 2, .w = 0.30, .d = 0.30, .bottom = 0, .top = 1 };
    const tree = Tree{ .x = 0, .z = 3, .scale = 1, .seed = 0, .snag = false, .lift = 2 };
    var section = EyeSection{ .eye = 0, .blocks = &.{post}, .trees = &.{tree}, .trunk_tops = &.{3} };
    const a = v(0, 0, 0);
    const b = v(0, 0, 6);
    for ([_]f32{ -1, 0, 1, floor_y + tree.lift, 3 }, [_]u64{ 0, 1, 0, 2, 0 }) |eye, bits| {
        section.eye = eye;
        const mask = section.sightBlocks(.x, a.x, b.x).intersectWith(section.sightBlocks(.z, a.z, b.z));
        try std.testing.expectEqual(bits, mask.masks[0]);
        var line = SightLine.init(a, b);
        if (bits == 1) line.consider(post);
        if (bits == 2) line.considerTree(tree);
        try std.testing.expectEqual(line.coverage(), section.gridSightCoverage(a, b, &mask));
    }
}

test "a post casts a dense contact shadow and a wider penumbra behind it" {
    const source = v(0, 0, 0);
    const post = Block{ .x = 0, .z = 2, .w = 0.30, .d = 0.30, .top = 2 };
    var near = SightLine.init(source, v(0, 0, 2.5));
    var far = SightLine.init(source, v(0, 0, 6));
    near.consider(post);
    far.consider(post);
    try std.testing.expectEqual(@as(f32, 0), near.coverage().ground);
    try std.testing.expect(far.coverage().ground > 0.05 and far.coverage().ground < 0.5);
    try std.testing.expectEqual(@as(f32, 0), far.coverage().object);
}
