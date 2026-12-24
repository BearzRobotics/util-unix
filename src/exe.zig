// SPDX-License-Identifier: GPL-3.0-or-later
//! Individual-executable entry point: one binary per command. The command is
//! fixed at build time through the `build_options.command` option.

const std = @import("std");
const builtin = @import("builtin");
const options = @import("build_options");
const cli = @import("cli.zig");
const sys = @import("util_unix").sys;
const commands = @import("commands.zig");

// Release builds drop the stack-trace machinery (about 6 KB per binary) and
// keep the panic message; Debug builds keep the full std behaviour, except
// that the shell has no crash handler: sent SIGSEGV, SIGBUS, SIGILL or SIGFPE
// (`kill -s SEGV $$`) it dies by that signal, as dash does.
pub const std_options: std.Options = .{
    .enable_segfault_handler = builtin.mode == .debug and std.debug.have_segfault_handling_support and !std.mem.eql(u8, options.command, "sh"),
    .signal_stack_size = if (builtin.mode == .debug) 1 << 18 else null,
    .allow_stack_tracing = builtin.mode == .debug,
};
pub const panic = if (builtin.mode == .debug) std.debug.FullPanic(std.debug.defaultPanic) else std.debug.simple_panic;

pub fn main(init: std.process.Init) !u8 {
    sys.restoreInheritedSignals(init.io);
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    cli.setLocale(init.environ_map);
    return commands.get(options.command)(.{
        .name = options.command,
        .invoked = if (args.len > 0) std.fs.path.basename(args[0]) else "",
        .args = args[1..],
        .io = init.io,
        .gpa = init.gpa,
        .environ = init.environ_map,
    });
}
