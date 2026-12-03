const std = @import("std");
const builtin = @import("builtin");

pub const version = 3;
const gpa = std.heap.page_allocator;
const terrain = @import("terrain.zig");
const gen = @import("generation.zig");
const wardrobe = @import("wardrobe.zig");

pub const Kind = enum {
    tree,
    snag,
    grass,
    arch,
    pier,
    wall,
    brazier,
    gate,
    pib,
    slime,
    bloat,
    golem,
    ramp,
    ladder,
    bird,

    // Landforms shape the ground itself rather than standing on it.
    pub const Group = enum { trunk, tuft, ruin, fixture, foe, landform, wildlife };

    pub fn group(k: Kind) Group {
        return switch (k) {
            .tree, .snag => .trunk,
            .grass => .tuft,
            .bird => .wildlife,
            .arch, .pier, .wall => .ruin,
            .brazier, .gate => .fixture,
            .pib, .slime, .bloat, .golem => .foe,
            .ramp, .ladder => .landform,
        };
    }

    pub fn trunked(k: Kind) bool {
        return k.group() == .trunk;
    }

    pub fn ruin(k: Kind) bool {
        return k.group() == .ruin;
    }

    pub fn foe(k: Kind) bool {
        return k.group() == .foe;
    }

    pub fn fixture(k: Kind) bool {
        return k.group() == .fixture;
    }

    pub fn plant(k: Kind) bool {
        return k.group() == .trunk or k.group() == .tuft;
    }

    pub fn landform(k: Kind) bool {
        return k.group() == .landform;
    }

    pub fn scaled(k: Kind) bool {
        return !k.foe() and !k.landform();
    }

    pub fn turns(k: Kind) bool {
        return k != .gate;
    }

    // Ruins and gates write a scale column but are sized by their shape, never by scale.
    pub fn resizable(k: Kind) bool {
        return k.plant() or k == .brazier or k == .bird;
    }

    pub fn leans(k: Kind) bool {
        return std.mem.indexOfScalar(Field, fieldsOf(k), .lean) != null;
    }

    pub fn seeded(k: Kind) bool {
        return std.mem.indexOfScalar(Field, fieldsOf(k), .seed) != null;
    }

    pub fn mirrors(k: Kind) bool {
        return std.mem.indexOfScalar(Field, fieldsOf(k), .mirror) != null;
    }

    // The generator whose rows a placement of this kind may set for itself.
    pub fn styled(k: Kind) ?gen.Style.Model {
        return sameTag(gen.Style.Model, k);
    }
};

// The member of `Target` that shares `value`'s tag name, if any.
pub fn sameTag(comptime Target: type, value: anytype) ?Target {
    return switch (value) {
        inline else => |tag| if (@hasField(Target, @tagName(tag))) @field(Target, @tagName(tag)) else null,
    };
}

pub const Shape = struct {
    w: f32 = 0,
    d: f32 = 0,
    top: f32 = 0,
    missing: u8 = 0,
    mirror: bool = false,
};

// A placement not yet in a map, such as the editor's ghost.
pub const unplaced_id: u32 = 0;

pub const Placement = struct {
    id: u32 = unplaced_id,
    kind: Kind,
    x: f32,
    z: f32,
    yaw: f32 = 0,
    lean: f32 = 0,
    lean_dir: f32 = 0,
    scale: f32 = 1,
    lift: f32 = 0,
    seed: u64 = 0,
    shape: Shape = .{},
    style: ?gen.Style = null,
    tailoring: wardrobe.Tailoring = .{},

    pub fn same(a: Placement, b: Placement) bool {
        var x = a;
        x.id = b.id;
        return std.meta.eql(x, b);
    }
};

pub const Start = struct { x: f32 = 0, z: f32 = 0, yaw: f32 = 0 };

pub const Field = enum { lean, lean_dir, lift, seed, w, d, top, missing, mirror };

const field_names = std.EnumArray(Field, []const u8).init(.{
    .lean = "lean",
    .lean_dir = "leanDir",
    .lift = "lift",
    .seed = "seed",
    .w = "w",
    .d = "d",
    .top = "top",
    .missing = "missing",
    .mirror = "mirror",
});

pub fn fieldsOf(kind: Kind) []const Field {
    return switch (kind) {
        .tree, .snag, .grass, .brazier => &.{ .lean, .lean_dir, .lift, .seed },
        .arch, .pier, .wall => &.{ .w, .d, .top, .missing, .mirror, .lean, .lean_dir, .lift, .seed },
        .gate => &.{.seed},
        .bird => &.{ .lift, .seed },
        .pib, .slime, .bloat, .golem, .ladder => &.{},
        .ramp => &.{ .w, .d },
    };
}

// The member a float field is stored in; null for the integer and flag fields.
pub fn floatOf(p: *Placement, field: Field) ?*f32 {
    return switch (field) {
        inline .lean, .lean_dir, .lift => |f| &@field(p, @tagName(f)),
        inline .w, .d, .top => |f| &@field(p.shape, @tagName(f)),
        .seed, .missing, .mirror => null,
    };
}

fn floatValue(p: Placement, field: Field) f32 {
    var copy = p;
    return floatOf(&copy, field).?.*;
}

fn writeField(p: Placement, field: Field, out: anytype) !void {
    const default = Placement{ .kind = p.kind, .x = 0, .z = 0 };
    const name = field_names.get(field);
    var copy = p;
    if (floatOf(&copy, field)) |value| {
        if (value.* != floatValue(default, field)) try out.print(" {s}={d}", .{ name, value.* });
        return;
    }
    switch (field) {
        .seed => if (p.seed != default.seed) try out.print(" {s}={d}", .{ name, p.seed }),
        .missing => if (p.shape.missing != 0) try out.print(" {s}={d}", .{ name, p.shape.missing }),
        .mirror => if (p.shape.mirror) try out.print(" {s}=1", .{name}),
        else => unreachable,
    }
}

fn readField(p: *Placement, field: Field, text: []const u8) !void {
    if (floatOf(p, field)) |value| {
        value.* = try std.fmt.parseFloat(f32, text);
        return;
    }
    switch (field) {
        .seed => p.seed = try std.fmt.parseInt(u64, text, 10),
        .missing => p.shape.missing = try std.fmt.parseInt(u8, text, 10),
        .mirror => p.shape.mirror = (try std.fmt.parseInt(u1, text, 10)) == 1,
        else => unreachable,
    }
}

// A style row's key in an `at:` record, in the file's camelCase.
fn styleKey(comptime row: []const u8) []const u8 {
    comptime {
        var key: []const u8 = "";
        var upper = false;
        for (row) |c| {
            if (c == '_') {
                upper = true;
                continue;
            }
            key = key ++ .{if (upper) std.ascii.toUpper(c) else c};
            upper = false;
        }
        return key;
    }
}

fn writeStyle(style: ?gen.Style, out: anytype) !void {
    switch (style orelse return) {
        inline else => |own| inline for (std.meta.fields(@TypeOf(own))) |f| {
            if (@field(own, f.name)) |choice| try out.print(" {s}={s}", .{ comptime styleKey(f.name), @tagName(choice) });
        },
    }
}

// An object's own look as `part.trait=value`, both keys camelCase, in its model's part order.
fn writeTailoring(p: Placement, out: anytype) !void {
    if (!wardrobe.tailorable(p.kind)) return;
    for (wardrobe.Model.of(p.kind).parts()) |part| {
        const t = p.tailoring.of(part);
        inline for (comptime std.meta.fieldNames(wardrobe.Material)) |name| {
            if (t.set.contains(@field(wardrobe.Trait, name))) {
                try out.print(" {s}.{s}=", .{ partKey(part), comptime styleKey(name) });
                const value = @field(t.values, name);
                if (@TypeOf(value) == u8) try out.print("{d}", .{value}) else try out.writeAll(@tagName(value));
            }
        }
    }
}

fn partKey(part: wardrobe.Part) []const u8 {
    return switch (part) {
        inline else => |tag| comptime styleKey(@tagName(tag)),
    };
}

fn readTailoring(p: *Placement, key: []const u8, text: []const u8) !void {
    const dot = std.mem.indexOfScalar(u8, key, '.').?;
    if (!wardrobe.tailorable(p.kind)) return error.UnknownField;
    const part = for (wardrobe.Model.of(p.kind).parts()) |part| {
        if (std.mem.eql(u8, partKey(part), key[0..dot])) break part;
    } else return error.UnknownField;
    const t = p.tailoring.at(part);
    inline for (comptime std.meta.fieldNames(wardrobe.Material)) |name| if (std.mem.eql(u8, key[dot + 1 ..], comptime styleKey(name))) {
        const field = &@field(t.values, name);
        field.* = switch (@TypeOf(field.*)) {
            u8 => try std.fmt.parseInt(u8, text, 10),
            else => |E| std.meta.stringToEnum(E, text) orelse return error.UnknownOption,
        };
        t.set.insert(@field(wardrobe.Trait, name));
        return;
    };
    return error.UnknownField;
}

fn readStyle(p: *Placement, key: []const u8, text: []const u8) !void {
    switch (p.kind.styled() orelse return error.UnknownField) {
        inline else => |m| {
            const O = @FieldType(gen.Style, @tagName(m));
            var own: O = if (p.style) |s| @field(s, @tagName(m)) else .{};
            inline for (std.meta.fields(O)) |f| if (std.mem.eql(u8, key, comptime styleKey(f.name))) {
                @field(own, f.name) = std.meta.stringToEnum(@typeInfo(f.type).optional.child, text) orelse return error.UnknownOption;
                p.style = @unionInit(gen.Style, @tagName(m), own);
                return;
            };
            return error.UnknownField;
        },
    }
}

pub const max_floor: f32 = 2 * terrain.half;
pub const min_floor: f32 = 8;
pub const default_floor: f32 = 54;
pub const max_lean: f32 = 30;
pub const min_scale: f32 = 0.2;
pub const max_scale: f32 = 4;
pub const max_lift: f32 = 1;
// An arch may lose all its voussoirs but one.
pub const max_missing: u8 = masonry.voussoirs - 1;
const masonry = @import("masonry.zig");

pub fn clampFloor(extent: f32) f32 {
    return std.math.clamp(extent, min_floor, max_floor);
}

// A floor rectangle centred on the origin, by its half extents.
pub const Floor = struct {
    hx: f32,
    hz: f32,

    pub fn of(width: f32, depth: f32) Floor {
        return .{ .hx = width / 2, .hz = depth / 2 };
    }

    pub fn inset(f: Floor, margin: f32) Floor {
        return .{ .hx = f.hx - margin, .hz = f.hz - margin };
    }

    pub fn contains(f: Floor, x: f32, z: f32) bool {
        return @abs(x) <= f.hx and @abs(z) <= f.hz;
    }

    pub fn clearance(f: Floor, x: f32, z: f32) f32 {
        return @min(f.hx - @abs(x), f.hz - @abs(z));
    }

    pub fn clamp(f: Floor, x: *f32, z: *f32) void {
        x.* = std.math.clamp(x.*, -f.hx, f.hx);
        z.* = std.math.clamp(z.*, -f.hz, f.hz);
    }
};

// Older maps can have placements outside their own floor after a resize.
pub const largest_floor = Floor.of(max_floor, max_floor);

pub const name_capacity = map_files.max_name;
pub const Name = std.BoundedArray(u8, name_capacity);

pub fn boundedName(name: []const u8) Name {
    return Name.fromSlice(name[0..@min(name.len, name_capacity)]) catch unreachable;
}

pub const World = struct {
    climate: enum { clear, showers } = .clear,
    name: Name = .{},
    floor_w: f32 = default_floor,
    floor_d: f32 = default_floor,
    start: Start = .{},
    placements: std.ArrayListUnmanaged(Placement) = .{},
    next_id: u32 = unplaced_id + 1,
    terrain: terrain.Grid = .{},

    pub fn deinit(w: *World) void {
        w.placements.deinit(gpa);
        w.* = .{};
    }

    pub fn clone(w: *const World) !World {
        var copy = w.*;
        copy.placements = try w.placements.clone(gpa);
        return copy;
    }

    pub fn halfX(w: *const World) f32 {
        return w.floor_w / 2;
    }

    pub fn halfZ(w: *const World) f32 {
        return w.floor_d / 2;
    }

    pub fn floor(w: *const World) Floor {
        return .of(w.floor_w, w.floor_d);
    }

    pub fn setName(w: *World, name: []const u8) void {
        w.name = boundedName(name);
    }

    pub fn add(w: *World, placement: Placement) !u32 {
        var p = placement;
        p.id = w.next_id;
        w.next_id += 1;
        try w.placements.append(gpa, p);
        return p.id;
    }

    // Placements stay in id order (`add` appends, undo re-inserts where they were), so a binary probe
    // almost always lands; the scan keeps it right if that order ever breaks.
    pub fn indexOf(w: *const World, id: u32) ?usize {
        const items = w.placements.items;
        var lo: usize = 0;
        var hi: usize = items.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (items[mid].id == id) return mid;
            if (items[mid].id < id) lo = mid + 1 else hi = mid;
        }
        for (items, 0..) |p, i| if (p.id == id) return i;
        return null;
    }

    pub fn get(w: *World, id: u32) ?*Placement {
        return &w.placements.items[w.indexOf(id) orelse return null];
    }

    pub fn at(w: *const World, id: u32) ?Placement {
        return w.placements.items[w.indexOf(id) orelse return null];
    }

    pub fn count(w: *const World, kind: Kind) usize {
        var n: usize = 0;
        for (w.placements.items) |p| n += @intFromBool(p.kind == kind);
        return n;
    }

    pub fn write(w: *const World, out: anytype) !void {
        try out.print("version: {d}\n", .{version});
        if (w.name.len > 0) try out.print("name: {s}\n", .{w.name.constSlice()});
        try out.print("floor: {d} {d}\n", .{ w.floor_w, w.floor_d });
        if (w.climate != .clear) try out.print("climate: {s}\n", .{@tagName(w.climate)});
        try out.print("start: {d} {d} {d}\n", .{ w.start.x, w.start.z, w.start.yaw });
        inline for (comptime std.enums.values(terrain.Grid.Layer)) |layer| {
            const name = @tagName(layer);
            const blank = comptime @field(terrain.Grid{}, name)[0];
            for (0..terrain.side) |j| try writeRow(out, rowKey(layer), terrain.row(&@field(w.terrain, name), j), j, blank);
        }
        for (w.placements.items) |p| {
            try out.print("at: {s} {d} {d} {d}", .{ @tagName(p.kind), p.x, p.z, p.yaw });
            if (p.kind.scaled()) try out.print(" {d}", .{p.scale});
            for (fieldsOf(p.kind)) |field| try writeField(p, field, out);
            try writeStyle(p.style, out);
            try writeTailoring(p, out);
            try out.writeByte('\n');
        }
    }

    pub fn text(w: *const World) ![]u8 {
        var list = std.ArrayList(u8).init(gpa);
        errdefer list.deinit();
        try w.write(list.writer());
        return list.toOwnedSlice();
    }
};

pub const ParseError = error{
    MissingVersion,
    UnsupportedVersion,
    UnknownKey,
    UnknownKind,
    UnknownField,
    UnknownOption,
    MissingValue,
    ExtraValue,
    FloorOutOfRange,
    ValueOutOfRange,
    OutOfMemory,
    InvalidCharacter,
    Overflow,
};

fn nextNumber(tokens: *std.mem.TokenIterator(u8, .any)) ![]const u8 {
    return tokens.next() orelse error.MissingValue;
}

pub fn parse(source: []const u8) ParseError!World {
    var w = World{};
    errdefer w.deinit();
    var seen_version = false;
    const bom = "\xEF\xBB\xBF";
    var lines = std.mem.splitScalar(u8, if (std.mem.startsWith(u8, source, bom)) source[bom.len..] else source, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return error.UnknownKey;
        const key = line[0..colon];
        const rest = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (!seen_version) {
            if (!std.mem.eql(u8, key, "version")) return error.MissingVersion;
            const v = try std.fmt.parseInt(u32, rest, 10);
            if (v == 0 or v > version) return error.UnsupportedVersion;
            seen_version = true;
            continue;
        }
        var tokens = std.mem.tokenizeAny(u8, rest, " \t");
        if (std.mem.eql(u8, key, "name")) {
            w.setName(rest);
        } else if (std.mem.eql(u8, key, "climate")) {
            w.climate = std.meta.stringToEnum(@TypeOf(w.climate), rest) orelse return error.UnknownOption;
        } else if (std.mem.eql(u8, key, "floor")) {
            w.floor_w = try std.fmt.parseFloat(f32, try nextNumber(&tokens));
            w.floor_d = try std.fmt.parseFloat(f32, try nextNumber(&tokens));
            if (tokens.next() != null) return error.ExtraValue;
            for ([_]f32{ w.floor_w, w.floor_d }) |extent| if (!within(.{ min_floor, max_floor }, extent)) return error.FloorOutOfRange;
        } else if (std.mem.eql(u8, key, "start")) {
            w.start.x = try std.fmt.parseFloat(f32, try nextNumber(&tokens));
            w.start.z = try std.fmt.parseFloat(f32, try nextNumber(&tokens));
            if (tokens.next()) |yaw| w.start.yaw = try std.fmt.parseFloat(f32, yaw);
            if (tokens.next() != null) return error.ExtraValue;
            if (!std.math.isFinite(w.start.yaw) or !largest_floor.contains(w.start.x, w.start.z)) return error.ValueOutOfRange;
        } else if (std.mem.eql(u8, key, "at")) {
            _ = try w.add(try parsePlacement(&tokens));
        } else if (layerOf(key)) |layer| switch (layer) {
            inline else => |l| try parseRow(&@field(w.terrain, @tagName(l)), &tokens, cellParser(l)),
        } else return error.UnknownKey;
    }
    if (!seen_version) return error.MissingVersion;
    return w;
}

// A row of cells as runs: `value*count`, with `_` for no water and covers by name.
fn writeRow(out: anytype, key: []const u8, row: anytype, j: usize, blank: std.meta.Elem(@TypeOf(row))) !void {
    const T = @TypeOf(blank);
    if (std.mem.allEqual(T, row, blank)) return;
    try out.print("{s}: {d}", .{ key, j });
    var i: usize = 0;
    while (i < row.len) {
        var n: usize = 1;
        while (i + n < row.len and row[i + n] == row[i]) n += 1;
        if (T == terrain.Cover) {
            try out.print(" {s}", .{@tagName(row[i])});
        } else if (row[i] == terrain.dry) try out.writeAll(" _") else try out.print(" {d}", .{row[i]});
        if (n > 1) try out.print("*{d}", .{n});
        i += n;
    }
    try out.writeByte('\n');
}

fn rowKey(comptime layer: terrain.Grid.Layer) []const u8 {
    return if (layer == .levels) "ground" else @tagName(layer);
}

fn layerOf(key: []const u8) ?terrain.Grid.Layer {
    inline for (comptime std.enums.values(terrain.Grid.Layer)) |layer| if (std.mem.eql(u8, key, rowKey(layer))) return layer;
    return null;
}

fn cellParser(comptime layer: terrain.Grid.Layer) fn ([]const u8) ParseError!std.meta.Elem(@FieldType(terrain.Grid, @tagName(layer))) {
    return switch (layer) {
        .levels => parseLevel,
        .water => parseWater,
        .cover => parseCover,
    };
}

fn parseLevel(text: []const u8) ParseError!i8 {
    const level = try std.fmt.parseInt(i8, text, 10);
    if (level < terrain.min_level or level > terrain.max_level) return error.ValueOutOfRange;
    return level;
}

fn parseWater(text: []const u8) ParseError!i8 {
    return if (std.mem.eql(u8, text, "_")) terrain.dry else parseLevel(text);
}

fn parseCover(text: []const u8) ParseError!terrain.Cover {
    return std.meta.stringToEnum(terrain.Cover, text) orelse error.UnknownOption;
}

fn parseRow(grid: anytype, tokens: *std.mem.TokenIterator(u8, .any), comptime cell: anytype) ParseError!void {
    const j = try std.fmt.parseInt(usize, try nextNumber(tokens), 10);
    if (j >= terrain.side) return error.ValueOutOfRange;
    const row = terrain.row(grid, j);
    var i: usize = 0;
    while (tokens.next()) |token| {
        const star = std.mem.indexOfScalar(u8, token, '*');
        const value = try cell(token[0 .. star orelse token.len]);
        const n = if (star) |s| try std.fmt.parseInt(usize, token[s + 1 ..], 10) else 1;
        if (n == 0 or n > row.len - i) return error.ValueOutOfRange;
        @memset(row[i .. i + n], value);
        i += n;
    }
    if (i != row.len) return error.MissingValue;
}

fn parsePlacement(tokens: *std.mem.TokenIterator(u8, .any)) ParseError!Placement {
    const kind = std.meta.stringToEnum(Kind, tokens.next() orelse return error.MissingValue) orelse return error.UnknownKind;
    var p = Placement{
        .kind = kind,
        .x = try std.fmt.parseFloat(f32, try nextNumber(tokens)),
        .z = try std.fmt.parseFloat(f32, try nextNumber(tokens)),
    };
    var positional: usize = 0;
    while (tokens.next()) |token| {
        if (std.mem.indexOfScalar(u8, token, '=')) |eq| {
            const key = token[0..eq];
            const field = for (fieldsOf(kind)) |f| {
                if (std.mem.eql(u8, field_names.get(f), key)) break f;
            } else null;
            if (field) |f|
                try readField(&p, f, token[eq + 1 ..])
            else if (std.mem.indexOfScalar(u8, key, '.') != null)
                try readTailoring(&p, key, token[eq + 1 ..])
            else
                try readStyle(&p, key, token[eq + 1 ..]);
            positional = 2;
            continue;
        }
        switch (positional) {
            0 => p.yaw = try std.fmt.parseFloat(f32, token),
            1 => if (kind.scaled()) {
                p.scale = try std.fmt.parseFloat(f32, token);
            } else return error.ExtraValue,
            else => return error.ExtraValue,
        }
        positional += 1;
    }
    if (!accepted(p)) return error.ValueOutOfRange;
    return p;
}

fn within(r: [2]f32, value: f32) bool {
    return value >= r[0] and value <= r[1];
}

const scale_limits = [2]f32{ min_scale, max_scale };

// Bounds for the numeric fields; the editor's gauges clamp to the same ones.
pub fn limits(kind: Kind, field: Field) ?[2]f32 {
    // A ramp's run is its half length along the climb, kept gentle enough to walk; `d` is its half width.
    if (kind == .ramp) return switch (field) {
        .w => .{ 1.5, 8 },
        .d => .{ 0.25, 6 },
        else => null,
    };
    return switch (field) {
        .lean => .{ 0, max_lean },
        .lift => .{ -max_lift, max_lift },
        .w => .{ 0.3, 4 },
        .d => .{ 0.2, 1.5 },
        .top => .{ 0.8, 5 },
        .missing => .{ 0, max_missing },
        .lean_dir, .seed, .mirror => null,
    };
}

fn numberOf(p: Placement, field: Field) f32 {
    return if (field == .missing) @floatFromInt(p.shape.missing) else floatValue(p, field);
}

fn setNumber(p: *Placement, field: Field, value: f32) void {
    if (field == .missing) p.shape.missing = @intFromFloat(value) else floatOf(p, field).?.* = value;
}

fn accepted(p: Placement) bool {
    if (!std.math.isFinite(p.yaw) or !std.math.isFinite(p.lean_dir)) return false;
    if (!largest_floor.contains(p.x, p.z) or !within(scale_limits, p.scale)) return false;
    for (fieldsOf(p.kind)) |f| if (limits(p.kind, f)) |r| if (!within(r, numberOf(p, f))) return false;
    return !(p.kind == .arch and p.shape.top < masonry.archMinTop(p.shape.w));
}

// Pulls every value `accepted` checks, but the position, back inside its range; the angles wrap.
pub fn clampFields(p: *Placement) void {
    p.yaw = @mod(p.yaw, 360);
    p.lean_dir = @mod(p.lean_dir, 360);
    p.scale = std.math.clamp(p.scale, scale_limits[0], scale_limits[1]);
    for (fieldsOf(p.kind)) |f| if (limits(p.kind, f)) |r| setNumber(p, f, std.math.clamp(numberOf(p.*, f), r[0], r[1]));
    if (p.kind == .arch) p.shape.top = @max(p.shape.top, masonry.archMinTop(p.shape.w));
}

pub const shipping = @import("worlds").maps;
pub const fixtures = @import("worlds").fixtures;
pub const fixture_map = map_files.fixture_prefix ++ "fixture";
pub const terrain_fixture = map_files.fixture_prefix ++ "terrain";
pub const shore_fixture = map_files.fixture_prefix ++ "shore";
pub const cliffs_fixture = map_files.fixture_prefix ++ "cliffs";
pub const app_name = "Wanderer";

pub fn bundled(name: []const u8) ?[]const u8 {
    for (shipping) |map| if (std.mem.eql(u8, map.name, name)) return map.text;
    for (fixtures) |map| if (std.mem.eql(u8, map.name, name)) return map.text;
    return null;
}

// The first shipping map, or an empty floor while none are authored.
pub fn startingMap() !World {
    return parse(bundled(startingName() orelse return .{}).?);
}

pub fn startingName() ?[]const u8 {
    return if (shipping.len > 0) shipping[0].name else null;
}

pub fn loadBundled(name: []const u8) !World {
    return parse(bundled(name) orelse return error.FileNotFound);
}

const map_files = @import("map_files.zig");
const dir_name = map_files.dir_name;
const extension = map_files.extension;
const max_bytes = 8 * 1024 * 1024;

pub fn isTestMap(path: []const u8) bool {
    return map_files.isFixture(std.fs.path.basename(path));
}

pub fn readFile(dir: std.fs.Dir, path: []const u8) !World {
    const data = try dir.readFileAlloc(gpa, path, max_bytes);
    defer gpa.free(data);
    return parse(data);
}

pub fn writeFile(w: *const World, dir: std.fs.Dir, path: []const u8) !void {
    if (builtin.is_test and !isTestMap(path)) return error.TestsWriteOnlyTestMaps;
    if (std.fs.path.dirname(path)) |parent| try dir.makePath(parent);
    try writeAtomic(dir, path, w, World.write);
}

pub fn writeAtomic(dir: std.fs.Dir, path: []const u8, context: anytype, comptime fill: anytype) !void {
    var file = try dir.atomicFile(path, .{});
    defer file.deinit();
    var buffered = std.io.bufferedWriter(file.file.writer());
    try fill(context, buffered.writer());
    try buffered.flush();
    try file.finish();
}

// `sub` inside the checkout when running from one, the app-data folder otherwise.
pub fn storeDir(root: ?std.fs.Dir, sub: []const u8, create: bool) !std.fs.Dir {
    return if (root) |r| r.openDir(sub, .{}) else appDataDir(create);
}

fn appDataDir(create: bool) !std.fs.Dir {
    const path = try std.fs.getAppDataDir(gpa, app_name);
    defer gpa.free(path);
    if (create) try std.fs.cwd().makePath(path);
    return std.fs.openDirAbsolute(path, .{});
}

// The checkout's worlds folder when running from source, the app-data folder otherwise.
pub const Store = struct {
    root: ?std.fs.Dir,

    fn base(s: *const Store, create: bool) !std.fs.Dir {
        return storeDir(s.root, ".", create);
    }

    pub const Path = [dir_name.len + 1 + name_capacity + extension.len]u8;

    pub fn relative(buffer: *Path, name: []const u8) ![]const u8 {
        return std.fmt.bufPrint(buffer, map_files.path_format, .{name});
    }

    // The store's name for the map file at `path`, or null when that file is not the one the name saves to.
    pub fn nameOf(s: *const Store, path: []const u8) ?[]const u8 {
        const name = std.fs.path.stem(path);
        var buffer: Path = undefined;
        const own = relative(&buffer, name) catch return null;
        var dir = s.base(false) catch return null;
        defer dir.close();
        var a: [std.fs.max_path_bytes]u8 = undefined;
        var b: [std.fs.max_path_bytes]u8 = undefined;
        const want = dir.realpath(own, &a) catch return null;
        const got = std.fs.cwd().realpath(path, &b) catch return null;
        return if (std.mem.eql(u8, want, got)) name else null;
    }

    pub fn load(s: *const Store, name: []const u8) !World {
        var buffer: Path = undefined;
        const path = try relative(&buffer, name);
        if (s.base(false)) |opened| {
            var dir = opened;
            defer dir.close();
            // A map on disk that fails to load must not be replaced by the bundled copy, which a save would then write over it.
            if (readFile(dir, path)) |w| return w else |err| if (err != error.FileNotFound) return err;
        } else |err| if (err != error.FileNotFound) return err;
        return loadBundled(name);
    }

    pub fn list(s: *const Store, allocator: std.mem.Allocator) ![][]const u8 {
        var names = std.ArrayList([]const u8).init(allocator);
        errdefer {
            for (names.items) |n| allocator.free(n);
            names.deinit();
        }
        for (shipping ++ fixtures) |map| {
            try names.ensureUnusedCapacity(1);
            names.appendAssumeCapacity(try allocator.dupe(u8, map.name));
        }
        if (s.base(false)) |opened| {
            var root = opened;
            defer root.close();
            try map_files.appendNames(root, allocator, &names, name_capacity);
        } else |err| if (err != error.FileNotFound) return err;
        map_files.sortNames(names.items);
        var unique: usize = 0;
        for (names.items) |n| {
            if (unique > 0 and std.mem.eql(u8, names.items[unique - 1], n)) {
                allocator.free(n);
                continue;
            }
            names.items[unique] = n;
            unique += 1;
        }
        names.shrinkRetainingCapacity(unique);
        return names.toOwnedSlice();
    }

    pub fn save(s: *const Store, w: *const World, name: []const u8) !void {
        var buffer: Path = undefined;
        const path = try relative(&buffer, name);
        var dir = try s.base(true);
        defer dir.close();
        try writeFile(w, dir, path);
    }
};

test "listing maps reports an unusable worlds directory" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = dir_name, .data = "" });
    const store = Store{ .root = tmp.dir };
    if (store.list(std.testing.allocator)) |names| {
        defer std.testing.allocator.free(names);
        for (names) |name| std.testing.allocator.free(name);
        return error.ExpectedDirectoryError;
    } else |err| try std.testing.expect(err != error.FileNotFound);
}

test "a world round-trips every field through its text form" {
    var w = World{};
    defer w.deinit();
    w.setName("Round Trip");
    w.floor_w = 40;
    w.floor_d = 32;
    w.start = .{ .x = 1.25, .z = -3.5, .yaw = 90 };
    _ = try w.add(.{ .kind = .tree, .x = -11.2, .z = 6.4, .yaw = 212, .scale = 1.04, .lean = 2.5, .lean_dir = 140, .seed = 88213, .lift = -0.05 });
    _ = try w.add(.{ .kind = .arch, .x = 9.8, .z = -2.8, .yaw = 37.5, .shape = .{ .w = 1.68, .d = 0.46, .top = 3.03, .missing = 4, .mirror = true }, .seed = 7 });
    _ = try w.add(.{ .kind = .pib, .x = -11.5, .z = 2, .yaw = 90 });
    _ = try w.add(.{ .kind = .gate, .x = 0, .z = -7.6, .seed = 3 });
    _ = try w.add(.{ .kind = .grass, .x = 0.1, .z = 0.2, .scale = 0.8 });
    _ = try w.add(.{ .kind = .tree, .x = 3, .z = 4, .seed = 9, .style = .{ .tree = .{ .crown = .weeping, .leaf_shape = .lance } } });
    _ = try w.add(.{ .kind = .snag, .x = -3, .z = 4, .seed = 9, .style = .{ .snag = .{ .roots = .buttressed } } });
    w.climate = .showers;
    const written = try w.text();
    defer gpa.free(written);
    try std.testing.expect(std.mem.indexOf(u8, written, "seed=9 crown=weeping leafShape=lance\n") != null);
    var back = try parse(written);
    defer back.deinit();
    try std.testing.expectEqualStrings(w.name.constSlice(), back.name.constSlice());
    try std.testing.expectEqual(w.climate, back.climate);
    try std.testing.expectEqual(w.floor_w, back.floor_w);
    try std.testing.expectEqual(w.floor_d, back.floor_d);
    try std.testing.expectEqual(w.start, back.start);
    try std.testing.expectEqual(w.placements.items.len, back.placements.items.len);
    for (w.placements.items, back.placements.items) |a, b| try std.testing.expect(a.same(b));
}

test "an object's own look round-trips as part.trait keys and foreign parts or traits are load errors" {
    var w = World{};
    defer w.deinit();
    var tree = Placement{ .kind = .tree, .x = 1, .z = 2, .seed = 4 };
    tree.tailoring.at(.leaves).adopt(.{ .red = 0, .green = 0, .blue = 0 }, .{ .red = 120, .green = 0, .blue = 0, .pattern = .moss, .hue_low = 40 });
    var bloat = Placement{ .kind = .bloat, .x = -1, .z = 0 };
    bloat.tailoring.at(.bloat_eye).adopt(.{ .red = 0, .green = 0, .blue = 0 }, .{ .red = 0, .green = 9, .blue = 0 });
    _ = try w.add(tree);
    _ = try w.add(bloat);
    _ = try w.add(.{ .kind = .gate, .x = 0, .z = -7, .seed = 3 });
    const written = try w.text();
    defer gpa.free(written);
    try std.testing.expect(std.mem.indexOf(u8, written, " seed=4 leaves.pattern=moss leaves.red=120 leaves.hueLow=40\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, written, "at: bloat -1 0 0 bloatEye.green=9\n") != null);
    var back = try parse(written);
    defer back.deinit();
    for (w.placements.items, back.placements.items) |a, b| try std.testing.expect(a.same(b));
    try std.testing.expectError(error.UnknownField, parse("version: 3\nat: tree 0 0 0 1 stone.red=3\n"));
    try std.testing.expectError(error.UnknownField, parse("version: 3\nat: tree 0 0 0 1 bark.shine=3\n"));
    try std.testing.expectError(error.UnknownField, parse("version: 3\nat: ramp 0 0 0 w=2 d=1 moss.red=3\n"));
    try std.testing.expectError(error.UnknownOption, parse("version: 3\nat: tree 0 0 0 1 bark.pattern=plaid\n"));
    try std.testing.expectError(error.Overflow, parse("version: 3\nat: tree 0 0 0 1 bark.red=256\n"));
}

test "ground, water and cover rows round-trip as runs and malformed rows are load errors" {
    var w = World{};
    defer w.deinit();
    for (10..20) |i| w.terrain.levels[5 * terrain.side + i] = 1;
    w.terrain.levels[127 * terrain.side] = terrain.min_level;
    for (30..40) |i| w.terrain.water[6 * terrain.side + i] = 0;
    for (2..6) |i| w.terrain.cover[7 * terrain.side + i] = .dark_dirt;
    w.terrain.cover[7 * terrain.side + 6] = .light_grass;
    _ = try w.add(.{ .kind = .ramp, .x = 2, .z = -3, .yaw = 90, .shape = .{ .w = 2.5, .d = 1 } });
    _ = try w.add(.{ .kind = .ladder, .x = 4.25, .z = 1.75, .yaw = 180 });
    const written = try w.text();
    defer gpa.free(written);
    try std.testing.expect(std.mem.indexOf(u8, written, "ground: 5 0*10 1*10 0*108\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, written, "water: 6 _*30 0*10 _*88\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, written, "cover: 7 moss*2 dark_dirt*4 light_grass moss*121\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, written, "cover: 8") == null);
    var back = try parse(written);
    defer back.deinit();
    try std.testing.expect(std.meta.eql(w.terrain, back.terrain));
    for (w.placements.items, back.placements.items) |a, b| try std.testing.expect(a.same(b));
    for ([_][]const u8{ "ground: 128 0*128", "ground: 0 9*128", "ground: 0 0*129", "water: 0 _*127 5" }) |line| {
        var text: [64]u8 = undefined;
        try std.testing.expectError(error.ValueOutOfRange, parse(try std.fmt.bufPrint(&text, "version: 2\n{s}\n", .{line})));
    }
    try std.testing.expectError(error.MissingValue, parse("version: 2\nground: 0 0*100\n"));
    try std.testing.expectError(error.ValueOutOfRange, parse("version: 2\nat: ramp 0 0 0 w=0.5 d=1\n"));
    try std.testing.expectError(error.UnknownOption, parse("version: 3\ncover: 0 moss*127 sand\n"));
    try std.testing.expectError(error.MissingValue, parse("version: 3\ncover: 0 dirt*127\n"));
}

test "unknown keys, kinds and fields are load errors and old versions are refused only when newer" {
    try std.testing.expectError(error.MissingVersion, parse("floor: 10 10\n"));
    try std.testing.expectError(error.UnsupportedVersion, parse("version: 99\n"));
    try std.testing.expectError(error.UnknownKey, parse("version: 1\nweather: rain\n"));
    try std.testing.expectError(error.UnknownKind, parse("version: 1\nat: dragon 0 0\n"));
    try std.testing.expectError(error.UnknownField, parse("version: 1\nat: pib 0 0 0 missing=2\n"));
    try std.testing.expectError(error.ExtraValue, parse("version: 1\nat: pib 0 0 0 1\n"));
    try std.testing.expectError(error.UnknownOption, parse("version: 2\nat: tree 0 0 0 1 crown=bushy\n"));
    try std.testing.expectError(error.UnknownField, parse("version: 2\nat: snag 0 0 0 1 leafShape=oval\n"));
    try std.testing.expectError(error.UnknownField, parse("version: 2\nat: grass 0 0 0 1 blade=broad\n"));
    try std.testing.expectError(error.FloorOutOfRange, parse("version: 1\nfloor: 100 10\n"));
    for ([_][]const u8{ "start: nan 0", "start: 40 0", "at: pib 300000000 0", "at: tree 0 0 0 1 lean=31", "at: tree 0 0 0 5", "at: brazier 0 0 0 1 lift=2", "at: arch 0 0 0 1 w=4.5 d=0.5 top=3","at: wall 0 0 inf 1 w=1 d=0.4 top=2", "at: tree 0 0 0 0", "at: arch 1 2", "at: wall 0 0 0 1 w=1.6 d=-0.4 top=2", "at: arch 0 0 0 1 w=1.7 d=0.5 top=3 missing=10" }) |line| {
        var text: [96]u8 = undefined;
        try std.testing.expectError(error.ValueOutOfRange, parse(try std.fmt.bufPrint(&text, "version: 1\n{s}\n", .{line})));
    }
    var w = try parse("version: 1\nat: arch 1 2 w=1.7 d=0.5 top=3\n");
    defer w.deinit();
    try std.testing.expectEqual(@as(f32, 0), w.placements.items[0].yaw);
    try std.testing.expectEqual(@as(f32, 1), w.placements.items[0].scale);
}

test "style keys never shadow a field's key" {
    inline for (std.meta.fields(gen.Style)) |model| inline for (std.meta.fields(model.type)) |row| {
        for (field_names.values) |name| try std.testing.expect(!std.mem.eql(u8, name, comptime styleKey(row.name)));
    };
}

test "a clamped placement is one a load accepts" {
    for (std.enums.values(Kind)) |kind| for ([_]f32{ -1e6, 1e6 }) |extreme| {
        var p = Placement{ .kind = kind, .x = 0, .z = 0, .yaw = extreme, .lean = extreme, .lean_dir = extreme, .scale = extreme, .lift = extreme, .shape = .{ .w = extreme, .d = extreme, .top = extreme, .missing = std.math.maxInt(u8) } };
        try std.testing.expect(!accepted(p));
        clampFields(&p);
        try std.testing.expect(accepted(p));
    };
}

test "every bundled map parses" {
    for (shipping ++ fixtures) |map| {
        var w = try parse(map.text);
        w.deinit();
    }
    try std.testing.expect(bundled(fixture_map) != null);
}

test "tests refuse to write a shipping map" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var w = World{};
    try std.testing.expectError(error.TestsWriteOnlyTestMaps, writeFile(&w, tmp.dir, "worlds/meadow.world"));
    try writeFile(&w, tmp.dir, "worlds/test_empty.world");
    var back = try readFile(tmp.dir, "worlds/test_empty.world");
    back.deinit();
}
