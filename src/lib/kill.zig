// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! kill: signal names and numbers, and sending a signal to a process.
//!
//! References: POSIX.1-2024 kill
//! (https://pubs.opengroup.org/onlinepubs/9799919799/utilities/kill.html);
//! signal(7), kill(2), sigqueue(3); procps-ng 4.0.4 kill(1) for the names and
//! listing formats (checked against the installed binary, see
//! docs/compatibility/kill.md).
//!
//! The names are Linux's generic numbering (1 HUP .. 31 SYS), the one
//! x86, arm, riscv and others share; `checkNumbers` stops the build on a
//! target that numbers them differently. Signal 29 is named POLL, as procps
//! prints it; IO is accepted when sending.

const std = @import("std");
const builtin = @import("builtin");
const sys = @import("../sys.zig");

/// The signals `kill -l` lists, number 1 first.
pub const listed = [_][]const u8{
    "HUP",  "INT",    "QUIT", "ILL",   "TRAP", "ABRT", "BUS",  "FPE",
    "KILL", "USR1",   "SEGV", "USR2",  "PIPE", "ALRM", "TERM", "STKFLT",
    "CHLD", "CONT",   "STOP", "TSTP",  "TTIN", "TTOU", "URG",  "XCPU",
    "XFSZ", "VTALRM", "PROF", "WINCH", "POLL", "PWR",  "SYS",
};

/// Numbers above the listed ones: the real-time range as programs see it (the
/// C library keeps the kernel's first two for itself), as in `sys`.
pub const rtmin: u8 = sys.rtmin;
pub const rtmax: u8 = sys.rtmax;

/// Names accepted when sending a signal but not listed.
const aliases = [_]struct { []const u8, u8 }{ .{ "IOT", 6 }, .{ "CLD", 17 }, .{ "IO", 29 } };

comptime {
    if (builtin.os.tag == .linux) {
        for (listed, 1..) |name, number| {
            const sig = @field(std.os.linux.SIG, if (std.mem.eql(u8, name, "POLL")) "IO" else name);
            if (@backingInt(sig) != number) @compileError("kill: this target numbers SIG" ++ name ++ " differently");
        }
    }
}

/// The name of signal `number` (1 to 31), without "SIG"; null otherwise.
pub fn nameOf(number: u32) ?[]const u8 {
    if (number == 0 or number > listed.len) return null;
    return listed[number - 1];
}

fn withoutPrefix(text: []const u8) []const u8 {
    if (text.len > 3 and std.ascii.eqlIgnoreCase(text[0..3], "SIG")) return text[3..];
    return text;
}

/// The number of a listed signal named `text` ("HUP", "sighup"); null for any
/// other text, including numbers and the aliases.
pub fn listedNumber(text: []const u8) ?u8 {
    const name = withoutPrefix(text);
    for (listed, 1..) |n, number| {
        if (std.ascii.eqlIgnoreCase(n, name)) return @intCast(number);
    }
    return null;
}

/// The signal a user means by `text`, for sending: a decimal number (0 to 255,
/// the kernel refuses what it does not know), a listed name or alias with or
/// without "SIG" in any case, or RTMIN, RTMAX, RTMIN+N, RTMAX-N.
pub fn parseSignal(text: []const u8) ?u8 {
    if (text.len == 0) return null;
    if (std.ascii.isDigit(text[0])) {
        const n = std.fmt.parseInt(u16, text, 10) catch return null;
        return if (n <= 255) @intCast(n) else null;
    }
    if (listedNumber(text)) |n| return n;
    const name = withoutPrefix(text);
    for (aliases) |a| {
        if (std.ascii.eqlIgnoreCase(a[0], name)) return a[1];
    }
    for ([_]struct { []const u8, u8, u8 }{ .{ "RTMIN", rtmin, '+' }, .{ "RTMAX", rtmax, '-' } }) |rt| {
        if (name.len < rt[0].len or !std.ascii.eqlIgnoreCase(name[0..rt[0].len], rt[0])) continue;
        const rest = name[rt[0].len..];
        if (rest.len == 0) return rt[1];
        if (rest.len < 2 or rest[0] != rt[2]) return null;
        const off = std.fmt.parseInt(u8, rest[1..], 10) catch return null;
        if (off > rtmax - rtmin) return null;
        return if (rt[2] == '+') rt[1] + off else rt[1] - off;
    }
    return null;
}

/// What `kill -l OPERAND` answers.
pub const Conversion = union(enum) { name: []const u8, number: u8, unknown };

/// `kill -l`'s conversion: a signal number, or an exit status above 128 as a
/// shell reports a process killed by a signal (POSIX), becomes the name;
/// a name becomes the number. Zero and numbers past 31 are unknown.
pub fn convert(text: []const u8) Conversion {
    if (text.len > 0 and std.ascii.isDigit(text[0])) {
        const n = std.fmt.parseInt(u16, text, 10) catch return .unknown;
        if (nameOf(n)) |name| return .{ .name = name };
        if (n > 128) if (nameOf(n - 128)) |name| return .{ .name = name };
        return .unknown;
    }
    if (listedNumber(text)) |n| return .{ .number = n };
    return .unknown;
}

pub const PidError = error{ Invalid, OutOfRange };

/// A process ID as strtol(3) reads it, whole: optional white space and sign,
/// then decimal digits. Process group IDs are negative.
pub fn parsePid(text: []const u8) PidError!i64 {
    var t = text;
    while (t.len > 0 and std.ascii.isWhitespace(t[0])) t = t[1..];
    if (t.len == 0) return error.Invalid;
    const negative = t[0] == '-';
    if (t[0] == '-' or t[0] == '+') t = t[1..];
    if (t.len == 0) return error.Invalid;
    for (t) |c| if (!std.ascii.isDigit(c)) return error.Invalid;
    const magnitude = std.fmt.parseInt(i64, t, 10) catch return error.OutOfRange;
    return if (negative) -magnitude else magnitude;
}

/// A value for `--queue`, read as `parsePid` reads a number, within i32.
pub fn parseValue(text: []const u8) PidError!i32 {
    const n = try parsePid(text);
    return std.math.cast(i32, n) orelse error.OutOfRange;
}

/// errno of the failure, as strerror text with `sys.strerror`.
pub const Failure = struct { errno: u16 };

/// Send `signal` to `pid` (a process group when negative, as kill(2) says),
/// with `value` attached when given. A `pid` that does not fit a pid_t names
/// no process (ESRCH). The result is null on success, else the errno.
pub fn send(pid: i64, signal: u8, value: ?i32) ?u16 {
    const id = std.math.cast(i32, pid) orelse return 3;
    const result = if (value) |v| sys.sigqueue(id, signal, v) else sys.kill(id, signal);
    result catch return sys.errno();
    return null;
}

test "listed names and numbers agree" {
    try std.testing.expectEqualStrings("HUP", nameOf(1).?);
    try std.testing.expectEqualStrings("SYS", nameOf(31).?);
    try std.testing.expectEqualStrings("POLL", nameOf(29).?);
    try std.testing.expect(nameOf(0) == null);
    try std.testing.expect(nameOf(32) == null);
    for (listed, 1..) |name, number| try std.testing.expectEqual(@as(u8, @intCast(number)), listedNumber(name).?);
}

test "parseSignal" {
    const t = std.testing;
    try t.expectEqual(@as(?u8, 15), parseSignal("TERM"));
    try t.expectEqual(@as(?u8, 15), parseSignal("sigterm"));
    try t.expectEqual(@as(?u8, 15), parseSignal("15"));
    try t.expectEqual(@as(?u8, 0), parseSignal("0"));
    try t.expectEqual(@as(?u8, 6), parseSignal("IOT"));
    try t.expectEqual(@as(?u8, 29), parseSignal("IO"));
    try t.expectEqual(@as(?u8, 17), parseSignal("CLD"));
    try t.expectEqual(@as(?u8, rtmin), parseSignal("RTMIN"));
    try t.expectEqual(@as(?u8, rtmin + 3), parseSignal("RTMIN+3"));
    try t.expectEqual(@as(?u8, rtmax - 3), parseSignal("rtmax-3"));
    try t.expect(parseSignal("RTMAX+1") == null);
    try t.expect(parseSignal("RTMIN+99") == null);
    try t.expect(parseSignal("256") == null);
    try t.expect(parseSignal("FOO") == null);
    try t.expect(parseSignal("") == null);
    try t.expect(parseSignal("SIG") == null);
    try t.expect(parseSignal("9x") == null);
}

test "convert, as kill -l" {
    const t = std.testing;
    try t.expectEqualStrings("KILL", convert("9").name);
    try t.expectEqualStrings("KILL", convert("137").name);
    try t.expectEqualStrings("BUS", convert("007").name);
    try t.expectEqual(@as(u8, 1), convert("hup").number);
    try t.expectEqual(@as(u8, 1), convert("SIGHUP").number);
    try t.expectEqual(Conversion.unknown, convert("0"));
    try t.expectEqual(Conversion.unknown, convert("32"));
    try t.expectEqual(Conversion.unknown, convert("128"));
    try t.expectEqual(Conversion.unknown, convert("IOT"));
    try t.expectEqual(Conversion.unknown, convert("+9"));
    try t.expectEqual(Conversion.unknown, convert(""));
}

test "parsePid" {
    const t = std.testing;
    try t.expectEqual(@as(i64, 123), try parsePid("123"));
    try t.expectEqual(@as(i64, -123), try parsePid("-123"));
    try t.expectEqual(@as(i64, 5), try parsePid("+5"));
    try t.expectEqual(@as(i64, 5), try parsePid(" 5"));
    try t.expectEqual(@as(i64, 2147483648), try parsePid("2147483648"));
    try t.expectError(error.Invalid, parsePid(""));
    try t.expectError(error.Invalid, parsePid("-"));
    try t.expectError(error.Invalid, parsePid("1x"));
    try t.expectError(error.Invalid, parsePid("0x1"));
    try t.expectError(error.Invalid, parsePid("1e3"));
    try t.expectError(error.OutOfRange, parsePid("99999999999999999999"));
    try t.expectError(error.OutOfRange, parseValue("2147483648"));
}

test "signal 0 reaches this process, and a huge pid names none" {
    try std.testing.expect(send(sys.getpid(), 0, null) == null);
    try std.testing.expectEqual(@as(?u16, 3), send(2147483648, 0, null));
}
