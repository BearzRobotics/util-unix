// SPDX-License-Identifier: GPL-3.0-or-later
//! sh: thin wrapper over `util_unix.sh`.
//!
//! sh [-abCefhimnuvx] [-o option] [+o option] [-c command [name [arg ...]] |
//!    -s | file [arg ...]]
//! sh --check file | --explain CODE | --diagnostics-catalog
//!
//! References: POSIX.1-2024 sh; behaviour and messages follow dash 0.5.12.
//!
//! Diagnostics style (never affects stdout, exit statuses or any behaviour
//! POSIX specifies): `--diagnostics=posix|rich|json|gcc|auto` or the
//! environment variable SH_DIAGNOSTICS. `auto` (the default) is rich when
//! standard error is a terminal and posix (dash's one-line wording)
//! otherwise, so scripts that parse stderr keep working. Colour only in the
//! rich style, only on a terminal that is not dumb; NO_COLOR takes colour only.

const std = @import("std");
const uu = @import("util_unix");
const num = uu.num;
const sys = uu.sys;
const cli = @import("../cli.zig");
const sh = uu.sh;
const diag = sh.diag;

const usage_text = @embedFile("sh_help.txt");

/// The whole text of a script file, for `--check`; null when it cannot be read.
fn readScript(gpa: std.mem.Allocator, fd: i32) error{TooLarge}!?[]u8 {
    var data: std.ArrayList(u8) = .empty;
    defer data.deinit(gpa);
    sys.readToEnd(gpa, fd, &data, sys.max_script_bytes) catch |e| {
        if (e == error.TooLarge) return error.TooLarge;
        return null;
    };
    return data.toOwnedSlice(gpa) catch null;
}

/// argv[0] of this process (Linux), or null.
fn argv0(buf: *[512]u8) ?[]const u8 {
    const fd = sys.open("/proc/self/cmdline", .{ .cloexec = true }, 0) catch return null;
    defer sys.close(fd);
    const n = sys.read(fd, buf) catch return null;
    const end = std.mem.indexOfScalar(u8, buf[0..n], 0) orelse n;
    return if (end == 0) null else buf[0..end];
}

fn parseStyle(s: []const u8) ?diag.Style {
    if (std.mem.eql(u8, s, "posix")) return .posix;
    if (std.mem.eql(u8, s, "rich")) return .rich;
    if (std.mem.eql(u8, s, "json")) return .json;
    if (std.mem.eql(u8, s, "gcc")) return .gcc;
    return null;
}

/// Write what was asked for; the exit status says whether all of it went out
/// (`sh --diagnostics-catalog > file` must not leave a short file and succeed).
fn writeOut(ctx: cli.Context, text: []const u8) u8 {
    sys.writeAll(1, text) catch {
        cli.warn(ctx, "write error: {s}", .{sys.strerror(sys.errno())});
        return 1;
    };
    return 0;
}

fn argError(ctx: cli.Context, style: diag.Style, comptime kind: diag.Kind, subject: []const u8, posix: []const u8) void {
    const e = diag.entryOf(kind);
    var arena = std.heap.ArenaAllocator.init(ctx.gpa);
    defer arena.deinit();
    const d: diag.Diagnostic = .{ .code = e.code, .kind = kind, .subject = subject, .posix = posix };
    const text = diag.render(arena.allocator(), &d, ctx.name, style, .none, false) catch return;
    sys.writeAll(2, text) catch {};
}

fn listOrExplain(ctx: cli.Context, list: bool, want: ?[]const u8, json: bool) u8 {
    var arena = std.heap.ArenaAllocator.init(ctx.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    if (want) |w| {
        var code_text: []const u8 = w;
        if (code_text.len > 2 and (code_text[0] == 'S' or code_text[0] == 's') and (code_text[1] == 'H' or code_text[1] == 'h')) code_text = code_text[2..];
        const code = num.parseInt(u16, code_text, 10) catch 0;
        const e = diag.entryByCode(code) orelse {
            var buf: [200]u8 = undefined;
            const m = std.fmt.bufPrint(&buf, "{s}: no such diagnostic code: {s}\n", .{ ctx.name, w }) catch "";
            sys.writeAll(2, m) catch {};
            return 2;
        };
        return writeOut(ctx, (if (json) diag.explainJson(a, e) else diag.explain(a, e)) catch return outOfMemory(ctx));
    }
    if (list and json) {
        return writeOut(ctx, diag.catalogJson(a) catch return outOfMemory(ctx));
    }
    var out: std.ArrayList(u8) = .empty;
    for (&diag.catalog) |*e| out.print(a, "SH{d} {s}\n", .{ e.code, @tagName(e.kind) }) catch return outOfMemory(ctx);
    return writeOut(ctx, out.items);
}

pub fn main(ctx: cli.Context) u8 {
    const gpa = ctx.gpa;
    var invocation: Invocation = .{
        // login(1) and su start a login shell by putting "-" before its name
        .login = std.mem.startsWith(u8, ctx.invoked, "-"),
    };
    defer invocation.long_names.deinit(gpa);
    // as dash: what the caller had blocked is not blocked for the script
    sys.clearSignalMask();
    if (readArguments(ctx, &invocation)) |status| return status;
    // As dash and bash: run as the real user and group, unless -p. Before any
    // file the caller chose is opened or run.
    if (!invocation.privileged) sh.dropPrivileges() catch {
        cli.warn(ctx, "cannot give up the privileges of another user or group: {s}", .{sys.strerror(sys.errno())});
        return 2;
    };
    if (invocation.list_diagnostics or invocation.explain != null) {
        return listOrExplain(ctx, invocation.list_diagnostics, invocation.explain, invocation.style == .json);
    }
    // an unknown option name is reported before a script is opened (dash, FreeBSD sh)
    for (invocation.long_names.items) |o| {
        if (!sh.builtins.knownOptName(o.name)) return illegalLongName(ctx, o);
    }
    // $0 of a script read from standard input is the name the shell was invoked by
    var argv0_buf: [512]u8 = undefined;
    const source = switch (findSource(ctx, &invocation, &argv0_buf)) {
        .ok => |found| found,
        .exit => |status| return status,
    };
    defer if (source.from == .file) sys.close(source.from.file.fd);
    if (source.from == .standard_input) invocation.flags.stdin_mode = true;

    const look = diagnosticsLook(ctx, invocation);
    var st_io = std.Io.Threaded.init_single_threaded;
    const shell = sh.Shell.init(.{ .io = st_io.io(), .gpa = gpa }, .{
        .name = source.name,
        .prog = ctx.name,
        .environ = ctx.environ,
        .flags = invocation.flags,
        .diag_style = look.style,
        .diag_color = look.emphasis,
        .label = source.label,
    }) catch return outOfMemory(ctx);
    defer shell.deinit();
    for (invocation.long_names.items) |o| {
        if (!sh.builtins.setNamedOption(shell, o.name, o.on)) return illegalLongName(ctx, o);
    }
    shell.setParams(source.params) catch return outOfMemory(ctx);
    // `-o` or `+o` with nothing after it lists the options, and the shell goes on
    if (invocation.print_options) |as_commands| _ = sh.exec.runSource(shell, if (as_commands) "set +o" else "set -o", .{ .echo = false }) catch return outOfMemory(ctx);
    // a startup file that exits ends the shell before anything else runs
    if (invocation.login and !runProfiles(shell)) return shell.finish();
    return runSource(ctx, shell, source, invocation.check, look.style);
}

/// What the command line asked for.
const Invocation = struct {
    flags: sh.Flags = .{},
    login: bool,
    privileged: bool = false,
    /// `-c`: the first operand is the commands.
    commands: bool = false,
    from_stdin: bool = false,
    explicit_stdin: bool = false,
    check: bool = false,
    list_diagnostics: bool = false,
    explain: ?[]const u8 = null,
    style: ?diag.Style = null,
    style_auto: bool = true,
    color: ColorWhen = .auto,
    /// `-o` or `+o` as the last word: list the options, `+o` as commands.
    print_options: ?bool = null,
    /// `-o name` and `+o name`, in order.
    long_names: std.ArrayList(LongName) = .empty,
    /// What follows the options.
    operands: []const [:0]const u8 = &.{},
};
const ColorWhen = enum { auto, always, never };
const LongName = struct { name: []const u8, on: bool };

fn illegalLongName(ctx: cli.Context, o: LongName) u8 {
    cli.warn(ctx, "0: Illegal option {s}o {s}", .{ if (o.on) "-" else "+", o.name });
    return 2;
}

/// Fill `invocation` from the arguments (and SH_DIAGNOSTICS). A status when
/// there is nothing more to do.
fn readArguments(ctx: cli.Context, invocation: *Invocation) ?u8 {
    if (cli.getenv(ctx, "SH_DIAGNOSTICS")) |v| {
        if (parseStyle(v)) |style| {
            invocation.style = style;
            invocation.style_auto = false;
        }
    }
    const args = ctx.args;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a: []const u8 = args[i];
        if (std.mem.eql(u8, a, "-") or std.mem.eql(u8, a, "--")) {
            i += 1;
            break;
        }
        if (a.len < 2 or (a[0] != '-' and a[0] != '+')) break;
        const done = if (std.mem.startsWith(u8, a, "--")) longArgument(ctx, invocation, &i) else letters(ctx, invocation, &i);
        if (done) |status| return status;
    }
    invocation.operands = args[i..];
    return null;
}

/// `args[i.*]`, an option of ours with a long name.
fn longArgument(ctx: cli.Context, invocation: *Invocation, i: *usize) ?u8 {
    const a: []const u8 = ctx.args[i.*];
    if (std.mem.startsWith(u8, a, "--diagnostics=")) {
        const v = a["--diagnostics=".len..];
        if (std.mem.eql(u8, v, "auto")) {
            invocation.style_auto = true;
            invocation.style = null;
        } else if (parseStyle(v)) |style| {
            invocation.style = style;
            invocation.style_auto = false;
        } else {
            argError(ctx, .posix, .invocation_option, a, "Illegal option --diagnostics value");
            return 2;
        }
    } else if (std.mem.eql(u8, a, "--posix")) {
        invocation.long_names.append(ctx.gpa, .{ .name = "posix", .on = true }) catch return outOfMemory(ctx);
    } else if (std.mem.eql(u8, a, "--check")) {
        invocation.check = true;
    } else if (std.mem.eql(u8, a, "--help")) {
        return writeOut(ctx, usage_text);
    } else if (std.mem.eql(u8, a, "--version")) {
        return if (cli.printVersion(ctx)) 0 else 1;
    } else if (std.mem.eql(u8, a, "--diagnostics-catalog")) {
        var arena = std.heap.ArenaAllocator.init(ctx.gpa);
        defer arena.deinit();
        return writeOut(ctx, diag.catalogMarkdown(arena.allocator()) catch return outOfMemory(ctx));
    } else if (std.mem.eql(u8, a, "--list-diagnostics")) {
        invocation.list_diagnostics = true;
    } else if (std.mem.startsWith(u8, a, "--color=") or std.mem.startsWith(u8, a, "--diagnostics-color=")) {
        const v = a[std.mem.indexOfScalar(u8, a, '=').? + 1 ..];
        invocation.color = std.meta.stringToEnum(ColorWhen, v) orelse {
            argError(ctx, .posix, .invocation_option, a, "Illegal option --color value (auto, always or never)");
            return 2;
        };
    } else if (std.mem.eql(u8, a, "--explain")) {
        i.* += 1;
        if (i.* >= ctx.args.len) {
            argError(ctx, .posix, .missing_argument, "--explain", "--explain requires a code such as SH1001");
            return 2;
        }
        invocation.explain = ctx.args[i.*];
    } else {
        var buf: [200]u8 = undefined;
        argError(ctx, invocation.style orelse .posix, .invocation_option, a, std.fmt.bufPrint(&buf, "Illegal option {s}", .{a}) catch "Illegal option");
        return 2;
    }
    return null;
}

/// `args[i.*]`, a word of option letters after "-" or "+"; `-o` takes the next word.
fn letters(ctx: cli.Context, invocation: *Invocation, i: *usize) ?u8 {
    const a: []const u8 = ctx.args[i.*];
    const on = a[0] == '-';
    for (a[1..]) |letter| switch (letter) {
        'l' => invocation.login = on,
        // keep differing real and effective ids (dash, bash)
        'p' => invocation.privileged = on,
        // `+c` is read like `-c` (dash and FreeBSD sh agree; POSIX does not define it)
        'c' => invocation.commands = true,
        's' => if (on) {
            invocation.from_stdin = true;
            invocation.explicit_stdin = true;
        },
        'o' => {
            i.* += 1;
            if (i.* >= ctx.args.len) {
                invocation.print_options = !on;
                i.* -= 1;
                continue;
            }
            invocation.long_names.append(ctx.gpa, .{ .name = ctx.args[i.*], .on = on }) catch return outOfMemory(ctx);
        },
        else => if (invocation.flags.byLetter(letter)) |flag| {
            flag.* = on;
        } else {
            var buf: [64]u8 = undefined;
            const option = std.fmt.bufPrint(&buf, "{c}{c}", .{ a[0], letter }) catch "-?";
            var message: [96]u8 = undefined;
            argError(ctx, invocation.style orelse .posix, .invocation_option, option, std.fmt.bufPrint(&message, "0: Illegal option {s}", .{option}) catch "0: Illegal option");
            return 2;
        },
    };
    return null;
}

/// Where the commands come from, what `$0` and diagnostics call it, and the
/// positional parameters.
const Source = struct {
    from: union(enum) {
        commands: []const u8,
        standard_input,
        /// The open script, the caller's to close.
        file: sh.exec.Script,
    },
    name: []const u8,
    label: []const u8 = "stdin",
    params: []const [:0]const u8,
    /// `-c` with `-s`: commands to run before standard input is read.
    first: ?[]const u8 = null,
};

fn findSource(ctx: cli.Context, invocation: *Invocation, argv0_buf: *[512]u8) union(enum) { ok: Source, exit: u8 } {
    var rest = invocation.operands;
    var commands = invocation.commands;
    var from_stdin = invocation.from_stdin;
    if (invocation.check) {
        if (rest.len == 0) {
            argError(ctx, .posix, .missing_argument, "--check", "--check requires a script file");
            return .{ .exit = 2 };
        }
        from_stdin = false;
        commands = false;
    }
    if (commands) {
        if (rest.len == 0) {
            argError(ctx, invocation.style orelse .posix, .missing_argument, "-c requires an argument", "0: -c requires an argument");
            return .{ .exit = 2 };
        }
        const text = rest[0];
        rest = rest[1..];
        var name: []const u8 = argv0(argv0_buf) orelse ctx.name;
        if (rest.len > 0) {
            name = rest[0];
            rest = rest[1..];
        }
        if (!from_stdin) return .{ .ok = .{ .from = .{ .commands = text }, .name = name, .label = "-c", .params = rest } };
        // With -s as well (in either order), the text runs and then standard
        // input is read, as with dash, which is then interactive on a terminal.
        interactiveOnTerminal(ctx, invocation);
        return .{ .ok = .{ .from = .standard_input, .first = text, .name = name, .label = "-c", .params = rest } };
    }
    if (from_stdin or rest.len == 0) {
        // Interactive: -i, or standard input and error are terminals (POSIX sh, "Interactive").
        if (!(invocation.explicit_stdin and rest.len > 0)) interactiveOnTerminal(ctx, invocation);
        return .{ .ok = .{ .from = .standard_input, .name = argv0(argv0_buf) orelse ctx.name, .params = rest } };
    }
    const path = rest[0];
    const fd = sys.open(path, .{ .cloexec = true }, 0) catch {
        var buf: [512]u8 = undefined;
        const e = sys.errno();
        argError(ctx, invocation.style orelse .posix, .cannot_open_script, path, std.fmt.bufPrint(&buf, "0: cannot open {s}: {s}", .{ path, if (e == sys.E_NOENT) "No such file" else sys.strerror(e) }) catch "Can't open script");
        return .{ .exit = 127 };
    };
    return .{ .ok = .{ .from = .{ .file = sh.exec.scriptFrom(fd) }, .name = path, .label = path, .params = rest[1..] } };
}

fn interactiveOnTerminal(ctx: cli.Context, invocation: *Invocation) void {
    if (!invocation.check and isTty(ctx, .stdin()) and isTty(ctx, .stderr())) invocation.flags.interactive = true;
}

/// The diagnostics style (explicit, else rich on a terminal, else posix) and
/// what it is drawn with.
fn diagnosticsLook(ctx: cli.Context, invocation: Invocation) struct { style: diag.Style, emphasis: diag.Emphasis } {
    const tty = isTty(ctx, .stderr());
    const style: diag.Style = invocation.style orelse if (invocation.style_auto and tty) .rich else .posix;
    // SPECS 6.3: by itself only on a terminal that is not dumb; NO_COLOR (an
    // empty one counts as unset) takes the colours and leaves the bold
    const emphasis: diag.Emphasis = if (style != .rich) .none else switch (invocation.color) {
        .always => .color,
        .never => .none,
        .auto => if (!tty or std.mem.eql(u8, cli.getenv(ctx, "TERM") orelse "", "dumb"))
            .none
        else if (cli.getenv(ctx, "NO_COLOR")) |v| (if (v.len > 0) .bold else .color) else .color,
    };
    return .{ .style = style, .emphasis = emphasis };
}

/// Run the `-c` text that comes before standard input. A status when it ended
/// the shell (`exit`, or an error that does), so nothing more is read.
fn runFirst(ctx: cli.Context, shell: *sh.Shell, source: Source) ?u8 {
    const text = source.first orelse return null;
    _ = sh.exec.runSource(shell, text, .{ .echo = false }) catch return outOfMemory(ctx);
    if (shell.exiting()) return shell.finish();
    // a `return` ends the text, not the shell
    shell.flow = .none;
    return null;
}

/// Run, or check, what the shell was started for; returns the exit status.
fn runSource(ctx: cli.Context, shell: *sh.Shell, source: Source, check: bool, style: diag.Style) u8 {
    const from_stdin = source.from == .standard_input;
    var session: sh.interactive.Session = undefined;
    var have_session = false;
    defer if (have_session) session.deinit();
    if (shell.flags.interactive and !check) {
        sh.interactive.setup(shell, &session, ctx.gpa);
        have_session = true;
        if (from_stdin) {
            sh.interactive.runEnvFile(shell);
            if (runFirst(ctx, shell, source)) |status| return status;
            return sh.interactive.loop(&session);
        }
    } else if (shell.flags.monitor) {
        _ = sh.jobs.enable(shell, false);
    }
    if (from_stdin and !check) {
        // (an interactive shell ran it above)
        if (!shell.flags.interactive) if (runFirst(ctx, shell, source)) |status| return status;
        _ = shell.runFd(0) catch {
            cli.warn(ctx, "out of memory", .{});
            return 2;
        };
        return shell.finish();
    }
    switch (source.from) {
        .commands => |text| {
            if (check) return runCheck(ctx, shell, text, source.label, if (style == .posix) .gcc else style);
            _ = sh.exec.runSource(shell, text, .{ .echo = false }) catch return outOfMemory(ctx);
        },
        .file => |script| {
            // a directory reads as an empty script (dash, FreeBSD sh)
            const directory = if (sys.fstat(script.fd)) |info| info.kind == .dir else |_| false;
            if (check) {
                const read = if (directory) ctx.gpa.alloc(u8, 0) catch return outOfMemory(ctx) else readScript(ctx.gpa, script.fd) catch {
                    cli.warn(ctx, "cannot read input: File too large", .{});
                    return 2;
                };
                const text = read orelse {
                    cli.warn(ctx, "cannot read input", .{});
                    return 2;
                };
                defer ctx.gpa.free(text);
                return runCheck(ctx, shell, text, source.label, if (style == .posix) .gcc else style);
            }
            if (!directory) _ = shell.runScript(script) catch return outOfMemory(ctx);
        },
        // --check names a file, so this is not reached with one
        .standard_input => {
            cli.warn(ctx, "cannot read input", .{});
            return 2;
        },
    }
    return shell.finish();
}

/// Login shell: /etc/profile, then ~/.profile (POSIX sh -l). False when one of
/// them ended the shell.
fn runProfiles(shell: *sh.Shell) bool {
    var arena = std.heap.ArenaAllocator.init(shell.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    if (sh.exec.readStartup(shell, a, "/etc/profile")) |t| if (!runProfile(shell, t)) return false;
    // HOME is the caller's word for where to look: not to be run with other ids
    if (sh.idsDiffer()) return true;
    if (shell.getVar("HOME")) |h| {
        const p = std.fmt.allocPrint(a, "{s}/.profile", .{h}) catch return true;
        if (sh.exec.readStartup(shell, a, p)) |t| return runProfile(shell, t);
    }
    return true;
}

fn runProfile(shell: *sh.Shell, text: []const u8) bool {
    _ = sh.exec.runSource(shell, text, .{}) catch {};
    switch (shell.flow) {
        // `return` ends the file, as in one read by `.`
        .return_func, .interrupt => shell.flow = .none,
        .exit_shell => {
            // an error does not close an interactive shell (as for ENV)
            if (shell.flags.interactive and !shell.explicit_exit) shell.flow = .none else return false;
        },
        else => {},
    }
    return true;
}

fn outOfMemory(ctx: cli.Context) u8 {
    cli.warn(ctx, "out of memory", .{});
    return 2;
}

fn reportFinding(ctx: cli.Context, f: sh.lint.Finding, label: []const u8, text: []const u8, style: diag.Style) void {
    var arena = std.heap.ArenaAllocator.init(ctx.gpa);
    defer arena.deinit();
    const e = diag.entryOf(f.kind);
    const dd: diag.Diagnostic = .{
        .code = e.code,
        .kind = f.kind,
        .severity = .warning,
        .label = label,
        .line = f.line,
        .column = f.column,
        .end_column = f.end_column,
        .subject = f.subject,
        .posix = e.summary,
        .source = text,
    };
    const out = diag.render(arena.allocator(), &dd, ctx.name, style, .none, false) catch return;
    sys.writeAll(2, out) catch {};
}

/// `sh --check`: parse (reporting syntax errors), then run the lint checks.
/// Exit 0 when clean, 1 with findings, 2 on a syntax error.
fn runCheck(ctx: cli.Context, shell: *sh.Shell, text: []const u8, label: []const u8, style: diag.Style) u8 {
    shell.flags.noexec = true;
    const st = shell.runString(text) catch return outOfMemory(ctx);
    if (st != 0) {
        if (sh.lint.functionKeywordLine(text)) |f| reportFinding(ctx, f, label, text, style);
        return 2;
    }
    var d: sh.parser.Diag = .{};
    var prog = shell.parse(text, &d) catch return outOfMemory(ctx);
    defer prog.deinit();
    var findings: std.ArrayList(sh.lint.Finding) = .empty;
    defer findings.deinit(ctx.gpa);
    sh.lint.check(ctx.gpa, prog.commands, &findings) catch return outOfMemory(ctx);
    for (findings.items) |f| reportFinding(ctx, f, label, text, style);
    return if (findings.items.len > 0) 1 else 0;
}

test "usage text names the options the shell takes" {
    try std.testing.expect(std.mem.startsWith(u8, usage_text, "Usage: sh"));
    for ([_][]const u8{ "-c", "-i", "-s", "--check", "--explain", "--diagnostics" }) |option| {
        try std.testing.expect(std.mem.indexOf(u8, usage_text, option) != null);
    }
}

fn isTty(ctx: cli.Context, file: std.Io.File) bool {
    return file.isTty(ctx.io) catch false;
}
