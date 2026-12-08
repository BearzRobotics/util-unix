# 0009: A POSIX shell, `sh`

Status: accepted by the maintainer. Date: 2026-11-19. Milestones 1 and 2 implemented (see docs/compatibility/sh.md); milestone 3 not started.

## Goal

A POSIX.1-2024 Shell Command Language implementation, `sh`, as a library
(`util_unix.sh`) plus a thin wrapper and the usual three build modes. Reference
behaviour: dash (installed on the dev machine, the differential oracle) and
FreeBSD sh, run from the Chimera Linux sysroot (FreeBSD userland ported to Linux, `tools/bsdrun.sh`, rootfs extracted from `/stuff/Docs/Programs/Chimera.zip`; the same sysroot gives BSD grep, sed and ls as oracles for util-core). POSIX
wins when the two differ and the choice is recorded. Scope includes interactive
use: line editing, history, job control. Written fresh; nothing is borrowed
from the dksh project.

## Layout (decision 0002 applies)

The modules of `src/lib/sh/` are listed in docs/architecture.md, "The shell",
which is kept current. (Corrected 2026-11-29: this section had named modules
that were never made, `redirect`, `trap` and `env`/`vars`, and said that fewer
modules reach the system than do.) The lexer, parser, expander's pure parts,
line editor, diagnostics and lint do not touch it; what does goes through
`sys.zig` or, where `std.Io` fits, `osio.zig` (decisions 0003 and 0011).
`src/commands/sh.zig` parses `sh`'s own argv (`-c`, `-s`, `-i`, `-l`, `-e`,
`-u`, `-x`, `-n`, `-f`, `-v`, `-o`, `+o`), builds the `Env`, calls `run`.

API sketch, as proposed then (the library's own documentation says what
there is): `Shell.init(env, Options)`; `shell.parse(source) !Program`;
`shell.run(program, io) !Status`; `shell.runString`; a way for a host (DKDE)
to register extra builtins and read/write variables.

## Milestones

Revised 2026-11-19 by the maintainer: milestone 1 is a complete, usable POSIX shell,
interactive included.

1. **A complete POSIX shell.** Done first: lexer, parser (the whole POSIX grammar),
   all expansions including `$(( ))`, redirections incl. here-docs, pipelines, `&&`/`||`,
   `if`/`while`/`until`/`for`/`case`, functions, subshells, `set` options, `trap`,
   special and regular builtins, exit statuses 126/127/2, `sh -c`, scripts, stdin, the
   structured diagnostics (SHxxxx) and lint mode, differential suites against dash,
   bash --posix, busybox ash, yash and FreeBSD sh. Then: interactive mode (`PS1`/`PS2`/
   `PS4`, `ENV`), vi and emacs line editing and history (`fc`), tab completion, job
   control (`&`, `jobs`, `fg`, `bg`, `wait`, `kill %n`, `set -m`), `printf` floating
   formats, symbolic `umask`, and the `trap` details.
2. **Hardening, speed and embedding** (proposed; to be confirmed): conformance with the
   third-party corpora (yash `-p.tst`, FreeBSD, Oils) driven to near 100%, long fuzz
   campaigns on the parser and expander, benchmarks against dash/FreeBSD sh/bash --posix
   with `crap`, a stable embedding API for DKDE and dksh (host builtins, variables,
   captured output, completion callbacks), and login-shell use (`-l`, `/etc/profile`,
   full `ulimit`, `times`).

## Extensions and a strict mode (maintainer, 2026-12-07)

This replaces "one mode" below. `read -n -s -t` and `printf -v` were added,
documented as extensions in the manual (EXTENSIONS). Because the shell is meant
to be POSIX, `set -o posix` (also `--posix`, `-o posix`, `POSIXLY_CORRECT`)
refuses them and the older ones (`read -p`, `local`, extra `ulimit` letters).
Extensions are on by default. Nothing else in the section below changes: no
`[[`, arrays or other bash syntax, and the gold standard rule stands.

## Strict POSIX, one mode (decision, 2026-11-19; "one mode" replaced above)

`sh` implements POSIX and nothing else. There are no modes: it is POSIX or it is not,
and there is no `--posix` switch, no extension flag, no `[[ ... ]]`, `=~`, arrays or
`local` beyond what POSIX.1-2024 specifies. A construct that POSIX does not define is an
error, and where it is recognisable (`[[`, `function`, `source`, `local`) the diagnostic
says it is not POSIX and what to use instead (decision 0008; `sh --check` flags the
same constructs).

**Gold standard rule.** When dash and FreeBSD sh agree on a behaviour, that behaviour is
our gold standard even if bash, yash or busybox ash differ, and we deviate only for a
good reason that is written down (in `docs/posix-shell-differences.md`, category
`implementation-defined` or `bug` in the other shell, with the POSIX citation). When
dash and FreeBSD disagree, POSIX decides; if POSIX is silent we match dash and record
the choice. bash --posix, busybox ash and yash are comparison points, never targets.

Survey on 2026-11-19 with `[[ abc =~ ^a.c$ ]]`: dash and FreeBSD sh say `[[: not found`
(our answer too); yash accepts it outside `--posix` and refuses it inside; busybox ash
and bash --posix accept it.

## Process model

Subshells and command substitution need `fork`; `Io.Threaded` is not fork-safe
(rows 8, 9 of `docs/std-io-gaps.md`). The shell builds its `Io` in single-threaded
mode and forks with the raw syscall in `sys.zig`; external commands use `exec`
after the fork so redirections can be applied with `dup2` in the child.
Builtins run in the shell process except in pipelines and subshells.

## An embedded shell owns its process (recorded 2026-11-26)

This is an exception to decision 0002 for `util_unix.sh`. A POSIX shell cannot
run a script without acting on the process it is in, so a program that runs one
through the library hands its process to the shell. A host must expect:

- **It can be replaced or ended.** `exec command` replaces the host with that
  program. If the file has no `#!` line, the shell interprets it in this process
  and then exits the process. `exit` and `set -e` are different: they end the
  script, and `runString` returns.
- **Process state changes and stays changed:** the working directory (`cd`),
  file mode creation mask (`umask`), resource limits (`ulimit`), and signal
  dispositions (`trap`, interactive mode, job control, and SIGCHLD, which an
  ignoring host gets back at `deinit`). With job control the shell also moves
  between process groups and gives away the controlling terminal.
- **Descriptors are the host's.** The shell reads and writes 0, 1 and 2 and
  redirections remap descriptors 0 to 9. `Options.reporter` takes over
  diagnostics only, not what scripts and builtins print.
- **It reaps children.** Waiting uses `waitpid(-1)`, so the status of a child
  the host started can be consumed by the shell.
- **One thread, one shell.** Subshells `fork` and go on interpreting in the
  child, allocating with `env.gpa`: in a process with other threads the child
  can deadlock on a lock one of them held. Pending signals and `errno` are
  global, so two `Shell`s in one process take each other's.

`Options.keep_process` (added at the maintainer's request, 2026-11-27) removes
the first of these: `exec command` runs the command in a child and then ends the
script with its status, running no EXIT trap, as a replaced shell would not; and
with job control, a foreground job killed by SIGINT ends the script instead of
the shell sending the signal on to its own process. The rest of the list stands,
and a script can still signal the process (`kill $$`). Waiting only for the
shell's own children would be a further feature, not planned here. A host that
cannot accept what remains should run the `sh` program as a child process.

## Diagnostics

Decision 0008 applies: dash's terse messages ("Syntax error: ...", "not found")
may be made clearer on stderr, with status 2/126/127 unchanged and each
difference listed under DIFFERENCES FROM DASH in the man page.
