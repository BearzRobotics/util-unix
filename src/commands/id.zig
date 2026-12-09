// SPDX-License-Identifier: GPL-3.0-or-later
//! id: thin wrapper over `util_unix.identity`.
//!
//! Names come from the user database of `userdb.zig` (decision 0012). SELinux
//! contexts are read from the kernel on a SELinux system; elsewhere -Z
//! refuses, as GNU does.
//! References: POSIX.1-2024 id; GNU coreutils 9.7 "id invocation".

const std = @import("std");
const Io = std.Io;
const uu = @import("util_unix");
const cli = @import("../cli.zig");
const shared = @import("../identity_cli.zig");

const Option = enum { context, group, groups, name, real, user, zero, json, help, version };
const long_options = [_]cli.Long(Option){
    .{ .name = "context", .tag = .context },
    .{ .name = "group", .tag = .group },
    .{ .name = "groups", .tag = .groups },
    .{ .name = "name", .tag = .name },
    .{ .name = "real", .tag = .real },
    .{ .name = "user", .tag = .user },
    .{ .name = "zero", .tag = .zero },
    .{ .name = "json", .tag = .json },
    .{ .name = "help", .tag = .help },
    .{ .name = "version", .tag = .version },
};

pub fn main(ctx: cli.Context) u8 {
    var user = false;
    var group = false;
    var groups = false;
    var names = false;
    var real = false;
    var zero = false;
    var context = false;
    var as_json = false;
    var users: std.ArrayList([]const u8) = .empty;
    defer users.deinit(ctx.gpa);
    var only_operands = false;
    var i: usize = 0;
    while (i < ctx.args.len) : (i += 1) {
        const a: []const u8 = ctx.args[i];
        if (only_operands or a.len < 2 or a[0] != '-') {
            if (cli.posixlyCorrect(ctx)) only_operands = true;
            users.append(ctx.gpa, a) catch return cli.oom(ctx, 1);
            continue;
        }
        if (std.mem.eql(u8, a, "--")) {
            only_operands = true;
            continue;
        }
        if (a[1] == '-') {
            const result = cli.longOption(Option, &long_options, ctx.args, &i);
            const option = switch (result) {
                .option => |o| o,
                else => {
                    cli.badLongOption(ctx, a, &long_options, result);
                    return 1;
                },
            };
            switch (option.tag) {
                .context => context = true,
                .group => group = true,
                .groups => groups = true,
                .name => names = true,
                .real => real = true,
                .user => user = true,
                .zero => zero = true,
                .json => as_json = true,
                .help => return if (cli.writeStdout(ctx, help_text)) 0 else 1,
                .version => return if (cli.printVersion(ctx)) 0 else 1,
            }
            continue;
        }
        for (a[1..]) |c| switch (c) {
            'a' => {},
            'Z' => context = true,
            'g' => group = true,
            'G' => groups = true,
            'n' => names = true,
            'r' => real = true,
            'u' => user = true,
            'z' => zero = true,
            else => {
                cli.invalidShort(ctx, c);
                return 1;
            },
        };
    }

    if (context and !uu.selinux.enabled(ctx.io, ctx.gpa)) {
        cli.warn(ctx, "--context (-Z) works only on an SELinux-enabled kernel", .{});
        return 1;
    }
    if (context and users.items.len > 0) {
        cli.warn(ctx, "cannot print security context when user specified", .{});
        return 1;
    }
    const only_one = @as(u8, @intFromBool(user)) + @intFromBool(group) + @intFromBool(groups);
    if (only_one + @intFromBool(context) > 1) {
        cli.warn(ctx, "cannot print \"only\" of more than one choice", .{});
        return 1;
    }
    if (only_one == 0 and !context and (names or real)) {
        cli.warn(ctx, "printing only names or real IDs requires -u, -g, or -G", .{});
        return 1;
    }
    if (only_one == 0 and !context and zero) {
        cli.warn(ctx, "option --zero not permitted in default format", .{});
        return 1;
    }
    if (as_json and (only_one != 0 or names or real or zero or context)) {
        cli.warn(ctx, "option --json cannot be combined with -u, -g, -G, -n, -r, -z or -Z", .{});
        return 1;
    }
    // The process's own context is also part of the default description.
    var current: ?[]u8 = null;
    defer if (current) |c| ctx.gpa.free(c);
    if (context or (only_one == 0 and users.items.len == 0 and !as_json and !cli.posixlyCorrect(ctx) and uu.selinux.enabled(ctx.io, ctx.gpa))) {
        current = uu.selinux.currentContext(ctx.io, ctx.gpa);
    }
    if (context) {
        const text = current orelse {
            cli.warn(ctx, "can't get process context", .{});
            return 1;
        };
        var cbuf: [256]u8 = undefined;
        var out = Io.File.stdout().writerStreaming(ctx.io, &cbuf);
        out.interface.print("{s}{c}", .{ text, @as(u8, if (zero) 0 else '\n') }) catch return cli.outputFailed(ctx, &out, 1);
        out.interface.flush() catch return cli.outputFailed(ctx, &out, 1);
        return 0;
    }

    var db = uu.userdb.Db.load(ctx.io, ctx.gpa, .{}) catch |e| {
        cli.warn(ctx, "cannot read the user and group databases: {s}", .{cli.errText(e)});
        return 1;
    };
    defer db.deinit();
    var buf: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(ctx.io, &buf);
    const w = &stdout.interface;
    const opts: uu.identity.Options = .{
        .which = if (user) .user else if (group) .group else if (groups) .groups else .default,
        .names = names,
        .real = real,
        .zero = zero,
        .unnamed = shared.unnamedWarning(&ctx),
        .context = current,
    };

    var status: u8 = 0;
    if (users.items.len == 0) {
        const me = uu.proc.identity() catch {
            cli.warn(ctx, "cannot get the ids of the process: not supported on this system", .{});
            return 1;
        };
        const sup = uu.proc.supplementaryGroups(ctx.gpa) catch {
            cli.warn(ctx, "cannot get the supplementary groups of the process", .{});
            return 1;
        };
        defer ctx.gpa.free(sup);
        const ids: uu.identity.Ids = .{ .uid = me.uid, .euid = me.euid, .gid = me.gid, .egid = me.egid, .groups = sup };
        if (as_json) {
            uu.identity.writeJson(w, &db, ids) catch return cli.outputFailed(ctx, &stdout, 1);
        } else if (!(uu.identity.write(w, &db, opts, ids) catch return cli.outputFailed(ctx, &stdout, 1))) status = 1;
    } else for (users.items) |name| {
        const pw = uu.identity.findUser(&db, name) orelse {
            w.flush() catch {};
            cli.warn(ctx, "{f}: no such user", .{cli.quoteC(name)});
            status = 1;
            continue;
        };
        const ids = uu.identity.idsOfUser(&db, pw) catch return cli.outputFailed(ctx, &stdout, 1);
        defer ctx.gpa.free(ids.groups);
        if (as_json) {
            uu.identity.writeJson(w, &db, ids) catch return cli.outputFailed(ctx, &stdout, 1);
        } else if (!(uu.identity.write(w, &db, opts, ids) catch return cli.outputFailed(ctx, &stdout, 1))) status = 1;
        // with -Gz an empty entry ends each user's list, as in GNU
        if (opts.which == .groups and opts.zero and users.items.len > 1 and !as_json) w.writeByte(0) catch return cli.outputFailed(ctx, &stdout, 1);
    }
    w.flush() catch return cli.outputFailed(ctx, &stdout, 1);
    return status;
}

const help_text = "Usage: id [OPTION]... [USER]...\n" ++
    "Print user and group information for each specified USER,\n" ++
    "or (when USER omitted) for the current process.\n\n" ++
    "  -a             ignore, for compatibility with other versions\n" ++
    "  -Z, --context  print only the security context of the process\n" ++
    "  -g, --group    print only the effective group ID\n" ++
    "  -G, --groups   print all group IDs\n" ++
    "  -n, --name     print a name instead of a number, for -u,-g,-G\n" ++
    "  -r, --real     print the real ID instead of the effective ID, with -u,-g,-G\n" ++
    "  -u, --user     print only the effective user ID\n" ++
    "  -z, --zero     delimit entries with NUL characters, not whitespace;\n" ++
    "                   not permitted in default format\n" ++
    "      --json        print the result as JSON (not in GNU)\n" ++
    "      --help        display this help and exit\n" ++
    "      --version     output version information and exit\n\n" ++
    "Without any OPTION, print some useful set of identified information.\n";
