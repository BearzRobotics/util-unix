// SPDX-License-Identifier: GPL-3.0-or-later
//! hostname: thin wrapper over `util_unix.hostname`.
//!
//! References: hostname 3.25 (Debian), whose options, messages and exit statuses
//! this follows; gethostname(2), sethostname(2). Exit status 0, 1 on failure,
//! 255 for usage errors (the reference's values).
//!
//! Names come from NSS on glibc. Elsewhere /etc/hosts is read first, and a
//! build with libc asks its resolver for the rest (decision 0014).

const std = @import("std");
const Io = std.Io;
const uu = @import("util_unix");
const hn = uu.hostname;
const cli = @import("../cli.zig");

const Show = enum { name, alias, all_fqdns, domain, fqdn, ip, all_ips, short, yp };

const Option = enum { alias, all_fqdns, boot, domain, fqdn, file, ip_address, all_ip_addresses, short, yp, version, help };
const long_options = [_]cli.Long(Option){
    .{ .name = "alias", .tag = .alias },
    .{ .name = "all-fqdns", .tag = .all_fqdns },
    .{ .name = "boot", .tag = .boot },
    .{ .name = "domain", .tag = .domain },
    .{ .name = "fqdn", .tag = .fqdn },
    .{ .name = "long", .tag = .fqdn },
    .{ .name = "file", .tag = .file, .value = true },
    .{ .name = "ip-address", .tag = .ip_address },
    .{ .name = "all-ip-addresses", .tag = .all_ip_addresses },
    .{ .name = "short", .tag = .short },
    .{ .name = "yp", .tag = .yp },
    .{ .name = "nis", .tag = .yp },
    .{ .name = "version", .tag = .version },
    .{ .name = "help", .tag = .help },
};

pub fn main(ctx: cli.Context) u8 {
    var show: ?Show = null;
    var boot = false;
    var file: ?[]const u8 = null;
    var operand: ?[]const u8 = null;
    var operands: usize = 0;

    var i: usize = 0;
    var only_operands = false;
    while (i < ctx.args.len) : (i += 1) {
        const a: []const u8 = ctx.args[i];
        if (only_operands or a.len < 2 or a[0] != '-') {
            operand = a;
            operands += 1;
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
                    switch (result) {
                        .option => unreachable,
                        .unknown, .ambiguous => cli.badLongPlain(ctx, a, &cli.longNames(&long_options), if (result == .ambiguous) .ambiguous else .none),
                        .unwanted_value => |name| cli.warn(ctx, "option '--{s}' doesn't allow an argument", .{name}),
                        .missing_value => |name| cli.warn(ctx, "option '--{s}' requires an argument", .{name}),
                    }
                    return usage(ctx);
                },
            };
            switch (option.tag) {
                .alias => show = .alias,
                .all_fqdns => show = .all_fqdns,
                .boot => boot = true,
                .domain => show = .domain,
                .fqdn => show = .fqdn,
                .file => file = option.value,
                .ip_address => show = .ip,
                .all_ip_addresses => show = .all_ips,
                .short => show = .short,
                .yp => show = .yp,
                .version => return if (cli.printVersion(ctx)) 0 else 1,
                .help => return help(ctx),
            }
            continue;
        }
        var j: usize = 1;
        while (j < a.len) : (j += 1) {
            switch (a[j]) {
                'a' => show = .alias,
                'A' => show = .all_fqdns,
                'b' => boot = true,
                'd' => show = .domain,
                'f' => show = .fqdn,
                'i' => show = .ip,
                'I' => show = .all_ips,
                's' => show = .short,
                'y' => show = .yp,
                'V' => return if (cli.printVersion(ctx)) 0 else 1,
                'h' => return help(ctx),
                'F' => {
                    if (j + 1 < a.len) {
                        file = a[j + 1 ..];
                    } else {
                        i += 1;
                        if (i >= ctx.args.len) {
                            cli.warn(ctx, "option requires an argument -- 'F'", .{});
                            return usage(ctx);
                        }
                        file = ctx.args[i];
                    }
                    j = a.len;
                },
                else => {
                    cli.warn(ctx, "invalid option -- '{c}'", .{a[j]});
                    return usage(ctx);
                },
            }
        }
    }

    const setting = file != null or operands > 0;
    // A link by one of these names asks for a domain. It must not fall through
    // to setting the host name; setting a NIS domain is not implemented.
    if (domainLink(ctx.invoked)) |wanted| {
        if (setting) {
            cli.warn(ctx, "run as '{s}' this program only shows a name: it sets nothing", .{ctx.invoked});
            return 1;
        }
        show = show orelse wanted;
    }
    // hostname 3.25 acts on -F before it checks for stray operands or display options,
    // so a refused change is reported ("Permission denied") instead of the usage text.
    const file_conflict = file != null and (operands > 0 or show != null);
    if (!file_conflict and (operands > 1 or (setting and show != null))) return usageStderr(ctx);

    if (setting) {
        var text_buf: ?[]u8 = null;
        defer if (text_buf) |b| ctx.gpa.free(b);
        var new_name: []const u8 = operand orelse "";
        if (file) |path| {
            text_buf = Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.gpa, .limited(1 << 20)) catch |e| {
                cli.warn(ctx, "{s}", .{cli.errText(e)});
                return 1;
            };
            new_name = hn.fromFileText(text_buf.?) orelse "";
        }
        const rc = setNameFrom(ctx, new_name, file != null);
        if (rc != 0 or !file_conflict) return rc;
        return usageStderr(ctx);
    }

    var info = uu.proc.uname() catch return unameFailed(ctx);
    if (boot) {
        const cur = info.nodename();
        if (cur.len == 0 or std.mem.eql(u8, cur, "(none)")) {
            const rc = setDefault(ctx);
            if (rc != 0) return rc;
            info = uu.proc.uname() catch return unameFailed(ctx);
        }
    }
    return display(ctx, show orelse .name, info.nodename(), info.domainname());
}

fn setName(ctx: cli.Context, name: []const u8) u8 {
    return setNameFrom(ctx, name, false);
}

/// `from_file`: hostname 3.25 reports a refused change from -F with the bare system
/// message ("Permission denied"), and from an operand with "you must be root ...".
fn setNameFrom(ctx: cli.Context, name: []const u8, from_file: bool) u8 {
    if (!hn.valid(name)) {
        // for a file, hostname 3.25 tells an ordinary user only the permission
        const root = if (uu.proc.identity()) |me| me.euid == 0 else |_| false;
        if (from_file and !root) cli.warn(ctx, "Permission denied", .{}) else cli.warn(ctx, "the specified hostname is invalid", .{});
        return 1;
    }
    hn.set(name) catch |e| {
        switch (e) {
            error.PermissionDenied => if (from_file) cli.warn(ctx, "Permission denied", .{}) else cli.warn(ctx, "you must be root to change the host name", .{}),
            error.NameTooLong => cli.warn(ctx, "name too long", .{}),
            else => cli.warn(ctx, "{s}", .{cli.errText(e)}),
        }
        return 1;
    };
    return 0;
}

/// -b: use /etc/hostname when it has a name, else "localhost".
fn setDefault(ctx: cli.Context) u8 {
    const text = Io.Dir.cwd().readFileAlloc(ctx.io, "/etc/hostname", ctx.gpa, .limited(4096)) catch null;
    defer if (text) |t| ctx.gpa.free(t);
    const name = if (text) |t| (hn.fromFileText(t) orelse "localhost") else "localhost";
    return setName(ctx, name);
}

/// What the program shows when run by the name `invoked`, if that is one of
/// the domain names.
fn domainLink(invoked: []const u8) ?Show {
    if (std.mem.eql(u8, invoked, "dnsdomainname")) return .domain;
    for ([_][]const u8{ "domainname", "nisdomainname", "ypdomainname" }) |n| {
        if (std.mem.eql(u8, invoked, n)) return .yp;
    }
    return null;
}

fn unameFailed(ctx: cli.Context) u8 {
    cli.warn(ctx, "cannot get the host name", .{});
    return 1;
}

fn display(ctx: cli.Context, show: Show, node: []const u8, nis: []const u8) u8 {
    var buf: [2048]u8 = undefined;
    var w = Io.File.stdout().writerStreaming(ctx.io, &buf);
    const out = &w.interface;
    switch (show) {
        .name => out.print("{s}\n", .{node}) catch return cli.outputFailed(ctx, &w, 1),
        .short => out.print("{s}\n", .{hn.short(node)}) catch return cli.outputFailed(ctx, &w, 1),
        .yp => {
            // Newer hostname(1) refuses to print the placeholder for an unset NIS domain.
            if (nis.len == 0 or std.mem.eql(u8, nis, "(none)")) {
                // hostname 3.25 prints this on standard output, not standard error.
                out.print("{s}: Local domain name not set\n", .{ctx.name}) catch return cli.outputFailed(ctx, &w, 1);
                out.flush() catch {};
                return 1;
            }
            out.print("{s}\n", .{nis}) catch return cli.outputFailed(ctx, &w, 1);
        },
        .all_fqdns, .all_ips => {
            const all = uu.netaddr.list(ctx.gpa) catch |e| {
                if (e == error.OutOfMemory) return cli.oom(ctx, 1);
                cli.warn(ctx, "cannot list the network addresses: {s}", .{cli.errText(e)});
                return 1;
            };
            defer ctx.gpa.free(all);
            var arena: std.heap.ArenaAllocator = .init(ctx.gpa);
            defer arena.deinit();
            var hosts: []const u8 = "";
            if (!uu.nss.nss and show == .all_fqdns) hosts = Io.Dir.cwd().readFileAlloc(ctx.io, "/etc/hosts", arena.allocator(), .limited(8 << 20)) catch "";
            for (all) |a| {
                // As hostname 3.25: not the loopback, nor addresses good only
                // on one link, nor interfaces that are down.
                if (a.loopback() or !a.up() or a.linkLocal()) continue;
                var text: [64]u8 = undefined;
                const address = std.fmt.bufPrint(&text, "{f}", .{a}) catch continue;
                var item: []const u8 = address;
                if (show == .all_fqdns) {
                    // without NSS the file answers first, then the resolver
                    var name: ?[]const u8 = if (uu.nss.nss) null else hn.nameOf(hosts, address);
                    if (uu.nss.resolver) {
                        if (name == null) name = uu.nss.nameOfAddress(arena.allocator(), address) catch return cli.oom(ctx, 1);
                    }
                    item = name orelse continue;
                }
                out.print("{s} ", .{item}) catch return cli.outputFailed(ctx, &w, 1);
            }
            out.writeByte('\n') catch return cli.outputFailed(ctx, &w, 1);
        },
        .alias, .domain, .fqdn, .ip => {
            if (uu.nss.nss) return resolved(ctx, &w, show, node);
            const hosts = Io.Dir.cwd().readFileAlloc(ctx.io, "/etc/hosts", ctx.gpa, .limited(8 << 20)) catch |e| switch (e) {
                error.FileNotFound => ctx.gpa.alloc(u8, 0) catch return cli.oom(ctx, 1),
                else => {
                    cli.warn(ctx, "{s}", .{cli.errText(e)});
                    return 1;
                },
            };
            defer ctx.gpa.free(hosts);
            const found = hn.lookup(ctx.gpa, hosts, node) catch return cli.oom(ctx, 1);
            const m = found orelse {
                if (uu.nss.resolver) return resolved(ctx, &w, show, node);
                cli.warn(ctx, "Name or service not known", .{});
                return 1;
            };
            defer m.deinit(ctx.gpa);
            switch (show) {
                .alias => out.print("{s}\n", .{m.aliases}) catch return cli.outputFailed(ctx, &w, 1),
                .fqdn => out.print("{s}\n", .{m.canonical}) catch return cli.outputFailed(ctx, &w, 1),
                .domain => if (hn.domain(m.canonical)) |d| out.print("{s}\n", .{d}) catch return cli.outputFailed(ctx, &w, 1),
                else => {
                    for (m.addresses, 0..) |addr, k| {
                        if (k > 0) out.writeByte(' ') catch return cli.outputFailed(ctx, &w, 1);
                        out.writeAll(addr) catch return cli.outputFailed(ctx, &w, 1);
                    }
                    out.writeByte('\n') catch return cli.outputFailed(ctx, &w, 1);
                },
            }
        },
    }
    out.flush() catch return cli.outputFailed(ctx, &w, 1);
    return 0;
}

/// -a, -d, -f and -i as hostname 3.25 answers them: from the resolver.
fn resolved(ctx: cli.Context, w: *Io.File.Writer, show: Show, node: []const u8) u8 {
    var arena: std.heap.ArenaAllocator = .init(ctx.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const out = &w.interface;
    const list = switch (uu.nss.addresses(a, node, .{ .once = true }) catch return cli.oom(ctx, 1)) {
        .found => |list| list,
        .failed => |why| {
            cli.warn(ctx, "{s}", .{why});
            return 1;
        },
    };
    const canonical: []const u8 = if (list.len > 0) list[0].canonical orelse node else node;
    switch (show) {
        .fqdn => out.print("{s}\n", .{canonical}) catch return cli.outputFailed(ctx, w, 1),
        .domain => if (hn.domain(canonical)) |d| out.print("{s}\n", .{d}) catch return cli.outputFailed(ctx, w, 1),
        .alias => switch (uu.nss.aliasesOf(a, node) catch return cli.oom(ctx, 1)) {
            .found => |aliases| out.print("{s}\n", .{aliases}) catch return cli.outputFailed(ctx, w, 1),
            .failed => |why| {
                cli.warn(ctx, "{s}", .{why});
                return 1;
            },
        },
        else => {
            for (list, 0..) |found, k| {
                if (k > 0) out.writeByte(' ') catch return cli.outputFailed(ctx, w, 1);
                out.writeAll(found.address) catch return cli.outputFailed(ctx, w, 1);
            }
            out.writeByte('\n') catch return cli.outputFailed(ctx, w, 1);
        },
    }
    out.flush() catch return cli.outputFailed(ctx, w, 1);
    return 0;
}

/// The reference prints its usage text on standard output and exits 255, for
/// -h and --help as well as for bad options.
fn usage(ctx: cli.Context) u8 {
    _ = cli.writeStdout(ctx, help_text);
    return 255;
}

/// Wrong combination of operands and options: same text, on standard error.
fn usageStderr(ctx: cli.Context) u8 {
    Io.File.stderr().writeStreamingAll(ctx.io, help_text) catch {};
    return 255;
}

fn help(ctx: cli.Context) u8 {
    return usage(ctx);
}

/// As hostname 3.25 prints it, which the tests compare. Unlike it, the other
/// program names set nothing here (docs/compatibility/hostname.md).
const help_text = "Usage: hostname [-b] {hostname|-F file}         set host name (from file)\n" ++
    "       hostname [-a|-A|-d|-f|-i|-I|-s|-y]       display formatted name\n" ++
    "       hostname                                 display host name\n\n" ++
    "       {yp,nis,}domainname {nisdomain|-F file}  set NIS domain name (from file)\n" ++
    "       {yp,nis,}domainname                      display NIS domain name\n\n" ++
    "       dnsdomainname                            display dns domain name\n\n" ++
    "       hostname -V|--version|-h|--help          print info and exit\n\n" ++
    "Program name:\n" ++
    "       {yp,nis,}domainname=hostname -y\n" ++
    "       dnsdomainname=hostname -d\n\n" ++
    "Program options:\n" ++
    "    -a, --alias            alias names\n" ++
    "    -A, --all-fqdns        all long host names (FQDNs)\n" ++
    "    -b, --boot             set default hostname if none available\n" ++
    "    -d, --domain           DNS domain name\n" ++
    "    -f, --fqdn, --long     long host name (FQDN)\n" ++
    "    -F, --file             read host name or NIS domain name from given file\n" ++
    "    -i, --ip-address       addresses for the host name\n" ++
    "    -I, --all-ip-addresses all addresses for the host\n" ++
    "    -s, --short            short host name\n" ++
    "    -y, --yp, --nis        NIS/YP domain name\n\n" ++
    "Description:\n" ++
    "   This command can get or set the host name or the NIS domain name. You can\n" ++
    "   also get the DNS domain or the FQDN (fully qualified domain name).\n" ++
    "   Unless you are using bind or NIS for host lookups you can change the\n" ++
    "   FQDN (Fully Qualified Domain Name) and the DNS domain name (which is\n" ++
    "   part of the FQDN) in the /etc/hosts file.\n";
