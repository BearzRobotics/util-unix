// SPDX-License-Identifier: GPL-3.0-or-later
//! uname: thin wrapper over `util_unix.uname`.
//!
//! References: POSIX.1-2024 uname; GNU coreutils 9.7 "uname invocation".

const std = @import("std");
const Io = std.Io;
const uu = @import("util_unix");
const cli = @import("../cli.zig");

const Option = enum { all, all_labeled, kernel_name, nodename, kernel_release, kernel_version, machine, processor, hardware_platform, operating_system, json, help, version };
// "sysname" and "release" are obsolete names GNU still takes and does not list
const long_options = [_]cli.Long(Option){
    .{ .name = "all", .tag = .all },
    .{ .name = "all-labeled", .tag = .all_labeled },
    .{ .name = "kernel-name", .tag = .kernel_name },
    .{ .name = "nodename", .tag = .nodename },
    .{ .name = "kernel-release", .tag = .kernel_release },
    .{ .name = "kernel-version", .tag = .kernel_version },
    .{ .name = "machine", .tag = .machine },
    .{ .name = "processor", .tag = .processor },
    .{ .name = "hardware-platform", .tag = .hardware_platform },
    .{ .name = "operating-system", .tag = .operating_system },
    .{ .name = "json", .tag = .json },
    .{ .name = "help", .tag = .help },
    .{ .name = "version", .tag = .version },
    .{ .name = "sysname", .tag = .kernel_name },
    .{ .name = "release", .tag = .kernel_release },
};

pub fn main(ctx: cli.Context) u8 {
    var want: uu.uname.Fields = .{};
    var only_operands = false;
    var as_json = false;
    var labeled = false;
    var i: usize = 0;
    while (i < ctx.args.len) : (i += 1) {
        const a: []const u8 = ctx.args[i];
        if (only_operands or a.len < 2 or a[0] != '-') {
            cli.warn(ctx, "extra operand {f}\nTry '{s} --help' for more information.", .{ cli.quoteaf(a), ctx.name });
            return 1;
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
                .all => {
                    want = .all;
                    labeled = false;
                },
                .all_labeled => {
                    want = .all;
                    labeled = true;
                },
                .kernel_name => want.kernel_name = true,
                .nodename => want.nodename = true,
                .kernel_release => want.kernel_release = true,
                .kernel_version => want.kernel_version = true,
                .machine => want.machine = true,
                .processor => want.processor = true,
                .hardware_platform => want.hardware_platform = true,
                .operating_system => want.operating_system = true,
                .json => as_json = true,
                .help => return if (cli.writeStdout(ctx, help_text)) 0 else 1,
                .version => return if (cli.printVersion(ctx)) 0 else 1,
            }
            continue;
        }
        for (a[1..]) |c| switch (c) {
            'a' => {
                want = .all;
                labeled = false;
            },
            'A' => {
                want = .all;
                labeled = true;
            },
            's' => want.kernel_name = true,
            'n' => want.nodename = true,
            'r' => want.kernel_release = true,
            'v' => want.kernel_version = true,
            'm' => want.machine = true,
            'p' => want.processor = true,
            'i' => want.hardware_platform = true,
            'o' => want.operating_system = true,
            else => {
                cli.invalidShort(ctx, c);
                return 1;
            },
        };
    }

    const info = uu.proc.uname() catch {
        cli.warn(ctx, "cannot get system name", .{});
        return 1;
    };
    var buf: [1024]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(ctx.io, &buf);
    if (as_json) {
        uu.uname.writeJson(&info, want, &stdout.interface) catch return cli.outputFailed(ctx, &stdout, 1);
    } else if (labeled) {
        uu.uname.writeLabeled(&info, want, &stdout.interface) catch return cli.outputFailed(ctx, &stdout, 1);
    } else {
        uu.uname.write(&info, want, &stdout.interface) catch return cli.outputFailed(ctx, &stdout, 1);
    }
    stdout.interface.flush() catch return cli.outputFailed(ctx, &stdout, 1);
    return 0;
}

const help_text = "Usage: uname [OPTION]...\n" ++
    "Print certain system information.  With no OPTION, same as -s.\n\n" ++
    "  -a, --all                print all information, in the following order,\n" ++
    "                             except omit -p and -i if unknown:\n" ++
    "  -A, --all-labeled        print all information, one labeled field per line,\n" ++
    "                             except omit -p and -i if unknown\n" ++
    "  -s, --kernel-name        print the kernel name\n" ++
    "  -n, --nodename           print the network node hostname\n" ++
    "  -r, --kernel-release     print the kernel release\n" ++
    "  -v, --kernel-version     print the kernel version\n" ++
    "  -m, --machine            print the machine hardware name\n" ++
    "  -p, --processor          print the processor type (non-portable)\n" ++
    "  -i, --hardware-platform  print the hardware platform (non-portable)\n" ++
    "  -o, --operating-system   print the operating system\n" ++
    "      --json        print the result as JSON (not in GNU)\n" ++
    "      --help        display this help and exit\n" ++
    "      --version     output version information and exit\n";
