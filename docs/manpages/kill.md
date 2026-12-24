# NAME

kill - send a signal to processes, or list signal names

# SYNOPSIS

    kill [-s SIGNAL | -SIGNAL | --signal SIGNAL] [-q VALUE | --queue VALUE] [--] PID...

    kill -l [SIGNAL | EXIT-STATUS]...

    kill -L

    kill -h | -V

# DESCRIPTION

Sends a signal to each process named by PID. Without an option the signal is SIGTERM (15), which asks a process to finish and lets it clean up. **kill** is how a program is stopped from outside, how a daemon is asked to reread its configuration (`kill -HUP PID`) and, with signal 0, how a script finds out whether a process exists and may be signalled, since signal 0 is checked but never delivered.

The signal is given as a number (`-9`, `-s 9`) or a name, in any case, with or without the `SIG` prefix (`-KILL`, `-sigkill`, `-s term`). Besides the 31 names that **-l** lists, IOT, CLD and IO are accepted for signals 6, 17 and 29, and RTMIN, RTMAX, RTMIN+N and RTMAX-N for the real-time signals (34 and 64 here, the range programs see). A number from 0 to 255 is passed to the kernel, which refuses what it does not know.

A PID greater than zero names one process. Zero, and negative numbers, are not special to **kill** but to kill(2): 0 is every process in the caller's process group, -1 every process the caller may signal, and -N the process group N. Those need `--` before a negative number (`kill -9 -- -1234`), because `-1234` alone would be read as an option. **kill** with a PID of 0 or -1 can end the caller's own session; look twice.

This is the standalone program. A shell's built-in `kill` (sh(1) of this project has one) is used first when you type `kill`, takes job specifications such as `%1`, and does not need a process to be started; the program is what `env kill`, `xargs kill` and scripts running without a shell built-in call.

# OPTIONS

**-s** *SIGNAL*, **--signal** *SIGNAL*, **-***SIGNAL*
: The signal to send. The last signal option given wins. A name that is not a signal is refused (`kill: unknown signal name 'FOO'`) and nothing is sent. A whole option word that is a signal is taken as one (`-sigkill`); otherwise `-sXXX` is **-s** with the value `XXX` (`-sig` is `-s ig`, which is no signal).

**-q** *VALUE*, **--queue** *VALUE*
: Send the signal with an integer VALUE attached, as sigqueue(3) does (Linux rt_sigqueueinfo(2) with code SI_QUEUE). A process that handles the signal with SA_SIGINFO reads the value from `si_value`. Combine it with **-s**, for example `kill -q 42 -s USR1 PID`. VALUE is a decimal integer that fits 32 bits.

**-l**, **--list**[=*SIGNAL*]
: Without an operand, list the 31 signal names in lines of at most 80 columns. With operands, convert each: a name to its number, a number to its name. An exit status above 128 is the status of a process killed by a signal (a shell reports 128 plus the signal number), so `kill -l 137` prints `KILL`. A name that is not listed (and 0 and numbers past 31) prints `kill: unknown signal name X` on standard error and the exit status stays 0. The operand is the next word if it does not begin with `-`, or the text attached to **-l** (`-lKILL`, `--list=KILL`). An option after **-l** is not read: `kill -l -9` lists all names.

**-L**, **--table**
: List the signals as a table, number and name, seven to a line. Operands are ignored.

**-h**, **--help**
: Print the usage on standard output and exit 0.

**-V**, **--version**
: Print the version on standard output and exit 0.

**--**
: Ends options, so that a negative PID can follow.

Options may follow operands. **-l**, **-L**, **-h** and **-V** act when they are read and end the run, so `kill -l -V` lists and `kill -V -l` prints the version.

# OPERANDS

*PID*: a decimal integer, with optional white space and sign, and nothing after the digits. `0x10`, `1e3`, `1.0` and `abc` are refused with `kill: failed to parse argument: 'abc'`; processing stops there, so PIDs after the bad one are not signalled. A PID past the range of the system's process IDs names no process. At least one PID is required unless **-l**, **-L**, **-h** or **-V** is given.

# OUTPUT

Sending prints nothing. **-l** and **-L** write to standard output: names separated by single spaces, or `NN NAME` pairs; a conversion is one value per line. The table has this layout (the name is padded to 8 columns except at the end of a line of seven):

     1 HUP      2 INT      3 QUIT     4 ILL      5 TRAP     6 ABRT     7 BUS
     8 FPE      9 KILL    10 USR1    11 SEGV    12 USR2    13 PIPE    14 ALRM
    ...
    29 POLL    30 PWR     31 SYS

Diagnostics go to standard error. The usage text goes to standard error when it follows an error or when there is nothing to do, and to standard output for **-h**.

# EXIT STATUS

| Status | Meaning |
|---|---|
| 0 | Every signal was sent (signal 0: every process exists and may be signalled); or a listing succeeded, including conversions of unknown names. |
| 1 | A signal could not be sent to some process, a PID did not parse, an option or value was wrong, no PID was given, or standard output could not be written. |

A signal is sent to the PIDs in order; a failure does not stop the next one, except an argument that does not parse.

# ENVIRONMENT

**LC_ALL**, **LC_CTYPE**, **LANG**
: The first of these that is set and not empty decides whether names in messages are written with their printable UTF-8 characters or as escapes. The signal names and messages are English.

# FILES

None. A signal needs no files; **-l** and **-L** use the table built into the program.

# EXAMPLES

Ask a process to stop, then insist:

    kill 1234
    kill -9 1234

Reread a daemon's configuration:

    kill -HUP "$(cat /run/daemon.pid)"

Is the process alive, and may I signal it? (signal 0 is checked, not sent):

    kill -0 1234 && echo running

Send the signal to a whole process group (note the `--`; this is group 1234):

    kill -TERM -- -1234

What does exit status 137 mean?

    kill -l 137        # prints KILL

Send USR1 with a value attached:

    kill -q 42 -s USR1 1234

# DIAGNOSTICS

`kill: (1234): No such process`: no process 1234 (it ended, or the number is wrong). Status 1.

`kill: (1): Operation not permitted`: the caller may not signal that process (it belongs to another user and the caller lacks CAP_KILL). Status 1.

`kill: (1234): Invalid argument`: the kernel refused the signal number, for example `-s 255`.

`kill: failed to parse argument: 'abc'`: a PID operand is not a number. A value past 64 bits adds `: Numerical result out of range`. Processing stops.

`kill: unknown signal name 'FOO'`: **-s** or **--signal** named no signal. Nothing is sent.

`kill: unknown signal name FOO`: **-l** was given a name or number it does not know. Status 0.

`kill: must be an integer value to be passed with the signal.: 'x'`: **-q** wants an integer.

`kill: invalid option -- 'x'`, `kill: unrecognized option '--bogus'`, `kill: option requires an argument -- 's'`: usage errors, followed by the usage text. Status 1.

`kill: write error: No space left on device`: **-l** or **-L** could not write its output. Status 1.

# SECURITY CONSIDERATIONS

A signal is the only thing **kill** does; the kernel decides who may send what (the real or effective user ID of the sender must match the receiver's, or the sender needs CAP_KILL). The danger is a wrong PID: a number that was reused by another process after the one you meant ended, or a PID of 0 or -1. Read the PID from a PID file only if the file is trustworthy, and prefer a supervisor that holds the process (a child, a cgroup) over PIDs in files. **kill** sends nothing without a PID operand.

# CONCURRENCY AND ATOMICITY

The check of a PID and the delivery are one system call; but a process may end and its number be reused between your looking it up and your signalling it. Signals are asynchronous: **kill** returns when the signal is queued, not when the receiver has acted on it. Signals to several PIDs are sent one after another.

# DIFFERENCES FROM PROCPS-NG

Diagnostic changes (decision 0008) and additions; stdout and the exit status are procps-ng 4.0.4's.

- `-s FOO` (and `--signal FOO`) says `unknown signal name 'FOO'` and sends nothing; procps goes on to send signal -1 to every PID and reports `Invalid argument` for each.
- A usage error names the option as getopt does (`invalid option -- 'x'`, `unrecognized option '--bogus'`); procps says `invalid argument x`, and `invalid argument ` with nothing after it for a long option. No PID after a signal prints the usage; procps says `failed to parse argument: '(null)'`.
- A write error on **-l** or **-L** is reported and the status is 1; procps ignores it and exits 0.
- **-l** converts every operand, not only the first, and an exit status above 128 (`-l 137`) gives its signal. procps converts the first operand, and says `unknown signal name 137`.
- RTMIN and RTMAX, with offsets, are accepted wherever a signal name is. procps accepts them after **-s** and as `-RTMIN+N` but not `-RTMAX` and `-RTMAX-N` (it says `invalid argument R`).
- Several signal options: the last one wins. procps' result depends on their positions.
- **-V** prints this project's version block, not `kill from procps-ng 4.0.4`.
- A `-s` value that is only partly a signal (`9x`) is refused; procps accepts it.

# COMPATIBILITY

Platforms

Linux (signal numbers are Linux's generic table, the same on x86, arm and RISC-V; the build stops on a target that numbers them differently). **-q** uses rt_sigqueueinfo(2) and exists on Linux only. Tested against procps-ng 4.0.4 on Linux 7.0 (glibc); see docs/compatibility/kill.md.

Standards and references

POSIX.1-2024 `kill`: `-s SIGNAL_NAME`, `-SIGNAL_NAME`, `-l [exit_status]`, signal 0, and the operand forms are covered. The option `-n SIGNAL_NUMBER` that POSIX Issue 8 adds is implemented neither here nor in procps-ng 4.0.4. docs/compatibility/kill.md lists what was compared and what was not.

# LIMITATIONS

Process IDs are signalled by number only: there is no `%job` (that is the shell's), no name matching (that is pkill(1)'s), and no `--timeout`. Signal names are listed only up to SYS (31); the real-time signals have names RTMIN and RTMAX but are not listed by **-l**. **-q** is Linux only.

# PERFORMANCE

One system call per PID; the program starts, parses and exits.

# TROUBLESHOOTING

`kill -9 -1` and `kill -9 0` did something dramatic.
: PIDs 0 and -1 mean groups of processes, not nothing. See DESCRIPTION. There is no undo.

`kill: (1234): Operation not permitted`
: The process belongs to another user. Use `sudo kill`, or find out why it is not yours: `ps -o user,pid,cmd -p 1234`.

`kill 1234` returned 0 but the process is still there.
: SIGTERM can be caught or ignored, and a process in uninterruptible sleep (state D) acts on it only when the sleep ends. Check `ps -o stat,wchan -p 1234`. SIGKILL (`-9`) cannot be caught but waits for the same sleep.

`kill -9x 1`: `failed to parse argument: '-9x'`
: `-9x` is not a signal option and not a number. Write `-9` or `-s 9`.

A script that used `kill -l` and expected a name per line.
: `kill -l` prints the names on a few lines. Use `kill -l N` per number, or `kill -L` and split.

# SEE ALSO

sh(1), uptime(1), kill(2), sigqueue(3), signal(7)

# COPYRIGHT

Copyright (c) 2026 Dakota Keeler and the util-unix contributors. SPDX-License-Identifier: GPL-3.0-or-later.

# LICENSE

This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. It comes with ABSOLUTELY NO WARRANTY. The full text is in the file LICENSE of the source distribution.

# VERSION

This manual describes util-unix 0.10.0 (see build.zig.zon).
