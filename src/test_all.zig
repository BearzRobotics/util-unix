// SPDX-License-Identifier: GPL-3.0-or-later
//! Unit-test root for the wrapper side: pulls in every command so
//! `zig build test` covers them. Library tests run from src/root.zig.
const std = @import("std");
const commands = @import("commands.zig");

test {
    _ = @import("cli.zig");
    _ = @import("jsonin.zig");
    _ = @import("util_unix").sys;
    inline for (commands.all) |name| {
        _ = commands.get(name);
        std.testing.refAllDecls(@field(commands.modules, name));
    }
}
