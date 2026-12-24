// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! echo and printf. Part of builtins.zig.

const std = @import("std");
const lexer = @import("../lexer.zig");
const num = @import("../../num.zig");
const arith = @import("../arith.zig");
const fmtfloat = @import("../fmtfloat.zig");
const Shell = shell.Shell;
const Allocator = std.mem.Allocator;
const shell = @import("../shell.zig");

/// Process backslash escapes of `echo`/`%b`; returns false at `\c`.
fn escapes(a: Allocator, out: *std.ArrayList(u8), s: []const u8) Allocator.Error!bool {
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (c != '\\' or i + 1 >= s.len) {
            try out.append(a, c);
            continue;
        }
        i += 1;
        switch (s[i]) {
            'a' => try out.append(a, 7),
            'b' => try out.append(a, 8),
            'c' => return false,
            'e' => try out.append(a, 27),
            'f' => try out.append(a, 12),
            'n' => try out.append(a, '\n'),
            'r' => try out.append(a, '\r'),
            't' => try out.append(a, '\t'),
            'v' => try out.append(a, 11),
            '\\' => try out.append(a, '\\'),
            '0' => {
                var v: u32 = 0;
                var n: usize = 0;
                while (n < 3 and i + 1 < s.len and s[i + 1] >= '0' and s[i + 1] <= '7') : (n += 1) {
                    i += 1;
                    v = v * 8 + (s[i] - '0');
                }
                try out.append(a, @truncate(v));
            },
            '1'...'7' => |d| {
                // \ddd (also in a %b operand, as dash, bash and FreeBSD sh)
                var v: u32 = d - '0';
                var n: usize = 0;
                while (n < 2 and i + 1 < s.len and s[i + 1] >= '0' and s[i + 1] <= '7') : (n += 1) {
                    i += 1;
                    v = v * 8 + (s[i] - '0');
                }
                try out.append(a, @truncate(v));
            },
            else => |o| {
                try out.append(a, '\\');
                try out.append(a, o);
            },
        }
    }
    return true;
}

pub fn echoCmd(sh: *Shell, a: Allocator, args: []const []const u8) u8 {
    var i: usize = 1;
    var newline = true;
    if (i < args.len and std.mem.eql(u8, args[i], "-n")) {
        newline = false;
        i += 1;
    }
    var out: std.ArrayList(u8) = .empty;
    var first = true;
    var go = true;
    while (i < args.len and go) : (i += 1) {
        if (!first) out.append(a, ' ') catch |oe| return sh.oom(oe);
        first = false;
        go = escapes(a, &out, args[i]) catch |oe| return sh.oom(oe);
    }
    if (go and newline) out.append(a, '\n') catch |oe| return sh.oom(oe);
    if (!sh.out(out.items)) {
        sh.diagCmdK(.io_error, "I/O error", "echo", "echo: I/O error", .{});
        return 1;
    }
    return 0;
}

/// A complete integer operand with its range checked like strtoimax / strtoumax: out of
/// range clamps (INT64_MAX/MIN, UINT64_MAX) and the status becomes 1; a negative number
/// converted as unsigned wraps (dash, bash, FreeBSD sh).
fn printfRanged(sh: *Shell, s: []const u8, st: *u8, unsigned: bool) ?i64 {
    const n = num.splitPrefix(std.mem.trimStart(u8, s, " \t\n\x0b\x0c\r"));
    const neg = n.negative;
    if (n.digits.len == 0) return null;
    var mag: u128 = 0;
    for (n.digits) |c| {
        const d = std.fmt.charToDigit(c, n.base) catch return null;
        mag = mag * n.base + d;
        if (mag > (1 << 70)) mag = 1 << 70; // saturate: far beyond any limit
    }
    var range = false;
    var out: i64 = 0;
    if (unsigned) {
        if (mag > std.math.maxInt(u64)) {
            range = true;
            out = -1; // UINT64_MAX
        } else {
            const m: u64 = @intCast(mag);
            out = @bitCast(if (neg) 0 -% m else m);
        }
    } else if (neg) {
        if (mag > (1 << 63)) {
            range = true;
            out = std.math.minInt(i64);
        } else out = @intCast(-@as(i128, @intCast(mag)));
    } else if (mag > std.math.maxInt(i64)) {
        range = true;
        out = std.math.maxInt(i64);
    } else out = @intCast(mag);
    if (range) {
        sh.diagCmdK(.printf_number, s, "printf", "{s}: Numerical result out of range", .{s});
        st.* = 1;
    }
    return out;
}

fn printfNumber(sh: *Shell, s: []const u8, st: *u8, unsigned: bool) i64 {
    if (s.len == 0) return 0;
    if (s[0] == '\'' or s[0] == '"') return if (s.len > 1) s[1] else 0;
    if (printfRanged(sh, s, st, unsigned)) |v| return v;
    if (arith.parseNumber(s)) |v| return v;
    // As strtoimax: the longest valid prefix, in the base its start names
    // (`09` is 0 and `0778` is 077), and a failure.
    var end: usize = 0;
    while (end < s.len and (s[end] == ' ' or (s[end] >= '\t' and s[end] <= '\r'))) end += 1;
    if (end < s.len and (s[end] == '-' or s[end] == '+')) end += 1;
    var base: u8 = 10;
    var digits_start = end;
    if (end < s.len and s[end] == '0') {
        base = 8;
        // (`0x` with no digit after it is a 0 followed by an x)
        if (end + 2 < s.len and (s[end + 1] == 'x' or s[end + 1] == 'X') and std.ascii.isHex(s[end + 2])) {
            base = 16;
            end += 2;
            digits_start = end;
        }
    }
    while (end < s.len) : (end += 1) _ = std.fmt.charToDigit(s[end], base) catch break;
    if (end > digits_start) {
        sh.diagCmdK(.printf_number, s, "printf", "{s}: not completely converted", .{s});
        st.* = 1;
        return printfRanged(sh, s[0..end], st, unsigned) orelse 0;
    }
    sh.diagCmdK(.printf_number, s, "printf", "{s}: expected numeric value", .{s});
    st.* = 1;
    return 0;
}

fn printfFloat(sh: *Shell, s: []const u8, st: *u8) f64 {
    if (s.len == 0) return 0;
    if (s[0] == '\'' or s[0] == '"') return if (s.len > 1) @floatFromInt(s[1]) else 0;
    const p = fmtfloat.parsePrefix(s);
    if (p.used == 0) {
        sh.diagCmdK(.printf_number, s, "printf", "{s}: expected numeric value", .{s});
        st.* = 1;
        return 0;
    }
    if (p.used < s.len) {
        sh.diagCmdK(.printf_number, s, "printf", "{s}: not completely converted", .{s});
        st.* = 1;
    } else if (p.range) {
        sh.diagCmdK(.printf_number, s, "printf", "{s}: Numerical result out of range", .{s});
        st.* = 1;
    }
    return p.value;
}

pub fn printfCmd(sh: *Shell, a: Allocator, args: []const []const u8) u8 {
    var i: usize = 1;
    // `-v name` (as in bash) puts the result in a variable; not POSIX
    var target: ?[]const u8 = null;
    while (i < args.len and args[i].len > 1 and args[i][0] == '-') {
        if (std.mem.eql(u8, args[i], "--")) {
            i += 1;
            break;
        }
        if (args[i][1] != 'v' or sh.flags.posix) {
            sh.diagCmdK(.illegal_option, args[i], "printf", "Illegal option {s}", .{args[i][0..2]});
            return 2;
        }
        var name = args[i][2..];
        if (name.len == 0 and i + 1 < args.len) {
            i += 1;
            name = args[i];
        }
        if (!lexer.isName(name)) {
            sh.diagCmdK(.bad_variable_name, name, "printf", "{s}: bad variable name", .{name});
            return 2;
        }
        target = name;
        i += 1;
    }
    if (i >= args.len) {
        sh.diagCmdK(.usage, null, "printf", "usage: printf format [arg ...]", .{});
        return 2;
    }
    var run: Run = .{ .sh = sh, .a = a, .args = args[i + 1 ..], .target = target };
    return run.all(args[i]) catch |oe| sh.oom(oe);
}

/// One `printf`: the arguments not yet used, what is to be written and the
/// status so far.
const Run = struct {
    sh: *Shell,
    a: Allocator,
    args: []const []const u8,
    /// How many of `args` the directives have taken.
    used: usize = 0,
    out: std.ArrayList(u8) = .empty,
    /// The variable of `-v`; null writes to standard output.
    target: ?[]const u8 = null,
    status: u8 = 0,
    /// A `%b` argument held `\c`: nothing more is written.
    stop: bool = false,
    /// This pass through the format gave a directive an argument.
    took_one: bool = false,

    fn next(self: *Run) ?[]const u8 {
        return if (self.used < self.args.len) self.args[self.used] else null;
    }

    /// The format is used again as long as it takes arguments and some are left.
    fn all(self: *Run, fmt: []const u8) Allocator.Error!u8 {
        while (true) {
            const used_before = self.used;
            self.took_one = false;
            if (try self.pass(fmt)) |failed| return failed;
            if (self.stop) break;
            if (self.used >= self.args.len or self.used == used_before or !self.took_one) break;
        }
        if (try self.deliver()) |failed| return failed;
        return self.status;
    }

    /// Write the result, or assign it. A status when that fails.
    fn deliver(self: *Run) Allocator.Error!?u8 {
        const name = self.target orelse {
            if (self.sh.out(self.out.items)) return null;
            self.sh.diagCmdK(.io_error, "I/O error", "printf", "printf: I/O error", .{});
            return 1;
        };
        // a variable cannot hold a NUL: it ends there, as in bash
        const end = std.mem.indexOfScalar(u8, self.out.items, 0) orelse self.out.items.len;
        self.sh.setVar(name, self.out.items[0..end]) catch |e| switch (e) {
            error.ReadOnly => {
                self.sh.diagCmdK(.readonly_assignment, name, "printf", "{s}: is read only", .{name});
                return 2;
            },
            error.OutOfMemory => return error.OutOfMemory,
        };
        return null;
    }

    /// Once through the format. A status when the format cannot go on.
    fn pass(self: *Run, fmt: []const u8) Allocator.Error!?u8 {
        var k: usize = 0;
        while (k < fmt.len and !self.stop) : (k += 1) {
            const c = fmt[k];
            if (c == '\\') {
                k = try self.formatEscape(fmt, k);
                continue;
            }
            if (c != '%') {
                try self.out.append(self.a, c);
                continue;
            }
            k += 1;
            if (k >= fmt.len) return self.badDirective(1, "%: invalid directive", .{});
            if (fmt[k] == '%') {
                try self.out.append(self.a, '%');
                continue;
            }
            var spec = self.readSpec(fmt, &k);
            if (k >= fmt.len) return self.badDirective(1, "%: invalid directive", .{});
            const conv = fmt[k];
            // for a string the precision only cuts, so any value will do
            const cuts = conv == 's' or conv == 'b';
            if (spec.width > fmtfloat.max_precision or (!cuts and (spec.prec orelse 0) > fmtfloat.max_precision)) {
                return self.badDirective(2, "field width or precision too large", .{});
            }
            const arg = self.next();
            if (arg != null) self.took_one = true;
            var body: std.ArrayList(u8) = .empty;
            switch (conv) {
                's' => {
                    var text = arg orelse "";
                    if (spec.prec) |n| text = text[0..@min(n, text.len)];
                    try body.appendSlice(self.a, text);
                },
                'b' => try self.escapedString(&body, arg orelse "", spec),
                // an empty or missing operand writes a NUL (dash)
                'c' => try body.append(self.a, if (arg) |text| (if (text.len > 0) text[0] else 0) else 0),
                'd', 'i' => try self.signed(&body, arg, &spec),
                'u', 'o', 'x', 'X' => try self.unsigned(&body, arg, &spec, conv),
                'e', 'E', 'f', 'F', 'g', 'G', 'a', 'A' => try self.floating(&body, arg, spec, conv),
                // dash; FreeBSD sh and bash say 1, POSIX only wants non-zero
                else => return self.badDirective(2, "%{c}: invalid directive", .{conv}),
            }
            self.used += 1;
            try self.pad(body.items, spec);
        }
        return null;
    }

    /// Write what came before the directive, say what is wrong with it and end.
    fn badDirective(self: *Run, status: u8, comptime message: []const u8, values: anytype) u8 {
        self.sh.diagCmdK(.usage, null, "printf", message, values);
        _ = self.deliver() catch {};
        return status;
    }

    /// The escape at `fmt[at]`, a backslash in the format. Returns the index
    /// of the last character it took.
    fn formatEscape(self: *Run, fmt: []const u8, at: usize) Allocator.Error!usize {
        var j = at + 1;
        if (j >= fmt.len) {
            try self.out.append(self.a, '\\');
            return at;
        }
        // \NNN octal (up to three digits) as in the format
        if (fmt[j] >= '0' and fmt[j] <= '7') {
            var v: u32 = 0;
            var n: usize = 0;
            while (n < 3 and j < fmt.len and fmt[j] >= '0' and fmt[j] <= '7') : (n += 1) {
                v = v * 8 + (fmt[j] - '0');
                j += 1;
            }
            try self.out.append(self.a, @truncate(v));
            return j - 1;
        }
        // one that is not known stays as it is written, `\"` too (dash)
        var escaped: std.ArrayList(u8) = .empty;
        _ = try escapes(self.a, &escaped, fmt[at .. at + 2]);
        try self.out.appendSlice(self.a, escaped.items);
        return at + 1;
    }

    /// Flags, width and precision; `*` takes an argument. Leaves `k` at the
    /// conversion, or past the end.
    fn readSpec(self: *Run, fmt: []const u8, k: *usize) Spec {
        var spec: Spec = .{};
        while (k.* < fmt.len) : (k.* += 1) switch (fmt[k.*]) {
            '-' => spec.left = true,
            '+' => spec.plus = true,
            ' ' => spec.space = true,
            '#' => spec.alt = true,
            '0' => spec.zero = true,
            else => break,
        };
        if (k.* < fmt.len and fmt[k.*] == '*') {
            const v = self.starValue();
            if (v < 0) {
                spec.left = true;
                spec.width = @abs(v);
            } else spec.width = @intCast(v);
            k.* += 1;
        } else spec.width = readCount(fmt, k);
        if (k.* < fmt.len and fmt[k.*] == '.') {
            k.* += 1;
            if (k.* < fmt.len and fmt[k.*] == '*') {
                const v = self.starValue();
                // a negative one counts as none (C, and so POSIX)
                if (v >= 0) spec.prec = @intCast(v);
                k.* += 1;
            } else spec.prec = readCount(fmt, k);
        }
        return spec;
    }

    fn starValue(self: *Run) i64 {
        const v = if (self.next()) |text| printfNumber(self.sh, text, &self.status, false) else 0;
        self.used += 1;
        return v;
    }

    /// `%b`: the argument with its escapes; `\c` in it ends the output.
    fn escapedString(self: *Run, body: *std.ArrayList(u8), arg: []const u8, spec: Spec) Allocator.Error!void {
        var escaped: std.ArrayList(u8) = .empty;
        const goes_on = try escapes(self.a, &escaped, arg);
        var text: []const u8 = escaped.items;
        if (spec.prec) |n| text = text[0..@min(n, text.len)];
        try body.appendSlice(self.a, text);
        if (!goes_on) self.stop = true;
    }

    /// `%d` and `%i`. The width is used up here, zeros included.
    fn signed(self: *Run, body: *std.ArrayList(u8), arg: ?[]const u8, spec: *Spec) Allocator.Error!void {
        const v = if (arg) |text| printfNumber(self.sh, text, &self.status, false) else 0;
        var digits: std.ArrayList(u8) = .empty;
        const mag: u64 = if (v < 0) @as(u64, @bitCast(-%v)) else @intCast(v);
        try digits.print(self.a, "{d}", .{mag});
        if (spec.prec) |n| try padDigits(self.a, &digits, n, mag == 0);
        const sign: []const u8 = if (v < 0) "-" else if (spec.plus) "+" else if (spec.space) " " else "";
        try padNum(self.a, body, sign, digits.items, spec.width, spec.left, spec.zero and spec.prec == null);
        spec.width = 0;
    }

    /// `%u`, `%o`, `%x` and `%X`.
    fn unsigned(self: *Run, body: *std.ArrayList(u8), arg: ?[]const u8, spec: *Spec, conv: u8) Allocator.Error!void {
        const v: u64 = @bitCast(if (arg) |text| printfNumber(self.sh, text, &self.status, true) else 0);
        var digits: std.ArrayList(u8) = .empty;
        switch (conv) {
            'u' => try digits.print(self.a, "{d}", .{v}),
            'o' => try digits.print(self.a, "{o}", .{v}),
            'x' => try digits.print(self.a, "{x}", .{v}),
            else => try digits.print(self.a, "{X}", .{v}),
        }
        // `%#.0o` of zero is still "0"
        if (spec.prec) |n| try padDigits(self.a, &digits, n, v == 0 and !(spec.alt and conv == 'o'));
        // `#` makes octal start with a 0, which the precision may have done
        const zero_first = digits.items.len > 0 and digits.items[0] == '0';
        const prefix: []const u8 = if (spec.alt and v != 0) (if (conv == 'x') "0x" else if (conv == 'X') "0X" else if (conv == 'o' and !zero_first) "0" else "") else "";
        try padNum(self.a, body, prefix, digits.items, spec.width, spec.left, spec.zero and spec.prec == null);
        spec.width = 0;
    }

    fn floating(self: *Run, body: *std.ArrayList(u8), arg: ?[]const u8, spec: Spec, conv: u8) Allocator.Error!void {
        const x = if (arg) |text| printfFloat(self.sh, text, &self.status) else 0.0;
        const r = try fmtfloat.format(self.a, x, .{ .conv = conv, .prec = spec.prec, .alt = spec.alt });
        const sign: []const u8 = if (r.neg) "-" else if (spec.plus) "+" else if (spec.space) " " else "";
        const hex_prefix: usize = if (std.ascii.toLower(conv) == 'a' and r.finite) 2 else 0;
        try body.appendSlice(self.a, sign);
        if (spec.zero and !spec.left and r.finite and spec.width > sign.len + r.body.len) {
            // zeros go after the sign (and the 0x of %a)
            try body.appendSlice(self.a, r.body[0..hex_prefix]);
            try body.appendNTimes(self.a, '0', spec.width - sign.len - r.body.len);
            try body.appendSlice(self.a, r.body[hex_prefix..]);
        } else try body.appendSlice(self.a, r.body);
    }

    /// Write a directive's text, filled with blanks to its width.
    fn pad(self: *Run, body: []const u8, spec: Spec) Allocator.Error!void {
        const blanks = spec.width -| body.len;
        if (!spec.left) try self.out.appendNTimes(self.a, ' ', blanks);
        try self.out.appendSlice(self.a, body);
        if (spec.left) try self.out.appendNTimes(self.a, ' ', blanks);
    }
};

/// What stands between a `%` and its conversion.
const Spec = struct {
    left: bool = false,
    plus: bool = false,
    space: bool = false,
    alt: bool = false,
    zero: bool = false,
    width: usize = 0,
    prec: ?usize = null,
};

/// The digits at `fmt[k.*]`, 0 for none; too many of them saturate.
fn readCount(fmt: []const u8, k: *usize) usize {
    var n: usize = 0;
    while (k.* < fmt.len and std.ascii.isDigit(fmt[k.*])) : (k.* += 1) n = n *| 10 +| (fmt[k.*] - '0');
    return n;
}

/// An integer's precision: at least `prec` digits. Zero with precision zero has none.
fn padDigits(a: Allocator, digits: *std.ArrayList(u8), prec: usize, is_zero: bool) Allocator.Error!void {
    if (prec == 0 and is_zero) digits.clearRetainingCapacity();
    const len = digits.items.len;
    if (prec <= len) return;
    // in one step: inserting a zero at a time is quadratic
    try digits.resize(a, prec);
    @memmove(digits.items[prec - len ..], digits.items[0..len]);
    @memset(digits.items[0 .. prec - len], '0');
}

fn padNum(a: Allocator, body: *std.ArrayList(u8), sign: []const u8, digits: []const u8, width: usize, left: bool, zero: bool) Allocator.Error!void {
    const len = sign.len + digits.len;
    const pad = if (width > len) width - len else 0;
    if (left) {
        try body.appendSlice(a, sign);
        try body.appendSlice(a, digits);
        try body.appendNTimes(a, ' ', pad);
    } else if (zero) {
        try body.appendSlice(a, sign);
        try body.appendNTimes(a, '0', pad);
        try body.appendSlice(a, digits);
    } else {
        try body.appendNTimes(a, ' ', pad);
        try body.appendSlice(a, sign);
        try body.appendSlice(a, digits);
    }
}
