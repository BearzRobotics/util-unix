// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! The interactive shell: prompts, the read-eval loop, line editing on a
//! terminal, history, the ENV startup file and the signal rules of POSIX.1-2024
//! sh ("INTERACTIVE USE", XCU 2.5.3 PS1/PS2/ENV, "Signals and Error Handling").
//!
//! The loop reads one complete command at a time (continuing with PS2 while
//! the text is incomplete), enters it in the history, runs it, saves the
//! history, and before each prompt reports finished jobs. On a terminal the line is edited by
//! `readline.zig` (emacs mode by default, `set -o vi` for vi mode); otherwise
//! it is read byte by byte so that commands which read standard input see the
//! rest of it. Prompts go to standard error.

const std = @import("std");
const numparse = @import("../num.zig");
const sys = @import("../../sys.zig");
const osio = @import("osio.zig");
const shell = @import("shell.zig");
const exec = @import("exec.zig");
const builtins = @import("builtins.zig");
const expand = @import("expand.zig");
const parser = @import("parser.zig");
const ast = @import("ast.zig");
const jobs = @import("jobs.zig");
const history = @import("history.zig");
const readline = @import("readline.zig");
const completion = @import("completion.zig");
const Shell = shell.Shell;
const Allocator = std.mem.Allocator;

// --- prompts -----------------------------------------------------------------------

/// A prompt (POSIX XCU 2.5.3 PS1): `!` is the history number and `!!` a `!`,
/// where the prompt itself has them. One that comes out of an expansion (a
/// directory or branch name, say) or is part of one (`$!`, `${x:-!}`) stays.
pub fn expandPrompt(sh: *Shell, a: Allocator, text: []const u8) Allocator.Error![]const u8 {
    if (std.mem.indexOfScalar(u8, text, '!') == null) return expand.promptText(sh, a, text);
    const num: u64 = if (sh.history) |h| h.nextNumber() else 1;
    // The text between the prompt's own `!`s is expanded piece by piece, so
    // that a number put in cannot run into what is before it, as in `$x!`.
    var out: std.ArrayList(u8) = .empty;
    var piece: std.ArrayList(u8) = .empty;
    var depth: usize = 0; // inside $( ) or ${ }
    var backquoted = false;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        const after: u8 = if (i + 1 < text.len) text[i + 1] else 0;
        if (c == '\\' and after != 0) {
            try piece.appendSlice(a, text[i .. i + 2]);
            i += 1;
            continue;
        }
        if (c == '$' and (after == '(' or after == '{' or after == '!' or after == '$')) {
            if (after == '(' or after == '{') depth += 1;
            try piece.appendSlice(a, text[i .. i + 2]);
            i += 1;
            continue;
        }
        if (c == '`') backquoted = !backquoted;
        if (depth > 0 and (c == ')' or c == '}')) depth -= 1;
        if (depth > 0 and c == '(') depth += 1;
        if (c != '!' or depth > 0 or backquoted) {
            try piece.append(a, c);
            continue;
        }
        try out.appendSlice(a, expand.promptText(sh, a, try a.dupe(u8, piece.items)));
        piece.clearRetainingCapacity();
        if (after == '!') {
            try out.append(a, '!');
            i += 1;
        } else try out.print(a, "{d}", .{num});
    }
    try out.appendSlice(a, expand.promptText(sh, a, try a.dupe(u8, piece.items)));
    return out.items;
}

/// ENV names a file: only parameters are expanded in it (POSIX), and a `!`
/// is part of the name. One with a command substitution is taken as it is.
fn expandEnvName(sh: *Shell, a: Allocator, text: []const u8) Allocator.Error![]const u8 {
    if (std.mem.indexOfScalar(u8, text, '`') != null or std.mem.indexOf(u8, text, "$(") != null) return text;
    return expand.promptText(sh, a, text);
}

// --- completeness ---------------------------------------------------------------------

/// True when `text` is a complete command (or has a syntax error that more
/// input cannot fix); false when the parser ran out of input inside a
/// construct, a quote or a here-document.
pub fn isComplete(sh: *Shell, text: []const u8) bool {
    var arena = std.heap.ArenaAllocator.init(sh.gpa);
    defer arena.deinit();
    var d: parser.Diag = .{};
    var p = parser.Parser.init(arena.allocator(), text, &d);
    p.aliases = exec.aliasLookup(sh);
    while (true) {
        const r = p.nextCommand() catch |e| switch (e) {
            error.Syntax => {
                if (d.kind == .unterminated_quote or d.kind == .unterminated_command_substitution or d.kind == .unterminated_arithmetic) return false;
                return d.token.len != 0;
            },
            error.OutOfMemory => return true,
        };
        if (p.warn_heredoc != null) return false;
        if (r == null) break;
    }
    // a trailing backslash-newline asks for more
    var n: usize = 0;
    const t = std.mem.trimEnd(u8, text, "\n");
    if (text.len > t.len) {
        while (t.len > n and t[t.len - 1 - n] == '\\') n += 1;
        if (n % 2 == 1) return false;
    }
    return true;
}

// --- terminal binding ---------------------------------------------------------------------

const TermCtx = struct {
    sh: ?*Shell = null,
    saved: ?sys.Termios = null,
    in_fd: i32 = 0,
    out_fd: i32 = 2,
};

fn tRead(ctx: ?*anyopaque, buf: []u8, timeout_ms: i32) readline.ReadResult {
    const t: *TermCtx = @ptrCast(@alignCast(ctx.?));
    if (timeout_ms >= 0) {
        if (!sys.pollIn(t.in_fd, timeout_ms)) {
            if (sys.errno() == sys.E_INTR and sys.peekPending(sys.SIGWINCH)) {
                _ = sys.takePending(sys.SIGWINCH);
                return .interrupted;
            }
            return .timeout;
        }
    }
    const n = sys.read(t.in_fd, buf) catch {
        if (sys.errno() == sys.E_INTR) {
            _ = sys.takePending(sys.SIGWINCH);
            const sh = t.sh orelse return .interrupted;
            const writes = trapWaiting(sh);
            // a trap's command gets the terminal as commands do
            if (writes) tRaw(ctx, false);
            const got = signalAtPrompt(sh);
            if (writes) tRaw(ctx, true);
            return switch (got) {
                .none => if (writes) .wrote else .interrupted,
                .abandon => .abort,
                .exit => .eof,
            };
        }
        // a command left the terminal non-blocking (dash turns that off too)
        if (sys.errno() == sys.E_AGAIN and sys.setBlocking(t.in_fd)) return .interrupted;
        return .eof;
    };
    if (n == 0) return .eof;
    return .{ .bytes = n };
}

fn trapWaiting(sh: *Shell) bool {
    var sig: u8 = 1;
    while (sig < sys.nsig) : (sig += 1) {
        if (sys.peekPending(sig)) if (sh.traps[sig]) |t| if (t.len > 0) return true;
    }
    return false;
}

/// A signal arrived while input was awaited: its trap runs now, not after the
/// next command. SIGINT abandons what is being typed, trapped or not.
fn signalAtPrompt(sh: *Shell) enum { none, abandon, exit } {
    const interrupted = sys.peekPending(2);
    exec.checkTraps(sh);
    if (sh.flow == .exit_shell and sh.explicit_exit) return .exit;
    sh.flow = .none;
    return if (interrupted) .abandon else .none;
}

fn tWrite(ctx: ?*anyopaque, bytes: []const u8) void {
    const t: *TermCtx = @ptrCast(@alignCast(ctx.?));
    sys.writeAll(t.out_fd, bytes) catch {};
}

fn tSize(ctx: ?*anyopaque) readline.Size {
    const t: *TermCtx = @ptrCast(@alignCast(ctx.?));
    if (sys.winsize(t.out_fd)) |w| return .{ .cols = w.cols, .rows = w.rows };
    return .{};
}

fn tRaw(ctx: ?*anyopaque, on: bool) void {
    const t: *TermCtx = @ptrCast(@alignCast(ctx.?));
    if (on) {
        const cur = sys.tcgetattr(t.in_fd) catch return;
        t.saved = cur;
        const raw = sys.termiosRaw(cur);
        sys.guardTerminal(t.in_fd, t.out_fd, cur);
        sys.tcsetattr(t.in_fd, &raw) catch {};
    } else if (t.saved) |s| {
        sys.tcsetattr(t.in_fd, &s) catch {};
        sys.unguardTerminal();
        t.saved = null;
    }
}

fn aliasLetter(ctx: ?*anyopaque, letter: u8) ?[]const u8 {
    const sh: *Shell = @ptrCast(@alignCast(ctx.?));
    const name = [1]u8{letter};
    return sh.aliases.get(&name);
}

// --- the loop ---------------------------------------------------------------------------------

pub const Session = struct {
    sh: *Shell,
    hist: history.History,
    term: TermCtx = .{},
    editor: readline.Editor,
    use_editor: bool,
    ignoreeof_count: u8 = 0,
    mail: Mail = .{},

    pub fn deinit(self: *Session) void {
        self.editor.deinit();
        self.hist.deinit();
        self.sh.history = null;
    }
};

/// New-mail notices before a prompt, as dash gives them (XCU sh, MAIL and
/// MAILPATH): a message when a file's modification time is not the one last
/// seen. The first look after either variable changes only records the times.
const Mail = struct {
    /// How many files of MAILPATH are watched (dash).
    const max = 10;

    times: [max]i64 = @splat(0),
    /// Hash of the list the times belong to.
    list: ?u64 = null,

    fn check(m: *Mail, sh: *Shell) void {
        const path_list = sh.getVar("MAILPATH");
        const list = path_list orelse sh.getVar("MAIL") orelse "";
        const hash = std.hash.Wyhash.hash(@intFromBool(path_list != null), list);
        const changed = m.list != hash;
        m.list = hash;
        var entries = std.mem.splitScalar(u8, list, ':');
        for (&m.times) |*seen| {
            const entry = entries.next() orelse break;
            const percent = std.mem.indexOfScalar(u8, entry, '%');
            const path = entry[0 .. percent orelse entry.len];
            if (path.len == 0) continue;
            const info = sys.stat(path, true) catch {
                seen.* = 0;
                continue;
            };
            if (!changed and info.mtime_sec != seen.*) {
                sh.errRaw(if (percent) |at| entry[at + 1 ..] else "you have mail");
                sh.errRaw("\n");
            }
            seen.* = info.mtime_sec;
        }
    }
};

fn varNum(sh: *Shell, name: []const u8) ?usize {
    const v = sh.getVar(name) orelse return null;
    return numparse.parseInt(usize, v, 10) catch null;
}

/// Take the erase, kill and end-of-file characters the terminal has now.
fn readControlChars(ed: *readline.Editor) void {
    const t = sys.tcgetattr(0) catch return;
    const c = sys.termiosChars(t);
    if (c.erase != 0) ed.erase_char = c.erase;
    if (c.kill != 0) ed.kill_char = c.kill;
    if (c.eof != 0) ed.eof_char = c.eof;
}

/// Enter interactive mode: job control, signals, history. Call after
/// `Shell.init`, before the first command.
pub fn setup(sh: *Shell, s: *Session, gpa: Allocator) void {
    sh.flags.interactive = true;
    s.* = .{ .sh = sh, .hist = history.History.init(gpa), .editor = undefined, .use_editor = false };
    sh.history = &s.hist;
    // POSIX: an interactive shell ignores SIGTERM, catches SIGINT (so that
    // `wait` and `read` are interrupted) and ignores SIGQUIT.
    // A signal that was ignored on entry stays ignored (and is what commands inherit).
    if (!sh.inherited_ignore[2]) _ = sys.setSignal(2, .catch_flag);
    if (!sh.inherited_ignore[3]) _ = sys.setSignal(3, .ignore);
    if (!sh.inherited_ignore[15]) _ = sys.setSignal(15, .ignore);
    _ = sys.setSignal(sys.SIGWINCH, .catch_flag);
    sh.flags.monitor = true;
    // before the job signals are ignored: a shell started in the background
    // has to be stoppable until it is brought to the foreground
    if (!jobs.enable(sh, true)) {
        sh.diagK(.no_job_control, null, "0: can't access tty; job control turned off", .{});
        sh.flags.monitor = false;
    }
    sh.ignoreJobSignals();
    if (!sh.flags.vi and !sh.flags.emacs) {
        sh.flags.emacs = true;
        sh.emacs_by_default = true;
    }
    const term_env = sh.getVar("TERM") orelse "";
    s.use_editor = osio.isatty(sh.env.io, 0) and osio.isatty(sh.env.io, 2) and !std.mem.eql(u8, term_env, "dumb");
    var ed = readline.Editor.init(gpa, .{ .ctx = &s.term, .read = tRead, .write = tWrite, .size = tSize, .setRaw = tRaw });
    ed.complete_fn = completion.complete;
    ed.cb_ctx = sh;
    ed.alias_fn = aliasLetter;
    if (s.use_editor) readControlChars(&ed);
    s.term.sh = sh;
    s.editor = ed;
    if (sys.geteuid() == 0 and sh.getVar("PS1") != null and std.mem.eql(u8, sh.getVar("PS1").?, "$ ")) sh.setVarRaw("PS1", "# ") catch {};
}

/// Source the file named by ENV (after parameter expansion) as POSIX
/// requires for interactive shells.
pub fn runEnvFile(sh: *Shell) void {
    // POSIX: ignored when the real and effective ids differ
    if (sys.idsDiffer()) return;
    var arena = std.heap.ArenaAllocator.init(sh.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const raw = a.dupe(u8, sh.getVar("ENV") orelse return) catch return;
    const path = expandEnvName(sh, a, raw) catch return;
    if (path.len == 0 or path[0] != '/') return;
    const text = exec.readStartup(sh, a, path) orelse return;
    const saved = sh.label;
    _ = exec.runSource(sh, text, .{}) catch |oe| sh.oom(oe);
    sh.label = saved;
    if (sh.flow == .interrupt or (sh.flow == .exit_shell and !sh.explicit_exit)) sh.flow = .none;
}

fn readPlainLine(sh: *Shell, a: Allocator, prompt: []const u8) Read {
    sh.errRaw(prompt);
    var line: std.ArrayList(u8) = .empty;
    var b: [1]u8 = undefined;
    while (true) {
        const n = sys.read(0, &b) catch {
            if (sys.errno() == sys.E_INTR) {
                switch (signalAtPrompt(sh)) {
                    .none => continue,
                    .abandon => {
                        sh.errRaw("\n");
                        return .interrupted;
                    },
                    .exit => return .eof,
                }
            }
            if (sys.errno() == sys.E_AGAIN and sys.setBlocking(0)) continue;
            return .eof;
        };
        if (n == 0) {
            if (line.items.len == 0) return .eof;
            line.append(a, '\n') catch return .eof;
            return .{ .text = line.items };
        }
        line.append(a, b[0]) catch return .eof;
        if (b[0] == '\n') return .{ .text = line.items };
    }
}

const Read = union(enum) { text: []const u8, eof, interrupted, edit: []const u8 };

fn readOne(s: *Session, a: Allocator, prompt: []const u8) Read {
    const sh = s.sh;
    if (s.use_editor and (sh.flags.vi or sh.flags.emacs)) {
        s.editor.mode = if (sh.flags.vi) .vi else .emacs;
        readControlChars(&s.editor);
        s.editor.history_first = s.hist.first;
        const r = s.editor.readLine(prompt, s.hist.lines()) catch return .eof;
        return switch (r) {
            .line => |l| .{ .text = a.dupe(u8, l) catch return .eof },
            .eof => .eof,
            .interrupted => .interrupted,
            .external_edit => |t| .{ .edit = a.dupe(u8, t) catch return .eof },
        };
    }
    return readPlainLine(sh, a, prompt);
}

/// Edit `text` with $VISUAL/$EDITOR/vi (vi-mode `v`) and return what the user
/// left in the file.
fn externalEdit(sh: *Shell, a: Allocator, text: []const u8) ?[]const u8 {
    const ed = sh.getVar("VISUAL") orelse sh.getVar("EDITOR") orelse "vi";
    const lines = std.fmt.allocPrint(a, "{s}\n", .{text}) catch return null;
    // only what a successful editor leaves is run (POSIX fc and vi `v`)
    switch (history.editText(sh, a, "edit", ed, lines) catch return null) {
        .text => |edited| return edited,
        .failed => return null,
        .system => |err| {
            const why = sys.strerror(err.errno);
            switch (err.step) {
                .create => sh.diagK(.history_error, null, "cannot create a temporary file: {s}", .{why}),
                .write => sh.diagK(.history_error, null, "cannot write {s}: {s}", .{ err.path.?, why }),
                .read => sh.diagK(.history_error, null, "cannot read {s}: {s}", .{ err.path.?, why }),
            }
            return null;
        },
    }
}

/// Run the interactive loop until `exit` or end of input; returns the exit
/// status.
pub fn loop(s: *Session) u8 {
    const sh = s.sh;
    // Loaded here, after the ENV file: it may set HISTFILE and HISTSIZE, and
    // the file is rewritten at exit from what was loaded.
    s.hist.setMax(varNum(sh, "HISTSIZE") orelse history.default_size);
    if (historyFile(sh)) |hf| s.hist.load(hf);
    while (true) {
        var arena = std.heap.ArenaAllocator.init(sh.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        sh.cmd_seq += 1;
        // what arrived between commands; a SIGINT has nothing here to abandon
        if (signalAtPrompt(sh) == .exit) return finish(s);
        jobs.notify(sh);
        s.mail.check(sh);
        s.hist.setMax(varNum(sh, "HISTSIZE") orelse history.default_size);
        var text: std.ArrayList(u8) = .empty;
        var first = true;
        while (true) {
            // a copy: expanding it may assign the variable
            const ps = a.dupe(u8, if (first) (sh.getVar("PS1") orelse "$ ") else (sh.getVar("PS2") orelse "> ")) catch |oe| return sh.oom(oe);
            const prompt = expandPrompt(sh, a, ps) catch ps;
            const input = readOne(s, a, prompt);
            // a trap that ran while the line was typed may have said `exit`
            if (sh.flow == .exit_shell and sh.explicit_exit) return finish(s);
            switch (input) {
                .text => |l| {
                    // only input starts the count of ^D again
                    s.ignoreeof_count = 0;
                    text.appendSlice(a, l) catch |oe| return sh.oom(oe);
                },
                .interrupted => {
                    text.clearRetainingCapacity();
                    first = true;
                    break;
                },
                .edit => |t| {
                    if (externalEdit(sh, a, t)) |e| {
                        text.clearRetainingCapacity();
                        text.appendSlice(a, e) catch |oe| return sh.oom(oe);
                        sh.errRaw(e);
                    } else {
                        // nothing runs, not even earlier lines of the command
                        text.clearRetainingCapacity();
                        first = true;
                    }
                    break;
                },
                .eof => {
                    if (text.items.len > 0 and !first) {
                        // end of input inside a command: let the parser report it
                        break;
                    }
                    if (sh.flags.ignoreeof and s.ignoreeof_count < 10) {
                        s.ignoreeof_count += 1;
                        sh.errRaw("Use \"exit\" to leave shell.\n");
                        text.clearRetainingCapacity();
                        break;
                    }
                    if (sh.jc and jobs.anyStopped(sh) and (sh.exit_warned == 0 or sh.exit_warned + 1 != sh.cmd_seq)) {
                        sh.exit_warned = sh.cmd_seq;
                        sh.diagBareK(.stopped_jobs, "", "You have stopped jobs.");
                        text.clearRetainingCapacity();
                        break;
                    }
                    return finish(s);
                },
            }
            first = false;
            if (isComplete(sh, text.items)) break;
        }
        const src = text.items;
        if (std.mem.trim(u8, src, " \t\n").len == 0) continue;
        sh.line = 0;
        s.hist.add(src) catch {};
        sh.hist_pending = true;
        _ = exec.runSource(sh, src, .{}) catch |oe| return sh.oom(oe);
        sh.hist_pending = false;
        saveHistory(sh);
        if (sh.flow == .exit_shell and sh.explicit_exit) return finish(s);
        // start the prompt on a line of its own, after the terminal's "^C"
        if (sh.flow == .interrupt) sh.errRaw("\n");
        sh.flow = .none;
        sh.explicit_exit = false;
    }
}

/// HISTFILE, which like ENV is not used when the real and effective ids differ.
fn historyFile(sh: *Shell) ?[]const u8 {
    if (sys.idsDiffer()) return null;
    const path = sh.getVar("HISTFILE") orelse return null;
    return if (path.len > 0) path else null;
}

/// Save what is new in the history, so that it is not lost with a shell that
/// is killed, whose terminal goes away or that is replaced by `exec`. A failure
/// is left for `finish` to report.
pub fn saveHistory(sh: *Shell) void {
    const hist = sh.history orelse return;
    if (!hist.unsaved()) return;
    if (historyFile(sh)) |hf| hist.save(sh.env.io, hf, false) catch {};
}

fn finish(s: *Session) u8 {
    const sh = s.sh;
    if (historyFile(sh)) |hf| s.hist.save(sh.env.io, hf, true) catch |e| {
        sh.diagK(.history_error, null, "cannot save the history to {s}: {s}", .{ hf, switch (e) {
            error.Sys => sys.strerror(sys.errno()),
            error.OutOfMemory => "out of memory",
            error.NotRegularFile => "not a regular file",
            error.TooLarge => "the file is too large",
            error.FileChanging => "the file keeps being replaced",
        } });
    };
    jobs.hangupAll(sh);
    return sh.finish();
}
