// SPDX-License-Identifier: GPL-3.0-or-later
//! runcon: thin wrapper over `util_unix.selinux`.
//!
//! References: GNU coreutils 9.7 "runcon invocation"; proc_pid_attr(5). Exit
//! status 125 when runcon itself fails, 126 when the command is found but cannot
//! be run, 127 when it cannot be found; otherwise the command's own status
//! (runcon replaces itself with the command).
//!
//! What was verified: the argument handling and every message up to and
//! including "may be used only on a SELinux kernel" (test/test_runcon.sh), and
//! printing the current context. The host used for development has no SELinux
//! policy, so the transition itself (writing /proc/self/attr/exec and running
//! the command) is written from proc_pid_attr(5) and has not been run against a
//! policy; its messages are not compared with GNU's. The same holds for
//! `-c/--compute`, which asks the policy through selinuxfs.

const std = @import("std");
const Io = std.Io;
const uu = @import("util_unix");
const sel = uu.selinux;
const cli = @import("../cli.zig");

const Option = enum { compute, type, user, role, range, help, version };
const long_options = [_]cli.Long(Option){
    .{ .name = "compute", .tag = .compute },
    .{ .name = "type", .tag = .type, .value = true },
    .{ .name = "user", .tag = .user, .value = true },
    .{ .name = "role", .tag = .role, .value = true },
    .{ .name = "range", .tag = .range, .value = true },
    .{ .name = "help", .tag = .help },
    .{ .name = "version", .tag = .version },
};

/// Take a part of the context, which GNU lets be given once.
fn once(ctx: cli.Context, slot: *?[]const u8, value: []const u8, what: []const u8) bool {
    if (slot.* != null) {
        cli.warn(ctx, "multiple {s}", .{what});
        return false;
    }
    slot.* = value;
    return true;
}

pub fn main(ctx: cli.Context) u8 {
    var compute = false;
    var comps: sel.Components = .{};

    var i: usize = 0;
    // getopt "+": option parsing stops at the first operand.
    while (i < ctx.args.len) : (i += 1) {
        const a: []const u8 = ctx.args[i];
        if (a.len < 2 or a[0] != '-') break;
        if (std.mem.eql(u8, a, "--")) {
            i += 1;
            break;
        }
        if (a[1] == '-') {
            const result = cli.longOption(Option, &long_options, ctx.args, &i);
            const option = switch (result) {
                .option => |o| o,
                else => {
                    cli.badLongOption(ctx, a, &long_options, result);
                    return 125;
                },
            };
            switch (option.tag) {
                .compute => compute = true,
                .type => if (!once(ctx, &comps.type, option.value.?, "types")) return 125,
                .user => if (!once(ctx, &comps.user, option.value.?, "users")) return 125,
                .role => if (!once(ctx, &comps.role, option.value.?, "roles")) return 125,
                .range => if (!once(ctx, &comps.range, option.value.?, "levelranges")) return 125,
                .help => return if (cli.writeStdout(ctx, help_text)) 0 else 125,
                .version => return if (cli.printVersion(ctx)) 0 else 125,
            }
            continue;
        }
        var j: usize = 1;
        while (j < a.len) : (j += 1) {
            const c = a[j];
            switch (c) {
                'c' => compute = true,
                'r', 't', 'u', 'l' => {
                    const value: []const u8 = if (j + 1 < a.len) a[j + 1 ..] else blk: {
                        i += 1;
                        if (i >= ctx.args.len) {
                            cli.warn(ctx, "option requires an argument -- '{c}'\nTry '{s} --help' for more information.", .{ c, ctx.name });
                            return 125;
                        }
                        break :blk ctx.args[i];
                    };
                    const first = switch (c) {
                        'r' => once(ctx, &comps.role, value, "roles"),
                        't' => once(ctx, &comps.type, value, "types"),
                        'u' => once(ctx, &comps.user, value, "users"),
                        else => once(ctx, &comps.range, value, "levelranges"),
                    };
                    if (!first) return 125;
                    j = a.len;
                },
                else => {
                    cli.invalidShort(ctx, c);
                    return 125;
                },
            }
        }
    }
    const operands = ctx.args[i..];

    if (operands.len == 0) {
        // Neither context nor command: show the current context.
        const cur = sel.currentContextRaw(ctx.io, ctx.gpa) orelse {
            cli.warn(ctx, "failed to get current context: No such file or directory", .{});
            return 125;
        };
        defer ctx.gpa.free(cur);
        var buf: [4200]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "{s}\n", .{cur}) catch return 125;
        return if (cli.writeStdout(ctx, line)) 0 else 125;
    }

    var rest: []const [:0]const u8 = operands;
    var given: ?[]const u8 = null;
    if (!compute and !comps.any()) {
        given = rest[0];
        rest = rest[1..];
    }
    if (rest.len == 0) {
        cli.warn(ctx, "no command specified\nTry '{s} --help' for more information.", .{ctx.name});
        return 125;
    }

    if (!sel.enabled(ctx.io, ctx.gpa)) {
        cli.warn(ctx, "{s} may be used only on a SELinux kernel", .{ctx.name});
        return 125;
    }
    var built: ?[]u8 = null;
    defer if (built) |b| ctx.gpa.free(b);
    const context: []const u8 = given orelse blk: {
        var cur = sel.currentContext(ctx.io, ctx.gpa) orelse {
            cli.warn(ctx, "failed to get current context: No such file or directory", .{});
            return 125;
        };
        defer ctx.gpa.free(cur);
        if (compute) {
            // Start from what the policy would give the command's file.
            const file = sel.getFileContext(ctx.gpa, rest[0], true) catch |e| {
                const why = if (e == error.OutOfMemory) "memory exhausted" else sel.describe(@errorCast(e));
                cli.warn(ctx, "failed to get security context of {f}: {s}", .{ cli.quoteaf(rest[0]), why });
                return 125;
            };
            defer ctx.gpa.free(file);
            const next = sel.computeProcessContext(ctx.io, ctx.gpa, cur, std.mem.sliceTo(file, 0)) catch |e| {
                cli.warn(ctx, "failed to compute a new context: {s}", .{switch (e) {
                    error.InvalidArgument => "Invalid argument",
                    error.AccessDenied => "Permission denied",
                    error.Unsupported => "Operation not supported",
                    error.OutOfMemory => "memory exhausted",
                    error.Unexpected => "Unknown error",
                }});
                return 125;
            };
            ctx.gpa.free(cur);
            cur = next;
        }
        var diag: sel.Edit = .{};
        built = sel.edit(ctx.gpa, cur, comps, &diag) catch |e| {
            switch (e) {
                error.BadContext => cli.warn(ctx, "failed to create security context: {f}", .{cli.quoteC(cur)}),
                error.BadComponent => cli.warn(ctx, "failed to set {s} security context component", .{@tagName(diag.bad.?)}),
                error.OutOfMemory => cli.warn(ctx, "memory exhausted", .{}),
            }
            return 125;
        };
        break :blk built.?;
    };

    sel.setExecContext(ctx.io, context) catch |e| {
        const why: []const u8 = switch (e) {
            error.InvalidArgument => "Invalid argument",
            error.AccessDenied => "Permission denied",
            error.Unsupported => "Operation not supported",
            error.Unexpected => "Unknown error",
        };
        cli.warn(ctx, "unable to set security context {f}: {s}", .{ cli.quoteC(context), why });
        return 125;
    };

    const argv = ctx.gpa.alloc([]const u8, rest.len) catch return cli.oom(ctx, 125);
    defer ctx.gpa.free(argv);
    for (rest, 0..) |r, k| argv[k] = r;
    // With -c the command is the file whose context was looked at, so PATH
    // is not searched (as GNU).
    var direct: ?[]u8 = null;
    defer if (direct) |d| ctx.gpa.free(d);
    if (compute and std.mem.indexOfScalar(u8, argv[0], '/') == null) {
        direct = std.fmt.allocPrint(ctx.gpa, "./{s}", .{argv[0]}) catch return cli.oom(ctx, 125);
        argv[0] = direct.?;
    }
    const err = std.process.replace(ctx.io, .{ .argv = argv, .exe = .detect, .environ_map = ctx.environ });
    // replace() returns only on failure.
    cli.warn(ctx, "{f}: {s}", .{ cli.quoteC(rest[0]), cli.errText(err) });
    return if (err == error.FileNotFound) 127 else 126;
}

const help_text = @embedFile("runcon_help.txt");
