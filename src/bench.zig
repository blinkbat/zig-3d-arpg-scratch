const std = @import("std");
const rl = @import("raylib");
const sim = @import("game.zig");
const lighting = @import("lighting.zig");
const Viewer = @import("hero_view.zig").Viewer;
const vision = @import("vision.zig");
const world = @import("world.zig");
const arena = @import("arena.zig");
const editor = @import("editor.zig");
const editor_view = @import("editor_view.zig");
const Looks = @import("wardrobe.zig").Looks;
const EditorSession = @import("editor_session.zig").Session;
const Driver = @import("driver.zig").Driver;
const frame_dt = @import("driver.zig").frame_dt;
const play_view = @import("play_view.zig");
const draw = play_view.draw;
const playing = play_view.playing;
const shot = @import("shot.zig");
const fixtureSpot = shot.fixtureSpot;
const grove_spot = shot.grove_spot;

const shot_dusk: f32 = 0.49;

extern var glad_glFinish: *const fn () callconv(if (@import("builtin").os.tag == .windows) .winapi else .c) void;

fn finishBenchDraw() void {
    rl.gl.rlDrawRenderBatchActive();
    glad_glFinish();
}

// Frame-cost measurement only: scripted inputs exercise each rendering path, not play quality.
pub fn run(renderer: *lighting.Renderer, viewer: *Viewer, font: rl.Font, looks: Looks, area: *arena.Arena) !void {
    const Scenario = struct { name: []const u8, phase: f32, walk: bool, start: sim.V, crowd: bool = false };
    const scenarios = [_]Scenario{
        .{ .name = "night, pibs closing in", .phase = vision.midnight, .walk = false, .start = try fixtureSpot(sim.v(9, 0, -7.5), area), .crowd = true },
        .{ .name = "day, standing", .phase = editor_view.day_phase, .walk = false, .start = area.heroStart() },
        .{ .name = "day, walking in the grove", .phase = editor_view.day_phase, .walk = true, .start = try fixtureSpot(grove_spot, area) },
        .{ .name = "dusk, standing", .phase = shot_dusk, .walk = false, .start = area.heroStart() },
        .{ .name = "night, walking", .phase = vision.midnight, .walk = true, .start = try fixtureSpot(grove_spot, area) },
    };
    const ui = playing(looks);
    for (scenarios) |s| {
        var g = sim.Game.with(.{ .pos = s.start }, area);
        if (s.crowd) {
            var k: f32 = 0;
            for (&g.foes) |*f| if (f.kind == .pib) {
                f.pos = sim.v(s.start.x - 2 + 2 * k, 0, s.start.z - 2.5);
                k += 1;
            };
        }
        var driver = Driver{};
        var phase = s.phase;
        var sim_time = Tally{};
        var draw_time = Tally{};
        for (0..bench_frames + bench_warmup) |i| {
            const angle = @as(f32, @floatFromInt(i)) * 0.012;
            const input = sim.Input{ .move = if (s.walk) sim.v(@cos(angle), 0, @sin(angle)) else sim.zero };
            var timer = try std.time.Timer.start();
            driver.run(&g, &phase, frame_dt, input, false, area);
            const sim_lap = timer.lap();
            rl.beginDrawing();
            _ = try draw(renderer, font, &g, phase, false, &ui, g.time, .live, area);
            finishBenchDraw();
            const draw_lap = timer.lap();
            rl.endDrawing();
            sim_time.add(i, sim_lap);
            draw_time.add(i, draw_lap);
        }
        std.debug.print("{s:<28} sim {d:>6.3} ms   draw {d:>6.3} ms\n", .{ s.name, sim_time.mean(), draw_time.mean() });
    }
    try benchEditor(renderer, viewer, font, looks, area);
}

const bench_frames = 360;
const bench_warmup = 30;

const Tally = struct {
    total: u64 = 0,
    worst: u64 = 0,

    fn add(t: *Tally, frame: usize, ns: u64) void {
        if (frame < bench_warmup) return;
        t.total += ns;
        t.worst = @max(t.worst, ns);
    }

    fn mean(t: Tally) f64 {
        return ms(t.total) / bench_frames;
    }
};

fn ms(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_ms;
}

// Drags one tree and scrubs its yaw through the live tier; the target is under 8 ms a frame.
fn benchEditor(renderer: *lighting.Renderer, viewer: *Viewer, font: rl.Font, looks: Looks, area: *arena.Arena) !void {
    var session = EditorSession{ .editor = editor.Editor.init(null) };
    defer session.deinit();
    defer renderer.scene = null;
    const tree = try session.openFixture(renderer, looks, .tree, area);
    const e = &session.editor;
    try e.beginGesture();
    var frame_time = Tally{};
    for (0..bench_frames + bench_warmup) |i| {
        var timer = try std.time.Timer.start();
        const t = @as(f32, @floatFromInt(i)) * frame_dt;
        const Drag = struct {
            fn to(at: [2]f32, p: *world.Placement) void {
                p.x = at[0];
                p.z = at[1];
                p.yaw += 2;
            }
        };
        e.editSelection([2]f32{ tree.x + 2 * @sin(t), tree.z + 2 * @cos(t) }, Drag.to);
        rl.beginDrawing();
        try session.drawFixture(renderer, viewer, font, area);
        finishBenchDraw();
        rl.endDrawing();
        frame_time.add(i, timer.read());
    }
    try e.endGesture();
    var timer = try std.time.Timer.start();
    try session.view.flush(e, renderer, looks.generators, area);
    const bake_ms = ms(timer.read());
    std.debug.print("{s:<28} frame {d:>6.3} ms   worst {d:>6.3} ms   bake {d:>7.3} ms   bakes {d}   live left {d}\n", .{
        "editor, dragging a tree",
        frame_time.mean(),
        ms(frame_time.worst),
        bake_ms,
        session.view.bakes,
        session.view.live.count(),
    });
}
