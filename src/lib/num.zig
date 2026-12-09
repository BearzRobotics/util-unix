// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! Number parsing for what users and system files say.
//! `std.fmt.parseInt` accepts `_` between digits, as in Zig source, so that
//! "7_77" would be a file mode and "1_000" a user id or a process to kill.
//! Use this instead for any text that is not Zig.

const std = @import("std");

/// `std.fmt.parseInt`, with `_` an invalid character.
pub fn parseInt(comptime T: type, text: []const u8, base: u8) std.fmt.ParseIntError!T {
    if (std.mem.indexOfScalar(u8, text, '_') != null) return error.InvalidCharacter;
    return std.fmt.parseInt(T, text, base);
}

/// A C integer constant taken apart: an optional sign, then `0x` for base 16 or
/// a leading `0` for base 8. The digits are not checked; a lone "0" and "0x"
/// are base 10 and 8, with the digits "0" and "x". Blanks are the caller's.
pub const Prefixed = struct { negative: bool, base: u8, digits: []const u8 };

pub fn splitPrefix(text: []const u8) Prefixed {
    var t = text;
    var negative = false;
    if (t.len > 0 and (t[0] == '-' or t[0] == '+')) {
        negative = t[0] == '-';
        t = t[1..];
    }
    if (t.len > 2 and t[0] == '0' and (t[1] == 'x' or t[1] == 'X')) return .{ .negative = negative, .base = 16, .digits = t[2..] };
    if (t.len > 1 and t[0] == '0') return .{ .negative = negative, .base = 8, .digits = t[1..] };
    return .{ .negative = negative, .base = 10, .digits = t };
}

test "the sign and base of a C integer constant" {
    const t = std.testing;
    const cases = [_]struct { []const u8, bool, u8, []const u8 }{
        .{ "12", false, 10, "12" }, .{ "-0x1F", true, 16, "1F" }, .{ "+017", false, 8, "17" },
        .{ "0", false, 10, "0" },   .{ "0x", false, 8, "x" },     .{ "-", true, 10, "" },
        .{ "", false, 10, "" },
    };
    for (cases) |c| {
        const got = splitPrefix(c[0]);
        try t.expectEqual(c[1], got.negative);
        try t.expectEqual(c[2], got.base);
        try t.expectEqualStrings(c[3], got.digits);
    }
}

test "underscores are not digits" {
    const t = std.testing;
    try t.expectEqual(@as(u16, 0o755), try parseInt(u16, "755", 8));
    try t.expectEqual(@as(i32, -12), try parseInt(i32, "-12", 10));
    for ([_][]const u8{ "7_55", "0_0", "1_000", "_1", "1_" }) |s| {
        try t.expectError(error.InvalidCharacter, parseInt(u32, s, 10));
    }
    try t.expectError(error.Overflow, parseInt(u8, "256", 10));
}
