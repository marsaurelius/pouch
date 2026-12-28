//! macOS arm of `lib_events`: observe image loads through dyld's add-image callback.
//!
//! `_dyld_register_func_for_add_image` calls back for every image that is *already* mapped as
//! soon as it is registered, then for every later load, so one registration covers both the
//! enumeration and the notification. dyld cannot unregister a callback, so the callback is
//! installed once for the process and fans out to whichever listeners are currently active.
//!
//! Registration is assumed single-threaded (the engine's consumer pattern).

const std = @import("std");
const events = @import("lib_events.zig");

const Listener = events.Listener;
const Error = events.Error;

const max_listeners = 32;

extern "c" fn _dyld_register_func_for_add_image(func: *const fn (header: ?*const anyopaque, slide: isize) callconv(.c) void) void;
extern "c" fn _dyld_image_count() u32;
extern "c" fn _dyld_get_image_header(index: u32) ?*const anyopaque;
extern "c" fn _dyld_get_image_name(index: u32) ?[*:0]const u8;

const State = struct {
    listeners: [max_listeners]*Listener = undefined,
    count: usize = 0,
    callback_installed: bool = false,
    /// Reentrancy guard: dispatching a callback may itself load an image.
    dispatching: bool = false,
};
// zlinter-disable-next-line no_global_vars - dyld's add-image callback cannot carry a context
var state: State = .{};

fn onAddImage(header: ?*const anyopaque, slide: isize) callconv(.c) void {
    _ = slide;
    if (state.dispatching) return;
    const h = header orelse return;
    const path = pathOf(h) orelse return;
    state.dispatching = true;
    defer state.dispatching = false;
    for (state.listeners[0..state.count]) |listener| listener.dispatch(@constCast(h), path);
}

fn pathOf(header: *const anyopaque) ?[]const u8 {
    var i: u32 = 0;
    const n = _dyld_image_count();
    while (i < n) : (i += 1) {
        if (_dyld_get_image_header(i) == header) {
            const name = _dyld_get_image_name(i) orelse return null;
            return std.mem.span(name);
        }
    }
    return null;
}

pub fn register(listener: *Listener) Error!void {
    if (state.count == max_listeners) return error.RegistrationFailed;
    state.listeners[state.count] = listener;
    state.count += 1;
    if (!state.callback_installed) {
        state.callback_installed = true;
        // Fires immediately for every already-mapped image, which dispatches them to `listener`.
        _dyld_register_func_for_add_image(&onAddImage);
        return;
    }
    // The callback is already installed, so only a manual pass reaches already-mapped images.
    if (state.dispatching) return;
    state.dispatching = true;
    defer state.dispatching = false;
    var i: u32 = 0;
    const n = _dyld_image_count();
    while (i < n) : (i += 1) {
        const name = _dyld_get_image_name(i) orelse continue;
        listener.dispatch(@constCast(_dyld_get_image_header(i)), std.mem.span(name));
    }
}

pub fn unregister(listener: *Listener) void {
    var i: usize = 0;
    while (i < state.count) : (i += 1) {
        if (state.listeners[i] == listener) {
            state.listeners[i] = state.listeners[state.count - 1];
            state.count -= 1;
            return;
        }
    }
}

test "an already-mapped image is dispatched on registration" {
    const gpa = std.testing.allocator;
    var ctx = events.CountCtx{ .remove_after = 999 };
    const l = try Listener.init(gpa, &.{.{ .name = "libSystem.B", .callback = events.CountCtx.cb, .context = &ctx }});
    defer l.deinit();
    try std.testing.expect(ctx.hits >= 1);
}
