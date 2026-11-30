const std = @import("std");

pub const Tree = struct {
    trunk: enum { bent, straight, windswept } = .bent,
    branching: enum { spiral, opposite_pairs, whorled } = .spiral,
    crown: enum { natural, spreading, upright, weeping } = .natural,
    leaf_shape: enum { pads, oval, lance, lobed, fan } = .pads,
    arrangement: enum { tip_cluster, alternate, opposite, whorled } = .tip_cluster,
    fullness: enum { sparse, natural, dense } = .natural,
    leaf_size: enum { small, medium, large } = .medium,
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

pub fn wrapStep(i: usize, len: usize, forward: bool) usize {
    return (i + (if (forward) @as(usize, 1) else len - 1)) % len;
}

pub fn cycle(comptime T: type, current: T, forward: bool) T {
    return stepIn(T, std.enums.values(T), current, forward);
}

pub fn stepIn(comptime T: type, items: []const T, current: T, forward: bool) T {
    const i = std.mem.indexOfScalar(T, items, current) orelse 0;
    return items[wrapStep(i, items.len, forward)];
}

fn rowField(comptime R: type, row: usize) std.meta.FieldEnum(R) {
    return @enumFromInt(row);
}

pub const Recipes = struct {
    tree: Tree = .{},
    snag: Snag = .{},
    grass: Grass = .{},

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
                            cycle(@TypeOf(selected.*), selected.*, forward);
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
