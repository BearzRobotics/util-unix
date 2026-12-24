// SPDX-License-Identifier: GPL-3.0-or-later
//! chcon: thin wrapper over `util_unix.chcon`.
//!
//! References: GNU coreutils 9.7 "chcon invocation". Exit status 0 on success,
//! 1 on any failure (usage errors included).

const std = @import("std");
const Io = std.Io;
const uu = @import("util_unix");
const chcon = uu.chcon;
const cli = @import("../cli.zig");
const jsonin = @import("../jsonin.zig");

const Opt = enum { dereference, no_dereference, no_preserve_root, preserve_root, recursive, reference, verbose, user, role, type, range, json_in, help, version };
const long_options = [_]cli.Long(Opt){
    .{ .name = "dereference", .tag = .dereference },
    .{ .name = "no-dereference", .tag = .no_dereference },
    .{ .name = "no-preserve-root", .tag = .no_preserve_root },
    .{ .name = "preserve-root", .tag = .preserve_root },
    .{ .name = "recursive", .tag = .recursive },
    .{ .name = "reference", .tag = .reference, .value = true },
    .{ .name = "verbose", .tag = .verbose },
    .{ .name = "user", .tag = .user, .value = true },
    .{ .name = "role", .tag = .role, .value = true },
    .{ .name = "type", .tag = .type, .value = true },
    .{ .name = "range", .tag = .range, .value = true },
    .{ .name = "json-in", .tag = .json_in },
    .{ .name = "help", .tag = .help },
    .{ .name = "version", .tag = .version },
};

pub fn main(ctx: cli.Context) u8 {
    var recurse = false;
    var verbose = false;
    var dereference: ?bool = null;
    var traversal: chcon.Traversal = .physical;
    var preserve_root = false;
    var reference: ?[]const u8 = null;
    var json_in = false;
    var comps: uu.selinux.Components = .{};
    var operands = std.ArrayList([]const u8).empty;
    defer operands.deinit(ctx.gpa);

    var i: usize = 0;
    var only_operands = false;
    while (i < ctx.args.len) : (i += 1) {
        const a: []const u8 = ctx.args[i];
        if (only_operands or a.len < 2 or a[0] != '-') {
            if (cli.posixlyCorrect(ctx)) only_operands = true;
            operands.append(ctx.gpa, a) catch return cli.oom(ctx, 1);
            continue;
        }
        if (std.mem.eql(u8, a, "--")) {
            only_operands = true;
            continue;
        }
        if (a[1] == '-') {
            const result = cli.longOption(Opt, &long_options, ctx.args, &i);
            const option = switch (result) {
                .option => |o| o,
                else => {
                    cli.badLongOption(ctx, a, &long_options, result);
                    return 1;
                },
            };
            const value = option.value;
            switch (option.tag) {
                .dereference => dereference = true,
                .no_dereference => dereference = false,
                .no_preserve_root => preserve_root = false,
                .preserve_root => preserve_root = true,
                .reference => reference = value,
                .recursive => recurse = true,
                .verbose => verbose = true,
                .user => comps.user = value,
                .role => comps.role = value,
                .type => comps.type = value,
                .range => comps.range = value,
                .json_in => json_in = true,
                .help => return if (cli.writeStdout(ctx, help_text)) 0 else 1,
                .version => return if (cli.printVersion(ctx)) 0 else 1,
            }
            continue;
        }
        var j: usize = 1;
        while (j < a.len) : (j += 1) {
            const c = a[j];
            switch (c) {
                'R' => recurse = true,
                'h' => dereference = false,
                'v' => verbose = true,
                'H' => traversal = .command_line,
                'L' => traversal = .logical,
                'P' => traversal = .physical,
                'u', 'r', 't', 'l' => {
                    const value: []const u8 = if (j + 1 < a.len) a[j + 1 ..] else blk: {
                        i += 1;
                        if (i >= ctx.args.len) {
                            cli.warn(ctx, "option requires an argument -- '{c}'\nTry '{s} --help' for more information.", .{ c, ctx.name });
                            return 1;
                        }
                        break :blk ctx.args[i];
                    };
                    switch (c) {
                        'u' => comps.user = value,
                        'r' => comps.role = value,
                        't' => comps.type = value,
                        else => comps.range = value,
                    }
                    j = a.len;
                },
                else => {
                    cli.invalidShort(ctx, c);
                    return 1;
                },
            }
        }
    }

    if (recurse) {
        if (traversal == .physical) {
            if (dereference == true) {
                cli.warn(ctx, "-R --dereference requires either -H or -L", .{});
                return 1;
            }
            dereference = false;
        } else if (dereference == false) {
            // following links and changing them are at odds (GNU, chcon only)
            cli.warn(ctx, "-R -h requires -P", .{});
            return 1;
        }
    } else traversal = .physical;
    const follow = dereference != false;

    var rest: []const []const u8 = operands.items;
    var full: ?[]u8 = null;
    defer if (full) |f| ctx.gpa.free(f);
    var target: chcon.Target = undefined;

    if (reference) |ref| {
        if (rest.len == 0 and !json_in) return missing(ctx, null);
        full = uu.selinux.getFileContext(ctx.gpa, ref, true) catch |e| {
            cli.warn(ctx, "failed to get security context of {f}: {s}", .{ cli.quoteaf(ref), contextErrText(e) });
            return 1;
        };
        // after the reference was read, as GNU
        if (comps.any()) {
            cli.warn(ctx, "conflicting security context specifiers given\nTry '{s} --help' for more information.", .{ctx.name});
            return 1;
        }
        target = .{ .full = full.? };
    } else if (comps.any()) {
        if (rest.len == 0 and !json_in) return missing(ctx, null);
        target = .{ .partial = comps };
    } else {
        if (rest.len == 0) return missing(ctx, null);
        const context = rest[0];
        rest = rest[1..];
        if (rest.len == 0 and !json_in) return missing(ctx, context);
        target = .{ .full = context };
    }

    var opts: chcon.Options = .{
        .target = target,
        .recurse = recurse,
        .traversal = traversal,
        .dereference = follow,
        .verbose = verbose,
        .reporter = undefined,
    };
    if (recurse and preserve_root) {
        opts.preserve_root = uu.fsown.statAt(Io.Dir.cwd(), "/", true) catch |e| {
            cli.warn(ctx, "failed to get attributes of {f}: {s}", .{ cli.quoteaf("/"), cli.errText(e) });
            return 1;
        };
    }
    // the context stays an argument; only the files come from the records
    var held: jsonin.Held = .{};
    defer held.deinit();
    if (json_in) rest = held.read(ctx, rest, true) orelse return 1;
    var rep: Reporter = .{ .ctx = ctx };
    opts.reporter = .{ .context = &rep, .on_event = Reporter.onEvent };
    const ok = chcon.run(ctx.io, ctx.gpa, opts, rest) catch {
        cli.warn(ctx, "memory exhausted", .{});
        return 1;
    };
    if (rep.write_error) |e| {
        cli.writeError(ctx, e);
        return 1;
    }
    return if (ok) 0 else 1;
}

fn missing(ctx: cli.Context, after: ?[]const u8) u8 {
    if (after) |a| {
        cli.warn(ctx, "missing operand after {f}\nTry '{s} --help' for more information.", .{ cli.quoteaf(a), ctx.name });
    } else {
        cli.warn(ctx, "missing operand\nTry '{s} --help' for more information.", .{ctx.name});
    }
    return 1;
}

fn contextErrText(e: anyerror) []const u8 {
    return switch (e) {
        error.OutOfMemory => "Cannot allocate memory",
        else => uu.selinux.describe(@errorCast(e)),
    };
}

/// Formats engine events as GNU's messages.
const Reporter = struct {
    ctx: cli.Context,
    write_error: ?anyerror = null,

    fn onEvent(context: ?*anyopaque, ev: chcon.Event) void {
        const r: *Reporter = @ptrCast(@alignCast(context.?));
        const ctx = r.ctx;
        switch (ev) {
            .changing => |path| {
                _ = cli.print(ctx.io, .stdout(), "changing security context of {f}\n", .{cli.quoteaf(path)});
            },
            .problem => |p| {
                const cause: []const u8 = if (p.cause) |c| causeText(c) else "";
                switch (p.kind) {
                    .cannot_access => cli.warn(ctx, "cannot access {f}: {s}", .{ cli.quoteaf(p.path), cause }),
                    .cannot_read_directory => cli.warn(ctx, "cannot read directory {f}: {s}", .{ cli.quoteaf(p.path), cause }),
                    .read_failed => cli.warn(ctx, "fts_read failed: {s}", .{cause}),
                    .dangerous_root => {
                        cli.warn(ctx, "it is dangerous to operate recursively on {f}", .{cli.quoteaf(p.path)});
                        cli.warn(ctx, "use --no-preserve-root to override this failsafe", .{});
                    },
                    .unlabeled => cli.warn(ctx, "can't apply partial context to unlabeled file {f}", .{cli.quoteaf(p.name)}),
                    .get_failed => cli.warn(ctx, "failed to get security context of {f}: {s}", .{ cli.quoteaf(p.name), cause }),
                    .create_failed => cli.warn(ctx, "failed to create security context: {f}: {s}", .{ cli.quoteC(p.detail), cause }),
                    .set_component_failed => cli.warn(ctx, "failed to set {s} security context component to {f}: {s}", .{ @tagName(p.component.?), cli.quoteC(p.detail), cause }),
                    .file_changed => cli.warn(ctx, "not changing {f}: it was replaced during the walk", .{cli.quoteaf(p.path)}),
                    .proc_unavailable => cli.warn(ctx, "cannot safely change {f}: /proc is not available", .{cli.quoteaf(p.path)}),
                    .change_failed => cli.warn(ctx, "failed to change context of {f} to {f}: {s}", .{ cli.quoteaf(p.name), cli.quoteC(p.detail), cause }),
                }
            },
        }
    }
};

fn causeText(c: anyerror) []const u8 {
    if (std.mem.eql(u8, @errorName(c), "NoContext")) return "No data available";
    return switch (c) {
        error.InvalidArgument => "Invalid argument",
        error.NotSupported => "Operation not supported",
        error.NoSpaceLeft => "No space left on device",
        else => cli.errText(c),
    };
}

const help_text = @embedFile("chcon_help.txt");
