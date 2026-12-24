// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! The system's name services, asked through libc as GNU's programs ask them
//! (docs/decisions/0014-name-services-through-libc.md).
//!
//! With glibc every database goes through NSS, in the order and with the
//! modules /etc/nsswitch.conf names; such a program is linked dynamically.
//! With musl only host names are asked of libc (its own resolver: /etc/hosts
//! and DNS), and the rest stays with this library's file readers. Without
//! libc nothing here is called.
//!
//! What getent prints is handed back as lines in the format of the database's
//! file, so that one formatter serves both sources.
//!
//! References: getpwnam_r(3), getaddrinfo(3), gethostbyname2(3),
//! getservent(3), setnetgrent(3), nsswitch.conf(5), Linux man-pages.

const std = @import("std");
const builtin = @import("builtin");
const userdb = @import("userdb.zig");
const Allocator = std.mem.Allocator;

/// Host names can be asked of libc.
pub const resolver = builtin.link_libc and builtin.os.tag == .linux;
/// Every database can: glibc's NSS.
pub const nss = resolver and builtin.abi.isGnu();

const uid_t = u32;
const socklen_t = u32;

const Pw = extern struct { name: ?[*:0]u8, passwd: ?[*:0]u8, uid: uid_t, gid: uid_t, gecos: ?[*:0]u8, dir: ?[*:0]u8, shell: ?[*:0]u8 };
const Gr = extern struct { name: ?[*:0]u8, passwd: ?[*:0]u8, gid: uid_t, mem: ?[*:null]?[*:0]u8 };
const Sp = extern struct { name: ?[*:0]u8, pwd: ?[*:0]u8, lstchg: c_long, min: c_long, max: c_long, warn: c_long, inact: c_long, expire: c_long, flag: c_ulong };
const Sg = extern struct { name: ?[*:0]u8, passwd: ?[*:0]u8, adm: ?[*:null]?[*:0]u8, mem: ?[*:null]?[*:0]u8 };
const Host = extern struct { name: ?[*:0]u8, aliases: ?[*:null]?[*:0]u8, addrtype: c_int, length: c_int, addr_list: ?[*:null]?[*]u8 };
const Serv = extern struct { name: ?[*:0]u8, aliases: ?[*:null]?[*:0]u8, port: c_int, proto: ?[*:0]u8 };
const Proto = extern struct { name: ?[*:0]u8, aliases: ?[*:null]?[*:0]u8, number: c_int };
const Net = extern struct { name: ?[*:0]u8, aliases: ?[*:null]?[*:0]u8, addrtype: c_int, net: u32 };
const Alias = extern struct { name: ?[*:0]u8, members_len: usize, members: ?[*]?[*:0]u8, local: c_int };
const SockAddr = extern struct { family: u16, data: [26]u8 };
const AddrInfo = extern struct {
    flags: c_int,
    family: c_int,
    socktype: c_int,
    protocol: c_int,
    addrlen: socklen_t,
    addr: ?*SockAddr,
    canonname: ?[*:0]u8,
    next: ?*AddrInfo,
};

const c = struct {
    extern "c" fn getpwnam_r(name: [*:0]const u8, pw: *Pw, buf: [*]u8, len: usize, result: *?*Pw) c_int;
    extern "c" fn getpwuid_r(uid: uid_t, pw: *Pw, buf: [*]u8, len: usize, result: *?*Pw) c_int;
    extern "c" fn getgrnam_r(name: [*:0]const u8, gr: *Gr, buf: [*]u8, len: usize, result: *?*Gr) c_int;
    extern "c" fn getgrgid_r(gid: uid_t, gr: *Gr, buf: [*]u8, len: usize, result: *?*Gr) c_int;
    extern "c" fn getgrouplist(user: [*:0]const u8, group: uid_t, groups: [*]uid_t, n: *c_int) c_int;
    extern "c" fn setpwent() void;
    extern "c" fn getpwent() ?*Pw;
    extern "c" fn endpwent() void;
    extern "c" fn setgrent() void;
    extern "c" fn getgrent() ?*Gr;
    extern "c" fn endgrent() void;
    extern "c" fn getspnam(name: [*:0]const u8) ?*Sp;
    extern "c" fn setspent() void;
    extern "c" fn getspent() ?*Sp;
    extern "c" fn endspent() void;
    extern "c" fn getsgnam(name: [*:0]const u8) ?*Sg;
    extern "c" fn setsgent() void;
    extern "c" fn getsgent() ?*Sg;
    extern "c" fn endsgent() void;
    extern "c" fn gethostbyname(name: [*:0]const u8) ?*Host;
    extern "c" fn __h_errno_location() *c_int;
    extern "c" fn hstrerror(code: c_int) [*:0]const u8;
    extern "c" fn gethostbyname2(name: [*:0]const u8, family: c_int) ?*Host;
    extern "c" fn gethostbyaddr(addr: *const anyopaque, len: socklen_t, family: c_int) ?*Host;
    extern "c" fn sethostent(stayopen: c_int) void;
    extern "c" fn gethostent() ?*Host;
    extern "c" fn endhostent() void;
    extern "c" fn getservbyname(name: [*:0]const u8, proto: ?[*:0]const u8) ?*Serv;
    extern "c" fn getservbyport(port: c_int, proto: ?[*:0]const u8) ?*Serv;
    extern "c" fn setservent(stayopen: c_int) void;
    extern "c" fn getservent() ?*Serv;
    extern "c" fn endservent() void;
    extern "c" fn getprotobyname(name: [*:0]const u8) ?*Proto;
    extern "c" fn getprotobynumber(number: c_int) ?*Proto;
    extern "c" fn setprotoent(stayopen: c_int) void;
    extern "c" fn getprotoent() ?*Proto;
    extern "c" fn endprotoent() void;
    extern "c" fn getrpcbyname(name: [*:0]const u8) ?*Proto;
    extern "c" fn getrpcbynumber(number: c_int) ?*Proto;
    extern "c" fn setrpcent(stayopen: c_int) void;
    extern "c" fn getrpcent() ?*Proto;
    extern "c" fn endrpcent() void;
    extern "c" fn getnetbyname(name: [*:0]const u8) ?*Net;
    extern "c" fn getnetbyaddr(net: u32, family: c_int) ?*Net;
    extern "c" fn setnetent(stayopen: c_int) void;
    extern "c" fn getnetent() ?*Net;
    extern "c" fn endnetent() void;
    extern "c" fn inet_addr(text: [*:0]const u8) u32;
    extern "c" fn inet_pton(family: c_int, text: [*:0]const u8, out: *anyopaque) c_int;
    extern "c" fn inet_ntop(family: c_int, src: *const anyopaque, out: [*]u8, len: socklen_t) ?[*:0]u8;
    extern "c" fn ether_aton(text: [*:0]const u8) ?*const [6]u8;
    extern "c" fn ether_ntohost(name: [*]u8, addr: *const [6]u8) c_int;
    extern "c" fn ether_hostton(name: [*:0]const u8, addr: *[6]u8) c_int;
    extern "c" fn getaliasbyname(name: [*:0]const u8) ?*Alias;
    extern "c" fn setaliasent() void;
    extern "c" fn getaliasent() ?*Alias;
    extern "c" fn endaliasent() void;
    extern "c" fn setnetgrent(group: [*:0]const u8) c_int;
    extern "c" fn getnetgrent(host: *?[*:0]u8, user: *?[*:0]u8, domain: *?[*:0]u8) c_int;
    extern "c" fn endnetgrent() void;
    extern "c" fn getaddrinfo(node: ?[*:0]const u8, service: ?[*:0]const u8, hints: ?*const AddrInfo, result: *?*AddrInfo) c_int;
    extern "c" fn freeaddrinfo(list: *AddrInfo) void;
    extern "c" fn getnameinfo(addr: *const SockAddr, addrlen: socklen_t, host: ?[*]u8, hostlen: socklen_t, serv: ?[*]u8, servlen: socklen_t, flags: c_int) c_int;
    extern "c" fn gai_strerror(code: c_int) [*:0]const u8;
    extern "c" fn innetgr(group: [*:0]const u8, host: ?[*:0]const u8, user: ?[*:0]const u8, domain: ?[*:0]const u8) c_int;
    extern "c" fn setlocale(category: c_int, locale: [*:0]const u8) ?[*:0]const u8;
    extern "c" fn __nss_configure_lookup(database: [*:0]const u8, service: [*:0]const u8) c_int;
};

const AF_UNSPEC = 0;
const AF_INET = 2;
const AF_INET6 = 10;
const ERANGE = 34;

fn text(s: ?[*:0]const u8) []const u8 {
    return if (s) |p| std.mem.span(p) else "";
}

/// Names holding a NUL cannot be asked for: they name nothing.
fn z(a: Allocator, s: []const u8) Allocator.Error!?[:0]const u8 {
    if (std.mem.indexOfScalar(u8, s, 0) != null) return null;
    return try a.dupeSentinel(u8, s, 0);
}

// -- accounts -------------------------------------------------------------------

const max_record = 16 << 20;

fn record(a: Allocator, comptime T: type, value: *T, key: anytype, comptime ask: anytype) Allocator.Error!?*T {
    var size: usize = 4096;
    while (size <= max_record) : (size *= 4) {
        const buf = try a.alloc(u8, size);
        var result: ?*T = null;
        const rc = ask(key, value, buf.ptr, buf.len, &result);
        if (rc != ERANGE) return result;
    }
    return null;
}

fn toPasswd(a: Allocator, p: *const Pw) Allocator.Error!userdb.Passwd {
    return .{
        .name = try a.dupe(u8, text(p.name)),
        .passwd = try a.dupe(u8, text(p.passwd)),
        .uid = p.uid,
        .gid = p.gid,
        .gecos = try a.dupe(u8, text(p.gecos)),
        .dir = try a.dupe(u8, text(p.dir)),
        .shell = try a.dupe(u8, text(p.shell)),
    };
}

fn joined(a: Allocator, list: ?[*:null]?[*:0]u8, separator: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    if (list) |items| {
        var i: usize = 0;
        while (items[i]) |item| : (i += 1) {
            if (i > 0) try out.appendSlice(a, separator);
            try out.appendSlice(a, std.mem.span(item));
        }
    }
    return out.toOwnedSlice(a);
}

fn toGroup(a: Allocator, g: *const Gr) Allocator.Error!userdb.Group {
    return .{
        .name = try a.dupe(u8, text(g.name)),
        .passwd = try a.dupe(u8, text(g.passwd)),
        .gid = g.gid,
        .members = try joined(a, g.mem, ","),
    };
}

/// The strings of the answer live in `a`, which should be an arena.
pub fn userByName(a: Allocator, name: []const u8) Allocator.Error!?userdb.Passwd {
    const key = try z(a, name) orelse return null;
    var pw: Pw = undefined;
    const found = try record(a, Pw, &pw, key.ptr, c.getpwnam_r) orelse return null;
    return try toPasswd(a, found);
}

pub fn userById(a: Allocator, uid: u32) Allocator.Error!?userdb.Passwd {
    var pw: Pw = undefined;
    const found = try record(a, Pw, &pw, uid, c.getpwuid_r) orelse return null;
    return try toPasswd(a, found);
}

pub fn groupByName(a: Allocator, name: []const u8) Allocator.Error!?userdb.Group {
    const key = try z(a, name) orelse return null;
    var gr: Gr = undefined;
    const found = try record(a, Gr, &gr, key.ptr, c.getgrnam_r) orelse return null;
    return try toGroup(a, found);
}

pub fn groupById(a: Allocator, gid: u32) Allocator.Error!?userdb.Group {
    var gr: Gr = undefined;
    const found = try record(a, Gr, &gr, gid, c.getgrgid_r) orelse return null;
    return try toGroup(a, found);
}

/// getgrouplist(3): `primary` first, then the supplementary groups. Caller
/// frees with `gpa`.
pub fn groupsOf(gpa: Allocator, user: []const u8, primary: u32) Allocator.Error![]u32 {
    var out: std.ArrayList(u32) = .empty;
    errdefer out.deinit(gpa);
    const key = try z(gpa, user) orelse {
        try out.append(gpa, primary);
        return out.toOwnedSlice(gpa);
    };
    defer gpa.free(key);
    var n: c_int = 64;
    while (true) {
        try out.resize(gpa, @intCast(n));
        var count = n;
        if (c.getgrouplist(key.ptr, primary, out.items.ptr, &count) >= 0) {
            out.shrinkRetainingCapacity(@intCast(count));
            return out.toOwnedSlice(gpa);
        }
        // too small: it says how many there are
        n = if (count > n) count else n *| 2;
        if (n > 1 << 20) {
            out.clearRetainingCapacity();
            try out.append(gpa, primary);
            return out.toOwnedSlice(gpa);
        }
    }
}

// -- host names -----------------------------------------------------------------

const AI_CANONNAME = 0x2;
const AI_NUMERICHOST = 0x4;
const AI_V4MAPPED = 0x8;
const AI_ADDRCONFIG = 0x20;
// glibc only: musl refuses flags it does not know
const AI_IDN = 0x40;
const AI_CANONIDN = 0x80;
const NI_NUMERICHOST = 1;
const NI_NAMEREQD = 8;

pub const Family = enum { any, v4, v6 };

pub const LookupOptions = struct {
    family: Family = .any,
    /// Show an IPv6 scope as a number ("%2"), as getent does, not by name.
    numeric_scope: bool = false,
    /// Only one socket type, so that each address comes once.
    once: bool = false,
    /// Leave out families the host has no address in.
    addrconfig: bool = false,
    v4mapped: bool = false,
    idn: bool = false,
};

pub const Info = struct {
    /// With "%scope" for a scoped IPv6 address.
    address: []const u8,
    socktype: i32,
    /// On the first entry only.
    canonical: ?[]const u8,
};

pub const Lookup = union(enum) {
    found: []const Info,
    /// gai_strerror(3) of the failure.
    failed: []const u8,
};

/// getaddrinfo(3) with AI_CANONNAME. Everything returned lives in `a`.
pub fn addresses(a: Allocator, name: []const u8, o: LookupOptions) Allocator.Error!Lookup {
    const key = try z(a, name) orelse return .{ .failed = "Name or service not known" };
    var hints = std.mem.zeroes(AddrInfo);
    hints.family = switch (o.family) {
        .any => AF_UNSPEC,
        .v4 => AF_INET,
        .v6 => AF_INET6,
    };
    if (o.once) hints.socktype = 2; // SOCK_DGRAM
    hints.flags = AI_CANONNAME;
    if (o.addrconfig) hints.flags |= AI_ADDRCONFIG;
    if (o.v4mapped) hints.flags |= AI_V4MAPPED;
    if (nss and o.idn) hints.flags |= AI_IDN | AI_CANONIDN;
    var list: ?*AddrInfo = null;
    const rc = c.getaddrinfo(key.ptr, null, &hints, &list);
    if (rc != 0) return .{ .failed = std.mem.span(c.gai_strerror(rc)) };
    const first = list orelse return .{ .found = &.{} };
    defer c.freeaddrinfo(first);
    var out: std.ArrayList(Info) = .empty;
    var next: ?*AddrInfo = first;
    while (next) |ai| : (next = ai.next) {
        const sa = ai.addr orelse continue;
        var buf: [1025]u8 = undefined;
        if (c.getnameinfo(sa, ai.addrlen, &buf, buf.len, null, 0, NI_NUMERICHOST) != 0) continue;
        var shown: []const u8 = std.mem.sliceTo(&buf, 0);
        var numbered: [128]u8 = undefined;
        // getent shows the scope as a number, getnameinfo may show a name
        if (o.numeric_scope and ai.family == AF_INET6) {
            const scope = std.mem.readInt(u32, sa.data[22..26], .native);
            if (scope != 0) if (std.mem.indexOfScalar(u8, shown, '%')) |at| {
                shown = std.fmt.bufPrint(&numbered, "{s}%{d}", .{ shown[0..at], scope }) catch shown;
            };
        }
        try out.append(a, .{
            .address = try a.dupe(u8, shown),
            .socktype = ai.socktype,
            .canonical = if (ai.canonname) |n| try a.dupe(u8, std.mem.span(n)) else null,
        });
    }
    return .{ .found = try out.toOwnedSlice(a) };
}

/// The name of `address` (numeric text), or null when it has none.
pub fn nameOfAddress(a: Allocator, address: []const u8) Allocator.Error!?[]const u8 {
    const key = try z(a, address) orelse return null;
    var hints = std.mem.zeroes(AddrInfo);
    hints.flags = AI_NUMERICHOST;
    var list: ?*AddrInfo = null;
    if (c.getaddrinfo(key.ptr, null, &hints, &list) != 0) return null;
    const first = list orelse return null;
    defer c.freeaddrinfo(first);
    var buf: [1025]u8 = undefined;
    if (c.getnameinfo(first.addr orelse return null, first.addrlen, &buf, buf.len, null, 0, NI_NAMEREQD) != 0) return null;
    return try a.dupe(u8, std.mem.sliceTo(&buf, 0));
}

pub const Aliases = union(enum) {
    /// Space-separated.
    found: []const u8,
    /// hstrerror(3) of the failure.
    failed: []const u8,
};

/// The aliases gethostbyname(3) gives for `name`, which answers for IPv4 only.
pub fn aliasesOf(a: Allocator, name: []const u8) Allocator.Error!Aliases {
    const key = try z(a, name) orelse return .{ .failed = "Unknown host" };
    const host = c.gethostbyname(key.ptr) orelse return .{ .failed = std.mem.span(c.hstrerror(c.__h_errno_location().*)) };
    return .{ .found = try joined(a, host.aliases, " ") };
}

/// What `--lookup` of who and pinky shows for a utmp host: its canonical name,
/// with any ":display" kept; the text itself when it has none.
pub fn canonicalHost(a: Allocator, host: []const u8) Allocator.Error![]const u8 {
    const colon = std.mem.indexOfScalar(u8, host, ':');
    const name = host[0 .. colon orelse host.len];
    if (name.len == 0) return host;
    switch (try addresses(a, name, .{})) {
        .found => |list| if (list.len > 0) if (list[0].canonical) |canonical| {
            return std.fmt.allocPrint(a, "{s}{s}", .{ canonical, host[name.len..] });
        },
        .failed => {},
    }
    return host;
}

/// Take the character set from the environment, as GNU's programs do: names
/// are converted from it for internationalized domains. For a program to
/// call; the library does not.
pub fn useLocale() void {
    _ = c.setlocale(0, ""); // LC_CTYPE
}

/// innetgr(3); a null field matches any.
pub fn inNetgroup(a: Allocator, group: []const u8, host: ?[]const u8, user: ?[]const u8, domain: ?[]const u8) Allocator.Error!bool {
    var fields: [3]?[*:0]const u8 = .{ null, null, null };
    for ([_]?[]const u8{ host, user, domain }, &fields) |given, *out| {
        if (given) |g| out.* = (try z(a, g) orelse return false).ptr;
    }
    const name = try z(a, group) orelse return false;
    return c.innetgr(name.ptr, fields[0], fields[1], fields[2]) != 0;
}

// -- getent ---------------------------------------------------------------------

const Database = @import("getent.zig").Database;

/// Use only `service` for `database` from now on (getent -s). False when
/// glibc refuses the database name or the specification.
pub fn configureService(a: Allocator, database: []const u8, service: []const u8) Allocator.Error!bool {
    const d = try z(a, database) orelse return false;
    const s = try z(a, service) orelse return false;
    return c.__nss_configure_lookup(d.ptr, s.ptr) == 0;
}

const Lines = std.ArrayList(u8);

/// strtoul as getent uses it on a user or group key: blanks and '+' allowed.
fn idNumber(s: []const u8) ?u32 {
    var d = std.mem.trimStart(u8, s, " \t\n\r\x0b\x0c");
    if (d.len > 0 and d[0] == '+') d = d[1..];
    return decimal(d);
}

/// atol() of a key that starts with a digit, which is how glibc's getent takes
/// a protocol or rpc key to be a number.
fn leadingNumber(s: []const u8) ?c_int {
    if (s.len == 0 or !std.ascii.isDigit(s[0])) return null;
    var v: u32 = 0;
    for (s) |ch| {
        if (!std.ascii.isDigit(ch)) break;
        v = v *% 10 +% (ch - '0');
    }
    return @bitCast(v);
}

fn decimal(s: []const u8) ?u32 {
    if (s.len == 0) return null;
    for (s) |ch| if (!std.ascii.isDigit(ch)) return null;
    return std.fmt.parseInt(u32, s, 10) catch null;
}

fn putPasswd(a: Allocator, out: *Lines, p: *const Pw) Allocator.Error!void {
    try out.print(a, "{s}:{s}:{d}:{d}:{s}:{s}:{s}\n", .{ text(p.name), text(p.passwd), p.uid, p.gid, text(p.gecos), text(p.dir), text(p.shell) });
}

fn putGroup(a: Allocator, out: *Lines, g: *const Gr) Allocator.Error!void {
    try out.print(a, "{s}:{s}:{d}:{s}\n", .{ text(g.name), text(g.passwd), g.gid, try joined(a, g.mem, ",") });
}

fn putShadow(a: Allocator, out: *Lines, s: *const Sp) Allocator.Error!void {
    try out.print(a, "{s}:{s}", .{ text(s.name), text(s.pwd) });
    for ([_]c_long{ s.lstchg, s.min, s.max, s.warn, s.inact, s.expire }) |v| {
        if (v == -1) try out.append(a, ':') else try out.print(a, ":{d}", .{v});
    }
    if (s.flag == std.math.maxInt(c_ulong)) try out.appendSlice(a, ":\n") else try out.print(a, ":{d}\n", .{s.flag});
}

fn putGshadow(a: Allocator, out: *Lines, s: *const Sg) Allocator.Error!void {
    try out.print(a, "{s}:{s}:{s}:{s}\n", .{ text(s.name), text(s.passwd), try joined(a, s.adm, ","), try joined(a, s.mem, ",") });
}

fn putAliases(a: Allocator, out: *Lines, list: ?[*:null]?[*:0]u8) Allocator.Error!void {
    const all = try joined(a, list, " ");
    if (all.len > 0) try out.print(a, " {s}", .{all});
    try out.append(a, '\n');
}

fn putHost(a: Allocator, out: *Lines, h: *const Host) Allocator.Error!void {
    const list = h.addr_list orelse return;
    var i: usize = 0;
    while (list[i]) |address| : (i += 1) {
        var buf: [64]u8 = undefined;
        const shown = c.inet_ntop(h.addrtype, address, &buf, buf.len) orelse continue;
        try out.print(a, "{s} {s}", .{ std.mem.span(shown), text(h.name) });
        if (nss) try putAliases(a, out, h.aliases) else {
            // musl lists the name again as its own alias
            if (h.aliases) |aliases| {
                var k: usize = 0;
                while (aliases[k]) |alias| : (k += 1) {
                    if (!std.mem.eql(u8, std.mem.span(alias), text(h.name))) try out.print(a, " {s}", .{std.mem.span(alias)});
                }
            }
            try out.append(a, '\n');
        }
    }
}

fn putService(a: Allocator, out: *Lines, s: *const Serv) Allocator.Error!void {
    const port = std.mem.bigToNative(u16, @truncate(@as(c_uint, @bitCast(s.port))));
    try out.print(a, "{s} {d}/{s}", .{ text(s.name), port, text(s.proto) });
    try putAliases(a, out, s.aliases);
}

fn putNumbered(a: Allocator, out: *Lines, p: *const Proto) Allocator.Error!void {
    try out.print(a, "{s} {d}", .{ text(p.name), p.number });
    try putAliases(a, out, p.aliases);
}

fn putNet(a: Allocator, out: *Lines, n: *const Net) Allocator.Error!void {
    try out.print(a, "{s} {d}.{d}.{d}.{d}", .{ text(n.name), n.net >> 24, (n.net >> 16) & 0xff, (n.net >> 8) & 0xff, n.net & 0xff });
    try putAliases(a, out, n.aliases);
}

fn putEther(a: Allocator, out: *Lines, address: *const [6]u8, name: []const u8) Allocator.Error!void {
    try out.print(a, "{x}:{x}:{x}:{x}:{x}:{x} {s}\n", .{ address[0], address[1], address[2], address[3], address[4], address[5], name });
}

fn putAlias(a: Allocator, out: *Lines, e: *const Alias) Allocator.Error!void {
    try out.print(a, "{s}: ", .{text(e.name)});
    if (e.members) |members| for (members[0..e.members_len], 0..) |m, i| {
        if (i > 0) try out.appendSlice(a, ", ");
        try out.appendSlice(a, text(m));
    };
    try out.append(a, '\n');
}

fn each(a: Allocator, out: *Lines, comptime next: anytype, comptime put: anytype) Allocator.Error!void {
    while (next()) |entry| try put(a, out, entry);
}

/// The entry `key` of `db`, or every entry, as lines of the database's file.
/// Empty when there is none. `a` should be an arena. ahosts, initgroups and
/// netgroup are not asked for here.
pub fn lines(a: Allocator, db: Database, key: ?[]const u8) Allocator.Error![]u8 {
    var out: Lines = .empty;
    if (key) |k| {
        const name = try z(a, k) orelse return out.toOwnedSlice(a);
        switch (db) {
            .hosts, .ahosts, .ahostsv4, .ahostsv6 => try hostLines(a, &out, name),
            else => if (nss) try keyed(a, &out, db, name),
        }
    } else switch (db) {
        .hosts, .ahosts, .ahostsv4, .ahostsv6 => {
            c.sethostent(0);
            defer c.endhostent();
            try each(a, &out, c.gethostent, putHost);
        },
        else => if (nss) try listed(a, &out, db),
    }
    return out.toOwnedSlice(a);
}

/// As getent: an address is looked up as one, anything else as a name, IPv6
/// first.
fn hostLines(a: Allocator, out: *Lines, name: [:0]const u8) Allocator.Error!void {
    var address: [16]u8 = undefined;
    const host = if (c.inet_pton(AF_INET6, name.ptr, &address) > 0)
        c.gethostbyaddr(&address, 16, AF_INET6)
    else if (c.inet_pton(AF_INET, name.ptr, &address) > 0)
        c.gethostbyaddr(&address, 4, AF_INET)
    else
        c.gethostbyname2(name.ptr, AF_INET6) orelse c.gethostbyname2(name.ptr, AF_INET);
    if (host) |h| try putHost(a, out, h);
}

fn keyed(a: Allocator, out: *Lines, db: Database, name: [:0]const u8) Allocator.Error!void {
    const k: []const u8 = name;
    switch (db) {
        .passwd => {
            var pw: Pw = undefined;
            const found = if (idNumber(k)) |id| try record(a, Pw, &pw, id, c.getpwuid_r) else try record(a, Pw, &pw, name.ptr, c.getpwnam_r);
            if (found) |p| try putPasswd(a, out, p);
        },
        .group => {
            var gr: Gr = undefined;
            const found = if (idNumber(k)) |id| try record(a, Gr, &gr, id, c.getgrgid_r) else try record(a, Gr, &gr, name.ptr, c.getgrnam_r);
            if (found) |g| try putGroup(a, out, g);
        },
        .shadow => if (c.getspnam(name.ptr)) |s| try putShadow(a, out, s),
        .gshadow => if (c.getsgnam(name.ptr)) |s| try putGshadow(a, out, s),
        .services => {
            const slash = std.mem.indexOfScalar(u8, k, '/');
            const service = try a.dupeSentinel(u8, k[0 .. slash orelse k.len], 0);
            const proto: ?[*:0]const u8 = if (slash) |at| name[at + 1 ..].ptr else null;
            const port = if (decimal(service)) |n| std.math.cast(u16, n) else null;
            const found = if (port) |p| c.getservbyport(std.mem.nativeToBig(u16, p), proto) else c.getservbyname(service.ptr, proto);
            if (found) |s| try putService(a, out, s);
        },
        .protocols => {
            const found = if (leadingNumber(k)) |n| c.getprotobynumber(n) else c.getprotobyname(name.ptr);
            if (found) |p| try putNumbered(a, out, p);
        },
        .rpc => {
            const found = if (leadingNumber(k)) |n| c.getrpcbynumber(n) else c.getrpcbyname(name.ptr);
            if (found) |p| try putNumbered(a, out, p);
        },
        .networks => {
            const found = if (k.len > 0 and std.ascii.isDigit(k[0]))
                c.getnetbyaddr(std.mem.bigToNative(u32, c.inet_addr(name.ptr)), AF_UNSPEC)
            else
                c.getnetbyname(name.ptr);
            if (found) |n| try putNet(a, out, n);
        },
        .ethers => {
            if (c.ether_aton(name.ptr)) |given| {
                const address = given.*;
                var host: [1025]u8 = undefined;
                if (c.ether_ntohost(&host, &address) == 0) try putEther(a, out, &address, std.mem.sliceTo(&host, 0));
            } else {
                var address: [6]u8 = undefined;
                if (c.ether_hostton(name.ptr, &address) == 0) try putEther(a, out, &address, k);
            }
        },
        .aliases => if (c.getaliasbyname(name.ptr)) |e| try putAlias(a, out, e),
        .hosts, .ahosts, .ahostsv4, .ahostsv6, .initgroups, .netgroup => {},
    }
}

fn listed(a: Allocator, out: *Lines, db: Database) Allocator.Error!void {
    switch (db) {
        .passwd => {
            c.setpwent();
            defer c.endpwent();
            try each(a, out, c.getpwent, putPasswd);
        },
        .group => {
            c.setgrent();
            defer c.endgrent();
            try each(a, out, c.getgrent, putGroup);
        },
        .shadow => {
            c.setspent();
            defer c.endspent();
            try each(a, out, c.getspent, putShadow);
        },
        .gshadow => {
            c.setsgent();
            defer c.endsgent();
            try each(a, out, c.getsgent, putGshadow);
        },
        .services => {
            c.setservent(0);
            defer c.endservent();
            try each(a, out, c.getservent, putService);
        },
        .protocols => {
            c.setprotoent(0);
            defer c.endprotoent();
            try each(a, out, c.getprotoent, putNumbered);
        },
        .rpc => {
            c.setrpcent(0);
            defer c.endrpcent();
            try each(a, out, c.getrpcent, putNumbered);
        },
        .networks => {
            c.setnetent(0);
            defer c.endnetent();
            try each(a, out, c.getnetent, putNet);
        },
        .aliases => {
            c.setaliasent();
            defer c.endaliasent();
            try each(a, out, c.getaliasent, putAlias);
        },
        .hosts, .ahosts, .ahostsv4, .ahostsv6, .ethers, .initgroups, .netgroup => {},
    }
}

pub const Triple = struct { host: []const u8, user: []const u8, domain: []const u8 };

/// The members of a netgroup; null when there is no such group.
pub fn netgroup(a: Allocator, name: []const u8) Allocator.Error!?[]const Triple {
    const key = try z(a, name) orelse return null;
    if (c.setnetgrent(key.ptr) == 0) return null;
    defer c.endnetgrent();
    var out: std.ArrayList(Triple) = .empty;
    var host: ?[*:0]u8 = null;
    var user: ?[*:0]u8 = null;
    var domain: ?[*:0]u8 = null;
    while (c.getnetgrent(&host, &user, &domain) != 0) {
        try out.append(a, .{ .host = try a.dupe(u8, text(host)), .user = try a.dupe(u8, text(user)), .domain = try a.dupe(u8, text(domain)) });
    }
    return try out.toOwnedSlice(a);
}
