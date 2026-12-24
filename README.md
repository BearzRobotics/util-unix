# util-unix

Unix/POSIX utilities in Zig, as a **library** (`util_unix`) plus thin
command-line wrappers. Spec: `ai/SPECS.md`. Engineering rules: `ai/AGENTS.md`.

Implemented: `chmod`, `chown`, `chgrp`, `getent`, `id`, `groups`, `tty`, `uname`
(ownership: `docs/decisions/0005-unix-only-commands-belong-here.md`) and
`stty`, `who`, `pinky`, `chcon`, `runcon`, `hostname`
(`docs/decisions/0006-unix-commands-beyond-util-linux-and-raw-ioctl.md`), `kill` and `uptime`
(decision 0013, procps-ng as the reference) and
`sh`, a POSIX shell for scripts and interactive use, with line editing, history and
job control (decision 0009, `docs/manpages/sh.md`, `docs/sh-diagnostics.md`,
`docs/posix-shell-differences.md`).
Each command's compatibility record (`docs/compatibility/`) lists what was
compared with the reference program and what was not; `runcon`'s transition and
`pinky`'s short format are the unverified parts. `uptime -p` deliberately differs from procps-ng 4.0.4, which prints wrong text for many uptimes (decision 0013).

## Build, test, benchmark

```
zig build                      # everything: one binary per command, plus util-unix (multicall)
zig build -Dmode=standalone    # only the one-binary-per-command executables
zig build -Dmode=multicall     # only the util-unix multicall binary
zig build -Dman=false          # skip the manual pages (default: installed to share/man/man1/NAME.1.md)
zig build test                 # library and wrapper unit tests
sh test/run_all_tests.sh       # differential tests against the GNU binaries in /usr/bin
OURS_MULTICALL=1 sh test/test_chmod.sh   # same tests through `util-unix chmod`
sh test/vm/run.sh              # QEMU guest tests: terminal, root-only changes, many groups
sh tools/fuzz.sh               # fuzz the library parsers, under memory and time limits (decision 0010)
sh scripts/ci-musl.sh          # on a real musl system: only inside an Alpine container (see its header)
sh bench/run.sh                # poop comparison with GNU (needs ../poop)
```

Needs Zig 0.17.1. Install with `zig build -Doptimize=ReleaseSafe --prefix ~/.local`; the
manual pages (Markdown, dkman layout, `docs/manpages/`) go to `share/man/man1/NAME.1.md`.

## Download

A prebuilt Linux x86_64 archive is attached to each [release](https://github.com/BearzRobotics/util-unix/releases):
`util-unix-VERSION-linux-x86_64.tar.gz` (static musl) and `util-unix-VERSION-linux-x86_64-glibc.tar.gz`
(glibc 2.28 or later; names are looked up through NSS), with `SHA256SUMS`. Each holds `bin/` (every command
plus the `util-unix` multicall binary) and `share/man/man1/`. Other targets, Linux aarch64 included,
build from source with `zig build -Dtarget=...`.
A glibc build links the commands that look up names dynamically, so that NSS answers them; a musl
build is static throughout.

## Supported platforms

| Platform | Prebuilt download | Status |
|---|---|---|
| Linux x86_64 | yes (static musl) | tested on glibc (Ubuntu 26.04) and natively on musl (Alpine 3.22) |
| Linux aarch64 | no | compile-checked in CI only; builds from source |
| other Linux architectures | no | `sh` needs the generic Linux signal, terminal and limit numbers (not MIPS, for one) |
| macOS x86_64, aarch64 | no | compile-checked in CI only; builds from source |
| Windows | no | not a target (these are Unix commands) |

No prebuilt macOS binaries are provided because no maintainer owns a Mac; they will be offered once a
volunteer with a Mac steps up to test and maintain that platform. Cutting a release: `docs/release.md`.

## Use as a library (e.g. from DKDE)

`build.zig.zon`:

```zig
.dependencies = .{ .util_unix = .{ .path = "../util-unix" } },  // or .url/.hash
```

`build.zig`:

```zig
const uu = b.dependency("util_unix", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("util_unix", uu.module("util_unix"));
```

Code:

```zig
const uu = @import("util_unix");

// chmod -R go-rwx dir
const Sink = struct {
    fn on(_: ?*anyopaque, ev: uu.chmod.Event) void { _ = ev; } // report or ignore
};
const ok = try uu.chmod.run(io, gpa, "dir", .{
    .change = .{ .mode_text = "go-rwx" },
    .recurse = true,
    .umask = uu.proc.umask(),
    .reporter = .{ .on_event = Sink.on },
});
```

The library takes `std.Io`, parses no arguments, prints nothing and changes no
process state, apart from the shell: running a script changes the process, as
decision 0009 describes (`Options.keep_process` keeps `exec` from replacing it).
Failures and progress come back as return values and events.
See decision 0002 and the header comment of each `src/lib/*.zig`.

## Layout

See `docs/architecture.md`.

## License

Copyright (c) 2026 Dakota Keeler and the util-unix contributors.

- **The programs** are free software under the GNU General Public License,
  version 3 or (at your option) any later version (`GPL-3.0-or-later`, text in
  `LICENSE`).
- **The library** (the `util_unix` module, everything `src/root.zig` imports) is under
  `LGPL-2.1-or-later WITH Simple-Library-Usage-exception` (`LICENSE.LGPL`), so
  a program built with it need not be under the GPL.
- Tables derived from Unicode data carry the notice in `LICENSE.Unicode`.

Each source file says which license it is under in its first line. It is
distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY.

Compatibility is checked against the GNU programs. GNU source was read to settle
particular behaviour of a few commands, and many help texts reproduce GNU's.
Library code of that origin was rewritten without it (decision 0009 of
util-core).
