// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! User and group databases. A program linked with glibc asks NSS, as GNU's
//! programs do (`nss.zig`, docs/decisions/0014-name-services-through-libc.md).
//! Otherwise /etc/passwd and /etc/group are read directly, and for what they
//! do not hold the name service cache daemon, if one is running (`nscd.zig`,
//! docs/decisions/0012-accounts-from-nscd.md).
//!
//! References: passwd(5), group(5), Linux man-pages. POSIX does not specify
//! the file format, only the meaning of the fields.
//!
//! Lookup follows getpwnam(3)/getgrnam(3): the first matching line wins, and
//! malformed lines are skipped.

const std = @import("std");
const num = @import("num.zig");
const nscd = @import("nscd.zig");
const nss = @import("nss.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Passwd = struct {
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
    /// Comma-separated member list, possibly empty.
    members: []const u8,
};

/// What glibc skips before a line, a numeric field and a group member.
const blanks = " \t\r\x0b\x0c";

/// Redox keeps the databases in the redox_users format: ';' separates the
/// fields, and a passwd line has no password field (`name;uid;gid;gecos;home;shell`;
/// the passwords are in /etc/shadow). A group line is `name;x;gid;members`.
const is_redox = @import("platform.zig").is_redox;

/// Parse one passwd line in the redox_users format.
pub fn parsePasswdRedox(text: []const u8) ?Passwd {
    const line = std.mem.trimStart(u8, text, blanks);
    if (line.len == 0 or line[0] == '#') return null;
    var it = std.mem.splitScalar(u8, line, ';');
    const name = it.next() orelse return null;
    const uid = parseId(it.next() orelse return null) orelse return null;
    const gid = parseId(it.next() orelse return null) orelse return null;
    const gecos = it.next() orelse "";
    const dir = it.next() orelse "";
    const shell = it.next() orelse "";
    if (name.len == 0) return null;
    return .{ .name = name, .passwd = "x", .uid = uid, .gid = gid, .gecos = gecos, .dir = dir, .shell = shell };
}

/// Parse one group line in the redox_users format.
pub fn parseGroupRedox(text: []const u8) ?Group {
    const line = std.mem.trimStart(u8, text, blanks);
    if (line.len == 0 or line[0] == '#') return null;
    var it = std.mem.splitScalar(u8, line, ';');
    const name = it.next() orelse return null;
    const pw = it.next() orelse return null;
    const gid = parseId(it.next() orelse return null) orelse return null;
    const members = it.next() orelse "";
    if (name.len == 0) return null;
    return .{ .name = name, .passwd = pw, .gid = gid, .members = members };
}

test "the redox_users formats" {
    const u = parsePasswdRedox("user;1000;1000;User Name;/home/user;/usr/bin/ion").?;
    try std.testing.expectEqualStrings("user", u.name);
    try std.testing.expectEqual(@as(u32, 1000), u.uid);
    try std.testing.expectEqualStrings("/home/user", u.dir);
    try std.testing.expectEqualStrings("/usr/bin/ion", u.shell);
    const g = parseGroupRedox("sudo;x;1;user,root").?;
    try std.testing.expectEqualStrings("sudo", g.name);
    try std.testing.expectEqual(@as(u32, 1), g.gid);
    try std.testing.expectEqualStrings("user,root", g.members);
    try std.testing.expect(parsePasswdRedox("# c") == null);
    try std.testing.expect(parseGroupRedox("bad;x;nan;") == null);
}

/// Parse one passwd(5) line. Null for comments, blank and malformed lines. As
/// for glibc, the fields after the group id may be left out.
pub fn parsePasswd(text: []const u8) ?Passwd {
    if (comptime is_redox) return parsePasswdRedox(text);
    const line = std.mem.trimStart(u8, text, blanks);
    if (line.len == 0 or line[0] == '#') return null;
    var it = std.mem.splitScalar(u8, line, ':');
    const name = it.next() orelse return null;
    const pw = it.next() orelse return null;
    const uid = parseId(it.next() orelse return null) orelse return null;
    const gid = parseId(it.next() orelse return null) orelse return null;
    const gecos = it.next() orelse "";
    const dir = it.next() orelse "";
    const shell = it.next() orelse "";
    if (name.len == 0) return null;
    return .{ .name = name, .passwd = pw, .uid = uid, .gid = gid, .gecos = gecos, .dir = dir, .shell = shell };
}

/// Parse one group(5) line.
pub fn parseGroup(text: []const u8) ?Group {
    if (comptime is_redox) return parseGroupRedox(text);
    const line = std.mem.trimStart(u8, text, blanks);
    if (line.len == 0 or line[0] == '#') return null;
    var it = std.mem.splitScalar(u8, line, ':');
    const name = it.next() orelse return null;
    const pw = it.next() orelse return null;
    const gid = parseId(it.next() orelse return null) orelse return null;
    const members = it.next() orelse "";
    if (name.len == 0) return null;
    return .{ .name = name, .passwd = pw, .gid = gid, .members = members };
}

/// The names in a group's member list, as glibc reads it: blanks before a
/// name and empty entries are dropped.
pub const MemberIterator = struct {
    parts: std.mem.SplitIterator(u8, .scalar),

    pub fn next(it: *MemberIterator) ?[]const u8 {
        while (it.parts.next()) |part| {
            const name = std.mem.trimStart(u8, part, blanks);
            if (name.len > 0) return name;
        }
        return null;
    }
};

pub fn memberIterator(members: []const u8) MemberIterator {
    return .{ .parts = std.mem.splitScalar(u8, members, ',') };
}

fn parseId(field: []const u8) ?u32 {
    const s = std.mem.trimStart(u8, field, blanks);
    // digits, with '+' allowed: not the "-0" that parseInt would take
    if (s.len == 0 or (s[0] != '+' and !std.ascii.isDigit(s[0]))) return null;
    return num.parseInt(u32, s, 10) catch null;
}

/// In-memory copy of the two files. Entries returned by lookups borrow from
/// it and are valid until `deinit`. The iterators list the files only; the
/// lookups also ask the cache daemon, or are NSS's altogether. A Db is not for
/// use by two threads.
pub const Db = struct {
    gpa: Allocator,
    passwd_text: []u8 = &.{},
    group_text: []u8 = &.{},
    /// What the cache daemon has answered. Null: the files alone.
    remote: ?*Remote = null,

    pub const default_passwd_path = "/etc/passwd";
    pub const default_group_path = "/etc/group";
    const max_file_bytes = 64 * 1024 * 1024;

    pub const Paths = struct {
        passwd: []const u8 = default_passwd_path,
        group: []const u8 = default_group_path,
        /// Socket of the cache daemon, asked when the files have no answer;
        /// null for the files alone. It is not asked when `passwd` or
        /// `group` name other files. Must outlive the Db.
        nscd: ?[]const u8 = nscd.default_socket,
    };

    /// Read both files. A missing file is an empty database (a minimal
    /// container may have none), any other failure is returned.
    pub fn load(io: Io, gpa: Allocator, paths: Paths) !Db {
        var db: Db = .{ .gpa = gpa };
        errdefer db.deinit();
        db.passwd_text = try readOrEmpty(io, gpa, paths.passwd);
        db.group_text = try readOrEmpty(io, gpa, paths.group);
        const own_files = std.mem.eql(u8, paths.passwd, default_passwd_path) and
            std.mem.eql(u8, paths.group, default_group_path);
        if (paths.nscd) |socket| if (own_files or !std.mem.eql(u8, socket, nscd.default_socket)) {
            db.remote = try Remote.create(gpa, socket);
            // NSS has the files among its sources, and asks the daemon itself
            if (nss.nss) {
                if (own_files and std.mem.eql(u8, socket, nscd.default_socket)) db.remote.?.libc = true;
            }
        };
        return db;
    }

    /// A database over text the caller already has (tests). The text is
    /// copied.
    pub fn fromText(gpa: Allocator, passwd_text: []const u8, group_text: []const u8) !Db {
        var db: Db = .{ .gpa = gpa };
        errdefer db.deinit();
        db.passwd_text = try gpa.dupe(u8, passwd_text);
        db.group_text = try gpa.dupe(u8, group_text);
        return db;
    }

    pub fn deinit(db: *Db) void {
        if (db.remote) |remote| remote.destroy(db.gpa);
        db.gpa.free(db.passwd_text);
        db.gpa.free(db.group_text);
        db.* = undefined;
    }

    fn readOrEmpty(io: Io, gpa: Allocator, path: []const u8) ![]u8 {
        return Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(max_file_bytes)) catch |e| switch (e) {
            error.FileNotFound => return gpa.alloc(u8, 0),
            else => return e,
        };
    }

    pub fn passwdIterator(db: *const Db) PasswdIterator {
        return .{ .lines = std.mem.splitScalar(u8, db.passwd_text, '\n') };
    }

    pub fn groupIterator(db: *const Db) GroupIterator {
        return .{ .lines = std.mem.splitScalar(u8, db.group_text, '\n') };
    }

    pub fn userByName(db: *const Db, name: []const u8) ?Passwd {
        if (nss.nss) {
            if (db.remote) |remote| if (remote.libc) return remote.user(.user_by_name, name);
        }
        var it = db.passwdIterator();
        while (it.next()) |e| if (std.mem.eql(u8, e.name, name)) return e;
        const remote = db.remote orelse return null;
        return remote.user(.user_by_name, name);
    }

    pub fn userById(db: *const Db, uid: u32) ?Passwd {
        if (nss.nss) {
            if (db.remote) |remote| if (remote.libc) return remote.userNumbered(uid);
        }
        var it = db.passwdIterator();
        while (it.next()) |e| if (e.uid == uid) return e;
        const remote = db.remote orelse return null;
        var buf: [10]u8 = undefined;
        return remote.user(.user_by_id, std.fmt.bufPrint(&buf, "{d}", .{uid}) catch unreachable);
    }

    pub fn groupByName(db: *const Db, name: []const u8) ?Group {
        if (nss.nss) {
            if (db.remote) |remote| if (remote.libc) return remote.group(.group_by_name, name);
        }
        var it = db.groupIterator();
        while (it.next()) |e| if (std.mem.eql(u8, e.name, name)) return e;
        const remote = db.remote orelse return null;
        return remote.group(.group_by_name, name);
    }

    pub fn groupById(db: *const Db, gid: u32) ?Group {
        if (nss.nss) {
            if (db.remote) |remote| if (remote.libc) return remote.groupNumbered(gid);
        }
        var it = db.groupIterator();
        while (it.next()) |e| if (e.gid == gid) return e;
        const remote = db.remote orelse return null;
        var buf: [10]u8 = undefined;
        return remote.group(.group_by_id, std.fmt.bufPrint(&buf, "{d}", .{gid}) catch unreachable);
    }

    /// Group ids `user` belongs to, as getgrouplist(3) returns them: `primary`
    /// first, then every group whose member list names the user, in file
    /// order, then those only the cache daemon knows, without repeats. Caller
    /// frees the result with the Db's allocator.
    pub fn groupsOf(db: *const Db, user: []const u8, primary: u32) Allocator.Error![]u32 {
        if (nss.nss) {
            if (db.remote) |remote| if (remote.libc) return nss.groupsOf(db.gpa, user, primary);
        }
        var out: std.ArrayList(u32) = .empty;
        errdefer out.deinit(db.gpa);
        try out.append(db.gpa, primary);
        var it = db.groupIterator();
        while (it.next()) |g| {
            var members = memberIterator(g.members);
            while (members.next()) |m| {
                if (std.mem.eql(u8, m, user)) {
                    if (std.mem.indexOfScalar(u32, out.items, g.gid) == null) try out.append(db.gpa, g.gid);
                    break;
                }
            }
        }
        if (db.remote) |remote| {
            var arena: std.heap.ArenaAllocator = .init(db.gpa);
            defer arena.deinit();
            if (try nscd.groupsOf(arena.allocator(), remote.socket, user)) |ids| {
                // a set: the daemon may list very many
                var seen: std.AutoHashMapUnmanaged(u32, void) = .empty;
                for (out.items) |id| try seen.put(arena.allocator(), id, {});
                for (ids) |id| {
                    if (!(try seen.getOrPut(arena.allocator(), id)).found_existing) try out.append(db.gpa, id);
                }
            }
        }
        return out.toOwnedSlice(db.gpa);
    }
};

/// Answers of the cache daemon, kept so that entries stay valid as long as
/// the Db and each key is asked once (`chown -Rv` names the same owner over
/// and over).
const Remote = struct {
    arena: std.heap.ArenaAllocator,
    socket: []const u8,
    /// Ask libc's NSS instead of the daemon.
    libc: bool = false,
    users: std.StringHashMapUnmanaged(?Passwd) = .empty,
    groups: std.StringHashMapUnmanaged(?Group) = .empty,

    fn create(gpa: Allocator, socket: []const u8) Allocator.Error!*Remote {
        const remote = try gpa.create(Remote);
        remote.* = .{ .arena = .init(gpa), .socket = socket };
        return remote;
    }

    fn destroy(remote: *Remote, gpa: Allocator) void {
        remote.arena.deinit();
        gpa.destroy(remote);
    }

    fn userNumbered(remote: *Remote, uid: u32) ?Passwd {
        var buf: [10]u8 = undefined;
        return remote.user(.user_by_id, std.fmt.bufPrint(&buf, "{d}", .{uid}) catch unreachable);
    }

    fn groupNumbered(remote: *Remote, gid: u32) ?Group {
        var buf: [10]u8 = undefined;
        return remote.group(.group_by_id, std.fmt.bufPrint(&buf, "{d}", .{gid}) catch unreachable);
    }

    /// The same question to NSS.
    fn askLibc(a: Allocator, comptime Entry: type, request: nscd.Request, key: []const u8) Allocator.Error!?Entry {
        if (Entry == Passwd) {
            if (request == .user_by_name) return nss.userByName(a, key);
            return nss.userById(a, std.fmt.parseInt(u32, key, 10) catch return null);
        }
        if (request == .group_by_name) return nss.groupByName(a, key);
        return nss.groupById(a, std.fmt.parseInt(u32, key, 10) catch return null);
    }

    // A lookup has no error to give: out of memory reads as unknown, and the
    // caller then shows the number.

    fn user(remote: *Remote, request: nscd.Request, key: []const u8) ?Passwd {
        return remote.cached(Passwd, &remote.users, request, key, nscd.user);
    }

    fn group(remote: *Remote, request: nscd.Request, key: []const u8) ?Group {
        return remote.cached(Group, &remote.groups, request, key, nscd.group);
    }

    fn cached(
        remote: *Remote,
        comptime Entry: type,
        map: *std.StringHashMapUnmanaged(?Entry),
        request: nscd.Request,
        key: []const u8,
        comptime ask: anytype,
    ) ?Entry {
        // The request number keeps a name apart from an id spelled the same.
        // A key too long for the buffer is too long for the daemon.
        var buf: [1100]u8 = undefined;
        const id = std.fmt.bufPrint(&buf, "{d}:{s}", .{ @backingInt(request), key }) catch return null;
        if (map.get(id)) |answer| return answer;
        const arena = remote.arena.allocator();
        var answer: ?Entry = null;
        var asked = false;
        if (nss.nss) {
            if (remote.libc) {
                answer = askLibc(arena, Entry, request, key) catch return null;
                asked = true;
            }
        }
        if (!asked) {
            const found = ask(arena, remote.socket, request, key) catch return null;
            if (found) |f| answer = convert(Entry, f);
        }
        const kept = arena.dupe(u8, id) catch return answer;
        map.put(arena, kept, answer) catch {};
        return answer;
    }

    /// The daemon's records have the fields of ours.
    fn convert(comptime Entry: type, from: anytype) Entry {
        var to: Entry = undefined;
        inline for (@typeInfo(Entry).@"struct".field_names) |name| @field(to, name) = @field(from, name);
        return to;
    }
};

pub const PasswdIterator = struct {
    lines: std.mem.SplitIterator(u8, .scalar),

    pub fn next(it: *PasswdIterator) ?Passwd {
        while (it.lines.next()) |line| if (parsePasswd(line)) |e| return e;
        return null;
    }
};

pub const GroupIterator = struct {
    lines: std.mem.SplitIterator(u8, .scalar),

    pub fn next(it: *GroupIterator) ?Group {
        while (it.lines.next()) |line| if (parseGroup(line)) |e| return e;
        return null;
    }
};

const test_passwd =
    \\# comment
    \\root:x:0:0:root:/root:/bin/bash
    \\bad line
    \\alice:x:1000:1000:Alice,,,:/home/alice:/bin/zsh
    \\alice2:x:1000:1001::/home/a2:/bin/sh
    \\nameless::5:5::/:/bin/false
    \\
;
const test_group =
    \\root:x:0:
    \\staff:x:50:alice,bob
    \\alice:x:1000:
    \\
;

test "lookups return the first match and skip bad lines" {
    var db = try Db.fromText(std.testing.allocator, test_passwd, test_group);
    defer db.deinit();
    try std.testing.expectEqual(@as(u32, 1000), db.userByName("alice").?.uid);
    try std.testing.expectEqualStrings("alice", db.userById(1000).?.name); // not alice2
    try std.testing.expectEqualStrings("/bin/zsh", db.userByName("alice").?.shell);
    try std.testing.expect(db.userByName("nobody") == null);
    try std.testing.expect(db.userByName("bad line") == null);
    try std.testing.expectEqual(@as(u32, 5), db.userByName("nameless").?.uid);
    try std.testing.expectEqualStrings("alice,bob", db.groupByName("staff").?.members);
    try std.testing.expectEqualStrings("alice", db.groupById(1000).?.name);
    try std.testing.expect(db.groupById(7) == null);
}

test "parsePasswd rejects non-numeric ids and short lines" {
    try std.testing.expect(parsePasswd("a:x:z:1:g:/:/bin/sh") == null);
    try std.testing.expect(parsePasswd("a:x:1") == null);
    try std.testing.expect(parsePasswd("a:x:1:") == null);
    for ([_][]const u8{ "0_0", "-0", "-1", "", "1 ", "4294967296" }) |id| {
        var buf: [64]u8 = undefined;
        try std.testing.expect(parsePasswd(try std.fmt.bufPrint(&buf, "a:x:{s}:1:::", .{id})) == null);
        try std.testing.expect(parseGroup(try std.fmt.bufPrint(&buf, "a:x:{s}:", .{id})) == null);
    }
}

test "lines are read as glibc reads them" {
    const short = parsePasswd("  short:x: +55:55").?;
    try std.testing.expectEqualStrings("short", short.name);
    try std.testing.expectEqual(@as(u32, 55), short.uid);
    try std.testing.expectEqualStrings("", short.shell);
    var members = memberIterator(parseGroup("\tg:x:70: a,,b , c").?.members);
    try std.testing.expectEqualStrings("a", members.next().?);
    try std.testing.expectEqualStrings("b ", members.next().?);
    try std.testing.expectEqualStrings("c", members.next().?);
    try std.testing.expect(members.next() == null);
    try std.testing.expect(parsePasswd(":x:1:1:g:/:/bin/sh") == null);
}

test "groupsOf lists the primary group first, then memberships in file order" {
    var db = try Db.fromText(std.testing.allocator, test_passwd, test_group);
    defer db.deinit();
    const g = try db.groupsOf("alice", 1000);
    defer std.testing.allocator.free(g);
    try std.testing.expectEqualSlices(u32, &.{ 1000, 50 }, g);
    const none = try db.groupsOf("nobody", 65534);
    defer std.testing.allocator.free(none);
    try std.testing.expectEqualSlices(u32, &.{65534}, none);
}
