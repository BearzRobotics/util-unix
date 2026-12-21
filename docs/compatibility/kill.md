# kill: compatibility record

Status: implemented; 148 differential and behaviour cases pass against procps-ng 4.0.4 `kill` in individual and multicall mode. Date: 2026-12-21. Ownership: decision 0013.

## References

- POSIX.1-2024 (IEEE Std 1003.1-2024), `kill`: https://pubs.opengroup.org/onlinepubs/9799919799/utilities/kill.html (cited; the page was not re-read when this record was written).
- procps-ng 4.0.4 `kill`, as installed (`kill from procps-ng 4.0.4`, Ubuntu package procps). Its source was not read; every statement below about it was observed by running it.
- kill(2), sigqueue(3), signal(7), Linux man-pages.
- Behaviour was verified by running both programs (`sh test/test_kill.sh`). All signals went to children of the script or to a process ID above `pid_max`.

## What is POSIX and what is an extension

POSIX: `-s SIGNAL_NAME`, `-SIGNAL_NAME`, `-l [exit_status]`, signal 0, numeric `-SIGNAL_NUMBER` (XSI), `--`. Not POSIX, procps's: `-q`/`--queue`, `-L`/`--table`, `--signal`, `--list`, `-V`, `-h`, the aliases IOT, CLD and IO, and the real-time names. POSIX Issue 8 adds `-n SIGNAL_NUMBER`; neither program has it.

## Supported

Every option of procps-ng 4.0.4 `kill`: `-s`, `--signal`, `-SIGNAL` (number or name, any case, optional `SIG`), `-q`, `--queue`, `-l`, `--list[=SIGNAL]`, `-L`, `--table`, `-h`, `--help`, `-V`, `--version`, long options abbreviated to a unique prefix, `--`. Compared output and status: the name list and table (width and padding), conversion in both directions for 1 to 31 with leading zeros, names in any case with and without `SIG`, signal 0 on a live and a missing process, several PIDs with one missing, the parse failures (`abc`, `0x10`, `1e3`, `1.0`, empty, `-9x`, a number past 64 bits, `+PID`, a PID past `pid_t`), numeric signals above 31 (`-64`, `-65`, `-s 255`), the aliases, `-q` with and without `-s`, `--help` byte for byte, and delivery (the exit status of a child killed by each of TERM, HUP, KILL, USR1, 9 and 15).

## Deliberate deviations and gaps

1. **`-s FOO` is refused** (`unknown signal name 'FOO'`). procps sends signal -1 to each PID and reports `Invalid argument` (or, for a PID that does not exist, `No such process`). Status 1 either way. Same for `-sig` (read as `-s ig`) and `-s=TERM`, where procps accepts the `=`.
2. **Usage errors** read `invalid option -- 'x'` and `unrecognized option '--bogus'`; procps says `invalid argument x` and `invalid argument ` (empty) respectively. `-0 -9` (a signal, no PID) prints the usage; procps says `failed to parse argument: '(null)'`. Stdout and the status (1) are the same.
3. **A write error on `-l` or `-L`** is reported and the status is 1. procps exits 0 silently.
4. **`-l` takes several operands** and converts each; procps converts the first. `-l 137` (an exit status) gives `KILL`; procps says `unknown signal name 137`. Zero, numbers above 31 (and above 159) and unlisted names are unknown in both, with status 0 (a status that a script would want to be non-zero; kept as procps has it).
5. **`RTMAX`, `RTMAX-N`, `RTMIN`, `RTMIN+N`** are accepted as `-NAME` and after `-s`. procps refuses `-RTMAX` and `-RTMAX-N` (`invalid argument R`) and accepts any `-s RTMIN+N`, including offsets that do not exist.
6. **Several signal options:** the last one wins. procps's result varies with their positions (`-HUP -TERM` is a usage error there).
7. **`-s 9x`** is refused; procps accepts it.
8. **`-V`** prints this project's version block, not `kill from procps-ng 4.0.4`.
9. **The numbers are Linux's generic table** (1 to 31). The build stops on a target that numbers a name differently (MIPS, SPARC, Alpha). `-q` is Linux only.
10. **`-l` lists 31 names**, as procps does, though the kernel has more; 29 is named POLL (the kernel's `SIGIO`/`SIGPOLL` is the same number).
11. **Not compared:** util-linux's `kill` (a different program), the shell built-ins of other shells, and sending to a process group or to every process (0, -1: not tested on purpose).
12. **`-q` delivery** is checked only to the point that the call succeeds; the value arriving in `si_value` is not observed by a test.

## Extensions

- Diagnostic (decision 0008): items 1 to 3 above.
- `-l` with several operands and exit statuses above 128 (item 4); RTMIN and RTMAX forms everywhere (item 5).

## Platforms

Linux (tested on Linux 7.0, glibc). The program does not link libc, so musl and glibc differ only in the host. No other system has been exercised; `sys.kill` and `sys.sigqueue` report ENOSYS elsewhere.
