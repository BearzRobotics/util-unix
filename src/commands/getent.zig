// SPDX-License-Identifier: GPL-3.0-or-later
//! getent: thin wrapper over `util_unix.getent` (src/lib/getent.zig).
//!
//! Parses glibc/argp-style options, runs one query per key, and maps outcomes
//! to getent's exit statuses: 0 all keys found, 1 usage error or unknown
//! database, 2 a key was not found, 3 enumeration not supported, 64 bad option.
//!
//! Reference: getent(1), Linux man-pages; glibc 2.43 getent behaviour on the
//! development machine. POSIX does not specify getent.

const std = @import("std");
const Io = std.Io;
const uu = @import("util_unix").getent;
const nss = @import("util_unix").nss;
const cli = @import("../cli.zig");

const Option = enum { no_addrconfig, no_idn, service, json, help, usage, version };
const long_options = [_]cli.Long(Option){
    .{ .name = "no-addrconfig", .tag = .no_addrconfig },
    .{ .name = "no-idn", .tag = .no_idn },
    .{ .name = "service", .tag = .service, .value = true },
    .{ .name = "json", .tag = .json },
    .{ .name = "help", .tag = .help },
    .{ .name = "usage", .tag = .usage },
    .{ .name = "version", .tag = .version },
};

const try_help = "Try `getent --help' or `getent --usage' for more information.";

pub fn main(ctx: cli.Context) u8 {
    var operands: std.ArrayList([]const u8) = .empty;
    defer operands.deinit(ctx.gpa);
    var service: ?[]const u8 = null;
    var as_json = false;
    var lookup: uu.Options = .{};

    const args = ctx.args;
    var i: usize = 0;
    var only_operands = false;
    while (i < args.len) : (i += 1) {
        const a: []const u8 = args[i];
        if (only_operands or a.len < 2 or a[0] != '-') {
            operands.append(ctx.gpa, a) catch return cli.oom(ctx, 1);
            continue;
        }
        if (std.mem.eql(u8, a, "--")) {
            only_operands = true;
            continue;
        }
        if (a[1] == '-') {
            const result = cli.longOption(Option, &long_options, args, &i);
            const option = switch (result) {
                .option => |o| o,
                else => return switch (result) {
                    .option => unreachable,
                    .ambiguous => badOption(ctx, "option '{s}' is ambiguous", .{a}),
                    .unknown => badOption(ctx, "unrecognized option '{s}'", .{a}),
                    .unwanted_value => |name| badOption(ctx, "option '--{s}' doesn't allow an argument", .{name}),
                    .missing_value => |name| badOption(ctx, "option '--{s}' requires an argument", .{name}),
                },
            };
            switch (option.tag) {
                .no_addrconfig => lookup.addrconfig = false,
                .no_idn => lookup.idn = false,
                .service => service = option.value,
                .json => as_json = true,
                .help => return if (cli.writeStdout(ctx, help_text)) 0 else 1,
                .usage => return if (cli.writeStdout(ctx, usage_text)) 0 else 1,
                .version => return if (cli.printVersion(ctx)) 0 else 1,
            }
            continue;
        }
        var j: usize = 1;
        while (j < a.len) : (j += 1) switch (a[j]) {
            'A' => lookup.addrconfig = false,
            'i' => lookup.idn = false,
            '?' => return if (cli.writeStdout(ctx, help_text)) 0 else 1,
            'V' => return if (cli.printVersion(ctx)) 0 else 1,
            's' => {
                var value: []const u8 = a[j + 1 ..];
                if (value.len == 0) {
                    i += 1;
                    if (i >= args.len) return badOption(ctx, "option requires an argument -- 's'", .{});
                    value = args[i];
                }
                service = value;
                break;
            },
            else => return badOption(ctx, "invalid option -- '{c}'", .{a[j]}),
        };
    }

    if (operands.items.len == 0) {
        cli.warn(ctx, "wrong number of arguments", .{});
        _ = cli.writeStdout(ctx, try_help ++ "\n");
        return 1;
    }
    const db_name = operands.items[0];
    const db = uu.Database.parse(db_name) orelse {
        // glibc prints this one without the program-name prefix.
        // (the hint goes to standard output, the complaint to standard error).
        var msg: [512]u8 = undefined;
        const text = std.fmt.bufPrint(&msg, "Unknown database: {s}\n", .{db_name}) catch return 1;
        Io.File.stderr().writeStreamingAll(ctx.io, text) catch {};
        _ = cli.writeStdout(ctx, try_help ++ "\n");
        return 1;
    };

    if (nss.resolver and lookup.idn) nss.useLocale();

    var files_ok = true;

    // -s [DATABASE:]SERVICE: without a database it holds for all of them.
    if (service) |s| {
        var svc = s;
        var only: ?[]const u8 = null;
        if (std.mem.indexOfScalar(u8, s, ':')) |colon| {
            if (uu.Database.parse(s[0..colon]) == null) {
                cli.warn(ctx, "Unknown database name", .{});
                return 1;
            }
            only = s[0..colon];
            svc = s[colon + 1 ..];
        }
        if (uu.configurable) {
            for (uu.database_names) |name| {
                if (only) |o| if (!std.mem.eql(u8, o, name)) continue;
                _ = uu.configureService(ctx.gpa, name, svc) catch return cli.oom(ctx, 1);
            }
        } else if (only == null or std.mem.eql(u8, only.?, db_name)) {
            // without NSS the files are the one service there is
            lookup.files_only = true;
            files_ok = std.mem.eql(u8, svc, "files");
        }
    }

    lookup.json = as_json;

    var buf: [8192]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(ctx.io, &buf);
    const w = &stdout.interface;

    const keys = operands.items[1..];
    var status: u8 = 0;
    var all_at_once = false;
    if (uu.configurable and db == .netgroup and keys.len > 0) all_at_once = true;
    if (all_at_once) {
        const outcome = uu.netgroups(ctx.gpa, keys, as_json, w) catch |e| {
            cli.warn(ctx, "{s}", .{cli.errText(e)});
            return 1;
        };
        if (outcome == .not_found) status = 2;
    } else if (keys.len == 0) {
        const outcome = if (files_ok) query(ctx, db, null, &stdout, lookup) else uu.Outcome.not_found;
        switch (outcome) {
            .found => {},
            .not_found => status = 2,
            .enumeration_unsupported => {
                w.flush() catch {};
                var msg: [256]u8 = undefined;
                const text = std.fmt.bufPrint(&msg, "Enumeration not supported on {s}\n", .{db_name}) catch "";
                Io.File.stderr().writeStreamingAll(ctx.io, text) catch {};
                status = 3;
            },
        }
    } else for (keys) |key| {
        const outcome = if (files_ok) query(ctx, db, key, &stdout, lookup) else uu.Outcome.not_found;
        if (outcome == .not_found) status = 2;
    }
    w.flush() catch return cli.outputFailed(ctx, &stdout, 1);
    return status;
}

fn query(ctx: cli.Context, db: uu.Database, key: ?[]const u8, stdout: *Io.File.Writer, options: uu.Options) uu.Outcome {
    const w = &stdout.interface;
    return uu.query(ctx.io, ctx.gpa, db, key, options, w) catch |e| {
        w.flush() catch {};
        if (stdout.err) |cause| cli.writeError(ctx, cause) else cli.warn(ctx, "{s}", .{cli.errText(e)});
        std.process.exit(1);
    };
}

fn badOption(ctx: cli.Context, comptime fmt: []const u8, args: anytype) u8 {
    cli.warn(ctx, fmt ++ "\n" ++ try_help, args);
    return 64;
}

const usage_text = "Usage: getent [-Ai?V] [-s CONFIG] [--no-addrconfig] [--no-idn]\n" ++
    "            [--service=CONFIG] [--help] [--usage] [--version]\n" ++
    "            database [key ...]\n";

const help_text = "Usage: getent [OPTION...] database [key ...]\n" ++
    "Get entries from administrative database.\n\n" ++
    "  -A, --no-addrconfig        do not filter out unsupported IPv4/IPv6 addresses\n" ++
    "                             (with ahosts*)\n" ++
    "  -i, --no-idn               disable IDN encoding\n" ++
    "  -s, --service=CONFIG       Service configuration to be used\n" ++
    "      --json                 print each entry as a JSON object (not in GNU)\n" ++
    "  -?, --help                 Give this help list\n" ++
    "      --usage                Give a short usage message\n" ++
    "  -V, --version              Print program version\n\n" ++
    "Mandatory or optional arguments to long options are also mandatory or optional\n" ++
    "for any corresponding short options.\n\n" ++
    "Supported databases:\n" ++
    "ahosts ahostsv4 ahostsv6 aliases ethers group gshadow hosts initgroups\n" ++
    "netgroup networks passwd protocols rpc services shadow\n";
