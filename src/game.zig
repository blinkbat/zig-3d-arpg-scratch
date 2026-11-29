const std = @import("std");
const rl = @import("raylib");
const fx = @import("fx.zig");
const arena = @import("arena.zig");
const melee = @import("melee.zig");
const hero_motion = @import("hero_motion.zig");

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
pub const tell_time: f32 = 0.68;
pub const recover_time: f32 = 0.84;
pub const soul_value = 30;
pub const foe_hp = 5;
pub const max_hp = 100;
pub const max_stamina = 100;
pub const stamina_flash_time: f32 = 0.24;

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
    return arena.clearStrike(v(from.x, from.y + 0.95, from.z), v(to.x, to.y + 0.95, to.z));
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
        const speed: f32 = if (guarding) 2.15 else if (input.run and can_run) hero_motion.sprint_speed else hero_motion.walk_speed;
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

pub const FoeState = enum { idle, chase, windup, recover, stagger, parried };
pub const Foe = struct {
    pos: V,
    velocity: V = zero,
    face: V = v(0, 0, 1),
    hp: u8 = foe_hp,
    state: FoeState = .idle,
    timer: f32 = 0,
    flash: f32 = 0,
    stride: f32 = 0,

    pub fn attackProgress(f: Foe) f32 {
        return switch (f.state) {
            .windup => std.math.clamp(1 - f.timer / tell_time, 0, 1),
            .recover => 1,
            else => 0,
        };
    }
};

pub const Action = enum { idle, swing, heavy, roll, stagger };
pub const Feedback = enum { none, hit, heavy_hit, block, parry, hurt, break_guard, riposte };

const wardens = blk: {
    var foes: [arena.foe_starts.len]Foe = undefined;
    for (&foes, arena.foe_starts) |*f, p| f.* = .{ .pos = p };
    break :blk foes;
};

pub const Game = struct {
    pos: V = arena.hero_start,
    face: V = v(0, 0, -1),
    velocity: V = zero,
    foes: @TypeOf(wardens) = wardens,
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
    struck: std.StaticBitSet(wardens.len) = .initEmpty(),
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

    pub fn defeatedCount(g: *const Game) usize {
        var count: usize = 0;
        for (g.foes) |f| count += @intFromBool(f.hp == 0);
        return count;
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
        var order: [wardens.len]usize = undefined;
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
        defer if (record_exploration) g.vision.reveal(g.pos);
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
            g.queue_time = 0.15;
            const free_direction = if (input.combat_press) |press| press.direction else input.combatDirection();
            const directional_roll = if (input.combat_press) |press| press.moving_roll else input.movingRoll();
            g.queue_direction = if (directional_roll) free_direction else locked_aim orelse free_direction;
        }
        g.guard = g.action == .idle and input.guard;
        if (g.guard and (input.guard_pressed or !g.guard_held_last) and g.guard_cooldown == 0) {
            g.parry_window = 0.145;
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
            for (g.foes[0..i]) |*other| {
                if (other.hp > 0) separate(&f.pos, &other.pos, 0.82, 0.5);
            }
            const solid = if (g.action == .roll) melee.ease(g.actionProgress(), roll_recovery_start, 0.97) else 1;
            separate(&f.pos, &g.pos, 2 * arena.actor_radius * solid, 0.78);
        }
    }

    fn cost(action: Action) f32 {
        return switch (action) {
            .swing => 16,
            .heavy => 29,
            .roll => 23,
            else => 0,
        };
    }

    fn start(g: *Game, action: Action) void {
        if (action == .swing or action == .heavy) g.attack_roots = @as([trail_ticks]V, @splat(g.pos));
        const duration: f32 = switch (action) {
            .swing => attack_time,
            .heavy => heavy_time,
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
                const exit = melee.ease(progress, 0.27, 0.96);
                const stride = input.moveVelocity(input.guard, !g.sprint_exhausted and g.stamina > 0);
                const forward = rl.math.vector3Scale(g.roll_heading, 11.8);
                if (progress >= 0.65) {
                    const desired = if (g.target) |i| dirXZ(g.pos, g.foes[i].pos) else input.facingDirection();
                    const aim = directionOrFacing(desired, g.roll_heading);
                    const angle = std.math.atan2(aim.x * g.roll_heading.z - aim.z * g.roll_heading.x, dot(aim, g.roll_heading));
                    const turn = angle * melee.ease(progress, 0.65, 0.98);
                    g.face = v(g.roll_heading.x * @cos(turn) + g.roll_heading.z * @sin(turn), 0,
                        g.roll_heading.z * @cos(turn) - g.roll_heading.x * @sin(turn));
                }
                const velocity = rl.math.vector3Lerp(forward, stride, exit);
                g.pos = travel(g.pos, velocity, tick);
                walking.* = progress >= roll_recovery_start and (input.move.x != 0 or input.move.z != 0);
            },
            .swing, .heavy => {
                const heavy = g.action == .heavy;
                const contact: f32 = if (heavy) 0.58 else 0.43;
                const advance_distance: f32 = if (heavy) 0.74 else 0.29;
                const push = melee.ease(progress, contact - 0.19, contact + 0.11) - melee.ease(before, contact - 0.19, contact + 0.11);
                if (push > 0) g.pos = travel(g.pos, g.face, advance_distance * push);
                const crossing = before < contact and progress >= contact;
                if (crossing)
                    g.motor_high = @max(g.motor_high, if (heavy) @as(f32, 0.30) else 0.18);
                const active = if (heavy) progress >= 0.47 and before < melee.heavy_end else crossing;
                if (active) {
                    const blade: ?melee.CuttingEdge = if (heavy) .init(g.pos, g.face, progress) else null;
                    for (&g.foes, 0..) |*f, i| {
                        if (f.hp == 0 or g.struck.isSet(i)) continue;
                        const hit = if (blade) |edge| edge.touches(f.pos) else torsoStrike(g.pos, g.face, f.pos, 1.85, 0.02);
                        if (hit) {
                            g.struck.set(i);
                            g.strike(f, heavy);
                        }
                    }
                }
            },
            else => {},
        }
        if (g.timer == 0) g.action = .idle;
    }

    fn strike(g: *Game, f: *Foe, heavy: bool) void {
        const punish = heavy and f.state == .parried;
        const direction = dirXZ(g.pos, f.pos);
        const damage: u8 = if (punish) foe_hp else if (heavy) 3 else 2;
        f.hp -|= damage;
        f.velocity = offset(f.velocity, direction, if (punish) 11 else if (heavy) 8.8 else 3.2);
        f.flash = 0.14;
        if (heavy or f.state == .chase or f.state == .idle) {
            f.state = .stagger;
            f.timer = if (heavy) 0.54 else 0.22;
        }
        if (f.hp == 0) {
            g.souls += soul_value;
            g.fx.burst(.ember, f.pos, zero, 12, 0.85);
            if (g.defeatedCount() == g.foes.len) g.state = .victory;
        }
        g.fx.burst(.blood, f.pos, direction, if (heavy) 4 else 2, if (heavy) 0.8 else 0.55);
        g.fx.stain(f.pos, direction, if (heavy) 0.09 else 0.055);
        g.impact(if (punish) .riposte else if (heavy) .heavy_hit else .hit);
    }

    fn advanceFoe(g: *Game, f: *Foe) void {
        const distance = distXZ(f.pos, g.pos);
        switch (f.state) {
            .idle => if (distance < 4.85) {
                f.state = .chase;
            },
            .chase => {
                if (distance > 0.00001) f.face = dirXZ(f.pos, g.pos);
                if (distance <= 1.45 and clearTorso(f.pos, g.pos)) {
                    f.state = .windup;
                    f.timer = tell_time;
                } else {
                    const target = arena.pursuitTarget(f.pos, g.pos);
                    f.face = dirXZ(f.pos, target);
                    f.pos = travel(f.pos, f.face, @min(1.92 * tick, distXZ(f.pos, target)));
                    f.stride += tick * 7;
                }
            },
            .windup => {
                f.timer -= tick;
                if (f.timer <= 0) {
                    f.velocity = offset(f.velocity, f.face, 3.3);
                    f.state = .recover;
                    f.timer = recover_time;
                    const intangible = g.action == .roll and g.actionProgress() < roll_recovery_start;
                    if (!intangible and g.flash == 0 and torsoStrike(f.pos, f.face, g.pos, 1.92, 0.08)) g.receive(f);
                }
            },
            .recover, .stagger, .parried => {
                f.timer -= tick;
                if (f.timer <= 0) f.state = .chase;
            },
        }
    }

    fn receive(g: *Game, f: *Foe) void {
        const block_cost = 20;
        const away = dirXZ(f.pos, g.pos);
        const front = g.guard and inArc(g.pos, g.face, f.pos, 2.05, 0.05);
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
            g.hp -|= 24;
            g.flash = 0.45;
            g.queued = .idle;
            g.start(.stagger);
            g.velocity = offset(g.velocity, away, if (front) 7.8 else 5.6);
            g.fx.burst(.blood, g.pos, away, 3, 0.65);
            g.fx.stain(g.pos, away, 0.065);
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
        else => 0,
    };
}

fn duel() Game {
    var g = Game{ .pos = zero };
    g.foes[0] = .{ .pos = v(0, 0, -1.25), .state = .windup, .timer = tick, .face = v(0, 0, 1) };
    g.foes[1].hp = 0;
    g.foes[2].hp = 0;
    g.souls = 2 * soul_value;
    return g;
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
    try std.testing.expectEqual(@as(u16, 90), g.souls);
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

test "defeating the last living warden clears the court independently of currency" {
    var g = duel();
    g.souls = 0;
    g.foes[0].hp = 2;
    g.foes[0].timer = tell_time;
    g.update(.{ .attack = true });
    advance(&g, 40, .{});
    try std.testing.expectEqual(.victory, g.state);
    try std.testing.expectEqual(g.foes.len, g.defeatedCount());
    try std.testing.expectEqual(@as(u16, soul_value), g.souls);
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
    try std.testing.expect(g.hp == 76 and g.stamina == 0);

    var back = duel();
    back.update(.{ .guard = true, .aim = v(0, 0, 1) });
    try std.testing.expectEqual(Feedback.hurt, back.feedback);
    try std.testing.expectEqual(@as(u8, 76), back.hp);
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
    try std.testing.expect(g.hp == 76);
}

test "a heavy interrupts a tell, a light attack hits once, hits respect facing" {
    var heavy = duel();
    heavy.foes[0].timer = tell_time;
    heavy.update(.{ .heavy = true });
    for (0..60) |_| {
        heavy.update(.{});
        if (heavy.foes[0].hp < foe_hp) break;
    }
    try std.testing.expectEqual(@as(u8, 2), heavy.foes[0].hp);
    try std.testing.expectEqual(FoeState.stagger, heavy.foes[0].state);
    try std.testing.expect(heavy.foes[0].velocity.z < -5);
    var light = duel();
    light.foes[0].timer = tell_time;
    light.update(.{ .attack = true });
    advance(&light, 45, .{});
    try std.testing.expectEqual(@as(u8, 3), light.foes[0].hp);
    try std.testing.expectEqual(FoeState.windup, light.foes[0].state);
    var miss = duel();
    miss.foes[0].timer = tell_time;
    miss.update(.{ .attack = true, .aim = v(0, 0, 1) });
    advance(&miss, 45, .{});
    try std.testing.expectEqual(@as(u8, foe_hp), miss.foes[0].hp);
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
    g.hp = 24;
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
        g.foes[0] = .{ .pos = v(x, 0, -1.3), .state = .recover, .timer = 3 };
        g.update(.{ .heavy = true });
        advance(&g, 95, .{});
        try std.testing.expectEqual(@as(u8, if (x == 0) 2 else foe_hp), g.foes[0].hp);
    }
}

test "a block and ordinary heavy hit cannot erase simultaneous parry and riposte cues" {
    var g = duel();
    g.souls = soul_value;
    g.foes[1] = g.foes[0];
    g.foes[1].pos.x = 0.22;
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

test "a warden keeps its last heading when a roll crosses its center" {
    var g = duel();
    g.foes[0] = .{ .pos = g.pos, .face = v(1, 0, 0), .state = .chase };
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
            g.foes[0] = .{ .pos = foe, .state = .recover, .timer = 5 };
            g.update(.{ .attack = !heavy, .heavy = heavy, .aim = v(1, 0, 0) });
            advance(&g, 86, .{});
            try std.testing.expectEqual(clear, g.foes[0].hp != foe_hp);
        }
        var g = duel();
        g.pos = hero;
        g.foes[0].pos = foe;
        g.foes[0].face = v(-1, 0, 0);
        g.update(.{});
        try std.testing.expectEqual(clear, g.hp < 100);
    }
}

test "wardens pursue a stationary opponent around posts and braziers from either side" {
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
            g.foes[0] = .{ .pos = pair[1 - i], .state = .chase };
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

test "the default court can be cleared using only player controls" {
    var g = Game{};
    var steps: usize = 0;
    var guard_was_down = false;
    var parries: usize = 0;
    var ripostes: usize = 0;
    var heavy_hits: usize = 0;
    var light_hits: usize = 0;
    while (g.state == .playing and steps < 60 * 120) : (steps += 1) {
        var closest: ?Foe = null;
        var distance: f32 = std.math.inf(f32);
        var incoming: ?Foe = null;
        for (g.foes) |foe| {
            if (foe.hp == 0) continue;
            const separation = distXZ(g.pos, foe.pos);
            if (separation < distance) {
                closest = foe;
                distance = separation;
            }
            if (foe.state == .windup and foe.timer <= 0.10 and separation < 1.85) incoming = foe;
        }
        const target = incoming orelse closest orelse break;
        const aim = dirXZ(g.pos, target.pos);
        var input = Input{ .aim = aim };
        if (incoming != null) {
            input.guard = true;
            input.guard_pressed = !guard_was_down;
        } else if (g.action == .idle) {
            if (g.hp <= 50 and g.flasks > 0) {
                input.heal = true;
            } else if (distance > 1.52) {
                input.move = aim;
            } else if (target.state == .parried or g.souls > 0) {
                if (target.hp > 2) input.heavy = true else input.attack = true;
            }
        }
        guard_was_down = input.guard;
        const previous_feedback_time = g.feedback_time;
        g.update(input);
        if (g.feedback_time > previous_feedback_time) switch (g.feedback) {
            .parry => parries += 1,
            .riposte => ripostes += 1,
            .heavy_hit => heavy_hits += 1,
            .hit => light_hits += 1,
            else => {},
        };
    }
    try std.testing.expectEqual(.victory, g.state);
    try std.testing.expectEqual(@as(u16, 90), g.souls);
    try std.testing.expect(parries > 0 and ripostes > 0 and heavy_hits > 0 and light_hits > 0);
    for (g.foes) |f| try std.testing.expectEqual(@as(u8, 0), f.hp);
}

test "lock tracks a living foe through strafes, switches in screen order, and releases" {
    var g = Game{ .pos = zero };
    const positions = [_]V{ v(-3, 0, -2), v(0, 0, -2), v(3, 0, -2) };
    for (&g.foes, positions) |*f, pos| f.pos = pos;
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

test "remembered ground cannot reveal or lock a warden behind the gatepost" {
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
    try std.testing.expect(@import("art.zig").Actors.init(&g).wardens[0] == null);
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
