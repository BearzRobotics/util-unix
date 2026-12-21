// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! uptime: how long the system has been running, who is logged in, the load.
//!
//! References: proc(5) (/proc/uptime, /proc/loadavg); procps-ng 4.0.4
//! uptime(1) for the three output forms, which were compared with the
//! installed binary on controlled inputs (docs/compatibility/uptime.md).
//!
//! The standard form is
//!
//!     " HH:MM:SS up [N day(s), ]H:MM|M min,  U user(s),  load average: a, b, c"
//!
//! The pretty form (-p) lists weeks, days, hours and minutes, leaving out the
//! zero ones. procps 4.0.4 gets that wrong for many uptimes (an uptime of one
//! minute prints "up " with nothing after it); this module prints what it
//! meant, and the cases that differ are listed in the compatibility record.
//!
//! Everything here takes its input as arguments, so tests can give any uptime;
//! only `read` touches the system.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const localtime = @import("localtime.zig");
const utmp = @import("utmp.zig");
const json = @import("json.zig");

/// What the kernel reports.
pub const Snapshot = struct {
    /// Seconds since boot, as /proc/uptime gives them (two decimals).
    up: f64,
    /// Load averages over 1, 5 and 15 minutes.
    load: [3]f64,

    /// Whole seconds since boot, as the displays use them.
    pub fn wholeSeconds(s: Snapshot) u64 {
        return if (s.up < 0 or !std.math.isFinite(s.up)) 0 else @intFromFloat(@min(s.up, 1e15));
    }
};

pub const ParseError = error{Malformed};

/// Read the first fields of the two /proc files' text. The uptime is the
/// first number of `uptime_text`, the loads the first three of `loadavg_text`.
pub fn parse(uptime_text: []const u8, loadavg_text: []const u8) ParseError!Snapshot {
    var u = std.mem.tokenizeAny(u8, uptime_text, " \t\n");
    const up = std.fmt.parseFloat(f64, u.next() orelse return error.Malformed) catch return error.Malformed;
    var l = std.mem.tokenizeAny(u8, loadavg_text, " \t\n");
    var load: [3]f64 = undefined;
    for (&load) |*v| v.* = std.fmt.parseFloat(f64, l.next() orelse return error.Malformed) catch return error.Malformed;
    return .{ .up = up, .load = load };
}

pub const Roots = struct {
    uptime: []const u8 = "/proc/uptime",
    loadavg: []const u8 = "/proc/loadavg",
};

/// Which file could not be read, for the diagnostic.
pub const ReadFailure = struct { path: []const u8, cause: anyerror };

/// Read both /proc files. On failure `failure` names the file and the cause.
pub fn read(io: Io, roots: Roots, failure: *ReadFailure) error{Failed}!Snapshot {
    var a: [128]u8 = undefined;
    var b: [256]u8 = undefined;
    const ut = slurp(io, roots.uptime, &a) catch |e| {
        failure.* = .{ .path = roots.uptime, .cause = e };
        return error.Failed;
    };
    const la = slurp(io, roots.loadavg, &b) catch |e| {
        failure.* = .{ .path = roots.loadavg, .cause = e };
        return error.Failed;
    };
    return parse(ut, la) catch {
        failure.* = .{ .path = roots.uptime, .cause = error.Malformed };
        return error.Failed;
    };
}

fn slurp(io: Io, path: []const u8, buf: []u8) ![]const u8 {
    var f = try Io.Dir.cwd().openFile(io, path, .{});
    defer f.close(io);
    // an empty file is read as nothing, and fails to parse
    const n = f.readStreaming(io, &.{buf}) catch |e| switch (e) {
        error.EndOfStream => 0,
        else => return e,
    };
    return buf[0..n];
}

/// The number of logged-in users in utmp-format `data`: the user processes
/// with a name (what `sessions.load` returns).
pub fn countUsers(data: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (utmp.record(data, i)) |r| : (i += 1) {
        if (utmp.isUserProcess(r)) n += 1;
    }
    return n;
}

fn plural(n: u64) []const u8 {
    return if (n == 1) "" else "s";
}

/// The standard line, newline included. `now` is the local time of day.
pub fn writeLine(w: *Io.Writer, now: localtime.Local, up_seconds: u64, users: usize, load: [3]f64) Io.Writer.Error!void {
    try w.print(" {d:0>2}:{d:0>2}:{d:0>2} up ", .{ now.hour, now.minute, now.second });
    const days = up_seconds / 86400;
    const hours = up_seconds / 3600 % 24;
    const minutes = up_seconds / 60 % 60;
    if (days > 0) try w.print("{d} day{s}, ", .{ days, plural(days) });
    if (hours > 0) try w.print("{d:>2}:{d:0>2}, ", .{ hours, minutes }) else try w.print("{d} min, ", .{minutes});
    try w.print("{d:>2} user{s},  load average: {d:.2}, {d:.2}, {d:.2}\n", .{ users, plural(users), load[0], load[1], load[2] });
}

/// The pretty form (-p), newline included: "up 1 week, 2 days, 3 hours,
/// 4 minutes", without the parts that are zero, or "up 0 minutes".
pub fn writePretty(w: *Io.Writer, up_seconds: u64) Io.Writer.Error!void {
    const parts = [_]struct { n: u64, unit: []const u8 }{
        .{ .n = up_seconds / 604800, .unit = "week" },
        .{ .n = up_seconds / 86400 % 7, .unit = "day" },
        .{ .n = up_seconds / 3600 % 24, .unit = "hour" },
        .{ .n = up_seconds / 60 % 60, .unit = "minute" },
    };
    try w.writeAll("up ");
    var any = false;
    for (parts) |p| {
        if (p.n == 0) continue;
        if (any) try w.writeAll(", ");
        try w.print("{d} {s}{s}", .{ p.n, p.unit, plural(p.n) });
        any = true;
    }
    if (!any) try w.writeAll("0 minutes");
    try w.writeByte('\n');
}

/// The time the system came up (-s): "YYYY-MM-DD HH:MM:SS", newline included.
pub fn writeSince(w: *Io.Writer, local: localtime.Local) Io.Writer.Error!void {
    try w.print("{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}\n", .{ @as(u32, @intCast(@max(local.year, 0))), local.month, local.day, local.hour, local.minute, local.second });
}

/// The boot time in epoch seconds: the clock (in nanoseconds since the epoch)
/// less the uptime with its fraction, cut down to the second, as procps does.
pub fn bootTime(now_ns: i128, up: f64) i64 {
    const up_ns: i128 = @intFromFloat(@min(@max(up, 0), 1e15) * 1e9);
    return @intCast(std.math.clamp(@divFloor(now_ns - up_ns, std.time.ns_per_s), std.math.minInt(i64), std.math.maxInt(i64)));
}

/// `--json`: one object, newline included. Times are epoch seconds; `up` is
/// the kernel's figure in seconds; `load` is the three averages as reported.
pub fn writeJson(w: *Io.Writer, now_ns: i128, snap: Snapshot, users: usize) Io.Writer.Error!void {
    try w.print("{{\"time\":{d},\"since\":{d},\"up\":{d:.2},\"users\":{d},\"load\":[{d:.2},{d:.2},{d:.2}]}}\n", .{
        @divFloor(now_ns, std.time.ns_per_s), bootTime(now_ns, snap.up), snap.up, users, snap.load[0], snap.load[1], snap.load[2],
    });
}

const t = std.testing;

fn lineAt(up: u64, users: usize) ![]u8 {
    var aw: Io.Writer.Allocating = .init(t.allocator);
    errdefer aw.deinit();
    const now: localtime.Local = .{ .year = 2026, .month = 12, .day = 21, .hour = 9, .minute = 5, .second = 7, .weekday = 1, .offset = 0 };
    try writeLine(&aw.writer, now, up, users, .{ 0.05, 0.1, 3.456 });
    return aw.toOwnedSlice();
}

test "the standard line, against procps 4.0.4 on the same /proc values" {
    // Each expected text was printed by /usr/bin/uptime with /proc/uptime
    // and /proc/loadavg replaced (bwrap), 2026-12-21.
    const cases = [_]struct { up: u64, users: usize, want: []const u8 }{
        .{ .up = 0, .users = 1, .want = " 09:05:07 up 0 min,  1 user,  load average: 0.05, 0.10, 3.46\n" },
        .{ .up = 60, .users = 0, .want = " 09:05:07 up 1 min,  0 users,  load average: 0.05, 0.10, 3.46\n" },
        .{ .up = 3599, .users = 1, .want = " 09:05:07 up 59 min,  1 user,  load average: 0.05, 0.10, 3.46\n" },
        .{ .up = 3600, .users = 1, .want = " 09:05:07 up  1:00,  1 user,  load average: 0.05, 0.10, 3.46\n" },
        .{ .up = 86399, .users = 1, .want = " 09:05:07 up 23:59,  1 user,  load average: 0.05, 0.10, 3.46\n" },
        .{ .up = 86400, .users = 1, .want = " 09:05:07 up 1 day, 0 min,  1 user,  load average: 0.05, 0.10, 3.46\n" },
        .{ .up = 90000, .users = 2, .want = " 09:05:07 up 1 day,  1:00,  2 users,  load average: 0.05, 0.10, 3.46\n" },
        .{ .up = 700000, .users = 1, .want = " 09:05:07 up 8 days,  2:26,  1 user,  load average: 0.05, 0.10, 3.46\n" },
        .{ .up = 31536000, .users = 1, .want = " 09:05:07 up 365 days, 0 min,  1 user,  load average: 0.05, 0.10, 3.46\n" },
    };
    for (cases) |c| {
        const got = try lineAt(c.up, c.users);
        defer t.allocator.free(got);
        try t.expectEqualStrings(c.want, got);
    }
}

fn prettyAt(up: u64) ![]u8 {
    var aw: Io.Writer.Allocating = .init(t.allocator);
    errdefer aw.deinit();
    try writePretty(&aw.writer, up);
    return aw.toOwnedSlice();
}

test "the pretty form" {
    const cases = [_]struct { up: u64, want: []const u8 }{
        .{ .up = 0, .want = "up 0 minutes\n" },
        .{ .up = 59, .want = "up 0 minutes\n" },
        .{ .up = 60, .want = "up 1 minute\n" },
        .{ .up = 3599, .want = "up 59 minutes\n" },
        .{ .up = 3600, .want = "up 1 hour\n" },
        .{ .up = 3660, .want = "up 1 hour, 1 minute\n" },
        .{ .up = 7260, .want = "up 2 hours, 1 minute\n" },
        .{ .up = 86400, .want = "up 1 day\n" },
        .{ .up = 90000, .want = "up 1 day, 1 hour\n" },
        .{ .up = 604800, .want = "up 1 week\n" },
        .{ .up = 700000, .want = "up 1 week, 1 day, 2 hours, 26 minutes\n" },
        .{ .up = 1296000, .want = "up 2 weeks, 1 day\n" },
        .{ .up = 31536000, .want = "up 52 weeks, 1 day\n" },
    };
    for (cases) |c| {
        const got = try prettyAt(c.up);
        defer t.allocator.free(got);
        try t.expectEqualStrings(c.want, got);
    }
}

test "parse /proc text" {
    const s = try parse("77913.07 320237.45\n", "16.26 16.79 15.39 13/1956 1274422\n");
    try t.expectEqual(@as(u64, 77913), s.wholeSeconds());
    try t.expectApproxEqAbs(@as(f64, 16.79), s.load[1], 1e-9);
    try t.expectError(error.Malformed, parse("", "1 2 3"));
    try t.expectError(error.Malformed, parse("1.0 1.0", "1 2"));
    try t.expectError(error.Malformed, parse("x", "1 2 3"));
}

test "since and JSON" {
    var aw: Io.Writer.Allocating = .init(t.allocator);
    defer aw.deinit();
    try writeSince(&aw.writer, .{ .year = 2026, .month = 1, .day = 2, .hour = 3, .minute = 4, .second = 5, .weekday = 5, .offset = 0 });
    try t.expectEqualStrings("2026-01-02 03:04:05\n", aw.written());
    try t.expectEqual(@as(i64, 900), bootTime(1000 * std.time.ns_per_s, 100));
    try t.expectEqual(@as(i64, 898), bootTime(1000 * std.time.ns_per_s + 400_000_000, 101.5));
    try t.expectEqual(@as(i64, 900), bootTime(1000 * std.time.ns_per_s, 99.99));
    aw.clearRetainingCapacity();
    try writeJson(&aw.writer, 1000 * std.time.ns_per_s, .{ .up = 100.5, .load = .{ 1, 2.5, 0.125 } }, 3);
    try t.expectEqualStrings("{\"time\":1000,\"since\":899,\"up\":100.50,\"users\":3,\"load\":[1.00,2.50,0.13]}\n", aw.written());
}
