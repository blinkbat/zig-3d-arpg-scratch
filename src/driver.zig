const std = @import("std");
const sim = @import("game.zig");
const vision = @import("vision.zig");
const arena = @import("arena.zig");

const cycle_seconds = 10 * 60;
pub const frames_per_second = 60;
pub const frame_dt: f32 = 1.0 / @as(f32, frames_per_second);
pub const max_frame_dt: f32 = 0.1;

fn passTime(phase: f32, dt: f32, advance: bool) f32 {
    const start = if (advance) @mod(phase + vision.six_hours, 1) else phase;
    return @mod(start + dt / cycle_seconds, 1);
}

test "the play clock advances by elapsed time and wraps a six-hour jump" {
    const elapsed = cycle_seconds / 8;
    const late = passTime(vision.midnight, elapsed, false);
    try std.testing.expectEqual(@as(f32, 0.875), late);
    try std.testing.expectEqual(vision.noon, passTime(late, elapsed, true));
}

pub const Driver = struct {
    lag: f32 = 0,
    pending: sim.Input = .{},

    pub fn run(d: *Driver, g: *sim.Game, phase: *f32, elapsed: f32, input: sim.Input, advance_clock: bool, area: *arena.Arena) void {
        phase.* = passTime(phase.*, elapsed, advance_clock);
        g.vision.setPhase(phase.*, elapsed);
        d.advance(g, elapsed, input, area);
    }

    fn advance(d: *Driver, g: *sim.Game, elapsed: f32, input: sim.Input, area: *arena.Arena) void {
        d.lag += @min(elapsed, max_frame_dt);
        d.pending.move = input.move;
        d.pending.run = input.run;
        if (input.toggle_lock) d.pending.toggle_lock = !d.pending.toggle_lock;
        if (input.flick_target) |flick| d.pending.flick_target = flick;
        if (input.cycle_target != 0) d.pending.cycle_target = input.cycle_target;
        if (input.guard_pressed) {
            const aim = input.facingDirection();
            d.pending.aim = sim.directionOrFacing(aim, g.face);
        } else if (!d.pending.guard_pressed) {
            d.pending.aim = input.aim;
        }
        if (input.requestedAction() != .idle) {
            d.pending.attack = input.attack;
            d.pending.heavy = input.heavy;
            d.pending.parry = input.parry;
            d.pending.roll = input.roll;
            d.pending.combat_press = .{
                .direction = sim.directionOrFacing(input.combatDirection(), g.face),
                .moving_roll = input.movingRoll(),
            };
        }
        d.pending.guard = input.guard;
        d.pending.guard_pressed = d.pending.guard_pressed or input.guard_pressed;
        d.pending.interact = d.pending.interact or input.interact;
        d.pending.heal = d.pending.heal or input.heal;
        while (d.lag >= sim.tick) {
            var step = d.pending;
            step.guard = step.guard or step.guard_pressed;
            g.update(step, area);
            d.pending = .{ .move = input.move, .aim = input.aim, .guard = input.guard, .run = input.run };
            d.lag -= sim.tick;
            if (d.lag >= sim.tick) g.vision.track(g.pos, area);
        }
        g.vision.reveal(g.pos, area);
    }
};

pub fn freshGame(phase: f32, area: *arena.Arena) sim.Game {
    return primed(sim.Game.fresh(area), phase, area);
}

pub fn primed(game: sim.Game, phase: f32, area: *arena.Arena) sim.Game {
    var g = game;
    g.vision.setPhase(phase, null);
    g.vision.reveal(g.pos, area);
    return g;
}

test "a sub-tick attack preserves its direction and is spent once" {
    const area = try arena.testArena();
    defer area.destroy();
    var d = Driver{};
    var g = sim.Game.fresh(area);
    d.advance(&g, sim.tick * 0.4, .{ .attack = true, .aim = sim.v(1, 0, 0) }, area);
    try std.testing.expectEqual(.idle, g.action);
    d.advance(&g, sim.tick * 0.7, .{}, area);
    try std.testing.expectEqual(.swing, g.action);
    try std.testing.expect(g.face.x > 0.99 and !d.pending.attack);
}

test "a later guard press leaves a buffered strike aimed at its target" {
    const area = try arena.testArena();
    defer area.destroy();
    var d = Driver{};
    var g = sim.Game.fresh(area);
    d.advance(&g, sim.tick * 0.3, .{ .attack = true, .aim = sim.v(1, 0, 0) }, area);
    d.advance(&g, sim.tick * 0.8, .{ .guard_pressed = true, .aim = sim.v(0, 0, -1) }, area);
    try std.testing.expectEqual(.swing, g.action);
    try std.testing.expect(g.face.x > 0.99);
}

test "an unaffordable strike stays queued toward its target while guarding elsewhere" {
    const area = try arena.testArena();
    defer area.destroy();
    var d = Driver{};
    var g = sim.Game.with(.{ .stamina = 0 }, area);
    d.advance(&g, sim.tick * 0.3, .{ .attack = true, .aim = sim.v(1, 0, 0) }, area);
    d.advance(&g, sim.tick * 0.8, .{ .guard_pressed = true, .aim = sim.v(0, 0, -1) }, area);
    try std.testing.expectEqual(.idle, g.action);
    try std.testing.expectEqual(.swing, g.queued);
    try std.testing.expect(g.queue_direction.x > 0.99 and g.guard and g.face.z < -0.99);
}

test "latest combat sample wins and simultaneous attacks keep simulation priority" {
    const area = try arena.testArena();
    defer area.destroy();
    var d = Driver{};
    var g = sim.Game.fresh(area);
    d.advance(&g, sim.tick * 0.3, .{ .roll = true, .move = sim.v(1, 0, 0) }, area);
    d.advance(&g, sim.tick * 0.8, .{ .heavy = true, .attack = true, .aim = sim.v(0, 0, -1) }, area);
    try std.testing.expectEqual(.heavy, g.action);
    try std.testing.expect(g.face.z < -0.99);
}

test "a stationary roll uses the target acquired in the same tick" {
    const area = try arena.testArena();
    defer area.destroy();
    var d = Driver{};
    var g = sim.Game.with(.{ .pos = sim.zero }, area);
    g.foes[0].pos = sim.v(2, 0, 0);
    d.advance(&g, sim.tick, .{ .toggle_lock = true, .roll = true }, area);
    try std.testing.expect(g.target == 0 and g.action == .roll and g.roll_heading.x > 0.99);
}

test "a sub-tick sideways dodge keeps its direction under lock" {
    const area = try arena.testArena();
    defer area.destroy();
    var d = Driver{};
    var g = sim.Game.with(.{ .target = 0 }, area);
    d.advance(&g, sim.tick * 0.4, .{ .roll = true, .move = sim.v(1, 0, 0) }, area);
    d.advance(&g, sim.tick * 0.7, .{}, area);
    try std.testing.expectEqual(.roll, g.action);
    try std.testing.expect(g.face.x > 0.99);
}
