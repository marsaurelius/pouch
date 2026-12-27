//! macOS arm of `lib`: loader queries over dyld's image list (`_dyld_*`), `dladdr` and
//! `_NSGetExecutablePath`. Only imported on macOS (through `lib.zig`'s `impl` switch).
//!
//! A module "handle" here is the image's Mach-O header address (its load base), which is also
//! an address the image covers, so every query that takes "any address inside the module"
//! accepts it. A `dlopen` handle is opaque on macOS and is never mistaken for one.

const std = @import("std");
const lib = @import("lib.zig");

const Error = lib.Error;

const DlInfo = extern struct {
    fname: ?[*:0]const u8,
    fbase: ?*anyopaque,
    sname: ?[*:0]const u8,
    saddr: ?*anyopaque,
};

extern "c" fn dladdr(addr: ?*const anyopaque, info: *DlInfo) c_int;
extern "c" fn dlopen(path: [*:0]const u8, mode: c_int) ?*anyopaque;
extern "c" fn dlsym(handle: ?*anyopaque, name: [*:0]const u8) ?*anyopaque;
extern "c" fn _dyld_image_count() u32;
extern "c" fn _dyld_get_image_header(index: u32) ?*const anyopaque;
extern "c" fn _dyld_get_image_name(index: u32) ?[*:0]const u8;
extern "c" fn _dyld_get_image_vmaddr_slide(index: u32) isize;
extern "c" fn _NSGetExecutablePath(buf: [*]u8, size: *u32) c_int;

const RTLD_NOW: c_int = 0x2;
const RTLD_NOLOAD: c_int = 0x10;

/// Index of the dyld image whose header is `base`, or null.
fn imageIndex(base: *const anyopaque) ?u32 {
    var i: u32 = 0;
    const n = _dyld_image_count();
    while (i < n) : (i += 1) {
        if (_dyld_get_image_header(i) == base) return i;
    }
    return null;
}

/// Load base (Mach-O header address) of the image containing `address`, or null.
fn baseOf(address: usize) ?*anyopaque {
    var info: DlInfo = undefined;
    if (dladdr(@ptrFromInt(address), &info) == 0) return null;
    return info.fbase;
}

/// The image's slide: the amount dyld shifted it from its preferred vmaddr. Add it to a
/// section's file vmaddr for the runtime address.
pub fn moduleBase(address: usize) ?usize {
    const base = baseOf(address) orelse return null;
    const i = imageIndex(base) orelse return null;
    return @bitCast(_dyld_get_image_vmaddr_slide(i));
}

pub fn moduleFileName(gpa: std.mem.Allocator, module: ?*anyopaque) Error!?[]u8 {
    if (module) |m| {
        var info: DlInfo = undefined;
        if (dladdr(m, &info) == 0) return null;
        const name = info.fname orelse return null;
        return try gpa.dupe(u8, std.mem.span(name));
    }
    var size: u32 = 0;
    _ = _NSGetExecutablePath(@ptrCast(&size), &size); // first call reports the needed size
    const buf = try gpa.alloc(u8, size + 1);
    errdefer gpa.free(buf);
    if (_NSGetExecutablePath(buf.ptr, &size) != 0) return null;
    const len = std.mem.indexOfScalar(u8, buf, 0) orelse buf.len;
    return try gpa.realloc(buf, len);
}

/// Header address of the main executable (dyld image 0).
pub fn exeHandle() ?*anyopaque {
    return @constCast(_dyld_get_image_header(0));
}

/// Header address of the first loaded image whose filename stem begins with `name`.
pub fn getModuleHandle(name: []const u8) ?*anyopaque {
    var i: u32 = 0;
    const n = _dyld_image_count();
    while (i < n) : (i += 1) {
        const path = std.mem.span(_dyld_get_image_name(i) orelse continue);
        const stem = stemOf(path);
        if (std.mem.startsWith(u8, stem, name)) return @constCast(_dyld_get_image_header(i));
    }
    return null;
}

/// Filename stem of a dylib path: `libsteam_api.dylib` -> `libsteam_api`.
pub fn stemOf(path: []const u8) []const u8 {
    const base = if (std.mem.lastIndexOfScalar(u8, path, '/')) |s| path[s + 1 ..] else path;
    const dot = std.mem.lastIndexOfScalar(u8, base, '.') orelse return base;
    return if (dot == 0) base else base[0..dot];
}

/// Runtime address of export `name` in the loaded image covering `module`: recover the image's
/// path, then `dlopen(NOLOAD)` + `dlsym`, which never maps anything new.
pub fn getExport(module: *anyopaque, name: [*:0]const u8) ?*anyopaque {
    var info: DlInfo = undefined;
    if (dladdr(module, &info) == 0) return null;
    const path = info.fname orelse return null;
    const handle = dlopen(path, RTLD_NOW | RTLD_NOLOAD) orelse return null;
    return dlsym(handle, name);
}

test "stemOf strips directory and extension" {
    try std.testing.expectEqualStrings("libsteam_api", stemOf("/a/b/libsteam_api.dylib"));
    try std.testing.expectEqualStrings("steamclient", stemOf("steamclient.dylib"));
    try std.testing.expectEqualStrings("noext", stemOf("/x/noext"));
}

test "moduleFileName resolves the running executable and a covered address" {
    const gpa = std.testing.allocator;
    const exe = (try moduleFileName(gpa, null)).?;
    defer gpa.free(exe);
    try std.testing.expect(std.fs.path.isAbsolute(exe));

    const here = (try moduleFileName(gpa, @ptrCast(@constCast(&stemOf)))).?;
    defer gpa.free(here);
    try std.testing.expect(here.len > 0);
}

test "getModuleHandle finds libSystem and getExport resolves a libc symbol" {
    const h = getModuleHandle("libSystem") orelse return error.SkipZigTest;
    try std.testing.expect(getExport(h, "getpid") != null);
}
