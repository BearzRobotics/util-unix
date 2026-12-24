# Changelog

## Unreleased

**Name services as GNU (decision 0014).** On glibc, `getent`, `hostname`, `id`, `groups`,
`chown`, `chgrp`, `pinky`, `who`, `uptime` and `sh` (`~user`) now ask NSS, so
`/etc/nsswitch.conf` is followed: DNS, mDNS, LDAP, systemd and the rest. These programs, and
`util-unix`, are **dynamically linked** on glibc. The static musl archive reads `/etc/hosts` as
before and asks musl (DNS) for names it does not hold. `who --lookup` and `pinky --lookup` now resolve, and
`getent netgroup` and `-s` work on glibc. Debug builds of `sh` die by a signal sent to them.
`stty -F` opens the device without waiting for carrier. A static `getent ahosts*` leaves out
the address families the host has no address in, as glibc does (not with `-A`).
Releases add a `linux-x86_64-glibc` archive (glibc 2.28 or later) beside the static musl one.

`sh`, from an audit against dash (issue 1):
- `set -e` also ends an interactive shell reading standard input.
- `command eval` and `command .` contain assignment, expansion and syntax errors.
- `local` outside a function ends the script.
- A script without `#!` found through `PATH` has its whole path as `$0`; `-c` with no name has
  the name the shell was invoked by, which diagnostics show too.
- `-I`, `-V`, `-E`, and `-o` or `+o` with no name, are accepted. Signals the caller blocked are
  unblocked. A directory or a closed standard input as the script reads as empty.
- **Changed output:** `ulimit -a` and `kill -l` are laid out as dash's; `cd` without `HOME` is
  silent with status 0; a job that does not exist is status 2; `umask +t` and `trap -` are
  errors; `printf %c` of an empty operand writes a NUL and `printf` keeps `\"` as written.
- Many diagnostics are worded and prefixed as dash's (`eval:` and sourced file names included).
- One `!` only before a pipeline.

The other commands, from an audit against GNU (issue 2):
- `chmod -v` says "failed to change mode of ..." (also under `-f`) and "... could not be
  accessed" for a directory it cannot read.
- `getent` answers `ahosts*` and `hosts` keys that are numeric addresses, and listing a
  database succeeds when it has nothing to list; `ethers` cannot be listed (status 3).
- `id` and `groups` leave out a supplementary group repeated by the next one.
- `stty` accepts `flush`. `runcon` refuses a part of the context given twice. `chcon` reads
  `--reference` before it refuses `-u`, `-r`, `-t` or `-l` beside it.
- A write error of `getent` or `hostname` is still reported, unlike theirs (documented).

Recorded gaps:
- `sh` reports new mail (`MAIL`, `MAILPATH`) before a prompt; `printf %#g` is glibc's; in vi
  mode `;` and `,` after `t` or `T` go past a match next to the cursor.
- `sh` reads script files and `.` as they run, so their size is no longer limited (the 256 MiB
  limit stays for startup files, `fc` and `--check`). What a script appends to itself now runs.
- Fixed: `sh < script` failed with "Missing '))'" or "Missing '}'" when such a construct fell
  across two reads.
- `stty` words a refused character format "Invalid argument" where GNU on glibc does.

## 0.9.0

- New commands `kill` and `uptime` (decision 0013; reference procps-ng 4.0.4).
  `kill`: `-s`, `-SIGNAL`, `-q`, `-l`, `-L`, with clearer diagnostics than
  procps; `-l` converts several operands and exit statuses above 128.
  `uptime`: `-p`, `-s`, and `--json` (not in procps). `uptime -p` is correct
  where procps-ng 4.0.4 prints wrong text for many uptimes (the cases are in
  `docs/compatibility/uptime.md`). Description file `share/structured/uptime.json`.
- `chmod`: when a mode given like an option (`-r`) is followed by a missing
  file, a note says how the words were read (`chmod -r u+w DIR` is the slip for
  `-R`: it removes read permission from DIR). stdout and status are GNU's.

## 0.8.2

(0.8.1 was tagged but never released: CI failed on `zig fmt --check`. 0.8.2 is the same content, formatted.)

- Documentation audit: option references, ENVIRONMENT, FILES and TROUBLESHOOTING
  sections, diagrams, the common-behavior page and the `sh` option list; Redox
  notes. No code changes.

## 0.8.0

- `--json` (not in GNU) on `groups`, `getent`, `pinky` and `stty` (`-a`; `--json`
  alone implies it), `--json-in` on `chcon`. Description files in
  `share/structured/` for all five.

## 0.7.0

- **License:** the programs are now GPL-3.0-or-later. The library is
  LGPL-2.1-or-later with a library usage exception.
- **Safety fix:** `chmod -R -H --dereference --preserve-root` changed the mode
  of `/` through a symbolic link in the tree. It now refuses, as GNU does.
  0.6.0 and earlier are affected.
- Accounts that are not in `/etc/passwd` and `/etc/group` (LDAP and the like)
  are found through nscd, nsncd or unscd when one is running: `chown`, `chgrp`,
  `id`, `groups`, `pinky`, `who`, `getent` and `~user` in `sh`.
- `who` and `pinky` list logins on systems without a utmp file: from
  systemd-logind or elogind, and on dinit and other inits from the terminals in
  use. A FILE operand is read as before.
- `--json-in` (not in GNU) on `chmod`, `chown` and `chgrp` takes the files from
  JSON records on standard input, by util-core's rules.
- Description files in `share/structured/` for `chmod`, `chown`, `chgrp`,
  `uname`, `id` and `who`.
- `sh` has extensions, none of them POSIX: `read -n`, `-s` and `-t`, and
  `printf -v`. `sh --posix`, `set -o posix` or `POSIXLY_CORRECT` refuses them,
  and with them `read -p`, `local` and the non-POSIX `ulimit` letters.
  `sh --check` reports them (SH7010).

## 0.6.0

- `id -Z` and `runcon -c` work on SELinux systems (not yet run against a
  loaded policy).
- `sh`: `ulimit` knows every limit dash, bash and busybox name (`-e -i -l -p
  -q -r -u -w -x -R` are new).
- `sh` stops with an error (SH4007) when functions, `eval` or `.` recurse
  too deeply, instead of crashing. dash stops at 1000 calls; here the limit
  is what the stack allows.
- `stty` sets any baud rate (`stty 250000`), not only the standard ones.
- `uname -A`/`--all-labeled`, as in coreutils 9.12.
- `hostname -I` and `-A` (`-A` from `/etc/hosts` only).

## 0.5.0

A hardening release: an audit of 0.4.0 reported 250 problems, most of them in `sh` and in the
recursive permission tools. They are fixed, except for the parts listed under Known limitations.

**Highlights**
- Several ways for another user to turn a recursive `chmod` or `chcon` run as root against files
  outside the tree are closed, and so are ways to get past `--preserve-root`.
- Many crashes, hangs and cases of memory misuse in `sh` and its line editor are fixed.
- `sh` no longer carries on after running out of memory or after failing to read part of a script.
- Read **Changed behaviour** before upgrading. Programs that use the Zig library need changes.

### Changed behaviour

`sh`:
- When the real and effective user or group ids differ it runs with the real ones unless `-p` is
  given, and does not use `ENV`, `~/.profile` or `HISTFILE`.
- A file that is read whole (a script file, a file read by `.`, a startup file, what the editor
  of `fc` leaves) may be at most 256 MiB. Standard input has no limit: `sh < file`.
- `-c` with `-s` runs the string and then reads standard input, as dash does.
- `ulimit` without a resource option counts 512-byte blocks.
- `test` takes `-a` and `-o` between any two strings.
- `fg` and `bg` fail for a job that is not under job control.
- A command found in `PATH` that may not be executed gives status 126 and "Permission denied".
- A redirection whose old descriptor cannot be saved fails.
- `cd` and `pwd` refuse an unknown option; `cd -x` no longer enters a directory called `-x`.
- `exit`, or a failure under `set -e`, in a login startup file ends the shell.
- A wildcard in a directory that cannot be read for another reason than access or absence is an
  error, instead of running the command with part of the matches.
- A signal that was ignored when an interactive shell started stays ignored in what it replaces
  itself with, also after a `trap` on it.
- The history is saved after each command; a saved history file is readable by its owner only.
- `sh -s` without operands is interactive on a terminal.
- In `PS1` only a `!` written in the prompt is replaced by the history number.
- JSON diagnostics write a carriage return, DEL and bytes that are not UTF-8 with other escapes
  (the decoded text is the same).
- `~user` skips malformed lines of `/etc/passwd`, as `id` does.

Other commands:
- Numbers with `_` in them are refused.
- `chmod`, `chown`, `chgrp`, `chcon`, `id`, `groups`, `who` and `pinky` honour `POSIXLY_CORRECT`.
- `chmod`, `chown`, `chgrp` and `chcon` fail when their `-v` or `-c` report cannot be written.
- `chcon -R` needs `/proc` and refuses without it. `chcon -R -h` with `-H` or `-L` is refused, and
  messages about files inside a tree name them as GNU does.
- `groups` and `stty` refuse `--help` and `--version` with a value, as GNU does.
- Started through a link named `domainname`, `dnsdomainname`, `nisdomainname` or `ypdomainname`,
  `hostname` shows the domain and sets nothing. It checks host names before setting them.
- `who` and `pinky` show control characters as `?` on a terminal.
- `pinky -l` shows `.plan` and `.project` only if they are regular files the account owns or that
  everyone may read.
- `chown` refuses a user or group name whose id is the one that means "leave unchanged".

### Fixed

Safety of the permission tools:
- `chmod -R` follows no link swapped in during the walk, and `chcon -R` stays in the tree when a
  directory is swapped.
- `--preserve-root` works without `/proc`, recognises a bind mount of `/`, and applies to `/`
  found inside a tree.
- Recursive `chmod`, `chown`, `chgrp` and `chcon` handle trees of any depth and links that loop,
  and can be cancelled.
- `chown --from` can no longer be held up by a FIFO swapped in; `chmod -H`, `-L` and `-P` without
  `-R` no longer report success and change nothing.

`sh`:
- Crashes and use of freed memory: in aliases, `jobs`, `read`, parameter expansion, command
  lookup, prompts, `cd -`, `fc`, line editing in both modes, input that is not UTF-8, very large
  counts, widths and process ids, and deeply nested input (now an error).
- Hangs, loops without end and growth without bound: multi-line aliases on standard input, `fc`
  re-running itself, vi `.` and `@`, `ignoreeof` at end of input, functions redefined many
  times, a long script or here-document on standard input.
- Errors are no longer taken for success or passed over: out of memory, a script that cannot be
  read, lost exit statuses when `SIGCHLD` is ignored, an editor that fails in vi `v`.
- Job control and signals: `^C` and `^Z` at the prompt, in loops and in builtins; taking and
  giving back the terminal; signals sent to a child just started; traps with `set -m` and
  `wait`; background jobs of subshells; end-of-job notices; zombies left by scripts.
- Parsing and expansion: backslash-newline inside quotes and here-documents, aliases after many
  uses, here-document delimiters, arithmetic, prefix assignments, redirections with closed
  standard descriptors, temporary `PATH` lookups, scripts without `#!`.
- Interactive use: typing ahead is kept, tab completion follows the word's quoting, control
  characters are shown and not sent to the terminal, wide characters and emoji are measured
  correctly, the history is not lost or cut, and three faults in `PS1` are gone.
- `sh --check` and the diagnostics: missed and wrong findings, line numbers and carets, and the
  documentation of the codes. Colour follows `NO_COLOR` and `TERM=dumb`.

Other commands:
- `chmod` reads symbolic and option-like modes as GNU does and keeps set-id bits it is not told
  to change; `chmod -R --dereference` and `-R -h` work.
- `who` and `pinky`: long host names, dates after 2038, large utmp files, AArch64, LoongArch and
  s390x record layouts, POSIX time-zone rules, damaged time-zone files, idle times of damaged
  records.
- `getent`: keys that only start like numbers, `aliases`, `initgroups`.
- `stty`: `raw` and `cooked`, `size` after `rows`, argument forms GNU takes, two `-F` options.
- `id` and `groups`: group order and the real group; `id -Gz` with several users.
- File names are quoted as GNU quotes them in a UTF-8 locale; long messages are no longer cut or
  dropped; failures to write standard output are reported; running out of memory is reported.
- The multicall binary works as `-sh`, so it can be a login shell.

### Added

- POSIX.1-2024 in `sh`: `;&` in `case`, `read -d`, `trap -p`, `cd -e` with `-P`; real-time signal
  names and numbers.
- `sh.md` says which systems are supported and what to consider for security.
- Fuzz tests of the library parsers (`zig build fuzz`, `tools/fuzz.sh`).
- Testing on musl (Alpine) here and in CI; tests run under a memory limit.
- Specification 0.4 covers the shell, the use of `std.Io` and ports.

### Library API

Programs that import `util_unix` may need changes:
- Errors added to return values: `proc.uname`, `proc.identity` and `localtime.Zone.load` return
  error unions; `run` of `chmod`, `ownership` and `chcon` can return `error.Canceled`.
- New problem kinds and events: `chmod` (`directory_changed`, `dangerous_root`,
  `cannot_dereference`, `link_skipped`; options `preserve_root`, `report_umask`,
  `dereference_links`), `ownership` (`directory_changed`; `ChangeStatus.not_applied` removed),
  `chcon` (`file_changed`, `proc_unavailable`; `Problem.name`). `mode.apply` keeps directory
  set-id bits. `getent.Options.passwd_path` is gone.
- `sh`: `exec.runArgs` takes the lookup path; `Shell.funcs` holds `shell.Func` and
  `exec.callFunction` takes one; `readline.ReadResult` has `abort` and `wrote`; `History.save`
  takes an `Io`, a path and a durability flag; `diag.render` and the `diag_color` option take a
  `diag.Emphasis`; `diag.Diagnostic` has `source_start`; `ast.CaseItem` has `falls_through`;
  `jobs.continueJob` takes the job and returns `bool`; `jobs.addPlain` is gone. New:
  `Options.keep_process`, `sys.signalName`.
- `sys`: `Termios` is the `stty` module's; `access`, `chdir`, `getcwd`, `rename`, `unlink`,
  `readlink`, `isatty` and `random32` are gone; `setErrno`, `readToEnd` and
  `checkShellNumbers` are new.
- Moving the line editor's modes into files of their own made some of `readline`'s internals
  public; they are not meant to be used. More helpers are public: `cli.Long`, `cli.longOption`,
  `utmp.shortLine`, `userspec.parseGroup`, `num.splitPrefix`.
- `sh` no longer compiles for targets whose signal or terminal numbers are not the generic Linux
  ones (MIPS, for one).

### Known limitations

- `sh` reads a script file, and what `.` reads, whole (see the 256 MiB limit above).
- In vi mode, `;` after `t` does not get past a match next to the cursor.
- Tab completion has its own reading of quoting, apart from the parser's.
- Linux only; other systems are not supported.

## 0.4.0

Adds `sh`, a strict POSIX shell, and structured output.

**Highlights**
- `sh`: written from POSIX.1-2024 (XCU chapter 2), checked differentially against dash, bash
  `--posix`, busybox ash, yash and FreeBSD sh. Milestone 1 (the whole non-interactive language)
  and milestone 2 (interactive mode: prompts, emacs and vi line editing, history and `fc`, tab
  completion, job control) are implemented. Extensions are diagnostic only: stable codes
  SH1001-SH7009, `--diagnostics=posix|rich|json|gcc`, `sh --explain CODE`, `sh --check`
  (decision 0008, 0009; `docs/sh-diagnostics.md`, `docs/posix-shell-differences.md`).
- `--json` for `uname`, `id` and `who` (decision 0007).
- Library first on Zig `std.Io`; build modes `-Dmode=standalone|multicall|all`, the multicall
  binary `util-unix`, manual pages in the dkman layout installed with `-Dman` (default on).
- GNU compatibility with documented extensions, per command in `docs/compatibility/`.
- Linux only (x86_64 and aarch64); prebuilt static musl archives are attached to the release.

**Detail**

**Added**
- `sh`: a POSIX shell (decision 0009, milestone 1: lexer, parser, all expansions, redirections and
  here-documents, control flow, functions, subshells, traps, special and regular builtins) as the
  library `util_unix.sh` plus the `sh` wrapper. Diagnostics have stable codes (SH1001-SH7009), four
  styles (`--diagnostics=posix|rich|json|gcc`), `sh --explain CODE`, and `sh --check` lint mode.
  Differential suite `test/test_sh.sh` (dash, bash --posix, busybox ash, yash, FreeBSD sh),
  `test/test_sh_diag.sh`, `test/test_sh_lint.sh`; `docs/std-io-gaps.md` rows 17-24; `sys.zig` is now
  part of the library module.
- `sh`: the recorded milestone 1 gaps are closed: `printf %e %f %g %a` (exact, `src/lib/sh/fmtfloat.zig`),
  `umask` symbolic modes, `trap -l` and the parent's traps in a subshell (POSIX.1-2024), an alias ending in a
  blank, a here-document ended by end of input, scripts on standard input run command by command, a
  `sh: file:line:col` rich header, carets on the offending span, explicit diagnostic kinds at every site.
  Diagnostics: `--color=auto|always|never`, a `shellcheck` field and `ShellCheck:` line, machine-readable
  catalog (`--list-diagnostics --diagnostics=json`, `--explain CODE --diagnostics=json`), tests that the
  style never changes status or stdout.
- `sh`: third-party corpora: `tools/fetch-sh-corpora.sh` (pinned yash, FreeBSD and Oils tests, never committed),
  `test/test_sh_corpora.sh` with adapters for each, every case in its own PID namespace; the bugs they exposed
  (aliases at every command position, line continuations anywhere, empty quoted fields, `${a#*x}` in double
  quotes, declaration utility operands, a crash on `${}`, and about forty more) are fixed.
- `--json` for `uname`, `id` and `who` (not GNU; decision 0007) and `util_unix.json`.

## 0.3.0

Six more commands (decision 0006, which lifts the SPEC rule against
commands that util-linux or procps also ship, for these names).

**Added**
- `hostname` (Debian `hostname` 3.25; 38 differential cases), `who` (GNU
  coreutils 9.7; 89), `pinky` (GNU 9.7; 32 long-format cases against GNU plus 7
  golden short-format cases), `stty` (GNU 9.7; 670, most on a pseudo-terminal),
  `chcon` (GNU 9.7; 54) and `runcon` (GNU 9.7; 26 on a kernel without SELinux).
- Library modules `hostname`, `utmp`, `localtime`, `who`, `pinky`,
  `stty`, `selinux` and `chcon`; `Uname.domainname()` in `proc`.
- Manpages and compatibility records for all six.
- Decision 0006. SPEC.md moves to Draft 0.3 for the amended §1, §4.1 and §13.

**Known gaps**
- `who` and `pinky` read `/var/run/utmp`, not systemd-logind.
- `pinky`'s short format and `runcon`'s transition could not be compared with
  GNU on the development machine (see their compatibility records).
- `stty` error text differs from GNU for a few requests a pseudo-terminal
  ignores (parity, character size); `hostname -A/-I` and `runcon -c` are not
  supported.
- No benchmarks or QEMU tests were added for the six.

## 0.2.0

Moves the Unix-only commands into util-unix (decision 0005) and releases the
split-free library.

**Added**
- `chmod`, `id`, `groups`, `tty` and `uname`, each as a library module in
  `util_unix` plus a thin wrapper, tested against GNU coreutils 9.7 (278, 190,
  15, 9 and 34 differential cases).
- Manpages (`docs/manpages/`) and compatibility records
  (`docs/compatibility/`) for all eight commands.
- `test/vm/run.sh`: a QEMU guest with only busybox and these binaries, run as
  root, covering a real terminal for `tty`, privileged `chown`/`chgrp`/`chmod`,
  and `id`/`groups` in a process with 1503 groups.
- Benchmarks against GNU with poop (`docs/benchmarks/2026-11-07.md`).
- Decisions 0004 (files-only account lookup) and 0005 (Unix-only commands
  belong here).
- GPL-2.0-or-later: `LICENSE`, SPDX headers, license sections in the manpages.

**Changed**
- `--version` is read from `build.zig.zon`.
- `quotef`/`quoteaf` follow GNU's quoting more closely (`"it's"`, runs of
  control characters).

**Fixed**
- `id` and `groups` printed only the primary group for a process with more than
  1024 supplementary groups.

**Removed**
- `split`: portable, owned by Core Utils.

## 0.1.0

First tagged release: `split`, `chown`, `chgrp` and `getent`, the
`util_unix` library, the multicall executable.
