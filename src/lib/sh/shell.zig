// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! The shell's state: variables, functions, options, positional parameters,
//! traps and control-flow flags. Execution lives in `exec.zig`, expansion in
//! `expand.zig`, builtins in `builtins.zig`.
//!
//! The shell writes to file descriptors 0, 1 and 2 as the programs it
//! interprets do (redirections remap them, so the shell cannot hold a fixed
//! `Io.Writer`); it never prints anything on its own initiative, and reports
//! diagnostics through `reporter` when the host installs one (otherwise to
//! descriptor 2 in dash's `name: line: message` format). What it runs can end
//! the process and change process-wide state: see "An embedded shell owns its
//! process" in decision 0009.

const std = @import("std");
const sys = @import("../../sys.zig");
const osio = @import("osio.zig");
const ast = @import("ast.zig");
const parser = @import("parser.zig");
const diagmod = @import("diag.zig");
const exec = @import("exec.zig");
const jobs_mod = @import("jobs.zig");
const Allocator = std.mem.Allocator;

pub const Env = struct {
    io: std.Io,
    gpa: Allocator,
};

pub const Var = struct {
    /// Owned; null when declared (exported/readonly) but unset.
    value: ?[]u8 = null,
    exported: bool = false,
    readonly: bool = false,
};

pub const Flags = struct {
    allexport: bool = false, // -a
    notify: bool = false, // -b
    noclobber: bool = false, // -C
    errexit: bool = false, // -e
    noglob: bool = false, // -f
    hashall: bool = false, // -h
    interactive: bool = false, // -i
    monitor: bool = false, // -m
    noexec: bool = false, // -n
    stdin_mode: bool = false, // -s
    nounset: bool = false, // -u
    verbose: bool = false, // -v
    xtrace: bool = false, // -x
    ignoreeof: bool = false,
    nolog: bool = false,
    vi: bool = false,
    emacs: bool = false,
    pipefail: bool = false,
    /// `set -o posix`: refuse what POSIX does not define.
    posix: bool = false,

    /// The flag a one-letter option sets, or null.
    pub fn byLetter(self: *Flags, letter: u8) ?*bool {
        inline for (long_options) |o| if (o.flag) |field| {
            if (o.letter != 0 and o.letter == letter) return &@field(self, @tagName(field));
        };
        // -h has no long name
        return if (letter == 'h') &self.hashall else null;
    }

    /// The flag behind `set -o name`; null for an unknown name and for one
    /// that is accepted and does nothing.
    pub fn byName(self: *Flags, name: []const u8) ?*bool {
        inline for (long_options) |o| if (o.flag) |field| {
            if (std.mem.eql(u8, o.name, name)) return &@field(self, @tagName(field));
        };
        return null;
    }
};

pub const Option = struct {
    name: []const u8,
    letter: u8 = 0,
    flag: ?std.meta.FieldEnum(Flags),
};

/// The options with long names, in the order `set -o` lists them.
pub const long_options = [_]Option{
    .{ .name = "errexit", .letter = 'e', .flag = .errexit },
    .{ .name = "noglob", .letter = 'f', .flag = .noglob },
    .{ .name = "ignoreeof", .letter = 'I', .flag = .ignoreeof },
    .{ .name = "interactive", .letter = 'i', .flag = .interactive },
    .{ .name = "monitor", .letter = 'm', .flag = .monitor },
    .{ .name = "noexec", .letter = 'n', .flag = .noexec },
    .{ .name = "stdin", .letter = 's', .flag = .stdin_mode },
    .{ .name = "xtrace", .letter = 'x', .flag = .xtrace },
    .{ .name = "verbose", .letter = 'v', .flag = .verbose },
    .{ .name = "vi", .letter = 'V', .flag = .vi },
    .{ .name = "emacs", .letter = 'E', .flag = .emacs },
    .{ .name = "noclobber", .letter = 'C', .flag = .noclobber },
    .{ .name = "allexport", .letter = 'a', .flag = .allexport },
    .{ .name = "notify", .letter = 'b', .flag = .notify },
    .{ .name = "nounset", .letter = 'u', .flag = .nounset },
    .{ .name = "privileged", .flag = null },
    .{ .name = "nolog", .flag = .nolog },
    .{ .name = "pipefail", .flag = .pipefail },
    .{ .name = "debug", .flag = null },
    .{ .name = "posix", .flag = .posix },
};

/// `interrupt`: ^C in an interactive shell with no INT trap. Everything being
/// run is abandoned, back to the prompt.
pub const Flow = enum { none, break_loop, continue_loop, return_func, exit_shell, interrupt };

/// A builtin supplied by the host program (DKDE, tests).
pub const HostBuiltin = struct {
    ctx: ?*anyopaque = null,
    run: *const fn (ctx: ?*anyopaque, sh: *Shell, args: []const []const u8) u8,
};

pub const Diagnostic = diagmod.Diagnostic;
pub const DiagStyle = diagmod.Style;

pub const Options = struct {
    /// `$0` and the diagnostic prefix.
    name: []const u8 = "sh",
    /// Program name in the rich diagnostic header (`sh: file:3:1: error...`).
    prog: []const u8 = "sh",
    /// Initial variables (the process environment). Not retained.
    environ: ?*const std.process.Environ.Map = null,
    flags: Flags = .{},
    /// How diagnostics are written when no `reporter` is installed.
    diag_style: DiagStyle = .posix,
    /// ANSI colour in the rich style (the host decides: terminal, NO_COLOR).
    diag_color: diagmod.Emphasis = .none,
    /// Label for script name in diagnostics (`-c`, a path, `stdin`).
    label: []const u8 = "",
    /// For a host that embeds the shell and must outlive its scripts: `exec`
    /// runs its command in a child, and then ends the script with that
    /// command's status instead of replacing the process; an interrupt of a
    /// foreground job ends the script instead of signalling the process. A
    /// script can still change the process in other ways (decision 0009).
    keep_process: bool = false,
    /// Called instead of writing diagnostics to descriptor 2.
    reporter: ?*const fn (ctx: ?*anyopaque, d: *const Diagnostic) void = null,
    reporter_ctx: ?*anyopaque = null,
};

pub const Job = jobs_mod.Job;

pub const Saved = struct {
    name: []u8,
    old: ?Var,
    /// `local -`: the shell options to restore when the function returns.
    flags: ?Flags = null,
};

/// Store `value` under `key` in a map that owns its keys, returning the value it
/// replaces (the caller frees what that owns). If this fails the map is as it
/// was: a new entry never holds the caller's `key` or an unset value.
pub fn putOwned(comptime V: type, gpa: Allocator, map: *std.StringHashMapUnmanaged(V), key: []const u8, value: V) Allocator.Error!?V {
    if (map.getPtr(key)) |slot| {
        const old = slot.*;
        slot.* = value;
        return old;
    }
    const owned = try gpa.dupe(u8, key);
    errdefer gpa.free(owned);
    try map.putNoClobber(gpa, owned, value);
    return null;
}

/// The memory a piece of parsed code lives in. It is held by whoever is
/// running that code and by every function defined in it, and freed when the
/// last of them lets go: a function may be redefined or unset while it runs.
pub const Unit = struct {
    arena: std.heap.ArenaAllocator,
    refs: u32 = 1,

    pub fn create(gpa: Allocator) Allocator.Error!*Unit {
        const u = try gpa.create(Unit);
        u.* = .{ .arena = std.heap.ArenaAllocator.init(gpa) };
        return u;
    }

    pub fn retain(self: *Unit) *Unit {
        self.refs += 1;
        return self;
    }

    pub fn release(self: *Unit) void {
        self.refs -= 1;
        if (self.refs > 0) return;
        const gpa = self.arena.child_allocator;
        self.arena.deinit();
        gpa.destroy(self);
    }
};

pub const Func = struct {
    body: *const ast.Node,
    /// where `body` lives; null for code the host keeps
    unit: ?*Unit,
};

pub const Shell = struct {
    env: Env,
    gpa: Allocator,
    name: []u8,
    prog: []u8,
    vars: std.StringHashMapUnmanaged(Var) = .empty,
    funcs: std.StringHashMapUnmanaged(Func) = .empty,
    aliases: std.StringHashMapUnmanaged([]u8) = .empty,
    hash: std.StringHashMapUnmanaged([]u8) = .empty,
    host_builtins: std.StringHashMapUnmanaged(HostBuiltin) = .empty,
    params: std.ArrayList([]u8) = .empty,
    flags: Flags,
    status: u8 = 0,
    bg_pid: i32 = 0,
    pid: i32,
    line: u32 = 0,
    /// The traps, by signal number; 0 is EXIT. Null is no trap; an empty
    /// string ignores the signal.
    traps: [sys.nsig]?[]u8 = @splat(null),
    /// In a subshell: the traps the parent had when it was forked, reported
    /// by `trap` with no operands (POSIX.1-2024 2.14, trap) until the
    /// subshell sets that condition itself (`trap_set`).
    parent_traps: [sys.nsig]?[]u8 = @splat(null),
    trap_set: [sys.nsig]bool = @splat(false),
    /// Signals ignored by the shell on entry (cannot be trapped).
    inherited_ignore: [sys.nsig]bool = @splat(false),
    flow: Flow = .none,
    flow_count: u32 = 1,
    loop_depth: u32 = 0,
    func_depth: u32 = 0,
    /// How many calls, `eval`s and `.`s are running, and the stack address
    /// below which another is refused.
    nesting: u32 = 0,
    stack_floor: usize = 0,
    /// Index into `locals` where the running function's `local` entries start.
    locals_base: usize = 0,
    source_depth: u32 = 0,
    /// Errexit is suppressed while this is non-zero.
    noerrexit: u32 = 0,
    in_subshell: bool = false,
    jobs: std.ArrayList(*Job) = .empty,
    job_stamp: u64 = 0,
    /// Job control is on (`set -m`): jobs get process groups.
    jc: bool = false,
    /// Which of `job_signals` the shell itself set to be ignored.
    job_ignored: [3]bool = @splat(false),
    /// Controlling terminal descriptor (>= 10, close-on-exec) or -1.
    tty_fd: i32 = -1,
    shell_pgid: i32 = 0,
    /// The shell's process group before job control gave it one of its own.
    orig_pgrp: i32 = 0,
    tty_modes: ?sys.Termios = null,
    /// `exit` was requested explicitly (an interactive shell survives other
    /// errors that end a script).
    explicit_exit: bool = false,
    /// Number of the command being read by the interactive loop, and the one
    /// at which `exit` last warned about stopped jobs.
    cmd_seq: u64 = 0,
    /// Simple commands started so far, and the `return N` (N above 255) that
    /// `$?` still reports: its value and the count at which it was set.
    simple_seq: u64 = 0,
    wide_status: u32 = 0,
    wide_seq: u64 = 0,
    exit_warned: u64 = 0,
    /// Interactive-shell services supplied by `interactive.zig`.
    history: ?*@import("history.zig").History = null,
    /// The command being run was entered in the history before it ran (it is
    /// the history's newest entry and `fc` does not see it).
    hist_pending: bool = false,
    /// Commands run by `fc` that are inside one another.
    fc_depth: u8 = 0,
    /// `Options.keep_process`.
    keep_process: bool = false,
    /// Variables saved by `local`, restored when the function returns.
    locals: std.ArrayList(Saved) = .empty,
    /// The parsed code being run, which a function defined now points into.
    cur_unit: ?*Unit = null,
    reporter: ?*const fn (ctx: ?*anyopaque, d: *const Diagnostic) void = null,
    reporter_ctx: ?*anyopaque = null,
    /// getopts: position inside a grouped option argument.
    getopts_sub: usize = 0,
    /// `command -p`: searched instead of PATH while the one command is looked up
    lookup_path: ?[]const u8 = null,
    /// `eval`, or the file `.` is reading: what the shell's own errors in it
    /// are prefixed with (dash).
    err_context: ?[]const u8 = null,
    /// emacs is on only because an interactive shell chose it: `$-` leaves it out.
    emacs_by_default: bool = false,
    /// in a new child, the signal mask to put back (see `jobs.forkInto`)
    fork_mask: ?sys.SignalMask = null,
    getopts_last_optind: usize = 1,
    exit_status_override: ?u8 = null,
    in_exit_trap: bool = false,
    /// `$?` when the running trap action was entered: `exit` without an
    /// operand in a trap uses it (POSIX 2.14 exit).
    trap_status: ?u8 = null,
    /// Set while the shell is executing a trap handler.
    in_trap: u32 = 0,
    last_subst_status: ?u8 = null,
    /// Non-zero while a special builtin runs under `command` (errors do not
    /// end the shell).
    no_die: u32 = 0,
    /// A write to standard output failed (the builtin that ran reports status 1).
    out_failed: bool = false,
    diag_style: DiagStyle = .posix,
    diag_color: diagmod.Emphasis = .none,
    label: []u8 = &.{},
    /// Source text being run and the command-word columns of the current
    /// simple command (for excerpts).
    cur_src: []const u8 = "",
    /// the script line `cur_src` starts with
    cur_src_start: u32 = 1,
    cur_col: u32 = 0,
    cur_end_col: u32 = 0,

    pub fn init(env: Env, options: Options) Allocator.Error!*Shell {
        comptime {
            @setEvalBranchQuota(20_000);
            sys.checkShellNumbers();
        }
        const gpa = env.gpa;
        const self = try gpa.create(Shell);
        self.* = .{
            .env = env,
            .gpa = gpa,
            .name = &.{},
            .prog = &.{},
            .flags = options.flags,
            .pid = sys.getpid(),
            .diag_style = options.diag_style,
            .diag_color = options.diag_color,
            .keep_process = options.keep_process,
            .reporter = options.reporter,
            .reporter_ctx = options.reporter_ctx,
        };
        errdefer self.deinit();
        self.name = try gpa.dupe(u8, options.name);
        self.prog = try gpa.dupe(u8, options.prog);
        self.label = try gpa.dupe(u8, options.label);
        if (options.environ) |m| {
            var it = m.iterator();
            while (it.next()) |e| {
                if (!@import("lexer.zig").isName(e.key_ptr.*)) continue;
                try self.setVarRaw(e.key_ptr.*, e.value_ptr.*);
                self.vars.getPtr(e.key_ptr.*).?.exported = true;
            }
        }
        // the usual way to ask a program for nothing but POSIX
        if (self.getVar("POSIXLY_CORRECT") != null) self.flags.posix = true;
        // whatever the environment says (POSIX)
        try self.setVarRaw("IFS", " \t\n");
        self.vars.getPtr("IFS").?.exported = false;
        if (self.getVar("PATH") == null) try self.setVarRaw("PATH", "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin");
        try self.setVarRaw("OPTIND", "1");
        if (self.getVar("PS1") == null) try self.setVarRaw("PS1", "$ ");
        if (self.getVar("PS2") == null) try self.setVarRaw("PS2", "> ");
        if (self.getVar("PS4") == null) try self.setVarRaw("PS4", "+ ");
        var ppid_buf: [16]u8 = undefined;
        try self.setVarRaw("PPID", std.fmt.bufPrint(&ppid_buf, "{d}", .{sys.getppid()}) catch "");
        try self.initPwd();
        for (1..sys.nsig) |i| self.inherited_ignore[i] = sys.getSignal(@intCast(i)) == .ignore;
        // While SIGCHLD is ignored the kernel reaps children itself and their
        // statuses are lost, so the shell never leaves it ignored. Programs it
        // runs still inherit the ignore (see `exec.execProgram`).
        if (self.inherited_ignore[sys.SIGCHLD]) _ = sys.setSignal(sys.SIGCHLD, .default);
        return self;
    }

    /// Signals an interactive shell with job control ignores (POSIX: SIGTSTP,
    /// SIGTTIN, SIGTTOU; SIGINT/SIGQUIT/SIGTERM are handled by the loop).
    /// A trap the user set stays as it is. What the shell does change it
    /// remembers, for `restoreJobSignals`.
    pub fn ignoreJobSignals(self: *Shell) void {
        for (job_signals, &self.job_ignored) |s, *mine| {
            if (self.traps[s] != null or sys.getSignal(s) == .ignore) continue;
            mine.* = sys.setSignal(s, .ignore);
        }
    }

    /// Undo `ignoreJobSignals`, except where a trap has been set since.
    pub fn restoreJobSignals(self: *Shell) void {
        for (job_signals, &self.job_ignored) |s, *mine| {
            if (mine.* and self.traps[s] == null) _ = sys.setSignal(s, .default);
            mine.* = false;
        }
    }

    const job_signals = [_]u8{ 20, 21, 22 }; // TSTP, TTIN, TTOU

    fn initPwd(self: *Shell) Allocator.Error!void {
        var buf: [4096]u8 = undefined;
        const phys = osio.getcwd(self.env.io, &buf) catch return;
        if (self.getVar("PWD")) |p| {
            if (p.len > 0 and p[0] == '/') {
                const a = sys.stat(p, true) catch null;
                const b = sys.stat(phys, true) catch null;
                if (a != null and b != null and a.?.ino == b.?.ino and a.?.dev == b.?.dev) {
                    self.vars.getPtr("PWD").?.exported = true;
                    return;
                }
            }
        }
        try self.setVarRaw("PWD", phys);
        self.vars.getPtr("PWD").?.exported = true;
    }

    pub fn deinit(self: *Shell) void {
        const gpa = self.gpa;
        if (self.inherited_ignore[sys.SIGCHLD]) _ = sys.setSignal(sys.SIGCHLD, .ignore);
        var vit = self.vars.iterator();
        while (vit.next()) |e| {
            if (e.value_ptr.value) |v| gpa.free(v);
            gpa.free(e.key_ptr.*);
        }
        self.vars.deinit(gpa);
        var fit = self.funcs.iterator();
        while (fit.next()) |e| {
            if (e.value_ptr.unit) |u| u.release();
            gpa.free(e.key_ptr.*);
        }
        self.funcs.deinit(gpa);
        var ait = self.aliases.iterator();
        while (ait.next()) |e| {
            gpa.free(e.key_ptr.*);
            gpa.free(e.value_ptr.*);
        }
        self.aliases.deinit(gpa);
        var hit = self.hash.iterator();
        while (hit.next()) |e| {
            gpa.free(e.key_ptr.*);
            gpa.free(e.value_ptr.*);
        }
        self.hash.deinit(gpa);
        var bit = self.host_builtins.iterator();
        while (bit.next()) |e| gpa.free(e.key_ptr.*);
        self.host_builtins.deinit(gpa);
        for (self.params.items) |p| gpa.free(p);
        self.params.deinit(gpa);
        for (self.traps) |t| if (t) |s| gpa.free(s);
        jobs_mod.clearAll(self);
        for (self.parent_traps) |t| if (t) |s| gpa.free(s);
        self.jobs.deinit(gpa);
        for (self.locals.items) |l| {
            gpa.free(l.name);
            if (l.old) |o| if (o.value) |v| gpa.free(v);
        }
        self.locals.deinit(gpa);
        gpa.free(self.name);
        gpa.free(self.prog);
        gpa.free(self.label);
        gpa.destroy(self);
    }

    /// An allocation failed while a command was being run: say so (without
    /// allocating) and end the script with a failure. Carrying on would run
    /// later commands with values that are missing or cut short, whatever
    /// `set -e` says. (An interactive shell goes back to its prompt.)
    pub fn oom(self: *Shell, _: Allocator.Error) u8 {
        // a host that takes the diagnostics gets this one too
        if (self.reporter != null) self.diagK(.other, null, "out of memory", .{}) else self.errRaw("sh: out of memory\n");
        self.flow = .exit_shell;
        self.status = 2;
        return 2;
    }

    /// `setVar` failed: status 2 for a read-only variable, `oom` otherwise.
    pub fn setFailed(self: *Shell, e: SetError) u8 {
        return switch (e) {
            error.ReadOnly => 2,
            error.OutOfMemory => self.oom(error.OutOfMemory),
        };
    }

    // --- variables ---------------------------------------------------------

    pub fn getVar(self: *const Shell, name: []const u8) ?[]const u8 {
        const v = self.vars.get(name) orelse return null;
        return v.value;
    }

    pub const SetError = error{ ReadOnly, OutOfMemory };

    /// Set a variable, honouring `readonly` and `set -a`.
    pub fn setVar(self: *Shell, name: []const u8, value: []const u8) SetError!void {
        if (self.vars.get(name)) |v| if (v.readonly) return error.ReadOnly;
        try self.setVarRaw(name, value);
        if (self.flags.allexport) self.vars.getPtr(name).?.exported = true;
    }

    /// Set a variable ignoring `readonly` (used for the shell's own
    /// variables such as PWD and OPTIND).
    pub fn setVarRaw(self: *Shell, name: []const u8, value: []const u8) Allocator.Error!void {
        const gpa = self.gpa;
        if (std.mem.eql(u8, name, "PATH")) self.clearHash();
        const copy = try gpa.dupe(u8, value);
        errdefer gpa.free(copy);
        const gop = try self.vars.getOrPut(gpa, name);
        if (gop.found_existing) {
            if (gop.value_ptr.value) |old| gpa.free(old);
            gop.value_ptr.value = copy;
        } else {
            errdefer _ = self.vars.remove(name);
            gop.key_ptr.* = try gpa.dupe(u8, name);
            gop.value_ptr.* = .{ .value = copy };
        }
    }

    /// Forget the remembered command locations (a new PATH, `hash -r`).
    pub fn clearHash(self: *Shell) void {
        var it = self.hash.iterator();
        while (it.next()) |e| {
            self.gpa.free(e.key_ptr.*);
            self.gpa.free(e.value_ptr.*);
        }
        self.hash.clearRetainingCapacity();
    }

    /// `cd` invalidates the remembered locations that are relative to the old directory.
    pub fn clearRelativeHash(self: *Shell) void {
        var drop: std.ArrayList([]const u8) = .empty;
        defer drop.deinit(self.gpa);
        var it = self.hash.iterator();
        while (it.next()) |e| {
            // without room to list them, forget them all
            if (e.value_ptr.*.len == 0 or e.value_ptr.*[0] != '/') drop.append(self.gpa, e.key_ptr.*) catch return self.clearHash();
        }
        for (drop.items) |k| if (self.hash.fetchRemove(k)) |kv| {
            self.gpa.free(kv.key);
            self.gpa.free(kv.value);
        };
    }

    pub fn unsetVar(self: *Shell, name: []const u8) SetError!void {
        const v = self.vars.getPtr(name) orelse return;
        if (v.readonly) return error.ReadOnly;
        if (std.mem.eql(u8, name, "PATH")) self.clearHash();
        if (v.value) |old| self.gpa.free(old);
        v.value = null;
        // unset also drops the export attribute (dash, FreeBSD sh): a later
        // assignment does not export again.
        if (self.vars.fetchRemove(name)) |kv| self.gpa.free(kv.key);
    }

    pub fn setExported(self: *Shell, name: []const u8, on: bool) Allocator.Error!void {
        if (!self.vars.contains(name)) _ = try putOwned(Var, self.gpa, &self.vars, name, .{});
        self.vars.getPtr(name).?.exported = on;
    }

    pub fn setReadonly(self: *Shell, name: []const u8) Allocator.Error!void {
        if (!self.vars.contains(name)) _ = try putOwned(Var, self.gpa, &self.vars, name, .{});
        self.vars.getPtr(name).?.readonly = true;
    }

    /// "NAME=value" strings of the exported variables, allocated from `a`.
    pub fn environ(self: *const Shell, a: Allocator) Allocator.Error![][]const u8 {
        var list: std.ArrayList([]const u8) = .empty;
        var it = self.vars.iterator();
        while (it.next()) |e| {
            if (!e.value_ptr.exported) continue;
            const v = e.value_ptr.value orelse continue;
            try list.append(a, try std.fmt.allocPrint(a, "{s}={s}", .{ e.key_ptr.*, v }));
        }
        return list.toOwnedSlice(a);
    }

    /// Replace the positional parameters.
    pub fn setParams(self: *Shell, args: []const []const u8) Allocator.Error!void {
        var fresh: std.ArrayList([]u8) = .empty;
        errdefer {
            for (fresh.items) |p| self.gpa.free(p);
            fresh.deinit(self.gpa);
        }
        try fresh.ensureTotalCapacityPrecise(self.gpa, args.len);
        for (args) |a| fresh.appendAssumeCapacity(try self.gpa.dupe(u8, a));
        for (self.params.items) |p| self.gpa.free(p);
        self.params.deinit(self.gpa);
        self.params = fresh;
    }

    // --- output and diagnostics -------------------------------------------

    /// Write to standard output (descriptor 1). False on failure.
    pub fn out(self: *Shell, bytes: []const u8) bool {
        sys.writeAll(1, bytes) catch {
            self.out_failed = true;
            return false;
        };
        return true;
    }

    /// Write raw text to standard error (descriptor 2).
    pub fn errRaw(self: *Shell, bytes: []const u8) void {
        _ = self;
        sys.writeAll(2, bytes) catch {};
    }

    /// A diagnostic in dash's wording with an explicit catalog kind. `subject`
    /// is the name, path or number the rich message talks about; null means
    /// the whole formatted text.
    pub fn diagK(self: *Shell, kind: diagmod.Kind, subject: ?[]const u8, comptime fmt: []const u8, args: anytype) void {
        var buf: [2048]u8 = undefined;
        const msg = self.wholeMessage(&buf, fmt, args);
        defer if (msg.ptr != &buf) self.gpa.free(msg);
        var whole: [2048]u8 = undefined;
        const text = if (self.err_context) |c| std.fmt.bufPrint(&whole, "{s}: {s}", .{ c, msg }) catch msg else msg;
        self.diagWith2(text, false, .{ .kind = kind, .subject = subject orelse msg });
    }

    /// The formatted message: in `buf` if it fits, else allocated (the caller
    /// frees it). Without memory it is `buf` again, cut off.
    fn wholeMessage(self: *Shell, buf: []u8, comptime fmt: []const u8, args: anytype) []const u8 {
        return std.fmt.bufPrint(buf, fmt, args) catch
            std.fmt.allocPrint(self.gpa, fmt, args) catch diagmod.bounded(buf, fmt, args);
    }

    /// Like `diagK` for messages dash prints without any prefix (trap, getopts).
    pub fn diagBareK(self: *Shell, kind: diagmod.Kind, subject: ?[]const u8, msg: []const u8) void {
        self.diagWith2(msg, true, .{ .kind = kind, .subject = subject orelse msg });
    }

    /// `name: line: cmd: message` for builtins.
    pub fn diagCmdK(self: *Shell, kind: diagmod.Kind, subject: ?[]const u8, cmd: []const u8, comptime fmt: []const u8, args: anytype) void {
        var buf: [2048]u8 = undefined;
        const msg = self.wholeMessage(&buf, "{s}: " ++ fmt, .{cmd} ++ args);
        defer if (msg.ptr != &buf) self.gpa.free(msg);
        self.diagWith2(msg, false, .{ .kind = kind, .subject = subject orelse msg });
    }

    /// Report with an explicit kind and a ready message.
    pub fn diagKind(self: *Shell, kind: diagmod.Kind, subject: []const u8, msg: []const u8) void {
        self.diagWith2(msg, false, .{ .kind = kind, .subject = subject });
    }

    fn diagWith2(self: *Shell, msg: []const u8, bare: bool, c: diagmod.Classified) void {
        const e = diagmod.entryOf(c.kind);
        var col = self.cur_col;
        var end_col = self.cur_end_col;
        if (self.line >= self.cur_src_start and self.line > 0 and self.cur_src.len > 0) {
            if (diagmod.sourceLine(self.cur_src, self.line - self.cur_src_start + 1)) |text| {
                if (diagmod.refine(text, self.cur_col, c.kind, c.subject)) |sp| {
                    col = sp.col;
                    end_col = sp.end;
                }
            }
        }
        var d: Diagnostic = .{
            .code = e.code,
            .kind = c.kind,
            .label = self.label,
            .line = self.line,
            .column = col,
            .end_column = end_col,
            .subject = c.subject,
            .posix = msg,
            .bare = bare,
            .source = self.cur_src,
            .source_start = self.cur_src_start,
        };
        self.emit(&d);
    }

    /// Hand a diagnostic to the host's reporter or render it to descriptor 2.
    pub fn emit(self: *Shell, d: *const Diagnostic) void {
        if (self.reporter) |r| {
            r(self.reporter_ctx, d);
            return;
        }
        if (d.severity == .warning and self.diag_style == .posix) return;
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        var dd = d.*;
        dd.prog = self.prog;
        const text = diagmod.render(arena.allocator(), &dd, self.name, self.diag_style, self.diag_color, self.flags.interactive) catch return;
        self.errRaw(text);
    }

    // --- registration for hosts -------------------------------------------

    /// Register a builtin implemented by the host. It is found before
    /// functions? No: after special builtins and functions, before `PATH`.
    pub fn registerBuiltin(self: *Shell, name: []const u8, b: HostBuiltin) Allocator.Error!void {
        _ = try putOwned(HostBuiltin, self.gpa, &self.host_builtins, name, b);
    }

    // --- running -----------------------------------------------------------

    pub const RunError = error{OutOfMemory};

    /// Parse and run `src`; returns the exit status of the last command.
    /// A syntax error is reported as a diagnostic and gives status 2.
    /// Note how far the stack may grow from here. Done at the outermost level
    /// each time, as a library caller may use another thread.
    fn measureStack(self: *Shell) void {
        const limit = sys.getrlimit(3) catch return;
        const size: usize = @intCast(@min(limit.soft, 1 << 30));
        // Left over for what one level may still need, and for the
        // arguments and environment above the first frame.
        const spare = @min(size / 4, 1 << 20);
        self.stack_floor = @frameAddress() -| (size - spare);
    }

    /// One level further in; `leave` undoes it. False when nesting has used
    /// the stack up: that is reported, and the shell is to exit.
    pub fn enter(self: *Shell) bool {
        if (self.nesting == 0) self.measureStack();
        if (@frameAddress() >= self.stack_floor) {
            self.nesting += 1;
            return true;
        }
        self.diagKind(.too_deep, "recursion too deep", "recursion too deep");
        self.status = 2;
        self.flow = .exit_shell;
        return false;
    }

    pub fn leave(self: *Shell) void {
        self.nesting -= 1;
    }

    pub fn runString(self: *Shell, src: []const u8) RunError!u8 {
        return exec.runSource(self, src, .{});
    }

    /// Run a script read incrementally from a descriptor (standard input).
    pub fn runFd(self: *Shell, fd: i32) RunError!u8 {
        return exec.runStream(self, fd, .{});
    }

    /// Run a script file opened with `exec.openScript`, as it is read.
    pub fn runScript(self: *Shell, script: exec.Script) RunError!u8 {
        return exec.runStream(self, script.fd, .{ .ahead = script.regular });
    }

    /// Parse without running (the library half of `sh -n`).
    pub fn parse(self: *Shell, src: []const u8, d: *parser.Diag) parser.Error!ast.Program {
        return parser.parseProgram(self.gpa, src, d);
    }

    /// True when the shell was asked to exit (`exit`, `set -e`, fatal error).
    pub fn exiting(self: *const Shell) bool {
        return self.flow == .exit_shell;
    }

    /// Run the EXIT trap and return the final exit status.
    pub fn finish(self: *Shell) u8 {
        exec.runExitTrap(self);
        jobs_mod.disable(self);
        return self.status;
    }
};
