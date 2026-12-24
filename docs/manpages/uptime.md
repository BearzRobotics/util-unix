# NAME

uptime - tell how long the system has been running

# SYNOPSIS

    uptime [-p | --pretty] [-s | --since] [--json]

    uptime -h | -V

# DESCRIPTION

Prints one line: the time of day, how long the system has been up, how many users are logged in, and the load averages for the last 1, 5 and 15 minutes. It answers "has this machine rebooted?", "since when has it been running?" and "is it busy?". The same facts are used by monitoring scripts and by **w**.

The uptime is the time since boot reported by the kernel in /proc/uptime; it does not count time spent suspended. The load averages are the kernel's, from /proc/loadavg: the average number of tasks that are running or waiting for the CPU (and, on Linux, tasks in uninterruptible sleep, usually waiting for disk) over those periods. A load of 1.00 on a one-CPU machine means it is exactly busy; compare it with the number of CPUs (`nproc`).

# OPTIONS

**-p**, **--pretty**
: Print only the uptime, in words: weeks, days, hours and minutes, leaving out those that are zero, for example `up 1 week, 2 days, 3 hours, 26 minutes`; less than a minute is `up 0 minutes`. Every unit is singular for one.

**-s**, **--since**
: Print only the time the system came up, `YYYY-MM-DD HH:MM:SS`, in the local time zone. It is the present time less the uptime, to the second. When **-p** is given too, **-s** wins.

**--json**
: Print one JSON object on one line (not in procps): `time` (now) and `since` (boot), in epoch seconds; `up`, the uptime in seconds as the kernel gives it (two decimals); `users`, the number logged in; and `load`, the three averages. It cannot be combined with **-p** or **-s**.

**-h**, **--help**
: Print the usage on standard output and exit 0.

**-V**, **--version**
: Print the version on standard output and exit 0.

Long options may be abbreviated to a unique prefix (`--pre`). `--` ends the options. There are no operands.

# OPERANDS

None. An operand is a usage error.

# OUTPUT

Standard output, one line. The standard form:

     HH:MM:SS up [N day(s), ]H:MM,  U user(s),  load average: A, B, C

The line starts with a space and the time of day. The uptime is `H:MM` (hours, with a leading space below ten, and minutes) from one hour, and `M min` below one hour; from one day it is preceded by `N day, ` or `N days, ` and an uptime of an exact number of days then shows `0 min`. The user count is two columns wide with `user` or `users` (`0 users`, `1 user`, `2 users`). The loads have two decimals.

    $ uptime
     16:50:41 up 21:45,  1 user,  load average: 19.42, 19.37, 17.08

    $ uptime -p
    up 21 hours, 45 minutes

    $ uptime -s
    2026-12-20 19:04:56

    $ uptime --json
    {"time":1797889841,"since":1797811496,"up":78344.98,"users":1,"load":[19.42,19.37,17.08]}

Decimal points are always periods; the program does not use the locale's number format.

Users are counted as who(1) counts them: with a utmp file, its user processes; without one, the login sessions of systemd-logind or elogind (class `user`, not closing), and the terminals processes are attached to. See who(1) for the order. A process with no login session, such as a cron job, is not a user.

# EXIT STATUS

| Status | Meaning |
|---|---|
| 0 | The line was written. |
| 1 | Usage error, /proc/uptime or /proc/loadavg unreadable or malformed, or the output could not be written. |

When the users cannot be counted, a warning is printed and the count is 0; the status is not affected.

# ENVIRONMENT

**TZ**
: The time zone for the time of day and for **-s**: a zone name under /usr/share/zoneinfo, a file, or a POSIX rule such as `EST5EDT,M3.2.0,M11.1.0`. Unset: /etc/localtime. A malformed value gives UTC.

**LC_ALL**, **LC_CTYPE**, **LANG**
: The first of these that is set and not empty decides whether names in messages are written with their printable UTF-8 characters or as escapes. Nothing else is localised.

# FILES

/proc/uptime
: Seconds since boot, as a decimal with two places. Without /proc, uptime fails with `cannot read '/proc/uptime': ...`.

/proc/loadavg
: The three load averages. Same.

/var/run/utmp, /run/systemd/sessions, /proc
: Where the logged-in users are found; see who(1).

/etc/localtime, /usr/share/zoneinfo
: The time zone.

# EXAMPLES

Has the machine been rebooted in the last day?

    up="$(uptime -s)"; echo "booted at $up"

Is the one-minute load above the number of CPUs? (field 1 of `load`):

    uptime --json | jq '.load[0] > '"$(nproc)"

Put the uptime in a status line:

    uptime -p | sed 's/^up //'

What time zone is it printing in? Compare:

    uptime -s; TZ=UTC uptime -s

# DIAGNOSTICS

`uptime: cannot read '/proc/uptime': No such file or directory`: /proc is not mounted (a chroot or container without it). Status 1.

`uptime: cannot read '/proc/uptime': unexpected format`: the file did not start with a number. Status 1.

`uptime: cannot count the users: ...`: utmp or the session files could not be read. A 0 is shown for the count; the rest of the line is right. Status 0.

`uptime: extra operand 'X'`, `uptime: invalid option -- 'x'`, `uptime: unrecognized option '--bogus'`: usage errors, followed by the usage text on standard error. Status 1.

`uptime: --json cannot be combined with -p or -s`: status 1.

`uptime: write error: No space left on device`: the output could not be written. Status 1.

# SECURITY CONSIDERATIONS

Read only; it needs no privilege and writes nothing. It prints the number of logged-in users, not their names. The boot time and the load are visible to every user of the system anyway (/proc is world-readable).

# PRIVACY

Nothing is sent anywhere. The output reveals when the machine was started and how busy it is, which a program may find sensitive when it shares its output.

# RESOURCE USAGE

Reads two small files and the login records. Allocation is bounded by the size of the utmp file, as for who(1).

# DIFFERENCES FROM PROCPS-NG

The standard line and **-s** are procps-ng 4.0.4's, byte for byte, on every input compared (docs/compatibility/uptime.md). The differences:

- **-p** is corrected. procps-ng 4.0.4 prints wrong text for many uptimes: for exactly one minute `up ` with nothing after it, for an exact hour `up 60 minutes`, for one hour and one minute `up 1 hour` (the minute is lost), for an exact day `up 24 hours, 0 minutes`, for 7 days `up 7 days, 0 minutes`. This program prints the weeks, days, hours and minutes that add up to the uptime. The cases, with both outputs, are in the test suite (test/test_uptime.sh) and in the compatibility record.
- A usage error also says what was wrong (`extra operand 'foo'`); procps prints the usage text alone for an operand. A long option the program does not know is named in the message (procps already does).
- **--json** is not in procps. `--help` lists it.
- **-V** prints this project's version block.
- A user whose session is closing (systemd's state `closing`) is not counted; procps counts it until logind removes the session.
- When the output cannot be written, the message is `uptime: write error: ...` and the status 1, as procps does.

# COMPATIBILITY

Platforms

Linux only: /proc/uptime and /proc/loadavg. Other systems have no such files here, and uptime reports that it cannot read them. Tested on Linux 7.0 (glibc) against procps-ng 4.0.4 with /proc/uptime, /proc/loadavg and the login sessions replaced by fixtures (bubblewrap).

Standards and references

uptime is not in POSIX. The format follows procps-ng 4.0.4 as observed; its source was not read. docs/compatibility/uptime.md records what was compared.

# LIMITATIONS

The load averages are shown with two decimals, as the kernel gives them. Uptime does not include time the machine was suspended. A system without utmp, logind and /proc terminals shows 0 users. The counts of users and sessions are as of the moment the program reads them.

# PERFORMANCE

Reads two files and the user records; the run is dominated by process start.

# TROUBLESHOOTING

The load average is high but the machine is idle.
: Tasks waiting on a slow or hung disk or network file system count in the load. Look at `ps -eo stat,wchan,cmd | grep '^D'`.

`0 users` on a machine you are logged in to.
: The record of your login is not where uptime looks: no utmp and no logind session (a container, a plain `su -`, or a terminal emulator that does not register). `who` reads the same places and will agree.

The time shown is an hour off.
: The time zone is wrong or TZ is set differently in this environment. Try `TZ=UTC uptime`.

`-p` prints something different from an older uptime.
: See DIFFERENCES FROM PROCPS-NG: the older output was wrong for many uptimes.

# SEE ALSO

who(1), kill(1), proc(5), nproc(1)

# COPYRIGHT

Copyright (c) 2026 Dakota Keeler and the util-unix contributors. SPDX-License-Identifier: GPL-3.0-or-later.

# LICENSE

This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. It comes with ABSOLUTELY NO WARRANTY. The full text is in the file LICENSE of the source distribution.

# VERSION

This manual describes util-unix 0.10.0 (see build.zig.zon).
