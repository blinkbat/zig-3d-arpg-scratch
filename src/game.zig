const std = @import("std");
const rl = @import("raylib");
const fx = @import("fx.zig");
const arena = @import("arena.zig");
const melee = @import("melee.zig");
const hero_motion = @import("hero_motion.zig");
const bloat_scale = @import("bloat.zig").scale;
const bloat_drip_height = @import("bloat.zig").drip_height;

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
pub const max_stamina = 100;
pub const stamina_flash_time: f32 = 0.24;
// The play camera sits this far above and south of its target.
pub const camera_offset = v(0, 17.05, 15.35);
pub const torso_y: f32 = 0.95;
pub const focus_y: f32 = 0.9;
pub const guard_speed: f32 = 2.15;
const roll_cost: f32 = 23;
// The landing turns toward the aim, then the stride takes over from the dodge.
pub const roll_turn_start: f32 = 0.65;
pub const roll_exit_end: f32 = 0.96;
const aggro_range: f32 = 4.85;
const foe_spacing: f32 = 0.82;
const guard_reach: f32 = 2.05;
const hit_flash: f32 = 0.14;
const queue_window: f32 = 0.15;
const parry_time: f32 = 0.145;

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
pub const heavy_active_start: f32 = 0.47;

pub fn strikeWeight(heavy: bool) Weight {
    return if (heavy) heavy_strike else light_strike;
}

pub const distXZ = arena.distXZ;

pub fn dirXZ(from: V, to: V) V {
    const d = distXZ(from, to);
    return if (d < 0.00001) zero else v((to.x - from.x) / d, 0, (to.z - from.z) / d);
}

pub fn directionOrFacing(direction: V, fallback: V) V {
    const length = distXZ(zero, direction);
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

fn inArc(from: V, face: V, to: V, reach: f32, cosine: f32) bool {
    return distXZ(from, to) <= reach and dot(face, dirXZ(from, to)) >= cosine;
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

fn separate(a: *V, b: *V, spacing: f32, share: f32) void {
    const distance = distXZ(a.*, b.*);
    if (distance >= spacing) return;
    const away = if (distance < 0.001) v(1, 0, 0) else dirXZ(b.*, a.*);
    const overlap = spacing - distance;
    a.* = travel(a.*, away, overlap * share);
    b.* = travel(b.*, away, -overlap * (1 - share));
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
    guard_pressed: bool = false,
    heal: bool = false,

    fn moveVelocity(input: Input, guarding: bool, can_run: bool) V {
        const speed: f32 = if (guarding) guard_speed else if (input.run and can_run) hero_motion.sprint_speed else hero_motion.walk_speed;
        return rl.math.vector3Scale(input.move, speed / @max(1, distXZ(zero, input.move)));
    }

    pub fn movingRoll(input: Input) bool {
        return input.roll and distXZ(zero, input.move) > 0.1;
    }

    pub fn combatDirection(input: Input) V {
        return if (input.movingRoll()) input.move else input.facingDirection();
    }

    pub fn facingDirection(input: Input) V {
        return if (distXZ(zero, input.aim) > 0.12) input.aim else input.move;
    }

    pub fn requestedAction(input: Input) Action {
        return if (input.roll) .roll else if (input.heavy) .heavy else if (input.attack) .swing else .idle;
    }
};

pub const FoeState = enum { idle, chase, windup, recover, stagger, parried, crouch, dash, fallen };
pub const FoeKind = arena.FoeKind;

// A running lunge: crouch while tracking the hero, then charge along the locked heading.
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
        return distXZ(c.pos, pos) <= c.radius() and clearTorso(c.pos, pos);
    }
};

pub const Tuning = struct {
    hp: u8,
    speed: f32,
    cadence: f32,
    trigger: f32,
    reach: f32,
    tell: f32,
    recover: f32,
    lunge: f32,
    damage: u8,
    souls: u16,
    dash: ?Dash = null,
    // Roguelike rule: a non-lethal blow that leaves it under half its hp splits it in two of this kind.
    splits: ?FoeKind = null,
    poison: ?Poison = null,
    size: f32 = 1,
    hops: bool = false,
    fluid: fx.Stain.Fluid = .blood,
    // A gas sac: any blow or its own swell pops it into a cloud, and it drips while drifting.
    sac: bool = false,
};

pub fn tuning(kind: FoeKind) Tuning {
    return switch (kind) {
        .bloat => .{ .hp = 1, .speed = 1.55, .cadence = 5, .trigger = 1.2, .reach = 0, .tell = 0.65, .recover = 0, .lunge = 0, .damage = 0, .souls = 15, .sac = true },
        .pib => .{ .hp = 3, .speed = 2.45, .cadence = 11, .trigger = 1.1, .reach = 1.45, .tell = 0.5, .recover = 0.62, .lunge = 2.4, .damage = 14, .souls = 15, .dash = .{
            .min_range = 2.4, .max_range = 5.5, .tell = 0.42, .speed = 8, .duration = 0.55, .cooldown = 5, .contact = 0.8,
            .damage = 18, .trip_chance = 0.45, .fallen_time = 1.8, .skid_time = 0.5,
        } },
        .slime => .{ .hp = 16, .speed = 1.45, .cadence = 5.5, .trigger = 1.3, .reach = 1.55, .tell = 0.7, .recover = 0.8, .lunge = 3, .damage = 12, .souls = 10,
            .splits = .slime_half, .poison = .{ .chance = 0.35, .per_second = 3, .duration = 4 }, .hops = true, .fluid = .goo },
        .slime_half => .{ .hp = 8, .speed = 1.8, .cadence = 6.5, .trigger = 1.05, .reach = 1.25, .tell = 0.55, .recover = 0.6, .lunge = 2.6, .damage = 8, .souls = 6,
            .splits = .slime_quarter, .poison = .{ .chance = 0.3, .per_second = 2.5, .duration = 3.5 }, .size = 0.72, .hops = true, .fluid = .goo },
        .slime_quarter => .{ .hp = 4, .speed = 2.15, .cadence = 7.5, .trigger = 0.85, .reach = 1.0, .tell = 0.45, .recover = 0.5, .lunge = 2.2, .damage = 5, .souls = 4,
            .poison = .{ .chance = 0.25, .per_second = 2, .duration = 3 }, .size = 0.5, .hops = true, .fluid = .goo },
    };
}

// Bodies one spawn can become once every split has happened.
fn most(kind: FoeKind) usize {
    return if (tuning(kind).splits) |next| 2 * most(next) else 1;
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
    dash_cooldown: f32 = 0,
    drip_distance: f32 = 0,

    pub fn spawn(kind: FoeKind, pos: V) Foe {
        const hp = tuning(kind).hp;
        return .{ .pos = pos, .kind = kind, .hp = hp, .max_hp = hp };
    }

    // 0 on the ground, 1 at the top of a hop.
    pub fn hop(f: Foe) f32 {
        return @max(0, @sin(f.stride));
    }

    // Hops cover ground only while airborne.
    pub fn hopDrive(f: Foe) f32 {
        return 1.7 * f.hop() + 0.12;
    }

    pub fn tune(f: Foe) Tuning {
        return tuning(f.kind);
    }

    pub fn attackProgress(f: Foe) f32 {
        return switch (f.state) {
            .windup => std.math.clamp(1 - f.timer / f.tune().tell, 0, 1),
            .crouch => std.math.clamp(1 - f.timer / f.tune().dash.?.tell, 0, 1),
            .recover, .dash => 1,
            .idle, .chase, .stagger, .parried, .fallen => 0,
        };
    }

    // Time left in the recovery, 1 just after the blow.
    pub fn recoverProgress(f: Foe) f32 {
        return std.math.clamp(f.timer / f.tune().recover, 0, 1);
    }

    // 0 standing, 1 flat on the ground: a quick topple, then a slower scramble up.
    pub fn fallProgress(f: Foe) f32 {
        if (f.state != .fallen) return 0;
        const total = f.tune().dash.?.fallen_time;
        return @min(melee.ease(total - f.timer, 0, 0.22), melee.ease(f.timer, 0, 0.4));
    }
};

pub const Action = enum { idle, swing, heavy, roll, stagger };
pub const Feedback = enum { none, hit, heavy_hit, block, parry, hurt, break_guard, riposte };

// Spawns first, then empty slots that split halves move into.
const starting_foes = blk: {
    var reserve: usize = 0;
    for (arena.foe_spawns) |spawn| reserve += most(spawn.kind) - 1;
    var foes: [arena.foe_spawns.len + reserve]Foe = undefined;
    for (foes[0..arena.foe_spawns.len], arena.foe_spawns) |*foe, spawn| foe.* = .spawn(spawn.kind, spawn.pos);
    for (foes[arena.foe_spawns.len..]) |*foe| {
        foe.* = .spawn(.slime_quarter, v(0, 0, -1000));
        foe.hp = 0;
    }
    break :blk foes;
};

pub const foe_slots = starting_foes.len;
// Any slot may hold a sac in tests and fixtures; each one bursts once.
pub const gas_slots = arena.foe_spawns.len;

pub const Game = struct {
    pos: V = arena.hero_start,
    face: V = v(0, 0, -1),
    velocity: V = zero,
    foes: @TypeOf(starting_foes) = starting_foes,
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
    flasks: u8 = 2,
    souls: u16 = 0,
    state: enum { playing, victory, dead } = .playing,
    death_age: f32 = 0,
    action: Action = .idle,
    roll_heading: V = v(0, 0, -1),
    attack_roots: ?[trail_ticks]V = null,
    timer: f32 = 0,
    duration: f32 = 0,
    rest: f32 = 0,
    flash: f32 = 0,
    time: f32 = 0,
    guard: bool = false,
    parry_window: f32 = 0,
    guard_cooldown: f32 = 0,
    guard_held_last: bool = false,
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

    pub fn actionProgress(g: *const Game) f32 {
        return if (g.duration > 0 and g.action != .idle) std.math.clamp(1 - g.timer / g.duration, 0, 1) else 0;
    }

    pub fn poisoned(g: *const Game) bool {
        return g.poison > 0 or g.gassed > 0;
    }

    pub fn clearFoes(g: *Game) void {
        for (&g.foes) |*f| f.hp = 0;
    }

    const acquire_range = 8.5;
    const release_range = 10.0;

    pub fn canSee(g: *const Game, pos: V) bool {
        return g.vision.canSee(g.pos, pos);
    }

    fn targetDistance(g: *const Game, foe: *const Foe, range: f32) ?f32 {
        if (foe.hp == 0) return null;
        const distance = distXZ(g.pos, foe.pos);
        if (distance > range or !g.canSee(foe.pos)) return null;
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
        const index = std.mem.indexOfScalar(usize, targets, current).?;
        g.target = targets[(index + (if (forward) @as(usize, 1) else count - 1)) % count];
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

    pub fn attackRootAt(g: *const Game, progress: f32) V {
        const roots = if (g.attack_roots) |*positions| positions else return g.pos;
        const ticks_back = std.math.clamp((g.actionProgress() - progress) * g.duration / tick, 0, @as(f32, @floatFromInt(trail_ticks)));
        const i = @min(@as(usize, @intFromFloat(ticks_back)), roots.len - 1);
        const newer = if (i == 0) g.pos else roots[i - 1];
        return rl.math.vector3Lerp(newer, roots[i], ticks_back - @as(f32, @floatFromInt(i)));
    }

    pub fn update(g: *Game, input: Input) void {
        g.step(input, true);
    }

    pub fn updatePreview(g: *Game, input: Input) void {
        g.step(input, false);
    }

    fn step(g: *Game, input: Input, comptime record_exploration: bool) void {
        if (g.action == .swing or g.action == .heavy) {
            if (g.attack_roots) |*roots| {
                std.mem.copyBackwards(V, roots[1..], roots[0 .. roots.len - 1]);
                roots[0] = g.pos;
            }
        }
        defer g.refreshTarget();
        defer if (record_exploration) g.vision.track(g.pos);
        const before = g.pos;
        const heading = g.face;
        var walking = false;
        defer g.motion.step(v(g.pos.x - before.x, 0, g.pos.z - before.z), g.face, heading, walking, g.guard, if (g.action == .roll) @sin(g.actionProgress() * std.math.pi) else 0, g.time, tick);
        g.time += tick;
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
        }
        if (g.state != .playing) {
            if (g.state == .dead) g.death_age = @min(fall_time, g.death_age + tick);
            if (g.state == .victory) {
                g.timer = @max(0, g.timer - tick);
                if (g.timer == 0) g.action = .idle;
            }
            return;
        }
        g.sufferPoison();
        if (g.state != .playing) return;
        g.advanceGas();
        if (g.state != .playing) return;
        g.shedSpores();

        g.rest = @max(0, g.rest - tick);
        g.guard_cooldown = @max(0, g.guard_cooldown - tick);
        g.parry_window = @max(0, g.parry_window - tick);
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
        if (request != .idle) {
            g.queued = request;
            g.queue_warned = false;
            g.queue_time = queue_window;
            const free_direction = if (input.combat_press) |press| press.direction else input.combatDirection();
            const directional_roll = if (input.combat_press) |press| press.moving_roll else input.movingRoll();
            g.queue_direction = if (directional_roll) free_direction else locked_aim orelse free_direction;
        }
        g.guard = g.action == .idle and input.guard;
        if (g.guard and (input.guard_pressed or !g.guard_held_last) and g.guard_cooldown == 0) {
            g.parry_window = parry_time;
            g.guard_cooldown = 0.40;
        }
        if (!g.guard) g.parry_window = 0;
        g.guard_held_last = input.guard;
        if (g.stamina <= 0) g.sprint_exhausted = true;
        if (g.stamina >= 16) g.sprint_exhausted = false;
        const denied_run = g.action == .idle and input.run and !g.guard and g.sprint_exhausted and distXZ(zero, input.move) > 0.001;
        if (denied_run and !g.sprint_denied) g.warnStamina();
        g.sprint_denied = denied_run;
        if (g.action == .idle) {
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
                g.hp = @min(max_hp, g.hp +| 55);
                g.fx.burst(.heal, g.pos, zero, 14, 0.65);
                g.motor_high = @max(g.motor_high, 0.15);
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
                walking = input.move.x != 0 or input.move.z != 0;
            }
        }
        if (g.rest == 0) g.stamina = @min(max_stamina, g.stamina + (if (g.guard) @as(f32, 9) else 32) * tick);
        g.advanceAction(input, &walking);
        if (g.state != .playing) return;
        for (&g.foes, 0..) |*f, i| {
            if (f.hp == 0) continue;
            g.advanceFoe(f);
            if (g.state != .playing) return;
            if (f.hp == 0) continue;
            for (g.foes[0..i]) |*other| {
                if (other.hp > 0) separate(&f.pos, &other.pos, foe_spacing, 0.5);
            }
            const solid = if (g.action == .roll) melee.ease(g.actionProgress(), roll_recovery_start, 0.97) else 1;
            separate(&f.pos, &g.pos, 2 * arena.actor_radius * solid, 0.78);
        }
    }

    fn cost(action: Action) f32 {
        return switch (action) {
            .swing => light_strike.cost,
            .heavy => heavy_strike.cost,
            .roll => roll_cost,
            .idle, .stagger => 0,
        };
    }

    pub fn start(g: *Game, action: Action) void {
        if (action == .swing or action == .heavy) g.attack_roots = @as([trail_ticks]V, @splat(g.pos));
        const duration: f32 = switch (action) {
            .swing => light_strike.time,
            .heavy => heavy_strike.time,
            .roll => roll_time,
            .stagger => stagger_time,
            .idle => unreachable,
        };
        g.action = action;
        g.timer = duration;
        g.duration = duration;
        g.struck = .initEmpty();
        g.guard = false;
        g.parry_window = 0;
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
                walking.* = progress >= roll_recovery_start and (input.move.x != 0 or input.move.z != 0);
            },
            .swing, .heavy => {
                const heavy = g.action == .heavy;
                const w = strikeWeight(heavy);
                const push = melee.ease(progress, w.contact - 0.19, w.contact + 0.11) - melee.ease(before, w.contact - 0.19, w.contact + 0.11);
                if (push > 0) g.pos = travel(g.pos, g.face, w.advance * push);
                const crossing = before < w.contact and progress >= w.contact;
                if (crossing) g.motor_high = @max(g.motor_high, w.rumble);
                const active = if (heavy) progress >= heavy_active_start and before < melee.heavy_end else crossing;
                if (active) {
                    const blade: ?melee.CuttingEdge = if (heavy) .init(g.pos, g.face, progress) else null;
                    for (&g.foes, 0..) |*f, i| {
                        if (f.hp == 0 or g.struck.isSet(i)) continue;
                        const hit = if (blade) |edge| edge.touches(f.pos) else torsoStrike(g.pos, g.face, f.pos, light_reach, 0.02);
                        if (hit) {
                            g.struck.set(i);
                            g.strike(f, heavy);
                        }
                    }
                }
            },
            .idle, .stagger => {},
        }
        if (g.timer == 0) g.action = .idle;
    }

    fn strike(g: *Game, f: *Foe, heavy: bool) void {
        const t = f.tune();
        if (t.sac) {
            g.defeat(f);
            g.impact(if (heavy) .heavy_hit else .hit);
            return;
        }
        const w = strikeWeight(heavy);
        const punish = heavy and f.state == .parried;
        const direction = dirXZ(g.pos, f.pos);
        const damage: u8 = if (punish) f.max_hp else w.damage;
        f.hp -|= damage;
        f.velocity = offset(f.velocity, direction, if (punish) 11 else w.knockback);
        f.flash = hit_flash;
        if (f.state != .fallen and (heavy or f.state == .chase or f.state == .idle)) {
            f.state = .stagger;
            f.timer = w.stagger;
        }
        if (f.hp == 0) g.defeat(f) else g.split(f, direction);
        g.fx.burst(fx.fluidKind(t.fluid), f.pos, direction, w.spray, w.spray_power);
        if (t.fluid == .goo) g.fx.burst(.spore, f.pos, zero, 5, 0.4);
        g.fx.stain(f.pos, direction, w.stain, t.fluid);
        g.impact(if (punish) .riposte else if (heavy) .heavy_hit else .hit);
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
        g.checkVictory();
    }

    fn checkVictory(g: *Game) void {
        for (g.foes) |f| if (f.hp > 0) return;
        for (g.gas) |cloud| if (cloud.remaining > 0) return;
        g.state = .victory;
    }

    fn advanceGas(g: *Game) void {
        for (&g.gas) |*cloud| {
            if (cloud.remaining == 0) continue;
            cloud.remaining -= 1;
            if (cloud.remaining == 0) {
                g.checkVictory();
                continue;
            }
            if (cloud.remaining % GasCloud.interval != 0) continue;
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
        if (g.hp == 0) g.state = .dead;
    }

    fn shedSpores(g: *Game) void {
        for (g.foes) |f| {
            if (f.hp == 0 or !f.tune().hops or !g.canSee(f.pos)) continue;
            if (g.luck.random().float(f32) < 1.6 * tick) g.fx.burst(.spore, f.pos, zero, 1, 0.18 * f.tune().size);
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

    fn advanceFoe(g: *Game, f: *Foe) void {
        const distance = distXZ(f.pos, g.pos);
        const t = f.tune();
        f.dash_cooldown = @max(0, f.dash_cooldown - tick);
        switch (f.state) {
            .idle => if (distance < aggro_range) {
                f.state = .chase;
            },
            .chase => {
                f.face = directionOrFacing(dirXZ(f.pos, g.pos), f.face);
                const lunge = if (t.dash) |dash| f.dash_cooldown == 0 and distance >= dash.min_range and distance <= dash.max_range else false;
                if (distance <= t.trigger and clearTorso(f.pos, g.pos)) {
                    f.state = .windup;
                    f.timer = t.tell;
                } else if (lunge and clearTorso(f.pos, g.pos)) {
                    f.state = .crouch;
                    f.timer = t.dash.?.tell;
                    f.dash_cooldown = t.dash.?.cooldown;
                } else {
                    const target = arena.pursuitTarget(f.pos, g.pos);
                    f.face = dirXZ(f.pos, target);
                    const pace = if (t.hops) f.hopDrive() else 1;
                    const before = f.pos;
                    f.pos = travel(f.pos, f.face, @min(t.speed * pace * tick, distXZ(f.pos, target)));
                    if (t.sac) {
                        f.drip_distance -= distXZ(before, f.pos);
                        if (f.drip_distance <= 0) {
                            g.fx.drip(offset(f.pos, f.face, -0.19 * bloat_scale), bloat_drip_height);
                            // Gaps between drops range from a quick double drip to a long dry stretch.
                            const gap = g.luck.random().float(f32);
                            f.drip_distance = 0.25 + 1.5 * gap * gap;
                        }
                    }
                    f.stride += tick * t.cadence;
                }
            },
            .windup => {
                f.timer -= tick;
                if (f.timer <= 0) {
                    if (t.sac) {
                        g.defeat(f);
                        return;
                    }
                    f.velocity = offset(f.velocity, f.face, t.lunge);
                    f.state = .recover;
                    f.timer = t.recover;
                    if (g.vulnerable() and torsoStrike(f.pos, f.face, g.pos, t.reach, 0.08)) g.receive(f, t.damage);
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
        const ahead = distXZ(f.pos, g.pos) <= dash.contact and dot(f.face, dirXZ(f.pos, g.pos)) > 0.2;
        if (ahead and g.vulnerable()) {
            f.state = .recover;
            f.timer = f.tune().recover;
            g.receive(f, dash.damage);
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

    fn receive(g: *Game, f: *Foe, damage: u8) void {
        const block_cost = 20;
        const away = dirXZ(f.pos, g.pos);
        const front = g.guard and inArc(g.pos, g.face, f.pos, guard_reach, 0.05);
        if (front and g.parry_window > 0) {
            g.parry_window = 0;
            g.stamina = @min(max_stamina, g.stamina + 12);
            f.state = .parried;
            f.timer = 1.16;
            f.velocity = offset(zero, away, -4.25);
            g.fx.burst(.spark, offset(g.pos, g.face, 0.45), g.face, 30, 1.45);
            g.motion.reaction = .parry;
            g.motion.reaction_age = 0;
            g.impact(.parry);
        } else if (front and g.stamina >= block_cost) {
            g.stamina -= block_cost;
            g.rest = 0.6;
            g.velocity = offset(g.velocity, away, 3.3);
            g.fx.burst(.spark, offset(g.pos, g.face, 0.4), away, 14, 0.8);
            g.motion.reaction = .block;
            g.motion.reaction_age = 0;
            g.impact(.block);
        } else {
            if (front) {
                g.stamina = 0;
                g.warnStamina();
            }
            g.hp -|= damage;
            if (f.tune().poison) |poison| if (g.luck.random().float(f32) < poison.chance) {
                g.poison = poison.duration;
                g.poison_rate = poison.per_second;
            };
            g.flash = 0.45;
            g.queued = .idle;
            g.start(.stagger);
            g.velocity = offset(g.velocity, away, if (front) 7.8 else 5.6);
            g.fx.burst(.blood, g.pos, away, 3, 0.65);
            g.fx.stain(g.pos, away, 0.065, .blood);
            g.impact(if (front) .break_guard else .hurt);
            if (g.hp == 0) g.state = .dead;
        }
    }

    fn impact(g: *Game, feedback: Feedback) void {
        const amounts: [3]f32 = switch (feedback) {
            .hit => .{ 0.28, 0.31, 0.46 },
            .heavy_hit => .{ 0.56, 0.70, 0.42 },
            .riposte => .{ 0.92, 0.94, 0.77 },
            .block => .{ 0.33, 0.37, 0.65 },
            .parry => .{ 0.67, 0.70, 1.0 },
            .hurt => .{ 0.60, 0.76, 0.40 },
            .break_guard => .{ 0.8, 0.92, 0.55 },
            .none => return,
        };
        if (priority(feedback) >= priority(g.feedback) or g.feedback_time == 0) {
            g.feedback = feedback;
            g.feedback_time = 0.38;
        }
        g.shake = @max(g.shake, amounts[0]);
        g.motor_low = @max(g.motor_low, amounts[1]);
        g.motor_high = @max(g.motor_high, amounts[2]);
    }
};

fn priority(feedback: Feedback) u8 {
    return switch (feedback) {
        .break_guard, .riposte => 2,
        .parry => 1,
        .none, .hit, .heavy_hit, .block, .hurt => 0,
    };
}

fn duel() Game {
    var g = Game{ .pos = zero };
    for (&g.foes) |*f| f.hp = 0;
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

fn advance(g: *Game, count: usize, input: Input) void {
    for (0..count) |_| g.update(input);
}

test "a fresh directional guard parries and opens a heavy riposte" {
    var g = duel();
    g.update(.{ .guard = true, .guard_pressed = true });
    try std.testing.expectEqual(Feedback.parry, g.feedback);
    try std.testing.expectEqual(@as(u8, 100), g.hp);
    try std.testing.expectEqual(FoeState.parried, g.foes[0].state);
    try std.testing.expect(g.motor_high > 0.9 and g.shake > 0.5);
    g.update(.{ .heavy = true });
    advance(&g, 55, .{});
    try std.testing.expectEqual(Feedback.riposte, g.feedback);
    try std.testing.expectEqual(.victory, g.state);
    try std.testing.expectEqual(3 * tuning(.pib).souls, g.souls);
    try std.testing.expect(g.fx.stains[0].size > 0);
    advance(&g, 100, .{ .attack = true });
    try std.testing.expectEqual(Action.idle, g.action);
    try std.testing.expectEqual(@as(f32, 0), g.timer);
}

test "a light hit leaves the riposte window open until its original deadline" {
    var g = duel();
    g.update(.{ .guard = true });
    const foe = &g.foes[0];
    const window = foe.timer;
    g.strike(foe, false);
    try std.testing.expectEqual(FoeState.parried, foe.state);
    try std.testing.expectEqual(window, foe.timer);
    advance(&g, @intFromFloat(@ceil(window / tick) + 1), .{});
    try std.testing.expect(foe.state != .parried);
    g.strike(foe, true);
    try std.testing.expectEqual(Feedback.heavy_hit, g.feedback);
}

test "defeating the last living foe clears the court independently of currency" {
    var g = duel();
    g.souls = 0;
    g.foes[0].hp = 2;
    g.foes[0].timer = tuning(.pib).tell;
    g.update(.{ .attack = true });
    advance(&g, 40, .{});
    try std.testing.expectEqual(.victory, g.state);
    for (g.foes) |f| try std.testing.expectEqual(@as(u8, 0), f.hp);
    try std.testing.expectEqual(tuning(.pib).souls, g.souls);
}

test "holding guard spends stamina, depleted guard breaks and back attacks bypass it" {
    var g = duel();
    g.foes[0].timer = 0.25;
    advance(&g, 32, .{ .guard = true });
    try std.testing.expectEqual(Feedback.block, g.feedback);
    try std.testing.expectApproxEqAbs(@as(f32, 80), g.stamina, 0.01);
    try std.testing.expect(g.velocity.z > 0 and g.hp == 100);
    g.foes[0].state = .windup;
    g.foes[0].timer = 0.001;
    g.stamina = 4;
    g.update(.{ .guard = true });
    try std.testing.expectEqual(Feedback.break_guard, g.feedback);
    try std.testing.expectEqual(Action.stagger, g.action);
    try std.testing.expect(g.hp == max_hp - tuning(.pib).damage and g.stamina == 0);

    var back = duel();
    back.update(.{ .guard = true, .aim = v(0, 0, 1) });
    try std.testing.expectEqual(Feedback.hurt, back.feedback);
    try std.testing.expectEqual(@as(u8, max_hp - tuning(.pib).damage), back.hp);
}

test "early roll avoids contact but roll recovery can be punished" {
    var g = duel();
    g.update(.{ .roll = true, .move = v(1, 0, 0) });
    try std.testing.expect(g.hp == 100 and g.pos.x > 0 and g.stamina == 77);
    g.action = .roll;
    g.timer = roll_time * 0.2;
    g.foes[0].state = .windup;
    g.foes[0].timer = tick;
    g.update(.{});
    try std.testing.expect(g.hp == max_hp - tuning(.pib).damage);
}

test "a heavy interrupts a tell, a light attack hits once, hits respect facing" {
    var heavy = duel();
    sturdy(&heavy.foes[0]);
    heavy.foes[0].timer = tuning(.pib).tell;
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
    light.foes[0].timer = tuning(.pib).tell;
    light.update(.{ .attack = true });
    advance(&light, 45, .{});
    try std.testing.expectEqual(@as(u8, 3), light.foes[0].hp);
    try std.testing.expectEqual(FoeState.windup, light.foes[0].state);
    var miss = duel();
    sturdy(&miss.foes[0]);
    miss.foes[0].timer = tuning(.pib).tell;
    miss.update(.{ .attack = true, .aim = v(0, 0, 1) });
    advance(&miss, 45, .{});
    try std.testing.expectEqual(@as(u8, sturdy_hp), miss.foes[0].hp);
}

test "knockback decays into the court edge and blood lands as finite decals" {
    var g = Game{};
    for (&g.foes) |*f| f.hp = 0;
    g.pos = v(arena.apothem - arena.actor_radius - 0.04, 0, 0);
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
    g.hp = tuning(.pib).damage;
    g.update(.{});
    try std.testing.expectEqual(.dead, g.state);
    try std.testing.expect(g.motor_low > 0);
    advance(&g, 160, .{ .heal = true, .heavy = true });
    try std.testing.expect(g.hp == 0 and g.motor_low == 0 and g.shake == 0 and g.flasks == 2);
    g = .{};
    try std.testing.expect(g.state == .playing and g.hp == 100 and g.souls == 0 and g.flasks == 2);
}

test "movement respects analog magnitude and a flask restores health" {
    var g = Game{};
    g.update(.{ .move = v(0.4, 0, 0) });
    try std.testing.expectApproxEqAbs(0.4 * hero_motion.walk_speed * tick, g.pos.x, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1), g.face.x, 0.0001);
    const before_run = g.pos.x;
    g.update(.{ .move = v(0.4, 0, 0), .run = true });
    try std.testing.expectApproxEqAbs(0.4 * hero_motion.sprint_speed * tick, g.pos.x - before_run, 0.0001);
    g.hp = 30;
    g.update(.{ .heal = true });
    try std.testing.expect(g.hp == 85 and g.flasks == 1);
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

test "a block and ordinary heavy hit cannot erase simultaneous parry and riposte cues" {
    var g = duel();
    g.souls = tuning(.pib).souls;
    g.foes[1] = g.foes[0];
    g.foes[1].pos.x = 0.22;
    sturdy(&g.foes[1]);
    g.update(.{ .guard = true });
    try std.testing.expectEqual(Feedback.parry, g.feedback);
    try std.testing.expect(g.foes[0].state == .parried and g.stamina == 80);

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
        const z = arena.gate_z + (if (clear) @as(f32, 1.0) else 0);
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
        try std.testing.expectEqual(clear, g.hp < 100);
    }
}

test "slimes pursue a stationary opponent around posts and braziers from either side" {
    const bowl = arena.braziers[1];
    const contact_radius = arena.brazier_radius + arena.actor_radius;
    const rim_angle: f32 = std.math.pi / 20.0;
    for ([_][2]V{
        .{ v(0.70, 0, arena.gate_z), v(2.10, 0, arena.gate_z) },
        .{ v(bowl.x - 0.866, 0, bowl.z - 0.5), v(bowl.x + 0.866, 0, bowl.z + 0.5) },
        .{ v(0, 0, arena.gate_z), v(bowl.x + contact_radius * @cos(rim_angle), 0, bowl.z + contact_radius * @sin(rim_angle)) },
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
    var g = Game{};
    for (&g.foes) |*f| f.hp = 0;
    const brazier = arena.braziers[0];
    g.pos = v(brazier.x, 0, brazier.z + 1.4);
    g.update(.{ .roll = true, .move = v(0, 0, -1) });
    advance(&g, 60, .{ .move = v(0, 0, -1) });
    try std.testing.expectApproxEqAbs(arena.actor_radius + arena.brazier_radius, distXZ(g.pos, brazier), 0.0001);
    g.pos = v(arena.pillar_x, 0, arena.gate_z + 1);
    g.velocity = v(0, 0, -12);
    advance(&g, 100, .{ .move = v(0, 0, -1) });
    try std.testing.expectApproxEqAbs(arena.gate_z + arena.pillar_depth / 2 + arena.actor_radius, g.pos.z, 0.0001);
    g.pos = zero;
    advance(&g, @intFromFloat(@ceil((arena.apothem + 1) / (4.4 * tick))), .{ .move = v(1, 0, 0), .run = true });
    try std.testing.expectApproxEqAbs(arena.actor_radius, arena.floorClearance(g.pos), 0.0001);
}

test "stamina recovers under a quiet held guard even after blocking a hit" {
    var g = duel();
    g.foes[0].timer = 0.25;
    advance(&g, 32, .{ .guard = true });
    try std.testing.expectEqual(Feedback.block, g.feedback);
    g.foes[0].hp = 0;
    advance(&g, 400, .{ .guard = true });
    try std.testing.expectEqual(@as(f32, 100), g.stamina);
    try std.testing.expect(g.guard and g.parry_window == 0);
}

fn lonePib(distance: f32) Game {
    var g = Game{ .pos = zero };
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
    var g = Game{ .pos = zero };
    for (&g.foes, 0..) |*f, i| if (i != pib_index) {
        f.hp = 0;
    };
    try std.testing.expectEqual(FoeKind.pib, g.foes[pib_index].kind);
    try std.testing.expectEqual(tuning(.pib).hp, g.foes[pib_index].hp);
    g.foes[pib_index].pos = v(0, 0, -1.0);
    g.foes[pib_index].state = .chase;
    g.update(.{});
    try std.testing.expectEqual(FoeState.windup, g.foes[pib_index].state);
    advance(&g, @as(usize, @intFromFloat(@ceil(tuning(.pib).tell / tick))) + 2, .{});
    try std.testing.expectEqual(@as(u8, max_hp - tuning(.pib).damage), g.hp);
    g = Game{ .pos = zero };
    for (&g.foes, 0..) |*f, i| if (i != pib_index) {
        f.hp = 0;
    };
    g.foes[pib_index].pos = v(0, 0, -1.3);
    g.foes[pib_index].state = .chase;
    g.update(.{});
    try std.testing.expectEqual(FoeState.chase, g.foes[pib_index].state);
}

fn loneSlime(kind: FoeKind) Game {
    var g = Game{ .pos = zero };
    for (&g.foes) |*f| f.hp = 0;
    g.foes[0] = .spawn(kind, v(0, 0, -1.2));
    return g;
}

fn living(g: *const Game) usize {
    var count: usize = 0;
    for (g.foes) |f| count += @intFromBool(f.hp > 0);
    return count;
}

test "a blow that leaves a slime under half its hp splits it into two halves" {
    var g = loneSlime(.slime);
    g.foes[0].hp = 10;
    g.strike(&g.foes[0], false);
    try std.testing.expectEqual(@as(usize, 1), living(&g));
    g.strike(&g.foes[0], false);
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
    g.strike(&g.foes[0], false);
    try std.testing.expectEqual(@as(usize, 0), living(&g));
    try std.testing.expectEqual(tuning(.slime_half).souls, g.souls);
    g = loneSlime(.slime_quarter);
    g.foes[0].hp = 3;
    g.strike(&g.foes[0], false);
    try std.testing.expectEqual(@as(usize, 1), living(&g));
}

test "a big slime can become four quarters inside the reserved slots" {
    var g = Game{ .pos = v(20, 0, 20) };
    const start = living(&g);
    const big = arena.firstSpawn(.slime).?;
    var hits: usize = 0;
    while (hits < 40) : (hits += 1) {
        for (&g.foes) |*f| {
            if (f.hp == 0 or !f.tune().hops or f.tune().splits == null) continue;
            if (distXZ(f.pos, arena.foe_spawns[big].pos) > 4) continue;
            f.hp = @max(f.hp, 2);
            g.strike(f, false);
            break;
        }
    }
    var quarters: usize = 0;
    for (g.foes) |f| quarters += @intFromBool(f.hp > 0 and f.kind == .slime_quarter);
    try std.testing.expectEqual(@as(usize, 4), quarters);
    try std.testing.expectEqual(start + 3, living(&g));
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
        const struck = max_hp - tuning(.slime).damage;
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

test "foe spawns stand clear of trunks and props" {
    for (arena.foe_spawns) |spawn| {
        try std.testing.expectEqual(spawn.pos, arena.move(spawn.pos, spawn.pos));
        for (arena.trees) |t| try std.testing.expect(distXZ(spawn.pos, v(t.x, 0, t.z)) >= 2);
    }
}

test "a sword hit bursts a bloat at impact and its last cloud can kill the hero" {
    var g = Game{ .pos = zero, .hp = 4 };
    for (&g.foes) |*foe| foe.hp = 0;
    const at = v(0, 0, -1.25);
    g.foes[0] = .spawn(.bloat, at);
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
    var g = Game{ .pos = zero };
    for (&g.foes) |*foe| foe.hp = 0;
    g.foes[0] = .spawn(.bloat, v(0, 0, -1));
    g.foes[0].state = .windup;
    g.foes[0].timer = tick;
    g.foes[1] = .spawn(.bloat, v(0, 0, -2.1));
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
    try std.testing.expectEqual(.victory, g.state);
}

test "a traveling bloat leaves a small falling drip behind its path" {
    var g = Game{ .pos = zero };
    for (&g.foes) |*foe| foe.hp = 0;
    g.foes[0] = .spawn(.bloat, v(0, 0, -4));
    advance(&g, 80, .{});
    const drop = for (g.fx.particles) |p| {
        if (p.kind == .ichor and p.life > 0) break p;
    } else return error.MissingDrip;
    try std.testing.expect(drop.velocity.y < 0 and drop.pos.y < bloat_drip_height);
    try std.testing.expect(drop.pos.z < g.foes[0].pos.z);
    advance(&g, 60, .{});
    for (g.fx.stains) |stain| if (stain.life > 0 and stain.fluid == .ichor) return;
    return error.MissingDripMark;
}

test "lock tracks a living foe through strafes, switches in screen order, and releases" {
    var g = Game{ .pos = zero };
    for (&g.foes) |*f| f.hp = 0;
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
    var g = Game{ .pos = v(0, 0, arena.gate_z - 0.55) };
    g.foes[0].pos = v(arena.pillar_x, 0, arena.gate_z - 0.65);
    for (g.foes[1..]) |*f| f.hp = 0;
    g.vision.reveal(g.pos);
    g.target = g.nearestTarget();
    try std.testing.expectEqual(@as(?usize, 0), g.target);
    g.pos = v(arena.pillar_x, 0, arena.gate_z + 1.5);
    g.vision.reveal(g.pos);
    g.refreshTarget();
    try std.testing.expect(g.target == null and g.nearestTarget() == null);
    try std.testing.expect(@import("art.zig").Actors.init(&g).foes[0] == null);
}

test "attack weight controls forward travel through impact" {
    for ([_]bool{ false, true }, [_]f32{ 0.29, 0.74 }) |heavy, distance| {
        var g = Game{ .pos = zero, .face = v(1, 0, 0) };
        g.update(.{ .attack = !heavy, .heavy = heavy, .aim = g.face });
        while (g.action != .idle) g.update(.{});
        try std.testing.expectApproxEqAbs(distance, g.pos.x, 0.001);
        try std.testing.expectApproxEqAbs(@as(f32, 0), g.pos.z, 0.001);
    }
}

test "sprinting spends stamina according to ground covered and exhaustion returns to a walk" {
    var g = Game{ .pos = zero, .stamina = 14 };
    for (&g.foes) |*foe| foe.hp = 0;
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
    try std.testing.expect(!g.sprint_exhausted and g.stamina > 16);
}

test "locked directional switching skips hidden or opposite targets and preserves free aim" {
    var g = Game{ .pos = zero };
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
        var g = Game{ .pos = zero, .face = v(1, 0, 0) };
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
        var g = Game{ .stamina = 0, .rest = 1 };
        g.updatePreview(press);
        try std.testing.expectEqual(Action.idle, g.action);
        try std.testing.expectEqual(stamina_flash_time, g.stamina_flash);
        try std.testing.expect(g.motor_low > 0 and g.motor_low < 0.25);
        g.updatePreview(.{});
        try std.testing.expect(g.stamina_flash < stamina_flash_time);
    }
    var g = Game{ .stamina = 0, .rest = 1 };
    const run = Input{ .move = v(1,0,0), .run = true };
    g.updatePreview(run);
    try std.testing.expectEqual(stamina_flash_time, g.stamina_flash);
    for (0..32) |_| g.updatePreview(run);
    try std.testing.expectEqual(@as(f32, 0), g.stamina_flash);
    g.updatePreview(.{});
    g.updatePreview(run);
    try std.testing.expectEqual(stamina_flash_time, g.stamina_flash);
}
