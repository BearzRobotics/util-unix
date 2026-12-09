// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! Who is logged in, as utmp records, for systems that do or do not keep utmp.
//!
//! In order:
//!
//! 1. the utmp file, when it has any record;
//! 2. the session files of systemd-logind or elogind;
//! 3. the terminals that processes are attached to (/proc).
//!
//! Where systemd is the init system, logind knows every login and 3 is not
//! used. elogind beside another init knows only the logins made through its PAM
//! module, so there 2 and 3 are put together. musl keeps no utmp, so a musl
//! system with dinit and no elogind rests on 3 alone.
//!
//! The session files are marked private by systemd; the supported interfaces
//! need libsystemd or D-Bus, which these programs do without.
//!
//! References: utmp(5), proc(5) (stat, and btime in /proc/stat), and the
//! session files of systemd 257 and elogind as they appear.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const utmp = @import("utmp.zig");
const fsown = @import("fsown.zig");
const userdb = @import("userdb.zig");

pub const Roots = struct {
    utmp: []const u8 = utmp.default_path,
    sessions: []const u8 = "/run/systemd/sessions",
    /// Present when systemd is the init system (sd_booted(3)).
    systemd: []const u8 = "/run/systemd/system",
    proc: []const u8 = "/proc",
    dev: []const u8 = "/dev",
    sys_char: []const u8 = "/sys/dev/char",
};

/// One login, however it was found.
const Entry = struct {
    user: []const u8,
    line: []const u8,
    host: []const u8 = "",
    pid: i32,
    time: i64,

    fn earlier(_: void, a: Entry, b: Entry) bool {
        return a.time < b.time;
    }
};

/// The records, in utmp's layout; the caller frees them with `gpa`. An error is
/// a utmp file that is there and cannot be read.
pub fn load(io: Io, gpa: Allocator, db: *const userdb.Db, roots: Roots) ![]u8 {
    if (utmp.load(io, gpa, roots.utmp)) |data| {
        if (utmp.count(data) > 0) return data;
        gpa.free(data);
    } else |e| if (e != error.FileNotFound) return e;

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var entries: std.ArrayList(Entry) = .empty;
    const logind = try fromSessionFiles(io, arena, roots.sessions, &entries);
    const complete = logind and exists(io, roots.systemd);
    if (!complete) try fromProcesses(io, arena, db, roots, &entries);
    std.mem.sort(Entry, entries.items, {}, Entry.earlier);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    if (bootTime(io, arena, roots.proc)) |boot| try append(&out, gpa, .boot_time, .{ .user = "reboot", .line = "~", .pid = 0, .time = boot });
    for (entries.items) |entry| try append(&out, gpa, .user_process, entry);
    return out.toOwnedSlice(gpa);
}

fn append(out: *std.ArrayList(u8), gpa: Allocator, kind: utmp.Type, entry: Entry) Allocator.Error!void {
    const endian = @import("builtin").cpu.arch.endian();
    var r: [utmp.record_size]u8 = @splat(0);
    std.mem.writeInt(i16, r[0..2], @backingInt(kind), endian);
    std.mem.writeInt(i32, r[4..8], entry.pid, endian);
    put(r[8..40], entry.line);
    put(r[44..76], entry.user);
    put(r[76..][0..utmp.host_size], entry.host);
    const seconds: u32 = std.math.cast(u32, entry.time) orelse 0;
    utmp.putTime(utmp.native, &r, @bitCast(seconds));
    try out.appendSlice(gpa, &r);
}

fn put(to: []u8, text: []const u8) void {
    const n = @min(to.len, text.len);
    @memcpy(to[0..n], text[0..n]);
}

fn exists(io: Io, path: []const u8) bool {
    Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

/// A small file whole. The files of /proc and /sys do not say how long they are,
/// so it is read to its end.
fn read(io: Io, arena: Allocator, dir: []const u8, name: []const u8) ?[]const u8 {
    const path = std.fs.path.join(arena, &.{ dir, name }) catch return null;
    const file = Io.Dir.cwd().openFile(io, path, .{}) catch return null;
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var reader = file.readerStreaming(io, &buffer);
    // /proc/stat has a line per processor and a long one of interrupt counts
    return reader.interface.allocRemaining(arena, .limited(1 << 22)) catch null;
}

/// Add the user sessions that have a terminal or a seat. False when there is no
/// such directory.
fn fromSessionFiles(io: Io, arena: Allocator, path: []const u8, entries: *std.ArrayList(Entry)) Allocator.Error!bool {
    var dir = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch return false;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |found| {
        // beside each session is a FIFO, NAME.ref: opening one would block
        if (found.kind != .file) continue;
        const text = read(io, arena, path, found.name) orelse continue;
        if (!std.mem.startsWith(u8, value(text, "CLASS") orelse "", "user")) continue;
        if (std.mem.eql(u8, value(text, "STATE") orelse "", "closing")) continue;
        const user = value(text, "USER") orelse continue;
        const tty = value(text, "TTY");
        const line = tty orelse value(text, "SEAT") orelse continue;
        const host = value(text, if (tty != null) "REMOTE_HOST" else "DISPLAY") orelse "";
        const pid = std.fmt.parseInt(i32, value(text, "LEADER") orelse "0", 10) catch 0;
        const micros = std.fmt.parseInt(i64, value(text, "REALTIME") orelse "0", 10) catch 0;
        try entries.append(arena, .{ .user = user, .line = line, .host = host, .pid = pid, .time = @divTrunc(micros, 1_000_000) });
    }
    return true;
}

/// The value of `KEY=value` in `text`, if it is there and not empty.
fn value(text: []const u8, key: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len > key.len + 1 and line[key.len] == '=' and std.mem.startsWith(u8, line, key)) return line[key.len + 1 ..];
    }
    return null;
}

fn bootTime(io: Io, arena: Allocator, proc: []const u8) ?i64 {
    const text = read(io, arena, proc, "stat") orelse return null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "btime ")) return std.fmt.parseInt(i64, line["btime ".len..], 10) catch null;
    }
    return null;
}

const Process = struct {
    pid: i32,
    comm: []const u8,
    session: i32,
    tty: u32,
    /// Clock ticks after boot; there are 100 in a second.
    start: u64,
};

/// The fields of /proc/PID/stat that matter here. The name is in parentheses
/// and may hold spaces and parentheses itself.
fn parseStat(text: []const u8) ?Process {
    const open = std.mem.indexOfScalar(u8, text, '(') orelse return null;
    const close = std.mem.lastIndexOfScalar(u8, text, ')') orelse return null;
    if (close < open) return null;
    var p: Process = .{
        .pid = std.fmt.parseInt(i32, std.mem.trim(u8, text[0..open], " "), 10) catch return null,
        .comm = text[open + 1 .. close],
        .session = undefined,
        .tty = undefined,
        .start = undefined,
    };
    var fields = std.mem.tokenizeAny(u8, text[close + 1 ..], " \n");
    var n: usize = 3; // proc(5) numbers the state, which comes first, 3
    while (fields.next()) |f| : (n += 1) {
        switch (n) {
            6 => p.session = std.fmt.parseInt(i32, f, 10) catch return null,
            7 => p.tty = @bitCast(std.fmt.parseInt(i32, f, 10) catch return null),
            22 => {
                p.start = std.fmt.parseInt(u64, f, 10) catch return null;
                return p;
            },
            else => {},
        }
    }
    return null;
}

/// A program that waits for somebody to log in, so its terminal has nobody yet.
fn waitsForLogin(comm: []const u8) bool {
    return std.mem.endsWith(u8, comm, "getty") or std.mem.eql(u8, comm, "login");
}

/// The terminal's name under /dev, from its device number.
fn terminalName(io: Io, arena: Allocator, sys_char: []const u8, tty: u32) Allocator.Error!?[]const u8 {
    const major = (tty >> 8) & 0xfff;
    const minor = (tty & 0xff) | ((tty >> 12) & 0xfff00);
    // /dev/console and its kin are not where anybody logs in
    if (major == 0 or major == 5) return null;
    if (major >= 136 and major <= 143) return try std.fmt.allocPrint(arena, "pts/{d}", .{(major - 136) * 256 + minor});
    const uevent = try std.fmt.allocPrint(arena, "{d}:{d}/uevent", .{ major, minor });
    const text = read(io, arena, sys_char, uevent) orelse return null;
    return value(text, "DEVNAME");
}

const Terminal = struct {
    tty: u32,
    /// The session leader, once seen.
    leader: i32 = 0,
    /// The first process of somebody logged in, in ticks after boot.
    since: ?u64 = null,
    /// `login` is or was waiting on it.
    through_login: bool = false,
};

/// A display server runs as root on a console that nobody logged in to; a root
/// login on a console goes through `login`.
fn countsAsLogin(line: []const u8, owner: u32, through_login: bool) bool {
    return owner != 0 or through_login or std.mem.startsWith(u8, line, "pts/");
}

/// Add one entry for each terminal in use that is not listed yet.
fn fromProcesses(io: Io, arena: Allocator, db: *const userdb.Db, roots: Roots, entries: *std.ArrayList(Entry)) Allocator.Error!void {
    var dir = Io.Dir.cwd().openDir(io, roots.proc, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var terminals: std.ArrayList(Terminal) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch null) |found| {
        _ = std.fmt.parseInt(u31, found.name, 10) catch continue;
        const stat = try std.fmt.allocPrint(arena, "{s}/stat", .{found.name});
        const p = parseStat(read(io, arena, roots.proc, stat) orelse continue) orelse continue;
        if (p.tty == 0) continue;
        const terminal = for (terminals.items) |*t| {
            if (t.tty == p.tty) break t;
        } else new: {
            try terminals.append(arena, .{ .tty = p.tty });
            break :new &terminals.items[terminals.items.len - 1];
        };
        if (p.pid == p.session) terminal.leader = p.pid;
        if (std.mem.eql(u8, p.comm, "login")) terminal.through_login = true;
        if (!waitsForLogin(p.comm)) terminal.since = @min(terminal.since orelse p.start, p.start);
    }
    const boot = bootTime(io, arena, roots.proc) orelse 0;
    for (terminals.items) |t| {
        const since = t.since orelse continue;
        const line = try terminalName(io, arena, roots.sys_char, t.tty) orelse continue;
        for (entries.items) |e| {
            if (std.mem.eql(u8, e.line, line)) break;
        } else {
            const device = try std.fs.path.join(arena, &.{ roots.dev, line });
            // login and the terminal emulators give the terminal to its user
            const owner = (fsown.statAt(Io.Dir.cwd(), device, true) catch continue).uid;
            if (!countsAsLogin(line, owner, t.through_login)) continue;
            const user = if (db.userById(owner)) |pw| pw.name else try std.fmt.allocPrint(arena, "{d}", .{owner});
            try entries.append(arena, .{ .user = user, .line = line, .pid = t.leader, .time = boot + @as(i64, @intCast(since / 100)) });
        }
    }
}

test "the fields of a stat line, whatever the name holds" {
    const p = parseStat("42 (a) b) (c) S 1 42 40 34816 42 4194560 1 2 3 4 5 6 7 8 20 0 1 0 12345 99 1\n").?;
    try std.testing.expectEqual(@as(i32, 42), p.pid);
    try std.testing.expectEqualStrings("a) b) (c", p.comm);
    try std.testing.expectEqual(@as(i32, 40), p.session);
    try std.testing.expectEqual(@as(u32, 34816), p.tty);
    try std.testing.expectEqual(@as(u64, 12345), p.start);
    try std.testing.expect(parseStat("42 (x) S 1 2") == null);
    try std.testing.expect(parseStat("junk") == null);
}

test "a console held by root without login is nobody's" {
    try std.testing.expect(!countsAsLogin("tty7", 0, false));
    try std.testing.expect(countsAsLogin("tty1", 0, true));
    try std.testing.expect(countsAsLogin("tty7", 1000, false));
    try std.testing.expect(countsAsLogin("pts/0", 0, false));
}

test "sessions from files and from processes" {
    const t = std.testing;
    const io = t.io;
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    for ([_][]const u8{ "sessions", "proc/100", "proc/101", "proc/200", "proc/300", "sys/4:1", "dev/pts" }) |d| try tmp.dir.createDirPath(io, d);
    const files = [_][2][]const u8{
        .{ "sessions/2", "CLASS=user\nSTATE=active\nUSER=ann\nSEAT=seat0\nDISPLAY=:0\nLEADER=7\nREALTIME=1000000500\n" },
        .{ "sessions/3", "CLASS=manager\nUSER=ann\nTTY=tty9\n" },
        .{ "sessions/4", "CLASS=user\nSTATE=closing\nUSER=bob\nTTY=pts/9\n" },
        .{ "proc/stat", "cpu 1 2\nbtime 500\n" },
        // a login on pts/3: login itself, then the shell
        .{ "proc/100/stat", "100 (login) S 1 100 100 34819 0 0 0 0 0 0 0 0 0 0 20 0 1 0 1000 0 0\n" },
        .{ "proc/101/stat", "101 (sh) S 100 101 100 34819 0 0 0 0 0 0 0 0 0 0 20 0 1 0 2000 0 0\n" },
        // nobody yet on tty1
        .{ "proc/200/stat", "200 (agetty) S 1 200 200 1025 0 0 0 0 0 0 0 0 0 0 20 0 1 0 100 0 0\n" },
        // no terminal
        .{ "proc/300/stat", "300 (daemon) S 1 300 300 0 0 0 0 0 0 0 0 0 0 0 20 0 1 0 100 0 0\n" },
        .{ "sys/4:1/uevent", "MAJOR=4\nMINOR=1\nDEVNAME=tty1\n" },
        .{ "dev/pts/3", "" },
        .{ "dev/tty1", "" },
    };
    for (files) |f| try tmp.dir.writeFile(io, .{ .sub_path = f[0], .data = f[1] });

    var arena_state = std.heap.ArenaAllocator.init(t.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const base = buf[0..try tmp.dir.realPath(io, &buf)];
    const under = struct {
        fn f(arena: Allocator, b: []const u8, name: []const u8) ![]const u8 {
            return std.fs.path.join(arena, &.{ b, name });
        }
    }.f;
    const roots: Roots = .{
        .utmp = try under(a, base, "none"),
        .sessions = try under(a, base, "sessions"),
        .systemd = try under(a, base, "none"),
        .proc = try under(a, base, "proc"),
        .dev = try under(a, base, "dev"),
        .sys_char = try under(a, base, "sys"),
    };
    var db = try userdb.Db.load(io, t.allocator, .{});
    defer db.deinit();

    // without systemd as init: the seat from the files, the terminal from /proc
    const data = try load(io, t.allocator, &db, roots);
    defer t.allocator.free(data);
    try t.expectEqual(@as(usize, 3), utmp.count(data));
    try t.expectEqual(utmp.Type.boot_time, utmp.record(data, 0).?.kind);
    try t.expectEqual(@as(i64, 500), utmp.record(data, 0).?.time);
    const shell = utmp.record(data, 1).?;
    try t.expectEqualStrings("pts/3", shell.line);
    try t.expectEqual(@as(i32, 100), shell.pid);
    try t.expectEqual(@as(i64, 520), shell.time);
    const seat = utmp.record(data, 2).?;
    try t.expectEqualStrings("ann", seat.user);
    try t.expectEqualStrings("seat0", seat.line);
    try t.expectEqualStrings(":0", seat.host);
    try t.expectEqual(@as(i64, 1000), seat.time);

    // with systemd, its files are the whole list
    var booted = roots;
    booted.systemd = roots.sessions;
    const only = try load(io, t.allocator, &db, booted);
    defer t.allocator.free(only);
    try t.expectEqual(@as(usize, 2), utmp.count(only));
}
