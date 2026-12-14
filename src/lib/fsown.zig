// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! File ownership primitives that `std.Io` (Zig 0.17.1) lacks.
//!
//! Two gaps, checked 2026-11-07 against `~/.zvm/0.17.1/lib/std/Io`:
//!  - `File.Stat` has no uid, gid or device number, which ownership tools need.
//!    `statAt` / `statHandle` fill it from Linux `statx(2)`.
//!  - `Dir.setFileOwner` (fchownat) is declared but panics with "TODO implement
//!    dirSetFileOwner" in `Io.Threaded`. `chownAt` calls `fchownat(2)` directly:
//!    it also works on files we cannot open and on symbolic links themselves
//!    (lchown), which fd-based `File.setOwner` cannot do.
//!
//! This is one of the library's exceptions to the `std.Io` rule (decision
//! 0003; decision 0006 adds more, and 0011 covers the shell). On Redox the same
//! operations go through relibc (fstatat, fchownat, O_PATH). On other systems
//! every call fails with `error.Unsupported`.
//!
//! References: statx(2), fchownat(2), Linux man-pages.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;

pub const Stat = struct {
    /// st_mode: file type bits and permissions.
    mode: u32,
    uid: u32,
    gid: u32,
    /// Device and inode identify a file uniquely while it exists.
    dev: u64,
    ino: u64,

    pub const type_mask: u32 = 0o170000;

    pub fn isDir(s: Stat) bool {
        return s.mode & type_mask == 0o040000;
    }
    pub fn isReg(s: Stat) bool {
        return s.mode & type_mask == 0o100000;
    }
    pub fn isLink(s: Stat) bool {
        return s.mode & type_mask == 0o120000;
    }
    pub fn sameFile(a: Stat, b: Stat) bool {
        return a.dev == b.dev and a.ino == b.ino;
    }
};

pub const Error = error{
    Unsupported,
    FileNotFound,
    NotDir,
    AccessDenied,
    SymLinkLoop,
    NameTooLong,
    SystemResources,
    InputOutput,
    BadFileDescriptor,
    /// EPERM: "Operation not permitted" (std.Io uses the same name).
    PermissionDenied,
    ReadOnlyFileSystem,
    InvalidArgument,
    Unexpected,
};

const linux = std.os.linux;
const is_redox = @import("platform.zig").is_redox;

/// The same operations through libc, for Redox (relibc is its ABI).
const redox = struct {
    const c = std.c;

    fn errnoError() Error {
        return toError(@fromBackingInt(@intCast(c._errno().*)));
    }

    /// `name` as a NUL-terminated path in `buf`.
    fn cpath(buf: []u8, name: []const u8) Error![*:0]const u8 {
        if (std.mem.indexOfScalar(u8, name, 0) != null) return error.InvalidArgument;
        if (name.len >= buf.len) return error.NameTooLong;
        @memcpy(buf[0..name.len], name);
        buf[name.len] = 0;
        return @ptrCast(buf.ptr);
    }

    fn fromStat(st: c.Stat) Stat {
        return .{
            .mode = st.mode,
            .uid = st.uid,
            .gid = st.gid,
            .dev = @intCast(st.dev),
            .ino = @intCast(st.ino),
        };
    }

    fn statAt(dir: Io.Dir, name: []const u8, follow: bool) Error!Stat {
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = try cpath(&buf, name);
        var st: c.Stat = undefined;
        const flags: u32 = if (follow) 0 else @intCast(c.AT.SYMLINK_NOFOLLOW);
        if (c.fstatat(dir.handle, path, &st, flags) != 0) return errnoError();
        return fromStat(st);
    }

    fn statHandle(handle: std.posix.fd_t) Error!Stat {
        var st: c.Stat = undefined;
        if (c.fstat(handle, &st) != 0) return errnoError();
        return fromStat(st);
    }

    fn openPath(dir: Io.Dir, name: []const u8, follow: bool) Error!std.posix.fd_t {
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = try cpath(&buf, name);
        const fd = c.openat(dir.handle, path, .{ .PATH = true, .NOFOLLOW = !follow, .CLOEXEC = true }, @as(c.mode_t, 0));
        if (fd < 0) return errnoError();
        return fd;
    }

    fn openForChange(dir: Io.Dir, name: []const u8, access: anytype) Error!std.posix.fd_t {
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = try cpath(&buf, name);
        const fd = c.openat(dir.handle, path, .{ .ACCMODE = if (access == .read) .RDONLY else .WRONLY, .NONBLOCK = true, .NOCTTY = true, .CLOEXEC = true }, @as(c.mode_t, 0));
        if (fd < 0) return errnoError();
        return fd;
    }

    fn id(v: ?u32) c.uid_t {
        // (uid_t)-1 / (gid_t)-1 mean "leave unchanged"
        return v orelse std.math.maxInt(u32);
    }

    fn chownHandle(handle: std.posix.fd_t, uid: ?u32, gid: ?u32) Error!void {
        if (c.fchown(handle, id(uid), id(gid)) != 0) return errnoError();
    }

    fn chownAt(dir: Io.Dir, name: []const u8, uid: ?u32, gid: ?u32, follow: bool) Error!void {
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = try cpath(&buf, name);
        const flags: c_uint = if (follow) 0 else @intCast(c.AT.SYMLINK_NOFOLLOW);
        if (c.fchownat(dir.handle, path, id(uid), id(gid), flags) != 0) return errnoError();
    }
};

fn toError(e: linux.E) Error {
    return switch (e) {
        .NOENT => error.FileNotFound,
        .NOTDIR => error.NotDir,
        .ACCES => error.AccessDenied,
        .LOOP => error.SymLinkLoop,
        .NAMETOOLONG => error.NameTooLong,
        .NOMEM => error.SystemResources,
        .IO => error.InputOutput,
        .BADF => error.BadFileDescriptor,
        .PERM => error.PermissionDenied,
        .ROFS => error.ReadOnlyFileSystem,
        .INVAL => error.InvalidArgument,
        else => error.Unexpected,
    };
}

fn fromStatx(sx: linux.Statx) Stat {
    return .{
        .mode = sx.mode,
        .uid = sx.uid,
        .gid = sx.gid,
        .dev = (@as(u64, sx.dev_major) << 32) | sx.dev_minor,
        .ino = sx.ino,
    };
}

const want: linux.STATX = .{ .TYPE = true, .MODE = true, .UID = true, .GID = true, .INO = true };

/// Status of `name` relative to `dir`. With `follow` false a final symbolic
/// link is described rather than followed (lstat).
pub fn statAt(dir: Io.Dir, name: []const u8, follow: bool) Error!Stat {
    if (comptime is_redox) return redox.statAt(dir, name, follow);
    if (comptime builtin.os.tag != .linux) return error.Unsupported;
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    // the kernel would stop at a NUL and act on a shorter name
    if (std.mem.indexOfScalar(u8, name, 0) != null) return error.InvalidArgument;
    if (name.len >= buf.len) return error.NameTooLong;
    @memcpy(buf[0..name.len], name);
    buf[name.len] = 0;
    var sx: linux.Statx = undefined;
    var flags: u32 = linux.AT.NO_AUTOMOUNT;
    if (!follow) flags |= linux.AT.SYMLINK_NOFOLLOW;
    const rc = linux.statx(dir.handle, @ptrCast(&buf), flags, want, &sx);
    const e = linux.errno(rc);
    if (e != .SUCCESS) return toError(e);
    return fromStatx(sx);
}

/// Status of an open file or directory (fstat).
pub fn statHandle(handle: std.posix.fd_t) Error!Stat {
    if (comptime is_redox) return redox.statHandle(handle);
    if (comptime builtin.os.tag != .linux) return error.Unsupported;
    var sx: linux.Statx = undefined;
    const rc = linux.statx(handle, "", linux.AT.EMPTY_PATH, want, &sx);
    const e = linux.errno(rc);
    if (e != .SUCCESS) return toError(e);
    return fromStatx(sx);
}

/// An `O_PATH` descriptor for `name` relative to `dir`: it pins down one file,
/// whatever happens to the name afterwards. With `follow` false a final symbolic
/// link is opened itself. Close it with `closeHandle`.
pub fn openPath(dir: Io.Dir, name: []const u8, follow: bool) Error!std.posix.fd_t {
    if (comptime is_redox) return redox.openPath(dir, name, follow);
    if (comptime builtin.os.tag != .linux) return error.Unsupported;
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    // the kernel would stop at a NUL and act on a shorter name
    if (std.mem.indexOfScalar(u8, name, 0) != null) return error.InvalidArgument;
    if (name.len >= buf.len) return error.NameTooLong;
    @memcpy(buf[0..name.len], name);
    buf[name.len] = 0;
    const rc = linux.openat(dir.handle, @ptrCast(&buf), .{ .PATH = true, .NOFOLLOW = !follow, .CLOEXEC = true }, 0);
    const e = linux.errno(rc);
    if (e != .SUCCESS) return toError(e);
    return @intCast(rc);
}

/// Open `name` relative to `dir` to change it through the descriptor. The
/// name may no longer stand for what was examined, so the open must not wait
/// (a FIFO swapped in would hold it for good) or take a terminal.
pub fn openForChange(dir: Io.Dir, name: []const u8, access: enum { read, write }) Error!std.posix.fd_t {
    if (comptime is_redox) return redox.openForChange(dir, name, access);
    if (comptime builtin.os.tag != .linux) return error.Unsupported;
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    // the kernel would stop at a NUL and act on a shorter name
    if (std.mem.indexOfScalar(u8, name, 0) != null) return error.InvalidArgument;
    if (name.len >= buf.len) return error.NameTooLong;
    @memcpy(buf[0..name.len], name);
    buf[name.len] = 0;
    const rc = linux.openat(dir.handle, @ptrCast(&buf), .{ .ACCMODE = if (access == .read) .RDONLY else .WRONLY, .NONBLOCK = true, .NOCTTY = true, .CLOEXEC = true }, 0);
    const e = linux.errno(rc);
    if (e != .SUCCESS) return toError(e);
    return @intCast(rc);
}

/// fchown(2): change owner and/or group (null leaves it alone) of an open file.
pub fn chownHandle(handle: std.posix.fd_t, uid: ?u32, gid: ?u32) Error!void {
    if (comptime is_redox) return redox.chownHandle(handle, uid, gid);
    if (comptime builtin.os.tag != .linux) return error.Unsupported;
    const rc = linux.fchown(handle, uid orelse std.math.maxInt(u32), gid orelse std.math.maxInt(u32));
    const e = linux.errno(rc);
    if (e != .SUCCESS) return toError(e);
}

pub fn closeHandle(handle: std.posix.fd_t) void {
    if (comptime is_redox) {
        _ = std.c.close(handle);
        return;
    }
    if (comptime builtin.os.tag != .linux) return;
    _ = linux.close(handle);
}

/// fchownat(2): change owner and/or group (null leaves it alone) of `name`
/// relative to `dir`. With `follow` false a final symbolic link is changed
/// itself (lchown).
pub fn chownAt(dir: Io.Dir, name: []const u8, uid: ?u32, gid: ?u32, follow: bool) Error!void {
    if (comptime is_redox) return redox.chownAt(dir, name, uid, gid, follow);
    if (comptime builtin.os.tag != .linux) return error.Unsupported;
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    // the kernel would stop at a NUL and act on a shorter name
    if (std.mem.indexOfScalar(u8, name, 0) != null) return error.InvalidArgument;
    if (name.len >= buf.len) return error.NameTooLong;
    @memcpy(buf[0..name.len], name);
    buf[name.len] = 0;
    const flags: u32 = if (follow) 0 else linux.AT.SYMLINK_NOFOLLOW;
    // (uid_t)-1 / (gid_t)-1 mean "leave unchanged".
    const rc = linux.fchownat(dir.handle, @ptrCast(&buf), uid orelse std.math.maxInt(u32), gid orelse std.math.maxInt(u32), flags);
    const e = linux.errno(rc);
    if (e != .SUCCESS) return toError(e);
}

test "a name with a NUL in it is refused, not cut short" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "safe", .data = "" });
    const name = "safe\x00.suffix";
    try std.testing.expectError(error.InvalidArgument, statAt(tmp.dir, name, false));
    try std.testing.expectError(error.InvalidArgument, openPath(tmp.dir, name, false));
    try std.testing.expectError(error.InvalidArgument, openForChange(tmp.dir, name, .read));
    try std.testing.expectError(error.InvalidArgument, chownAt(tmp.dir, name, null, null, false));
}
