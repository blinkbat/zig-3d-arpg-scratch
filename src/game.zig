const std = @import("std");
const rl = @import("raylib");
const fx = @import("fx.zig");
const arena = @import("arena.zig");
const melee = @import("melee.zig");
const hero_motion = @import("hero_motion.zig");
const bloat_scale = @import("bloat.zig").scale;
const bloat_drip_height = @import("bloat.zig").drip_height;
const golem_model = @import("golem.zig");

pub const V = rl.Vector3;
pub const v = V.init;
pub const zero = v(0, 0, 0);
pub const tick: f32 = 1.0 / 120.0;
pub const attack_time: f32 = 0.36;
pub const heavy_time: f32 = 0.66;
pub const trail_fraction: f32 = 0.095;
const trail_ticks: usize = @intFromFloat(@ceil(@max(attack_time, heavy_time) * trail_fraction / tick));
pub const roll_time: f32 = 0.46;
pub const stagger_time: f32 = 0.46;
const fall_time: f32 = 3.6;
const roll_recovery_start: f32 = 0.68;
pub const max_hp = 100;
pub const max_stamina = 125;
pub const stamina_flash_time: f32 = 0.24;
pub const torso_y: f32 = 0.95;
pub const focus_y: f32 = 0.9;
pub const view_offset = v(0, 17.05, 15.35);
pub const view_height: f32 = 12.32;
pub const view_width: f32 = 14.036;

pub fn playCamera(target: V, fovy: f32) rl.Camera3D {
    return .{ .position = rl.math.vector3Add(target, view_offset), .target = target, .up = v(0, 1, 0), .projection = .orthographic, .fovy = fovy };
}

pub fn playViewHeight(aspect: f32) f32 {
    return @max(view_height, view_width / aspect);
}
pub const flask_count = 2;
const roll_cost: f32 = 23;
const block_cost: f32 = 20;
const sprint_recovery: f32 = 16;
const flask_heal: u8 = 55;
// The landing turns toward the aim, then the stride takes over from the dodge.
pub const roll_turn_start: f32 = 0.65;
pub const roll_exit_end: f32 = 0.96;
const aggro_range: f32 = 4.85;
const foe_spacing: f32 = 0.82;
const guard_reach: f32 = 2.05;
const quake_reach: f32 = 12;
const hit_flash: f32 = 0.14;
const hurt_flash: f32 = 0.45;
const foe_flash_visible: f32 = 0.06;
const hero_flash_visible: f32 = 0.19;
const queue_window: f32 = 0.15;
// How fast a foe falls into or out of its stride, per second.
const pace_rate: f32 = 4;
const parry_duration: f32 = 0.40;
pub const parry_open: f32 = 0.05 / parry_duration;
pub const parry_close: f32 = parry_open + 0.145 / parry_duration;

pub const Weight = struct {
    time: f32,
    cost: f32,
    contact: f32,
    advance: f32,
    rumble: f32,
    damage: u8,
    knockback: f32,
    stagger: f32,
    spray: usize,
    spray_power: f32,
    stain: f32,
};
pub const light_strike = Weight{ .time = attack_time, .cost = 16, .contact = 0.43, .advance = 0.29, .rumble = 0.18, .damage = 2, .knockback = 3.2, .stagger = 0.22, .spray = 2, .spray_power = 0.55, .stain = 0.055 };
pub const heavy_strike = Weight{ .time = heavy_time, .cost = 29, .contact = 0.58, .advance = 0.74, .rumble = 0.30, .damage = 3, .knockback = 8.8, .stagger = 0.54, .spray = 4, .spray_power = 0.8, .stain = 0.09 };
pub const light_reach: f32 = 1.85;

pub const distXZ = arena.distXZ;
pub const lengthXZ = arena.lengthXZ;

pub fn dirXZ(from: V, to: V) V {
    const d = distXZ(from, to);
    return if (d < 0.00001) zero else v((to.x - from.x) / d, 0, (to.z - from.z) / d);
}

pub fn directionOrFacing(direction: V, fallback: V) V {
    const length = lengthXZ(direction);
    return if (length > 0.08) v(direction.x / length, 0, direction.z / length) else fallback;
}

pub fn offset(p: V, dir: V, d: f32) V {
    return v(p.x + dir.x * d, p.y, p.z + dir.z * d);
}

fn travel(p: V, dir: V, amount: f32) V {
    return arena.move(p, offset(p, dir, amount));
}

fn dot(a: V, b: V) f32 {
    return a.x * b.x + a.z * b.z;
}

// Bodies further apart in height than this can't trade blows.
const level_reach: f32 = 0.9;
const cruise_height: f32 = 1.35;

fn sameLevel(a: V, b: V) bool {
    return @abs(b.y - a.y) <= level_reach;
}

fn inArc(from: V, face: V, to: V, reach: f32, cosine: f32) bool {
    return distXZ(from, to) <= reach and sameLevel(from, to) and dot(face, dirXZ(from, to)) >= cosine;
}

fn torsoStrike(from: V, face: V, to: V, reach: f32, cosine: f32) bool {
    return inArc(from, face, to, reach, cosine) and clearTorso(from, to);
}

fn clearTorso(from: V, to: V) bool {
    return arena.clearStrike(v(from.x, from.y + torso_y, from.z), v(to.x, to.y + torso_y, to.z));
}

fn drift(pos: *V, velocity: *V, drag: f32) void {
    if (velocity.x == 0 and velocity.z == 0) return;
    const next = offset(pos.*, velocity.*, tick);
    if (next.x == pos.x and next.z == pos.z) {
        velocity.* = zero;
        return;
    }
    pos.* = arena.move(pos.*, next);
    if (distXZ(next, pos.*) > 0.00001) {
        const normal = dirXZ(pos.*, next);
        velocity.* = offset(velocity.*, normal, -@max(0, dot(velocity.*, normal)));
    }
    velocity.* = offset(zero, velocity.*, 1 / (1 + drag * tick));
}

fn displace(p: V, dir: V, amount: f32, flying: bool) V {
    if (!flying) return travel(p, dir, amount);
    const next = offset(p, dir, amount);
    return if (arena.floorClearance(next) >= arena.actor_radius and arena.flightFloor(next) <= p.y) next else p;
}

fn separate(a: *V, b: *V, spacing: f32, share: f32, a_flies: bool, b_flies: bool) void {
    if (@abs(a.y - b.y) >= @import("masonry.zig").body_height) return;
    const distance = distXZ(a.*, b.*);
    if (distance >= spacing) return;
    const away = if (distance < 0.001) v(1, 0, 0) else dirXZ(b.*, a.*);
    const overlap = spacing - distance;
    a.* = displace(a.*, away, overlap * share, a_flies);
    b.* = displace(b.*, away, -overlap * (1 - share), b_flies);
}

pub const Input = struct {
    move: V = zero,
    aim: V = zero,
    combat_press: ?struct { direction: V, moving_roll: bool } = null,
    toggle_lock: bool = false,
    cycle_target: i8 = 0,
    flick_target: ?V = null,
    attack: bool = false,
    heavy: bool = false,
    roll: bool = false,
    run: bool = false,
    guard: bool = false,
    parry: bool = false,
    guard_pressed: bool = false,
    heal: bool = false,

    pub fn moving(input: Input) bool {
        return input.move.x != 0 or input.move.z != 0;
    }

    fn moveVelocity(input: Input, guarding: bool, can_run: bool) V {
        const speed: f32 = if (guarding) hero_motion.guard_speed else if (input.run and can_run) hero_motion.sprint_speed else hero_motion.walk_speed;
        return rl.math.vector3Scale(input.move, speed / @max(1, lengthXZ(input.move)));
    }

    pub fn movingRoll(input: Input) bool {
        return input.roll and lengthXZ(input.move) > 0.1;
    }

    pub fn combatDirection(input: Input) V {
        return if (input.movingRoll()) input.move else input.facingDirection();
    }

    pub fn facingDirection(input: Input) V {
        return if (lengthXZ(input.aim) > 0.12) input.aim else input.move;
    }

    pub fn requestedAction(input: Input) Action {
        return if (input.roll) .roll else if (input.heavy) .heavy else if (input.attack) .swing else if (input.parry) .parry else .idle;
    }
};

pub const FoeState = enum {
    idle,
    chase,
    windup,
    recover,
    stagger,
    parried,
    crouch,
    dash,
    fallen,

    pub fn disrupted(s: FoeState) bool {
        return switch (s) {
            .stagger, .parried, .fallen => true,
            .idle, .chase, .windup, .recover, .crouch, .dash => false,
        };
    }
};
pub const FoeKind = arena.FoeKind;
pub const FoeFamily = enum { pib, slime, bloat, golem };

// Where a blow lands around the attacker's facing, out to its reach.
pub const Zone = union(enum) {
    // A wedge: the cosine of its half-angle.
    arc: f32,
    pillar,
};

pub const Blow = struct {
    // Begun when the opponent stands between `near` and `trigger`.
    trigger: f32,
    near: f32 = 0,
    reach: f32,
    zone: Zone = .{ .arc = 0.08 },
    tell: f32,
    recover: f32,
    lunge: f32,
    damage: u8,
    // Not chosen again until this long after it lands.
    cooldown: f32 = 0,
};
pub const max_blows = 3;

pub const GolemBlow = enum { whack, sweep, slam };
pub fn golemCommit(blow: GolemBlow) f32 {
    return 1 - @as(f32, switch (blow) { .whack => 0.10, .sweep => 0.32, .slam => 0.15 }) / golem_blows.get(blow).tell;
}
pub fn golemFlight(blow: GolemBlow, progress: f32) f32 {
    const takeoff = golemCommit(blow) - 0.08;
    return std.math.clamp((progress - takeoff) / (1 - takeoff), 0, 1);
}

fn golemLeapDistance(blow: GolemBlow) f32 {
    return switch (blow) { .whack => 0.25, .sweep => 0.55, .slam => 0.75 };
}

const golem_blows = std.EnumArray(GolemBlow, Blow).init(.{
    .whack = .{ .trigger = 1.92, .reach = 2.15, .zone = .{ .arc = 0.15 }, .tell = 0.74, .recover = 0.70, .lunge = 0, .damage = 16 },
    .sweep = .{ .trigger = 3.4, .reach = 4.0, .zone = .{ .arc = -0.924 }, .tell = 1.33, .recover = 0.91, .lunge = 0, .damage = 24 },
    .slam = .{ .trigger = 5.5, .near = 3.1, .reach = 6.15, .zone = .pillar, .tell = 1.75, .recover = 1.4, .lunge = 0, .damage = 34, .cooldown = 5 },
});

pub const Dash = struct { min_range: f32, max_range: f32, tell: f32, speed: f32, duration: f32, cooldown: f32, contact: f32, damage: u8, trip_chance: f32, fallen_time: f32, skid_time: f32 };

pub const Poison = struct { chance: f32, per_second: f32, duration: f32 };

pub const GasCloud = struct {
    pub const lifetime: u16 = @intFromFloat(@round(4 / tick));
    const interval: u16 = @intFromFloat(@round(0.5 / tick));
    const exposure: f32 = 0.6;
    const poison_rate: f32 = 7;
    pos: V = zero,
    remaining: u16 = 0,

    pub fn age(c: GasCloud) f32 {
        return @as(f32, @floatFromInt(lifetime - c.remaining)) * tick;
    }

    pub fn radius(c: GasCloud) f32 {
        return 0.5 + 1.65 * @min(1, c.age() / 0.7);
    }

    fn covers(c: GasCloud, pos: V) bool {
        return sameLevel(c.pos, pos) and distXZ(c.pos, pos) <= c.radius() and clearTorso(c.pos, pos);
    }
};

pub const Tuning = struct {
    hp: u8,
    speed: f32,
    cadence: f32,
    blows: []const Blow,
    souls: u16,
    // How far its body reaches out from its center: strikes and shoves meet it there.
    girth: f32 = arena.actor_radius,
    dash: ?Dash = null,
    // Roguelike rule: a non-lethal blow that leaves it under half its hp splits it in two of this kind.
    splits: ?FoeKind = null,
    poison: ?Poison = null,
    size: f32 = 1,
    hops: bool = false,
    spores: bool = false,
    fluid: fx.Stain.Fluid = .blood,
    // A gas sac: any blow or its own swell pops it into a cloud, and it drips while drifting.
    sac: bool = false,
    // Humanoids climb ladders; every foe takes ramps and drops.
    ladders: bool = false,
};

pub fn tuning(kind: FoeKind) Tuning {
    return switch (kind) {
        .bloat => .{ .hp = 1, .speed = 1.55, .cadence = 5, .souls = 15, .sac = true, .blows = &.{
            .{ .trigger = 1.2, .reach = 0, .tell = 0.65, .recover = 0, .lunge = 0, .damage = 0 },
        } },
        .pib => .{ .hp = 3, .speed = 2.45, .cadence = 11, .souls = 15, .ladders = true, .blows = &.{
            .{ .trigger = 1.1, .reach = 1.45, .tell = 0.5, .recover = 0.62, .lunge = 2.4, .damage = 14 },
        }, .dash = .{
            .min_range = 2.4, .max_range = 5.5, .tell = 0.42, .speed = 8, .duration = 0.55, .cooldown = 5, .contact = 0.8,
            .damage = 18, .trip_chance = 0.45, .fallen_time = 1.8, .skid_time = 0.5,
        } },
        .slime => .{ .hp = 16, .speed = 1.45, .cadence = 5.5, .souls = 10, .blows = &.{
            .{ .trigger = 1.65, .reach = 1.95, .tell = 0.52, .recover = 0.62, .lunge = 3.6, .damage = 12 },
        }, .splits = .slime_half, .poison = .{ .chance = 0.35, .per_second = 3, .duration = 4 }, .hops = true, .spores = true, .fluid = .goo },
        .slime_half => .{ .hp = 8, .speed = 1.8, .cadence = 6.5, .souls = 6, .blows = &.{
            .{ .trigger = 1.32, .reach = 1.58, .tell = 0.42, .recover = 0.46, .lunge = 3.1, .damage = 8 },
        }, .splits = .slime_quarter, .poison = .{ .chance = 0.3, .per_second = 2.5, .duration = 3.5 }, .size = 0.72, .hops = true, .spores = true, .fluid = .goo },
        .slime_quarter => .{ .hp = 4, .speed = 2.15, .cadence = 7.5, .souls = 4, .blows = &.{
            .{ .trigger = 1.08, .reach = 1.28, .tell = 0.35, .recover = 0.38, .lunge = 2.65, .damage = 5 },
        }, .poison = .{ .chance = 0.25, .per_second = 2, .duration = 3 }, .size = 0.5, .hops = true, .spores = true, .fluid = .goo },
        .golem => .{ .hp = 90, .speed = golem_speed, .cadence = golem_model.cadence(golem_speed), .souls = 60, .girth = 0.90, .fluid = .mud, .blows = &golem_blows.values },
    };
}

const golem_speed: f32 = 1.6;

comptime {
    for (std.enums.values(FoeKind)) |kind| if (tuning(kind).blows.len > max_blows) @compileError("more blows than a foe can recharge");
}

pub fn slotsFor(kind: FoeKind) usize {
    return if (tuning(kind).splits) |next| 2 * slotsFor(next) else 1;
}

pub const Foe = struct {
    pos: V,
    kind: FoeKind,
    velocity: V = zero,
    face: V = v(0, 0, 1),
    hp: u8,
    max_hp: u8,
    state: FoeState = .idle,
    timer: f32 = 0,
    flash: f32 = 0,
    stride: f32 = 0,
    // 0 standing, 1 in full stride.
    pace: f32 = 0,
    // The current or last blow, an index into its tuning's `blows`.
    blow: u8 = 0,
    return_sweep: bool = false,
    recharge: [max_blows]f32 = @splat(0),
    dash_cooldown: f32 = 0,
    drip_distance: f32 = 0,
    flight_anchor: f32 = 0,
    flight_choice: f32 = 0,
    flight_lift: f32 = 0,
    fall: f32 = 0,
    climb: ?arena.Climb = null,
    fitting: @import("wardrobe.zig").Fitting = .{},

    pub fn spawn(kind: FoeKind, pos: V) Foe {
        const hp = tuning(kind).hp;
        return .{ .pos = if (kind == .bloat) v(pos.x, pos.y + cruise_height, pos.z) else pos, .flight_anchor = pos.y, .kind = kind, .hp = hp, .max_hp = hp };
    }

    pub fn fromSpawn(s: arena.Spawn) Foe {
        var foe = spawn(s.kind, s.pos);
        foe.face = facingOf(s.yaw);
        foe.fitting = s.fitting;
        return foe;
    }

    pub fn flashing(f: Foe) bool {
        return f.flash > hit_flash - foe_flash_visible;
    }

    pub fn family(f: Foe) FoeFamily {
        return switch (f.kind) {
            .pib => .pib,
            .slime, .slime_half, .slime_quarter => .slime,
            .bloat => .bloat,
            .golem => .golem,
        };
    }

    pub fn flashLevel(f: Foe) f32 {
        return std.math.clamp(f.flash / hit_flash, 0, 1);
    }

    pub fn hop(f: Foe) f32 {
        return @max(0, @sin(f.stride));
    }

    pub fn hopDrive(f: Foe) f32 {
        return 1.7 * f.hop() + 0.12;
    }

    pub fn tune(f: Foe) Tuning {
        return tuning(f.kind);
    }

    pub fn attack(f: Foe) Blow {
        return f.tune().blows[f.blow];
    }

    fn windUp(f: *Foe, blow: u8) void {
        f.return_sweep = false;
        f.blow = blow;
        f.state = .windup;
        f.timer = f.attack().tell;
    }

    pub fn attackProgress(f: Foe) f32 {
        return switch (f.state) {
            .windup => std.math.clamp(1 - f.timer / f.attack().tell, 0, 1),
            .crouch => std.math.clamp(1 - f.timer / f.tune().dash.?.tell, 0, 1),
            .recover, .dash => 1,
            .idle, .chase, .stagger, .parried, .fallen => 0,
        };
    }

    pub fn recoverProgress(f: Foe) f32 {
        return std.math.clamp(f.timer / f.attack().recover, 0, 1);
    }

    // 0 standing, 1 flat on the ground: a quick topple, then a slower scramble up.
    pub fn fallProgress(f: Foe) f32 {
        if (f.state != .fallen) return 0;
        const total = f.tune().dash.?.fallen_time;
        return @min(melee.ease(total - f.timer, 0, 0.22), melee.ease(f.timer, 0, 0.4));
    }
};

pub const Action = enum {
    idle,
    swing,
    heavy,
    parry,
    roll,
    stagger,

    pub fn strike(a: Action) ?Weight {
        return switch (a) {
            .swing => light_strike,
            .heavy => heavy_strike,
            .idle, .roll, .parry, .stagger => null,
        };
    }
};
pub const Feedback = enum {
    none,
    hit,
    heavy_hit,
    block,
    parry,
    hurt,
    break_guard,
    riposte,

    pub fn banner(f: Feedback) ?[:0]const u8 {
        return switch (f) {
            .parry => "PARRY",
            .riposte => "RIPOSTE",
            .break_guard => "GUARD BROKEN",
            .none, .hit, .heavy_hit, .block, .hurt => null,
        };
    }
};

pub const foe_slots = 64;
const empty_slot = blk: {
    var foe = Foe.spawn(.slime_quarter, v(0, 0, -1000));
    foe.hp = 0;
    break :blk foe;
};

// Bodies a map's spawns can become once every split has happened; it must fit the foe slots.
pub fn slotsNeeded(spawns: []const arena.Spawn) usize {
    var total: usize = 0;
    for (spawns) |spawn| total += slotsFor(spawn.kind);
    return total;
}

pub fn facingOf(degrees: f32) V {
    const forward = @import("masonry.zig").Turn.of(degrees).forward();
    return v(forward.x, 0, forward.y);
}
// Any slot may hold a sac in tests and fixtures; each one bursts once.
pub const gas_slots = foe_slots;

pub const Bird = @import("bird.zig").Bird;
pub const Flock = std.BoundedArray(Bird, arena.PlacementCap.limit(.birds) + 1);

pub const Game = struct {
    birds: Flock = .{},
    pos: V = zero,
    face: V = v(0, 0, -1),
    velocity: V = zero,
    foes: [foe_slots]Foe = @splat(empty_slot),
    gas: [gas_slots]GasCloud = @splat(.{}),
    luck: std.Random.DefaultPrng = std.Random.DefaultPrng.init(0x7069622d74726970),
    poison: f32 = 0,
    poison_rate: f32 = 0,
    poison_debt: f32 = 0,
    gassed: f32 = 0,
    target: ?usize = null,
    vision: @import("vision.zig").Vision = .{},
    hp: u8 = max_hp,
    stamina: f32 = max_stamina,
    stamina_flash: f32 = 0,
    queue_warned: bool = false,
    sprint_denied: bool = false,
    sprint_exhausted: bool = false,
    flasks: u8 = flask_count,
    souls: u16 = 0,
    state: enum { playing, dead } = .playing,
    death_age: f32 = 0,
    action: Action = .idle,
    ended: Action = .idle,
    cut: melee.Cut = .fore,
    roll_heading: V = v(0, 0, -1),
    attack_roots: ?[trail_ticks]V = null,
    timer: f32 = 0,
    duration: f32 = 0,
    rest: f32 = 0,
    flash: f32 = 0,
    time: f32 = 0,
    guard: bool = false,
    parry_spent: bool = false,
    queued: Action = .idle,
    queue_time: f32 = 0,
    queue_direction: V = zero,
    struck: std.StaticBitSet(foe_slots) = .initEmpty(),
    feedback: Feedback = .none,
    feedback_time: f32 = 0,
    shake: f32 = 0,
    motor_low: f32 = 0,
    motor_high: f32 = 0,
    fx: fx.Effects = .{},
    motion: hero_motion.Motion = .{},
    weather: @import("weather.zig").Weather = .{},
    fall: f32 = 0,
    climb: ?arena.Climb = null,

    // The hero at the loaded map's start, with its spawns first and empty slots for split halves after them.
    pub fn fresh() Game {
        var g = Game{ .pos = arena.heroStart(), .face = facingOf(arena.heroStartYaw()) };
        if (arena.hasShowers()) g.weather = .showers(std.crypto.random.int(u32));
        g.placeFoes(arena.spawns());
        for (arena.birds()) |p| g.birds.appendAssumeCapacity(Bird.spawn(p, arena.cuts().fitting(p)));
        return g;
    }

    // The leading slots take `spawns`; the rest stay empty for split halves.
    pub fn placeFoes(g: *Game, spawns: []const arena.Spawn) void {
        g.clearFoes();
        const n = @min(spawns.len, foe_slots);
        for (g.foes[0..n], spawns[0..n]) |*foe, spawn| foe.* = .fromSpawn(spawn);
    }

    pub fn with(fields: anytype) Game {
        var g = fresh();
        inline for (std.meta.fields(@TypeOf(fields))) |field| @field(g, field.name) = @field(fields, field.name);
        return g;
    }

    pub fn actionProgress(g: *const Game) f32 {
        return if (g.duration > 0 and g.action != .idle) std.math.clamp(1 - g.timer / g.duration, 0, 1) else 0;
    }

    pub fn flashing(g: *const Game) bool {
        return g.flash > hurt_flash - hero_flash_visible;
    }

    pub fn poisoned(g: *const Game) bool {
        return g.poison > 0 or g.gassed > 0;
    }

    pub fn clearFoes(g: *Game) void {
        for (&g.foes) |*f| f.hp = 0;
    }

    const acquire_range = 8.5;
    const release_range = 10.0;

    fn targetDistance(g: *const Game, foe: *const Foe, range: f32) ?f32 {
        if (foe.hp == 0) return null;
        const distance = distXZ(g.pos, foe.pos);
        if (distance > range or !g.vision.canSee(g.pos, foe.pos)) return null;
        return distance;
    }

    fn nearestTarget(g: *const Game) ?usize {
        var closest: ?usize = null;
        var distance: f32 = acquire_range;
        for (&g.foes, 0..) |*foe, i| {
            distance = g.targetDistance(foe, distance) orelse continue;
            closest = i;
        }
        return closest;
    }

    fn leftOf(g: *const Game, a: usize, b: usize) bool {
        const x = g.foes[a].pos.x;
        const y = g.foes[b].pos.x;
        return if (x == y) a < b else x < y;
    }

    fn switchTarget(g: *Game, current: usize, forward: bool) void {
        var order: [foe_slots]usize = undefined;
        var count: usize = 0;
        for (&g.foes, 0..) |*foe, i| {
            if (i != current and g.targetDistance(foe, acquire_range) == null) continue;
            order[count] = i;
            count += 1;
        }
        const targets = order[0..count];
        std.mem.sort(usize, targets, g, leftOf);
        g.target = @import("controls.zig").stepIn(usize, targets, current, forward);
    }

    fn flickTarget(g: *Game, current: usize, direction: V) void {
        const origin = g.foes[current].pos;
        var best = std.math.inf(f32);
        for (&g.foes, 0..) |*foe, i| {
            if (i == current or g.targetDistance(foe, acquire_range) == null) continue;
            const alignment = dot(direction, dirXZ(origin, foe.pos));
            if (alignment < 0.5) continue;
            const score = distXZ(origin, foe.pos) / (alignment * alignment);
            if (score < best) {
                best = score;
                g.target = i;
            }
        }
    }

    fn refreshTarget(g: *Game) void {
        if (g.state != .playing) {
            g.target = null;
        } else if (g.target) |i| {
            if (g.foes[i].hp == 0) {
                g.target = g.nearestTarget();
            } else if (g.targetDistance(&g.foes[i], release_range) == null) {
                g.target = null;
            }
        }
    }

    fn warnStamina(g: *Game) void {
        g.stamina_flash = stamina_flash_time;
        g.motor_low = @max(g.motor_low, 0.17);
        g.motor_high = @max(g.motor_high, 0.19);
    }

    pub fn focusPoint(g: *const Game) V {
        return v(g.pos.x, g.pos.y + focus_y, g.pos.z);
    }

    pub fn fallProgress(g: *const Game) f32 {
        return @min(1, g.death_age / fall_time);
    }

    pub fn slump(g: *const Game) f32 {
        return melee.ease(g.fallProgress(), 0, 0.5);
    }

    pub fn staggerArc(g: *const Game) f32 {
        return if (g.action == .stagger) melee.arch(g.actionProgress()) else 0;
    }

    pub fn attackRootAt(g: *const Game, progress: f32) V {
        const roots = if (g.attack_roots) |*positions| positions else return g.pos;
        const ticks_back = std.math.clamp((g.actionProgress() - progress) * g.duration / tick, 0, @as(f32, @floatFromInt(trail_ticks)));
        const i = @min(@as(usize, @intFromFloat(ticks_back)), roots.len - 1);
        const newer = if (i == 0) g.pos else roots[i - 1];
        return rl.math.vector3Lerp(newer, roots[i], ticks_back - @as(f32, @floatFromInt(i)));
    }

    pub fn update(g: *Game, input: Input) void {
        if (g.action.strike() != null) {
            if (g.attack_roots) |*roots| {
                std.mem.copyBackwards(V, roots[1..], roots[0 .. roots.len - 1]);
                roots[0] = g.pos;
            }
        }
        defer g.refreshTarget();
        const before = g.pos;
        const heading = g.face;
        var walking = false;
        defer g.motion.step(v(g.pos.x - before.x, 0, g.pos.z - before.z), g.face, heading, walking, g.guard, if (g.action == .roll) melee.arch(g.actionProgress()) else 0, g.time, tick);
        defer if (g.climb == null) arena.settle(&g.pos, &g.fall, tick);
        if (g.climb != null) g.velocity = zero;
        g.time += tick;
        g.weather.advance(tick, g.pos);
        for (g.birds.slice()) |*bird| bird.update(g.pos, tick);
        g.fx.update(tick);
        g.flash = @max(0, g.flash - tick);
        g.stamina_flash = @max(0, g.stamina_flash - tick);
        g.shake = @max(0, g.shake - 4.2 * tick);
        g.motor_low = @max(0, g.motor_low - 3.2 * tick);
        g.motor_high = @max(0, g.motor_high - 5.2 * tick);
        g.feedback_time = @max(0, g.feedback_time - tick);
        if (g.feedback_time == 0) g.feedback = .none;
        drift(&g.pos, &g.velocity, 10);
        for (&g.foes) |*f| {
            drift(&f.pos, &f.velocity, 8);
            f.flash = @max(0, f.flash - tick);
            if (f.hp > 0 and !f.tune().sac and f.climb == null) arena.settle(&f.pos, &f.fall, tick);
        }
        if (g.state == .dead) {
            g.death_age = @min(fall_time, g.death_age + tick);
            return;
        }
        g.sufferPoison();
        if (g.state != .playing) return;
        g.advanceGas();
        if (g.state != .playing) return;
        g.shedSpores();

        g.rest = @max(0, g.rest - tick);
        g.queue_time = @max(0, g.queue_time - tick);
        if (g.queue_time == 0) g.queued = .idle;
        g.refreshTarget();
        if (input.toggle_lock) {
            g.target = if (g.target == null) g.nearestTarget() else null;
        } else if (g.target) |i| {
            if (input.cycle_target != 0) g.switchTarget(i, input.cycle_target > 0) else if (input.flick_target) |direction| g.flickTarget(i, direction);
        }
        const locked_aim: ?V = if (g.target) |i| directionOrFacing(dirXZ(g.pos, g.foes[i].pos), g.face) else null;
        const aim = locked_aim orelse input.facingDirection();
        const request = input.requestedAction();
        if (request != .idle and (request != .parry or g.climb == null)) {
            g.queued = request;
            g.queue_warned = false;
            g.queue_time = queue_window;
            const free_direction = if (input.combat_press) |press| press.direction else input.combatDirection();
            const directional_roll = if (input.combat_press) |press| press.moving_roll else input.movingRoll();
            g.queue_direction = if (directional_roll) free_direction else locked_aim orelse free_direction;
        }
        g.guard = g.climb == null and g.action == .idle and input.guard;
        if (g.stamina <= 0) g.sprint_exhausted = true;
        if (g.stamina >= sprint_recovery) g.sprint_exhausted = false;
        const denied_run = g.action == .idle and input.run and !g.guard and g.sprint_exhausted and lengthXZ(input.move) > 0.001;
        if (denied_run and !g.sprint_denied) g.warnStamina();
        g.sprint_denied = denied_run;
        if (g.climb) |*c| {
            if (arena.climbStep(c, &g.pos, &g.face, tick)) g.climb = null;
        } else if (g.action == .idle) {
            g.face = directionOrFacing(aim, g.face);
            if (g.queued != .idle and g.stamina < cost(g.queued) and !g.queue_warned) {
                g.warnStamina();
                g.queue_warned = true;
            }
            if (g.queued != .idle and g.stamina >= cost(g.queued)) {
                const attack_direction = if (g.queued == .roll) g.queue_direction else locked_aim orelse g.queue_direction;
                g.face = directionOrFacing(attack_direction, g.face);
                g.start(g.queued);
                g.queued = .idle;
            } else if (input.heal and g.flasks > 0 and g.hp < max_hp) {
                g.flasks -= 1;
                g.hp = @min(max_hp, g.hp +| flask_heal);
                g.fx.burst(.heal, g.pos, zero, 14, 0.65);
                g.motor_high = @max(g.motor_high, 0.15);
            } else if (if (input.moving() and g.fall == 0) arena.ladderStart(g.pos, directionOrFacing(input.move, g.face)) else null) |c| {
                g.climb = c;
                g.velocity = zero;
                g.guard = false;
            } else {
                const velocity = input.moveVelocity(g.guard, !g.sprint_exhausted);
                const next = travel(g.pos, velocity, tick);
                if (input.run and !g.guard and !g.sprint_exhausted) {
                    const distance = distXZ(g.pos, next);
                    if (distance > 0.00001) {
                        g.stamina = @max(0, g.stamina - distance * (14.0 / hero_motion.sprint_speed));
                        g.rest = 0.55;
                    }
                }
                g.pos = next;
                walking = input.moving();
            }
        }
        g.ended = .idle;
        if (g.rest == 0) g.stamina = @min(max_stamina, g.stamina + (if (g.guard) @as(f32, 10) else 36) * tick);
        g.advanceAction(input, &walking);
        if (g.state != .playing) return;
        for (&g.foes, 0..) |*f, i| {
            if (f.hp == 0) continue;
            const from = f.pos;
            g.advanceFoe(f);
            if (g.state != .playing) return;
            if (f.hp == 0) continue;
            const striding = f.state == .chase and distXZ(from, f.pos) > 0;
            f.pace = melee.approach(f.pace, if (striding) 1 else 0, pace_rate * tick, pace_rate * tick);
            const girth = f.tune().girth;
            for (g.foes[0..i]) |*other| {
                if (other.hp > 0) separate(&f.pos, &other.pos, foe_spacing + girth + other.tune().girth - 2 * arena.actor_radius, 0.5, f.tune().sac, other.tune().sac);
            }
            const solid = if (g.action == .roll) melee.ease(g.actionProgress(), roll_recovery_start, 0.97) else 1;
            separate(&f.pos, &g.pos, (arena.actor_radius + girth) * solid, 0.78, f.tune().sac, false);
        }
    }

    fn cost(action: Action) f32 {
        if (action.strike()) |w| return w.cost;
        return if (action == .roll) roll_cost else 0;
    }

    pub fn start(g: *Game, action: Action) void {
        if (action.strike() != null) g.attack_roots = @as([trail_ticks]V, @splat(g.pos));
        const duration: f32 = if (action.strike()) |w| w.time else switch (action) {
            .roll => roll_time,
            .parry => parry_duration,
            .stagger => stagger_time,
            .idle, .swing, .heavy => unreachable,
        };
        g.cut = if (action == .swing and g.ended == .swing and g.cut == .fore) .back else .fore;
        g.action = action;
        g.timer = duration;
        g.duration = duration;
        g.struck = .initEmpty();
        g.guard = false;
        g.parry_spent = false;
        g.stamina -= cost(action);
        g.rest = duration + 0.28;
        if (action == .roll) {
            g.roll_heading = g.face;
            g.fx.burst(.dust, g.pos, offset(zero, g.face, -1), 8, 0.55);
        }
    }

    fn advanceAction(g: *Game, input: Input, walking: *bool) void {
        if (g.action == .idle) return;
        const before = g.actionProgress();
        g.timer = @max(0, g.timer - tick);
        const progress = g.actionProgress();
        switch (g.action) {
            .roll => {
                const exit = melee.ease(progress, 0.27, roll_exit_end);
                const stride = input.moveVelocity(input.guard, !g.sprint_exhausted and g.stamina > 0);
                const forward = rl.math.vector3Scale(g.roll_heading, 11.8);
                if (progress >= roll_turn_start) {
                    const desired = if (g.target) |i| dirXZ(g.pos, g.foes[i].pos) else input.facingDirection();
                    const aim = directionOrFacing(desired, g.roll_heading);
                    const angle = arena.angleXZ(aim, g.roll_heading);
                    const turn = angle * melee.ease(progress, roll_turn_start, 0.98);
                    g.face = v(g.roll_heading.x * @cos(turn) + g.roll_heading.z * @sin(turn), 0,
                        g.roll_heading.z * @cos(turn) - g.roll_heading.x * @sin(turn));
                }
                const velocity = rl.math.vector3Lerp(forward, stride, exit);
                g.pos = travel(g.pos, velocity, tick);
                walking.* = progress >= roll_recovery_start and input.moving();
            },
            .swing, .heavy => {
                const heavy = g.action == .heavy;
                const w = g.action.strike().?;
                const push = melee.ease(progress, w.contact - 0.19, w.contact + 0.11) - melee.ease(before, w.contact - 0.19, w.contact + 0.11);
                if (push > 0) g.pos = travel(g.pos, g.face, w.advance * push);
                const crossing = before < w.contact and progress >= w.contact;
                if (crossing) g.motor_high = @max(g.motor_high, w.rumble);
                const active = if (heavy) progress >= melee.heavy_active_start and before < melee.heavy_end else crossing;
                if (active) {
                    const blade: ?melee.CuttingEdge = if (heavy) .init(g.pos, g.face, progress) else null;
                    for (&g.foes, 0..) |*f, i| {
                        if (f.hp == 0 or g.struck.isSet(i)) continue;
                        const girth = f.tune().girth;
                        const hit = if (blade) |edge| edge.touches(f.pos, girth) else torsoStrike(g.pos, g.face, f.pos, light_reach + girth - arena.actor_radius, 0.02);
                        if (hit) {
                            g.struck.set(i);
                            g.strike(f, g.action);
                        }
                    }
                }
            },
            .idle, .stagger, .parry => {},
        }
        if (g.timer == 0) {
            g.ended = g.action;
            g.action = .idle;
        }
    }

    fn strike(g: *Game, f: *Foe, action: Action) void {
        const w = action.strike().?;
        const heavy = action == .heavy;
        const landed: Feedback = if (heavy) .heavy_hit else .hit;
        const t = f.tune();
        if (t.sac) {
            g.defeat(f);
            g.impact(landed);
            return;
        }
        const punish = heavy and f.state == .parried;
        const direction = dirXZ(g.pos, f.pos);
        const damage: u8 = if (!punish) w.damage else if (f.kind == .golem) f.max_hp / 8 else f.max_hp;
        f.hp -|= damage;
        const recoil: f32 = if (punish) 11 else w.knockback;
        f.velocity = offset(f.velocity, direction, if (f.kind == .golem) recoil * 0.25 else recoil);
        f.flash = hit_flash;
        f.climb = null;
        const braced = f.kind == .golem and f.state == .windup and f.blow == @intFromEnum(GolemBlow.slam);
        if (!braced and f.state != .fallen and (heavy or f.state == .chase or f.state == .idle)) {
            f.state = .stagger;
            f.timer = w.stagger;
        }
        if (f.hp == 0) g.defeat(f) else g.split(f, direction);
        g.fx.burst(fx.fluidKind(t.fluid), f.pos, direction, w.spray, w.spray_power);
        if (t.spores) g.fx.burst(.spore, f.pos, zero, 5, 0.4);
        g.fx.stain(f.pos, direction, w.stain, t.fluid);
        g.impact(if (punish) .riposte else landed);
    }

    fn defeat(g: *Game, f: *Foe) void {
        f.hp = 0;
        g.souls += f.tune().souls;
        if (f.tune().sac) {
            f.velocity = zero;
            // Gas outlives a reused enemy slot.
            for (&g.gas) |*cloud| {
                if (cloud.remaining != 0) continue;
                cloud.* = .{ .pos = f.pos, .remaining = GasCloud.lifetime };
                break;
            } else unreachable;
        } else {
            g.fx.burst(if (f.tune().fluid == .blood) .ember else fx.fluidKind(f.tune().fluid), f.pos, zero, 12, 0.85);
        }
    }

    fn advanceGas(g: *Game) void {
        for (&g.gas) |*cloud| {
            if (cloud.remaining == 0) continue;
            cloud.remaining -= 1;
            if (cloud.remaining == 0 or cloud.remaining % GasCloud.interval != 0) continue;
            if (cloud.covers(g.pos)) g.gassed = GasCloud.exposure;
            for (&g.foes) |*foe| {
                if (foe.hp == 0 or !cloud.covers(foe.pos)) continue;
                foe.hp -= 1;
                foe.flash = hit_flash;
                if (foe.hp == 0) g.defeat(foe);
            }
        }
    }

    fn sufferPoison(g: *Game) void {
        if (!g.poisoned()) return;
        const rate = @max(if (g.poison > 0) g.poison_rate else 0, if (g.gassed > 0) GasCloud.poison_rate else 0);
        g.poison = @max(0, g.poison - tick);
        g.gassed = @max(0, g.gassed - tick);
        g.poison_debt += rate * tick;
        const whole = @floor(g.poison_debt);
        g.poison_debt -= whole;
        g.hp -|= @intFromFloat(@min(whole, 255));
        if (@mod(g.time, 0.16) < tick) g.fx.burst(.bubble, g.pos, zero, 1, 0.25);
        if (!g.poisoned()) g.poison_debt = 0;
        if (g.hp == 0) g.die();
    }

    fn die(g: *Game) void {
        g.state = .dead;
        g.action = .idle;
        g.queued = .idle;
        g.climb = null;
        g.guard = false;
    }

    fn shedSpores(g: *Game) void {
        for (&g.foes) |*f| {
            if (f.hp == 0 or !f.tune().spores) continue;
            if (g.fx.prng.random().float(f32) < 1.6 * tick) g.fx.burst(.spore, f.pos, zero, 1, 0.18 * f.tune().size);
        }
    }

    fn split(g: *Game, f: *Foe, direction: V) void {
        const next = f.tune().splits orelse return;
        if (@as(u16, f.hp) * 2 >= f.max_hp) return;
        const index = for (&g.foes, 0..) |*other, i| {
            if (other.hp == 0 and other != f and g.target != i) break i;
        } else return;
        const slot = &g.foes[index];
        g.struck.set(index);
        f.kind = next;
        f.hp = @max(1, f.hp / 2);
        f.max_hp = f.hp;
        f.state = .stagger;
        f.timer = 0.4;
        const across = v(-direction.z, 0, direction.x);
        const spread = 0.32 * f.tune().size;
        var half = f.*;
        f.pos = travel(f.pos, across, spread);
        half.pos = travel(half.pos, across, -spread);
        f.velocity = offset(offset(f.velocity, across, 2.6), direction, 1.2);
        half.velocity = offset(offset(half.velocity, across, -2.6), direction, 1.2);
        half.stride = f.stride + std.math.pi;
        slot.* = half;
        g.fx.burst(fx.fluidKind(f.tune().fluid), f.pos, zero, 14, 1.0);
        g.fx.burst(.spore, f.pos, zero, 8, 0.5);
    }

    // A blow the foe can begin now from `distance`, picked at random when several fit.
    fn chooseBlow(g: *Game, f: *const Foe, distance: f32) ?u8 {
        var ready: [max_blows]u8 = undefined;
        var count: usize = 0;
        for (f.tune().blows, f.recharge[0..f.tune().blows.len], 0..) |b, wait, i| {
            if (distance > b.trigger or distance < b.near or wait > 0) continue;
            ready[count] = @intCast(i);
            count += 1;
        }
        if (count == 0 or !clearTorso(f.pos, g.pos)) return null;
        return if (count == 1) ready[0] else ready[g.luck.random().uintLessThan(usize, count)];
    }

    fn flyBloat(g: *Game, f: *Foe, distance: f32) void {
        const t = f.tune();
        f.face = directionOrFacing(dirXZ(f.pos, g.pos), f.face);
        f.flight_choice = @max(0, f.flight_choice - tick);
        if (distance < 3 and f.flight_choice == 0) {
            const random = g.luck.random();
            f.flight_lift = if (f.flight_lift == 0 and random.float(f32) < 0.35) 2.2 + 1.5 * random.float(f32) else 0;
            f.flight_choice = if (f.flight_lift > 0) 1.8 else 3;
        }
        const approach = melee.ease(distance, 1.5, 3.5);
        const cruise = @max(f.flight_anchor, g.pos.y) + cruise_height;
        const desired = std.math.lerp(g.pos.y, cruise, approach) + f.flight_lift;
        const next = offset(f.pos, f.face, @min(distance, t.speed * tick));
        const ahead = arena.flightFloor(next);
        const nose = offset(f.pos, f.face, @min(distance, arena.actor_radius));
        const altitude = @max(desired, ahead, arena.rise(nose.x, nose.z));
        f.pos.y = melee.approach(f.pos.y, altitude, 1.5 * tick, 2.4 * tick);
        const before = f.pos;
        if (f.pos.y >= ahead and arena.floorClearance(next) >= arena.actor_radius) {
            f.pos.x = next.x;
            f.pos.z = next.z;
        }
        f.stride += tick * t.cadence;
        if (f.flight_lift == 0 and sameLevel(f.pos, g.pos)) if (g.chooseBlow(f, distance)) |i| f.windUp(i);
        const traveled = distXZ(before, f.pos);
        if (traveled == 0) return;
        f.drip_distance -= traveled;
        if (f.drip_distance <= 0) {
            g.fx.drip(offset(f.pos, f.face, -0.19 * bloat_scale), bloat_drip_height, .ichor);
            const gap = g.fx.prng.random().float(f32);
            f.drip_distance = 0.25 + 1.5 * gap * gap;
        }
    }

    fn advanceFoe(g: *Game, f: *Foe) void {
        const distance = distXZ(f.pos, g.pos);
        const t = f.tune();
        f.dash_cooldown = @max(0, f.dash_cooldown - tick);
        for (&f.recharge) |*wait| wait.* = @max(0, wait.* - tick);
        if (f.climb) |*c| {
            if (arena.climbStep(c, &f.pos, &f.face, tick)) f.climb = null;
            f.stride += tick * t.cadence;
            return;
        }
        switch (f.state) {
            .idle => if (distance < aggro_range and (if (t.sac) clearTorso(f.pos, g.pos) else arena.sightCoverage(f.pos, g.pos) > 0)) {
                f.state = .chase;
            },
            .chase => {
                if (t.sac) return g.flyBloat(f, distance);
                f.face = directionOrFacing(dirXZ(f.pos, g.pos), f.face);
                const level = sameLevel(f.pos, g.pos);
                const lunge = if (t.dash) |dash| level and f.dash_cooldown == 0 and distance >= dash.min_range and distance <= dash.max_range else false;
                if (if (level) g.chooseBlow(f, distance) else null) |i| {
                    f.windUp(i);
                } else if (lunge and clearTorso(f.pos, g.pos)) {
                    f.state = .crouch;
                    f.timer = t.dash.?.tell;
                    f.dash_cooldown = t.dash.?.cooldown;
                } else {
                    const target = arena.pursuitTarget(f.pos, g.pos, t.ladders);
                    f.face = directionOrFacing(dirXZ(f.pos, target), f.face);
                    const pace = if (t.hops) f.hopDrive() else 1;
                    const before = f.pos;
                    f.pos = travel(f.pos, f.face, @min(t.speed * pace * tick, distXZ(f.pos, target)));
                    const traveled = distXZ(before, f.pos);
                    if (f.kind == .golem and traveled > 0) {
                        f.drip_distance -= traveled;
                        if (f.drip_distance <= 0) {
                            const pose = golem_model.of(f.*, g.time);
                            const fist = pose.worldFist();
                            g.fx.drip(fist, -golem_model.fist_radius * 0.65, .mud);
                            f.drip_distance = 0.78 + g.fx.prng.random().float(f32) * 0.65;
                        }
                    }
                    if (t.ladders and f.fall == 0) f.climb = arena.ladderStart(f.pos, f.face);
                    f.stride += tick * t.cadence;
                }
            },
            .windup => {
                const before = f.attackProgress();
                if (f.kind == .golem and golemFlight(@enumFromInt(f.blow), before) == 0) {
                    const target = directionOrFacing(dirXZ(f.pos, g.pos), f.face);
                    const turn = std.math.clamp(arena.angleXZ(f.face, target), -2.8 * tick, 2.8 * tick);
                    f.face = v(f.face.x * @cos(turn) - f.face.z * @sin(turn), 0, f.face.z * @cos(turn) + f.face.x * @sin(turn));
                }
                f.timer -= tick;
                if (f.kind == .golem) {
                    const blow: GolemBlow = @enumFromInt(f.blow);
                    const step = golemFlight(blow, f.attackProgress()) - golemFlight(blow, before);
                    if (step > 0) f.pos = travel(f.pos, f.face, step * golemLeapDistance(blow));
                }
                if (f.timer <= 0) {
                    if (t.sac) {
                        g.defeat(f);
                        return;
                    }
                    const b = f.attack();
                    f.velocity = offset(f.velocity, f.face, b.lunge);
                    f.state = .recover;
                    f.timer = b.recover;
                    f.recharge[f.blow] = b.cooldown;
                    const hit = switch (b.zone) {
                        .pillar => golem_model.slamImpact(f.*, g.time, g.pos, &g.fx) and sameLevel(f.pos, g.pos) and clearTorso(f.pos, g.pos),
                        .arc => |cosine| torsoStrike(f.pos, f.face, g.pos, b.reach, cosine),
                    };
                    if (b.zone == .pillar) g.quake(f.pos);
                    if (hit and g.vulnerable()) g.receive(f, b.damage, b.reach);
                    if (f.state == .recover and f.kind == .golem and f.blow == @intFromEnum(GolemBlow.sweep) and
                        !f.return_sweep and distance <= b.reach and g.luck.random().boolean())
                    {
                        f.windUp(f.blow);
                        f.return_sweep = true;
                        f.timer = 0.67;
                    }
                }
            },
            .crouch => {
                f.face = directionOrFacing(dirXZ(f.pos, g.pos), f.face);
                f.timer -= tick;
                if (f.timer <= 0) {
                    f.state = .dash;
                    f.timer = t.dash.?.duration;
                }
            },
            .dash => g.advanceDash(f, t.dash.?),
            .recover, .stagger, .parried, .fallen => {
                f.timer -= tick;
                if (f.timer <= 0) f.state = .chase;
            },
        }
    }

    fn vulnerable(g: *const Game) bool {
        const intangible = g.action == .roll and g.actionProgress() < roll_recovery_start;
        return !intangible and g.flash == 0;
    }

    fn advanceDash(g: *Game, f: *Foe, dash: Dash) void {
        const before = f.pos;
        f.pos = travel(f.pos, f.face, dash.speed * tick);
        f.stride += tick * 2.2 * f.tune().cadence;
        f.timer -= tick;
        if (torsoStrike(f.pos, f.face, g.pos, dash.contact, 0.2) and g.vulnerable()) {
            f.state = .recover;
            f.timer = f.attack().recover;
            g.receive(f, dash.damage, dash.contact);
            return;
        }
        const stalled = distXZ(before, f.pos) < 0.3 * dash.speed * tick;
        if (f.timer > 0 and !stalled) return;
        const trips = g.luck.random().float(f32) < dash.trip_chance;
        f.state = if (trips) .fallen else .recover;
        f.timer = if (trips) dash.fallen_time else dash.skid_time;
        f.velocity = offset(zero, f.face, if (trips) 2.2 else 1.4);
        if (trips) g.fx.burst(.dust, f.pos, f.face, 10, 0.6);
    }

    fn parryActive(g: *const Game) bool {
        if (g.action != .parry or g.parry_spent) return false;
        const t = g.actionProgress();
        return t >= parry_open and t < parry_close;
    }

    // `reach` is how far the blow came from: a guard turned toward the foe meets it from that far out.
    fn receive(g: *Game, f: *Foe, damage: u8, reach: f32) void {
        const away = dirXZ(f.pos, g.pos);
        const facing = inArc(g.pos, g.face, f.pos, @max(guard_reach, reach), 0.05);
        const front = g.guard and facing;
        const crushing = f.kind == .golem and f.blow == @intFromEnum(GolemBlow.slam);
        if (facing and !crushing and g.parryActive()) {
            g.parry_spent = true;
            g.stamina = @min(max_stamina, g.stamina + 12);
            f.state = .parried;
            f.timer = 1.16;
            f.velocity = offset(zero, away, -4.25);
            g.fx.burst(.spark, offset(g.pos, g.face, 0.45), g.face, 30, 1.45);
            g.impact(.parry);
        } else if (front and !crushing and g.stamina >= block_cost) {
            g.stamina -= block_cost;
            g.rest = 0.6;
            g.velocity = offset(g.velocity, away, 3.3);
            g.fx.burst(.spark, offset(g.pos, g.face, 0.4), away, 14, 0.8);
            g.motion.react(.block);
            g.impact(.block);
        } else {
            if (front) {
                g.stamina = 0;
                g.warnStamina();
            }
            g.hp -|= damage;
            g.climb = null;
            if (f.tune().poison) |poison| if (g.luck.random().float(f32) < poison.chance) {
                g.poison = poison.duration;
                g.poison_rate = poison.per_second;
            };
            g.flash = hurt_flash;
            g.queued = .idle;
            g.start(.stagger);
            g.velocity = offset(g.velocity, away, if (front) 7.8 else 5.6);
            g.fx.burst(.blood, g.pos, away, 3, 0.65);
            g.fx.stain(g.pos, away, 0.065, .blood);
            g.impact(if (front) .break_guard else .hurt);
            if (g.hp == 0) g.die();
        }
    }

    // A slam's tremor, felt less the further the hero stands from it.
    fn quake(g: *Game, at: V) void {
        const near = std.math.clamp(1 - distXZ(at, g.pos) / quake_reach, 0, 1);
        g.shake = @max(g.shake, 0.26 * near);
        g.motor_low = @max(g.motor_low, 0.62 * near);
        g.motor_high = @max(g.motor_high, 0.14 * near);
    }

    fn impact(g: *Game, feedback: Feedback) void {
        const Jolt = struct { shake: f32, low: f32, high: f32 };
        const jolt: Jolt = switch (feedback) {
            .hit => .{ .shake = 0.28, .low = 0.31, .high = 0.46 },
            .heavy_hit => .{ .shake = 0.56, .low = 0.70, .high = 0.42 },
            .riposte => .{ .shake = 0.92, .low = 0.94, .high = 0.77 },
            .block => .{ .shake = 0.33, .low = 0.37, .high = 0.65 },
            .parry => .{ .shake = 0.67, .low = 0.70, .high = 1.0 },
            .hurt => .{ .shake = 0.60, .low = 0.76, .high = 0.40 },
            .break_guard => .{ .shake = 0.8, .low = 0.92, .high = 0.55 },
            .none => return,
        };
        if (priority(feedback) >= priority(g.feedback) or g.feedback_time == 0) {
            g.feedback = feedback;
            g.feedback_time = 0.38;
        }
        g.shake = @max(g.shake, jolt.shake);
        g.motor_low = @max(g.motor_low, jolt.low);
        g.motor_high = @max(g.motor_high, jolt.high);
    }
};

fn priority(feedback: Feedback) u8 {
    return switch (feedback) {
        .break_guard, .riposte => 2,
        .parry => 1,
        .none, .hit, .heavy_hit, .block, .hurt => 0,
    };
}

pub fn duel() Game {
    var g = Game.with(.{ .pos = zero });
    g.clearFoes();
    g.foes[0] = .spawn(.pib, v(0, 0, -1.25));
    g.foes[0].state = .windup;
    g.foes[0].timer = tick;
    g.foes[0].face = v(0, 0, 1);
    g.souls = 2 * tuning(.pib).souls;
    return g;
}

// A pib that survives one heavy, so stagger and partial damage stay observable.
const sturdy_hp = 5;
fn sturdy(f: *Foe) void {
    f.hp = sturdy_hp;
    f.max_hp = sturdy_hp;
}

fn gateZ() f32 {
    return arena.gates()[0].z;
}

fn advance(g: *Game, count: usize, input: Input) void {
    for (0..count) |_| g.update(input);
}

test "a missed parry opens for one short interval and commits through recovery" {
    var g = duel();
    g.clearFoes();
    g.update(.{ .parry = true });
    try std.testing.expect(g.action == .parry and !g.guard and !g.parryActive());
    advance(&g, 6, .{});
    try std.testing.expect(g.parryActive());
    advance(&g, 16, .{});
    try std.testing.expect(g.parryActive());
    g.update(.{ .guard = true });
    try std.testing.expect(g.action == .parry and !g.guard and !g.parryActive());
    advance(&g, 26, .{ .guard = true });
    try std.testing.expect(g.action == .idle and g.guard and !g.parryActive());

    g = duel();
    g.update(.{ .guard = true });
    try std.testing.expectEqual(Feedback.block, g.feedback);
}

fn parryDuelHit(g: *Game) void {
    for (&g.foes) |*f| if (f.state == .windup) {
        f.timer = 10 * tick;
    };
    g.update(.{ .parry = true });
    advance(g, 10, .{});
}

test "a directional parry catches a frontal hit and opens a heavy riposte" {
    var g = duel();
    parryDuelHit(&g);
    try std.testing.expectEqual(Feedback.parry, g.feedback);
    try std.testing.expectEqual(@as(u8, max_hp), g.hp);
    try std.testing.expectEqual(FoeState.parried, g.foes[0].state);
    try std.testing.expect(g.motor_high > 0.9 and g.shake > 0.5);
    while (g.action == .parry) g.update(.{});
    g.update(.{ .heavy = true });
    advance(&g, 55, .{});
    try std.testing.expectEqual(Feedback.riposte, g.feedback);
    try std.testing.expectEqual(@as(u8, 0), g.foes[0].hp);
    try std.testing.expectEqual(3 * tuning(.pib).souls, g.souls);
    try std.testing.expect(g.fx.stains[0].size > 0);
}

test "a light hit leaves the riposte window open until its original deadline" {
    var g = duel();
    parryDuelHit(&g);
    const foe = &g.foes[0];
    const window = foe.timer;
    g.strike(foe, .swing);
    try std.testing.expectEqual(FoeState.parried, foe.state);
    try std.testing.expectEqual(window, foe.timer);
    advance(&g, @intFromFloat(@ceil(window / tick) + 1), .{});
    try std.testing.expect(foe.state != .parried);
    g.strike(foe, .heavy);
    try std.testing.expectEqual(Feedback.heavy_hit, g.feedback);
}

test "a lethal blow awards the foe's souls and play carries on" {
    var g = duel();
    g.souls = 0;
    g.foes[0].hp = 2;
    g.foes[0].timer = tuning(.pib).blows[0].tell;
    g.update(.{ .attack = true });
    advance(&g, 40, .{});
    try std.testing.expectEqual(.playing, g.state);
    for (g.foes) |f| try std.testing.expectEqual(@as(u8, 0), f.hp);
    try std.testing.expectEqual(tuning(.pib).souls, g.souls);
}

test "holding guard spends stamina, depleted guard breaks and back attacks bypass it" {
    var g = duel();
    g.foes[0].timer = 0.25;
    advance(&g, 32, .{ .guard = true });
    try std.testing.expectEqual(Feedback.block, g.feedback);
    try std.testing.expectApproxEqAbs(max_stamina - block_cost, g.stamina, 0.01);
    try std.testing.expect(g.velocity.z > 0 and g.hp == max_hp);
    g.foes[0].state = .windup;
    g.foes[0].timer = 0.001;
    g.stamina = 4;
    g.update(.{ .guard = true });
    try std.testing.expectEqual(Feedback.break_guard, g.feedback);
    try std.testing.expectEqual(Action.stagger, g.action);
    try std.testing.expect(g.hp == max_hp - tuning(.pib).blows[0].damage and g.stamina == 0);

    var back = duel();
    back.update(.{ .guard = true, .aim = v(0, 0, 1) });
    try std.testing.expectEqual(Feedback.hurt, back.feedback);
    try std.testing.expectEqual(@as(u8, max_hp - tuning(.pib).blows[0].damage), back.hp);
}

test "early roll avoids contact but roll recovery can be punished" {
    var g = duel();
    g.update(.{ .roll = true, .move = v(1, 0, 0) });
    try std.testing.expect(g.hp == max_hp and g.pos.x > 0 and g.stamina == max_stamina - roll_cost);
    g.action = .roll;
    g.timer = roll_time * 0.2;
    g.foes[0].state = .windup;
    g.foes[0].timer = tick;
    g.update(.{});
    try std.testing.expect(g.hp == max_hp - tuning(.pib).blows[0].damage);
}

test "a heavy interrupts a tell, a light attack hits once, hits respect facing" {
    var heavy = duel();
    sturdy(&heavy.foes[0]);
    heavy.foes[0].timer = tuning(.pib).blows[0].tell;
    heavy.update(.{ .heavy = true });
    for (0..60) |_| {
        heavy.update(.{});
        if (heavy.foes[0].hp < sturdy_hp) break;
    }
    try std.testing.expectEqual(@as(u8, 2), heavy.foes[0].hp);
    try std.testing.expectEqual(FoeState.stagger, heavy.foes[0].state);
    try std.testing.expect(heavy.foes[0].velocity.z < -5);
    var light = duel();
    sturdy(&light.foes[0]);
    light.foes[0].timer = tuning(.pib).blows[0].tell;
    light.update(.{ .attack = true });
    advance(&light, 45, .{});
    try std.testing.expectEqual(@as(u8, 3), light.foes[0].hp);
    try std.testing.expectEqual(FoeState.windup, light.foes[0].state);
    var miss = duel();
    sturdy(&miss.foes[0]);
    miss.foes[0].timer = tuning(.pib).blows[0].tell;
    miss.update(.{ .attack = true, .aim = v(0, 0, 1) });
    advance(&miss, 45, .{});
    try std.testing.expectEqual(@as(u8, sturdy_hp), miss.foes[0].hp);
}

test "knockback decays into the floor edge and blood lands as finite decals" {
    var g = Game.fresh();
    g.clearFoes();
    g.pos = v(arena.halfX() - arena.actor_radius - 0.04, 0, 0);
    g.velocity = v(12, 0, 1);
    g.fx.burst(.blood, zero, v(1, 0, 0), 48, 0.7);
    advance(&g, 120, .{});
    const clearance = arena.floorClearance(g.pos);
    try std.testing.expect(clearance >= arena.actor_radius - 0.00001 and clearance < arena.actor_radius + 0.002);
    try std.testing.expect(distXZ(g.velocity, zero) < 0.01);
    try std.testing.expect(g.fx.next_stain > 0);
    for (g.fx.particles) |p| try std.testing.expectEqual(@as(f32, 0), p.life);
    advance(&g, 600, .{});
    try std.testing.expectEqual(zero, g.velocity);
}

test "fatal hit freezes combat while its impact decays, and a fresh game restores resources" {
    var g = duel();
    g.hp = tuning(.pib).blows[0].damage;
    g.update(.{});
    try std.testing.expectEqual(.dead, g.state);
    try std.testing.expectEqual(.idle, g.action);
    try std.testing.expectEqual(.idle, g.queued);
    try std.testing.expect(g.motor_low > 0);
    advance(&g, 160, .{ .heal = true, .heavy = true });
    try std.testing.expect(g.hp == 0 and g.motor_low == 0 and g.shake == 0 and g.flasks == flask_count);
    g = Game.fresh();
    try std.testing.expect(g.state == .playing and g.hp == max_hp and g.souls == 0 and g.flasks == flask_count);
}

test "movement respects analog magnitude and a flask restores health" {
    var g = Game.fresh();
    g.update(.{ .move = v(0.4, 0, 0) });
    try std.testing.expectApproxEqAbs(0.4 * hero_motion.walk_speed * tick, g.pos.x, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1), g.face.x, 0.0001);
    const before_run = g.pos.x;
    g.update(.{ .move = v(0.4, 0, 0), .run = true });
    try std.testing.expectApproxEqAbs(0.4 * hero_motion.sprint_speed * tick, g.pos.x - before_run, 0.0001);
    g.hp = 30;
    g.update(.{ .heal = true });
    try std.testing.expect(g.hp == 30 + flask_heal and g.flasks == 1);
    for (g.fx.particles) |p| {
        if (p.life > 0 and p.kind == .heal) break;
    } else return error.MissingHealingEffect;
}

test "heavy contacts a body's width along the visible overhead sweep once" {
    for ([_]f32{ -1.5, 0, 1.5 }) |x| {
        var g = duel();
        g.foes[0] = .spawn(.pib, v(x, 0, -1.3));
        sturdy(&g.foes[0]);
        g.foes[0].state = .recover;
        g.foes[0].timer = 3;
        g.update(.{ .heavy = true });
        advance(&g, 95, .{});
        try std.testing.expectEqual(@as(u8, if (x == 0) 2 else sturdy_hp), g.foes[0].hp);
    }
}

test "a second hit and ordinary heavy hit cannot erase simultaneous parry and riposte cues" {
    var g = duel();
    g.souls = tuning(.pib).souls;
    g.foes[1] = g.foes[0];
    g.foes[1].pos.x = 0.22;
    sturdy(&g.foes[1]);
    parryDuelHit(&g);
    try std.testing.expectEqual(Feedback.parry, g.feedback);
    try std.testing.expect(g.foes[0].state == .parried and g.hp < max_hp);

    g.foes[0].pos = v(0.05, 0, -1.3);
    g.foes[1].pos = v(-0.05, 0, -1.3);
    g.start(.heavy);
    g.timer = heavy_time * 0.41;
    g.update(.{});
    try std.testing.expectEqual(Feedback.riposte, g.feedback);
    try std.testing.expect(g.foes[0].hp == 0 and g.foes[1].hp == 2);
}

test "a foe keeps its last heading when a roll crosses its center" {
    var g = duel();
    g.foes[0] = .spawn(.pib, g.pos);
    g.foes[0].face = v(1, 0, 0);
    g.foes[0].state = .chase;
    g.update(.{});
    try std.testing.expectEqual(FoeState.windup, g.foes[0].state);
    try std.testing.expectEqual(v(1, 0, 0), g.foes[0].face);
}

test "gateposts stop player and enemy strikes while a clear stroke beside a post connects" {
    for ([_]bool{ false, true }) |clear| {
        const z = gateZ() + (if (clear) @as(f32, 1.0) else 0);
        const hero = v(0.70, 0, z);
        const foe = v(2.10, 0, z);
        for ([_]bool{ false, true }) |heavy| {
            var g = duel();
            g.pos = hero;
            g.foes[0] = .spawn(.pib, foe);
            g.foes[0].state = .recover;
            g.foes[0].timer = 5;
            g.update(.{ .attack = !heavy, .heavy = heavy, .aim = v(1, 0, 0) });
            advance(&g, 86, .{});
            try std.testing.expectEqual(clear, g.foes[0].hp != tuning(.pib).hp);
        }
        var g = duel();
        g.pos = hero;
        g.foes[0].pos = foe;
        g.foes[0].face = v(-1, 0, 0);
        g.update(.{});
        try std.testing.expectEqual(clear, g.hp < max_hp);
    }
}

test "bodies and gas on different steps do not reach each other" {
    var upper = v(0, terrain.step, 0);
    var lower = zero;
    separate(&upper, &lower, foe_spacing, 0.5, false, false);
    try std.testing.expectEqual(v(0, terrain.step, 0), upper);
    try std.testing.expectEqual(zero, lower);
    const cloud = GasCloud{ .pos = lower, .remaining = GasCloud.lifetime / 2 };
    try std.testing.expect(cloud.covers(lower));
    try std.testing.expect(!cloud.covers(upper));
}

test "a charging pib hits through the open doorway but stops dealing damage across its lintel" {
    const center = arena.gates()[0].lintelCenter();
    for ([_]f32{ 0, center.y - torso_y }) |y| {
        var g = duel();
        g.pos = v(center.x, y, center.z + 0.4);
        const foe = &g.foes[0];
        foe.pos = v(center.x, y, center.z - 0.4);
        foe.face = v(0, 0, 1);
        foe.state = .dash;
        foe.timer = 0.2;
        g.advanceDash(foe, foe.tune().dash.?);
        try std.testing.expectEqual(y == 0, g.hp < max_hp);
    }
}

test "a trunk screens an idle foe from aggro and lock-on until the hero steps aside" {
    const t = arena.trees()[0];
    var g = duel();
    g.pos = v(t.x - 1.5, 0, t.z);
    g.foes[0] = .spawn(.pib, v(t.x + 1.5, 0, t.z));
    g.update(.{ .toggle_lock = true });
    try std.testing.expect(g.target == null and g.foes[0].state == .idle);
    g.pos.z += 1.8;
    g.update(.{ .toggle_lock = true });
    try std.testing.expect(g.target == 0 and g.foes[0].state == .chase);
}

test "slimes pursue a stationary opponent around posts and braziers from either side" {
    const bowl = arena.braziers()[1].pos;
    const contact_radius = arena.brazier_radius + arena.actor_radius;
    const rim_angle: f32 = std.math.pi / 20.0;
    for ([_][2]V{
        .{ v(0.70, 0, gateZ()), v(2.10, 0, gateZ()) },
        .{ v(bowl.x - 0.866, 0, bowl.z - 0.5), v(bowl.x + 0.866, 0, bowl.z + 0.5) },
        .{ v(0, 0, gateZ()), v(bowl.x + contact_radius * @cos(rim_angle), 0, bowl.z + contact_radius * @sin(rim_angle)) },
    }) |pair| {
        for (0..2) |i| {
            var g = duel();
            g.pos = pair[i];
            g.foes[0] = .spawn(.slime, pair[1 - i]);
            g.foes[0].state = .chase;
            for (0..5 * 120) |_| {
                g.update(.{});
                if (g.hp < max_hp) break;
            }
            try std.testing.expect(g.hp < max_hp);
        }
    }
}

test "walk, dodge and impulses stop at arena solids and at the marked platform edge" {
    var g = Game.fresh();
    g.clearFoes();
    const brazier = arena.braziers()[0].pos;
    g.pos = v(brazier.x, 0, brazier.z + 1.4);
    g.update(.{ .roll = true, .move = v(0, 0, -1) });
    advance(&g, 60, .{ .move = v(0, 0, -1) });
    try std.testing.expectApproxEqAbs(arena.actor_radius + arena.brazier_radius, distXZ(g.pos, brazier), 0.0001);
    g.pos = v(arena.pillar_x, 0, gateZ() + 1);
    g.velocity = v(0, 0, -12);
    advance(&g, 100, .{ .move = v(0, 0, -1) });
    try std.testing.expectApproxEqAbs(gateZ() + arena.pillar_depth / 2 + arena.actor_radius, g.pos.z, 0.0001);
    g.pos = zero;
    advance(&g, @intFromFloat(@ceil((arena.halfX() + 1) / (hero_motion.sprint_speed * tick))), .{ .move = v(1, 0, 0), .run = true });
    try std.testing.expectApproxEqAbs(arena.actor_radius, arena.floorClearance(g.pos), 0.0001);
}

test "stamina recovers under a quiet held guard even after blocking a hit" {
    var g = duel();
    g.foes[0].timer = 0.25;
    advance(&g, 32, .{ .guard = true });
    try std.testing.expectEqual(Feedback.block, g.feedback);
    g.foes[0].hp = 0;
    advance(&g, 400, .{ .guard = true });
    try std.testing.expectEqual(@as(f32, max_stamina), g.stamina);
    try std.testing.expect(g.guard and !g.parryActive());
}

fn lonePib(distance: f32) Game {
    var g = Game.with(.{ .pos = zero });
    const pib_index = arena.firstSpawn(.pib).?;
    for (&g.foes, 0..) |*f, i| if (i != pib_index) {
        f.hp = 0;
    };
    g.foes[pib_index].pos = v(0, 0, -distance);
    g.foes[pib_index].state = .chase;
    return g;
}

test "a pib in lunge range crouches, charges along the locked heading and lands a hit" {
    const dash = tuning(.pib).dash.?;
    var g = lonePib(4);
    const i = arena.firstSpawn(.pib).?;
    g.update(.{});
    try std.testing.expectEqual(FoeState.crouch, g.foes[i].state);
    try std.testing.expectApproxEqAbs(dash.cooldown, g.foes[i].dash_cooldown, tick);
    advance(&g, @intFromFloat(@ceil(dash.tell / tick)), .{});
    try std.testing.expectEqual(FoeState.dash, g.foes[i].state);
    advance(&g, @intFromFloat(@ceil(dash.duration / tick)), .{});
    try std.testing.expectEqual(@as(u8, max_hp - dash.damage), g.hp);
    try std.testing.expect(g.foes[i].state == .recover);
}

test "a dodged lunge sometimes trips the pib, which then lies still until it gets up" {
    const dash = tuning(.pib).dash.?;
    const i = arena.firstSpawn(.pib).?;
    var trips: usize = 0;
    var skids: usize = 0;
    for (0..24) |seed| {
        var g = lonePib(4);
        g.luck = std.Random.DefaultPrng.init(seed);
        g.update(.{});
        advance(&g, @intFromFloat(@ceil(dash.tell / tick)), .{});
        g.pos = v(3, 0, 0);
        advance(&g, @intFromFloat(@ceil(dash.duration / tick) + 1), .{});
        try std.testing.expectEqual(@as(u8, max_hp), g.hp);
        switch (g.foes[i].state) {
            .fallen => {
                trips += 1;
                const lying = g.foes[i].pos;
                advance(&g, @intFromFloat(dash.fallen_time / tick - 2), .{});
                try std.testing.expect(g.foes[i].state == .fallen and distXZ(lying, g.foes[i].pos) < 0.4);
                advance(&g, 4, .{});
                try std.testing.expect(g.foes[i].state != .fallen);
            },
            .recover => skids += 1,
            else => return error.LungeDidNotEnd,
        }
    }
    try std.testing.expect(trips > 0 and skids > 0);
}

test "a lunge waits out its cooldown before the next charge" {
    const dash = tuning(.pib).dash.?;
    var g = lonePib(4);
    const i = arena.firstSpawn(.pib).?;
    g.foes[i].dash_cooldown = 1;
    g.update(.{});
    try std.testing.expectEqual(FoeState.chase, g.foes[i].state);
    g = lonePib(dash.max_range + 0.5);
    g.update(.{});
    try std.testing.expectEqual(FoeState.chase, g.foes[i].state);
}

test "a pib winds up inside its trigger range and keeps chasing just beyond it" {
    const pib_index = arena.firstSpawn(.pib).?;
    var g = lonePib(1.0);
    try std.testing.expectEqual(FoeKind.pib, g.foes[pib_index].kind);
    try std.testing.expectEqual(tuning(.pib).hp, g.foes[pib_index].hp);
    g.update(.{});
    try std.testing.expectEqual(FoeState.windup, g.foes[pib_index].state);
    advance(&g, @as(usize, @intFromFloat(@ceil(tuning(.pib).blows[0].tell / tick))) + 2, .{});
    try std.testing.expectEqual(@as(u8, max_hp - tuning(.pib).blows[0].damage), g.hp);
    g = lonePib(1.3);
    g.update(.{});
    try std.testing.expectEqual(FoeState.chase, g.foes[pib_index].state);
}

fn loneSlime(kind: FoeKind) Game {
    var g = Game.with(.{ .pos = zero });
    g.clearFoes();
    g.foes[0] = .spawn(kind, v(0, 0, -1.2));
    return g;
}

fn living(g: *const Game) usize {
    var count: usize = 0;
    for (g.foes) |f| count += @intFromBool(f.hp > 0);
    return count;
}

test "each slime winds up at its new range and reaches a retreating hero" {
    for ([_]FoeKind{ .slime, .slime_half, .slime_quarter }, [_]f32{ 1.60, 1.30, 1.06 }, [_]f32{ 1.90, 1.55, 1.25 }, [_]usize{ 64, 52, 43 }) |kind, trigger, reach, ticks| {
        var g = loneSlime(kind);
        const foe = &g.foes[0];
        foe.pos = v(0, 0, -trigger);
        foe.state = .chase;
        g.update(.{});
        try std.testing.expectEqual(FoeState.windup, foe.state);
        g.pos.z = reach - trigger;
        advance(&g, ticks, .{});
        try std.testing.expectEqual(FoeState.recover, foe.state);
        try std.testing.expectEqual(max_hp - foe.attack().damage, g.hp);
    }
}

test "a blow that leaves a slime under half its hp splits it into two halves" {
    var g = loneSlime(.slime);
    g.foes[0].hp = 10;
    g.strike(&g.foes[0], .swing);
    try std.testing.expectEqual(@as(usize, 1), living(&g));
    g.strike(&g.foes[0], .swing);
    try std.testing.expectEqual(@as(usize, 2), living(&g));
    for (g.foes) |f| if (f.hp > 0) {
        try std.testing.expectEqual(FoeKind.slime_half, f.kind);
        try std.testing.expectEqual(@as(u8, 3), f.hp);
        try std.testing.expectEqual(@as(u8, 3), f.max_hp);
    };
    var halves: [2]V = undefined;
    var n: usize = 0;
    for (g.foes) |f| if (f.hp > 0) {
        halves[n] = f.pos;
        n += 1;
    };
    try std.testing.expect(distXZ(halves[0], halves[1]) > 0.3);
    try std.testing.expectEqual(@as(u16, 0), g.souls);
}

test "a split half cannot be struck again by the swing that split it" {
    var g = loneSlime(.slime);
    g.foes[0].hp = 8;
    g.foes[0].state = .stagger;
    g.foes[0].timer = 5;
    g.update(.{ .attack = true, .aim = v(0, 0, -1) });
    advance(&g, 45, .{});
    try std.testing.expectEqual(@as(usize, 2), living(&g));
    for (g.foes) |f| if (f.hp > 0) try std.testing.expectEqual(@as(u8, 3), f.hp);
}

test "gas poisons at its own rate while a weaker slime poison is running" {
    var g = loneSlime(.slime);
    g.foes[0].hp = 0;
    g.poison = 4;
    g.poison_rate = tuning(.slime).poison.?.per_second;
    g.gas[0] = .{ .pos = g.pos, .remaining = GasCloud.lifetime };
    advance(&g, 240, .{});
    const slime_ticks: f32 = GasCloud.interval - 1;
    const expected = (g.poison_rate * slime_ticks + GasCloud.poison_rate * (240 - slime_ticks)) * tick;
    try std.testing.expectApproxEqAbs(expected, @as(f32, @floatFromInt(max_hp - g.hp)), 1);
}

test "a lethal blow never splits and a quarter slime never splits" {
    var g = loneSlime(.slime_half);
    g.foes[0].hp = 2;
    g.strike(&g.foes[0], .swing);
    try std.testing.expectEqual(@as(usize, 0), living(&g));
    try std.testing.expectEqual(tuning(.slime_half).souls, g.souls);
    g = loneSlime(.slime_quarter);
    g.foes[0].hp = 3;
    g.strike(&g.foes[0], .swing);
    try std.testing.expectEqual(@as(usize, 1), living(&g));
}

test "a big slime can become four quarters inside the reserved slots" {
    var g = Game.with(.{ .pos = v(20, 0, 20) });
    const start = living(&g);
    const big = arena.firstSpawn(.slime).?;
    var hits: usize = 0;
    while (hits < 40) : (hits += 1) {
        for (&g.foes) |*f| {
            if (f.hp == 0 or !f.tune().hops or f.tune().splits == null) continue;
            if (distXZ(f.pos, arena.spawns()[big].pos) > 4) continue;
            f.hp = @max(f.hp, 2);
            g.strike(f, .swing);
            break;
        }
    }
    var quarters: usize = 0;
    for (g.foes) |f| quarters += @intFromBool(f.hp > 0 and f.kind == .slime_quarter);
    try std.testing.expectEqual(@as(usize, 4), quarters);
    try std.testing.expectEqual(start + 3, living(&g));
}

test "ambient slime spores preserve the combat random stream" {
    var g = loneSlime(.slime);
    var expected = g.luck;
    for (0..240) |_| g.shedSpores();
    try std.testing.expectEqual(expected.random().int(u64), g.luck.random().int(u64));
}

test "a slime hit can poison the hero, who then loses health over time" {
    var poisoned = false;
    for (0..32) |seed| {
        var g = loneSlime(.slime);
        g.luck = std.Random.DefaultPrng.init(seed);
        g.foes[0].face = v(0, 0, 1);
        g.foes[0].state = .windup;
        g.foes[0].timer = tick;
        g.update(.{});
        const struck = max_hp - tuning(.slime).blows[0].damage;
        try std.testing.expectEqual(@as(u8, struck), g.hp);
        if (g.poison == 0) continue;
        poisoned = true;
        g.foes[0].hp = 0;
        const poison = tuning(.slime).poison.?;
        advance(&g, @intFromFloat(@ceil(poison.duration / tick) + 2), .{});
        const lost = struck - g.hp;
        try std.testing.expectApproxEqAbs(poison.per_second * poison.duration, @as(f32, @floatFromInt(lost)), 1);
        try std.testing.expectEqual(@as(f32, 0), g.poison);
        const settled = g.hp;
        advance(&g, 240, .{});
        try std.testing.expectEqual(settled, g.hp);
        break;
    }
    try std.testing.expect(poisoned);
}

fn ticksOf(seconds: f32) usize {
    return @intFromFloat(@ceil(seconds / tick));
}

fn loneGolem(distance: f32) Game {
    var g = Game.with(.{ .pos = zero, .face = v(0, 0, -1) });
    g.clearFoes();
    g.foes[0] = .spawn(.golem, v(0, 0, -distance));
    g.foes[0].state = .chase;
    return g;
}

fn golemSwings(blow: GolemBlow, hero: V, input: Input) Game {
    var g = loneGolem(4);
    g.foes[0].face = v(0, 0, 1);
    g.foes[0].windUp(@intFromEnum(blow));
    const tell = golem_blows.get(blow).tell;
    advance(&g, ticksOf(tell * golemCommit(blow)) + 1, input);
    g.pos = hero;
    advance(&g, ticksOf(g.foes[0].timer) + 1, input);
    return g;
}

test "a golem picks its slam from afar and its sweep up close" {
    for ([_]f32{ 4.2, 2.0 }, [_]GolemBlow{ .slam, .sweep }) |distance, blow| {
        var g = loneGolem(distance);
        g.update(.{});
        try std.testing.expectEqual(FoeState.windup, g.foes[0].state);
        try std.testing.expectEqual(@intFromEnum(blow), g.foes[0].blow);
    }
    var far = loneGolem(golem_blows.get(.slam).trigger + 0.2);
    far.update(.{});
    try std.testing.expectEqual(FoeState.chase, far.foes[0].state);
}

test "the golem lands forward by the end of each attack" {
    for (std.enums.values(GolemBlow)) |blow| {
        const g = golemSwings(blow, v(5, 0, 0), .{});
        try std.testing.expectApproxEqAbs(-4 + golemLeapDistance(blow), g.foes[0].pos.z, 0.001);
    }
}

test "a sweep can stop after one hit or cross back once before recovery" {
    var single = false;
    var double = false;
    for (0..32) |seed| {
        var g = loneGolem(3);
        const f = &g.foes[0];
        f.windUp(@intFromEnum(GolemBlow.sweep));
        g.luck = std.Random.DefaultPrng.init(seed);
        while (f.state == .windup and !f.return_sweep) g.update(.{});
        if (f.return_sweep) {
            const end = golem_model.of(f.*, g.time);
            const hp = g.hp;
            while (f.state == .windup) g.update(.{});
            const crossed = golem_model.of(f.*, g.time);
            try std.testing.expect(end.swing - crossed.swing > 5.4);
            try std.testing.expect(g.hp < hp);
            double = true;
        } else single = true;
        try std.testing.expectEqual(FoeState.recover, f.state);
        if (single and double) break;
    }
    try std.testing.expect(single and double);
}

test "the sweep reaches four meters and leaves an opening directly behind" {
    const b = golem_blows.get(.sweep);
    const face = v(0, 0, 1);
    try std.testing.expect(inArc(zero, face, v(0, 0, 4), b.reach, b.zone.arc));
    try std.testing.expect(!inArc(zero, face, v(0, 0, 4.1), b.reach, b.zone.arc));
    try std.testing.expect(inArc(zero, face, v(1, 0, -2), b.reach, b.zone.arc));
    try std.testing.expect(!inArc(zero, face, v(0, 0, -2), b.reach, b.zone.arc));
}

test "a moving golem sheds spaced drops that leave mud on the ground" {
    var g = loneGolem(8);
    advance(&g, ticksOf(1.25), .{});
    try std.testing.expect(g.fx.next_particle >= 2 and g.fx.next_particle <= 3);
    try std.testing.expect(g.fx.next_stain >= 1);
    for (g.fx.stains[0..g.fx.next_stain]) |mark| {
        try std.testing.expectEqual(.mud, mark.fluid);
        try std.testing.expect(mark.pos.z < g.foes[0].pos.z);
    }
}

test "the slam crushes down its lane, a step aside escapes it, and it recharges before the next" {
    const slam = golem_blows.get(.slam);
    var g = golemSwings(.slam, zero, .{});
    try std.testing.expectEqual(@as(u8, max_hp - slam.damage), g.hp);
    try std.testing.expectEqual(FoeState.recover, g.foes[0].state);
    const aside = golemSwings(.slam, v(-1.2, 0, 0), .{});
    try std.testing.expectEqual(@as(u8, max_hp), aside.hp);
    const beyond = golemSwings(.slam, v(0, 0, slam.reach + golemLeapDistance(.slam) - 4 + 0.2), .{});
    try std.testing.expectEqual(@as(u8, max_hp), beyond.hp);
    g.hp = max_hp;
    advance(&g, ticksOf(slam.recover) + 1, .{});
    const before = distXZ(g.pos, g.foes[0].pos);
    advance(&g, 10, .{});
    try std.testing.expectEqual(FoeState.chase, g.foes[0].state);
    try std.testing.expect(distXZ(g.pos, g.foes[0].pos) < before);
}

test "the sweep catches a hero at the golem's flank that the whack misses" {
    const flank = v(1.4, 0, -4);
    const sweep = golemSwings(.sweep, flank, .{});
    try std.testing.expectEqual(@as(u8, max_hp - golem_blows.get(.sweep).damage), sweep.hp);
    const whack = golemSwings(.whack, flank, .{});
    try std.testing.expectEqual(@as(u8, max_hp), whack.hp);
    const front = golemSwings(.whack, v(0, 0, -2.6), .{});
    try std.testing.expectEqual(@as(u8, max_hp - golem_blows.get(.whack).damage), front.hp);
}

test "a golem tracks a sidestep during the windup and a timed dodge escapes its committed slam" {
    var g = loneGolem(4);
    g.foes[0].windUp(@intFromEnum(GolemBlow.slam));
    g.pos.x = 1.4;
    const tell = g.foes[0].attack().tell;
    advance(&g, ticksOf(tell * golemCommit(.slam)) + 1, .{});
    const face = g.foes[0].face;
    try std.testing.expect(dot(face, dirXZ(g.foes[0].pos, g.pos)) > 0.999);
    g.update(.{ .roll = true, .move = v(1, 0, 0) });
    advance(&g, ticksOf(g.foes[0].timer) + 1, .{});
    try std.testing.expectEqual(face, g.foes[0].face);
    try std.testing.expectEqual(@as(u8, max_hp), g.hp);
}

test "the overhead golem slam breaks a held guard" {
    const g = golemSwings(.slam, zero, .{ .guard = true, .aim = v(0, 0, -1) });
    try std.testing.expectEqual(Feedback.break_guard, g.feedback);
    try std.testing.expectEqual(@as(u8, max_hp - golem_blows.get(.slam).damage), g.hp);
}

test "a light swing reaches the golem's wide body where it would miss a pib" {
    const distance = light_reach + light_strike.advance + (tuning(.golem).girth - arena.actor_radius) / 2;
    for ([_]FoeKind{ .golem, .pib }, [_]bool{ true, false }) |kind, hits| {
        var g = loneGolem(distance);
        g.foes[0] = .spawn(kind, v(0, 0, -distance));
        sturdy(&g.foes[0]);
        g.foes[0].state = .stagger;
        g.foes[0].timer = 1;
        g.update(.{ .attack = true, .aim = v(0, 0, -1) });
        advance(&g, 45, .{});
        try std.testing.expectEqual(hits, g.foes[0].hp < sturdy_hp);
    }
}

test "a slam shakes and rumbles faintly, fading with distance" {
    var near = Game.with(.{ .pos = zero });
    near.quake(v(0, 0, -3));
    var far = Game.with(.{ .pos = zero });
    far.quake(v(0, 0, -9));
    var beyond = Game.with(.{ .pos = zero });
    beyond.quake(v(0, 0, -quake_reach));
    try std.testing.expect(near.shake > far.shake and far.shake > 0 and beyond.shake == 0);
    try std.testing.expect(near.motor_low > far.motor_low and beyond.motor_low == 0);
    var hurt = Game.with(.{ .pos = zero });
    hurt.impact(.hurt);
    try std.testing.expect(near.shake < 0.5 * hurt.shake);
}

test "foe spawns stand clear of trunks and props" {
    for (arena.spawns()) |spawn| {
        try std.testing.expectEqual(spawn.pos, arena.move(spawn.pos, spawn.pos));
        for (arena.trees()) |t| try std.testing.expect(distXZ(spawn.pos, v(t.x, 0, t.z)) >= 2);
    }
}

test "a sword hit bursts a bloat at impact and its last cloud can kill the hero" {
    var g = Game.with(.{ .pos = zero, .hp = 4 });
    g.clearFoes();
    const at = v(0, 0, -1.25);
    g.foes[0] = .spawn(.bloat, at);
    g.foes[0].pos = at;
    g.foes[0].state = .stagger;
    g.foes[0].timer = 1;
    g.update(.{ .attack = true, .aim = v(0, 0, -1) });
    for (0..60) |_| {
        if (g.gas[0].remaining != 0) break;
        g.update(.{});
    }
    try std.testing.expectEqual(at, g.gas[0].pos);
    try std.testing.expectEqual(@as(u8, 0), g.foes[0].hp);
    try std.testing.expectEqual(tuning(.bloat).souls, g.souls);
    try std.testing.expectEqual(.playing, g.state);
    advance(&g, 240, .{ .guard = true });
    try std.testing.expectEqual(.dead, g.state);
}

test "a proximity burst poisons nearby foes, chains another sac, and dissipates" {
    var g = Game.with(.{ .pos = zero });
    g.clearFoes();
    g.foes[0] = .spawn(.bloat, v(0, 0, -1));
    g.foes[0].pos.y = 0;
    g.foes[0].state = .windup;
    g.foes[0].timer = tick;
    g.foes[1] = .spawn(.bloat, v(0, 0, -2.1));
    g.foes[1].pos.y = 0;
    g.foes[1].state = .stagger;
    g.foes[1].timer = 1;
    g.foes[2] = .spawn(.pib, v(1.1, 0, -1));
    g.foes[2].state = .stagger;
    g.foes[2].timer = 8;
    g.update(.{});
    try std.testing.expectEqual(@as(u8, max_hp), g.hp);
    g.pos = v(0, 0, 8);
    advance(&g, GasCloud.interval + 1, .{});
    try std.testing.expectEqual(@as(u8, 0), g.foes[1].hp);
    try std.testing.expect(g.gas[1].remaining > 0);
    try std.testing.expect(g.foes[2].hp < tuning(.pib).hp);
    advance(&g, GasCloud.lifetime + 1, .{});
    try std.testing.expectEqual(@as(u8, max_hp), g.hp);
    for (g.gas) |cloud| try std.testing.expectEqual(@as(u16, 0), cloud.remaining);
    for (g.foes) |f| try std.testing.expectEqual(@as(u8, 0), f.hp);
}

test "a bloat can climb out of sword reach and descend to burst" {
    var g = Game.with(.{ .pos = zero });
    g.clearFoes();
    const f = &g.foes[0];
    for (0..32) |seed| {
        g.luck = std.Random.DefaultPrng.init(seed);
        f.* = .spawn(.bloat, v(0, 0, -1));
        f.state = .chase;
        g.advanceFoe(f);
        if (f.flight_lift > 0) break;
    } else return error.MissingAscent;
    for (0..90) |_| g.advanceFoe(f);
    try std.testing.expect(f.pos.y > 2 and f.state == .chase);
    for ([_]Action{ .swing, .heavy }) |attack| {
        g.start(attack);
        var walking = false;
        while (g.action != .idle) g.advanceAction(.{}, &walking);
        try std.testing.expect(f.hp > 0);
    }
    for (0..700) |_| {
        g.advanceFoe(f);
        if (f.state == .windup) break;
    } else return error.MissingDescent;
    try std.testing.expect(sameLevel(f.pos, g.pos));
}

test "a traveling bloat leaves a small falling drip behind its path" {
    var g = Game.with(.{ .pos = zero });
    g.clearFoes();
    g.foes[0] = .spawn(.bloat, v(0, 0, -4));
    const drop = for (0..80) |_| {
        g.update(.{});
        if (g.fx.next_particle > 0) break g.fx.particles[0];
    } else return error.MissingDrip;
    try std.testing.expectEqual(.ichor, drop.kind);
    try std.testing.expect(drop.velocity.y < 0 and drop.pos.y < g.foes[0].pos.y + bloat_drip_height);
    try std.testing.expect(drop.pos.z < g.foes[0].pos.z);
    advance(&g, 120, .{});
    for (g.fx.stains) |stain| if (stain.life > 0 and stain.fluid == .ichor) return;
    return error.MissingDripMark;
}

test "lock tracks a living foe through strafes, switches in screen order, and releases" {
    var g = Game.with(.{ .pos = zero });
    g.clearFoes();
    const positions = [_]V{ v(-3, 0, -2), v(0, 0, -2), v(3, 0, -2) };
    for (g.foes[0..positions.len], positions) |*f, pos| f.* = .spawn(.slime, pos);
    g.update(.{ .toggle_lock = true, .move = v(1, 0, 0) });
    try std.testing.expectEqual(@as(?usize, 1), g.target);
    try std.testing.expect(g.pos.x > 0 and g.face.z < -0.99);
    g.update(.{ .cycle_target = 1, .attack = true, .aim = v(0, 0, 1) });
    try std.testing.expectEqual(@as(?usize, 2), g.target);
    try std.testing.expect(g.face.x > 0 and g.face.z < 0);
    g.foes[2].hp = 0;
    g.update(.{});
    try std.testing.expectEqual(@as(?usize, 1), g.target);
    g.update(.{ .cycle_target = -1 });
    try std.testing.expectEqual(@as(?usize, 0), g.target);
    g.update(.{ .toggle_lock = true });
    try std.testing.expectEqual(@as(?usize, null), g.target);
    g.update(.{ .toggle_lock = true });
    g.foes[g.target.?].pos = v(25, 0, 0);
    g.update(.{});
    try std.testing.expectEqual(@as(?usize, null), g.target);
}

test "remembered ground cannot reveal or lock a foe behind the gatepost" {
    var g = Game.with(.{ .pos = v(0, 0, gateZ() - 0.55) });
    g.foes[0].pos = v(arena.pillar_x, 0, gateZ() - 0.65);
    for (g.foes[1..]) |*f| f.hp = 0;
    g.vision.reveal(g.pos);
    g.target = g.nearestTarget();
    try std.testing.expectEqual(@as(?usize, 0), g.target);
    g.pos = v(arena.pillar_x, 0, gateZ() + 1.5);
    g.vision.reveal(g.pos);
    g.refreshTarget();
    try std.testing.expect(g.target == null and g.nearestTarget() == null);
    try std.testing.expect(@import("art.zig").Actors.init(&g).foes[0] == null);
}

test "attack weight controls forward travel through impact" {
    for ([_]bool{ false, true }, [_]f32{ light_strike.advance, heavy_strike.advance }) |heavy, distance| {
        var g = Game.with(.{ .pos = zero, .face = v(1, 0, 0) });
        g.update(.{ .attack = !heavy, .heavy = heavy, .aim = g.face });
        while (g.action != .idle) g.update(.{});
        try std.testing.expectApproxEqAbs(distance, g.pos.x, 0.001);
        try std.testing.expectApproxEqAbs(@as(f32, 0), g.pos.z, 0.001);
    }
}

test "chained light swings alternate forehand and backhand, and a fresh swing is a forehand" {
    var g = Game.with(.{ .pos = zero, .face = v(1, 0, 0) });
    g.clearFoes();
    g.update(.{ .attack = true, .aim = g.face });
    for ([_]melee.Cut{ .fore, .back, .fore }, 0..) |cut, i| {
        try std.testing.expectEqual(Action.swing, g.action);
        try std.testing.expectEqual(cut, g.cut);
        while (g.timer > tick) g.update(.{});
        g.update(.{ .attack = i < 2, .aim = g.face });
        g.update(.{});
    }
    try std.testing.expectEqual(Action.idle, g.action);
    g.update(.{});
    g.update(.{ .attack = true, .aim = g.face });
    try std.testing.expectEqual(Action.swing, g.action);
    try std.testing.expectEqual(melee.Cut.fore, g.cut);
}

test "sprinting spends stamina according to ground covered and exhaustion returns to a walk" {
    var g = Game.with(.{ .pos = zero, .stamina = 14 });
    g.clearFoes();
    const run = Input{ .move = v(1, 0, 0), .run = true };
    advance(&g, 60, run);
    try std.testing.expectApproxEqAbs(@as(f32, 7), g.stamina, 0.01);
    advance(&g, 64, run);
    try std.testing.expect(g.sprint_exhausted and g.stamina < 1);
    const before = g.pos;
    g.update(run);
    try std.testing.expectApproxEqAbs(hero_motion.walk_speed * tick, g.pos.x - before.x, 0.00001);
    const spent = g.stamina;
    g.update(.{ .run = true });
    try std.testing.expect(g.stamina >= spent);
    advance(&g, 170, .{ .run = true });
    try std.testing.expect(!g.sprint_exhausted and g.stamina > sprint_recovery);
}

test "locked directional switching skips hidden or opposite targets and preserves free aim" {
    var g = Game.with(.{ .pos = zero });
    g.foes[0].pos = v(0, 0, -3);
    g.foes[1].pos = v(3, 0, -2.5);
    g.foes[2].pos = v(-2, 0, -3);
    const right = Input{ .flick_target = v(1, 0, 0) };
    g.update(right);
    try std.testing.expect(g.target == null);
    g.target = 0;
    g.update(right);
    try std.testing.expectEqual(@as(?usize, 1), g.target);
    g.update(right);
    try std.testing.expectEqual(@as(?usize, 1), g.target);
    g.target = 0;
    g.foes[1].pos = v(12, 0, -2.5);
    g.update(right);
    try std.testing.expectEqual(@as(?usize, 0), g.target);
}

test "roll launches on input and lands at the requested walking velocity" {
    for ([_]V{ zero, v(1, 0, 0), v(0, 0, 0.5) }) |exit| {
        var g = Game.with(.{ .pos = zero, .face = v(1, 0, 0) });
        g.update(.{ .roll = true, .move = v(1, 0, 0) });
        try std.testing.expect(g.pos.x / tick > 11);
        var last = zero;
        while (g.action == .roll) {
            const before = g.pos;
            g.update(.{ .move = exit });
            last = rl.math.vector3Subtract(g.pos, before);
        }
        try std.testing.expect(g.pos.x > 3);
        const landing = g.pos;
        g.update(.{ .move = exit });
        try std.testing.expect(distXZ(rl.math.vector3Subtract(g.pos, landing), last) < 0.0001);
    }
}

test "insufficient stamina pulses once per action press or exhausted sprint attempt" {
    for ([_]Input{ .{ .attack = true }, .{ .heavy = true }, .{ .roll = true } }) |press| {
        var g = Game.with(.{ .stamina = 0, .rest = 1 });
        g.update(press);
        try std.testing.expectEqual(Action.idle, g.action);
        try std.testing.expectEqual(stamina_flash_time, g.stamina_flash);
        try std.testing.expect(g.motor_low > 0 and g.motor_low < 0.25);
        g.update(.{});
        try std.testing.expect(g.stamina_flash < stamina_flash_time);
    }
    var g = Game.with(.{ .stamina = 0, .rest = 1 });
    const run = Input{ .move = v(1,0,0), .run = true };
    g.update(run);
    try std.testing.expectEqual(stamina_flash_time, g.stamina_flash);
    for (0..32) |_| g.update(run);
    try std.testing.expectEqual(@as(f32, 0), g.stamina_flash);
    g.update(.{});
    g.update(run);
    try std.testing.expectEqual(stamina_flash_time, g.stamina_flash);
}

const terrain = arena.terrain;

fn onTerrainMap() !void {
    const world = @import("world.zig");
    var w = try world.loadBundled(world.terrain_fixture);
    defer w.deinit();
    try arena.load(&w);
}

fn backToFixture() void {
    const world = @import("world.zig");
    var w = world.loadBundled(world.fixture_map) catch unreachable;
    defer w.deinit();
    arena.load(&w) catch unreachable;
}

test "the hero is walled by the cliff, climbs its ladder, drops off its lip and is stopped by water" {
    try onTerrainMap();
    defer backToFixture();
    var g = Game.fresh();
    g.clearFoes();
    g.pos = v(3, 0, 0);
    advance(&g, 120, .{ .move = v(0, 0, 1) });
    try std.testing.expectApproxEqAbs(2 - arena.actor_radius, g.pos.z, 0.001);
    try std.testing.expectEqual(@as(f32, 0), g.pos.y);
    g.pos = v(0.25, 0, 0.5);
    var started: ?usize = null;
    var topped: ?usize = null;
    for (0..240) |i| {
        g.update(.{ .move = v(0, 0, 1) });
        if (started == null and g.climb != null) started = i;
        if (topped == null and g.climb == null and g.pos.y >= terrain.step - 0.001) topped = i;
    }
    const ticks: f32 = @floatFromInt(topped.? - started.?);
    try std.testing.expectApproxEqAbs(terrain.step / terrain.climb_speed / tick, ticks, 2);
    try std.testing.expectApproxEqAbs(terrain.step, g.pos.y, 0.001);
    try std.testing.expect(g.pos.z > 2 + arena.actor_radius);
    g.pos = v(3, terrain.step, 4);
    var airborne = false;
    for (0..180) |_| {
        g.update(.{ .move = v(0, 0, -1) });
        if (g.pos.y > 0.001 and g.pos.y < terrain.step - 0.001) airborne = true;
    }
    try std.testing.expect(airborne and g.pos.y == 0 and g.pos.z < 2);
    advance(&g, 240, .{ .move = v(0, 0, -1) });
    try std.testing.expectApproxEqAbs(-4 + arena.actor_radius, g.pos.z, 0.001);
}

test "humanoid ladder poses alternate with height and blend out at either end" {
    try onTerrainMap();
    defer backToFixture();
    var climb = arena.Climb{ .ladder = 0, .t = 0, .up = true };
    try std.testing.expectEqual(@as(f32, 0), arena.Climb.pose(climb).weight);
    const l = arena.groundMap().ladders.get(0);
    climb.t = 0.30 / (l.high - l.low);
    const first = arena.Climb.pose(climb);
    try std.testing.expectEqual(@as(f32, 1), first.weight);
    try std.testing.expectApproxEqAbs(@as(f32, 1), first.beat, 0.0001);
    climb.up = false;
    try std.testing.expectEqual(first, arena.Climb.pose(climb));
    climb.t = 0.90 / (l.high - l.low);
    try std.testing.expectApproxEqAbs(-first.beat, arena.Climb.pose(climb).beat, 0.0001);
    climb.t = 1;
    try std.testing.expectEqual(@as(f32, 0), arena.Climb.pose(climb).weight);
}

test "taking a ladder drops guard and parry until the hero steps off" {
    try onTerrainMap();
    defer backToFixture();
    var g = Game.fresh();
    g.clearFoes();
    g.pos = v(0.25, 0, 1.55);
    g.update(.{ .guard = true });
    try std.testing.expect(g.guard and !g.parryActive());
    g.update(.{ .move = v(0, 0, 1), .guard = true });
    try std.testing.expect(g.climb != null and !g.guard and !g.parryActive());
    g.update(.{});
    g.update(.{ .guard = true, .parry = true });
    try std.testing.expect(g.climb != null and !g.guard and !g.parryActive());
    const ascent_ticks = @as(usize, @intFromFloat(@ceil(terrain.step / terrain.climb_speed / tick)));
    advance(&g, ascent_ticks + 1, .{ .guard = true });
    try std.testing.expect(g.climb == null and g.guard);
}

test "a bloat holds altitude over the flooded pit and flies straight up a cliff" {
    try onTerrainMap();
    defer backToFixture();
    var g = Game.fresh();
    g.clearFoes();
    g.pos = v(3, terrain.step, 6);
    const f = &g.foes[0];
    f.* = .spawn(.bloat, v(3, 0, -12));
    f.state = .chase;
    var over_water = false;
    var on_plateau = false;
    for (0..1600) |_| {
        g.update(.{});
        if (arena.groundMap().wet(f.pos.x, f.pos.z)) {
            over_water = true;
            try std.testing.expect(f.pos.y >= cruise_height);
        }
        if (f.pos.z > 2.5) {
            on_plateau = true;
            try std.testing.expect(f.pos.y >= terrain.step);
            break;
        }
        try std.testing.expectApproxEqAbs(@as(f32, 3), f.pos.x, 0.001);
    }
    try std.testing.expect(over_water and on_plateau);
}

test "a pib climbs the ladder to the hero, a slime takes the ramp, and both walk around the pit" {
    try onTerrainMap();
    defer backToFixture();
    for ([_]FoeKind{ .pib, .slime }) |kind| {
        var g = Game.fresh();
        g.clearFoes();
        g.pos = v(0, terrain.step, 6);
        g.foes[0] = .spawn(kind, v(0.25, 0, -1));
        g.foes[0].state = .chase;
        var climbed = false;
        var rose_at: ?f32 = null;
        for (0..120 * 20) |_| {
            g.update(.{});
            const f = g.foes[0];
            climbed = climbed or f.climb != null;
            if (rose_at == null and f.pos.y > terrain.step / 2) rose_at = f.pos.x;
            if (f.pos.y >= terrain.step - 0.001 and distXZ(f.pos, g.pos) < 3) break;
        }
        try std.testing.expectApproxEqAbs(terrain.step, g.foes[0].pos.y, 0.001);
        try std.testing.expectEqual(kind == .pib, climbed);
        try std.testing.expectApproxEqAbs(@as(f32, if (kind == .pib) 0.25 else 6), rose_at.?, 1);
    }
    var g = Game.fresh();
    g.clearFoes();
    g.pos = v(0, 0, -12);
    g.foes[0] = .spawn(.pib, v(0, 0, -2));
    g.foes[0].state = .chase;
    var closest: f32 = std.math.inf(f32);
    for (0..120 * 20) |_| {
        g.update(.{});
        try std.testing.expect(!arena.groundMap().wet(g.foes[0].pos.x, g.foes[0].pos.z));
        closest = @min(closest, distXZ(g.foes[0].pos, g.pos));
    }
    try std.testing.expect(closest < 2);
}

test "high ground hides itself and the low ground past it, from the fog and from a foe's eye" {
    try onTerrainMap();
    defer backToFixture();
    const vision = @import("vision.zig");
    var fog = vision.Vision{};
    fog.setPhase(vision.noon, null);
    const low = v(3, 0, 0);
    fog.reveal(low);
    try std.testing.expect(!fog.canSee(low, v(3, terrain.step, 4)));
    try std.testing.expect(fog.canSee(low, v(3, 0, 1.75)));
    const past_block = v(-10.5, 0, -5);
    fog.reveal(past_block);
    try std.testing.expect(!fog.canSee(past_block, v(-10.5, 0, 1.25)));
    try std.testing.expect(fog.canSee(past_block, v(-10.5, 0, -3)));
    const high = v(3, terrain.step, 5);
    fog.reveal(high);
    try std.testing.expect(fog.canSee(high, low));
    try std.testing.expect(arena.sightCoverage(high, low) > 0);
    try std.testing.expectEqual(@as(f32, 0), arena.sightCoverage(low, high));
}
