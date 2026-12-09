// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! Changing the SELinux security context of files: the engine behind chcon.
//!
//! References: GNU coreutils 9.7 manual, "chcon invocation"; selinux(8);
//! setxattr(2). The upstream source of GNU chcon was not consulted: the order
//! of operations and the messages were derived by running GNU chcon on files in
//! a scratch directory (test/test_chcon.sh), where `security.selinux` is an
//! ordinary extended attribute because the host kernel has no SELinux.
//!
//! Like ownership, the walk handles a directory's contents before the
//! directory itself. Everything is reported through `Reporter`; nothing is
//! printed.
//!
//! The operand is used by its path. Everything below it is reached relative to
//! open directories: each entry is opened with `O_PATH`, checked to be the file
//! that was examined, and its attribute is read and set through
//! `/proc/self/fd`, so that renaming or replacing a directory during the walk
//! cannot send a change somewhere else. A recursive walk therefore needs /proc.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const fsown = @import("fsown.zig");
const treewalk = @import("treewalk.zig");
const selinux = @import("selinux.zig");

pub const Traversal = treewalk.Traversal;

/// What the new context is.
pub const Target = union(enum) {
    /// A complete context, stored as given.
    full: []const u8,
    /// Components to substitute into each file's current context.
    partial: selinux.Components,
};

pub const ProblemKind = enum {
    cannot_access,
    cannot_read_directory,
    read_failed,
    dangerous_root,
    /// The file has no context, so a partial one cannot be applied.
    unlabeled,
    /// Could not read the file's current context (`cause`).
    get_failed,
    /// The current context is not `user:role:type[:range]` (`detail` is it).
    create_failed,
    /// A new component is invalid; `component` says which and `detail` is the value.
    set_component_failed,
    /// Storing the context failed (`cause`); `detail` is the context.
    change_failed,
    /// What was opened is not what was examined: another process replaced it
    /// during the walk. It is neither changed nor entered.
    file_changed,
    /// An entry below the operand cannot be changed safely without
    /// /proc/self/fd.
    proc_unavailable,
};

pub const Problem = struct {
    kind: ProblemKind,
    path: []const u8,
    /// The name the file was reached by: below the operand its name in its
    /// directory, except under `-L`, where it is `path`. GNU's messages about
    /// changing a file give this one.
    name: []const u8,
    cause: ?anyerror = null,
    detail: []const u8 = "",
    component: ?selinux.Which = null,
};

pub const Event = union(enum) {
    /// Verbose only: about to change `path`.
    changing: []const u8,
    problem: Problem,
};

pub const Reporter = struct {
    context: ?*anyopaque = null,
    on_event: *const fn (context: ?*anyopaque, event: Event) void,
};

pub const Options = struct {
    target: Target,
    recurse: bool = false,
    traversal: Traversal = .physical,
    /// Change what a symbolic link points to (default), not the link itself.
    dereference: bool = true,
    verbose: bool = false,
    /// Identity of "/" for `--preserve-root`; null disables the check.
    preserve_root: ?fsown.Stat = null,
    reporter: Reporter,
};

const Engine = struct {
    io: Io,
    gpa: Allocator,
    opts: Options,
    path: std.ArrayList(u8) = .empty,
    /// The directories the walk is inside; each keeps what to change on the
    /// way out.
    stack: treewalk.Stack(Pending),

    /// A `Subject` without the handle and name, which the stack supplies.
    const Pending = struct { follow: bool, identity: ?fsown.Stat };

    fn emit(e: *Engine, ev: Event) void {
        e.opts.reporter.on_event(e.opts.reporter.context, ev);
    }

    fn problem(e: *Engine, kind: ProblemKind, cause: ?anyerror) void {
        if (cause) |err| if (err == error.Canceled) return e.io.recancel();
        e.emit(.{ .problem = .{ .kind = kind, .path = e.path.items, .name = e.path.items, .cause = cause } });
    }

    /// `problem` for the current entry, which was reached as `name`.
    fn changeProblem(e: *Engine, kind: ProblemKind, cause: ?anyerror, name: []const u8) void {
        if (cause) |err| if (err == error.Canceled) return e.io.recancel();
        e.emit(.{ .problem = .{ .kind = kind, .path = e.path.items, .name = name, .cause = cause } });
    }

    fn examine(e: *Engine, parent: Io.Dir, name: []const u8, level: usize) fsown.Error!fsown.Stat {
        const follow = e.opts.traversal.follows(level == 0);
        return fsown.statAt(parent, name, follow) catch |err| {
            if (follow and err == error.FileNotFound) return fsown.statAt(parent, name, false) catch err;
            return err;
        };
    }

    /// Which file a change of `name` is meant for, as found before anything
    /// else happens to it.
    const Subject = struct {
        parent: Io.Dir,
        name: []const u8,
        level: usize,
        /// Look through a final link when changing: only where it was one.
        follow: bool,
        /// Null when it cannot be examined (a dangling link to be followed).
        identity: ?fsown.Stat,
    };

    fn subject(e: *Engine, parent: Io.Dir, name: []const u8, level: usize) Subject {
        var follow = e.opts.dereference;
        if (level > 0 and follow) {
            follow = if (fsown.statAt(parent, name, false)) |own| own.isLink() else |_| false;
        }
        return .{ .parent = parent, .name = name, .level = level, .follow = follow, .identity = if (level > 0) fsown.statAt(parent, name, follow) catch null else null };
    }

    /// Change the operand `path` and, with `recurse`, everything under it, a
    /// directory's contents before the directory.
    fn walk(e: *Engine, path: []const u8) (Allocator.Error || Io.Cancelable)!bool {
        var ok = try e.visit(e.stack.base, path, 0);
        while (e.stack.depth() > 0) switch (blk: {
            try e.io.checkCancel();
            break :blk try e.stack.step(&e.path);
        }) {
            .entry => |at| ok = (try e.visit(at.dir, at.entry.name, e.stack.depth())) and ok,
            .lost => |err| {
                e.lost(err);
                ok = false;
                e.stack.pop();
            },
            .leave => |read_error| {
                if (read_error) |err| {
                    e.problem(.read_failed, err);
                    ok = false;
                }
                const top = e.stack.top();
                if (e.stack.parentDir()) |parent| {
                    ok = e.change(.{
                        .parent = parent,
                        .name = top.name,
                        .level = e.stack.depth() - 1,
                        .follow = top.data.follow,
                        .identity = top.data.identity,
                    }) and ok;
                } else |err| {
                    e.lost(err);
                    ok = false;
                }
                e.stack.pop();
            },
        };
        try e.io.checkCancel();
        return ok;
    }

    /// A directory is gone, or something else is found in its place.
    fn lost(e: *Engine, err: anyerror) void {
        if (err == error.DirectoryChanged) e.problem(.file_changed, null) else e.problem(.cannot_read_directory, err);
    }

    /// `name` is relative to `parent`; `e.path` is the same entry for display.
    fn visit(e: *Engine, parent: Io.Dir, name: []const u8, level: usize) (Allocator.Error || Io.Cancelable)!bool {
        const target = e.subject(parent, name, level);
        const st = e.examine(parent, name, level) catch |err| {
            e.problem(.cannot_access, err);
            return false;
        };
        if (!(e.opts.recurse and st.isDir())) return e.change(target);

        if (e.opts.preserve_root) |root| {
            if (st.sameFile(root)) {
                e.problem(.dangerous_root, null);
                return false;
            }
        }
        if (e.opts.traversal == .logical) {
            if (e.stack.contains(st)) return e.change(target);
        }

        const follow_open = e.opts.traversal.follows(level == 0);
        const dir = e.stack.open(parent, name, follow_open) catch |err| {
            e.problem(.cannot_read_directory, err);
            return false;
        };
        _ = e.stack.verify(dir, st) catch |err| {
            e.lost(err);
            return false;
        };
        try e.stack.push(dir, name, follow_open, st, e.path.items.len, .{ .follow = target.follow, .identity = target.identity });
        return true;
    }

    /// Change the context of the current entry.
    fn change(e: *Engine, target: Subject) bool {
        const path = e.path.items;
        // following links, GNU's walk stays where it is and reaches every file
        // by its whole path
        const name = if (target.level > 0 and e.opts.traversal != .logical) target.name else path;
        if (e.opts.verbose) e.emit(.{ .changing = path });

        // What the attribute calls are given: the operand's own path, or below
        // it the magic link of a descriptor for the file that was examined.
        var at: []const u8 = path;
        var follow = target.follow;
        var proc_buf: [32]u8 = undefined;
        var handle: ?std.posix.fd_t = null;
        defer if (handle) |h| fsown.closeHandle(h);
        if (target.level > 0) {
            const h = fsown.openPath(target.parent, target.name, target.follow) catch |err| {
                if (e.opts.target == .full) {
                    e.emit(.{ .problem = .{ .kind = .change_failed, .path = path, .name = name, .cause = err, .detail = e.opts.target.full } });
                } else e.changeProblem(.get_failed, err, name);
                return false;
            };
            handle = h;
            const now = fsown.statHandle(h) catch null;
            if (now == null or target.identity == null or !now.?.sameFile(target.identity.?)) {
                e.problem(.file_changed, null);
                return false;
            }
            at = std.fmt.bufPrint(&proc_buf, "/proc/self/fd/{d}", .{h}) catch unreachable; // an i32 fits
            _ = fsown.statAt(Io.Dir.cwd(), at, false) catch {
                e.problem(.proc_unavailable, null);
                return false;
            };
            follow = true; // the magic link itself; it stops at the opened file
        }

        switch (e.opts.target) {
            .full => |ctx| {
                selinux.setFileContext(at, ctx, follow) catch |err| {
                    e.emit(.{ .problem = .{ .kind = .change_failed, .path = path, .name = name, .cause = err, .detail = ctx } });
                    return false;
                };
                return true;
            },
            .partial => |comps| {
                const old = selinux.getFileContext(e.gpa, at, follow) catch |err| {
                    if (err == error.NoContext) {
                        e.changeProblem(.unlabeled, null, name);
                    } else {
                        e.changeProblem(.get_failed, err, name);
                    }
                    return false;
                };
                defer e.gpa.free(old);
                var diag: selinux.Edit = .{};
                const new = selinux.edit(e.gpa, old, comps, &diag) catch |err| {
                    switch (err) {
                        error.BadContext => e.emit(.{ .problem = .{ .kind = .create_failed, .path = path, .name = name, .cause = error.InvalidArgument, .detail = old } }),
                        error.BadComponent => {
                            const which = diag.bad.?;
                            const value = switch (which) {
                                .user => comps.user.?,
                                .role => comps.role.?,
                                .type => comps.type.?,
                                .range => comps.range.?,
                            };
                            e.emit(.{ .problem = .{ .kind = .set_component_failed, .path = path, .name = name, .cause = error.InvalidArgument, .detail = value, .component = which } });
                        },
                        error.OutOfMemory => e.changeProblem(.change_failed, error.OutOfMemory, name),
                    }
                    return false;
                };
                defer e.gpa.free(new);
                selinux.setFileContext(at, new, follow) catch |err| {
                    e.emit(.{ .problem = .{ .kind = .change_failed, .path = path, .name = name, .cause = err, .detail = new } });
                    return false;
                };
                return true;
            },
        }
    }
};

/// Change the context of each of `paths`. True when every file was processed
/// without a problem; the only error is out-of-memory.
pub fn run(io: Io, gpa: Allocator, opts: Options, paths: []const []const u8) (Allocator.Error || Io.Cancelable)!bool {
    var e: Engine = .{ .io = io, .gpa = gpa, .opts = opts, .stack = .{ .io = io, .gpa = gpa, .base = Io.Dir.cwd() } };
    defer e.path.deinit(gpa);
    defer e.stack.deinit();
    var ok = true;
    for (paths) |p| {
        e.path.clearRetainingCapacity();
        try e.path.appendSlice(gpa, treewalk.displayPath(p));
        ok = (try e.walk(p)) and ok;
    }
    return ok;
}

test "setting a full context on a file and a partial one after it" {
    const t = std.testing;
    if (!selinux.is_linux) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const f = try tmp.dir.createFile(t.io, "f", .{});
    f.close(t.io);
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPathFile(t.io, "f", &buf);
    const path = buf[0..n];
    // skip only where the file system will not take the attribute at all; any
    // other failure below is ours
    selinux.setFileContext(path, "u:r:t:s0", true) catch |e| switch (e) {
        error.NotSupported, error.PermissionDenied, error.AccessDenied => return error.SkipZigTest,
        else => return e,
    };

    const Sink = struct {
        problems: usize = 0,
        fn on(context: ?*anyopaque, ev: Event) void {
            const s: *@This() = @ptrCast(@alignCast(context.?));
            if (ev == .problem) s.problems += 1;
        }
    };
    var sink: Sink = .{};
    const rep: Reporter = .{ .context = &sink, .on_event = Sink.on };
    const ok = try run(t.io, t.allocator, .{ .target = .{ .full = "u:r:t:s0" }, .reporter = rep }, &.{path});
    try t.expect(ok);
    try t.expect(try run(t.io, t.allocator, .{ .target = .{ .partial = .{ .type = "nt" } }, .reporter = rep }, &.{path}));
    const got = try selinux.getFileContext(t.allocator, path, true);
    defer t.allocator.free(got);
    try t.expectEqualStrings("u:r:nt:s0", got);
    try t.expectEqual(@as(usize, 0), sink.problems);
}
