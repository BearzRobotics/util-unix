// SPDX-License-Identifier: GPL-3.0-or-later
//! uptime: thin wrapper over `util_unix.uptime`.
//!
//! Options and messages follow procps-ng 4.0.4 uptime(1); `--json` is ours.
//! Exit status: 0, or 1 for bad usage, an unreadable /proc or a write error.
//!
//! References: procps-ng 4.0.4 uptime(1); proc(5).

const std = @import("std");
const Io = std.Io;
const uu = @import("util_unix");
const up = uu.uptime;
const cli = @import("../cli.zig");

const Option = enum { pretty, since, json, help, version };
const long_options = [_]cli.Long(Option){
    .{ .name = "pretty", .tag = .pretty },
    .{ .name = "since", .tag = .since },
    .{ .name = "json", .tag = .json },
    .{ .name = "help", .tag = .help },
    .{ .name = "version", .tag = .version },
};

/// The usage text follows a message, as in procps, on standard error.
fn usageError(ctx: cli.Context, comptime fmt: []const u8, args: anytype) u8 {
    cli.warn(ctx, fmt, args);
    _ = cli.print(ctx.io, Io.File.stderr(), "{s}", .{usage_text});
    return 1;
}

pub fn main(ctx: cli.Context) u8 {
    var pretty = false;
    var since = false;
    var as_json = false;
    var options = true;
    var i: usize = 0;
    while (i < ctx.args.len) : (i += 1) {
        const a: []const u8 = ctx.args[i];
        if (options and std.mem.eql(u8, a, "--")) {
            options = false;
            continue;
        }
        if (!options or a.len < 2 or a[0] != '-') {
            return usageError(ctx, "extra operand {f}", .{cli.quoteaf(a)});
        }
        if (a[1] == '-') {
            const result = cli.longOption(Option, &long_options, ctx.args, &i);
            const option = switch (result) {
                .option => |o| o,
                .unknown => return usageError(ctx, "unrecognized option '{s}'", .{a}),
                .ambiguous => return usageError(ctx, "option '{s}' is ambiguous", .{a}),
                .unwanted_value => |name| return usageError(ctx, "option '--{s}' doesn't allow an argument", .{name}),
                .missing_value => |name| return usageError(ctx, "option '--{s}' requires an argument", .{name}),
            };
            switch (option.tag) {
                .pretty => pretty = true,
                .since => since = true,
                .json => as_json = true,
                .help => return if (cli.writeStdout(ctx, usage_text)) 0 else 1,
                .version => return if (cli.printVersion(ctx)) 0 else 1,
            }
            continue;
        }
        for (a[1..]) |c| switch (c) {
            'p' => pretty = true,
            's' => since = true,
            'h' => return if (cli.writeStdout(ctx, usage_text)) 0 else 1,
            'V' => return if (cli.printVersion(ctx)) 0 else 1,
            else => return usageError(ctx, "invalid option -- '{c}'", .{c}),
        };
    }
    if (as_json and (pretty or since)) {
        cli.warn(ctx, "--json cannot be combined with -p or -s\nTry '{s} --help' for more information.", .{ctx.name});
        return 1;
    }

    var failure: up.ReadFailure = undefined;
    const snap = up.read(ctx.io, .{}, &failure) catch {
        cli.warn(ctx, "cannot read {f}: {s}", .{ cli.quoteaf(failure.path), if (failure.cause == error.Malformed) "unexpected format" else cli.errText(failure.cause) });
        return 1;
    };
    const now_ns: i128 = Io.Timestamp.now(ctx.io, .real).nanoseconds;
    const now: i64 = @intCast(@divFloor(now_ns, std.time.ns_per_s));
    const up_seconds = snap.wholeSeconds();

    var zone = uu.localtime.Zone.load(ctx.io, ctx.gpa, cli.getenv(ctx, "TZ")) catch |e| utc: {
        cli.warn(ctx, "cannot load the time zone, times are in UTC: {s}", .{cli.errText(e)});
        break :utc uu.localtime.Zone{};
    };
    defer zone.deinit();

    var buf: [512]u8 = undefined;
    var w = Io.File.stdout().writerStreaming(ctx.io, &buf);
    const wrote = if (since)
        up.writeSince(&w.interface, zone.local(up.bootTime(now_ns, snap.up)))
    else if (pretty)
        up.writePretty(&w.interface, up_seconds)
    else if (as_json)
        up.writeJson(&w.interface, now_ns, snap, users(ctx))
    else
        up.writeLine(&w.interface, zone.local(now), up_seconds, users(ctx), snap.load);
    wrote catch return cli.outputFailed(ctx, &w, 1);
    w.interface.flush() catch return cli.outputFailed(ctx, &w, 1);
    return 0;
}

/// How many are logged in. When that cannot be found out, say so and count none.
fn users(ctx: cli.Context) usize {
    var db = uu.userdb.Db.load(ctx.io, ctx.gpa, .{}) catch |e| {
        cli.warn(ctx, "cannot count the users: {s}", .{cli.errText(e)});
        return 0;
    };
    defer db.deinit();
    const data = uu.sessions.load(ctx.io, ctx.gpa, &db, .{}) catch |e| {
        cli.warn(ctx, "cannot count the users: {s}", .{cli.errText(e)});
        return 0;
    };
    defer ctx.gpa.free(data);
    return up.countUsers(data);
}

const usage_text =
    "\nUsage:\n" ++
    " uptime [options]\n\n" ++
    "Options:\n" ++
    " -p, --pretty   show uptime in pretty format\n" ++
    " -h, --help     display this help and exit\n" ++
    " -s, --since    system up since\n" ++
    "     --json     print the time, boot time, uptime, users and load as one\n" ++
    "                JSON object (not in procps)\n" ++
    " -V, --version  output version information and exit\n\n" ++
    "For more details see uptime(1).\n";
