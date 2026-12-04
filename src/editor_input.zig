const std = @import("std");
const rl = @import("raylib");
const controls = @import("controls.zig");

// One frame of mouse and keyboard, sampled by the caller so the editor's rules stay testable.
pub const Input = struct {
    camera: rl.Camera3D,
    filter: @import("retro.zig").Settings = .{},
    ray: rl.Ray,
    mouse: rl.Vector2 = .{ .x = 0, .y = 0 },
    mouse_delta: rl.Vector2 = .{ .x = 0, .y = 0 },
    over_ui: bool = false,
    pressed: bool = false,
    down: bool = false,
    released: bool = false,
    look: bool = false,
    look_pressed: bool = false,
    look_released: bool = false,
    wheel: f32 = 0,
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    pan: rl.Vector2 = .{ .x = 0, .y = 0 },
    delete: bool = false,
    duplicate: bool = false,
    copy: bool = false,
    paste: bool = false,
    reroll: bool = false,
    undo: bool = false,
    redo: bool = false,
    save: bool = false,
    focus: bool = false,
    escape: bool = false,
    enter: bool = false,
    backspace: bool = false,
    typed: std.BoundedArray(u8, typed_capacity) = .{},
    playtest: bool = false,
    preview: bool = false,
    isolate: bool = false,
    dt: f32 = 0,

    const typed_capacity = 16;

    fn sampleTyped() std.BoundedArray(u8, typed_capacity) {
        var typed = std.BoundedArray(u8, typed_capacity){};
        var key = rl.getCharPressed();
        while (key > 0) : (key = rl.getCharPressed()) {
            if (key < 128) typed.append(@intCast(key)) catch {};
        }
        return typed;
    }

    pub fn sample(camera: rl.Camera3D, filter: @import("retro.zig").Settings, over_ui: bool, arrows_taken: bool, dt: f32) Input {
        const mouse = rl.getMousePosition();
        const size = @import("render_target.zig").windowPixels();
        const ctrl = rl.isKeyDown(.left_control) or rl.isKeyDown(.right_control);
        const shift = rl.isKeyDown(.left_shift) or rl.isKeyDown(.right_shift);
        const dirs = controls.direction_keys;
        const first: usize = if (arrows_taken) 1 else 0;
        return .{
            .camera = camera,
            .filter = filter,
            .ray = rl.getScreenToWorldRay(filter.curvePointer(mouse, size.x, size.y), camera),
            .mouse = mouse,
            .mouse_delta = rl.getMouseDelta(),
            .over_ui = over_ui,
            .pressed = rl.isMouseButtonPressed(.left),
            .down = rl.isMouseButtonDown(.left),
            .released = rl.isMouseButtonReleased(.left),
            .look = rl.isMouseButtonDown(.right),
            .look_pressed = rl.isMouseButtonPressed(.right),
            .look_released = rl.isMouseButtonReleased(.right),
            .wheel = rl.getMouseWheelMove(),
            .shift = shift,
            .ctrl = ctrl,
            .alt = rl.isKeyDown(.left_alt) or rl.isKeyDown(.right_alt),
            .pan = if (ctrl) .{ .x = 0, .y = 0 } else .{
                .x = controls.keyAxis(dirs.right[first..], dirs.left[first..]),
                .y = controls.keyAxis(dirs.up[first..], dirs.down[first..]),
            },
            .delete = keys.delete.pressed(ctrl),
            .duplicate = keys.duplicate.pressed(ctrl),
            .copy = keys.copy.pressed(ctrl),
            .paste = keys.paste.pressed(ctrl),
            .reroll = keys.reroll.pressed(ctrl),
            .undo = keys.undo.pressed(ctrl) and !shift,
            .redo = keys.redo.pressed(ctrl) or (shift and keys.undo.pressed(ctrl)),
            .save = keys.save.pressed(ctrl),
            .focus = keys.focus.pressed(ctrl),
            .escape = rl.isKeyPressed(.escape),
            .enter = rl.isKeyPressed(.enter),
            .backspace = rl.isKeyPressed(.backspace),
            .typed = sampleTyped(),
            .playtest = keys.playtest.pressed(ctrl),
            .preview = keys.preview.pressed(ctrl),
            .isolate = keys.isolate.pressed(ctrl),
            .dt = dt,
        };
    }
};

pub const Chord = struct {
    key: rl.KeyboardKey,
    // Null: with or without Ctrl.
    ctrl: ?bool = false,

    fn pressed(c: Chord, ctrl: bool) bool {
        return (c.ctrl == null or c.ctrl.? == ctrl) and rl.isKeyPressed(c.key);
    }

    pub fn keyName(comptime c: Chord) [:0]const u8 {
        return comptime switch (c.key) {
            .delete => "Del",
            else => blk: {
                const tag = @tagName(c.key);
                var upper: [tag.len:0]u8 = undefined;
                for (tag, 0..) |ch, i| upper[i] = std.ascii.toUpper(ch);
                const final = upper;
                break :blk &final;
            },
        };
    }

    pub fn hint(comptime c: Chord) [:0]const u8 {
        return comptime (if (c.ctrl == true) "Ctrl+" else "") ++ c.keyName();
    }
};

pub const keys = struct {
    pub const delete = Chord{ .key = .delete, .ctrl = null };
    pub const copy = Chord{ .key = .c, .ctrl = true };
    pub const paste = Chord{ .key = .v, .ctrl = true };
    pub const duplicate = Chord{ .key = .d, .ctrl = true };
    pub const reroll = Chord{ .key = .r };
    pub const undo = Chord{ .key = .z, .ctrl = true };
    pub const redo = Chord{ .key = .y, .ctrl = true };
    pub const save = Chord{ .key = .s, .ctrl = true };
    pub const focus = Chord{ .key = .f };
    pub const playtest = Chord{ .key = .f5, .ctrl = null };
    pub const preview = Chord{ .key = .p };
    pub const isolate = Chord{ .key = .i };
};
