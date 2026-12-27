//! Inline-detour + virtual-function-swap hooking engine.
//!
//! The inline detour needs an x86/x64 disassembler to relocate the stolen prologue, so it only
//! exists on those architectures, and never on macOS, where signed code is not patched.
//! `VTableEntrySwap` is a pure pointer swap and works everywhere `mem_protect` does.

const builtin = @import("builtin");

/// Whether the inline `Detour` is available on this target.
pub const have_detour = (builtin.cpu.arch == .x86_64 or builtin.cpu.arch == .x86) and builtin.target.os.tag != .macos;

pub const Detour = if (have_detour)
    @import("detour.zig").Detour
else
    @compileError("hook.Detour: inline detours exist only on x86/x86_64 Windows and Linux; use VTableEntrySwap");
pub const VTableEntrySwap = @import("vtable_entry_swap.zig").VTableEntrySwap;

test {
    if (have_detour) {
        _ = @import("relocate.zig");
        _ = @import("translate.zig");
        _ = @import("prologue.zig");
        _ = @import("mem_alloc/mem_alloc.zig");
        _ = @import("detour.zig");
    }
    _ = @import("mem_protect/mem_protect.zig");
    _ = @import("vtable_entry_swap.zig");
}
