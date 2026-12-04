const std = @import("std");

pub const Tree = struct {
    trunk: enum { bent, straight, windswept } = .bent,
    branching: enum { spiral, opposite_pairs, whorled } = .spiral,
    crown: enum { natural, spreading, upright, weeping } = .natural,
    leaf_shape: enum { pads, oval, lance, lobed, fan } = .pads,
    arrangement: enum { tip_cluster, alternate, opposite, whorled } = .tip_cluster,
    fullness: enum { sparse, natural, dense } = .natural,
    leaf_size: enum { small, medium, large } = .medium,
    trunk_height: enum { short, medium, tall } = .medium,
    bough_height: enum { low, middle, high } = .middle,
    seed_variation: u16 = 0,
};

pub const Snag = struct {
    trunk: enum { twisted, straight, leaning } = .twisted,
    limbs: enum { jagged, reaching, drooping } = .jagged,
    crown: enum { split, splintered, single_spike } = .split,
    roots: enum { natural, buttressed, shallow } = .natural,
    seed_variation: u16 = 0,
};

pub const Grass = struct {
    tuft: enum { mixed, sprigs, clumps } = .mixed,
    arrangement: enum { fan, radial, swept } = .fan,
    blade: enum { tapered, broad, needle } = .tapered,
    bend: enum { natural, upright, arching } = .natural,
    seed_variation: u16 = 0,
};

pub const Kind = enum { tree, snag, grass };

const controls = @import("controls.zig");

fn rowField(comptime R: type, row: usize) std.meta.FieldEnum(R) {
    return @enumFromInt(row);
}

// A recipe's choice rows, each null where the placement follows the shared recipe.
pub fn Override(comptime R: type) type {
    const fields = std.meta.fields(R);
    var out: [fields.len]std.builtin.Type.StructField = undefined;
    var n: usize = 0;
    for (fields) |f| {
        if (@typeInfo(f.type) != .@"enum") continue;
        const unset: ?f.type = null;
        out[n] = .{ .name = f.name, .type = ?f.type, .default_value_ptr = &unset, .is_comptime = false, .alignment = @alignOf(?f.type) };
        n += 1;
    }
    const final = out[0..n].*;
    return @Type(.{ .@"struct" = .{ .layout = .auto, .fields = &final, .decls = &.{}, .is_tuple = false } });
}

// One tree's own generator choices; a placement holds one only while some row is set.
pub const Style = union(enum) {
    tree: Override(Tree),
    snag: Override(Snag),

    pub const Model = std.meta.Tag(Style);

    pub fn rows(model: Model) []const [:0]const u8 {
        return switch (model) {
            inline else => |m| std.meta.fieldNames(@FieldType(Style, @tagName(m))),
        };
    }

    fn Rows(comptime m: Model) type {
        return @FieldType(Style, @tagName(m));
    }

    fn rowsOf(style: ?Style, comptime m: Model) Rows(m) {
        return if (style) |s| switch (s) {
            m => |own| own,
            else => .{},
        } else .{};
    }

    fn of(comptime m: Model, own: Rows(m)) ?Style {
        return if (std.meta.eql(own, Rows(m){})) null else @unionInit(Style, @tagName(m), own);
    }

    // The style with one row stepped through its options, "follow the shared recipe" sitting between the last and the first.
    pub fn stepped(style: ?Style, model: Model, row: usize, forward: bool) ?Style {
        switch (model) {
            inline else => |m| {
                var own = rowsOf(style, m);
                switch (rowField(Rows(m), row)) {
                    inline else => |field| {
                        const slot = &@field(own, @tagName(field));
                        const T = @typeInfo(@TypeOf(slot.*)).optional.child;
                        const options = std.enums.values(T);
                        const last = options.len - 1;
                        slot.* = if (slot.*) |current| next: {
                            const i = std.mem.indexOfScalar(T, options, current).?;
                            break :next if (forward) (if (i == last) null else options[i + 1]) else (if (i == 0) null else options[i - 1]);
                        } else options[if (forward) 0 else last];
                    },
                }
                return of(m, own);
            },
        }
    }

    pub fn adopt(style: *?Style, from: ?Style, model: Model, row: usize) void {
        switch (model) {
            inline else => |m| {
                var own = rowsOf(style.*, m);
                switch (rowField(Rows(m), row)) {
                    inline else => |field| @field(own, @tagName(field)) = @field(rowsOf(from, m), @tagName(field)),
                }
                style.* = of(m, own);
            },
        }
    }

    // The row's option as the placement grows it, and whether the placement sets it itself.
    pub fn shown(style: ?Style, recipes: Recipes, model: Model, row: usize, buf: []u8) Shown {
        switch (model) {
            inline else => |m| {
                const grown = @field(recipes.with(style), @tagName(m));
                switch (rowField(Rows(m), row)) {
                    inline else => |field| return .{
                        .label = display(@tagName(@field(grown, @tagName(field))), buf),
                        .set = @field(rowsOf(style, m), @tagName(field)) != null,
                    },
                }
            },
        }
    }

    pub const Shown = struct { label: [:0]const u8, set: bool };
};

pub const Recipes = struct {
    tree: Tree = .{},
    snag: Snag = .{},
    grass: Grass = .{},

    pub fn with(recipes: Recipes, style: ?Style) Recipes {
        var out = recipes;
        switch (style orelse return out) {
            inline else => |own, model| {
                const recipe = &@field(out, @tagName(model));
                inline for (std.meta.fields(@TypeOf(own))) |f| {
                    if (@field(own, f.name)) |choice| @field(recipe, f.name) = choice;
                }
            },
        }
        return out;
    }

    pub fn sameTrunks(a: Recipes, b: Recipes) bool {
        return a.matches(b, .tree) and a.matches(b, .snag);
    }

    pub fn matches(a: Recipes, b: Recipes, kind: Kind) bool {
        return switch (kind) {
            inline else => |k| std.meta.eql(@field(a, @tagName(k)), @field(b, @tagName(k))),
        };
    }

    pub fn step(recipes: *Recipes, kind: Kind, row: usize, forward: bool) void {
        switch (kind) {
            inline else => |k| {
                const recipe = &@field(recipes, @tagName(k));
                switch (rowField(@TypeOf(recipe.*), row)) {
                    inline else => |field| {
                        const selected = &@field(recipe, @tagName(field));
                        selected.* = if (@TypeOf(selected.*) == u16)
                            (if (forward) selected.* +% 1 else selected.* -% 1)
                        else
                            controls.cycle(@TypeOf(selected.*), selected.*, forward);
                    },
                }
            },
        }
    }

    pub fn description(recipes: Recipes, kind: Kind, row: usize) [:0]const u8 {
        const seed = "Vary each specimen at its\nexisting site.";
        return switch (kind) {
            .tree => switch (rowField(Tree, row)) {
                .trunk => "Shape the main stem\nfrom root to crown.",
                .branching => switch (recipes.tree.branching) {
                    .spiral => "Successive branches turn\naround the trunk.",
                    .opposite_pairs => "Two branches share a level\nand grow in opposite directions.",
                    .whorled => "Three branches radiate\nfrom each trunk level.",
                },
                .crown => "Change how far branches\nreach, rise or hang.",
                .leaf_shape => "Set the outline and fold\nof each leaf.",
                .arrangement => switch (recipes.tree.arrangement) {
                    .tip_cluster => "Group leaves at the\nend of each branch.",
                    .alternate => "Place one leaf per node,\nalternating sides.",
                    .opposite => "Place a pair of leaves\nacross from one another.",
                    .whorled => "Grow three leaves around\neach node along the shoot.",
                },
                .fullness => "Change the number of leaf\ngroups on each shoot.",
                .trunk_height => "Set the height of the stem.",
                .bough_height => "Move the bough attachments\nup or down the stem.",
                .leaf_size => "Scale leaves around\ntheir attachment points.",
                .seed_variation => seed,
            },
            .snag => switch (rowField(Snag, row)) {
                .trunk => "Change the path of\nthe broken trunk.",
                .limbs => "Angle the dead limbs\nalong their length.",
                .crown => "Change the number of\nprongs at the break.",
                .roots => "Shape the exposed roots\nwhere they meet the ground.",
                .seed_variation => seed,
            },
            .grass => switch (rowField(Grass, row)) {
                .tuft => "Choose a mix of tuft sizes\nor a single growth habit.",
                .arrangement => "Distribute blades around\nthe base of each tuft.",
                .blade => "Change the width of each\nfolded blade.",
                .bend => "Change how far the blades\nlean away from the root.",
                .seed_variation => seed,
            },
        };
    }

    pub fn value(recipes: Recipes, kind: Kind, row: usize, buf: []u8) [:0]const u8 {
        switch (kind) {
            inline else => |k| {
                const recipe = @field(recipes, @tagName(k));
                switch (rowField(@TypeOf(recipe), row)) {
                    inline else => |field| {
                        const v = @field(recipe, @tagName(field));
                        return if (@TypeOf(v) == u16) std.fmt.bufPrintZ(buf, "{d}", .{v}) catch unreachable else display(@tagName(v), buf);
                    },
                }
            },
        }
    }
};

pub fn rows(kind: Kind) []const [:0]const u8 {
    return switch (kind) {
        inline else => |k| std.meta.fieldNames(@FieldType(Recipes, @tagName(k))),
    };
}

pub fn display(name: []const u8, buf: []u8) [:0]const u8 {
    const label = std.fmt.bufPrintZ(buf, "{s}", .{name}) catch unreachable;
    for (label) |*c| if (c.* == '_') {
        c.* = ' ';
    };
    label[0] = std.ascii.toUpper(label[0]);
    return label;
}

test "a style row steps through every option and back to following the shared recipe" {
    const crown = std.meta.fieldIndex(Override(Tree), "crown").?;
    var style: ?Style = null;
    var buf: [40]u8 = undefined;
    const shared = Recipes{ .tree = .{ .crown = .upright } };
    try std.testing.expectEqualStrings("Upright", Style.shown(style, shared, .tree, crown, &buf).label);
    for (std.enums.values(@FieldType(Tree, "crown"))) |option| {
        style = Style.stepped(style, .tree, crown, true);
        try std.testing.expectEqual(option, shared.with(style).tree.crown);
        try std.testing.expect(Style.shown(style, shared, .tree, crown, &buf).set);
        try std.testing.expectEqual(shared.tree.branching, shared.with(style).tree.branching);
    }
    style = Style.stepped(style, .tree, crown, true);
    try std.testing.expectEqual(@as(?Style, null), style);
    style = Style.stepped(style, .tree, crown, false);
    try std.testing.expectEqual(@FieldType(Tree, "crown").weeping, shared.with(style).tree.crown);
}

test "adopting one row keeps the others and an emptied style is none" {
    const crown = std.meta.fieldIndex(Override(Snag), "crown").?;
    var style: ?Style = .{ .snag = .{ .roots = .shallow } };
    Style.adopt(&style, .{ .snag = .{ .crown = .splintered, .limbs = .reaching } }, .snag, crown);
    try std.testing.expectEqual(@as(?Style, .{ .snag = .{ .roots = .shallow, .crown = .splintered } }), style);
    style = .{ .snag = .{ .crown = .single_spike } };
    Style.adopt(&style, null, .snag, crown);
    try std.testing.expectEqual(@as(?Style, null), style);
}
