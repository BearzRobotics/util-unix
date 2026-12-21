# 0013: `kill` and `uptime` belong to util-unix

Status: accepted by the maintainer. Date: 2026-12-21
(request: "We can add the two missing commands to util-unix", about the `kill`
and `uptime` that util-core's handoff lists as util-unix's and that were
withdrawn on 2026-11-07, see decision 0006).

## Context

Decision 0006 lifted the no-duplication rule (SPEC §1, §4.1) for six commands
and withdrew `kill` and `uptime`, which come from procps-ng (and `kill` also
from util-linux, SPEC §13.1). util-core does not have them (its status page
says they live here), so they are in neither project. Both are Unix-only: one
sends signals to processes, the other reads /proc and the login records.

The only reference on the development machine is procps-ng 4.0.4
(`/usr/bin/kill`, `/usr/bin/uptime`, Ubuntu package `procps`). The upstream
util-linux inventory was not consulted beyond SPEC §13.1; util-linux's `kill`
is a different program with the same name and was not compared.

## Decision

1. util-unix owns `kill` and `uptime`. The no-duplication rule is lifted for
   these two as it was for the six; SPEC §1, §4, §4.1, §13 and §13.1 say so.
2. The reference is procps-ng 4.0.4, run on the same machine. POSIX.1-2024
   `kill` is the specification for `kill`'s common subset (`-s`, `-SIGNAL`,
   `-l`, signal 0); `uptime` has none.
3. **Deviate from the reference where it is plainly wrong, and say so.**
   - `kill`: `-s FOO` is refused with a message; a write error on `-l`/`-L` is
     reported (status 1, procps says nothing and exits 0); `-l` converts every
     operand and takes exit statuses above 128; RTMIN/RTMAX names work
     everywhere. Usage-error wording follows getopt.
   - `uptime`: `-p` is correct. procps-ng 4.0.4 prints, for example, `up ` for
     one minute and `up 60 minutes` for an hour; this program prints what the
     uptime is. The standard line, `-s` and the load format are procps's
     byte for byte. This goes beyond decision 0008 (which keeps stdout); the
     reason is that the reference's output is wrong, not merely terse, and a
     program copying it would pass the bug on. Flagged to the maintainer for
     review (the alternative is to copy procps's output exactly; the cases are
     in `test/test_uptime.sh`, "where procps 4.0.4 is wrong").
   - Everything else that differs is listed in each command's compatibility
     record and man page.
4. `uptime --json` (decision 0007, conventions): one object, since the output
   is a record. `kill -l`/`-L` get no `--json` yet; the table is the candidate.
5. Both are library modules plus thin wrappers (decision 0002):
   `lib/kill.zig` (signal names and numbers, the parsing of PIDs, sending) and
   `lib/uptime.zig` (the formats, from values given as arguments, so that any
   uptime can be tested; only `read` touches /proc).
6. Tests: `test/test_kill.sh` signals only its own children and PIDs above
   `pid_max`. `test/test_uptime.sh` runs both programs in a bubblewrap sandbox
   that replaces /proc/uptime, /proc/loadavg and the login sessions, so every
   uptime and load can be compared with the real program.

## Operating-system interfaces outside `std.Io` (decision 0003)

| Used | Where | Why `std.Io` cannot |
|---|---|---|
| `kill(2)` | `sys.kill` (already used by `sh`) | no call that sends a signal to a process ID, with the errno |
| `rt_sigqueueinfo(2)` | `sys.sigqueue`, used by `lib/kill.zig` (row 29 of docs/std-io-gaps.md) | no signal with a value |

/proc/uptime, /proc/loadavg, utmp, the session files and the time zone files
are read through `std.Io`.

## Consequences

- SPEC lists both as implemented. util-core's documents (status, handoff) say
  they are here; that stays true now.
- The prebuilt archive grows by two programs. Neither is in the CI musl and
  multicall suite lists (`scripts/ci-*.sh`) yet: those run in containers this
  change could not exercise, and Alpine's procps-ng may differ from 4.0.4.
- If procps-ng fixes `uptime -p`, the "wrong" cases in the test suite will
  report a skip or a difference, which is the signal to update the record.
