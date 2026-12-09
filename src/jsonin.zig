// SPDX-License-Identifier: GPL-3.0-or-later
//! `--json-in`: the files a command works on, taken from JSON records on
//! standard input (docs/decisions/0007-json-output.md). Never guessed: only the
//! option makes a command read its input this way.
//!
//! Every record is checked before the first file is touched, so a bad input
//! changes nothing.
//!
//! The same rules as util-core's src/jsonin.zig; keep the two alike.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cli = @import("cli.zig");

/// More input than this is refused.
const max_input = 1 << 28;

pub const Failure = struct {
    /// The record, counted from 1; 0 when the input as a whole is at fault.
    record: usize = 0,
    reason: []const u8,
};

pub const Result = union(enum) { names: [][]const u8, failure: Failure };

/// The names in `text`, one JSON array of records or one record per line.
/// `changes`: the command alters or removes files, so a name that may not be
/// the real one is refused. Allocate with an arena.
pub fn parse(arena: Allocator, text: []const u8, changes: bool) Allocator.Error!Result {
    var names: std.ArrayList([]const u8) = .empty;
    const trimmed = std.mem.trim(u8, text, " \t\r\n");
    var record: usize = 0;
    if (std.mem.startsWith(u8, trimmed, "[")) {
        const value = std.json.parseFromSliceLeaky(std.json.Value, arena, trimmed, .{}) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return .{ .failure = .{ .reason = "invalid JSON" } },
        };
        if (value != .array) return .{ .failure = .{ .reason = "invalid JSON" } };
        for (value.array.items) |item| {
            record += 1;
            if (try add(arena, &names, item, changes)) |reason| return .{ .failure = .{ .record = record, .reason = reason } };
        }
    } else {
        var lines = std.mem.splitScalar(u8, trimmed, '\n');
        while (lines.next()) |line| {
            if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
            record += 1;
            const value = std.json.parseFromSliceLeaky(std.json.Value, arena, line, .{}) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return .{ .failure = .{ .record = record, .reason = "invalid JSON" } },
            };
            if (try add(arena, &names, value, changes)) |reason| return .{ .failure = .{ .record = record, .reason = reason } };
        }
    }
    return .{ .names = names.items };
}

/// Take the file of one record into `names`; the reason when it cannot.
fn add(arena: Allocator, names: *std.ArrayList([]const u8), value: std.json.Value, changes: bool) Allocator.Error!?[]const u8 {
    if (value != .object) return "not an object";
    // a sum names no file, whatever else it says
    if (value.object.get("total")) |total| if (total == .bool and total.bool) return null;
    var name: []const u8 = undefined;
    if (value.object.get("path_bytes")) |hex| {
        if (hex != .string or hex.string.len % 2 != 0) return "bad path_bytes";
        const bytes = try arena.alloc(u8, hex.string.len / 2);
        name = std.fmt.hexToBytes(bytes, hex.string) catch return "bad path_bytes";
    } else {
        const path = value.object.get("path") orelse return "no path";
        if (path != .string) return "no path";
        name = path.string;
        if (changes and std.mem.indexOf(u8, name, "\u{FFFD}") != null) return "path is not the file's exact name and there is no path_bytes";
    }
    if (name.len == 0) return "empty path";
    if (std.mem.indexOfScalar(u8, name, 0) != null) return "path holds a NUL byte";
    // a file called "-" is not standard input
    try names.append(arena, if (std.mem.eql(u8, name, "-")) "./-" else name);
    return null;
}

pub const Names = struct {
    arena: std.heap.ArenaAllocator,
    list: [][]const u8,

    pub fn deinit(n: *Names) void {
        n.arena.deinit();
    }
};

/// For a command given `--json-in`: refuse file `operands` beside it, then read
/// standard input. Null means a diagnostic was written and the command fails.
/// An empty list means there is nothing to do.
pub fn readNames(ctx: cli.Context, operands: []const []const u8, changes: bool) ?Names {
    if (operands.len > 0) {
        cli.warn(ctx, "extra operand {f}\nfile operands cannot be combined with --json-in\nTry '{s} --help' for more information.", .{ cli.quoteaf(operands[0]), ctx.name });
        return null;
    }
    var arena = std.heap.ArenaAllocator.init(ctx.gpa);
    var buffer: [4096]u8 = undefined;
    var reader = Io.File.stdin().readerStreaming(ctx.io, &buffer);
    const text = reader.interface.allocRemaining(arena.allocator(), .limited(max_input)) catch |e| {
        cli.warn(ctx, "--json-in: {s}", .{switch (e) {
            error.OutOfMemory => "memory exhausted",
            error.StreamTooLong => "input too large",
            error.ReadFailed => "read error",
        }});
        arena.deinit();
        return null;
    };
    const result = parse(arena.allocator(), text, changes) catch {
        cli.warn(ctx, "--json-in: memory exhausted", .{});
        arena.deinit();
        return null;
    };
    switch (result) {
        .names => |list| return .{ .arena = arena, .list = list },
        .failure => |f| {
            if (f.record == 0) cli.warn(ctx, "--json-in: {s}", .{f.reason}) else cli.warn(ctx, "--json-in: record {d}: {s}", .{ f.record, f.reason });
            arena.deinit();
            return null;
        },
    }
}

/// What a command holds on to while it works on names read from its input.
pub const Held = struct {
    names: ?Names = null,

    pub fn deinit(h: *Held) void {
        if (h.names) |*n| n.deinit();
    }

    /// `read`, keeping the memory until `deinit`.
    pub fn read(h: *Held, ctx: cli.Context, operands: []const []const u8, changes: bool) ?[][]const u8 {
        h.names = readNames(ctx, operands, changes) orelse return null;
        return h.names.?.list;
    }
};

fn expectNames(text: []const u8, changes: bool, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const got = (try parse(arena.allocator(), text, changes)).names;
    try std.testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try std.testing.expectEqualStrings(w, g);
}

fn expectFailure(text: []const u8, record: usize) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqual(record, (try parse(arena.allocator(), text, true)).failure.record);
}

test "jsonin: arrays, lines, bytes, totals and odd names" {
    try expectNames("", true, &.{});
    try expectNames(" \n", true, &.{});
    try expectNames("[]\n", true, &.{});
    try expectNames("[\n{\"path\":\"a b\",\"size\":1},\n{\"path\":\"-\"}\n]\n", true, &.{ "a b", "./-" });
    try expectNames("{\"path\":\"x\\ny\"}\n\n{\"path\":\"total\",\"total\":true}\n{\"path\":\"q\",\"total\":false}\n", true, &.{ "x\ny", "q" });
    try expectNames("{\"path\":\"b\\ufffd\",\"path_bytes\":\"62ff\"}", true, &.{"b\xff"});
    try expectNames("{\"path\":\"b\\ufffd\"}", false, &.{"b\u{FFFD}"});
}

test "jsonin: what is refused" {
    try expectFailure("name\n", 1);
    try expectFailure("[{\"path\":\"a\"},", 0);
    try expectFailure("{\"path\":\"a\"}\n{\"name\":\"b\"}\n", 2);
    try expectFailure("{\"path\":null}", 1);
    try expectFailure("{\"path\":\"\"}", 1);
    try expectFailure("{\"path\":\"a\\u0000b\"}", 1);
    try expectFailure("{\"path\":\"b\\ufffd\"}", 1);
    try expectFailure("{\"path_bytes\":\"6\"}", 1);
    try expectFailure("{\"path_bytes\":\"zz\"}", 1);
    try expectFailure("[\"a\"]", 1);
    try expectFailure("\"a\"", 1);
}
