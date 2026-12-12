// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! Facts about the target that Zig 0.17.1 releases without Redox support cannot
//! name. `std.Target.Os.Tag.redox` exists only in a compiler with the Redox
//! patches, so Redox is recognised by the tag's name: the same source then
//! builds with a stock compiler (where this is simply false) and with a Redox one.

const std = @import("std");
const builtin = @import("builtin");

/// True when building for Redox OS, where relibc, not the kernel, is the system interface.
pub const is_redox = std.mem.eql(u8, @tagName(builtin.os.tag), "redox");
