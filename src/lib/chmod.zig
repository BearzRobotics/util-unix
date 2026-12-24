// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! The engine of chmod: examine, change, then descend, reporting as events.
//!
//! Written from POSIX.1-2024 chmod, the GNU coreutils manual ("chmod
//! invocation", "Traversing symlinks"), chmod(2), fchmodat(2), open(2), the
//! interfaces of `mode.zig`, `treewalk.zig` and `fsown.zig`, and the output
//! and system calls observed from the previous util-unix build.
//!
//! A directory is changed before it is opened, so that a mode can grant the
//! access the walk needs. Entries are named relative to open directories, no
//! call follows a link that was not seen as one, and a directory is entered
//! only if what was opened is what was examined.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const mode_mod = @import("mode.zig");
const fsown = @import("fsown.zig");
const treewalk = @import("treewalk.zig");

pub const Verbosity = enum {
    off,
    /// `-c`: report only actual changes.
    changes,
    /// `-v`: report every file processed.
    verbose,
};

/// Which symbolic links to follow while walking (`-P`, `-H`, `-L`).
pub const Traversal = treewalk.Traversal;

/// What to change the mode to.
pub const Change = union(enum) {
    /// A `chmod` MODE operand, octal or symbolic. Must satisfy `validMode`.
    mode_text: []const u8,
    /// `--reference`: set exactly these bits.
    fixed: u16,
};

/// True when `text` is a valid MODE operand.
pub fn validMode(text: []const u8) bool {
    return mode_mod.apply(text, 0, false, 0) != null;
}

pub const ProblemKind = enum {
    /// Could not examine the path ("cannot access").
    cannot_access,
    /// A symbolic link that points nowhere ("cannot operate on dangling
    /// symlink").
    dangling_symlink,
    /// With `dereference_links`, a link met on the way that names nothing.
    cannot_dereference,
    /// The change itself failed ("changing permissions of").
    changing_permissions,
    cannot_read_directory,
    /// Reading a directory failed part-way.
    read_failed,
    /// What was opened is not the directory that was examined: another process
    /// replaced it during the walk. It is not descended into.
    directory_changed,
    /// `preserve_root`: refused to change or enter "/" recursively. Reported
    /// even with `quiet`.
    dangerous_root,
};

pub const Problem = struct {
    kind: ProblemKind,
    path: []const u8,
    cause: ?anyerror = null,
};

pub const Event = union(enum) {
    /// A file was processed; reported for `-c` (only if the mode differs) and
    /// `-v` (always). `old` and `new` are the permission bits (07777).
    changed: struct { path: []const u8, old: u16, new: u16 },
    /// `-v`: the mode could not be changed.
    change_failed: struct { path: []const u8, old: u16, new: u16 },
    /// `-v`: an operand or entry could not be examined, or a directory read.
    could_not_access: []const u8,
    /// `-v`: a symbolic link was left alone, itself and what it names.
    link_skipped: []const u8,
    problem: Problem,
    /// The umask kept a bit the mode asked to clear or set (a failure,
    /// reported after the change was applied). `wanted` is what the mode text
    /// alone would have produced.
    umask_kept: struct { path: []const u8, got: u16, wanted: u16 },
};

/// Receives events. Slices in an event are valid only during the call.
pub const Reporter = struct {
    context: ?*anyopaque = null,
    on_event: *const fn (context: ?*anyopaque, event: Event) void,
};

pub const Options = struct {
    change: Change,
    /// The process umask, used by symbolic modes without a `who`.
    umask: u16 = 0,
    recurse: bool = false,
    /// Identity of "/" for `--preserve-root` (`fsown.statAt(cwd, "/", true)`):
    /// a recursive walk neither changes nor enters that directory, whether it is
    /// the operand or is reached through a link. Null disables the check.
    preserve_root: ?fsown.Stat = null,
    traversal: Traversal = .command_line,
    /// `-h`: do not look through symbolic links (they are then skipped, since
    /// their own mode cannot be changed).
    no_dereference: bool = false,
    verbosity: Verbosity = .off,
    /// `--dereference` given with `recurse`: also change what the links met on
    /// the way name. Which directories are walked is `traversal`'s business.
    dereference_links: bool = false,
    /// Report (and fail on) bits that the umask kept a symbolic mode from
    /// clearing. GNU does so only for a mode given like an option, as in
    /// `chmod -w f`, where it may surprise.
    report_umask: bool = false,
    /// `-f`: suppress problem reports (the result still reflects failure).
    quiet: bool = false,
    reporter: Reporter,
    /// Directory that relative paths are resolved against; null is the
    /// current directory.
    base: ?Io.Dir = null,
};

/// True when `path` names the root directory, however it is spelled ("/", "//",
/// "/.", "/tmp/..", a symlink to "/", a bind mount of it). For
/// `--preserve-root`. On Linux the files are compared by device and inode, which
/// needs no /proc; if "/" itself cannot be examined the answer is yes, so a
/// caller that guards on it fails closed.
pub fn isRoot(io: Io, path: []const u8) bool {
    // nothing to examine for a name that is only slashes
    if (path.len > 0 and std.mem.allEqual(u8, path, '/')) return true;
    const cwd = Io.Dir.cwd();
    const root = fsown.statAt(cwd, "/", true) catch |err| switch (err) {
        // no device and inode to compare: resolve the name instead
        error.Unsupported => {
            var buf: [Io.Dir.max_path_bytes]u8 = undefined;
            const len = cwd.realPathFile(io, path, &buf) catch return false;
            return std.mem.eql(u8, buf[0..len], "/");
        },
        else => return true,
    };
    const st = fsown.statAt(cwd, path, true) catch return false;
    return st.sameFile(root);
}

const Engine = struct {
    io: Io,
    opts: Options,
    stack: treewalk.Stack(void),
    /// The current file as shown to the user.
    path: std.ArrayList(u8) = .empty,
    ok: bool = true,

    fn emit(e: *Engine, event: Event) void {
        e.opts.reporter.on_event(e.opts.reporter.context, event);
    }

    fn problem(e: *Engine, kind: ProblemKind, cause: ?anyerror) void {
        // not a failure of the file: leave the request for `checkCancel`
        if (cause) |err| if (err == error.Canceled) return e.io.recancel();
        e.ok = false;
        if (!e.opts.quiet or kind == .dangerous_root) {
            e.emit(.{ .problem = .{ .kind = kind, .path = e.path.items, .cause = cause } });
        }
    }

    /// A file of which nothing is known, so that nothing is done to it.
    fn inaccessible(e: *Engine, kind: ProblemKind, cause: anyerror) void {
        if (cause == error.Canceled) return e.io.recancel();
        e.problem(kind, cause);
        if (e.opts.verbosity == .verbose) e.emit(.{ .could_not_access = e.path.items });
    }

    /// Handle one operand or directory entry.
    fn visit(e: *Engine, parent: Io.Dir, name: []const u8) (Allocator.Error || Io.Cancelable)!void {
        const o = e.opts;
        const operand = e.stack.depth() == 0;
        var st = parent.statFile(e.io, name, .{ .follow_symlinks = false }) catch |err|
            return e.inaccessible(.cannot_access, err);
        const is_link = st.kind == .sym_link;
        // whether a link to a directory is walked into
        const walks = o.recurse and o.traversal.follows(operand);
        var change = true;

        if (is_link) {
            // whether the mode of what the link names is to be changed
            change = !o.no_dereference and
                (!o.recurse or o.traversal.follows(operand) or o.dereference_links);
            if (!change) {
                if (o.verbosity == .verbose) e.emit(.{ .link_skipped = e.path.items });
                if (!walks) return;
                // a link only to be walked through may lead nowhere
                const named = parent.statFile(e.io, name, .{}) catch |err| return treewalk.keepCancel(e.io, err);
                if (named.kind != .directory) return;
            }
            st = parent.statFile(e.io, name, .{}) catch |err| {
                const kind: ProblemKind = if (err != error.FileNotFound)
                    .cannot_access
                else if (o.recurse and !o.traversal.follows(operand))
                    .cannot_dereference
                else
                    .dangling_symlink;
                return e.inaccessible(kind, err);
            };
        }

        const descend = o.recurse and st.kind == .directory and (!is_link or walks);
        const follow = is_link or (operand and !o.no_dereference and o.traversal.follows(true));
        var identity: ?fsown.Stat = null;
        // A recursive run may change a directory it does not enter: one
        // reached through a link with `dereference_links`.
        if (descend or (o.recurse and change and st.kind == .directory)) {
            identity = fsown.statAt(parent, name, follow) catch null;
            // before the change, so that "/" is refused untouched
            if (o.preserve_root) |root| {
                // without an identity the guard cannot be applied
                const id = identity orelse return e.problem(.cannot_access, error.Unexpected);
                if (id.sameFile(root)) return e.problem(.dangerous_root, null);
            }
        }

        // Only what was seen to be a link is followed, except for an operand
        // that is to be taken as the caller named it.
        const as_named = operand and !o.no_dereference and (!o.recurse or o.traversal.follows(true));
        if (change) e.setMode(parent, name, st, is_link or as_named);
        if (!descend) return;

        // a link, or a mount, may lead back up
        if (identity) |id| if (e.stack.contains(id)) return;
        const dir = e.stack.open(parent, name, follow) catch |err| return e.inaccessible(.cannot_read_directory, err);
        if (identity) |id| {
            _ = e.stack.verify(dir, id) catch |err| return e.lost(err);
        } else if (comptime builtin.os.tag == .linux) {
            // The name could not be examined a second time: the first look
            // still has to agree with what was opened.
            const opened = e.stack.verify(dir, null) catch |err| return e.lost(err);
            if (opened.ino != st.inode) {
                dir.close(e.io);
                return e.problem(.directory_changed, null);
            }
        }
        try e.stack.push(dir, name, follow, identity, e.path.items.len, {});
    }

    fn setMode(e: *Engine, parent: Io.Dir, name: []const u8, st: Io.File.Stat, follow: bool) void {
        // a system without mode bits has nothing to compute from
        if (comptime !@hasDecl(Io.File.Permissions, "toMode")) {
            return e.problem(.changing_permissions, error.OperationUnsupported);
        } else {
            const old: u16 = @intCast(st.permissions.toMode() & 0o7777);
            const is_dir = st.kind == .directory;
            const new = switch (e.opts.change) {
                .fixed => |bits| bits,
                .mode_text => |text| mode_mod.apply(text, old, is_dir, e.opts.umask) orelse {
                    e.ok = false; // the caller did not check `validMode`
                    return;
                },
            };
            parent.setFilePermissions(e.io, name, .fromMode(new), .{ .follow_symlinks = follow }) catch |err| {
                e.problem(.changing_permissions, err);
                // reported under -v also when -f silences the diagnostic
                if (err != error.Canceled and e.opts.verbosity == .verbose) {
                    e.emit(.{ .change_failed = .{ .path = e.path.items, .old = old, .new = new } });
                }
                return;
            };

            if (e.opts.verbosity == .verbose or (e.opts.verbosity == .changes and old != new)) {
                e.emit(.{ .changed = .{ .path = e.path.items, .old = old, .new = new } });
            }
            if (e.opts.report_umask and e.opts.change == .mode_text) {
                const wanted = mode_mod.apply(e.opts.change.mode_text, old, is_dir, 0).?;
                if (new & ~wanted != 0) {
                    e.ok = false;
                    if (!e.opts.quiet) e.emit(.{ .umask_kept = .{ .path = e.path.items, .got = new, .wanted = wanted } });
                }
            }
        }
    }

    /// A directory cannot be opened again, or something else is in its place.
    fn lost(e: *Engine, err: anyerror) void {
        if (err == error.DirectoryChanged) {
            e.problem(.directory_changed, null);
        } else {
            e.problem(.cannot_read_directory, err);
        }
    }

    fn walk(e: *Engine, operand: []const u8) (Allocator.Error || Io.Cancelable)!void {
        try e.path.appendSlice(e.stack.gpa, operand);
        try e.io.checkCancel();
        try e.visit(e.stack.base, operand);
        while (e.stack.depth() > 0) {
            try e.io.checkCancel();
            switch (try e.stack.step(&e.path)) {
                .entry => |at| try e.visit(at.dir, at.entry.name),
                .lost => |err| {
                    e.lost(err);
                    e.stack.pop();
                },
                .leave => |read_error| {
                    if (read_error) |err| e.problem(.read_failed, err);
                    e.stack.pop();
                },
            }
        }
        try e.io.checkCancel();
    }
};

/// Process one operand. Returns true when nothing failed. `gpa` holds the
/// display path during a walk.
pub fn run(io: Io, gpa: Allocator, path: []const u8, opts: Options) (Allocator.Error || Io.Cancelable)!bool {
    var engine: Engine = .{
        .io = io,
        .opts = opts,
        .stack = .{ .io = io, .gpa = gpa, .base = opts.base orelse Io.Dir.cwd() },
    };
    defer engine.path.deinit(gpa);
    defer engine.stack.deinit();
    try engine.walk(path);
    return engine.ok;
}

const testing = std.testing;

/// Events as one line each.
const Log = struct {
    list: std.ArrayList([]u8) = .empty,

    fn deinit(log: *Log) void {
        for (log.list.items) |line| testing.allocator.free(line);
        log.list.deinit(testing.allocator);
    }

    fn reporter(log: *Log) Reporter {
        return .{ .context = log, .on_event = on };
    }

    fn on(context: ?*anyopaque, event: Event) void {
        const log: *Log = @ptrCast(@alignCast(context.?));
        const gpa = testing.allocator;
        const line = switch (event) {
            .changed => |c| std.fmt.allocPrint(gpa, "changed {s} {o:0>4}->{o:0>4}", .{ c.path, c.old, c.new }),
            .change_failed => |c| std.fmt.allocPrint(gpa, "failed {s} {o:0>4}->{o:0>4}", .{ c.path, c.old, c.new }),
            .could_not_access => |p| std.fmt.allocPrint(gpa, "inaccessible {s}", .{p}),
            .link_skipped => |p| std.fmt.allocPrint(gpa, "skipped {s}", .{p}),
            .problem => |p| std.fmt.allocPrint(gpa, "problem {t} {s}", .{ p.kind, p.path }),
            .umask_kept => |u| std.fmt.allocPrint(gpa, "umask {s} {o:0>4} {o:0>4}", .{ u.path, u.got, u.wanted }),
        } catch @panic("out of memory");
        log.list.append(gpa, line) catch @panic("out of memory");
    }
};

fn modeOf(dir: Io.Dir, name: []const u8) !u16 {
    const st = try dir.statFile(testing.io, name, .{});
    return @intCast(st.permissions.toMode() & 0o7777);
}

/// "d" with a file, a subdirectory and a link to a file outside it.
fn makeTree(tmp: *testing.TmpDir) !void {
    const io = testing.io;
    try tmp.dir.createDirPath(io, "d/sub");
    try tmp.dir.writeFile(io, .{ .sub_path = "d/a", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = "d/sub/b", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = "outside", .data = "" });
    try tmp.dir.symLink(io, "../outside", "d/link", .{});
}

/// Replace "d/sub" once it has been examined and before it is opened, and
/// require the walk to leave the replacement's contents alone.
fn expectSwapContained(traversal: Traversal, replacement: enum { link, other_directory }) !void {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "d/sub");
    try tmp.dir.createDir(io, "victim", .default_dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "victim/canary", .data = "" });
    try tmp.dir.setFilePermissions(io, "victim/canary", .fromMode(0o600), .{});

    const Swap = struct {
        dir: Io.Dir,
        to_link: bool,
        done: bool = false,
        refused: bool = false,

        fn on(context: ?*anyopaque, event: Event) void {
            const s: *@This() = @ptrCast(@alignCast(context.?));
            switch (event) {
                // reported after the change and before the directory is opened
                .changed => |c| if (std.mem.eql(u8, c.path, "d/sub")) s.swap() catch @panic("swap failed"),
                .problem => |p| if (std.mem.eql(u8, p.path, "d/sub")) {
                    s.refused = true;
                },
                else => {},
            }
        }

        fn swap(s: *@This()) !void {
            try s.dir.rename("d/sub", s.dir, "moved", testing.io);
            if (s.to_link) {
                try s.dir.symLink(testing.io, "../victim", "d/sub", .{ .is_directory = true });
            } else {
                try s.dir.rename("victim", s.dir, "d/sub", testing.io);
            }
            s.done = true;
        }
    };
    var swap: Swap = .{ .dir = tmp.dir, .to_link = replacement == .link };
    const ok = try run(io, testing.allocator, "d", .{
        .change = .{ .fixed = 0o755 },
        .recurse = true,
        .traversal = traversal,
        .verbosity = .verbose,
        .reporter = .{ .context = &swap, .on_event = Swap.on },
        .base = tmp.dir,
    });
    try testing.expect(swap.done);
    try testing.expect(swap.refused);
    try testing.expect(!ok);
    const canary = if (swap.to_link) "victim/canary" else "d/sub/canary";
    try testing.expectEqual(@as(u16, 0o600), try modeOf(tmp.dir, canary));
}

test "octal mode on one file, reported with -v and -c" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "f", .data = "" });
    try tmp.dir.setFilePermissions(testing.io, "f", .fromMode(0o644), .{});
    var log: Log = .{};
    defer log.deinit();
    var opts: Options = .{ .change = .{ .mode_text = "600" }, .verbosity = .verbose, .reporter = log.reporter(), .base = tmp.dir };
    try testing.expect(try run(testing.io, testing.allocator, "f", opts));
    try testing.expectEqual(@as(u16, 0o600), try modeOf(tmp.dir, "f"));
    opts.verbosity = .changes;
    try testing.expect(try run(testing.io, testing.allocator, "f", opts)); // no change: silent
    try testing.expectEqual(@as(usize, 1), log.list.items.len);
    try testing.expectEqualStrings("changed f 0644->0600", log.list.items[0]);
}

test "a traversal choice means nothing without recursion" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "f", .data = "" });
    try tmp.dir.setFilePermissions(testing.io, "f", .fromMode(0o666), .{});
    try tmp.dir.symLink(testing.io, "f", "l", .{});
    var log: Log = .{};
    defer log.deinit();
    const opts: Options = .{ .change = .{ .mode_text = "go-rwx" }, .traversal = .physical, .reporter = log.reporter(), .base = tmp.dir };
    try testing.expect(try run(testing.io, testing.allocator, "l", opts));
    try testing.expectEqual(@as(u16, 0o600), try modeOf(tmp.dir, "f"));
}

test "recursion is pre-order and skips symlinks met on the way" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try makeTree(&tmp);
    var log: Log = .{};
    defer log.deinit();
    const opts: Options = .{ .change = .{ .mode_text = "go-rwx" }, .recurse = true, .verbosity = .verbose, .reporter = log.reporter(), .base = tmp.dir };
    try testing.expect(try run(testing.io, testing.allocator, "d", opts));
    try testing.expectEqualStrings("changed d", log.list.items[0][0..9]);
    // the link is named once, as left alone, and nothing is changed through it
    var skipped: usize = 0;
    for (log.list.items) |l| {
        if (std.mem.eql(u8, l, "skipped d/link")) skipped += 1 else try testing.expect(std.mem.indexOf(u8, l, "link") == null);
    }
    try testing.expectEqual(@as(usize, 1), skipped);
    try testing.expectEqual(@as(usize, 5), log.list.items.len); // d, a, sub, sub/b, link
}

test "a directory keeps setgid unless the mode names it" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(testing.io, "d", .default_dir);
    try tmp.dir.setFilePermissions(testing.io, "d", .fromMode(0o2755), .{});
    var log: Log = .{};
    defer log.deinit();
    var opts: Options = .{ .change = .{ .mode_text = "750" }, .reporter = log.reporter(), .base = tmp.dir };
    try testing.expect(try run(testing.io, testing.allocator, "d", opts));
    try testing.expectEqual(@as(u16, 0o2750), try modeOf(tmp.dir, "d"));
    opts.change = .{ .mode_text = "02750" };
    try testing.expect(try run(testing.io, testing.allocator, "d", opts));
    try testing.expectEqual(@as(u16, 0o2750), try modeOf(tmp.dir, "d"));
    opts.change = .{ .mode_text = "00750" };
    try testing.expect(try run(testing.io, testing.allocator, "d", opts));
    try testing.expectEqual(@as(u16, 0o750), try modeOf(tmp.dir, "d"));
}

test "a missing file is a problem; quiet hides the report but not the failure" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var log: Log = .{};
    defer log.deinit();
    var opts: Options = .{ .change = .{ .mode_text = "600" }, .reporter = log.reporter(), .base = tmp.dir };
    try testing.expect(!try run(testing.io, testing.allocator, "nope", opts));
    try testing.expectEqualStrings("problem cannot_access nope", log.list.items[0]);
    opts.quiet = true;
    try testing.expect(!try run(testing.io, testing.allocator, "nope", opts));
    try testing.expectEqual(@as(usize, 1), log.list.items.len);
}

test "the umask leaves bits a symbolic mode asked to clear, and that is a failure" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "f", .data = "" });
    try tmp.dir.setFilePermissions(testing.io, "f", .fromMode(0o666), .{});
    var log: Log = .{};
    defer log.deinit();
    var opts: Options = .{ .change = .{ .mode_text = "-w" }, .umask = 0o022, .report_umask = true, .reporter = log.reporter(), .base = tmp.dir };
    // "-w" with no who clears only the bits outside the umask (u+w), so g+w
    // and o+w stay although the user asked for no write bits at all.
    try testing.expect(!try run(testing.io, testing.allocator, "f", opts));
    try testing.expectEqual(@as(u16, 0o466), try modeOf(tmp.dir, "f"));
    try testing.expectEqualStrings("umask f 0466 0444", log.list.items[0]);
    // not asked for: nothing to say
    opts.report_umask = false;
    try testing.expect(try run(testing.io, testing.allocator, "f", opts));
    try testing.expectEqual(@as(usize, 1), log.list.items.len);
}

test "--reference style fixed bits and a dangling link argument" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "f", .data = "" });
    try tmp.dir.symLink(testing.io, "nowhere", "dang", .{});
    var log: Log = .{};
    defer log.deinit();
    var opts: Options = .{ .change = .{ .fixed = 0o640 }, .reporter = log.reporter(), .base = tmp.dir };
    try testing.expect(try run(testing.io, testing.allocator, "f", opts));
    try testing.expectEqual(@as(u16, 0o640), try modeOf(tmp.dir, "f"));
    try testing.expect(!try run(testing.io, testing.allocator, "dang", opts));
    try testing.expectEqualStrings("problem dangling_symlink dang", log.list.items[0]);
    opts.no_dereference = true; // -h: the link itself, silently left alone
    try testing.expect(try run(testing.io, testing.allocator, "dang", opts));
}

test "a subdirectory swapped for a symlink during the walk is not followed" {
    try expectSwapContained(.command_line, .link);
    try expectSwapContained(.physical, .link);
    // under -L too: the entry examined was a directory, not a link
    try expectSwapContained(.logical, .link);
}

test "a subdirectory swapped for another directory during the walk is not entered" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    try expectSwapContained(.command_line, .other_directory);
}

test "isRoot recognises every spelling of the root directory" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const u8{ "/", "//", "/.", "/..", "/./.", "/tmp/.." }) |path| try testing.expect(isRoot(testing.io, path));
    for ([_][]const u8{ "/tmp", ".", "/nonexistent-zz", "" }) |path| try testing.expect(!isRoot(testing.io, path));
}

test "preserve_root stops the walk at that directory however it is reached" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "tree");
    try tmp.dir.createDir(testing.io, "other", .default_dir);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "other/canary", .data = "" });
    try tmp.dir.setFilePermissions(testing.io, "other/canary", .fromMode(0o600), .{});
    try tmp.dir.setFilePermissions(testing.io, "other", .fromMode(0o700), .{});
    try tmp.dir.symLink(testing.io, "../other", "tree/link", .{});
    var log: Log = .{};
    defer log.deinit();
    var opts: Options = .{
        .change = .{ .fixed = 0o755 },
        .recurse = true,
        .traversal = .logical,
        .quiet = true, // the refusal is reported all the same
        .preserve_root = try fsown.statAt(tmp.dir, "other", true), // pretend it is "/"
        .reporter = log.reporter(),
        .base = tmp.dir,
    };
    for ([_][]const u8{ "tree", "other" }) |operand| {
        try testing.expect(!try run(testing.io, testing.allocator, operand, opts));
        try testing.expectEqual(@as(u16, 0o700), try modeOf(tmp.dir, "other"));
        try testing.expectEqual(@as(u16, 0o600), try modeOf(tmp.dir, "other/canary"));
    }
    try testing.expectEqualStrings("problem dangerous_root tree/link", log.list.items[0]);
    try testing.expectEqualStrings("problem dangerous_root other", log.list.items[1]);
    // without recursion the directory itself may be changed
    opts.recurse = false;
    try testing.expect(try run(testing.io, testing.allocator, "other", opts));
}

test "preserve_root covers a link that is changed but not entered" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "tree");
    try tmp.dir.createDir(testing.io, "other", .default_dir);
    try tmp.dir.setFilePermissions(testing.io, "other", .fromMode(0o700), .{});
    try tmp.dir.symLink(testing.io, "../other", "tree/link", .{});
    var log: Log = .{};
    defer log.deinit();
    const opts: Options = .{
        .change = .{ .fixed = 0o755 },
        .recurse = true,
        .traversal = .command_line,
        .dereference_links = true,
        .preserve_root = try fsown.statAt(tmp.dir, "other", true), // pretend it is "/"
        .reporter = log.reporter(),
        .base = tmp.dir,
    };
    try testing.expect(!try run(testing.io, testing.allocator, "tree", opts));
    try testing.expectEqual(@as(u16, 0o700), try modeOf(tmp.dir, "other"));
    try testing.expectEqualStrings("problem dangerous_root tree/link", log.list.items[0]);
}

test "-L does not descend into a directory it is already inside" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "d/sub");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "d/sub/b", .data = "" });
    try tmp.dir.symLink(testing.io, ".", "d/self", .{});
    try tmp.dir.symLink(testing.io, "..", "d/sub/up", .{});
    var log: Log = .{};
    defer log.deinit();
    try testing.expect(try run(testing.io, testing.allocator, "d", .{
        .change = .{ .fixed = 0o755 },
        .recurse = true,
        .traversal = .logical,
        .verbosity = .verbose,
        .reporter = log.reporter(),
        .base = tmp.dir,
    }));
    // d, self, sub, sub/b, sub/up: each once
    try testing.expectEqual(@as(usize, 5), log.list.items.len);
}

test "validMode accepts GNU forms and rejects junk" {
    try testing.expect(validMode("755"));
    try testing.expect(validMode("u=rwx,go=rx"));
    try testing.expect(!validMode("999"));
    try testing.expect(!validMode(""));
    try testing.expect(!validMode("u+q"));
}

test "cancelling a recursive change stops it" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(testing.io, "d", .default_dir);
    var name: [16]u8 = undefined;
    for (0..200) |i| try tmp.dir.writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&name, "d/f{d}", .{i}), .data = "" });

    // holds the walk at its first report until it has been asked to stop
    const Gate = struct {
        reached: std.atomic.Value(bool) = .init(false),
        events: usize = 0,
        fn on(context: ?*anyopaque, _: Event) void {
            const g: *@This() = @ptrCast(@alignCast(context.?));
            g.events += 1;
            if (g.events > 1) return;
            g.reached.store(true, .release);
            while (true) testing.io.checkCancel() catch return testing.io.recancel();
        }
        fn walk(g: *@This(), base: Io.Dir) (Allocator.Error || Io.Cancelable)!bool {
            return run(testing.io, testing.allocator, "d", .{ .change = .{ .mode_text = "700" }, .recurse = true, .verbosity = .verbose, .base = base, .reporter = .{ .context = g, .on_event = on } });
        }
    };
    var gate: Gate = .{};
    var future = testing.io.concurrent(Gate.walk, .{ &gate, tmp.dir }) catch return error.SkipZigTest;
    while (!gate.reached.load(.acquire)) std.atomic.spinLoopHint();
    try testing.expectError(error.Canceled, future.cancel(testing.io));
    try testing.expect(gate.events < 20);
}
