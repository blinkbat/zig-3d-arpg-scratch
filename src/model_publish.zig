const std = @import("std");
const builtin = @import("builtin");

pub const Status = enum(u8) { local, publishing, pushed, commit_failed, push_failed, other_commits };
const allocator = std.heap.page_allocator;
const alias = "alias.publish-models=!sh tools/publish-models.sh";

fn run(root: std.fs.Dir) !Status {
    const cwd = try root.realpathAlloc(allocator, ".");
    defer allocator.free(cwd);
    const code = if (builtin.os.tag == .windows) win: {
        const win = std.os.windows;
        const command = try std.unicode.utf8ToUtf16LeAllocZ(allocator, "git.exe -c \"" ++ alias ++ "\" publish-models");
        defer allocator.free(command);
        const path = try std.unicode.wtf8ToWtf16LeAllocZ(allocator, cwd);
        defer allocator.free(path);
        var startup = std.mem.zeroInit(win.STARTUPINFOW, .{ .cb = @sizeOf(win.STARTUPINFOW) });
        var info: win.PROCESS_INFORMATION = undefined;
        const create_no_window = 0x08000000;
        try win.CreateProcessW(null, command.ptr, null, null, win.FALSE, create_no_window, null, path.ptr, &startup, &info);
        defer win.CloseHandle(info.hProcess);
        win.CloseHandle(info.hThread);
        try win.WaitForSingleObject(info.hProcess, win.INFINITE);
        var exit_code: u32 = undefined;
        if (win.kernel32.GetExitCodeProcess(info.hProcess, &exit_code) == 0) return error.ProcessExitUnknown;
        break :win exit_code;
    } else posix: {
        var child = std.process.Child.init(&.{ "git", "-c", alias, "publish-models" }, allocator);
        child.cwd = cwd;
        child.stdin_behavior = .Ignore;
        const term = try child.spawnAndWait();
        break :posix switch (term) {
            .Exited => |c| c,
            else => return error.ProcessExitUnknown,
        };
    };
    return switch (code) {
        0 => .pushed,
        3 => .push_failed,
        4 => .other_commits,
        else => .commit_failed,
    };
}

pub const Publisher = struct {
    thread: ?std.Thread = null,
    mutex: std.Thread.Mutex = .{},
    pending: bool = false,
    active: bool = false,
    state: std.atomic.Value(Status) = .init(.local),

    pub fn request(p: *Publisher, root: std.fs.Dir) void {
        p.mutex.lock();
        defer p.mutex.unlock();
        p.pending = true;
        p.state.store(.publishing, .release);
        if (p.active) return;
        if (p.thread) |old| old.join();
        p.thread = std.Thread.spawn(.{}, worker, .{ p, root }) catch {
            p.thread = null;
            p.state.store(.commit_failed, .release);
            return;
        };
        p.active = true;
    }

    fn worker(p: *Publisher, root: std.fs.Dir) void {
        p.mutex.lock();
        while (true) {
            p.pending = false;
            p.mutex.unlock();
            const result = run(root) catch Status.commit_failed;
            p.mutex.lock();
            if (!p.pending) {
                p.state.store(result, .release);
                p.active = false;
                p.mutex.unlock();
                return;
            }
        }
    }

    pub fn finish(p: *Publisher) void {
        if (p.thread) |thread| thread.join();
        p.thread = null;
    }
};
