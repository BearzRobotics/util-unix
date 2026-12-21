// SPDX-License-Identifier: GPL-3.0-or-later
//! kill: thin wrapper over `util_unix.kill`.
//!
//! Options, listing formats and messages follow procps-ng 4.0.4 kill(1)
//! (the POSIX subset -s, -SIGNAL and -l is the same); where this program
//! says more or accepts more, docs/compatibility/kill.md lists it.
//! Exit status: 0 when every signal was sent, 1 otherwise (and for usage errors).
//!
//! References: POSIX.1-2024 kill; procps-ng 4.0.4 kill(1); kill(2), signal(7).

const std = @import("std");
const Io = std.Io;
const uu = @import("util_unix");
const k = uu.kill;
const sys = uu.sys;
const cli = @import("../cli.zig");

const Option = enum { signal, queue, list, table, help, version };
const long_options = [_]cli.Long(Option){
    .{ .name = "signal", .tag = .signal, .value = true },
    .{ .name = "queue", .tag = .queue, .value = true },
    // the value is optional: "--list=9" or "--list 9", checked by hand
    .{ .name = "list", .tag = .list },
    .{ .name = "table", .tag = .table },
    .{ .name = "help", .tag = .help },
    .{ .name = "version", .tag = .version },
};

/// A usage error: the message, then the usage text, all on standard error.
fn usageError(ctx: cli.Context, comptime fmt: []const u8, args: anytype) u8 {
    cli.warn(ctx, fmt, args);
    return usageOnly(ctx);
}

fn usageOnly(ctx: cli.Context) u8 {
    _ = cli.print(ctx.io, Io.File.stderr(), "{s}", .{usage_text});
    return 1;
}

pub fn main(ctx: cli.Context) u8 {
    if (ctx.args.len == 0) return usageOnly(ctx);
    var signal: u8 = 15;
    var queue: ?i32 = null;
    var operands: std.ArrayList([]const u8) = .empty;
    defer operands.deinit(ctx.gpa);
    var only_operands = false;
    var i: usize = 0;
    while (i < ctx.args.len) : (i += 1) {
        const a: []const u8 = ctx.args[i];
        if (only_operands or a.len < 2 or a[0] != '-') {
            operands.append(ctx.gpa, a) catch return cli.oom(ctx, 1);
            continue;
        }
        if (std.mem.eql(u8, a, "--")) {
            only_operands = true;
            continue;
        }
        if (a[1] == '-') {
            var list_value: ?[]const u8 = null;
            const result = cli.longOption(Option, &long_options, ctx.args, &i);
            const tag: Option = switch (result) {
                .option => |o| blk: {
                    if (o.tag == .signal) {
                        signal = parseSignalOption(ctx, o.value.?) orelse return 1;
                    } else if (o.tag == .queue) {
                        queue = parseQueueOption(ctx, o.value.?) orelse return 1;
                    }
                    if (o.tag == .list) list_value = nextOperand(ctx, &i);
                    break :blk o.tag;
                },
                // "--list=VALUE": the one option whose value is optional
                .unwanted_value => |name| if (std.mem.eql(u8, name, "list")) blk: {
                    list_value = a[std.mem.indexOfScalar(u8, a, '=').? + 1 ..];
                    break :blk .list;
                } else return usageError(ctx, "option '--{s}' doesn't allow an argument", .{name}),
                .unknown => return usageError(ctx, "unrecognized option '{s}'", .{a}),
                .ambiguous => return usageError(ctx, "option '{s}' is ambiguous", .{a}),
                .missing_value => |name| return usageError(ctx, "option '--{s}' requires an argument", .{name}),
            };
            switch (tag) {
                .signal, .queue => {},
                .list => return list(ctx, list_value, ctx.args[i + 1 ..]),
                .table => return table(ctx),
                .help => return if (cli.writeStdout(ctx, usage_text)) 0 else 1,
                .version => return if (cli.printVersion(ctx)) 0 else 1,
            }
            continue;
        }
        // "-9", "-TERM", "-sigkill": the whole word is a signal. A word that
        // starts with a digit is a signal only when it is all digits; else it
        // is a process ID that does not parse ("-1x"), reported below.
        const word = a[1..];
        if (std.ascii.isDigit(word[0])) {
            if (k.parseSignal(word)) |s| {
                signal = s;
            } else operands.append(ctx.gpa, a) catch return cli.oom(ctx, 1);
            continue;
        }
        if (k.parseSignal(word)) |s| {
            signal = s;
            continue;
        }
        // otherwise a cluster of letters, the first that takes a value ends it
        var j: usize = 1;
        while (j < a.len) : (j += 1) switch (a[j]) {
            'l' => {
                const value: ?[]const u8 = if (j + 1 < a.len) a[j + 1 ..] else nextOperand(ctx, &i);
                return list(ctx, value, ctx.args[i + 1 ..]);
            },
            'L' => return table(ctx),
            'h' => return if (cli.writeStdout(ctx, usage_text)) 0 else 1,
            'V' => return if (cli.printVersion(ctx)) 0 else 1,
            's', 'q' => |c| {
                const value: []const u8 = if (j + 1 < a.len) a[j + 1 ..] else if (i + 1 < ctx.args.len) blk: {
                    i += 1;
                    break :blk ctx.args[i];
                } else return usageError(ctx, "option requires an argument -- '{c}'", .{c});
                if (c == 's') {
                    signal = parseSignalOption(ctx, value) orelse return 1;
                } else queue = parseQueueOption(ctx, value) orelse return 1;
                break;
            },
            else => |c| return usageError(ctx, "invalid option -- '{c}'", .{c}),
        };
    }
    if (operands.items.len == 0) return usageOnly(ctx);

    var status: u8 = 0;
    for (operands.items) |text| {
        const pid = k.parsePid(text) catch |e| {
            // procps stops here too: what follows is not sent
            cli.warn(ctx, "failed to parse argument: '{s}'{s}", .{ text, if (e == error.OutOfRange) ": Numerical result out of range" else "" });
            return 1;
        };
        if (k.send(pid, signal, queue)) |errno| {
            cli.warn(ctx, "({d}): {s}", .{ pid, sys.strerror(errno) });
            status = 1;
        }
    }
    return status;
}

/// The value of -s or --signal. Said plainly when it names no signal, where
/// procps goes on to send signal -1 to every process ID and reports EINVAL.
fn parseSignalOption(ctx: cli.Context, text: []const u8) ?u8 {
    return k.parseSignal(text) orelse {
        cli.warn(ctx, "unknown signal name {f}", .{cli.quoteaf(text)});
        return null;
    };
}

fn parseQueueOption(ctx: cli.Context, text: []const u8) ?i32 {
    return k.parseValue(text) catch {
        cli.warn(ctx, "must be an integer value to be passed with the signal.: '{s}'", .{text});
        return null;
    };
}

/// The next argument when it exists and is not an option: what "-l" and
/// "--list" take as their optional value. `i` moves onto it.
fn nextOperand(ctx: cli.Context, i: *usize) ?[]const u8 {
    if (i.* + 1 >= ctx.args.len) return null;
    const next: []const u8 = ctx.args[i.* + 1];
    if (next.len > 0 and next[0] == '-') return null;
    i.* += 1;
    return next;
}

/// -l: every listed name, or each operand converted (name to number, number
/// or exit status above 128 to name). An unknown operand is reported, and
/// the status stays 0, as procps does.
fn list(ctx: cli.Context, first: ?[]const u8, rest: []const [:0]const u8) u8 {
    var buf: [1024]u8 = undefined;
    var w = Io.File.stdout().writerStreaming(ctx.io, &buf);
    if (first == null) {
        writeNames(&w.interface) catch return cli.outputFailed(ctx, &w, 1);
    } else {
        convertOne(ctx, &w, first.?);
        for (rest) |text| {
            // an option ends the operands, as it does for procps
            if (text.len > 0 and text[0] == '-') break;
            convertOne(ctx, &w, text);
        }
    }
    w.interface.flush() catch return cli.outputFailed(ctx, &w, 1);
    return 0;
}

fn convertOne(ctx: cli.Context, w: *Io.File.Writer, text: []const u8) void {
    switch (k.convert(text)) {
        .name => |n| w.interface.print("{s}\n", .{n}) catch {},
        .number => |n| w.interface.print("{d}\n", .{n}) catch {},
        .unknown => {
            w.interface.flush() catch {};
            cli.warn(ctx, "unknown signal name {s}", .{text});
        },
    }
}

/// The names in lines of at most 80 columns.
fn writeNames(w: *Io.Writer) Io.Writer.Error!void {
    var column: usize = 0;
    for (k.listed) |name| {
        if (column > 0 and column + 1 + name.len > 80) {
            try w.writeByte('\n');
            column = 0;
        }
        if (column > 0) {
            try w.writeByte(' ');
            column += 1;
        }
        try w.writeAll(name);
        column += name.len;
    }
    try w.writeByte('\n');
}

/// -L: number and name, seven to a line.
fn table(ctx: cli.Context) u8 {
    var buf: [1024]u8 = undefined;
    var w = Io.File.stdout().writerStreaming(ctx.io, &buf);
    for (k.listed, 1..) |name, number| {
        // the name is padded to 8 columns except at the end of a full row
        const row_end = number % 7 == 0;
        const pad: usize = if (row_end) 0 else 8 - name.len;
        w.interface.print("{d:>2} {s}", .{ number, name }) catch return cli.outputFailed(ctx, &w, 1);
        w.interface.splatByteAll(' ', pad) catch return cli.outputFailed(ctx, &w, 1);
        if (row_end or number == k.listed.len) w.interface.writeByte('\n') catch return cli.outputFailed(ctx, &w, 1);
    }
    w.interface.flush() catch return cli.outputFailed(ctx, &w, 1);
    return 0;
}

const usage_text =
    "\nUsage:\n" ++
    " kill [options] <pid> [...]\n\n" ++
    "Options:\n" ++
    " <pid> [...]            send signal to every <pid> listed\n" ++
    " -<signal>, -s, --signal <signal>\n" ++
    "                        specify the <signal> to be sent\n" ++
    " -q, --queue <value>    integer value to be sent with the signal\n" ++
    " -l, --list=[<signal>]  list all signal names, or convert one to a name\n" ++
    " -L, --table            list all signal names in a nice table\n\n" ++
    " -h, --help     display this help and exit\n" ++
    " -V, --version  output version information and exit\n\n" ++
    "For more details see kill(1).\n";
