// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! The emacs mode's keys. Part of readline.zig: these are
//! methods of `Editor`, which declares each under its own name.

const std = @import("std");
const rl = @import("../readline.zig");
const Editor = rl.Editor;
const Key = rl.Key;
const addDigit = rl.addDigit;
const isBlank = rl.isBlank;
const max_copies = rl.max_copies;

pub fn emacsKey(self: *Editor, k: Key) void {
    const n = self.arg orelse 1;
    var after: After = .{};
    if (k.kind != .char) {
        after.redraw = namedKey(self, k.kind, n);
    } else if (k.alt) {
        if (k.cp >= '0' and k.cp <= '9') {
            self.arg = addDigit(self.arg, k.cp - '0');
            return;
        }
        self.emacsMeta(k.cp, &after.keep_kill, &after.keep_yank);
    } else if (k.cp >= 32 and k.cp != 127) {
        selfInsert(self, k.cp, n);
        return;
    } else {
        after = controlKey(self, k.cp, n) orelse return;
    }
    self.arg = null;
    self.last_was_kill = after.keep_kill;
    self.last_was_yank = after.keep_yank;
    self.last_was_insert = false;
    if (after.redraw and self.status == .more) self.redraw();
}

/// What a key leaves behind for the next one, and whether the line is to be
/// drawn again.
const After = struct {
    redraw: bool = true,
    /// A kill: the next one adds to what it saved.
    keep_kill: bool = false,
    /// A yank: M-y may replace what it put in.
    keep_yank: bool = false,
};

/// A character that stands for itself, as many times as the numeric argument says.
fn selfInsert(self: *Editor, c: u21, n: usize) void {
    if (self.arg != null) {
        for (0..@min(n, max_copies)) |_| self.insertCp(c);
    } else self.insertCp(c);
    self.arg = null;
    self.last_was_kill = false;
    self.last_was_yank = false;
    self.last_was_insert = true;
}

/// Arrows and the other keys that are not characters. True when the line is to
/// be drawn again.
fn namedKey(self: *Editor, kind: rl.KeyKind, n: usize) bool {
    switch (kind) {
        .up => self.historyMove(-@as(isize, @intCast(n))),
        .down => self.historyMove(@intCast(n)),
        .left => back(self, n),
        .right => forward(self, n),
        .home => self.cur = 0,
        .end => self.cur = self.buf.items.len,
        .delete => deleteForward(self, n),
        .ctrl_left => self.cur = self.wordBack(self.cur),
        .ctrl_right => self.cur = self.wordFwd(self.cur),
        .page_up => self.historyLoad(0),
        .page_down => self.historyLoad(self.history.len),
        .insert, .none, .paste_begin, .paste_end => return false,
        .char => unreachable,
    }
    return true;
}

/// A control character (or DEL). Null when there is nothing more to do: the
/// line is finished, or memory ran out.
fn controlKey(self: *Editor, c: u21, n: usize) ?After {
    switch (c) {
        1 => self.cur = 0, // C-a
        2 => back(self, n), // C-b
        3 => { // C-c
            self.status = .interrupted;
            return null;
        },
        4 => { // C-d
            if (self.buf.items.len == 0) {
                self.status = .eof;
                return null;
            }
            deleteForward(self, n);
        },
        5 => self.cur = self.buf.items.len, // C-e
        6 => forward(self, n), // C-f
        7, 24, 27 => return .{ .redraw = false }, // C-g; the C-x prefix (ignored); ESC
        8, 127 => { // C-h, DEL
            self.pushUndo();
            for (0..n) |_| {
                const previous = self.prevBoundary(self.cur);
                self.deleteRange(previous, self.cur);
            }
        },
        9 => self.complete(),
        10, 13 => {
            self.status = .accepted;
            return null;
        },
        11 => return if (killToEnd(self)) .{ .keep_kill = true } else null, // C-k
        12 => { // C-l
            self.term.write(self.term.ctx, "\x1b[H\x1b[2J");
            self.rendered = false;
            self.cur_row = 0;
        },
        14 => self.historyMove(@intCast(n)), // C-n
        16 => self.historyMove(-@as(isize, @intCast(n))), // C-p
        17, 22 => { // C-q, C-v
            self.quoted_next = true;
            return .{ .redraw = false };
        },
        18 => self.startSearch(false),
        19 => self.startSearch(true),
        20 => { // C-t
            self.pushUndo();
            self.transpose();
        },
        21 => return if (killToStart(self)) .{ .keep_kill = true } else null, // C-u
        23 => return if (killBlankWordBack(self)) .{ .keep_kill = true } else null, // C-w
        25 => return .{ .keep_yank = yank(self) }, // C-y
        31 => self.undoOne(), // C-_
        else => {
            self.alert();
            return .{ .redraw = false };
        },
    }
    return .{};
}

fn back(self: *Editor, n: usize) void {
    for (0..n) |_| self.cur = self.prevBoundary(self.cur);
}

fn forward(self: *Editor, n: usize) void {
    for (0..n) |_| self.cur = self.nextBoundary(self.cur);
}

fn deleteForward(self: *Editor, n: usize) void {
    self.pushUndo();
    for (0..n) |_| self.deleteRange(self.cur, self.nextBoundary(self.cur));
}

/// The kills save what they remove; false when there was no memory to.
fn killToEnd(self: *Editor) bool {
    self.pushUndo();
    const removed = self.gpa.dupe(u8, self.buf.items[self.cur..]) catch return false;
    defer self.gpa.free(removed);
    self.killText(removed, true, false);
    self.buf.shrinkRetainingCapacity(self.cur);
    return true;
}

fn killToStart(self: *Editor) bool {
    self.pushUndo();
    const removed = self.gpa.dupe(u8, self.buf.items[0..self.cur]) catch return false;
    defer self.gpa.free(removed);
    self.killText(removed, false, true);
    self.deleteRange(0, self.cur);
    self.cur = 0;
    return true;
}

/// The word before the cursor, a word being what blanks bound.
fn killBlankWordBack(self: *Editor) bool {
    self.pushUndo();
    var start = self.cur;
    const line = self.buf.items;
    while (start > 0 and isBlank(line[start - 1])) start -= 1;
    while (start > 0 and !isBlank(line[start - 1])) start -= 1;
    const removed = self.gpa.dupe(u8, line[start..self.cur]) catch return false;
    defer self.gpa.free(removed);
    self.killText(removed, false, true);
    self.deleteRange(start, self.cur);
    return true;
}

/// Put in what was last killed; false when nothing has been.
fn yank(self: *Editor) bool {
    if (self.kills.items.len == 0) return false;
    self.pushUndo();
    const text = self.kills.items[self.yank_idx];
    self.insertBytes(text);
    self.yank_len = text.len;
    return true;
}

pub fn emacsMeta(self: *Editor, c: u21, keep_kill: *bool, keep_yank: *bool) void {
    const n = self.arg orelse 1;
    if (c >= '0' and c <= '9') {
        self.arg = addDigit(self.arg, c - '0');
        return;
    }
    switch (c) {
        'b' => for (0..n) |_| {
            self.cur = self.wordBack(self.cur);
        },
        'f' => for (0..n) |_| {
            self.cur = self.wordFwd(self.cur);
        },
        'd' => {
            self.pushUndo();
            const e = self.wordFwd(self.cur);
            const t = self.gpa.dupe(u8, self.buf.items[self.cur..e]) catch return;
            defer self.gpa.free(t);
            self.killText(t, true, false);
            self.deleteRange(self.cur, e);
            keep_kill.* = true;
        },
        127, 8 => {
            self.pushUndo();
            const b = self.wordBack(self.cur);
            const t = self.gpa.dupe(u8, self.buf.items[b..self.cur]) catch return;
            defer self.gpa.free(t);
            self.killText(t, false, true);
            self.deleteRange(b, self.cur);
            keep_kill.* = true;
        },
        'y' => if (self.last_was_yank and self.kills.items.len > 1) {
            const start = self.cur - self.yank_len;
            self.deleteRange(start, self.cur);
            self.yank_idx = if (self.yank_idx == 0) self.kills.items.len - 1 else self.yank_idx - 1;
            const y = self.kills.items[self.yank_idx];
            self.insertBytes(y);
            self.yank_len = y.len;
            // another M-y goes further round the ring
            keep_yank.* = true;
        },
        'u', 'l', 'c' => {
            self.pushUndo();
            const e = self.wordFwd(self.cur);
            var p = self.cur;
            var first = true;
            while (p < e) : (p += 1) {
                const ch = self.buf.items[p];
                if (!std.ascii.isAlphabetic(ch)) continue;
                self.buf.items[p] = switch (c) {
                    'u' => std.ascii.toUpper(ch),
                    'l' => std.ascii.toLower(ch),
                    else => if (first) std.ascii.toUpper(ch) else std.ascii.toLower(ch),
                };
                first = false;
            }
            self.cur = e;
        },
        't' => {
            self.pushUndo();
            self.transposeWords();
        },
        '<' => self.historyLoad(0),
        '>' => self.historyLoad(self.history.len),
        '.', '_' => {
            if (self.history.len > 0) {
                const last = self.history[self.history.len - 1];
                const t = std.mem.trimEnd(u8, last, " \t\n");
                const st = if (std.mem.lastIndexOfAny(u8, t, " \t")) |i| i + 1 else 0;
                self.pushUndo();
                self.insertBytes(t[st..]);
            }
        },
        '?' => self.listCompletions(),
        '#' => {
            self.pushUndo();
            self.insertBytesAt(0, "#");
            self.status = .accepted;
        },
        '\\' => {},
        else => self.alert(),
    }
}

pub fn transpose(self: *Editor) void {
    const s = self.buf.items;
    if (s.len < 2) return;
    var pos = self.cur;
    if (pos >= s.len) pos = self.prevBoundary(s.len);
    if (pos == 0) return;
    const a0 = self.prevBoundary(pos);
    const b1 = self.nextBoundary(pos);
    const ta = self.gpa.dupe(u8, s[a0..pos]) catch return;
    defer self.gpa.free(ta);
    const tb = self.gpa.dupe(u8, s[pos..b1]) catch return;
    defer self.gpa.free(tb);
    @memcpy(self.buf.items[a0 .. a0 + tb.len], tb);
    @memcpy(self.buf.items[a0 + tb.len .. b1], ta);
    self.cur = b1;
}

pub fn transposeWords(self: *Editor) void {
    const s = self.buf.items;
    const b2 = self.wordFwd(self.cur);
    const a2 = self.wordBack(b2);
    const a1 = self.wordBack(a2);
    if (a1 == a2 or a2 >= b2) return;
    const e1 = self.wordFwd(a1);
    // with nothing but blanks or punctuation before the word, `a1` leads
    // forward into that same word: there is nothing to swap it with
    if (e1 > a2) return;
    const w1 = self.gpa.dupe(u8, s[a1..e1]) catch return;
    defer self.gpa.free(w1);
    const mid = self.gpa.dupe(u8, s[e1..a2]) catch return;
    defer self.gpa.free(mid);
    const w2 = self.gpa.dupe(u8, s[a2..b2]) catch return;
    defer self.gpa.free(w2);
    const joined = std.mem.concat(self.gpa, u8, &.{ w2, mid, w1 }) catch return;
    defer self.gpa.free(joined);
    @memcpy(self.buf.items[a1..b2], joined);
    self.cur = b2;
}
