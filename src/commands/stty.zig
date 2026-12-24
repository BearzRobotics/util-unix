// SPDX-License-Identifier: GPL-3.0-or-later
//! stty: thin wrapper over `util_unix.stty`.
//!
//! References: GNU coreutils 9.7 "stty invocation"; POSIX.1-2024 stty. Exit
//! status 0 on success, 1 on any error (usage and system errors alike).
//!
//! The device named with -F is opened with O_NONBLOCK, as GNU does, so that a
//! modem line waiting for carrier does not hold up the open (std.Io has no such
//! flag: docs/std-io-gaps.md). Deviations: docs/compatibility/stty.md.

const std = @import("std");
const Io = std.Io;
const uu = @import("util_unix");
const num = uu.num;
const st = uu.stty;
const cli = @import("../cli.zig");

const Style = enum { changed, all, save, json };

const Option = enum { all, save, file, json, help, version };
const long_options = [_]cli.Long(Option){
    .{ .name = "all", .tag = .all },
    .{ .name = "save", .tag = .save },
    .{ .name = "file", .tag = .file, .value = true },
    .{ .name = "json", .tag = .json },
    .{ .name = "help", .tag = .help },
    .{ .name = "version", .tag = .version },
};

pub fn main(ctx: cli.Context) u8 {
    var settings = std.ArrayList([]const u8).empty;
    defer settings.deinit(ctx.gpa);
    const args = switch (readArguments(ctx, &settings)) {
        .ok => |parsed| parsed,
        .exit => |status| return status,
    };
    dropDrain(&settings);

    if (args.all and args.save) {
        cli.warn(ctx, "the options for verbose and stty-readable output styles are\nmutually exclusive", .{});
        return 1;
    }
    if (args.json and args.save) {
        cli.warn(ctx, "--json cannot be combined with -g: the saved form is text", .{});
        return 1;
    }
    if (args.json and settings.items.len > 0) {
        cli.warn(ctx, "--json only reads the settings; modes may not be set", .{});
        return 1;
    }
    const style: Style = if (args.save) .save else if (args.json) .json else if (args.all) .all else .changed;
    if (style != .changed and style != .json and settings.items.len > 0) {
        cli.warn(ctx, "when specifying an output style, modes may not be set", .{});
        return 1;
    }

    // Every setting is checked before the terminal is touched, as GNU does:
    // a bad argument is reported even without a terminal, and nothing is
    // printed or changed when one is bad.
    var ops = std.ArrayList(Op).empty;
    defer ops.deinit(ctx.gpa);
    if (!parseSettings(ctx, settings.items, &ops)) return 1;

    const name: []const u8 = args.device orelse "standard input";
    var device: ?i32 = null;
    defer if (device) |d| uu.sys.close(d);
    if (args.device) |path| {
        const opened = uu.sys.open(path, .{ .nonblock = true, .cloexec = true }, 0) catch {
            cli.warn(ctx, "{f}: {s}", .{ cli.quotef(path), uu.sys.strerror(uu.sys.errno()) });
            return 1;
        };
        device = opened;
        // only the open was not to wait
        _ = uu.sys.setBlocking(opened);
    }
    const fd: i32 = device orelse Io.File.stdin().handle;

    var term = st.getTermios(fd) catch |e| return deviceError(ctx, name, e);

    var obuf: [2048]u8 = undefined;
    var ow = Io.File.stdout().writerStreaming(ctx.io, &obuf);
    const out = &ow.interface;
    defer out.flush() catch {};

    switch (style) {
        .all => {
            const ws: ?st.WinSize = st.getWinSize(fd) catch null;
            st.writeAll(out, term, ws, screenColumns(ctx)) catch return cli.outputFailed(ctx, &ow, 1);
            return finish(ctx, &ow);
        },
        .json => {
            const ws: ?st.WinSize = st.getWinSize(fd) catch null;
            st.writeJson(out, term, ws) catch return cli.outputFailed(ctx, &ow, 1);
            return finish(ctx, &ow);
        },
        .save => {
            st.writeSave(out, term) catch return cli.outputFailed(ctx, &ow, 1);
            return finish(ctx, &ow);
        },
        .changed => {},
    }

    if (ops.items.len == 0) {
        st.writeChanged(out, term, screenColumns(ctx)) catch return cli.outputFailed(ctx, &ow, 1);
        return finish(ctx, &ow);
    }

    const before = term;
    const need_set = switch (applySettings(ctx, ops.items, name, fd, &term, &ow)) {
        .need_set => |needed| needed,
        .failed => |status| return status,
    };
    if (need_set) {
        st.setTermios(fd, &term, .drain) catch |e| return deviceError(ctx, name, e);
        const got = st.getTermios(fd) catch |e| return deviceError(ctx, name, e);
        if (!st.sameSettings(term, got)) {
            // glibc's tcsetattr fails with EINVAL when nothing at all changed
            // and the character format was asked for (a pseudo-terminal)
            if (st.refusedFormat(before, term, got)) {
                cli.warn(ctx, "{f}: Invalid argument", .{cli.quotef(name)});
            } else cli.warn(ctx, "{f}: unable to perform all requested operations", .{cli.quotef(name)});
            return 1;
        }
    }
    return finish(ctx, &ow);
}

/// What the options on the command line asked for.
const Arguments = struct {
    all: bool = false,
    save: bool = false,
    json: bool = false,
    device: ?[]const u8 = null,
};

/// Take the options and collect everything else in `settings`: a word that
/// begins with "-" and is no option of ours is a negated setting.
fn readArguments(ctx: cli.Context, settings: *std.ArrayList([]const u8)) union(enum) { ok: Arguments, exit: u8 } {
    var args: Arguments = .{};
    var i: usize = 0;
    var past_options = false;
    while (i < ctx.args.len) : (i += 1) {
        const a: []const u8 = ctx.args[i];
        if (past_options or a.len < 2 or a[0] != '-') {
            settings.append(ctx.gpa, a) catch return .{ .exit = cli.oom(ctx, 1) };
            continue;
        }
        if (std.mem.eql(u8, a, "--")) {
            past_options = true;
            continue;
        }
        if (a[1] == '-') {
            const option = switch (cli.longOption(Option, &long_options, ctx.args, &i)) {
                .option => |o| o,
                // an option that takes no value was given one
                .unwanted_value => {
                    _ = invalidArgument(ctx, a);
                    return .{ .exit = 1 };
                },
                // no option of ours, or --file with nothing after it: a setting
                .unknown, .ambiguous, .missing_value => {
                    settings.append(ctx.gpa, a) catch return .{ .exit = cli.oom(ctx, 1) };
                    continue;
                },
            };
            switch (option.tag) {
                .all => args.all = true,
                .save => args.save = true,
                .json => args.json = true,
                .file => {
                    if (args.device != null) return .{ .exit = oneDevice(ctx) };
                    args.device = option.value;
                },
                .help => return .{ .exit = if (cli.writeStdout(ctx, help_text)) 0 else 1 },
                .version => return .{ .exit = if (cli.printVersion(ctx)) 0 else 1 },
            }
            continue;
        }
        if (!isOptionCluster(a, i + 1 < ctx.args.len)) {
            settings.append(ctx.gpa, a) catch return .{ .exit = cli.oom(ctx, 1) };
            continue;
        }
        var j: usize = 1;
        while (j < a.len) : (j += 1) {
            switch (a[j]) {
                'a' => args.all = true,
                'g' => args.save = true,
                else => { // 'F': the rest of the argument, or the next one
                    if (args.device != null) return .{ .exit = oneDevice(ctx) };
                    if (j + 1 < a.len) {
                        args.device = a[j + 1 ..];
                    } else {
                        i += 1;
                        args.device = ctx.args[i];
                    }
                    j = a.len;
                },
            }
        }
    }
    return .{ .ok = args };
}

/// A cluster of -a, -g and -F[DEVICE] is options; anything else (-echo,
/// -icanon) is a negated setting. So is one whose -F has no device to take.
fn isOptionCluster(word: []const u8, more_follows: bool) bool {
    for (word[1..], 1..) |c, at| {
        if (c == 'F') return at + 1 < word.len or more_follows;
        if (c != 'a' and c != 'g') return false;
    }
    return true;
}

/// "drain" and "-drain" are accepted and change nothing; they do not count as
/// settings.
fn dropDrain(settings: *std.ArrayList([]const u8)) void {
    var kept: usize = 0;
    for (settings.items) |item| {
        if (std.mem.eql(u8, item, "drain") or std.mem.eql(u8, item, "-drain")) continue;
        settings.items[kept] = item;
        kept += 1;
    }
    settings.shrinkRetainingCapacity(kept);
}

/// Carry out the settings in order. Sizes are set and things printed at once;
/// the rest changes `term`, and `need_set` says that it has to be written.
fn applySettings(ctx: cli.Context, ops: []const Op, name: []const u8, fd: i32, term: *st.Termios, ow: *Io.File.Writer) union(enum) { need_set: bool, failed: u8 } {
    const out = &ow.interface;
    var need_set = false;
    for (ops) |op| switch (op) {
        .mode => |m| {
            st.applyMode(term, m.mode.*, m.reversed);
            need_set = true;
        },
        .char => |c| {
            term.cc[c.index] = c.value;
            need_set = true;
        },
        .ispeed => |speed| {
            st.setInput(term, speed);
            need_set = true;
        },
        .ospeed => |speed| {
            st.setOutput(term, speed);
            need_set = true;
        },
        .baud => |speed| {
            st.setBoth(term, speed);
            need_set = true;
        },
        .line => |n| {
            term.line = n;
            need_set = true;
        },
        .min => |n| {
            term.cc[st.min_index] = n;
            need_set = true;
        },
        .time => |n| {
            term.cc[st.time_index] = n;
            need_set = true;
        },
        .noop => {},
        // at once, so that a later "size" shows it
        .rows => |n| if (setSize(ctx, name, fd, n, null)) |status| return .{ .failed = status },
        .cols => |n| if (setSize(ctx, name, fd, null, n)) |status| return .{ .failed = status },
        .restore => |text| {
            term.* = st.parseSave(term.*, text).?;
            need_set = true;
        },
        .size => {
            const ws = st.getWinSize(fd) catch |e| return .{ .failed = deviceError(ctx, name, e) };
            out.print("{d} {d}\n", .{ ws.rows, ws.cols }) catch return .{ .failed = cli.outputFailed(ctx, ow, 1) };
        },
        .speed => {
            const i_speed = st.inputSpeed(term.*);
            const o_speed = st.outputSpeed(term.*);
            if (i_speed == o_speed) {
                out.print("{d}\n", .{o_speed}) catch return .{ .failed = cli.outputFailed(ctx, ow, 1) };
            } else out.print("{d} {d}\n", .{ i_speed, o_speed }) catch return .{ .failed = cli.outputFailed(ctx, ow, 1) };
        },
    };
    return .{ .need_set = need_set };
}

/// One validated setting.
const Op = union(enum) {
    mode: struct { mode: *const st.Mode, reversed: bool },
    char: struct { index: u8, value: u8 },
    ispeed: st.Speed,
    ospeed: st.Speed,
    baud: st.Speed,
    line: u8,
    min: u8,
    time: u8,
    rows: u16,
    cols: u16,
    restore: []const u8,
    size,
    speed,
    /// An argument that was reported and ignored.
    noop,
};

/// Turn the setting arguments into operations; false (after a diagnostic) when
/// one is invalid.
fn parseSettings(ctx: cli.Context, items: []const []const u8, ops: *std.ArrayList(Op)) bool {
    const eql = std.mem.eql;
    var k: usize = 0;
    while (k < items.len) : (k += 1) {
        const raw = items[k];
        var arg = raw;
        var reversed = false;
        if (arg.len > 0 and arg[0] == '-') {
            reversed = true;
            arg = arg[1..];
        }
        const op: Op = op: {
            if (st.findMode(arg)) |m| {
                if (!reversed or m.rev) break :op .{ .mode = .{ .mode = m, .reversed = reversed } };
                return invalidArgument(ctx, raw);
            }
            if (reversed) return invalidArgument(ctx, raw);
            if (st.findControlChar(arg)) |c| {
                if (k + 1 >= items.len) return missingArgument(ctx, arg);
                k += 1;
                const v = st.parseControlChar(items[k]) catch |e| return badInteger(ctx, items[k], e);
                break :op .{ .char = .{ .index = c.index, .value = v } };
            }
            if (eql(u8, arg, "ispeed") or eql(u8, arg, "ospeed")) {
                if (k + 1 >= items.len) return missingArgument(ctx, arg);
                k += 1;
                const speed = st.parseSpeed(items[k]) orelse {
                    cli.warn(ctx, "invalid {s} {f}\nTry '{s} --help' for more information.", .{ arg, cli.quoteC(items[k]), ctx.name });
                    return false;
                };
                break :op if (eql(u8, arg, "ispeed")) .{ .ispeed = speed } else .{ .ospeed = speed };
            }
            if (eql(u8, arg, "line")) {
                if (k + 1 >= items.len) return missingArgument(ctx, arg);
                k += 1;
                const n = st.parseUnsigned(items[k]) catch |e| switch (e) {
                    error.InvalidInteger => return badInteger(ctx, items[k], e),
                    // GNU reports an out-of-range line discipline twice, keeps
                    // going and leaves the discipline alone.
                    error.OutOfRange => std.math.maxInt(u64),
                };
                if (n > 255) {
                    for (0..2) |_| cli.warn(ctx, "invalid line discipline {f}: Value too large for defined data type", .{cli.quoteC(items[k])});
                    break :op .noop;
                }
                break :op .{ .line = @intCast(n) };
            }
            if (eql(u8, arg, "min") or eql(u8, arg, "time")) {
                if (k + 1 >= items.len) return missingArgument(ctx, arg);
                k += 1;
                const n = st.parseUnsigned(items[k]) catch |e| return badInteger(ctx, items[k], e);
                if (n > 255) return badInteger(ctx, items[k], error.OutOfRange);
                break :op if (eql(u8, arg, "min")) .{ .min = @intCast(n) } else .{ .time = @intCast(n) };
            }
            if (eql(u8, arg, "rows") or eql(u8, arg, "cols") or eql(u8, arg, "columns")) {
                if (k + 1 >= items.len) return missingArgument(ctx, arg);
                k += 1;
                const n = st.parseUnsigned(items[k]) catch |e| return badInteger(ctx, items[k], e);
                // GNU takes any int and stores it in the kernel's 16-bit field.
                if (n > std.math.maxInt(i32)) return badInteger(ctx, items[k], error.OutOfRange);
                const v: u16 = @truncate(n);
                break :op if (eql(u8, arg, "rows")) .{ .rows = v } else .{ .cols = v };
            }
            if (eql(u8, arg, "size")) break :op .size;
            if (eql(u8, arg, "speed")) break :op .speed;
            if (st.looksLikeSave(arg)) break :op .{ .restore = arg };
            if (st.parseSpeed(arg)) |speed| break :op .{ .baud = speed };
            return invalidArgument(ctx, raw);
        };
        ops.append(ctx.gpa, op) catch {
            _ = cli.oom(ctx, 1);
            return false;
        };
    }
    return true;
}

/// Change the window size; the exit status when that fails.
fn setSize(ctx: cli.Context, name: []const u8, fd: i32, rows: ?u16, cols: ?u16) ?u8 {
    var ws = st.getWinSize(fd) catch |e| return deviceError(ctx, name, e);
    if (rows) |r| ws.rows = r;
    if (cols) |c| ws.cols = c;
    st.setWinSize(fd, &ws) catch |e| return deviceError(ctx, name, e);
    return null;
}

fn oneDevice(ctx: cli.Context) u8 {
    cli.warn(ctx, "only one device may be specified", .{});
    return 1;
}

fn finish(ctx: cli.Context, w: *Io.File.Writer) u8 {
    w.interface.flush() catch return cli.outputFailed(ctx, w, 1);
    return 0;
}

/// Terminal width for wrapping: the terminal on standard output, else $COLUMNS,
/// else 80.
fn screenColumns(ctx: cli.Context) usize {
    if (st.getWinSize(Io.File.stdout().handle)) |ws| {
        if (ws.cols > 0) return ws.cols;
    } else |_| {}
    if (cli.getenv(ctx, "COLUMNS")) |text| {
        if (num.parseInt(usize, text, 10)) |n| {
            if (n > 0) return n;
        } else |_| {}
    }
    return 80;
}

fn deviceError(ctx: cli.Context, name: []const u8, e: st.IoctlError) u8 {
    const text: []const u8 = switch (e) {
        error.NotATerminal => "Inappropriate ioctl for device",
        error.AccessDenied => "Permission denied",
        error.InvalidArgument => "Invalid argument",
        error.NoDevice => "No such device or address",
        error.InputOutput => "Input/output error",
        error.Unsupported => "Operation not supported",
        error.Unexpected => "Unknown error",
    };
    cli.warn(ctx, "{f}: {s}", .{ cli.quotef(name), text });
    return 1;
}

// The diagnostics below return false: the callers are parse functions.
fn invalidArgument(ctx: cli.Context, arg: []const u8) bool {
    cli.warn(ctx, "invalid argument {f}\nTry '{s} --help' for more information.", .{ cli.quoteC(arg), ctx.name });
    return false;
}

fn missingArgument(ctx: cli.Context, arg: []const u8) bool {
    cli.warn(ctx, "missing argument to {f}\nTry '{s} --help' for more information.", .{ cli.quoteC(arg), ctx.name });
    return false;
}

fn badInteger(ctx: cli.Context, arg: []const u8, e: st.CharError) bool {
    switch (e) {
        error.InvalidInteger => cli.warn(ctx, "invalid integer argument: {f}", .{cli.quoteC(arg)}),
        error.OutOfRange => cli.warn(ctx, "invalid integer argument: {f}: Value too large for defined data type", .{cli.quoteC(arg)}),
    }
    return false;
}

const help_text = @embedFile("stty_help.txt");
