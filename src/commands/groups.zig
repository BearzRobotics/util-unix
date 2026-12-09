// SPDX-License-Identifier: GPL-3.0-or-later
//! groups: thin wrapper over `util_unix.identity`.
//!
//! Same data as `id -Gn`; with user names each line is prefixed by `NAME : `.
//! Reference: GNU coreutils 9.7 "groups invocation".

const std = @import("std");
const Io = std.Io;
const uu = @import("util_unix");
const cli = @import("../cli.zig");
const shared = @import("../identity_cli.zig");

const Option = enum { json, help, version };
const long_options = [_]cli.Long(Option){
    .{ .name = "json", .tag = .json },
    .{ .name = "help", .tag = .help },
    .{ .name = "version", .tag = .version },
};

pub fn main(ctx: cli.Context) u8 {
    var users: std.ArrayList([]const u8) = .empty;
    defer users.deinit(ctx.gpa);
    var as_json = false;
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
                .json => as_json = true,
                .help => return if (cli.writeStdout(ctx, help_text)) 0 else 1,
                .version => return if (cli.printVersion(ctx)) 0 else 1,
            }
            continue;
        }
        cli.invalidShort(ctx, a[1]);
        return 1;
    }

    var db = uu.userdb.Db.load(ctx.io, ctx.gpa, .{}) catch |e| {
        cli.warn(ctx, "cannot read the user and group databases: {s}", .{cli.errText(e)});
        return 1;
    };
    defer db.deinit();
    var buf: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(ctx.io, &buf);
    const w = &stdout.interface;
    const opts: uu.identity.Options = .{ .which = .groups, .names = true, .unnamed = shared.unnamedWarning(&ctx) };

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
            uu.identity.writeGroupsJson(w, &db, null, ids) catch return cli.outputFailed(ctx, &stdout, 1);
        } else {
            const ok = uu.identity.write(w, &db, opts, ids) catch return cli.outputFailed(ctx, &stdout, 1);
            if (!ok) status = 1;
        }
    } else for (users.items) |name| {
        const pw = db.userByName(name) orelse {
            w.flush() catch {};
            cli.warn(ctx, "{f}: no such user", .{cli.quoteC(name)});
            status = 1;
            continue;
        };
        const ids = uu.identity.idsOfUser(&db, pw) catch return cli.outputFailed(ctx, &stdout, 1);
        defer ctx.gpa.free(ids.groups);
        if (as_json) {
            uu.identity.writeGroupsJson(w, &db, pw.name, ids) catch return cli.outputFailed(ctx, &stdout, 1);
            continue;
        }
        w.print("{s} : ", .{name}) catch return cli.outputFailed(ctx, &stdout, 1);
        const ok = uu.identity.write(w, &db, opts, ids) catch return cli.outputFailed(ctx, &stdout, 1);
        if (!ok) status = 1;
    }
    w.flush() catch return cli.outputFailed(ctx, &stdout, 1);
    return status;
}

const help_text = "Usage: groups [OPTION]... [USERNAME]...\n" ++
    "Print group memberships for each USERNAME or, if no USERNAME is specified, for\n" ++
    "the current process (which may differ if the groups database has changed).\n" ++
    "      --json        print the groups as JSON (not in GNU)\n" ++
    "      --help        display this help and exit\n" ++
    "      --version     output version information and exit\n";
