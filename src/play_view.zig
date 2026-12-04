const std = @import("std");
const rl = @import("raylib");
const sim = @import("game.zig");
const hud = @import("hud.zig");
const lighting = @import("lighting.zig");
const menu = @import("menu.zig");
const retro = @import("retro.zig");
const vision = @import("vision.zig");
const arena = @import("arena.zig");
const editor = @import("editor.zig");
const render_target = @import("render_target.zig");
const Looks = @import("wardrobe.zig").Looks;

pub fn cameraFor(g: *const sim.Game) rl.Camera3D {
    return heroCamera(g, render_target.windowAspect());
}

fn heroCamera(g: *const sim.Game, aspect: f32) rl.Camera3D {
    return sim.playCamera(g.focusPoint(), sim.playViewHeight(aspect) + 0.12 * g.shake);
}

test "the editor opens on the play camera" {
    const area = try arena.testArena();
    defer area.destroy();
    var g = sim.Game.with(.{}, area);
    g.pos = sim.v(4, 0, -3);
    const play = heroCamera(&g, 16.0 / 9.0);
    const edit = (editor.Orbit{ .target = play.target }).camera();
    try std.testing.expectEqual(play.projection, edit.projection);
    try std.testing.expectApproxEqAbs(play.fovy, edit.fovy, 0.0001);
    inline for (.{ "x", "y", "z" }) |axis| try std.testing.expectApproxEqAbs(@field(play.position, axis), @field(edit.position, axis), 0.0001);
}

test "the noon sight pool fades out near the edges of a wide screen" {
    const aspect = 16.0 / 9.0;
    const half_width = sim.playViewHeight(aspect) * aspect / 2;
    const half_light = vision.sightReach(vision.noon) * (1 - vision.falloff_fraction / 2);
    try std.testing.expect(half_light > 0.8 * half_width and half_light < half_width);
}

test "the camera centers the hero at the rim, under lock-on and during impacts" {
    const area = try arena.testArena();
    defer area.destroy();
    var g = sim.Game.with(.{ .target = 0, .shake = 1 }, area);
    for ([_]sim.V{ sim.v(-26,0,1), sim.v(0,0,0), sim.v(20,0,15) }) |pos| {
        g.pos = pos;
        const camera = heroCamera(&g, 16.0/9.0);
        try std.testing.expectEqual(sim.v(pos.x, pos.y + sim.focus_y, pos.z), camera.target);
    }
}

// Filtered menus retain the scene beneath the live film and overlay.
// Direct rendering retains the final multisampled menu, including its input hints.
pub const FrozenFrame = struct {
    window: rl.Vector2,
    looks: Looks,
    content: union(enum) {
        direct: struct { screen: menu.Screen, selected: menu.Row, filter_row: usize, preset: retro.Filter, pad: bool, render_size: [2]i32 },
        filtered: f32,
    },

    pub fn forMenu(ui: *const menu.State, window: rl.Vector2, render_size: [2]i32, pad: bool) ?FrozenFrame {
        switch (ui.screen) {
            .paused, .controls, .filters => {},
            else => return null,
        }
        return .{ .window = window, .looks = ui.looks, .content = if (ui.filter.active())
            .{ .filtered = ui.filter.value(.pixelate) }
        else
            .{ .direct = .{ .screen = ui.screen, .selected = ui.selected, .filter_row = ui.filter_row,
                .preset = ui.filter.preset, .pad = pad, .render_size = render_size } } };
    }
};

pub const SceneDraw = enum { live, freeze, reuse };

pub fn draw(renderer: *lighting.Renderer, font: rl.Font, g: *const sim.Game, phase: f32, pad: bool, ui: *const menu.State, fx_time: f32, mode: SceneDraw, area: *arena.Arena) !bool {
    rl.clearBackground(.black);
    if (mode == .reuse and !ui.filter.active()) {
        renderer.screen.presentDirect();
        return true;
    }
    const camera = cameraFor(g);
    if (mode == .reuse) {
        try renderer.presentFrozen(&ui.filter, fx_time);
    } else {
        try renderer.draw(g, camera, phase, &ui.filter, fx_time, ui.looks, area);
    }
    if (ui.screen == .playing) hud.draw(font, g, phase, pad, camera, &ui.filter, renderer.foeVisibility(), .play, area) else ui.draw(font, pad, phase);
    if (mode == .freeze and !ui.filter.active()) renderer.screen.retainDirect() catch return false;
    return mode != .live;
}

pub fn playing(looks: Looks) menu.State {
    return .{ .screen = .playing, .looks = looks };
}

test "frozen menu frames reuse the scene across film edits and invalidate on scene changes" {
    const size = rl.Vector2.init(1280, 720);
    const framebuffer = [2]i32{ 1280, 720 };
    var ui = menu.State{ .screen = .paused };
    const initial = FrozenFrame.forMenu(&ui, size, framebuffer, false).?;
    ui.filter.set(.grain, 0.7);
    try std.testing.expectEqual(initial, FrozenFrame.forMenu(&ui, size, framebuffer, false).?);
    try std.testing.expect(!std.meta.eql(initial, FrozenFrame.forMenu(&ui, rl.Vector2.init(1440, 720), framebuffer, false).?));
    ui.filter.set(.pixelate, 0.8);
    try std.testing.expect(!std.meta.eql(initial, FrozenFrame.forMenu(&ui, size, framebuffer, false).?));
    ui.filter = retro.Settings.fromPreset(.default);
    ui.looks.cape.green -= 1;
    try std.testing.expect(!std.meta.eql(initial, FrozenFrame.forMenu(&ui, size, framebuffer, false).?));
    ui.looks = .{};
    ui.screen = .controls;
    try std.testing.expectEqual(initial, FrozenFrame.forMenu(&ui, size, framebuffer, false).?);
    ui.screen = .playing;
    try std.testing.expect(FrozenFrame.forMenu(&ui, size, framebuffer, false) == null);
    ui.screen = .paused;
    ui.filter = .{};
    const direct = FrozenFrame.forMenu(&ui, size, framebuffer, false).?;
    try std.testing.expect(!std.meta.eql(direct, FrozenFrame.forMenu(&ui, size, .{ 2560, 1440 }, false).?));
    ui.dial_held += 0.1;
    try std.testing.expectEqual(direct, FrozenFrame.forMenu(&ui, size, framebuffer, false).?);
    try std.testing.expect(!std.meta.eql(direct, FrozenFrame.forMenu(&ui, size, framebuffer, true).?));
    ui.selected = .filter;
    try std.testing.expect(!std.meta.eql(direct, FrozenFrame.forMenu(&ui, size, framebuffer, false).?));
    ui.selected = .start;
    ui.filter.set(.grain, 0.5);
    try std.testing.expect(!std.meta.eql(direct, FrozenFrame.forMenu(&ui, size, framebuffer, false).?));
}
