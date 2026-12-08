// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! The OWNER[:GROUP] operand of chown and chgrp.
//!
//! Written from POSIX.1-2024 chown, the GNU coreutils manual ("chown
//! invocation", "Disambiguating names and IDs"), and the observed behaviour of
//! the previous util-unix build over made-up account databases.

const std = @import("std");
const userdb = @import("userdb.zig");
const num = @import("num.zig");

pub const Mode = enum {
    /// `[OWNER][:GROUP]` (chown, chown --from).
    user_and_group,
    /// The whole text is a user (no group part).
    user_only,
};

pub const ParseError = error{ InvalidSpec, InvalidUser, InvalidGroup };

pub const Parsed = struct {
    uid: ?u32 = null,
    gid: ?u32 = null,
    /// The owner as typed, when it was resolved by name (null for a numeric id
    /// or when no owner was given). Borrows from the spec or the database.
    user_name: ?[]const u8 = null,
    /// The group as typed or, for "OWNER:", the login group's name.
    group_name: ?[]const u8 = null,
    /// A '.' was used as the separator; callers should warn.
    warn_dot: bool = false,
};

/// Text GNU uses for each error ("invalid user" ...).
pub fn errorText(e: ParseError) []const u8 {
    return switch (e) {
        error.InvalidSpec => "invalid spec",
        error.InvalidUser => "invalid user",
        error.InvalidGroup => "invalid group",
    };
}

/// The id that chown(2) reads as "leave unchanged", so it can name nobody.
const unchanged = std.math.maxInt(u32);

/// A decimal id: blanks and one '+' may come first, nothing may follow.
fn numericId(text: []const u8) ?u32 {
    var digits = std.mem.trimStart(u8, text, &std.ascii.whitespace);
    if (std.mem.startsWith(u8, digits, "+")) digits = digits[1..];
    // the integer parser would take a second sign
    if (digits.len == 0 or !std.ascii.isDigit(digits[0])) return null;
    const id = num.parseInt(u32, digits, 10) catch return null;
    return if (id == unchanged) null else id;
}

/// A leading '+' says the text is a number, whatever the database holds.
fn mayBeName(text: []const u8) bool {
    return text.len > 0 and text[0] != '+';
}

fn setUser(db: *const userdb.Db, text: []const u8, out: *Parsed) ParseError!void {
    if (mayBeName(text)) if (db.userByName(text)) |user| {
        // an account with that id is refused, not reread as a number
        if (user.uid == unchanged) return error.InvalidUser;
        out.uid = user.uid;
        out.user_name = text;
        return;
    };
    out.uid = numericId(text) orelse return error.InvalidUser;
}

fn setGroup(db: *const userdb.Db, text: []const u8, out: *Parsed) ParseError!void {
    if (mayBeName(text)) if (db.groupByName(text)) |group| {
        if (group.gid == unchanged) return error.InvalidGroup;
        out.gid = group.gid;
        out.group_name = text;
        return;
    };
    out.gid = numericId(text) orelse return error.InvalidGroup;
}

/// "OWNER:": the owner and the login group the database gives them, which
/// takes a name.
fn setLogin(db: *const userdb.Db, text: []const u8, out: *Parsed) ParseError!void {
    if (!mayBeName(text)) return error.InvalidSpec;
    const user = db.userByName(text) orelse return error.InvalidSpec;
    if (user.uid == unchanged) return error.InvalidUser;
    if (user.gid == unchanged) return error.InvalidGroup;
    out.uid = user.uid;
    out.user_name = text;
    out.gid = user.gid;
    // a group without a name is shown by number
    out.group_name = if (db.groupById(user.gid)) |group| group.name else null;
}

fn parsePair(db: *const userdb.Db, owner: []const u8, group: []const u8) ParseError!Parsed {
    var out: Parsed = .{};
    if (group.len == 0) {
        if (owner.len > 0) try setLogin(db, owner, &out);
    } else {
        if (owner.len > 0) try setUser(db, owner, &out);
        try setGroup(db, group, &out);
    }
    return out;
}

/// Parse `spec`. `db` supplies the user and group names.
pub fn parse(db: *const userdb.Db, spec: []const u8, mode: Mode) ParseError!Parsed {
    if (mode == .user_and_group) {
        if (std.mem.indexOfScalar(u8, spec, ':')) |colon| {
            return parsePair(db, spec[0..colon], spec[colon + 1 ..]);
        }
    }
    var out: Parsed = .{};
    if (spec.len == 0) return out;
    setUser(db, spec, &out) catch |err| {
        // The old "OWNER.GROUP". Names may contain dots, so this comes second,
        // and only the first dot is tried.
        if (mode == .user_only) return err;
        const dot = std.mem.indexOfScalar(u8, spec, '.') orelse return err;
        var pair = parsePair(db, spec[0..dot], spec[dot + 1 ..]) catch return err;
        pair.warn_dot = true;
        return pair;
    };
    return out;
}

/// Parse the operand of chgrp: a group by name or number, or nothing. The
/// result borrows from `spec`.
pub fn parseGroup(db: *const userdb.Db, spec: []const u8) ParseError!Parsed {
    var out: Parsed = .{};
    if (spec.len > 0) try setGroup(db, spec, &out);
    return out;
}

fn tdb() !userdb.Db {
    return userdb.Db.fromText(std.testing.allocator,
        \\alice:x:1000:100::/home/alice:/bin/sh
        \\1234:x:77:77::/:/bin/sh
        \\dot.user:x:2000:2000::/:/bin/sh
        \\nochange:x:4294967295:100::/:/bin/sh
        \\
    ,
        \\users:x:100:
        \\staff:x:50:
        \\4321:x:88:
        \\
    );
}

test "owner only, group only, both" {
    var db = try tdb();
    defer db.deinit();
    const a = try parse(&db, "alice", .user_and_group);
    try std.testing.expectEqual(@as(?u32, 1000), a.uid);
    try std.testing.expectEqual(@as(?u32, null), a.gid);
    try std.testing.expectEqualStrings("alice", a.user_name.?);
    const b = try parse(&db, ":staff", .user_and_group);
    try std.testing.expectEqual(@as(?u32, null), b.uid);
    try std.testing.expectEqual(@as(?u32, 50), b.gid);
    try std.testing.expectEqualStrings("staff", b.group_name.?);
    const c = try parse(&db, "alice:staff", .user_and_group);
    try std.testing.expectEqual(@as(?u32, 1000), c.uid);
    try std.testing.expectEqual(@as(?u32, 50), c.gid);
}

test "OWNER: means the login group; ':' alone changes nothing" {
    var db = try tdb();
    defer db.deinit();
    const a = try parse(&db, "alice:", .user_and_group);
    try std.testing.expectEqual(@as(?u32, 100), a.gid);
    try std.testing.expectEqualStrings("users", a.group_name.?);
    const none = try parse(&db, ":", .user_and_group);
    try std.testing.expectEqual(@as(?u32, null), none.uid);
    try std.testing.expectEqual(@as(?u32, null), none.gid);
    try std.testing.expectError(error.InvalidSpec, parse(&db, "42:", .user_and_group));
}

test "numbers: names win, '+' forces numeric, unknown numbers are ids" {
    var db = try tdb();
    defer db.deinit();
    try std.testing.expectEqual(@as(?u32, 77), (try parse(&db, "1234", .user_and_group)).uid); // user named 1234
    try std.testing.expectEqual(@as(?u32, 1234), (try parse(&db, "+1234", .user_and_group)).uid);
    try std.testing.expectEqual(@as(?u32, 88), (try parse(&db, ":4321", .user_and_group)).gid); // group named 4321
    try std.testing.expectEqual(@as(?u32, 999), (try parse(&db, "999:999", .user_and_group)).uid);
    try std.testing.expectError(error.InvalidUser, parse(&db, "nosuch", .user_and_group));
    try std.testing.expectError(error.InvalidGroup, parse(&db, ":nosuch", .user_and_group));
    try std.testing.expectError(error.InvalidUser, parse(&db, "4294967295", .user_and_group)); // (uid_t)-1
    try std.testing.expectError(error.InvalidUser, parse(&db, "-1", .user_and_group));
    try std.testing.expectEqual(@as(?u32, 4294967294), (try parse(&db, "4294967294", .user_and_group)).uid);
}

test "dot separator: tried only after the whole spec fails as a name" {
    var db = try tdb();
    defer db.deinit();
    const a = try parse(&db, "alice.staff", .user_and_group);
    try std.testing.expect(a.warn_dot);
    try std.testing.expectEqual(@as(?u32, 1000), a.uid);
    try std.testing.expectEqual(@as(?u32, 50), a.gid);
    const d = try parse(&db, "dot.user", .user_and_group); // a user whose name has a dot
    try std.testing.expect(!d.warn_dot);
    try std.testing.expectEqual(@as(?u32, 2000), d.uid);
    try std.testing.expectError(error.InvalidUser, parse(&db, "bob.staff", .user_and_group));
}

test "a name whose id means no change is not usable" {
    var db = try tdb();
    defer db.deinit();
    try std.testing.expectError(error.InvalidUser, parse(&db, "nochange", .user_only));
    try std.testing.expectError(error.InvalidUser, parse(&db, "nochange:staff", .user_and_group));
}

test "user_only treats ':' as part of the name" {
    var db = try tdb();
    defer db.deinit();
    try std.testing.expectError(error.InvalidUser, parse(&db, "alice:staff", .user_only));
    try std.testing.expectEqual(@as(?u32, 1000), (try parse(&db, "alice", .user_only)).uid);
}
