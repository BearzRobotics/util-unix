// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! Client of the name service cache daemon socket, which nscd, nsncd and
//! unscd serve. It gives accounts that are not in /etc/passwd and /etc/group
//! (LDAP and the like) to a program that does not load NSS modules
//! (docs/decisions/0012-accounts-from-nscd.md).
//!
//! The messages were confirmed against the system's getent and id, with a
//! stand-in server on the socket. Integers are in the byte order of the host:
//!
//!     request   version=2, type, key length with its NUL; key
//!     passwd    version, found, len(name), len(passwd), uid, gid,
//!               len(gecos), len(dir), len(shell); the strings
//!     group     version, found, len(name), len(passwd), gid, members;
//!               a length per member; the strings
//!     groups    version, found, count; the group ids
//!
//! Every length counts a final NUL. A daemon that is absent, slow or talking
//! nonsense is the same as one that knows nothing.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

pub const default_socket = "/var/run/nscd/socket";

pub const Request = enum(i32) {
    user_by_name = 0,
    user_by_id = 1,
    group_by_name = 2,
    group_by_id = 3,
    groups_of_user = 15,
};

pub const User = struct {
    name: []const u8,
    passwd: []const u8,
    uid: u32,
    gid: u32,
    gecos: []const u8,
    dir: []const u8,
    shell: []const u8,
};

pub const Group = struct {
    name: []const u8,
    passwd: []const u8,
    gid: u32,
    /// Comma-separated, as in group(5).
    members: []const u8,
};

const protocol_version = 2;
/// The daemon refuses longer keys.
const max_key = 1024;
/// Bounds on what a reply may make us allocate.
const max_string = 1 << 20;
const max_count = 1 << 18;
const max_group_bytes = 16 << 20;
const timeout_seconds = 5;

/// The user the daemon knows by `key` (a name, or an id in decimal for
/// `.user_by_id`). The strings are allocated in `arena`.
pub fn user(arena: Allocator, socket: []const u8, request: Request, key: []const u8) Allocator.Error!?User {
    if (builtin.os.tag != .linux) return null;
    var conn = Connection.open(socket, request, key) orelse return null;
    defer conn.close();
    const head = conn.ints(9) orelse return null;
    if (head[0] != protocol_version or head[1] != 1) return null;
    var out: User = undefined;
    out.uid = @bitCast(head[4]);
    out.gid = @bitCast(head[5]);
    out.name = try conn.string(arena, head[2]) orelse return null;
    out.passwd = try conn.string(arena, head[3]) orelse return null;
    out.gecos = try conn.string(arena, head[6]) orelse return null;
    out.dir = try conn.string(arena, head[7]) orelse return null;
    out.shell = try conn.string(arena, head[8]) orelse return null;
    return if (out.name.len == 0) null else out;
}

/// As `user`, for `.group_by_name` and `.group_by_id`.
pub fn group(arena: Allocator, socket: []const u8, request: Request, key: []const u8) Allocator.Error!?Group {
    if (builtin.os.tag != .linux) return null;
    var conn = Connection.open(socket, request, key) orelse return null;
    defer conn.close();
    const head = conn.ints(6) orelse return null;
    if (head[0] != protocol_version or head[1] != 1) return null;
    if (head[5] < 0 or head[5] > max_count) return null;
    const lengths = try arena.alloc(i32, @intCast(head[5]));
    if (!conn.read(std.mem.sliceAsBytes(lengths))) return null;
    var out: Group = undefined;
    out.gid = @bitCast(head[4]);
    out.name = try conn.string(arena, head[2]) orelse return null;
    out.passwd = try conn.string(arena, head[3]) orelse return null;
    var members: std.ArrayList(u8) = .empty;
    for (lengths) |len| {
        const member = try conn.string(arena, len) orelse return null;
        if (members.items.len + member.len > max_group_bytes) return null;
        if (members.items.len > 0) try members.append(arena, ',');
        try members.appendSlice(arena, member);
    }
    out.members = members.items;
    return if (out.name.len == 0) null else out;
}

/// The ids of the groups that list `name` as a member, or null when the
/// daemon gives none.
pub fn groupsOf(arena: Allocator, socket: []const u8, name: []const u8) Allocator.Error!?[]const u32 {
    if (builtin.os.tag != .linux) return null;
    var conn = Connection.open(socket, .groups_of_user, name) orelse return null;
    defer conn.close();
    const head = conn.ints(3) orelse return null;
    if (head[0] != protocol_version or head[1] != 1) return null;
    if (head[2] < 0 or head[2] > max_count) return null;
    const ids = try arena.alloc(u32, @intCast(head[2]));
    if (!conn.read(std.mem.sliceAsBytes(ids))) return null;
    return ids;
}

const Connection = struct {
    fd: i32,

    fn open(socket: []const u8, request: Request, key: []const u8) ?Connection {
        if (builtin.os.tag != .linux) return null;
        if (key.len >= max_key or std.mem.indexOfScalar(u8, key, 0) != null) return null;
        var address: linux.sockaddr.un = .{ .path = @splat(0) };
        if (socket.len >= address.path.len) return null;
        @memcpy(address.path[0..socket.len], socket);

        const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        if (linux.errno(rc) != .SUCCESS) return null;
        var conn: Connection = .{ .fd = @intCast(rc) };
        const limit: linux.timeval = .{ .sec = timeout_seconds, .usec = 0 };
        for ([_]u32{ linux.SO.RCVTIMEO, linux.SO.SNDTIMEO }) |option| {
            _ = linux.setsockopt(conn.fd, linux.SOL.SOCKET, option, std.mem.asBytes(&limit), @sizeOf(linux.timeval));
        }

        var message: [12 + max_key]u8 = undefined;
        const head = [3]i32{ protocol_version, @backingInt(request), @intCast(key.len + 1) };
        @memcpy(message[0..12], std.mem.asBytes(&head));
        @memcpy(message[12..][0..key.len], key);
        message[12 + key.len] = 0;

        if (linux.errno(linux.connect(conn.fd, &address, @sizeOf(linux.sockaddr.un))) != .SUCCESS or
            !conn.send(message[0 .. 13 + key.len]))
        {
            conn.close();
            return null;
        }
        return conn;
    }

    fn close(conn: *Connection) void {
        _ = linux.close(conn.fd);
    }

    fn send(conn: Connection, bytes: []const u8) bool {
        var done: usize = 0;
        while (done < bytes.len) {
            // no SIGPIPE if the daemon has gone
            const rc = linux.sendto(conn.fd, bytes[done..].ptr, bytes.len - done, linux.MSG.NOSIGNAL, null, 0);
            switch (linux.errno(rc)) {
                .SUCCESS => done += rc,
                .INTR => {},
                else => return false,
            }
        }
        return true;
    }

    /// Fill `buf`, or fail.
    fn read(conn: Connection, buf: []u8) bool {
        var done: usize = 0;
        while (done < buf.len) {
            const rc = linux.read(conn.fd, buf[done..].ptr, buf.len - done);
            switch (linux.errno(rc)) {
                .SUCCESS => if (rc == 0) return false else {
                    done += rc;
                },
                .INTR => {},
                else => return false,
            }
        }
        return true;
    }

    fn ints(conn: Connection, comptime n: usize) ?[n]i32 {
        var out: [n]i32 = undefined;
        return if (conn.read(std.mem.asBytes(&out))) out else null;
    }

    /// A string of `len` bytes, the last of them its only NUL.
    fn string(conn: Connection, arena: Allocator, len: i32) Allocator.Error!?[]const u8 {
        if (len < 1 or len > max_string) return null;
        const buf = try arena.alloc(u8, @intCast(len));
        if (!conn.read(buf)) return null;
        const end = buf.len - 1;
        if (std.mem.indexOfScalar(u8, buf, 0) != end) return null;
        return buf[0..end];
    }
};

/// A server for the tests: answers one connection with `reply`.
const TestServer = struct {
    fd: i32,
    tmp: std.testing.TmpDir,
    path_buf: [100]u8 = undefined,
    path: []const u8 = "",
    thread: std.Thread = undefined,
    asked: [64]u8 = undefined,
    asked_len: usize = 0,

    fn start(server: *TestServer, reply: []const u8) !void {
        server.tmp = std.testing.tmpDir(.{});
        // the relative name keeps the address short enough for sockaddr_un
        server.path = try std.fmt.bufPrint(&server.path_buf, ".zig-cache/tmp/{s}/s", .{server.tmp.sub_path});
        var address: linux.sockaddr.un = .{ .path = @splat(0) };
        @memcpy(address.path[0..server.path.len], server.path);
        const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
        server.fd = @intCast(rc);
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.bind(server.fd, @ptrCast(&address), @sizeOf(linux.sockaddr.un))));
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.listen(server.fd, 1)));
        server.thread = try std.Thread.spawn(.{}, serve, .{ server, reply });
    }

    fn serve(server: *TestServer, reply: []const u8) void {
        const rc = linux.accept4(server.fd, null, null, linux.SOCK.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return;
        var conn: Connection = .{ .fd = @intCast(rc) };
        defer conn.close();
        const got = linux.read(conn.fd, &server.asked, server.asked.len);
        if (linux.errno(got) == .SUCCESS) server.asked_len = got;
        _ = conn.send(reply);
    }

    fn stop(server: *TestServer) void {
        server.thread.join();
        _ = linux.close(server.fd);
        server.tmp.cleanup();
    }
};

fn testInts(comptime n: usize, values: [n]i32) [n * 4]u8 {
    return @bitCast(values);
}

test "a user, a group and a group list are read from their replies" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    {
        var server: TestServer = undefined;
        try server.start(&(testInts(9, .{ 2, 1, 4, 2, 70001, 70002, 1, 3, 4 }) ++ "ann\x00x\x00\x00/a\x00/sh\x00".*));
        defer server.stop();
        const u = (try user(arena, server.path, .user_by_name, "ann")).?;
        try std.testing.expectEqualStrings("ann", u.name);
        try std.testing.expectEqual(@as(u32, 70001), u.uid);
        try std.testing.expectEqual(@as(u32, 70002), u.gid);
        try std.testing.expectEqualStrings("", u.gecos);
        try std.testing.expectEqualStrings("/a", u.dir);
        try std.testing.expectEqualStrings("/sh", u.shell);
        try std.testing.expectEqualSlices(u8, &(testInts(3, .{ 2, 0, 4 }) ++ "ann\x00".*), server.asked[0..server.asked_len]);
    }
    {
        var server: TestServer = undefined;
        try server.start(&(testInts(8, .{ 2, 1, 2, 1, 9, 2, 4, 3 }) ++ "g\x00\x00ann\x00bo\x00".*));
        defer server.stop();
        const g = (try group(arena, server.path, .group_by_id, "9")).?;
        try std.testing.expectEqualStrings("g", g.name);
        try std.testing.expectEqual(@as(u32, 9), g.gid);
        try std.testing.expectEqualStrings("ann,bo", g.members);
    }
    {
        var server: TestServer = undefined;
        try server.start(&testInts(5, .{ 2, 1, 2, 7, 8 }));
        defer server.stop();
        try std.testing.expectEqualSlices(u32, &.{ 7, 8 }, (try groupsOf(arena, server.path, "ann")).?);
    }
}

test "a reply that is short, absurd or says no gives nothing" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const replies = [_][]const u8{
        "",
        "\x02",
        &testInts(9, .{ 2, 0, 0, 0, 0, 0, 0, 0, 0 }), // not found
        &testInts(9, .{ 2, -1, 0, 0, 0, 0, 0, 0, 0 }), // service off
        &testInts(9, .{ 1, 1, 1, 1, 0, 0, 1, 1, 1 }), // other version
        &testInts(9, .{ 2, 1, -5, 1, 0, 0, 1, 1, 1 }),
        &testInts(9, .{ 2, 1, std.math.maxInt(i32), 1, 0, 0, 1, 1, 1 }),
        &(testInts(9, .{ 2, 1, 4, 1, 0, 0, 1, 1, 1 }) ++ "ab".*), // cut off
        &(testInts(9, .{ 2, 1, 4, 1, 0, 0, 1, 1, 1 }) ++ "a\x00b\x00\x00\x00\x00\x00".*),
    };
    for (replies) |reply| {
        var server: TestServer = undefined;
        try server.start(reply);
        defer server.stop();
        try std.testing.expect(try user(arena, server.path, .user_by_name, "ann") == null);
    }
    try std.testing.expect(try user(arena, "/nonexistent/socket", .user_by_name, "ann") == null);
}
