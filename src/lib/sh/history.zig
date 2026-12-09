// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! Command history (`HISTSIZE`, `HISTFILE`) and the `fc` utility.
//!
//! References: POSIX.1-2024 `fc` and the shell variables HISTFILE/HISTSIZE
//! (XCU 2.5.3). Output formats and diagnostics follow FreeBSD sh, which has
//! `fc` where dash has none: `fc -l` prints "%5d %s"; `fc -ln` the bare
//! command. A command is entered in the history before it runs (and saved
//! then if the shell may be replaced), and `fc` leaves out the line it is
//! running from, so it never lists itself and `-1` is the previous command.
//!
//! `history` (bash/csh) and `!` expansion are not POSIX and are not provided.

const std = @import("std");
const numparse = @import("../num.zig");
const sys = @import("../../sys.zig");
const osio = @import("osio.zig");
const shell = @import("shell.zig");
const exec = @import("exec.zig");
const builtins = @import("builtins.zig");
const Shell = shell.Shell;
const Allocator = std.mem.Allocator;

pub const default_size: usize = 128;

pub const History = struct {
    gpa: Allocator,
    entries: std.ArrayList([]u8) = .empty,
    /// Number of the oldest entry (numbers never repeat).
    first: u64 = 1,
    max: usize = default_size,
    /// Hash of the path loaded, and the number of the first entry made after.
    loaded_from: u64 = 0,
    session_start: u64 = 1,

    pub fn init(gpa: Allocator) History {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *History) void {
        for (self.entries.items) |e| self.gpa.free(e);
        self.entries.deinit(self.gpa);
    }

    /// Number the next entry will get.
    pub fn nextNumber(self: *const History) u64 {
        return self.first + self.entries.items.len;
    }

    pub fn setMax(self: *History, n: usize) void {
        self.max = @max(n, 1);
        self.trim();
    }

    fn trim(self: *History) void {
        while (self.entries.items.len > self.max) {
            self.gpa.free(self.entries.orderedRemove(0));
            self.first += 1;
        }
    }

    /// Enter a command (trailing newlines removed; empty and blank lines are
    /// not entered; a line equal to the previous one is not repeated).
    pub fn add(self: *History, line: []const u8) Allocator.Error!void {
        const t = std.mem.trimEnd(u8, line, "\n");
        if (std.mem.trim(u8, t, " \t\n").len == 0) return;
        // like FreeBSD sh (libedit unique mode): a line equal to the newest one is not repeated
        if (self.entries.items.len > 0 and std.mem.eql(u8, self.entries.items[self.entries.items.len - 1], t)) return;
        const copy = try self.gpa.dupe(u8, t);
        errdefer self.gpa.free(copy);
        try self.entries.append(self.gpa, copy);
        self.trim();
    }

    pub fn get(self: *const History, number: u64) ?[]const u8 {
        if (number < self.first) return null;
        const i = number - self.first;
        if (i >= self.entries.items.len) return null;
        return self.entries.items[i];
    }

    pub fn lines(self: *const History) []const []u8 {
        return self.entries.items;
    }

    /// Read the history file at `path`. A missing file is not an error, and
    /// anything but a regular file is left alone: opening a FIFO would wait
    /// for a writer, and a device may never end.
    pub fn load(self: *History, path: []const u8) void {
        defer {
            // what is entered from now on is this session's, to be saved
            self.loaded_from = std.hash.Wyhash.hash(0, path);
            self.session_start = self.nextNumber();
        }
        const info = sys.stat(path, true) catch return;
        if (info.kind != .file) return;
        const fd = sys.open(path, .{ .cloexec = true }, 0) catch return;
        defer sys.close(fd);
        self.read(fd) catch return;
    }

    /// Enter the commands of the open history file `fd` (one per line; `\n`
    /// for an embedded newline, `\\` for a backslash).
    fn read(self: *History, fd: i32) (Allocator.Error || sys.Error || error{TooLarge})!void {
        var data: std.ArrayList(u8) = .empty;
        defer data.deinit(self.gpa);
        try sys.readToEnd(self.gpa, fd, &data, max_file_bytes);
        var it = std.mem.splitScalar(u8, data.items, '\n');
        while (it.next()) |raw| {
            if (raw.len == 0) continue;
            var line: std.ArrayList(u8) = .empty;
            defer line.deinit(self.gpa);
            var i: usize = 0;
            while (i < raw.len) : (i += 1) {
                if (raw[i] == '\\' and i + 1 < raw.len) {
                    i += 1;
                    try line.append(self.gpa, if (raw[i] == 'n') '\n' else raw[i]);
                } else try line.append(self.gpa, raw[i]);
            }
            try self.add(line.items);
        }
    }

    pub const SaveError = Allocator.Error || sys.Error || error{ NotRegularFile, TooLarge, FileChanging };

    /// Save the history to `path`. The file may be shared: under a lock, it is
    /// read again and this session's commands are added to what it holds now,
    /// and the result replaces it in one step, readable by its owner only. A
    /// symbolic link stays, and the file it names is replaced. Saving to a
    /// character device such as /dev/null does nothing. When `sys` failed,
    /// `sys.errno` says why; the old file is then still whole.
    pub fn save(self: *History, io: std.Io, path: []const u8, durable: bool) SaveError!void {
        var link_buf: [2][4096]u8 = undefined;
        const target = try followLinks(io, path, &link_buf);
        if (sys.stat(target, true)) |info| {
            if (info.kind == .char) return;
            if (info.kind != .file) return error.NotRegularFile;
        } else |_| if (sys.errno() != sys.E_NOENT) return error.Sys;

        const lock = try lockFile(target);
        defer sys.close(lock);
        const info = try sys.fstat(lock);

        var merged = History.init(self.gpa);
        defer merged.deinit();
        merged.max = self.max;
        // into another file than the one loaded goes everything
        const whole = self.loaded_from != std.hash.Wyhash.hash(0, path);
        try merged.read(lock);
        const start: usize = if (whole) 0 else @intCast(@min(self.session_start -| self.first, self.entries.items.len));
        for (self.entries.items[start..]) |e| try merged.add(e);

        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(self.gpa);
        for (merged.entries.items) |e| {
            for (e) |c| switch (c) {
                '\n' => try out.appendSlice(self.gpa, "\\n"),
                '\\' => try out.appendSlice(self.gpa, "\\\\"),
                else => try out.append(self.gpa, c),
            };
            try out.append(self.gpa, '\n');
        }

        const temp = try std.fmt.allocPrint(self.gpa, "{s}.{d}.tmp", .{ target, sys.getpid() });
        defer self.gpa.free(temp);
        const fd = try sys.open(temp, .{ .read = false, .write = true, .create = true, .excl = true, .cloexec = true }, 0o600);
        var keep = false;
        defer if (!keep) osio.unlink(io, temp);
        {
            defer sys.close(fd);
            // someone else's file (a shell run through su keeps HOME) stays theirs
            if (info.uid != sys.geteuid()) try sys.fchown(fd, info.uid, info.gid);
            try sys.writeAll(fd, out.items);
            if (durable) try sys.fsync(fd);
        }
        try osio.rename(io, temp, target);
        keep = true;
        // these are in the file now: a later save must not add them again
        self.loaded_from = std.hash.Wyhash.hash(0, path);
        self.session_start = self.nextNumber();
    }

    /// Whether commands have been entered since the history was last saved.
    pub fn unsaved(self: *const History) bool {
        return self.nextNumber() > self.session_start;
    }
};

/// A new file of this user's alone for an editor: `$TMPDIR/sh-KIND.PID.RANDOM`.
/// It is created exclusively: a file or link someone else made under the name
/// is never opened.
pub fn tempFile(sh: *Shell, a: Allocator, kind: []const u8) (Allocator.Error || sys.Error)!struct { path: []const u8, fd: i32 } {
    const dir = sh.getVar("TMPDIR") orelse "/tmp";
    var tries: usize = 0;
    while (true) : (tries += 1) {
        const path = try std.fmt.allocPrint(a, "{s}/sh-{s}.{d}.{x:0>8}", .{ dir, kind, sys.getpid(), osio.random32(sh.env.io) });
        const fd = sys.open(path, .{ .read = false, .write = true, .create = true, .excl = true, .cloexec = true }, 0o600) catch |e| {
            if (sys.errno() == sys.E_EXIST and tries < 100) continue;
            return e;
        };
        return .{ .path = path, .fd = fd };
    }
}

/// What came of editing a text.
pub const Edited = union(enum) {
    /// What the editor left in the file.
    text: []const u8,
    /// The editor's status, which was not 0: nothing it left may be run.
    failed: u8,
    /// A system error; `path` is null when no file could be made.
    system: struct { step: enum { create, write, read }, path: ?[]const u8, errno: u16 },
};

/// Put `text` in a temporary file, run `editor` (shell text, to which the
/// file's name is added) on it and read it back. For `fc` and vi `v`; the file
/// is removed.
pub fn editText(sh: *Shell, a: Allocator, kind: []const u8, editor: []const u8, text: []const u8) Allocator.Error!Edited {
    const temp = tempFile(sh, a, kind) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Sys => return .{ .system = .{ .step = .create, .path = null, .errno = sys.errno() } },
    };
    defer osio.unlink(sh.env.io, temp.path);
    {
        defer sys.close(temp.fd);
        sys.writeAll(temp.fd, text) catch return .{ .system = .{ .step = .write, .path = temp.path, .errno = sys.errno() } };
    }
    const quoted = try builtins.quoteSingle(a, temp.path);
    const command = try std.fmt.allocPrint(a, "{s} {s}", .{ editor, quoted });
    const status = try exec.runSource(sh, command, .{});
    if (status != 0) return .{ .failed = status };
    const fd = sys.open(temp.path, .{ .cloexec = true }, 0) catch return .{ .system = .{ .step = .read, .path = temp.path, .errno = sys.errno() } };
    defer sys.close(fd);
    var data: std.ArrayList(u8) = .empty;
    sys.readToEnd(a, fd, &data, sys.max_script_bytes) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        // part of the commands must not run as if it were all of them
        error.Sys, error.TooLarge => return .{ .system = .{ .step = .read, .path = temp.path, .errno = sys.errno() } },
    };
    return .{ .text = data.items };
}

/// The most of a history file that is read.
const max_file_bytes = 32 << 20;

/// The file `path` stands for once final symbolic links are followed.
fn followLinks(io: std.Io, path: []const u8, bufs: *[2][4096]u8) History.SaveError![]const u8 {
    var current = path;
    var hops: usize = 0;
    while (hops < 16) : (hops += 1) {
        const info = sys.stat(current, false) catch return current;
        if (info.kind != .symlink) return current;
        var text_buf: [4096]u8 = undefined;
        const text = try osio.readlink(io, current, &text_buf);
        // `current` may be in the other buffer: write into this one
        const next = &bufs[hops % 2];
        const dir_len = if (text.len > 0 and text[0] == '/') 0 else if (std.mem.lastIndexOfScalar(u8, current, '/')) |at| at + 1 else 0;
        if (dir_len + text.len > next.len) return error.NotRegularFile;
        @memcpy(next[0..dir_len], current[0..dir_len]);
        @memcpy(next[dir_len..][0..text.len], text);
        current = next[0 .. dir_len + text.len];
    }
    return error.NotRegularFile;
}

/// Open the file at `path`, creating it, and take its lock. The one locked is
/// the one there now: another shell may have replaced it while this waited.
fn lockFile(path: []const u8) History.SaveError!i32 {
    var tries: usize = 0;
    while (tries < 20) : (tries += 1) {
        const fd = try sys.open(path, .{ .read = true, .write = true, .create = true, .cloexec = true }, 0o600);
        errdefer sys.close(fd);
        try sys.lockExclusive(fd);
        const held = try sys.fstat(fd);
        const there = try sys.stat(path, true);
        if (held.ino == there.ino and held.dev == there.dev) return fd;
        sys.close(fd);
    }
    return error.FileChanging;
}

// --- fc ----------------------------------------------------------------------

const Resolve = union(enum) { num: u64, not_found, none };

/// Resolve an `fc` operand to an entry number.
fn resolveOperand(h: *const History, op: []const u8) Resolve {
    const last = h.nextNumber() -| 1;
    if (numparse.parseInt(i64, op, 10)) |n| {
        if (n > 0) return .{ .num = @intCast(n) };
        const back: u64 = @abs(n);
        if (back == 0) return .{ .num = last };
        if (back > h.entries.items.len) return .{ .num = h.first };
        return .{ .num = last + 1 - back };
    } else |_| {}
    var i = h.entries.items.len;
    while (i > 0) {
        i -= 1;
        if (std.mem.startsWith(u8, h.entries.items[i], op)) return .{ .num = h.first + i };
    }
    return .not_found;
}

fn clamp(h: *const History, n: u64) u64 {
    const last = h.nextNumber() -| 1;
    return @min(@max(n, h.first), last);
}

pub fn fcCmd(sh: *Shell, a: Allocator, args: []const []const u8) u8 {
    const real = sh.history orelse {
        sh.diagCmdK(.history_error, null, "fc", "history not active", .{});
        return 1;
    };
    // The command line that runs `fc` is already the newest entry: hide it.
    var view = real.*;
    if (sh.hist_pending and view.entries.items.len > 0) view.entries.items.len -= 1;
    const h = &view;
    const options = switch (fcOptions(sh, args)) {
        .ok => |o| o,
        .failed => |status| return status,
    };
    const operands = args[options.first_operand..];
    if (h.entries.items.len == 0) {
        if (options.list) return 0;
        sh.diagCmdK(.history_error, null, "fc", "history is empty", .{});
        return 1;
    }
    if (options.substitute) return rerun(sh, a, h, operands);
    const range = switch (selectRange(sh, h, operands, options)) {
        .ok => |r| r,
        .failed => |status| return status,
    };
    if (options.list) return listRange(sh, a, h, range, options.numbers) catch |oe| sh.oom(oe);
    return editRange(sh, a, h, range, options.editor) catch |oe| sh.oom(oe);
}

const FcOptions = struct {
    list: bool = false,
    numbers: bool = true,
    reverse: bool = false,
    /// `-s`, or `-e -`: run again without an editor.
    substitute: bool = false,
    editor: ?[]const u8 = null,
    first_operand: usize = 1,
};

fn fcOptions(sh: *Shell, args: []const []const u8) union(enum) { ok: FcOptions, failed: u8 } {
    var options: FcOptions = .{};
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--")) {
            i += 1;
            break;
        }
        if (arg.len < 2 or arg[0] != '-') break;
        // A negative number is an operand, not an option.
        if (std.ascii.isDigit(arg[1])) break;
        var j: usize = 1;
        while (j < arg.len) : (j += 1) {
            switch (arg[j]) {
                'l' => options.list = true,
                'n' => options.numbers = false,
                'r' => options.reverse = true,
                's' => options.substitute = true,
                'e' => {
                    if (j + 1 < arg.len) {
                        options.editor = arg[j + 1 ..];
                    } else {
                        i += 1;
                        if (i >= args.len) {
                            sh.diagCmdK(.usage, null, "fc", "option requires an argument -- e", .{});
                            return .{ .failed = 2 };
                        }
                        options.editor = args[i];
                    }
                    j = arg.len;
                },
                else => {
                    sh.diagCmdK(.illegal_option, &[_]u8{ '-', arg[j] }, "fc", "Illegal option -{c}", .{arg[j]});
                    return .{ .failed = 2 };
                },
            }
        }
    }
    if (options.editor) |e| if (std.mem.eql(u8, e, "-")) {
        options.substitute = true;
        options.editor = null;
    };
    options.first_operand = i;
    return .{ .ok = options };
}

/// The entry an operand names, within the history; null when none does, which
/// has then been said.
fn entryNamed(sh: *Shell, h: *const History, operand: []const u8) ?u64 {
    switch (resolveOperand(h, operand)) {
        .num => |n| return clamp(h, n),
        else => {
            sh.diagCmdK(.history_error, null, "fc", "history pattern not found: {s}", .{operand});
            return null;
        },
    }
}

/// `fc -s [old=new] [first]`: run one command again.
fn rerun(sh: *Shell, a: Allocator, h: *const History, operands: []const []const u8) u8 {
    var old: ?[]const u8 = null;
    var new: []const u8 = "";
    var k: usize = 0;
    if (k < operands.len) if (std.mem.indexOfScalar(u8, operands[k], '=')) |eq| {
        old = operands[k][0..eq];
        new = operands[k][eq + 1 ..];
        k += 1;
    };
    var number: u64 = h.nextNumber() - 1;
    if (k < operands.len) number = entryNamed(sh, h, operands[k]) orelse return 1;
    var text: []const u8 = h.get(number) orelse return 1;
    if (old) |o| if (o.len > 0) {
        if (std.mem.indexOf(u8, text, o)) |at| {
            text = std.mem.concat(a, u8, &.{ text[0..at], new, text[at + o.len ..] }) catch |oe| return sh.oom(oe);
        }
    };
    return runText(sh, a, text, true);
}

/// The entries to list or edit: from `first` to `last`, in that order unless
/// reversed. `first` is the smaller number.
const Range = struct {
    first: u64,
    last: u64,
    reverse: bool,

    fn length(self: Range) u64 {
        return self.last - self.first + 1;
    }

    /// The number of the entry at place `k` of `length()`.
    fn number(self: Range, k: u64) u64 {
        return if (self.reverse) self.last - k else self.first + k;
    }
};

fn selectRange(sh: *Shell, h: *const History, operands: []const []const u8, options: FcOptions) union(enum) { ok: Range, failed: u8 } {
    const newest = h.nextNumber() - 1;
    // `-l` shows the last sixteen; the editor gets the last one
    var first: u64 = if (options.list) (if (newest >= h.first + 15) newest - 15 else h.first) else newest;
    var last: u64 = newest;
    if (operands.len > 2) {
        sh.diagCmdK(.usage, null, "fc", "too many arguments", .{});
        return .{ .failed = 2 };
    }
    if (operands.len >= 1) {
        first = entryNamed(sh, h, operands[0]) orelse return .{ .failed = 1 };
        if (operands.len < 2) last = if (options.list) newest else first;
    }
    if (operands.len == 2) last = entryNamed(sh, h, operands[1]) orelse return .{ .failed = 1 };
    var reverse = options.reverse;
    if (first > last) {
        std.mem.swap(u64, &first, &last);
        reverse = !reverse;
    }
    return .{ .ok = .{ .first = first, .last = last, .reverse = reverse } };
}

fn listRange(sh: *Shell, a: Allocator, h: *const History, range: Range, numbers: bool) Allocator.Error!u8 {
    var out: std.ArrayList(u8) = .empty;
    for (0..range.length()) |k| {
        const number = range.number(k);
        const text = h.get(number) orelse continue;
        if (numbers) try out.print(a, "{d: >5} ", .{number});
        try out.appendSlice(a, text);
        try out.append(a, '\n');
    }
    _ = sh.out(out.items);
    return 0;
}

/// Write the commands to a temporary file, run the editor, then run what is in
/// the file.
fn editRange(sh: *Shell, a: Allocator, h: *const History, range: Range, chosen: ?[]const u8) Allocator.Error!u8 {
    var body: std.ArrayList(u8) = .empty;
    for (0..range.length()) |k| {
        const text = h.get(range.number(k)) orelse continue;
        try body.appendSlice(a, text);
        try body.append(a, '\n');
    }
    const editor = chosen orelse sh.getVar("FCEDIT") orelse "ed";
    switch (try editText(sh, a, "fc", editor, body.items)) {
        .text => |edited| return runText(sh, a, edited, false),
        .failed => |status| return status,
        .system => |err| {
            const why = sys.strerror(err.errno);
            switch (err.step) {
                .create => sh.diagCmdK(.cannot_create, "sh-fc", "fc", "cannot create a temporary file: {s}", .{why}),
                .write => sh.diagCmdK(.cannot_create, err.path.?, "fc", "cannot write {s}: {s}", .{ err.path.?, why }),
                .read => sh.diagCmdK(.cannot_open, err.path.?, "fc", "cannot read {s}: {s}", .{ err.path.?, why }),
            }
            return 1;
        },
    }
}

/// How many commands run by `fc` may be inside one another.
const max_depth = 8;

/// Run the commands (echoed to standard error for `-s`, as FreeBSD sh does)  as the shell's input,
/// entering them in the history.
fn runText(sh: *Shell, a: Allocator, text: []const u8, echo: bool) u8 {
    const h = sh.history.?;
    // The command run may itself be an `fc` that runs it again: `fc -s 2`
    // can be history entry 2.
    if (sh.fc_depth >= max_depth) {
        sh.diagCmdK(.history_error, null, "fc", "the command re-runs itself", .{});
        return 1;
    }
    sh.fc_depth += 1;
    defer sh.fc_depth -= 1;
    // `text` may be a history entry, which adding to the history (here, or by
    // the command being run) can free
    const t = a.dupe(u8, std.mem.trimEnd(u8, text, "\n")) catch |oe| return sh.oom(oe);
    if (echo) {
        sh.errRaw(t);
        sh.errRaw("\n");
    }
    h.add(t) catch {};
    return exec.runSource(sh, t, .{}) catch 2;
}

test "history numbering and limit" {
    var h = History.init(std.testing.allocator);
    defer h.deinit();
    h.setMax(3);
    for ([_][]const u8{ "a", "b", "c", "d" }) |l| try h.add(l);
    try std.testing.expectEqual(@as(u64, 2), h.first);
    try std.testing.expectEqualStrings("d", h.get(4).?);
    try std.testing.expect(h.get(1) == null);
    // below the limit, so that only being a repeat can keep it out
    h.setMax(10);
    try h.add("d");
    try std.testing.expectEqual(@as(usize, 3), h.entries.items.len);
    try h.add("e");
    try std.testing.expectEqual(@as(usize, 4), h.entries.items.len);
}
