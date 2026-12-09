// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! The addresses of the machine's network interfaces, asked of the kernel over
//! rtnetlink(7): what getifaddrs(3) does, without libc. Linux only.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const Address = struct {
    /// The interface's index and its flags (IFF_*).
    index: u32,
    flags: u32,
    family: enum { ipv4, ipv6 },
    /// The first 4 bytes for IPv4.
    bytes: [16]u8,

    pub fn up(a: Address) bool {
        return a.flags & 1 != 0;
    }

    pub fn loopback(a: Address) bool {
        return a.flags & 8 != 0;
    }

    /// An IPv6 address that is only good on its own link (fe80::/10).
    pub fn linkLocal(a: Address) bool {
        return a.family == .ipv6 and a.bytes[0] == 0xfe and a.bytes[1] & 0xc0 == 0x80;
    }

    /// As inet_ntop(3) writes it.
    pub fn format(a: Address, w: *Io.Writer) Io.Writer.Error!void {
        const b = a.bytes;
        if (a.family == .ipv4) return w.print("{d}.{d}.{d}.{d}", .{ b[0], b[1], b[2], b[3] });
        var g: [8]u16 = undefined;
        for (&g, 0..) |*x, i| x.* = @as(u16, b[2 * i]) << 8 | b[2 * i + 1];
        // The longest run of zero groups, of two or more, becomes "::".
        var best: usize = 0;
        var best_len: usize = 0;
        var i: usize = 0;
        while (i < 8) {
            var n: usize = 0;
            while (i + n < 8 and g[i + n] == 0) n += 1;
            if (n > best_len) {
                best = i;
                best_len = n;
            }
            i += n + 1;
        }
        if (best_len < 2) best_len = 0;
        // Addresses that carry an IPv4 one show it dotted.
        const dotted = best == 0 and best_len > 0 and (best_len == 6 or (best_len == 5 and g[5] == 0xffff));
        const groups: usize = if (dotted) 6 else 8;
        i = 0;
        while (i < groups) {
            if (best_len > 0 and i == best) {
                try w.writeAll("::");
                i += best_len;
                continue;
            }
            if (i > 0 and !(best_len > 0 and i == best + best_len)) try w.writeByte(':');
            try w.print("{x}", .{g[i]});
            i += 1;
        }
        if (dotted) {
            if (!(best + best_len == 6)) try w.writeByte(':');
            try w.print("{d}.{d}.{d}.{d}", .{ b[12], b[13], b[14], b[15] });
        }
    }
};

pub const Error = error{ OutOfMemory, Unsupported, PermissionDenied, Unexpected };

const get_link = 18;
const new_link = 16;
const get_address = 22;
const new_address = 20;
const message_error = 2;
const message_done = 3;

const Link = struct { index: u32, flags: u32 };

/// Every address, in the kernel's order (IPv4 before IPv6). Free the slice.
pub fn list(gpa: Allocator) Error![]Address {
    if (comptime builtin.os.tag != .linux) return error.Unsupported;
    const rc = linux.socket(linux.AF.NETLINK, linux.SOCK.RAW | linux.SOCK.CLOEXEC, 0);
    switch (linux.errno(rc)) {
        .SUCCESS => {},
        .PERM, .ACCES => return error.PermissionDenied,
        .AFNOSUPPORT, .PROTONOSUPPORT => return error.Unsupported,
        else => return error.Unexpected,
    }
    const fd: linux.fd_t = @intCast(rc);
    defer _ = linux.close(fd);

    var links: std.ArrayList(Link) = .empty;
    defer links.deinit(gpa);
    var out: std.ArrayList(Address) = .empty;
    errdefer out.deinit(gpa);
    for ([_]u16{ get_link, get_address }, 1..) |kind, seq| {
        // struct nlmsghdr, then a struct ifinfomsg or ifaddrmsg of zeros.
        var request: [32]u8 = @splat(0);
        const len: u32 = if (kind == get_link) 32 else 24;
        std.mem.writeInt(u32, request[0..4], len, .native);
        std.mem.writeInt(u16, request[4..6], kind, .native);
        std.mem.writeInt(u16, request[6..8], 0x301, .native); // REQUEST | DUMP
        std.mem.writeInt(u32, request[8..12], @intCast(seq), .native);
        if (linux.errno(linux.sendto(fd, &request, len, 0, null, 0)) != .SUCCESS) return error.Unexpected;
        var buf: [32 * 1024]u8 align(4) = undefined;
        while (true) {
            const got = linux.recvfrom(fd, &buf, buf.len, 0, null, null);
            switch (linux.errno(got)) {
                .SUCCESS => {},
                .INTR => continue,
                else => return error.Unexpected,
            }
            if (got == 0) return error.Unexpected;
            if (try parse(gpa, buf[0..got], &links, &out)) break;
        }
    }
    return out.toOwnedSlice(gpa);
}

fn int(comptime T: type, data: []const u8, at: usize) T {
    return std.mem.readInt(T, data[at..][0..@sizeOf(T)], .native);
}

/// Take in the messages of one datagram. True at the end of a dump.
fn parse(gpa: Allocator, data: []const u8, links: *std.ArrayList(Link), out: *std.ArrayList(Address)) Error!bool {
    var at: usize = 0;
    while (at + 16 <= data.len) {
        const len = int(u32, data, at);
        if (len < 16 or len > data.len - at) return error.Unexpected;
        const kind = int(u16, data, at + 4);
        const body = data[at + 16 .. at + len];
        at += std.mem.alignForward(usize, len, 4);
        switch (kind) {
            message_done => return true,
            message_error => return error.Unexpected,
            new_link => if (body.len >= 16) try links.append(gpa, .{ .index = int(u32, body, 4), .flags = int(u32, body, 8) }),
            new_address => if (body.len >= 8) {
                const family = body[0];
                const size: usize = if (family == linux.AF.INET) 4 else if (family == linux.AF.INET6) 16 else continue;
                const index = int(u32, body, 4);
                // IFA_LOCAL is this end of a point-to-point link; without it,
                // IFA_ADDRESS is the interface's own.
                var local: ?[]const u8 = null;
                var plain: ?[]const u8 = null;
                var a: usize = 8;
                while (a + 4 <= body.len) {
                    const alen = int(u16, body, a);
                    if (alen < 4 or alen > body.len - a) break;
                    const value = body[a + 4 .. a + alen];
                    switch (int(u16, body, a + 2)) {
                        1 => plain = value,
                        2 => local = value,
                        else => {},
                    }
                    a += std.mem.alignForward(usize, alen, 4);
                }
                const value = local orelse plain orelse continue;
                if (value.len != size) continue;
                var address: Address = .{ .index = index, .flags = 0, .family = if (size == 4) .ipv4 else .ipv6, .bytes = @splat(0) };
                @memcpy(address.bytes[0..size], value);
                for (links.items) |l| {
                    if (l.index == index) address.flags = l.flags;
                }
                try out.append(gpa, address);
            },
            else => {},
        }
    }
    return false;
}

test "addresses are written as inet_ntop writes them" {
    const cases = [_]struct { b: [16]u8, text: []const u8 }{
        .{ .b = @splat(0), .text = "::" },
        .{ .b = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 }, .text = "::1" },
        .{ .b = .{ 0x20, 1, 0xd, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 }, .text = "2001:db8::1" },
        .{ .b = .{ 0xfd, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0 }, .text = "fd00:0:0:1::" },
        .{ .b = .{ 0x20, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 1, 0, 1, 0, 1 }, .text = "2001:0:1:0:1:1:1:1" },
        .{ .b = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 192, 0, 2, 1 }, .text = "::ffff:192.0.2.1" },
    };
    var buf: [64]u8 = undefined;
    for (cases) |c| {
        const a: Address = .{ .index = 1, .flags = 1, .family = .ipv6, .bytes = c.b };
        try std.testing.expectEqualStrings(c.text, try std.fmt.bufPrint(&buf, "{f}", .{a}));
    }
}

test "a truncated or lying message is an error, not a read past the end" {
    const gpa = std.testing.allocator;
    var links: std.ArrayList(Link) = .empty;
    var out: std.ArrayList(Address) = .empty;
    var msg: [16]u8 = @splat(0);
    std.mem.writeInt(u32, msg[0..4], 400, .native);
    try std.testing.expectError(error.Unexpected, parse(gpa, &msg, &links, &out));
}

test "the loopback address is listed" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const all = list(std.testing.allocator) catch return error.SkipZigTest;
    defer std.testing.allocator.free(all);
    var found = false;
    for (all) |a| {
        if (a.loopback() and a.family == .ipv4 and a.bytes[0] == 127) found = true;
    }
    try std.testing.expect(found);
}
