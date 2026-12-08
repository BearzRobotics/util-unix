// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! The engine of chown and chgrp: examine, filter, change, report.
//!
//! Written from POSIX.1-2024 chown and chgrp, the GNU coreutils manual
//! ("chown invocation", "Traversing symlinks"), chown(2), fchownat(2),
//! open(2), the interfaces of `treewalk.zig` and `fsown.zig`, and the output
//! and system calls observed from the previous util-unix build.
//!
//! A directory is changed after its contents, so that giving it away cannot
//! lock the walk out of it. Entries are named relative to open directories.
//! Where links are not to be changed through, no call follows one, so a name
//! replaced by a link during the walk redirects nothing. With `--from` the
//! match and the change are made on one descriptor where the file can be
//! opened.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const fsown = @import("fsown.zig");
const treewalk = @import("treewalk.zig");
const userdb = @import("userdb.zig");

pub const Verbosity = enum {
    off,
    /// `-c`: report only actual changes.
    changes,
    /// `-v`: report every file processed.
    verbose,
};

/// Which symbolic links to follow while walking (`-P`, `-H`, `-L`).
pub const Traversal = treewalk.Traversal;

pub const ChangeStatus = enum {
    succeeded,
    failed,
    no_change_requested,
};

/// What happened to one file; only produced for `-c` / `-v`.
pub const Change = struct {
    path: []const u8,
    status: ChangeStatus,
    /// Current owner and group, as names (or decimal ids). Null when the file
    /// could not be examined.
    old_user: ?[]const u8,
    old_group: ?[]const u8,
    /// New owner and group as they should be shown. Null: not being changed.
    /// An empty `new_user` with a group means "ownership :GROUP" wording.
    new_user: ?[]const u8,
    new_group: ?[]const u8,
};

pub const ProblemKind = enum {
    /// Could not examine `path` ("cannot access").
    cannot_access,
    cannot_read_directory,
    /// Could not look through a symbolic link ("cannot dereference").
    cannot_dereference,
    /// The change itself failed; `cause` says why.
    changing_ownership,
    changing_group,
    /// Reading a directory failed part-way.
    read_failed,
    /// `--preserve-root`: refused to touch "/" recursively.
    dangerous_root,
    /// A directory was replaced during the walk: it is not entered, or not
    /// returned to.
    directory_changed,
};

pub const Problem = struct {
    kind: ProblemKind,
    path: []const u8,
    cause: ?anyerror = null,
};

pub const Event = union(enum) {
    change: Change,
    problem: Problem,
};

/// Receives events. Slices in an event are valid only during the call.
pub const Reporter = struct {
    context: ?*anyopaque = null,
    on_event: *const fn (context: ?*anyopaque, event: Event) void,
};

pub const Options = struct {
    /// New owner and group; null leaves that id alone.
    uid: ?u32 = null,
    gid: ?u32 = null,
    /// `--from`: only change files whose current owner / group match.
    required_uid: ?u32 = null,
    required_gid: ?u32 = null,
    recurse: bool = false,
    traversal: Traversal = .physical,
    /// Change what a symbolic link points to (default), not the link itself
    /// (`-h`). With `recurse` and `.physical` traversal the caller sets false.
    dereference: bool = true,
    verbosity: Verbosity = .off,
    /// `-f`: suppress error reports (exit status still reflects failure).
    quiet: bool = false,
    /// Identity of "/" for `--preserve-root`; null disables the check.
    preserve_root: ?fsown.Stat = null,
    /// Names to show for the new owner and group (as typed by the user).
    user_name: ?[]const u8 = null,
    group_name: ?[]const u8 = null,
    /// Used to turn ids into names in `Change` events.
    db: *const userdb.Db,
    reporter: Reporter,
    /// Directory that relative paths are resolved against; null is the
    /// current directory.
    base: ?Io.Dir = null,
};

/// What is kept for a directory until it is left: its status as examined, or
/// null when it was entered without a look at it.
const Examined = ?fsown.Stat;

const Engine = struct {
    io: Io,
    gpa: Allocator,
    opts: Options,
    stack: treewalk.Stack(Examined),
    /// The current file as shown to the user.
    path: std.ArrayList(u8) = .empty,
    ok: bool = true,

    fn emit(e: *Engine, event: Event) void {
        e.opts.reporter.on_event(e.opts.reporter.context, event);
    }

    fn problem(e: *Engine, kind: ProblemKind, cause: ?anyerror) void {
        e.ok = false;
        if (!e.opts.quiet) e.emit(.{ .problem = .{ .kind = kind, .path = e.path.items, .cause = cause } });
    }

    /// A file that stays as it was because something went wrong. `old` is its
    /// status, if that is known.
    fn fail(e: *Engine, kind: ProblemKind, cause: ?anyerror, old: ?fsown.Stat) void {
        // not a failure of the file: leave the request for `checkCancel`
        if (cause) |err| if (err == error.Canceled) return e.io.recancel();
        e.problem(kind, cause);
        e.report(.failed, old);
    }

    fn changeFailed(e: *Engine, cause: anyerror, old: ?fsown.Stat) void {
        e.fail(if (e.opts.uid != null) .changing_ownership else .changing_group, cause, old);
    }

    fn report(e: *Engine, status: ChangeStatus, old: ?fsown.Stat) void {
        switch (e.opts.verbosity) {
            .off => return,
            .changes => if (status != .succeeded) return,
            .verbose => {},
        }
        var numbers: [4][10]u8 = undefined;
        var old_user: ?[]const u8 = null;
        var old_group: ?[]const u8 = null;
        if (old) |st| {
            old_user = if (e.opts.db.userById(st.uid)) |u| u.name else decimal(&numbers[0], st.uid);
            old_group = if (e.opts.db.groupById(st.gid)) |g| g.name else decimal(&numbers[1], st.gid);
        }
        e.emit(.{ .change = .{
            .path = e.path.items,
            .status = status,
            .old_user = old_user,
            .old_group = old_group,
            .new_user = e.opts.user_name orelse if (e.opts.uid) |id| decimal(&numbers[2], id) else null,
            .new_group = e.opts.group_name orelse if (e.opts.gid) |id| decimal(&numbers[3], id) else null,
        } });
    }

    fn succeeded(e: *Engine, old: fsown.Stat) void {
        const differs = (e.opts.uid != null and e.opts.uid.? != old.uid) or
            (e.opts.gid != null and e.opts.gid.? != old.gid);
        e.report(if (differs) .succeeded else .no_change_requested, old);
    }

    /// `--from`.
    fn matches(e: *const Engine, st: fsown.Stat) bool {
        if (e.opts.required_uid) |id| if (st.uid != id) return false;
        if (e.opts.required_gid) |id| if (st.gid != id) return false;
        return true;
    }

    /// Whether entries below an operand may be changed or entered on the word
    /// of the directory listing alone: only when nothing needs their status
    /// and no link is followed.
    fn blind(e: *const Engine) bool {
        const o = e.opts;
        return !o.dereference and o.verbosity == .off and o.traversal != .logical and
            o.required_uid == null and o.required_gid == null and o.preserve_root == null;
    }

    /// Handle one operand or directory entry: change it, or with `recurse`
    /// enter it and leave the change for later. `listed` is its type in the
    /// directory listing.
    fn visit(e: *Engine, parent: Io.Dir, name: []const u8, listed: Io.File.Kind) (Allocator.Error || Io.Cancelable)!void {
        const level = e.stack.depth();
        const follow = e.opts.recurse and e.opts.traversal.follows(level == 0);

        if (level > 0 and listed != .unknown and e.blind()) {
            if (listed == .directory) return e.enter(parent, name, false, null);
            fsown.chownAt(parent, name, e.opts.uid, e.opts.gid, false) catch |err| e.changeFailed(err, null);
            return;
        }

        const st = fsown.statAt(parent, name, follow) catch |err| st: {
            // a link that leads nowhere is still an entry
            if (follow and err == error.FileNotFound) {
                if (fsown.statAt(parent, name, false)) |link| break :st link else |_| {}
            }
            return e.fail(.cannot_access, err, null);
        };
        if (!e.opts.recurse or !st.isDir()) return e.change(parent, name, st);

        if (e.opts.preserve_root) |root| {
            if (st.sameFile(root)) return e.problem(.dangerous_root, null);
        }
        // a followed link may lead back up: change it, but do not go round
        if (e.opts.traversal == .logical and e.stack.contains(st)) return e.change(parent, name, st);
        return e.enter(parent, name, follow, st);
    }

    fn enter(e: *Engine, parent: Io.Dir, name: []const u8, follow: bool, examined: Examined) (Allocator.Error || Io.Cancelable)!void {
        const dir = e.stack.open(parent, name, follow) catch |err| return e.fail(.cannot_read_directory, err, null);
        // Entered blind there is nothing to hold it against, and if it cannot
        // be examined now the walk goes on and keeps it open.
        const opened: ?fsown.Stat = if (examined) |st|
            e.stack.verify(dir, st) catch |err| return e.lost(err)
        else
            fsown.statHandle(dir.handle) catch null;
        try e.stack.push(dir, name, follow, opened, e.path.items.len, examined);
    }

    /// A directory cannot be examined or opened again, or something else is in
    /// its place.
    fn lost(e: *Engine, err: anyerror) void {
        if (err == error.Canceled) return e.io.recancel();
        if (err == error.DirectoryChanged) {
            e.problem(.directory_changed, null);
        } else {
            e.problem(.cannot_read_directory, err);
        }
    }

    /// Change one file that was found to be `st`.
    fn change(e: *Engine, parent: Io.Dir, name: []const u8, st: fsown.Stat) void {
        const follow = e.opts.dereference;
        var target = st;
        if (follow and st.isLink()) {
            target = fsown.statAt(parent, name, true) catch |err| return e.fail(.cannot_dereference, err, st);
        }
        if (!e.matches(target)) return e.report(.no_change_requested, target);

        const filtered = e.opts.required_uid != null or e.opts.required_gid != null;
        if (filtered and follow and (target.isReg() or target.isDir())) {
            if (e.changeOpened(parent, name, target)) return;
        }
        fsown.chownAt(parent, name, e.opts.uid, e.opts.gid, follow) catch |err| return e.changeFailed(err, target);
        e.succeeded(target);
    }

    /// `--from` through a descriptor, so that the file which matched is the
    /// file changed. False when it may not be opened, which does not stop its
    /// owner from changing it by name.
    fn changeOpened(e: *Engine, parent: Io.Dir, name: []const u8, expected: fsown.Stat) bool {
        const handle = e.openFile(parent, name, expected.isDir()) catch |err| switch (err) {
            error.AccessDenied => return false,
            else => {
                e.changeFailed(err, expected);
                return true;
            },
        };
        defer fsown.closeHandle(handle);
        const now = fsown.statHandle(handle) catch |err| {
            e.changeFailed(err, expected);
            return true;
        };
        if (!now.sameFile(expected)) {
            // another file took the name: it is left alone, and only `-v`
            // has anything to say
            e.ok = false;
            e.report(.failed, expected);
        } else if (!e.matches(now)) {
            e.report(.no_change_requested, now);
        } else if (e.chownOpened(handle, now.isDir())) {
            e.succeeded(now);
        } else |err| e.changeFailed(err, now);
        return true;
    }

    fn chownOpened(e: *Engine, handle: std.posix.fd_t, is_dir: bool) anyerror!void {
        // std.Io can do this for a directory; for a file it wants more than
        // the descriptor
        if (is_dir) return (Io.Dir{ .handle = handle }).setOwner(e.io, e.opts.uid, e.opts.gid);
        return fsown.chownHandle(handle, e.opts.uid, e.opts.gid);
    }

    fn openFile(e: *Engine, parent: Io.Dir, name: []const u8, is_dir: bool) anyerror!std.posix.fd_t {
        if (is_dir) return (try parent.openDir(e.io, name, .{ .iterate = true })).handle;
        return fsown.openForChange(parent, name, .read) catch |err| switch (err) {
            error.AccessDenied => fsown.openForChange(parent, name, .write),
            else => err,
        };
    }

    /// The innermost directory is done: change it, then step out.
    fn leave(e: *Engine) void {
        defer e.stack.pop();
        const frame = e.stack.top();
        const name = frame.name;
        const examined = frame.data;
        const parent = e.stack.parentDir() catch |err| return e.lost(err);
        if (examined) |st| return e.change(parent, name, st);
        fsown.chownAt(parent, name, e.opts.uid, e.opts.gid, false) catch |err| e.changeFailed(err, null);
    }

    fn walk(e: *Engine, operand: []const u8) (Allocator.Error || Io.Cancelable)!void {
        e.path.clearRetainingCapacity();
        try e.path.appendSlice(e.gpa, treewalk.displayPath(operand));
        try e.io.checkCancel();
        try e.visit(e.stack.base, operand, .unknown);
        while (e.stack.depth() > 0) {
            try e.io.checkCancel();
            switch (try e.stack.step(&e.path)) {
                .entry => |at| try e.visit(at.dir, at.entry.name, at.entry.kind),
                .lost => |err| {
                    e.lost(err);
                    e.stack.pop();
                },
                .leave => |read_error| {
                    if (read_error) |err| e.problem(.read_failed, err);
                    e.leave();
                },
            }
        }
    }
};

fn decimal(buf: *[10]u8, id: u32) []const u8 {
    return std.fmt.bufPrint(buf, "{d}", .{id}) catch unreachable; // a u32 fits
}

/// Change ownership of each of `paths`. Returns true when every file was
/// processed without error. Problems and (with `-c`/`-v`) changes are reported
/// through `opts.reporter`; the only error is out-of-memory.
pub fn run(io: Io, gpa: Allocator, opts: Options, paths: []const []const u8) (Allocator.Error || Io.Cancelable)!bool {
    var engine: Engine = .{
        .io = io,
        .gpa = gpa,
        .opts = opts,
        .stack = .{ .io = io, .gpa = gpa, .base = opts.base orelse Io.Dir.cwd() },
    };
    defer engine.path.deinit(gpa);
    defer engine.stack.deinit();
    for (paths) |operand| try engine.walk(operand);
    try io.checkCancel();
    return engine.ok;
}

const testing = std.testing;

fn emptyDb() !userdb.Db {
    return userdb.Db.fromText(testing.allocator, "", "");
}

fn ownGid(dir: Io.Dir, name: []const u8) !u32 {
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;
    return (try fsown.statAt(dir, name, true)).gid;
}

/// Events as one line each.
const Collector = struct {
    gpa: Allocator,
    lines: std.ArrayList([]u8) = .empty,

    fn deinit(c: *Collector) void {
        for (c.lines.items) |line| c.gpa.free(line);
        c.lines.deinit(c.gpa);
    }

    fn onEvent(context: ?*anyopaque, event: Event) void {
        const c: *Collector = @ptrCast(@alignCast(context.?));
        const line = switch (event) {
            .change => |ch| std.fmt.allocPrint(c.gpa, "{t} {s}", .{ ch.status, ch.path }),
            .problem => |p| std.fmt.allocPrint(c.gpa, "problem:{t} {s}", .{ p.kind, p.path }),
        } catch @panic("out of memory");
        c.lines.append(c.gpa, line) catch @panic("out of memory");
    }

    fn expect(c: *const Collector, want: []const []const u8) !void {
        try testing.expectEqual(want.len, c.lines.items.len);
        for (want, c.lines.items) |w, line| try testing.expectEqualStrings(w, line);
    }
};

test "recursive walk reports children before their directory" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "d/sub");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "d/a", .data = "" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "d/sub/b", .data = "" });

    var db = try emptyDb();
    defer db.deinit();
    var col: Collector = .{ .gpa = testing.allocator };
    defer col.deinit();
    const gid = try ownGid(tmp.dir, "d");
    const ok = try run(testing.io, testing.allocator, .{
        .gid = gid,
        .recurse = true,
        .dereference = false,
        .verbosity = .verbose,
        .db = &db,
        .reporter = .{ .context = &col, .on_event = Collector.onEvent },
        .base = tmp.dir,
    }, &.{"d"});
    try testing.expect(ok);
    // Directory-entry order is up to the file system; check the invariants.
    try testing.expectEqual(@as(usize, 4), col.lines.items.len);
    try testing.expectEqualStrings("no_change_requested d", col.lines.items[3]); // last
    for (col.lines.items[0..3]) |l| try testing.expect(std.mem.indexOf(u8, l, "d/") != null);
}

test "--from that does not match leaves the file alone and reports retained" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "f", .data = "" });
    var db = try emptyDb();
    defer db.deinit();
    var col: Collector = .{ .gpa = testing.allocator };
    defer col.deinit();
    const gid = try ownGid(tmp.dir, "f");
    const ok = try run(testing.io, testing.allocator, .{
        // another group than the file has: were the filter ignored, the file
        // would be changed (or the change would fail)
        .gid = gid +% 2,
        .required_gid = gid +% 1, // matches nothing
        .verbosity = .verbose,
        .db = &db,
        .reporter = .{ .context = &col, .on_event = Collector.onEvent },
        .base = tmp.dir,
    }, &.{"f"});
    try testing.expect(ok);
    try col.expect(&.{"no_change_requested f"});
    try testing.expectEqual(gid, try ownGid(tmp.dir, "f"));
}

test "missing path is reported and makes run return false" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var db = try emptyDb();
    defer db.deinit();
    var col: Collector = .{ .gpa = testing.allocator };
    defer col.deinit();
    const ok = try run(testing.io, testing.allocator, .{
        .gid = 0,
        .db = &db,
        .reporter = .{ .context = &col, .on_event = Collector.onEvent },
        .base = tmp.dir,
    }, &.{"nonexistent"});
    try testing.expect(!ok);
    try col.expect(&.{"problem:cannot_access nonexistent"});
}

test "quiet suppresses problems but not the result" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var db = try emptyDb();
    defer db.deinit();
    var col: Collector = .{ .gpa = testing.allocator };
    defer col.deinit();
    const ok = try run(testing.io, testing.allocator, .{
        .gid = 0,
        .quiet = true,
        .db = &db,
        .reporter = .{ .context = &col, .on_event = Collector.onEvent },
        .base = tmp.dir,
    }, &.{"nonexistent"});
    try testing.expect(!ok);
    try col.expect(&.{});
}

test "--preserve-root refuses to recurse into the identified directory" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "d");
    var db = try emptyDb();
    defer db.deinit();
    var col: Collector = .{ .gpa = testing.allocator };
    defer col.deinit();
    const gid = try ownGid(tmp.dir, "d");
    const ok = try run(testing.io, testing.allocator, .{
        .gid = gid,
        .recurse = true,
        .dereference = false,
        .preserve_root = try fsown.statAt(tmp.dir, "d", true), // pretend d is "/"
        .db = &db,
        .reporter = .{ .context = &col, .on_event = Collector.onEvent },
        .base = tmp.dir,
    }, &.{"d"});
    try testing.expect(!ok);
    try col.expect(&.{"problem:dangerous_root d"});
}

test "a symlink back to an ancestor is a leaf, not a loop (-L)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "d");
    try tmp.dir.symLink(testing.io, ".", "d/self", .{});
    var db = try emptyDb();
    defer db.deinit();
    var col: Collector = .{ .gpa = testing.allocator };
    defer col.deinit();
    const gid = try ownGid(tmp.dir, "d");
    const ok = try run(testing.io, testing.allocator, .{
        .gid = gid,
        .recurse = true,
        .traversal = .logical,
        .verbosity = .verbose,
        .db = &db,
        .reporter = .{ .context = &col, .on_event = Collector.onEvent },
        .base = tmp.dir,
    }, &.{"d"});
    try testing.expect(ok);
    try col.expect(&.{ "no_change_requested d/self", "no_change_requested d" });
}
