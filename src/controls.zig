const std = @import("std");
const rl = @import("raylib");
const sim = @import("game.zig");
const xi = @import("xinput.zig");
const Settings = @import("retro.zig").Settings;

const Button = enum(u16) {
    RT = 0,
    @"D-pad up" = 0x0001,
    @"D-pad down" = 0x0002,
    @"D-pad left" = 0x0004,
    @"D-pad right" = 0x0008,
    Menu = 0x0010,
    L3 = 0x0040,
    R3 = 0x0080,
    LB = 0x0100,
    RB = 0x0200,
    A = 0x1000,
    B = 0x2000,
    X = 0x4000,
    Y = 0x8000,

    fn held(b: Button, state: xi.Gamepad) bool {
        return if (b == .RT) state.right_trigger >= 128 else state.buttons & @intFromEnum(b) != 0;
    }
    fn raylibButton(b: Button) rl.GamepadButton {
        return switch (b) {
            .RT => .right_trigger_2,
            .@"D-pad up" => .left_face_up,
            .@"D-pad down" => .left_face_down,
            .@"D-pad left" => .left_face_left,
            .@"D-pad right" => .left_face_right,
            .Menu => .middle_right,
            .L3 => .left_thumb,
            .R3 => .right_thumb,
            .LB => .left_trigger_1,
            .RB => .right_trigger_1,
            .A => .right_face_down,
            .B => .right_face_right,
            .X => .right_face_left,
            .Y => .right_face_up,
        };
    }
};

pub const Binding = struct {
    name: [:0]const u8,
    key: rl.KeyboardKey,
    keys: [:0]const u8,
    button: Button,
    pad_label: ?[:0]const u8 = null,

    pub fn hint(b: Binding, pad: bool) [:0]const u8 {
        return if (pad) b.pad_label orelse @tagName(b.button) else b.keys;
    }
};
pub const bindings = struct {
    pub const lock = Binding{ .name = "Toggle lock-on", .key = .tab, .keys = "Tab / Middle click", .button = .R3, .pad_label = "Click right stick" };
    pub const confirm = Binding{ .name = "Confirm", .key = .enter, .keys = "Enter", .button = .A };
    // Menus treat the pause key as back too, so the hint advertises Esc.
    pub const back = Binding{ .name = "Back", .key = .backspace, .keys = "Esc", .button = .B };
    pub const coarse = Binding{ .name = "Coarse step", .key = .left_shift, .keys = "Shift", .button = .LB };
    pub const attack = Binding{ .name = "Light strike", .key = .j, .keys = "J / Left click", .button = .RB };
    pub const heavy = Binding{ .name = "Heavy strike", .key = .k, .keys = "K / Shift + left click", .button = .RT };
    pub const guard = Binding{ .name = "Guard / timed parry", .key = .l, .keys = "L / Right mouse", .button = .LB };
    pub const roll = Binding{ .name = "Dodge", .key = .space, .keys = "Space", .button = .B };
    pub const heal = Binding{ .name = "Drink flask", .key = .q, .keys = "Q", .button = .X };
    pub const advance = Binding{ .name = "Advance time", .key = .t, .keys = "T", .button = .@"D-pad up" };
    pub const pause = Binding{ .name = "Pause", .key = .escape, .keys = "Esc", .button = .Menu };
    pub const restart = Binding{ .name = "Fight again", .key = .r, .keys = "R", .button = .A };
    pub const model = Binding{ .name = "Model", .key = .m, .keys = "M", .button = .RT };
    pub const panel = Binding{ .name = "Switch panel", .key = .c, .keys = "C", .button = .R3 };
    pub const reset_color = Binding{ .name = "Reset adjustments", .key = .r, .keys = "R", .button = .L3 };
    pub const part = Binding{ .name = "Part", .key = .tab, .keys = "Tab", .button = .RB };
    pub const pattern = Binding{ .name = "Pattern", .key = .e, .keys = "E", .button = .X };
    pub const tune = Binding{ .name = "Adjust sliders", .key = .g, .keys = "G", .button = .LB };
    pub const save = Binding{ .name = "Save", .key = .f, .keys = "F", .button = .Y };
};

pub const MenuInput = struct {
    model: bool = false,
    panel: bool = false,
    reset_color: bool = false,
    part: bool = false,
    pattern: bool = false,
    tune: bool = false,
    save: bool = false,
    coarse: bool = false,
    up: bool = false,
    down: bool = false,
    left: bool = false,
    right: bool = false,
    up_held: bool = false,
    down_held: bool = false,
    left_held: bool = false,
    right_held: bool = false,
    confirm: bool = false,
    back: bool = false,
    pause: bool = false,
    help: bool = false,
    mouse_moved: bool = false,
    mouse_pressed: bool = false,
    mouse_down: bool = false,
    mouse_released: bool = false,
};

pub const Frame = struct {
    input: sim.Input = .{},
    menu: MenuInput = .{},
    dodge_down: bool = false,
    restart: bool = false,
    advance: bool = false,
};

fn stick(x: f32, y: f32) sim.V {
    const deadzone: f32 = 0.23;
    const radius = @sqrt(x * x + y * y);
    if (radius <= deadzone) return sim.zero;
    const strength = @min(1, (radius - deadzone) / (1 - deadzone));
    return sim.v(x * strength / radius, 0, y * strength / radius);
}

test "stick filters radial drift and scales smoothly to full strength" {
    try std.testing.expectEqual(sim.zero, stick(0.16, -0.16));
    try std.testing.expectEqual(sim.zero, stick(0.23, 0));
    try std.testing.expectApproxEqAbs(@as(f32, -0.01 / 0.77), stick(0, -0.24).z, 0.00001);
    try std.testing.expectEqual(sim.v(1, 0, 0), stick(1, 0));
}

pub fn axisStep(plus: bool, minus: bool) i8 {
    return @as(i8, @intFromBool(plus)) - @as(i8, @intFromBool(minus));
}

const Keys = []const rl.KeyboardKey;
const direction_keys = struct {
    const up: Keys = &.{ .up, .w };
    const down: Keys = &.{ .down, .s };
    const left: Keys = &.{ .left, .a };
    const right: Keys = &.{ .right, .d };
};

fn anyDown(keys: Keys) bool {
    for (keys) |key| if (rl.isKeyDown(key)) return true;
    return false;
}

fn anyPressed(keys: Keys) bool {
    for (keys) |key| if (rl.isKeyPressed(key)) return true;
    return false;
}

fn keyAxis(pos: Keys, neg: Keys) f32 {
    var total: f32 = 0;
    for (pos, neg) |p, n| total += @floatFromInt(axisStep(rl.isKeyDown(p), rl.isKeyDown(n)));
    return std.math.clamp(total, -1, 1);
}

const action_fields = .{ "attack", "heavy", "guard", "roll", "heal", "toggle_lock" };

pub const Controls = struct {
    sprint_held: bool = false,
    flick_ready: bool = false,
    previous: ?xi.Sample = null,
    discover: f32 = 0,
    motors: ?xi.Vibration = null,
    write_motors: *const fn (u32, xi.Vibration) bool = xi.vibrate,
    generic: ?i32 = null,
    guard_needs_release: bool = false,
    guard_was_down: bool = false,
    using_pad: bool = false,
    nav_x: i8 = 0,
    nav_y: i8 = 0,

    pub fn read(c: *Controls, dt: f32, g: *const sim.Game, camera: rl.Camera3D, settings: *const Settings, playing: bool) Frame {
        const mouse_light = rl.isMouseButtonPressed(.left);
        const mouse_guard = rl.isMouseButtonDown(.right);
        const shift = rl.isKeyDown(.left_shift) or rl.isKeyDown(.right_shift);
        const mouse_delta = rl.getMouseDelta();
        const wheel = rl.getMouseWheelMove();
        var frame = Frame{
            .input = .{
                .move = sim.v(keyAxis(direction_keys.right, direction_keys.left), 0, keyAxis(direction_keys.down, direction_keys.up)),
                .attack = rl.isKeyPressed(bindings.attack.key) or (mouse_light and !shift),
                .heavy = rl.isKeyPressed(bindings.heavy.key) or (mouse_light and shift),
                .guard = rl.isKeyDown(bindings.guard.key) or mouse_guard,
                .roll = rl.isKeyPressed(bindings.roll.key),
                .run = shift,
                .toggle_lock = rl.isKeyPressed(bindings.lock.key) or rl.isMouseButtonPressed(.middle),
                .cycle_target = axisStep(rl.isKeyPressed(.c) or wheel < 0, rl.isKeyPressed(.z) or wheel > 0),
                .heal = rl.isKeyPressed(bindings.heal.key),
            },
            .menu = .{
                .up = anyPressed(direction_keys.up),
                .down = anyPressed(direction_keys.down),
                .left = anyPressed(direction_keys.left),
                .right = anyPressed(direction_keys.right),
                .up_held = anyDown(direction_keys.up),
                .down_held = anyDown(direction_keys.down),
                .left_held = anyDown(direction_keys.left),
                .right_held = anyDown(direction_keys.right),
                .panel = rl.isKeyPressed(bindings.panel.key),
                .reset_color = rl.isKeyPressed(bindings.reset_color.key),
                .model = rl.isKeyPressed(bindings.model.key),
                .part = rl.isKeyPressed(bindings.part.key),
                .pattern = rl.isKeyPressed(bindings.pattern.key),
                .tune = rl.isKeyPressed(bindings.tune.key),
                .save = rl.isKeyPressed(bindings.save.key),
                .coarse = shift,
                .confirm = rl.isKeyPressed(bindings.confirm.key),
                .back = rl.isKeyPressed(bindings.back.key),
                .pause = rl.isKeyPressed(bindings.pause.key),
                .help = rl.isKeyPressed(.f1),
                .mouse_moved = mouse_delta.x != 0 or mouse_delta.y != 0,
                .mouse_pressed = mouse_light,
                .mouse_down = rl.isMouseButtonDown(.left),
                .mouse_released = rl.isMouseButtonReleased(.left),
            },
            .advance = rl.isKeyPressed(bindings.advance.key),
            .restart = rl.isKeyPressed(bindings.restart.key),
        };
        if (mouse_light or mouse_guard) {
            const cursor = settings.curvePointer(rl.getMousePosition(), @floatFromInt(rl.getScreenWidth()), @floatFromInt(rl.getScreenHeight()));
            const ray = rl.getScreenToWorldRay(cursor, camera);
            if (ray.direction.y < -0.001) {
                const p = sim.offset(ray.position, ray.direction, -ray.position.y / ray.direction.y);
                frame.input.aim = sim.dirXZ(g.pos, p);
            }
        }
        var pad = c.readPad(dt, Devices);
        c.runButton(&pad, playing);
        c.targetFlick(&pad, playing and g.target != null);
        return c.combine(frame, pad);
    }

    fn runButton(c: *Controls, pad: *Frame, playing: bool) void {
        pad.input.roll = playing and pad.input.roll;
        c.sprint_held = playing and pad.dodge_down and (c.sprint_held or pad.input.roll);
        pad.input.run = c.sprint_held;
    }

    fn targetFlick(c: *Controls, pad: *Frame, locked: bool) void {
        const strength = sim.distXZ(sim.zero, pad.input.aim);
        if (strength < 0.32) {
            c.flick_ready = true;
        } else if (strength >= 0.72) {
            if (locked and c.flick_ready) pad.input.flick_target = sim.dirXZ(sim.zero, pad.input.aim);
            c.flick_ready = false;
        }
    }

    fn combine(c: *Controls, desktop: Frame, pad: Frame) Frame {
        var frame = desktop;
        if (active(pad)) c.using_pad = true else if (active(desktop)) c.using_pad = false;
        if (c.previous == null and c.generic == null) c.using_pad = false;
        if (sim.distXZ(sim.zero, pad.input.move) != 0) frame.input.move = pad.input.move;
        if (sim.distXZ(sim.zero, pad.input.aim) != 0) frame.input.aim = pad.input.aim;
        inline for (action_fields ++ .{"run"}) |field|
            @field(frame.input, field) = @field(frame.input, field) or @field(pad.input, field);
        frame.input.flick_target = pad.input.flick_target;
        if (pad.input.cycle_target != 0) frame.input.cycle_target = pad.input.cycle_target;
        frame.input.guard_pressed = frame.input.guard and !c.guard_was_down;
        c.guard_was_down = frame.input.guard;
        inline for (std.meta.fields(MenuInput)) |field|
            @field(frame.menu, field.name) = @field(frame.menu, field.name) or @field(pad.menu, field.name);
        frame.advance = frame.advance or pad.advance;
        frame.restart = frame.restart or pad.restart;
        return frame;
    }

    fn readPad(c: *Controls, dt: f32, comptime devices: type) Frame {
        c.discover -= dt;
        const old = c.previous;
        const old_generic = c.generic;
        const keep_generic = if (old_generic) |slot| devices.available(slot) else false;
        const fallback = if (keep_generic) old_generic else if (old == null) genericSlot(devices.available) else null;
        if (old != null or (fallback != null and !keep_generic) or c.discover <= 0) {
            const preferred = if (old) |s| s.user else null;
            const current = devices.poll(preferred);
            c.discover = 0.75;
            const changed = c.selectNative(current);
            if (current) |s| {
                c.generic = null;
                const last = if (changed) s.pad else old.?.pad;
                return c.padFrame(nativeFrame(s.pad, last), changed);
            }
        }
        c.generic = if (old != null) genericSlot(devices.available) else fallback;
        if (c.generic) |slot| return c.padFrame(devices.generic(slot), old != null or slot != old_generic);
        c.sprint_held = false;
        return .{};
    }

    fn selectNative(c: *Controls, sample: ?xi.Sample) bool {
        const old_user = if (c.previous) |s| s.user else null;
        const user = if (sample) |s| s.user else null;
        if (old_user != user) {
            if (old_user) |slot| _ = c.write_motors(slot, .{});
            c.motors = null;
        }
        c.previous = sample;
        return old_user != user;
    }

    fn padFrame(c: *Controls, sampled: Frame, changed: bool) Frame {
        var result = sampled;
        if (changed) {
            c.flick_ready = false;
            c.sprint_held = false;
            c.nav_x = 0;
            c.nav_y = 0;
            // A held button on a newly selected device has no observed press.
            result = .{ .input = .{ .move = sampled.input.move, .aim = sampled.input.aim } };
            c.guard_needs_release = sampled.input.guard;
        }
        if (!sampled.input.guard) c.guard_needs_release = false;
        if (c.guard_needs_release) result.input.guard = false;
        const x = navStep(&c.nav_x, sampled.input.move.x);
        const y = navStep(&c.nav_y, sampled.input.move.z);
        if (!changed) {
            result.menu.left = result.menu.left or x < 0;
            result.menu.right = result.menu.right or x > 0;
            result.menu.up = result.menu.up or y < 0;
            result.menu.down = result.menu.down or y > 0;
            result.menu.left_held = result.menu.left_held or c.nav_x < 0;
            result.menu.right_held = result.menu.right_held or c.nav_x > 0;
            result.menu.up_held = result.menu.up_held or c.nav_y < 0;
            result.menu.down_held = result.menu.down_held or c.nav_y > 0;
        }
        return result;
    }

    pub fn rumble(c: *Controls, low: f32, high: f32) void {
        const controller = c.previous orelse return;
        const next = xi.Vibration{ .left = motorSpeed(low), .right = motorSpeed(high) };
        if (c.motors) |last| if (std.meta.eql(last, next)) return;
        if (c.write_motors(controller.user, next)) c.motors = next;
    }
    pub fn stop(c: *Controls) void {
        c.rumble(0, 0);
    }
};

fn motorSpeed(level: f32) u16 {
    return @intFromFloat(std.math.clamp(level, 0, 1) * 65535);
}
fn active(f: Frame) bool {
    const i = f.input;
    inline for (std.meta.fields(MenuInput)) |field| if (@field(f.menu, field.name)) return true;
    inline for (action_fields) |field| if (@field(i, field)) return true;
    return i.cycle_target != 0 or sim.distXZ(sim.zero, i.move) > 0 or sim.distXZ(sim.zero, i.aim) > 0 or f.advance or f.restart;
}
fn navStep(previous: *i8, value: f32) i8 {
    const held = (previous.* == 1 and value >= 0.3) or (previous.* == -1 and value <= -0.3);
    const next: i8 = if (value > 0.58) 1 else if (value < -0.58) -1 else if (held) previous.* else 0;
    const edge: i8 = if (previous.* != next) next else 0;
    previous.* = next;
    return edge;
}
fn axis(n: i16) f32 {
    return @as(f32, @floatFromInt(n)) / 32768;
}
fn padButtons(move: sim.V, aim: sim.V, buttons: anytype) Frame {
    return .{
        .input = .{
            .move = move,
            .aim = aim,
            .toggle_lock = buttons.pressed(bindings.lock.button),
            .cycle_target = axisStep(buttons.pressed(.@"D-pad right"), buttons.pressed(.@"D-pad left")),
            .attack = buttons.pressed(bindings.attack.button),
            .heavy = buttons.pressed(bindings.heavy.button),
            .guard = buttons.down(bindings.guard.button),
            .roll = buttons.pressed(bindings.roll.button),
            .heal = buttons.pressed(bindings.heal.button),
        },
        .dodge_down = buttons.down(bindings.roll.button),
        .restart = buttons.pressed(bindings.restart.button),
        .menu = .{
            .up = buttons.pressed(.@"D-pad up"),
            .down = buttons.pressed(.@"D-pad down"),
            .left = buttons.pressed(.@"D-pad left"),
            .right = buttons.pressed(.@"D-pad right"),
            .up_held = buttons.down(.@"D-pad up"),
            .down_held = buttons.down(.@"D-pad down"),
            .left_held = buttons.down(.@"D-pad left"),
            .right_held = buttons.down(.@"D-pad right"),
            .panel = buttons.pressed(bindings.panel.button),
            .reset_color = buttons.pressed(bindings.reset_color.button),
            .model = buttons.pressed(bindings.model.button),
            .part = buttons.pressed(bindings.part.button),
            .pattern = buttons.pressed(bindings.pattern.button),
            .tune = buttons.pressed(bindings.tune.button),
            .save = buttons.pressed(bindings.save.button),
            .coarse = buttons.down(bindings.coarse.button),
            .confirm = buttons.pressed(bindings.confirm.button),
            .back = buttons.pressed(bindings.back.button),
            .pause = buttons.pressed(bindings.pause.button),
        },
        .advance = buttons.pressed(bindings.advance.button),
    };
}
const NativeButtons = struct {
    current: xi.Gamepad,
    last: xi.Gamepad,
    fn down(s: NativeButtons, b: Button) bool {
        return b.held(s.current);
    }
    fn pressed(s: NativeButtons, b: Button) bool {
        return s.down(b) and !b.held(s.last);
    }
};
fn nativeFrame(p: xi.Gamepad, last: xi.Gamepad) Frame {
    return padButtons(stick(axis(p.left_x), -axis(p.left_y)), stick(axis(p.right_x), -axis(p.right_y)), NativeButtons{ .current = p, .last = last });
}
const Glfw = struct {
    extern "c" fn glfwJoystickIsGamepad(slot: c_int) c_int;
    extern "c" fn glfwGetJoystickUserPointer(slot: c_int) ?*const anyopaque;
    extern "c" fn glfwSetJoystickUserPointer(slot: c_int, pointer: ?*const anyopaque) void;
};
var mapping_markers = [2]u8{ 0, 1 };
const raw_marker: *const anyopaque = &mapping_markers[0];
const mapped_marker: *const anyopaque = &mapping_markers[1];
const Devices = struct {
    const available = mappedPadAvailable;
    const generic = genericFrame;
    const poll = xi.poll;
};
fn mappedPadAvailable(slot: i32) bool {
    return rl.isGamepadAvailable(slot) and connectionMapped(slot, Glfw);
}
fn connectionMapped(slot: i32, comptime api: type) bool {
    // GLFW clears the user pointer on disconnect. Its mapping query polls the driver.
    const marker = api.glfwGetJoystickUserPointer(slot);
    if (marker == raw_marker) return false;
    if (marker == mapped_marker) return true;
    const mapped = api.glfwJoystickIsGamepad(slot) != 0;
    if (marker == null) api.glfwSetJoystickUserPointer(slot, if (mapped) mapped_marker else raw_marker);
    return mapped;
}
fn genericSlot(available: anytype) ?i32 {
    // raylib's pinned desktop configuration exposes four gamepad slots.
    for (0..4) |i| {
        const slot: i32 = @intCast(i);
        if (available(slot)) return slot;
    }
    return null;
}
const RaylibButtons = struct {
    slot: i32,
    fn down(s: RaylibButtons, b: Button) bool {
        return rl.isGamepadButtonDown(s.slot, b.raylibButton());
    }
    fn pressed(s: RaylibButtons, b: Button) bool {
        return rl.isGamepadButtonPressed(s.slot, b.raylibButton());
    }
};
fn genericFrame(slot: i32) Frame {
    return padButtons(
        stick(rl.getGamepadAxisMovement(slot, .left_x), rl.getGamepadAxisMovement(slot, .left_y)),
        stick(rl.getGamepadAxisMovement(slot, .right_x), rl.getGamepadAxisMovement(slot, .right_y)),
        RaylibButtons{ .slot = slot },
    );
}

test "controller edges, trigger threshold, and both motors" {
    const idle = std.mem.zeroes(xi.Gamepad);
    var p = idle;
    p.buttons = @intFromEnum(bindings.attack.button) | @intFromEnum(bindings.guard.button);
    p.right_trigger = 190;
    p.left_y = 32767;
    const f = nativeFrame(p, idle).input;
    try std.testing.expect(f.attack and f.guard and f.heavy and f.move.z < -0.99);
    const held = nativeFrame(p, p).input;
    try std.testing.expect(held.guard and !held.heavy and !held.attack);
    try std.testing.expect(nativeFrame(p, idle).menu.model);
    try std.testing.expect(!nativeFrame(p, p).menu.model);
    try std.testing.expectEqual(@as(u16, 65535), motorSpeed(1));
    try std.testing.expectEqual(@as(u16, 0), motorSpeed(0));
}

test "menu stick navigation requires a fresh tilt and controller buttons use press edges" {
    var c = Controls{};
    const tilted = Frame{ .input = .{ .move = sim.v(0, 0, 0.80) } };
    try std.testing.expect(!c.padFrame(tilted, true).menu.down);
    try std.testing.expect(!c.padFrame(tilted, false).menu.down);
    _ = c.padFrame(.{}, false);
    try std.testing.expect(c.padFrame(tilted, false).menu.down);
    try std.testing.expect(!c.padFrame(tilted, false).menu.down);

    const idle = std.mem.zeroes(xi.Gamepad);
    var p = idle;
    p.buttons = @intFromEnum(Button.Menu) | @intFromEnum(Button.A) | @intFromEnum(Button.@"D-pad left");
    const first = nativeFrame(p, idle).menu;
    try std.testing.expect(first.pause and first.confirm and first.left and !first.back);
    const held = nativeFrame(p, p).menu;
    try std.testing.expect(!held.pause and !held.confirm and !held.left);
}

test "overlapping guard bindings require a full release before the next parry edge" {
    var c = Controls{};
    for ([_]struct { keyboard_or_mouse: bool, pad: bool, pressed: bool }{
        .{ .keyboard_or_mouse = true, .pad = false, .pressed = true },
        .{ .keyboard_or_mouse = true, .pad = true, .pressed = false },
        .{ .keyboard_or_mouse = false, .pad = true, .pressed = false },
        .{ .keyboard_or_mouse = true, .pad = true, .pressed = false },
        .{ .keyboard_or_mouse = false, .pad = false, .pressed = false },
        .{ .keyboard_or_mouse = false, .pad = true, .pressed = true },
    }) |sample| {
        const input = c.combine(.{ .input = .{ .guard = sample.keyboard_or_mouse } }, .{ .input = .{ .guard = sample.pad } }).input;
        try std.testing.expectEqual(sample.keyboard_or_mouse or sample.pad, input.guard);
        try std.testing.expectEqual(sample.pressed, input.guard_pressed);
    }
}

test "moving the stick across center releases the old menu direction" {
    var c = Controls{};
    const right = Frame{ .input = .{ .move = sim.v(0.8, 0, 0) } };
    const partly_left = Frame{ .input = .{ .move = sim.v(-0.4, 0, 0) } };
    const left = Frame{ .input = .{ .move = sim.v(-0.8, 0, 0) } };
    try std.testing.expect(c.padFrame(right, false).menu.right);
    const menu_input = c.padFrame(partly_left, false).menu;
    try std.testing.expect(!menu_input.right_held and !menu_input.left_held);
    try std.testing.expect(c.padFrame(left, false).menu.left);
    _ = c.padFrame(partly_left, true);
    try std.testing.expect(!c.padFrame(partly_left, false).menu.left_held);
}

test "generic discovery and a handoff with held buttons" {
    const Pads = struct {
        fn available(slot: i32) bool {
            return slot == 2;
        }
    };
    try std.testing.expectEqual(@as(?i32, 2), genericSlot(Pads.available));
    var c = Controls{};
    const held = Frame{ .input = .{ .move = sim.v(1, 0, 0), .attack = true, .guard = true }, .menu = .{ .pause = true } };
    const first = c.padFrame(held, true);
    try std.testing.expect(!first.input.attack and !first.input.guard and !first.menu.pause and !first.menu.right and first.input.move.x == 1);
    try std.testing.expect(!c.padFrame(.{ .input = .{ .guard = true } }, false).input.guard);
    _ = c.padFrame(.{}, false);
    const fresh = c.padFrame(held, false);
    try std.testing.expect(fresh.input.guard and fresh.input.attack and fresh.menu.pause);
}

test "a joystick mapping is checked once per connection and leaves a foreign pointer alone" {
    const Device = struct {
        var marker: ?*const anyopaque = null;
        var mapped: bool = false;
        var queries: usize = 0;
        fn glfwGetJoystickUserPointer(_: i32) ?*const anyopaque {
            return marker;
        }
        fn glfwSetJoystickUserPointer(_: i32, value: ?*const anyopaque) void {
            marker = value;
        }
        fn glfwJoystickIsGamepad(_: i32) c_int {
            queries += 1;
            return @intFromBool(mapped);
        }
    };
    for ([_]bool{ false, true }) |mapped| {
        Device.marker = null;
        Device.mapped = mapped;
        Device.queries = 0;
        for (0..60) |_| try std.testing.expectEqual(mapped, connectionMapped(2, Device));
        try std.testing.expectEqual(@as(usize, 1), Device.queries);
    }
    var foreign: u8 = 0;
    Device.marker = &foreign;
    try std.testing.expect(connectionMapped(2, Device));
    try std.testing.expectEqual(@as(?*const anyopaque, &foreign), Device.marker);
}

test "native motor cache belongs to the selected user even when unplug stops fail" {
    const Device = struct {
        fn gone(_: u32, _: xi.Vibration) bool {
            return false;
        }
    };
    const pad = std.mem.zeroes(xi.Gamepad);
    var c = Controls{ .previous = .{ .user = 0, .pad = pad }, .motors = .{ .left = 321 }, .write_motors = Device.gone };
    try std.testing.expect(!c.selectNative(.{ .user = 0, .pad = pad }));
    try std.testing.expect(c.motors.?.left == 321);
    try std.testing.expect(c.selectNative(.{ .user = 2, .pad = pad }));
    try std.testing.expect(c.motors == null and c.previous.?.user == 2);
}

test "a transient native disconnect recovers rumble while the fallback stays connected" {
    const Mock = struct {
        var native: ?xi.Sample = null;
        var polls: usize = 0;
        fn poll(_: ?u32) ?xi.Sample {
            polls += 1;
            return native;
        }
        fn available(slot: i32) bool {
            return slot == 2;
        }
        fn generic(_: i32) Frame {
            return .{ .input = .{ .move = sim.v(0, 0, 1) } };
        }
        fn vibrate(_: u32, _: xi.Vibration) bool {
            return false;
        }
    };
    var p = std.mem.zeroes(xi.Gamepad);
    p.buttons = @intFromEnum(bindings.attack.button);
    var c = Controls{ .previous = .{ .user = 1, .pad = p }, .write_motors = Mock.vibrate };
    Mock.native = null;
    Mock.polls = 0;
    _ = c.readPad(0.01, Mock);
    try std.testing.expect(c.generic == 2 and c.previous == null);
    Mock.native = .{ .user = 1, .pad = p };
    try std.testing.expect(c.readPad(0.12, Mock).input.move.z == 1);
    try std.testing.expectEqual(@as(usize, 1), Mock.polls);
    const recovered = c.readPad(0.65, Mock);
    try std.testing.expect(c.previous.?.user == 1 and c.generic == null and !recovered.input.attack);
    try std.testing.expectEqual(@as(usize, 2), Mock.polls);
}

test "controller-only menu and combat drive the selected XInput motors through impact and shutdown" {
    const Pad = struct {
        const user: u32 = 2;
        var connected: bool = true;
        var raw: xi.Gamepad = std.mem.zeroes(xi.Gamepad);
        var writes: usize = 0;
        var last_user: u32 = 0;
        var last: xi.Vibration = .{};

        fn poll(_: ?u32) ?xi.Sample {
            return if (connected) .{ .user = user, .pad = raw } else null;
        }
        fn available(_: i32) bool {
            return !connected;
        }
        fn generic(_: i32) Frame {
            return .{};
        }
        fn record(slot: u32, speed: xi.Vibration) bool {
            writes += 1;
            last_user = slot;
            last = speed;
            return connected and slot == user;
        }
        fn sample(c: *Controls, buttons: u16, trigger: u8) Frame {
            raw.buttons = buttons;
            raw.right_trigger = trigger;
            const pad = c.readPad(sim.tick, @This());
            return c.combine(.{}, pad);
        }
        fn expectMotors(left: u16, right: u16) !void {
            try std.testing.expectEqual(user, last_user);
            try std.testing.expectEqual(xi.Vibration{ .left = left, .right = right }, last);
        }
    };
    Pad.connected = true;
    Pad.raw = std.mem.zeroes(xi.Gamepad);
    Pad.writes = 0;
    var c = Controls{ .write_motors = Pad.record };
    var ui = @import("menu.zig").State{};
    const mouse = rl.Vector2.init(0, 0);
    const size = rl.Vector2.init(1280, 720);
    const confirm = @intFromEnum(bindings.confirm.button);
    const back = @intFromEnum(bindings.back.button);
    const up = @intFromEnum(Button.@"D-pad up");
    const down = @intFromEnum(Button.@"D-pad down");
    const right = @intFromEnum(Button.@"D-pad right");
    // Select Pixel, edit its second slider, visit Controls, then start the fight.
    for ([_]u16{ confirm, down, right, confirm, down, 0, down, right, back, down, confirm, back, up, 0, up, confirm }) |buttons| {
        const frame = Pad.sample(&c, buttons, 0);
        try std.testing.expect(!ui.update(frame.menu, true, mouse, size, sim.tick));
    }
    try std.testing.expect(ui.screen == .playing and ui.filter.preset == .pixel and ui.filter.isCustom());

    var g = sim.duel();
    g.souls = 0;
    Pad.raw.right_y = 32767;
    g.update(Pad.sample(&c, @intFromEnum(bindings.guard.button), 0).input);
    try std.testing.expectEqual(.parry, g.feedback);
    c.rumble(g.motor_low, g.motor_high);
    try Pad.expectMotors(45874, 65535);
    const peak_writes = Pad.writes;
    c.rumble(g.motor_low, g.motor_high);
    try std.testing.expectEqual(peak_writes, Pad.writes);
    g.update(Pad.sample(&c, 0, 0).input);
    c.rumble(g.motor_low, g.motor_high);
    try Pad.expectMotors(44126, 62695);

    _ = ui.update(Pad.sample(&c, @intFromEnum(bindings.pause.button), 0).menu, true, mouse, size, sim.tick);
    try std.testing.expectEqual(.paused, ui.screen);
    c.stop();
    try Pad.expectMotors(0, 0);
    _ = ui.update(Pad.sample(&c, back, 0).menu, true, mouse, size, sim.tick);
    try std.testing.expectEqual(.playing, ui.screen);
    for (0..100) |_| {
        g.update(Pad.sample(&c, 0, 255).input);
        c.rumble(g.motor_low, g.motor_high);
        if (g.feedback == .riposte) break;
    }
    try std.testing.expect(g.state == .victory and g.feedback == .riposte);
    try Pad.expectMotors(61602, 50461);

    Pad.connected = false;
    _ = c.readPad(sim.tick, Pad);
    try Pad.expectMotors(0, 0);
    const stopped = Pad.writes;
    c.rumble(g.motor_low, g.motor_high);
    try std.testing.expect(c.generic != null and Pad.writes == stopped);

    Pad.connected = true;
    _ = c.readPad(0.8, Pad);
    {
        // This is the same deferred stop the window loop installs at startup.
        defer c.stop();
        c.rumble(g.motor_low, g.motor_high);
        try Pad.expectMotors(61602, 50461);
    }
    try Pad.expectMotors(0, 0);
    for (0..60) |_| {
        g.update(Pad.sample(&c, 0, 0).input);
        c.rumble(g.motor_low, g.motor_high);
    }
    try std.testing.expectEqual(@as(f32, 0), g.motor_low);
    try std.testing.expectEqual(@as(f32, 0), g.motor_high);
    try Pad.expectMotors(0, 0);
}

test "a stick flick is spent once and only a new flick can switch after locking" {
    var c = Controls{};
    var neutral = Frame{};
    var right = Frame{ .input = .{ .aim = sim.v(1, 0, 0) } };
    c.targetFlick(&neutral, false);
    c.targetFlick(&right, false);
    c.targetFlick(&right, true);
    try std.testing.expect(right.input.flick_target == null);
    c.targetFlick(&neutral, true);
    c.targetFlick(&right, true);
    try std.testing.expect(right.input.flick_target.?.x > 0.99);
    right.input.flick_target = null;
    c.targetFlick(&right, true);
    try std.testing.expect(right.input.flick_target == null);
}

test "B launches on the first tick, holds through landing and releases without another dodge" {
    var c = Controls{};
    var g = sim.Game{ .pos = sim.zero };
    const idle = std.mem.zeroes(xi.Gamepad);
    var raw = idle;
    raw.left_x = 32767;
    raw.buttons = @intFromEnum(bindings.roll.button);
    var press = nativeFrame(raw, idle);
    c.runButton(&press, true);
    g.update(press.input);
    try std.testing.expect(press.input.roll and g.action == .roll and g.pos.x > 0.09);
    for (0..75) |_| {
        var held = Frame{ .input = .{ .move = sim.v(1, 0, 0) }, .dodge_down = true };
        c.runButton(&held, true);
        const before = g.pos;
        const running = g.action == .idle;
        g.update(held.input);
        try std.testing.expect(held.input.run and !held.input.roll);
        if (running) try std.testing.expectApproxEqAbs(@import("hero_motion.zig").sprint_speed * sim.tick, g.pos.x - before.x, 0.00001);
    }
    try std.testing.expect(g.action == .idle);
    var released = Frame{};
    c.runButton(&released, true);
    try std.testing.expect(!released.input.roll and !released.input.run);
    c.runButton(&press, false);
    var resumed = Frame{ .dodge_down = true };
    c.runButton(&resumed, true);
    try std.testing.expect(!resumed.input.roll and !resumed.input.run);
}
