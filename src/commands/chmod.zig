// SPDX-License-Identifier: GPL-3.0-or-later
//! chmod: thin wrapper over `util_unix.chmod` (src/lib/chmod.zig).
//!
//! Parses GNU chmod's options, validates in GNU's order, runs the engine on
//! each operand and formats its events as GNU's messages.
//!
//! References: POSIX.1-2024 chmod; GNU coreutils 9.7 manual "chmod invocation".

const std = @import("std");
const Io = std.Io;
const uu = @import("util_unix");
const cm = uu.chmod;
const cli = @import("../cli.zig");
const jsonin = @import("../jsonin.zig");

const Option = enum { changes, quiet, verbose, dereference, no_dereference, no_preserve_root, preserve_root, reference, recursive, json_in, help, version };
const long_options = [_]cli.Long(Option){
    .{ .name = "changes", .tag = .changes },
    .{ .name = "silent", .tag = .quiet },
    .{ .name = "quiet", .tag = .quiet },
    .{ .name = "verbose", .tag = .verbose },
    .{ .name = "dereference", .tag = .dereference },
    .{ .name = "no-dereference", .tag = .no_dereference },
    .{ .name = "no-preserve-root", .tag = .no_preserve_root },
    .{ .name = "preserve-root", .tag = .preserve_root },
    .{ .name = "recursive", .tag = .recursive },
    .{ .name = "reference", .tag = .reference, .value = true },
    .{ .name = "json-in", .tag = .json_in },
    .{ .name = "help", .tag = .help },
    .{ .name = "version", .tag = .version },
};

const Parsed = struct {
    verbosity: cm.Verbosity = .off,
    quiet: bool = false,
    recurse: bool = false,
    preserve_root: bool = false,
    traversal: cm.Traversal = .command_line,
    /// `--dereference` or `-h`, whichever came last; null for neither.
    dereference: ?bool = null,
};

pub fn main(ctx: cli.Context) u8 {
    var p: Parsed = .{};
    var ref_file: ?[]const u8 = null;
    var json_in = false;
    var operands: std.ArrayList([]const u8) = .empty;
    defer operands.deinit(ctx.gpa);
    // modes given where options go ("-w", "-x,u+r"), joined by ','
    var option_mode: std.ArrayList(u8) = .empty;
    defer option_mode.deinit(ctx.gpa);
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
            const result = cli.longOption(Option, &long_options, ctx.args, &i);
            const option = switch (result) {
                .option => |o| o,
                else => {
                    cli.badLongOption(ctx, a, &long_options, result);
                    return 1;
                },
            };
            switch (option.tag) {
                .changes => p.verbosity = .changes,
                .quiet => p.quiet = true,
                .verbose => p.verbosity = .verbose,
                .dereference => p.dereference = true,
                .no_dereference => p.dereference = false,
                .no_preserve_root => p.preserve_root = false,
                .preserve_root => p.preserve_root = true,
                .reference => ref_file = option.value,
                .recursive => p.recurse = true,
                .json_in => json_in = true,
                .help => return if (cli.writeStdout(ctx, help_text)) 0 else 1,
                .version => return if (cli.printVersion(ctx)) 0 else 1,
            }
            continue;
        }
        // Short options. At a character that can only be part of a mode, the
        // whole word is (part of) the MODE, as in "-w" or "-x,u+r".
        for (a[1..]) |c| switch (c) {
            'c' => p.verbosity = .changes,
            'f' => p.quiet = true,
            'v' => p.verbosity = .verbose,
            'h' => p.dereference = false,
            'R' => p.recurse = true,
            'H' => p.traversal = .command_line,
            'L' => p.traversal = .logical,
            'P' => p.traversal = .physical,
            'r', 'w', 'x', 'X', 's', 't', 'u', 'g', 'o', 'a', ',', '+', '=', '0'...'7' => {
                if (option_mode.items.len > 0) option_mode.append(ctx.gpa, ',') catch return cli.oom(ctx, 1);
                option_mode.appendSlice(ctx.gpa, a) catch return cli.oom(ctx, 1);
                break;
            },
            else => {
                cli.invalidShort(ctx, c);
                return 1;
            },
        };
    }
    const dereference_links = p.recurse and p.dereference == true;
    if (dereference_links and p.traversal == .physical) {
        cli.warn(ctx, "-R --dereference requires either -H or -L", .{});
        return 1;
    }
    if (ref_file != null and option_mode.items.len > 0) {
        cli.warn(ctx, "cannot combine mode and --reference options\nTry '{s} --help' for more information.", .{ctx.name});
        return 1;
    }

    var change: cm.Change = undefined;
    if (ref_file == null) {
        // "-x --json-in" needs no operand at all
        if (operands.items.len == 0 and !(json_in and option_mode.items.len > 0)) {
            cli.warn(ctx, "missing operand\nTry '{s} --help' for more information.", .{ctx.name});
            return 1;
        }
        // with an option mode, every operand is a file
        const text = if (option_mode.items.len > 0) option_mode.items else operands.orderedRemove(0);
        if (operands.items.len == 0 and !json_in) {
            cli.warn(ctx, "missing operand after {f}\nTry '{s} --help' for more information.", .{ cli.quoteaf(text), ctx.name });
            return 1;
        }
        if (!cm.validMode(text)) {
            cli.warn(ctx, "invalid mode: {f}\nTry '{s} --help' for more information.", .{ cli.quoteaf(text), ctx.name });
            return 1;
        }
        change = .{ .mode_text = text };
    } else {
        if (operands.items.len == 0 and !json_in) {
            cli.warn(ctx, "missing operand\nTry '{s} --help' for more information.", .{ctx.name});
            return 1;
        }
        const st = Io.Dir.cwd().statFile(ctx.io, ref_file.?, .{}) catch |e| {
            cli.warn(ctx, "failed to get attributes of {f}: {s}", .{ cli.quoteaf(ref_file.?), cli.errText(e) });
            return 1;
        };
        change = .{ .fixed = @intCast(st.permissions.toMode() & 0o7777) };
    }

    var rep: Reporter = .{ .ctx = ctx };
    var opts: cm.Options = .{
        .change = change,
        .report_umask = option_mode.items.len > 0,
        .umask = uu.proc.umask(),
        .recurse = p.recurse,
        .traversal = p.traversal,
        .no_dereference = p.dereference == false,
        .dereference_links = dereference_links,
        .verbosity = p.verbosity,
        .quiet = p.quiet,
        .reporter = .{ .context = &rep, .on_event = Reporter.on },
    };

    // The walk checks every directory it is about to enter, so that a link to
    // "/" inside the tree is refused too (the check below sees operands only).
    if (p.recurse and p.preserve_root) {
        opts.preserve_root = uu.fsown.statAt(Io.Dir.cwd(), "/", true) catch |e| switch (e) {
            error.Unsupported => null,
            else => {
                cli.warn(ctx, "failed to get attributes of {f}: {s}", .{ cli.quoteaf("/"), cli.errText(e) });
                return 1;
            },
        };
    }

    var held: jsonin.Held = .{};
    defer held.deinit();
    const files = if (json_in) held.read(ctx, operands.items, true) orelse return 1 else operands.items;

    var status: u8 = 0;
    for (files) |f| {
        if (p.recurse and p.preserve_root and cm.isRoot(ctx.io, f)) {
            const literal = std.mem.indexOfNone(u8, f, "/") == null;
            cli.warn(ctx, "it is dangerous to operate recursively on {f}{s}\nchmod: use --no-preserve-root to override this failsafe", .{ cli.quoteaf(f), if (literal) "" else " (same as '/')" });
            status = 1;
            continue;
        }
        const ok = cm.run(ctx.io, ctx.gpa, f, opts) catch return cli.oom(ctx, 1);
        if (!ok) status = 1;
    }
    if (rep.write_error) |e| {
        cli.writeError(ctx, e);
        status = 1;
    }
    // Decision 0008: "chmod -r u+w DIR" (meant -R) takes "-r" as the MODE
    // (remove read permission) and "u+w" as a file name. GNU says only
    // "cannot access 'u+w'"; say how the words were read. stdout and the
    // exit status are GNU's.
    if (rep.not_found and option_mode.items.len > 0 and !json_in)
        cli.warn(ctx, "note: {f} was read as a MODE, not as an option{s}", .{
            cli.quoteaf(option_mode.items),
            if (std.mem.eql(u8, option_mode.items, "-r")) " (for recursion use -R)" else "",
        });
    return status;
}

/// Formats engine events as GNU chmod's messages: diagnostics on standard
/// error, -c/-v reports on standard output.
const Reporter = struct {
    ctx: cli.Context,
    write_error: ?anyerror = null,
    /// A "cannot access" for a name that does not exist was reported.
    not_found: bool = false,

    fn on(context: ?*anyopaque, ev: cm.Event) void {
        const r: *Reporter = @ptrCast(@alignCast(context.?));
        const ctx = r.ctx;
        switch (ev) {
            .changed => |c| {
                var os: [9]u8 = undefined;
                var ns: [9]u8 = undefined;
                if (c.old == c.new)
                    cli.report(ctx.io, &r.write_error, "mode of {f} retained as {o:0>4} ({s})\n", .{ cli.quoteaf(c.path), c.new, uu.mode.modeString(&ns, c.new) })
                else
                    cli.report(ctx.io, &r.write_error, "mode of {f} changed from {o:0>4} ({s}) to {o:0>4} ({s})\n", .{ cli.quoteaf(c.path), c.old, uu.mode.modeString(&os, c.old), c.new, uu.mode.modeString(&ns, c.new) });
            },
            .link_skipped => |path| {
                cli.report(ctx.io, &r.write_error, "neither symbolic link {f} nor referent has been changed\n", .{cli.quoteaf(path)});
            },
            .change_failed => |c| {
                var os: [9]u8 = undefined;
                var ns: [9]u8 = undefined;
                cli.report(ctx.io, &r.write_error, "failed to change mode of {f} from {o:0>4} ({s}) to {o:0>4} ({s})\n", .{ cli.quoteaf(c.path), c.old, uu.mode.modeString(&os, c.old), c.new, uu.mode.modeString(&ns, c.new) });
            },
            .could_not_access => |path| {
                cli.report(ctx.io, &r.write_error, "{f} could not be accessed\n", .{cli.quoteaf(path)});
            },
            .problem => |p| {
                const cause = if (p.cause) |c| cli.errText(c) else "";
                switch (p.kind) {
                    .cannot_access => {
                        cli.warn(ctx, "cannot access {f}: {s}", .{ cli.quoteaf(p.path), cause });
                        if (p.cause) |c| if (c == error.FileNotFound) {
                            r.not_found = true;
                        };
                    },
                    .cannot_dereference => cli.warn(ctx, "cannot dereference {f}: {s}", .{ cli.quoteaf(p.path), cause }),
                    .dangling_symlink => cli.warn(ctx, "cannot operate on dangling symlink {f}", .{cli.quoteaf(p.path)}),
                    .changing_permissions => cli.warn(ctx, "changing permissions of {f}: {s}", .{ cli.quoteaf(p.path), cause }),
                    .cannot_read_directory => cli.warn(ctx, "cannot read directory {f}: {s}", .{ cli.quoteaf(p.path), cause }),
                    .read_failed => cli.warn(ctx, "fts_read failed: {s}", .{cause}),
                    .dangerous_root => cli.warn(ctx, "it is dangerous to operate recursively on {f}{s}\nchmod: use --no-preserve-root to override this failsafe", .{ cli.quoteaf(p.path), if (std.mem.eql(u8, p.path, "/")) "" else " (same as '/')" }),
                    .directory_changed => cli.warn(ctx, "not descending into {f}: it was replaced during the walk", .{cli.quoteaf(p.path)}),
                }
            },
            .umask_kept => |u| {
                var b1: [9]u8 = undefined;
                var b2: [9]u8 = undefined;
                cli.warn(ctx, "{f}: new permissions are {s}, not {s}", .{ cli.quotef(u.path), uu.mode.modeString(&b1, u.got), uu.mode.modeString(&b2, u.wanted) });
            },
        }
    }
};

const help_text = "Usage: chmod [OPTION]... MODE[,MODE]... FILE...\n" ++
    "  or:  chmod [OPTION]... OCTAL-MODE FILE...\n" ++
    "  or:  chmod [OPTION]... --reference=RFILE FILE...\n" ++
    "Change the mode of each FILE to MODE.\n" ++
    "With --reference, change the mode of each FILE to that of RFILE.\n\n" ++
    "  -c, --changes          like verbose but report only when a change is made\n" ++
    "  -f, --silent, --quiet  suppress most error messages\n" ++
    "  -v, --verbose          output a diagnostic for every file processed\n" ++
    "      --dereference      affect the referent of each symbolic link,\n" ++
    "                           rather than the symbolic link itself\n" ++
    "  -h, --no-dereference   affect each symbolic link, rather than the referent\n" ++
    "      --no-preserve-root  do not treat '/' specially (the default)\n" ++
    "      --preserve-root    fail to operate recursively on '/'\n" ++
    "      --reference=RFILE  use RFILE's mode instead of specifying MODE values.\n" ++
    "                         RFILE is always dereferenced if a symbolic link.\n" ++
    "  -R, --recursive        change files and directories recursively\n\n" ++
    "The following options modify how a hierarchy is traversed when the -R\n" ++
    "option is also specified.  If more than one is specified, only the final\n" ++
    "one takes effect. -H is the default.\n\n" ++
    "  -H                     if a command line argument is a symbolic link\n" ++
    "                         to a directory, traverse it\n" ++
    "  -L                     traverse every symbolic link to a directory\n" ++
    "                         encountered\n" ++
    "  -P                     do not traverse any symbolic links\n\n" ++
    "      --json-in     take the files from JSON on standard input (not in GNU)\n" ++
    "      --help        display this help and exit\n" ++
    "      --version     output version information and exit\n";
