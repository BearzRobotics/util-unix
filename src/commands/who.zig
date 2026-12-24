// SPDX-License-Identifier: GPL-3.0-or-later
//! who: thin wrapper over `util_unix.who`.
//!
//! References: POSIX.1-2024 who; GNU coreutils 9.7 "who invocation". Exit
//! status 0 on success, 1 on a usage or write error. A utmp file that does not
//! exist is treated as empty (GNU 9.7 does the same here).
//!
//! Not supported: systemd-logind sessions; a build without libc ignores --lookup.

const std = @import("std");
const Io = std.Io;
const uu = @import("util_unix");
const cli = @import("../cli.zig");

const Option = enum { all, boot, dead, heading, login, lookup, process, count, runlevel, short, time, mesg, users, json, help, version };
const long_options = [_]cli.Long(Option){
    .{ .name = "all", .tag = .all },
    .{ .name = "boot", .tag = .boot },
    .{ .name = "dead", .tag = .dead },
    .{ .name = "heading", .tag = .heading },
    .{ .name = "login", .tag = .login },
    .{ .name = "lookup", .tag = .lookup },
    .{ .name = "process", .tag = .process },
    .{ .name = "count", .tag = .count },
    .{ .name = "runlevel", .tag = .runlevel },
    .{ .name = "short", .tag = .short },
    .{ .name = "time", .tag = .time },
    .{ .name = "mesg", .tag = .mesg },
    .{ .name = "message", .tag = .mesg },
    .{ .name = "writable", .tag = .mesg },
    .{ .name = "users", .tag = .users },
    .{ .name = "json", .tag = .json },
    .{ .name = "help", .tag = .help },
    .{ .name = "version", .tag = .version },
};
/// Equal for the names that are one option: "mesg", "message", "writable".
pub fn main(ctx: cli.Context) u8 {
    var o: uu.who.Options = .{ .now = 0 };
    var heading = false;
    var as_json = false;
    var operands: [3][]const u8 = undefined;
    var n_operands: usize = 0;
    var only_operands = false;

    var i: usize = 0;
    while (i < ctx.args.len) : (i += 1) {
        const a: []const u8 = ctx.args[i];
        if (only_operands or a.len < 2 or a[0] != '-') {
            if (cli.posixlyCorrect(ctx)) only_operands = true;
            if (n_operands < 3) operands[n_operands] = a;
            n_operands += 1;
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
                .all => all(&o),
                .boot => o.boot = true,
                .dead => dead(&o),
                .heading => heading = true,
                .login => login(&o),
                .lookup => o.lookup = true,
                .process => o.init_spawn = true,
                .count => o.count = true,
                .runlevel => runlevel(&o),
                .short => o.short = true,
                .time => o.clock_change = true,
                .mesg => o.include_mesg = true,
                .users => users(&o),
                .json => as_json = true,
                .help => return if (cli.writeStdout(ctx, help_text)) 0 else 1,
                .version => return if (cli.printVersion(ctx)) 0 else 1,
            }
            continue;
        }
        for (a[1..]) |c| switch (c) {
            'a' => all(&o),
            'b' => o.boot = true,
            'd' => dead(&o),
            'H' => heading = true,
            'l' => login(&o),
            'm' => mine(&o),
            'p' => o.init_spawn = true,
            'q' => o.count = true,
            'r' => runlevel(&o),
            's' => o.short = true,
            't' => o.clock_change = true,
            'T', 'w' => o.include_mesg = true,
            'u' => users(&o),
            else => {
                cli.invalidShort(ctx, c);
                return 1;
            },
        };
    }

    if (n_operands > 2) {
        cli.warn(ctx, "extra operand {f}\nTry '{s} --help' for more information.", .{ cli.quoteaf(operands[2]), ctx.name });
        return 1;
    }
    if (n_operands == 2) mine(&o);
    o.heading = heading;
    o.finish();
    o.now = Io.Timestamp.now(ctx.io, .real).toSeconds();
    o.style = uu.who.styleForLocale(cli.getenv(ctx, "LC_ALL"), cli.getenv(ctx, "LC_TIME"), cli.getenv(ctx, "LANG"));

    var line_buf: [Io.Dir.max_path_bytes]u8 = undefined;
    if (o.my_line_only) {
        if (uu.tty.name(ctx.io, Io.File.stdin(), &line_buf)) |full| {
            o.my_line = uu.utmp.shortLine(full);
        }
    }

    // a FILE is read as it is; without one, wherever this system keeps logins
    const path: []const u8 = if (n_operands == 1) operands[0] else uu.utmp.default_path;
    const data = (if (n_operands == 1) uu.utmp.load(ctx.io, ctx.gpa, path) else current(ctx)) catch |e| switch (e) {
        error.FileNotFound => ctx.gpa.alloc(u8, 0) catch return cli.oom(ctx, 1),
        else => {
            cli.warn(ctx, "{f}: {s}", .{ cli.quotef(path), cli.errText(e) });
            return 1;
        },
    };
    defer ctx.gpa.free(data);

    var zone = uu.localtime.Zone.load(ctx.io, ctx.gpa, cli.getenv(ctx, "TZ")) catch |e| utc: {
        cli.warn(ctx, "cannot load the time zone, times are in UTC: {s}", .{cli.errText(e)});
        break :utc uu.localtime.Zone{};
    };
    defer zone.deinit();
    var buf: [4096]u8 = undefined;
    var w = Io.File.stdout().writerStreaming(ctx.io, &buf);
    if (as_json) {
        uu.who.writeJson(ctx.io, &w.interface, data, o) catch return cli.outputFailed(ctx, &w, 1);
    } else {
        // a terminal would obey control characters in the file
        o.mask_controls = Io.File.stdout().isTty(ctx.io) catch false;
        uu.who.write(ctx.io, &w.interface, data, &zone, o) catch return cli.outputFailed(ctx, &w, 1);
    }
    w.interface.flush() catch return cli.outputFailed(ctx, &w, 1);
    return 0;
}

/// The logins of this system; the account database names the terminals' owners.
fn current(ctx: cli.Context) ![]u8 {
    var db = try uu.userdb.Db.load(ctx.io, ctx.gpa, .{});
    defer db.deinit();
    return uu.sessions.load(ctx.io, ctx.gpa, &db, .{});
}

fn all(o: *uu.who.Options) void {
    o.boot = true;
    o.init_spawn = true;
    o.runlevel = true;
    o.clock_change = true;
    o.include_mesg = true;
    dead(o);
    login(o);
    users(o);
}

fn runlevel(o: *uu.who.Options) void {
    o.runlevel = true;
    o.include_idle = true;
}

/// -m, "am i": only the entry for the terminal on standard input, in short form.
fn mine(o: *uu.who.Options) void {
    o.my_line_only = true;
    o.users = true;
    o.short = true;
}

fn dead(o: *uu.who.Options) void {
    o.dead = true;
    o.include_idle = true;
    o.include_exit = true;
}

fn login(o: *uu.who.Options) void {
    o.login = true;
    o.include_idle = true;
}

fn users(o: *uu.who.Options) void {
    o.users = true;
    o.include_idle = true;
}

const help_text = "Usage: who [OPTION]... [ FILE | ARG1 ARG2 ]\n" ++
    "Print information about users who are currently logged in.\n\n" ++
    "  -a, --all         same as -b -d --login -p -r -t -T -u\n" ++
    "  -b, --boot        time of last system boot\n" ++
    "  -d, --dead        print dead processes\n" ++
    "  -H, --heading     print line of column headings\n" ++
    "  -l, --login       print system login processes\n" ++
    "      --lookup      attempt to canonicalize hostnames via DNS\n" ++
    "  -m                only hostname and user associated with stdin\n" ++
    "  -p, --process     print active processes spawned by init\n" ++
    "  -q, --count       all login names and number of users logged on\n" ++
    "  -r, --runlevel    print current runlevel\n" ++
    "  -s, --short       print only name, line, and time (default)\n" ++
    "  -t, --time        print last system clock change\n" ++
    "  -T, -w, --mesg    add user's message status as +, - or ?\n" ++
    "  -u, --users       list users logged in\n" ++
    "      --message     same as -T\n" ++
    "      --writable    same as -T\n" ++
    "      --json        print the result as JSON (not in GNU)\n" ++
    "      --help        display this help and exit\n" ++
    "      --version     output version information and exit\n\n" ++
    "If FILE is not specified, use /var/run/utmp.  /var/log/wtmp as FILE is common.\n" ++
    "If ARG1 ARG2 given, -m presumed: 'am i' or 'mom likes' are usual.\n";
