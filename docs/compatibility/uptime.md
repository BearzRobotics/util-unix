# uptime: compatibility record

Status: implemented; 107 differential and behaviour cases pass against procps-ng 4.0.4 `uptime` in individual and multicall mode, with `/proc/uptime`, `/proc/loadavg` and the login sessions replaced by fixtures. Date: 2026-12-21. Ownership: decision 0013.

## References

- procps-ng 4.0.4 `uptime`, as installed (`uptime from procps-ng 4.0.4`, Ubuntu package procps). Its source was not read; the formats were observed on controlled inputs: a bubblewrap sandbox binds fixture files over `/proc/uptime` and `/proc/loadavg` and a directory over `/run/systemd/sessions`, so any uptime, load and user count can be given to both programs.
- proc(5), Linux man-pages (`/proc/uptime`, `/proc/loadavg`).
- uptime is not in POSIX.
- Behaviour was verified by running both programs (`sh test/test_uptime.sh`).

## Supported

`-p`/`--pretty`, `-s`/`--since`, `-h`/`--help`, `-V`/`--version`, long options by unique prefix, `--`. Compared byte for byte, with the clock masked: the standard line for 19 uptimes (0 s to 99999999 s; under one minute, under an hour, exact hours, days and years, one and several days) with no users and with two; the load field for five load triples (the kernel writes two decimals); `-s` for seven uptimes in UTC, New York, Kolkata and a POSIX rule; `-p` for the 11 uptimes in which procps is right; `-sp`, `-ps` and `--pretty --since`; `--`; usage errors (stdout and status); write errors on a full disk.

## Deliberate deviations and gaps

1. **`-p` is corrected.** procps-ng 4.0.4 loses or distorts components for many uptimes. Recorded by the test suite (skipped when the installed procps is another version), seconds up: procps / ours:

   | Up | procps 4.0.4 | this program |
   |---|---|---|
   | 60 | `up ` | `up 1 minute` |
   | 3600 | `up 60 minutes` | `up 1 hour` |
   | 3601 | `up 1 hour, 0 minutes` | `up 1 hour` |
   | 3660 | `up 1 hour` | `up 1 hour, 1 minute` |
   | 7260 | `up 2 hours` | `up 2 hours, 1 minute` |
   | 86400 | `up 24 hours, 0 minutes` | `up 1 day` |
   | 86460 | `up 1 day` | `up 1 day, 1 minute` |
   | 90000 | `up 1 day, 60 minutes` | `up 1 day, 1 hour` |
   | 90060 | `up 1 day, 1 hour` | `up 1 day, 1 hour, 1 minute` |
   | 604800 | `up 7 days, 0 minutes` | `up 1 week` |
   | 1209600 | `up 2 weeks, 0 minutes` | `up 2 weeks` |
   | 1296000 | `up 2 weeks, 24 hours, 0 minutes` | `up 2 weeks, 1 day` |

   The rule: weeks, days, hours and minutes of the uptime cut to the second, zero parts left out, plural unless one, `up 0 minutes` when all are zero. This goes beyond decision 0008, which keeps stdout; it is recorded in decision 0013 as a point for the maintainer to confirm.
2. **Users in the `closing` session state** are not counted (the same rule as `who`); procps counts them while logind still lists the session. Sessions of class `manager` and `greeter` are not users in either.
3. **A usage error also names the problem** for an operand (`extra operand 'foo'`); procps prints only the usage. Stdout and the status are the same.
4. **`-V`** prints this project's version block.
5. **`--json`** is an extension.
6. **The width of the user count** (`%2d`) and the singular/plural of `user` were observed for 0, 1 and 2 users only; more than nine were not tried. The fixed formats for hours below ten (`up  1:00`) and `N day(s)` were observed.
7. **Locale:** decimal points are periods always; procps uses the locale's. Not tested.
8. **Load rounding** uses the shortest-decimal digits of the value, where C's printf rounds the exact binary value. The kernel gives two decimals, so no input that Linux produces differs; a fixture with three (`0.015`) does.
9. **Linux only:** /proc/uptime and /proc/loadavg.

## Extensions

- `--json` (decision 0007 conventions).
- Diagnostic (decision 0008): item 3; `cannot read '/proc/uptime': REASON` and `cannot count the users: REASON`.

## Platforms

Linux (tested on Linux 7.0, glibc, with logind sessions). Users from utmp or the /proc terminals were not compared with procps; they use the code that `who` uses.
