// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! Operating-system facilities that std.Io (Zig 0.17.1) does not provide, or
//! provides in a form that does not fit (docs/std-io-gaps.md).
//!
//! The executable wrappers use it for signal dispositions at start-up
//! (decision 0003). The shell library, which has to act on the process it
//! runs in, makes all its direct system calls here; decision 0011 gives the
//! reason for each. It is public as `util_unix.sys`. The rest of the library
//! does not use it and does not change process-wide state. Linux only.

const std = @import("std");
const num = @import("lib/num.zig");
const stty = @import("lib/stty.zig");
const builtin = @import("builtin");

const has_posix = builtin.os.tag != .windows and builtin.os.tag != .wasi;

pub const Signal = enum { pipe };

fn setDisposition(sig: Signal, handler: ?std.posix.Sigaction.handler_fn) void {
    if (comptime !has_posix) return;
    const act: std.posix.Sigaction = .{
        .handler = .{ .handler = handler },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    std.posix.sigaction(switch (sig) {
        .pipe => .PIPE,
    }, &act, null);
}

/// Ignore `sig` for the rest of the process.
pub fn ignoreSignal(sig: Signal) void {
    setDisposition(sig, std.posix.SIG.IGN);
}

/// Restore the default action of `sig`.
pub fn defaultSignal(sig: Signal) void {
    setDisposition(sig, std.posix.SIG.DFL);
}

/// Zig's runtime ignores SIGPIPE, which would turn `cmd | head` into a write
/// error message; the conventional behaviour is to die silently. This sets the
/// default action. The entry points call `restoreInheritedSignals`, which does
/// this only where it cannot tell what the process inherited.
pub fn restoreSigpipe() void {
    defaultSignal(.pipe);
}

/// Put SIGPIPE and SIGIO back to what the process inherited. `std.Io.Threaded`
/// installs a do-nothing handler for both at startup and keeps the original
/// actions; restoring those (rather than forcing the default) keeps a signal
/// that was ignored on entry ignored, which POSIX requires of a shell (XCU 2.15 trap:
/// "Signals that were ignored on entry to a non-interactive shell cannot be trapped or reset").
pub fn restoreInheritedSignals(io: std.Io) void {
    if (comptime !is_linux) return restoreSigpipe();
    // only an Io of std.Io.Threaded holds what is looked for here
    var probe: std.Io.Threaded = .init_single_threaded;
    if (io.vtable != probe.io().vtable) return restoreSigpipe();
    const t: *std.Io.Threaded = @ptrCast(@alignCast(io.userdata));
    if (!t.have_signal_handler) return restoreSigpipe();
    if (comptime @TypeOf(t.old_sig_io) != void) std.posix.sigaction(.IO, &t.old_sig_io, null);
    if (comptime @TypeOf(t.old_sig_pipe) != void) std.posix.sigaction(.PIPE, &t.old_sig_pipe, null);
}

// ---------------------------------------------------------------------------
// Process and descriptor layer for the POSIX shell (decision 0009).
//
// Everything below is Linux only (std.os.linux raw system calls); on other
// systems the functions report ENOSYS. Each group is one row of
// docs/std-io-gaps.md (rows 17-27): `std.Io` has no fork, no descriptor-number
// level redirection, no pipe() and no signal handlers.
//
// Error convention: a failing call returns `error.Sys`; the errno is in
// `errno()` (single-threaded use only, like the shell that needs it).
// ---------------------------------------------------------------------------

const linux = std.os.linux;
const is_linux = builtin.os.tag == .linux;

pub const Error = error{Sys};
var last_errno: u16 = 0;

/// errno of the most recent failed `sys` call.
pub fn errno() u16 {
    return last_errno;
}

/// For `lib/sh/osio.zig`: report `e` as a direct call would.
pub fn setErrno(e: u16) Error {
    last_errno = e;
    return error.Sys;
}

pub const E_AGAIN: u16 = 11;
pub const E_NOENT: u16 = 2;
pub const E_INTR: u16 = 4;
pub const E_2BIG: u16 = 7;
pub const E_NOEXEC: u16 = 8;
pub const E_BADF: u16 = 9;
pub const E_NOMEM: u16 = 12;
pub const E_ACCES: u16 = 13;
pub const E_EXIST: u16 = 17;
pub const E_NOTDIR: u16 = 20;
pub const E_FBIG: u16 = 27;
pub const E_ISDIR: u16 = 21;
pub const E_INVAL: u16 = 22;
pub const E_PIPE: u16 = 32;
pub const E_NAMETOOLONG: u16 = 36;
pub const E_NOSYS: u16 = 38;

fn check(r: usize) Error!usize {
    if (comptime !is_linux) {
        last_errno = E_NOSYS;
        return error.Sys;
    }
    const e = linux.errno(r);
    if (e != .SUCCESS) {
        last_errno = @backingInt(e);
        return error.Sys;
    }
    return r;
}

fn nosys() Error {
    last_errno = E_NOSYS;
    return error.Sys;
}

/// strerror(3) text in the C locale for the errors a shell meets.
pub fn strerror(e: u16) []const u8 {
    return switch (e) {
        1 => "Operation not permitted",
        2 => "No such file or directory",
        3 => "No such process",
        4 => "Interrupted system call",
        5 => "Input/output error",
        7 => "Argument list too long",
        8 => "Exec format error",
        9 => "Bad file descriptor",
        10 => "No child processes",
        11 => "Resource temporarily unavailable",
        12 => "Cannot allocate memory",
        13 => "Permission denied",
        14 => "Bad address",
        16 => "Device or resource busy",
        17 => "File exists",
        18 => "Invalid cross-device link",
        19 => "No such device",
        20 => "Not a directory",
        21 => "Is a directory",
        22 => "Invalid argument",
        23 => "Too many open files in system",
        24 => "Too many open files",
        25 => "Inappropriate ioctl for device",
        26 => "Text file busy",
        27 => "File too large",
        28 => "No space left on device",
        29 => "Illegal seek",
        30 => "Read-only file system",
        31 => "Too many links",
        32 => "Broken pipe",
        36 => "File name too long",
        38 => "Function not implemented",
        39 => "Directory not empty",
        40 => "Too many levels of symbolic links",
        else => "Unknown error",
    };
}

const path_max = 4096;

/// A NUL-terminated copy of `path` on the caller's stack.
const CPath = struct {
    buf: [path_max + 1]u8 = undefined,
    fn init(self: *CPath, path: []const u8) Error![:0]const u8 {
        if (path.len > path_max) {
            last_errno = E_NAMETOOLONG;
            return error.Sys;
        }
        @memcpy(self.buf[0..path.len], path);
        self.buf[path.len] = 0;
        return self.buf[0..path.len :0];
    }
};

pub const OpenFlags = struct {
    write: bool = false,
    read: bool = true,
    create: bool = false,
    excl: bool = false,
    trunc: bool = false,
    append: bool = false,
    cloexec: bool = false,
    directory: bool = false,
    /// Do not wait in `open` (a terminal line without carrier).
    nonblock: bool = false,
};

/// open(2). `read` and `write` select O_RDONLY, O_WRONLY or O_RDWR.
pub fn open(path: []const u8, f: OpenFlags, mode: u32) Error!i32 {
    if (comptime is_redox) return rx.open(path, f, mode);
    if (comptime !is_linux) return nosys();
    var cp: CPath = .{};
    const p = try cp.init(path);
    const o: linux.O = .{
        .ACCMODE = if (f.write and f.read) .RDWR else if (f.write) .WRONLY else .RDONLY,
        .CREAT = f.create,
        .EXCL = f.excl,
        .TRUNC = f.trunc,
        .APPEND = f.append,
        .CLOEXEC = f.cloexec,
        .DIRECTORY = f.directory,
        .NONBLOCK = f.nonblock,
    };
    while (true) {
        const r = linux.openat(linux.AT.FDCWD, p, o, @intCast(mode));
        // a caught signal is reported (E_INTR) so the shell can run its trap and retry
        if (linux.errno(r) == .INTR and !any_pending.load(.seq_cst)) continue;
        return @intCast(try check(r));
    }
}

pub fn close(fd: i32) void {
    if (comptime is_redox) return rx.close(fd);
    if (comptime !is_linux) return;
    _ = linux.close(fd);
}

/// read(2); `error.Sys` with errno E_INTR when a signal interrupts it.
pub fn read(fd: i32, buf: []u8) Error!usize {
    if (comptime is_redox) return rx.read(fd, buf);
    if (comptime !is_linux) return nosys();
    return check(linux.read(fd, buf.ptr, buf.len));
}

/// The most the shell reads of a file it takes in whole: a script file, what
/// `.` reads, a startup file, what the editor of `fc` leaves. A bound, so that
/// `. /dev/zero` cannot take all memory (QUAL-12). Commands read from standard
/// input are read as they run and have no limit.
pub const max_script_bytes: usize = 256 << 20;

/// Append all that `fd` still has to `out`, retrying on EINTR. `error.TooLarge`
/// past `max` bytes, with errno set to "File too large". On any error the text
/// read is not the whole of it.
pub fn readToEnd(gpa: std.mem.Allocator, fd: i32, out: *std.ArrayList(u8), max: usize) (Error || error{ OutOfMemory, TooLarge })!void {
    var chunk: [8192]u8 = undefined;
    while (true) {
        const n = read(fd, &chunk) catch |e| {
            if (errno() == E_INTR) continue;
            return e;
        };
        if (n == 0) return;
        if (n > max -| out.items.len) {
            last_errno = E_FBIG;
            return error.TooLarge;
        }
        try out.appendSlice(gpa, chunk[0..n]);
    }
}

/// Write all of `bytes`, retrying on EINTR and short writes.
pub fn writeAll(fd: i32, bytes: []const u8) Error!void {
    if (comptime is_redox) return rx.writeAll(fd, bytes);
    if (comptime !is_linux) return nosys();
    var off: usize = 0;
    while (off < bytes.len) {
        const r = linux.write(fd, bytes.ptr + off, bytes.len - off);
        if (linux.errno(r) == .INTR) continue;
        off += try check(r);
    }
}

pub fn dup(fd: i32) Error!i32 {
    if (comptime is_redox) return rx.dup(fd);
    if (comptime !is_linux) return nosys();
    return @intCast(try check(linux.dup(fd)));
}

/// dup2(2); returns `new`. `old == new` only checks that `old` is open.
pub fn dup2(old: i32, new: i32) Error!i32 {
    if (comptime is_redox) return rx.dup2(old, new);
    if (comptime !is_linux) return nosys();
    while (true) {
        const r = linux.dup2(old, new);
        if (linux.errno(r) == .INTR) continue;
        return @intCast(try check(r));
    }
}

/// Duplicate `fd` onto the lowest free descriptor >= `min`, close-on-exec.
pub fn dupAbove(fd: i32, min: i32) Error!i32 {
    if (comptime is_redox) return rx.dupAbove(fd, min);
    if (comptime !is_linux) return nosys();
    const F_DUPFD_CLOEXEC = 1030;
    return @intCast(try check(linux.fcntl(fd, F_DUPFD_CLOEXEC, @intCast(min))));
}

/// Clear O_NONBLOCK; false if that could not be done or it was not set.
pub fn setBlocking(fd: i32) bool {
    if (comptime is_redox) return rx.setBlocking(fd);
    if (comptime !is_linux) return false;
    const flags = linux.fcntl(fd, linux.F.GETFL, 0);
    if (linux.errno(flags) != .SUCCESS) return false;
    const nonblock: u32 = @bitCast(linux.O{ .NONBLOCK = true });
    if (flags & nonblock == 0) return false;
    return linux.errno(linux.fcntl(fd, linux.F.SETFL, flags & ~@as(usize, nonblock))) == .SUCCESS;
}

pub fn setCloexec(fd: i32, on: bool) void {
    if (comptime is_redox) return rx.setCloexec(fd, on);
    if (comptime !is_linux) return;
    _ = linux.fcntl(fd, linux.F.SETFD, if (on) linux.FD_CLOEXEC else 0);
}

pub fn fdIsOpen(fd: i32) bool {
    if (comptime is_redox) return rx.fdIsOpen(fd);
    if (comptime !is_linux) return false;
    return linux.errno(linux.fcntl(fd, linux.F.GETFD, 0)) == .SUCCESS;
}

/// pipe2(O_CLOEXEC): { read end, write end }. Neither end is descriptor 0, 1
/// or 2, even when one of those is closed: callers move the ends onto them.
pub fn pipe() Error![2]i32 {
    if (comptime is_redox) return rx.pipe();
    if (comptime !is_linux) return nosys();
    var fds: [2]i32 = undefined;
    _ = try check(linux.pipe2(&fds, .{ .CLOEXEC = true }));
    errdefer for (fds) |fd| close(fd);
    for (&fds) |*fd| {
        if (fd.* > 2) continue;
        const moved = try dupAbove(fd.*, 10);
        close(fd.*);
        fd.* = moved;
    }
    return fds;
}

/// An anonymous in-memory file (memfd_create) holding `bytes`, positioned at
/// 0 and not close-on-exec; used for here-documents of any size.
pub fn memfileWith(bytes: []const u8) Error!i32 {
    if (comptime is_redox) return rx.memfileWith(bytes);
    if (comptime !is_linux) return nosys();
    const fd: i32 = @intCast(try check(linux.memfd_create("sh-heredoc", 0)));
    errdefer close(fd);
    try writeAll(fd, bytes);
    _ = try check(linux.lseek(fd, 0, 0));
    return fd;
}

/// fork(2): 0 in the child, the child's pid in the parent.
pub fn fork() Error!i32 {
    if (comptime is_redox) return rx.fork();
    if (comptime !is_linux) return nosys();
    return @intCast(try check(linux.fork()));
}

pub fn exit(status: u8) noreturn {
    if (comptime is_redox) std.c._exit(status);
    if (comptime is_linux) linux.exit_group(status);
    std.process.exit(status);
}

pub fn getpid() i32 {
    if (comptime is_redox) return std.c.getpid();
    return if (comptime is_linux) @intCast(linux.getpid()) else 0;
}

pub fn geteuid() u32 {
    if (comptime is_redox) return std.c.geteuid();
    return if (comptime is_linux) linux.geteuid() else 0;
}

pub fn getegid() u32 {
    if (comptime is_redox) return std.c.getegid();
    return if (comptime is_linux) linux.getegid() else 0;
}

/// True when the real and effective user or group ids are not the same: the
/// process has rights that whoever started it, and set its environment, may
/// not have.
pub fn idsDiffer() bool {
    if (comptime is_redox) return std.c.getuid() != std.c.geteuid() or std.c.getgid() != std.c.getegid();
    if (comptime !is_linux) return false;
    return linux.getuid() != linux.geteuid() or linux.getgid() != linux.getegid();
}

/// Make the real user and group ids the only ones, for good: the saved ids go
/// too. Does nothing when they do not differ. On an error the process may
/// still hold the other ids, so the caller must not go on.
pub fn dropPrivileges() Error!void {
    if (comptime is_redox) return rx.dropPrivileges();
    if (comptime !is_linux) return;
    if (!idsDiffer()) return;
    const uid = linux.getuid();
    const gid = linux.getgid();
    // the group first: changing it may need the user id being given up
    _ = try check(linux.setresgid(gid, gid, gid));
    _ = try check(linux.setresuid(uid, uid, uid));
}

pub fn getppid() i32 {
    if (comptime is_redox) return std.c.getppid();
    return if (comptime is_linux) @intCast(linux.getppid()) else 0;
}

/// execve(2) with `argv` and `envp` given as slices. Returns only on error
/// (errno in `errno()`); `gpa` is used for the NUL-terminated copies (the
/// caller is a forked child that never frees them).
pub fn execve(gpa: std.mem.Allocator, path: []const u8, argv: []const []const u8, envp: []const []const u8) Error!void {
    if (comptime is_redox) return rx.execve(gpa, path, argv, envp);
    if (comptime !is_linux) return nosys();
    const oom = struct {
        fn f() Error {
            last_errno = E_NOMEM;
            return error.Sys;
        }
    }.f;
    const pz = gpa.dupeSentinel(u8, path, 0) catch return oom();
    const av = gpa.alloc(?[*:0]const u8, argv.len + 1) catch return oom();
    const ev = gpa.alloc(?[*:0]const u8, envp.len + 1) catch return oom();
    for (argv, 0..) |a, i| av[i] = (gpa.dupeSentinel(u8, a, 0) catch return oom()).ptr;
    av[argv.len] = null;
    for (envp, 0..) |a, i| ev[i] = (gpa.dupeSentinel(u8, a, 0) catch return oom()).ptr;
    ev[envp.len] = null;
    _ = try check(linux.execve(pz.ptr, @ptrCast(av.ptr), @ptrCast(ev.ptr)));
}

pub const WaitResult = struct { pid: i32, status: u32 };

/// wait4(2) for `pid` (-1 for any child). With `nohang`, pid is 0 when no
/// child has changed state. EINTR is reported (errno E_INTR) so the shell can
/// run traps.
pub fn waitpid(pid: i32, nohang: bool) Error!WaitResult {
    if (comptime is_redox) return rx.waitpidFlags(pid, if (nohang) 1 else 0);
    if (comptime !is_linux) return nosys();
    var st: i32 = 0;
    const r = try check(linux.wait4(pid, &st, if (nohang) linux.W.NOHANG else 0, null));
    return .{ .pid = @intCast(r), .status = @bitCast(st) };
}

/// Decode a wait status the way a shell reports it: exit code, or 128+signal.
pub fn statusCode(status: u32) u8 {
    if (comptime is_redox) {
        if (status & 0x7f == 0) return @intCast((status >> 8) & 0xff);
        if (status & 0x7f != 0x7f) return @intCast(128 + (status & 0x7f));
        return 1;
    }
    if (comptime !is_linux) return 1;
    if (linux.W.IFEXITED(status)) return linux.W.EXITSTATUS(status);
    if (linux.W.IFSIGNALED(status)) return @intCast(128 + (status & 0x7f));
    return 1;
}

/// The terminating signal of a wait status, or 0.
pub fn statusSignal(status: u32) u8 {
    if (comptime is_redox) {
        const sg = status & 0x7f;
        return if (sg != 0 and sg != 0x7f) @intCast(sg) else 0;
    }
    if (comptime !is_linux) return 0;
    if (linux.W.IFSIGNALED(status)) return @intCast(status & 0x7f);
    return 0;
}

pub fn kill(pid: i32, sig: u8) Error!void {
    if (comptime is_redox) return rx.kill(pid, sig);
    if (comptime !is_linux) return nosys();
    _ = try check(linux.kill(pid, @fromBackingInt(@intCast(sig))));
}

/// Send `sig` to `pid` with the integer `value` attached (what sigqueue(3)
/// does, as rt_sigqueueinfo(2) with si_code SI_QUEUE). Linux only; elsewhere
/// ENOSYS.
pub fn sigqueue(pid: i32, sig: u8, value: i32) Error!void {
    if (comptime !is_linux) return nosys();
    // struct siginfo: si_signo, si_errno, si_code, then (after padding on
    // 64-bit) a union that begins with si_pid, si_uid, then si_value.
    var info: [128]u8 = @splat(0);
    const union_at: usize = if (@sizeOf(usize) == 8) 16 else 12;
    const put = struct {
        fn at(buf: []u8, off: usize, v: i32) void {
            std.mem.writeInt(i32, buf[off..][0..4], v, builtin.cpu.arch.endian());
        }
    }.at;
    put(&info, 0, sig);
    put(&info, 8, -1); // SI_QUEUE
    put(&info, union_at, getpid());
    put(&info, union_at + 4, @bitCast(linux.getuid()));
    put(&info, union_at + 8, value);
    _ = try check(linux.syscall3(.rt_sigqueueinfo, @as(usize, @bitCast(@as(isize, pid))), sig, @intFromPtr(&info)));
}

/// flock(2) LOCK_EX: wait for the file's exclusive lock; closing releases it.
pub fn lockExclusive(fd: i32) Error!void {
    if (comptime is_redox) return rx.lockExclusive(fd);
    if (comptime !is_linux) return nosys();
    while (true) {
        const r = linux.flock(fd, 2);
        if (linux.errno(r) == .INTR and !any_pending.load(.seq_cst)) continue;
        _ = try check(r);
        return;
    }
}

pub fn fsync(fd: i32) Error!void {
    if (comptime is_redox) return rx.fsync(fd);
    if (comptime !is_linux) return nosys();
    _ = try check(linux.fsync(fd));
}

pub fn fchown(fd: i32, uid: u32, gid: u32) Error!void {
    if (comptime is_redox) return rx.fchown(fd, uid, gid);
    if (comptime !is_linux) return nosys();
    _ = try check(linux.fchown(fd, uid, gid));
}

pub const FileKind = enum { none, file, dir, symlink, fifo, socket, block, char };

pub const FileInfo = struct {
    kind: FileKind,
    mode: u32,
    size: u64,
    uid: u32,
    gid: u32,
    ino: u64,
    dev: u64,
    mtime_sec: i64,
    mtime_nsec: u32,
};

/// statx(2). `follow` false is lstat.
pub fn stat(path: []const u8, follow: bool) Error!FileInfo {
    if (comptime is_redox) return rx.stat(path, follow);
    if (comptime !is_linux) return nosys();
    var cp: CPath = .{};
    const p = try cp.init(path);
    var sx: linux.Statx = undefined;
    _ = try check(linux.statx(linux.AT.FDCWD, p.ptr, if (follow) 0 else linux.AT.SYMLINK_NOFOLLOW, linux.STATX.BASIC_STATS, &sx));
    return infoOf(&sx);
}

pub fn fstat(fd: i32) Error!FileInfo {
    if (comptime is_redox) return rx.fstat(fd);
    if (comptime !is_linux) return nosys();
    var sx: linux.Statx = undefined;
    _ = try check(linux.statx(fd, "", linux.AT.EMPTY_PATH, linux.STATX.BASIC_STATS, &sx));
    return infoOf(&sx);
}

fn infoOf(sx: *const linux.Statx) FileInfo {
    const fmt = sx.mode & 0o170000;
    return .{
        .kind = switch (fmt) {
            0o100000 => .file,
            0o040000 => .dir,
            0o120000 => .symlink,
            0o010000 => .fifo,
            0o140000 => .socket,
            0o060000 => .block,
            0o020000 => .char,
            else => .none,
        },
        .mode = sx.mode & 0o7777,
        .size = sx.size,
        .uid = sx.uid,
        .gid = sx.gid,
        .ino = sx.ino,
        .dev = (@as(u64, sx.dev_major) << 32) | sx.dev_minor,
        .mtime_sec = sx.mtime.sec,
        .mtime_nsec = sx.mtime.nsec,
    };
}

/// Names in directory `path` (without "." and ".."), each owned by `gpa`.
pub fn listDir(gpa: std.mem.Allocator, path: []const u8, out: *std.ArrayList([]u8)) (Error || error{OutOfMemory})!void {
    if (comptime is_redox) return rx.listDir(gpa, path, out);
    if (comptime !is_linux) return nosys();
    const fd = try open(if (path.len == 0) "." else path, .{ .directory = true, .cloexec = true }, 0);
    defer close(fd);
    var buf: [4096]u8 align(8) = undefined;
    while (true) {
        const n = try check(linux.getdents64(fd, &buf, buf.len));
        if (n == 0) break;
        var off: usize = 0;
        while (off < n) {
            // the kernel writes it in the processor's own byte order
            const reclen = std.mem.readInt(u16, buf[off + 16 ..][0..2], builtin.cpu.arch.endian());
            const name_z = buf[off + 19 .. off + reclen];
            const name = name_z[0..std.mem.indexOfScalar(u8, name_z, 0).?];
            off += reclen;
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
            try out.append(gpa, try gpa.dupe(u8, name));
        }
    }
}

/// Set the umask and return the previous one.
pub fn umaskSet(mask: u32) u32 {
    if (comptime is_redox) return @intCast(std.c.umask(mask));
    if (comptime !is_linux) return 0o22;
    return @intCast(linux.syscall1(.umask, mask));
}

/// Read the umask (set-and-restore; single-threaded callers only).
pub fn umaskGet() u32 {
    const old = umaskSet(0o77);
    _ = umaskSet(old);
    return old;
}

pub const Times = struct { user: u64, system: u64, child_user: u64, child_system: u64 };

/// Process and child CPU times in microseconds (getrusage).
pub fn cpuTimes() Times {
    var t: Times = .{ .user = 0, .system = 0, .child_user = 0, .child_system = 0 };
    if (comptime is_redox) return rx.cpuTimes();
    if (comptime !is_linux) return t;
    var ru: linux.rusage = undefined;
    if (linux.errno(linux.getrusage(0, &ru)) == .SUCCESS) {
        t.user = @as(u64, @intCast(ru.utime.sec)) * 1_000_000 + @as(u64, @intCast(ru.utime.usec));
        t.system = @as(u64, @intCast(ru.stime.sec)) * 1_000_000 + @as(u64, @intCast(ru.stime.usec));
    }
    if (linux.errno(linux.getrusage(-1, &ru)) == .SUCCESS) {
        t.child_user = @as(u64, @intCast(ru.utime.sec)) * 1_000_000 + @as(u64, @intCast(ru.utime.usec));
        t.child_system = @as(u64, @intCast(ru.stime.sec)) * 1_000_000 + @as(u64, @intCast(ru.stime.usec));
    }
    return t;
}

pub const Rlimit = struct { soft: u64, hard: u64 };
pub const infinity: u64 = std.math.maxInt(u64);

/// Resource numbers as in <sys/resource.h> on Linux.
pub fn getrlimit(resource: u32) Error!Rlimit {
    if (comptime is_redox) return rx.getrlimit(resource);
    if (comptime !is_linux) return nosys();
    var rl: linux.rlimit = undefined;
    _ = try check(linux.getrlimit(@fromBackingInt(@intCast(resource)), &rl));
    return .{ .soft = rl.cur, .hard = rl.max };
}

pub fn setrlimit(resource: u32, l: Rlimit) Error!void {
    if (comptime is_redox) return rx.setrlimit(resource, l);
    if (comptime !is_linux) return nosys();
    const rl: linux.rlimit = .{ .cur = l.soft, .max = l.hard };
    _ = try check(linux.setrlimit(@fromBackingInt(@intCast(resource)), &rl));
}

// --- signals for the shell's traps -----------------------------------------

pub const nsig = 65;
// written by the handler while the shell reads them: atomic, so that the
// compiler may neither keep a copy nor tear a write
var pending_flags: [nsig]std.atomic.Value(bool) = @splat(.init(false));
var any_pending: std.atomic.Value(bool) = .init(false);

fn trapHandler(sig: linux.SIG) callconv(.c) void {
    const n: usize = @backingInt(sig);
    if (n < nsig) {
        pending_flags[n].store(true, .seq_cst);
        any_pending.store(true, .seq_cst);
    }
}

pub const SignalAction = enum { default, ignore, catch_flag };

/// Set the disposition of signal `sig`. `catch_flag` installs a handler that
/// only sets a flag read back with `takePending` (no allocation, async-signal
/// safe). SIGKILL and SIGSTOP are refused. No SA_RESTART, so blocking calls
/// return EINTR and the shell can run the trap promptly.
pub fn setSignal(sig: u8, action: SignalAction) bool {
    if (comptime is_redox) return rx.setSignal(sig, action);
    if (comptime !is_linux) return false;
    if (sig == 0 or sig >= nsig or sig == 9 or sig == 19) return false;
    const act: linux.Sigaction = .{
        .handler = .{ .handler = switch (action) {
            .default => @ptrFromInt(0),
            .ignore => @ptrFromInt(1),
            .catch_flag => @ptrCast(&trapHandler),
        } },
        .mask = linux.sigemptyset(),
        .flags = 0,
    };
    return linux.errno(linux.sigaction(@fromBackingInt(@intCast(sig)), &act, null)) == .SUCCESS;
}

/// The current disposition of `sig` (default when unknown).
pub fn getSignal(sig: u8) SignalAction {
    if (comptime is_redox) return rx.getSignal(sig);
    if (comptime !is_linux) return .default;
    if (sig == 0 or sig >= nsig or sig == 9 or sig == 19) return .default;
    var old: linux.Sigaction = undefined;
    if (linux.errno(linux.sigaction(@fromBackingInt(@intCast(sig)), null, &old)) != .SUCCESS) return .default;
    const h = @intFromPtr(old.handler.handler);
    if (h == 0) return .default;
    if (h == 1) return .ignore;
    return .catch_flag;
}

pub const SignalMask = if (is_linux) linux.sigset_t else if (is_redox) std.c.sigset_t else void;

/// Hold every signal back, returning what was held back before.
pub fn blockSignals() SignalMask {
    if (comptime is_redox) return rx.blockSignals();
    if (comptime !is_linux) return {};
    var all = linux.sigfillset();
    var before: linux.sigset_t = undefined;
    _ = linux.sigprocmask(linux.SIG.BLOCK, &all, &before);
    return before;
}

/// Let every signal through, whatever the caller held back.
pub fn clearSignalMask() void {
    if (comptime !is_linux and !is_redox) return;
    restoreMask(std.mem.zeroes(SignalMask));
}

pub fn restoreMask(mask: SignalMask) void {
    if (comptime is_redox) return rx.restoreMask(mask);
    if (comptime !is_linux) return;
    _ = linux.sigprocmask(linux.SIG.SETMASK, &mask, null);
}

/// sigsuspend(2): let the signals through that `mask` lets through and sleep,
/// in one step, until one has been handled.
pub fn suspendUntilSignal(mask: *const SignalMask) void {
    if (comptime is_redox) {
        _ = rx.sigsuspend(mask);
        return;
    }
    if (comptime !is_linux) return;
    _ = linux.syscall2(.rt_sigsuspend, @intFromPtr(mask), linux.NSIG / 8);
}

fn wake(_: if (is_linux) linux.SIG else u32) callconv(.c) void {}

/// While SIGCHLD is at its default it ends no sleep. Give it a handler that
/// does nothing; true when there is one to take away with `restoreChild`.
pub fn wakeOnChild() bool {
    if (comptime is_redox) return rx.wakeOnChild();
    if (comptime !is_linux) return false;
    if (getSignal(SIGCHLD) != .default) return false;
    const act: linux.Sigaction = .{ .handler = .{ .handler = &wake }, .mask = linux.sigemptyset(), .flags = 0 };
    return linux.errno(linux.sigaction(@fromBackingInt(@intCast(SIGCHLD)), &act, null)) == .SUCCESS;
}

pub fn restoreChild() void {
    _ = setSignal(SIGCHLD, .default);
}

/// True when some caught signal arrived since the flags were last cleared.
pub fn signalsPending() bool {
    return any_pending.load(.seq_cst);
}

/// Fetch-and-clear the flag of `sig`.
pub fn takePending(sig: u8) bool {
    if (sig >= nsig) return false;
    // one step: a signal that arrives in between is not lost
    return pending_flags[sig].swap(false, .seq_cst);
}

pub fn clearPendingAny() void {
    any_pending.store(false, .seq_cst);
}

/// Forget every caught signal: for a new process, which they were not sent to.
pub fn clearPendingAll() void {
    for (&pending_flags) |*flag| flag.store(false, .seq_cst);
    any_pending.store(false, .seq_cst);
}

/// The shell writes signal numbers, terminal requests and `ulimit` resources as
/// the numbers of the generic Linux layout. For a target that numbers them
/// otherwise this does not compile, rather than act on the wrong ones.
pub fn checkShellNumbers() void {
    if (!is_linux) return;
    for (signal_names[1..], 1..) |name, number| {
        if (@backingInt(@field(linux.SIG, name)) != number) @compileError("sh: this target numbers SIG" ++ name ++ " differently");
    }
    if (SIGCHLD != @backingInt(linux.SIG.CHLD) or SIGWINCH != @backingInt(linux.SIG.WINCH)) @compileError("sh: signal numbers differ on this target");
    if (!stty.supported) @compileError("sh: this target's terminal structure and requests are not the generic ones");
    for ([_]struct { []const u8, u32 }{
        .{ "CPU", 0 },  .{ "FSIZE", 1 }, .{ "DATA", 2 },   .{ "STACK", 3 },
        .{ "CORE", 4 }, .{ "RSS", 5 },   .{ "NOFILE", 7 }, .{ "AS", 9 },
    }) |resource| {
        if (@backingInt(@field(linux.rlimit_resource, resource[0])) != resource[1]) @compileError("sh: this target numbers RLIMIT_" ++ resource[0] ++ " differently");
    }
}

pub const SIGCHLD: u8 = 17;

pub const signal_names = [_][]const u8{
    "EXIT",   "HUP",  "INT",    "QUIT", "ILL",   "TRAP", "ABRT", "BUS",
    "FPE",    "KILL", "USR1",   "SEGV", "USR2",  "PIPE", "ALRM", "TERM",
    "STKFLT", "CHLD", "CONT",   "STOP", "TSTP",  "TTIN", "TTOU", "URG",
    "XCPU",   "XFSZ", "VTALRM", "PROF", "WINCH", "IO",   "PWR",  "SYS",
};

/// The first and last real-time signals as programs know them (the C library
/// keeps the kernel's first ones for itself).
pub const rtmin: u8 = 34;
pub const rtmax: u8 = nsig - 1;

/// The name of signal `sig`, without "SIG"; real-time ones as `RTMIN+n` in
/// their lower half and `RTMAX-n` above. Null when `sig` has no name.
pub fn signalName(sig: usize, buf: *[12]u8) ?[]const u8 {
    if (sig < signal_names.len) return signal_names[sig];
    if (sig < rtmin or sig > rtmax) return null;
    if (sig == rtmin) return "RTMIN";
    if (sig == rtmax) return "RTMAX";
    const half = (rtmax - rtmin) / 2;
    return (if (sig - rtmin <= half) std.fmt.bufPrint(buf, "RTMIN+{d}", .{sig - rtmin}) else std.fmt.bufPrint(buf, "RTMAX-{d}", .{rtmax - sig})) catch null;
}

/// Signal number for a name ("INT", "SIGINT", "RTMIN+3", case-insensitive) or
/// a decimal number; null when unknown.
pub fn signalNumber(name: []const u8) ?u8 {
    if (name.len > 0 and std.ascii.isDigit(name[0])) {
        const n = num.parseInt(u8, name, 10) catch return null;
        return if (n < nsig) n else null;
    }
    var nm = name;
    if (nm.len > 3 and std.ascii.eqlIgnoreCase(nm[0..3], "SIG")) nm = nm[3..];
    for (signal_names, 0..) |s, i| {
        if (std.ascii.eqlIgnoreCase(s, nm)) return @intCast(i);
    }
    for ([_]struct { []const u8, u8, u8 }{ .{ "RTMIN", rtmin, '+' }, .{ "RTMAX", rtmax, '-' } }) |rt| {
        if (nm.len < rt[0].len or !std.ascii.eqlIgnoreCase(nm[0..rt[0].len], rt[0])) continue;
        const rest = nm[rt[0].len..];
        if (rest.len == 0) return rt[1];
        if (rest.len < 2 or rest[0] != rt[2] or !std.ascii.isDigit(rest[1])) return null;
        const off = num.parseInt(u8, rest[1..], 10) catch return null;
        if (off > rtmax - rtmin) return null;
        return if (rt[2] == '+') rt[1] + off else rt[1] - off;
    }
    return null;
}

// --- terminal and process groups (sh milestone 2; docs/std-io-gaps.md rows 25-29) ---

/// Kernel `struct termios` as returned by TCGETS (not glibc's), and the
/// requests that carry it: the library's definitions (stty uses them too).
pub const Termios = stty.Termios;
const TCGETS = stty.TCGETS;
const TCSETS = stty.TCSETS;
const TCSETSW = stty.TCSETSW;

const TIOCGPGRP = linux.T.IOCGPGRP;
const TIOCSPGRP = linux.T.IOCSPGRP;

pub fn tcgetattr(fd: i32) Error!Termios {
    if (comptime is_redox) return stty.getTermios(fd) catch {
        last_errno = @intCast(std.c._errno().*);
        return error.Sys;
    };
    if (comptime !is_linux) return nosys();
    var t: Termios = .{};
    _ = try check(linux.ioctl(fd, TCGETS, @intFromPtr(&t)));
    return t;
}

pub fn tcsetattr(fd: i32, t: *const Termios) Error!void {
    if (comptime is_redox) return stty.setTermios(fd, t, .drain) catch {
        last_errno = @intCast(std.c._errno().*);
        return error.Sys;
    };
    if (comptime !is_linux) return nosys();
    _ = try check(linux.ioctl(fd, TCSETSW, @intFromPtr(t)));
}

// --- a terminal in raw mode must not outlive the shell ------------------------

/// What `dieRestoring` puts back, while a line is being edited.
var guard: struct { armed: bool = false, tty: i32 = 0, out: i32 = 1, modes: Termios = .{}, held: [nsig]bool = @splat(false) } = .{};

/// The signals that end a process which does nothing about them.
// 2, 3 and 15 are caught or ignored while a line is edited; they matter for
// `read -s` and `read -n` in a script.
const fatal_signals = [_]u8{ 1, 2, 3, 15, 4, 5, 6, 7, 8, 10, 11, 12, 13, 14, 24, 25, 26, 27 };

/// Async-signal-safe: system calls only. The handler is installed to be used
/// once, so the signal raised again ends the process as it would have.
fn dieRestoring(sig: linux.SIG) callconv(.c) void {
    if (guard.armed) {
        // not TCSETSW: a terminal that has gone away must not hold the shell
        _ = linux.ioctl(guard.tty, TCSETS, @intFromPtr(&guard.modes));
        const paste_off = "\x1b[?2004l";
        _ = linux.write(guard.out, paste_off, paste_off.len);
    }
    _ = linux.kill(linux.getpid(), sig);
}

/// While the terminal `tty` is in another mode than `modes`: put them back
/// (and end bracketed paste on `out`) if a signal ends the process. Signals
/// that are caught or ignored are left as they are.
pub fn guardTerminal(tty: i32, out: i32, modes: Termios) void {
    if (comptime !is_linux and !is_redox) return;
    unguardTerminal();
    guard.tty = tty;
    guard.out = out;
    guard.modes = modes;
    guard.armed = true;
    if (comptime is_redox) return rx.guardTerminal();
    for (fatal_signals) |s| {
        if (getSignal(s) != .default) continue;
        const act: linux.Sigaction = .{ .handler = .{ .handler = &dieRestoring }, .mask = linux.sigemptyset(), .flags = linux.SA.RESETHAND };
        guard.held[s] = linux.errno(linux.sigaction(@fromBackingInt(@intCast(s)), &act, null)) == .SUCCESS;
    }
}

pub fn unguardTerminal() void {
    if (comptime !is_linux and !is_redox) return;
    if (!guard.armed) return;
    if (comptime is_redox) {
        rx.unguardTerminal();
        guard.armed = false;
        return;
    }
    for (fatal_signals) |s| if (guard.held[s]) {
        guard.held[s] = false;
        // one that has been given a trap in the meantime keeps it
        var old: linux.Sigaction = undefined;
        if (linux.errno(linux.sigaction(@fromBackingInt(@intCast(s)), null, &old)) != .SUCCESS) continue;
        if (old.handler.handler == &dieRestoring) _ = setSignal(s, .default);
    };
    guard.armed = false;
}

/// `t` with the modes a line editor needs: no echo, no canonical mode, no
/// signal characters, no flow control, 8-bit input, reads return after one
/// byte. Output processing is left alone so "\n" still ends a line.
pub fn termiosRaw(t: Termios) Termios {
    var r = t;
    r.iflag &= ~@as(u32, 0o000400 | 0o000100 | 0o000200 | 0o002000 | 0o000040); // ICRNL INLCR IGNCR IXON ISTRIP
    r.lflag &= ~@as(u32, 0o000002 | 0o000010 | 0o000001 | 0o100000); // ICANON ECHO ISIG IEXTEN
    r.cc[6] = 1; // VMIN
    r.cc[5] = 0; // VTIME
    return r;
}

/// The terminal's erase, kill and EOF characters (VERASE=2, VKILL=3, VEOF=4).
pub fn termiosChars(t: Termios) struct { erase: u8, kill: u8, eof: u8 } {
    return .{ .erase = t.cc[2], .kill = t.cc[3], .eof = t.cc[4] };
}

pub const WinSize = struct { rows: u16, cols: u16 };

pub fn winsize(fd: i32) ?WinSize {
    const w = stty.getWinSize(fd) catch return null;
    if (w.cols == 0) return null;
    return .{ .rows = w.rows, .cols = w.cols };
}

pub fn getpgrp() i32 {
    if (comptime is_redox) return rx.getpgid(0);
    if (comptime !is_linux) return 0;
    return @intCast(linux.getpgid(0));
}

pub fn setpgid(pid: i32, pgid: i32) Error!void {
    if (comptime is_redox) {
        _ = try rx.ok(std.c.setpgid(pid, pgid));
        return;
    }
    if (comptime !is_linux) return nosys();
    _ = try check(linux.setpgid(pid, pgid));
}

pub fn tcgetpgrp(fd: i32) Error!i32 {
    if (comptime is_redox) return rx.tcgetpgrpFd(fd);
    if (comptime !is_linux) return nosys();
    var p: i32 = 0;
    _ = try check(linux.ioctl(fd, TIOCGPGRP, @intFromPtr(&p)));
    return p;
}

pub fn tcsetpgrp(fd: i32, pgid: i32) Error!void {
    if (comptime is_redox) {
        _ = try rx.ok(rx.tcsetpgrp(fd, pgid));
        return;
    }
    if (comptime !is_linux) return nosys();
    var p: i32 = pgid;
    _ = try check(linux.ioctl(fd, TIOCSPGRP, @intFromPtr(&p)));
}

pub const WUNTRACED: u32 = 2;
pub const WNOHANG: u32 = 1;
pub const WCONTINUED: u32 = 8;

/// wait4(2) with explicit flags (`WNOHANG`, `WUNTRACED`, `WCONTINUED`); pid 0
/// in the result means nothing changed (with `WNOHANG`).
pub fn waitpidFlags(pid: i32, flags: u32) Error!WaitResult {
    if (comptime is_redox) return rx.waitpidFlags(pid, flags);
    if (comptime !is_linux) return nosys();
    var st: i32 = 0;
    const r = try check(linux.wait4(pid, &st, flags, null));
    return .{ .pid = @intCast(r), .status = @bitCast(st) };
}

/// The pid of a child that has something to report, without collecting it, so
/// that it can still be waited for; 0 when there is none. With `stops`,
/// stopping and continuing count too.
pub fn peekChild(stops: bool) Error!i32 {
    // relibc has no waitid, and waitpid cannot be told to leave the child to be collected
    if (comptime is_redox) return 0;
    if (comptime !is_linux) return nosys();
    var info: linux.siginfo_t = std.mem.zeroes(linux.siginfo_t);
    var flags: u32 = linux.W.NOHANG | linux.W.EXITED | linux.W.NOWAIT;
    if (stops) flags |= linux.W.STOPPED | linux.W.CONTINUED;
    _ = try check(linux.waitid(.ALL, 0, &info, flags, null));
    return info.fields.common.first.piduid.pid;
}

/// Stop signal of a wait status, or 0 when the child did not stop.
pub fn statusStopSignal(status: u32) u8 {
    if (comptime is_redox) {
        if (status != 0xffff and status & 0xff == 0x7f) return @intCast((status >> 8) & 0xff);
        return 0;
    }
    if (comptime !is_linux) return 0;
    if (status != 0xffff and linux.W.IFSTOPPED(status)) return @intCast((status >> 8) & 0xff);
    return 0;
}

pub fn statusContinued(status: u32) bool {
    return status == 0xffff;
}

pub fn statusCoreDumped(status: u32) bool {
    return status & 0x80 != 0 and (status & 0x7f) != 0;
}

/// True when `fd` has input within `timeout_ms` (-1 forever). EINTR gives false
/// with errno E_INTR.
pub fn pollIn(fd: i32, timeout_ms: i32) bool {
    if (comptime is_redox) return rx.pollIn(fd, timeout_ms);
    if (comptime !is_linux) return false;
    var p = [1]linux.pollfd{.{ .fd = fd, .events = 1, .revents = 0 }};
    const r = linux.poll(&p, 1, timeout_ms);
    if (linux.errno(r) != .SUCCESS) {
        last_errno = @backingInt(linux.errno(r));
        return false;
    }
    return r > 0;
}

/// Send `sig` to every process of group `pgid`.
pub fn killpg(pgid: i32, sig: u8) Error!void {
    return kill(-pgid, sig);
}

pub const SIGWINCH: u8 = 28;

/// True when `sig` was caught since its flag was last taken (does not clear it).
pub fn peekPending(sig: u8) bool {
    return sig < nsig and pending_flags[sig].load(.seq_cst);
}

test "readToEnd stops at its limit and reports a failed read" {
    if (comptime !is_linux) return error.SkipZigTest;
    const a = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    const fd = try memfileWith("0123456789");
    defer close(fd);
    try readToEnd(a, fd, &out, 10);
    try std.testing.expectEqualStrings("0123456789", out.items);
    out.clearRetainingCapacity();
    _ = linux.lseek(fd, 0, 0);
    try std.testing.expectError(error.TooLarge, readToEnd(a, fd, &out, 9));
    try std.testing.expectEqualStrings("File too large", strerror(errno()));
    try std.testing.expectError(error.Sys, readToEnd(a, -1, &out, 9));
}

// ---------------------------------------------------------------------------
// Redox. There is no raw system-call interface to use (relibc is the system
// interface), so the same operations go through libc. `is_redox` is decided
// by the target's name: see `lib/platform.zig`.

const is_redox = @import("lib/platform.zig").is_redox;

const rx = struct {
    const c = std.c;
    const self = @This();

    extern "c" fn sigsuspend(mask: *const c.sigset_t) c_int;
    extern "c" fn getpgid(pid: c_int) c_int;
    extern "c" fn tcgetpgrp(fd: c_int) c_int;
    extern "c" fn tcsetpgrp(fd: c_int, pgrp: c_int) c_int;
    extern "c" fn setresuid(r: u32, e: u32, s: u32) c_int;
    extern "c" fn setresgid(r: u32, e: u32, s: u32) c_int;
    extern "c" fn mkstemp(template: [*:0]u8) c_int;
    extern "c" fn opendir(path: [*:0]const u8) ?*anyopaque;
    extern "c" fn readdir(dir: *anyopaque) ?*c.dirent;
    extern "c" fn closedir(dir: *anyopaque) c_int;

    fn fail() Error {
        last_errno = @intCast(c._errno().*);
        return error.Sys;
    }

    /// The result of a call that returns -1 on error.
    fn ok(r: anytype) Error!@TypeOf(r) {
        if (r < 0) return fail();
        return r;
    }

    fn interrupted() bool {
        return c._errno().* == 4;
    }

    fn open(path: []const u8, f: OpenFlags, mode: u32) Error!i32 {
        var cp: CPath = .{};
        const p = try cp.init(path);
        const o: c.O = .{
            .ACCMODE = if (f.write and f.read) .RDWR else if (f.write) .WRONLY else .RDONLY,
            .CREAT = f.create,
            .EXCL = f.excl,
            .TRUNC = f.trunc,
            .APPEND = f.append,
            .CLOEXEC = f.cloexec,
            .DIRECTORY = f.directory,
        };
        while (true) {
            const r = c.open(p.ptr, o, @as(c.mode_t, mode));
            // a caught signal is reported (E_INTR) so the shell can run its trap and retry
            if (r < 0 and interrupted() and !any_pending.load(.seq_cst)) continue;
            return ok(r);
        }
    }

    fn close(fd: i32) void {
        _ = c.close(fd);
    }

    fn read(fd: i32, buf: []u8) Error!usize {
        const r = c.read(fd, buf.ptr, buf.len);
        if (r < 0) return fail();
        return @intCast(r);
    }

    fn writeAll(fd: i32, bytes: []const u8) Error!void {
        var off: usize = 0;
        while (off < bytes.len) {
            const r = c.write(fd, bytes.ptr + off, bytes.len - off);
            if (r < 0) {
                if (interrupted()) continue;
                return fail();
            }
            off += @intCast(r);
        }
    }

    fn dup(fd: i32) Error!i32 {
        return ok(c.dup(fd));
    }

    fn dup2(old: i32, new: i32) Error!i32 {
        while (true) {
            const r = c.dup2(old, new);
            if (r < 0 and interrupted()) continue;
            return ok(r);
        }
    }

    fn dupAbove(fd: i32, min: i32) Error!i32 {
        return ok(c.fcntl(fd, c.F.DUPFD_CLOEXEC, @as(c_int, min)));
    }

    fn setBlocking(fd: i32) bool {
        const flags = c.fcntl(fd, c.F.GETFL, @as(c_int, 0));
        if (flags < 0) return false;
        const nonblock: c_int = @bitCast(@as(u32, @bitCast(c.O{ .NONBLOCK = true })));
        if (flags & nonblock == 0) return false;
        return c.fcntl(fd, c.F.SETFL, flags & ~nonblock) >= 0;
    }

    fn setCloexec(fd: i32, on: bool) void {
        _ = c.fcntl(fd, c.F.SETFD, @as(c_int, if (on) c.FD_CLOEXEC else 0));
    }

    fn fdIsOpen(fd: i32) bool {
        return c.fcntl(fd, c.F.GETFD, @as(c_int, 0)) >= 0;
    }

    fn pipe() Error![2]i32 {
        var fds: [2]i32 = undefined;
        _ = try ok(c.pipe2(&fds, .{ .CLOEXEC = true }));
        errdefer for (fds) |fd| self.close(fd);
        for (&fds) |*fd| {
            if (fd.* > 2) continue;
            const moved = try self.dupAbove(fd.*, 10);
            self.close(fd.*);
            fd.* = moved;
        }
        return fds;
    }

    /// There is no memfd_create: an unlinked temporary file does the same.
    fn memfileWith(bytes: []const u8) Error!i32 {
        var name: [32:0]u8 = undefined;
        const template = "/tmp/.sh-heredocXXXXXX";
        @memcpy(name[0..template.len], template);
        name[template.len] = 0;
        const fd = try ok(mkstemp(&name));
        errdefer self.close(fd);
        _ = c.unlink(&name);
        try self.writeAll(fd, bytes);
        _ = try ok(c.lseek(fd, 0, 0));
        return fd;
    }

    fn fork() Error!i32 {
        return ok(c.fork());
    }

    fn execve(gpa: std.mem.Allocator, path: []const u8, argv: []const []const u8, envp: []const []const u8) Error!void {
        const oom = struct {
            fn f() Error {
                last_errno = E_NOMEM;
                return error.Sys;
            }
        }.f;
        const pz = gpa.dupeSentinel(u8, path, 0) catch return oom();
        const av = gpa.alloc(?[*:0]const u8, argv.len + 1) catch return oom();
        const ev = gpa.alloc(?[*:0]const u8, envp.len + 1) catch return oom();
        for (argv, 0..) |a, i| av[i] = (gpa.dupeSentinel(u8, a, 0) catch return oom()).ptr;
        av[argv.len] = null;
        for (envp, 0..) |a, i| ev[i] = (gpa.dupeSentinel(u8, a, 0) catch return oom()).ptr;
        ev[envp.len] = null;
        _ = try ok(c.execve(pz.ptr, @ptrCast(av.ptr), @ptrCast(ev.ptr)));
    }

    fn waitpidFlags(pid: i32, flags: u32) Error!WaitResult {
        var st: c_int = 0;
        const r = try ok(c.waitpid(pid, &st, @bitCast(flags)));
        return .{ .pid = r, .status = @bitCast(st) };
    }

    fn kill(pid: i32, sig: u8) Error!void {
        _ = try ok(c.kill(pid, @fromBackingInt(@intCast(sig))));
    }

    fn lockExclusive(fd: i32) Error!void {
        while (true) {
            const r = c.flock(fd, 2);
            if (r < 0 and interrupted() and !any_pending.load(.seq_cst)) continue;
            _ = try ok(r);
            return;
        }
    }

    fn fsync(fd: i32) Error!void {
        _ = try ok(c.fsync(fd));
    }

    fn fchown(fd: i32, uid: u32, gid: u32) Error!void {
        _ = try ok(c.fchown(fd, uid, gid));
    }

    fn infoOf(st: *const c.Stat) FileInfo {
        const fmt = st.mode & 0o170000;
        return .{
            .kind = switch (fmt) {
                0o100000 => .file,
                0o040000 => .dir,
                0o120000 => .symlink,
                0o010000 => .fifo,
                0o140000 => .socket,
                0o060000 => .block,
                0o020000 => .char,
                else => .none,
            },
            .mode = st.mode & 0o7777,
            .size = @intCast(st.size),
            .uid = st.uid,
            .gid = st.gid,
            .ino = st.ino,
            .dev = st.dev,
            .mtime_sec = st.mtim.sec,
            .mtime_nsec = @intCast(st.mtim.nsec),
        };
    }

    fn stat(path: []const u8, follow: bool) Error!FileInfo {
        var cp: CPath = .{};
        const p = try cp.init(path);
        var st: c.Stat = undefined;
        _ = try ok(c.fstatat(c.AT.FDCWD, p.ptr, &st, if (follow) 0 else c.AT.SYMLINK_NOFOLLOW));
        return self.infoOf(&st);
    }

    fn fstat(fd: i32) Error!FileInfo {
        var st: c.Stat = undefined;
        _ = try ok(c.fstat(fd, &st));
        return self.infoOf(&st);
    }

    fn listDir(gpa: std.mem.Allocator, path: []const u8, out: *std.ArrayList([]u8)) (Error || error{OutOfMemory})!void {
        var cp: CPath = .{};
        const p = try cp.init(if (path.len == 0) "." else path);
        const dir = opendir(p.ptr) orelse return fail();
        defer _ = closedir(dir);
        while (readdir(dir)) |ent| {
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ent.name)), 0);
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
            try out.append(gpa, try gpa.dupe(u8, name));
        }
    }

    fn cpuTimes() Times {
        var t: Times = .{ .user = 0, .system = 0, .child_user = 0, .child_system = 0 };
        var ru: c.rusage = undefined;
        if (c.getrusage(0, &ru) == 0) {
            t.user = @as(u64, @intCast(ru.utime.sec)) * 1_000_000 + @as(u64, @intCast(ru.utime.usec));
            t.system = @as(u64, @intCast(ru.stime.sec)) * 1_000_000 + @as(u64, @intCast(ru.stime.usec));
        }
        if (c.getrusage(-1, &ru) == 0) {
            t.child_user = @as(u64, @intCast(ru.utime.sec)) * 1_000_000 + @as(u64, @intCast(ru.utime.usec));
            t.child_system = @as(u64, @intCast(ru.stime.sec)) * 1_000_000 + @as(u64, @intCast(ru.stime.usec));
        }
        return t;
    }

    fn getrlimit(resource: u32) Error!Rlimit {
        var rl: c.rlimit = undefined;
        _ = try ok(c.getrlimit(@fromBackingInt(@intCast(resource)), &rl));
        return .{ .soft = rl.cur, .hard = rl.max };
    }

    fn setrlimit(resource: u32, l: Rlimit) Error!void {
        const rl: c.rlimit = .{ .cur = l.soft, .max = l.hard };
        _ = try ok(c.setrlimit(@fromBackingInt(@intCast(resource)), &rl));
    }

    fn trapHandler(sig: c.SIG) callconv(.c) void {
        const n: usize = @backingInt(sig);
        if (n < nsig) {
            pending_flags[n].store(true, .seq_cst);
            any_pending.store(true, .seq_cst);
        }
    }

    fn wake(_: c.SIG) callconv(.c) void {}

    fn action(handler: ?c.Sigaction.handler_fn) c.Sigaction {
        return .{ .handler = .{ .handler = handler }, .mask = emptySet(), .flags = 0 };
    }

    fn emptySet() c.sigset_t {
        return 0;
    }

    fn setSignal(sig: u8, act_kind: SignalAction) bool {
        if (sig == 0 or sig >= nsig or sig == 9 or sig == 19) return false;
        const act = action(switch (act_kind) {
            .default => @ptrFromInt(0),
            .ignore => @ptrFromInt(1),
            .catch_flag => &self.trapHandler,
        });
        return c.sigaction(@fromBackingInt(@intCast(sig)), &act, null) == 0;
    }

    fn getSignal(sig: u8) SignalAction {
        if (sig == 0 or sig >= nsig or sig == 9 or sig == 19) return .default;
        var old: c.Sigaction = undefined;
        if (c.sigaction(@fromBackingInt(@intCast(sig)), null, &old) != 0) return .default;
        const h = @intFromPtr(old.handler.handler);
        if (h == 0) return .default;
        if (h == 1) return .ignore;
        return .catch_flag;
    }

    fn blockSignals() c.sigset_t {
        const all: c.sigset_t = ~@as(c.sigset_t, 0);
        var before: c.sigset_t = 0;
        _ = c.sigprocmask(c.SIG.BLOCK, &all, &before);
        return before;
    }

    fn restoreMask(mask: c.sigset_t) void {
        _ = c.sigprocmask(c.SIG.SETMASK, &mask, null);
    }

    fn wakeOnChild() bool {
        if (self.getSignal(SIGCHLD) != .default) return false;
        const act = action(&self.wake);
        return c.sigaction(@fromBackingInt(@intCast(SIGCHLD)), &act, null) == 0;
    }

    fn dieRestoring(sig: c.SIG) callconv(.c) void {
        if (guard.armed) {
            // not a draining set: a terminal that has gone away must not hold the shell
            stty.setTermios(guard.tty, &guard.modes, .now) catch {};
            const paste_off = "\x1b[?2004l";
            _ = c.write(guard.out, paste_off, paste_off.len);
        }
        _ = c.kill(c.getpid(), sig);
    }

    fn guardTerminal() void {
        for (fatal_signals) |sg| {
            if (self.getSignal(sg) != .default) continue;
            const act: c.Sigaction = .{ .handler = .{ .handler = &self.dieRestoring }, .mask = emptySet(), .flags = @intCast(c.SA.RESETHAND) };
            guard.held[sg] = c.sigaction(@fromBackingInt(@intCast(sg)), &act, null) == 0;
        }
    }

    fn unguardTerminal() void {
        for (fatal_signals) |sg| if (guard.held[sg]) {
            guard.held[sg] = false;
            var old: c.Sigaction = undefined;
            if (c.sigaction(@fromBackingInt(@intCast(sg)), null, &old) != 0) continue;
            if (old.handler.handler == &self.dieRestoring) _ = self.setSignal(sg, .default);
        };
    }

    fn tcgetpgrpFd(fd: i32) Error!i32 {
        return ok(self.tcgetpgrp(fd));
    }

    fn pollIn(fd: i32, timeout_ms: i32) bool {
        var p = [1]c.pollfd{.{ .fd = fd, .events = 1, .revents = 0 }};
        const r = c.poll(&p, 1, timeout_ms);
        if (r < 0) {
            last_errno = @intCast(c._errno().*);
            return false;
        }
        return r > 0;
    }

    fn dropPrivileges() Error!void {
        const uid = c.getuid();
        const gid = c.getgid();
        if (uid == c.geteuid() and gid == c.getegid()) return;
        _ = try ok(setresgid(gid, gid, gid));
        _ = try ok(setresuid(uid, uid, uid));
    }
};
