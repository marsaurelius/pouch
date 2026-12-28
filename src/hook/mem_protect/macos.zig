//! macOS arm of `hook/mem_protect`: Mach VM calls. `mach_vm_region` reports a page's current
//! protection (unlike POSIX), and `mach_vm_protect` with `VM_PROT_COPY` makes a copy-on-write
//! private page writable even when it is file-backed and read-only (`__DATA_CONST`).
//!
//! Only data is patchable. A page that is executable is refused: Apple Silicon forbids a
//! writable+executable mapping outside a MAP_JIT region, and patching code is not something
//! the vtable swap needs.

const std = @import("std");
const mem_protect = @import("mem_protect.zig");

const Error = mem_protect.Error;

const kern_return_t = c_int;
const mach_port_t = c_uint;
const vm_prot_t = c_int;

const VM_PROT_READ: vm_prot_t = 1;
const VM_PROT_WRITE: vm_prot_t = 2;
const VM_PROT_EXECUTE: vm_prot_t = 4;
const VM_PROT_COPY: vm_prot_t = 0x10;
const VM_REGION_BASIC_INFO_64: c_int = 9;

/// `vm_region_basic_info_data_64_t` (packed to 4-byte alignment in the Mach headers).
const RegionBasicInfo = extern struct {
    protection: vm_prot_t,
    max_protection: vm_prot_t,
    inheritance: c_uint,
    shared: c_uint,
    reserved: c_uint,
    offset: u64 align(4),
    behavior: c_int,
    user_wired_count: u16,
};
const region_info_count: c_uint = @sizeOf(RegionBasicInfo) / @sizeOf(c_int);

// zlinter-disable-next-line no_global_vars - libSystem exports the task port as a global
extern "c" var mach_task_self_: mach_port_t;
extern "c" fn mach_vm_region(task: mach_port_t, address: *u64, size: *u64, flavor: c_int, info: *RegionBasicInfo, count: *c_uint, object_name: *mach_port_t) kern_return_t;
extern "c" fn mach_vm_protect(task: mach_port_t, address: u64, size: u64, set_maximum: c_int, new_protection: vm_prot_t) kern_return_t;
extern "c" fn sys_icache_invalidate(start: ?*anyopaque, len: usize) void;

/// The protection of the page(s) patched, so `restore` can put it back.
pub const Saved = struct {
    start: usize,
    len: usize,
    prot: vm_prot_t,
};

const Region = struct { start: u64, size: u64, prot: vm_prot_t };

fn regionOf(addr: usize) ?Region {
    var address: u64 = addr;
    var size: u64 = 0;
    var info: RegionBasicInfo = undefined;
    var count: c_uint = region_info_count;
    var object: mach_port_t = 0;
    if (mach_vm_region(mach_task_self_, &address, &size, VM_REGION_BASIC_INFO_64, &info, &count, &object) != 0) return null;
    // `mach_vm_region` returns the region at or *after* addr; require that it contains it.
    if (address > addr) return null;
    return .{ .start = address, .size = size, .prot = info.protection };
}

pub fn makeWritable(addr: usize, len: usize) Error!Saved {
    const page = std.heap.pageSize();
    const start = std.mem.alignBackward(usize, addr, page);
    const end = std.mem.alignForward(usize, addr + len, page);

    // Every page in the range must be mapped and non-executable; remember the first page's
    // protection (a patch of a few bytes spans one or two pages of the same mapping).
    var p = start;
    var first: ?vm_prot_t = null;
    while (p < end) {
        const r = regionOf(p) orelse return error.ProtectionFailed;
        if (r.prot & VM_PROT_EXECUTE != 0) return error.ProtectionFailed;
        if (first == null) first = r.prot;
        p = @intCast(r.start + r.size);
    }
    const original = first orelse return error.ProtectionFailed;

    if (mach_vm_protect(mach_task_self_, start, end - start, 0, original | VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != 0) {
        return error.ProtectionFailed;
    }
    return .{ .start = start, .len = end - start, .prot = original };
}

pub fn restore(addr: usize, len: usize, saved: Saved) Error!void {
    _ = addr;
    _ = len;
    if (mach_vm_protect(mach_task_self_, saved.start, saved.len, 0, saved.prot) != 0) return error.ProtectionFailed;
}

pub fn readableExtent(addr: usize, max: usize) usize {
    const r = regionOf(addr) orelse return 0;
    if (r.prot & VM_PROT_READ == 0) return 0;
    const end: usize = @intCast(r.start + r.size);
    return @min(max, end - addr);
}

pub fn flushIcache(addr: usize, len: usize) void {
    sys_icache_invalidate(@ptrFromInt(addr), len);
}
