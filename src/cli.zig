// SPDX-License-Identifier: GPL-2.0-or-later
//! Shared command-line facilities for the executable wrappers: the
//! per-invocation context handed to every command frontend, option-matching
//! helpers that follow getopt_long, and diagnostics.
//!
//! This file is wrapper-side only; the reusable logic is in `util_unix`
//! (src/root.zig). Commands receive everything through `Context`, so one
//! implementation serves the individual and multicall executables (SPEC §8).
//! The one exception is whether the locale is UTF-8, which the entry points set
//! once: it decides how a name is quoted wherever one is formatted.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;

/// From build.zig.zon, through the build script (see build.zig).
pub const version = @import("build_options").version;

/// Everything a command frontend needs for one invocation.
pub const Context = struct {
    /// Command name as the user invoked it (used in diagnostics).
    name: []const u8,
    /// The file name the program was started by, which a link can make
    /// differ from `name`; empty when not known.
    invoked: []const u8 = "",
    /// Arguments after the command name. Borrowed; valid for the whole run.
    args: []const [:0]const u8,
    io: Io,
    /// General-purpose allocator for temporary allocations.
    gpa: std.mem.Allocator,
    /// Environment variables; null when the host provides none (tests).
    environ: ?*const std.process.Environ.Map = null,
};

/// A command frontend: returns the process exit status.
pub const CommandFn = *const fn (ctx: Context) u8;

/// Value of an environment variable, or null when unset or unavailable.
pub fn getenv(ctx: Context, key: []const u8) ?[]const u8 {
    const map = ctx.environ orelse return null;
    return map.get(key);
}

/// With POSIXLY_CORRECT set, glibc's getopt stops looking for options at the
/// first operand; otherwise options may follow operands.
pub fn posixlyCorrect(ctx: Context) bool {
    return getenv(ctx, "POSIXLY_CORRECT") != null;
}

/// Result of matching a "--name" against a command's long options, following
/// getopt_long: an exact match wins, otherwise a unique prefix is accepted.
pub const LongMatch = union(enum) { found: usize, none, ambiguous };

/// `name` is the option text after "--" and before any "=value".
pub fn matchLong(name: []const u8, names: []const []const u8) LongMatch {
    var found: ?usize = null;
    for (names, 0..) |n, i| {
        if (std.mem.eql(u8, n, name)) return .{ .found = i };
        if (name.len > 0 and std.mem.startsWith(u8, n, name)) {
            if (found != null) return .ambiguous;
            found = i;
        }
    }
    return if (found) |i| .{ .found = i } else .none;
}

/// `matchLong` where several names may mean the same: `meaning[i]` is equal for
/// those that do. As in glibc, a prefix of such names alone is not ambiguous.
pub fn matchLongSynonyms(name: []const u8, names: []const []const u8, meaning: []const u8) LongMatch {
    const plain = matchLong(name, names);
    if (plain != .ambiguous) return plain;
    var first: ?usize = null;
    for (names, 0..) |n, i| {
        if (!std.mem.startsWith(u8, n, name)) continue;
        if (first) |f| {
            if (meaning[f] != meaning[i]) return .ambiguous;
        } else first = i;
    }
    return .{ .found = first.? };
}

test "a prefix of synonyms is not ambiguous" {
    const names = [_][]const u8{ "mesg", "message", "most" };
    try std.testing.expectEqual(LongMatch{ .found = 0 }, matchLongSynonyms("mes", &names, &.{ 0, 0, 2 }));
    try std.testing.expectEqual(LongMatch{ .found = 1 }, matchLongSynonyms("mess", &names, &.{ 0, 0, 2 }));
    try std.testing.expectEqual(LongMatch.ambiguous, matchLongSynonyms("m", &names, &.{ 0, 0, 2 }));
}

/// Print the standard "invalid option" diagnostic for a short option.
pub fn invalidShort(ctx: Context, c: u8) void {
    warn(ctx, "invalid option -- '{c}'\nTry '{s} --help' for more information.", .{ c, ctx.name });
}

/// Diagnostic for an unknown long option.
pub fn unrecognizedLong(ctx: Context, arg: []const u8) void {
    warn(ctx, "unrecognized option '{s}'\nTry '{s} --help' for more information.", .{ arg, ctx.name });
}

/// Diagnostic for an ambiguous abbreviation, listing the candidates the way
/// glibc's getopt_long does.
pub fn ambiguousLong(ctx: Context, arg: []const u8, names: []const []const u8) void {
    const eq = std.mem.indexOfScalar(u8, arg, '=') orelse arg.len;
    const typed = arg[2..eq];
    var buf: [512]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    w.print("option '{s}' is ambiguous; possibilities:", .{arg}) catch {};
    for (names) |n| {
        if (std.mem.startsWith(u8, n, typed)) w.print(" '--{s}'", .{n}) catch {};
    }
    warn(ctx, "{s}\nTry '{s} --help' for more information.", .{ w.buffered(), ctx.name });
}

/// Say that standard output could not be written, as GNU does.
pub fn writeError(ctx: Context, cause: anyerror) void {
    warn(ctx, "write error: {s}", .{errText(cause)});
}

/// Write `text` to stdout. On failure, report it and return false; callers
/// decide the exit status.
pub fn writeStdout(ctx: Context, text: []const u8) bool {
    Io.File.stdout().writeStreamingAll(ctx.io, text) catch |e| {
        writeError(ctx, e);
        return false;
    };
    return true;
}

/// For a command that stops on a failure while writing through `w`: report
/// the write error, if that is what it was, and return `status`.
pub fn outputFailed(ctx: Context, w: *const Io.File.Writer, status: u8) u8 {
    if (w.err) |e| writeError(ctx, e);
    return status;
}

/// The project's home, where issues are tracked.
pub const repo_url = "https://github.com/BearzRobotics/util-unix";

/// Print the version block to stdout: `<name> (util-unix) <version>`, copyright and
/// license, the project address, and how this binary was built.
pub fn printVersion(ctx: Context) bool {
    var buf: [1024]u8 = undefined;
    const text = std.fmt.bufPrint(&buf,
        \\{s} (util-unix) {s}
        \\Copyright (c) 2026 Dakota Keeler and the util-unix contributors.
        \\License GPL-2.0-or-later <https://www.gnu.org/licenses/old-licenses/gpl-2.0.html>.
        \\This is free software: you are free to change and redistribute it.
        \\There is NO WARRANTY, to the extent permitted by law.
        \\
        \\Project and bug reports: {s}
        \\Built with Zig {s} for {s}-{s} ({s}).
        \\
    , .{
        ctx.name,                          version,
        repo_url,                          builtin.zig_version_string,
        @tagName(builtin.target.cpu.arch), @tagName(builtin.target.os.tag),
        switch (builtin.mode) {
            .Debug => "Debug",
            .ReleaseSafe => "ReleaseSafe",
            .ReleaseFast => "ReleaseFast",
            .ReleaseSmall => "ReleaseSmall",
        },
    }) catch unreachable;
    return writeStdout(ctx, text);
}

/// Format straight to `file`, however long the result is: messages quote file
/// names, which a fixed buffer would drop or cut. False if it was not written.
pub fn print(io: Io, file: Io.File, comptime fmt: []const u8, args: anytype) bool {
    // what fits here is still written in one piece
    var buf: [4096]u8 = undefined;
    var w = file.writerStreaming(io, &buf);
    w.interface.print(fmt, args) catch return false;
    w.interface.flush() catch return false;
    return true;
}

/// `print` to stdout for a report made along the way: a failure is kept in
/// `failed`, for the command to report once with `writeError`.
pub fn report(io: Io, failed: *?anyerror, comptime fmt: []const u8, args: anytype) void {
    var buf: [4096]u8 = undefined;
    var w = Io.File.stdout().writerStreaming(io, &buf);
    w.interface.print(fmt, args) catch {};
    w.interface.flush() catch {};
    if (w.err) |e| failed.* = e;
}

/// Print a diagnostic `<name>: <message>\n` to stderr. Best effort.
pub fn warn(ctx: Context, comptime fmt: []const u8, args: anytype) void {
    _ = print(ctx.io, Io.File.stderr(), "{s}: " ++ fmt ++ "\n", .{ctx.name} ++ args);
}

/// Human-readable text for common file errors, matching the strerror()
/// wording GNU tools print. Falls back to the Zig error name.
pub fn errText(err: anyerror) []const u8 {
    return switch (err) {
        error.FileNotFound => "No such file or directory",
        error.AccessDenied => "Permission denied",
        error.PermissionDenied => "Operation not permitted",
        error.IsDir => "Is a directory",
        error.NotDir => "Not a directory",
        error.BrokenPipe => "Broken pipe",
        error.NameTooLong => "File name too long",
        error.SymLinkLoop => "Too many levels of symbolic links",
        error.PathAlreadyExists => "File exists",
        error.DirNotEmpty => "Directory not empty",
        error.ReadOnlyFileSystem => "Read-only file system",
        error.NoSpaceLeft => "No space left on device",
        error.DiskQuota => "Disk quota exceeded",
        error.FileBusy => "Device or resource busy",
        error.LinkQuotaExceeded => "Too many links",
        error.SystemResources => "Cannot allocate memory",
        error.ProcessFdQuotaExceeded => "Too many open files",
        error.SystemFdQuotaExceeded => "Too many open files in system",
        error.InputOutput => "Input/output error",
        error.FileTooBig => "File too large",
        error.InvalidArgument => "Invalid argument",
        error.Unsupported => "Operation not supported",
        else => @errorName(err),
    };
}

/// True when the user's locale is UTF-8: names are then quoted with their
/// printable characters as they are, and not byte by byte as in the C locale.
var utf8_names = false;

/// Take the character set from the first of LC_ALL, LC_CTYPE and LANG that is
/// set. Call once, before running a command.
pub fn setLocale(environ: *const std.process.Environ.Map) void {
    utf8_names = for ([_][]const u8{ "LC_ALL", "LC_CTYPE", "LANG" }) |key| {
        const value = environ.get(key) orelse continue;
        if (value.len == 0) continue;
        break isUtf8Locale(value);
    } else false;
}

fn isUtf8Locale(name: []const u8) bool {
    const dot = std.mem.indexOfScalar(u8, name, '.') orelse return false;
    const end = std.mem.indexOfScalarPos(u8, name, dot, '@') orelse name.len;
    const codeset = name[dot + 1 .. end];
    return std.ascii.eqlIgnoreCase(codeset, "utf-8") or std.ascii.eqlIgnoreCase(codeset, "utf8");
}

/// How many bytes at `i` make one character that has to be escaped, or 0 when
/// what is there may be written as it is.
fn escaped(text: []const u8, i: usize) usize {
    const c = text[i];
    if (c < 0x80) return if (c < 0x20 or c == 0x7f) 1 else 0;
    if (!utf8_names) return 1;
    const n: usize = std.unicode.utf8ByteSequenceLength(c) catch return 1;
    if (n > text.len - i) return 1;
    const cp = std.unicode.utf8Decode(text[i..][0..n]) catch return 1;
    // C1 controls, and the line and paragraph separators
    return if (cp < 0xa0 or cp == 0x2028 or cp == 0x2029) n else 0;
}

/// The length of the character at `i`, which `escaped` let through.
fn plainLen(text: []const u8, i: usize) usize {
    if (text[i] < 0x80) return 1;
    return std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
}

/// A file name formatted the way GNU's quotef()/quoteaf() show it in the C
/// locale: `quotef` quotes only when needed, `quoteaf` always. Use with `{f}`.
pub const Quoted = struct {
    text: []const u8,
    always: bool,

    pub fn format(q: Quoted, w: *Io.Writer) Io.Writer.Error!void {
        const name = q.text;
        if (name.len == 0) return w.writeAll("''");
        var has_ctl = false;
        var needs = false;
        var has_squote = false;
        var has_other = false; // specials other than the single quote
        var at: usize = 0;
        while (at < name.len) {
            const bad = escaped(name, at);
            if (bad > 0) {
                has_ctl = true;
                at += bad;
                continue;
            }
            const i = at;
            const c = name[i];
            at += plainLen(name, i);
            switch (c) {
                '\'' => has_squote = true,
                ' ', '!', '"', '$', '&', '(', ')', '*', ';', '<', '=', '>', '?', '[', '\\', '^', '`', '|', ':' => has_other = true,
                '#', '~' => if (i == 0) {
                    has_other = true;
                },
                '{', '}' => if (name.len == 1) {
                    has_other = true;
                },
                else => {},
            }
        }
        needs = has_ctl or has_squote or has_other;
        if (!needs) {
            if (!q.always) return w.writeAll(name);
            try w.writeByte('\'');
            try w.writeAll(name);
            return w.writeByte('\'');
        }
        if (!has_ctl and has_squote and !has_other and std.mem.indexOfAny(u8, name, "\"$`\\") == null) {
            try w.writeByte('"');
            try w.writeAll(name);
            return w.writeByte('"');
        }
        // Printable runs in '...' (a ' becomes '\''), other runs in $'...'.
        var i: usize = 0;
        var first = true;
        while (i < name.len) {
            const ctl = escaped(name, i) > 0;
            var j = i;
            while (j < name.len and (escaped(name, j) > 0) == ctl) j += if (ctl) escaped(name, j) else plainLen(name, j);
            if (ctl) {
                if (first) try w.writeAll("''");
                try w.writeAll("$'");
                for (name[i..j]) |c| switch (c) {
                    7 => try w.writeAll("\\a"),
                    8 => try w.writeAll("\\b"),
                    9 => try w.writeAll("\\t"),
                    10 => try w.writeAll("\\n"),
                    11 => try w.writeAll("\\v"),
                    12 => try w.writeAll("\\f"),
                    13 => try w.writeAll("\\r"),
                    else => try w.print("\\{o:0>3}", .{c}),
                };
                try w.writeByte('\'');
            } else {
                var from = i;
                // right after $'...' there is no quote to close before a '
                if (!first and name[i] == '\'') {
                    try w.writeAll("\\''");
                    from += 1;
                } else try w.writeByte('\'');
                for (name[from..j]) |c| {
                    if (c == '\'') try w.writeAll("'\\''") else try w.writeByte(c);
                }
                try w.writeByte('\'');
            }
            first = false;
            i = j;
        }
    }
};

/// Quote only if the shell would need it (GNU `quotef`).
pub fn quotef(text: []const u8) Quoted {
    return .{ .text = text, .always = false };
}

/// Always quote (GNU `quoteaf`, also GNU `quote` for non-file text).
pub fn quoteaf(text: []const u8) Quoted {
    return .{ .text = text, .always = true };
}

/// Diagnostic for a long option that did not match: "unrecognized" or, for an
/// abbreviation shared by several options, "ambiguous" (see `matchLong`).
pub fn badLong(ctx: Context, arg: []const u8, names: []const []const u8, m: LongMatch) void {
    switch (m) {
        .ambiguous => ambiguousLong(ctx, arg, names),
        else => unrecognizedLong(ctx, arg),
    }
}

/// Like `badLong` for programs whose diagnostics have no "Try --help" line
/// (they print their usage text instead): only the one-line message.
pub fn badLongPlain(ctx: Context, arg: []const u8, names: []const []const u8, m: LongMatch) void {
    switch (m) {
        .ambiguous => {
            const eq = std.mem.indexOfScalar(u8, arg, '=') orelse arg.len;
            const typed = arg[2..eq];
            var buf: [512]u8 = undefined;
            var w: Io.Writer = .fixed(&buf);
            w.print("option '{s}' is ambiguous; possibilities:", .{arg}) catch {};
            for (names) |n| {
                if (std.mem.startsWith(u8, n, typed)) w.print(" '--{s}'", .{n}) catch {};
            }
            warn(ctx, "{s}", .{w.buffered()});
        },
        else => warn(ctx, "unrecognized option '{s}'", .{arg}),
    }
}

/// Say that memory ran out and return `status`, the command's status for a
/// failure of its own. No command may stop for that without a word.
pub fn oom(ctx: Context, status: u8) u8 {
    warn(ctx, "memory exhausted", .{});
    return status;
}

/// One of a command's long options. Names with the same tag mean the same.
pub fn Long(comptime Tag: type) type {
    return struct { name: []const u8, tag: Tag, value: bool = false };
}

/// The names of a table of long options, for messages.
pub fn longNames(comptime table: anytype) [table.len][]const u8 {
    var names: [table.len][]const u8 = undefined;
    for (table, 0..) |o, i| names[i] = o.name;
    return names;
}

/// What a "--name" or "--name=value" argument turned out to be.
pub fn LongResult(comptime Tag: type) type {
    return union(enum) {
        /// `value` is set exactly when the option takes one.
        option: struct { tag: Tag, value: ?[]const u8 },
        unknown,
        ambiguous,
        /// "=value" on an option that takes none; the option's full name.
        unwanted_value: []const u8,
        /// The option takes a value and there is none; its full name.
        missing_value: []const u8,
    };
}

/// Match `args[i.*]`, which begins with "--", as getopt_long does: an exact
/// name wins, otherwise a prefix that only options of one meaning share. A
/// value that is not given with "=" is the next argument, and `i` moves to it.
pub fn longOption(comptime Tag: type, comptime table: []const Long(Tag), args: anytype, i: *usize) LongResult(Tag) {
    const names = comptime longNames(table);
    const meanings = comptime blk: {
        var m: [table.len]u8 = undefined;
        for (table, 0..) |o, k| m[k] = @intCast(@backingInt(o.tag));
        break :blk m;
    };
    const arg: []const u8 = args[i.*];
    const eq = std.mem.indexOfScalar(u8, arg, '=');
    const found = switch (matchLongSynonyms(arg[2 .. eq orelse arg.len], &names, &meanings)) {
        .found => |k| table[k],
        .none => return .unknown,
        .ambiguous => return .ambiguous,
    };
    var value: ?[]const u8 = if (eq) |e| arg[e + 1 ..] else null;
    if (!found.value and value != null) return .{ .unwanted_value = found.name };
    if (found.value and value == null) {
        if (i.* + 1 >= args.len) return .{ .missing_value = found.name };
        i.* += 1;
        value = args[i.*];
    }
    return .{ .option = .{ .tag = found.tag, .value = value } };
}

/// GNU's message for a `longOption` result that is not an option.
pub fn badLongOption(ctx: Context, arg: []const u8, comptime table: anytype, result: anytype) void {
    const names = comptime longNames(table);
    switch (result) {
        .option => unreachable,
        .unknown => unrecognizedLong(ctx, arg),
        .ambiguous => ambiguousLong(ctx, arg, &names),
        .unwanted_value => |name| warn(ctx, "option '--{s}' doesn't allow an argument\nTry '{s} --help' for more information.", .{ name, ctx.name }),
        .missing_value => |name| warn(ctx, "option '--{s}' requires an argument\nTry '{s} --help' for more information.", .{ name, ctx.name }),
    }
}

test "long options: abbreviations, synonyms and values" {
    const t = std.testing;
    const Tag = enum { quiet, file, verbose, version };
    const table = &[_]Long(Tag){
        .{ .name = "quiet", .tag = .quiet },              .{ .name = "quieter", .tag = .quiet },
        .{ .name = "file", .tag = .file, .value = true }, .{ .name = "verbose", .tag = .verbose },
        .{ .name = "version", .tag = .version },
    };
    const Case = struct { args: []const []const u8, want: LongResult(Tag), used: usize = 0 };
    const cases = [_]Case{
        .{ .args = &.{"--qui"}, .want = .{ .option = .{ .tag = .quiet, .value = null } } },
        .{ .args = &.{"--ver"}, .want = .ambiguous },
        .{ .args = &.{"--bogus"}, .want = .unknown },
        .{ .args = &.{"--quiet=1"}, .want = .{ .unwanted_value = "quiet" } },
        .{ .args = &.{"--fi"}, .want = .{ .missing_value = "file" } },
        .{ .args = &.{"--file="}, .want = .{ .option = .{ .tag = .file, .value = "" } } },
        .{ .args = &.{ "--file", "--quiet" }, .want = .{ .option = .{ .tag = .file, .value = "--quiet" } }, .used = 1 },
    };
    for (cases) |c| {
        var i: usize = 0;
        try t.expectEqualDeep(c.want, longOption(Tag, table, c.args, &i));
        try t.expectEqual(c.used, i);
    }
}

/// A string as GNU `quote()` prints it in messages such as "'abc' is not a
/// valid number": single-quoted with C escapes (\\ for a backslash, \' for a
/// quote, \a \b \t \n \v \f \r, and three-digit octal for other control
/// and non-ASCII bytes). Use with `{f}`.
pub const QuotedC = struct {
    text: []const u8,

    pub fn format(q: QuotedC, w: *Io.Writer) Io.Writer.Error!void {
        try w.writeByte('\'');
        var at: usize = 0;
        while (at < q.text.len) {
            const bad = escaped(q.text, at);
            if (bad == 0) {
                const n = plainLen(q.text, at);
                if (n > 1) {
                    try w.writeAll(q.text[at..][0..n]);
                    at += n;
                    continue;
                }
            }
            for (q.text[at..][0..@max(bad, 1)]) |c| switch (c) {
                '\\' => try w.writeAll("\\\\"),
                '\'' => try w.writeAll("\\'"),
                7 => try w.writeAll("\\a"),
                8 => try w.writeAll("\\b"),
                9 => try w.writeAll("\\t"),
                10 => try w.writeAll("\\n"),
                11 => try w.writeAll("\\v"),
                12 => try w.writeAll("\\f"),
                13 => try w.writeAll("\\r"),
                else => if (c < 0x20 or c >= 0x7f) try w.print("\\{o:0>3}", .{c}) else try w.writeByte(c),
            };
            at += @max(bad, 1);
        }
        try w.writeByte('\'');
    }
};

pub fn quoteC(text: []const u8) QuotedC {
    return .{ .text = text };
}

test "quotef/quoteaf follow GNU C-locale quoting" {
    const t = std.testing;
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("xaa", try std.fmt.bufPrint(&buf, "{f}", .{quotef("xaa")}));
    try t.expectEqualStrings("'xaa'", try std.fmt.bufPrint(&buf, "{f}", .{quoteaf("xaa")}));
    try t.expectEqualStrings("'p qaa'", try std.fmt.bufPrint(&buf, "{f}", .{quotef("p qaa")}));
    // GNU 9.7 (chmod -v, chown -v) shows a name with only a single quote in
    // double quotes; with other specials as '...' with '\'' for the quote.
    try t.expectEqualStrings("\"it's\"", try std.fmt.bufPrint(&buf, "{f}", .{quotef("it's")}));
    try t.expectEqualStrings("'it'\\''s a'", try std.fmt.bufPrint(&buf, "{f}", .{quotef("it's a")}));
    try t.expectEqualStrings("'a'$'\\n''b'", try std.fmt.bufPrint(&buf, "{f}", .{quotef("a\nb")}));
}

test "names in a UTF-8 locale and in the C locale (as GNU 9.7 prints them)" {
    defer utf8_names = false;
    var buf: [128]u8 = undefined;
    const cases = [_][3][]const u8{
        .{ "caf\xc3\xa9", "'caf'$'\\303\\251'", "'caf\xc3\xa9'" },
        .{ "a b\xc3\xa9", "'a b'$'\\303\\251'", "'a b\xc3\xa9'" },
        .{ "\xc3\xa9'q", "''$'\\303\\251'\\''q'", "\"\xc3\xa9'q\"" },
        .{ "c1\xc2\x9bz", "'c1'$'\\302\\233''z'", "'c1'$'\\302\\233''z'" },
        .{ "bad\xff", "'bad'$'\\377'", "'bad'$'\\377'" },
        .{ "\t' x", "''$'\\t'\\'' x'", "''$'\\t'\\'' x'" },
    };
    for (cases) |c| for ([_]bool{ false, true }) |utf8| {
        utf8_names = utf8;
        try std.testing.expectEqualStrings(c[if (utf8) 2 else 1], try std.fmt.bufPrint(&buf, "{f}", .{quoteaf(c[0])}));
    };
    try std.testing.expect(isUtf8Locale("en_US.UTF-8") and isUtf8Locale("C.utf8") and !isUtf8Locale("C") and !isUtf8Locale("en_US.ISO-8859-1"));
}
