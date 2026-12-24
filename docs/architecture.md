# Architecture

Describes what is implemented now (not the target in `ai/SPECS.md`). Update it
with every structural change.

- Toolchain: Zig 0.17.1; standard-library APIs were checked against
  `~/.zvm/0.17.1/lib/std`.
- Commands implemented: `chmod`, `chown`, `chgrp`, `getent`, `id`, `groups`,
  `tty`, `uname` (why these belong here: decision 0005) and `stty`,
  `who`, `pinky`, `chcon`, `runcon`, `hostname` (decision 0006, which
  also lifts the SPEC rule against commands that util-linux or procps ship),
  `kill` and `uptime` (decision 0013) and
  the POSIX shell `sh` (decision 0009, SPECS 16; see "The shell" below).
- Shape: a reusable library module, `util_unix`, plus thin command wrappers
  (decision 0002). DKDE and other Zig projects import the module; the
  executables are just one client of it.

## Layout

```
build.zig            exports module "util_unix"; per-command exes, multicall exe, tests
build.zig.zon        package: name util_unix, no dependencies
src/
  root.zig           the library's public surface (one `pub const` per module)
  lib/               library: takes std.Io, prints nothing, parses no argv
    mode.zig         chmod mode grammar (octal/symbolic) and `rwxr-xr-x` text
    chmod.zig        chmod engine: walk, set modes, report events
    treewalk.zig     the directory stack the recursive walks share
    ownership.zig    chown/chgrp engine: walk, --from, report events
    fsown.zig        statx (uid/gid/dev) and fchownat, which std.Io lacks
    userspec.zig     OWNER[:GROUP] parsing
    userdb.zig       /etc/passwd and /etc/group, then nscd (decision 0012)
    nscd.zig         client of the name service cache daemon socket
    identity.zig     id and groups output formats, user lookup
    proc.zig         credentials, umask, uname(2) (decision 0003)
    uname.zig        uname field selection and output
    tty.zig          is-a-terminal and terminal name
    kill.zig         signal names and numbers, PID parsing, sending (decision 0013)
    uptime.zig       /proc/uptime and /proc/loadavg formats: line, -p, -s, JSON
    getent.zig       getent databases
    hostname.zig     sethostname(2), /etc/hosts lookup, host-name file parsing
    utmp.zig         the Linux 384-byte utmp record
    localtime.zig    TZif zone (std.tz) to local calendar time
    who.zig          who columns, idle/message status of a terminal, time styles
    pinky.zig        pinky short and long formats
    stty.zig         termios model, setting tables, ioctl calls, -a/-g/default output
    selinux.zig      context text editing, security.selinux xattr, /proc/self/attr
    chcon.zig        chcon engine: walk, partial/full context, report events
    tzrule.zig       the POSIX TZ rule at the end of a TZif file
    json.zig         JSON string writing (--json output, sh diagnostics)
    sessions.zig     who is logged in, from utmp or from logind and /proc
    netaddr.zig      interface addresses over rtnetlink (hostname -I)
    num.zig          number parsing for user and system text (no `_`)
    sh.zig, sh/      the shell library (see "The shell")
  cli.zig            wrapper-side: Context, getopt-style matching, warn, errText,
                     quotef/quoteaf/quoteC (GNU C-locale quoting)
  sys.zig            direct system calls: signal set-up for the entry points
                     (decision 0003) and all of the shell's (decision 0011)
  jsonin.zig         `--json-in`: the files to work on, from JSON records (decision 0007)
  ownership_cli.zig  wrapper shared by chown and chgrp
  identity_cli.zig   wrapper helper shared by id and groups
  commands.zig       registry: `all` + `modules` + get/find
  commands/<name>.zig  option parsing, GNU validation order, diagnostics -> library
                     (stty, chcon and runcon embed their help text from <name>_help.txt)
  exe.zig            entry of an individual executable (command fixed by build option)
  multicall.zig      entry of `util-unix`: argv[0] link name, else `util-unix <cmd>`
  fuzz.zig, fuzz/    fuzz tests of the library parsers (decision 0010)
  test_all.zig       unit-test root for the wrapper side
test/                differential shell tests against GNU (testlib.sh, test_<cmd>.sh,
                     run_all_tests.sh); OURS_MULTICALL=1 for multicall mode
test/stty_pty.py     stty cases on a pseudo-terminal, GNU against ours (called by test_stty.sh)
test/vm/             QEMU guest (busybox + our binaries, root): real terminal, privileged
                     chown/chgrp/chmod, a process with 1500 groups (run.sh, init.sh)
bench/               poop comparison against the GNU binaries (README.md, run.sh)
docs/                this file, decisions/, compatibility/, manpages/, benchmarks/
```

## Data flow

```
 argv ──► commands/chmod.zig ──► chmod.Options ──► chmod.run(io, gpa, operand, opts)
          (parse, validate,                          │   │
           GNU order)                                │   └─ Io.Dir.statFile / setFilePermissions,
                                                     │      relative to the directory being walked
          exit status ◄── format(Event) ◄── Reporter ┘
```

`chown`, `chgrp`, `id`, `groups`, `uname`, `tty` and `getent` have the same
shape: the wrapper parses and validates, the library returns values or events,
and the wrapper formats them as GNU does. Libraries that print (`identity`,
`uname`, `getent`) write to a caller-supplied `*Io.Writer`.

Two shapes differ from the files-and-flags commands above:

- `who` and `pinky` read a utmp-format file whole (`utmp.load`),
  decode records in place (`utmp.record`, slices into the buffer) and format
  with `localtime.Zone` for the zone in `TZ` or `/etc/localtime`. They never
  look at systemd-logind.
- `stty` has a *parse everything first, then touch the terminal* order: the
  wrapper turns the settings into `Op` values (any error stops here), then
  reads the termios, applies the operations to a copy, writes it with
  `TCSETSW`, re-reads it and compares.

## Memory and resources

- The recursive walks (`chmod`, `ownership`, `chcon`) use `treewalk.zig`: the
  stack of directories is on the heap, only a bounded number of its directories
  are held open, and one that was closed is reopened and checked by device and
  inode. Each directory's names are read in full when it is entered.
- `userdb.Db` reads both account files into memory once (64 MiB cap each) and
  borrows from them for every lookup; the caller frees it.
- `id` and `groups` ask getgroups(2) for the count and allocate exactly that many
  entries (freed before exit).
- Writers are 4-8 KiB stack buffers flushed at the end or before a warning.

## The shell

`util_unix.sh` (`lib/sh.zig`) is a library, `commands/sh.zig` the program. It
takes over the process it runs in: decision 0009, "An embedded shell owns its
process", lists what a host must expect.

```
lib/sh/
  lexer.zig        token types, operator and name rules
  parser.zig       scanner and recursive-descent parser; aliases, here-documents
  ast.zig          the syntax tree
  shell.zig        Shell: variables, functions, options, parameters, traps, flags
  exec.zig         commands, pipelines, redirections, subshells, external programs
  expand.zig       word expansion; arith.zig $(( )); pattern.zig matching
  builtins.zig     the table of builtins; each family is in builtins/
  jobs.zig         the job table, fork, process groups, waiting; jobcmd.zig the
                   utilities jobs, fg, bg, wait and kill %n
  history.zig      history and fc
  interactive.zig  prompts, the read-eval loop, ENV; completion.zig
  readline.zig     the line editor, which touches only what it is given;
                   its emacs and vi keys are in readline/
  diag.zig         the diagnostic catalog and renderers (decision 0008)
  lint.zig         sh --check
  osio.zig         system access that goes through std.Io
  fmtfloat.zig     printf's floating formats; width_table.zig (generated)
```

Data flow: source text ──► `parser` (one complete command at a time, so that an
alias or an option set by one command applies to the next) ──► `exec` walks the
tree ──► `expand` makes each command's words ──► a builtin or function runs in
the shell, or a child is forked and the program `execve`d after its
redirections. `exec.runSource` runs text in memory, `exec.runStream` a
descriptor as it is read.

The system: direct calls are in `sys.zig`, and `osio.zig` holds what goes
through the caller's `std.Io`; decision 0011 gives the reason for each call
that does not. `exec`, `expand`, `jobs`, `jobcmd`, the builtins, `shell`, `history`,
`interactive` and `completion` use them; the lexer, parser, arithmetic,
patterns, line editor, diagnostics and lint do not.

Processes: subshells, command substitutions, background commands and pipeline
stages that are shell code `fork` and go on interpreting in the child. So there
is one thread, and the caller's `std.Io` must be usable after `fork`.
`jobs.forkInto` holds every signal back over the fork; the child lets them
through (`releaseSignals`) once its own dispositions are in place. Pending
signals and `errno` are global: one `Shell` per process.

Memory:

- A piece of source that is run has a `Unit`, a reference-counted arena that
  holds its text and syntax tree. A function keeps a reference to the unit its
  body is in, and so does a call while it runs, so redefining or unsetting a
  function that is running frees nothing in use.
- Each simple command's expansions live in an arena of its own, freed when it
  ends.
- Variables, parameters, traps and the job table are owned by the `Shell` and
  freed one by one. The slice `getVar` returns is borrowed: it is good until
  that variable is next set or unset, so whatever must outlive an expansion or
  an assignment copies it first.
- Bounds: scripts, `.` files and standard input are run as they are read
  (`exec.runStream`) and let go of behind; a regular file is shown to the parser
  through a window that doubles while a command is incomplete. A file read whole
  (startup files, `fc`, `--check`) is at most 256 MiB (`sys.max_script_bytes`);
  syntax and word nesting are limited (`Parser.max_nesting`).

The modules `shell`, `exec`, `builtins`, `jobs`, `jobcmd`, `history` and
`expand` import one another, and `Shell` has some fields that serve a single
builtin. Undoing that means redesigning how state is passed, and has been left.

## Build

- `zig build` installs one executable per command plus `util-unix`.
- `-Dcommands=a,b` restricts the set; unknown names fail the build.
- Adding a command: `src/lib/<name>.zig` (+ line in `root.zig`),
  `src/commands/<name>.zig`, then the name in `all` and `modules` in `commands.zig`.
- Commands that look up users, groups or hosts, and `util-unix`, are linked with libc
  (`uses_libc` in `build.zig`, decision 0014): dynamically with glibc, statically with musl.
  The others are static and do not use libc (`file zig-out/bin/chmod`).
  Stripped ReleaseFast sizes are 245-306 KB per command (4.4-7.7 times GNU's);
  see docs/benchmarks/2026-11-07.md.
