// SPDX-License-Identifier: GPL-3.0-or-later
//! pinky: thin wrapper over `util_unix.pinky`.
//!
//! References: GNU coreutils 9.7 "pinky invocation". Exit status 0, or 1 on a
//! usage error. The utmp file is /var/run/utmp (no option to change it, as in
//! GNU); systemd-logind sessions are not read.

const std = @import("std");
const Io = std.Io;
const uu = @import("util_unix");
const cli = @import("../cli.zig");

const Option = enum { lookup, json, help, version };
const long_options = [_]cli.Long(Option){
    .{ .name = "lookup", .tag = .lookup },
    .{ .name = "json", .tag = .json },
    .{ .name = "help", .tag = .help },
    .{ .name = "version", .tag = .version },
};

pub fn main(ctx: cli.Context) u8 {
    var o: uu.pinky.Options = .{ .now = 0 };
    var users = std.ArrayList([]const u8).empty;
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
                .option => |found| found,
                else => {
                    cli.badLongOption(ctx, a, &long_options, result);
                    return 1;
                },
            };
            switch (option.tag) {
                .lookup => o.lookup = true,
                .json => as_json = true,
                .help => return if (cli.writeStdout(ctx, help_text)) 0 else 1,
                .version => return if (cli.printVersion(ctx)) 0 else 1,
            }
            continue;
        }
        for (a[1..]) |c| switch (c) {
            'l' => o.long = true,
            's' => o.long = false,
            'b' => o.home_and_shell = false,
            'h' => o.project = false,
            'p' => o.plan = false,
            'f' => o.heading = false,
            'w' => o.fullname = false,
            'i' => {
                o.fullname = false;
                o.where = false;
            },
            'q' => {
                o.fullname = false;
                o.where = false;
                o.idle = false;
            },
            else => {
                cli.invalidShort(ctx, c);
                return 1;
            },
        };
    }

    if (o.long and users.items.len == 0) {
        cli.warn(ctx, "no username specified; at least one must be specified when using -l\nTry '{s} --help' for more information.", .{ctx.name});
        return 1;
    }

    o.now = Io.Timestamp.now(ctx.io, .real).toSeconds();
    o.style = uu.who.styleForLocale(cli.getenv(ctx, "LC_ALL"), cli.getenv(ctx, "LC_TIME"), cli.getenv(ctx, "LANG"));
    // a terminal would obey control characters in what is shown
    o.mask_controls = Io.File.stdout().isTty(ctx.io) catch false;
    var db = uu.userdb.Db.load(ctx.io, ctx.gpa, .{}) catch |e| {
        cli.warn(ctx, "cannot read the account database: {s}", .{cli.errText(e)});
        return 1;
    };
    defer db.deinit();
    var buf: [4096]u8 = undefined;
    var w = Io.File.stdout().writerStreaming(ctx.io, &buf);
    const out = &w.interface;

    if (o.long) {
        for (users.items) |u| {
            (if (as_json) uu.pinky.writeLongJson(ctx.io, ctx.gpa, out, &db, u) else uu.pinky.writeLong(ctx.io, ctx.gpa, out, &db, u, o)) catch |e| {
                if (w.err == null) cli.warn(ctx, "{f}: {s}", .{ cli.quotef(u), cli.errText(e) });
                return cli.outputFailed(ctx, &w, 1);
            };
        }
    } else {
        // only a missing file means that nobody is logged in
        const data = uu.sessions.load(ctx.io, ctx.gpa, &db, .{}) catch |e| switch (e) {
            error.FileNotFound => ctx.gpa.alloc(u8, 0) catch return cli.oom(ctx, 1),
            else => {
                cli.warn(ctx, "{f}: {s}", .{ cli.quotef(uu.utmp.default_path), cli.errText(e) });
                return 1;
            },
        };
        defer ctx.gpa.free(data);
        var zone = uu.localtime.Zone.load(ctx.io, ctx.gpa, cli.getenv(ctx, "TZ")) catch |e| utc: {
            cli.warn(ctx, "cannot load the time zone, times are in UTC: {s}", .{cli.errText(e)});
            break :utc uu.localtime.Zone{};
        };
        defer zone.deinit();
        if (as_json) {
            uu.pinky.writeShortJson(ctx.io, out, data, &db, users.items, o.now) catch return cli.outputFailed(ctx, &w, 1);
        } else {
            uu.pinky.writeShort(ctx.io, out, data, &zone, &db, users.items, o) catch return cli.outputFailed(ctx, &w, 1);
        }
    }
    out.flush() catch return cli.outputFailed(ctx, &w, 1);
    return 0;
}

const help_text = "Usage: pinky [OPTION]... [USER]...\n\n" ++
    "  -l              produce long format output for the specified USERs\n" ++
    "  -b              omit the user's home directory and shell in long format\n" ++
    "  -h              omit the user's project file in long format\n" ++
    "  -p              omit the user's plan file in long format\n" ++
    "  -s              do short format output, this is the default\n" ++
    "  -f              omit the line of column headings in short format\n" ++
    "  -w              omit the user's full name in short format\n" ++
    "  -i              omit the user's full name and remote host in short format\n" ++
    "  -q              omit the user's full name, remote host and idle time\n" ++
    "                  in short format\n" ++
    "      --lookup    attempt to canonicalize hostnames via DNS\n" ++
    "      --json      print the result as JSON (not in GNU)\n" ++
    "      --help        display this help and exit\n" ++
    "      --version     output version information and exit\n\n" ++
    "A lightweight 'finger' program;  print user information.\n" ++
    "Logins are read from /var/run/utmp, else from logind, else from /proc.\n";
