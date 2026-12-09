// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! read. Part of builtins.zig.

const std = @import("std");
const sys = @import("../../../sys.zig");
const osio = @import("../osio.zig");
const lexer = @import("../lexer.zig");
const exec = @import("../exec.zig");
const Shell = shell.Shell;
const Allocator = std.mem.Allocator;
const shell = @import("../shell.zig");
const optText = @import("common.zig").optText;

pub fn readCmd(sh: *Shell, a: Allocator, args: []const []const u8) u8 {
    const options = switch (readOptions(sh, a, args)) {
        .ok => |o| o,
        .failed => |status| return status,
    };
    const names = args[options.first_name..];
    if (names.len == 0) {
        sh.diagCmdK(.usage, null, "read", "arg count", .{});
        return 2;
    }
    // `read -t 0` only asks whether there is something to read
    if (options.timeout_ms) |ms| if (ms == 0) return if (sys.pollIn(0, 0)) 0 else 1;
    var terminal = Terminal.enter(options);
    defer terminal.leave();
    var line: Line = .{};
    const status: u8 = switch (readLine(sh, a, options, terminal.eof_char, &line) catch |oe| return sh.oom(oe)) {
        .delimiter => 0,
        .end_of_file => 1,
        // as bash and FreeBSD sh: the status of a command ended by SIGALRM
        .timed_out => 142,
        .failed => |failed| return failed,
    };
    terminal.leave();
    // a copy: IFS may be one of the names being read
    const ifs: []const u8 = a.dupe(u8, sh.getVar("IFS") orelse " \t\n") catch |oe| return sh.oom(oe);
    var pos: usize = 0;
    for (names, 0..) |name, idx| {
        if (!lexer.isName(name)) {
            sh.diagCmdK(.bad_variable_name, name, "read", "{s}: bad variable name", .{name});
            return 2;
        }
        pos = line.skipBlanks(ifs, pos);
        const value = (if (idx + 1 == names.len) line.rest(a, ifs, &pos) else line.field(a, ifs, &pos)) catch |oe| return sh.oom(oe);
        sh.setVar(name, value) catch |e| switch (e) {
            error.ReadOnly => {
                sh.diagCmdK(.readonly_assignment, name, "read", "{s}: is read only", .{name});
                return 2;
            },
            error.OutOfMemory => return sh.oom(error.OutOfMemory),
        };
    }
    return status;
}

/// The terminal modes `-s` (no echo) and `-n` (no waiting for a whole line)
/// need, while the read lasts. Nothing happens when input is not a terminal.
const Terminal = struct {
    saved: ?sys.Termios = null,
    /// The end-of-file character, which the kernel no longer acts on.
    eof_char: ?u8 = null,

    fn enter(options: Options) Terminal {
        if (!options.silent and options.max == null) return .{};
        const now = sys.tcgetattr(0) catch return .{};
        var modes = now;
        var self: Terminal = .{ .saved = now };
        if (options.silent) modes.lflag &= ~@as(u32, 0o000010); // ECHO
        if (options.max != null) {
            if (now.lflag & 0o000002 != 0) self.eof_char = sys.termiosChars(now).eof;
            modes.lflag &= ~@as(u32, 0o000002); // ICANON
            modes.cc[6] = 1; // VMIN
            modes.cc[5] = 0; // VTIME
        }
        sys.guardTerminal(0, 2, now);
        sys.tcsetattr(0, &modes) catch {};
        return self;
    }

    fn leave(self: *Terminal) void {
        const saved = self.saved orelse return;
        sys.tcsetattr(0, &saved) catch {};
        sys.unguardTerminal();
        self.saved = null;
    }
};

const Options = struct {
    raw: bool = false,
    delim: u8 = '\n',
    /// `-n`: stop after this many bytes.
    max: ?usize = null,
    /// `-t`: give up after this long.
    timeout_ms: ?u64 = null,
    /// `-s`: do not echo what is typed.
    silent: bool = false,
    /// The index in the arguments of the first variable name.
    first_name: usize = 1,
};

fn readOptions(sh: *Shell, a: Allocator, args: []const []const u8) union(enum) { ok: Options, failed: u8 } {
    var options: Options = .{};
    var i: usize = 1;
    while (i < args.len and args[i].len > 1 and args[i][0] == '-') : (i += 1) {
        if (std.mem.eql(u8, args[i], "--")) {
            i += 1;
            break;
        }
        var j: usize = 1;
        while (j < args[i].len) : (j += 1) switch (args[i][j]) {
            'r' => options.raw = true,
            's' => {
                if (sh.flags.posix) return .{ .failed = illegal(sh, a, 's') };
                options.silent = true;
            },
            'd', 'p', 'n', 't' => |c| {
                // only -d is POSIX
                if (c != 'd' and sh.flags.posix) return .{ .failed = illegal(sh, a, c) };
                // the rest of this word, or the next one
                var value = args[i][j + 1 ..];
                if (value.len == 0) {
                    if (i + 1 >= args.len) {
                        sh.diagCmdK(.usage, null, "read", "No arg for -{c} option", .{c});
                        return .{ .failed = 2 };
                    }
                    i += 1;
                    value = args[i];
                }
                if (c == 'd') {
                    // POSIX 2024: the line ends at this byte (a NUL if empty)
                    options.delim = if (value.len > 0) value[0] else 0;
                } else if (c == 'n') {
                    options.max = std.fmt.parseInt(usize, value, 10) catch {
                        sh.diagCmdK(.usage, null, "read", "{s}: invalid number", .{value});
                        return .{ .failed = 2 };
                    };
                } else if (c == 't') {
                    options.timeout_ms = parseSeconds(value) orelse {
                        sh.diagCmdK(.usage, null, "read", "{s}: invalid timeout", .{value});
                        return .{ .failed = 2 };
                    };
                } else if (osio.isatty(sh.env.io, 0)) {
                    // `read -p prompt` is not POSIX; dash and FreeBSD sh accept it
                    // and write the prompt to standard error when reading a terminal.
                    sh.errRaw(value);
                }
                break;
            },
            else => |c| return .{ .failed = illegal(sh, a, c) },
        };
    }
    options.first_name = i;
    return .{ .ok = options };
}

fn illegal(sh: *Shell, a: Allocator, c: u8) u8 {
    sh.diagCmdK(.illegal_option, optText(a, "-{c}", .{c}), "read", "Illegal option -{c}", .{c});
    return 2;
}

/// `5`, `0.5` or `.25` seconds in milliseconds, rounded up so that a small
/// timeout is not none at all.
fn parseSeconds(text: []const u8) ?u64 {
    const dot = std.mem.indexOfScalar(u8, text, '.') orelse text.len;
    const whole = text[0..dot];
    const fraction = if (dot < text.len) text[dot + 1 ..] else "";
    if (whole.len == 0 and fraction.len == 0) return null;
    var ms: u64 = 0;
    for (whole) |c| {
        if (!std.ascii.isDigit(c)) return null;
        ms = @min(ms * 10 + (c - '0'), 1 << 40);
    }
    ms *= 1000;
    var scale: u64 = 100;
    var more = false;
    for (fraction) |c| {
        if (!std.ascii.isDigit(c)) return null;
        ms += (c - '0') * scale;
        if (scale == 0 and c != '0') more = true;
        scale /= 10;
    }
    return ms + @intFromBool(more);
}

/// The line `read` took in: its bytes, and for each whether a backslash made it
/// ordinary, so that it separates and is trimmed from nothing.
const Line = struct {
    bytes: std.ArrayList(u8) = .empty,
    escaped: std.ArrayList(bool) = .empty,

    fn add(self: *Line, a: Allocator, byte: u8, escaped: bool) Allocator.Error!void {
        try self.bytes.append(a, byte);
        try self.escaped.append(a, escaped);
    }

    /// Whether byte `at` separates fields.
    fn separates(self: *const Line, ifs: []const u8, at: usize) bool {
        return !self.escaped.items[at] and std.mem.indexOfScalar(u8, ifs, self.bytes.items[at]) != null;
    }

    /// Whether byte `at` is white space that separates fields.
    fn isBlankSeparator(self: *const Line, ifs: []const u8, at: usize) bool {
        const c = self.bytes.items[at];
        return (c == ' ' or c == '\t' or c == '\n') and self.separates(ifs, at);
    }

    fn skipBlanks(self: *const Line, ifs: []const u8, from: usize) usize {
        var at = from;
        while (at < self.bytes.items.len and self.isBlankSeparator(ifs, at)) at += 1;
        return at;
    }

    /// Where the text from `start` to `end` ends without its trailing blanks.
    fn trimmedEnd(self: *const Line, ifs: []const u8, start: usize, end: usize) usize {
        var at = end;
        while (at > start and self.isBlankSeparator(ifs, at - 1)) at -= 1;
        return at;
    }

    /// The next field, for a name that is not the last. `pos` moves past it and
    /// the delimiter that ends it.
    fn field(self: *const Line, a: Allocator, ifs: []const u8, pos: *usize) Allocator.Error![]const u8 {
        const len = self.bytes.items.len;
        const start = pos.*;
        var at = start;
        while (at < len and !self.separates(ifs, at)) at += 1;
        const value = try a.dupe(u8, self.bytes.items[start..at]);
        at = self.skipBlanks(ifs, at);
        if (at < len and self.separates(ifs, at) and !self.isBlankSeparator(ifs, at)) at = self.skipBlanks(ifs, at + 1);
        pos.* = at;
        return value;
    }

    /// What the last name gets: all that is left, without trailing blanks.
    fn rest(self: *const Line, a: Allocator, ifs: []const u8, pos: *usize) Allocator.Error![]const u8 {
        const start = pos.*;
        var end = self.trimmedEnd(ifs, start, self.bytes.items.len);
        // a single trailing non-whitespace delimiter ends the last field too
        // (POSIX 2.6.5: "A-B-" with two names gives "B"); not when the
        // remainder holds another such delimiter ("C-D -")
        if (end > start and self.separates(ifs, end - 1) and !self.isBlankSeparator(ifs, end - 1)) {
            // only when what precedes is one field: any delimiter in it,
            // white space included, means there are several
            const before = self.trimmedEnd(ifs, start, end - 1);
            var several = false;
            for (start..before) |at| {
                if (self.separates(ifs, at)) several = true;
            }
            if (!several) end = self.trimmedEnd(ifs, start, end - 1);
        }
        pos.* = self.bytes.items.len;
        return a.dupe(u8, self.bytes.items[start..end]);
    }
};

/// Take standard input up to the delimiter into `line`, a byte at a time: what
/// follows is left for whatever reads next.
fn readLine(sh: *Shell, a: Allocator, options: Options, eof_char: ?u8, line: *Line) Allocator.Error!union(enum) { delimiter, end_of_file, timed_out, failed: u8 } {
    var escaped = false;
    const deadline: ?i96 = if (options.timeout_ms) |ms| std.Io.Clock.now(.awake, sh.env.io).nanoseconds + @as(i96, ms) * std.time.ns_per_ms else null;
    while (true) {
        if (options.max) |max| if (line.bytes.items.len >= max) return .delimiter;
        if (deadline) |end| {
            const left = end - std.Io.Clock.now(.awake, sh.env.io).nanoseconds;
            if (left <= 0) return .timed_out;
            const wait: i32 = @intCast(@min(@divFloor(left + std.time.ns_per_ms - 1, std.time.ns_per_ms), std.math.maxInt(i32)));
            if (!sys.pollIn(0, wait)) {
                if (sys.errno() != sys.E_INTR) continue;
                exec.checkTraps(sh);
                if (sh.flow != .none) return .{ .failed = sh.status };
                continue;
            }
        }
        var ch: [1]u8 = undefined;
        const n = sys.read(0, &ch) catch {
            if (sys.errno() == sys.E_INTR) {
                exec.checkTraps(sh);
                if (sh.flow != .none) return .{ .failed = sh.status }; // the trap left the shell (exit, return)
                continue;
            }
            return .{ .failed = 1 };
        };
        if (n == 0) return .end_of_file;
        const c = ch[0];
        if (eof_char) |eof| if (c == eof) return .end_of_file;
        // as in script text and $(...): what a program gets would stop there
        if (c == 0 and options.delim != 0) continue;
        if (escaped) {
            escaped = false;
            if (c != '\n') try line.add(a, c, true);
            continue;
        }
        if (c == '\\' and !options.raw) {
            escaped = true;
            continue;
        }
        if (c == options.delim) return .delimiter;
        try line.add(a, c, false);
    }
}
