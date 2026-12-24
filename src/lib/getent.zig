// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! getent: look up entries in the system's administrative databases.
//!
//! References:
//!   - getent(1), Linux man-pages; glibc manual, "NSS Configuration File" and
//!     "Looking up services/protocols/networks" (the file formats).
//!   - passwd(5), group(5), shadow(5), gshadow(5), hosts(5), networks(5),
//!     protocols(5), services(5), rpc(5), ethers(5), aliases(5), Linux man-pages.
//!   - glibc 2.43 `getent`, run on the development machine, as the behavioural
//!     reference for output formats, key forms and exit codes. POSIX does not
//!     specify getent.
//!
//! Where the entries come from (decision 0014): a program linked with glibc
//! asks NSS, which follows /etc/nsswitch.conf as GNU getent does; one linked
//! with musl asks libc for host names and reads the /etc files for the rest;
//! one without libc reads the files, and asks the cache daemon for accounts
//! (decision 0012). docs/compatibility/getent.md lists what differs.

const std = @import("std");
const num = @import("num.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const userdb = @import("userdb.zig");
const nscd = @import("nscd.zig");
const nss = @import("nss.zig");
const netaddr = @import("netaddr.zig");
const json = @import("json.zig");

pub const Database = enum {
    passwd,
    group,
    shadow,
    gshadow,
    hosts,
    ahosts,
    ahostsv4,
    ahostsv6,
    networks,
    protocols,
    services,
    rpc,
    ethers,
    aliases,
    initgroups,
    netgroup,

    pub fn parse(name: []const u8) ?Database {
        return std.meta.stringToEnum(Database, name);
    }

    pub fn defaultPath(db: Database) ?[]const u8 {
        return switch (db) {
            .passwd => "/etc/passwd",
            .group, .initgroups => "/etc/group",
            .shadow => "/etc/shadow",
            .gshadow => "/etc/gshadow",
            .hosts, .ahosts, .ahostsv4, .ahostsv6 => "/etc/hosts",
            .networks => "/etc/networks",
            .protocols => "/etc/protocols",
            .services => "/etc/services",
            .rpc => "/etc/rpc",
            .ethers => "/etc/ethers",
            .aliases => "/etc/aliases",
            .netgroup => null,
        };
    }
};

/// Every database name, in the order glibc lists them.
pub const database_names = [_][]const u8{
    "ahosts",   "ahostsv4",   "ahostsv6", "aliases",  "ethers", "group",     "gshadow",
    "hosts",    "initgroups", "netgroup", "networks", "passwd", "protocols", "rpc",
    "services", "shadow",
};

pub const Outcome = enum {
    found,
    /// A key matched nothing (getent exit status 2).
    not_found,
    /// No key given and the database cannot be listed (exit status 3).
    enumeration_unsupported,
};

pub const Options = struct {
    /// Replace the default path of the file backing the database (tests).
    path: ?[]const u8 = null,
    /// Directory that relative `path`s are resolved against; null is cwd.
    dir: ?Io.Dir = null,
    /// Socket of the cache daemon, asked for a passwd, group or initgroups
    /// key; null for the files alone. Not asked when `path` is set.
    nscd: ?[]const u8 = nscd.default_socket,
    /// Read the files even where libc could be asked (-s files without NSS).
    files_only: bool = false,
    /// ahosts*: leave out families the host has no address in (not -A).
    addrconfig: bool = true,
    /// ahosts*: internationalized names (not -i).
    idn: bool = true,
    /// One JSON object per entry, one per line, with the database's fields as
    /// keys (decision 0007), instead of the text line.
    json: bool = false,
};

pub const Error = error{ OutOfMemory, WriteFailed } || Io.Dir.ReadFileAllocError;

const max_file_bytes = 64 * 1024 * 1024;

/// Look `key` up in `db` and write each matching entry to `w`. With a null
/// key, list every entry. A file that is missing, or that we may not read
/// (shadow files as an ordinary user), counts as an empty database, as it does
/// for glibc's files backend.
///
/// With `opts.json` each entry is an object on one line. Keys by database:
/// passwd name, password, uid, gid, gecos, dir, shell; group name, password,
/// gid, members; shadow name, password, last_change, min, max, warn, inactive,
/// expire, flag (numbers, null when empty); gshadow name, password, admins,
/// members; hosts address, name, aliases; ahosts* address, name, types;
/// services name, port, protocol, aliases; protocols and rpc name, number,
/// aliases; networks name, address, aliases; ethers address, name; aliases
/// name, members; initgroups user, gids.
pub fn query(io: Io, gpa: Allocator, db: Database, key: ?[]const u8, opts: Options, w: *Io.Writer) Error!Outcome {
    // the system's own databases are asked of libc where it can answer
    var libc = false;
    if (nss.resolver) {
        libc = nss.nss and opts.path == null and opts.dir == null and !opts.files_only;
    }
    if (db == .netgroup) {
        const k = key orelse return .enumeration_unsupported;
        if (nss.nss) {
            if (libc) return netgroups(gpa, &.{k}, opts.json, w);
        }
        return .not_found;
    }
    if (key == null and (db == .initgroups or db == .ethers)) return .enumeration_unsupported;

    // AI_ADDRCONFIG as glibc applies it, for the lookups done here: what
    // libc is asked, it filters itself.
    var asked: View = .{ .db = db };
    if (!libc and key != null and opts.addrconfig and opts.path == null) {
        asked = narrowed(db, try configured(gpa)) orelse return .not_found;
    }

    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    var text: []const u8 = "";
    // what the lines are searched for: libc has already chosen them
    var search = key;
    if (libc) {
        if (nss.resolver) {
            const arena = arena_state.allocator();
            if (db == .initgroups) return initgroupsNss(arena, key.?, w, opts.json);
            if (key) |k| switch (db) {
                .ahosts, .ahostsv4, .ahostsv6 => return ahostsNss(arena, db, k, opts, w),
                else => {},
            };
            text = try nss.lines(arena, db, key);
            search = null;
        }
    } else text = try readFile(io, arena_state.allocator(), opts.dir orelse Io.Dir.cwd(), opts.path orelse db.defaultPath().?);

    const j = opts.json;
    var any = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    switch (db) {
        .passwd => while (lines.next()) |line| {
            const e = userdb.parsePasswd(line) orelse continue;
            if (search) |k| {
                if (!keyNames(k, e.uid, e.name)) continue;
            }
            try writeUser(w, e, j);
            any = true;
            if (search != null) break;
        },
        .group => while (lines.next()) |line| {
            const e = userdb.parseGroup(line) orelse continue;
            if (search) |k| {
                if (!keyNames(k, e.gid, e.name)) continue;
            }
            try writeGroup(w, e, j);
            any = true;
            if (search != null) break;
        },
        .shadow => while (lines.next()) |line| {
            if (line.len == 0 or line[0] == '#') continue;
            var f = std.mem.splitScalar(u8, line, ':');
            const name = f.next().?;
            if (search) |k| if (!std.mem.eql(u8, name, k)) continue;
            if (j) {
                try w.writeAll("{\"name\":");
                try json.writeString(w, name);
                try w.writeAll(",\"password\":");
                try json.writeString(w, f.next() orelse "");
            } else try w.print("{s}:{s}", .{ name, f.next() orelse "" });
            // lstchg, min, max, warn, inact, expire, flag: numbers or empty.
            const shadow_keys = [_][]const u8{ "last_change", "min", "max", "warn", "inactive", "expire", "flag" };
            for (shadow_keys) |field_key| {
                const field = f.next() orelse "";
                const n = num.parseInt(i64, field, 10) catch null;
                if (j) {
                    try w.print(",\"{s}\":", .{field_key});
                    if (n) |v| try w.print("{d}", .{v}) else try w.writeAll("null");
                } else if (n) |v| try w.print(":{d}", .{v}) else try w.writeAll(":");
            }
            try w.writeAll(if (j) "}\n" else "\n");
            any = true;
            if (search != null) break;
        },
        .gshadow => while (lines.next()) |line| {
            if (line.len == 0 or line[0] == '#') continue;
            var f = std.mem.splitScalar(u8, line, ':');
            const name = f.next().?;
            if (search) |k| if (!std.mem.eql(u8, name, k)) continue;
            const password = f.next() orelse "";
            const admins = f.next() orelse "";
            const members = f.next() orelse "";
            if (j) {
                try w.writeAll("{\"name\":");
                try json.writeString(w, name);
                try w.writeAll(",\"password\":");
                try json.writeString(w, password);
                try w.writeAll(",\"admins\":");
                try writeCommaList(w, admins);
                try w.writeAll(",\"members\":");
                try writeCommaList(w, members);
                try w.writeAll("}\n");
            } else try w.print("{s}:{s}:{s}:{s}\n", .{ name, password, admins, members });
            any = true;
            if (search != null) break;
        },
        .services => any = try services(&lines, search, w, j),
        .protocols => any = try numbered(&lines, search, w, .protocols, j),
        .rpc => any = try numbered(&lines, search, w, .rpc, j),
        .networks => any = try networks(&lines, search, w, j),
        .hosts => any = if (numericName(search)) |a| try numericHost(a, search.?, w, j) else try hosts(&lines, search, w, j),
        // Without a key glibc lists the hosts file like `hosts` does.
        .ahosts, .ahostsv4, .ahostsv6 => any = if (search) |k| try addrinfo(io, &lines, k, asked, w, j) else try hosts(&lines, null, w, j),
        .ethers => any = try ethers(&lines, search, w, j),
        .aliases => any = try aliases(io, gpa, opts.dir orelse Io.Dir.cwd(), !libc, &lines, search, w, j),
        .initgroups => any = try initgroups(gpa, text, key.?, daemonSocket(opts), w, j),
        .netgroup => unreachable,
    }
    // Without NSS (musl) the hosts file is read first, as `files dns` has
    // it, and libc's resolver is asked for what the file does not hold.
    if (nss.resolver) {
        if (!nss.nss and !any and isHosts(db) and opts.path == null and !opts.files_only) if (key) |k| if (db != .hosts or !oddNumber(k)) {
            const arena = arena_state.allocator();
            if (db != .hosts) return ahostsNss(arena, asked.db, k, opts, w);
            var found = std.mem.splitScalar(u8, try nss.lines(arena, db, key), '\n');
            any = try hosts(&found, null, w, j);
        };
    }
    if (!any) if (search) |k| if (daemonSocket(opts)) |socket| {
        any = try fromDaemon(gpa, socket, db, k, w, j);
    };
    // Listing a database succeeds however little there is to list, as GNU.
    return if (any or key == null) .found else .not_found;
}

fn isHosts(db: Database) bool {
    return switch (db) {
        .hosts, .ahosts, .ahostsv4, .ahostsv6 => true,
        else => false,
    };
}

/// "0x7f.1" and the like: to `getent hosts` a name, which musl's resolver
/// would read as an address.
fn oddNumber(key: []const u8) bool {
    return inetAton(key) != null and Address.parse(key) == null;
}

/// Which families the host has an address in, the loopback not counted.
const Families = struct { v4: bool = false, v6: bool = false };

fn configured(gpa: Allocator) Allocator.Error!Families {
    const all = netaddr.list(gpa) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        // cannot tell: leave nothing out
        else => return .{ .v4 = true, .v6 = true },
    };
    defer gpa.free(all);
    var has: Families = .{};
    for (all) |a| if (!a.loopback()) switch (a.family) {
        .ipv4 => has.v4 = true,
        .ipv6 => has.v6 = true,
    };
    return has;
}

/// How an ahosts lookup is to be answered: as `db`, leaving out IPv4.
const View = struct { db: Database, v6_only: bool = false };

/// The view of `db` on a host with those families; null when nothing can be
/// answered. `ahosts` keeps to the one family there is, and leaves nothing out
/// when there is none.
fn narrowed(db: Database, has: Families) ?View {
    return switch (db) {
        .ahostsv4 => if (has.v4) .{ .db = db } else null,
        .ahostsv6 => if (has.v6) .{ .db = db } else null,
        .ahosts => if (has.v4 == has.v6) .{ .db = db } else if (has.v4) .{ .db = .ahostsv4 } else .{ .db = db, .v6_only = true },
        else => .{ .db = db },
    };
}

test "ahosts keeps to the families the host has" {
    const both: Families = .{ .v4 = true, .v6 = true };
    try testing.expectEqual(View{ .db = .ahosts }, narrowed(.ahosts, both).?);
    try testing.expectEqual(View{ .db = .ahosts }, narrowed(.ahosts, .{}).?);
    try testing.expectEqual(View{ .db = .ahostsv4 }, narrowed(.ahosts, .{ .v4 = true }).?);
    try testing.expectEqual(View{ .db = .ahosts, .v6_only = true }, narrowed(.ahosts, .{ .v6 = true }).?);
    try testing.expect(narrowed(.ahostsv6, .{ .v4 = true }) == null);
    try testing.expect(narrowed(.ahostsv4, .{}) == null);
}

/// -s SERVICE for `database`, where libc takes one (glibc).
pub const configurable = nss.nss;

/// Have libc use only `service` for `database`. False when it refuses.
pub fn configureService(gpa: Allocator, database: []const u8, service: []const u8) Allocator.Error!bool {
    if (!configurable) return false;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    return nss.configureService(arena.allocator(), database, service);
}

/// `getent netgroup`, which unlike the others takes all the keys at once: a
/// group to list, or a group, host, user and domain to test.
pub fn netgroups(gpa: Allocator, keys: []const []const u8, j: bool, w: *Io.Writer) Error!Outcome {
    if (keys.len == 0) return .enumeration_unsupported;
    if (!nss.nss) return .not_found;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // with four keys it is a test of membership, whatever the group holds
    var members: []const nss.Triple = &.{};
    if (keys.len != 4) members = try nss.netgroup(a, keys[0]) orelse return .not_found;
    if (keys.len == 1) {
        if (j) {
            try w.writeAll("{\"name\":");
            try json.writeString(w, keys[0]);
            try w.writeAll(",\"members\":[");
            for (members, 0..) |m, i| {
                if (i > 0) try w.writeByte(',');
                try w.writeAll("{\"host\":");
                try json.writeString(w, m.host);
                try w.writeAll(",\"user\":");
                try json.writeString(w, m.user);
                try w.writeAll(",\"domain\":");
                try json.writeString(w, m.domain);
                try w.writeByte('}');
            }
            try w.writeAll("]}\n");
        } else {
            try w.print("{s:<21}", .{keys[0]});
            for (members) |m| try w.print(" ({s},{s},{s})", .{ if (m.host.len > 0) m.host else " ", m.user, m.domain });
            try w.writeByte('\n');
        }
    } else if (keys.len == 4) {
        const in = try nss.inNetgroup(a, keys[0], keys[1], keys[2], keys[3]);
        if (j) {
            try w.writeAll("{\"name\":");
            try json.writeString(w, keys[0]);
            try w.print(",\"member\":{}}}\n", .{in});
        } else try w.print("{s:<21} ({s},{s},{s}) = {d}\n", .{ keys[0], keys[1], keys[2], keys[3], @intFromBool(in) });
    }
    return .found;
}

/// initgroups as GNU: getgrouplist(3) with a primary group that is not shown.
fn initgroupsNss(a: Allocator, user: []const u8, w: *Io.Writer, j: bool) Error!Outcome {
    const none = std.math.maxInt(u32);
    const ids = try nss.groupsOf(a, user, none);
    if (j) {
        try w.writeAll("{\"user\":");
        try json.writeString(w, user);
        try w.writeAll(",\"gids\":[");
    } else try w.print("{s:<21}", .{user});
    var n: usize = 0;
    for (ids) |id| if (id != none) try writeGid(w, j, &n, id);
    try w.writeAll(if (j) "]}\n" else "\n");
    return .found;
}

/// ahosts, ahostsv4 and ahostsv6 by getaddrinfo(3), as GNU asks it.
fn ahostsNss(a: Allocator, db: Database, key: []const u8, opts: Options, w: *Io.Writer) Error!Outcome {
    const answer = try nss.addresses(a, key, .{
        .family = switch (db) {
            .ahostsv4 => .v4,
            .ahostsv6 => .v6,
            else => .any,
        },
        .v4mapped = db == .ahostsv6,
        .addrconfig = opts.addrconfig,
        .idn = opts.idn,
        .numeric_scope = true,
    });
    const list = switch (answer) {
        .found => |list| list,
        .failed => return .not_found,
    };
    var i: usize = 0;
    while (i < list.len) {
        const address = list[i].address;
        // on the first line only, as glibc gives it (musl repeats it)
        const name = if (i == 0) list[i].canonical orelse "" else "";
        if (opts.json) {
            try w.writeAll("{\"address\":");
            try json.writeString(w, address);
            try w.writeAll(",\"name\":");
            try json.writeString(w, name);
            try w.writeAll(",\"types\":[");
            var first = true;
            while (i < list.len and std.mem.eql(u8, list[i].address, address)) : (i += 1) {
                if (!first) try w.writeByte(',');
                first = false;
                try w.writeByte('"');
                try writeSocktype(w, list[i].socktype);
                try w.writeByte('"');
            }
            try w.writeAll("]}\n");
            continue;
        }
        try w.writeAll(address);
        // glibc takes the length of "%scope" off the column as well
        var width: usize = 15;
        if (std.mem.indexOfScalar(u8, address, '%')) |at| width -|= address.len - at;
        try w.splatByteAll(' ', width -| address.len);
        try w.writeByte(' ');
        switch (list[i].socktype) {
            1 => try w.writeAll("STREAM"),
            2 => try w.writeAll("DGRAM "),
            3 => try w.writeAll("RAW   "),
            else => |other| try w.print("{d:<6}", .{other}),
        }
        try w.print(" {s}\n", .{name});
        i += 1;
    }
    return if (list.len > 0) .found else .not_found;
}

fn writeSocktype(w: *Io.Writer, socktype: i32) Io.Writer.Error!void {
    switch (socktype) {
        1 => try w.writeAll("STREAM"),
        2 => try w.writeAll("DGRAM"),
        3 => try w.writeAll("RAW"),
        else => try w.print("{d}", .{socktype}),
    }
}

fn daemonSocket(opts: Options) ?[]const u8 {
    return if (opts.path == null) opts.nscd else null;
}

fn writeUser(w: *Io.Writer, e: anytype, j: bool) Io.Writer.Error!void {
    if (j) {
        try w.writeAll("{\"name\":");
        try json.writeString(w, e.name);
        try w.writeAll(",\"password\":");
        try json.writeString(w, e.passwd);
        try w.print(",\"uid\":{d},\"gid\":{d},\"gecos\":", .{ e.uid, e.gid });
        try json.writeString(w, e.gecos);
        try w.writeAll(",\"dir\":");
        try json.writeString(w, e.dir);
        try w.writeAll(",\"shell\":");
        try json.writeString(w, e.shell);
        return w.writeAll("}\n");
    }
    try w.print("{s}:{s}:{d}:{d}:{s}:{s}:{s}\n", .{ e.name, e.passwd, e.uid, e.gid, e.gecos, e.dir, e.shell });
}

/// A comma-separated list as a JSON array of strings; empty items are left out.
fn writeCommaList(w: *Io.Writer, text: []const u8) Io.Writer.Error!void {
    try w.writeByte('[');
    var first = true;
    var it = std.mem.splitScalar(u8, text, ',');
    while (it.next()) |item| {
        if (item.len == 0) continue;
        if (!first) try w.writeByte(',');
        first = false;
        try json.writeString(w, item);
    }
    try w.writeByte(']');
}

fn writeGroup(w: *Io.Writer, e: anytype, j: bool) Io.Writer.Error!void {
    if (j) {
        try w.writeAll("{\"name\":");
        try json.writeString(w, e.name);
        try w.writeAll(",\"password\":");
        try json.writeString(w, e.passwd);
        try w.print(",\"gid\":{d},\"members\":[", .{e.gid});
        var members = userdb.memberIterator(e.members);
        var separator: []const u8 = "";
        while (members.next()) |m| : (separator = ",") {
            try w.writeAll(separator);
            try json.writeString(w, m);
        }
        return w.writeAll("]}\n");
    }
    try w.print("{s}:{s}:{d}:", .{ e.name, e.passwd, e.gid });
    var members = userdb.memberIterator(e.members);
    var separator: []const u8 = "";
    while (members.next()) |m| : (separator = ",") try w.print("{s}{s}", .{ separator, m });
    try w.writeByte('\n');
}

/// A user or group that the file does not have.
fn fromDaemon(gpa: Allocator, socket: []const u8, db: Database, key: []const u8, w: *Io.Writer, j: bool) Error!bool {
    if (db != .passwd and db != .group) return false;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buf: [10]u8 = undefined;
    var asked = key;
    var by_id = false;
    if (wholeNumber(key)) |digits| {
        const id = parseU32(digits) orelse return false;
        asked = std.fmt.bufPrint(&buf, "{d}", .{id}) catch unreachable;
        by_id = true;
    }
    if (db == .passwd) {
        const user = try nscd.user(arena, socket, if (by_id) .user_by_id else .user_by_name, asked) orelse return false;
        try writeUser(w, user, j);
    } else {
        const group = try nscd.group(arena, socket, if (by_id) .group_by_id else .group_by_name, asked) orelse return false;
        try writeGroup(w, group, j);
    }
    return true;
}

fn readFile(io: Io, gpa: Allocator, dir: Io.Dir, path: []const u8) Error![]u8 {
    return dir.readFileAlloc(io, path, gpa, .limited(max_file_bytes)) catch |e| switch (e) {
        error.FileNotFound, error.AccessDenied, error.PermissionDenied, error.NotDir => return gpa.alloc(u8, 0),
        else => return e,
    };
}

/// A user, group or service key is a number only when all of it is: "0abc" is
/// a name, and must never stand for number 0. As in glibc's getent (strtoul),
/// blanks and a "+" may come first. Returns the digits.
fn wholeNumber(s: []const u8) ?[]const u8 {
    var d = std.mem.trimStart(u8, s, " \t\n\r\x0b\x0c");
    if (d.len > 0 and d[0] == '+') d = d[1..];
    if (d.len == 0 or std.mem.indexOfNone(u8, d, "0123456789") != null) return null;
    return d;
}

/// True when `key` names user or group `id` by number, or else `name`.
fn keyNames(key: []const u8, id: u32, name: []const u8) bool {
    // a number too large for an id matches nothing (glibc wraps it, which
    // makes 4294967296 mean root)
    if (wholeNumber(key)) |digits| return parseU32(digits) == id;
    return std.mem.eql(u8, name, key);
}

/// For protocols and rpc, glibc's getent decides "number or name" by the first
/// character alone and then reads the number with atol().
fn isNumber(s: []const u8) bool {
    return s.len > 0 and s[0] >= '0' and s[0] <= '9';
}

/// atol(): the leading digits, saturating; null when there are none.
fn parseU32(s: []const u8) ?u32 {
    var v: u64 = 0;
    var n: usize = 0;
    while (n < s.len and s[n] >= '0' and s[n] <= '9') : (n += 1) {
        v = @min(v * 10 + (s[n] - '0'), std.math.maxInt(u32) + 1);
    }
    if (n == 0 or v > std.math.maxInt(u32)) return null;
    return @intCast(v);
}

/// Strip a '#' comment and surrounding blanks.
fn stripComment(line: []const u8) []const u8 {
    const end = std.mem.indexOfScalar(u8, line, '#') orelse line.len;
    return std.mem.trim(u8, line[0..end], " \t\r");
}

fn fields(line: []const u8) std.mem.TokenIterator(u8, .any) {
    return std.mem.tokenizeAny(u8, line, " \t");
}

/// The rest of a line's fields as a JSON array of strings.
fn writeAliasList(w: *Io.Writer, it: *std.mem.TokenIterator(u8, .any)) !void {
    try w.writeByte('[');
    var first = true;
    while (it.next()) |a| {
        if (!first) try w.writeByte(',');
        first = false;
        try json.writeString(w, a);
    }
    try w.writeByte(']');
}

fn printAliases(w: *Io.Writer, it: *std.mem.TokenIterator(u8, .any)) !void {
    while (it.next()) |a| try w.print(" {s}", .{a});
}

// -- services -----------------------------------------------------------------

fn services(lines: *std.mem.SplitIterator(u8, .scalar), key: ?[]const u8, w: *Io.Writer, j: bool) !bool {
    // Key: NAME[/PROTO] or PORT[/PROTO].
    var want_name: ?[]const u8 = null;
    var want_port: ?u32 = null;
    var want_proto: ?[]const u8 = null;
    if (key) |k| {
        const slash = std.mem.indexOfScalar(u8, k, '/');
        const head = if (slash) |s| k[0..s] else k;
        if (slash) |s| want_proto = k[s + 1 ..];
        if (wholeNumber(head)) |digits| {
            // out of range: no port matches
            want_port = parseU32(digits) orelse std.math.maxInt(u32);
        } else want_name = head;
    }
    var any = false;
    while (lines.next()) |raw| {
        const line = stripComment(raw);
        if (line.len == 0) continue;
        var it = fields(line);
        const name = it.next().?;
        const portproto = it.next() orelse continue;
        const slash = std.mem.indexOfScalar(u8, portproto, '/') orelse continue;
        const port = parseU32(portproto[0..slash]) orelse continue;
        const proto = portproto[slash + 1 ..];

        if (key != null) {
            if (want_proto) |p| if (!std.mem.eql(u8, p, proto)) continue;
            if (want_port) |p| {
                if (p != port) continue;
            } else {
                var rest = it;
                var hit = std.mem.eql(u8, name, want_name.?);
                while (!hit) {
                    const a = rest.next() orelse break;
                    hit = std.mem.eql(u8, a, want_name.?);
                }
                if (!hit) continue;
            }
        }
        if (j) {
            try w.writeAll("{\"name\":");
            try json.writeString(w, name);
            try w.print(",\"port\":{d},\"protocol\":", .{port});
            try json.writeString(w, proto);
            try w.writeAll(",\"aliases\":");
            try writeAliasList(w, &it);
            try w.writeAll("}\n");
        } else {
            try w.print("{s:<21} {d}/{s}", .{ name, port, proto });
            try printAliases(w, &it);
            try w.writeByte('\n');
        }
        any = true;
        if (key != null) break;
    }
    return any;
}

// -- protocols and rpc ----------------------------------------------------------

const Numbered = enum { protocols, rpc };

fn numbered(lines: *std.mem.SplitIterator(u8, .scalar), key: ?[]const u8, w: *Io.Writer, kind: Numbered, j: bool) !bool {
    var any = false;
    while (lines.next()) |raw| {
        const line = stripComment(raw);
        if (line.len == 0) continue;
        var it = fields(line);
        const name = it.next().?;
        const number_text = it.next() orelse continue;
        const number = num.parseInt(i64, number_text, 10) catch continue;
        if (key) |k| {
            var hit = false;
            if (isNumber(k)) {
                hit = if (parseU32(k)) |v| v == number else false;
            } else {
                hit = std.mem.eql(u8, name, k);
                var rest = it;
                while (!hit) {
                    const a = rest.next() orelse break;
                    hit = std.mem.eql(u8, a, k);
                }
            }
            if (!hit) continue;
        }
        if (j) {
            try w.writeAll("{\"name\":");
            try json.writeString(w, name);
            try w.print(",\"number\":{d},\"aliases\":", .{number});
            try writeAliasList(w, &it);
            try w.writeAll("}\n");
        } else {
            switch (kind) {
                .protocols => try w.print("{s:<21} {d}", .{ name, number }),
                .rpc => try w.print("{s:<15} {d}", .{ name, number }),
            }
            // rpc: the first alias is preceded by two spaces, later ones by one.
            if (kind == .rpc and it.peek() != null) try w.writeByte(' ');
            try printAliases(w, &it);
            try w.writeByte('\n');
        }
        any = true;
        if (key != null) break;
    }
    return any;
}

// -- networks -------------------------------------------------------------------

/// inet_network(3) for the dotted forms /etc/networks uses: "a.b.c.d",
/// "a.b.c", "a.b" or "a" with the value in the low-order bytes.
fn parseNetwork(text: []const u8) ?u32 {
    var parts: [4]u32 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, text, '.');
    while (it.next()) |p| {
        if (n == 4) return null;
        parts[n] = num.parseInt(u8, p, 10) catch return null;
        n += 1;
    }
    if (n == 0) return null;
    var v: u32 = 0;
    for (parts[0..n]) |p| v = (v << 8) | p;
    return v;
}

fn formatNetwork(w: *Io.Writer, value: u32) !void {
    // glibc prints the host-order network number as a dotted quad whose
    // leading zero bytes are dropped for classful networks: 127 -> 127.0.0.0.
    var v = value;
    if (v < 0x100) v <<= 24 else if (v < 0x10000) v <<= 16 else if (v < 0x1000000) v <<= 8;
    try w.print("{d}.{d}.{d}.{d}", .{ v >> 24, (v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff });
}

fn networks(lines: *std.mem.SplitIterator(u8, .scalar), key: ?[]const u8, w: *Io.Writer, j: bool) !bool {
    const key_net: ?u32 = if (key) |k| parseNetwork(k) else null;
    var any = false;
    while (lines.next()) |raw| {
        const line = stripComment(raw);
        if (line.len == 0) continue;
        var it = fields(line);
        const name = it.next().?;
        const addr_text = it.next() orelse continue;
        const addr = parseNetwork(addr_text) orelse continue;
        if (key) |k| {
            var hit = key_net != null and key_net.? == addr;
            if (!hit) {
                hit = std.mem.eql(u8, name, k);
                var rest = it;
                while (!hit) {
                    const a = rest.next() orelse break;
                    hit = std.mem.eql(u8, a, k);
                }
            }
            if (!hit) continue;
        }
        if (j) {
            try w.writeAll("{\"name\":");
            try json.writeString(w, name);
            try w.writeAll(",\"address\":\"");
            try formatNetwork(w, addr);
            try w.writeAll("\",\"aliases\":");
            try writeAliasList(w, &it);
            try w.writeAll("}\n");
        } else {
            try w.print("{s:<21} ", .{name});
            try formatNetwork(w, addr);
            try printAliases(w, &it);
            try w.writeByte('\n');
        }
        any = true;
        if (key != null) break;
    }
    return any;
}

// -- hosts ----------------------------------------------------------------------

const Address = union(enum) {
    v4: [4]u8,
    v6: [16]u8,

    fn parse(text: []const u8) ?Address {
        if (Io.net.Ip4Address.parse(text, 0)) |a| return .{ .v4 = a.bytes } else |_| {}
        if (Io.net.Ip6Address.parse(text, 0)) |a| return .{ .v6 = a.bytes } else |_| {}
        return null;
    }

    fn eql(a: Address, b: Address) bool {
        return switch (a) {
            .v4 => |x| b == .v4 and std.mem.eql(u8, &x, &b.v4),
            .v6 => |x| b == .v6 and std.mem.eql(u8, &x, &b.v6),
        };
    }

    fn format(a: Address, w: *Io.Writer) Io.Writer.Error!void {
        switch (a) {
            .v4 => |b| try w.print("{d}.{d}.{d}.{d}", .{ b[0], b[1], b[2], b[3] }),
            .v6 => |b| try formatV6(w, b),
        }
    }

    fn textLen(a: Address) usize {
        var buf: [64]u8 = undefined;
        var w: Io.Writer = .fixed(&buf);
        a.format(&w) catch return 0;
        return w.buffered().len;
    }
};

/// RFC 5952 text for an IPv6 address (what inet_ntop produces), including the
/// dotted form for IPv4-mapped addresses.
fn formatV6(w: *Io.Writer, b: [16]u8) Io.Writer.Error!void {
    var g: [8]u16 = undefined;
    for (0..8) |i| g[i] = (@as(u16, b[2 * i]) << 8) | b[2 * i + 1];
    // Longest run of zero groups (length >= 2) is replaced by "::".
    var best_start: usize = 8;
    var best_len: usize = 0;
    var i: usize = 0;
    while (i < 8) {
        if (g[i] != 0) {
            i += 1;
            continue;
        }
        var j = i;
        while (j < 8 and g[j] == 0) j += 1;
        if (j - i > best_len) {
            best_len = j - i;
            best_start = i;
        }
        i = j;
    }
    if (best_len < 2) best_start = 8;
    const mapped = best_start == 0 and (best_len == 6 or (best_len == 5 and g[5] == 0xffff));
    var k: usize = 0;
    while (k < 8) {
        if (k == best_start) {
            try w.writeAll("::");
            k += best_len;
            if (mapped) {
                if (best_len == 5) try w.writeAll("ffff:");
                try w.print("{d}.{d}.{d}.{d}", .{ b[12], b[13], b[14], b[15] });
                return;
            }
            continue;
        }
        if (k > 0 and k != best_start + best_len) try w.writeByte(':');
        try w.print("{x}", .{g[k]});
        k += 1;
    }
}

const HostEntry = struct {
    addr: Address,
    names: std.mem.TokenIterator(u8, .any),
};

fn nextHost(lines: *std.mem.SplitIterator(u8, .scalar)) ?HostEntry {
    while (lines.next()) |raw| {
        const line = stripComment(raw);
        if (line.len == 0) continue;
        var it = fields(line);
        const addr = Address.parse(it.next().?) orelse continue;
        if (it.peek() == null) continue;
        return .{ .addr = addr, .names = it };
    }
    return null;
}

fn printHost(w: *Io.Writer, e: HostEntry, j: bool) !void {
    if (j) {
        var names = e.names;
        try w.writeAll("{\"address\":\"");
        try e.addr.format(w);
        try w.writeAll("\",\"name\":");
        try json.writeString(w, names.next().?);
        try w.writeAll(",\"aliases\":");
        try writeAliasList(w, &names);
        return w.writeAll("}\n");
    }
    // "%-15s %s ..." : the address padded to 15 columns, then the names.
    var names = e.names;
    const len = e.addr.textLen();
    try e.addr.format(w);
    try w.splatByteAll(' ', if (len < 15) 15 - len else 0);
    try w.writeByte(' ');
    try w.writeAll(names.next().?);
    try printAliases(w, &names);
    try w.writeByte('\n');
}

fn hasName(e: HostEntry, name: []const u8) bool {
    var names = e.names;
    while (names.next()) |n| if (std.ascii.eqlIgnoreCase(n, name)) return true;
    return false;
}

/// An IPv4 address as inet_aton reads it: one to four numbers, decimal, octal
/// (a leading 0) or hexadecimal (0x), the last one filling the bytes left.
fn inetAton(text: []const u8) ?[4]u8 {
    var parts: [4]u32 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, text, '.');
    while (it.next()) |part| {
        if (n == 4 or part.len == 0) return null;
        const hex = part.len > 2 and part[0] == '0' and (part[1] | 0x20) == 'x';
        const base: u8 = if (hex) 16 else if (part[0] == '0') 8 else 10;
        var value: u32 = 0;
        for (part[if (hex) 2 else 0..]) |c| {
            const d = std.fmt.charToDigit(c, base) catch return null;
            value = std.math.mul(u32, value, base) catch return null;
            value = std.math.add(u32, value, d) catch return null;
        }
        parts[n] = value;
        n += 1;
    }
    var address: u32 = 0;
    for (parts[0 .. n - 1], 0..) |p, i| {
        if (p > 0xff) return null;
        address |= p << @intCast(24 - 8 * i);
    }
    const rest: u32 = @intCast((@as(u64, 1) << @intCast(8 * (5 - n))) - 1);
    if (parts[n - 1] > rest) return null;
    address |= parts[n - 1];
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, address, .big);
    return bytes;
}

/// A `hosts` key that names an IPv4 address without being its usual text
/// ("127.1"): gethostbyname answers these itself. It takes digits and dots
/// only; the usual text is looked up in the file as an address.
fn numericName(key: ?[]const u8) ?Address {
    const k = key orelse return null;
    for (k) |c| if (c != '.' and !std.ascii.isDigit(c)) return null;
    const a: Address = .{ .v4 = inetAton(k) orelse return null };
    var buf: [16]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    a.format(&w) catch return null;
    return if (std.mem.eql(u8, w.buffered(), k)) null else a;
}

fn numericHost(a: Address, key: []const u8, w: *Io.Writer, j: bool) !bool {
    try printHost(w, .{ .addr = a, .names = fields(key) }, j);
    return true;
}

const Numeric = struct { addr: Address, scope: ?u32 = null };

/// if_nametoindex without libc: the kernel shows each index in sysfs.
fn interfaceIndex(io: Io, name: []const u8) ?u32 {
    if (name.len == 0 or name.len > 15 or name[0] == '.' or std.mem.indexOfScalar(u8, name, '/') != null) return null;
    var path: [48]u8 = undefined;
    var buf: [16]u8 = undefined;
    const file = std.fmt.bufPrint(&path, "/sys/class/net/{s}/ifindex", .{name}) catch return null;
    const text = Io.Dir.cwd().readFile(io, file, &buf) catch return null;
    return num.parseInt(u32, std.mem.trimEnd(u8, text, "\n"), 10) catch null;
}

/// A key that is an address by itself, as getaddrinfo reads one: any
/// inet_aton form, or IPv6 with an optional "%interface".
fn numericAddress(io: Io, key: []const u8) ?Numeric {
    if (inetAton(key)) |bytes| return .{ .addr = .{ .v4 = bytes } };
    const percent = std.mem.indexOfScalar(u8, key, '%');
    const a = Io.net.Ip6Address.parse(key[0 .. percent orelse key.len], 0) catch return null;
    var result: Numeric = .{ .addr = .{ .v6 = a.bytes } };
    if (percent) |at| {
        const zone = key[at + 1 ..];
        result.scope = num.parseInt(u32, zone, 10) catch blk: {
            // a name is taken for link-local addresses only
            const link_local = (a.bytes[0] == 0xfe and a.bytes[1] & 0xc0 == 0x80) or
                (a.bytes[0] == 0xff and a.bytes[1] & 0x0f == 2);
            if (!link_local) return null;
            break :blk interfaceIndex(io, zone) orelse return null;
        };
    }
    return result;
}

fn hosts(lines: *std.mem.SplitIterator(u8, .scalar), key: ?[]const u8, w: *Io.Writer, j: bool) !bool {
    var any = false;
    if (key == null) {
        while (nextHost(lines)) |e| {
            try printHost(w, e, j);
            any = true;
        }
        return any;
    }
    const k = key.?;
    if (Address.parse(k)) |want| {
        while (nextHost(lines)) |e| if (e.addr.eql(want)) {
            try printHost(w, e, j);
            return true;
        };
        return false;
    }
    // glibc asks for IPv6 first, then IPv4.
    const start = lines.*;
    inline for (.{ true, false }) |want_v6| {
        lines.* = start;
        while (nextHost(lines)) |e| {
            if ((e.addr == .v6) == want_v6 and hasName(e, k)) {
                try printHost(w, e, j);
                return true;
            }
        }
    }
    return false;
}

/// ahosts, ahostsv4, ahostsv6: one STREAM/DGRAM/RAW triple per address.
fn addrinfo(io: Io, lines: *std.mem.SplitIterator(u8, .scalar), key: []const u8, view: View, w: *Io.Writer, j: bool) !bool {
    // an address answers for itself: the file is not consulted
    if (numericAddress(io, key)) |n| {
        if (view.v6_only and n.addr == .v4) return false;
        const shown = familyOf(n.addr, view.db) orelse return false;
        try printAddrinfo(w, shown, n.scope, key, j);
        return true;
    }
    var any = false;
    while (nextHost(lines)) |e| {
        if (!hasName(e, key)) continue;
        if (view.v6_only and e.addr == .v4) continue;
        const shown = familyOf(e.addr, view.db) orelse continue;
        var names = e.names;
        try printAddrinfo(w, shown, null, names.next().?, j);
        any = true;
    }
    return any;
}

/// The address as `db` shows it, or null when it is not of its family.
fn familyOf(addr: Address, db: Database) ?Address {
    const mapped_prefix = @as([10]u8, @splat(0)) ++ [_]u8{ 0xff, 0xff };
    switch (db) {
        .ahostsv4 => {
            if (addr == .v4) return addr;
            // a mapped address is an IPv4 one
            if (!std.mem.eql(u8, addr.v6[0..12], &mapped_prefix)) return null;
            return .{ .v4 = addr.v6[12..16].* };
        },
        .ahostsv6 => return if (addr == .v4) .{ .v6 = mapped_prefix ++ addr.v4 } else addr,
        else => return addr,
    }
}

fn printAddrinfo(w: *Io.Writer, addr: Address, scope: ?u32, name: []const u8, j: bool) !void {
    var buf: [64]u8 = undefined;
    var text: Io.Writer = .fixed(&buf);
    try addr.format(&text);
    if (scope) |id| try text.print("%{d}", .{id});
    const address = text.buffered();
    if (j) {
        try w.writeAll("{\"address\":\"");
        try w.writeAll(address);
        try w.writeAll("\",\"name\":");
        try json.writeString(w, name);
        return w.writeAll(",\"types\":[\"STREAM\",\"DGRAM\",\"RAW\"]}\n");
    }
    const types = [_][]const u8{ "STREAM", "DGRAM ", "RAW   " };
    for (types, 0..) |t, i| {
        try w.writeAll(address);
        // glibc takes the length of "%scope" off the column as well
        var width: usize = 15;
        if (std.mem.indexOfScalar(u8, address, '%')) |at| width -|= address.len - at;
        try w.splatByteAll(' ', width -| address.len);
        try w.print(" {s} {s}\n", .{ t, if (i == 0) name else "" });
    }
}

// -- ethers and aliases ---------------------------------------------------------

/// Six hexadecimal bytes separated by colons; what follows a sixth is not
/// looked at.
fn parseMac(text: []const u8) ?[6]u8 {
    var mac: [6]u8 = undefined;
    var parts = std.mem.splitScalar(u8, text, ':');
    var n: usize = 0;
    while (parts.next()) |p| : (n += 1) {
        if (n == 6) break;
        mac[n] = num.parseInt(u8, p, 16) catch return null;
    }
    return if (n == 6) mac else null;
}

fn ethers(lines: *std.mem.SplitIterator(u8, .scalar), key: ?[]const u8, w: *Io.Writer, j: bool) !bool {
    var any = false;
    while (lines.next()) |raw| {
        const line = stripComment(raw);
        if (line.len == 0) continue;
        var it = fields(line);
        const mac_text = it.next().?;
        const host = it.next() orelse continue;
        const mac = parseMac(mac_text) orelse continue;
        if (key) |k| {
            const hit = if (parseMac(k)) |wanted| std.mem.eql(u8, &wanted, &mac) else std.mem.eql(u8, host, k);
            if (!hit) continue;
        }
        if (j) {
            try w.print("{{\"address\":\"{x}:{x}:{x}:{x}:{x}:{x}\",\"name\":", .{ mac[0], mac[1], mac[2], mac[3], mac[4], mac[5] });
            try json.writeString(w, host);
            try w.writeAll("}\n");
        } else try w.print("{x}:{x}:{x}:{x}:{x}:{x} {s}\n", .{ mac[0], mac[1], mac[2], mac[3], mac[4], mac[5], host });
        any = true;
        if (key != null) break;
    }
    return any;
}

/// aliases(5) as glibc's files backend reads it. An entry is "name: member,
/// ..." and goes on over lines that begin with a blank; a comment or an empty
/// line ends it. A member ":include:FILE" stands for the members listed in
/// FILE (one level), and an entry whose file cannot be read is left out. An
/// entry without members is not listed. (Where there are two commas in a row
/// glibc 2.43 never returns; the empty member is skipped here.)
fn aliases(io: Io, gpa: Allocator, dir: Io.Dir, includes: bool, lines: *std.mem.SplitIterator(u8, .scalar), key: ?[]const u8, w: *Io.Writer, j: bool) !bool {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var any = false;
    var pending: ?[]const u8 = null; // a line that starts the next entry
    while (true) {
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        const first = stripAliasComment(pending orelse lines.next() orelse break);
        pending = null;
        const colon = std.mem.indexOfScalar(u8, first, ':') orelse continue;
        const name = std.mem.trim(u8, first[0..colon], " \t");
        if (name.len == 0) continue;
        var parts: std.ArrayList([]const u8) = .empty;
        try parts.append(a, first[colon + 1 ..]);
        while (lines.next()) |raw| {
            const line = stripAliasComment(raw);
            if (line.len > 0 and (line[0] == ' ' or line[0] == '\t')) {
                try parts.append(a, line);
            } else {
                // an entry of its own; a comment or an empty line is nothing
                if (line.len > 0) pending = raw;
                break;
            }
        }
        if (key) |k| if (!std.ascii.eqlIgnoreCase(name, k)) continue;

        var members: std.ArrayList([]const u8) = .empty;
        const complete = for (parts.items) |part| {
            if (!try addMembers(io, a, dir, &members, part, includes)) break false;
        } else true;
        if (!complete or members.items.len == 0) continue;
        if (j) {
            try w.writeAll("{\"name\":");
            try json.writeString(w, name);
            try w.writeAll(",\"members\":[");
            for (members.items, 0..) |m, n| {
                if (n > 0) try w.writeByte(',');
                try json.writeString(w, m);
            }
            try w.writeAll("]}\n");
            any = true;
            if (key != null) break;
            continue;
        }
        try w.print("{s}: ", .{name});
        // glibc's getent pads short names to a column
        if (name.len < 14) try w.splatByteAll(' ', 14 - name.len);
        for (members.items, 0..) |m, n| {
            if (n > 0) try w.writeAll(", ");
            try w.writeAll(m);
        }
        try w.writeByte('\n');
        any = true;
        if (key != null) break;
    }
    return any;
}

fn stripAliasComment(line: []const u8) []const u8 {
    return std.mem.trimEnd(u8, line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len], "\r");
}

/// Add the members of one line: separated by commas outside double quotes,
/// without the blanks before each. With `expand`, ":include:FILE" is replaced
/// by FILE's members; false when that file cannot be read.
fn addMembers(io: Io, a: Allocator, dir: Io.Dir, out: *std.ArrayList([]const u8), text: []const u8, expand: bool) Error!bool {
    var start: usize = 0;
    var quoted = false;
    var i: usize = 0;
    while (i <= text.len) : (i += 1) {
        if (i < text.len) {
            if (text[i] == '"') quoted = !quoted;
            if (text[i] != ',' or quoted) continue;
        }
        const member = std.mem.trimStart(u8, text[start..i], " \t");
        start = i + 1;
        if (member.len == 0) continue;
        const prefix = ":include:";
        if (expand and std.mem.startsWith(u8, member, prefix)) {
            const path = std.mem.trim(u8, member[prefix.len..], " \t");
            const file = dir.readFileAlloc(io, path, a, .limited(max_file_bytes)) catch |err| switch (err) {
                error.OutOfMemory, error.Canceled => |e| return e,
                else => return false,
            };
            var lines = std.mem.splitScalar(u8, file, '\n');
            while (lines.next()) |line| _ = try addMembers(io, a, dir, out, stripAliasComment(line), false);
        } else try out.append(a, member);
    }
    return true;
}

// -- initgroups -----------------------------------------------------------------

/// `getent initgroups USER`: the groups USER is a listed member of, in group
/// file order and then those only the cache daemon knows, after the user name
/// padded to 21 columns. glibc leaves the user's primary group out of this
/// list, and so do we.
fn initgroups(gpa: Allocator, group_text: []const u8, user: []const u8, socket: ?[]const u8, w: *Io.Writer, j: bool) !bool {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var listed: std.AutoHashMapUnmanaged(u32, void) = .empty;
    // Whether or not USER is in the passwd file, as for glibc: a deleted
    // account's memberships show.
    if (j) {
        try w.writeAll("{\"user\":");
        try json.writeString(w, user);
        try w.writeAll(",\"gids\":[");
    } else try w.print("{s:<21}", .{user});
    var n_gids: usize = 0;
    var gl = std.mem.splitScalar(u8, group_text, '\n');
    while (gl.next()) |line| {
        const g = userdb.parseGroup(line) orelse continue;
        var members = userdb.memberIterator(g.members);
        const member = while (members.next()) |m| {
            if (std.mem.eql(u8, m, user)) break true;
        } else false;
        if (!member) continue;
        try writeGid(w, j, &n_gids, g.gid);
        try listed.put(arena, g.gid, {});
    }
    if (socket) |s| if (try nscd.groupsOf(arena, s, user)) |ids| {
        for (ids) |id| {
            if (!(try listed.getOrPut(arena, id)).found_existing) try writeGid(w, j, &n_gids, id);
        }
    };
    try w.writeAll(if (j) "]}\n" else "\n");
    return true;
}

fn writeGid(w: *Io.Writer, j: bool, n: *usize, gid: u32) Io.Writer.Error!void {
    if (j) {
        if (n.* > 0) try w.writeByte(',');
        try w.print("{d}", .{gid});
    } else try w.print(" {d}", .{gid});
    n.* += 1;
}

// -- Tests ----------------------------------------------------------------------

const testing = std.testing;

fn runQuery(db: Database, key: ?[]const u8, text: []const u8, out: *std.ArrayList(u8)) !Outcome {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "data", .data = text });
    var aw: Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    const r = try query(testing.io, testing.allocator, db, key, .{ .path = "data", .dir = tmp.dir }, &aw.writer);
    try out.appendSlice(testing.allocator, aw.written());
    return r;
}

fn expectQuery(db: Database, key: ?[]const u8, text: []const u8, outcome: Outcome, expected: []const u8) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    try testing.expectEqual(outcome, try runQuery(db, key, text, &out));
    try testing.expectEqualStrings(expected, out.items);
}

test "passwd and group by name and id" {
    const pw = "root:x:0:0:root:/root:/bin/sh\nalice:x:1000:1000:A:/home/a:/bin/sh\n";
    try expectQuery(.passwd, "alice", pw, .found, "alice:x:1000:1000:A:/home/a:/bin/sh\n");
    try expectQuery(.passwd, "0", pw, .found, "root:x:0:0:root:/root:/bin/sh\n");
    try expectQuery(.passwd, "nosuch", pw, .not_found, "");
    try expectQuery(.passwd, null, pw, .found, "root:x:0:0:root:/root:/bin/sh\nalice:x:1000:1000:A:/home/a:/bin/sh\n");
    try expectQuery(.group, "4", "adm:x:4:syslog,alice\n", .found, "adm:x:4:syslog,alice\n");
}

test "shadow prints numbers and empty fields" {
    try expectQuery(.shadow, "root", "root:!*:19000:0:99999:7:::\n", .found, "root:!*:19000:0:99999:7:::\n");
    try expectQuery(.shadow, "root", "root:!*:::::::\n", .found, "root:!*:::::::\n");
}

test "services: by name, port, protocol; aliases; comments" {
    const s = "# c\necho 7/tcp\nhttp 80/tcp www # web\ndomain 53/tcp\ndomain 53/udp\n";
    try expectQuery(.services, "http", s, .found, "http                  80/tcp www\n");
    try expectQuery(.services, "www", s, .found, "http                  80/tcp www\n");
    try expectQuery(.services, "53/udp", s, .found, "domain                53/udp\n");
    try expectQuery(.services, "domain", s, .found, "domain                53/tcp\n");
    try expectQuery(.services, "http/udp", s, .not_found, "");
}

test "protocols and rpc formats" {
    try expectQuery(.protocols, "ICMP", "icmp 1 ICMP\n", .found, "icmp                  1 ICMP\n");
    try expectQuery(.protocols, "6", "tcp 6 TCP\n", .found, "tcp                   6 TCP\n");
    try expectQuery(.rpc, "nfs", "nfs 100003 nfsprog\n", .found, "nfs             100003  nfsprog\n");
}

test "hosts: name prefers IPv6, address lookup, formatting" {
    const h = "127.0.0.1 localhost\n::1 ip6-localhost ip6-loopback\n10.0.0.1 a b\nfe00::0 net\n10.0.0.2 both\nfe00::2 both\n";
    try expectQuery(.hosts, "localhost", h, .found, "127.0.0.1       localhost\n");
    // a name with an address of each family: the IPv6 one
    try expectQuery(.hosts, "both", h, .found, "fe00::2         both\n");
    try expectQuery(.hosts, "::1", h, .found, "::1             ip6-localhost ip6-loopback\n");
    try expectQuery(.hosts, "10.0.0.1", h, .found, "10.0.0.1        a b\n");
    try expectQuery(.hosts, "B", h, .found, "10.0.0.1        a b\n");
    try expectQuery(.hosts, "net", h, .found, "fe00::          net\n");
    try expectQuery(.hosts, "nosuch", h, .not_found, "");
}

test "ahosts triples" {
    try expectQuery(.ahostsv4, "localhost", "127.0.0.1 localhost\n", .found, "127.0.0.1       STREAM localhost\n127.0.0.1       DGRAM  \n127.0.0.1       RAW    \n");
    try expectQuery(.ahostsv6, "localhost", "127.0.0.1 localhost\n", .found, "::ffff:127.0.0.1 STREAM localhost\n::ffff:127.0.0.1 DGRAM  \n::ffff:127.0.0.1 RAW    \n");
}

test "IPv6 formatting follows RFC 5952" {
    var buf: [64]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try formatV6(&w, .{ 0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 });
    try testing.expectEqualStrings("2001:db8::1", w.buffered());
    w = .fixed(&buf);
    try formatV6(&w, @splat(0));
    try testing.expectEqualStrings("::", w.buffered());
    w = .fixed(&buf);
    try formatV6(&w, .{ 0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0xab, 0xcd, 0, 0, 0, 0, 0, 1 });
    try testing.expectEqualStrings("fe80::abcd:0:0:1", w.buffered());
}

test "initgroups lists memberships without the primary group" {
    try expectQuery(.initgroups, "alice", "adm:x:4:alice,bob\nalice:x:1000:\nusers:x:100:alice\n", .found, "alice                 4 100\n");
    try expectQuery(.initgroups, "nosuch", "adm:x:4:alice\n", .found, "nosuch               \n");
    try expectQuery(.initgroups, "ghost", "adm:x:4:ghost\nlp:x:7:ghost,root\n", .found, "ghost                 4 7\n");
    try expectQuery(.initgroups, null, "", .enumeration_unsupported, "");
}

test "group members are listed as glibc lists them" {
    try expectQuery(.group, "g", "g:x:70: a,,b , c\n", .found, "g:x:70:a,b ,c\n");
    try expectQuery(.initgroups, "alice", "g:x:70:bob, alice\n", .found, "alice                 70\n");
}

test "netgroup and missing files" {
    try expectQuery(.netgroup, "x", "", .not_found, "");
    try expectQuery(.netgroup, null, "", .enumeration_unsupported, "");
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var aw: Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    const r = try query(testing.io, testing.allocator, .passwd, "root", .{ .path = "absent", .dir = tmp.dir }, &aw.writer);
    try testing.expectEqual(Outcome.not_found, r);
}

test "aliases: continuation lines, quotes and the column, as glibc" {
    const file =
        "# c\n" ++
        "team: alice,\n  bob,\n\tcarol\n" ++
        "q: \"|/bin/prog a,b\", other\n" ++
        "no members:\n" ++
        "broken: a\n# ends it\n  b\n" ++
        "twice: a,,b,\n" ++
        "lost: :include:no-such-file\n";
    try expectQuery(.aliases, "team", file, .found, "team:           alice, bob, carol\n");
    try expectQuery(.aliases, "Q", file, .found, "q:              \"|/bin/prog a,b\", other\n");
    try expectQuery(.aliases, "broken", file, .found, "broken:         a\n");
    try expectQuery(.aliases, "twice", file, .found, "twice:          a, b\n");
    try expectQuery(.aliases, "no members", file, .not_found, "");
    try expectQuery(.aliases, "lost", file, .not_found, "");
    // expectQuery's file is "data": including it from itself goes one level
    try expectQuery(.aliases, "self", "x\nself: :include:data\n", .found, "self:           x, self: :include:data\n");
}

test "json: one object per entry" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "data", .data = "adm:x:4:syslog,al\"ice\nroot:x:0:\n" });
    var aw: Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    const r = try query(testing.io, testing.allocator, .group, null, .{ .path = "data", .dir = tmp.dir, .json = true }, &aw.writer);
    try testing.expectEqual(Outcome.found, r);
    try testing.expectEqualStrings(
        "{\"name\":\"adm\",\"password\":\"x\",\"gid\":4,\"members\":[\"syslog\",\"al\\\"ice\"]}\n" ++
            "{\"name\":\"root\",\"password\":\"x\",\"gid\":0,\"members\":[]}\n",
        aw.written(),
    );
}
