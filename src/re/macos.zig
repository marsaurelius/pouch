//! macOS arm of `re`: not implemented. Mach-O carries function starts in `LC_FUNCTION_STARTS`
//! and `__unwind_info`, which this does not parse yet, so every probe reports `Unsupported`
//! (loudly, never a null a caller could misread as "address not found").

const std = @import("std");
const re = @import("re.zig");

pub const UnwindCache = struct {
    pub fn init(gpa: std.mem.Allocator) UnwindCache {
        _ = gpa;
        return .{};
    }

    pub fn deinit(self: *UnwindCache) void {
        _ = self;
    }

    pub fn getFunctionStart(self: *UnwindCache, address: usize) re.Error!?usize {
        _ = self;
        _ = address;
        return error.Unsupported;
    }
};
