const std = @import("std");
const builtin = @import("builtin");

pub const Gamepad = extern struct {
    buttons: u16,
    left_trigger: u8,
    right_trigger: u8,
    left_x: i16,
    left_y: i16,
    right_x: i16,
    right_y: i16,
};

pub const Sample = struct { user: u32, pad: Gamepad };
pub const Vibration = extern struct { left: u16 = 0, right: u16 = 0 };

const State = extern struct { packet: u32, pad: Gamepad };
const WINAPI = std.os.windows.WINAPI;
const GetState = *const fn (user: u32, state: *State) callconv(WINAPI) u32;
const SetState = *const fn (user: u32, vibration: *Vibration) callconv(WINAPI) u32;
const Api = struct { get: GetState, set: SetState };

var resolved = false;
var api: ?Api = null;

fn resolve() ?Api {
    if (builtin.os.tag != .windows) return null;
    if (resolved) return api;
    resolved = true;
    const windows = std.os.windows;
    for ([_][:0]const u16{
        std.unicode.utf8ToUtf16LeStringLiteral("xinput1_4.dll"),
        std.unicode.utf8ToUtf16LeStringLiteral("xinput1_3.dll"),
        std.unicode.utf8ToUtf16LeStringLiteral("xinput9_1_0.dll"),
    }) |name| {
        const lib = windows.LoadLibraryExW(name, .load_library_search_system32) catch continue;
        const get = windows.kernel32.GetProcAddress(lib, "XInputGetState");
        const set = windows.kernel32.GetProcAddress(lib, "XInputSetState");
        if (get != null and set != null) {
            // Keep the system DLL loaded while either function pointer is in use.
            api = .{ .get = @ptrCast(get.?), .set = @ptrCast(set.?) };
            break;
        }
        _ = windows.kernel32.FreeLibrary(lib);
    }
    return api;
}

fn read(get: GetState, user: u32) ?Sample {
    var state: State = undefined;
    if (get(user, &state) != 0) return null;
    return .{ .user = user, .pad = state.pad };
}

pub fn poll(preferred: ?u32) ?Sample {
    const driver = resolve() orelse return null;
    if (preferred) |user| if (read(driver.get, user)) |sample| return sample;
    for (0..4) |slot| {
        const user: u32 = @intCast(slot);
        if (preferred == user) continue;
        if (read(driver.get, user)) |sample| return sample;
    }
    return null;
}

pub fn vibrate(user: u32, value: Vibration) bool {
    const driver = resolve() orelse return false;
    var vibration = value;
    return driver.set(user, &vibration) == 0;
}
